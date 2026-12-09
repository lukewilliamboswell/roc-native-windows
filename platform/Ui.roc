import engine.EngineHost
import Engine exposing [Elem, Handler, HandlerOf, Signal]
import FileInternal
import Files
import FluentCollections
import FluentControls
import FluentDataGrid
import FluentLayout
import FluentOverlays
import FluentPickers
import FluentTokens
import Geometry
import IconInternal
import Layout
import Primitive
import ServiceWire
import SystemFacts

## Native Windows controls backed by the roc-signals engine.
Ui := [].{

	## A trailing native status pane with a width in device-independent pixels.
	StatusPart(ctx) := { text : Signal(ctx, Str), width : U32 ?? 128 }

	StatusBarProps(ctx) := {
		text : Signal(ctx, Str),
		trailing : List(StatusPart(ctx)) ?? [],
	}

	WindowProps(ctx) := {
		appearance : Signal(ctx, AppearanceProps) ?? Engine.const({}),
		status_bar : [NoStatusBar, StatusBar(StatusBarProps(ctx))] ?? NoStatusBar,
		taskbar_progress : Signal(ctx, Progress) ?? Engine.const(Idle),
		title : Signal(ctx, WindowTitle) ?? Engine.const(AppTitle),
		close : [UseDefaultClose, Handle(HandlerOf(ctx, {}))] ?? UseDefaultClose,
		startup : WindowStartup ?? {},
	}

	## Apply placement once when a top-level window opens. At uses virtual-screen pixels.
	## Size sets the client area in device-independent pixels, from 1 to 16384.
	WindowStartup := {
		position : [SystemPosition, Centered, At({ x : I32, y : I32 })] ?? SystemPosition,
		state : [Normal, Minimized, Maximized, Fullscreen] ?? Normal,
		size : [SystemSize, Size({ width : U32, height : U32 })] ?? SystemSize,
	}

	Rgb := { red : U8, green : U8, blue : U8 }

	## Window, Inset panel and text colors for one scheme. The host derives
	## tints, outlines and secondary text with readable contrast.
	Tokens := { window : Rgb, surface : Rgb, text : Rgb }

	## The scheme picks light or dark colors. The accent applies to panels
	## and text that opt into accent styling. The backdrop fills the window
	## behind its content. Contrast themes override all.
	AppearanceProps := {
		scheme : [FollowSystem, Light, Dark] ?? FollowSystem,
		accent : [SystemAccent, CustomAccent(Rgb)] ?? SystemAccent,
		palette : [SystemPalette, CustomPalette({ light : Tokens, dark : Tokens })] ?? SystemPalette,
		caption : [SystemCaption, AccentCaption, CustomCaption(Rgb)] ?? SystemCaption,
		font : TextFont ?? SystemFont,
		border : [SystemBorder, AccentBorder, CustomBorder(Rgb), NoBorder] ?? SystemBorder,
		corners : [SystemCorners, Rounded, SmallRounded, Square] ?? SystemCorners,
		backdrop : Backdrop ?? Solid,
	}

	## What shows behind a window's content: the palette's window color,
	## a Windows 11 system material, or a packaged pixel shader baked once
	## per size, scheme or parameter change. Text, transparent panels and
	## the window ground show it; cards, fields and controls stay opaque.
	## Windows 10, contrast themes and a missing Direct3D device fall back
	## to the solid window color.
	Backdrop : [Solid, Mica, MicaAlt, Acrylic, ShaderBackdrop(ShaderBackdropProps)]

	## A precompiled ps_5_0 shader (`Win.asset(...)`) and its `b0` scalars.
	## The host also fills `width`, `height`, `aspect`, `scale` and `dark`
	## when the shader declares them and the parameters leave them out.
	ShaderBackdropProps := { shader : Str, parameters : List(ShaderParameter) ?? [] }

	WindowTitle := [AppTitle, Title(Str)]

	## Configure the app's outermost window or declare a member of `Ui.windows`.
	window : WindowProps(ctx), Elem(ctx) -> Elem(ctx)
	window = |props, content| {
		root = Primitive.static_scroll(
			{
				axis: Y,
				layout: Primitive.Layout.{ dir: Column, align: Stretch, w: Pct(100.0), h: Pct(100.0) },
				extra_attrs: [Engine.attr("spec-kind", "window-scroll")],
			},
			[content],
		)
		body = Engine.element("ui-window-content", [], [root])
		chrome = match props.status_bar {
			NoStatusBar => []
			StatusBar(bar) => [
				Engine.element(
					"ui-status-bar",
					[Engine.attr_s("text", bar.text)],
					fresh_map(
						bar.trailing,
						|item| Engine.element(
							"ui-status-part",
							[Engine.attr_s("text", item.text), Engine.attr("width", item.width.to_str())],
							[],
						),
					),
				),
			]
		}
		attrs = [
			Engine.attr_s("appearance", props.appearance.map(appearance_word)),
			Engine.attr_s("backdrop", props.appearance.map(|appearance| backdrop_word(appearance.backdrop))),
			Engine.attr_s("taskbar-progress", props.taskbar_progress.map(progress_word)),
			Engine.attr_s("window-title", props.title.map(window_title)),
			Engine.attr(
				"startup-position",
				match props.startup.position {
					SystemPosition => "system"
					Centered => "centered"
					At({ x, y }) => "${x.to_str()},${y.to_str()}"
				},
			),
			Engine.attr(
				"startup-state",
				match props.startup.state {
					Normal => "normal"
					Minimized => "minimized"
					Maximized => "maximized"
					Fullscreen => "fullscreen"
				},
			),
			Engine.attr(
				"startup-size",
				match props.startup.size {
					SystemSize => "system"
					Size({ width, height }) => "${width.to_str()},${height.to_str()}"
				},
			),
		]
		listeners = match props.close {
			UseDefaultClose => attrs
			Handle(handler) => attrs.append(close_listener(handler))
		}
		Engine.element("ui-window", listeners, [body].concat(chrome))
	}

	## Mount a keyed collection of independent Windows windows.
	windows : Elem(ctx) -> Elem(ctx)
	windows = |declarations| Engine.element("ui-windows", [], [declarations])

	DialogProps(ctx) := {
		title : Signal(ctx, Str),
		open : Signal(ctx, Bool),
		on_close_request : HandlerOf(ctx, {}),
		subtitle : Signal(ctx, Str) ?? Engine.const(""),
		footer : [NoFooter, Footer(Elem(ctx))] ?? NoFooter,
	}

	## Present an owned modal dialog while `open` is true. Supplying `subtitle`
	## or `footer` frames the dialog in Fluent ContentDialog structure.
	dialog : DialogProps(ctx), Elem(ctx) -> Elem(ctx)
	dialog = |props, content| Engine.when(
		props.open,
		|| {
			has_subtitle = props.subtitle.map(|value| !value.is_empty())
			header = Engine.when(
				has_subtitle,
				|| Ui.vstack(
					{ spacing: 4, padding: 0, align: Stretch },
					[
						Ui.text_with(props.title, { style: Subtitle }),
						Ui.text_with(props.subtitle, { tone: SecondaryText }),
					],
				),
				|| Ui.empty(),
			)
			dialog_content = match props.footer {
				NoFooter => Engine.element(
					"ui-dialog-content",
					[],
					[
						Primitive.static_box(
							{
								layout: Primitive.Layout.{ dir: Column, w: Pct(100.0) },
								paint: Primitive.Paint.{ fill_token: "@dialog.fill" },
								extra_attrs: [
									Engine.attr_s("layout-pad", has_subtitle.map(|show| if (show) "20,20,20,20" else "0,0,0,0")),
									Engine.attr_s("layout-gap", has_subtitle.map(|show| if (show) "12" else "8")),
									Engine.attr_s("layout-align", has_subtitle.map(|show| if (show) "stretch" else "start")),
								],
							},
							[header, content],
						),
					],
				)
				Footer(footer_content) => Engine.element(
					"ui-dialog-content",
					[],
					[
						Primitive.static_box(
							{
								layout: Primitive.Layout.{ dir: Column, align: Stretch, w: Pct(100.0) },
								paint: Primitive.Paint.{ fill_token: "@dialog.fill" },
							},
							[
								FluentLayout.hosted_vstack(
									{ padding: 20, spacing: 12, align: Stretch },
									[header, content],
								),
								Primitive.static_box(
									{
										layout: Primitive.Layout.{
											dir: Column,
											align: Stretch,
											w: Pct(100.0),
											pad: Primitive.edges_all(16.0),
										},
										paint: Primitive.Paint.{
											fill_token: "@dialog.footer",
											border_token: "@stroke.divider",
											border_width: PerEdge(Primitive.Edges.{ top: 1.0, right: 0.0, bottom: 0.0, left: 0.0 }),
										},
										extra_attrs: [Engine.attr("spec-kind", "panel")],
									},
									[footer_content],
								),
							],
						),
					],
				)
			}
			Engine.element(
				"ui-dialog",
				[
					Engine.attr_s("dialog-title", props.title),
					Engine.attr_s("dialog-subtitle", props.subtitle),
					close_listener(props.on_close_request),
				],
				[dialog_content],
			)
		},
		|| Ui.empty(),
	)

	## Uniform, axis-paired or per-edge padding in device-independent pixels.
	Padding := [Uniform(U32), Axes({ x : U32, y : U32 }), Edges({ top : U32, right : U32, bottom : U32, left : U32 })].{
		from_numeral : Numeral -> Try(Padding, [InvalidNumeral(Str)])
		from_numeral = |numeral| {
			dip = U32.from_numeral(numeral)?
			Ok(Padding.Uniform(dip))
		}

		is_eq : Padding, Padding -> Bool
		is_eq = |left, right| padding_edges(left) == padding_edges(right)
	}

	## Natural, fixed-DIP, or available-space-filling sizing for containers.
	SizeSpec : [Natural, Fixed(U32), Fill]

	## Row-counted, fixed-DIP, or available-height-filling sizing for scrollable controls.
	ControlHeight : [AutoRows, Fixed(U32), Fill]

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

	## Lay out children vertically.
	vstack : StackProps, List(Elem(ctx)) -> Elem(ctx)
	vstack = |props, children| FluentLayout.hosted_vstack(fluent_stack_props(props), children)

	## Lay out children horizontally, or vertically below a configured width in DIP.
	hstack : StackProps, List(Elem(ctx)) -> Elem(ctx)
	hstack = |props, children| FluentLayout.hosted_hstack(fluent_stack_props(props), children)

	## A transparent flexible spacer that absorbs leftover space along a stack's main axis.
	spacer : () -> Elem(ctx)
	spacer = || FluentLayout.hosted_spacer()

	## An empty zero-hole placeholder element with no layout footprint, suited to
	## the false branch of `Engine.when`.
	empty : () -> Elem(ctx)
	empty = || FluentLayout.hosted_empty()

	## Give a child a weighted share of leftover space along its parent stack's main axis.
	flex : U32, Elem(ctx) -> Elem(ctx)
	flex = |weight, child| FluentLayout.hosted_flex(weight, child)

	## Orientation of a hairline divider.
	DividerOrientation : [Horizontal, Vertical]

	## Hairline divider properties.
	DividerProps := {
		orientation : DividerOrientation ?? Horizontal,
	}

	## A subtle 1px hairline separator drawn in the resolved palette divider color.
	divider : DividerProps -> Elem(ctx)
	divider = |props| FluentControls.hosted_divider({ orientation: props.orientation })

	## Scrollable axis or axes of a `Ui.scroll_view`.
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

	## Mount content inside an independently scrollable viewport container.
	scroll_view : ScrollViewProps, Elem(ctx) -> Elem(ctx)
	scroll_view = |props, content| FluentLayout.hosted_scroll_view(
		{
			axis: props.axis,
			height: props.height,
			width: props.width,
			padding: fluent_padding(props.padding),
			min_height: props.min_height,
			max_height: props.max_height,
		},
		content,
	)

	## Flow-wrapping layout properties in device-independent pixels.
	WrapProps := {
		spacing_x : U32 ?? 8,
		spacing_y : U32 ?? 8,
		padding : Padding ?? 0,
	}

	## Lay out children left-to-right, wrapping onto the next line when a child exceeds the available width.
	wrap : WrapProps, List(Elem(ctx)) -> Elem(ctx)
	wrap = |props, children| FluentLayout.hosted_wrap(
		{
			spacing_x: props.spacing_x,
			spacing_y: props.spacing_y,
			padding: fluent_padding(props.padding),
		},
		children,
	)

	## Column track specification for a responsive grid container.
	GridColumns : [FixedColumns(U32), AutoFill({ min_width : U32 })]

	## Responsive grid layout properties in device-independent pixels.
	GridProps := {
		columns : GridColumns ?? FixedColumns(2),
		column_gap : U32 ?? 12,
		row_gap : U32 ?? 12,
		padding : Padding ?? 0,
	}

	## Lay out children in equal-width column tracks with equalized row heights.
	grid : GridProps, List(Elem(ctx)) -> Elem(ctx)
	grid = |props, children| FluentLayout.hosted_grid(
		{
			columns: props.columns,
			column_gap: props.column_gap,
			row_gap: props.row_gap,
			padding: fluent_padding(props.padding),
		},
		children,
	)

	## Split direction of a resizable two-pane container.
	SplitOrientation : [Horizontal, Vertical]

	## Resizable two-pane split container properties in device-independent pixels.
	SplitPaneProps := {
		orientation : SplitOrientation ?? Horizontal,
		initial_primary : U32 ?? 260,
		min_primary : U32 ?? 140,
		min_secondary : U32 ?? 180,
		height : SizeSpec ?? Fill,
	}

	## Mount two resizable panes separated by an interactive splitter bar.
	split_pane : SplitPaneProps, Elem(ctx), Elem(ctx) -> Elem(ctx)
	split_pane = |props, primary, secondary| FluentLayout.hosted_uncontrolled_split_pane(
		{
			orientation: props.orientation,
			initial_primary: props.initial_primary,
			min_primary: props.min_primary,
			min_secondary: props.min_secondary,
			height: props.height,
		},
		primary,
		secondary,
	)

	## The split container's main-axis length in DIPs, once the host reports it.
	SplitExtent : FluentLayout.SplitExtent

	## Controlled split position for `Ui.controlled_split_pane`. Build an initial
	## value with `Ui.split_value(Ratio(0.3))` or `Ui.split_value(Primary(260))`.
	SplitValue : FluentLayout.SplitValue

	## Initial split position: a proportion (`0..=1`) or a fixed primary pane size in DIPs.
	SplitInitial : FluentLayout.SplitInitial

	## Which pane, if any, is collapsed in a `Ui.controlled_split_pane`.
	SplitCollapse : FluentLayout.SplitCollapse

	## Build an initial controlled split position. Ratios are clamped to `0..=1`.
	split_value : SplitInitial -> SplitValue
	split_value = FluentLayout.split_value

	## Controlled, collapsible two-pane split container properties.
	ControlledSplitPaneProps(ctx) := {
		value : Signal(ctx, SplitValue),
		on_change : HandlerOf(ctx, SplitValue),
		orientation : SplitOrientation ?? Horizontal,
		min_primary : U32 ?? 140,
		min_secondary : U32 ?? 180,
		collapsed : Signal(ctx, SplitCollapse) ?? Engine.const(Expanded),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		label : Signal(ctx, Str) ?? Engine.const("Splitter"),
		height : SizeSpec ?? Fill,
	}

	## Mount two resizable panes whose position (`SplitValue`) and collapse state
	## (`Expanded`, `FirstCollapsed`, `SecondCollapsed`) are controlled by app signals.
	controlled_split_pane : ControlledSplitPaneProps(ctx), Elem(ctx), Elem(ctx) -> Elem(ctx)
	controlled_split_pane = |props, primary, secondary| FluentLayout.hosted_split_pane(
		{
			value: props.value,
			on_change: props.on_change,
			orientation: props.orientation,
			min_first: props.min_primary,
			min_second: props.min_secondary,
			collapsed: props.collapsed,
			enabled: props.enabled,
			label: props.label,
			height: props.height,
		},
		primary,
		secondary,
	)

	## Surface fill of a panel: inset layer, elevated card, accent tint,
	## parent ground, or an elevated card that shows its own packaged shader
	## (a hero card), baked once per card size, scheme or parameter change.
	PanelSurface : [Inset, Elevated, AccentTint, Transparent, ShaderSurface(ShaderBackdropProps)]

	## Border style of a panel: none, a decorative hairline or a high-contrast outline.
	PanelBorder : [NoBorder, Subtle, Outline]

	## A padded surface for grouping related content.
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

	panel : PanelProps, Elem(ctx) -> Elem(ctx)
	panel = |props, content| FluentLayout.hosted_panel(
		{
			surface: fluent_panel_surface(props.surface),
			border: props.border,
			padding: fluent_padding(props.padding),
			width: props.width,
			min_width: props.min_width,
			max_width: props.max_width,
			height: props.height,
			min_height: props.min_height,
			radius: props.radius,
		},
		content,
	)

	## A label whose text follows a signal.
	text : Signal(ctx, Str) -> Elem(ctx)
	text = |value| Ui.text_with(value, {})

	## A static TrueType (.ttf) or OpenType CFF (.otf) face in the app's assets directory.
	PackagedFontProps := {
		asset : Str,
		family : Str,
		face : [Regular, Bold, Italic, BoldItalic] ?? Regular,
	}

	## Typography for a label. The role supplies size and the Windows fallback.
	TextFont := [SystemFont, PackagedFont(PackagedFontProps)]

	## Wrapped text or a single line with an ellipsis when it does not fit.
	TextProps := {
		overflow : [Wrap, EllipsizeEnd] ?? Wrap,
		style : [Body, BodyStrong, Caption, Heading, Subtitle, Title, Display, Monospace] ?? Body,
		tone : [PrimaryText, SecondaryText, AccentText, PositiveText, WarningText, CriticalText] ?? PrimaryText,
		align : [Start, Center, End] ?? Start,
		numerals : [Proportional, Tabular] ?? Proportional,
		font : TextFont ?? SystemFont,
		width : [Natural, Fill] ?? Natural,
	}

	## The full caption remains available when the display truncates it.
	text_with : Signal(ctx, Str), TextProps -> Elem(ctx)
	text_with = |value, props| FluentLayout.hosted_text_with(value, fluent_text_props(props))

	## Live-region politeness for persistent status text: `Quiet`, `Polite`, or `Assertive`.
	Announcement : FluentLayout.Announcement

	StatusTextProps := { announcement : Announcement ?? Polite, text : TextProps ?? {} }

	## Persistent feedback that can announce a changed message without moving focus.
	status_text : Signal(ctx, Str), StatusTextProps -> Elem(ctx)
	status_text = |message, props| FluentLayout.hosted_status_text(
		message,
		{ announcement: props.announcement, text: fluent_text_props(props.text) },
	)

	## Interruption priority of an imperative accessibility announcement (`Polite` or `Assertive`).
	AnnouncementPoliteness : FluentLayout.AnnouncementPoliteness

	## Semantic category of an imperative accessibility announcement (`ActionCompleted`,
	## `ActionAborted`, `ItemAdded`, `ItemRemoved`, or `Other`).
	AnnouncementKind : FluentLayout.AnnouncementKind

	## One imperative screen-reader announcement (`UiaRaiseNotificationEvent`).
	## Increment `seq` whenever a new announcement should fire, even if `text`
	## repeats an earlier message; empty `text` suppresses emission.
	AnnouncementEvent : FluentLayout.AnnouncementEvent

	## Format an [AnnouncementEvent] into the `a11y-announce` wire payload, or `""` when empty.
	encode_a11y_announce : AnnouncementEvent -> Str
	encode_a11y_announce = FluentLayout.encode_a11y_announce

	## Attach an imperative `a11y-announce` attribute to a primitive element.
	announce_attr : Signal(ctx, AnnouncementEvent) -> Engine.Attr(ctx)
	announce_attr = FluentLayout.announce_attr

	## Invisible zero-footprint announcement anchor for imperative notifications
	## such as async worker completions and transient toasts.
	announce : Signal(ctx, AnnouncementEvent) -> Elem(ctx)
	announce = FluentLayout.hosted_announce

	## A Windows 11 Segoe Fluent Icons glyph (with automatic Segoe MDL2 Assets
	## fallback on Windows 10), or an explicit Unicode codepoint.
	Glyph : IconInternal.Glyph

	## An optional ICO asset or Segoe Fluent vector glyph beside a command's text.
	CommandIcon : IconInternal.CommandIcon

	## Visual emphasis for push buttons.
	ButtonEmphasis : IconInternal.ButtonEmphasis

	## Properties for a standalone vector icon rendered with Segoe Fluent Icons.
	IconProps(ctx) := {
		glyph : Signal(ctx, Glyph),
		size : U32 ?? 16,
		tone : Signal(ctx, SemanticTone) ?? Engine.const(Primary),
		description : GraphicDescription(ctx) ?? Decorative,
	}

	## Render a crisp vector glyph tinted with the palette's semantic tone.
	icon : IconProps(ctx) -> Elem(ctx)
	icon = |props| FluentControls.hosted_icon({
		glyph: props.glyph,
		size: props.size,
		tone: props.tone,
		description: match props.description {
			Decorative => Decorative
			Described(desc) => Described({
				label: desc.label,
				details: desc.details.map(
					|d| match d {
						NoDetails => ""
						Details(detail_text) => detail_text
					},
				),
			})
		},
	})

	## A button's action and enabled state.
	ButtonProps(ctx) := {
		on_press : HandlerOf(ctx, Engine.Click),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		enter_action : [Standard, WindowDefault] ?? Standard,
		icon : Signal(ctx, CommandIcon) ?? Engine.const(NoIcon),
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Engine.const(""),
	}

	## A push button. Accent emphasis fills it with the window accent as the
	## primary action; Subtle draws a quiet borderless action; contrast themes
	## draw it natively.
	button : Signal(ctx, Str), ButtonProps(ctx) -> Elem(ctx)
	button = |title, props| FluentControls.hosted_button(
		title,
		{
			on_press: props.on_press,
			enabled: props.enabled,
			enter_action: props.enter_action,
			icon: props.icon,
			emphasis: props.emphasis,
			tooltip: props.tooltip,
		},
	)

	CopyResult : [Copied, Unavailable, InvalidText, TooLarge]

	CopyButtonProps(ctx) := {
		text : Signal(ctx, Str),
		on_result : HandlerOf(ctx, CopyResult),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		icon : Signal(ctx, CommandIcon) ?? Engine.const(NoIcon),
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Engine.const(""),
	}

	## A native command that copies the currently committed plain text once.
	## The result reports busy, invalid text, or output over 64 KiB in UTF-16.
	copy_button : Signal(ctx, Str), CopyButtonProps(ctx) -> Elem(ctx)
	copy_button = |title, props| {
		on_result = props.on_result.from_payload_by(
			Engine.const({}),
			|_, report| match report {
				"copied" => Copied
				"invalid" => InvalidText
				"too-large" => TooLarge
				_ => Unavailable
			},
		)
		FluentControls.hosted_copy_button(
			title,
			{
				text: props.text,
				on_result,
				enabled: props.enabled,
				icon: props.icon,
				emphasis: props.emphasis,
				tooltip: props.tooltip,
			},
		)
	}

	## The accessible name of a toolbar.
	ToolbarProps(ctx) := { label : Signal(ctx, Str) }

	## A toolbar command's stable key, click handler and controlled availability.
	ToolbarButtonProps(ctx) := {
		key : Str,
		on_press : HandlerOf(ctx, Engine.Click),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		icon : Signal(ctx, CommandIcon) ?? Engine.const(NoIcon),
		tooltip : Signal(ctx, Str) ?? Engine.const(""),
	}

	ToolbarItem(ctx) := [ToolbarCommand(FluentControls.ToolbarButtonItem(ctx)), ToolbarSeparator]

	## A text-bearing command inside a toolbar.
	toolbar_button : Signal(ctx, Str), ToolbarButtonProps(ctx) -> ToolbarItem(ctx)
	toolbar_button = |title, props| ToolbarCommand({
		key: props.key,
		title,
		on_press: props.on_press,
		enabled: props.enabled,
		icon: props.icon,
		tooltip: props.tooltip,
	})

	## A divider between command groups.
	toolbar_separator : () -> ToolbarItem(ctx)
	toolbar_separator = || ToolbarSeparator

	## A Fluent 2 command toolbar.
	toolbar : ToolbarProps(ctx), List(ToolbarItem(ctx)) -> Elem(ctx)
	toolbar = |props, items| FluentControls.hosted_toolbar(
		{ label: props.label },
		fresh_map(
			items,
			|item| match item {
				ToolbarCommand(btn) => ToolbarCommand(btn)
				ToolbarSeparator => ToolbarSeparator
			},
		),
	)

	## A text field sends the current value after each edit.
	TextFieldProps(ctx) := {
		on_input : Handler(ctx),
		placeholder : Str ?? "",
		label : Signal(ctx, Str),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		read_only : Bool ?? Bool.False,
		input_mode : [PlainText, Password] ?? PlainText,
		feedback : Signal(ctx, Feedback) ?? Engine.const(Clear),
		tooltip : Signal(ctx, Str) ?? Engine.const(""),
		width : SizeSpec ?? Fill,
		reference : Str ?? "",
		on_blur : [Ignore, Handle(HandlerOf(ctx, {}))] ?? Ignore,
		on_focus : [Ignore, Handle(HandlerOf(ctx, {}))] ?? Ignore,
		on_focus_change : [Ignore, Handle(HandlerOf(ctx, Bool))] ?? Ignore,
		on_submit : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
	}

	## A single-line editable text field.
	text_field : Signal(ctx, Str), TextFieldProps(ctx) -> Elem(ctx)
	text_field = |value, props| FluentControls.hosted_text_field(
		value,
		{
			on_input: props.on_input,
			placeholder: props.placeholder,
			label: props.label,
			enabled: props.enabled,
			read_only: props.read_only,
			input_mode: props.input_mode,
			feedback: props.feedback.map(fluent_feedback),
			tooltip: props.tooltip,
			width: props.width,
			reference: props.reference,
			on_blur: props.on_blur,
			on_focus: props.on_focus,
			on_focus_change: props.on_focus_change,
			on_submit: props.on_submit,
		},
	)

	## A read-only preview or an editor that sends its entire LF-delimited draft.
	TextAreaProps(ctx) := {
		label : Signal(ctx, Str),
		rows : U32 ?? 5,
		height : ControlHeight ?? AutoRows,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		mode : [ReadOnly, Editable(HandlerOf(ctx, Str))] ?? ReadOnly,
		reference : Str ?? "",
		feedback : Signal(ctx, Feedback) ?? Engine.const(Clear),
	}

	## A wrapped, selectable multiline edit control. Set a reference to request ApplyValue.
	text_area : Signal(ctx, Str), TextAreaProps(ctx) -> Elem(ctx)
	text_area = |value, props| FluentControls.hosted_text_area(
		value,
		{
			label: props.label,
			rows: props.rows,
			height: props.height,
			enabled: props.enabled,
			mode: props.mode,
			reference: props.reference,
			feedback: props.feedback.map(fluent_feedback),
		},
	)

	## A checkbox sends its new checked state as a Bool.
	CheckboxProps(ctx) := {
		checked : Signal(ctx, Bool),
		on_change : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	}

	## A check box with a text label.
	checkbox : Signal(ctx, Str), CheckboxProps(ctx) -> Elem(ctx)
	checkbox = |title, props| FluentControls.hosted_checkbox(
		title,
		{
			checked: props.checked,
			on_change: props.on_change,
			enabled: props.enabled,
		},
	)

	## A toggle switch sends its new on state as a Bool.
	ToggleSwitchProps(ctx) := {
		checked : Signal(ctx, Bool),
		on_change : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	}

	## An on/off switch with a text label. Assistive technology sees a check box.
	toggle_switch : Signal(ctx, Str), ToggleSwitchProps(ctx) -> Elem(ctx)
	toggle_switch = |title, props| FluentControls.hosted_toggle_switch(
		title,
		{
			checked: props.checked,
			on_change: props.on_change,
			enabled: props.enabled,
		},
	)

	## The rendered state of an aggregate check box.
	CheckState : [Unchecked, Checked, Mixed]

	AggregateCheckboxProps(ctx) := {
		state : Signal(ctx, CheckState),
		on_change : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	}

	## An activation requests true from Unchecked or Mixed and false from Checked.
	aggregate_checkbox : Signal(ctx, Str), AggregateCheckboxProps(ctx) -> Elem(ctx)
	aggregate_checkbox = |title, props| FluentControls.hosted_aggregate_checkbox(
		title,
		{
			state: props.state,
			on_change: props.on_change,
			enabled: props.enabled,
		},
	)

	## A Gregorian calendar date in the inclusive range 1753-01-01 through 9999-12-31.
	CivilDate := { year : U16, month : U8, day : U8 }.{

		## Construct a date without applying a locale, offset or timezone.
		from_parts : { year : U16, month : U8, day : U8 } -> Try(CivilDate, [YearOutOfRange, InvalidCalendarDate])
		from_parts = |fields| {
			if (fields.year < 1753 or fields.year > 9999) return Err(YearOutOfRange)
			leap = fields.year % 4 == 0 and (fields.year % 100 != 0 or fields.year % 400 == 0)
			limit = match fields.month {
				1 | 3 | 5 | 7 | 8 | 10 | 12 => 31
				4 | 6 | 9 | 11 => 30
				2 => if (leap) 29 else 28
				_ => 0
			}
			if fields.day == 0 or fields.day > limit {
				Err(InvalidCalendarDate)
			} else {
				Ok(CivilDate.{ year: fields.year, month: fields.month, day: fields.day })
			}
		}

		## The original Gregorian components.
		parts : CivilDate -> { year : U16, month : U8, day : U8 }
		parts = |date| { year: date.year, month: date.month, day: date.day }

		## ISO date text for interchange and app-defined summaries.
		to_iso : CivilDate -> Str
		to_iso = |date| "${date.year.to_str()}-${two_digits(date.month)}-${two_digits(date.day)}"

		is_eq : CivilDate, CivilDate -> Bool
		is_eq = |a, b| a.parts() == b.parts()
	}

	## An optional Gregorian civil date.
	DateSelection : [NoDate, Date(CivilDate)]

	## An optional inclusive bound on selectable dates (`NoLimit` keeps the supported range end).
	DateLimit : [NoLimit, Limit(CivilDate)]

	DatePickerProps(ctx) := {
		label : Signal(ctx, Str),
		on_change : HandlerOf(ctx, DateSelection),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		min : Signal(ctx, DateLimit) ?? Engine.const(NoLimit),
		max : Signal(ctx, DateLimit) ?? Engine.const(NoLimit),
		today : Signal(ctx, DateSelection) ?? Engine.const(NoDate),
		placeholder : Str ?? "YYYY-MM-DD",
		reference : Str ?? "",
	}

	## Enter an optional Gregorian date from 1753 through 9999 in ISO
	## YYYY-MM-DD format. Enter or leaving the field commits a valid date.
	## An empty field clears it. Escape discards the draft. Choose date
	## opens a keyboard-navigable calendar for the same value.
	date_field : Signal(ctx, DateSelection), DatePickerProps(ctx) -> Elem(ctx)
	date_field = |value, props| FluentPickers.hosted_date_picker(
		value.map(fluent_date_selection),
		{
			label: props.label,
			on_change: props.on_change.from_payload_by(Engine.const({}), |_, next| ui_date_selection(next)),
			enabled: props.enabled,
			min: props.min.map(fluent_date_limit),
			max: props.max.map(fluent_date_limit),
			today: props.today.map(fluent_date_selection),
			placeholder: props.placeholder,
			reference: props.reference,
		},
	)

	## Enter an optional Gregorian civil date. See `date_field`.
	date_picker : Signal(ctx, DateSelection), DatePickerProps(ctx) -> Elem(ctx)
	date_picker = date_field

	## A local clock reading with minute precision.
	CivilTime := { hour : U8, minute : U8 }.{
		from_parts : { hour : U8, minute : U8 } -> Try(CivilTime, [InvalidClockTime])
		from_parts = |fields|
			if fields.hour < 24 and fields.minute < 60 {
				Ok(CivilTime.{ hour: fields.hour, minute: fields.minute })
			} else {
				Err(InvalidClockTime)
			}

		parts : CivilTime -> { hour : U8, minute : U8 }
		parts = |time| { hour: time.hour, minute: time.minute }

		## 24-hour time text with minutes for interchange and app-defined summaries.
		to_iso : CivilTime -> Str
		to_iso = |time| "${two_digits(time.hour)}:${two_digits(time.minute)}"

		is_eq : CivilTime, CivilTime -> Bool
		is_eq = |a, b| a.parts() == b.parts()
	}

	## An optional time of day without a timezone or offset.
	TimeSelection : [NoTime, Time(CivilTime)]

	TimePickerProps(ctx) := {
		label : Signal(ctx, Str),
		on_change : HandlerOf(ctx, TimeSelection),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		minute_increment : U8 ?? 1,
		use_24_hour : Bool ?? Bool.True,
		placeholder : Str ?? "HH:MM",
		reference : Str ?? "",
	}

	## Enter an optional local clock time in 24-hour HH:MM or 12-hour h:MM AM/PM
	## format. Enter or leaving the field commits a valid time. An empty field
	## clears it. Escape discards the draft. Choose time opens a keyboard-navigable
	## time picker for the same value.
	time_field : Signal(ctx, TimeSelection), TimePickerProps(ctx) -> Elem(ctx)
	time_field = |value, props| FluentPickers.hosted_time_picker(
		value.map(fluent_time_selection),
		{
			label: props.label,
			on_change: props.on_change.from_payload_by(Engine.const({}), |_, next| ui_time_selection(next)),
			enabled: props.enabled,
			minute_increment: props.minute_increment,
			use_24_hour: props.use_24_hour,
			placeholder: props.placeholder,
			reference: props.reference,
		},
	)

	## Enter an optional local clock time. See `time_field`.
	time_picker : Signal(ctx, TimeSelection), TimePickerProps(ctx) -> Elem(ctx)
	time_picker = time_field

	## Presentation progress for work with optional measurable counts.
	Progress := [Idle, Indeterminate, Determinate({ completed : U64, total : U64 })]

	ProgressBarProps(ctx) := {
		label : Signal(ctx, Str),
		height : U32 ?? 16,
		tone : Signal(ctx, SemanticTone) ?? Engine.const(Accent),
	}

	## Show a Fluent 2 progress indicator. Idle keeps its space and hides the indicator.
	progress_bar : Signal(ctx, Progress), ProgressBarProps(ctx) -> Elem(ctx)
	progress_bar = |progress, props| FluentControls.hosted_progress_bar(
		progress.map(fluent_progress),
		{
			label: props.label,
			height: props.height,
			tone: props.tone,
		},
	)

	ProgressRingProps(ctx) := {
		label : Signal(ctx, Str),
		size : U32 ?? 32,
		tone : Signal(ctx, SemanticTone) ?? Engine.const(Accent),
	}

	## Show a Fluent 2 progress ring (32 DIPs by default, 16 at least). Idle
	## keeps its space and hides the ring; Indeterminate spins it.
	progress_ring : Signal(ctx, Progress), ProgressRingProps(ctx) -> Elem(ctx)
	progress_ring = |progress, props| FluentControls.hosted_progress_ring(
		progress.map(fluent_progress),
		{
			label: props.label,
			size: props.size,
			tone: props.tone,
		},
	)

	## Read-only surfaces stay out of keyboard traversal by default.
	SurfaceInput(ctx) := [ReadOnly, Interactive(SurfaceInputProps(ctx))]

	SurfaceInputProps(ctx) := {
		pointer : [NoPointer, Pointer(PointerProps(ctx))] ?? NoPointer,
		keys : [NoKeys, FocusedKeys(FocusedKeyProps(ctx))] ?? NoKeys,
	}

	PointerProps(ctx) := {
		zone : Str,
		down : [NoHandler, Handle(HandlerOf(ctx, Engine.Pointer))] ?? NoHandler,
		move : [NoHandler, Handle(HandlerOf(ctx, Engine.Pointer))] ?? NoHandler,
		up : [NoHandler, Handle(HandlerOf(ctx, Engine.Pointer))] ?? NoHandler,
		cancel : [NoHandler, Handle(HandlerOf(ctx, Engine.Pointer))] ?? NoHandler,
		capture : [NoCapture, CaptureOnPress] ?? NoCapture,
		move_policy : [EveryMove, LatestMove] ?? EveryMove,
	}

	FocusedKeyProps(ctx) := { key : Engine.KeyProps(ctx), handle : HandlerOf(ctx, Engine.Key) }

	## Apply input declarations to a custom surface's element.
	surface_input : SurfaceInput(ctx) -> List(Engine.Attr(ctx))
	surface_input = |input| match input {
		ReadOnly => []
		Interactive(props) => {
			pointer = match props.pointer {
				NoPointer => []
				Pointer(binding) => {
					down = match (binding.down, binding.capture) {
						(Handle(handler), CaptureOnPress) => [Engine.on_pointer_capture(handler)]
						(Handle(handler), NoCapture) => [Engine.on_pointer(Down, handler)]
						(NoHandler, _) => []
					}
					move = match (binding.move, binding.move_policy) {
						(Handle(handler), LatestMove) => [Engine.on_pointer_paced(handler)]
						(Handle(handler), EveryMove) => [Engine.on_pointer(Move, handler)]
						(NoHandler, _) => []
					}
					[Engine.prop(Engine.Prop.pointer_zone, binding.zone)]
						.concat(down).concat(move)
						.concat(pointer_handler(Up, binding.up))
						.concat(pointer_handler(Cancel, binding.cancel))
				}
			}
			match props.keys {
				NoKeys => pointer
				FocusedKeys(binding) => pointer.append(Engine.on_key(binding.key, binding.handle))
			}
		}
	}

	SliderProps(ctx) := {
		label : Signal(ctx, Str),
		on_change : HandlerOf(ctx, I32),
		range : { min : I32, max : I32 } ?? { min: 0, max: 100 },
		step : I32 ?? 1,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		reference : Str ?? "",
	}

	## A horizontal Fluent 2 slider controlled by an integer signal.
	slider : Signal(ctx, I32), SliderProps(ctx) -> Elem(ctx)
	slider = |value, props| FluentControls.hosted_slider(
		value,
		{
			label: props.label,
			on_change: props.on_change,
			range: props.range,
			step: props.step,
			enabled: props.enabled,
			reference: props.reference,
		},
	)

	## Inclusive integer bounds for a dual-handle `Ui.range_slider`.
	RangeValue := { low : I32, high : I32 }.{
		is_eq : RangeValue, RangeValue -> Bool
		is_eq = |a, b| a.low == b.low and a.high == b.high
	}

	RangeSliderProps(ctx) := {
		reference : Str ?? "",
		label : Signal(ctx, Str) ?? Engine.const(""),
		range : { min : I32, max : I32 } ?? { min: 0, max: 100 },
		step : I32 ?? 1,
		bins : Signal(ctx, List(U32)) ?? Engine.const([]),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		on_change : HandlerOf(ctx, RangeValue),
	}

	## A Fluent 2 dual-handle range slider with an optional inline distribution histogram preview.
	range_slider : Signal(ctx, RangeValue), RangeSliderProps(ctx) -> Elem(ctx)
	range_slider = |value, props| {
		raw_value = value.map(|v| { low: v.low, high: v.high })
		on_change = props.on_change.from_payload_by(
			Engine.const({}),
			|_, next| Ui.RangeValue.{ low: next.low, high: next.high },
		)
		FluentControls.hosted_range_slider(
			raw_value,
			{
				reference: props.reference,
				label: props.label,
				range: props.range,
				step: props.step,
				bins: props.bins,
				enabled: props.enabled,
				on_change,
			},
		)
	}

	## A stable native option key and its display label.
	Choice := { key : Str, label : Str }

	## The selected option, if any.
	Selection := [NoSelection, Selected(Str)]

	## The key of one option of a combo box or list box. Keys are unique
	## and nonempty among the options of one control.
	OptionProps(ctx) := { key : Signal(ctx, Str) }

	## One option of a combo box or list box, shown with `label`. A label
	## change replaces only this option in the native list.
	option : Signal(ctx, Str), OptionProps(ctx) -> Elem(ctx)
	option = |label, props|
		Engine.element("ui-choice", [Engine.attr_s("key", props.key), Engine.attr_s("label", label)], [])

	## A fixed list of options, in order.
	options : List(Choice) -> Elem(ctx)
	options = |choices| options_s(Engine.const(choices))

	## Options that follow a list, matched by key across changes. Prefer
	## `rows_by` with `option` when the options live in an `Engine.table`.
	options_s : Signal(ctx, List(Choice)) -> Elem(ctx)
	options_s = |choices|
		Engine.each(
			choices.map(|items| items.map(|item| { key: item.key, label: item.label })),
			|choice| choice.key,
			|row| {
				choice = row.item()
				Ui.option(choice.map(|item| item.label), { key: choice.map(|item| item.key) })
			},
		)

	## Draw one element per row of a table, ordered by `sort` and then by
	## key: the common case of `Engine.table_view` that keeps every row.
	## A write to some rows costs those rows. Use it for the options of a
	## combo box or list box, the rows of a list view or data grid, and the
	## nodes of a tree view.
	rows_by : Engine.Cell(st, Engine.Table(k, v)), (k, v -> s), (Signal(Engine.ViewRow(ctx, k), k), Engine.State(Engine.ViewRow(ctx, k), v) -> Elem(Engine.ViewRow(ctx, k))) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, k.order_relative_to : k, k -> [Before, Same, After], s.order_relative_to : s, s -> [Before, Same, After]]
	rows_by = |table, sort, template|
		Engine.table_view(
			table,
			{ query: Engine.const({}), plan: |_| Engine.sort_by({ keep: |_, _| Bool.True, sort }), window: Engine.const(Engine.every_row) },
			template,
		)

	ComboBoxProps(ctx) := {
		label : Signal(ctx, Str),
		selected : Signal(ctx, Selection),
		on_select : HandlerOf(ctx, Selection),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		width : SizeSpec ?? Fill,
		placeholder : Str ?? "",
		feedback : Signal(ctx, Feedback) ?? Engine.const(Clear),
		tooltip : Signal(ctx, Str) ?? Engine.const(""),
		label_visibility : LabelVisibility ?? Visible,
	}

	## Select one of a short list of options with a Fluent 2 dropdown. The
	## options are its children: `options`, `options_s`, or `option` rows.
	combo_box : ComboBoxProps(ctx), Elem(ctx) -> Elem(ctx)
	combo_box = |props, choices| FluentControls.hosted_combo_box(
		{
			label: props.label,
			selected: props.selected.map(fluent_selection),
			on_select: props.on_select.from_payload_by(Engine.const({}), |_, sel| ui_selection(sel)),
			enabled: props.enabled,
			width: props.width,
			placeholder: props.placeholder,
			feedback: props.feedback.map(fluent_feedback),
			tooltip: props.tooltip,
			label_visibility: props.label_visibility,
		},
		choices,
	)

	ListBoxProps(ctx) := {
		label : Signal(ctx, Str),
		selected : Signal(ctx, Selection),
		on_select : HandlerOf(ctx, Selection),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		visible_rows : U32 ?? 6,
		height : ControlHeight ?? AutoRows,
	}

	## Select one option from a visible scrollable Fluent 2 list of child options.
	list_box : ListBoxProps(ctx), Elem(ctx) -> Elem(ctx)
	list_box = |props, choices| FluentControls.hosted_list_box(
		{
			label: props.label,
			selected: props.selected.map(fluent_selection),
			on_select: props.on_select.from_payload_by(Engine.const({}), |_, sel| ui_selection(sel)),
			enabled: props.enabled,
			visible_rows: props.visible_rows,
			height: props.height,
		},
		choices,
	)

	## One radio button: a key fixed for the group's lifetime, and a label
	## and availability that can change.
	Radio(ctx) := { key : Str, label : Signal(ctx, Str), enabled : Signal(ctx, Bool) }

	RadioProps(ctx) := { enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True) }

	## A radio button for `radio_group`. A disabled radio cannot be chosen,
	## and a disabled group disables every radio.
	radio : Str, Signal(ctx, Str), RadioProps(ctx) -> Radio(ctx)
	radio = |key, label, props| Radio.{ key, label, enabled: props.enabled }

	## Radio buttons with fixed labels, always available.
	radios : List(Choice) -> List(Radio(ctx))
	radios = |choices| fresh_map(choices, |choice| Ui.radio(choice.key, Engine.const(choice.label), {}))

	RadioGroupProps(ctx) := {
		label : Signal(ctx, Str),
		selected : Signal(ctx, Str),
		on_select : HandlerOf(ctx, Str),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	}

	## Select a required key from a group of Fluent 2 radio buttons. The
	## radios and their keys are fixed for the group's lifetime.
	radio_group : RadioGroupProps(ctx), List(Radio(ctx)) -> Elem(ctx)
	radio_group = |props, items| FluentControls.hosted_radio_group(
		{
			label: props.label,
			selected: props.selected,
			on_select: props.on_select,
			enabled: props.enabled,
		},
		fresh_map(
			items,
			|item| {
				key: item.key,
				label: item.label,
				enabled: item.enabled,
			},
		),
	)

	## A keyed tree item with an optional icon before its label. The list
	## order defines the order of siblings.
	TreeNode := { key : Str, label : Str, parent : [Root, ChildOf(Str)], icon : CommandIcon ?? NoIcon }

	Expansion : [Expanded, Collapsed]
	TreeExpansion : { key : Str, expansion : Expansion }

	## A tree node's key, its parent, whether it is expanded, and an optional
	## icon. Keys are unique and nonempty, and a parent names another node of
	## the tree.
	TreeNodeProps(ctx) := {
		key : Signal(ctx, Str),
		parent : Signal(ctx, [Root, ChildOf(Str)]),
		expanded : Signal(ctx, Bool) ?? Engine.const(Bool.False),
		icon : Signal(ctx, CommandIcon) ?? Engine.const(NoIcon),
	}

	## One node of a tree view, shown with `label`. Nodes are flat children
	## of the tree: each names its parent, and siblings keep the order in
	## which the tree's children list them. An icon is a Segoe Fluent glyph
	## or an `.ico` asset drawn before the label; it is decorative, so the
	## node's accessible name stays its label. A label, icon or expansion
	## change updates only this node.
	tree_node : Signal(ctx, Str), TreeNodeProps(ctx) -> Elem(ctx)
	tree_node = |label, props| tree_node_element(label, props.key, props.parent, props.expanded, props.icon.map(command_icon_path))

	## Tree nodes that follow a list and an expanded set, matched by key
	## across changes. Prefer `rows_by` with `tree_node` when the nodes live
	## in an `Engine.table`.
	tree_nodes : Signal(ctx, List(TreeNode)), Signal(ctx, Set(Str)) -> Elem(ctx)
	tree_nodes = |nodes, expanded| {
		rows = { nodes, expanded }.Signal.map(
			|{ nodes: items, expanded: open }|
				items.map(|item| { key: item.key, label: item.label, parent: item.parent, icon: command_icon_path(item.icon), expanded: open.contains(item.key) }),
		)
		Engine.each(
			rows,
			|item| item.key,
			|row| {
				node = row.item()
				tree_node_element(
					node.map(|item| item.label),
					node.map(|item| item.key),
					node.map(|item| item.parent),
					node.map(|item| item.expanded),
					node.map(|item| item.icon),
				)
			},
		)
	}

	## A nested tree written in the program: a branch has a key, a label
	## and children, and a leaf a key and a label.
	TreeLiteral := [Branch(Str, Str, List(TreeLiteral)), Leaf(Str, Str)]

	## Fixed tree nodes from a nested literal, with the branches whose keys
	## `expanded` holds open. Expansion is controlled: keep the set in state
	## and update it from the tree view's `on_expand`.
	tree_literal : List(TreeLiteral), Signal(ctx, Set(Str)) -> Elem(ctx)
	tree_literal = |items, expanded| tree_nodes(Engine.const(flatten_tree(items, Root)), expanded)

	## Whether a control's label renders visibly above it or serves assistive
	## technology and specs only.
	LabelVisibility : [Visible, AccessibleOnly]

	TreeViewProps(ctx) := {
		label : Signal(ctx, Str),
		selected : Signal(ctx, Selection),
		on_select : HandlerOf(ctx, Selection),
		on_expand : HandlerOf(ctx, TreeExpansion),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		visible_rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		label_visibility : LabelVisibility ?? Visible,
	}

	## A tree with controlled selection and expansion. Its nodes are its
	## children: `tree_nodes`, `tree_literal`, or `tree_node` rows.
	tree_view : TreeViewProps(ctx), Elem(ctx) -> Elem(ctx)
	tree_view = |props, nodes| FluentCollections.hosted_tree_view(
		{
			label: props.label,
			selected: props.selected.map(fluent_selection),
			on_select: props.on_select.from_payload_by(Engine.const({}), |_, sel| ui_selection(sel)),
			on_toggle: props.on_expand,
			enabled: props.enabled,
			visible_rows: props.visible_rows,
			height: props.height,
			extra_attrs: [Engine.attr("label-visibility", label_visibility_word(props.label_visibility))],
		},
		nodes,
	)

	## An optional pill badge shown beside a tab's label.
	TabBadge : [NoBadge, Badge(Str)]

	## Optional count badge and icon for one tab.
	TabProps(ctx) := {
		badge : Signal(ctx, TabBadge) ?? Engine.const(NoBadge),
		icon : Signal(ctx, CommandIcon) ?? Engine.const(NoIcon),
	}

	## One tab: a key fixed for the strip's lifetime and a label, badge and icon that can change.
	Tab(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		badge : Signal(ctx, TabBadge),
		icon : Signal(ctx, CommandIcon),
	}

	## A tab for `tabs`. A label change renames only this tab.
	tab : Str, Signal(ctx, Str) -> Tab(ctx)
	tab = |key, label| Ui.tab_with(key, label, {})

	## A tab with an optional count badge and/or icon.
	tab_with : Str, Signal(ctx, Str), TabProps(ctx) -> Tab(ctx)
	tab_with = |key, label, props| Tab.{
		key,
		label,
		badge: props.badge,
		icon: props.icon,
	}

	## Tabs with fixed labels.
	tab_list : List(Choice) -> List(Tab(ctx))
	tab_list = |choices| fresh_map(choices, |choice| Ui.tab(choice.key, Engine.const(choice.label)))

	## Visual style for a native tab strip.
	TabStyle : [Underline, Segmented]

	## A native tab strip with an app-owned selection and active page.
	TabsProps(ctx) := {
		label : Signal(ctx, Str),
		selected : Signal(ctx, Str),
		on_select : HandlerOf(ctx, Str),
		style : TabStyle ?? Underline,
		label_visibility : LabelVisibility ?? Visible,
	}

	## Use the selected key to mount the active page, for example with Engine.switch.
	tabs : TabsProps(ctx), List(Tab(ctx)), Elem(ctx) -> Elem(ctx)
	tabs = |props, items, page| {
		strip = FluentControls.hosted_tabs_strip(
			{
				label: props.label,
				selected: props.selected,
				on_select: props.on_select,
				style: props.style,
				label_visibility: props.label_visibility,
			},
			fresh_map(
				items,
				|item| {
					key: item.key,
					label: item.label,
					badge: item.badge,
					icon: item.icon,
				},
			),
		)
		Primitive.static_box(
			{
				layout: Primitive.Layout.{ dir: Column, align: Stretch, w: Pct(100.0), min_w: Px(0.0), min_h: Px(0.0) },
				extra_attrs: [
					Engine.attr("spec-kind", "tabs"),
					Engine.attr_s("spec-label", props.label),
					Engine.attr_s("spec-selected", props.selected),
				],
			},
			[strip, page],
		)
	}

	## Visual style for a file drop target.
	DropTargetStyle : [DropZone, Borderless]

	## A labeled area that receives Explorer file drops.
	FileDropTargetProps(ctx) := {
		label : Signal(ctx, Str),
		on_files : Engine.FilesHandler(ctx),
		style : DropTargetStyle ?? DropZone,
		label_visibility : LabelVisibility ?? Visible,
		radius : U32 ?? 8,
	}

	## Mount content inside a native file drop target.
	file_drop_target : FileDropTargetProps(ctx), Elem(ctx) -> Elem(ctx)
	file_drop_target = |props, content| FluentLayout.hosted_file_drop_target(
		{
			label: props.label,
			on_files: props.on_files,
			style: props.style,
			label_visibility: props.label_visibility,
			radius: props.radius,
		},
		content,
	)

	## A display label and allowed file extensions (without leading dots) for a file picker.
	FileFilter : Files.FileFilter

	## Receive handles for the files selected by the user.
	FileButtonProps(ctx) := {
		on_files : Engine.FilesHandler(ctx),
		selection : [SingleFile, MultipleFiles] ?? SingleFile,
		filters : List(FileFilter) ?? [],
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		icon : Signal(ctx, CommandIcon) ?? Engine.const(NoIcon),
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Engine.const(""),
	}

	## Open the system file picker.
	file_button : Signal(ctx, Str), FileButtonProps(ctx) -> Elem(ctx)
	file_button = |title, props| {
		base = [
			Engine.attr("multiple", bool_word(props.selection == MultipleFiles)),
			Engine.on_files(Change, props.on_files),
		]
		encoded = encode_file_filters(props.filters)
		extra_attrs = if encoded.is_empty() {
			base
		} else {
			base.append(Engine.attr("filters", encoded))
		}
		FluentControls.hosted_host_button(
			title,
			{
				spec_kind: "file-button",
				enabled: props.enabled,
				icon: props.icon,
				emphasis: props.emphasis,
				tooltip: props.tooltip,
				extra_attrs,
			},
		)
	}

	FolderButtonProps(ctx) : Files.FolderButtonProps(ctx)

	## Open the system folder picker. Cancelling preserves the current selection.
	folder_button : Signal(ctx, Str), FolderButtonProps(ctx) -> Elem(ctx)
	folder_button = Files.folder_button

	## How a report column chooses its width.
	ColumnWidth : [Auto, Fixed(U32), Fill, Weighted(U32)]

	## A report column. Fixed widths are in device-independent pixels.
	Column := {
		key : Str,
		heading : Str,
		width : ColumnWidth ?? Auto,
		align : [Start, Center, End] ?? Start,
		numerals : [Proportional, Tabular] ?? Proportional,
	}

	## Vertical spacing for report rows.
	RowDensity : [Compact, Standard, Comfortable]

	## Semantic tone for a report cell's text or pill badge.
	SemanticTone : [Primary, Secondary, Accent, Positive, Warning, Critical]

	## Presentation for a report cell's text.
	CellPresentation : [Plain, Pill, Heat1, Heat2, Heat3, Heat4, Heat5, Heat6]

	## The column whose header shows a sort arrow, and its direction. The
	## app sorts the rows; the arrow only shows the order it chose.
	ColumnSort : [Unsorted, Ascending(Str), Descending(Str)]

	## A single-select report with optional row activation and header actions.
	ListViewProps(ctx) := {
		label : Signal(ctx, Str),
		columns : List(Column),
		selected : Signal(ctx, Selection),
		on_select : HandlerOf(ctx, Selection),
		on_activate : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		on_column_press : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		sort : Signal(ctx, ColumnSort) ?? Engine.const(Unsorted),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		visible_rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		density : RowDensity ?? Standard,
		label_visibility : LabelVisibility ?? Visible,
	}

	## Display rows in their engine order. Row and column keys are unique and nonempty.
	list_view : ListViewProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	list_view = |props, rows| FluentCollections.hosted_list_view(
		{
			label: props.label,
			columns: fresh_map(props.columns, fluent_list_column),
			selected: props.selected.map(fluent_selection),
			on_select: props.on_select.from_payload_by(Engine.const({}), |_, sel| ui_selection(sel)),
			on_activate: props.on_activate,
			sort: props.sort,
			on_sort: props.on_column_press,
			enabled: props.enabled,
			visible_rows: props.visible_rows,
			height: props.height,
			density: props.density,
			extra_attrs: [Engine.attr("label-visibility", label_visibility_word(props.label_visibility))],
		},
		rows,
	)

	ListGroupProps(ctx) := { key : Signal(ctx, Str) }

	## A non-selectable section header row inside a `Ui.list_view`.
	list_group : Signal(ctx, Str), ListGroupProps(ctx) -> Elem(ctx)
	list_group = |label, props| Engine.element(
		"ui-list-group",
		[Engine.attr_s("list-key", props.key), Engine.attr_s("label", label)],
		[],
	)

	ListRowProps(ctx) := { key : Signal(ctx, Str) }

	## A report row whose key remains stable when its cells change.
	list_row : ListRowProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	list_row = |props, cells| Engine.element("ui-list-row", [Engine.attr_s("list-key", props.key)], cells)

	ListCellProps(ctx) := {
		column : Str,
		tone : Signal(ctx, SemanticTone) ?? Engine.const(Primary),
		presentation : Signal(ctx, CellPresentation) ?? Engine.const(Plain),
	}

	## A report cell. Its column names its position regardless of declaration order.
	list_cell : Signal(ctx, Str), ListCellProps(ctx) -> Elem(ctx)
	list_cell = |value, props|
		Engine.element(
			"ui-list-cell",
			[
				Engine.attr("list-key", props.column),
				Engine.attr_s("cell-tone", props.tone.map(semantic_tone_word)),
				Engine.attr_s("cell-presentation", props.presentation.map(cell_presentation_word)),
			],
			[Engine.text_s(value)],
		)

	## A rectangular paste, in mounted view order with a one-based starting row.
	GridPaste := { first_row : U64, columns : List(Str), rows : List(List(Str)) }

	## Paste validation happens before an app can apply the batch.
	GridPasteError := [Unavailable, Malformed, TooLarge, OutsideGrid, SelectionMismatch, ReadOnlyCell]

	## A report grid whose cells can receive typed text edits.
	DataGridProps(ctx) := {
		label : Signal(ctx, Str),
		columns : List(Column),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		visible_rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		density : RowDensity ?? Standard,
		sort : Signal(ctx, ColumnSort) ?? Engine.const(Unsorted),
		on_column_press : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		on_paste : [Ignore, Handle(HandlerOf(ctx, Try(GridPaste, GridPasteError)))] ?? Ignore,
		label_visibility : LabelVisibility ?? Visible,
	}

	## Display rows from an Engine.table_view using its mounted identities.
	data_grid : DataGridProps(ctx), Elem(ctx) -> Elem(ctx)
	data_grid = |props, rows| {
		base_attrs = [
			Engine.attr("label-visibility", label_visibility_word(props.label_visibility)),
			Engine.attr("row-density", density_word(props.density)),
		]
		extra_attrs = match props.on_paste {
			Ignore => base_attrs
			Handle(handler) => base_attrs.append(Engine.on("grid-paste", handler.from_payload_by(Engine.const({}), |_, payload| grid_paste_from_payload(payload))))
		}
		sortable = match props.on_column_press {
			Ignore => Bool.False
			Handle(_) => Bool.True
		}
		FluentDataGrid.hosted_data_grid(
			{
				label: props.label,
				columns: fresh_map(props.columns, |column| fluent_grid_column(column, sortable)),
				enabled: props.enabled,
				height: props.height,
				visible_rows: props.visible_rows,
				sort: props.sort,
				on_sort: props.on_column_press,
				extra_attrs,
			},
			rows,
		)
	}

	## An edit intent carries the entire draft from the native text editor.
	CellEdit := { draft : Str }

	## Empty feedback clears a previous rejection.
	Feedback := [Clear, Invalid(Str)]

	GridCellProps(ctx) := {
		column : Str,
		editor : [ReadOnly, TextEditor(HandlerOf(ctx, CellEdit))] ?? ReadOnly,
		feedback : Signal(ctx, Feedback) ?? Engine.const(Clear),
		tone : Signal(ctx, SemanticTone) ?? Engine.const(Primary),
		presentation : Signal(ctx, CellPresentation) ?? Engine.const(Plain),
	}

	## Place one cell per declared column in each rendered row.
	grid_row : List(Elem(ctx)) -> Elem(ctx)
	grid_row = |cells| Engine.element("ui-grid-row", [], cells)

	## Project a cell's committed text, edit handler and rejection feedback.
	grid_cell : Signal(ctx, Str), GridCellProps(ctx) -> Elem(ctx)
	grid_cell = |value, props| {
		attrs = [
			Engine.attr("list-key", props.column),
			Engine.attr_s("feedback", props.feedback.map(feedback_text)),
			Engine.attr_s("cell-tone", props.tone.map(semantic_tone_word)),
			Engine.attr_s("cell-presentation", props.presentation.map(cell_presentation_word)),
		]
		edit = match props.editor {
			ReadOnly => []
			TextEditor(handler) => [
				Engine.on(
					"grid-commit",
					handler.from_payload_by(
						Engine.const({}),
						|_, draft| { draft: draft },
					),
				),
			]
		}
		Engine.element("ui-grid-cell", attrs.concat(edit), [Engine.text_s(value)])
	}

	## Texture input for a shader's t0 or t1 slot.
	ShaderTexture := [NoTexture, AssetTexture(Str), RasterTexture(Raster)]

	ShaderParameter := { name : Str, value : F32 }

	## Describe an informative graphic or omit a decorative graphic from accessibility views.
	GraphicDescription(ctx) := [Described(GraphicDescriptionProps(ctx)), Decorative]

	GraphicDescriptionProps(ctx) := {
		label : Signal(ctx, Str),
		details : Signal(ctx, [NoDetails, Details(Str)]) ?? Engine.const(NoDetails),
	}

	## A horizontal dimension in device-independent pixels, or all available width.
	Width := [Fixed(U32), Fill].{
		from_numeral : Numeral -> Try(Width, [InvalidNumeral(Str)])
		from_numeral = |numeral| {
			dip = U32.from_numeral(numeral)?
			Ok(Width.Fixed(dip))
		}

		is_eq : Width, Width -> Bool
		is_eq = |left, right| match (left, right) {
			(Fixed(a), Fixed(b)) => a == b
			(Fill, Fill) => Bool.True
			_ => Bool.False
		}
	}

	ShaderViewProps(ctx) := {
		description : GraphicDescription(ctx),
		shader : Str,
		width : Width,
		height : U32,
		texture : Signal(ctx, ShaderTexture) ?? Engine.const(NoTexture),
		second_texture : Signal(ctx, ShaderTexture) ?? Engine.const(NoTexture),
		parameters : Signal(ctx, List(ShaderParameter)) ?? Engine.const([]),
		sampling : [Nearest, Linear] ?? Linear,
		input : SurfaceInput(ctx) ?? ReadOnly,
	}

	## Draw one precompiled ps_5_0 pixel shader into a native child view.
	shader_view : ShaderViewProps(ctx) -> Elem(ctx)
	shader_view = |props| FluentLayout.hosted_shader_view({
		description: fluent_graphic_description(props.description),
		shader: props.shader,
		width: match props.width {
			Fixed(dip) => Fixed(dip)
			Fill => Fill
		},
		height: props.height,
		texture: props.texture.map(shader_texture),
		second_texture: props.second_texture.map(shader_texture),
		parameters: props.parameters.map(fluent_shader_parameters),
		sampling: props.sampling,
		extra_attrs: Ui.surface_input(props.input),
		attachments: [shader_raster("0", props.texture), shader_raster("1", props.second_texture)],
	})

	## An image's accessible label and dimensions in device-independent pixels.
	AssetImageProps(ctx) := { description : GraphicDescription(ctx), width : U32, height : U32, fit : [Stretch, Contain] ?? Stretch }

	## Show a packaged PNG, JPEG or BMP. An empty path clears the image.
	asset_image : Signal(ctx, Str), AssetImageProps(ctx) -> Elem(ctx)
	asset_image = |path, props| FluentLayout.hosted_asset_image(
		path,
		{
			description: fluent_graphic_description(props.description),
			width: props.width,
			height: props.height,
			fit: props.fit,
		},
	)

	## Immutable image data in sRGB with straight (unpremultiplied) RGBA input.
	Raster :: { data : [Raw({ width : U32, height : U32, rgba : List(U8) }), Decoded(Engine.File)] }.{
		is_eq : Raster, Raster -> Bool
		is_eq = |left, right| left.data == right.data
	}

	## `raster` reports the first three cases. `decode_image` reports the rest:
	## `Unavailable` when no decoder is available, `TimedOut` when decoding took
	## longer than 15 seconds, and `Refused` when the request was not admitted or
	## the host could not run it.
	RasterError : [InvalidDimensions, InvalidBytes, TooLarge, UnsupportedFormat, Unreadable, DecodeFailed, Unavailable, TimedOut, Refused]

	RasterProps : { width : U32, height : U32, rgba : List(U8) }

	## Validate a top-down row-major raster before it can be displayed.
	raster : RasterProps -> Try(Raster, RasterError)
	raster = |props| {
		width = props.width.to_u64()
		height = props.height.to_u64()
		if width == 0 or height == 0 {
			Err(InvalidDimensions)
		} else if width > 8192 or height > 8192 or width * height > 8388608 {
			Err(TooLarge)
		} else if props.rgba.len() != width * height * 4 {
			Err(InvalidBytes)
		} else {
			Ok(Raster.{ data: Raw(props) })
		}
	}

	## Decode a selected file capability on a Windows worker.
	decode_image : Engine.File -> Engine.Ask(Raster, RasterError)
	decode_image = |file| {
		{ start, len, .. } = FileInternal.file_ref(file)
		EngineHost.service_ask(
			{
				kind: decode_image_kind,
				payload: ServiceWire.put_u64(ServiceWire.put_u64([], start), len),
				handles: [FileInternal.blob_handle(file)],
				policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
				local_refusal: None,
			},
			read_decoded_image,
		)
	}

	ImageSource : [NoImage, RasterImage(Raster)]
	ImageProps(ctx) := {
		description : GraphicDescription(ctx),
		width : U32,
		height : U32,
		fit : [Stretch, Contain] ?? Stretch,
		input : SurfaceInput(ctx) ?? ReadOnly,
	}

	## Show immutable app-produced or decoded raster data.
	image : Signal(ctx, ImageSource), ImageProps(ctx) -> Elem(ctx)
	image = |source, props| {
		raster_input = Ui.with_raster_binding(source, |bind, attachment| Engine.element("ui-image-raster", [bind], [attachment]))
		FluentLayout.hosted_image({
			description: fluent_graphic_description(props.description),
			width: props.width,
			height: props.height,
			fit: props.fit,
			present: source.map(|current| current != NoImage),
			extra_attrs: Ui.surface_input(props.input),
			attachments: [raster_input],
		})
	}

	## Bind raster data to a native image or shader slot through a host service command.
	with_raster_binding : Signal(ctx, ImageSource), (Engine.Attr(Engine.In(ctx, U64)), Elem(Engine.In(ctx, U64)) -> Elem(Engine.In(ctx, U64))) -> Elem(ctx)
	with_raster_binding = |source, build| Engine.state(
		0.U64,
		|local| {
			update = { binding: local.signal(), source: source.lift() }.Engine.Signal
			bind = Engine.on("roc-raster-bind", local.set_value(|_, token| U64.from_str(token) ?? 0))
			attachment = Engine.watch(
				update,
				|{ binding, source: current }| if (binding == 0) [] else [Engine.command(bind_raster_command(binding, current))],
				Engine.ignore({}),
			)
			build(bind, attachment)
		},
	)

	## A colour with straight (unpremultiplied) alpha.
	Rgba : SystemFacts.Rgba

	## An opaque colour.
	rgb : U8, U8, U8 -> Rgba
	rgb = SystemFacts.rgb

	## A colour with alpha, where `255` is opaque.
	rgba : U8, U8, U8, U8 -> Rgba
	rgba = SystemFacts.rgba

	## Validated immutable planar vector geometry (RGEO v1) for `Shapes`
	## layers and the symbol of `Symbols` layers.
	Geometry : Geometry.Geometry

	## Why geometry was refused.
	GeometryError : Geometry.GeometryError

	## Why an SVG path string was refused.
	SvgParseError : Geometry.SvgParseError

	## An axis-aligned rectangle in world units (`w >= 0`, `h >= 0`).
	WorldRect : Geometry.WorldRect

	## One path command of a geometry feature.
	PathEl : Geometry.PathEl

	## One feature: a mark id and its path.
	Feature : Geometry.Feature

	## One feature given as an SVG path string.
	SvgFeature : Geometry.SvgFeature

	## The world rectangle at (`x`, `y`) with size `w` by `h`.
	world_rect : F32, F32, F32, F32 -> WorldRect
	world_rect = |x, y, w, h| Geometry.WorldRect.{ x, y, w, h }

	## Build geometry from typed features, one mark per feature.
	geometry : List(Feature) -> Try(Geometry, GeometryError)
	geometry = Geometry.build

	## Build geometry from SVG path strings, one mark per feature.
	geometry_from_svg : List(SvgFeature) -> Try(Geometry, GeometryError)
	geometry_from_svg = Geometry.from_svg

	## Validate RGEO v1 bytes produced ahead of time.
	geometry_from_bytes : List(U8) -> Try(Geometry, GeometryError)
	geometry_from_bytes = Geometry.from_bytes

	## A single-feature circular arc; `sweep` is in turns (`0` to `1`),
	## clockwise from 12 o'clock.
	geometry_arc : { cx : F32, cy : F32, r : F32, start : F32, sweep : F32 } -> Try(Geometry, GeometryError)
	geometry_arc = Geometry.arc

	## A circle of diameter 1 centred on the origin, for `Symbols` layers.
	unit_circle : Geometry
	unit_circle = Geometry.unit_circle

	## A square of side 1 centred on the origin, for `Symbols` layers.
	unit_square : Geometry
	unit_square = Geometry.unit_square

	## Where geometry comes from: inline, a packaged asset file, or a file
	## the user gave.
	GeometrySource : Primitive.GeometrySource

	## The view of a canvas relative to its fitted rest view: a translation in
	## DIPs and a zoom factor.
	Viewport : Primitive.Viewport

	## The fitted rest view (no pan, scale 1).
	viewport_rest : Viewport
	viewport_rest = Primitive.Viewport.rest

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

	## How the world rectangle maps into the canvas.
	CanvasFit : Primitive.CanvasFit

	## Whether world +Y points down (screen) or up (charts and maps).
	CanvasYAxis : Primitive.CanvasYAxis

	## Whether the host may cache world layers as pixels while panning.
	CanvasCache : Primitive.CanvasCache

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

	## One layer of marks on a canvas: a key, a kind with its columns, and
	## its style and behaviour. Columns of up to 256 marks travel as
	## attributes and larger ones as binary buffers.
	CanvasLayer(ctx) : Primitive.LayerProps(ctx)

	## Colours for data: eight colour-blind-safe categorical hues and
	## five-step sequential and diverging ramps.
	DataVizTokens : FluentTokens.DataVizTokens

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

	## Observed content box size of a canvas (`{ width : U32, height : U32 }` in DIPs).
	CanvasSize : Layout.Size

	## Decoded pointer event on a canvas (`x_frac`, `y_frac`, `x_dip`, `y_dip`, `button`).
	PointerEvent : Primitive.PointerEvent

	## Why a canvas pointer event payload could not be read.
	PointerDecodeError : Primitive.PointerDecodeError

	## Whether a canvas takes gestures and keyboard focus.
	CanvasInteraction(ctx) : [ReadOnly, Interactive(CanvasInteractionProps(ctx))]

	## An interactive canvas: Tab focuses it, gestures preview a viewport on
	## the host and report it through `on_viewport`, and the app commits by
	## setting `viewport`. With neither `pan` nor `zoom` gestures do nothing.
	CanvasInteractionProps(ctx) := {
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

	## A world-space drawing surface. `world` is the rectangle visible at
	## rest. A described read-only canvas is an image; a described
	## interactive one is a graphics document whose labelled layers expose
	## their marks. `a11y_threshold` caps the marks exposed at once (at most
	## 2000). Set `test_id` to locate the canvas in specs with `(test-id ...)`.
	CanvasProps(ctx) := {
		description : GraphicDescription(ctx),
		width : Width ?? Fill,
		height : SizeSpec ?? Fixed(320),
		world : Signal(ctx, WorldRect),
		fit : CanvasFit ?? Contain,
		y_axis : CanvasYAxis ?? YDown,
		interaction : CanvasInteraction(ctx) ?? ReadOnly,
		cache : CanvasCache ?? AutoCache,
		a11y_threshold : U32 ?? 500,
		test_id : Str ?? "",
		on_size : [NoHandler, Handle(HandlerOf(ctx, CanvasSize))] ?? NoHandler,
	}

	## Draw layers of marks in world space. All world-space layers paint
	## first, in list order, then all screen-space layers, in list order, so
	## a screen-space layer always paints above every world-space one. The
	## focused mark gets the Fluent focus ring.
	canvas : CanvasProps(ctx), List(CanvasLayer(ctx)) -> Elem(ctx)
	canvas = |props, layers| {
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
	CanvasTableColumn(ctx) := {
		key : Str,
		heading : Str,
		values : Signal(ctx, List(Str)),
		width : ColumnWidth ?? Auto,
		align : [Start, Center, End] ?? Start,
		numerals : [Proportional, Tabular] ?? Proportional,
	}

	## A table of the data a canvas draws, one row per mark. Row keys are
	## the mark ids as text (`ids`, or the row index), so a selection or
	## activation names the same mark that mark events report. Pass the
	## layer's ids for `Shapes` layers, whose marks default to their feature
	## ids. A repeated id keeps its first row.
	CanvasDataTableProps(ctx) := {
		label : Signal(ctx, Str),
		columns : List(CanvasTableColumn(ctx)),
		ids : [DefaultIds, Ids(Signal(ctx, List(U32)))] ?? DefaultIds,
		selected : Signal(ctx, Selection) ?? Engine.const(NoSelection),
		on_select : HandlerOf(ctx, Selection),
		on_activate : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		visible_rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		density : RowDensity ?? Standard,
		label_visibility : LabelVisibility ?? Visible,
	}

	## The screen-reader-first view of a canvas's data: a list view built
	## from the same column signals, to show beside the canvas or behind a
	## toggle.
	canvas_data_table : CanvasDataTableProps(ctx) -> Elem(ctx)
	canvas_data_table = |props| {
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
				columns: props.columns.map(|column| Column.{ key: column.key, heading: column.heading, width: column.width, align: column.align, numerals: column.numerals }),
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

	## One selectable action inside a dropdown or context menu.
	MenuActionProps(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		shortcut : Str ?? "",
		icon : CommandIcon ?? NoIcon,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		checked : Signal(ctx, Bool) ?? Engine.const(Bool.False),
		on_select : HandlerOf(ctx, {}),
	}

	## One checkable toggle item inside a dropdown or context menu.
	MenuToggleProps(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		checked : Signal(ctx, Bool),
		on_toggle : HandlerOf(ctx, Bool),
		shortcut : Str ?? "",
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	}

	## One item that opens a cascading submenu inside a dropdown or context menu.
	MenuSubmenuProps(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		items : List(MenuItem(ctx)),
		icon : CommandIcon ?? NoIcon,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	}

	## An action, checkable toggle, cascading submenu, or horizontal separator inside a popup menu.
	MenuItem(ctx) := [
		MenuAction(MenuActionProps(ctx)),
		MenuToggle(MenuToggleProps(ctx)),
		MenuSubmenu(MenuSubmenuProps(ctx)),
		MenuSeparator,
	]

	## Where a `Ui.flyout` or `Ui.tooltip` is placed relative to its anchor.
	OverlayPlacement : FluentOverlays.Placement

	## Configuration for a light-dismissing Fluent 2 flyout anchored to a trigger element.
	FlyoutProps(ctx) := {
		trigger : Elem(ctx),
		content : Elem(ctx),
		open : Signal(ctx, Bool),
		on_open_change : HandlerOf(ctx, Bool),
		label : Signal(ctx, Str) ?? Engine.const(""),
		placement : OverlayPlacement ?? Top,
	}

	## Mount a trigger element with a Fluent 2 flyout popup anchored to it.
	## Outside clicks and Escape notify `on_open_change` with `Bool.False`.
	flyout : FlyoutProps(ctx) -> Elem(ctx)
	flyout = |props| {
		on_dismiss = props.on_open_change.from_payload_by(Engine.const({}), |_, _| Bool.False)
		surface = FluentOverlays.hosted_flyout(
			{
				open: props.open,
				on_dismiss,
				label: props.label,
				placement: props.placement,
			},
			props.content,
		)
		Primitive.static_box(
			{
				extra_attrs: [Engine.attr("spec-kind", "flyout-anchor")],
			},
			[props.trigger, surface],
		)
	}

	## Whether a standalone tooltip appears automatically on hover/focus or is controlled by a signal.
	TooltipVisibility(ctx) : FluentOverlays.TooltipVisibility(ctx)

	## Configuration for a standalone Fluent 2 tooltip attached to any element.
	TooltipProps(ctx) := {
		text : Signal(ctx, Str),
		visibility : TooltipVisibility(ctx) ?? Automatic,
		placement : OverlayPlacement ?? Top,
		show_delay_ms : U32 ?? 800,
		reshow_delay_ms : U32 ?? 600,
	}

	## Attach a Fluent 2 tooltip to any element (such as a KPI value, badge, icon, or legend).
	tooltip : TooltipProps(ctx), Elem(ctx) -> Elem(ctx)
	tooltip = |props, owner| FluentOverlays.hosted_tooltip(
		{
			text: props.text,
			visibility: props.visibility,
			placement: props.placement,
			show_delay_ms: props.show_delay_ms,
			reshow_delay_ms: props.reshow_delay_ms,
		},
		owner,
	)

	## Availability, emphasis and tooltip of a dropdown menu button.
	MenuButtonProps(ctx) := {
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Engine.const(""),
	}

	## A push button with a trailing chevron that opens a Fluent 2 popup menu.
	menu_button : Signal(ctx, Str), MenuButtonProps(ctx), List(MenuItem(ctx)) -> Elem(ctx)
	menu_button = |title, props, items|
		FluentOverlays.hosted_uncontrolled_menu_button(
			title,
			{
				enabled: props.enabled,
				emphasis: props.emphasis,
				tooltip: props.tooltip,
			},
			fresh_map(items, fluent_menu_item),
		)

	## Attach a right-click and Shift+F10 Fluent 2 context menu to a child subtree.
	context_menu : List(MenuItem(ctx)), Elem(ctx) -> Elem(ctx)
	context_menu = |items, content|
		FluentOverlays.hosted_uncontrolled_context_menu(
			fresh_map(items, fluent_menu_item),
			content,
		)

	## Semantic tone of a standalone pill badge.
	BadgeProps(ctx) := {
		tone : Signal(ctx, SemanticTone) ?? Engine.const(Accent),
	}

	## A compact rounded pill badge with semantic coloring.
	badge : Signal(ctx, Str), BadgeProps(ctx) -> Elem(ctx)
	badge = |label, props| FluentControls.hosted_badge(
		label,
		{ tone: props.tone },
	)

	## Severity level of an inline notification banner.
	InfoBarSeverity : [Informational, Positive, Warning, Critical]

	## Optional action button inside an inline notification banner.
	InfoBarAction(ctx) := [NoAction, Action({ label : Signal(ctx, Str), on_press : HandlerOf(ctx, Engine.Click) })]

	## Configuration for a Fluent inline notification banner.
	InfoBarProps(ctx) := {
		severity : Signal(ctx, InfoBarSeverity) ?? Engine.const(Informational),
		title : Signal(ctx, Str),
		message : Signal(ctx, Str) ?? Engine.const(""),
		dismiss : [NonDismissible, Dismissible(HandlerOf(ctx, {}))] ?? NonDismissible,
		action : InfoBarAction(ctx) ?? NoAction,
	}

	## A Fluent inline notification banner with severity styling, optional action and optional dismiss button.
	info_bar : InfoBarProps(ctx) -> Elem(ctx)
	info_bar = |props| {
		action : FluentControls.InfoBarAction(_)
		action = match props.action {
			NoAction => NoAction
			Action(act) => Action({ label: act.label, on_press: act.on_press })
		}
		FluentControls.hosted_info_bar({
			severity: props.severity,
			title: props.title,
			message: props.message,
			dismiss: props.dismiss,
			action,
		})
	}

	## Action, availability and tooltip of an accessible hyperlink.
	LinkProps(ctx) := {
		on_press : HandlerOf(ctx, Engine.Click),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		tooltip : Signal(ctx, Str) ?? Engine.const(""),
	}

	## A keyboard-focusable accessible hyperlink button.
	link : Signal(ctx, Str), LinkProps(ctx) -> Elem(ctx)
	link = |label, props| FluentControls.hosted_link(
		label,
		{
			on_press: props.on_press,
			enabled: props.enabled,
			tooltip: props.tooltip,
		},
	)

	## Header, expansion state and toggle handler of a collapsible accordion card.
	ExpanderProps(ctx) := {
		title : Signal(ctx, Str),
		subtitle : Signal(ctx, Str) ?? Engine.const(""),
		expanded : Signal(ctx, Bool),
		on_toggle : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	}

	## A Fluent Windows 11 settings accordion card whose header toggles its body.
	expander : ExpanderProps(ctx), Elem(ctx) -> Elem(ctx)
	expander = |props, body| {
		header = FluentControls.hosted_expander_header({
			title: props.title,
			subtitle: props.subtitle,
			expanded: props.expanded,
			on_toggle: props.on_toggle,
			enabled: props.enabled,
		})
		body_section = Engine.when(
			props.expanded,
			|| Ui.panel({ surface: Inset, border: Subtle, padding: 16, width: Fill, radius: 4 }, body),
			|| Ui.empty(),
		)
		FluentLayout.hosted_vstack({ spacing: 0, padding: 0, align: Stretch }, [header, body_section])
	}

	## Configuration for a Fluent search input with clear button and submit handler.
	SearchBoxProps(ctx) := {
		label : Signal(ctx, Str),
		placeholder : Str ?? "Search...",
		on_input : HandlerOf(ctx, Str),
		on_submit : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	}

	## A Fluent search field with clear button, search button, Escape-to-clear and Enter-to-submit.
	search_box : Signal(ctx, Str), SearchBoxProps(ctx) -> Elem(ctx)
	search_box = |value, props| FluentControls.hosted_search_box(
		value,
		{
			label: props.label,
			placeholder: props.placeholder,
			on_input: props.on_input,
			on_submit: props.on_submit,
			enabled: props.enabled,
		},
	)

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

fluent_padding : Ui.Padding -> FluentLayout.Padding
fluent_padding = |padding| match padding {
	Uniform(all) => Uniform(all)
	Axes(axes) => Axes(axes)
	Edges(edges) => Edges(edges)
}

fluent_stack_props : Ui.StackProps -> FluentLayout.StackProps
fluent_stack_props = |props| {
	spacing: props.spacing,
	padding: fluent_padding(props.padding),
	stack_below: props.stack_below,
	align: props.align,
	justify: props.justify,
}

fluent_shader_parameters : List(Ui.ShaderParameter) -> List(FluentLayout.ShaderParameter)
fluent_shader_parameters = |params| params.map(|p| { name: p.name, value: p.value })

fluent_panel_surface : Ui.PanelSurface -> FluentLayout.PanelSurface
fluent_panel_surface = |surface| match surface {
	Inset => Inset
	Elevated => Elevated
	AccentTint => AccentTint
	Transparent => Transparent
	ShaderSurface(shader) => ShaderSurface({ shader: shader.shader, parameters: fluent_shader_parameters(shader.parameters) })
}

fluent_graphic_description : Ui.GraphicDescription(ctx) -> FluentLayout.GraphicDescription(ctx)
fluent_graphic_description = |description| match description {
	Decorative => Decorative
	Described(props) => Described({ label: props.label, details: props.details })
}

decode_image_kind : U16
decode_image_kind = 41

bind_raster_kind : U16
bind_raster_kind = 120

bind_raster_command : U64, Ui.ImageSource -> Engine.Command
bind_raster_command = |binding, source| match source {
	NoImage => EngineHost.service_command({
		kind: bind_raster_kind,
		payload: ServiceWire.put_u64([], binding).append(0),
		handles: [],
	})
	RasterImage(Ui.Raster.{ data: Raw({ width, height, rgba }) }) => EngineHost.service_command({
		kind: bind_raster_kind,
		payload: ServiceWire.put_u32(ServiceWire.put_u32(ServiceWire.put_u32(ServiceWire.put_u64([], binding).append(1), width), height), rgba.len().to_u32_wrap()).concat(rgba),
		handles: [],
	})
	RasterImage(Ui.Raster.{ data: Decoded(file) }) => {
		{ start, len, .. } = FileInternal.file_ref(file)
		EngineHost.service_command({
			kind: bind_raster_kind,
			payload: ServiceWire.put_u64(ServiceWire.put_u64(ServiceWire.put_u64([], binding).append(2), start), len),
			handles: [FileInternal.blob_handle(file)],
		})
	}
}

read_decoded_image : EngineHost.ServiceOutcome -> Try(Ui.Raster, Ui.RasterError)
read_decoded_image = |outcome| match outcome {
	Answered({ tag: 42, payload, handles: [handle] }) =>
		Ok(Ui.Raster.{ data: Decoded(FileInternal.decode_single_snapshot(payload, handle) ?? crash "contract: malformed decoded image result") })
	Answered({ tag: 43, payload: [1], handles: [] }) => Err(Unreadable)
	Answered({ tag: 43, payload: [2], handles: [] }) => Err(UnsupportedFormat)
	Answered({ tag: 43, payload: [3], handles: [] }) => Err(TooLarge)
	Answered({ tag: 43, payload: [4], handles: [] }) => Err(DecodeFailed)
	Answered({ tag: 43, payload: [5], handles: [] }) => Err(Unavailable)
	Answered({ tag: 43, payload: [6], handles: [] }) => Err(TimedOut)
	Answered({ tag: 43, payload: [7], handles: [] }) | Refused => Err(Refused)
	_ => crash "contract: image decoding received an unrelated result"
}

## Decode failures, including a timeout and a host refusal, keep their cause.
expect {
	failures = [1, 2, 3, 4, 5, 6, 7].map(|code| read_decoded_image(Answered({ tag: 43, payload: [code], handles: [] })).is_ok())
	reasons = [5, 6, 7].map(
		|code| match read_decoded_image(Answered({ tag: 43, payload: [code], handles: [] })) {
			Err(Unavailable) => 5
			Err(TimedOut) => 6
			Err(Refused) => 7
			_ => 0
		},
	)
	failures == List.repeat(Bool.False, 7) and reasons == [5, 6, 7]
}

padding_edges : Ui.Padding -> { top : U32, right : U32, bottom : U32, left : U32 }
padding_edges = |padding| match padding {
	Uniform(all) => { top: all, right: all, bottom: all, left: all }
	Axes({ x, y }) => { top: y, right: x, bottom: y, left: x }
	Edges(edges) => edges
}

padding_word : Ui.Padding -> Str
padding_word = |padding| {
	{ top, right, bottom, left } = padding_edges(padding)
	if top == right and right == bottom and bottom == left {
		top.to_str()
	} else {
		"${top.to_str()},${right.to_str()},${bottom.to_str()},${left.to_str()}"
	}
}

size_spec_word : Ui.SizeSpec -> Str
size_spec_word = |spec| match spec {
	Natural => "natural"
	Fixed(dip) => dip.to_str()
	Fill => "fill"
}

control_height_word : Ui.ControlHeight -> Str
control_height_word = |height| match height {
	AutoRows => "auto"
	Fixed(dip) => dip.to_str()
	Fill => "fill"
}

stack_align_word : Ui.StackAlign -> Str
stack_align_word = |align| match align {
	Start => "start"
	Center => "center"
	End => "end"
	Stretch => "stretch"
}

stack_justify_word : Ui.StackJustify -> Str
stack_justify_word = |justify| match justify {
	Start => "start"
	Center => "center"
	End => "end"
	SpaceBetween => "space-between"
}

divider_orientation_word : Ui.DividerOrientation -> Str
divider_orientation_word = |orientation| match orientation {
	Horizontal => "horizontal"
	Vertical => "vertical"
}

scroll_axis_word : Ui.ScrollAxis -> Str
scroll_axis_word = |axis| match axis {
	Vertical => "vertical"
	Horizontal => "horizontal"
	Both => "both"
}

grid_columns_word : Ui.GridColumns -> Str
grid_columns_word = |columns| match columns {
	FixedColumns(count) => "fixed:${count.max(1).to_str()}"
	AutoFill({ min_width }) => "auto-fill:${min_width.max(1).to_str()}"
}

split_orientation_word : Ui.SplitOrientation -> Str
split_orientation_word = |orientation| match orientation {
	Horizontal => "horizontal"
	Vertical => "vertical"
}

panel_surface_word : Ui.PanelSurface -> Str
panel_surface_word = |surface| match surface {
	Inset => "inset"
	Elevated => "elevated"
	AccentTint => "accent-tint"
	Transparent => "transparent"
	ShaderSurface(_) => "shader"
}

panel_border_word : Ui.PanelBorder -> Str
panel_border_word = |border| match border {
	NoBorder => "none"
	Subtle => "subtle"
	Outline => "outline"
}

shader_width_word : Ui.Width -> Str
shader_width_word = |width| match width {
	Fixed(dip) => dip.to_str()
	Fill => "fill"
}

## Panel surfaces, borders, stack alignment and shader widths encode their wire tokens.
expect {
	all_surfaces : List(Ui.PanelSurface)
	all_surfaces = [Inset, Elevated, AccentTint, Transparent, ShaderSurface({ shader: "hero.cso" })]
	surfaces = all_surfaces.map(panel_surface_word)
	borders = [NoBorder, Subtle, Outline].map(panel_border_word)
	aligns = [Start, Center, End, Stretch].map(stack_align_word)
	widths = [shader_width_word(300), shader_width_word(Fixed(264)), shader_width_word(Fill)]
	surfaces == ["inset", "elevated", "accent-tint", "transparent", "shader"]
		and borders == ["none", "subtle", "outline"]
		and aligns == ["start", "center", "end", "stretch"]
		and widths == ["300", "264", "fill"]
}

## Padding encodes uniform numerals, axis pairs, and per-edge values, with canonical equality.
expect {
	numeral : Ui.Padding
	numeral = 16
	same_axes : Ui.Padding
	same_axes = Axes({ x: 16, y: 16 })
	asym_axes : Ui.Padding
	asym_axes = Axes({ x: 20, y: 8 })
	edges : Ui.Padding
	edges = Edges({ top: 4, right: 8, bottom: 12, left: 16 })
	numeral == Uniform(16)
		and numeral == same_axes
		and padding_word(numeral) == "16"
		and padding_word(same_axes) == "16"
		and padding_word(asym_axes) == "8,20,8,20"
		and padding_word(edges) == "4,8,12,16"
}

## Stack justification, sizing specs, scroll axes, grid tracks, divider and split orientations encode cleanly.
expect {
	justifies = [Start, Center, End, SpaceBetween].map(stack_justify_word)
	sizes = [Natural, Fixed(240), Fill].map(size_spec_word)
	heights = [AutoRows, Fixed(320), Fill].map(control_height_word)
	axes = [Vertical, Horizontal, Both].map(scroll_axis_word)
	grids = [FixedColumns(3), FixedColumns(0), AutoFill({ min_width: 220 }), AutoFill({ min_width: 0 })].map(grid_columns_word)
	dividers = [Horizontal, Vertical].map(divider_orientation_word)
	splits = [Horizontal, Vertical].map(split_orientation_word)
	justifies == ["start", "center", "end", "space-between"]
		and sizes == ["natural", "240", "fill"]
		and heights == ["auto", "320", "fill"]
		and axes == ["vertical", "horizontal", "both"]
		and grids == ["fixed:3", "fixed:1", "auto-fill:220", "auto-fill:1"]
		and dividers == ["horizontal", "vertical"]
		and splits == ["horizontal", "vertical"]
}

## New layout containers and backwards-compatible padding/sizing props type-check together.
expect {
	_ = Engine.state(
		{},
		|local| {
			on_select = local.set_value(|_, _| {})
			sidebar = Ui.panel(
				{ width: Fixed(240), min_width: 180, max_width: 360, height: Fill, min_height: 120, padding: Axes({ x: 12, y: 16 }) },
				Ui.scroll_view(
					{ axis: Vertical, padding: 8 },
					Ui.vstack(
						{ padding: 12, justify: SpaceBetween },
						[
							Ui.text(Engine.const("Nav")),
							Ui.divider({}),
							Ui.list_box({ label: Engine.const("Items"), selected: Engine.const(NoSelection), on_select, height: Fill }, Ui.options([])),
						],
					),
				),
			)
			main = Ui.vstack(
				{ padding: Edges({ top: 8, right: 12, bottom: 8, left: 12 }) },
				[
					Ui.wrap({ spacing_x: 6, spacing_y: 6, padding: 4 }, [Ui.text(Engine.const("Tag 1")), Ui.divider({ orientation: Vertical }), Ui.text(Engine.const("Tag 2"))]),
					Ui.grid({ columns: AutoFill({ min_width: 180 }), column_gap: 12, row_gap: 12, padding: 8 }, [Ui.panel({}, Ui.text(Engine.const("Card")))]),
					Ui.flex(1, Ui.text_area(Engine.const("Draft"), { label: Engine.const("Notes"), height: Fill })),
				],
			)
			Ui.split_pane({ orientation: Horizontal, initial_primary: 240, min_primary: 160, min_secondary: 200, height: Fill }, sidebar, main)
		},
	)
	Bool.True
}

bool_word : Bool -> Str
bool_word = |value| if (value) "true" else "false"

## One value per item, built into a new list. The platform uses this
## instead of `List.map` wherever it builds elements, radios or tabs: with Roc nightly-2026-11-26-890d6c8's
## LLVM backend and lambda-set specialization (`--opt=speed`, and `size`
## with `--specialize=yes`), `List.map` over a uniquely owned list of
## `Radio` (160 bytes) to `Elem` (240 bytes) takes the in-place reuse path,
## so the third element is written past the list's allocation and the app
## dies at mount with a heap corruption. The fold never reuses the input.
fresh_map : List(item), (item -> out) -> List(out)
fresh_map = |items, make| items.fold(List.with_capacity(items.len()), |built, item| built.append(make(item)))

fluent_list_column : Ui.Column -> FluentCollections.Column
fluent_list_column = |column| FluentCollections.Column.{
	key: column.key,
	heading: column.heading,
	width: column.width,
	align: column.align,
	numerals: column.numerals,
}

fluent_grid_column : Ui.Column, Bool -> FluentDataGrid.GridColumn
fluent_grid_column = |column, sortable| FluentDataGrid.GridColumn.{
	key: column.key,
	heading: column.heading,
	width: column.width,
	align: column.align,
	numerals: column.numerals,
	sortable,
}

fluent_selection : Ui.Selection -> FluentControls.Selection
fluent_selection = |selection| match selection {
	NoSelection => NoSelection
	Selected(key) => Selected(key)
}

ui_selection : FluentControls.Selection -> Ui.Selection
ui_selection = |selection| match selection {
	NoSelection => NoSelection
	Selected(key) => Selected(key)
}

## A nested tree literal as flat nodes, each branch before its children.
## A tree node element; `icon` is the command icon's wire value.
tree_node_element : Signal(ctx, Str), Signal(ctx, Str), Signal(ctx, [Root, ChildOf(Str)]), Signal(ctx, Bool), Signal(ctx, Str) -> Elem(ctx)
tree_node_element = |label, key, parent, expanded, icon|
	Engine.element(
		"ui-tree-node",
		[
			Engine.attr_s("key", key),
			Engine.attr_s("label", label),
			Engine.attr_s(
				"parent",
				parent.map(
					|value| match value {
						Root => ""
						ChildOf(owner) => "1${owner}"
					},
				),
			),
			Engine.attr_s("expanded", expanded.map(bool_word)),
			Engine.attr_s("command-icon", icon),
		],
		[],
	)

flatten_tree : List(Ui.TreeLiteral), [Root, ChildOf(Str)] -> List(Ui.TreeNode)
flatten_tree = |items, parent|
	items.join_map(
		|item| match item {
			Leaf(key, label) => [Ui.TreeNode.{ key, label, parent, icon: NoIcon }]
			Branch(key, label, children) => [Ui.TreeNode.{ key, label, parent, icon: NoIcon }].concat(flatten_tree(children, ChildOf(key)))
		},
	)

## The sort attribute: empty, or the direction's sign before the column key.
sort_word : Ui.ColumnSort -> Str
sort_word = |sort| match sort {
	Unsorted => ""
	Ascending(key) => "+${key}"
	Descending(key) => "-${key}"
}

expect sort_word(Descending("size")) == "-size"
expect flatten_tree([Branch("docs", "Docs", [Leaf("a", "A"), Branch("b", "B", [Leaf("c", "C")])]), Leaf("d", "D")], Root).map(|node| (node.key, node.parent)) == [("docs", Root), ("a", ChildOf("docs")), ("b", ChildOf("docs")), ("c", ChildOf("b")), ("d", Root)]

## Literal tree nodes have no icon.
expect flatten_tree([Branch("docs", "Docs", [Leaf("a", "A")])], Root).map(|node| command_icon_path(node.icon)) == ["", ""]

## Tree nodes accept a defaulted or explicit glyph or asset icon.
expect {
	_ = Engine.state(
		{},
		|local| {
			on_select = local.set_value(|_, _| {})
			on_expand = local.set_value(|_, _| {})
			plain = Ui.tree_node(Engine.const("Notes"), { key: Engine.const("notes"), parent: Engine.const(Root) })
			glyph = Ui.tree_node(
				Engine.const("Documents"),
				{
					key: Engine.const("docs"),
					parent: Engine.const(Root),
					expanded: Engine.const(Bool.True),
					icon: Engine.const(IconGlyph(Folder)),
				},
			)
			asset = Ui.tree_node(
				Engine.const("CV.docx"),
				{ key: Engine.const("cv"), parent: Engine.const(ChildOf("docs")), icon: Engine.const(IconAsset("doc.ico")) },
			)
			listed = Ui.tree_nodes(
				Engine.const([Ui.TreeNode.{ key: "a", label: "A", parent: Root, icon: IconGlyph(File) }]),
				Engine.const(Set.empty()),
			)
			Ui.vstack(
				{},
				[plain, glyph, asset, listed].map(
					|nodes| Ui.tree_view({ label: Engine.const("Files"), selected: Engine.const(NoSelection), on_select, on_expand }, nodes),
				),
			)
		},
	)
	Bool.True
}

column_width_word : Ui.ColumnWidth -> Str
column_width_word = |width| match width {
	Auto => "auto"
	Fixed(dip) => dip.to_str()
	Fill => "fill"
	Weighted(weight) => "fill:${weight.max(1).to_str()}"
}

density_word : Ui.RowDensity -> Str
density_word = |density| match density {
	Compact => "compact"
	Standard => "standard"
	Comfortable => "comfortable"
}

semantic_tone_word : Ui.SemanticTone -> Str
semantic_tone_word = |tone| match tone {
	Primary => "primary"
	Secondary => "secondary"
	Accent => "accent"
	Positive => "positive"
	Warning => "warning"
	Critical => "critical"
}

cell_presentation_word : Ui.CellPresentation -> Str
cell_presentation_word = |presentation| match presentation {
	Plain => "plain"
	Pill => "pill"
	Heat1 => "heat-1"
	Heat2 => "heat-2"
	Heat3 => "heat-3"
	Heat4 => "heat-4"
	Heat5 => "heat-5"
	Heat6 => "heat-6"
}

## Column width attributes encode Auto, Fixed DIP, Fill, and Weighted (clamping zero weight to 1).
expect {
	actual = [
		column_width_word(Auto),
		column_width_word(Fixed(120)),
		column_width_word(Fill),
		column_width_word(Weighted(3)),
		column_width_word(Weighted(0)),
	]
	actual == ["auto", "120", "fill", "fill:3", "fill:1"]
}

## Row density attributes encode Compact, Standard, and Comfortable.
expect [density_word(Compact), density_word(Standard), density_word(Comfortable)] == ["compact", "standard", "comfortable"]

## Cell semantic tones and presentations encode their host attribute words.
expect {
	tones = [
		semantic_tone_word(Primary),
		semantic_tone_word(Secondary),
		semantic_tone_word(Accent),
		semantic_tone_word(Positive),
		semantic_tone_word(Warning),
		semantic_tone_word(Critical),
	]
	presentations = [
		cell_presentation_word(Plain),
		cell_presentation_word(Pill),
		cell_presentation_word(Heat1),
		cell_presentation_word(Heat2),
		cell_presentation_word(Heat3),
		cell_presentation_word(Heat4),
		cell_presentation_word(Heat5),
		cell_presentation_word(Heat6),
	]
	tones == ["primary", "secondary", "accent", "positive", "warning", "critical"]
		and presentations == ["plain", "pill", "heat-1", "heat-2", "heat-3", "heat-4", "heat-5", "heat-6"]
}

align_word : [Start, Center, End] -> Str
align_word = |align| match align {
	Start => "start"
	Center => "center"
	End => "end"
}

numerals_word : [Proportional, Tabular] -> Str
numerals_word = |numerals| match numerals {
	Proportional => "proportional"
	Tabular => "tabular"
}

two_digits : U8 -> Str
two_digits = |n| if (n < 10) "0${n.to_str()}" else n.to_str()

fluent_date_limit : Ui.DateLimit -> FluentPickers.DateLimit
fluent_date_limit = |limit| match limit {
	NoLimit => NoLimit
	Limit(date) =>
		match FluentPickers.CivilDate.from_parts(date.parts()) {
			Ok(converted) => Limit(converted)
			Err(_) => NoLimit
		}
}

fluent_date_selection : Ui.DateSelection -> FluentPickers.DateSelection
fluent_date_selection = |selection| match selection {
	NoDate => NoDate
	Date(date) =>
		match FluentPickers.CivilDate.from_parts(date.parts()) {
			Ok(converted) => Date(converted)
			Err(_) => NoDate
		}
}

ui_date_selection : FluentPickers.DateSelection -> Ui.DateSelection
ui_date_selection = |selection| match selection {
	NoDate => NoDate
	Date(date) =>
		match Ui.CivilDate.from_parts(date.parts()) {
			Ok(converted) => Date(converted)
			Err(_) => NoDate
		}
}

fluent_time_selection : Ui.TimeSelection -> FluentPickers.TimeSelection
fluent_time_selection = |selection| match selection {
	NoTime => NoTime
	Time(time) =>
		match FluentPickers.CivilTime.from_parts(time.parts()) {
			Ok(converted) => Time(converted)
			Err(_) => NoTime
		}
}

ui_time_selection : FluentPickers.TimeSelection -> Ui.TimeSelection
ui_time_selection = |selection| match selection {
	NoTime => NoTime
	Time(time) =>
		match Ui.CivilTime.from_parts(time.parts()) {
			Ok(converted) => Time(converted)
			Err(_) => NoTime
		}
}

expect Ui.CivilDate.from_parts({ year: 1752, month: 12, day: 31 }) == Err(YearOutOfRange)
expect Ui.CivilDate.from_parts({ year: 10000, month: 1, day: 1 }) == Err(YearOutOfRange)
expect Ui.CivilDate.from_parts({ year: 2026, month: 4, day: 31 }) == Err(InvalidCalendarDate)
expect {
	d = Ui.CivilDate.from_parts({ year: 2000, month: 2, day: 29 })
	match d {
		Ok(date) => ui_date_selection(fluent_date_selection(Date(date))) == Date(date) and date.to_iso() == "2000-02-29"
		Err(_) => Bool.False
	}
}
expect ui_date_selection(fluent_date_selection(NoDate)) == NoDate
expect {
	t = Ui.CivilTime.from_parts({ hour: 23, minute: 59 })
	match t {
		Ok(time) => ui_time_selection(fluent_time_selection(Time(time))) == Time(time) and time.to_iso() == "23:59"
		Err(_) => Bool.False
	}
}
expect ui_time_selection(fluent_time_selection(NoTime)) == NoTime

input_mode_word : [PlainText, Password] -> Str
input_mode_word = |mode| match mode {
	PlainText => "plain"
	Password => "password"
}

feedback_text : Ui.Feedback -> Str
feedback_text = |feedback| match feedback {
	Clear => ""
	Invalid(message) => message
}

## Text field input modes map to the wire words expected by the Windows host.
expect input_mode_word(PlainText) == "plain"

## Password mode encodes as "password" so the host enables ES_PASSWORD masking.
expect input_mode_word(Password) == "password"

## Clear feedback encodes as an empty string and Invalid preserves its error message.
expect feedback_text(Clear) == "" and feedback_text(Invalid("Required")) == "Required"

grid_paste_from_payload : Str -> Try(Ui.GridPaste, Ui.GridPasteError)
grid_paste_from_payload = |payload| match payload.split_on("\u(0000)") {
	["unavailable"] => Err(Unavailable)
	["oversized"] => Err(TooLarge)
	[first_row, selected_rows, selected_columns, available_rows, available_columns, .. as fields] => {
		row = U64.from_str(first_row) ? |_| Malformed
		selected_height = U64.from_str(selected_rows) ? |_| Malformed
		selected_width = U64.from_str(selected_columns) ? |_| Malformed
		height = U64.from_str(available_rows) ? |_| Malformed
		width = U64.from_str(available_columns) ? |_| Malformed
		if (row == 0 or height > 64 or width > 32 or fields.len() != width + 2) return Err(Malformed)
		columns = fields.take_first(width)
		mask_text = fields.get(width) ? |_| Malformed
		raw = fields.get(width + 1) ? |_| Malformed
		if (raw.to_utf8().len() > 98_304) return Err(TooLarge)
		normalize = raw.replace_each("\r\n", "\n").replace_each("\r", "\n")
		values = normalize.drop_suffix("\n").split_on("\n").map(|line| line.split_on("\t"))
		actual_height = values.len()
		actual_width = values.get(0).map_ok(List.len) ?? 0
		if (actual_height == 0 or actual_width == 0 or values.any(|line| line.len() != actual_width)) return Err(Malformed)
		if (actual_height > 64 or actual_width > 32) return Err(TooLarge)
		if ((selected_height > 1 or selected_width > 1) and (actual_height != selected_height or actual_width != selected_width)) return Err(SelectionMismatch)
		if (actual_height > height or actual_width > width) return Err(OutsideGrid)
		mask = mask_text.to_utf8()
		if (mask.len() != width * height) return Err(Malformed)
		for r in (0.U64).until(actual_height) {
			for c in (0.U64).until(actual_width) {
				editable = mask.get(r * width + c) ? |_| Malformed
				if (editable != 49) return Err(ReadOnlyCell)
			}
		}
		Ok({ first_row: row, columns: columns.take_first(actual_width), rows: values })
	}
	_ => Err(Malformed)
}

fluent_feedback : Ui.Feedback -> FluentControls.Feedback
fluent_feedback = |feedback| match feedback {
	Clear => Clear
	Invalid(message) => Invalid(message)
}

fluent_progress : Ui.Progress -> FluentControls.Progress
fluent_progress = |state| match state {
	Idle => Idle
	Indeterminate => Indeterminate
	Determinate(counts) => Determinate(counts)
}

progress_word : Ui.Progress -> Str
progress_word = |state|
	match state {
		Idle => "idle"
		Indeterminate => "indeterminate"
		Determinate({ total: 0, .. }) => "idle"
		Determinate({ completed, total }) => "${completed.min(total).to_str()}/${total.to_str()}"
	}

## Encode `scheme;accent;palette;caption` (with optional `;font` and optional
## `;border;corners`) for the host. Each field is `system` or a value:
## `light`/`dark`, `r,g,b`, six `/`-separated colors (light window, surface,
## text, then dark), `accent`/`r,g,b`, `packaged|face|family|asset`,
## `system`/`accent`/`none`/`r,g,b`, and `system`/`rounded`/`small-rounded`/`square`.
appearance_word : Ui.AppearanceProps -> Str
appearance_word = |appearance| {
	scheme = match appearance.scheme {
		FollowSystem => "system"
		Light => "light"
		Dark => "dark"
	}
	accent = match appearance.accent {
		SystemAccent => "system"
		CustomAccent(rgb) => rgb_word(rgb)
	}
	palette = match appearance.palette {
		SystemPalette => "system"
		CustomPalette({ light, dark }) => Str.join_with([light.window, light.surface, light.text, dark.window, dark.surface, dark.text].map(rgb_word), "/")
	}
	caption = match appearance.caption {
		SystemCaption => "system"
		AccentCaption => "accent"
		CustomCaption(rgb) => rgb_word(rgb)
	}
	font = match appearance.font {
		SystemFont => "system"
		PackagedFont(props) => "packaged|${face_word(props.face)}|${escape_appearance_part(props.family)}|${escape_appearance_part(props.asset)}"
	}
	border = match appearance.border {
		SystemBorder => "system"
		AccentBorder => "accent"
		CustomBorder(rgb) => rgb_word(rgb)
		NoBorder => "none"
	}
	corners = match appearance.corners {
		SystemCorners => "system"
		Rounded => "rounded"
		SmallRounded => "small-rounded"
		Square => "square"
	}
	base = "${scheme};${accent};${palette};${caption}"
	if border != "system" or corners != "system" {
		"${base};${font};${border};${corners}"
	} else if font != "system" {
		"${base};${font}"
	} else {
		base
	}
}

## Encode a backdrop as `solid`, `mica`, `mica-alt`, `acrylic`, or
## `shader`, the asset path and the shader parameter lines, each on its
## own line. The appearance word leaves it out, so a parameter change
## bakes again without restyling the window.
backdrop_word : Ui.Backdrop -> Str
backdrop_word = |backdrop| match backdrop {
	Solid => "solid"
	Mica => "mica"
	MicaAlt => "mica-alt"
	Acrylic => "acrylic"
	ShaderBackdrop(props) =>
		if props.parameters.is_empty() {
			"shader\n${props.shader}"
		} else {
			"shader\n${props.shader}\n${shader_parameters(props.parameters)}"
		}
}

button_emphasis_word : Ui.ButtonEmphasis -> Str
button_emphasis_word = IconInternal.button_emphasis_wire

face_word : [Regular, Bold, Italic, BoldItalic] -> Str
face_word = |face| match face {
	Regular => "regular"
	Bold => "bold"
	Italic => "italic"
	BoldItalic => "bold-italic"
}

escape_appearance_part : Str -> Str
escape_appearance_part = |text|
	text
		.replace_each("%", "%25")
		.replace_each(";", "%3B")
		.replace_each("|", "%7C")

rgb_word : Ui.Rgb -> Str
rgb_word = |rgb| "${rgb.red.to_str()},${rgb.green.to_str()},${rgb.blue.to_str()}"

## Default appearance encodes to four system fields without a font segment.
expect appearance_word({}) == "system;system;system;system"

## Backdrops encode separately from the appearance word, with shader parameters on their own lines.
expect {
	materials = [Solid, Mica, MicaAlt, Acrylic].map(backdrop_word)
	bare = backdrop_word(ShaderBackdrop({ shader: "glow.cso" }))
	tuned = backdrop_word(ShaderBackdrop({ shader: "glow.cso", parameters: [{ name: "hue", value: 0.5 }, { name: "strength", value: 2 }] }))
	materials == ["solid", "mica", "mica-alt", "acrylic"]
		and bare == "shader\nglow.cso"
		and tuned == "shader\nglow.cso\nhue=0.5\nstrength=2"
		and appearance_word({ backdrop: Mica }) == "system;system;system;system"
}

## Custom dark scheme, accent, and accent caption encode to four fields.
expect appearance_word({ scheme: Dark, accent: CustomAccent({ red: 1, green: 2, blue: 3 }), caption: AccentCaption }) == "dark;1,2,3;system;accent"

## Custom light/dark palette tokens and custom caption encode cleanly.
expect {
	tokens = |n| { window: { red: n, green: n, blue: n }, surface: { red: n, green: 0, blue: 0 }, text: { red: 0, green: 0, blue: n } }
	word = appearance_word({ scheme: Light, palette: CustomPalette({ light: tokens(9), dark: tokens(8) }), caption: CustomCaption({ red: 4, green: 5, blue: 6 }) })
	word == "light;system;9,9,9/9,0,0/0,0,9/8,8,8/8,0,0/0,0,8;4,5,6"
}

## Packaged appearance fonts append a fifth segment with percent-escaped family and asset.
expect {
	plain = appearance_word({
		scheme: Dark,
		font: PackagedFont({ asset: "fonts/App-Regular.ttf", family: "App Sans" }),
	})
	escaped = appearance_word({
		font: PackagedFont({
			asset: "fonts/100%|semi;bold.ttf",
			family: "A|B;C%D",
			face: BoldItalic,
		}),
	})
	plain == "dark;system;system;system;packaged|regular|App Sans|fonts/App-Regular.ttf"
		and escaped == "system;system;system;system;packaged|bold-italic|A%7CB%3BC%25D|fonts/100%25%7Csemi%3Bbold.ttf"
}

## Button emphasis maps Standard, Accent, Subtle, and Critical to wire words.
expect [Standard, Accent, Subtle, Critical].map(button_emphasis_word) == ["standard", "accent", "subtle", "critical"]

## Appearance border and corners append sixth and seventh segments while keeping defaults at four or five segments.
expect {
	accent_rounded = appearance_word({
		scheme: Dark,
		border: AccentBorder,
		corners: Rounded,
	})
	custom_small = appearance_word({
		font: PackagedFont({ asset: "fonts/App.otf", family: "App Sans" }),
		border: CustomBorder({ red: 12, green: 34, blue: 56 }),
		corners: SmallRounded,
	})
	none_square = appearance_word({
		border: NoBorder,
		corners: Square,
	})
	accent_rounded == "dark;system;system;system;system;accent;rounded"
		and custom_small == "system;system;system;system;packaged|regular|App Sans|fonts/App.otf;12,34,56;small-rounded"
		and none_square == "system;system;system;system;system;none;square"
}

## Semantic vector glyphs encode to standard Segoe Fluent Icons codepoints and CommandIcon keeps ICO paths compatible.
expect {
	glyphs : List(Ui.Glyph)
	glyphs = [
		Add,
		Back,
		Calendar,
		Check,
		ChevronDown,
		ChevronRight,
		ChevronUp,
		Close,
		Copy,
		Delete,
		Download,
		Edit,
		Error,
		Eye,
		File,
		Filter,
		Folder,
		Forward,
		Home,
		Info,
		Link,
		Lock,
		Mail,
		Menu,
		More,
		Refresh,
		Save,
		Search,
		Settings,
		Star,
		Upload,
		Warning,
		Codepoint(0xE909),
	]
	encoded = glyphs.map(IconInternal.glyph_code_hex)
	expected = [
		"E710",
		"E72B",
		"E787",
		"E73E",
		"E70D",
		"E76C",
		"E70E",
		"E711",
		"E8C8",
		"E74D",
		"E896",
		"E70F",
		"E783",
		"E890",
		"E8A5",
		"E71C",
		"E8B7",
		"E72A",
		"E80F",
		"E946",
		"E71B",
		"E72E",
		"E715",
		"E700",
		"E712",
		"E72C",
		"E74E",
		"E721",
		"E713",
		"E734",
		"E898",
		"E7BA",
		"E909",
	]
	icons = [NoIcon, IconAsset("save.ico"), IconGlyph(Save), IconGlyph(Codepoint(0xE710))].map(command_icon_path)
	encoded == expected and icons == ["", "save.ico", "glyph:E74E", "glyph:E710"]
}

## Column alignment and numeral modes encode their wire tokens cleanly.
expect [Start, Center, End].map(align_word) == ["start", "center", "end"]
	and [Proportional, Tabular].map(numerals_word) == ["proportional", "tabular"]

## Ui.icon, Critical buttons, typography roles, tabular columns, semantic progress tones, and framed dialogs construct cleanly.
expect {
	_ = Engine.state(
		{},
		|local| {
			on_press = local.set_value(|_, _| {})
			on_close = local.set_value(|_, _| {})
			on_select = local.set_value(|_, _| {})
			icon_default = Ui.icon({ glyph: Engine.const(Settings) })
			icon_custom = Ui.icon({
				glyph: Engine.const(Warning),
				size: 24,
				tone: Engine.const(Warning),
				description: Described({ label: Engine.const("Warning") }),
			})
			danger = Ui.button(
				Engine.const("Delete"),
				{
					on_press,
					emphasis: Critical,
					icon: Engine.const(IconGlyph(Delete)),
				},
			)
			strong = Ui.text_with(Engine.const("Section"), { style: BodyStrong })
			subtitle = Ui.text_with(Engine.const("Overview"), { style: Subtitle })
			price = Ui.text_with(Engine.const("$1,234.50"), { align: End, numerals: Tabular })
			bar = Ui.progress_bar(
				Engine.const(Determinate({ completed: 3, total: 4 })),
				{ label: Engine.const("Upload"), tone: Engine.const(Positive) },
			)
			ring = Ui.progress_ring(Engine.const(Indeterminate), { label: Engine.const("Syncing"), size: 16 })
			table = Ui.list_view(
				{
					label: Engine.const("Ledger"),
					columns: [
						{ key: "name", heading: "Item", width: Fill },
						{ key: "status", heading: "Status", align: Center },
						{ key: "total", heading: "Total", align: End, numerals: Tabular },
					],
					selected: Engine.const(NoSelection),
					on_select,
				},
				[],
			)
			dlg_plain = Ui.dialog(
				{ title: Engine.const("Plain"), open: Engine.const(Bool.False), on_close_request: on_close },
				Ui.text(Engine.const("Body")),
			)
			dlg_framed = Ui.dialog(
				{
					title: Engine.const("Delete file?"),
					subtitle: Engine.const("This action cannot be undone."),
					open: Engine.const(Bool.False),
					on_close_request: on_close,
					footer: Footer(Ui.hstack({ spacing: 8 }, [Ui.spacer(), danger])),
				},
				Ui.text(Engine.const("Confirm deletion.")),
			)
			Ui.vstack({}, [icon_default, icon_custom, strong, subtitle, price, bar, ring, table, dlg_plain, dlg_framed])
		},
	)
	Bool.True
}

## Button, copy_button, and file_button accept defaulted props and explicit emphasis, icon, and enabled options.
expect {
	_ = Engine.state(
		{},
		|local| {
			on_press = local.set_value(|_, _| {})
			on_result = local.set_value(|_, _| {})
			on_files = local.set_value(|_, _| {})
			standard = Ui.button(Engine.const("Save"), { on_press: on_press })
			subtle = Ui.button(Engine.const("Cancel"), { on_press, emphasis: Subtle })
			copy = Ui.copy_button(
				Engine.const("Copy"),
				{
					text: Engine.const("value"),
					on_result,
					icon: Engine.const(IconAsset("copy.ico")),
					emphasis: Accent,
				},
			)
			file_default = Ui.file_button(Engine.const("Open"), { on_files: on_files })
			file_styled = Ui.file_button(
				Engine.const("Browse"),
				{
					on_files,
					enabled: Engine.const(Bool.False),
					icon: Engine.const(IconAsset("open.ico")),
					emphasis: Subtle,
				},
			)
			Ui.vstack({}, [standard, subtle, copy, file_default, file_styled])
		},
	)
	Bool.True
}

label_visibility_word : Ui.LabelVisibility -> Str
label_visibility_word = |visibility| match visibility {
	Visible => "visible"
	AccessibleOnly => "accessible-only"
}

tab_badge_word : Ui.TabBadge -> Str
tab_badge_word = |badge| match badge {
	NoBadge => ""
	Badge(text) => text
}

tab_style_word : Ui.TabStyle -> Str
tab_style_word = |style| match style {
	Underline => "underline"
	Segmented => "segmented"
}

drop_style_word : Ui.DropTargetStyle -> Str
drop_style_word = |style| match style {
	DropZone => "drop-zone"
	Borderless => "borderless"
}

## Label visibility encodes Visible and AccessibleOnly to wire attribute strings.
expect label_visibility_word(Visible) == "visible" and label_visibility_word(AccessibleOnly) == "accessible-only"

## Tab badges encode NoBadge as empty text and Badge as its display string.
expect tab_badge_word(NoBadge) == "" and tab_badge_word(Badge("12")) == "12"

## Tab styles encode Underline and Segmented for the native tab painter.
expect tab_style_word(Underline) == "underline" and tab_style_word(Segmented) == "segmented"

## Drop target styles encode DropZone and Borderless for the native drop zone.
expect drop_style_word(DropZone) == "drop-zone" and drop_style_word(Borderless) == "borderless"
command_icon_path : Ui.CommandIcon -> Str
command_icon_path = IconInternal.command_icon_wire

window_title : Ui.WindowTitle -> Str
window_title = |title| match title {
	AppTitle => "app"
	Title(text) => "text:${text}"
}

close_listener : HandlerOf(ctx, {}) -> Engine.Attr(ctx)
close_listener = |handler| Engine.on("close-request", handler.from_payload_by(Engine.const({}), |_, _| {}))

pointer_handler : [Down, Move, Up, Cancel], [NoHandler, Handle(HandlerOf(ctx, Engine.Pointer))] -> List(Engine.Attr(ctx))
pointer_handler = |phase, binding| match binding {
	NoHandler => []
	Handle(handler) => [Engine.on_pointer(phase, handler)]
}

shader_texture : Ui.ShaderTexture -> Str
shader_texture = |texture| match texture {
	NoTexture => ""
	AssetTexture(path) => "asset:${path}"
	RasterTexture(_) => "raster"
}

shader_raster : Str, Signal(ctx, Ui.ShaderTexture) -> Elem(ctx)
shader_raster = |slot, texture| {
	source = texture.map(
		|value| match value {
			RasterTexture(raster) => RasterImage(raster)
			_ => NoImage
		},
	)
	Ui.with_raster_binding(source, |binding, attachment|
		Engine.element("ui-shader-raster", [Engine.attr("slot", slot), binding], [attachment]))
}

shader_parameters : List(Ui.ShaderParameter) -> Str
shader_parameters = |parameters| Str.join_with(
	parameters.map(
		|parameter| {
			if parameter.name.contains("=") or parameter.name.contains("\n") or parameter.name.contains("\r") {
				"invalid shader parameter"
			} else {
				"${parameter.name}=${parameter.value.to_str()}"
			}
		},
	),
	"\n",
)

fluent_text_props : Ui.TextProps -> FluentLayout.TextProps
fluent_text_props = |props| {
	overflow: props.overflow,
	style: props.style,
	tone: props.tone,
	align: props.align,
	numerals: props.numerals,
	font: match props.font {
		SystemFont => SystemFont
		PackagedFont(f) => PackagedFont({ asset: f.asset, family: f.family, face: f.face })
	},
	width: props.width,
}

encode_file_filters : List(Ui.FileFilter) -> Str
encode_file_filters = |filters| {
	var $lines = []
	for filter in filters {
		label = sanitize_filter_label(filter.label)
		extensions = sanitize_filter_extensions(filter.extensions)
		if !label.is_empty() and !extensions.is_empty() {
			$lines = $lines.append("${label}\t${Str.join_with(extensions, ",")}")
		}
	}
	Str.join_with($lines, "\n")
}

sanitize_filter_label : Str -> Str
sanitize_filter_label = |label|
	label
		.replace_each("\r", " ")
		.replace_each("\n", " ")
		.replace_each("\t", " ")
		.trim()

sanitize_filter_extensions : List(Str) -> List(Str)
sanitize_filter_extensions = |extensions| {
	var $clean = []
	for raw in extensions {
		ext = strip_leading_dots(raw.trim())
		if is_filter_extension(ext) {
			$clean = $clean.append(ext)
		}
	}
	$clean
}

strip_leading_dots : Str -> Str
strip_leading_dots = |text| {
	var $current = text
	while $current.starts_with(".") {
		$current = $current.drop_prefix(".")
	}
	$current
}

is_filter_extension : Str -> Bool
is_filter_extension = |ext|
	!ext.is_empty()
		and ext.to_utf8().all(
			|byte|
				(byte >= 'a' and byte <= 'z')
					or (byte >= 'A' and byte <= 'Z')
					or (byte >= '0' and byte <= '9')
					or byte == '-'
					or byte == '_',
		)

## File filters encode as tab-separated labels and comma-separated extensions, stripping leading dots and control characters.
expect {
	actual = encode_file_filters([
		{ label: "Spreadsheets\t(Excel)\n", extensions: [".xlsx", "xls", ".csv"] },
		{ label: "Data_Files", extensions: ["json-ld", "my_ext"] },
	])
	actual == "Spreadsheets (Excel)\txlsx,xls,csv\nData_Files\tjson-ld,my_ext"
}

## Empty or invalid file filters are omitted from the encoded attribute.
expect {
	actual =
		\\empty-list: ${encode_file_filters([])}
		\\blank-label: ${encode_file_filters([{ label: " \t\n ", extensions: ["csv"] }])}
		\\no-exts: ${encode_file_filters([{ label: "Empty", extensions: [] }])}
		\\bad-exts: ${encode_file_filters([{ label: "Bad", extensions: ["", ".", "*.csv", "a;b", "dir/ext"] }])}
		\\mixed: ${encode_file_filters([{ label: "Valid", extensions: ["*.bad", ".txt", ""] }])}
	expected =
		\\empty-list: 
		\\blank-label: 
		\\no-exts: 
		\\bad-exts: 
		\\mixed: Valid	txt
	actual == expected
}

fluent_menu_item : Ui.MenuItem(ctx) -> FluentOverlays.MenuItem(ctx)
fluent_menu_item = |item| match item {
	MenuSeparator => MenuSeparator
	MenuAction(props) => MenuAction({
		key: props.key,
		label: props.label,
		on_select: props.on_select,
		shortcut: props.shortcut,
		icon: props.icon,
		enabled: props.enabled,
	})
	MenuToggle(props) => MenuToggle({
		key: props.key,
		label: props.label,
		checked: props.checked,
		on_toggle: props.on_toggle,
		shortcut: props.shortcut,
		enabled: props.enabled,
	})
	MenuSubmenu(props) => MenuSubmenu({
		key: props.key,
		label: props.label,
		items: fresh_map(props.items, fluent_menu_item),
		icon: props.icon,
		enabled: props.enabled,
	})
}

info_bar_severity_word : Ui.InfoBarSeverity -> Str
info_bar_severity_word = |severity| match severity {
	Informational => "informational"
	Positive => "positive"
	Warning => "warning"
	Critical => "critical"
}

## InfoBar severities encode their wire attribute words cleanly.
expect [Informational, Positive, Warning, Critical].map(info_bar_severity_word) == ["informational", "positive", "warning", "critical"]

## Tooltips, menus, badges, info bars, links, expanders and search boxes compose cleanly with defaulted and explicit props.
expect {
	_ = Engine.state(
		{ query: "", open: Bool.False },
		|local| {
			on_click = local.set_value(|state, _| state)
			on_unit = local.set_value(|state, _| state)
			on_toggle = local.set_value(|state, open| { ..state, open })
			on_input = local.set_value(|state, query| { ..state, query })
			on_copy = local.set_value(|state, _| state)
			on_files = local.set_value(|state, _| state)
			on_folder = local.set_value(|state, _| state)
			items : List(Ui.MenuItem(_))
			items = [
				MenuAction({
					key: "save",
					label: Engine.const("Save"),
					shortcut: "Ctrl+S",
					on_select: on_unit,
				}),
				MenuSeparator,
				MenuAction({
					key: "wrap",
					label: Engine.const("Word Wrap"),
					checked: Engine.const(Bool.True),
					enabled: Engine.const(Bool.False),
					on_select: on_unit,
				}),
			]
			Ui.vstack(
				{},
				[
					Ui.button(Engine.const("Save"), { on_press: on_click, tooltip: Engine.const("Save document") }),
					Ui.copy_button(Engine.const("Copy"), { text: Engine.const("hi"), on_result: on_copy, tooltip: Engine.const("Copy text") }),
					Ui.file_button(Engine.const("Open"), { on_files, tooltip: Engine.const("Pick file") }),
					Ui.folder_button(Engine.const("Folder"), { on_folder, tooltip: Engine.const("Pick folder") }),
					Ui.toolbar({ label: Engine.const("Actions") }, [Ui.toolbar_button(Engine.const("Run"), { key: "run", on_press: on_click, tooltip: Engine.const("Run task") })]),
					Ui.text_field(local.signal().map(|s| s.query), { label: Engine.const("Name"), on_input, tooltip: Engine.const("Enter name") }),
					Ui.menu_button(Engine.const("Actions"), { emphasis: Accent, tooltip: Engine.const("Open menu") }, items),
					Ui.context_menu(items, Ui.badge(Engine.const("Beta"), { tone: Engine.const(Positive) })),
					Ui.badge(Engine.const("Default"), {}),
					Ui.info_bar({
						severity: Engine.const(Warning),
						title: Engine.const("Update available"),
						message: Engine.const("Restart to apply changes."),
						dismiss: Dismissible(on_unit),
						action: Action({ label: Engine.const("Restart"), on_press: on_click }),
					}),
					Ui.info_bar({ title: Engine.const("Heads up") }),
					Ui.link(Engine.const("Documentation"), { on_press: on_click, tooltip: Engine.const("Open docs") }),
					Ui.expander(
						{
							title: Engine.const("Advanced"),
							subtitle: Engine.const("Proxy and diagnostics"),
							expanded: local.signal().map(|s| s.open),
							on_toggle,
						},
						Ui.text(Engine.const("Details")),
					),
					Ui.search_box(
						local.signal().map(|s| s.query),
						{
							label: Engine.const("Filter"),
							on_input,
							on_submit: Handle(on_input),
						},
					),
					Ui.search_box(local.signal().map(|s| s.query), { label: Engine.const("Quick find"), on_input }),
				],
			)
		},
	)
	Bool.True
}

encode_range_bins : List(U32) -> Str
encode_range_bins = |bins| Str.join_with(bins.map(U32.to_str), ",")

decode_range_value : Str -> Try(Ui.RangeValue, [InvalidRangePayload])
decode_range_value = |payload|
	match payload.split_on(",") {
		[low_text, high_text] => {
			low = I32.from_str(low_text) ? |_| InvalidRangePayload
			high = I32.from_str(high_text) ? |_| InvalidRangePayload
			Ok(Ui.RangeValue.{ low, high })
		}
		_ => Err(InvalidRangePayload)
	}

## Range slider histogram bins serialize as comma-separated unsigned counts.
expect encode_range_bins([]) == ""
	and encode_range_bins([12, 45, 89]) == "12,45,89"
	and encode_range_bins([0, 7]) == "0,7"

## Range slider change payloads parse signed "low,high" pairs and reject malformed text.
expect decode_range_value("10,80") == Ok(Ui.RangeValue.{ low: 10, high: 80 })
	and decode_range_value("-50,25") == Ok(Ui.RangeValue.{ low: -50, high: 25 })
	and decode_range_value("42,42") == Ok(Ui.RangeValue.{ low: 42, high: 42 })
	and decode_range_value("") == Err(InvalidRangePayload)
	and decode_range_value("10") == Err(InvalidRangePayload)
	and decode_range_value("10,20,30") == Err(InvalidRangePayload)
	and decode_range_value("10,abc") == Err(InvalidRangePayload)

## Ui.range_slider composes cleanly with defaulted props and with histogram bins.
expect {
	_ = Engine.state(
		Ui.RangeValue.{ low: 20, high: 80 },
		|local| {
			on_change = local.set_value(|_, next| next)
			plain = Ui.range_slider(local.signal(), { range: { min: 0, max: 100 }, on_change })
			with_bins = Ui.range_slider(
				local.signal(),
				{
					reference: "price-range",
					label: Engine.const("Price"),
					range: { min: 0, max: 500 },
					step: 10,
					bins: Engine.const([4, 18, 42, 31, 9]),
					enabled: Engine.const(Bool.True),
					on_change,
				},
			)
			Ui.vstack({}, [plain, with_bins])
		},
	)
	Bool.True
}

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
				{ viewport: Ui.viewport_rest, selected: NoSelection },
				|local| {
					on_viewport = local.set_value(
						|s, change| match change {
							Ok(current) => { ..s, viewport: current.viewport }
							Err(_) => s
						},
					)
					on_mark = local.set_value(|s, _| s)
					on_select = local.set_value(|s, selection| { ..s, selected: selection })
					palette = Ui.data_viz(Light)
					regions = Ui.geometry_from_svg([{ id: 10, d: "M0 0 L4 0 L4 4 Z" }, { id: 11, d: "M5 5 L9 5 L9 9 Z" }]) ?? Ui.unit_square
					Ui.vstack(
						{},
						[
							Ui.canvas(
								{
									description: Decorative,
									height: Fixed(48),
									world: Engine.const(Ui.world_rect(0.0, 0.0, 3.0, 1.0)),
									fit: Fill,
								},
								[
									{
										key: "spark",
										kind: Lines({ x: Engine.const([0.0, 1.0, 2.0, 3.0]), y: Engine.const([0.2, 0.8, 0.4, 0.9]), runs: Engine.const([4]) }),
										stroke: Same(Engine.const(Color(Ui.data_viz_hue(palette, 0)))),
									},
								],
							),
							Ui.canvas(
								{
									description: Described({ label: Engine.const("Sales by region"), details: Engine.const(Details("Two regions and three sites")) }),
									world: Engine.const(Ui.world_rect(0.0, 0.0, 10.0, 10.0)),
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
										fill_gradient: Engine.const(Gradient(Linear({ angle_deg: 90.0, stops: [{ color: Ui.rgb(255, 255, 255), offset: 0.0 }, { color: Ui.rgba(0, 0, 0, 200), offset: 1.0 }] }))),
									},
									{
										key: "sites",
										kind: Symbols({ symbol: Engine.const(InlineGeometry(Ui.unit_circle)), x: Engine.const([2.0, 5.0, 8.0]), y: Engine.const([2.0, 5.0, 8.0]), size: Same(Engine.const(8.0)) }),
										fill: Same(Engine.const(Color(palette.categorical_3))),
										pick: PickFill,
									},
									{
										key: "names",
										kind: Labels({ x: Engine.const([2.0, 5.0, 8.0]), y: Engine.const([2.0, 5.0, 8.0]), text: Engine.const(["A", "B", "C"]), anchor: Bottom, offset_y: -6.0 }),
										fill: Same(Engine.const(Color(Ui.rgb(32, 32, 32)))),
									},
								],
							),
							Ui.canvas_data_table({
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

ui_mount_wire_bytes : (() -> Elem(Engine.Root)) -> List(U8)
ui_mount_wire_bytes = |view| {
	(_, commands, _) = (EngineHost.driver(EngineHost.program_raw({ max_inflight: 0 }, |_| view())).init)([])
	commands
}

ui_wire_contains : List(U8), Str -> Bool
ui_wire_contains = |haystack, needle_str| {
	needle = needle_str.to_utf8()
	n_len = needle.len()
	h_len = haystack.len()
	if n_len == 0 {
		return Bool.True
	}
	if n_len > h_len {
		return Bool.False
	}
	limit = h_len - n_len
	var $i = 0.U64
	while $i <= limit {
		var $j = 0.U64
		var $matched = Bool.True
		while $j < n_len {
			if haystack.get($i + $j) != needle.get($j) {
				$matched = Bool.False
				break
			}
			$j = $j + 1
		}
		if $matched {
			return Bool.True
		}
		$i = $i + 1
	}
	Bool.False
}

## `Ui.empty` mounts identically to a zero-hole empty text placeholder and works in `Engine.when` false branches.
expect {
	empty_bytes = ui_mount_wire_bytes(|| Ui.empty())
	text_bytes = ui_mount_wire_bytes(|| Engine.text(""))
	when_bytes = ui_mount_wire_bytes(
		|| Engine.when(
			Engine.const(Bool.False),
			|| Ui.text(Engine.const("Hidden")),
			|| Ui.empty(),
		),
	)
	empty_bytes == text_bytes
		and !ui_wire_contains(when_bytes, "Hidden")
}

## `Ui.combo_box` and `Ui.text_field` default to `Fill` (`100%`) and accept `Fixed(240)` (`240` with `shrink = 0`) and `Natural`.
expect {
	cb_fill = ui_mount_wire_bytes(
		|| Engine.state(
			NoSelection,
			|local| Ui.combo_box(
				{
					label: Engine.const("Mode"),
					selected: local.signal(),
					on_select: local.set_value(|_, next| next),
				},
				Ui.options([{ key: "a", label: "Alpha" }]),
			),
		),
	)
	cb_fixed = ui_mount_wire_bytes(
		|| Engine.state(
			NoSelection,
			|local| Ui.combo_box(
				{
					label: Engine.const("Mode"),
					selected: local.signal(),
					on_select: local.set_value(|_, next| next),
					width: Fixed(240),
				},
				Ui.options([{ key: "a", label: "Alpha" }]),
			),
		),
	)
	cb_natural = ui_mount_wire_bytes(
		|| Engine.state(
			NoSelection,
			|local| Ui.combo_box(
				{
					label: Engine.const("Mode"),
					selected: local.signal(),
					on_select: local.set_value(|_, next| next),
					width: Natural,
				},
				Ui.options([{ key: "a", label: "Alpha" }]),
			),
		),
	)
	tf_fill = ui_mount_wire_bytes(
		|| Engine.state(
			"",
			|local| Ui.text_field(
				local.signal(),
				{
					label: Engine.const("Query"),
					on_input: local.set_value(|_, next| next),
				},
			),
		),
	)
	tf_fixed = ui_mount_wire_bytes(
		|| Engine.state(
			"",
			|local| Ui.text_field(
				local.signal(),
				{
					label: Engine.const("Query"),
					on_input: local.set_value(|_, next| next),
					width: Fixed(240),
				},
			),
		),
	)
	tf_natural = ui_mount_wire_bytes(
		|| Engine.state(
			"",
			|local| Ui.text_field(
				local.signal(),
				{
					label: Engine.const("Query"),
					on_input: local.set_value(|_, next| next),
					width: Natural,
				},
			),
		),
	)
	ui_wire_contains(cb_fill, "layout-w")
		and ui_wire_contains(cb_fill, "100%")
		and !ui_wire_contains(cb_fill, "layout-shrink")
		and !ui_wire_contains(cb_fill, "240")
		and ui_wire_contains(cb_fixed, "layout-w")
		and ui_wire_contains(cb_fixed, "240")
		and ui_wire_contains(cb_fixed, "layout-shrink")
		and !ui_wire_contains(cb_fixed, "100%")
		and !ui_wire_contains(cb_natural, "layout-w")
		and !ui_wire_contains(cb_natural, "layout-shrink")
		and ui_wire_contains(tf_fill, "layout-w")
		and ui_wire_contains(tf_fill, "100%")
		and !ui_wire_contains(tf_fill, "240")
		and ui_wire_contains(tf_fixed, "layout-w")
		and ui_wire_contains(tf_fixed, "240")
		and ui_wire_contains(tf_fixed, "layout-shrink")
		and !ui_wire_contains(tf_natural, "240")
}

## `Ui.data_grid` preserves column `numerals: Tabular` and wires `on_column_press` as sortable headers + `"sort"` listener.
expect {
	col : Ui.Column
	col = { key: "total", heading: "Total", width: Fixed(100), align: End, numerals: Tabular }
	mapped_fixed = fluent_grid_column(col, Bool.False)
	mapped_sortable = fluent_grid_column(col, Bool.True)
	sortable_bytes = ui_mount_wire_bytes(
		|| Engine.state(
			Unsorted,
			|local| Ui.data_grid(
				{
					label: Engine.const("Orders"),
					columns: [
						{ key: "sku", heading: "SKU", width: Fill },
						col,
					],
					sort: local.signal(),
					on_column_press: Handle(local.set_value(|_, key| Ascending(key))),
				},
				Ui.empty(),
			),
		),
	)
	fixed_bytes = ui_mount_wire_bytes(
		|| Ui.data_grid(
			{
				label: Engine.const("Orders"),
				columns: [col],
			},
			Ui.empty(),
		),
	)
	mapped_fixed.numerals == Tabular
		and !mapped_fixed.sortable
		and mapped_sortable.numerals == Tabular
		and mapped_sortable.sortable
		and ui_wire_contains(sortable_bytes, "list-numerals")
		and ui_wire_contains(sortable_bytes, "tabular")
		and ui_wire_contains(sortable_bytes, "sortable")
		and ui_wire_contains(sortable_bytes, "sort")
		and ui_wire_contains(fixed_bytes, "fixed")
		and ui_wire_contains(fixed_bytes, "tabular")
}

## `Ui.flyout` and `Ui.tooltip` wrap hosted Fluent 2 overlays cleanly with placement and visibility controls.
expect {
	flyout_open = ui_mount_wire_bytes(
		|| Engine.state(
			Bool.True,
			|local| Ui.flyout({
				trigger: Ui.button(Engine.const("Filter"), { on_press: local.set_value(|open, _| !open) }),
				content: Ui.text(Engine.const("Flyout body")),
				open: local.signal(),
				on_open_change: local.set_value(|_, next| next),
				label: Engine.const("Filter options"),
				placement: BottomStart,
			}),
		),
	)
	flyout_closed = ui_mount_wire_bytes(
		|| Engine.state(
			Bool.False,
			|local| Ui.flyout({
				trigger: Ui.button(Engine.const("Filter"), { on_press: local.set_value(|open, _| !open) }),
				content: Ui.text(Engine.const("Hidden flyout")),
				open: local.signal(),
				on_open_change: local.set_value(|_, next| next),
			}),
		),
	)
	tip_auto = ui_mount_wire_bytes(
		|| Ui.tooltip(
			{
				text: Engine.const("Total revenue YTD"),
				placement: Bottom,
				show_delay_ms: 400,
				reshow_delay_ms: 200,
			},
			Ui.badge(Engine.const("$1.2M"), { tone: Engine.const(Positive) }),
		),
	)
	tip_controlled = ui_mount_wire_bytes(
		|| Ui.tooltip(
			{
				text: Engine.const("Pinned hint"),
				visibility: Controlled(Engine.const(Bool.True)),
			},
			Ui.icon({ glyph: Engine.const(Info) }),
		),
	)
	ui_wire_contains(flyout_open, "flyout-anchor")
		and ui_wire_contains(flyout_open, "overlay-kind")
		and ui_wire_contains(flyout_open, "flyout")
		and ui_wire_contains(flyout_open, "bottom-start")
		and ui_wire_contains(flyout_open, "overlay-dismiss")
		and ui_wire_contains(flyout_open, "Flyout body")
		and !ui_wire_contains(flyout_closed, "Hidden flyout")
		and ui_wire_contains(tip_auto, "tooltip-owner")
		and ui_wire_contains(tip_auto, "Total revenue YTD")
		and ui_wire_contains(tip_auto, "automatic")
		and ui_wire_contains(tip_auto, "400")
		and ui_wire_contains(tip_controlled, "controlled")
		and ui_wire_contains(tip_controlled, "Pinned hint")
}

## `Ui.MenuItem` maps `MenuAction` to action (not toggle), supports item icons, and exposes `MenuToggle` and `MenuSubmenu`.
expect {
	action_only_bytes = ui_mount_wire_bytes(
		|| Engine.state(
			{},
			|local| {
				on_unit = local.set_value(|_, _| {})
				items : List(Ui.MenuItem(_))
				items = [
					MenuAction({
						key: "save",
						label: Engine.const("Save"),
						shortcut: "Ctrl+S",
						icon: IconGlyph(Save),
						on_select: on_unit,
					}),
				]
				FluentOverlays.hosted_menu_surface(
					{ reference: "", open: Engine.const(Bool.True), on_dismiss: on_unit },
					fresh_map(items, fluent_menu_item),
				)
			},
		),
	)
	rich_menu_bytes = ui_mount_wire_bytes(
		|| Engine.state(
			Bool.True,
			|local| {
				on_unit = local.set_value(|s, _| s)
				on_toggle = local.set_value(|_, next| next)
				items : List(Ui.MenuItem(_))
				items = [
					MenuToggle({
						key: "grid",
						label: Engine.const("Show grid"),
						checked: local.signal(),
						on_toggle,
					}),
					MenuSeparator,
					MenuSubmenu({
						key: "export",
						label: Engine.const("Export"),
						icon: IconGlyph(Download),
						items: [
							MenuAction({ key: "csv", label: Engine.const("CSV"), on_select: on_unit }),
						],
					}),
				]
				FluentOverlays.hosted_menu_surface(
					{ reference: "", open: Engine.const(Bool.True), on_dismiss: on_unit },
					fresh_map(items, fluent_menu_item),
				)
			},
		),
	)
	ui_wire_contains(action_only_bytes, "Save")
		and ui_wire_contains(action_only_bytes, "\u(E74E)")
		and !ui_wire_contains(action_only_bytes, "a11y-checked")
		and ui_wire_contains(rich_menu_bytes, "a11y-checked")
		and ui_wire_contains(rich_menu_bytes, "a11y-expanded")
		and ui_wire_contains(rich_menu_bytes, "Export")
		and ui_wire_contains(rich_menu_bytes, "\u(E896)")
}

## `Ui.controlled_split_pane` exposes `SplitValue`, `on_change`, and `SplitCollapse`, and `Ui.list_group` emits `ui-list-group`.
expect {
	split_bytes = ui_mount_wire_bytes(
		|| Engine.state(
			Ui.split_value(Ratio(0.3)),
			|local| Ui.controlled_split_pane(
				{
					value: local.signal(),
					on_change: local.set_value(|_, next| next),
					orientation: Horizontal,
					min_primary: 160,
					min_secondary: 220,
					collapsed: Engine.const(Expanded),
					label: Engine.const("Workspace split"),
				},
				Ui.text(Engine.const("Left pane")),
				Ui.text(Engine.const("Right pane")),
			),
		),
	)
	collapsed_bytes = ui_mount_wire_bytes(
		|| Engine.state(
			Ui.split_value(Primary(240)),
			|local| Ui.controlled_split_pane(
				{
					value: local.signal(),
					on_change: local.set_value(|_, next| next),
					collapsed: Engine.const(FirstCollapsed),
				},
				Ui.text(Engine.const("Hidden left")),
				Ui.text(Engine.const("Visible right")),
			),
		),
	)
	list_group_bytes = ui_mount_wire_bytes(
		|| Engine.state(
			NoSelection,
			|local| Ui.list_view(
				{
					label: Engine.const("Quarters"),
					columns: [{ key: "name", heading: "Name", width: Fill }],
					selected: local.signal(),
					on_select: local.set_value(|_, next| next),
				},
				[
					Ui.list_group(Engine.const("Q1 2026"), { key: Engine.const("q1") }),
					Ui.list_row({ key: Engine.const("r1") }, [Ui.list_cell(Engine.const("Jan"), { column: "name" })]),
				],
			),
		),
	)
	ui_wire_contains(split_bytes, "split-pane")
		and ui_wire_contains(split_bytes, "splitter")
		and ui_wire_contains(split_bytes, "Workspace split")
		and ui_wire_contains(split_bytes, "Left pane")
		and ui_wire_contains(split_bytes, "Right pane")
		and !ui_wire_contains(collapsed_bytes, "Hidden left")
		and ui_wire_contains(collapsed_bytes, "Visible right")
		and ui_wire_contains(list_group_bytes, "ui-list-group")
		and ui_wire_contains(list_group_bytes, "q1")
		and ui_wire_contains(list_group_bytes, "Q1 2026")
}

## Picker constraints, scroll view bounds, canvas size/pointer events, text_field/combo_box LOB props, and collapsed expander compose cleanly.
expect {
	min_date = match Ui.CivilDate.from_parts({ year: 2026, month: 1, day: 1 }) {
		Ok(d) => Limit(d)
		Err(_) => NoLimit
	}
	max_date = match Ui.CivilDate.from_parts({ year: 2026, month: 12, day: 31 }) {
		Ok(d) => Limit(d)
		Err(_) => NoLimit
	}
	today_date = match Ui.CivilDate.from_parts({ year: 2026, month: 6, day: 15 }) {
		Ok(d) => Date(d)
		Err(_) => NoDate
	}
	picker_bytes = ui_mount_wire_bytes(
		|| Engine.state(
			{ date: NoDate, time: NoTime },
			|local| Ui.vstack(
				{},
				[
					Ui.date_field(
						local.signal().map(|s| s.date),
						{
							label: Engine.const("Start date"),
							on_change: local.set_value(|s, date| { ..s, date }),
							min: Engine.const(min_date),
							max: Engine.const(max_date),
							today: Engine.const(today_date),
							placeholder: "Select start",
							reference: "start-date",
						},
					),
					Ui.time_field(
						local.signal().map(|s| s.time),
						{
							label: Engine.const("Start time"),
							on_change: local.set_value(|s, time| { ..s, time }),
							minute_increment: 15,
							use_24_hour: Bool.False,
							placeholder: "9:00 AM",
							reference: "start-time",
						},
					),
				],
			),
		),
	)
	scroll_bytes = ui_mount_wire_bytes(
		|| Ui.scroll_view(
			{ axis: Vertical, height: Natural, min_height: 120, max_height: 480 },
			Ui.text(Engine.const("Scrollable")),
		),
	)
	canvas_bytes = ui_mount_wire_bytes(
		|| Engine.state(
			{ w: 0.U32, hovered: Bool.False },
			|local| Ui.canvas(
				{
					description: Described({ label: Engine.const("Plot") }),
					world: Engine.const(Ui.world_rect(0.0, 0.0, 10.0, 10.0)),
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
	lob_bytes = ui_mount_wire_bytes(
		|| Engine.state(
			{ text: "INV-100", selected: NoSelection },
			|local| Ui.vstack(
				{},
				[
					Ui.text_field(
						local.signal().map(|s| s.text),
						{
							label: Engine.const("Invoice"),
							on_input: local.set_value(|s, text| { ..s, text }),
							read_only: Bool.True,
							reference: "invoice-code",
							on_blur: Handle(local.set_value(|s, _| s)),
							on_focus: Handle(local.set_value(|s, _| s)),
							on_focus_change: Handle(local.set_value(|s, _| s)),
							on_submit: Handle(local.set_value(|s, _| s)),
						},
					),
					Ui.combo_box(
						{
							label: Engine.const("Region"),
							selected: local.signal().map(|s| s.selected),
							on_select: local.set_value(|s, selected| { ..s, selected }),
							placeholder: "Choose region",
							feedback: Engine.const(Invalid("Region required")),
							tooltip: Engine.const("Reporting region"),
							label_visibility: AccessibleOnly,
						},
						Ui.options([{ key: "na", label: "North America" }]),
					),
					Ui.expander(
						{
							title: Engine.const("More"),
							expanded: Engine.const(Bool.False),
							on_toggle: local.set_value(|s, _| s),
						},
						Ui.text(Engine.const("Collapsed body")),
					),
				],
			),
		),
	)
	fluent_date_limit(NoLimit) == NoLimit
		and fluent_date_limit(min_date) != NoLimit
		and ui_wire_contains(picker_bytes, "Select start")
		and ui_wire_contains(picker_bytes, "9:00 AM")
		and ui_wire_contains(scroll_bytes, "layout-min-h")
		and ui_wire_contains(scroll_bytes, "120")
		and ui_wire_contains(scroll_bytes, "layout-max-h")
		and ui_wire_contains(scroll_bytes, "480")
		and ui_wire_contains(canvas_bytes, "size")
		and ui_wire_contains(canvas_bytes, "pointer-move")
		and ui_wire_contains(canvas_bytes, "pointer-down")
		and ui_wire_contains(canvas_bytes, "pointer-up")
		and ui_wire_contains(canvas_bytes, "hover-change")
		and ui_wire_contains(lob_bytes, "edit-read-only")
		and ui_wire_contains(lob_bytes, "a11y-read-only")
		and ui_wire_contains(lob_bytes, "focus")
		and ui_wire_contains(lob_bytes, "blur")
		and ui_wire_contains(lob_bytes, "key-down")
		and ui_wire_contains(lob_bytes, "Choose region")
		and ui_wire_contains(lob_bytes, "Region required")
		and ui_wire_contains(lob_bytes, "Reporting region")
		and ui_wire_contains(lob_bytes, "accessible-only")
		and !ui_wire_contains(lob_bytes, "Collapsed body")
}

## `Ui.status_text` supports `Assertive` live-region politeness and `Ui.announce` emits
## `a11y-announce` wire payloads cleanly.
expect {
	assertive_status = ui_mount_wire_bytes(
		|| Ui.status_text(Engine.const("Worker failed"), { announcement: Assertive, text: { tone: CriticalText } }),
	)
	quiet_status = ui_mount_wire_bytes(
		|| Ui.status_text(Engine.const("Idle"), { announcement: Quiet }),
	)
	worker_ev = Ui.AnnouncementEvent.{
		seq: 3,
		text: "Reconciliation complete",
		politeness: Polite,
		kind: ActionCompleted,
		activity: "roc.worker.reconcile",
	}
	announce_bytes = ui_mount_wire_bytes(|| Ui.announce(Engine.const(worker_ev)))
	silent_bytes = ui_mount_wire_bytes(|| Ui.announce(Engine.const(Ui.AnnouncementEvent.{ seq: 0, text: "" })))
	expected_silent = ui_mount_wire_bytes(
		|| Primitive.static_box(
			{
				layout: Primitive.Layout.{ pos: Absolute, w: Px(0.0), h: Px(0.0), shrink: 0.0 },
				extra_attrs: [
					Engine.attr("spec-kind", "announce"),
					Engine.attr_presence("a11y-announce", Engine.const(Absent)),
				],
			},
			[],
		),
	)

	Ui.encode_a11y_announce(worker_ev) == "3|polite|action-completed|roc.worker.reconcile|Reconciliation complete"
		and ui_wire_contains(assertive_status, "a11y-live")
		and ui_wire_contains(assertive_status, "assertive")
		and !ui_wire_contains(quiet_status, "a11y-live")
		and ui_wire_contains(announce_bytes, "a11y-announce")
		and ui_wire_contains(announce_bytes, "3|polite|action-completed|roc.worker.reconcile|Reconciliation complete")
		and silent_bytes == expected_silent
		and !ui_wire_contains(silent_bytes, "polite")
		and !ui_wire_contains(silent_bytes, "assertive")
}

## `Ui.info_bar`, `Ui.menu_button`, `Ui.date_field`, and `Ui.time_field` wire imperative
## announcements and `a11y-action` handlers cleanly.
expect {
	bar_bytes = ui_mount_wire_bytes(
		|| Ui.info_bar({ severity: Engine.const(Critical), title: Engine.const("Error"), message: Engine.const("Disk full") }),
	)
	triggers_bytes = ui_mount_wire_bytes(
		|| Engine.state(
			{ date: NoDate, time: NoTime },
			|local| Ui.vstack(
				{},
				[
					Ui.menu_button(
						Engine.const("Actions"),
						{},
						[MenuAction({ key: "run", label: Engine.const("Run"), on_select: local.set_value(|s, _| s) })],
					),
					Ui.date_field(local.signal().map(|s| s.date), { label: Engine.const("Due"), on_change: local.set_value(|s, date| { ..s, date }) }),
					Ui.time_field(local.signal().map(|s| s.time), { label: Engine.const("At"), on_change: local.set_value(|s, time| { ..s, time }) }),
				],
			),
		),
	)

	ui_wire_contains(bar_bytes, "1|assertive|action-aborted|roc.infobar.error|Error: Disk full")
		and ui_wire_contains(triggers_bytes, "a11y-action")
}

## `Ui.dialog` paints its root container with opaque `@dialog.fill` in both
## `NoFooter` and `Footer` branches, and paints the footer with `@dialog.footer`.
expect {
	no_footer_bytes = ui_mount_wire_bytes(
		|| Engine.state(
			Bool.True,
			|open| Ui.dialog(
				{
					title: Engine.const("Confirm"),
					open: open.signal(),
					on_close_request: open.set_value(|_, _| Bool.False),
				},
				Ui.text(Engine.const("Body")),
			),
		),
	)
	with_footer_bytes = ui_mount_wire_bytes(
		|| Engine.state(
			Bool.True,
			|open| Ui.dialog(
				{
					title: Engine.const("Confirm"),
					open: open.signal(),
					on_close_request: open.set_value(|_, _| Bool.False),
					footer: Footer(Ui.text(Engine.const("Actions"))),
				},
				Ui.text(Engine.const("Body")),
			),
		),
	)

	ui_wire_contains(no_footer_bytes, "@dialog.fill")
		and ui_wire_contains(with_footer_bytes, "@dialog.fill")
		and ui_wire_contains(with_footer_bytes, "@dialog.footer")
		and !ui_wire_contains(with_footer_bytes, "@layer.default")
}
