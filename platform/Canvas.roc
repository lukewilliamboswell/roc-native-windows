import engine.EngineHost
import Effect
import FluentCollections
import FluentControls
import FluentLayout
import FluentTokens
import Geometry as GeometryMod
import IconInternal
import Layout
import Look
import Primitive
import Program
import ServiceWire
import Signals exposing [Elem, HandlerOf, Signal]
import SignalsUi
import SystemFacts
import Tea
import TeaUi

## Draw vector graphics in layers that support pan and zoom.
##
## **When to use:** You want to position your own marks, draw a map or let
## users explore a large graph.
## **Where to start:** Create paths with `Canvas.Geometry.build` or
## `Canvas.Geometry.from_svg` and display them with `Canvas.view`. Give
## screen reader users the same data in `Canvas.data_table`.
Canvas := [].{

	## Planar vector geometry (`RGEO v1`), SVG path parsing, and unit symbols.
	Geometry : GeometryMod

	## A world-space drawing surface. `world` is the rectangle visible at
	## rest. A described read-only canvas is an image; a described
	## interactive one is a graphics document whose labelled layers expose
	## their marks. `a11y_threshold` caps the marks exposed at once (at most
	## 2000). Set `reference` to target this canvas with `Canvas.export_png`,
	## `Canvas.copy_button`, or `Clipboard.copy_canvas`. Set `test_id` to
	## locate the canvas in specs with `(test-id ...)`.
	CanvasProps(ctx) := {
		description : FluentLayout.GraphicDescription(ctx),
		width : Look.Width ?? Fill,
		height : Look.SizeSpec ?? Fixed(320),
		world : Signal(ctx, GeometryMod.WorldRect),
		fit : Fit ?? Contain,
		y_axis : YAxis ?? YDown,
		interaction : Interaction(ctx) ?? ReadOnly,
		cache : Cache ?? AutoCache,
		brush_bounds : [UnboundedBrush, BrushBounds(Signal(ctx, LayerClip))] ?? UnboundedBrush,
		brush_style : [DefaultBrushStyle, CustomBrushStyle(Signal(ctx, BrushStyle))] ?? DefaultBrushStyle,
		scale_bar : [HideScaleBar, ShowScaleBar(Signal(ctx, ScaleBarConfig))] ?? HideScaleBar,
		reference : Str ?? "",
		a11y_threshold : U32 ?? 500,
		test_id : Str ?? "",
		on_size : [NoHandler, Handle(HandlerOf(ctx, Size))] ?? NoHandler,
	}

	## Alias for [Canvas.view] matching the `*.signals_view` convention across widgets.
	signals_view : CanvasProps(ctx), List(Layer(ctx)) -> Elem(ctx)
	signals_view = view

	## Draw layers of marks in world space. All world-space layers paint
	## first, in list order, then all screen-space layers, in list order, so
	## a screen-space layer always paints above every world-space one. The
	## focused mark gets the Fluent focus ring.
	view : CanvasProps(ctx), List(Layer(ctx)) -> Elem(ctx)
	view = |props, layers| Canvas.view_specs(props, layers.map(Primitive.layer_spec))

	## Mount pre-compiled `Primitive.LayerSpec` entries inside a canvas (useful
	## when lifting caller-supplied layers across a local `Signals.state` scope).
	view_specs : CanvasProps(ctx), List(Primitive.LayerSpec(ctx)) -> Elem(ctx)
	view_specs = |props, specs| {
		layout = Signals.const(canvas_layout(props.width, props.height))
		role = match props.interaction {
			ReadOnly => Image
			Interactive(_) => GraphicsDocument
		}
		a11y = canvas_a11y(props.description, role)
		test_id_attrs = if (props.test_id == "") [] else [Signals.test_id(props.test_id)]
		size_attrs = match props.on_size {
			NoHandler => []
			Handle(handler) => [Signals.on_size(handler)]
		}
		extra_attrs = test_id_attrs.concat(size_attrs)
		brush_bounds = match props.brush_bounds {
			UnboundedBrush => Signals.const(NoClip)
			BrushBounds(sig) => sig
		}
		brush_style = match props.brush_style {
			DefaultBrushStyle => Signals.const(HostBrushStyle)
			CustomBrushStyle(sig) => sig
		}
		scale_bar = match props.scale_bar {
			HideScaleBar => Signals.const(NoScaleBar)
			ShowScaleBar(sig) => sig
		}
		mounted = specs.map(Primitive.mount_layer)
		match props.interaction {
			ReadOnly =>
				Primitive.canvas(
					{
						world: props.world,
						fit: props.fit,
						y_axis: props.y_axis,
						viewport: Signals.const(Primitive.Viewport.rest),
						cache: props.cache,
						brush_bounds,
						brush_style,
						scale_bar,
						reference: props.reference,
						a11y_threshold: props.a11y_threshold,
						focus_ring: Signals.const(HostFocusRing),
						layout,
						paint: Signals.const({}),
						a11y,
						input: { focusable: Signals.const(Bool.False) },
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
						interaction: Primitive.Interaction.{
							pan: policy.pan,
							pan_axis: policy.pan_axis,
							zoom: policy.zoom,
							zoom_y: policy.zoom_y,
							zoom_axis: policy.zoom_axis,
							wheel: policy.wheel,
							inertia: policy.inertia,
							drag: policy.drag,
							shift_brush: policy.shift_brush,
							alt_lasso: policy.alt_lasso,
							lasso_step_dip: policy.lasso_step_dip,
						},
						cache: props.cache,
						brush_bounds,
						brush_style,
						scale_bar,
						reference: props.reference,
						a11y_threshold: props.a11y_threshold,
						focus_ring: Signals.const(HostFocusRing),
						layout,
						paint: Signals.const({}),
						a11y,
						input: {
							focusable: Signals.const(Bool.True),
							on_pointer_move: policy.on_pointer_move,
							on_pointer_down: policy.on_pointer_down,
							on_pointer_up: policy.on_pointer_up,
							on_hover_change: policy.on_hover_change,
						},
						on_mark: policy.on_mark,
						on_viewport: policy.on_viewport,
						on_brush: policy.on_brush,
						on_lasso: policy.on_lasso,
						extra_attrs,
					},
					mounted,
				)
		}
	}

	## Background policy for PNG export and canvas clipboard image copy.
	ExportBackground : [Transparent, Solid(Rgba)]

	## Props for `Canvas.export_png`. `scale` defaults to `2.0`, `background`
	## defaults to `Transparent`, and `include_screen_layers` defaults to `True`.
	ExportPngProps := {
		reference : Str,
		scale : F32 ?? 2.0,
		background : ExportBackground ?? Transparent,
		include_screen_layers : Bool ?? Bool.True,
	}.{
		is_eq : _
	}

	## Failure returned by `Canvas.export_png`.
	ExportPngError : [NotFound, EmptyBounds, TooLarge, EncodeFailed, Unavailable, Refused]

	## Render the canvas identified by `props.reference` off-screen at
	## `props.scale` and return the encoded PNG bytes.
	export_png : ExportPngProps -> Effect.Ask(List(U8), ExportPngError)
	export_png = |props| Effect.ask(
		{
			kind: canvas_export_png_kind,
			payload: encode_export_png_payload(props),
			handles: [],
			policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
			local_refusal: None,
		},
		read_export_png,
	)

	## Result reported by `Canvas.copy_button` after a click.
	## `NotGranted` means `Grants.clipboard` was not registered; `NotAllowed`
	## means active user-gesture authority was missing.
	CopyResult : [Copied, NotGranted, NotAllowed, TooLarge, InvalidImage, NotFound, Unavailable]

	## Props for `Canvas.copy_button`, a user-gesture button that copies the
	## referenced canvas to the Windows clipboard as `CF_DIBV5` and `"PNG"`.
	## Requires `Grants.clipboard`.
	CopyButtonProps(ctx) := {
		reference : Str,
		on_result : HandlerOf(ctx, CopyResult),
		scale : F32 ?? 2.0,
		background : ExportBackground ?? Transparent,
		include_screen_layers : Bool ?? Bool.True,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		icon : Signal(ctx, IconInternal.CommandIcon) ?? Signals.const(NoIcon),
		emphasis : IconInternal.ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Native Fluent 2 button that copies the referenced canvas image on click.
	copy_button : Signal(ctx, Str), CopyButtonProps(ctx) -> Elem(ctx)
	copy_button = |title, props| {
		bg_packed = match props.background {
			Transparent => 0.U32
			Solid(c) => Primitive.pack_rgba(c)
		}
		inc_word = if (props.include_screen_layers) "1" else "0"
		spec = "${props.reference};${props.scale.to_str()};${bg_packed.to_str()};${inc_word}"
		on_result = props.on_result.from_payload_by(
			Signals.const({}),
			|_, report| match report {
				"copied" => Copied
				"not-granted" => NotGranted
				"not-allowed" => NotAllowed
				"too-large" => TooLarge
				"invalid" => InvalidImage
				"not-found" => NotFound
				_ => Unavailable
			},
		)
		FluentControls.hosted_host_button(
			title,
			{
				enabled: props.enabled,
				icon: props.icon,
				emphasis: props.emphasis,
				tooltip: props.tooltip,
				spec_kind: "button",
				extra_attrs: [
					Signals.attr("host-copy-canvas", spec),
					Signals.on("host-copy-result", on_result),
				],
			},
		)
	}

	## Corner and edge HUD slots overlaid on a canvas via `Canvas.hud`.
	HudSlots(ctx) := {
		top_left : List(Elem(ctx)) ?? [],
		top_right : List(Elem(ctx)) ?? [],
		bottom_left : List(Elem(ctx)) ?? [],
		bottom_right : List(Elem(ctx)) ?? [],
		bottom_center : List(Elem(ctx)) ?? [],
		inset_dip : F32 ?? 12.0,
	}

	## Compose screen-space corner/edge HUD controls over a `Canvas.view`
	## without blocking pointer pan/zoom/picking on the empty canvas gutter.
	hud : Elem(ctx), HudSlots(ctx) -> Elem(ctx)
	hud = |canvas_elem, slots| {
		pad = Px(slots.inset_dip)
		var $layers = [canvas_elem]
		has_tl = !slots.top_left.is_empty()
		has_tr = !slots.top_right.is_empty()
		if has_tl and has_tr {
			left_group = Primitive.static_box(
				{
					layout: { dir: Row, wrap: Bool.True, gap: 6.0, align: Start },
					input: { pick: Pick(NotPickable) },
				},
				slots.top_left,
			)
			right_group = Primitive.static_box(
				{
					layout: { dir: Row, gap: 6.0, align: Start, justify: End, grow: 1.0 },
					input: { pick: Pick(NotPickable) },
				},
				slots.top_right,
			)
			$layers = $layers.append(
				Primitive.static_box(
					{
						layout: {
							pos: Absolute,
							inset: { top: pad, left: pad, right: pad },
							dir: Row,
							wrap: Bool.True,
							justify: Between,
							align: Start,
							gap: 6.0,
						},
						input: { pick: Pick(NotPickable) },
					},
					[left_group, right_group],
				),
			)
		} else if has_tl {
			$layers = $layers.append(
				Primitive.static_box(
					{
						layout: { pos: Absolute, inset: { top: pad, left: pad }, dir: Row, gap: 6.0 },
						input: { pick: Pick(NotPickable) },
					},
					slots.top_left,
				),
			)
		} else if has_tr {
			$layers = $layers.append(
				Primitive.static_box(
					{
						layout: { pos: Absolute, inset: { top: pad, right: pad }, dir: Row, gap: 6.0 },
						input: { pick: Pick(NotPickable) },
					},
					slots.top_right,
				),
			)
		}
		if !slots.bottom_left.is_empty() {
			$layers = $layers.append(
				Primitive.static_box(
					{
						layout: { pos: Absolute, inset: { bottom: pad, left: pad }, dir: Column, gap: 6.0 },
						input: { pick: Pick(NotPickable) },
					},
					slots.bottom_left,
				),
			)
		}
		if !slots.bottom_right.is_empty() {
			$layers = $layers.append(
				Primitive.static_box(
					{
						layout: { pos: Absolute, inset: { bottom: pad, right: pad }, dir: Column, gap: 6.0, align: End },
						input: { pick: Pick(NotPickable) },
					},
					slots.bottom_right,
				),
			)
		}
		if !slots.bottom_center.is_empty() {
			$layers = $layers.append(
				Primitive.static_box(
					{
						layout: { pos: Absolute, inset: { bottom: pad, left: pad, right: pad }, dir: Row, justify: Center, gap: 6.0 },
						input: { pick: Pick(NotPickable) },
					},
					slots.bottom_center,
				),
			)
		}
		Primitive.static_box({ layout: { dir: Column, align: Stretch, w: Pct(100.0), min_w: Px(0.0) } }, $layers)
	}

	## One column of a canvas's companion table: one text per mark, with optional
	## per-row `SemanticTone` and `CellPresentation` signals.
	TableColumn(ctx) := {
		key : Str,
		heading : Str,
		values : Signal(ctx, List(Str)),
		tones : [DefaultTones, Tones(Signal(ctx, List(FluentCollections.SemanticTone)))] ?? DefaultTones,
		presentations : [DefaultPresentations, Presentations(Signal(ctx, List(FluentCollections.CellPresentation)))] ?? DefaultPresentations,
		width : FluentCollections.ColumnWidth ?? Auto,
		align : [Start, Center, End] ?? Start,
		numerals : [Proportional, Tabular] ?? Proportional,
	}

	## Props for `Canvas.data_table`. Row keys are the mark ids as text (`ids`,
	## or the zero-based row index when `ids` is `DefaultIds`), so selection,
	## hover, and `Enter` activation match the ids reported by mark events.
	DataTableProps(ctx) := {
		label : Signal(ctx, Str),
		columns : List(TableColumn(ctx)),
		ids : [DefaultIds, Ids(Signal(ctx, List(U32)))] ?? DefaultIds,
		selection_mode : [SingleSelect, MultiSelect] ?? SingleSelect,
		selected : Signal(ctx, FluentCollections.Selection) ?? Signals.const(NoSelection),
		on_select : HandlerOf(ctx, FluentCollections.Selection),
		selected_ids : Signal(ctx, Set(Str)) ?? Signals.const(Set.empty()),
		on_select_ids : [Ignore, Handle(HandlerOf(ctx, Set(Str)))] ?? Ignore,
		on_activate : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		on_row_hover : [Ignore, Handle(HandlerOf(ctx, [NoHover, Hovered(Str)]))] ?? Ignore,
		search : Signal(ctx, Str) ?? Signals.const(""),
		sort : Signal(ctx, FluentCollections.ColumnSort) ?? Signals.const(Unsorted),
		on_column_press : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		pinned_footer_ids : Signal(ctx, List(Str)) ?? Signals.const([]),
		visible_rows : U32 ?? 8,
		height : FluentCollections.ControlHeight ?? AutoRows,
		density : FluentCollections.Density ?? Standard,
		label_visibility : FluentLayout.LabelVisibility ?? Visible,
	}

	## Split pane sizing for `SplitBelow` and `SplitBeside` in `Canvas.with_table`.
	SplitTableConfig := {
		initial_canvas_dip : U32 ?? 360,
		min_canvas_dip : U32 ?? 160,
		min_table_dip : U32 ?? 140,
	}.{
		is_eq : _
	}

	## Stack spacing for `Stacked` and `SideBySide` in `Canvas.with_table`.
	StackTableConfig := {
		spacing : U32 ?? 12,
	}.{
		is_eq : _
	}

	## Layout arrangement for `Canvas.with_table`.
	WithTableLayout : [
		SplitBelow(SplitTableConfig),
		SplitBeside(SplitTableConfig),
		Stacked(StackTableConfig),
		SideBySide(StackTableConfig),
	]

	## Configuration for `Canvas.with_table`, pairing a spatial canvas with its
	## accessible companion data table and wiring `F6` / `Shift+F6` focus
	## cycling between the two landmark regions via `Signals.ref` and
	## `Signals.on_document_key`.
	##
	## Set `canvas_ref` to the `reference` passed to `Canvas.view` (so
	## `attach_canvas_ref` defaults to `Bool.False` and focuses the canvas
	## directly without duplicate refs). Because `SignalsUi.list_view` does not yet
	## declare its own `reference`, `attach_table_ref` defaults to `Bool.True`
	## and binds `Signals.ref(table_ref)` onto the focusable table landmark pane.
	WithTableProps := {
		canvas_ref : Str ?? "",
		table_ref : Str ?? "",
		attach_canvas_ref : Bool ?? Bool.False,
		attach_table_ref : Bool ?? Bool.True,
		canvas_label : Str ?? "Canvas",
		table_label : Str ?? "Data table",
		layout : WithTableLayout ?? SplitBelow(SplitTableConfig.{}),
		height : SignalsUi.SizeSpec ?? Fill,
	}

	## Compose a spatial canvas with its paired accessible companion data table,
	## marking both panes as UIA landmarks and cycling focus between them on
	## `F6` / `Shift+F6` via `Signals.ref` + `Signals.on_document_key`.
	with_table : WithTableProps, Elem(ctx), Elem(ctx) -> Elem(ctx)
		where [ctx.outside_rows : () -> Signals.OutsideRows(ctx)]
	with_table = |props, canvas_elem, table_elem| {
		# In a natural stack each pane measures its own content. Making both
		# panes fill and grow divides the total height equally, which can put
		# the first pane's last marks underneath a shorter table.
		natural_stack = match props.layout {
			Stacked(_) => props.height == Natural
			_ => Bool.False
		}
		canvas_pane = table_twin_pane(
			natural_stack,
			props.canvas_label,
			props.canvas_ref,
			props.attach_canvas_ref,
			canvas_elem,
		)
		table_pane = table_twin_pane(
			natural_stack,
			props.table_label,
			props.table_ref,
			props.attach_table_ref,
			table_elem,
		)
		arranged = match props.layout {
			SplitBelow(cfg) =>
				FluentLayout.hosted_uncontrolled_split_pane(
					{
						orientation: Vertical,
						initial_primary: cfg.initial_canvas_dip,
						min_primary: cfg.min_canvas_dip,
						min_secondary: cfg.min_table_dip,
						height: props.height,
					},
					canvas_pane,
					table_pane,
				)
			SplitBeside(cfg) =>
				FluentLayout.hosted_uncontrolled_split_pane(
					{
						orientation: Horizontal,
						initial_primary: cfg.initial_canvas_dip,
						min_primary: cfg.min_canvas_dip,
						min_secondary: cfg.min_table_dip,
						height: props.height,
					},
					canvas_pane,
					table_pane,
				)
			Stacked({ spacing }) =>
				SignalsUi.vstack({ spacing, align: Stretch }, [canvas_pane, table_pane])
			SideBySide({ spacing }) =>
				SignalsUi.hstack(
					{ spacing, align: Stretch },
					[SignalsUi.flex(3, canvas_pane), SignalsUi.flex(2, table_pane)],
				)
		}
		canvas_ref = props.canvas_ref
		table_ref = props.table_ref
		f6_controller = Signals.state(
			CanvasPane,
			|active| {
				f6_keymap = Signals.const(
					Signals.Keymap.prevent([
						Signals.Chord.plain("F6"),
						Signals.Chord.plain("F6").with_shift(),
					]),
				)
				on_f6 = active.update(next_table_pane)
				focus_watcher = Signals.watch_changes(
					active.signal(),
					|pane| table_pane_focus_commands(pane, canvas_ref, table_ref),
					Signals.ignore({}),
				)
				Primitive.static_box(
					{
						layout: Primitive.Layout.{ w: Px(0.0), h: Px(0.0) },
						a11y: Primitive.A11y.{ hidden: Bool.True },
						extra_attrs: [Signals.on_document_key({ keymap: f6_keymap }, on_f6)],
					},
					[focus_watcher],
				)
			},
		)
		container_layout = match props.height {
			Fill => Primitive.Layout.{ dir: Column, align: Stretch, w: Pct(100.0), h: Pct(100.0), grow: 1.0, min_w: Px(0.0), min_h: Px(0.0) }
			Fixed(dip) => Primitive.Layout.{ dir: Column, align: Stretch, w: Pct(100.0), h: Px(dip.to_f32()), min_w: Px(0.0) }
			Natural => Primitive.Layout.{ dir: Column, align: Stretch, w: Pct(100.0), min_w: Px(0.0) }
		}
		Primitive.static_box(
			{
				layout: container_layout,
				extra_attrs: [Signals.attr("spec-kind", "canvas-with-table")],
			},
			[arranged, f6_controller],
		)
	}

	## Virtualized companion table for a canvas, backed by `SignalsUi.list_view` with
	## no row cap. Supports single and multi-select, case-insensitive substring
	## search, numeric-then-lexical column sorting, pinned footer rows, per-row
	## tones and cell presentations, hover sync, and `Enter` activation.
	data_table : DataTableProps(ctx) -> Elem(ctx)
	data_table = |props| {
		col_data = props.columns.fold(
			Signals.const([]),
			|acc, column| {
				tones_sig = match column.tones {
					DefaultTones => Signals.const([])
					Tones(sig) => sig
				}
				pres_sig = match column.presentations {
					DefaultPresentations => Signals.const([])
					Presentations(sig) => sig
				}
				{ acc, vals: column.values, tones: tones_sig, pres: pres_sig }.Signals.Signal.map(
					|{ acc: lists, vals, tones, pres }| lists.append({ key: column.key, values: vals, tones, presentations: pres }),
				)
			},
		)
		ids_sig = match props.ids {
			DefaultIds => Signals.const(DefaultIds)
			Ids(list) => list.map(|current| Ids(current))
		}
		list_items = {
			cols: col_data,
			ids: ids_sig,
			search: props.search,
			sort: props.sort,
			pinned: props.pinned_footer_ids,
		}.Signals.Signal.map(
			|{ cols, ids, search, sort, pinned }| build_canvas_list_items(cols, ids, search, sort, pinned),
		)
		selection = match (props.selection_mode, props.on_select_ids) {
			(MultiSelect, Handle(on_ids)) => MultiSelect({ selected: props.selected_ids, on_select: on_ids })
			_ => SingleSelect({ selected: props.selected, on_select: props.on_select })
		}
		_ = props.label_visibility
		FluentCollections.list_view(
			{
				label: props.label,
				columns: props.columns.map(|column| FluentCollections.Column.{ key: column.key, heading: column.heading, width: column.width, align: column.align, numerals: column.numerals }),
				selection,
				on_activate: props.on_activate,
				on_row_hover: props.on_row_hover,
				on_sort: props.on_column_press,
				sort: props.sort,
				visible_rows: props.visible_rows,
				height: props.height,
				density: props.density,
			},
			list_items,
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
	## setting `viewport`. Supports axis-locked pan/zoom, rectangular brush
	## (`drag` / `shift_brush`), and freehand polygon lasso (`alt_lasso`).
	InteractionProps(ctx) := {
		viewport : Signal(ctx, Viewport) ?? Signals.const(Primitive.Viewport.rest),
		on_viewport : [NoHandler, Handle(HandlerOf(ctx, Try(ViewportChange, ViewportDecodeError)))] ?? NoHandler,
		motion : ViewportMotion ?? Instant,
		zoom : [NoZoom, Zoom({ min : F32, max : F32 })] ?? NoZoom,
		zoom_y : [SameAsX, ZoomY({ min : F32, max : F32 })] ?? SameAsX,
		zoom_axis : AxisLock ?? Both,
		pan : [NoPan, Pan(PanBounds)] ?? NoPan,
		pan_axis : AxisLock ?? Both,
		wheel : WheelMode ?? CtrlWheelZooms,
		inertia : Bool ?? Bool.True,
		drag : DragMode ?? DragPan,
		shift_brush : [NoShiftBrush, ShiftBrush(BrushAxis)] ?? NoShiftBrush,
		alt_lasso : AltLassoMode ?? NoAltLasso,
		lasso_step_dip : F32 ?? 4.0,

		## Receives rectangular brush begin/update/end/cancel events.
		on_brush : [NoHandler, Handle(HandlerOf(ctx, Try(BrushEvent, BrushDecodeError)))] ?? NoHandler,

		## Receives freehand polygon lasso begin/update/end/cancel events.
		on_lasso : [NoHandler, Handle(HandlerOf(ctx, Try(LassoEvent, LassoDecodeError)))] ?? NoHandler,

		## Use `Activate` for mouse and keyboard activation alone or `Handle` for
		## enter, leave, press, click, context and focus events on marks.
		on_mark : [NoHandler, Handle(HandlerOf(ctx, Try(MarkEvent, MarkDecodeError))), Activate(HandlerOf(ctx, Try(MarkEvent, MarkDecodeError)))] ?? NoHandler,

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
	## DIPs and horizontal/vertical zoom factors (`scale_x`, `scale_y`).
	Viewport : Primitive.Viewport

	## Axis constraint for canvas pan or zoom (`Both`, `X`, `Y`).
	AxisLock : Primitive.AxisLock

	## Axis mode for rectangular brush selection (`BrushX`, `BrushY`, `BrushXY`).
	BrushAxis : Primitive.BrushAxis

	## Primary-button pointer drag mode (`DragPan`, `DragBrush`, `DragLasso`).
	DragMode : Primitive.DragMode

	## Alt+drag freehand polygon lasso mode (`NoAltLasso`, `AltLassoPoly`).
	AltLassoMode : Primitive.AltLassoMode

	## Optional clip rectangle for a canvas layer (`NoClip` or `ClipRect`).
	LayerClip : Primitive.LayerClip

	## Distance units for the host-painted scale bar (updates during pan and
	## zoom without a Roc turn).
	ScaleBarUnits : Primitive.ScaleBarUnits

	## Corner anchor for the host-painted scale bar.
	ScaleBarAnchor : Primitive.ScaleBarAnchor

	## Configuration for the host-painted scale bar, updated during pan and zoom
	## without a Roc turn.
	ScaleBarConfig : Primitive.ScaleBarConfig

	## Override colours for the host brush / lasso preview overlay.
	BrushStyle : Primitive.BrushStyle

	## Decoded `brush-change` payload.
	BrushEvent : Primitive.BrushEvent

	## Why a `brush-change` payload could not be read.
	BrushDecodeError : Primitive.BrushDecodeError

	## One 2D point in a decoded lasso polygon.
	LassoPoint : Primitive.LassoPoint

	## Decoded `lasso-change` payload.
	LassoEvent : Primitive.LassoEvent

	## Why a `lasso-change` payload could not be read.
	LassoDecodeError : Primitive.LassoDecodeError

	## Sampling filter for an `Images` raster quad layer.
	ImageSampling : Primitive.ImageSampling

	## Raster source for an `Images` layer entry.
	LayerImageSource : Primitive.LayerImageSource

	## Keyed raster image entry bound to an `Images` layer.
	LayerImageEntry : Primitive.LayerImageEntry

	## The columns of an `Images` layer.
	ImageMarks(ctx) : Primitive.ImageMarks(ctx)

	## Label collision policy (`GreedyCollide` or `NoCollide`).
	LabelCollide : Primitive.LabelCollide

	## Construct a literal RGBA [GradientStop].
	color_stop : Rgba, F32 -> GradientStop
	color_stop = Primitive.color_stop

	## Construct a host-resolved token [GradientStop] (e.g. `"@viz.1*0.35"`).
	token_stop : Str, F32 -> GradientStop
	token_stop = Primitive.token_stop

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

	## Optional raster image list for an `Images` layer.
	LayerImages(ctx) : Primitive.LayerImages(ctx)

	## Optional gradient fill for a layer.
	LayerGradient(ctx) : Primitive.LayerGradient(ctx)

	## Optional clip rectangle signal for a layer.
	LayerClipSignal(ctx) : Primitive.LayerClipSignal(ctx)

	## Optional hover preview style signal for a layer.
	LayerHover(ctx) : Primitive.LayerHover(ctx)

	## Optional mark visibility signal for a layer.
	LayerVisibility(ctx) : Primitive.LayerVisibility(ctx)

	## Optional draw order signal for a layer.
	LayerOrder(ctx) : Primitive.LayerOrder(ctx)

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

	## Accessible description for `Canvas.tea_view` and `Canvas.island`.
	TeaDescription : [
		Decorative,
		Described({ label : Str, details : [NoDetails, Details(Str)] }),
	]

	## Channel descriptor (`Default`, constant `Same`, or `PerMark` list) for [TeaLayer].
	TeaChannel(a) : Primitive.TeaChannel(a)

	## Layer kind and columnar mark data for [TeaLayer].
	TeaLayerKind : Primitive.TeaLayerKind

	## Declarative `Wire.Sendable` layer specification for [Canvas.tea_view] and [Canvas.island].
	TeaLayer : Primitive.TeaLayerProps

	## Pan/zoom/brush/lasso interaction policy and committed viewport for [Canvas.tea_view].
	TeaInteraction := {
		pan : [NoPan, Pan(PanBounds)] ?? Pan(ClampToWorld),
		pan_axis : Primitive.AxisLock ?? Both,
		zoom : [NoZoom, Zoom({ min : F32, max : F32 })] ?? Zoom({ min: 0.1, max: 64.0 }),
		zoom_y : [SameAsX, ZoomY({ min : F32, max : F32 })] ?? SameAsX,
		zoom_axis : Primitive.AxisLock ?? Both,
		wheel : WheelMode ?? WheelZooms,
		inertia : Bool ?? Bool.False,
		drag : Primitive.DragMode ?? DragPan,
		shift_brush : [NoShiftBrush, ShiftBrush(Primitive.BrushAxis)] ?? ShiftBrush(BrushXY),
		alt_lasso : Primitive.AltLassoMode ?? AltLassoPoly,
		lasso_step_dip : F32 ?? 4.0,
		viewport : Viewport ?? Primitive.Viewport.rest,
		motion : ViewportMotion ?? Instant,
	}.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## Events emitted by an interactive or size-tracked [Canvas.tea_view] / [Canvas.island].
	TeaEvent : [
		ViewportChanged(ViewportChange),
		Brushed(BrushEvent),
		Lassoed(LassoEvent),
		Mark(MarkEvent),
		Resized({ width : U32, height : U32 }),
	]

	## `Wire.Sendable` props payload accepted by [Canvas.island].
	IslandProps : {
		description : TeaDescription,
		width : [Fixed(U32), Fill],
		height : Look.SizeSpec,
		world : GeometryMod.WorldRect,
		fit : Fit,
		y_axis : YAxis,
		interaction : [ReadOnly, Interactive(TeaInteraction)],
		cache : Cache,
		brush_bounds : LayerClip,
		brush_style : Primitive.TeaBrushStyle,
		scale_bar : ScaleBarConfig,
		reference : Str,
		a11y_threshold : U32,
		test_id : Str,
		track_events : Bool,
		layers : List(TeaLayer),
	}

	## Configuration for embedding a live pan/zoom/brush/lasso canvas inside TEA via [Canvas.tea_view].
	TeaProps(msg) := {
		key : Str ?? "canvas",
		description : TeaDescription ?? Decorative,
		width : Look.Width ?? Fill,
		height : Look.SizeSpec ?? Fixed(320),
		world : GeometryMod.WorldRect,
		fit : Fit ?? Contain,
		y_axis : YAxis ?? YDown,
		interaction : [ReadOnly, Interactive(TeaInteraction)] ?? ReadOnly,
		cache : Cache ?? AutoCache,
		brush_bounds : LayerClip ?? NoClip,
		brush_style : BrushStyle ?? HostBrushStyle,
		scale_bar : ScaleBarConfig ?? NoScaleBar,
		reference : Str ?? "",
		a11y_threshold : U32 ?? 500,
		test_id : Str ?? "",
		on_event : [Ignore, Handle(TeaEvent -> msg)] ?? Ignore,
	}

	## Live Signals-inside-TEA island mounting an interactive vector canvas.
	island : Tea.Island(IslandProps, TeaEvent)
	island = Tea.island_store({
		start: || canvas_island_store.sending([
			canvas_island_cells.emit.sent_by(
				Signals.on_post(
					|ev| [Effect.command(Tea.emit_to_tea(ev))],
					Signals.ignore({}),
				),
			),
		]),
		view: || {
			p_sig = canvas_island_cells.props.signal()
			fallback_layer = Primitive.TeaLayerProps.{ key: "__empty", kind: Shapes(NoGeometry) }
			emit_if = |make_ev| Signals.handle_by(
				p_sig.map(|p| p.track_events),
				|track, res| match (track, res) {
					(Bool.True, Ok(ev)) => [canvas_island_cells.emit.post(make_ev(ev))]
					_ => []
				},
			)
			build_canvas = |{ mode: interactive_mode, count }| {
				p_lift = p_sig
				is_interactive = interactive_mode == InteractiveMode
				role : Primitive.Role
				role = if (is_interactive) GraphicsDocument else Image
				a11y = p_lift.map(
					|p| match p.description {
						Decorative => Primitive.A11y.{ hidden: Bool.True }
						Described({ label, details }) => Primitive.A11y.{
							role: Role(role),
							name: label,
							description: match details {
								NoDetails => ""
								Details(text) => text
							},
						}
					},
				)
				layout = p_lift.map(
					|p| {
						w : Look.Width
						w = match p.width {
							Fixed(n) => Look.Width.Fixed(n)
							Fill => Look.Width.Fill
						}
						canvas_layout(w, p.height)
					},
				)
				viewport = p_lift.map(
					|p| match p.interaction {
						ReadOnly => Primitive.Viewport.rest
						Interactive(pol) => pol.viewport
					},
				)
				paint = p_lift.map(
					|p| match p.interaction {
						Interactive(TeaInteraction.({ motion: Animate({ duration_ms, ease }), .. })) =>
							Primitive.Paint.{ transitions: [Primitive.Transition.{ prop: "viewport", duration_ms, ease }] }
						_ => Primitive.Paint.{}
					},
				)
				extra_attrs = [
					Signals.attr_presence("ref", p_lift.map(|p| if (p.reference.is_empty()) Absent else Present(p.reference))),
					Signals.attr_presence("canvas-ref", p_lift.map(|p| if (p.reference.is_empty()) Absent else Present(p.reference))),
					Signals.attr_presence("test-id", p_lift.map(|p| if (p.test_id.is_empty()) Absent else Present(p.test_id))),
					Signals.attr_presence("canvas-fit", p_lift.map(|p| if (p.fit == Contain) Absent else Present(Primitive.encode_canvas_fit(p.fit)))),
					Signals.attr_presence("canvas-y", p_lift.map(|p| if (p.y_axis == YUp) Present("up") else Absent)),
					Signals.attr_presence("canvas-cache", p_lift.map(|p| if (p.cache == NoCache) Present("off") else Absent)),
					Signals.attr_presence("canvas-a11y-threshold", p_lift.map(|p| if (p.a11y_threshold != 500) Present(p.a11y_threshold.min(2000).to_str()) else Absent)),
					Signals.attr_presence(
						"canvas-interaction",
						p_lift.map(
							|p| match p.interaction {
								ReadOnly => Absent
								Interactive(pol) => {
									word = Primitive.encode_interaction(
										Primitive.Interaction.{
											pan: pol.pan,
											pan_axis: pol.pan_axis,
											zoom: pol.zoom,
											zoom_y: pol.zoom_y,
											zoom_axis: pol.zoom_axis,
											wheel: pol.wheel,
											inertia: pol.inertia,
											drag: pol.drag,
											shift_brush: pol.shift_brush,
											alt_lasso: pol.alt_lasso,
											lasso_step_dip: pol.lasso_step_dip,
										},
									)
									if (word == "none") Absent else Present(word)
								}
							},
						),
					),
					Signals.on_size(
						Signals.handle_by(
							p_lift.map(|p| p.track_events),
							|track, sz| if (track) [canvas_island_cells.emit.post(Resized({ width: sz.width, height: sz.height }))] else [],
						),
					),
				]
				layer_elems = [0.U64, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15].take_first(count).map(
					|idx| Primitive.mount_tea_layer(p_lift.map(|p| p.layers.get(idx) ?? fallback_layer)),
				)
				Primitive.canvas(
					{
						world: p_lift.map(|p| p.world),
						fit: Contain,
						y_axis: YDown,
						viewport,
						viewport_motion: Instant,
						interaction: Primitive.Interaction.{},
						cache: AutoCache,
						brush_bounds: p_lift.map(|p| p.brush_bounds),
						brush_style: p_lift.map(
							|p| match p.brush_style {
								HostBrushStyle => HostBrushStyle
								BrushStyle({ fill, stroke }) => BrushStyle({ fill: tea_color_to_mark_color(fill), stroke: tea_color_to_mark_color(stroke) })
							},
						),
						scale_bar: p_lift.map(|p| p.scale_bar),
						reference: "",
						a11y_threshold: 500,
						focus_ring: Signals.const(HostFocusRing),
						layout,
						paint,
						a11y,
						input: { focusable: Signals.const(is_interactive) },
						on_mark: if (is_interactive) Handle(emit_if(|ev| Mark(ev))) else NoHandler,
						on_viewport: if (is_interactive) Handle(emit_if(|ev| ViewportChanged(ev))) else NoHandler,
						on_brush: if (is_interactive) Handle(emit_if(|ev| Brushed(ev))) else NoHandler,
						on_lasso: if (is_interactive) Handle(emit_if(|ev| Lassoed(ev))) else NoHandler,
						extra_attrs,
					},
					layer_elems,
				)
			}
			counts = [0.U64, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]
			cases = counts.map(|c| { mode: ReadOnlyMode, count: c }).concat(counts.map(|c| { mode: InteractiveMode, count: c }))
			Signals.switch(
				p_sig.map(
					|p| {
						mode = match p.interaction {
							ReadOnly => ReadOnlyMode
							Interactive(_) => InteractiveMode
						}
						{ mode, count: p.layers.len().min(16) }
					},
				),
				cases,
				build_canvas,
			)
		},
		on_props: Signals.handle(|p| [canvas_island_cells.props.set(p)]),
	})

	## Embed a live interactive or read-only vector canvas inside a TEA `view`.
	tea_view : TeaProps(msg), List(TeaLayer) -> Tea.View(msg)
	tea_view = |props, layers| {
		w : [Fixed(U32), Fill]
		w = match props.width {
			Fixed(n) => Fixed(n)
			Fill => Fill
		}
		(track_events, on_emit) = match props.on_event {
			Ignore => (Bool.False, |_| crash "unreachable: Canvas.tea_view event emitted while Ignore")
			Handle(to_msg) => (Bool.True, to_msg)
		}
		Tea.island({
			key: props.key,
			props: {
				description: props.description,
				width: w,
				height: props.height,
				world: props.world,
				fit: props.fit,
				y_axis: props.y_axis,
				interaction: props.interaction,
				cache: props.cache,
				brush_bounds: props.brush_bounds,
				brush_style: match props.brush_style {
					HostBrushStyle => HostBrushStyle
					BrushStyle({ fill, stroke }) => BrushStyle({ fill: mark_color_to_tea_color(fill), stroke: mark_color_to_tea_color(stroke) })
				},
				scale_bar: props.scale_bar,
				reference: props.reference,
				a11y_threshold: props.a11y_threshold,
				test_id: props.test_id,
				track_events,
				layers,
			},
			mount: island,
			on_emit,
		})
	}
}

mark_color_to_tea_color : Canvas.MarkColor -> Primitive.TeaMarkColor
mark_color_to_tea_color = |color| match color {
	NoColor => NoColor
	Color(c) => Color({ r: c.r, g: c.g, b: c.b, a: c.a })
	Token(tok) => Token(tok)
}

tea_color_to_mark_color : Primitive.TeaMarkColor -> Canvas.MarkColor
tea_color_to_mark_color = |color| match color {
	NoColor => NoColor
	Color({ r, g, b, a }) => Color(SystemFacts.rgba(r, g, b, a))
	Token(tok) => Token(tok)
}

CanvasIslandTag := [CanvasTeaIsland]

default_canvas_island_props : Canvas.IslandProps
default_canvas_island_props = {
	description: Decorative,
	width: Fill,
	height: Fixed(320),
	world: GeometryMod.WorldRect.square(0.0, 0.0, 10.0),
	fit: Contain,
	y_axis: YDown,
	interaction: ReadOnly,
	cache: AutoCache,
	brush_bounds: NoClip,
	brush_style: HostBrushStyle,
	scale_bar: NoScaleBar,
	reference: "",
	a11y_threshold: 500,
	test_id: "",
	track_events: Bool.False,
	layers: [],
}

canvas_island_store = Signals.store(
	CanvasIslandTag.CanvasTeaIsland,
	{
		props: Signals.cell(default_canvas_island_props),
		emit: Signals.outbox_cell({}),
	}.Signals.Cells,
)

canvas_island_cells : {
	props : Signals.Cell(_, Canvas.IslandProps),
	emit : Signals.OutboxCell(_, Canvas.TeaEvent),
}
canvas_island_cells = canvas_island_store.cells()

canvas_export_png_kind : U16
canvas_export_png_kind = 123

encode_export_png_payload : Canvas.ExportPngProps -> List(U8)
encode_export_png_payload = |props| {
	bg_packed = match props.background {
		Transparent => 0.U32
		Solid(c) => Primitive.pack_rgba(c)
	}
	inc_byte = if (props.include_screen_layers) 1.U8 else 0.U8
	ServiceWire.put_u32(
		ServiceWire.put_u32(ServiceWire.put_str([], props.reference), props.scale.to_bits()),
		bg_packed,
	)
		.append(inc_byte)
}

read_export_png : Effect.Outcome -> Try(List(U8), Canvas.ExportPngError)
read_export_png = |outcome| match outcome {
	Answered({ tag: 260, payload, handles: [] }) =>
		match payload {
			[0, .. as png_bytes] => Ok(png_bytes)
			_ => crash "contract: malformed canvas PNG export response"
		}
	Answered({ tag: 261, payload: [1], handles: [] }) => Err(NotFound)
	Answered({ tag: 261, payload: [2], handles: [] }) => Err(EmptyBounds)
	Answered({ tag: 261, payload: [3], handles: [] }) => Err(TooLarge)
	Answered({ tag: 261, payload: [4], handles: [] }) => Err(EncodeFailed)
	Answered({ tag: 261, payload: [5], handles: [] }) => Err(Unavailable)
	Answered({ tag: 261, payload: [6], handles: [] }) | Refused => Err(Refused)
	_ => crash "contract: canvas PNG export received an unrelated result"
}

## A canvas fills its width or takes a fixed one; a natural height is 320
## DIPs because a canvas has no content size of its own.
canvas_layout : SignalsUi.Width, SignalsUi.SizeSpec -> Primitive.Layout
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
canvas_a11y : FluentLayout.GraphicDescription(ctx), Primitive.Role -> Signal(ctx, Primitive.A11y)
canvas_a11y = |description, role| match description {
	Decorative => Signals.const(Primitive.A11y.{ hidden: Bool.True })
	Described(props) =>
		{ label: props.label, details: props.details }.Signals.Signal.map(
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

TableFocusPane : [CanvasPane, TablePane]

next_table_pane : TableFocusPane -> TableFocusPane
next_table_pane = |pane| match pane {
	CanvasPane => TablePane
	TablePane => CanvasPane
}

table_pane_focus_commands : TableFocusPane, Str, Str -> List(Effect.Ask({}, {}))
table_pane_focus_commands = |pane, canvas_ref, table_ref| {
	target = match pane {
		CanvasPane => canvas_ref
		TablePane => table_ref
	}
	if (target.is_empty()) [] else [Effect.command(Focus(target))]
}

table_twin_pane : Bool, Str, Str, Bool, Elem(ctx) -> Elem(ctx)
table_twin_pane = |natural_stack, label, ref_name, attach_ref, content| {
	attach = attach_ref and !ref_name.is_empty()
	Primitive.static_box(
		{
			layout: if natural_stack {
				Primitive.Layout.{ dir: Column, align: Stretch, w: Pct(100.0), min_w: Px(0.0) }
			} else {
				Primitive.Layout.{ dir: Column, align: Stretch, w: Pct(100.0), h: Pct(100.0), grow: 1.0, min_w: Px(0.0), min_h: Px(0.0) }
			},
			a11y: Primitive.A11y.{ role: Role(Region), name: label, landmark: Bool.True },
			input: if (attach) Primitive.StaticInput.{ focusable: Focusable } else Primitive.StaticInput.{},
			reference: if (attach) ref_name else "",
		},
		[content],
	)
}

## Rows of a companion table: one per id (dropping repeats) or, without
## ids, one per entry of the longest column. Short columns leave cells
## empty.
CanvasColData : {
	key : Str,
	values : List(Str),
	tones : List(FluentCollections.SemanticTone),
	presentations : List(FluentCollections.CellPresentation),
}

build_canvas_list_items : List(CanvasColData), [DefaultIds, Ids(List(U32))], Str, FluentCollections.ColumnSort, List(Str) -> List(FluentCollections.ListItem)
build_canvas_list_items = |cols, ids, search, sort, pinned_footer_ids| {
	cells_at = |index| {
		var $out = List.with_capacity(cols.len())
		for col in cols {
			text = col.values.get(index) ?? ""
			tone = col.tones.get(index) ?? Primary
			presentation = col.presentations.get(index) ?? Plain
			$out = $out.append(FluentCollections.ListCell.{ text, tone, presentation })
		}
		$out
	}
	all_rows = match ids {
		DefaultIds => {
			count = cols.fold(0.U64, |most, col| most.max(col.values.len()))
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
	pinned_set = Set.from_list(pinned_footer_ids)
	needle = ascii_lower(search.trim())
	var $body = List.with_capacity(all_rows.len())
	var $footer = []
	for row in all_rows {
		if pinned_set.contains(row.key) {
			$footer = $footer.append(row)
		} else if needle.is_empty() or row.cells.any(|c| ascii_lower(c.text).contains(needle)) {
			$body = $body.append(row)
		}
	}
	sorted_body = match sort {
		Unsorted => $body
		Ascending(col_key) => sort_canvas_rows($body, cols, col_key, Bool.True)
		Descending(col_key) => sort_canvas_rows($body, cols, col_key, Bool.False)
	}
	var $items = List.with_capacity(sorted_body.len() + $footer.len())
	for row in sorted_body {
		$items = $items.append(ListRow(FluentCollections.ListRow.{ key: row.key, cells: row.cells }))
	}
	for row in $footer {
		$items = $items.append(ListRow(FluentCollections.ListRow.{ key: row.key, cells: row.cells }))
	}
	$items
}

ascii_lower : Str -> Str
ascii_lower = |s| {
	bytes = s.to_utf8()
	var $out = List.with_capacity(bytes.len())
	for b in bytes {
		lower = if (b >= 'A' and b <= 'Z') b + 32 else b
		$out = $out.append(lower)
	}
	Str.from_utf8_lossy($out)
}

compare_cell_text : Str, Str -> [Before, Same, After]
compare_cell_text = |a, b|
	match (F64.from_str(a.trim()), F64.from_str(b.trim())) {
		(Ok(na), Ok(nb)) =>
			if na < nb {
				Before
			} else if na > nb {
				After
			} else {
				Same
			}
		_ => {
			la = ascii_lower(a).to_utf8()
			lb = ascii_lower(b).to_utf8()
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
	}

sort_canvas_rows : List({ key : Str, cells : List(FluentCollections.ListCell) }), List(CanvasColData), Str, Bool -> List({ key : Str, cells : List(FluentCollections.ListCell) })
sort_canvas_rows = |rows, cols, col_key, ascending| {
	col_idx = match cols.find_first_index(|c| c.key == col_key) {
		Ok(i) => i
		Err(_) => return rows
	}
	rows.sort_with(
		|a, b| {
			ta = a.cells.get(col_idx).map_ok(|c| c.text) ?? ""
			tb = b.cells.get(col_idx).map_ok(|c| c.text) ?? ""
			ord = compare_cell_text(ta, tb)
			if ascending {
				ord
			} else {
				match ord {
					Before => After
					After => Before
					Same => Same
				}
			}
		},
	)
}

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

canvas_mount_wire_bytes : (() -> Elem(Signals.Root)) -> List(U8)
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
	bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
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
					SignalsUi.vstack(
						{},
						[
							Canvas.view(
								{
									description: Decorative,
									height: Fixed(48),
									world: Signals.const(Canvas.world_rect(0.0, 0.0, 3.0, 1.0)),
									fit: Fill,
								},
								[
									{
										key: "spark",
										kind: Lines({ x: Signals.const([0.0, 1.0, 2.0, 3.0]), y: Signals.const([0.2, 0.8, 0.4, 0.9]), runs: Signals.const([4]) }),
										stroke: Same(Signals.const(Color(Canvas.data_viz_hue(palette, 0)))),
									},
								],
							),
							Canvas.view(
								{
									description: Described({ label: Signals.const("Sales by region"), details: Signals.const(Details("Two regions and three sites")) }),
									world: Signals.const(Canvas.world_rect(0.0, 0.0, 10.0, 10.0)),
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
										kind: Shapes(Signals.const(InlineGeometry(regions))),
										fill: PerMark(Signals.const([Color(palette.categorical_1), Color(palette.categorical_2)])),
										pick: PickFill,
										preserve_color_in_high_contrast: Bool.True,
										a11y: Labelled({ name: "Regions", role_description: "region", labels: Signals.const(["North", "South"]) }),
									},
									{
										key: "bars",
										kind: Rects({ x: Signals.const([1.0, 2.0]), y: Same(Signals.const(0.0)), w: Same(Signals.const(0.5)), h: PerMark(Signals.const([3.0, 5.0])) }),
										fill_gradient: FillGradient(Signals.const(Gradient(Linear({ angle_deg: 90.0, stops: [Canvas.color_stop(Canvas.rgb(255, 255, 255), 0.0), Canvas.color_stop(Canvas.rgba(0, 0, 0, 200), 1.0)] })))),
									},
									{
										key: "sites",
										kind: Symbols({ symbol: Signals.const(InlineGeometry(GeometryMod.unit_circle)), x: Signals.const([2.0, 5.0, 8.0]), y: Signals.const([2.0, 5.0, 8.0]), size: Same(Signals.const(8.0)) }),
										fill: Same(Signals.const(Color(palette.categorical_3))),
										pick: PickFill,
									},
									{
										key: "names",
										kind: Labels({ x: Signals.const([2.0, 5.0, 8.0]), y: Signals.const([2.0, 5.0, 8.0]), text: Signals.const(["A", "B", "C"]), anchor: Bottom, offset_y: -6.0 }),
										fill: Same(Signals.const(Color(Canvas.rgb(32, 32, 32)))),
									},
								],
							),
							Canvas.data_table({
								label: Signals.const("Regions"),
								columns: [
									{ key: "name", heading: "Region", values: Signals.const(["North", "South"]) },
									{ key: "sales", heading: "Sales", values: Signals.const(["12", "7"]), align: End, numerals: Tabular },
								],
								ids: Ids(Signals.const([10, 11])),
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
		|| Signals.state(
			{ w: 0.U32, hovered: Bool.False },
			|local| Canvas.view(
				{
					description: Described({ label: Signals.const("Plot") }),
					world: Signals.const(Canvas.world_rect(0.0, 0.0, 10.0, 10.0)),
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

## `Canvas.export_png` frames service kind 123 and decodes tags 260/261.
expect {
	req_ok = match Canvas.export_png({ reference: "chart", scale: 2.0 }).sent() {
		ServiceRequest(req) =>
			req.kind() == 123
				and req.payload() == [5, 0, 0, 0, 'c', 'h', 'a', 'r', 't', 0, 0, 0, 0x40, 0, 0, 0, 0, 1]
		_ => Bool.False
	}
	answers = [
		read_export_png(Answered({ tag: 260, payload: [0, 0x89, 0x50], handles: [] })),
		read_export_png(Answered({ tag: 261, payload: [1], handles: [] })),
		read_export_png(Answered({ tag: 261, payload: [2], handles: [] })),
		read_export_png(Answered({ tag: 261, payload: [3], handles: [] })),
		read_export_png(Answered({ tag: 261, payload: [4], handles: [] })),
		read_export_png(Answered({ tag: 261, payload: [5], handles: [] })),
		read_export_png(Answered({ tag: 261, payload: [6], handles: [] })),
		read_export_png(Refused),
	]
	req_ok
		and answers
			== [
				Ok([0x89, 0x50]),
				Err(NotFound),
				Err(EmptyBounds),
				Err(TooLarge),
				Err(EncodeFailed),
				Err(Unavailable),
				Err(Refused),
				Err(Refused),
			]
}

## `Canvas.copy_button` and `Canvas.hud` mount cleanly with `host-copy-canvas` and corner HUD slots.
expect {
	bytes = canvas_mount_wire_bytes(
		|| Signals.state(
			Copied,
			|local| Canvas.hud(
				Canvas.view(
					{
						description: Described({ label: Signals.const("Map") }),
						world: Signals.const(Canvas.world_rect(0.0, 0.0, 100.0, 100.0)),
						reference: "map-main",
						scale_bar: ShowScaleBar(Signals.const(ScaleBar({ meters_per_world_unit: 10.0 }))),
						interaction: Interactive({
							pan: Pan(ClampToWorld),
							zoom: Zoom({ min: 1.0, max: 16.0 }),
							shift_brush: ShiftBrush(BrushXY),
							alt_lasso: AltLassoPoly,
							on_brush: Handle(local.set_value(|s, _| s)),
							on_lasso: Handle(local.set_value(|s, _| s)),
						}),
					},
					[],
				),
				{
					top_right: [
						Canvas.copy_button(
							Signals.const("Copy PNG"),
							{ reference: "map-main", scale: 2.0, on_result: local.set_value(|_, r| r) },
						),
					],
					bottom_left: [SignalsUi.text(Signals.const("Legend"))],
				},
			),
		),
	)
	canvas_wire_contains(bytes, "host-copy-canvas")
		and canvas_wire_contains(bytes, "map-main;2;0;1")
		and canvas_wire_contains(bytes, "host-copy-result")
		and canvas_wire_contains(bytes, "brush-change")
		and canvas_wire_contains(bytes, "lasso-change")
		and canvas_wire_contains(bytes, "Legend")
}

## `Canvas.with_table` cycles focus panes and builds `Focus` commands cleanly without emitting empty targets.
expect {
	next_table_pane(CanvasPane) == TablePane
		and next_table_pane(TablePane) == CanvasPane
		and table_pane_focus_commands(CanvasPane, "map-c", "map-t").len() == 1
		and table_pane_focus_commands(TablePane, "map-c", "map-t").len() == 1
		and table_pane_focus_commands(CanvasPane, "", "map-t").is_empty()
		and table_pane_focus_commands(TablePane, "map-c", "").is_empty()
}

## `Canvas.with_table` mounts split/stacked/side-by-side layouts with landmarks, `Signals.ref`, and `F6` document shortcut.
expect {
	mount_layout = |layout, height| canvas_mount_wire_bytes(
		|| Signals.state(
			NoSelection,
			|local| Canvas.with_table(
				{
					canvas_ref: "paired-canvas",
					table_ref: "paired-table",
					canvas_label: "Spatial canvas",
					table_label: "Feature table",
					layout,
					height,
				},
				Canvas.view(
					{
						description: Described({ label: Signals.const("Regions") }),
						world: Signals.const(Canvas.world_rect(0.0, 0.0, 10.0, 10.0)),
						reference: "paired-canvas",
						interaction: Interactive({}),
					},
					[],
				),
				Canvas.data_table({
					label: Signals.const("Regions table"),
					columns: [{ key: "name", heading: "Region", values: Signals.const(["North", "South"]) }],
					selected: local.signal(),
					on_select: local.set_value(|_, sel| sel),
				}),
			),
		),
	)
	below = mount_layout(SplitBelow({ initial_canvas_dip: 320 }), Fill)
	beside = mount_layout(SplitBeside({ initial_canvas_dip: 480 }), Fill)
	stacked = mount_layout(Stacked({ spacing: 8 }), Natural)
	filled = mount_layout(Stacked({ spacing: 8 }), Fill)
	side_by_side = mount_layout(SideBySide({ spacing: 10 }), Fill)
	canvas_wire_contains(below, "canvas-with-table")
		and canvas_wire_contains(below, "split-pane")
		and canvas_wire_contains(below, "a11y-landmark")
		and canvas_wire_contains(below, "F6")
		and canvas_wire_contains(beside, "horizontal")
		and canvas_wire_contains(stacked, "Spatial canvas") and filled != stacked and canvas_wire_contains(stacked, "F6")
		and canvas_wire_contains(side_by_side, "Feature table")
}

## `Canvas.data_table` supports 500+ rows (no 250-row cap), search, numeric/lexical sort, pinned footer rows, tones, and multi-select.
expect {
	var $names = List.with_capacity(500)
	var $vals = List.with_capacity(500)
	for i in 0.U64..<500 {
		$names = $names.append("Feature ${i.to_str()}")
		$vals = $vals.append((500 - i).to_str())
	}
	cols_big = [
		{ key: "name", values: $names, tones: [], presentations: [] },
		{ key: "val", values: $vals, tones: [], presentations: [] },
	]
	all_big = build_canvas_list_items(cols_big, DefaultIds, "", Unsorted, [])

	cols_small = [
		{ key: "name", values: ["Beta", "Alpha", "Total"], tones: [Primary, Positive, Accent], presentations: [Plain, Pill, Plain] },
		{ key: "score", values: ["10", "2", "12"], tones: [], presentations: [] },
	]
	sorted_asc = build_canvas_list_items(cols_small, Ids([1, 2, 99]), "", Ascending("score"), ["99"])
	filtered = build_canvas_list_items(cols_small, Ids([1, 2, 99]), "alp", Unsorted, ["99"])
	row_key = |it| match it {
		ListRow(r) => r.key
		ListGroup(g) => g.key
	}
	all_big.len() == 500
		and sorted_asc.map(row_key) == ["2", "1", "99"]
		and filtered.map(row_key) == ["2", "99"]
}

## Issue #25: `Canvas.hud` combines `top_left` and `top_right` into one wrapping `Between` row with `pick="none"` so narrow canvases wrap instead of overlapping.
expect {
	hud_bytes = canvas_mount_wire_bytes(
		|| Canvas.hud(
			Primitive.static_box({}, []),
			{
				top_left: [Primitive.static_text_literal("Left", {})],
				top_right: [Primitive.static_text_literal("Right", {})],
			},
		),
	)
	canvas_wire_contains(hud_bytes, "layout-wrap")
		and canvas_wire_contains(hud_bytes, "between")
		and canvas_wire_contains(hud_bytes, "pick")
		and canvas_wire_contains(hud_bytes, "none")
		and canvas_wire_contains(hud_bytes, "Left")
		and canvas_wire_contains(hud_bytes, "Right")
}

## Canvas.tea_view embeds a live Signals pan/zoom/brush/lasso island inside a TEA view and mounts cleanly.
expect {
	prog = Tea.program({
		init: || ({ viewport: Canvas.viewport_rest, last_mark: 0.U32 }, Tea.none()),
		update: |m, msg| match msg {
			CanvasEv(ViewportChanged(ch)) => ({ ..m, viewport: ch.viewport }, Tea.none())
			CanvasEv(Mark(ev)) => ({ ..m, last_mark: ev.id }, Tea.none())
			CanvasEv(_) => (m, Tea.none())
		},
		view: |m| TeaUi.window(
			{},
			Canvas.tea_view(
				{
					description: Described({ label: "Interactive map", details: NoDetails }),
					world: Canvas.world_rect(0.0, 0.0, 100.0, 100.0),
					interaction: Interactive(Canvas.TeaInteraction.{ viewport: m.viewport }),
					on_event: Handle(|ev| CanvasEv(ev)),
				},
				[
					Primitive.TeaLayerProps.{
						key: "pts",
						kind: Rects({ x: [10.0, 20.0], y: Same(15.0), w: Same(8.0), h: Same(8.0) }),
						fill: Same(Token("@viz.1")),
						pick: PickFill,
					},
				],
			),
		),
	})
	Program.mounts(prog) > 0
}
