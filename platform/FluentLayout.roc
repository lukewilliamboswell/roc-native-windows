import Effect
import FluentTokens
import Primitive
import Program
import Signals exposing [Attr, Elem, HandlerOf, Signal]
import SystemFacts

## Pure-Roc Fluent 2 layout containers, scroll view, split pane, media views,
## file drop target, and typography composed from `Primitive` `prim-*` elements
## and host-owned semantic `@token`s / [FluentTokens]. Hosted builders emit flat
## zero-hole `Primitive.static_*` nodes with `@token`, `text-style`, and
## `text-tone` attributes resolved directly by `SceneHost` with zero
## `roc-system-facts` subscriptions. Decoupled from `Ui` to avoid circular imports.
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

	## A named scalar uniform parameter for a pixel shader (`name=value`).
	ShaderParameter : { name : Str, value : F32 }

	## A precompiled ps_5_0 shader asset and its `b0` scalar parameters.
	ShaderBackdropProps := { shader : Str, parameters : List(ShaderParameter) ?? [] }

	## Surface fill of a panel: inset layer, elevated card, accent tint, parent
	## ground, or an elevated hero card with its own packaged pixel shader.
	PanelSurface : [Inset, Elevated, AccentTint, Transparent, ShaderSurface(ShaderBackdropProps)]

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

	## Resolved Fluent 2 overlay scroll bar colors across Light, Dark, and High Contrast themes.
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

	## Visual state of the splitter strip (`Rest`, `Hover`, `Pressed`, `Dragging`, `Disabled`).
	SplitterState : [Rest, Hover, Pressed, Dragging, Disabled]

	## Pointer phase of the splitter: idle, pressed without movement, or dragging.
	SplitterPhase : [Idle, Pressed, Dragging]

	## Resolved Fluent 2 splitter colors across Light, Dark, and High Contrast themes.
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
		collapsed : Signal(ctx, SplitCollapse) ?? Signals.const(Expanded),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		label : Signal(ctx, Str) ?? Signals.const("Splitter"),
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

	## Named entries of the Fluent 2 optical typography ramp.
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
	## `size_scale_pct` optionally adjusts optical font size as a percentage of the active
	## `text-style` size (default `100`, e.g. `92` to optically match a larger x-height
	## monospace face to the UI font across all densities).
	PackagedFontProps := {
		asset : Str,
		family : Str,
		face : [Regular, Bold, Italic, BoldItalic] ?? Regular,
		size_scale_pct : U16 ?? 100,
	}.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	format_size_scale_pct : U16 -> Str
	format_size_scale_pct = |pct| {
		clamped = pct.max(50).min(200)
		whole = clamped // 100
		rem = clamped % 100
		rem_str = if (rem < 10) "0${rem.to_str()}" else rem.to_str()
		"${whole.to_str()}.${rem_str}"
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

	## Live-region announcement politeness for persistent status text.
	Announcement : [Quiet, Polite, Assertive]

	## Persistent feedback that announces a changed message politely, assertively, or stays quiet.
	StatusTextProps := { announcement : Announcement ?? Polite, text : TextProps ?? {} }

	## Interruption priority of an imperative accessibility announcement (`NotificationProcessing`).
	AnnouncementPoliteness : [Polite, Assertive]

	## Semantic category of an imperative accessibility announcement (`NotificationKind`).
	AnnouncementKind : [ActionCompleted, ActionAborted, ItemAdded, ItemRemoved, Other]

	## One imperative screen-reader announcement (`UiaRaiseNotificationEvent`).
	## Increment `seq` to trigger a new announcement even when `text` repeats;
	## an empty `text` suppresses emission.
	AnnouncementEvent := {
		seq : U64,
		text : Str,
		politeness : AnnouncementPoliteness ?? Polite,
		kind : AnnouncementKind ?? Other,
		activity : Str ?? "app",
	}.{
		is_eq : _
	}

	## Desired imperative announcement payload before monotonic sequence assignment.
	AnnouncementInput := {
		text : Str,
		politeness : AnnouncementPoliteness ?? Polite,
		kind : AnnouncementKind ?? Other,
		activity : Str ?? "app",
	}.{
		is_eq : _
	}

	## Monotonic sequence state for deriving [AnnouncementEvent]s from reactive inputs.
	AnnouncementTracker := {
		seq : U64,
		current : AnnouncementEvent,
	}.{
		is_eq : _
	}

	## Accessible label and optional details for an informative graphic.
	GraphicDescriptionProps(ctx) := {
		label : Signal(ctx, Str),
		details : Signal(ctx, [NoDetails, Details(Str)]) ?? Signals.const(NoDetails),
	}

	## Describe an informative graphic or omit a decorative graphic from accessibility views.
	GraphicDescription(ctx) := [Described(GraphicDescriptionProps(ctx)), Decorative]

	## Bitmap scaling mode for hosted image views (`Stretch` maps to `image-fit="fill"`).
	ImageFit : [Stretch, Contain]

	## Horizontal sizing for shader views: fixed DIP width or all available width.
	MediaWidth : [Fixed(U32), Fill]

	## Whether a control's label renders visibly or serves assistive technology only.
	LabelVisibility : [Visible, AccessibleOnly]

	## Visual style for a hosted file drop target.
	DropTargetStyle : [DropZone, Borderless]

	## Props for `FluentLayout.hosted_image`.
	HostedImageProps(ctx) := {
		description : GraphicDescription(ctx) ?? Decorative,
		width : U32,
		height : U32,
		fit : ImageFit ?? Stretch,
		present : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		extra_attrs : List(Attr(ctx)) ?? [],
		attachments : List(Elem(ctx)) ?? [],
	}

	## Props for `FluentLayout.hosted_asset_image`.
	HostedAssetImageProps(ctx) := {
		description : GraphicDescription(ctx) ?? Decorative,
		width : U32,
		height : U32,
		fit : ImageFit ?? Stretch,
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Props for `FluentLayout.hosted_shader_view`.
	HostedShaderViewProps(ctx) := {
		description : GraphicDescription(ctx) ?? Decorative,
		shader : Str,
		width : MediaWidth,
		height : U32,
		texture : Signal(ctx, Str) ?? Signals.const(""),
		second_texture : Signal(ctx, Str) ?? Signals.const(""),
		parameters : Signal(ctx, List(ShaderParameter)) ?? Signals.const([]),
		sampling : [Nearest, Linear] ?? Linear,
		extra_attrs : List(Attr(ctx)) ?? [],
		attachments : List(Elem(ctx)) ?? [],
	}

	## Props for `FluentLayout.hosted_file_drop_target`, matching `Ui.FileDropTargetProps`.
	FileDropTargetProps(ctx) := {
		label : Signal(ctx, Str),
		on_files : Signals.FilesHandler(ctx),
		style : DropTargetStyle ?? DropZone,
		label_visibility : LabelVisibility ?? Visible,
		radius : U32 ?? 8,
	}

	# --- Geometry and motion constants ---

	## Splitter strip thickness in DIPs (hit target and hover plate).
	splitter_strip_dip : F64
	splitter_strip_dip = 16.0

	## Splitter keyboard and accessibility step in DIPs (`KeyboardIncrement`).
	splitter_step_dip : F64
	splitter_step_dip = 8.0

	## Opacity of the splitter grip while disabled.
	splitter_disabled_grip_opacity : F32
	splitter_disabled_grip_opacity = 0.45

	## Scroll bar width including its arrow buttons (`ScrollBarSize`).
	scroll_bar_dip : U32
	scroll_bar_dip = 12

	## Visible thumb thickness in DIPs while collapsed (2) and expanded (6).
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
	vstack = |props, children| FluentLayout.hosted_vstack(props, children)

	## Lay out children vertically with zero-hole static layout attributes.
	hosted_vstack : StackProps, List(Elem(ctx)) -> Elem(ctx)
	hosted_vstack = |props, children| Primitive.static_box(
		{ layout: FluentLayout.stack_layout(Column, props) },
		children,
	)

	## Lay out children horizontally, or vertically below a configured width in DIP.
	hstack : StackProps, List(Elem(ctx)) -> Elem(ctx)
	hstack = |props, children| FluentLayout.hosted_hstack(props, children)

	## Lay out children horizontally with zero-hole static layout attributes.
	hosted_hstack : StackProps, List(Elem(ctx)) -> Elem(ctx)
	hosted_hstack = |props, children| Primitive.static_box(
		{ layout: FluentLayout.stack_layout(Row, props) },
		children,
	)

	## A transparent flexible spacer that absorbs leftover space along a stack's main axis.
	spacer : () -> Elem(ctx)
	spacer = || FluentLayout.hosted_spacer()

	## A zero-hole transparent flexible spacer that absorbs leftover space along a stack's main axis.
	hosted_spacer : () -> Elem(ctx)
	hosted_spacer = || Primitive.static_box({ layout: Primitive.Layout.{ grow: 1.0 } }, [])

	## An empty zero-hole placeholder element with no layout footprint, suited to
	## the false branch of `Signals.when`.
	empty : () -> Elem(ctx)
	empty = || FluentLayout.hosted_empty()

	## A zero-hole empty placeholder element with no layout footprint.
	hosted_empty : () -> Elem(ctx)
	hosted_empty = || Signals.text("")

	## Give a child a weighted share of leftover space along its parent stack's main axis.
	flex : U32, Elem(ctx) -> Elem(ctx)
	flex = |weight, child| FluentLayout.hosted_flex(weight, child)

	## Give a child a weighted share of leftover space with zero-hole static layout attributes.
	hosted_flex : U32, Elem(ctx) -> Elem(ctx)
	hosted_flex = |weight, child| Primitive.static_box(
		{ layout: Primitive.Layout.{ dir: Column, align: Stretch, fill_w: Bool.True, grow: weight.max(1).to_f32(), min_w: Px(0.0), min_h: Px(0.0) } },
		[child],
	)

	## Lay out children left-to-right, wrapping onto the next run when a child exceeds the available width.
	wrap : WrapProps, List(Elem(ctx)) -> Elem(ctx)
	wrap = |props, children| FluentLayout.hosted_wrap(props, children)

	## Lay out children left-to-right with wrapping and zero-hole static layout attributes.
	hosted_wrap : WrapProps, List(Elem(ctx)) -> Elem(ctx)
	hosted_wrap = |props, children| Primitive.static_box(
		{ layout: FluentLayout.wrap_layout(props) },
		children,
	)

	## Lay out children in equal-width column tracks with equalized row heights.
	grid : GridProps, List(Elem(ctx)) -> Elem(ctx)
	grid = |props, children| FluentLayout.hosted_grid(props, children)

	## Lay out children in equal-width column tracks with zero-hole static layout attributes.
	hosted_grid : GridProps, List(Elem(ctx)) -> Elem(ctx)
	hosted_grid = |props, children| Primitive.static_box(
		{
			layout: FluentLayout.grid_layout(props),
			extra_attrs: [Signals.attr("spec-kind", "grid")],
		},
		children,
	)

	## A padded Fluent 2 surface (`background.layer.default` inset, `background.card.default`
	## elevated card, accent tint, transparent or shader hero card) with an optional card or surface stroke.
	panel : PanelProps, Elem(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	panel = |props, content, tokens| Primitive.box(
		{
			layout: Signals.const(FluentLayout.panel_layout(props)),
			paint: tokens.map(|t| FluentLayout.panel_paint(props.surface, props.border, props.radius, t)),
			extra_attrs: panel_extra_attrs(props.surface),
		},
		[content],
	)

	## Self-hosted single-surface panel using host-resolved `@token` fills and
	## strokes with zero `roc-system-facts` subscriptions and zero carrier nodes.
	hosted_panel : PanelProps, Elem(ctx) -> Elem(ctx)
	hosted_panel = |props, content| Primitive.static_box(
		{
			layout: FluentLayout.panel_layout(props),
			paint: FluentLayout.static_panel_paint(props.surface, props.border, props.radius),
			extra_attrs: panel_extra_attrs(props.surface),
		},
		[content],
	)

	## A Fluent 2 scroll view: a `prim-scroll` viewport carrying the overlay
	## scroll bar colors, geometry, and timings as `sv-*` attributes with
	## `spec-kind="scroll-view"`.
	scroll_view : ScrollViewProps, Elem(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	scroll_view = |props, content, tokens| Primitive.scroll(
		{
			axis: FluentLayout.scroll_axis(props.axis),
			layout: Signals.const(FluentLayout.scroll_view_layout(props)),
			extra_attrs: scroll_view_static_attrs({}).concat(scroll_bar_attrs(tokens.map(FluentLayout.scroll_bar_tokens))),
		},
		[content],
	)

	## Self-hosted single-surface scroll view using `Primitive.static_scroll`
	## with zero `roc-system-facts` subscriptions and zero carrier nodes.
	hosted_scroll_view : ScrollViewProps, Elem(ctx) -> Elem(ctx)
	hosted_scroll_view = |props, content| Primitive.static_scroll(
		{
			axis: FluentLayout.scroll_axis(props.axis),
			layout: FluentLayout.scroll_view_layout(props),
			extra_attrs: scroll_view_static_attrs({}),
		},
		[content],
	)

	## A Fluent 2 resizable two-pane container: a 16 DIP splitter strip with a
	## centered 4 x 24 grip pill, transparent at rest, `controlAlt`
	## hover/press/drag plates, resize cursor, pointer capture, 8 DIP keyboard
	## steps, Home/End limits, Escape to cancel a drag, and a `RangeValue`
	## accessibility value of the first pane's size.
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
		})
		split_pane_view(props, first, second, strip)
	}

	## Self-hosted controlled split pane using host-resolved `@token` splitter
	## paint with zero `roc-system-facts` subscriptions.
	hosted_split_pane : SplitPaneProps(ctx), Elem(ctx), Elem(ctx) -> Elem(ctx)
	hosted_split_pane = |props, first, second| {
		strip = hosted_splitter_view({
			value: props.value,
			on_change: props.on_change,
			orientation: props.orientation,
			min_first: props.min_first,
			min_second: props.min_second,
			enabled: props.enabled,
			label: props.label,
		})
		split_pane_view(props, first, second, strip)
	}

	## Self-hosted uncontrolled split pane matching `Ui.split_pane`. Keeps both
	## `Elem(ctx)` panes directly in `ctx` under a zero-hole `prim-box` carrying
	## `spec-kind="split-pane"`, `split-orientation`, `split-initial-primary`,
	## `split-min-primary`, `split-min-secondary`, and `split-height`; the host's
	## `SplitPaneWidget` resolves its live palette directly from `SceneTokens`.
	hosted_uncontrolled_split_pane : UncontrolledSplitPaneProps, Elem(ctx), Elem(ctx) -> Elem(ctx)
	hosted_uncontrolled_split_pane = |props, primary, secondary| {
		orientation = props.orientation
		initial = FluentLayout.clamp_split_value(
			FluentLayout.split_value(Primary(props.initial_primary)),
			props.min_primary,
			props.min_secondary,
		)
		layouts = FluentLayout.split_pane_layouts(initial, Expanded, orientation, props.min_primary, props.min_secondary)
		pane = |layout, content| Primitive.static_box(
			{
				layout,
				paint: Primitive.Paint.{ clip: Bool.True },
			},
			[content],
		)
		Primitive.static_box(
			{
				layout: split_container_layout(orientation, props.height),
				paint: Primitive.Paint.{ clip: Bool.True },
				extra_attrs: [
					Signals.attr("spec-kind", "split-pane"),
					Signals.attr("split-orientation", if (orientation == Horizontal) "horizontal" else "vertical"),
					Signals.attr("split-initial-primary", props.initial_primary.to_str()),
					Signals.attr("split-min-primary", props.min_primary.to_str()),
					Signals.attr("split-min-secondary", props.min_secondary.to_str()),
					Signals.attr("split-height", size_spec_word(props.height)),
				],
			},
			[
				pane(layouts.first, primary),
				pane(layouts.second, secondary),
			],
		)
	}

	# --- Media & File Drop ---

	## Single-surface raster image (`prim-image` with `spec-kind="image"`).
	hosted_image : HostedImageProps(ctx) -> Elem(ctx)
	hosted_image = |props| {
		fit = image_fit_prim(props.fit)
		layout = Primitive.Layout.{ w: Px(props.width.to_f32()), h: Px(props.height.to_f32()), shrink: 0.0 }
		a11y = graphic_static_a11y(props.description)
		extra_attrs = [
			Signals.attr("spec-kind", "image"),
			Signals.attr("width", props.width.to_str()),
			Signals.attr("height", props.height.to_str()),
			Signals.attr("fit", image_fit_word(props.fit)),
			Signals.attr_s("graphic-present", props.present.map(bool_word)),
		]
			.concat(graphic_attrs(props.description))
			.concat(props.extra_attrs)
		static_image_with_attachments(fit, layout, a11y, extra_attrs, props.attachments)
	}

	## Single-surface packaged asset image (`prim-image` with `spec-kind="asset-image"`).
	hosted_asset_image : Signal(ctx, Str), HostedAssetImageProps(ctx) -> Elem(ctx)
	hosted_asset_image = |path, props| Primitive.static_image({
		fit: image_fit_prim(props.fit),
		layout: Primitive.Layout.{ w: Px(props.width.to_f32()), h: Px(props.height.to_f32()), shrink: 0.0 },
		a11y: graphic_static_a11y(props.description),
		extra_attrs: [
			Signals.attr("spec-kind", "asset-image"),
			Signals.attr_s("asset", path),
			Signals.attr_s("graphic-present", path.map(|name| bool_word(!name.is_empty()))),
			Signals.attr("width", props.width.to_str()),
			Signals.attr("height", props.height.to_str()),
			Signals.attr("fit", image_fit_word(props.fit)),
		]
			.concat(graphic_attrs(props.description))
			.concat(props.extra_attrs),
	})

	## Single-surface pixel shader view (`prim-image` with `spec-kind="shader-view"`).
	hosted_shader_view : HostedShaderViewProps(ctx) -> Elem(ctx)
	hosted_shader_view = |props| {
		layout = Primitive.Layout.{
			w: match props.width {
				Fixed(dip) => Px(dip.to_f32())
				Fill => Pct(100.0)
			},
			h: Px(props.height.to_f32()),
		}
		a11y = graphic_static_a11y(props.description)
		extra_attrs = [
			Signals.attr("spec-kind", "shader-view"),
			Signals.attr("shader", props.shader),
			Signals.attr(
				"width",
				match props.width {
					Fixed(dip) => dip.to_str()
					Fill => "fill"
				},
			),
			Signals.attr("height", props.height.to_str()),
			Signals.attr_s("texture", props.texture),
			Signals.attr_s("second-texture", props.second_texture),
			Signals.attr_s("parameters", props.parameters.map(FluentLayout.encode_shader_parameters)),
			Signals.attr("sampling", if (props.sampling == Nearest) "nearest" else "linear"),
		]
			.concat(graphic_attrs(props.description))
			.concat(props.extra_attrs)
		static_image_with_attachments(Fill, layout, a11y, extra_attrs, props.attachments)
	}

	## Single-surface file drop target (`prim-box` with `spec-kind="file-drop-target"`),
	## styled with host-resolved `@token` surface/border/hover/focus paint and zero
	## inset when `Borderless`.
	hosted_file_drop_target : FileDropTargetProps(ctx), Elem(ctx) -> Elem(ctx)
	hosted_file_drop_target = |props, content| {
		layout = match props.style {
			DropZone => Primitive.Layout.{ dir: Column, gap: 6.0, pad: Primitive.edges_all(12.0), align: Stretch, w: Pct(100.0), min_w: Px(0.0), min_h: Px(0.0) }
			Borderless => Primitive.Layout.{ dir: Column, align: Stretch, w: Pct(100.0), min_w: Px(0.0), min_h: Px(0.0) }
		}
		paint = match props.style {
			DropZone => Primitive.Paint.{
				fill_token: "@layer.default",
				border_token: "@stroke.control.default",
				border_width: Uniform(1.0),
				radius: props.radius.to_f32(),
				hover_fill: "@card.secondary",
				hover_border: "@accent.default",
				focus_border: "@stroke.focus.outer",
			}
			Borderless => Primitive.Paint.{
				radius: props.radius.to_f32(),
				hover_border: "@accent.default",
				focus_border: "@stroke.focus.outer",
			}
		}
		children = match props.label_visibility {
			Visible => [
				Primitive.static_text(
					props.label,
					{
						style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary" },
					},
				),
				content,
			]
			AccessibleOnly => [content]
		}
		Primitive.static_box(
			{
				layout,
				paint,
				a11y: Primitive.A11y.{ role: Role(Region) },
				extra_attrs: [
					Signals.attr("spec-kind", "file-drop-target"),
					Signals.attr_s("label", props.label),
					Signals.attr_s("a11y-name", props.label),
					Signals.attr("drop-style", if (props.style == Borderless) "borderless" else "drop-zone"),
					Signals.attr("label-visibility", if (props.label_visibility == AccessibleOnly) "accessible-only" else "visible"),
					Signals.on_files(Drop, props.on_files),
				],
			},
			children,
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
			layout: Signals.const(text_layout(props)),
			style: tokens.map(|t| FluentLayout.text_paint(props, t)),
		},
	)

	## A `Role::Status` label that announces a changed message without moving
	## focus: `a11y-live="polite"` for `Polite`, `a11y-live="assertive"` for
	## `Assertive`, and no live region for `Quiet`.
	status_text : Signal(ctx, Str), StatusTextProps, Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	status_text = |message, props, tokens| Primitive.text(
		message,
		{
			layout: Signals.const(text_layout(props.text)),
			style: tokens.map(|t| FluentLayout.text_paint(props.text, t)),
			a11y: Signals.const(FluentLayout.status_a11y(props.announcement)),
		},
	)

	## Single flat Body label resolved directly from `SceneTokens` with zero
	## wrapper boxes, zero `roc-system-facts` subscriptions, and zero attr holes.
	hosted_text : Signal(ctx, Str) -> Elem(ctx)
	hosted_text = |value| FluentLayout.hosted_text_with(value, {})

	## Single flat type-ramp label resolved directly from `SceneTokens` via
	## `text-style` and `text-tone` on a single `prim-text` element.
	hosted_text_with : Signal(ctx, Str), TextProps -> Elem(ctx)
	hosted_text_with = |value, props| Primitive.static_text(
		value,
		{
			layout: text_layout(props),
			style: FluentLayout.static_text_paint(props),
			extra_attrs: [Signals.attr("spec-kind", "text")]
				.concat(text_width_attrs(props))
				.concat(text_font_attrs(props.font)),
		},
	)

	## Single flat status label resolved directly from `SceneTokens` on a single
	## `prim-text` element carrying `spec-kind="status-text"` and `a11y-role="status"`.
	hosted_status_text : Signal(ctx, Str), StatusTextProps -> Elem(ctx)
	hosted_status_text = |message, props| Primitive.static_text(
		message,
		{
			layout: text_layout(props.text),
			style: FluentLayout.static_text_paint(props.text),
			a11y: FluentLayout.status_a11y(props.announcement),
			extra_attrs: [
				Signals.attr("spec-kind", "status-text"),
				Signals.attr("announcement", FluentLayout.announcement_word(props.announcement)),
			]
				.concat(text_width_attrs(props.text))
				.concat(text_font_attrs(props.text.font)),
		},
	)

	## Reactive `a11y-announce` attribute that stays absent when `event.text` is empty
	## and encodes `<seq>|<politeness>|<kind>|<activity_id>|<display_text>` otherwise.
	announce_attr : Signal(ctx, AnnouncementEvent) -> Attr(ctx)
	announce_attr = |event| Signals.attr_presence(
		"a11y-announce",
		event.map(
			|ev| {
				encoded = FluentLayout.encode_a11y_announce(ev)
				if (encoded.is_empty()) Absent else Present(encoded)
			},
		),
	)

	## Invisible zero-footprint announcement anchor for imperative notifications
	## (async worker completions, transient toasts, and background confirmations).
	hosted_announce : Signal(ctx, AnnouncementEvent) -> Elem(ctx)
	hosted_announce = |event| Primitive.static_box(
		{
			layout: Primitive.Layout.{ pos: Absolute, w: Px(0.0), h: Px(0.0), shrink: 0.0 },
			extra_attrs: [
				Signals.attr("spec-kind", "announce"),
				FluentLayout.announce_attr(event),
			],
		},
		[],
	)

	## Track a reactive [AnnouncementInput] with a strictly monotonic `seq` (`>= 1`)
	## synchronously in the same turn and pass the resulting [AnnouncementEvent]
	## signal to `body`.
	with_tracked_announcement : Signal(ctx, AnnouncementInput), (Signal(Signals.In(ctx, AnnouncementTracker), AnnouncementEvent) -> Elem(Signals.In(ctx, AnnouncementTracker))) -> Elem(ctx)
	with_tracked_announcement = |input, body| Signals.resource(
		input,
		{
			init: FluentLayout.initial_announcement_tracker,
			pending: FluentLayout.step_announcement_tracker,
			plan: no_announcement_asks,
			resolve: |tracker, _, _| tracker,
		},
		|tracker_sig| body(tracker_sig.map(|t| t.current)),
	)

	## Invisible zero-footprint announcement anchor that automatically increments `seq`
	## whenever `input` becomes non-empty or changes.
	hosted_announce_tracked : Signal(ctx, AnnouncementInput) -> Elem(ctx)
	hosted_announce_tracked = |input| FluentLayout.with_tracked_announcement(
		input,
		|event| FluentLayout.hosted_announce(event),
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
		fill_w: Bool.True,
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
		fill_w: Bool.True,
		wrap: Bool.True,
	}

	## Map grid props onto a `prim-box` CSS Grid layout with equal-height rows.
	grid_layout : GridProps -> Primitive.Layout
	grid_layout = |props| Primitive.Layout.{
		grid_tracks: match props.columns {
			FixedColumns(count) => [RepeatFixed(count.max(1).min(128).to_u16_wrap(), SimpleMinMax(MinPx(0.0), MaxFr(1.0)))]
			AutoFill({ min_width }) => [RepeatAutoFill(SimpleMinMax(MinPx(min_width.max(1).to_f32()), MaxFr(1.0)))]
		},
		col_gap: props.column_gap.to_f32(),
		row_gap: props.row_gap.to_f32(),
		pad: FluentLayout.padding_dips(props.padding),
		align: Stretch,
		fill_w: Bool.True,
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
			Fixed(dip) => { ..base, w: Px(dip.to_f32()), shrink: 0.0 }
			Fill => { ..base, w: Pct(100.0) }
		}
		match props.height {
			Natural => with_width
			Fixed(dip) => { ..with_width, h: Px(dip.to_f32()) }
			Fill => { ..with_width, grow: 1.0, min_h: Px(props.min_height.to_f32()) }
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
			Elevated | ShaderSurface(_) => Color(tokens.card)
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

	## Resolve a hosted panel's paint using host-resolved `@token` fills and strokes.
	static_panel_paint : PanelSurface, PanelBorder, U32 -> Primitive.Paint
	static_panel_paint = |surface, border, radius| {
		fill_token = match surface {
			Transparent => ""
			Inset => "@layer.default"
			Elevated | ShaderSurface(_) => "@card.default"
			AccentTint => "@badge.accent.fill"
		}
		(border_token, border_width) = match border {
			NoBorder => ("", 0.0)
			Subtle => ("@stroke.card.default", 1.0)
			Outline => ("@stroke.surface", 1.0)
		}
		Primitive.Paint.{
			fill_token,
			border_token,
			border_width: Uniform(border_width),
			radius: radius.to_f32(),
		}
	}

	## Encode shader scalar parameters as newline-separated `name=value` lines.
	encode_shader_parameters : List(ShaderParameter) -> Str
	encode_shader_parameters = |parameters| Str.join_with(
		parameters.map(
			|parameter|
				if parameter.name.contains("=") or parameter.name.contains("\n") or parameter.name.contains("\r") {
					"invalid shader parameter"
				} else {
					"${parameter.name}=${parameter.value.to_str()}"
				},
		),
		"\n",
	)

	## Encode a shader panel backdrop as `shader\n<asset>[\n<params>]`.
	encode_shader_backdrop : ShaderBackdropProps -> Str
	encode_shader_backdrop = |props|
		if props.parameters.is_empty() {
			"shader\n${props.shader}"
		} else {
			"shader\n${props.shader}\n${FluentLayout.encode_shader_parameters(props.parameters)}"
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

	## Apply a key press to a focused splitter: Left/Right (`Horizontal`) or
	## Up/Down (`Vertical`) move by 8 DIP, Shift or Ctrl add no larger step,
	## Home/End jump to the first pane's minimum/maximum, and other keys or
	## Alt/Win chords are ignored.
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
			Click | Expand | Collapse | Select | AddToSelection | RemoveFromSelection | MarkClick(_) | MarkFocus(_) => return Err(Ignored)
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

	## Resolve a Fluent 2 type ramp entry. Families follow the optical size:
	## `Small` (caption), `Text` (body sizes), and `Display` (subtitle and up),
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
		(family, weight, slant) = match props.font {
			SystemFont => (ramp.font_family, ramp.font_weight, Normal)
			PackagedFont(font) =>
				match font.face {
					Regular => (font.family, ramp.font_weight, Normal)
					Bold => (font.family, 700, Normal)
					Italic => (font.family, ramp.font_weight, Italic)
					BoldItalic => (font.family, 700, Italic)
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
			slant,
			numerals: props.numerals,
		}
	}

	## Map a label's typography role to the host's `text-style` shortcut word.
	text_style_word : TextStyle -> Str
	text_style_word = |style| match style {
		Body => "body"
		BodyStrong => "body-strong"
		Caption => "caption"
		Heading => "heading"
		Subtitle => "subtitle"
		Title => "title"
		Display => "display"
		Monospace => "monospace"
	}

	## Map a label's semantic foreground tone to the host's `text-tone` shortcut word.
	text_tone_word : TextTone -> Str
	text_tone_word = |tone| match tone {
		PrimaryText => "primary"
		SecondaryText => "secondary"
		AccentText => "accent"
		PositiveText => "success"
		WarningText => "warning"
		CriticalText => "critical"
	}

	## Resolve a hosted label's static `Primitive.TextPaint` using host-resolved
	## `text-style` and `text-tone` attributes (0 signal holes).
	static_text_paint : TextProps -> Primitive.TextPaint
	static_text_paint = |props| {
		(weight, slant) = match props.font {
			SystemFont => (400, Normal)
			PackagedFont(font) =>
				match font.face {
					Regular => (400, Normal)
					Bold => (700, Normal)
					Italic => (400, Italic)
					BoldItalic => (700, Italic)
				}
		}
		Primitive.TextPaint.{
			text_style: FluentLayout.text_style_word(props.style),
			text_tone: FluentLayout.text_tone_word(props.tone),
			font_weight: weight,
			align: props.align,
			wrap: match props.overflow {
				Wrap => Wrap
				EllipsizeEnd => Ellipsis
			},
			slant,
			numerals: props.numerals,
		}
	}

	## Map a status-text [Announcement] politeness to its spec attribute word.
	announcement_word : Announcement -> Str
	announcement_word = |announcement| match announcement {
		Quiet => "quiet"
		Polite => "polite"
		Assertive => "assertive"
	}

	## Accessibility of a status label: `Role::Status` with quiet, polite, or assertive live-region politeness.
	status_a11y : Announcement -> Primitive.A11y
	status_a11y = |announcement| Primitive.A11y.{
		role: Role(Status),
		live: match announcement {
			Quiet => Off
			Polite => Polite
			Assertive => Assertive
		},
	}

	## Encode an [AnnouncementEvent] into the `a11y-announce` wire format:
	## `"<seq>|<politeness>|<kind>|<activity_id>|<display_text>"`, or `""` when
	## `text` is empty/whitespace. Any `|` or line breaks in `activity` are sanitized.
	encode_a11y_announce : AnnouncementEvent -> Str
	encode_a11y_announce = |event| {
		display_text = sanitize_announce_text(event.text)
		if display_text.is_empty() {
			return ""
		}
		politeness = match event.politeness {
			Polite => "polite"
			Assertive => "assertive"
		}
		kind = match event.kind {
			ActionCompleted => "action-completed"
			ActionAborted => "action-aborted"
			ItemAdded => "item-added"
			ItemRemoved => "item-removed"
			Other => "other"
		}
		activity_id = sanitize_activity_id(event.activity)
		"${event.seq.to_str()}|${politeness}|${kind}|${activity_id}|${display_text}"
	}

	## Initial silent [AnnouncementTracker] (`seq: 0`, empty text).
	initial_announcement_tracker : AnnouncementTracker
	initial_announcement_tracker = AnnouncementTracker.{
		seq: 0,
		current: AnnouncementEvent.{ seq: 0, text: "" },
	}

	## Advance an [AnnouncementTracker] when the desired [AnnouncementInput] changes.
	## Preserves `seq` monotonically across clears and increments `seq` whenever
	## a non-empty announcement enters or changes.
	step_announcement_tracker : AnnouncementTracker, AnnouncementInput -> AnnouncementTracker
	step_announcement_tracker = |prev, next| {
		cleaned = sanitize_announce_text(next.text)
		if cleaned.is_empty() {
			AnnouncementTracker.{
				seq: prev.seq,
				current: AnnouncementEvent.{
					seq: prev.seq,
					text: "",
					politeness: next.politeness,
					kind: next.kind,
					activity: next.activity,
				},
			}
		} else {
			activity = sanitize_activity_id(next.activity)
			same_active = !prev.current.text.is_empty()
				and prev.current.text == cleaned
				and prev.current.politeness == next.politeness
				and prev.current.kind == next.kind
				and prev.current.activity == activity
			if same_active {
				prev
			} else {
				seq = prev.seq + 1
				AnnouncementTracker.{
					seq,
					current: AnnouncementEvent.{
						seq,
						text: cleaned,
						politeness: next.politeness,
						kind: next.kind,
						activity,
					},
				}
			}
		}
	}

	## A zero-inset, absolutely positioned layer that fills its parent's padding box.
	fill_layer_layout : Primitive.Layout
	fill_layer_layout = Primitive.Layout.{
		pos: Absolute,
		inset: Primitive.Insets.{ top: Px(0.0), right: Px(0.0), bottom: Px(0.0), left: Px(0.0) },
	}
}

sanitize_activity_id : Str -> Str
sanitize_activity_id = |raw| {
	cleaned = raw
		.replace_each("|", "-")
		.replace_each("\r", " ")
		.replace_each("\n", " ")
		.trim()
	if (cleaned.is_empty()) "app" else cleaned
}

sanitize_announce_text : Str -> Str
sanitize_announce_text = |raw|
	raw
		.replace_each("\r\n", " ")
		.replace_each("\r", " ")
		.replace_each("\n", " ")
		.trim()

no_announcement_asks : FluentLayout.AnnouncementInput -> List(Effect.Ask({}, []))
no_announcement_asks = |_| []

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

panel_extra_attrs : FluentLayout.PanelSurface -> List(Attr(ctx))
panel_extra_attrs = |surface| match surface {
	ShaderSurface(shader) => [
		Signals.attr("spec-kind", "panel"),
		Signals.attr("backdrop", FluentLayout.encode_shader_backdrop(shader)),
	]
	_ => [Signals.attr("spec-kind", "panel")]
}

image_fit_prim : FluentLayout.ImageFit -> Primitive.ImageFit
image_fit_prim = |fit| match fit {
	Stretch => Fill
	Contain => Contain
}

image_fit_word : FluentLayout.ImageFit -> Str
image_fit_word = |fit| match fit {
	Stretch => "stretch"
	Contain => "contain"
}

graphic_static_a11y : FluentLayout.GraphicDescription(ctx) -> Primitive.A11y
graphic_static_a11y = |description| match description {
	Decorative => Primitive.A11y.{ hidden: Bool.True }
	Described(_) => Primitive.A11y.{ role: Role(Image) }
}

graphic_attrs : FluentLayout.GraphicDescription(ctx) -> List(Attr(ctx))
graphic_attrs = |description| match description {
	Decorative => [Signals.attr("graphic-kind", "decorative")]
	Described(props) => {
		details_text = props.details.map(
			|current| match current {
				NoDetails => ""
				Details(text) => text
			},
		)
		[
			Signals.attr("graphic-kind", "described"),
			Signals.attr_s("label", props.label),
			Signals.attr_s("a11y-name", props.label),
			Signals.attr_s("graphic-details", details_text),
			Signals.attr_presence("a11y-description", details_text.map(|text| if (text.is_empty()) Absent else Present(text))),
		]
	}
}

static_image_with_attachments : Primitive.ImageFit, Primitive.Layout, Primitive.A11y, List(Attr(ctx)), List(Elem(ctx)) -> Elem(ctx)
static_image_with_attachments = |fit, layout, a11y, extra_attrs, attachments|
	if attachments.is_empty() {
		Primitive.static_image({ fit, layout, a11y, extra_attrs })
	} else {
		fit_attrs = if (fit == Contain) [] else [Signals.attr("image-fit", Primitive.encode_image_fit(fit))]
		attrs = fit_attrs
			.concat(Primitive.static_layout_attrs(layout))
			.concat(Primitive.static_a11y_attrs(a11y))
			.concat(extra_attrs)
		Signals.element("prim-image", attrs, attachments)
	}

text_layout : FluentLayout.TextProps -> Primitive.Layout
text_layout = |props| match props.width {
	Natural => Primitive.Layout.{}
	Fill => Primitive.Layout.{ w: Pct(100.0) }
}

text_width_attrs : FluentLayout.TextProps -> List(Attr(ctx))
text_width_attrs = |props|
	if props.width == Fill {
		[Signals.attr("fill", "true")]
	} else {
		[]
	}

text_font_attrs : FluentLayout.TextFont -> List(Attr(ctx))
text_font_attrs = |font| match font {
	SystemFont => []
	PackagedFont(packaged) => {
		var $attrs = [
			Signals.attr("font-asset", packaged.asset),
			Signals.attr("font-family", packaged.family),
			Signals.attr(
				"font-face",
				match packaged.face {
					Regular => "regular"
					Bold => "bold"
					Italic => "italic"
					BoldItalic => "bold-italic"
				},
			),
		]
		if packaged.size_scale_pct != 100 {
			$attrs = $attrs.append(Signals.attr("font-size-scale", FluentLayout.format_size_scale_pct(packaged.size_scale_pct)))
		}
		$attrs
	}
}

scroll_view_static_attrs : {} -> List(Attr(ctx))
scroll_view_static_attrs = |{}| [
	Signals.attr("spec-kind", "scroll-view"),
	Signals.attr("sv-bar", FluentLayout.scroll_bar_dip.to_str()),
	Signals.attr("sv-margin", "1"),
	Signals.attr("sv-thumb-rest", FluentLayout.scroll_thumb_rest_dip.to_str()),
	Signals.attr("sv-thumb-expanded", FluentLayout.scroll_thumb_expanded_dip.to_str()),
	Signals.attr("sv-thumb-min", FluentLayout.scroll_thumb_min_dip.to_str()),
	Signals.attr("sv-line", FluentLayout.scroll_line_dip.to_str()),
	Signals.attr("sv-expand-delay", "400"),
	Signals.attr("sv-contract-delay", "500"),
	Signals.attr("sv-expand-ms", FluentTokens.control_fast_ms.to_str()),
	Signals.attr("sv-fade-ms", FluentTokens.control_faster_ms.to_str()),
	Signals.attr("sv-hide-delay", "2000"),
]

scroll_bar_attrs : Signal(ctx, FluentLayout.ScrollBarTokens) -> List(Attr(ctx))
scroll_bar_attrs = |bar| [
	Signals.attr_s("sv-thumb", bar.map(|b| FluentTokens.format_rgba(b.thumb))),
	Signals.attr_s("sv-thumb-hover", bar.map(|b| FluentTokens.format_rgba(b.thumb_hover))),
	Signals.attr_s("sv-thumb-pressed", bar.map(|b| FluentTokens.format_rgba(b.thumb_pressed))),
	Signals.attr_s("sv-thumb-disabled", bar.map(|b| FluentTokens.format_rgba(b.thumb_disabled))),
	Signals.attr_s("sv-track", bar.map(|b| FluentTokens.format_rgba(b.track))),
	Signals.attr_s("sv-arrow", bar.map(|b| FluentTokens.format_rgba(b.arrow))),
	Signals.attr_s("sv-arrow-hover", bar.map(|b| FluentTokens.format_rgba(b.arrow_hover))),
	Signals.attr_s("sv-arrow-pressed", bar.map(|b| FluentTokens.format_rgba(b.arrow_pressed))),
	Signals.attr_s("sv-arrow-disabled", bar.map(|b| FluentTokens.format_rgba(b.arrow_disabled))),
	Signals.attr_s("sv-hc", bar.map(|b| bool_word(b.high_contrast))),
	Signals.attr_s("sv-reduced-motion", bar.map(|b| bool_word(b.reduced_motion))),
]

split_container_layout : FluentLayout.SplitOrientation, FluentLayout.SizeSpec -> Primitive.Layout
split_container_layout = |orientation, height| {
	base = Primitive.Layout.{
		dir: if (orientation == Horizontal) Row else Column,
		align: Stretch,
		fill_w: Bool.True,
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
empty_slot = |{}| Primitive.static_box({ layout: Primitive.Layout.{ w: Px(0.0), h: Px(0.0) } }, [])

split_pane_view : FluentLayout.SplitPaneProps(ctx), Elem(ctx), Elem(ctx), Elem(ctx) -> Elem(ctx)
split_pane_view = |props, first, second, strip| {
	orientation = props.orientation
	layouts = { value: props.value, collapsed: props.collapsed }.Signals.Signal.map(
		|{ value, collapsed }| FluentLayout.split_pane_layouts(value, collapsed, orientation, props.min_first, props.min_second),
	)
	pane = |layout, content| Primitive.box(
		{
			layout,
			paint: Signals.const(Primitive.Paint.{ clip: Bool.True }),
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
			layout: Signals.const(split_container_layout(orientation, props.height)),
			paint: Signals.const(Primitive.Paint.{ clip: Bool.True }),
			extra_attrs: [
				Signals.attr("spec-kind", "split-pane"),
				Signals.attr("split-orientation", if (orientation == Horizontal) "horizontal" else "vertical"),
				Signals.on_size(on_size),
			],
		},
		[
			Signals.when(show_first, || pane(layouts.map(|l| l.first), first), || empty_slot({})),
			Signals.when(show_strip, || strip, || empty_slot({})),
			Signals.when(show_second, || pane(layouts.map(|l| l.second), second), || empty_slot({})),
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
}

HostedSplitterArgs(ctx) : {
	value : Signal(ctx, FluentLayout.SplitValue),
	on_change : HandlerOf(ctx, FluentLayout.SplitValue),
	orientation : FluentLayout.SplitOrientation,
	min_first : U32,
	min_second : U32,
	enabled : Signal(ctx, Bool),
	label : Signal(ctx, Str),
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
splitter_view = |args| Signals.state(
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
			{ value: value_l, enabled: enabled_l }.Signals.Signal,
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
						{ value: value_l, local: local.signal() }.Signals.Signal,
						|{ value: current, local: s }, ev| match (drag_start(s.drag), ev) {
							(Active(start), Ok(ptr)) => FluentLayout.split_drag_value(start.start, start.origin, pointer_axis(orientation, ptr), min_first, min_second)
							_ => current
						},
					),
				)
		on_up = local.set_value(|s, _| { ..s, drag: Idle })
		on_key =
			on_change_l.from_payload_by(
				{ value: value_l, local: local.signal(), enabled: enabled_l }.Signals.Signal,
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
			{ value: value_l, enabled: enabled_l }.Signals.Signal,
			|{ value: current, enabled }, ev| match ev {
				Ok(action) if enabled => FluentLayout.apply_split_a11y_action(current, action, min_first, min_second) ?? current
				_ => current
			},
		)

		visual = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Signals.Signal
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
		a11y = { value: value_l, label: label_l, enabled: enabled_l }.Signals.Signal.map(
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
				layout: Signals.const(strip_layout),
				paint: strip_paint,
				extra_attrs: [Signals.attr("spec-kind", "splitter")],
			},
			[
				Primitive.box(
					{
						layout: Signals.const(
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
					[Primitive.box({ layout: Signals.const(grip_layout), paint: grip_paint }, [])],
				),
				Primitive.box(
					{
						layout: Signals.const(FluentLayout.fill_layer_layout),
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

hosted_splitter_view : HostedSplitterArgs(ctx) -> Elem(ctx)
hosted_splitter_view = |args| Signals.state(
	{ hovered: Bool.False, focused: Bool.False, drag: Idle },
	|local| {
		value_l = args.value.lift()
		on_change_l = args.on_change.lift()
		enabled_l = args.enabled.lift()
		label_l = args.label.lift()
		orientation = args.orientation
		min_first = args.min_first
		min_second = args.min_second

		on_hover = local.set_value(|s, hovered| { ..s, hovered })
		on_focus = local.set_value(|s, focused| { ..s, focused })
		on_down = local.set_value_by(
			{ value: value_l, enabled: enabled_l }.Signals.Signal,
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
						{ value: value_l, local: local.signal() }.Signals.Signal,
						|{ value: current, local: s }, ev| match (drag_start(s.drag), ev) {
							(Active(start), Ok(ptr)) => FluentLayout.split_drag_value(start.start, start.origin, pointer_axis(orientation, ptr), min_first, min_second)
							_ => current
						},
					),
				)
		on_up = local.set_value(|s, _| { ..s, drag: Idle })
		on_key =
			on_change_l.from_payload_by(
				{ value: value_l, local: local.signal(), enabled: enabled_l }.Signals.Signal,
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
			{ value: value_l, enabled: enabled_l }.Signals.Signal,
			|{ value: current, enabled }, ev| match ev {
				Ok(action) if enabled => FluentLayout.apply_split_a11y_action(current, action, min_first, min_second) ?? current
				_ => current
			},
		)

		strip = FluentLayout.splitter_strip_dip.to_f32_wrap()
		strip_layout = match orientation {
			Horizontal => Primitive.Layout.{ dir: Column, align: Stretch, w: Px(strip), min_w: Px(strip), shrink: 0.0 }
			Vertical => Primitive.Layout.{ dir: Column, align: Stretch, h: Px(strip), min_h: Px(strip), shrink: 0.0 }
		}
		strip_fill = { local: local.signal(), enabled: enabled_l }.Signals.Signal.map(
			|{ local: s, enabled }| match FluentLayout.splitter_visual_state(enabled, s.hovered, drag_phase(s.drag)) {
				Rest | Disabled => Absent
				Hover | Pressed => Present("@control.alt.tertiary")
				Dragging => Present("@control.alt.quaternary")
			},
		)
		grip_layout = match orientation {
			Horizontal => Primitive.Layout.{ w: Px(4.0), h: Px(24.0) }
			Vertical => Primitive.Layout.{ w: Px(24.0), h: Px(4.0) }
		}
		focused = local.signal().map(|s| s.focused)
		resize_cursor = match orientation {
			Horizontal => "ew-resize"
			Vertical => "ns-resize"
		}
		a11y_value_now = value_l.map(
			|value| match FluentLayout.split_first_length(value) {
				Length(length) => Present(length.to_str())
				Unknown => Absent
			},
		)
		a11y_value_max = value_l.map(
			|value| match FluentLayout.split_max_length(value, min_first, min_second) {
				Bounded(max) => Present(max.to_str())
				Unbounded => Absent
			},
		)
		Primitive.static_box(
			{
				layout: strip_layout,
				paint: Primitive.Paint.{
					transitions: [{ prop: "fill", duration_ms: FluentTokens.brush_transition_ms, ease: EaseOut }],
				},
				extra_attrs: [
					Signals.attr("spec-kind", "splitter"),
					Signals.attr_presence("fill", strip_fill),
				],
			},
			[
				Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Column,
							align: Center,
							justify: Center,
							grow: 1.0,
							layout_margin: Primitive.edges_all(2.0),
						},
						extra_attrs: [
							Signals.attr_presence("border-color", focused.map(|f| if (f) Present("@stroke.focus.inner") else Absent)),
							Signals.attr_presence("border-width", focused.map(|f| if (f) Present("1") else Absent)),
						],
					},
					[
						Primitive.static_box(
							{
								layout: grip_layout,
								paint: Primitive.Paint.{ fill_token: "@stroke.control.strong", radius: 2.0 },
								extra_attrs: [
									Signals.attr_presence(
										"opacity",
										enabled_l.map(|en| if (en) Absent else Present(FluentLayout.splitter_disabled_grip_opacity.to_str())),
									),
								],
							},
							[],
						),
					],
				),
				Primitive.static_box(
					{
						layout: FluentLayout.fill_layer_layout,
						a11y: Primitive.A11y.{
							role: Role(Splitter),
							value_min: Val(min_first.to_f64()),
							value_step: Val(FluentLayout.splitter_step_dip),
						},
						input: {
							focusable: FocusableS(enabled_l),
							capture_pointer: CaptureOnPress,
							on_pointer_down: Handle(on_down),
							on_pointer_move: Handle(on_move),
							on_pointer_up: Handle(on_up),
							on_hover_change: Handle(on_hover),
							on_focus_change: Handle(on_focus),
							on_key_down: Handle(on_key),
							on_a11y_action: Handle(on_a11y),
						},
						extra_attrs: [
							Signals.attr_presence("border-color", focused.map(|f| if (f) Present("@stroke.focus.outer") else Absent)),
							Signals.attr_presence("border-width", focused.map(|f| if (f) Present("2") else Absent)),
							Signals.attr_presence("cursor", enabled_l.map(|en| if (en) Present(resize_cursor) else Absent)),
							Signals.attr_s("a11y-name", label_l),
							Signals.attr_presence("a11y-disabled", enabled_l.map(|en| if (en) Absent else Present("true"))),
							Signals.attr_presence("a11y-value-now", a11y_value_now),
							Signals.attr_presence("a11y-value-max", a11y_value_max),
							Signals.attr_presence("a11y-actions", enabled_l.map(|en| if (en) Present("focus,set-value,increment,decrement") else Absent)),
						],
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

## The type ramp matches Fluent 2 sizes, weights, line heights, and optical families.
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

## Text tones resolve to exact Light, Dark, and High Contrast Fluent 2 colors.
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
		and (packaged.font_family, packaged.font_size, packaged.font_weight, packaged.line_height, packaged.slant) == ("Inter", 28.0, 700, 36.0, Normal)
		and (regular.font_family, regular.font_weight, regular.line_height, regular.slant) == ("Inter", 600, 28.0, Normal)
		and (italic.font_family, italic.font_weight, italic.line_height, italic.slant) == ("Inter", 400, 20.0, Italic)
		and (bold_italic.font_family, bold_italic.font_weight, bold_italic.line_height, bold_italic.slant) == ("Inter", 700, 36.0, Italic)
		and polite.role == Role(Status)
		and polite.live == Polite
		and quiet.role == Role(Status)
		and quiet.live == Off
}

## Panel surfaces and borders resolve to Fluent 2 fills and strokes in Light, Dark, and Aquatic contrast.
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

## Splitter and scroll bar colors resolve to Fluent 2 tokens in Light, Dark, and Aquatic contrast.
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
		and stack == Primitive.Layout.{ dir: Row, gap: 4.0, pad: Primitive.edges_xy(8.0, 2.0), align: Center, fill_w: Bool.True, justify: Between }
		and (panel.w, panel.h, panel.min_w, panel.max_w, panel.pad) == (Pct(100.0), Px(120.0), Px(200.0), Auto, Primitive.edges_all(16.0))
		and (natural.w, natural.h, natural.grow, natural.pad) == (Auto, Auto, 0.0, Primitive.edges_all(12.0))
		and (scroll.grow, scroll.w, scroll.min_h, scroll.max_h) == (1.0, Pct(100.0), Px(0.0), Auto)
		and (bounded.grow, bounded.w, bounded.max_h) == (0.0, Px(320.0), Px(400.0))
		and [Vertical, Horizontal, Both].map(FluentLayout.scroll_axis) == [Y, X, Both]
}

## A full window composed from panel, stacks, wrap, split pane, scroll view and labels mounts as one `prim-box` scene, as do the hosted variants.
expect {
	bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				FluentLayout.split_value(Ratio(0.3)),
				|local| {
					tokens = Signals.const(FluentTokens.default_light)
					on_change = local.set_value(|_, value| value)
					sidebar = FluentLayout.scroll_view(
						{ padding: 8 },
						FluentLayout.vstack(
							{ spacing: 4, align: Stretch },
							[
								FluentLayout.text_with(Signals.const("Folders"), { style: Caption, tone: SecondaryText }, tokens),
								FluentLayout.text_with(Signals.const("Inbox"), { overflow: EllipsizeEnd, width: Fill }, tokens),
							],
						),
						tokens,
					)
					detail = FluentLayout.panel(
						{ surface: Inset, border: Subtle, width: Fill, height: Fill, radius: 4 },
						FluentLayout.wrap(
							{ spacing_x: 8, spacing_y: 4 },
							[
								FluentLayout.text(Signals.const("Alpha"), tokens),
								FluentLayout.flex(2, FluentLayout.text_with(Signals.const("42"), { style: Monospace, tone: AccentText }, tokens)),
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
										FluentLayout.text_with(Signals.const("Mail"), { style: Title }, tokens),
										FluentLayout.spacer(),
										FluentLayout.text_with(Signals.const("3 unread"), { tone: PositiveText }, tokens),
									],
								),
								FluentLayout.split_pane(
									{ value: local.signal(), on_change, min_first: 160, label: Signals.const("Resize folders") },
									sidebar,
									detail,
									tokens,
								),
								FluentLayout.split_pane(
									{ value: local.signal(), on_change, orientation: Vertical, collapsed: Signals.const(SecondCollapsed) },
									FluentLayout.text(Signals.const("Top"), tokens),
									FluentLayout.text(Signals.const("Bottom"), tokens),
									tokens,
								),
								FluentLayout.status_text(Signals.const("Synced"), { text: { tone: SecondaryText } }, tokens),
								FluentLayout.status_text(Signals.const("Idle"), { announcement: Quiet }, tokens),
							],
						),
						tokens,
					)
				},
			),
		),
	)
	hosted_bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				FluentLayout.split_value(Primary(240)),
				|local| {
					on_change = local.set_value(|_, value| value)
					FluentLayout.hosted_panel(
						{ surface: AccentTint, border: Subtle, width: Fill },
						FluentLayout.hosted_split_pane(
							{ value: local.signal(), on_change },
							FluentLayout.hosted_scroll_view({ axis: Both }, FluentLayout.hosted_text(Signals.const("Left"))),
							FluentLayout.vstack(
								{},
								[
									FluentLayout.hosted_text_with(Signals.const("Right"), { style: Heading }),
									FluentLayout.hosted_status_text(Signals.const("Saved"), {}),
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
	bytes = Program.mounts(
		Signals.program(
			|| FluentLayout.hosted_uncontrolled_split_pane(
				{ orientation: Horizontal, initial_primary: 240, min_primary: 120, min_secondary: 160, height: Fixed(400) },
				FluentLayout.grid(
					{ columns: FixedColumns(2), column_gap: 8, row_gap: 12, padding: 8 },
					[
						FluentLayout.hosted_text_with(Signals.const("123.45"), { numerals: Tabular }),
						FluentLayout.hosted_text(Signals.const("Cell 2")),
					],
				),
				FluentLayout.hosted_uncontrolled_split_pane(
					{ orientation: Vertical, height: Natural },
					FluentLayout.wrap(
						{ spacing_x: 12, spacing_y: 4 },
						[FluentLayout.hosted_text(Signals.const("A")), FluentLayout.hosted_text(Signals.const("B"))],
					),
					FluentLayout.grid(
						{ columns: AutoFill({ min_width: 120 }) },
						[FluentLayout.hosted_text(Signals.const("Card"))],
					),
				),
			),
		),
	)
	grid_fixed == Primitive.Layout.{ grid_tracks: [RepeatFixed(3, SimpleMinMax(MinPx(0.0), MaxFr(1.0)))], col_gap: 16.0, row_gap: 8.0, pad: Primitive.edges_xy(12.0, 6.0), align: Stretch, fill_w: Bool.True }
		and grid_clamped.grid_tracks == [RepeatFixed(1, SimpleMinMax(MinPx(0.0), MaxFr(1.0)))]
		and grid_auto == Primitive.Layout.{ grid_tracks: [RepeatAutoFill(SimpleMinMax(MinPx(140.0), MaxFr(1.0)))], col_gap: 10.0, row_gap: 14.0, align: Stretch, fill_w: Bool.True }
		and grid_auto_clamped.grid_tracks == [RepeatAutoFill(SimpleMinMax(MinPx(1.0), MaxFr(1.0)))]
		and wrap == Primitive.Layout.{ dir: Row, col_gap: 14.0, row_gap: 6.0, pad: Primitive.edges_all(4.0), align: Start, fill_w: Bool.True, wrap: Bool.True }
		and wrap.gap == 0.0
		and proportional.numerals == Proportional
		and tabular.numerals == Tabular
		and bytes > 0
}

## Hosted labels emit a single flat `prim-text` element with host-resolved `text-style`
## and `text-tone`, zero wrapper boxes, zero `Signals.state`, and zero attr signal holes.
expect {
	mount_bytes = |build| Program.mounts(Signals.program(build))
	actual_body = mount_bytes(|| FluentLayout.hosted_text(Signals.const("Hello")))
	expected_body = mount_bytes(
		|| Signals.element(
			"prim-text",
			[
				Signals.attr("text-style", "body"),
				Signals.attr("text-tone", "primary"),
				Signals.attr("spec-kind", "text"),
			],
			[Signals.text_s(Signals.const("Hello"))],
		),
	)
	actual_styled = mount_bytes(
		|| FluentLayout.hosted_text_with(
			Signals.const("Total"),
			{ style: Heading, tone: AccentText, overflow: EllipsizeEnd, align: End, numerals: Tabular, width: Fill },
		),
	)
	expected_styled = mount_bytes(
		|| Signals.element(
			"prim-text",
			[
				Signals.attr("layout-w", "100%"),
				Signals.attr("text-style", "heading"),
				Signals.attr("text-tone", "accent"),
				Signals.attr("text-align", "end"),
				Signals.attr("text-wrap", "ellipsis"),
				Signals.attr("text-tabular", "true"),
				Signals.attr("spec-kind", "text"),
				Signals.attr("fill", "true"),
			],
			[Signals.text_s(Signals.const("Total"))],
		),
	)
	actual_status = mount_bytes(
		|| FluentLayout.hosted_status_text(Signals.const("Saved"), { announcement: Polite, text: { style: Caption, tone: PositiveText } }),
	)
	expected_status = mount_bytes(
		|| Signals.element(
			"prim-text",
			[
				Signals.attr("text-style", "caption"),
				Signals.attr("text-tone", "success"),
				Signals.attr("a11y-role", "status"),
				Signals.attr("a11y-live", "polite"),
				Signals.attr("spec-kind", "status-text"),
				Signals.attr("announcement", "polite"),
			],
			[Signals.text_s(Signals.const("Saved"))],
		),
	)
	packaged = FluentLayout.static_text_paint({ style: Title, font: PackagedFont({ asset: "fonts/Inter-Bold.ttf", family: "Inter", face: BoldItalic }) })
	styles = [Body, BodyStrong, Caption, Heading, Subtitle, Title, Display, Monospace].map(FluentLayout.text_style_word)
	tones = [PrimaryText, SecondaryText, AccentText, PositiveText, WarningText, CriticalText].map(FluentLayout.text_tone_word)
	actual_body == expected_body
		and actual_styled == expected_styled
		and actual_status == expected_status
		and styles == ["body", "body-strong", "caption", "heading", "subtitle", "title", "display", "monospace"]
		and tones == ["primary", "secondary", "accent", "success", "warning", "critical"]
		and (packaged.text_style, packaged.font_weight, packaged.slant) == ("title", 700, Italic)
}

## Hosted panel, scroll view, uncontrolled split pane, containers, media views, and
## file drop targets use `@token` static primitives with zero theme-carrier children.
expect {
	mount_bytes = |build| Program.mounts(Signals.program(build))
	inset_paint = FluentLayout.static_panel_paint(Inset, Subtle, 6)
	elevated_paint = FluentLayout.static_panel_paint(Elevated, Outline, 8)
	accent_paint = FluentLayout.static_panel_paint(AccentTint, NoBorder, 4)
	transparent_paint = FluentLayout.static_panel_paint(Transparent, NoBorder, 0)
	shader_backdrop = FluentLayout.encode_shader_backdrop({ shader: "hero.cso", parameters: [{ name: "hue", value: 0.5 }] })
	actual_panel = mount_bytes(
		|| FluentLayout.hosted_panel(
			{ surface: ShaderSurface({ shader: "hero.cso" }), border: Subtle, padding: 12, radius: 8 },
			FluentLayout.hosted_spacer(),
		),
	)
	expected_panel = mount_bytes(
		|| Signals.element(
			"prim-box",
			[
				Signals.attr("layout-pad", "12,12,12,12"),
				Signals.attr("fill", "@card.default"),
				Signals.attr("border-color", "@stroke.card.default"),
				Signals.attr("border-width", "1"),
				Signals.attr("radius", "8"),
				Signals.attr("spec-kind", "panel"),
				Signals.attr("backdrop", "shader\nhero.cso"),
			],
			[Signals.element("prim-box", [Signals.attr("layout-grow", "1")], [])],
		),
	)
	actual_spacer = mount_bytes(|| FluentLayout.hosted_spacer())
	expected_spacer = mount_bytes(|| Signals.element("prim-box", [Signals.attr("layout-grow", "1")], []))
	actual_flex = mount_bytes(|| FluentLayout.hosted_flex(3, FluentLayout.hosted_spacer()))
	expected_flex = mount_bytes(
		|| Signals.element(
			"prim-box",
			[
				Signals.attr("layout-fill-w", "true"),
				Signals.attr("layout-grow", "3"),
				Signals.attr("layout-min-w", "0"),
				Signals.attr("layout-min-h", "0"),
			],
			[Signals.element("prim-box", [Signals.attr("layout-grow", "1")], [])],
		),
	)
	single_surface_bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				0.U32,
				|local| {
					on_files = local.set_value(|n, _| n + 1)
					FluentLayout.hosted_vstack(
						{ spacing: 8, padding: 12, align: Stretch },
						[
							FluentLayout.hosted_hstack(
								{ spacing: 8, justify: SpaceBetween, align: Center, stack_below: 480 },
								[
									FluentLayout.hosted_asset_image(
										Signals.const("logo.png"),
										{ width: 64, height: 64, fit: Contain, description: Described({ label: Signals.const("Logo") }) },
									),
									FluentLayout.hosted_spacer(),
									FluentLayout.hosted_flex(
										2,
										FluentLayout.hosted_image({
											width: 120,
											height: 80,
											fit: Stretch,
											present: Signals.const(Bool.True),
											description: Decorative,
										}),
									),
								],
							),
							FluentLayout.hosted_shader_view({
								shader: "glow.cso",
								width: Fill,
								height: 160,
								parameters: Signals.const([{ name: "strength", value: 1.5 }]),
								sampling: Nearest,
								description: Described({ label: Signals.const("Shader preview"), details: Signals.const(Details("Live preview")) }),
							}),
							FluentLayout.hosted_file_drop_target(
								{ label: Signals.const("Drop files"), on_files, style: DropZone, label_visibility: Visible, radius: 8 },
								FluentLayout.hosted_text(Signals.const("Release here")),
							),
							FluentLayout.hosted_file_drop_target(
								{ label: Signals.const("Canvas drop"), on_files, style: Borderless, label_visibility: AccessibleOnly, radius: 0 },
								FluentLayout.hosted_wrap({ spacing_x: 4, spacing_y: 4 }, [FluentLayout.hosted_text(Signals.const("A"))]),
							),
							FluentLayout.hosted_grid({ columns: FixedColumns(2) }, [FluentLayout.hosted_scroll_view({}, FluentLayout.hosted_text(Signals.const("Scroll")))]),
						],
					)
				},
			),
		),
	)
	(inset_paint.fill_token, inset_paint.border_token) == ("@layer.default", "@stroke.card.default")
		and (elevated_paint.fill_token, elevated_paint.border_token) == ("@card.default", "@stroke.surface")
		and (accent_paint.fill_token, accent_paint.border_token) == ("@badge.accent.fill", "")
		and (transparent_paint.fill_token, transparent_paint.border_token) == ("", "")
		and shader_backdrop == "shader\nhero.cso\nhue=0.5"
		and actual_panel == expected_panel
		and actual_spacer == expected_spacer
		and actual_flex == expected_flex
		and single_surface_bytes > 0
}

## Status labels support `Assertive` live-region politeness (`a11y-live="assertive"` and
## `announcement="assertive"`) alongside `Polite` and `Quiet`.
expect {
	mount_bytes = |build| Program.mounts(Signals.program(build))
	assertive = FluentLayout.status_a11y(Assertive)
	actual_assertive = mount_bytes(
		|| FluentLayout.hosted_status_text(Signals.const("Connection lost"), { announcement: Assertive, text: { tone: CriticalText } }),
	)
	expected_assertive = mount_bytes(
		|| Signals.element(
			"prim-text",
			[
				Signals.attr("text-style", "body"),
				Signals.attr("text-tone", "critical"),
				Signals.attr("a11y-role", "status"),
				Signals.attr("a11y-live", "assertive"),
				Signals.attr("spec-kind", "status-text"),
				Signals.attr("announcement", "assertive"),
			],
			[Signals.text_s(Signals.const("Connection lost"))],
		),
	)
	assertive.role == Role(Status)
		and assertive.live == Assertive
		and [Quiet, Polite, Assertive].map(FluentLayout.announcement_word) == ["quiet", "polite", "assertive"]
		and actual_assertive == expected_assertive
}

## `encode_a11y_announce` formats the UIA `Notification` wire payload, sanitizes `|` and
## newlines in `activity`, returns empty string for blank text, and `step_announcement_tracker`
## advances `seq` monotonically across changes and clears.
expect {
	default_ev = FluentLayout.AnnouncementEvent.{ seq: 1, text: "Saved changes" }
	assertive_ev = FluentLayout.AnnouncementEvent.{
		seq: 7,
		text: "Invalid date\nTry again",
		politeness: Assertive,
		kind: ActionAborted,
		activity: "roc|validation|due-date",
	}
	completed_ev = FluentLayout.AnnouncementEvent.{
		seq: 2,
		text: "Reconciled 12 rows",
		politeness: Polite,
		kind: ActionCompleted,
		activity: "  ",
	}
	added_ev = FluentLayout.AnnouncementEvent.{ seq: 3, text: "Added", kind: ItemAdded, activity: "roc.list" }
	removed_ev = FluentLayout.AnnouncementEvent.{ seq: 4, text: "Removed", kind: ItemRemoved, activity: "roc.list" }
	blank_ev = FluentLayout.AnnouncementEvent.{ seq: 5, text: "   \n  " }

	t0 = FluentLayout.initial_announcement_tracker
	t1 = FluentLayout.step_announcement_tracker(t0, FluentLayout.AnnouncementInput.{ text: "First error", politeness: Assertive, kind: ActionAborted, activity: "roc.validation.name" })
	t1_same = FluentLayout.step_announcement_tracker(t1, FluentLayout.AnnouncementInput.{ text: "First error", politeness: Assertive, kind: ActionAborted, activity: "roc.validation.name" })
	t2 = FluentLayout.step_announcement_tracker(t1_same, FluentLayout.AnnouncementInput.{ text: "Second error", politeness: Assertive, kind: ActionAborted, activity: "roc.validation.name" })
	t_clear = FluentLayout.step_announcement_tracker(t2, FluentLayout.AnnouncementInput.{ text: "", politeness: Assertive, kind: ActionAborted, activity: "roc.validation.name" })
	t3 = FluentLayout.step_announcement_tracker(t_clear, FluentLayout.AnnouncementInput.{ text: "Second error", politeness: Assertive, kind: ActionAborted, activity: "roc.validation.name" })

	announce_bytes = Program.mounts(
		Signals.program(
			|| FluentLayout.hosted_vstack(
				{},
				[
					FluentLayout.hosted_announce(Signals.const(default_ev)),
					FluentLayout.hosted_announce(Signals.const(blank_ev)),
					FluentLayout.hosted_announce_tracked(Signals.const(FluentLayout.AnnouncementInput.{ text: "Loaded", kind: ActionCompleted, activity: "roc.worker" })),
				],
			),
		),
	)

	FluentLayout.encode_a11y_announce(default_ev) == "1|polite|other|app|Saved changes"
		and FluentLayout.encode_a11y_announce(assertive_ev) == "7|assertive|action-aborted|roc-validation-due-date|Invalid date Try again"
		and FluentLayout.encode_a11y_announce(completed_ev) == "2|polite|action-completed|app|Reconciled 12 rows"
		and FluentLayout.encode_a11y_announce(added_ev) == "3|polite|item-added|roc.list|Added"
		and FluentLayout.encode_a11y_announce(removed_ev) == "4|polite|item-removed|roc.list|Removed"
		and FluentLayout.encode_a11y_announce(blank_ev) == ""
		and t0.seq == 0
		and t1.seq == 1
		and FluentLayout.encode_a11y_announce(t1.current) == "1|assertive|action-aborted|roc.validation.name|First error"
		and t1_same == t1
		and t2.seq == 2
		and FluentLayout.encode_a11y_announce(t2.current) == "2|assertive|action-aborted|roc.validation.name|Second error"
		and t_clear.seq == 2
		and FluentLayout.encode_a11y_announce(t_clear.current) == ""
		and t3.seq == 3
		and FluentLayout.encode_a11y_announce(t3.current) == "3|assertive|action-aborted|roc.validation.name|Second error"
		and announce_bytes > 0
}

## Packaged fonts clamp optical size to 50–200 percent and keep hundredths.
expect [0, 50, 92, 100, 105, 250].map(FluentLayout.format_size_scale_pct) == ["0.50", "0.50", "0.92", "1.00", "1.05", "2.00"]
