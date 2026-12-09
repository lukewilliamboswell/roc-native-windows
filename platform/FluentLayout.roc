import Engine exposing [Attr, Elem, Handler, HandlerOf, Signal]
import FluentControls
import FluentTokens
import Primitive
import SystemFacts

## Pure-Roc Fluent 2 layout containers, scroll view, split pane and typography
## composed from `Primitive` `prim-*` elements and [FluentTokens], aligned with
## `docs/design/fluent/split-pane.md`, `docs/design/fluent/scroll-view.md` and
## `docs/design/fluent/tokens.json`. A whole window can be built as one
## `prim-box` scene that subscribes to `roc-system-facts` once at its root and
## passes `Signal(ctx, FluentTokens.Tokens)` down; the `hosted_*` variants carry
## their own subscription for use inside legacy layouts. Decoupled from `Ui`
## to avoid circular imports.
FluentLayout := [].{

	## Straight-alpha sRGB color (`#RRGGBBAA` on the wire).
	Rgba : SystemFacts.Rgba

	## Uniform, axis-paired or per-edge padding in device-independent pixels.
	Padding := [Uniform(U32), Axes({ x : U32, y : U32 }), Edges({ top : U32, right : U32, bottom : U32, left : U32 })].{
		from_numeral : Numeral -> Try(Padding, [InvalidNumeral(Str)])
		from_numeral = |numeral| {
			dip = U32.from_numeral(numeral)?
			Ok(Padding.Uniform(dip))
		}

		is_eq : Padding, Padding -> Bool
		is_eq = |left, right| FluentLayout.padding_edges(left) == FluentLayout.padding_edges(right)
	}

	## Natural, fixed-DIP, or available-space-filling sizing for containers.
	SizeSpec : [Natural, Fixed(U32), Fill]

	## Cross-axis alignment of children inside a stack.
	StackAlign : [Start, Center, End, Stretch]

	## Main-axis distribution of leftover space inside a stack.
	StackJustify : [Start, Center, End, SpaceBetween]

	## Stack spacing, padding, responsive breakpoint, cross-axis alignment and main-axis justification.
	StackProps := {
		spacing : U32 ?? 8,
		padding : Padding ?? 0,
		stack_below : U32 ?? 0,
		align : StackAlign ?? Start,
		justify : StackJustify ?? Start,
	}

	## Flow-wrapping layout properties in device-independent pixels.
	WrapProps := {
		spacing_x : U32 ?? 8,
		spacing_y : U32 ?? 8,
		padding : Padding ?? 0,
	}

	## Column track specification for a responsive grid container.
	GridColumns : [FixedColumns(U32), AutoFill({ min_width : U32 })]

	## Responsive grid layout properties in device-independent pixels.
	GridProps := {
		columns : GridColumns ?? FixedColumns(2),
		column_gap : U32 ?? 12,
		row_gap : U32 ?? 12,
		padding : Padding ?? 0,
	}

	## Surface fill of a panel: inset layer, elevated card, accent tint or the parent ground.
	PanelSurface : [Inset, Elevated, AccentTint, Transparent]

	## Border style of a panel: none, a decorative hairline or an outline.
	PanelBorder : [NoBorder, Subtle, Outline]

	## A padded surface for grouping related content. Zero minimum and maximum sizes mean unset.
	PanelProps := {
		surface : PanelSurface ?? Inset,
		border : PanelBorder ?? NoBorder,
		padding : Padding ?? 12,
		width : SizeSpec ?? Natural,
		min_width : U32 ?? 0,
		max_width : U32 ?? 0,
		height : SizeSpec ?? Natural,
		min_height : U32 ?? 0,
		radius : U32 ?? 0,
	}

	## Scrollable axis or axes of a scroll view.
	ScrollAxis : [Vertical, Horizontal, Both]

	## Independent scroll container properties in device-independent pixels.
	## A zero `max_height` means unbounded.
	ScrollViewProps := {
		axis : ScrollAxis ?? Vertical,
		height : SizeSpec ?? Fill,
		width : SizeSpec ?? Fill,
		padding : Padding ?? 0,
		min_height : U32 ?? 0,
		max_height : U32 ?? 0,
	}

	## Resolved Fluent 2 overlay scroll bar colors (`scroll-view.md` §2 and §4).
	ScrollBarTokens : {
		thumb : Rgba,
		thumb_hover : Rgba,
		thumb_pressed : Rgba,
		thumb_disabled : Rgba,
		track : Rgba,
		arrow : Rgba,
		arrow_hover : Rgba,
		arrow_pressed : Rgba,
		arrow_disabled : Rgba,
		high_contrast : Bool,
		reduced_motion : Bool,
	}

	## Direction of a split: `Horizontal` puts the panes side by side with a
	## vertical splitter bar; `Vertical` stacks them with a horizontal bar.
	SplitOrientation : [Horizontal, Vertical]

	## The split container's main-axis length in DIPs, once the host reports it.
	SplitExtent : [Unmeasured, Measured(F64)]

	## Controlled split position. The first pane's main-axis length is
	## `ratio * (extent - 16) + offset` DIPs: a pure proportion keeps the initial
	## proportion on window resize, and user adjustments only move `offset`, so
	## keyboard steps stay exact before the extent is known. Once the extent is
	## measured, adjustments settle on a fixed DIP size (`ratio == 0`).
	SplitValue : { ratio : F64, offset : F64, extent : SplitExtent }

	## Initial split position: a proportion of the space beside the splitter, or a fixed first-pane size in DIPs.
	SplitInitial : [Ratio(F64), Primary(U32)]

	## Which pane, if any, is collapsed. A collapsed pane unmounts together with the splitter.
	SplitCollapse : [Expanded, FirstCollapsed, SecondCollapsed]

	## Visual state of the splitter strip (`split-pane.md` §2).
	SplitterState : [Rest, Hover, Pressed, Dragging, Disabled]

	## Pointer phase of the splitter: idle, pressed without movement, or dragging.
	SplitterPhase : [Idle, Pressed, Dragging]

	## Resolved Fluent 2 splitter colors (`split-pane.md` §2 and §4).
	SplitterTokens : {
		rest : Rgba,
		hover : Rgba,
		pressed : Rgba,
		dragging : Rgba,
		disabled : Rgba,
		grip : Rgba,
		focus_outer : Rgba,
		focus_inner : Rgba,
		reduced_motion : Bool,
	}

	## Controlled resizable two-pane container. `on_change` receives every
	## drag, keyboard, accessibility and size update to `value`.
	SplitPaneProps(ctx) := {
		value : Signal(ctx, SplitValue),
		on_change : HandlerOf(ctx, SplitValue),
		orientation : SplitOrientation ?? Horizontal,
		min_first : U32 ?? 140,
		min_second : U32 ?? 180,
		collapsed : Signal(ctx, SplitCollapse) ?? Engine.const(Expanded),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		label : Signal(ctx, Str) ?? Engine.const("Splitter"),
		height : SizeSpec ?? Fill,
	}

	## Uncontrolled resizable two-pane split container properties in
	## device-independent pixels, matching `Ui.SplitPaneProps`.
	UncontrolledSplitPaneProps := {
		orientation : SplitOrientation ?? Horizontal,
		initial_primary : U32 ?? 260,
		min_primary : U32 ?? 140,
		min_secondary : U32 ?? 180,
		height : SizeSpec ?? Fill,
	}

	## Named entries of the Fluent 2 type ramp (`tokens.json` `typography.ramp`).
	TypeRamp : [Caption, Body, BodyStrong, BodyLarge, BodyLargeStrong, Subtitle, Title, TitleLarge, Display]

	## A resolved type ramp entry: DirectWrite family, size, weight and design line height in DIPs.
	RampStyle : {
		font_family : Str,
		font_size : F32,
		font_weight : U16,
		line_height : F32,
	}

	## Typography role of a label.
	TextStyle : [Body, BodyStrong, Caption, Heading, Subtitle, Title, Display, Monospace]

	## Semantic foreground tone of a label.
	TextTone : [PrimaryText, SecondaryText, AccentText, PositiveText, WarningText, CriticalText]

	## A static TrueType (.ttf) or OpenType CFF (.otf) face in the app's assets directory.
	PackagedFontProps := {
		asset : Str,
		family : Str,
		face : [Regular, Bold, Italic, BoldItalic] ?? Regular,
	}

	## Typography for a label. The role supplies size and the Windows fallback.
	TextFont : [SystemFont, PackagedFont(PackagedFontProps)]

	## Wrapped text or a single line with an ellipsis when it does not fit.
	TextProps := {
		overflow : [Wrap, EllipsizeEnd] ?? Wrap,
		style : TextStyle ?? Body,
		tone : TextTone ?? PrimaryText,
		align : [Start, Center, End] ?? Start,
		numerals : [Proportional, Tabular] ?? Proportional,
		font : TextFont ?? SystemFont,
		width : [Natural, Fill] ?? Natural,
	}

	## Persistent feedback that announces a changed message politely, or stays quiet.
	StatusTextProps := { announcement : [Polite, Quiet] ?? Polite, text : TextProps ?? {} }

	# --- Geometry and motion constants ---

	## Splitter strip thickness: hit target and hover plate (`split-pane.md` §1).
	splitter_strip_dip : F64
	splitter_strip_dip = 16.0

	## Splitter keyboard and accessibility step (`KeyboardIncrement`, `split-pane.md` §3).
	splitter_step_dip : F64
	splitter_step_dip = 8.0

	## Opacity of the splitter grip while disabled (`split-pane.md` §2).
	splitter_disabled_grip_opacity : F32
	splitter_disabled_grip_opacity = 0.45

	## Scroll bar width including its arrow buttons (`ScrollBarSize`).
	scroll_bar_dip : U32
	scroll_bar_dip = 12

	## Visible thumb thickness while collapsed (2) and expanded (6) (`scroll-view.md` §1).
	scroll_thumb_rest_dip : U32
	scroll_thumb_rest_dip = 2

	scroll_thumb_expanded_dip : U32
	scroll_thumb_expanded_dip = 6

	## Minimum thumb length (`ScrollBarVerticalThumbMinHeight`).
	scroll_thumb_min_dip : U32
	scroll_thumb_min_dip = 30

	## One scroll line for arrow buttons and arrow keys (`ScrollViewerLineDelta`).
	scroll_line_dip : U32
	scroll_line_dip = 16

	# --- Containers ---

	## Lay out children vertically.
	vstack : StackProps, List(Elem(ctx)) -> Elem(ctx)
	vstack = |props, children| Primitive.box(
		{ layout: Engine.const(FluentLayout.stack_layout(Column, props)) },
		children,
	)

	## Lay out children horizontally, or vertically below a configured width in DIP.
	hstack : StackProps, List(Elem(ctx)) -> Elem(ctx)
	hstack = |props, children| Primitive.box(
		{ layout: Engine.const(FluentLayout.stack_layout(Row, props)) },
		children,
	)

	## A transparent flexible spacer that absorbs leftover space along a stack's main axis.
	spacer : () -> Elem(ctx)
	spacer = || Primitive.box({ layout: Engine.const(Primitive.Layout.{ grow: 1.0 }) }, [])

	## Give a child a weighted share of leftover space along its parent stack's main axis.
	flex : U32, Elem(ctx) -> Elem(ctx)
	flex = |weight, child| Primitive.box(
		{ layout: Engine.const(Primitive.Layout.{ dir: Column, align: Stretch, grow: weight.max(1).to_f32() }) },
		[child],
	)

	## Lay out children left-to-right, wrapping onto the next run when a child exceeds the available width.
	wrap : WrapProps, List(Elem(ctx)) -> Elem(ctx)
	wrap = |props, children| Primitive.box(
		{
			layout: Engine.const(FluentLayout.wrap_layout(props)),
		},
		children,
	)

	## Lay out children in equal-width column tracks with equalized row heights.
	grid : GridProps, List(Elem(ctx)) -> Elem(ctx)
	grid = |props, children| Primitive.box(
		{
			layout: Engine.const(FluentLayout.grid_layout(props)),
			extra_attrs: [Engine.attr("spec-kind", "grid")],
		},
		children,
	)

	## A padded Fluent 2 surface (`background.layer.default` inset, `background.card.default`
	## elevated card, accent tint or transparent) with an optional card or surface stroke.
	panel : PanelProps, Elem(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	panel = |props, content, tokens| Primitive.box(
		{
			layout: Engine.const(FluentLayout.panel_layout(props)),
			paint: tokens.map(|t| FluentLayout.panel_paint(props.surface, props.border, props.radius, t)),
			extra_attrs: [Engine.attr("spec-kind", "panel")],
		},
		[content],
	)

	## Self-hosted panel for legacy layouts. Keeps `content : Elem(ctx)` directly
	## under the `prim-box` and paints the surface from a full-size, absolutely
	## positioned theme-carrier child that subscribes to `roc-system-facts`.
	hosted_panel : PanelProps, Elem(ctx) -> Elem(ctx)
	hosted_panel = |props, content| {
		surface = FluentControls.with_system_facts(
			|facts, facts_attr| Primitive.box(
				{
					layout: Engine.const(FluentLayout.fill_layer_layout),
					paint: facts.map(|f| FluentLayout.panel_paint(props.surface, props.border, props.radius, FluentTokens.derive(f))),
					extra_attrs: [Engine.attr("spec-kind", "panel-theme"), facts_attr],
				},
				[],
			),
		)
		Primitive.box(
			{
				layout: Engine.const(FluentLayout.panel_layout(props)),
				extra_attrs: [Engine.attr("spec-kind", "panel")],
			},
			[surface, content],
		)
	}

	## A Fluent 2 scroll view (`scroll-view.md`): a `prim-scroll` viewport
	## carrying the overlay scroll bar colors, geometry and timings as `sv-*`
	## attributes with `spec-kind="scroll-view"`.
	scroll_view : ScrollViewProps, Elem(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	scroll_view = |props, content, tokens| Primitive.scroll(
		{
			axis: FluentLayout.scroll_axis(props.axis),
			layout: Engine.const(FluentLayout.scroll_view_layout(props)),
			extra_attrs: scroll_view_static_attrs({}).concat(scroll_bar_attrs(tokens.map(FluentLayout.scroll_bar_tokens))),
		},
		[content],
	)

	## Self-hosted scroll view for legacy layouts. Keeps `content : Elem(ctx)`
	## in the viewport and carries live `sv-*` colors on a zero-sized
	## `spec-kind="scroll-view-theme"` child subscribed to `roc-system-facts`.
	hosted_scroll_view : ScrollViewProps, Elem(ctx) -> Elem(ctx)
	hosted_scroll_view = |props, content| {
		theme_carrier = FluentControls.with_system_facts(
			|facts, facts_attr| Primitive.box(
				{
					layout: Engine.const(Primitive.Layout.{ pos: Absolute, w: Px(0.0), h: Px(0.0) }),
					extra_attrs: [Engine.attr("spec-kind", "scroll-view-theme"), facts_attr]
						.concat(scroll_bar_attrs(facts.map(|f| FluentLayout.scroll_bar_tokens(FluentTokens.derive(f))))),
				},
				[],
			),
		)
		Primitive.scroll(
			{
				axis: FluentLayout.scroll_axis(props.axis),
				layout: Engine.const(FluentLayout.scroll_view_layout(props)),
				extra_attrs: scroll_view_static_attrs({}).concat(scroll_bar_attrs(Engine.const(FluentLayout.scroll_bar_tokens(FluentTokens.default_light)))),
			},
			[theme_carrier, content],
		)
	}

	## A Fluent 2 resizable two-pane container (`split-pane.md`): a 16 DIP
	## splitter strip with a centred 4 x 24 grip pill, transparent at rest,
	## `controlAlt` hover/press/drag plates, resize cursor, pointer capture,
	## 8 DIP keyboard steps, Home/End limits, Escape to cancel a drag and a
	## `RangeValue` accessibility value of the first pane's size.
	split_pane : SplitPaneProps(ctx), Elem(ctx), Elem(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	split_pane = |props, first, second, tokens| {
		strip = splitter_view({
			value: props.value,
			on_change: props.on_change,
			orientation: props.orientation,
			min_first: props.min_first,
			min_second: props.min_second,
			enabled: props.enabled,
			label: props.label,
			tokens,
			on_system_facts: NoHandler,
		})
		split_pane_view(props, first, second, strip)
	}

	## Self-hosted split pane for legacy layouts: the panes stay in the caller's
	## context and only the splitter strip subscribes to `roc-system-facts`.
	hosted_split_pane : SplitPaneProps(ctx), Elem(ctx), Elem(ctx) -> Elem(ctx)
	hosted_split_pane = |props, first, second| {
		strip = FluentControls.with_system_facts_handler(
			|facts, on_facts| splitter_view({
				value: props.value.lift(),
				on_change: props.on_change.lift(),
				orientation: props.orientation,
				min_first: props.min_first,
				min_second: props.min_second,
				enabled: props.enabled.lift(),
				label: props.label.lift(),
				tokens: facts.map(FluentTokens.derive),
				on_system_facts: Handle(on_facts),
			}),
		)
		split_pane_view(props, first, second, strip)
	}

	## Self-hosted uncontrolled split pane matching `Ui.split_pane`. Keeps both
	## `Elem(ctx)` panes directly in `ctx` under a `prim-box` carrying
	## `spec-kind="split-pane"`, `split-orientation`, `split-initial-primary`,
	## `split-min-primary`, `split-min-secondary`, and `split-height`, plus a
	## zero-sized `spec-kind="split-theme"` child subscribed to `roc-system-facts`.
	hosted_uncontrolled_split_pane : UncontrolledSplitPaneProps, Elem(ctx), Elem(ctx) -> Elem(ctx)
	hosted_uncontrolled_split_pane = |props, primary, secondary| {
		orientation = props.orientation
		initial = FluentLayout.clamp_split_value(
			FluentLayout.split_value(Primary(props.initial_primary)),
			props.min_primary,
			props.min_secondary,
		)
		layouts = FluentLayout.split_pane_layouts(initial, Expanded, orientation, props.min_primary, props.min_secondary)
		pane = |layout, content| Primitive.box(
			{
				layout: Engine.const(layout),
				paint: Engine.const(Primitive.Paint.{ clip: Bool.True }),
			},
			[content],
		)
		theme_carrier = FluentControls.with_system_facts(
			|facts, facts_attr| Primitive.box(
				{
					layout: Engine.const(Primitive.Layout.{ pos: Absolute, w: Px(0.0), h: Px(0.0) }),
					extra_attrs: [Engine.attr("spec-kind", "split-theme"), facts_attr]
						.concat(splitter_theme_attrs(facts.map(|f| FluentLayout.splitter_tokens(FluentTokens.derive(f))))),
				},
				[],
			),
		)
		Primitive.box(
			{
				layout: Engine.const(split_container_layout(orientation, props.height)),
				paint: Engine.const(Primitive.Paint.{ clip: Bool.True }),
				extra_attrs: [
					Engine.attr("spec-kind", "split-pane"),
					Engine.attr("split-orientation", if (orientation == Horizontal) "horizontal" else "vertical"),
					Engine.attr("split-initial-primary", props.initial_primary.to_str()),
					Engine.attr("split-min-primary", props.min_primary.to_str()),
					Engine.attr("split-min-secondary", props.min_secondary.to_str()),
					Engine.attr("split-height", size_spec_word(props.height)),
				].concat(splitter_theme_attrs(Engine.const(FluentLayout.splitter_tokens(FluentTokens.default_light)))),
			},
			[
				theme_carrier,
				pane(layouts.first, primary),
				pane(layouts.second, secondary),
			],
		)
	}

	# --- Typography ---

	## A Body label whose text follows a signal.
	text : Signal(ctx, Str), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	text = |value, tokens| FluentLayout.text_with(value, {}, tokens)

	## A Fluent 2 type-ramp label with a semantic tone. The full caption remains
	## available to assistive technology when the display truncates it.
	text_with : Signal(ctx, Str), TextProps, Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	text_with = |value, props, tokens| Primitive.text(
		value,
		{
			layout: Engine.const(text_layout(props)),
			style: tokens.map(|t| FluentLayout.text_paint(props, t)),
		},
	)

	## A `Role::Status` label that announces a changed message without moving
	## focus: `a11y-live="polite"` for `Polite`, no live region for `Quiet`.
	status_text : Signal(ctx, Str), StatusTextProps, Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	status_text = |message, props, tokens| Primitive.text(
		message,
		{
			layout: Engine.const(text_layout(props.text)),
			style: tokens.map(|t| FluentLayout.text_paint(props.text, t)),
			a11y: Engine.const(FluentLayout.status_a11y(props.announcement)),
		},
	)

	## Self-hosted Body label for legacy layouts.
	hosted_text : Signal(ctx, Str) -> Elem(ctx)
	hosted_text = |value| FluentLayout.hosted_text_with(value, {})

	## Self-hosted type-ramp label for legacy layouts, wrapped in a single outer
	## `prim-box` so it satisfies `Engine.table_view` single-element row contracts.
	hosted_text_with : Signal(ctx, Str), TextProps -> Elem(ctx)
	hosted_text_with = |value, props| Primitive.box(
		{
			layout: Engine.const(text_layout(props)),
			extra_attrs: [Engine.attr("spec-kind", "text")]
				.concat(text_width_attrs(props))
				.concat(text_font_attrs(props.font)),
		},
		[
			FluentControls.with_system_facts(
				|facts, facts_attr| Primitive.box(
					{
						layout: Engine.const(text_layout(props)),
						extra_attrs: [facts_attr],
					},
					[FluentLayout.text_with(value.lift(), props, facts.map(FluentTokens.derive))],
				),
			),
		],
	)

	## Self-hosted status label for legacy layouts, wrapped in a single outer
	## `prim-box` carrying `spec-kind="status-text"`.
	hosted_status_text : Signal(ctx, Str), StatusTextProps -> Elem(ctx)
	hosted_status_text = |message, props| Primitive.box(
		{
			layout: Engine.const(text_layout(props.text)),
			extra_attrs: [
				Engine.attr("spec-kind", "status-text"),
				Engine.attr("announcement", if (props.announcement == Polite) "polite" else "quiet"),
			]
				.concat(text_width_attrs(props.text))
				.concat(text_font_attrs(props.text.font)),
		},
		[
			FluentControls.with_system_facts(
				|facts, facts_attr| Primitive.box(
					{
						layout: Engine.const(text_layout(props.text)),
						extra_attrs: [facts_attr],
					},
					[FluentLayout.status_text(message.lift(), props, facts.map(FluentTokens.derive))],
				),
			),
		],
	)

	# --- Pure helpers (exported for unit testing) ---

	## Expand padding to per-edge DIPs.
	padding_edges : Padding -> { top : U32, right : U32, bottom : U32, left : U32 }
	padding_edges = |padding| match padding {
		Uniform(all) => { top: all, right: all, bottom: all, left: all }
		Axes({ x, y }) => { top: y, right: x, bottom: y, left: x }
		Edges(edges) => edges
	}

	## Expand padding to `prim-*` layout edges.
	padding_dips : Padding -> Primitive.Edges
	padding_dips = |padding| {
		{ top, right, bottom, left } = FluentLayout.padding_edges(padding)
		Primitive.Edges.{ top: top.to_f32(), right: right.to_f32(), bottom: bottom.to_f32(), left: left.to_f32() }
	}

	## Map stack props onto a `prim-box` flex layout in the given direction.
	stack_layout : Primitive.Direction, StackProps -> Primitive.Layout
	stack_layout = |dir, props| Primitive.Layout.{
		dir,
		gap: props.spacing.to_f32(),
		pad: FluentLayout.padding_dips(props.padding),
		align: props.align,
		justify: match props.justify {
			Start => Start
			Center => Center
			End => End
			SpaceBetween => Between
		},
		stack_below: if (dir == Row) props.stack_below.to_f32() else 0.0,
	}

	## Map wrap props onto a `prim-box` wrapping row layout with independent horizontal and vertical gaps.
	wrap_layout : WrapProps -> Primitive.Layout
	wrap_layout = |props| Primitive.Layout.{
		dir: Row,
		col_gap: props.spacing_x.to_f32(),
		row_gap: props.spacing_y.to_f32(),
		pad: FluentLayout.padding_dips(props.padding),
		align: Start,
		wrap: Bool.True,
	}

	## Map grid props onto a `prim-box` CSS Grid layout with equal-height rows.
	grid_layout : GridProps -> Primitive.Layout
	grid_layout = |props| Primitive.Layout.{
		grid_columns: match props.columns {
			FixedColumns(count) => FixedColumns(count.max(1))
			AutoFill({ min_width }) => AutoFill(min_width.max(1).to_f32())
		},
		col_gap: props.column_gap.to_f32(),
		row_gap: props.row_gap.to_f32(),
		pad: FluentLayout.padding_dips(props.padding),
		align: Stretch,
	}

	## Map panel sizing and padding onto a `prim-box` column layout.
	panel_layout : PanelProps -> Primitive.Layout
	panel_layout = |props| {
		base = Primitive.Layout.{
			dir: Column,
			align: Stretch,
			pad: FluentLayout.padding_dips(props.padding),
			min_w: optional_px(props.min_width),
			max_w: optional_px(props.max_width),
			min_h: optional_px(props.min_height),
		}
		with_width = match props.width {
			Natural => base
			Fixed(dip) => { ..base, w: Px(dip.to_f32()) }
			Fill => { ..base, w: Pct(100.0) }
		}
		match props.height {
			Natural => with_width
			Fixed(dip) => { ..with_width, h: Px(dip.to_f32()) }
			Fill => { ..with_width, grow: 1.0 }
		}
	}

	## Resolve a panel's fill, border and radius from [FluentTokens.Tokens].
	## Light/Dark use `layer_default` (Inset), `card` (Elevated), 13 % `accent_fill`
	## over `window` (AccentTint), `stroke` (Subtle) and `surface_stroke_default` (Outline).
	## Contrast themes fill with `window` and draw `windowText` borders: 1 DIP Subtle, 2 DIP Outline.
	panel_paint : PanelSurface, PanelBorder, U32, FluentTokens.Tokens -> Primitive.Paint
	panel_paint = |surface, border, radius, tokens| {
		fill = match surface {
			Transparent => NoFill
			_ if tokens.high_contrast => Color(tokens.window)
			Inset => Color(tokens.layer_default)
			Elevated => Color(tokens.card)
			AccentTint => Color(FluentTokens.mix(tokens.window, tokens.accent_fill, 13))
		}
		(border_color, border_width) = match border {
			NoBorder => (NoBorder, 0.0)
			Subtle => (Color(tokens.stroke), 1.0)
			Outline => (Color(tokens.surface_stroke_default), if (tokens.high_contrast) 2.0 else 1.0)
		}
		Primitive.Paint.{
			fill,
			border_color,
			border_width: Uniform(border_width),
			radius: radius.to_f32(),
		}
	}

	## Map scroll view sizing and padding onto its `prim-scroll` viewport. The
	## minimum size defaults to zero so a filling viewport can shrink below its
	## content and scroll.
	scroll_view_layout : ScrollViewProps -> Primitive.Layout
	scroll_view_layout = |props| {
		base = Primitive.Layout.{
			dir: Column,
			align: Stretch,
			pad: FluentLayout.padding_dips(props.padding),
			min_w: Px(0.0),
			min_h: Px(props.min_height.to_f32()),
			max_h: optional_px(props.max_height),
		}
		with_height = match props.height {
			Natural => base
			Fixed(dip) => { ..base, h: Px(dip.to_f32()) }
			Fill => { ..base, grow: 1.0 }
		}
		match props.width {
			Natural => with_height
			Fixed(dip) => { ..with_height, w: Px(dip.to_f32()) }
			Fill => { ..with_height, w: Pct(100.0) }
		}
	}

	## Map a scroll view axis onto the `prim-scroll` axis.
	scroll_axis : ScrollAxis -> Primitive.ScrollAxis
	scroll_axis = |axis| match axis {
		Vertical => Y
		Horizontal => X
		Both => Both
	}

	## Resolve overlay scroll bar colors from [FluentTokens.Tokens] (`tokens.scroll_view`).
	scroll_bar_tokens : FluentTokens.Tokens -> ScrollBarTokens
	scroll_bar_tokens = |tokens| {
		sv = tokens.scroll_view
		{
			thumb: sv.thumb,
			thumb_hover: sv.thumb_hover,
			thumb_pressed: sv.thumb_pressed,
			thumb_disabled: sv.thumb_disabled,
			track: sv.track,
			arrow: sv.arrow,
			arrow_hover: sv.arrow_hover,
			arrow_pressed: sv.arrow_pressed,
			arrow_disabled: sv.arrow_disabled,
			high_contrast: tokens.high_contrast,
			reduced_motion: tokens.reduced_motion,
		}
	}

	## Resolve splitter colors from [FluentTokens.Tokens] (`tokens.split_pane`).
	splitter_tokens : FluentTokens.Tokens -> SplitterTokens
	splitter_tokens = |tokens| {
		sp = tokens.split_pane
		{
			rest: sp.rest,
			hover: sp.hover,
			pressed: sp.pressed,
			dragging: sp.dragging,
			disabled: sp.disabled,
			grip: sp.grip,
			focus_outer: tokens.focus_outer,
			focus_inner: tokens.focus_inner,
			reduced_motion: tokens.reduced_motion,
		}
	}

	## Resolve the splitter state with precedence Disabled > Dragging > Pressed > Hover > Rest.
	splitter_visual_state : Bool, Bool, SplitterPhase -> SplitterState
	splitter_visual_state = |enabled, hovered, phase|
		if !enabled {
			Disabled
		} else {
			match phase {
				Dragging => Dragging
				Pressed => Pressed
				Idle => if (hovered) Hover else Rest
			}
		}

	## The strip fill for a splitter state.
	splitter_fill : SplitterTokens, SplitterState -> Rgba
	splitter_fill = |tokens, state| match state {
		Rest => tokens.rest
		Hover => tokens.hover
		Pressed => tokens.pressed
		Dragging => tokens.dragging
		Disabled => tokens.disabled
	}

	## Build an initial split value. Ratios are clamped to `0..=1`.
	split_value : SplitInitial -> SplitValue
	split_value = |initial| match initial {
		Ratio(ratio) => { ratio: unit_clamp(ratio), offset: 0.0, extent: Unmeasured }
		Primary(dip) => { ratio: 0.0, offset: dip.to_f64(), extent: Unmeasured }
	}

	## Record the container's reported content box as the split's main-axis extent.
	measure_split_extent : SplitValue, { width : U32, height : U32 }, SplitOrientation -> SplitValue
	measure_split_extent = |value, size, orientation| {
		length = match orientation {
			Horizontal => size.width
			Vertical => size.height
		}
		{ ..value, extent: Measured(length.to_f64()) }
	}

	## The first pane's main-axis length in DIPs, when it is known without layout:
	## a fixed size, or any position once the extent is measured.
	split_first_length : SplitValue -> [Unknown, Length(F64)]
	split_first_length = |value|
		if value.ratio == 0.0 {
			Length(value.offset)
		} else {
			match value.extent {
				Measured(total) => Length(value.ratio * (total - FluentLayout.splitter_strip_dip).max(0.0) + value.offset)
				Unmeasured => Unknown
			}
		}

	## The largest first-pane length, `extent - 16 - min_second` but never below
	## `min_first`, so a container too small for both minimums gives the first
	## pane its minimum and clips the second.
	split_max_length : SplitValue, U32, U32 -> [Unbounded, Bounded(F64)]
	split_max_length = |value, min_first, min_second| match value.extent {
		Measured(total) => Bounded((total - FluentLayout.splitter_strip_dip - min_second.to_f64()).max(min_first.to_f64()))
		Unmeasured => Unbounded
	}

	## Clamp an adjusted split value to `[min_first, extent - 16 - min_second]`.
	## With a measured extent the result is a fixed DIP size (the user-adjusted
	## size the spec keeps across window resizes). Before measurement only the
	## anchored positions (`ratio` 0 or 1) can be clamped exactly; pane minimum
	## sizes in the layout keep the splitter inside the container meanwhile.
	clamp_split_value : SplitValue, U32, U32 -> SplitValue
	clamp_split_value = |value, min_first, min_second| {
		low = min_first.to_f64()
		ratio = unit_clamp(value.ratio)
		normalized = { ..value, ratio }
		match FluentLayout.split_first_length(normalized) {
			Length(length) => {
				high = match FluentLayout.split_max_length(normalized, min_first, min_second) {
					Bounded(max) => max
					Unbounded => length.max(low)
				}
				{ ..normalized, ratio: 0.0, offset: length.max(low).min(high) }
			}
			Unknown =>
				if ratio == 1.0 {
					{ ..normalized, offset: normalized.offset.min(-min_second.to_f64()) }
				} else {
					normalized
				}
		}
	}

	## Apply a key press to a focused splitter (`split-pane.md` §3): Left/Right
	## (`Horizontal`) or Up/Down (`Vertical`) move by 8 DIP, Shift or Ctrl add no
	## larger step, Home/End jump to the first pane's minimum/maximum, and other
	## keys or Alt/Win chords are ignored.
	step_split_key : SplitValue, Primitive.KeyEvent, SplitOrientation, U32, U32 -> Try(SplitValue, [Ignored])
	step_split_key = |value, key_ev, orientation, min_first, min_second| {
		if key_ev.mods.alt or key_ev.mods.meta {
			return Err(Ignored)
		}
		step = FluentLayout.splitter_step_dip
		target = match key_ev.key {
			"ArrowLeft" if orientation == Horizontal => { ..value, offset: value.offset - step }
			"ArrowRight" if orientation == Horizontal => { ..value, offset: value.offset + step }
			"ArrowUp" if orientation == Vertical => { ..value, offset: value.offset - step }
			"ArrowDown" if orientation == Vertical => { ..value, offset: value.offset + step }
			"Home" => { ..value, ratio: 0.0, offset: min_first.to_f64() }
			"End" => { ..value, ratio: 1.0, offset: -min_second.to_f64() }
			_ => return Err(Ignored)
		}
		Ok(FluentLayout.clamp_split_value(target, min_first, min_second))
	}

	## Move a split by a pointer drag along its axis from `origin` to `current`
	## (absolute DIPs), snapping to whole DIPs truncated toward zero (`DragIncrement` 1).
	split_drag_value : SplitValue, F64, F64, U32, U32 -> SplitValue
	split_drag_value = |start, origin, current, min_first, min_second| {
		delta = truncate_dip(current - origin)
		FluentLayout.clamp_split_value({ ..start, offset: start.offset + delta }, min_first, min_second)
	}

	## Apply a UIA `RangeValue` action: Increment/Decrement step 8 DIP and
	## `SetValue` sets the first pane's size in DIPs.
	apply_split_a11y_action : SplitValue, Primitive.A11yActionEvent, U32, U32 -> Try(SplitValue, [Ignored])
	apply_split_a11y_action = |value, action, min_first, min_second| {
		step = FluentLayout.splitter_step_dip
		target = match action {
			Increment => { ..value, offset: value.offset + step }
			Decrement => { ..value, offset: value.offset - step }
			SetValue(dip) => { ..value, ratio: 0.0, offset: dip }
			Click | Expand | Collapse | MarkClick(_) | MarkFocus(_) => return Err(Ignored)
		}
		Ok(FluentLayout.clamp_split_value(target, min_first, min_second))
	}

	## Flex layouts of both pane slots. A split `ratio * (extent - 16) + offset`
	## is encoded exactly without knowing the extent: grow weights `ratio` and
	## `1 - ratio` share the space beside the strip, and a positive offset becomes
	## first-pane basis `offset / (1 - ratio)` (a negative one second-pane basis
	## `-offset / ratio`). Pane minimum sizes clamp the splitter in layout.
	split_pane_layouts : SplitValue, SplitCollapse, SplitOrientation, U32, U32 -> { first : Primitive.Layout, second : Primitive.Layout }
	split_pane_layouts = |value, collapse, orientation, min_first, min_second| {
		slot = |basis, grow, minimum| {
			base = Primitive.Layout.{ dir: Column, align: Stretch, grow: grow.to_f32_wrap(), shrink: 1.0 }
			match orientation {
				Horizontal => { ..base, w: Px(basis.to_f32_wrap()), min_w: Px(minimum.to_f32_wrap()) }
				Vertical => { ..base, h: Px(basis.to_f32_wrap()), min_h: Px(minimum.to_f32_wrap()) }
			}
		}
		filling = slot(0.0, 1.0, 0.0)
		match collapse {
			FirstCollapsed => { first: filling, second: filling }
			SecondCollapsed => { first: filling, second: filling }
			Expanded => {
				ratio = unit_clamp(value.ratio)
				offset = value.offset
				(first_basis, second_basis) =
					if offset >= 0.0 {
						(if (ratio < 1.0) offset / (1.0 - ratio) else offset, 0.0)
					} else {
						(0.0, if (ratio > 0.0) -offset / ratio else -offset)
					}
				{
					first: slot(first_basis, ratio, min_first.to_f64()),
					second: slot(second_basis, 1.0 - ratio, min_second.to_f64()),
				}
			}
		}
	}

	## Resolve a type ramp entry from `tokens.json`. Families follow the optical
	## size: `Small` (caption), `Text` (body sizes) and `Display` (subtitle and up),
	## taken from the derived typography so non-Segoe UI fonts carry through.
	type_ramp_style : TypeRamp, FluentTokens.Typography -> RampStyle
	type_ramp_style = |ramp, typography| {
		small = typography.caption.font_family
		body = typography.body.font_family
		display = typography.title.font_family
		match ramp {
			Caption => { font_family: small, font_size: 12.0, font_weight: 400, line_height: 16.0 }
			Body => { font_family: body, font_size: 14.0, font_weight: 400, line_height: 20.0 }
			BodyStrong => { font_family: body, font_size: 14.0, font_weight: 600, line_height: 20.0 }
			BodyLarge => { font_family: body, font_size: 18.0, font_weight: 400, line_height: 24.0 }
			BodyLargeStrong => { font_family: body, font_size: 18.0, font_weight: 600, line_height: 24.0 }
			Subtitle => { font_family: display, font_size: 20.0, font_weight: 600, line_height: 28.0 }
			Title => { font_family: display, font_size: 28.0, font_weight: 600, line_height: 36.0 }
			TitleLarge => { font_family: display, font_size: 40.0, font_weight: 600, line_height: 52.0 }
			Display => { font_family: display, font_size: 68.0, font_weight: 600, line_height: 92.0 }
		}
	}

	## Resolve a label style: `Heading` is the semibold `bodyLargeStrong` ramp entry and
	## `Monospace` is 14 DIP Consolas on the body line height.
	text_style_ramp : TextStyle, FluentTokens.Typography -> RampStyle
	text_style_ramp = |style, typography| match style {
		Body => FluentLayout.type_ramp_style(Body, typography)
		BodyStrong => FluentLayout.type_ramp_style(BodyStrong, typography)
		Caption => FluentLayout.type_ramp_style(Caption, typography)
		Heading => FluentLayout.type_ramp_style(BodyLargeStrong, typography)
		Subtitle => FluentLayout.type_ramp_style(Subtitle, typography)
		Title => FluentLayout.type_ramp_style(Title, typography)
		Display => FluentLayout.type_ramp_style(Display, typography)
		Monospace => { font_family: "Consolas", font_size: 14.0, font_weight: 400, line_height: 20.0 }
	}

	## Resolve a tone's foreground: `text.primary`, `text.secondary`,
	## `accentText.primary`, `system.success`, `system.caution` and
	## `system.critical`; every tone is `windowText` in a contrast theme.
	text_tone_color : TextTone, FluentTokens.Tokens -> Rgba
	text_tone_color = |tone, tokens|
		if tokens.high_contrast {
			tokens.text_primary
		} else {
			match tone {
				PrimaryText => tokens.text_primary
				SecondaryText => tokens.text_secondary
				AccentText => tokens.accent_text
				PositiveText => tokens.progress.positive
				WarningText => tokens.progress.warning
				CriticalText => tokens.progress.critical
			}
		}

	## Resolve the `prim-text` paint of a label. A packaged face supplies the family;
	## Bold faces render at weight 700, and Italic / BoldItalic faces render italic.
	text_paint : TextProps, FluentTokens.Tokens -> Primitive.TextPaint
	text_paint = |props, tokens| {
		ramp = FluentLayout.text_style_ramp(props.style, tokens.typography)
		(family, weight, italic) = match props.font {
			SystemFont => (ramp.font_family, ramp.font_weight, Bool.False)
			PackagedFont(font) =>
				match font.face {
					Regular => (font.family, ramp.font_weight, Bool.False)
					Bold => (font.family, 700, Bool.False)
					Italic => (font.family, ramp.font_weight, Bool.True)
					BoldItalic => (font.family, 700, Bool.True)
				}
		}
		Primitive.TextPaint.{
			font_family: family,
			font_size: ramp.font_size,
			font_weight: weight,
			color: FluentLayout.text_tone_color(props.tone, tokens),
			align: props.align,
			wrap: match props.overflow {
				Wrap => Wrap
				EllipsizeEnd => Ellipsis
			},
			line_height: ramp.line_height,
			italic,
			tabular: props.numerals == Tabular,
		}
	}

	## Accessibility of a status label: `Role::Status`, polite or no live region.
	status_a11y : [Polite, Quiet] -> Primitive.A11y
	status_a11y = |announcement| Primitive.A11y.{
		role: Role(Status),
		live: match announcement {
			Polite => Polite
			Quiet => Off
		},
	}

	## A zero-inset, absolutely positioned layer that fills its parent's padding box.
	fill_layer_layout : Primitive.Layout
	fill_layer_layout = Primitive.Layout.{
		pos: Absolute,
		inset: Primitive.Insets.{ top: Px(0.0), right: Px(0.0), bottom: Px(0.0), left: Px(0.0) },
	}
}

unit_clamp : F64 -> F64
unit_clamp = |value| if (value >= 0.0) value.min(1.0) else 0.0

truncate_dip : F64 -> F64
truncate_dip = |dip|
	if dip >= 0.0 {
		(dip.floor_to_i64_try() ?? 0).to_f64()
	} else {
		(dip.ceiling_to_i64_try() ?? 0).to_f64()
	}

optional_px : U32 -> Primitive.Dim
optional_px = |dip| if (dip == 0) Auto else Px(dip.to_f32())

bool_word : Bool -> Str
bool_word = |value| if (value) "true" else "false"

size_spec_word : FluentLayout.SizeSpec -> Str
size_spec_word = |spec| match spec {
	Natural => "natural"
	Fixed(dip) => dip.to_str()
	Fill => "fill"
}

text_layout : FluentLayout.TextProps -> Primitive.Layout
text_layout = |props| match props.width {
	Natural => Primitive.Layout.{}
	Fill => Primitive.Layout.{ w: Pct(100.0) }
}

text_width_attrs : FluentLayout.TextProps -> List(Attr(ctx))
text_width_attrs = |props|
	if props.width == Fill {
		[Engine.attr("fill", "true")]
	} else {
		[]
	}

text_font_attrs : FluentLayout.TextFont -> List(Attr(ctx))
text_font_attrs = |font| match font {
	SystemFont => []
	PackagedFont(packaged) => [
		Engine.attr("font-asset", packaged.asset),
		Engine.attr("font-family", packaged.family),
		Engine.attr(
			"font-face",
			match packaged.face {
				Regular => "regular"
				Bold => "bold"
				Italic => "italic"
				BoldItalic => "bold-italic"
			},
		),
	]
}

scroll_view_static_attrs : {} -> List(Attr(ctx))
scroll_view_static_attrs = |{}| [
	Engine.attr("spec-kind", "scroll-view"),
	Engine.attr("sv-bar", FluentLayout.scroll_bar_dip.to_str()),
	Engine.attr("sv-margin", "1"),
	Engine.attr("sv-thumb-rest", FluentLayout.scroll_thumb_rest_dip.to_str()),
	Engine.attr("sv-thumb-expanded", FluentLayout.scroll_thumb_expanded_dip.to_str()),
	Engine.attr("sv-thumb-min", FluentLayout.scroll_thumb_min_dip.to_str()),
	Engine.attr("sv-line", FluentLayout.scroll_line_dip.to_str()),
	Engine.attr("sv-expand-delay", "400"),
	Engine.attr("sv-contract-delay", "500"),
	Engine.attr("sv-expand-ms", FluentTokens.control_fast_ms.to_str()),
	Engine.attr("sv-fade-ms", FluentTokens.control_faster_ms.to_str()),
	Engine.attr("sv-hide-delay", "2000"),
]

scroll_bar_attrs : Signal(ctx, FluentLayout.ScrollBarTokens) -> List(Attr(ctx))
scroll_bar_attrs = |bar| [
	Engine.attr_s("sv-thumb", bar.map(|b| FluentTokens.format_rgba(b.thumb))),
	Engine.attr_s("sv-thumb-hover", bar.map(|b| FluentTokens.format_rgba(b.thumb_hover))),
	Engine.attr_s("sv-thumb-pressed", bar.map(|b| FluentTokens.format_rgba(b.thumb_pressed))),
	Engine.attr_s("sv-thumb-disabled", bar.map(|b| FluentTokens.format_rgba(b.thumb_disabled))),
	Engine.attr_s("sv-track", bar.map(|b| FluentTokens.format_rgba(b.track))),
	Engine.attr_s("sv-arrow", bar.map(|b| FluentTokens.format_rgba(b.arrow))),
	Engine.attr_s("sv-arrow-hover", bar.map(|b| FluentTokens.format_rgba(b.arrow_hover))),
	Engine.attr_s("sv-arrow-pressed", bar.map(|b| FluentTokens.format_rgba(b.arrow_pressed))),
	Engine.attr_s("sv-arrow-disabled", bar.map(|b| FluentTokens.format_rgba(b.arrow_disabled))),
	Engine.attr_s("sv-hc", bar.map(|b| bool_word(b.high_contrast))),
	Engine.attr_s("sv-reduced-motion", bar.map(|b| bool_word(b.reduced_motion))),
]

splitter_theme_attrs : Signal(ctx, FluentLayout.SplitterTokens) -> List(Attr(ctx))
splitter_theme_attrs = |st| [
	Engine.attr_s("split-rest", st.map(|s| FluentTokens.format_rgba(s.rest))),
	Engine.attr_s("split-hover", st.map(|s| FluentTokens.format_rgba(s.hover))),
	Engine.attr_s("split-pressed", st.map(|s| FluentTokens.format_rgba(s.pressed))),
	Engine.attr_s("split-dragging", st.map(|s| FluentTokens.format_rgba(s.dragging))),
	Engine.attr_s("split-disabled", st.map(|s| FluentTokens.format_rgba(s.disabled))),
	Engine.attr_s("split-grip", st.map(|s| FluentTokens.format_rgba(s.grip))),
	Engine.attr_s("split-focus-outer", st.map(|s| FluentTokens.format_rgba(s.focus_outer))),
	Engine.attr_s("split-focus-inner", st.map(|s| FluentTokens.format_rgba(s.focus_inner))),
	Engine.attr_s("split-reduced-motion", st.map(|s| bool_word(s.reduced_motion))),
]

split_container_layout : FluentLayout.SplitOrientation, FluentLayout.SizeSpec -> Primitive.Layout
split_container_layout = |orientation, height| {
	base = Primitive.Layout.{
		dir: if (orientation == Horizontal) Row else Column,
		align: Stretch,
		min_w: Px(0.0),
		min_h: Px(0.0),
	}
	match height {
		Natural => base
		Fixed(dip) => { ..base, h: Px(dip.to_f32()) }
		Fill => { ..base, grow: 1.0 }
	}
}

empty_slot : {} -> Elem(ctx)
empty_slot = |{}| Primitive.box({ layout: Engine.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, [])

split_pane_view : FluentLayout.SplitPaneProps(ctx), Elem(ctx), Elem(ctx), Elem(ctx) -> Elem(ctx)
split_pane_view = |props, first, second, strip| {
	orientation = props.orientation
	layouts = { value: props.value, collapsed: props.collapsed }.Engine.Signal.map(
		|{ value, collapsed }| FluentLayout.split_pane_layouts(value, collapsed, orientation, props.min_first, props.min_second),
	)
	pane = |layout, content| Primitive.box(
		{
			layout,
			paint: Engine.const(Primitive.Paint.{ clip: Bool.True }),
		},
		[content],
	)
	show_first = props.collapsed.map(|c| c != FirstCollapsed)
	show_strip = props.collapsed.map(|c| c == Expanded)
	show_second = props.collapsed.map(|c| c != SecondCollapsed)
	on_size = props.on_change.from_payload_by(
		props.value,
		|current, size| FluentLayout.measure_split_extent(current, size, orientation),
	)
	Primitive.box(
		{
			layout: Engine.const(split_container_layout(orientation, props.height)),
			paint: Engine.const(Primitive.Paint.{ clip: Bool.True }),
			extra_attrs: [
				Engine.attr("spec-kind", "split-pane"),
				Engine.attr("split-orientation", if (orientation == Horizontal) "horizontal" else "vertical"),
				Engine.on_size(on_size),
			],
		},
		[
			Engine.when(show_first, || pane(layouts.map(|l| l.first), first), || empty_slot({})),
			Engine.when(show_strip, || strip, || empty_slot({})),
			Engine.when(show_second, || pane(layouts.map(|l| l.second), second), || empty_slot({})),
		],
	)
}

SplitterArgs(ctx) : {
	value : Signal(ctx, FluentLayout.SplitValue),
	on_change : HandlerOf(ctx, FluentLayout.SplitValue),
	orientation : FluentLayout.SplitOrientation,
	min_first : U32,
	min_second : U32,
	enabled : Signal(ctx, Bool),
	label : Signal(ctx, Str),
	tokens : Signal(ctx, FluentTokens.Tokens),
	on_system_facts : [NoHandler, Handle(Handler(ctx))],
}

DragStart : { origin : F64, start : FluentLayout.SplitValue }

## Pointer drag of the splitter: idle, or the press origin and the value it started from.
SplitterDrag : [Idle, Pressed(DragStart), Dragging(DragStart)]

drag_phase : SplitterDrag -> FluentLayout.SplitterPhase
drag_phase = |drag| match drag {
	Idle => Idle
	Pressed(_) => Pressed
	Dragging(_) => Dragging
}

drag_start : SplitterDrag -> [NoDrag, Active(DragStart)]
drag_start = |drag| match drag {
	Idle => NoDrag
	Pressed(start) => Active(start)
	Dragging(start) => Active(start)
}

pointer_axis : FluentLayout.SplitOrientation, Primitive.PointerEvent -> F64
pointer_axis = |orientation, ptr| match orientation {
	Horizontal => ptr.x_dip
	Vertical => ptr.y_dip
}

splitter_view : SplitterArgs(ctx) -> Elem(ctx)
splitter_view = |args| Engine.state(
	{ hovered: Bool.False, focused: Bool.False, drag: Idle },
	|local| {
		value_l = args.value.lift()
		on_change_l = args.on_change.lift()
		enabled_l = args.enabled.lift()
		label_l = args.label.lift()
		tokens_l = args.tokens.lift()
		orientation = args.orientation
		min_first = args.min_first
		min_second = args.min_second

		on_hover = local.set_value(|s, hovered| { ..s, hovered })
		on_focus = local.set_value(|s, focused| { ..s, focused })
		on_down = local.set_value_by(
			{ value: value_l, enabled: enabled_l }.Engine.Signal,
			|s, { value, enabled }, ev| match ev {
				Ok(ptr) if enabled and ptr.button == 0 => { ..s, drag: Pressed({ origin: pointer_axis(orientation, ptr), start: value }) }
				_ => s
			},
		)
		on_move =
			local.set_value(
				|s, ev| match (s.drag, ev) {
					(Pressed(start), Ok(ptr)) if pointer_axis(orientation, ptr) != start.origin => { ..s, drag: Dragging(start) }
					_ => s
				},
			)
				.also(
					on_change_l.from_payload_by(
						{ value: value_l, local: local.signal() }.Engine.Signal,
						|{ value: current, local: s }, ev| match (drag_start(s.drag), ev) {
							(Active(start), Ok(ptr)) => FluentLayout.split_drag_value(start.start, start.origin, pointer_axis(orientation, ptr), min_first, min_second)
							_ => current
						},
					),
				)
		on_up = local.set_value(|s, _| { ..s, drag: Idle })
		on_key =
			on_change_l.from_payload_by(
				{ value: value_l, local: local.signal(), enabled: enabled_l }.Engine.Signal,
				|{ value: current, local: s, enabled }, ev| match (drag_start(s.drag), ev) {
					(Active(start), Ok(key_ev)) if key_ev.key == "Escape" => start.start
					(NoDrag, Ok(key_ev)) if enabled => FluentLayout.step_split_key(current, key_ev, orientation, min_first, min_second) ?? current
					_ => current
				},
			)
				.also(
					local.set_value(
						|s, ev| match ev {
							Ok(key_ev) if key_ev.key == "Escape" => { ..s, drag: Idle }
							_ => s
						},
					),
				)
		on_a11y = on_change_l.from_payload_by(
			{ value: value_l, enabled: enabled_l }.Engine.Signal,
			|{ value: current, enabled }, ev| match ev {
				Ok(action) if enabled => FluentLayout.apply_split_a11y_action(current, action, min_first, min_second) ?? current
				_ => current
			},
		)

		visual = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Engine.Signal
		strip = FluentLayout.splitter_strip_dip.to_f32_wrap()
		strip_layout = match orientation {
			Horizontal => Primitive.Layout.{ dir: Column, align: Stretch, w: Px(strip), min_w: Px(strip), shrink: 0.0 }
			Vertical => Primitive.Layout.{ dir: Column, align: Stretch, h: Px(strip), min_h: Px(strip), shrink: 0.0 }
		}
		strip_paint = visual.map(
			|{ local: s, enabled, tokens: t }| {
				st = FluentLayout.splitter_tokens(t)
				fill = FluentLayout.splitter_fill(st, FluentLayout.splitter_visual_state(enabled, s.hovered, drag_phase(s.drag)))
				Primitive.Paint.{
					fill: if (fill.a == 0) NoFill else Color(fill),
					transitions: if (st.reduced_motion) [] else [{ prop: "fill", duration_ms: FluentTokens.brush_transition_ms, ease: EaseOut }],
				}
			},
		)
		# A 4 x 24 DIP grip pill with radius 2 (`SizerBaseThumbWidth`/`Height`/`Radius`).
		grip_layout = match orientation {
			Horizontal => Primitive.Layout.{ w: Px(4.0), h: Px(24.0) }
			Vertical => Primitive.Layout.{ w: Px(24.0), h: Px(4.0) }
		}
		grip_paint = visual.map(
			|v| Primitive.Paint.{
				fill: Color(FluentLayout.splitter_tokens(v.tokens).grip),
				radius: 2.0,
				opacity: if (v.enabled) 1.0 else FluentLayout.splitter_disabled_grip_opacity,
			},
		)
		inner_ring_paint = visual.map(
			|v| Primitive.Paint.{
				border_color: if (v.local.focused) Color(v.tokens.focus_inner) else NoBorder,
				border_width: Uniform(if (v.local.focused) 1.0 else 0.0),
			},
		)
		overlay_paint = visual.map(
			|{ local: s, enabled, tokens: t }| Primitive.Paint.{
				border_color: if (s.focused) Color(t.focus_outer) else NoBorder,
				border_width: Uniform(if (s.focused) 2.0 else 0.0),
				cursor: if !enabled {
					Default
				} else {
					match orientation {
						Horizontal => EwResize
						Vertical => NsResize
					}
				},
			},
		)
		a11y = { value: value_l, label: label_l, enabled: enabled_l }.Engine.Signal.map(
			|{ value, label, enabled }| Primitive.A11y.{
				role: Role(Splitter),
				name: label,
				disabled: !enabled,
				value_now: match FluentLayout.split_first_length(value) {
					Length(length) => Val(length)
					Unknown => Unset
				},
				value_min: Val(min_first.to_f64()),
				value_max: match FluentLayout.split_max_length(value, min_first, min_second) {
					Bounded(max) => Val(max)
					Unbounded => Unset
				},
				value_step: Val(FluentLayout.splitter_step_dip),
				actions: if (enabled) [Focus, SetValue, Increment, Decrement] else [],
			},
		)
		Primitive.box(
			{
				layout: Engine.const(strip_layout),
				paint: strip_paint,
				extra_attrs: [Engine.attr("spec-kind", "splitter")].concat(
					match args.on_system_facts {
						NoHandler => []
						Handle(handler) => [Engine.on("roc-system-facts", handler.lift())]
					},
				),
			},
			[
				Primitive.box(
					{
						layout: Engine.const(
							Primitive.Layout.{
								dir: Column,
								align: Center,
								justify: Center,
								grow: 1.0,
								layout_margin: Primitive.edges_all(2.0),
							},
						),
						paint: inner_ring_paint,
					},
					[Primitive.box({ layout: Engine.const(grip_layout), paint: grip_paint }, [])],
				),
				Primitive.box(
					{
						layout: Engine.const(FluentLayout.fill_layer_layout),
						paint: overlay_paint,
						a11y,
						input: {
							focusable: enabled_l,
							capture_pointer: CaptureOnPress,
							on_pointer_down: Handle(on_down),
							on_pointer_move: Handle(on_move),
							on_pointer_up: Handle(on_up),
							on_hover_change: Handle(on_hover),
							on_focus_change: Handle(on_focus),
							on_key_down: Handle(on_key),
							on_a11y_action: Handle(on_a11y),
						},
					},
					[],
				),
			],
		)
	},
)

aquatic_palette : SystemFacts.ContrastPalette
aquatic_palette = SystemFacts.ContrastPalette.{
	window: SystemFacts.rgb(0x20, 0x20, 0x20),
	window_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
	highlight: SystemFacts.rgb(0x8E, 0xE3, 0xF0),
	highlight_text: SystemFacts.rgb(0x26, 0x3B, 0x50),
	button: SystemFacts.rgb(0x20, 0x20, 0x20),
	button_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
	hotlight: SystemFacts.rgb(0x75, 0xE9, 0xFC),
	gray_text: SystemFacts.rgb(0xA6, 0xA6, 0xA6),
}

aquatic_tokens : FluentTokens.Tokens
aquatic_tokens = FluentTokens.derive({ ..SystemFacts.default_dark, high_contrast: HighContrast(aquatic_palette) })

hex : SystemFacts.Rgba -> Str
hex = FluentTokens.format_rgba

## The type ramp matches `tokens.json` sizes, weights, line heights and optical families.
expect {
	typography = FluentTokens.default_light.typography
	ramp = [Caption, Body, BodyStrong, BodyLarge, BodyLargeStrong, Subtitle, Title, TitleLarge, Display].map(|entry| FluentLayout.type_ramp_style(entry, typography))
	ramp.map(|s| s.font_size) == [12.0, 14.0, 14.0, 18.0, 18.0, 20.0, 28.0, 40.0, 68.0]
		and ramp.map(|s| s.font_weight) == [400, 400, 600, 400, 600, 600, 600, 600, 600]
		and ramp.map(|s| s.line_height) == [16.0, 20.0, 20.0, 24.0, 24.0, 28.0, 36.0, 52.0, 92.0]
		and ramp.map(|s| s.font_family)
			== [
				"Segoe UI Variable Small",
				"Segoe UI Variable Text",
				"Segoe UI Variable Text",
				"Segoe UI Variable Text",
				"Segoe UI Variable Text",
				"Segoe UI Variable Display",
				"Segoe UI Variable Display",
				"Segoe UI Variable Display",
				"Segoe UI Variable Display",
			]
}

## Label styles map onto the ramp, Heading is bodyLargeStrong, Monospace is Consolas, and non-Segoe UI fonts carry through.
expect {
	typography = FluentTokens.default_light.typography
	styles = [Body, BodyStrong, Caption, Heading, Subtitle, Title, Display, Monospace].map(|style| FluentLayout.text_style_ramp(style, typography))
	tahoma = FluentTokens.derive({ ..SystemFacts.default_light, ui_font: "Tahoma" }).typography
	styles.map(|s| s.font_size) == [14.0, 14.0, 12.0, 18.0, 20.0, 28.0, 68.0, 14.0]
		and styles.map(|s| s.font_weight) == [400, 600, 400, 600, 600, 600, 600, 400]
		and styles.map(|s| s.font_family)
			== [
				"Segoe UI Variable Text",
				"Segoe UI Variable Text",
				"Segoe UI Variable Small",
				"Segoe UI Variable Text",
				"Segoe UI Variable Display",
				"Segoe UI Variable Display",
				"Segoe UI Variable Display",
				"Consolas",
			]
		and [Caption, Body, Title].map(|entry| FluentLayout.type_ramp_style(entry, tahoma).font_family) == ["Tahoma", "Tahoma", "Tahoma"]
		and FluentLayout.text_style_ramp(Monospace, tahoma).font_family == "Consolas"
}

## Text tones resolve to exact Light, Dark and contrast-theme colors from `tokens.json`.
expect {
	tones = [PrimaryText, SecondaryText, AccentText, PositiveText, WarningText, CriticalText]
	light = tones.map(|tone| hex(FluentLayout.text_tone_color(tone, FluentTokens.default_light)))
	dark = tones.map(|tone| hex(FluentLayout.text_tone_color(tone, FluentTokens.default_dark)))
	hc = tones.map(|tone| hex(FluentLayout.text_tone_color(tone, aquatic_tokens)))
	light == ["#000000E4", "#0000009E", "#003E92FF", "#0F7B0FFF", "#9D5D00FF", "#C42B1CFF"]
		and dark == ["#FFFFFFFF", "#FFFFFFC5", "#99EBFFFF", "#6CCB5FFF", "#FCE100FF", "#FF99A4FF"]
		and hc == ["#FFFFFFFF", "#FFFFFFFF", "#FFFFFFFF", "#FFFFFFFF", "#FFFFFFFF", "#FFFFFFFF"]
}

## Label paint maps overflow, alignment, tone, line height and packaged faces; status labels are polite or quiet live regions.
expect {
	light = FluentTokens.default_light
	plain = FluentLayout.text_paint({}, light)
	caption = FluentLayout.text_paint({ style: Caption, tone: SecondaryText, overflow: EllipsizeEnd, align: End }, light)
	packaged = FluentLayout.text_paint({ style: Title, font: PackagedFont({ asset: "fonts/Inter-Bold.ttf", family: "Inter", face: Bold }) }, light)
	regular = FluentLayout.text_paint({ style: Subtitle, font: PackagedFont({ asset: "fonts/Inter.ttf", family: "Inter" }) }, light)
	italic = FluentLayout.text_paint({ style: Body, font: PackagedFont({ asset: "fonts/Inter-Italic.ttf", family: "Inter", face: Italic }) }, light)
	bold_italic = FluentLayout.text_paint({ style: Title, font: PackagedFont({ asset: "fonts/Inter-BoldItalic.ttf", family: "Inter", face: BoldItalic }) }, light)
	polite = FluentLayout.status_a11y(Polite)
	quiet = FluentLayout.status_a11y(Quiet)
	plain == Primitive.TextPaint.{ font_family: "Segoe UI Variable Text", font_size: 14.0, font_weight: 400, color: light.text_primary, align: Start, wrap: Wrap, line_height: 20.0 }
		and caption == Primitive.TextPaint.{ font_family: "Segoe UI Variable Small", font_size: 12.0, font_weight: 400, color: light.text_secondary, align: End, wrap: Ellipsis, line_height: 16.0 }
		and (packaged.font_family, packaged.font_size, packaged.font_weight, packaged.line_height, packaged.italic) == ("Inter", 28.0, 700, 36.0, Bool.False)
		and (regular.font_family, regular.font_weight, regular.line_height, regular.italic) == ("Inter", 600, 28.0, Bool.False)
		and (italic.font_family, italic.font_weight, italic.line_height, italic.italic) == ("Inter", 400, 20.0, Bool.True)
		and (bold_italic.font_family, bold_italic.font_weight, bold_italic.line_height, bold_italic.italic) == ("Inter", 700, 36.0, Bool.True)
		and polite.role == Role(Status)
		and polite.live == Polite
		and quiet.role == Role(Status)
		and quiet.live == Off
}

## Panel surfaces and borders resolve to `tokens.json` fills and strokes in Light, Dark and Aquatic contrast.
expect {
	paint = |surface, border, tokens| FluentLayout.panel_paint(surface, border, 8, tokens)
	fill_hex = |p| match p.fill {
		NoFill => "none"
		Color(c) => hex(c)
	}
	border_hex = |p| match p.border_color {
		NoBorder => "none"
		Color(c) => hex(c)
	}
	surfaces = [Inset, Elevated, Transparent]
	light = FluentTokens.default_light
	dark = FluentTokens.default_dark
	hc = aquatic_tokens
	surfaces.map(|s| fill_hex(paint(s, NoBorder, light))) == ["#FFFFFF80", "#FFFFFFB3", "none"]
		and surfaces.map(|s| fill_hex(paint(s, NoBorder, dark))) == ["#3A3A3A4C", "#FFFFFF0D", "none"]
		and surfaces.map(|s| fill_hex(paint(s, NoBorder, hc))) == ["#202020FF", "#202020FF", "none"]
		and fill_hex(paint(AccentTint, NoBorder, light)) == hex(FluentTokens.mix(light.window, light.accent_fill, 13))
		and fill_hex(paint(AccentTint, NoBorder, hc)) == "#202020FF"
		and [NoBorder, Subtle, Outline].map(|b| border_hex(paint(Elevated, b, light))) == ["none", "#0000000F", "#75757566"]
		and [NoBorder, Subtle, Outline].map(|b| border_hex(paint(Elevated, b, dark))) == ["none", "#00000019", "#75757566"]
		and [NoBorder, Subtle, Outline].map(|b| border_hex(paint(Elevated, b, hc))) == ["none", "#FFFFFFFF", "#FFFFFFFF"]
		and [NoBorder, Subtle, Outline].map(|b| paint(Inset, b, light).border_width) == [Uniform(0.0), Uniform(1.0), Uniform(1.0)]
		and [NoBorder, Subtle, Outline].map(|b| paint(Inset, b, hc).border_width) == [Uniform(0.0), Uniform(1.0), Uniform(2.0)]
		and paint(Inset, Subtle, light).radius == 8.0
}

## Splitter and scroll bar colors follow `split-pane.md` and `scroll-view.md` in Light, Dark and Aquatic contrast.
expect {
	states = [Rest, Hover, Pressed, Dragging, Disabled]
	fills = |tokens| {
		st = FluentLayout.splitter_tokens(tokens)
		states.map(|state| hex(FluentLayout.splitter_fill(st, state)))
	}
	light_bar = FluentLayout.scroll_bar_tokens(FluentTokens.default_light)
	dark_bar = FluentLayout.scroll_bar_tokens(FluentTokens.default_dark)
	hc_bar = FluentLayout.scroll_bar_tokens(aquatic_tokens)
	fills(FluentTokens.default_light) == ["#FFFFFF00", "#0000000F", "#0000000F", "#00000018", "#FFFFFF00"]
		and fills(FluentTokens.default_dark) == ["#FFFFFF00", "#FFFFFF0B", "#FFFFFF0B", "#FFFFFF12", "#FFFFFF00"]
		and fills(aquatic_tokens) == ["#FFFFFF00", "#263B50FF", "#8EE3F0FF", "#8EE3F0FF", "#202020FF"]
		and hex(FluentLayout.splitter_tokens(FluentTokens.default_light).grip) == "#00000072"
		and hex(FluentLayout.splitter_tokens(FluentTokens.default_dark).grip) == "#FFFFFF8B"
		and hex(FluentLayout.splitter_tokens(aquatic_tokens).grip) == "#FFFFFFFF"
		and [light_bar.thumb, light_bar.thumb_disabled, light_bar.track, light_bar.arrow_hover].map(hex) == ["#00000072", "#00000051", "#F9F9F9FF", "#0000009E"]
		and [dark_bar.thumb, dark_bar.thumb_disabled, dark_bar.track, dark_bar.arrow_hover].map(hex) == ["#FFFFFF8B", "#FFFFFF3F", "#2C2C2CFF", "#FFFFFFC5"]
		and [hc_bar.thumb, hc_bar.thumb_hover, hc_bar.thumb_disabled, hc_bar.track, hc_bar.arrow_pressed].map(hex) == ["#FFFFFFFF", "#8EE3F0FF", "#A6A6A6FF", "#202020FF", "#8EE3F0FF"]
		and hc_bar.high_contrast
		and !light_bar.high_contrast
}

## Splitter visual state precedence is Disabled > Dragging > Pressed > Hover > Rest.
expect {
	FluentLayout.splitter_visual_state(Bool.True, Bool.False, Idle) == Rest
		and FluentLayout.splitter_visual_state(Bool.True, Bool.True, Idle) == Hover
		and FluentLayout.splitter_visual_state(Bool.True, Bool.True, Pressed) == Pressed
		and FluentLayout.splitter_visual_state(Bool.True, Bool.False, Dragging) == Dragging
		and FluentLayout.splitter_visual_state(Bool.False, Bool.True, Dragging) == Disabled
}

## Split values clamp to `[min_first, extent - 16 - min_second]`, settle on fixed DIPs once measured, and give the first pane its minimum when space runs out.
expect {
	measured = |ratio, offset, total| { ratio, offset, extent: Measured(total) }
	loose = |ratio, offset| { ratio, offset, extent: Unmeasured }
	clamp = |value| FluentLayout.clamp_split_value(value, 140, 180)
	FluentLayout.split_value(Ratio(0.25)) == loose(0.25, 0.0)
		and FluentLayout.split_value(Ratio(1.5)) == loose(1.0, 0.0)
		and FluentLayout.split_value(Ratio(-2.0)) == loose(0.0, 0.0)
		and FluentLayout.split_value(Primary(260)) == loose(0.0, 260.0)
		and FluentLayout.split_first_length(loose(0.5, 0.0)) == Unknown
		and FluentLayout.split_first_length(loose(0.0, 260.0)) == Length(260.0)
		and FluentLayout.split_first_length(measured(0.5, 8.0, 816.0)) == Length(408.0)
		and FluentLayout.split_max_length(measured(0.5, 0.0, 816.0), 140, 180) == Bounded(620.0)
		and FluentLayout.split_max_length(loose(0.5, 0.0), 140, 180) == Unbounded
		and clamp(measured(0.5, 0.0, 816.0)) == measured(0.0, 400.0, 816.0)
		and clamp(measured(0.0, 700.0, 816.0)) == measured(0.0, 620.0, 816.0)
		and clamp(measured(0.0, 50.0, 816.0)) == measured(0.0, 140.0, 816.0)
		and clamp(measured(0.5, 0.0, 300.0)) == measured(0.0, 140.0, 300.0)
		and clamp(loose(0.0, 100.0)) == loose(0.0, 140.0)
		and clamp(loose(1.0, -100.0)) == loose(1.0, -180.0)
		and clamp(loose(0.5, 900.0)) == loose(0.5, 900.0)
		and FluentLayout.measure_split_extent(loose(0.5, 0.0), { width: 800, height: 600 }, Horizontal) == measured(0.5, 0.0, 800.0)
		and FluentLayout.measure_split_extent(loose(0.5, 0.0), { width: 800, height: 600 }, Vertical) == measured(0.5, 0.0, 600.0)
}

## Keyboard steps move 8 DIP on the splitter's axis (Shift and Ctrl add no larger step), Home/End jump to the limits, and limits hold.
expect {
	key = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{} }
	shift = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{ shift: Bool.True } }
	alt = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{ alt: Bool.True } }
	loose = |ratio, offset| { ratio, offset, extent: Unmeasured }
	measured = |offset| { ratio: 0.0, offset, extent: Measured(816.0) }
	step = |value, ev, orientation| FluentLayout.step_split_key(value, ev, orientation, 140, 180)
	step(loose(0.0, 300.0), key("ArrowRight"), Horizontal) == Ok(loose(0.0, 308.0))
		and step(loose(0.0, 300.0), key("ArrowLeft"), Horizontal) == Ok(loose(0.0, 292.0))
		and step(loose(0.0, 300.0), shift("ArrowRight"), Horizontal) == Ok(loose(0.0, 308.0))
		and step(loose(0.5, 0.0), key("ArrowRight"), Horizontal) == Ok(loose(0.5, 8.0))
		and step(loose(0.0, 300.0), key("ArrowDown"), Vertical) == Ok(loose(0.0, 308.0))
		and step(loose(0.0, 300.0), key("ArrowUp"), Vertical) == Ok(loose(0.0, 292.0))
		and step(loose(0.0, 300.0), key("ArrowUp"), Horizontal) == Err(Ignored)
		and step(loose(0.0, 300.0), key("ArrowRight"), Vertical) == Err(Ignored)
		and step(loose(0.0, 300.0), alt("ArrowRight"), Horizontal) == Err(Ignored)
		and step(loose(0.0, 300.0), key("PageUp"), Horizontal) == Err(Ignored)
		and step(loose(0.5, 0.0), key("Home"), Horizontal) == Ok(loose(0.0, 140.0))
		and step(loose(0.5, 0.0), key("End"), Horizontal) == Ok(loose(1.0, -180.0))
		and step(loose(1.0, -180.0), key("ArrowRight"), Horizontal) == Ok(loose(1.0, -180.0))
		and step(loose(0.0, 140.0), key("ArrowLeft"), Horizontal) == Ok(loose(0.0, 140.0))
		and step(measured(400.0), key("End"), Horizontal) == Ok(measured(620.0))
		and step(measured(616.0), key("ArrowRight"), Horizontal) == Ok(measured(620.0))
		and step(measured(144.0), key("ArrowLeft"), Horizontal) == Ok(measured(140.0))
}

## Pointer drags move by whole DIPs truncated toward zero from the press, clamp to the limits, and accessibility actions step or set the size.
expect {
	loose = |offset| { ratio: 0.0, offset, extent: Unmeasured }
	measured = |offset| { ratio: 0.0, offset, extent: Measured(816.0) }
	drag = |start, origin, current| FluentLayout.split_drag_value(start, origin, current, 140, 180)
	act = |value, action| FluentLayout.apply_split_a11y_action(value, action, 140, 180)
	drag(loose(300.0), 100.0, 150.7) == loose(350.0)
		and drag(loose(300.0), 100.0, 49.4) == loose(250.0)
		and drag(loose(300.0), 100.0, -400.0) == loose(140.0)
		and drag(measured(300.0), 100.0, 900.0) == measured(620.0)
		and drag({ ratio: 0.5, offset: 0.0, extent: Unmeasured }, 10.0, 30.0) == { ratio: 0.5, offset: 20.0, extent: Unmeasured }
		and act(loose(300.0), Increment) == Ok(loose(308.0))
		and act(loose(300.0), Decrement) == Ok(loose(292.0))
		and act(measured(300.0), SetValue(500.0)) == Ok(measured(500.0))
		and act(measured(300.0), SetValue(10.0)) == Ok(measured(140.0))
		and act(measured(300.0), SetValue(5000.0)) == Ok(measured(620.0))
		and act(loose(300.0), Click) == Err(Ignored)
}

## Pane slots encode `ratio * (extent - 16) + offset` exactly as flex bases and grow weights, with minimum sizes and collapse.
expect {
	loose = |ratio, offset| { ratio, offset, extent: Unmeasured }
	layouts = |value, collapse, orientation| FluentLayout.split_pane_layouts(value, collapse, orientation, 140, 180)
	fixed = layouts(loose(0.0, 300.0), Expanded, Horizontal)
	half = layouts(loose(0.5, 0.0), Expanded, Horizontal)
	nudged = layouts(loose(0.5, 8.0), Expanded, Horizontal)
	end = layouts(loose(1.0, -180.0), Expanded, Horizontal)
	quarter = layouts(loose(0.25, -20.0), Expanded, Vertical)
	collapsed = layouts(loose(0.0, 300.0), FirstCollapsed, Horizontal)
	(fixed.first.w, fixed.first.grow, fixed.first.min_w) == (Px(300.0), 0.0, Px(140.0))
		and (fixed.second.w, fixed.second.grow, fixed.second.min_w) == (Px(0.0), 1.0, Px(180.0))
		and (half.first.w, half.first.grow, half.second.w, half.second.grow) == (Px(0.0), 0.5, Px(0.0), 0.5)
		and (nudged.first.w, nudged.first.grow, nudged.second.w) == (Px(16.0), 0.5, Px(0.0))
		and (end.first.w, end.first.grow, end.second.w, end.second.grow) == (Px(0.0), 1.0, Px(180.0), 0.0)
		and (quarter.first.h, quarter.second.h, quarter.first.min_h, quarter.second.min_h) == (Px(0.0), Px(80.0), Px(140.0), Px(180.0))
		and quarter.first.w == Auto
		and (collapsed.second.w, collapsed.second.grow, collapsed.second.min_w) == (Px(0.0), 1.0, Px(0.0))
}

## Containers map stack, panel and scroll view props onto `prim-*` layouts.
expect {
	twelve : FluentLayout.Padding
	twelve = 12
	stack = FluentLayout.stack_layout(Row, { spacing: 4, padding: Axes({ x: 8, y: 2 }), align: Center, justify: SpaceBetween })
	panel = FluentLayout.panel_layout({ width: Fill, height: Fixed(120), min_width: 200, padding: 16 })
	natural = FluentLayout.panel_layout({})
	scroll = FluentLayout.scroll_view_layout({})
	bounded = FluentLayout.scroll_view_layout({ height: Natural, width: Fixed(320), max_height: 400 })
	twelve == Axes({ x: 12, y: 12 })
		and twelve != Uniform(8)
		and FluentLayout.padding_edges(Edges({ top: 1, right: 2, bottom: 3, left: 4 })) == { top: 1, right: 2, bottom: 3, left: 4 }
		and stack == Primitive.Layout.{ dir: Row, gap: 4.0, pad: Primitive.edges_xy(8.0, 2.0), align: Center, justify: Between }
		and (panel.w, panel.h, panel.min_w, panel.max_w, panel.pad) == (Pct(100.0), Px(120.0), Px(200.0), Auto, Primitive.edges_all(16.0))
		and (natural.w, natural.h, natural.grow, natural.pad) == (Auto, Auto, 0.0, Primitive.edges_all(12.0))
		and (scroll.grow, scroll.w, scroll.min_h, scroll.max_h) == (1.0, Pct(100.0), Px(0.0), Auto)
		and (bounded.grow, bounded.w, bounded.max_h) == (0.0, Px(320.0), Px(400.0))
		and [Vertical, Horizontal, Both].map(FluentLayout.scroll_axis) == [Y, X, Both]
}

## A full window composed from panel, stacks, wrap, split pane, scroll view and labels mounts as one `prim-box` scene, as do the hosted variants.
expect {
	bytes = Engine.mounts(
		Engine.program(
			|| Engine.state(
				FluentLayout.split_value(Ratio(0.3)),
				|local| {
					tokens = Engine.const(FluentTokens.default_light)
					on_change = local.set_value(|_, value| value)
					sidebar = FluentLayout.scroll_view(
						{ padding: 8 },
						FluentLayout.vstack(
							{ spacing: 4, align: Stretch },
							[
								FluentLayout.text_with(Engine.const("Folders"), { style: Caption, tone: SecondaryText }, tokens),
								FluentLayout.text_with(Engine.const("Inbox"), { overflow: EllipsizeEnd, width: Fill }, tokens),
							],
						),
						tokens,
					)
					detail = FluentLayout.panel(
						{ surface: Inset, border: Subtle, width: Fill, height: Fill, radius: 4 },
						FluentLayout.wrap(
							{ spacing_x: 8, spacing_y: 4 },
							[
								FluentLayout.text(Engine.const("Alpha"), tokens),
								FluentLayout.flex(2, FluentLayout.text_with(Engine.const("42"), { style: Monospace, tone: AccentText }, tokens)),
							],
						),
						tokens,
					)
					FluentLayout.panel(
						{ surface: Elevated, border: Outline, width: Fill, height: Fill, radius: 8 },
						FluentLayout.vstack(
							{ spacing: 12, padding: 16, align: Stretch },
							[
								FluentLayout.hstack(
									{ stack_below: 480, justify: SpaceBetween, align: Center },
									[
										FluentLayout.text_with(Engine.const("Mail"), { style: Title }, tokens),
										FluentLayout.spacer(),
										FluentLayout.text_with(Engine.const("3 unread"), { tone: PositiveText }, tokens),
									],
								),
								FluentLayout.split_pane(
									{ value: local.signal(), on_change, min_first: 160, label: Engine.const("Resize folders") },
									sidebar,
									detail,
									tokens,
								),
								FluentLayout.split_pane(
									{ value: local.signal(), on_change, orientation: Vertical, collapsed: Engine.const(SecondCollapsed) },
									FluentLayout.text(Engine.const("Top"), tokens),
									FluentLayout.text(Engine.const("Bottom"), tokens),
									tokens,
								),
								FluentLayout.status_text(Engine.const("Synced"), { text: { tone: SecondaryText } }, tokens),
								FluentLayout.status_text(Engine.const("Idle"), { announcement: Quiet }, tokens),
							],
						),
						tokens,
					)
				},
			),
		),
	)
	hosted_bytes = Engine.mounts(
		Engine.program(
			|| Engine.state(
				FluentLayout.split_value(Primary(240)),
				|local| {
					on_change = local.set_value(|_, value| value)
					FluentLayout.hosted_panel(
						{ surface: AccentTint, border: Subtle, width: Fill },
						FluentLayout.hosted_split_pane(
							{ value: local.signal(), on_change },
							FluentLayout.hosted_scroll_view({ axis: Both }, FluentLayout.hosted_text(Engine.const("Left"))),
							FluentLayout.vstack(
								{},
								[
									FluentLayout.hosted_text_with(Engine.const("Right"), { style: Heading }),
									FluentLayout.hosted_status_text(Engine.const("Saved"), {}),
								],
							),
						),
					)
				},
			),
		),
	)
	bytes > 0 and hosted_bytes > 0
}

## Grid, dual-axis wrap, tabular numerals, and uncontrolled hosted split pane resolve cleanly and mount.
expect {
	light = FluentTokens.default_light
	grid_fixed = FluentLayout.grid_layout({ columns: FixedColumns(3), column_gap: 16, row_gap: 8, padding: Axes({ x: 12, y: 6 }) })
	grid_clamped = FluentLayout.grid_layout({ columns: FixedColumns(0) })
	grid_auto = FluentLayout.grid_layout({ columns: AutoFill({ min_width: 140 }), column_gap: 10, row_gap: 14 })
	grid_auto_clamped = FluentLayout.grid_layout({ columns: AutoFill({ min_width: 0 }) })
	wrap = FluentLayout.wrap_layout({ spacing_x: 14, spacing_y: 6, padding: 4 })
	proportional = FluentLayout.text_paint({}, light)
	tabular = FluentLayout.text_paint({ style: BodyStrong, numerals: Tabular }, light)
	bytes = Engine.mounts(
		Engine.program(
			|| FluentLayout.hosted_uncontrolled_split_pane(
				{ orientation: Horizontal, initial_primary: 240, min_primary: 120, min_secondary: 160, height: Fixed(400) },
				FluentLayout.grid(
					{ columns: FixedColumns(2), column_gap: 8, row_gap: 12, padding: 8 },
					[
						FluentLayout.hosted_text_with(Engine.const("123.45"), { numerals: Tabular }),
						FluentLayout.hosted_text(Engine.const("Cell 2")),
					],
				),
				FluentLayout.hosted_uncontrolled_split_pane(
					{ orientation: Vertical, height: Natural },
					FluentLayout.wrap(
						{ spacing_x: 12, spacing_y: 4 },
						[FluentLayout.hosted_text(Engine.const("A")), FluentLayout.hosted_text(Engine.const("B"))],
					),
					FluentLayout.grid(
						{ columns: AutoFill({ min_width: 120 }) },
						[FluentLayout.hosted_text(Engine.const("Card"))],
					),
				),
			),
		),
	)
	grid_fixed == Primitive.Layout.{ grid_columns: FixedColumns(3), col_gap: 16.0, row_gap: 8.0, pad: Primitive.edges_xy(12.0, 6.0), align: Stretch }
		and grid_clamped.grid_columns == FixedColumns(1)
		and grid_auto == Primitive.Layout.{ grid_columns: AutoFill(140.0), col_gap: 10.0, row_gap: 14.0, align: Stretch }
		and grid_auto_clamped.grid_columns == AutoFill(1.0)
		and wrap == Primitive.Layout.{ dir: Row, col_gap: 14.0, row_gap: 6.0, pad: Primitive.edges_all(4.0), align: Start, wrap: Bool.True }
		and wrap.gap == 0.0
		and proportional.tabular == Bool.False
		and tabular.tabular == Bool.True
		and bytes > 0
}
