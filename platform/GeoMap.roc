import engine.EngineHost
import Canvas
import Engine exposing [Elem, HandlerOf, Signal]
import FluentTokens
import Geometry
import Primitive
import SystemFacts
import Ui

## Data-agnostic thematic geographic map widget with WCAG 2.2 / CVD-verified
## palettes, declarative spatial layers, HUD chrome, and companion table twin.
##
## **When to use:** Rendering interactive choropleths, proportional symbols,
## origin-destination flow corridors, categorical coverage layers, or
## world-anchored raster underlays paired with an accessible data table.
## **Where to start:** Pass projected `Canvas.GeometrySource` layers and
## viewport state to `GeoMap.map`, verify custom color ramps with
## `GeoMap.audit_palette`, and pair a `SplitTableTwin` for `F6` / `Enter`-to-zoom.
GeoMap := [].{

	# --- Core Entry Point & Top-Level Props ---

	## Stage of a `Shift+drag` world-space rectangular selection gesture.
	RectSelection : [
		RectBegin(Geometry.WorldRect),
		RectUpdate(Geometry.WorldRect),
		RectEnd(Geometry.WorldRect),
		RectCancel,
	]

	## Stage of an `Alt+drag` world-space freehand polygon lasso gesture.
	LassoSelection : [
		LassoBegin(List(Canvas.LassoPoint)),
		LassoUpdate(List(Canvas.LassoPoint)),
		LassoEnd(List(Canvas.LassoPoint)),
		LassoCancel,
	]

	## Handlers and vertex-thinning step for `Shift+drag` rect and `Alt+drag` lasso selection.
	RectAndLassoProps(ctx) := {
		on_rect : HandlerOf(ctx, RectSelection),
		on_lasso : HandlerOf(ctx, LassoSelection),
		lasso_step_dip : F32 ?? 4.0,
	}

	## Spatial selection gesture policy for `GeoMap.map`.
	SelectionGestures(ctx) : [
		ClickOnly,
		RectAndLasso(RectAndLassoProps(ctx)),
	]

	## Floating Fluent 2 Acrylic tooltip anchored to a live coordinate rectangle.
	AnchoredTooltipProps(ctx) := {
		anchor : Signal(ctx, [NoAnchor, Anchor(Ui.AnchorRect)]),
		content : Elem(ctx),
		placement : Ui.OverlayPlacement ?? Top,
		gap_dip : U32 ?? 8,
	}

	## Optional hover tooltip overlay mounted alongside the map canvas.
	HoverTooltip(ctx) : [
		NoTooltip,
		AnchoredTooltip(AnchoredTooltipProps(ctx)),
	]

	## Scale bar display policy, forwarded to `Canvas.ScaleBarConfig` and updated
	## by the host during pan and zoom without a Roc turn.
	ScaleBarConfig : Canvas.ScaleBarConfig

	## Named camera preset rendered as a jump chip in the top-left HUD slot.
	JumpPreset := {
		id : Str,
		label : Str,
		bounds : Geometry.WorldRect,
		tooltip : Str ?? "",
	}.{
		is_eq : _
	}

	## Arrangement of a synchronized Companion Table Twin relative to the map canvas.
	TableOrientation : [BelowCanvas, BesideCanvas, StackedBelow, StackedBeside]

	## Synchronized 1:1 companion data table configuration (`F6` focus cycling + `Enter`-to-zoom).
	SplitTableTwinProps(ctx) := {
		orientation : TableOrientation ?? BelowCanvas,
		initial_map_dip : U32 ?? 360,
		min_map_dip : U32 ?? 160,
		min_table_dip : U32 ?? 140,
		table : Canvas.DataTableProps(ctx),
		table_ref : Str ?? "",
		feature_bounds : Signal(ctx, Dict(Str, Geometry.WorldRect)) ?? Engine.const(Dict.empty()),
		on_zoom_to_feature : [NoHandler, Handle(HandlerOf(ctx, Geometry.WorldRect))] ?? NoHandler,
	}

	## Optional synchronized 1:1 Companion Table Twin (`Canvas.with_table`).
	TableTwin(ctx) : [
		NoTableTwin,
		SplitTableTwin(SplitTableTwinProps(ctx)),
	]

	## Top-level configuration for `GeoMap.map`.
	MapProps(ctx) := {
		description : Ui.GraphicDescription(ctx),
		world : Signal(ctx, Geometry.WorldRect),
		width : Ui.Width ?? Fill,
		height : Ui.SizeSpec ?? Fill,
		fit : Canvas.Fit ?? Contain,
		y_axis : Canvas.YAxis ?? YUp,
		viewport : Signal(ctx, Canvas.Viewport),
		on_viewport : HandlerOf(ctx, Try(Canvas.ViewportChange, Canvas.ViewportDecodeError)),
		on_canvas_size : [NoHandler, Handle(HandlerOf(ctx, Canvas.Size))] ?? NoHandler,
		zoom_range : { min : F32, max : F32 } ?? { min: 1.0, max: 256.0 },
		wheel : Canvas.WheelMode ?? CtrlWheelZooms,
		motion : Canvas.ViewportMotion ?? Animate({ duration_ms: 200, ease: EaseOut }),
		layers : List(MapLayer(ctx)),
		selection_gestures : SelectionGestures(ctx) ?? ClickOnly,
		on_mark : [NoHandler, Handle(HandlerOf(ctx, Try(Canvas.MarkEvent, Canvas.MarkDecodeError)))] ?? NoHandler,
		selection_count : Signal(ctx, U64) ?? Engine.const(0),
		on_clear_selection : [NoHandler, Handle(HandlerOf(ctx, {}))] ?? NoHandler,
		high_contrast : Signal(ctx, Bool) ?? Engine.const(Bool.False),
		jumps : List(JumpPreset) ?? [],
		on_jump : [NoHandler, Handle(HandlerOf(ctx, Geometry.WorldRect))] ?? NoHandler,
		show_zoom_controls : Bool ?? Bool.True,
		scale_bar : ScaleBarConfig ?? NoScaleBar,
		legend : Signal(ctx, [NoLegend, Legend(LegendSpec)]) ?? Engine.const(NoLegend),
		attribution : Str ?? "",
		on_attribution_press : [NoHandler, Handle(HandlerOf(ctx, {}))] ?? NoHandler,
		hover_tooltip : HoverTooltip(ctx) ?? NoTooltip,
		table_twin : TableTwin(ctx) ?? NoTableTwin,
		reference : Str ?? "",
		a11y_threshold : U32 ?? 500,
		test_id : Str ?? "",
	}

	## Render an interactive Fluent 2 thematic geographic map combining
	## `Canvas.view`, `Canvas.hud` (jump chips, active selection count chip,
	## zoom and reset controls, corner legend, and attribution), a host-painted
	## `scale_bar`, an optional `Ui.anchored_tooltip`, and an optional
	## `Canvas.with_table` twin.
	map : MapProps(ctx) -> Elem(ctx)
		where [ctx.outside_rows : () -> Engine.OutsideRows(ctx)]
	map = |props| {
		compiled_layers = GeoMap.compile_layers(props.layers, props.viewport, props.high_contrast)
		has_twin = match props.table_twin {
			NoTableTwin => Bool.False
			SplitTableTwin(_) => Bool.True
		}
		effective_canvas_ref =
			if !props.reference.is_empty() {
				props.reference
			} else if has_twin {
				"geomap-canvas"
			} else {
				""
			}
		(shift_brush, alt_lasso, lasso_step_dip, on_brush, on_lasso) = match props.selection_gestures {
			ClickOnly => (NoShiftBrush, NoAltLasso, 4.0.F32, NoHandler, NoHandler)
			RectAndLasso(cfg) => (
				ShiftBrush(BrushXY),
				AltLassoPoly,
				cfg.lasso_step_dip,
				Handle(
					cfg.on_rect.from_payload_by(
						Engine.const({}),
						|_, ev| map_rect_selection(ev),
					),
				),
				Handle(
					cfg.on_lasso.from_payload_by(
						Engine.const({}),
						|_, ev| map_lasso_selection(ev),
					),
				),
			)
		}
		canvas_height = match props.table_twin {
			NoTableTwin => props.height
			SplitTableTwin(_) => Fill
		}
		effective_scale_bar = match props.scale_bar {
			NoScaleBar => NoScaleBar
			ScaleBar(sb) =>
				if !props.attribution.is_empty() and sb.anchor == BottomRight and sb.margin_y < 50.0 {
					ScaleBar(
						Primitive.ScaleBarSpec.{
							meters_per_world_unit: sb.meters_per_world_unit,
							units: sb.units,
							anchor: sb.anchor,
							margin_x: sb.margin_x,
							margin_y: sb.margin_y + 38.0,
							max_width_dip: sb.max_width_dip,
						},
					)
				} else {
					ScaleBar(sb)
				}
		}
		canvas_elem = Canvas.view(
			{
				description: props.description,
				width: props.width,
				height: canvas_height,
				world: props.world,
				fit: props.fit,
				y_axis: props.y_axis,
				scale_bar: ShowScaleBar(Engine.const(effective_scale_bar)),
				reference: effective_canvas_ref,
				a11y_threshold: props.a11y_threshold,
				test_id: props.test_id,
				on_size: props.on_canvas_size,
				interaction: Interactive({
					viewport: props.viewport,
					on_viewport: Handle(props.on_viewport),
					motion: props.motion,
					zoom: Zoom(props.zoom_range),
					pan: Pan(ClampToWorld),
					wheel: props.wheel,
					inertia: Bool.True,
					shift_brush,
					alt_lasso,
					lasso_step_dip,
					on_brush,
					on_lasso,
					on_mark: props.on_mark,
				}),
			},
			compiled_layers,
		)
		water_backdrop = Primitive.static_box(
			{
				layout: map_backdrop_layout(canvas_height),
				paint: Primitive.Paint.{ fill_token: "@map.water", clip: Bool.True },
			},
			[canvas_elem],
		)
		top_left = build_top_left_hud(props.jumps, props.on_jump, props.selection_count, props.on_clear_selection)
		top_right = if props.show_zoom_controls {
			[build_zoom_controls(props.viewport, props.zoom_range, props.on_viewport)]
		} else {
			[]
		}
		bottom_left = [build_legend_hud(props.legend)]
		bottom_right = build_attribution_hud(props.attribution, props.on_attribution_press)
		hud_map = Canvas.hud(
			water_backdrop,
			{
				top_left,
				top_right,
				bottom_left,
				bottom_right,
			},
		)
		map_with_tooltip = match props.hover_tooltip {
			NoTooltip => hud_map
			AnchoredTooltip(tip) => {
				open = tip.anchor.map(
					|state| match state {
						NoAnchor => Bool.False
						Anchor(_) => Bool.True
					},
				)
				anchor_rect = tip.anchor.map(
					|state| match state {
						NoAnchor => Ui.AnchorRect.{ x: 0.0, y: 0.0 }
						Anchor(rect) => rect
					},
				)
				tooltip_elem = Ui.anchored_tooltip(
					{
						open,
						anchor: anchor_rect,
						placement: tip.placement,
						gap_dip: tip.gap_dip,
					},
					tip.content,
				)
				Primitive.static_box(
					{
						layout: map_backdrop_layout(canvas_height),
					},
					[hud_map, tooltip_elem],
				)
			}
		}
		match props.table_twin {
			NoTableTwin => map_with_tooltip
			SplitTableTwin(twin) => {
				table_ref = if (twin.table_ref.is_empty()) "${effective_canvas_ref}-table" else twin.table_ref
				zoom_handler = match twin.on_zoom_to_feature {
					Handle(h) => Handle(h)
					NoHandler => props.on_jump
				}
				wired_table = wire_table_activate(twin.table, twin.feature_bounds, props.world, zoom_handler)
				with_table_layout = match twin.orientation {
					BelowCanvas =>
						SplitBelow(
							Canvas.SplitTableConfig.{
								initial_canvas_dip: twin.initial_map_dip,
								min_canvas_dip: twin.min_map_dip,
								min_table_dip: twin.min_table_dip,
							},
						)
					BesideCanvas =>
						SplitBeside(
							Canvas.SplitTableConfig.{
								initial_canvas_dip: twin.initial_map_dip,
								min_canvas_dip: twin.min_map_dip,
								min_table_dip: twin.min_table_dip,
							},
						)
					StackedBelow => Stacked(Canvas.StackTableConfig.{ spacing: 10 })
					StackedBeside => SideBySide(Canvas.StackTableConfig.{ spacing: 10 })
				}
				Canvas.with_table(
					{
						canvas_ref: effective_canvas_ref,
						table_ref,
						attach_canvas_ref: Bool.False,
						attach_table_ref: Bool.True,
						canvas_label: "Map canvas",
						table_label: "Map data table",
						layout: with_table_layout,
						height: props.height,
					},
					map_with_tooltip,
					Canvas.data_table(wired_table),
				)
			}
		}
	}

	# --- Accessible Color & Contrast System (WCAG 2.2 SC 1.4.11 + Machado 2009 CVD + CIEDE2000) ---

	## Built-in color-vision-deficiency-safe and WCAG 2.2 SC 1.4.11 verified
	## cartographic palettes.
	PaletteSpec : [
		ViridisLight,
		ViridisDark,
		PuOr5,
		PuOr7,
		OkabeIto,
		CategoricalTokens,
		Custom(List(Canvas.Rgba)),
	]

	## Color vision deficiency simulation model (Machado, Oliveira & Fernandes 2009, severity 1.0).
	CvdKind : [Deuteranopia, Protanopia, Tritanopia]

	## Result of auditing a palette against a canvas background for WCAG 2.2 SC 1.4.11
	## contrast (`>= 3.0`) and pairwise CIEDE2000 distinguishability across normal
	## vision and protanopia, deuteranopia, and tritanopia.
	PaletteAudit := {
		min_contrast : F64,
		min_de_normal : F64,
		min_de_protan : F64,
		min_de_deutan : F64,
		min_de_tritan : F64,
		passes : Bool,
	}.{
		is_eq : _
	}

	## Default Light theme `@map.water` canvas background (`#F4F7FBFF`).
	light_canvas_bg : Canvas.Rgba
	light_canvas_bg = Canvas.rgb(0xF4, 0xF7, 0xFB)

	## Default Dark theme `@map.water` canvas background (`#141923FF`).
	dark_canvas_bg : Canvas.Rgba
	dark_canvas_bg = Canvas.rgb(0x14, 0x19, 0x23)

	## Windows High Contrast / Forced Colors outline-width fallback terciles in DIP.
	high_contrast_stroke_widths : List(F32)
	high_contrast_stroke_widths = [1.0, 2.0, 3.0]

	## Resolve concrete RGBA swatches for a [PaletteSpec].
	## `CategoricalTokens` resolves to the light-scheme `@viz.1`..`@viz.8` defaults
	## for inspection and auditing; use `palette_mark_colors` for host-resolved
	## token binding.
	palette_colors : PaletteSpec -> List(Canvas.Rgba)
	palette_colors = |spec| match spec {
		ViridisLight => viridis_light_palette
		ViridisDark => viridis_dark_palette
		PuOr5 => puor5_palette
		PuOr7 => puor7_palette
		OkabeIto => okabe_ito_palette
		CategoricalTokens => FluentTokens.categorical_hues(FluentTokens.default_light.data_viz)
		Custom(colors) => colors
	}

	## Resolve [Canvas.MarkColor] swatches for a [PaletteSpec]. `CategoricalTokens`
	## emits host-resolved `"@viz.1"`..`"@viz.8"` tokens that re-theme without a
	## Roc turn.
	palette_mark_colors : PaletteSpec -> List(Canvas.MarkColor)
	palette_mark_colors = |spec| match spec {
		CategoricalTokens => [
			Token("@viz.1"),
			Token("@viz.2"),
			Token("@viz.3"),
			Token("@viz.4"),
			Token("@viz.5"),
			Token("@viz.6"),
			Token("@viz.7"),
			Token("@viz.8"),
		]
		other => GeoMap.palette_colors(other).map(|c| Color(c))
	}

	## WCAG 2.2 relative luminance contrast ratio (`1.0`..`21.0`) between two colors,
	## alpha-compositing translucent foregrounds over `background`.
	contrast_ratio : Canvas.Rgba, Canvas.Rgba -> F64
	contrast_ratio = |fg, bg| FluentTokens.contrast_on(fg, bg)

	## Simulate full dichromatic color vision deficiency (Machado, Oliveira & Fernandes 2009)
	## in linear sRGB space and return the simulated sRGB color.
	simulate_cvd : CvdKind, Canvas.Rgba -> Canvas.Rgba
	simulate_cvd = |kind, color| {
		r = srgb_to_linear(color.r)
		g = srgb_to_linear(color.g)
		b = srgb_to_linear(color.b)
		(sr, sg, sb) = match kind {
			Protanopia => (
				0.152286 * r + 1.052583 * g - 0.204868 * b,
				0.114503 * r + 0.786281 * g + 0.099216 * b,
				-0.003882 * r - 0.048116 * g + 1.051998 * b,
			)
			Deuteranopia => (
				0.367322 * r + 0.860646 * g - 0.227968 * b,
				0.280085 * r + 0.672501 * g + 0.047413 * b,
				-0.011820 * r + 0.042940 * g + 0.968881 * b,
			)
			Tritanopia => (
				1.255528 * r - 0.076749 * g - 0.178779 * b,
				-0.078411 * r + 0.930809 * g + 0.147602 * b,
				0.004733 * r + 0.691367 * g + 0.303900 * b,
			)
		}
		SystemFacts.Rgba.{
			r: linear_to_srgb(sr),
			g: linear_to_srgb(sg),
			b: linear_to_srgb(sb),
			a: color.a,
		}
	}

	## Exact CIEDE2000 perceptual color difference (`DeltaE_00`, Sharma et al. 2005,
	## `kL = kC = kH = 1.0`) between two opaque sRGB colors under D65 white.
	ciede2000 : Canvas.Rgba, Canvas.Rgba -> F64
	ciede2000 = |c1, c2| ciede2000_lab(rgb_to_lab(c1), rgb_to_lab(c2))

	## Audit a color palette against `background` for WCAG 2.2 SC 1.4.11 non-text
	## contrast (`>= 3.0`) and pairwise CIEDE2000 `>= min_delta_e` (typically `10.0`)
	## under normal vision and Machado (2009) protanopia, deuteranopia, and tritanopia.
	audit_palette : List(Canvas.Rgba), Canvas.Rgba, F64 -> PaletteAudit
	audit_palette = |colors, background, min_delta_e| {
		if colors.len() < 2 or !min_delta_e.is_finite() or min_delta_e <= 0.0 {
			return PaletteAudit.{
				min_contrast: 0.0,
				min_de_normal: 0.0,
				min_de_protan: 0.0,
				min_de_deutan: 0.0,
				min_de_tritan: 0.0,
				passes: Bool.False,
			}
		}
		composited = colors.map(|c| FluentTokens.blend_over(c, background))
		var $min_cr = 22.0.F64
		for c in composited {
			cr = FluentTokens.contrast_ratio(c, background)
			if cr < $min_cr {
				$min_cr = cr
			}
		}
		min_de_normal = min_pairwise_de(composited)
		min_de_protan = min_pairwise_de(composited.map(|c| GeoMap.simulate_cvd(Protanopia, c)))
		min_de_deutan = min_pairwise_de(composited.map(|c| GeoMap.simulate_cvd(Deuteranopia, c)))
		min_de_tritan = min_pairwise_de(composited.map(|c| GeoMap.simulate_cvd(Tritanopia, c)))
		passes =
			$min_cr >= 3.0
				and min_de_normal >= min_delta_e
				and min_de_protan >= min_delta_e
				and min_de_deutan >= min_delta_e
				and min_de_tritan >= min_delta_e
		PaletteAudit.{
			min_contrast: $min_cr,
			min_de_normal,
			min_de_protan,
			min_de_deutan,
			min_de_tritan,
			passes,
		}
	}

	## Map classified bin indices (`0..bin_count-1`) onto Windows High Contrast
	## outline-width terciles (`1.0`, `2.0`, `3.0` DIP); missing/insufficient values
	## receive `1.0` DIP.
	tercile_stroke_widths : List(Try(U32, [Missing, Insufficient])), U32 -> List(F32)
	tercile_stroke_widths = |bins, bin_count| {
		denom = if (bin_count == 0) 1.U32 else bin_count
		bins.map(
			|entry| match entry {
				Err(_) => 1.0
				Ok(idx) => {
					tercile = ((idx.to_u64() * 3) // denom.to_u64()).min(2)
					GeoMap.high_contrast_stroke_widths.get(tercile) ?? 1.0
				}
			},
		)
	}

	# --- Classification & Spatial Helpers ---

	## Classification method for mapping numeric or categorical data into palette bins.
	ClassifyMode : [
		EqualInterval(U8),
		Quantile(U8),
		NaturalBreaks(U8),
		CustomBreaks(List(F64)),
		Categorical,
	]

	## One classified bin's value interval and swatch color for map legends.
	ClassStop := {
		index : U32,
		min : F64,
		max : F64,
		color : Canvas.MarkColor,
	}.{
		is_eq : _
	}

	## Classified bin indices, per-mark `Canvas.MarkColor`s, cutpoints, and legend stops.
	Classification := {
		breaks : List(F64),
		bin_indices : List(Try(U32, [Missing, Insufficient])),
		colors : List(Canvas.MarkColor),
		stops : List(ClassStop),
	}.{
		is_eq : _
	}

	## Classify a nullable value column (`Ok(F64)` or `Err(Missing | Insufficient)`)
	## into bin indices, per-mark colors, cutpoints, and legend [ClassStop]s.
	classify : List(Try(F64, [Missing, Insufficient])), ClassifyMode, PaletteSpec -> Classification
	classify = |values, mode, palette| {
		swatches = GeoMap.palette_mark_colors(palette)
		if swatches.is_empty() or values.is_empty() {
			return Classification.{
				breaks: [],
				bin_indices: values.map(
					|v| match v {
						Ok(_) => Err(Missing)
						Err(e) => Err(e)
					},
				),
				colors: values.map(|_| Token("@map.land")),
				stops: [],
			}
		}
		match mode {
			Categorical => classify_categorical(values, swatches)
			EqualInterval(k) => classify_numeric(values, EqualInterval(k), swatches)
			Quantile(k) => classify_numeric(values, Quantile(k), swatches)
			NaturalBreaks(k) => classify_numeric(values, NaturalBreaks(k), swatches)
			CustomBreaks(custom) => classify_numeric(values, CustomBreaks(custom), swatches)
		}
	}

	## Convenience wrapper around [GeoMap.classify] for complete `List(F64)` columns.
	## Non-finite values are treated as `Err(Missing)`.
	classify_values : List(F64), ClassifyMode, PaletteSpec -> Classification
	classify_values = |values, mode, palette|
		GeoMap.classify(
			values.map(|v| if (v.is_finite()) Ok(v) else Err(Missing)),
			mode,
			palette,
		)

	## Outline dash pattern used as a redundant non-color visual cue (matching
	## [GeoMap.dash_palette]).
	DashStyle : [Solid, Dashed, Dotted, DashDot]

	## Layer dash palette matching [DashStyle] indices `0..=3`.
	dash_palette : List(List(F32))
	dash_palette = [
		[],
		[6.0, 4.0],
		[2.0, 3.0],
		[8.0, 3.0, 2.0, 3.0],
	]

	## Palette index (`0..=3`) for a [DashStyle] in [GeoMap.dash_palette].
	dash_style_index : DashStyle -> U32
	dash_style_index = |style| match style {
		Solid => 0
		Dashed => 1
		Dotted => 2
		DashDot => 3
	}

	## Compute exact area-proportional symbol diameters (`2 * r_max * sqrt(v / v_max)`,
	## no Flannery distortion), clamping positive values to `[2 * min_radius, 2 * max_radius]`
	## and mapping non-positive or non-finite values to `0.0`.
	proportional_diameters : List(F64), F32, F32 -> List(F32)
	proportional_diameters = |values, min_radius_dip, max_radius_dip| {
		max_r = max_radius_dip.to_f64().max(1.0)
		min_r = min_radius_dip.to_f64().max(0.0).min(max_r)
		var $v_max = 0.0.F64
		for v in values {
			if v.is_finite() and v > $v_max {
				$v_max = v
			}
		}
		if $v_max <= 0.0 {
			return values.map(|_| 0.0.F32)
		}
		values.map(
			|v|
				if !v.is_finite() or v <= 0.0 {
					0.0.F32
				} else {
					r = (max_r * (v / $v_max).sqrt()).max(min_r).min(max_r)
					(2.0 * r).to_f32_wrap()
				},
		)
	}

	## Draw order sorting indices by descending value so larger symbols paint first
	## (in back) and smaller symbols sit cleanly on top without occlusion.
	descending_draw_order : List(F64) -> Canvas.MarkOrder
	descending_draw_order = |values| {
		if values.len() <= 1 {
			return NaturalOrder
		}
		indexed = values.map_with_index(|v, idx| { idx: idx.to_u32_wrap(), val: if (v.is_finite()) v else -1.0e300 })
		sorted = sort_indexed_desc(indexed)
		DrawOrder(sorted.map(|entry| entry.idx))
	}

	## One origin-destination flow corridor for `MapLayer.FlowLines`.
	FlowRecord := {
		id : U32,
		x0 : F32,
		y0 : F32,
		x1 : F32,
		y1 : F32,
		value : F64,
		dash : DashStyle ?? Solid,
	}.{
		is_eq : _
	}

	## Parameters controlling quadratic Bézier arc curvature, sampling, and width scaling.
	FlowArcConfig := {
		curve_offset_ratio : F32 ?? 0.2,
		segments : U32 ?? 16,
		width_range_dip : (F32, F32) ?? (1.2, 12.0),
	}.{
		is_eq : _
	}

	## Flattened polyline & arrowhead columns emitted by [GeoMap.build_flow_arcs].
	FlowGeometry := {
		x : List(F32),
		y : List(F32),
		runs : List(U32),
		ids : List(U32),
		widths : List(F32),
		dash_indices : List(U32),
		arrow_x : List(F32),
		arrow_y : List(F32),
		arrow_rotations : List(F32),
	}.{
		is_eq : _
	}

	## Build curved quadratic Bézier origin-destination polylines with clockwise chord
	## offset (separating `A -> B` from `B -> A`), per-flow stroke widths, dash indices,
	## and terminal arrowhead positions/angles.
	build_flow_arcs : List(FlowRecord), FlowArcConfig -> FlowGeometry
	build_flow_arcs = |flows, cfg| {
		if flows.is_empty() {
			return FlowGeometry.{
				x: [],
				y: [],
				runs: [],
				ids: [],
				widths: [],
				dash_indices: [],
				arrow_x: [],
				arrow_y: [],
				arrow_rotations: [],
			}
		}
		segs = cfg.segments.max(2).min(64)
		ratio = cfg.curve_offset_ratio.to_f64()
		(min_w_raw, max_w_raw) = cfg.width_range_dip
		min_w = min_w_raw.to_f64().max(0.25)
		max_w = max_w_raw.to_f64().max(min_w)
		var $v_max = 0.0.F64
		for flow in flows {
			if flow.value.is_finite() and flow.value > $v_max {
				$v_max = flow.value
			}
		}
		points_per_flow = segs.to_u64() + 1
		var $xs = List.with_capacity(flows.len() * points_per_flow)
		var $ys = List.with_capacity(flows.len() * points_per_flow)
		var $runs = List.with_capacity(flows.len())
		var $ids = List.with_capacity(flows.len())
		var $widths = List.with_capacity(flows.len())
		var $dashes = List.with_capacity(flows.len())
		var $ax = List.with_capacity(flows.len())
		var $ay = List.with_capacity(flows.len())
		var $arot = List.with_capacity(flows.len())
		var $cursor = 0.U32
		for flow in flows {
			x0 = flow.x0.to_f64()
			y0 = flow.y0.to_f64()
			x1 = flow.x1.to_f64()
			y1 = flow.y1.to_f64()
			dx = x1 - x0
			dy = y1 - y0
			# Clockwise perpendicular offset in YUp separates A -> B from B -> A.
			cx = (x0 + x1) * 0.5 + dy * ratio
			cy = (y0 + y1) * 0.5 - dx * ratio
			var $step = 0.U32
			while $step <= segs {
				t = $step.to_f64() / segs.to_f64()
				omt = 1.0 - t
				px = omt * omt * x0 + 2.0 * omt * t * cx + t * t * x1
				py = omt * omt * y0 + 2.0 * omt * t * cy + t * t * y1
				$xs = $xs.append(px.to_f32_wrap())
				$ys = $ys.append(py.to_f32_wrap())
				$step = $step + 1
			}
			$cursor = $cursor + segs + 1
			$runs = $runs.append($cursor)
			$ids = $ids.append(flow.id)
			w =
				if $v_max <= 0.0 or !flow.value.is_finite() or flow.value <= 0.0 {
					min_w
				} else {
					min_w + (max_w - min_w) * (flow.value / $v_max).sqrt()
				}
			$widths = $widths.append(w.to_f32_wrap())
			$dashes = $dashes.append(GeoMap.dash_style_index(flow.dash))
			# Place arrowhead at t = 0.88 along the arc so it stays legible near destination symbols.
			ta = 0.88
			omta = 1.0 - ta
			apx = omta * omta * x0 + 2.0 * omta * ta * cx + ta * ta * x1
			apy = omta * omta * y0 + 2.0 * omta * ta * cy + ta * ta * y1
			# Tangent derivative B'(t) = 2(1-t)(C - P0) + 2t(P1 - C).
			tx = 2.0 * omta * (cx - x0) + 2.0 * ta * (x1 - cx)
			ty = 2.0 * omta * (cy - y0) + 2.0 * ta * (y1 - cy)
			angle = if (tx == 0.0 and ty == 0.0) 0.0 else F64.atan2({ x: tx, y: ty })
			$ax = $ax.append(apx.to_f32_wrap())
			$ay = $ay.append(apy.to_f32_wrap())
			$arot = $arot.append(angle.to_f32_wrap())
		}
		FlowGeometry.{
			x: $xs,
			y: $ys,
			runs: $runs,
			ids: $ids,
			widths: $widths,
			dash_indices: $dashes,
			arrow_x: $ax,
			arrow_y: $ay,
			arrow_rotations: $arot,
		}
	}

	## Prebuilt unit triangle arrowhead centered at (0, 0) pointing toward +X for `FlowLines`.
	arrowhead_geometry : Geometry
	arrowhead_geometry =
		Geometry.build([
			{
				id: 0,
				path: [
					MoveTo(0.5, 0.0),
					LineTo(-0.4, 0.36),
					LineTo(-0.2, 0.0),
					LineTo(-0.4, -0.36),
					Close,
				],
			},
		])
			?? Geometry.empty

	# --- Legend Specification ---

	## One swatch entry inside a [LegendSpec] (stepped class or categorical item).
	LegendSwatch := {
		label : Str,
		color : Canvas.MarkColor,
		dash : DashStyle ?? Solid,
	}.{
		is_eq : _
	}

	## One proportional-symbol diameter reference inside a [LegendSpec].
	LegendSizeRef := {
		label : Str,
		diameter_dip : F32,
	}.{
		is_eq : _
	}

	## Continuous color ramp strip inside a [LegendSpec].
	LegendRamp := {
		min_label : Str,
		max_label : Str,
		colors : List(Canvas.MarkColor),
	}.{
		is_eq : _
	}

	## Built-in HUD legend specification rendered inside `Canvas.hud`'s bottom-left slot.
	LegendSpec := {
		title : Str,
		subtitle : Str ?? "",
		ramp : [NoRamp, Ramp(LegendRamp)] ?? NoRamp,
		swatches : List(LegendSwatch) ?? [],
		size_refs : List(LegendSizeRef) ?? [],
		footnote : Str ?? "",
	}.{
		is_eq : _
	}

	# --- All 8 Declarative MapLayer Variants + CustomLayer Escape Hatch ---

	## One world-anchored raster quad for `MapLayer.RasterUnderlay`.
	RasterQuad := {
		x : F32,
		y : F32,
		w : F32,
		h : F32,
		image_id : U32,
	}.{
		is_eq : _
	}

	## Props for `MapLayer.RasterUnderlay` (`LayerKind.Images`).
	RasterUnderlayProps(ctx) := {
		key : Str,
		quads : Signal(ctx, List(RasterQuad)),
		images : Signal(ctx, List(Canvas.LayerImageEntry)),
		opacity : Signal(ctx, F32) ?? Engine.const(1.0),
		sampling : Canvas.ImageSampling ?? Linear,
	}

	## Props for `MapLayer.BaseOutline` (theme-reactive land/coastline vector basemap).
	BaseOutlineProps(ctx) := {
		key : Str,
		geometry : Signal(ctx, Canvas.GeometrySource),
		fill_token : Str ?? "@map.land",
		stroke_token : Str ?? "@map.land.stroke",
		stroke_width : F32 ?? 1.0,
	}

	## Props for `MapLayer.Choropleth` (area-shaded polygon features with classification,
	## optional value-by-alpha, WCAG separator stroke, and High-Contrast outline terciles).
	ChoroplethProps(ctx) := {
		key : Str,
		geometry : Signal(ctx, Canvas.GeometrySource),
		values : Signal(ctx, List(Try(F64, [Missing, Insufficient]))),
		alpha_weights : [Opaque, AlphaBy(Signal(ctx, List(F64)))] ?? Opaque,
		classify : ClassifyMode ?? Quantile(6),
		palette : PaletteSpec ?? ViridisLight,
		separator_stroke_token : Str ?? "@map.separator",
		separator_width : F32 ?? 0.75,
		high_contrast_outline_terciles : Bool ?? Bool.True,
		hover : Signal(ctx, Canvas.HoverStyle) ?? Engine.const(Canvas.HoverStyle.{ stroke: Token("@map.selection") }),
		pickable : Bool ?? Bool.True,
		a11y : Canvas.LayerA11y(ctx) ?? Unlabelled,
	}

	## Props for `MapLayer.ProportionalSymbols` (exact sqrt-area scaling, automatic
	## descending draw order, and multi-glyph `symbol_index` atlas support).
	ProportionalSymbolsProps(ctx) := {
		key : Str,
		symbol_atlas : Signal(ctx, Canvas.GeometrySource) ?? Engine.const(InlineGeometry(Geometry.unit_circle)),
		symbol_index : Canvas.Channel(ctx, U32) ?? Same(Engine.const(0)),
		x : Signal(ctx, List(F32)),
		y : Signal(ctx, List(F32)),
		ids : Canvas.MarkIds(ctx) ?? DefaultIds,
		values : Signal(ctx, List(F64)),
		max_radius_dip : F32 ?? 24.0,
		min_radius_dip : F32 ?? 3.0,
		fill : Canvas.Channel(ctx, Canvas.MarkColor) ?? Same(Engine.const(Token("@viz.5"))),
		stroke : Canvas.Channel(ctx, Canvas.MarkColor) ?? Same(Engine.const(Token("@map.separator"))),
		stroke_width : F32 ?? 1.0,
		opacity : Canvas.Channel(ctx, F32) ?? Same(Engine.const(0.88)),
		hover : Signal(ctx, Canvas.HoverStyle) ?? Engine.const(Canvas.HoverStyle.{ stroke: Token("@map.selection") }),
		pickable : Bool ?? Bool.True,
		a11y : Canvas.LayerA11y(ctx) ?? Unlabelled,
	}

	## Props for `MapLayer.FlowLines`: curved origin-destination quadratic Bézier
	## arcs with per-flow stroke widths, dash styles, and optional arrowheads.
	FlowLinesProps(ctx) := {
		key : Str,
		flows : Signal(ctx, List(FlowRecord)),
		curve_offset_ratio : F32 ?? 0.2,
		arc_segments : U32 ?? 16,
		width_range_dip : (F32, F32) ?? (1.2, 12.0),
		show_arrowheads : Bool ?? Bool.True,
		arrowhead_size_dip : F32 ?? 9.0,
		stroke : Canvas.Channel(ctx, Canvas.MarkColor) ?? Same(Engine.const(Token("@viz.5"))),
		opacity : Signal(ctx, F32) ?? Engine.const(0.78),
		hover : Signal(ctx, Canvas.HoverStyle) ?? Engine.const(Canvas.HoverStyle.{ stroke: Token("@map.selection") }),
		pickable : Bool ?? Bool.True,
		a11y : Canvas.LayerA11y(ctx) ?? Unlabelled,
	}

	## One categorical class swatch for `MapLayer.Coverage` (WCAG 1.4.1 redundant cues:
	## fill color + dash pattern + optional centroid glyph index).
	CoverageSwatch := {
		label : Str,
		fill : Canvas.MarkColor,
		dash : DashStyle ?? Solid,
		glyph_index : [NoGlyph, Glyph(U32)] ?? NoGlyph,
	}.{
		is_eq : _
	}

	## Optional centroid glyph atlas for `MapLayer.Coverage`.
	CoverageAtlasProps(ctx) := {
		geometry : Signal(ctx, Canvas.GeometrySource),
		centroids_x : Signal(ctx, List(F32)),
		centroids_y : Signal(ctx, List(F32)),
		glyph_size_dip : F32 ?? 10.0,
		min_zoom_for_glyphs : F32 ?? 2.0,
	}

	## Whether a `Coverage` layer stamps redundant centroid glyphs above `min_zoom_for_glyphs`.
	CoverageGlyphAtlas(ctx) : [NoAtlas, Atlas(CoverageAtlasProps(ctx))]

	## Props for `MapLayer.Coverage` (translucent categorical zones with redundant
	## dash-style outlines and optional multi-glyph centroid markers).
	CoverageProps(ctx) := {
		key : Str,
		geometry : Signal(ctx, Canvas.GeometrySource),
		classes : Signal(ctx, List(U32)),
		swatches : List(CoverageSwatch),
		stroke_token : Str ?? "@map.land.stroke",
		stroke_width : F32 ?? 1.25,
		opacity : Signal(ctx, F32) ?? Engine.const(0.75),
		glyph_atlas : CoverageGlyphAtlas(ctx) ?? NoAtlas,
		hover : Signal(ctx, Canvas.HoverStyle) ?? Engine.const(Canvas.HoverStyle.{ stroke: Token("@map.selection") }),
		pickable : Bool ?? Bool.True,
		a11y : Canvas.LayerA11y(ctx) ?? Unlabelled,
	}

	## Props for `MapLayer.SelectionHighlight` (selected feature outlines via `OnlyIds`).
	SelectionHighlightProps(ctx) := {
		key : Str,
		geometry : Signal(ctx, Canvas.GeometrySource),
		selected_ids : Signal(ctx, List(U32)),
		stroke_token : Str ?? "@map.selection",
		stroke_width : F32 ?? 2.5,
		fill : Canvas.MarkColor ?? NoColor,
	}

	## Props for `MapLayer.Labels` (haloed, priority-ordered collision-avoiding place labels).
	LabelsProps(ctx) := {
		key : Str,
		x : Signal(ctx, List(F32)),
		y : Signal(ctx, List(F32)),
		text : Signal(ctx, List(Str)),
		priority : Canvas.LabelPriority(ctx) ?? NaturalPriority,
		font_size : F32 ?? 11.0,
		font_weight : U16 ?? 600,
		anchor : Canvas.LabelAnchor ?? Center,
		offset_x : F32 ?? 0.0,
		offset_y : F32 ?? 0.0,
		padding : F32 ?? 3.0,
		fill_token : Str ?? "@map.label",
		halo_token : Str ?? "@map.label.halo",
		halo_width : F32 ?? 2.0,
		collide : Canvas.LabelCollide ?? GreedyCollide,
	}

	## Declarative, data-agnostic thematic map layer compiled onto `Canvas.Layer(ctx)`.
	MapLayer(ctx) : [
		RasterUnderlay(RasterUnderlayProps(ctx)),
		BaseOutline(BaseOutlineProps(ctx)),
		Choropleth(ChoroplethProps(ctx)),
		ProportionalSymbols(ProportionalSymbolsProps(ctx)),
		FlowLines(FlowLinesProps(ctx)),
		Coverage(CoverageProps(ctx)),
		SelectionHighlight(SelectionHighlightProps(ctx)),
		Labels(LabelsProps(ctx)),
		CustomLayer(Canvas.Layer(ctx)),
	]

	## Compile a list of declarative [MapLayer]s into low-level `Canvas.Layer` specs.
	compile_layers : List(MapLayer(ctx)), Signal(ctx, Canvas.Viewport), Signal(ctx, Bool) -> List(Canvas.Layer(ctx))
	compile_layers = |layers, viewport, high_contrast|
		layers.fold([], |acc, layer| acc.concat(compile_one_layer(layer, viewport, high_contrast)))
}

# ---------------------------------------------------------------------------
# Built-in WCAG 2.2 SC 1.4.11 + Machado (2009) CVD-Verified Palettes

## 6-step sequential Viridis-derived ramp verified on Light `@map.water` (`#F4F7FB`):
## monotonic lightness descending, WCAG contrast >= 3.31:1, pairwise CIEDE2000 >= 12.9 across all CVDs.
viridis_light_palette : List(Canvas.Rgba)
viridis_light_palette = [
	Canvas.rgb(142, 140, 0),
	Canvas.rgb(27, 144, 122),
	Canvas.rgb(0, 112, 66),
	Canvas.rgb(80, 88, 122),
	Canvas.rgb(51, 40, 130),
	Canvas.rgb(32, 4, 61),
]

## 6-step sequential Viridis-derived ramp verified on Dark `@map.water` (`#141923`):
## monotonic lightness ascending, WCAG contrast >= 3.16:1, pairwise CIEDE2000 >= 10.4 across all CVDs.
viridis_dark_palette : List(Canvas.Rgba)
viridis_dark_palette = [
	Canvas.rgb(127, 84, 172),
	Canvas.rgb(115, 130, 199),
	Canvas.rgb(31, 164, 108),
	Canvas.rgb(101, 198, 154),
	Canvas.rgb(157, 206, 83),
	Canvas.rgb(253, 238, 58),
]

## 5-step diverging Purple-Orange ramp verified on Light `@map.water`:
## WCAG contrast >= 3.21:1, pairwise CIEDE2000 >= 25.2 across all CVDs.
puor5_palette : List(Canvas.Rgba)
puor5_palette = [
	Canvas.rgb(20, 6, 98),
	Canvas.rgb(146, 64, 208),
	Canvas.rgb(102, 116, 114),
	Canvas.rgb(214, 110, 14),
	Canvas.rgb(119, 44, 0),
]

## 7-step diverging Purple-Orange ramp verified on Light `@map.water`:
## WCAG contrast >= 3.16:1, pairwise CIEDE2000 >= 18.4 across all CVDs.
puor7_palette : List(Canvas.Rgba)
puor7_palette = [
	Canvas.rgb(8, 8, 62),
	Canvas.rgb(91, 48, 146),
	Canvas.rgb(160, 106, 220),
	Canvas.rgb(108, 115, 126),
	Canvas.rgb(184, 129, 10),
	Canvas.rgb(142, 75, 31),
	Canvas.rgb(67, 25, 0),
]

## 8-hue Color Universal Design (Okabe-Ito derived) categorical palette verified on Light `@map.water`:
## WCAG contrast >= 3.15:1, pairwise CIEDE2000 >= 10.8 across all CVDs.
okabe_ito_palette : List(Canvas.Rgba)
okabe_ito_palette = [
	Canvas.rgb(0, 74, 155),
	Canvas.rgb(202, 120, 8),
	Canvas.rgb(0, 118, 92),
	Canvas.rgb(168, 72, 126),
	Canvas.rgb(134, 58, 0),
	Canvas.rgb(0, 131, 184),
	Canvas.rgb(87, 119, 62),
	Canvas.rgb(30, 34, 42),
]

# ---------------------------------------------------------------------------
# Color Math: sRGB <-> Linear, CIE Lab (D65), CIEDE2000

Lab : { l : F64, a : F64, b : F64 }

## Exact sRGB EOTF (`x^2.4 = x^2 * (x^(1/5))^2`) via 8-step Newton root.
srgb_to_linear : U8 -> F64
srgb_to_linear = |channel| {
	v = channel.to_f64() / 255.0
	if v <= 0.04045 {
		v / 12.92
	} else {
		t = (v + 0.055) / 1.055
		var $y = 0.5 + 0.5 * t
		var $step = 0.U8
		while $step < 8 {
			y2 = $y * $y
			y4 = y2 * y2
			$y = (4.0 * $y + t / y4) / 5.0
			$step = $step + 1
		}
		t * t * $y * $y
	}
}

## Exact inverse sRGB OETF (`x^(1/2.4) = x^(5/12) = cbrt(x) * cbrt(x)^(1/4)`).
linear_to_srgb : F64 -> U8
linear_to_srgb = |linear| {
	clamped = linear.max(0.0).min(1.0)
	encoded =
		if clamped <= 0.0031308 {
			12.92 * clamped
		} else {
			c = cbrt_f64(clamped)
			p5_12 = c * c.sqrt().sqrt()
			1.055 * p5_12 - 0.055
		}
	scaled = (encoded.max(0.0).min(1.0) * 255.0 + 0.5).floor_to_i64_try() ?? 0
	scaled.max(0).min(255).to_u8_wrap()
}

## Non-negative cube root via 12-step Newton iteration.
cbrt_f64 : F64 -> F64
cbrt_f64 = |x| {
	if x <= 0.0 {
		return 0.0
	}
	var $y = if (x >= 1.0) x / 3.0 + 0.67 else x.sqrt()
	if $y <= 0.0 {
		$y = 0.5
	}
	var $step = 0.U8
	while $step < 12 {
		$y = (2.0 * $y + x / ($y * $y)) / 3.0
		$step = $step + 1
	}
	$y
}

## Accurate `exp(-u)` for `u >= 0.0` via range reduction by `ln(2)` and a 14-term Taylor series.
exp_neg_f64 : F64 -> F64
exp_neg_f64 = |u| {
	if u <= 0.0 {
		return 1.0
	}
	if u >= 40.0 {
		return 0.0
	}
	ln2 = 0.6931471805599453
	k_i64 = (u / ln2).floor_to_i64_try() ?? 0
	r = u - k_i64.to_f64() * ln2
	var $term = 1.0.F64
	var $sum = 1.0.F64
	var $n = 1.U8
	while $n <= 14 {
		$term = -$term * r / $n.to_f64()
		$sum = $sum + $term
		$n = $n + 1
	}
	var $scale = 1.0.F64
	var $i = 0.I64
	while $i < k_i64 {
		$scale = $scale * 0.5
		$i = $i + 1
	}
	$sum * $scale
}

lab_f : F64 -> F64
lab_f = |t|
	if t > 216.0 / 24389.0 {
		cbrt_f64(t)
	} else {
		t * (841.0 / 108.0) + 4.0 / 29.0
	}

rgb_to_lab : Canvas.Rgba -> Lab
rgb_to_lab = |color| {
	r = srgb_to_linear(color.r)
	g = srgb_to_linear(color.g)
	b = srgb_to_linear(color.b)
	x = (0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047
	y = (0.2126729 * r + 0.7151522 * g + 0.0721750 * b) / 1.00000
	z = (0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883
	fx = lab_f(x)
	fy = lab_f(y)
	fz = lab_f(z)
	{
		l: 116.0 * fy - 16.0,
		a: 500.0 * (fx - fy),
		b: 200.0 * (fy - fz),
	}
}

pow7 : F64 -> F64
pow7 = |x| {
	x2 = x * x
	x4 = x2 * x2
	x4 * x2 * x
}

deg_to_rad : F64 -> F64
deg_to_rad = |deg| deg * (F64.pi / 180.0)

atan2_deg_360 : F64, F64 -> F64
atan2_deg_360 = |y, x| {
	if x == 0.0 and y == 0.0 {
		return 0.0
	}
	deg = F64.atan2({ x, y }) * (180.0 / F64.pi)
	if (deg < 0.0) deg + 360.0 else deg
}

## Full Sharma, Wu & Dalal (2005) CIEDE2000 perceptual difference (`kL = kC = kH = 1.0`).
ciede2000_lab : Lab, Lab -> F64
ciede2000_lab = |lab1, lab2| {
	c1 = (lab1.a * lab1.a + lab1.b * lab1.b).sqrt()
	c2 = (lab2.a * lab2.a + lab2.b * lab2.b).sqrt()
	c_bar = (c1 + c2) * 0.5
	c_bar7 = pow7(c_bar)
	p25_7 = 6103515625.0 # 25^7
	g = 0.5 * (1.0 - (c_bar7 / (c_bar7 + p25_7)).sqrt())
	a1p = (1.0 + g) * lab1.a
	a2p = (1.0 + g) * lab2.a
	c1p = (a1p * a1p + lab1.b * lab1.b).sqrt()
	c2p = (a2p * a2p + lab2.b * lab2.b).sqrt()
	h1p = if (c1p == 0.0) 0.0 else atan2_deg_360(lab1.b, a1p)
	h2p = if (c2p == 0.0) 0.0 else atan2_deg_360(lab2.b, a2p)
	d_lp = lab2.l - lab1.l
	d_cp = c2p - c1p
	d_hp_deg =
		if c1p * c2p == 0.0 {
			0.0
		} else {
			dh = h2p - h1p
			if dh.abs() <= 180.0 {
				dh
			} else if dh > 180.0 {
				dh - 360.0
			} else {
				dh + 360.0
			}
		}
	d_hp = 2.0 * (c1p * c2p).sqrt() * deg_to_rad(d_hp_deg * 0.5).sin()
	l_bar_p = (lab1.l + lab2.l) * 0.5
	c_bar_p = (c1p + c2p) * 0.5
	h_bar_p =
		if c1p * c2p == 0.0 {
			h1p + h2p
		} else if (h1p - h2p).abs() <= 180.0 {
			(h1p + h2p) * 0.5
		} else if h1p + h2p < 360.0 {
			(h1p + h2p + 360.0) * 0.5
		} else {
			(h1p + h2p - 360.0) * 0.5
		}
	t =
		1.0
			- 0.17 * deg_to_rad(h_bar_p - 30.0).cos()
			+ 0.24 * deg_to_rad(2.0 * h_bar_p).cos()
			+ 0.32 * deg_to_rad(3.0 * h_bar_p + 6.0).cos()
			- 0.20 * deg_to_rad(4.0 * h_bar_p - 63.0).cos()
	delta_theta_arg = (h_bar_p - 275.0) / 25.0
	delta_theta = 30.0 * exp_neg_f64(delta_theta_arg * delta_theta_arg)
	c_bar_p7 = pow7(c_bar_p)
	r_c = 2.0 * (c_bar_p7 / (c_bar_p7 + p25_7)).sqrt()
	l_diff = l_bar_p - 50.0
	l_diff2 = l_diff * l_diff
	s_l = 1.0 + (0.015 * l_diff2) / (20.0 + l_diff2).sqrt()
	s_c = 1.0 + 0.045 * c_bar_p
	s_h = 1.0 + 0.015 * c_bar_p * t
	r_t = -deg_to_rad(2.0 * delta_theta).sin() * r_c
	term_l = d_lp / s_l
	term_c = d_cp / s_c
	term_h = d_hp / s_h
	(term_l * term_l + term_c * term_c + term_h * term_h + r_t * term_c * term_h).max(0.0).sqrt()
}

min_pairwise_de : List(Canvas.Rgba) -> F64
min_pairwise_de = |colors| {
	labs = colors.map(rgb_to_lab)
	n = labs.len()
	var $best = 1.0e9.F64
	var $i = 0.U64
	while $i < n {
		var $j = $i + 1
		while $j < n {
			match (labs.get($i), labs.get($j)) {
				(Ok(a), Ok(b)) => {
					d = ciede2000_lab(a, b)
					if d < $best {
						$best = d
					}
				}
				_ => {}
			}
			$j = $j + 1
		}
		$i = $i + 1
	}
	if ($best >= 1.0e8) 0.0 else $best
}

# ---------------------------------------------------------------------------
# Classification Helpers (EqualInterval, Quantile, NaturalBreaks/Jenks, Custom, Categorical)

classify_categorical : List(Try(F64, [Missing, Insufficient])), List(Canvas.MarkColor) -> GeoMap.Classification
classify_categorical = |values, swatches| {
	n_swatches = swatches.len()
	var $bins = List.with_capacity(values.len())
	var $colors = List.with_capacity(values.len())
	for item in values {
		match item {
			Err(e) => {
				$bins = $bins.append(Err(e))
				$colors = $colors.append(Token("@map.land"))
			}
			Ok(v) if !v.is_finite() => {
				$bins = $bins.append(Err(Missing))
				$colors = $colors.append(Token("@map.land"))
			}
			Ok(v) => {
				raw = (v.round_to_i64_try() ?? 0).max(0).to_u64_wrap()
				idx = raw % n_swatches
				$bins = $bins.append(Ok(idx.to_u32_wrap()))
				$colors = $colors.append(swatches.get(idx) ?? Token("@map.land"))
			}
		}
	}
	stops = swatches.map_with_index(
		|color, idx| GeoMap.ClassStop.{
			index: idx.to_u32_wrap(),
			min: idx.to_f64(),
			max: idx.to_f64(),
			color,
		},
	)
	GeoMap.Classification.{
		breaks: [],
		bin_indices: $bins,
		colors: $colors,
		stops,
	}
}

classify_numeric : List(Try(F64, [Missing, Insufficient])), GeoMap.ClassifyMode, List(Canvas.MarkColor) -> GeoMap.Classification
classify_numeric = |values, mode, swatches| {
	var $finite = []
	for item in values {
		match item {
			Ok(v) if v.is_finite() => {
				$finite = $finite.append(v)
			}
			_ => {}
		}
	}
	if $finite.is_empty() {
		return GeoMap.Classification.{
			breaks: [],
			bin_indices: values.map(
				|item| match item {
					Ok(_) => Err(Missing)
					Err(e) => Err(e)
				},
			),
			colors: values.map(|_| Token("@map.land")),
			stops: [],
		}
	}
	sorted = sort_f64($finite)
	v_min = sorted.first() ?? 0.0
	v_max = sorted.last() ?? 0.0
	max_classes = swatches.len().max(1)
	breaks = match mode {
		EqualInterval(k_u8) => {
			k = k_u8.to_u64().max(1).min(max_classes)
			equal_interval_breaks(v_min, v_max, k)
		}
		Quantile(k_u8) => {
			k = k_u8.to_u64().max(1).min(max_classes)
			quantile_breaks(sorted, k)
		}
		NaturalBreaks(k_u8) => {
			k = k_u8.to_u64().max(1).min(max_classes)
			jenks_natural_breaks(sorted, k)
		}
		CustomBreaks(raw) => sort_f64(raw.keep_if(F64.is_finite))
		Categorical => []
	}
	num_bins = breaks.len() + 1
	bin_colors = sample_palette_for_bins(swatches, num_bins)
	var $bins = List.with_capacity(values.len())
	var $colors = List.with_capacity(values.len())
	for item in values {
		match item {
			Err(e) => {
				$bins = $bins.append(Err(e))
				$colors = $colors.append(Token("@map.land"))
			}
			Ok(v) if !v.is_finite() => {
				$bins = $bins.append(Err(Missing))
				$colors = $colors.append(Token("@map.land"))
			}
			Ok(v) => {
				idx = find_bin(v, breaks)
				$bins = $bins.append(Ok(idx.to_u32_wrap()))
				$colors = $colors.append(bin_colors.get(idx) ?? Token("@map.land"))
			}
		}
	}
	var $stops = List.with_capacity(num_bins)
	var $i = 0.U64
	while $i < num_bins {
		lo = if ($i == 0) v_min else breaks.get($i - 1) ?? v_min
		hi = if ($i + 1 == num_bins) v_max else breaks.get($i) ?? v_max
		$stops = $stops.append(
			GeoMap.ClassStop.{
				index: $i.to_u32_wrap(),
				min: lo,
				max: hi,
				color: bin_colors.get($i) ?? Token("@map.land"),
			},
		)
		$i = $i + 1
	}
	GeoMap.Classification.{
		breaks,
		bin_indices: $bins,
		colors: $colors,
		stops: $stops,
	}
}

find_bin : F64, List(F64) -> U64
find_bin = |v, breaks| {
	var $idx = 0.U64
	for cut in breaks {
		if v <= cut {
			return $idx
		}
		$idx = $idx + 1
	}
	$idx
}

sample_palette_for_bins : List(Canvas.MarkColor), U64 -> List(Canvas.MarkColor)
sample_palette_for_bins = |swatches, num_bins| {
	m = swatches.len()
	if m == 0 or num_bins == 0 {
		return []
	}
	if num_bins == 1 {
		return [swatches.get(m // 2) ?? Token("@map.land")]
	}
	var $out = List.with_capacity(num_bins)
	var $i = 0.U64
	while $i < num_bins {
		pick = ($i * (m - 1)) // (num_bins - 1)
		$out = $out.append(swatches.get(pick) ?? Token("@map.land"))
		$i = $i + 1
	}
	$out
}

equal_interval_breaks : F64, F64, U64 -> List(F64)
equal_interval_breaks = |v_min, v_max, k| {
	if k <= 1 or v_max <= v_min {
		return []
	}
	step = (v_max - v_min) / k.to_f64()
	var $cuts = List.with_capacity(k - 1)
	var $i = 1.U64
	while $i < k {
		$cuts = $cuts.append(v_min + step * $i.to_f64())
		$i = $i + 1
	}
	$cuts
}

quantile_breaks : List(F64), U64 -> List(F64)
quantile_breaks = |sorted, k| {
	n = sorted.len()
	if k <= 1 or n <= 1 {
		return []
	}
	var $cuts = List.with_capacity(k - 1)
	var $i = 1.U64
	while $i < k {
		pos = ($i * (n - 1)).to_f64() / k.to_f64()
		lo_idx = (pos.floor_to_i64_try() ?? 0).max(0).to_u64_wrap().min(n - 1)
		hi_idx = (lo_idx + 1).min(n - 1)
		frac = pos - lo_idx.to_f64()
		lo = sorted.get(lo_idx) ?? 0.0
		hi = sorted.get(hi_idx) ?? lo
		$cuts = $cuts.append(lo + (hi - lo) * frac)
		$i = $i + 1
	}
	$cuts
}

## 1D Jenks / Fisher Natural Breaks via deterministic quantile-seeded Lloyd variance
## minimization (fast O(N*k) convergence to local/global SSD minimum).
jenks_natural_breaks : List(F64), U64 -> List(F64)
jenks_natural_breaks = |sorted, k| {
	n = sorted.len()
	if k <= 1 or n <= 1 {
		return []
	}
	if n <= k {
		return sorted.take_first(n - 1)
	}
	# Initialize k centroids evenly across the sorted array.
	var $centers = List.with_capacity(k)
	var $c = 0.U64
	while $c < k {
		idx = (($c * 2 + 1) * n) // (2 * k)
		$centers = $centers.append(sorted.get(idx.min(n - 1)) ?? 0.0)
		$c = $c + 1
	}
	# Run 12 deterministic Lloyd iterations minimizing within-class squared error.
	var $iter = 0.U8
	while $iter < 12 {
		var $sums = List.repeat(0.0.F64, k)
		var $counts = List.repeat(0.U64, k)
		for v in sorted {
			var $best_c = 0.U64
			var $best_d = 1.0e300.F64
			var $ci = 0.U64
			while $ci < k {
				center = $centers.get($ci) ?? 0.0
				d = (v - center).abs()
				if d < $best_d {
					$best_d = d
					$best_c = $ci
				}
				$ci = $ci + 1
			}
			prev_sum = $sums.get($best_c) ?? 0.0
			prev_cnt = $counts.get($best_c) ?? 0
			$sums = $sums.set($best_c, prev_sum + v) ?? $sums
			$counts = $counts.set($best_c, prev_cnt + 1) ?? $counts
		}
		var $next_centers = List.with_capacity(k)
		var $ci2 = 0.U64
		while $ci2 < k {
			cnt = $counts.get($ci2) ?? 0
			old = $centers.get($ci2) ?? 0.0
			mean = if (cnt > 0) ($sums.get($ci2) ?? 0.0) / cnt.to_f64() else old
			$next_centers = $next_centers.append(mean)
			$ci2 = $ci2 + 1
		}
		$centers = sort_f64($next_centers)
		$iter = $iter + 1
	}
	# Midpoints between adjacent converged cluster centroids form the k - 1 natural breaks.
	var $cuts = List.with_capacity(k - 1)
	var $j = 0.U64
	while $j + 1 < k {
		a = $centers.get($j) ?? 0.0
		b = $centers.get($j + 1) ?? a
		$cuts = $cuts.append((a + b) * 0.5)
		$j = $j + 1
	}
	$cuts
}

## Iterative bottom-up merge sort for `List(F64)` ascending.
sort_f64 : List(F64) -> List(F64)
sort_f64 = |input| {
	n = input.len()
	if n <= 1 {
		return input
	}
	var $arr = input
	var $width = 1.U64
	while $width < n {
		var $next = List.with_capacity(n)
		var $start = 0.U64
		while $start < n {
			mid = ($start + $width).min(n)
			end = ($start + $width * 2).min(n)
			var $l = $start
			var $r = mid
			while $l < mid and $r < end {
				lv = $arr.get($l) ?? 0.0
				rv = $arr.get($r) ?? 0.0
				if lv <= rv {
					$next = $next.append(lv)
					$l = $l + 1
				} else {
					$next = $next.append(rv)
					$r = $r + 1
				}
			}
			while $l < mid {
				$next = $next.append($arr.get($l) ?? 0.0)
				$l = $l + 1
			}
			while $r < end {
				$next = $next.append($arr.get($r) ?? 0.0)
				$r = $r + 1
			}
			$start = end
		}
		$arr = $next
		$width = $width * 2
	}
	$arr
}

## Iterative bottom-up merge sort for indexed values descending (stable on ties).
sort_indexed_desc : List({ idx : U32, val : F64 }) -> List({ idx : U32, val : F64 })
sort_indexed_desc = |input| {
	n = input.len()
	if n <= 1 {
		return input
	}
	var $arr = input
	var $width = 1.U64
	while $width < n {
		var $next = List.with_capacity(n)
		var $start = 0.U64
		while $start < n {
			mid = ($start + $width).min(n)
			end = ($start + $width * 2).min(n)
			var $l = $start
			var $r = mid
			while $l < mid and $r < end {
				lv = $arr.get($l) ?? { idx: 0, val: 0.0 }
				rv = $arr.get($r) ?? { idx: 0, val: 0.0 }
				if lv.val >= rv.val {
					$next = $next.append(lv)
					$l = $l + 1
				} else {
					$next = $next.append(rv)
					$r = $r + 1
				}
			}
			while $l < mid {
				$next = $next.append($arr.get($l) ?? { idx: 0, val: 0.0 })
				$l = $l + 1
			}
			while $r < end {
				$next = $next.append($arr.get($r) ?? { idx: 0, val: 0.0 })
				$r = $r + 1
			}
			$start = end
		}
		$arr = $next
		$width = $width * 2
	}
	$arr
}

# ---------------------------------------------------------------------------
# Declarative MapLayer -> Canvas.Layer Compilation

compile_one_layer : GeoMap.MapLayer(ctx), Signal(ctx, Canvas.Viewport), Signal(ctx, Bool) -> List(Canvas.Layer(ctx))
compile_one_layer = |layer, viewport, high_contrast| match layer {
	RasterUnderlay(p) => [
		{
			key: p.key,
			kind: Images({
				x: p.quads.map(|qs| qs.map(|q| q.x)),
				y: PerMark(p.quads.map(|qs| qs.map(|q| q.y))),
				w: PerMark(p.quads.map(|qs| qs.map(|q| q.w))),
				h: PerMark(p.quads.map(|qs| qs.map(|q| q.h))),
				image_ids: p.quads.map(|qs| qs.map(|q| q.image_id)),
				images: ImageEntries(p.images),
				sampling: p.sampling,
			}),
			opacity: Same(p.opacity),
			pick: NotPickable,
		},
	]

	BaseOutline(p) => [
		{
			key: p.key,
			kind: Shapes(p.geometry),
			fill: Same(Engine.const(Token(p.fill_token))),
			stroke: Same(Engine.const(Token(p.stroke_token))),
			stroke_width: Same(Engine.const(p.stroke_width)),
			stroke_scaling: Screen,
			pick: NotPickable,
		},
	]

	Choropleth(p) => {
		classified = p.values.map(|vs| GeoMap.classify(vs, p.classify, p.palette))
		opacity = match p.alpha_weights {
			Opaque => Same(Engine.const(1.0.F32))
			AlphaBy(ws) => PerMark(ws.map(normalize_alpha_weights))
		}
		stroke =
			if p.high_contrast_outline_terciles {
				Same(
					high_contrast.map(
						|hc| if (hc) Token("@map.land.stroke") else Token(p.separator_stroke_token),
					),
				)
			} else {
				Same(Engine.const(Token(p.separator_stroke_token)))
			}
		stroke_width =
			if p.high_contrast_outline_terciles {
				PerMark(
					{ cls: classified, hc: high_contrast }.Engine.Signal.map(
						|{ cls, hc }|
							if hc {
								GeoMap.tercile_stroke_widths(cls.bin_indices, cls.stops.len().to_u32_wrap())
							} else {
								cls.bin_indices.map(|_| p.separator_width)
							},
					),
				)
			} else {
				Same(Engine.const(p.separator_width))
			}
		[
			{
				key: p.key,
				kind: Shapes(p.geometry),
				fill: PerMark(classified.map(|c| c.colors)),
				opacity,
				stroke,
				stroke_width,
				stroke_scaling: Screen,
				hover: Hover(p.hover),
				pick: if (p.pickable) PickFill else NotPickable,
				preserve_color_in_high_contrast: !p.high_contrast_outline_terciles,
				a11y: p.a11y,
			},
		]
	}

	ProportionalSymbols(p) => [
		{
			key: p.key,
			kind: Symbols({
				symbol: p.symbol_atlas,
				x: p.x,
				y: p.y,
				size: PerMark(p.values.map(|vs| GeoMap.proportional_diameters(vs, p.min_radius_dip, p.max_radius_dip))),
				symbol_index: p.symbol_index,
				size_space: Screen,
			}),
			fill: p.fill,
			stroke: p.stroke,
			stroke_width: Same(Engine.const(p.stroke_width)),
			stroke_scaling: Screen,
			opacity: p.opacity,
			hover: Hover(p.hover),
			pick: if (p.pickable) PickFill else NotPickable,
			order: Order(p.values.map(GeoMap.descending_draw_order)),
			ids: p.ids,
			a11y: p.a11y,
		},
	]

	FlowLines(p) => {
		arc_cfg = GeoMap.FlowArcConfig.{
			curve_offset_ratio: p.curve_offset_ratio,
			segments: p.arc_segments,
			width_range_dip: p.width_range_dip,
		}
		geom = p.flows.map(|fs| GeoMap.build_flow_arcs(fs, arc_cfg))
		line_layer : Canvas.Layer(ctx)
		line_layer = {
			key: p.key,
			kind: Lines({
				x: geom.map(|g| g.x),
				y: geom.map(|g| g.y),
				runs: geom.map(|g| g.runs),
			}),
			stroke: p.stroke,
			stroke_width: PerMark(geom.map(|g| g.widths)),
			stroke_scaling: Screen,
			cap: Round,
			join: Round,
			dash_palette: GeoMap.dash_palette,
			dash_index: PerMark(geom.map(|g| g.dash_indices)),
			opacity: Same(p.opacity),
			hover: Hover(p.hover),
			pick: if (p.pickable) PickStroke else NotPickable,
			ids: Ids(geom.map(|g| g.ids)),
			a11y: p.a11y,
		}
		if p.show_arrowheads {
			arrow_layer : Canvas.Layer(ctx)
			arrow_layer = {
				key: "${p.key}-arrows",
				kind: Symbols({
					symbol: Engine.const(InlineGeometry(GeoMap.arrowhead_geometry)),
					x: geom.map(|g| g.arrow_x),
					y: geom.map(|g| g.arrow_y),
					size: Same(Engine.const(p.arrowhead_size_dip)),
					rotation: PerMark(geom.map(|g| g.arrow_rotations)),
					size_space: Screen,
				}),
				fill: p.stroke,
				opacity: Same(p.opacity),
				pick: NotPickable,
			}
			[line_layer, arrow_layer]
		} else {
			[line_layer]
		}
	}

	Coverage(p) => {
		swatches = p.swatches
		fills = p.classes.map(
			|cs| cs.map(
				|cls| match swatches.get(cls.to_u64()) {
					Ok(sw) => sw.fill
					Err(_) => Token("@map.land")
				},
			),
		)
		dashes = p.classes.map(
			|cs| cs.map(
				|cls| match swatches.get(cls.to_u64()) {
					Ok(sw) => GeoMap.dash_style_index(sw.dash)
					Err(_) => 0.U32
				},
			),
		)
		base_layer : Canvas.Layer(ctx)
		base_layer = {
			key: p.key,
			kind: Shapes(p.geometry),
			fill: PerMark(fills),
			stroke: Same(Engine.const(Token(p.stroke_token))),
			stroke_width: Same(Engine.const(p.stroke_width)),
			stroke_scaling: Screen,
			dash_palette: GeoMap.dash_palette,
			dash_index: PerMark(dashes),
			opacity: Same(p.opacity),
			hover: Hover(p.hover),
			pick: if (p.pickable) PickFill else NotPickable,
			a11y: p.a11y,
		}
		match p.glyph_atlas {
			NoAtlas => [base_layer]
			Atlas(atlas) => {
				glyph_indices = p.classes.map(
					|cs| cs.map(
						|cls| match swatches.get(cls.to_u64()) {
							Ok(sw) => match sw.glyph_index {
								NoGlyph => 0.U32
								Glyph(idx) => idx
							}
							Err(_) => 0.U32
						},
					),
				)
				glyph_vis = { cs: p.classes, vp: viewport }.Engine.Signal.map(
					|{ cs, vp }|
						if vp.scale_x < atlas.min_zoom_for_glyphs {
							VisibleMask(cs.map(|_| Bool.False))
						} else {
							VisibleMask(
								cs.map(
									|cls| match swatches.get(cls.to_u64()) {
										Ok(sw) => sw.glyph_index != NoGlyph
										Err(_) => Bool.False
									},
								),
							)
						},
				)
				glyph_layer : Canvas.Layer(ctx)
				glyph_layer = {
					key: "${p.key}-glyphs",
					kind: Symbols({
						symbol: atlas.geometry,
						x: atlas.centroids_x,
						y: atlas.centroids_y,
						size: Same(Engine.const(atlas.glyph_size_dip)),
						symbol_index: PerMark(glyph_indices),
						size_space: Screen,
					}),
					fill: Same(Engine.const(Token("@map.label"))),
					stroke: Same(Engine.const(Token("@map.label.halo"))),
					stroke_width: Same(Engine.const(1.0)),
					visible: Visible(glyph_vis),
					pick: NotPickable,
				}
				[base_layer, glyph_layer]
			}
		}
	}

	SelectionHighlight(p) => [
		{
			key: p.key,
			kind: Shapes(p.geometry),
			fill: Same(Engine.const(p.fill)),
			stroke: Same(Engine.const(Token(p.stroke_token))),
			stroke_width: Same(Engine.const(p.stroke_width)),
			stroke_scaling: Screen,
			visible: Visible(p.selected_ids.map(|ids| OnlyIds(ids))),
			pick: NotPickable,
		},
	]

	Labels(p) => [
		{
			key: p.key,
			kind: Labels({
				x: p.x,
				y: p.y,
				text: p.text,
				font_size: Same(Engine.const(p.font_size)),
				font_weight: p.font_weight,
				priority: p.priority,
				anchor: p.anchor,
				offset_x: p.offset_x,
				offset_y: p.offset_y,
				padding: p.padding,
				collide: p.collide,
			}),
			fill: Same(Engine.const(Token(p.fill_token))),
			stroke: if (p.halo_token.is_empty()) Same(Engine.const(NoColor)) else Same(Engine.const(Token(p.halo_token))),
			stroke_width: Same(Engine.const(p.halo_width)),
			pick: NotPickable,
		},
	]

	CustomLayer(custom) => [custom]
}

normalize_alpha_weights : List(F64) -> List(F32)
normalize_alpha_weights = |weights| {
	var $max_w = 0.0.F64
	for w in weights {
		if w.is_finite() and w > $max_w {
			$max_w = w
		}
	}
	if $max_w <= 0.0 {
		return weights.map(|_| 1.0.F32)
	}
	weights.map(
		|w|
			if !w.is_finite() or w <= 0.0 {
				0.2.F32
			} else {
				(0.2 + 0.8 * (w / $max_w).min(1.0)).to_f32_wrap()
			},
	)
}

# ---------------------------------------------------------------------------
# HUD Chrome, Gestures & Table Twin Helpers

map_backdrop_layout : Ui.SizeSpec -> Primitive.Layout
map_backdrop_layout = |height| match height {
	Fill => Primitive.Layout.{ dir: Column, align: Stretch, w: Pct(100.0), h: Pct(100.0), grow: 1.0, min_w: Px(0.0), min_h: Px(0.0) }
	Fixed(dip) => Primitive.Layout.{ dir: Column, align: Stretch, w: Pct(100.0), h: Px(dip.to_f32()), min_w: Px(0.0) }
	Natural => Primitive.Layout.{ dir: Column, align: Stretch, w: Pct(100.0), h: Px(320.0), min_w: Px(0.0) }
}

map_rect_selection : Try(Canvas.BrushEvent, Canvas.BrushDecodeError) -> GeoMap.RectSelection
map_rect_selection = |result| match result {
	Err(_) => RectCancel
	Ok(ev) => match ev.phase {
		Begin => RectBegin(ev.world)
		Update => RectUpdate(ev.world)
		End => RectEnd(ev.world)
		Cancel => RectCancel
	}
}

map_lasso_selection : Try(Canvas.LassoEvent, Canvas.LassoDecodeError) -> GeoMap.LassoSelection
map_lasso_selection = |result| match result {
	Err(_) => LassoCancel
	Ok(ev) => match ev.phase {
		Begin => LassoBegin(ev.world_points)
		Update => LassoUpdate(ev.world_points)
		End => LassoEnd(ev.world_points)
		Cancel => LassoCancel
	}
}

zoom_viewport_by : Canvas.Viewport, F32, { min : F32, max : F32 } -> Canvas.Viewport
zoom_viewport_by = |vp, factor, range| {
	lo = range.min.max(0.01)
	hi = range.max.max(lo)
	next_sx = (vp.scale_x * factor).max(lo).min(hi)
	next_sy = (vp.scale_y * factor).max(lo).min(hi)
	ratio_x = if (vp.scale_x > 0.0) next_sx / vp.scale_x else 1.0
	ratio_y = if (vp.scale_y > 0.0) next_sy / vp.scale_y else 1.0
	Geometry.Viewport.{
		tx: vp.tx * ratio_x,
		ty: vp.ty * ratio_y,
		scale_x: next_sx,
		scale_y: next_sy,
	}
}

hud_card : List(Elem(ctx)), Primitive.Direction -> Elem(ctx)
hud_card = |children, dir|
	Primitive.static_box(
		{
			layout: Primitive.Layout.{
				dir,
				gap: 4.0,
				align: if (dir == Row) Center else Start,
				pad: Primitive.edges_xy(8.0, 6.0),
			},
			paint: Primitive.Paint.{
				fill_token: "@card.default",
				border_token: "@stroke.card.default",
				border_width: Uniform(1.0),
				radius: 6.0,
			},
		},
		children,
	)

build_top_left_hud : List(GeoMap.JumpPreset), [NoHandler, Handle(HandlerOf(ctx, Geometry.WorldRect))], Signal(ctx, U64), [NoHandler, Handle(HandlerOf(ctx, {}))] -> List(Elem(ctx))
build_top_left_hud = |jumps, on_jump, selection_count, on_clear_selection| {
	var $items = []
	if !jumps.is_empty() {
		buttons = jumps.map(
			|preset| match on_jump {
				Handle(handler) =>
					Ui.button(
						Engine.const(preset.label),
						{
							on_press: handler.from_payload_by(Engine.const({}), |_, _| preset.bounds),
							emphasis: Subtle,
							tooltip: Engine.const(preset.tooltip),
						},
					)
				NoHandler =>
					Primitive.static_text_literal(
						preset.label,
						{ style: Primitive.TextPaint.{ text_style: "caption", text_tone: "primary" } },
					)
			},
		)
		$items = $items.append(hud_card(buttons, Row))
	}
	selection_chip = Engine.when(
		selection_count.map(|n| n > 0),
		|| {
			label = Ui.text_with(
				selection_count.map(|n| "${n.to_str()} selected"),
				{ style: Caption, tone: AccentText },
			)
			chip_children = match on_clear_selection {
				NoHandler => [label]
				Handle(clear_handler) => [
					label,
					Ui.button(
						Engine.const("Clear"),
						{
							on_press: clear_handler.from_payload_by(Engine.const({}), |_, _| {}),
							emphasis: Subtle,
						},
					),
				]
			}
			hud_card(chip_children, Row)
		},
		|| Ui.empty(),
	)
	[
		Primitive.static_box(
			{
				layout: { dir: Column, align: Start, gap: 6.0 },
				input: { pick: Pick(NotPickable) },
			},
			$items.append(selection_chip),
		),
	]
}

build_zoom_controls : Signal(ctx, Canvas.Viewport), { min : F32, max : F32 }, HandlerOf(ctx, Try(Canvas.ViewportChange, Canvas.ViewportDecodeError)) -> Elem(ctx)
build_zoom_controls = |viewport, zoom_range, on_viewport| {
	zoom_in = on_viewport.from_payload_by(
		viewport,
		|vp, _| Ok(
			Primitive.ViewportChange.{
				phase: End,
				viewport: zoom_viewport_by(vp, 2.0, zoom_range),
				source: App,
				momentum: Bool.False,
			},
		),
	)
	zoom_out = on_viewport.from_payload_by(
		viewport,
		|vp, _| Ok(
			Primitive.ViewportChange.{
				phase: End,
				viewport: zoom_viewport_by(vp, 0.5, zoom_range),
				source: App,
				momentum: Bool.False,
			},
		),
	)
	reset_view = on_viewport.from_payload_by(
		Engine.const({}),
		|_, _| Ok(
			Primitive.ViewportChange.{
				phase: End,
				viewport: Canvas.viewport_rest,
				source: App,
				momentum: Bool.False,
			},
		),
	)
	hud_card(
		[
			Ui.button(Engine.const("+"), { on_press: zoom_in, emphasis: Subtle, tooltip: Engine.const("Zoom in") }),
			Ui.button(Engine.const("-"), { on_press: zoom_out, emphasis: Subtle, tooltip: Engine.const("Zoom out") }),
			Ui.button(Engine.const("Reset"), { on_press: reset_view, emphasis: Subtle, tooltip: Engine.const("Reset map view") }),
		],
		Row,
	)
}

mark_color_to_paint : Canvas.MarkColor, GeoMap.DashStyle -> Primitive.Paint
mark_color_to_paint = |color, dash| {
	base = match color {
		NoColor => Primitive.Paint.{ radius: 2.0 }
		Color(rgba) => Primitive.Paint.{ fill: Color(rgba), radius: 2.0 }
		Token(tok) => Primitive.Paint.{ fill_token: tok, radius: 2.0 }
	}
	match dash {
		Solid => { ..base, border_token: "@stroke.control.default", border_width: Uniform(1.0) }
		Dashed | Dotted | DashDot => { ..base, border_token: "@map.label", border_width: Uniform(1.5) }
	}
}

dash_tag_label : GeoMap.DashStyle -> Str
dash_tag_label = |dash| match dash {
	Solid => ""
	Dashed => " [dashed]"
	Dotted => " [dotted]"
	DashDot => " [dash-dot]"
}

build_legend_hud : Signal(ctx, [NoLegend, Legend(GeoMap.LegendSpec)]) -> Elem(ctx)
build_legend_hud = |legend_sig|
	Engine.when(
		legend_sig.map(|l| l != NoLegend),
		|| {
			title = legend_sig.map(
				|l| match l {
					NoLegend => ""
					Legend(spec) => spec.title
				},
			)
			subtitle = legend_sig.map(
				|l| match l {
					NoLegend => ""
					Legend(spec) => spec.subtitle
				},
			)
			footnote = legend_sig.map(
				|l| match l {
					NoLegend => ""
					Legend(spec) => spec.footnote
				},
			)
			swatches = legend_sig.map(
				|l| match l {
					NoLegend => []
					Legend(spec) => spec.swatches
				},
			)
			size_refs = legend_sig.map(
				|l| match l {
					NoLegend => []
					Legend(spec) => spec.size_refs
				},
			)
			ramp_colors = legend_sig.map(
				|l| match l {
					NoLegend => []
					Legend(spec) => match spec.ramp {
						NoRamp => []
						Ramp(r) => r.colors
					}
				},
			)
			ramp_labels = legend_sig.map(
				|l| match l {
					NoLegend => ("", "")
					Legend(spec) => match spec.ramp {
						NoRamp => ("", "")
						Ramp(r) => (r.min_label, r.max_label)
					}
				},
			)
			ramp_elem = Engine.when(
				ramp_colors.map(|cs| !cs.is_empty()),
				|| Primitive.static_box(
					{ layout: Primitive.Layout.{ dir: Column, gap: 3.0, w: Px(144.0) } },
					[
						Primitive.static_box(
							{ layout: Primitive.Layout.{ dir: Row, w: Pct(100.0), h: Px(10.0) } },
							[
								Engine.each(
									ramp_colors.map(|cs| Engine.Rows.by_position(cs.map_with_index(|c, idx| { idx, color: c }))),
									|row| {
										item = row.item()
										Primitive.box(
											{
												layout: Engine.const(Primitive.Layout.{ grow: 1.0, h: Px(10.0) }),
												paint: item.map(|e| mark_color_to_paint(e.color, Solid)),
											},
											[],
										)
									},
								),
							],
						),
						Primitive.static_box(
							{ layout: Primitive.Layout.{ dir: Row, justify: Between, w: Pct(100.0) } },
							[
								Ui.text_with(ramp_labels.map(|(lo, _)| lo), { style: Caption, tone: SecondaryText }),
								Ui.text_with(ramp_labels.map(|(_, hi)| hi), { style: Caption, tone: SecondaryText }),
							],
						),
					],
				),
				|| Ui.empty(),
			)
			swatches_elem = Engine.when(
				swatches.map(|ss| !ss.is_empty()),
				|| Primitive.static_box(
					{ layout: Primitive.Layout.{ dir: Column, gap: 4.0 } },
					[
						Engine.each(
							swatches.map(|ss| Engine.Rows.by_position(ss.map_with_index(|s, idx| { idx, swatch: s }))),
							|row| {
								item = row.item()
								Primitive.static_box(
									{ layout: Primitive.Layout.{ dir: Row, gap: 6.0, align: Center } },
									[
										Primitive.box(
											{
												layout: Engine.const(Primitive.Layout.{ w: Px(12.0), h: Px(12.0) }),
												paint: item.map(|e| mark_color_to_paint(e.swatch.color, e.swatch.dash)),
											},
											[],
										),
										Ui.text_with(
											item.map(|e| "${e.swatch.label}${dash_tag_label(e.swatch.dash)}"),
											{ style: Caption },
										),
									],
								)
							},
						),
					],
				),
				|| Ui.empty(),
			)
			sizes_elem = Engine.when(
				size_refs.map(|sr| !sr.is_empty()),
				|| Primitive.static_box(
					{ layout: Primitive.Layout.{ dir: Row, gap: 8.0, align: End } },
					[
						Engine.each(
							size_refs.map(|sr| Engine.Rows.by_position(sr.map_with_index(|s, idx| { idx, ref_item: s }))),
							|row| {
								item = row.item()
								Primitive.static_box(
									{ layout: Primitive.Layout.{ dir: Column, gap: 2.0, align: Center } },
									[
										Primitive.box(
											{
												layout: item.map(
													|e| {
														d = e.ref_item.diameter_dip.max(4.0).min(36.0)
														Primitive.Layout.{ w: Px(d), h: Px(d) }
													},
												),
												paint: item.map(
													|e| {
														d = e.ref_item.diameter_dip.max(4.0).min(36.0)
														Primitive.Paint.{
															fill_token: "@viz.5",
															border_token: "@map.separator",
															border_width: Uniform(1.0),
															radius: d * 0.5,
														}
													},
												),
											},
											[],
										),
										Ui.text_with(item.map(|e| e.ref_item.label), { style: Caption, tone: SecondaryText }),
									],
								)
							},
						),
					],
				),
				|| Ui.empty(),
			)
			hud_card(
				[
					Ui.text_with(title, { style: BodyStrong }),
					Engine.when(
						subtitle.map(|s| !s.is_empty()),
						|| Ui.text_with(subtitle, { style: Caption, tone: SecondaryText }),
						|| Ui.empty(),
					),
					ramp_elem,
					swatches_elem,
					sizes_elem,
					Engine.when(
						footnote.map(|s| !s.is_empty()),
						|| Ui.text_with(footnote, { style: Caption, tone: SecondaryText }),
						|| Ui.empty(),
					),
				],
				Column,
			)
		},
		|| Ui.empty(),
	)

build_attribution_hud : Str, [NoHandler, Handle(HandlerOf(ctx, {}))] -> List(Elem(ctx))
build_attribution_hud = |attribution, on_press| {
	if attribution.is_empty() {
		return []
	}
	content = match on_press {
		NoHandler =>
			Primitive.static_text_literal(
				attribution,
				{ style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary" } },
			)
		Handle(handler) =>
			Ui.link(
				Engine.const(attribution),
				{ on_press: handler.from_payload_by(Engine.const({}), |_, _| {}) },
			)
	}
	[hud_card([content], Row)]
}

wire_table_activate : Canvas.DataTableProps(ctx), Signal(ctx, Dict(Str, Geometry.WorldRect)), Signal(ctx, Geometry.WorldRect), [NoHandler, Handle(HandlerOf(ctx, Geometry.WorldRect))] -> Canvas.DataTableProps(ctx)
wire_table_activate = |table, feature_bounds, home_world, zoom_handler| match zoom_handler {
	NoHandler => table
	Handle(zoom) => {
		zoom_on_key = zoom.from_payload_by(
			{ bounds: feature_bounds, home: home_world }.Engine.Signal,
			|{ bounds, home }, key| bounds.get(key) ?? home,
		)
		combined = match table.on_activate {
			Ignore => Handle(zoom_on_key)
			Handle(existing) => Handle(existing.also(zoom_on_key))
		}
		{ ..table, on_activate: combined }
	}
}

# ---------------------------------------------------------------------------
# Expect Tests

geomap_mount_wire_bytes : (() -> Elem(Engine.Root)) -> List(U8)
geomap_mount_wire_bytes = |view| {
	(_, commands, _) = (EngineHost.driver(EngineHost.program_raw({ max_inflight: 0 }, |_| view())).init)([])
	commands
}

geomap_wire_contains : List(U8), Str -> Bool
geomap_wire_contains = |bytes, needle| Str.from_utf8_lossy(bytes).contains(needle)

## All 5 built-in cartographic palettes pass WCAG 2.2 SC 1.4.11 (>= 3.0 contrast)
## and Machado (2009) CVD CIEDE2000 (>= 10.0 across Normal, Protanopia, Deuteranopia, Tritanopia).
expect {
	vl = GeoMap.audit_palette(GeoMap.palette_colors(ViridisLight), GeoMap.light_canvas_bg, 10.0)
	vd = GeoMap.audit_palette(GeoMap.palette_colors(ViridisDark), GeoMap.dark_canvas_bg, 10.0)
	p5 = GeoMap.audit_palette(GeoMap.palette_colors(PuOr5), GeoMap.light_canvas_bg, 10.0)
	p7 = GeoMap.audit_palette(GeoMap.palette_colors(PuOr7), GeoMap.light_canvas_bg, 10.0)
	oi = GeoMap.audit_palette(GeoMap.palette_colors(OkabeIto), GeoMap.light_canvas_bg, 10.0)
	vl.passes
		and vd.passes
		and p5.passes
		and p7.passes
		and oi.passes
		and vl.min_contrast >= 3.0
		and vd.min_contrast >= 3.0
		and p5.min_contrast >= 3.0
		and p7.min_contrast >= 3.0
		and oi.min_contrast >= 3.0
		and vl.min_de_protan >= 10.0
		and vl.min_de_deutan >= 10.0
		and vl.min_de_tritan >= 10.0
		and oi.min_de_protan >= 10.0
		and oi.min_de_deutan >= 10.0
		and oi.min_de_tritan >= 10.0
}

## `audit_palette` rejects low-contrast custom palettes, CVD-colliding red/green pairs,
## duplicate colors, and degenerate (< 2 swatch) palettes.
expect {
	low_contrast = GeoMap.audit_palette(
		[Canvas.rgb(245, 240, 120), Canvas.rgb(40, 40, 120)],
		GeoMap.light_canvas_bg,
		10.0,
	)
	# Red and green with matched luminance look distinct in normal vision but collapse under deuteranopia.
	red_green = GeoMap.audit_palette(
		[Canvas.rgb(160, 50, 40), Canvas.rgb(72, 108, 40)],
		GeoMap.light_canvas_bg,
		10.0,
	)
	duplicate = GeoMap.audit_palette(
		[Canvas.rgb(20, 60, 120), Canvas.rgb(20, 60, 120)],
		GeoMap.light_canvas_bg,
		10.0,
	)
	empty = GeoMap.audit_palette([], GeoMap.light_canvas_bg, 10.0)
	singleton = GeoMap.audit_palette([Canvas.rgb(0, 74, 155)], GeoMap.light_canvas_bg, 10.0)
	!low_contrast.passes
		and low_contrast.min_contrast < 3.0
		and !red_green.passes
		and red_green.min_de_normal > 25.0
		and red_green.min_de_deutan < 10.0
		and !duplicate.passes
		and duplicate.min_de_normal == 0.0
		and !empty.passes
		and !singleton.passes
}

## CIEDE2000 satisfies identity, symmetry, black/white endpoints, and Machado gray invariance.
expect {
	black = Canvas.rgb(0, 0, 0)
	white = Canvas.rgb(255, 255, 255)
	blue = Canvas.rgb(0, 74, 155)
	orange = Canvas.rgb(202, 120, 8)
	gray = Canvas.rgb(128, 128, 128)
	de_same = GeoMap.ciede2000(blue, blue)
	de_bw = GeoMap.ciede2000(black, white)
	de_ab = GeoMap.ciede2000(blue, orange)
	de_ba = GeoMap.ciede2000(orange, blue)
	sim_p = GeoMap.simulate_cvd(Protanopia, gray)
	sim_d = GeoMap.simulate_cvd(Deuteranopia, gray)
	sim_t = GeoMap.simulate_cvd(Tritanopia, gray)
	gray_near = |c| (c.r.to_i32() - 128).abs() <= 1 and (c.g.to_i32() - 128).abs() <= 1 and (c.b.to_i32() - 128).abs() <= 1
	de_same == 0.0
		and (de_bw - 100.0).abs() < 0.01
		and (de_ab - de_ba).abs() < 1.0e-9
		and (GeoMap.contrast_ratio(black, white) - 21.0).abs() < 0.01
		and gray_near(sim_p)
		and gray_near(sim_d)
		and gray_near(sim_t)
}

## High-Contrast outline-width terciles map low/mid/high bins to `[1.0, 2.0, 3.0]` DIP.
expect {
	widths = GeoMap.tercile_stroke_widths([Ok(0), Ok(1), Ok(2), Ok(3), Ok(4), Ok(5), Err(Missing), Err(Insufficient)], 6)
	GeoMap.high_contrast_stroke_widths == [1.0, 2.0, 3.0]
		and widths == [1.0, 1.0, 2.0, 2.0, 3.0, 3.0, 1.0, 1.0]
}

## Classification modes (`EqualInterval`, `Quantile`, `NaturalBreaks`, `CustomBreaks`, `Categorical`)
## produce deterministic breaks, bin indices, legend stops, and safe empty/missing handling.
expect {
	eq = GeoMap.classify([Ok(0.0), Ok(25.0), Ok(50.0), Ok(75.0), Ok(100.0), Err(Missing)], EqualInterval(4), ViridisLight)
	qt = GeoMap.classify_values([1.0, 2.0, 3.0, 4.0, 100.0, 200.0, 300.0, 400.0], Quantile(4), ViridisLight)
	nb = GeoMap.classify_values([1.0, 2.0, 3.0, 50.0, 51.0, 52.0, 200.0, 201.0, 202.0], NaturalBreaks(3), PuOr5)
	cb = GeoMap.classify_values([5.0, 10.0, 30.0, 50.0, 99.0], CustomBreaks([10.0, 50.0]), PuOr5)
	cat = GeoMap.classify([Ok(0.0), Ok(2.0), Ok(9.0), Err(Insufficient)], Categorical, CategoricalTokens)
	empty_cls = GeoMap.classify([], Quantile(5), ViridisLight)
	eq.breaks == [25.0, 50.0, 75.0]
		and eq.bin_indices == [Ok(0), Ok(0), Ok(1), Ok(2), Ok(3), Err(Missing)]
		and eq.colors.get(5) == Ok(Token("@map.land"))
		and eq.stops.len() == 4
		and qt.breaks.len() == 3
		and qt.bin_indices.first() == Ok(Ok(0))
		and qt.bin_indices.last() == Ok(Ok(3))
		and nb.bin_indices == [Ok(0), Ok(0), Ok(0), Ok(1), Ok(1), Ok(1), Ok(2), Ok(2), Ok(2)]
		and cb.bin_indices == [Ok(0), Ok(0), Ok(1), Ok(1), Ok(2)]
		and cat.bin_indices == [Ok(0), Ok(2), Ok(1), Err(Insufficient)]
		and cat.colors.get(0) == Ok(Token("@viz.1"))
		and empty_cls.stops == []
}

## Proportional symbols use exact sqrt-area scaling (NO Flannery distortion) and
## sort draw order descending so smaller symbols paint atop larger ones.
expect {
	diams = GeoMap.proportional_diameters([100.0, 25.0, 0.0, -5.0], 2.0, 20.0)
	order = GeoMap.descending_draw_order([10.0, 50.0, 25.0])
	d0 = diams.get(0) ?? 0.0
	d1 = diams.get(1) ?? 0.0
	d2 = diams.get(2) ?? 1.0
	d3 = diams.get(3) ?? 1.0
	(d0 - 40.0).abs() < 0.01
		and (d1 - 20.0).abs() < 0.01
		and d2 == 0.0
		and d3 == 0.0
		and order == DrawOrder([1, 2, 0])
}

## `build_flow_arcs` separates `A -> B` and `B -> A` onto opposite sides of the chord,
## clamps widths to `width_range_dip`, preserves endpoints, and encodes dash indices.
expect {
	arcs = GeoMap.build_flow_arcs(
		[
			GeoMap.FlowRecord.{ id: 101, x0: 0.0, y0: 0.0, x1: 100.0, y1: 0.0, value: 100.0, dash: Solid },
			GeoMap.FlowRecord.{ id: 102, x0: 100.0, y0: 0.0, x1: 0.0, y1: 0.0, value: 25.0, dash: Dashed },
		],
		GeoMap.FlowArcConfig.{ curve_offset_ratio: 0.25, segments: 8, width_range_dip: (2.0, 10.0) },
	)
	# First arc midpoint is index 4; second arc midpoint is index 9 + 4 = 13.
	mid_ab_y = arcs.y.get(4) ?? 0.0
	mid_ba_y = arcs.y.get(13) ?? 0.0
	w_ab = arcs.widths.get(0) ?? 0.0
	w_ba = arcs.widths.get(1) ?? 0.0
	arcs.runs == [9, 18]
		and arcs.ids == [101, 102]
		and arcs.dash_indices == [0, 1]
		and mid_ab_y < -5.0
		and mid_ba_y > 5.0
		and (mid_ab_y + mid_ba_y).abs() < 0.01
		and (w_ab - 10.0).abs() < 0.01
		and (w_ba - 6.0).abs() < 0.01
		and arcs.arrow_x.len() == 2
		and arcs.arrow_y.len() == 2
		and arcs.arrow_rotations.len() == 2
}

## Full `GeoMap.map` mounts cleanly with all 8 declarative `MapLayer` kinds, `CustomLayer`,
## HUD chrome (jumps, selection count, zoom controls, legend, attribution), scale bar,
## `RectAndLasso`, `AnchoredTooltip`, and synchronized `SplitTableTwin` (`F6` + `Enter`-to-zoom).
expect {
	regions = Geometry.from_svg([{ id: 10, d: "M0 0 L40 0 L40 40 L0 40 Z" }, { id: 11, d: "M50 0 L90 0 L90 40 L50 40 Z" }]) ?? Geometry.unit_square
	atlas = Geometry.build([
		{ id: 0, path: [MoveTo(-0.5, -0.5), LineTo(0.5, -0.5), LineTo(0.5, 0.5), LineTo(-0.5, 0.5), Close] },
		{ id: 1, path: [MoveTo(0.0, 0.5), LineTo(0.5, -0.5), LineTo(-0.5, -0.5), Close] },
	])
		?? Geometry.unit_circle
	bytes = geomap_mount_wire_bytes(
		|| Engine.state(
			{
				viewport: Canvas.viewport_rest,
				selected: NoSelection,
				selected_ids: [10.U32],
			},
			|local| {
				on_viewport = local.set_value(
					|s, res| match res {
						Ok(change) => { ..s, viewport: change.viewport }
						Err(_) => s
					},
				)
				on_jump = local.set_value(|s, _| s)
				on_mark = local.set_value(|s, _| s)
				on_rect = local.set_value(|s, _| s)
				on_lasso = local.set_value(|s, _| s)
				on_clear = local.set_value(|s, _| { ..s, selected: NoSelection, selected_ids: [] })
				on_select = local.set_value(|s, sel| { ..s, selected: sel })
				GeoMap.map({
					description: Described({ label: Engine.const("National freight map"), details: Engine.const(Details("All 8 layers + table twin")) }),
					world: Engine.const(Canvas.world_rect(0.0, 0.0, 100.0, 60.0)),
					viewport: local.signal().map(|s| s.viewport),
					on_viewport,
					reference: "freight-map",
					test_id: "geo-map-canvas",
					scale_bar: ScaleBar({ meters_per_world_unit: 1000.0, units: Dual }),
					selection_gestures: RectAndLasso({ on_rect, on_lasso }),
					on_mark: Handle(on_mark),
					selection_count: local.signal().map(|s| s.selected_ids.len()),
					on_clear_selection: Handle(on_clear),
					jumps: [
						GeoMap.JumpPreset.{ id: "north", label: "North", bounds: Canvas.world_rect(0.0, 0.0, 45.0, 45.0), tooltip: "Zoom to North" },
					],
					on_jump: Handle(on_jump),
					legend: Engine.const(
						Legend(
							GeoMap.LegendSpec.{
								title: "Freight Volume",
								subtitle: "Tonnes / month",
								ramp: Ramp(GeoMap.LegendRamp.{ min_label: "0", max_label: "100", colors: GeoMap.palette_mark_colors(ViridisLight) }),
								swatches: [GeoMap.LegendSwatch.{ label: "Covered", color: Token("@viz.1"), dash: Dashed }],
								size_refs: [GeoMap.LegendSizeRef.{ label: "100t", diameter_dip: 18.0 }],
								footnote: "Synthetic test data",
							},
						),
					),
					attribution: "Map data: Test Atlas",
					hover_tooltip: AnchoredTooltip({
						anchor: Engine.const(Anchor(Ui.AnchorRect.{ x: 24.0, y: 16.0 })),
						content: Ui.text(Engine.const("Region 10")),
					}),
					layers: [
						RasterUnderlay({
							key: "underlay",
							quads: Engine.const([GeoMap.RasterQuad.{ x: 0.0, y: 0.0, w: 100.0, h: 60.0, image_id: 1 }]),
							images: Engine.const([Canvas.LayerImageEntry.{ id: 1, source: PackagedImage("base-tile") }]),
						}),
						BaseOutline({
							key: "base",
							geometry: Engine.const(InlineGeometry(regions)),
						}),
						Choropleth({
							key: "choropleth",
							geometry: Engine.const(InlineGeometry(regions)),
							values: Engine.const([Ok(24.0), Ok(88.0)]),
							classify: Quantile(2),
							palette: ViridisLight,
							a11y: Labelled({ name: "Regions", role_description: "region", labels: Engine.const(["North, 24", "South, 88"]) }),
						}),
						ProportionalSymbols({
							key: "hubs",
							symbol_atlas: Engine.const(InlineGeometry(atlas)),
							symbol_index: PerMark(Engine.const([0, 1])),
							x: Engine.const([20.0, 70.0]),
							y: Engine.const([20.0, 20.0]),
							values: Engine.const([100.0, 25.0]),
						}),
						FlowLines({
							key: "lanes",
							flows: Engine.const([GeoMap.FlowRecord.{ id: 1, x0: 20.0, y0: 20.0, x1: 70.0, y1: 20.0, value: 42.0, dash: Dotted }]),
						}),
						Coverage({
							key: "coverage",
							geometry: Engine.const(InlineGeometry(regions)),
							classes: Engine.const([0, 1]),
							swatches: [
								GeoMap.CoverageSwatch.{ label: "Direct", fill: Token("@viz.1"), dash: Solid, glyph_index: Glyph(0) },
								GeoMap.CoverageSwatch.{ label: "Partner", fill: Token("@viz.2"), dash: Dashed, glyph_index: Glyph(1) },
							],
							glyph_atlas: Atlas({
								geometry: Engine.const(InlineGeometry(atlas)),
								centroids_x: Engine.const([20.0, 70.0]),
								centroids_y: Engine.const([20.0, 20.0]),
							}),
						}),
						SelectionHighlight({
							key: "selected",
							geometry: Engine.const(InlineGeometry(regions)),
							selected_ids: local.signal().map(|s| s.selected_ids),
						}),
						Labels({
							key: "labels",
							x: Engine.const([20.0, 70.0]),
							y: Engine.const([20.0, 20.0]),
							text: Engine.const(["North", "South"]),
						}),
						CustomLayer({
							key: "custom-grid",
							kind: Rects({ x: Engine.const([1.0]), y: Same(Engine.const(1.0)), w: Same(Engine.const(2.0)), h: Same(Engine.const(2.0)) }),
							fill: Same(Engine.const(Token("@viz.3"))),
						}),
					],
					table_twin: SplitTableTwin({
						orientation: BelowCanvas,
						initial_map_dip: 360,
						feature_bounds: Engine.const(
							Dict.empty()
								.insert("10", Canvas.world_rect(0.0, 0.0, 40.0, 40.0))
								.insert("11", Canvas.world_rect(50.0, 0.0, 40.0, 40.0)),
						),
						table: {
							label: Engine.const("Map regions"),
							columns: [
								{ key: "name", heading: "Region", values: Engine.const(["North", "South"]) },
								{ key: "vol", heading: "Volume", values: Engine.const(["24", "88"]), align: End, numerals: Tabular },
							],
							ids: Ids(Engine.const([10, 11])),
							selected: local.signal().map(|s| s.selected),
							on_select,
						},
					}),
				})
			},
		),
	)
	geomap_wire_contains(bytes, "geo-map-canvas")
		and geomap_wire_contains(bytes, "canvas-scale-bar")
		and geomap_wire_contains(bytes, "@map.water")
		and geomap_wire_contains(bytes, "@map.land")
		and geomap_wire_contains(bytes, "@map.selection")
		and geomap_wire_contains(bytes, "@map.label")
		and geomap_wire_contains(bytes, "brush-change")
		and geomap_wire_contains(bytes, "lasso-change")
		and geomap_wire_contains(bytes, "Freight Volume")
		and geomap_wire_contains(bytes, "Map data: Test Atlas")
		and geomap_wire_contains(bytes, "canvas-with-table")
		and geomap_wire_contains(bytes, "F6")
}

## Viewport zoom helper clamps cleanly, and selection phase mappers forward Begin/Update/End/Cancel safely.
expect {
	base = Geometry.Viewport.uniform(10.0, -20.0, 4.0)
	zoomed_in = zoom_viewport_by(base, 2.0, { min: 1.0, max: 6.0 })
	zoomed_out = zoom_viewport_by(base, 0.1, { min: 1.0, max: 6.0 })
	rect = Canvas.world_rect(1.0, 2.0, 3.0, 4.0)
	pt = Primitive.LassoPoint.{ x: 5.0, y: 6.0 }
	brush_end = map_rect_selection(Ok(Primitive.BrushEvent.{ phase: End, axis: BrushXY, world: rect, dip: rect, mods: Primitive.KeyMods.{} }))
	brush_err = map_rect_selection(Err(InvalidAxis("bad")))
	lasso_end = map_lasso_selection(Ok(Primitive.LassoEvent.{ phase: End, world_points: [pt], dip_points: [pt], mods: Primitive.KeyMods.{} }))
	lasso_cancel = map_lasso_selection(Ok(Primitive.LassoEvent.{ phase: Cancel, world_points: [], dip_points: [], mods: Primitive.KeyMods.{} }))
	(zoomed_in.scale_x - 6.0).abs() < 0.01
		and (zoomed_in.tx - 15.0).abs() < 0.01
		and (zoomed_out.scale_x - 1.0).abs() < 0.01
		and (zoomed_out.ty - -5.0).abs() < 0.01
		and brush_end == RectEnd(rect)
		and brush_err == RectCancel
		and lasso_end == LassoEnd([pt])
		and lasso_cancel == LassoCancel
}

## Minimal `GeoMap.map` (no table twin, no legend, no tooltip, no zoom controls) compiles and mounts cleanly,
## and `compile_layers` expands `FlowLines` arrowheads and `Coverage` glyph atlases cleanly.
expect {
	regions = Geometry.unit_square
	compiled = GeoMap.compile_layers(
		[
			BaseOutline({ key: "base", geometry: Engine.const(InlineGeometry(regions)) }),
			FlowLines({
				key: "flows",
				flows: Engine.const([GeoMap.FlowRecord.{ id: 1, x0: 0.0, y0: 0.0, x1: 10.0, y1: 10.0, value: 5.0 }]),
			}),
			Coverage({
				key: "cov",
				geometry: Engine.const(InlineGeometry(regions)),
				classes: Engine.const([0]),
				swatches: [GeoMap.CoverageSwatch.{ label: "A", fill: Token("@viz.1"), glyph_index: Glyph(0) }],
				glyph_atlas: Atlas({
					geometry: Engine.const(InlineGeometry(Geometry.unit_circle)),
					centroids_x: Engine.const([5.0]),
					centroids_y: Engine.const([5.0]),
				}),
			}),
		],
		Engine.const(Canvas.viewport_rest),
		Engine.const(Bool.True),
	)
	minimal_bytes = geomap_mount_wire_bytes(
		|| Engine.state(
			Canvas.viewport_rest,
			|vp| GeoMap.map({
				description: Described({ label: Engine.const("Minimal map") }),
				world: Engine.const(Canvas.world_rect(0.0, 0.0, 10.0, 10.0)),
				viewport: vp.signal(),
				on_viewport: vp.set_value(
					|old, res| match res {
						Ok(c) => c.viewport
						Err(_) => old
					},
				),
				show_zoom_controls: Bool.False,
				layers: [
					BaseOutline({ key: "land", geometry: Engine.const(InlineGeometry(regions)) }),
				],
			}),
		),
	)
	compiled.len() == 5
		and geomap_wire_contains(minimal_bytes, "@map.water")
		and !geomap_wire_contains(minimal_bytes, "canvas-with-table")
}

## Issue #25: `GeoMap.map` stacks `selection_chip` below `jumps` in a `Column` inside `top_left` and wraps `top_left` + `top_right` zoom controls cleanly without overlap.
expect {
	regions = Geometry.unit_square
	hud_bytes = geomap_mount_wire_bytes(
		|| Engine.state(
			Canvas.viewport_rest,
			|vp| GeoMap.map({
				description: Described({ label: Engine.const("Narrow map") }),
				world: Engine.const(Canvas.world_rect(0.0, 0.0, 10.0, 10.0)),
				viewport: vp.signal(),
				on_viewport: vp.set_value(
					|old, res| match res {
						Ok(c) => c.viewport
						Err(_) => old
					},
				),
				jumps: [
					GeoMap.JumpPreset.{ id: "all", label: "All", bounds: Canvas.world_rect(0.0, 0.0, 10.0, 10.0) },
					GeoMap.JumpPreset.{ id: "north", label: "North", bounds: Canvas.world_rect(0.0, 0.0, 5.0, 5.0) },
				],
				selection_count: Engine.const(2),
				on_clear_selection: Handle(vp.set_value(|old, _| old)),
				show_zoom_controls: Bool.True,
				layers: [
					BaseOutline({ key: "land", geometry: Engine.const(InlineGeometry(regions)) }),
				],
			}),
		),
	)
	geomap_wire_contains(hud_bytes, "2 selected")
		and geomap_wire_contains(hud_bytes, "Clear")
		and geomap_wire_contains(hud_bytes, "Reset")
		and geomap_wire_contains(hud_bytes, "layout-wrap")
		and geomap_wire_contains(hud_bytes, "between")
		and geomap_wire_contains(hud_bytes, "column")
}
