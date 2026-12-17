import engine.EngineHost
import Engine exposing [Elem, Handler, HandlerOf, Signal]
import FileInternal
import Files
import FilesInternal
import FluentCollections
import FluentControls
import FluentDataGrid
import FluentLayout
import FluentOverlays
import FluentPickers
import Format
import IconInternal
import Primitive
import RasterInternal
import ServiceWire
import SystemFacts
import Tray

## Native Fluent 2 Windows controls, layout containers, dialogs, and packaged assets.
##
## **When to use:** Build standard application screens, forms, menus, and dialogs.
## **Where to start:** Wrap your root in `Ui.window`, compose layout with `Ui.vstack` /
## `Ui.hstack`, and display content with `Ui.text`, `Ui.button`, and `Ui.text_field`.
Ui := [].{

	## Visibility state of a top-level `Ui.window`.
	## `Hidden` hides the window without destroying it (for example hide-to-tray),
	## keeping `Engine.guard_leave` and the application running.
	WindowVisibility : [Visible, Hidden, Minimized]

	## Presentation mode reported by `on_placement_change`.
	WindowMode : [Normal, Maximized, Minimized, Fullscreen]

	## Normal restored geometry, mode, and effective monitor DPI reported by `on_placement_change`.
	## `x` and `y` are virtual-screen physical pixels (matching `WindowStartup.At`);
	## `width` and `height` are client DIPs in `1..=16384` (matching `WindowStartup.Size`).
	WindowPlacement : {
		x : I32,
		y : I32,
		width : U32,
		height : U32,
		mode : WindowMode,
		dpi : U32,
	}

	## Decode a host `"window-placement"` payload (`"<x>,<y>,<width>,<height>,<mode>,<dpi>"`).
	decode_window_placement : Str -> Try(WindowPlacement, [InvalidPlacementPayload])
	decode_window_placement = |raw| match raw.split_on(",") {
		[x_s, y_s, w_s, h_s, mode_s, dpi_s] => {
			x = I32.from_str(x_s) ? |_| InvalidPlacementPayload
			y = I32.from_str(y_s) ? |_| InvalidPlacementPayload
			width = U32.from_str(w_s) ? |_| InvalidPlacementPayload
			height = U32.from_str(h_s) ? |_| InvalidPlacementPayload
			dpi = U32.from_str(dpi_s) ? |_| InvalidPlacementPayload
			mode = match mode_s {
				"normal" => Normal
				"maximized" => Maximized
				"minimized" => Minimized
				"fullscreen" => Fullscreen
				_ => return Err(InvalidPlacementPayload)
			}
			if width == 0 or width > 16384 or height == 0 or height > 16384 or dpi == 0 {
				return Err(InvalidPlacementPayload)
			}
			Ok({ x, y, width, height, mode, dpi })
		}
		_ => Err(InvalidPlacementPayload)
	}

	## One axis of a `Ui.WindowBounds` constraint: either open (`Unconstrained`)
	## or a client-area extent in device-independent pixels (clamped to `1..=16384`).
	BoundDim : [Unconstrained, Dip(U32)]

	## Per-axis dimensions for `WindowBounds.Constrained`; omitted axes default to `Unconstrained`.
	WindowBoundAxes := {
		width : BoundDim ?? Unconstrained,
		height : BoundDim ?? Unconstrained,
	}

	## Limit the client area of a normal window in DIP. Maximize uses the
	## monitor’s work area. Restore applies the normal size limits again.
	## `Unbounded` leaves both axes open; `Constrained` constrains one or both axes.
	## When `min_size` exceeds `max_size` on an axis, the host clamps `max_size` up to `min_size`.
	WindowBounds : [
		Unbounded,
		Constrained(WindowBoundAxes),
	]

	## Top-level window properties for `Ui.window`. `taskbar_progress` requires
	## `Grants.taskbar`; `tray` requires `Grants.tray`; `ShaderBackdrop` requires
	## `Grants.direct3d`.
	WindowProps(ctx) := {
		appearance : Signal(ctx, AppearanceProps) ?? Engine.const({}),
		status_bar : [NoStatusBar, StatusBar(Elem(ctx))] ?? NoStatusBar,
		toast_layer : [NoToastLayer, ToastLayer(Elem(ctx))] ?? NoToastLayer,
		taskbar_progress : Signal(ctx, Progress) ?? Engine.const(Idle),
		title : Signal(ctx, WindowTitle) ?? Engine.const(AppTitle),
		close : [UseDefaultClose, Handle(HandlerOf(ctx, {}))] ?? UseDefaultClose,
		startup : WindowStartup ?? {},
		min_size : Signal(ctx, WindowBounds) ?? Engine.const(Unbounded),
		max_size : Signal(ctx, WindowBounds) ?? Engine.const(Unbounded),
		visibility : Signal(ctx, WindowVisibility) ?? Engine.const(Visible),
		on_minimize : [UseDefaultMinimize, Handle(HandlerOf(ctx, {}))] ?? UseDefaultMinimize,
		on_system_facts : [Ignore, Handle(HandlerOf(ctx, SystemFacts))] ?? Ignore,
		on_placement_change : [IgnorePlacement, Handle(HandlerOf(ctx, WindowPlacement))] ?? IgnorePlacement,
		tray : [NoTray, Tray(Tray.Props(ctx))] ?? NoTray,
	}

	## Apply placement once when a top-level window opens. At uses virtual-screen pixels.
	## Size sets the client area in device-independent pixels, from 1 to 16384.
	WindowStartup := {
		position : [SystemPosition, Centered, At({ x : I32, y : I32 })] ?? SystemPosition,
		state : [Normal, Minimized, Maximized, Fullscreen] ?? Normal,
		size : [SystemSize, Size({ width : U32, height : U32 })] ?? SystemSize,
	}

	## Window title bar text: either the packaged app name (`AppTitle`) or a custom string.
	WindowTitle := [AppTitle, Title(Str)]

	## Opaque 8-bit sRGB color.
	Rgb := { red : U8, green : U8, blue : U8 }

	## Window, Inset panel and text colors for one scheme. The host derives
	## tints, outlines and secondary text with readable contrast.
	Tokens := { window : Rgb, surface : Rgb, text : Rgb }

	## Visual density scale for controls, spacing, rows, and typography.
	Density : [Compact, Standard, Comfortable]

	## The scheme picks light or dark colors. The accent applies to panels
	## and text that opt into accent styling. The backdrop fills the window
	## behind its content. Contrast themes override all.
	AppearanceProps := {
		scheme : [FollowSystem, Light, Dark] ?? FollowSystem,
		accent : [SystemAccent, CustomAccent(Rgb)] ?? SystemAccent,
		palette : [SystemPalette, CustomPalette({ light : Tokens, dark : Tokens })] ?? SystemPalette,
		caption : [SystemCaption, AccentCaption, CustomCaption(Rgb)] ?? SystemCaption,
		font : [SystemFont, PackagedFont(WindowFontProps)] ?? SystemFont,
		border : [SystemBorder, AccentBorder, CustomBorder(Rgb), NoBorder] ?? SystemBorder,
		corners : [SystemCorners, Rounded, SmallRounded, Square] ?? SystemCorners,
		density : Density ?? Standard,
		backdrop : Backdrop ?? Solid,
	}

	## What shows behind a window's content: the palette's window color,
	## a Windows 11 system material, or a packaged pixel shader baked once
	## per size, scheme or parameter change. Text, transparent panels and
	## the window ground show it; cards, fields and controls stay opaque.
	## Windows 10, contrast themes and a missing Direct3D device fall back
	## to the solid window color.
	Backdrop : [Solid, Mica, MicaAlt, Acrylic, ShaderBackdrop(ShaderBackdropProps)]

	## A precompiled ps_5_0 shader (`Ui.asset(...)`) and its `b0` scalars.
	## The host also fills `width`, `height`, `aspect`, `scale` and `dark`
	## when the shader declares them and the parameters leave them out.
	ShaderBackdropProps := { shader : Str, parameters : List(ShaderParameter) ?? [] }

	## Configure the app's outermost window or declare a member of `Ui.windows`.
	window : WindowProps(ctx), Elem(ctx) -> Elem(ctx)
	window = |props, content| {
		scroll_body = Primitive.static_scroll(
			{
				axis: Y,
				layout: Primitive.Layout.{
					dir: Column,
					align: Stretch,
					w: Pct(100.0),
					grow: 1.0,
					shrink: 1.0,
					min_h: Px(0.0),
				},
				extra_attrs: [
					Engine.attr("spec-kind", "window-scroll"),
					Engine.attr("layout-viewport-fit", "true"),
				],
			},
			[content],
		)
		column_children = match props.status_bar {
			NoStatusBar => [scroll_body]
			StatusBar(bar) => [scroll_body, bar]
		}
		main_column = Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Column,
					align: Stretch,
					w: Pct(100.0),
					h: Pct(100.0),
					min_w: Px(0.0),
					min_h: Px(0.0),
				},
			},
			column_children,
		)
		frame_children = match props.toast_layer {
			NoToastLayer => [main_column]
			ToastLayer(layer) => [
				main_column,
				Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Stack,
							pos: Absolute,
							inset: Primitive.Insets.{ top: Px(0.0), right: Px(0.0), bottom: Px(0.0), left: Px(0.0) },
							align: Stretch,
							justify: Start,
						},
						input: { pick: Pick(NotPickable) },
						extra_attrs: [Engine.attr("spec-kind", "toast-layer")],
					},
					[layer],
				),
			]
		}
		root = Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Stack,
					align: Stretch,
					w: Pct(100.0),
					h: Pct(100.0),
					min_w: Px(0.0),
					min_h: Px(0.0),
				},
				extra_attrs: [Engine.attr("spec-kind", "window-frame")],
			},
			frame_children,
		)
		body = Engine.element("ui-window-content", [], [root])
		tray_chrome = match props.tray {
			NoTray => []
			Tray(tray_props) => {
				tray_menu = match tray_props.menu {
					NoMenu => []
					Menu(menu_props) => [
						Engine.element(
							"ui-tray-menu",
							[],
							[
								FluentOverlays.hosted_menu_surface(
									{
										reference: "tray-menu-${tray_props.key}",
										open: menu_props.open,
										on_dismiss: menu_props.on_dismiss,
										label: menu_props.label,
										placement: Cursor,
									},
									menu_props.items,
								),
							],
						),
					]
				}
				[
					Engine.element(
						"ui-tray",
						[
							Engine.attr("tray-key", tray_props.key),
							Engine.attr_s("tray-icon", tray_props.icon.map(Tray.encode_icon_source)),
							Engine.attr_s("tray-tooltip", tray_props.tooltip),
							tray_event_listener(tray_props.on_event),
						],
						tray_menu,
					),
				]
			}
		}
		attrs = [
			Engine.attr_s("appearance", props.appearance.map(appearance_word)),
			Engine.attr_s("backdrop", props.appearance.map(|appearance| backdrop_word(appearance.backdrop))),
			Engine.attr_s("taskbar-progress", props.taskbar_progress.map(progress_word)),
			Engine.attr_s("window-title", props.title.map(window_title)),
			Engine.attr_s("window-visibility", props.visibility.map(window_visibility_word)),
			Engine.attr_s("min-size", props.min_size.map(window_bounds_word)),
			Engine.attr_s("max-size", props.max_size.map(window_bounds_word)),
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
		with_close = match props.close {
			UseDefaultClose => attrs
			Handle(handler) => attrs.append(close_listener(handler))
		}
		with_minimize = match props.on_minimize {
			UseDefaultMinimize => with_close
			Handle(handler) => with_close.append(minimize_listener(handler))
		}
		listeners = match props.on_placement_change {
			IgnorePlacement => with_minimize
			Handle(handler) => with_minimize.append(placement_listener(handler))
		}
		with_facts = match props.on_system_facts {
			Ignore => listeners
			Handle(handler) => listeners.append(
				Engine.on(
					"roc-system-facts",
					handler.from_payload_by(Engine.const({}), |_, payload| SystemFacts.decode(payload) ?? crash "Invalid window system facts"),
				),
			)
		}
		Engine.element("ui-window", with_facts, [body].concat(tray_chrome))
	}

	## Reference an asset declared in the app's assets.json catalog.
	asset : Str -> Str
	asset = |name| "asset-ref:${name}"

	## Uniform, axis-paired or per-edge padding in device-independent pixels.
	Padding := [Uniform(U32), Axes({ x : U32, y : U32 }), Edges({ top : U32, right : U32, bottom : U32, left : U32 })].{

		## A literal such as `12` applies 12 DIPs to every edge.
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

	## A horizontal dimension in device-independent pixels, or all available width.
	Width := [Fixed(U32), Fill].{

		## Use a nonnegative integer literal for a fixed width in DIPs.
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

	## A label whose text follows a signal.
	text : Signal(ctx, Str) -> Elem(ctx)
	text = |value| Ui.text_with(value, {})

	## A Windows 11 Segoe Fluent Icons glyph (with automatic Segoe MDL2 Assets
	## fallback on Windows 10), or an explicit Unicode codepoint.
	Glyph : IconInternal.Glyph

	## An optional ICO asset or Segoe Fluent vector glyph beside a command's text.
	CommandIcon : IconInternal.CommandIcon

	## Visual emphasis for push buttons.
	ButtonEmphasis : IconInternal.ButtonEmphasis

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

	## Leading or trailing adornment inside a single-line text field.
	TextAdornment(ctx) : FluentControls.TextAdornment(ctx)

	## How a password field reveals its characters.
	PasswordRevealMode : FluentControls.PasswordRevealMode

	## Maximum Unicode scalar character limit for a text field.
	MaxLength : Primitive.MaxLength

	## A text field sends the current value after each edit.
	TextFieldProps(ctx) := {
		on_input : Handler(ctx),
		placeholder : Str ?? "",
		label : Signal(ctx, Str),
		label_visibility : LabelVisibility ?? Visible,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		read_only : Bool ?? Bool.False,
		input_mode : [PlainText, Password] ?? PlainText,
		password_reveal : PasswordRevealMode ?? Never,
		leading : TextAdornment(ctx) ?? NoAdornment,
		trailing : TextAdornment(ctx) ?? NoAdornment,
		clearable : Bool ?? Bool.True,
		max_length : MaxLength ?? Unlimited,
		show_counter : Bool ?? Bool.False,
		text_align : Primitive.TextAlign ?? Start,
		numerals : Primitive.Numerals ?? Proportional,
		required : Bool ?? Bool.False,
		feedback : Signal(ctx, Feedback) ?? Engine.const(Clear),
		tooltip : Signal(ctx, Str) ?? Engine.const(""),
		width : SizeSpec ?? Fill,
		reference : Str ?? "",
		on_blur : [Ignore, Handle(HandlerOf(ctx, {}))] ?? Ignore,
		on_focus : [Ignore, Handle(HandlerOf(ctx, {}))] ?? Ignore,
		on_focus_change : [Ignore, Handle(HandlerOf(ctx, Bool))] ?? Ignore,
		on_submit : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
	}

	## A single-line editable field. Enter submits the current value through
	## `on_submit` when the field is enabled and editable.
	text_field : Signal(ctx, Str), TextFieldProps(ctx) -> Elem(ctx)
	text_field = |value, props| FluentControls.hosted_text_field(
		value,
		{
			on_input: props.on_input,
			placeholder: props.placeholder,
			label: props.label,
			label_visibility: props.label_visibility,
			enabled: props.enabled,
			read_only: props.read_only,
			input_mode: props.input_mode,
			password_reveal: props.password_reveal,
			leading: props.leading,
			trailing: props.trailing,
			clearable: props.clearable,
			max_length: props.max_length,
			show_counter: props.show_counter,
			text_align: props.text_align,
			numerals: props.numerals,
			required: props.required,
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

	## Surface fill of a panel: inset layer, elevated card, accent tint,
	## parent ground, or an elevated card that shows its own packaged shader
	## (a hero card), baked once per card size, scheme or parameter change.
	PanelSurface : [Inset, Elevated, AccentTint, Transparent, ShaderSurface(ShaderBackdropProps)]

	## Border style of a panel: none, a decorative hairline or a high-contrast outline.
	PanelBorder : [NoBorder, Subtle, Outline]

	## The default inset surface has 12 DIPs of padding, no border and natural dimensions.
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

	## Group related content on a single surface. For multiple children, put a stack or grid inside the panel.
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

	## A transparent flexible spacer that absorbs leftover space along a stack's main axis.
	spacer : () -> Elem(ctx)
	spacer = || FluentLayout.hosted_spacer()

	## An empty zero-hole placeholder element with no layout footprint, suited to
	## the false branch of `Engine.when`.
	empty : () -> Elem(ctx)
	empty = || FluentLayout.hosted_empty()

	## Orientation of a hairline divider.
	DividerOrientation : [Horizontal, Vertical]

	## Hairline divider properties.
	DividerProps := {
		orientation : DividerOrientation ?? Horizontal,
	}

	## A subtle 1px hairline separator drawn in the resolved palette divider color.
	divider : DividerProps -> Elem(ctx)
	divider = |props| FluentControls.hosted_divider({ orientation: props.orientation })

	## Give a child a weighted share of leftover space along its parent stack's main axis.
	flex : U32, Elem(ctx) -> Elem(ctx)
	flex = |weight, child| FluentLayout.hosted_flex(weight, child)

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

	## Build an initial controlled split position. Ratios are clamped to `0..=1`.
	split_value : SplitInitial -> SplitValue
	split_value = FluentLayout.split_value

	## Mount a keyed collection of independent Windows windows.
	windows : Elem(ctx) -> Elem(ctx)
	windows = |declarations| Engine.element("ui-windows", [], [declarations])

	## A static TrueType (.ttf) or OpenType CFF (.otf) face in the app's assets directory.
	WindowFontProps := {
		asset : Str,
		family : Str,
		face : [Regular, Bold, Italic, BoldItalic] ?? Regular,
	}

	## A packaged face for text or cells. Optical size defaults to 100% of
	## the chosen text style. Values outside 50–200% clamp to those limits.
	PackagedFontProps : FluentLayout.PackagedFontProps

	## Use the system face or a packaged face for one label.
	TextFont : FluentLayout.TextFont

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

	## Presentation progress for work with optional measurable counts.
	Progress := [Idle, Indeterminate, Determinate({ completed : U64, total : U64 })]

	## Name the task for screen readers. The bar is 16 DIPs high by default.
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

	## Use `label` to name the operation. `size` sets the diameter in DIPs.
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

	## Live-region politeness for persistent status text: `Quiet`, `Polite`, or `Assertive`.
	Announcement : FluentLayout.Announcement

	## Choose `Quiet` for changes that should remain silent. The default is `Polite`.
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

	## Invisible zero-footprint announcement anchor for imperative notifications
	## such as async worker completions and transient toasts.
	announce : Signal(ctx, AnnouncementEvent) -> Elem(ctx)
	announce = FluentLayout.hosted_announce

	## Width preset for a modal Fluent 2 ContentDialog.
	DialogSize : FluentOverlays.DialogSize

	## Keep `open` in app state and update it in `on_close_request`. Clicking outside leaves the dialog open by default.
	DialogProps(ctx) := {
		title : Signal(ctx, Str),
		open : Signal(ctx, Bool),
		on_close_request : HandlerOf(ctx, {}),
		subtitle : Signal(ctx, Str) ?? Engine.const(""),
		footer : [NoFooter, Footer(Elem(ctx))] ?? NoFooter,
		size : DialogSize ?? Standard,
		dismiss_on_outside : Bool ?? Bool.False,
		initial_focus : Str ?? "",
		return_focus : Str ?? "",
	}

	## Present an owned modal Fluent 2 ContentDialog while `open` is true,
	## with sticky header, scrollable body, optional sticky footer, focus trap,
	## and optional outside-click dismissal.
	dialog : DialogProps(ctx), Elem(ctx) -> Elem(ctx)
	dialog = |props, content| FluentOverlays.hosted_dialog(
		{
			title: props.title,
			open: props.open,
			on_close_request: props.on_close_request,
			subtitle: props.subtitle,
			footer: props.footer,
			size: props.size,
			dismiss_on_outside: props.dismiss_on_outside,
			initial_focus: props.initial_focus,
			return_focus: props.return_focus,
		},
		content,
	)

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

	## Coordinate anchor rectangle (`x`, `y`, `w`, `h` in DIPs) for `Ui.anchored_tooltip` and `Ui.anchored_flyout`.
	AnchorRect : FluentOverlays.AnchorRect

	## Coordinate space for a coordinate-anchored overlay (`ParentSpace` or `WindowSpace`).
	AnchorSpace : FluentOverlays.AnchorSpace

	## Configuration for a click-through Fluent 2 tooltip anchored to a live coordinate [AnchorRect].
	AnchoredTooltipProps(ctx) : FluentOverlays.AnchoredTooltipProps(ctx)

	## Mount a click-through, non-focusable Fluent 2 Acrylic tooltip anchored to a
	## reactive coordinate rectangle (ideal for chart crosshair readouts and map hover cards).
	anchored_tooltip : AnchoredTooltipProps(ctx), Elem(ctx) -> Elem(ctx)
	anchored_tooltip = FluentOverlays.hosted_anchored_tooltip

	## Configuration for a focusable, light-dismissing Fluent 2 flyout anchored to a live [AnchorRect].
	AnchoredFlyoutProps(ctx) : FluentOverlays.AnchoredFlyoutProps(ctx)

	## Mount a focusable, light-dismissing Fluent 2 Acrylic flyout anchored to a
	## reactive coordinate rectangle (ideal for chart mark drill-down popovers and inspectors).
	anchored_flyout : AnchoredFlyoutProps(ctx), Elem(ctx) -> Elem(ctx)
	anchored_flyout = FluentOverlays.hosted_anchored_flyout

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

	## Combine commands from `Ui.toolbar_button` with `ToolbarSeparator` to group related actions.
	ToolbarItem(ctx) := [ToolbarCommand(FluentControls.ToolbarButtonItem(ctx)), ToolbarSeparator]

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

	## Outcome reported by `copy_button` and `copy_html_button`. `NotGranted`
	## means `Grants.clipboard` was not registered; `NotAllowed` means user-gesture
	## authority was missing; `TooLarge` means the payload exceeded the host cap.
	CopyResult : [Copied, NotGranted, NotAllowed, Unavailable, InvalidText, TooLarge]

	## Properties for `copy_button`.
	CopyButtonProps(ctx) := {
		text : Signal(ctx, Str),
		on_result : HandlerOf(ctx, CopyResult),

		## Let Ctrl+Shift+C activate this button outside text editors.
		## Only one mounted button per window may claim the shortcut.
		shortcut : [NoShortcut, CtrlShiftC] ?? NoShortcut,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		icon : Signal(ctx, CommandIcon) ?? Engine.const(NoIcon),
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Engine.const(""),
	}

	## A native button that copies the currently committed plain text once.
	## Requires `Grants.clipboard`. Reports `NotGranted` without the grant,
	## `Unavailable` when busy, `InvalidText`, or `TooLarge` (over 64 KiB in UTF-16).
	copy_button : Signal(ctx, Str), CopyButtonProps(ctx) -> Elem(ctx)
	copy_button = |title, props| {
		on_result = props.on_result.from_payload_by(
			Engine.const({}),
			|_, report| decode_copy_result(report),
		)
		FluentControls.hosted_copy_button(
			title,
			{
				text: props.text,
				shortcut: props.shortcut,
				on_result,
				enabled: props.enabled,
				icon: props.icon,
				emphasis: props.emphasis,
				tooltip: props.tooltip,
			},
		)
	}

	## Properties for `copy_html_button`.
	CopyHtmlButtonProps(ctx) := {
		html : Signal(ctx, Str),
		text : Signal(ctx, Str),
		on_result : HandlerOf(ctx, CopyResult),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		icon : Signal(ctx, CommandIcon) ?? Engine.const(NoIcon),
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Engine.const(""),
	}

	## A native button that writes both Windows `"HTML Format"` (UTF-8) and
	## `CF_UNICODETEXT` fallback text in a single clipboard transaction.
	## Requires `Grants.clipboard`. Combined UTF-8 payloads are capped at 8 MiB.
	copy_html_button : Signal(ctx, Str), CopyHtmlButtonProps(ctx) -> Elem(ctx)
	copy_html_button = |title, props| {
		on_result = props.on_result.from_payload_by(
			Engine.const({}),
			|_, report| decode_copy_result(report),
		)
		FluentControls.hosted_copy_html_button(
			title,
			{
				html: props.html,
				text: props.text,
				on_result,
				enabled: props.enabled,
				icon: props.icon,
				emphasis: props.emphasis,
				tooltip: props.tooltip,
			},
		)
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

	## Derive `state` from the selected items. Apply the requested Boolean to the whole group in `on_change`.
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

	## Set the bounds and keyboard step for an integer slider. The default range is 0 to 100 in steps of 1.
	SliderProps(ctx) := {
		label : Signal(ctx, Str),
		label_visibility : LabelVisibility ?? Visible,
		on_change : HandlerOf(ctx, I32),
		range : { min : I32, max : I32 } ?? { min: 0, max: 100 },
		step : I32 ?? 1,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		reference : Str ?? "",
	}

	## A horizontal Fluent 2 slider controlled by an integer signal.
	## Use `label_visibility: AccessibleOnly` to keep the accessible name
	## when the surrounding controls already identify the slider.
	slider : Signal(ctx, I32), SliderProps(ctx) -> Elem(ctx)
	slider = |value, props| FluentControls.hosted_slider(
		value,
		{
			label: props.label,
			label_visibility: props.label_visibility,
			on_change: props.on_change,
			range: props.range,
			step: props.step,
			enabled: props.enabled,
			reference: props.reference,
		},
	)

	## Tick mark placement along a slider or range slider track.
	TickPlacement : FluentControls.TickPlacement

	## Inclusive 64-bit integer bounds for a dual-handle `Ui.range_slider`.
	RangeValue := { low : I64, high : I64 }.{
		is_eq : RangeValue, RangeValue -> Bool
		is_eq = |a, b| a.low == b.low and a.high == b.high
	}

	## Inclusive 64-bit floating-point bounds for `Ui.range_slider_f64`.
	RangeF64 : FluentControls.RangeF64

	## Set integer bounds for both handles. Optional `bins` show the distribution behind the selected range.
	RangeSliderProps(ctx) := {
		reference : Str ?? "",
		label : Signal(ctx, Str) ?? Engine.const(""),
		range : { min : I64, max : I64 } ?? { min: 0, max: 100 },
		step : I64 ?? 1,
		large_step : [AutoTenPercent, LargeStep(I64)] ?? AutoTenPercent,
		bins : Signal(ctx, List(U32)) ?? Engine.const([]),
		ticks : TickPlacement ?? NoTicks,
		tick_frequency : I64 ?? 0,
		show_value_tooltip : Bool ?? Bool.False,
		format_value : (I64 -> Str) ?? |v| v.to_str(),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		on_change : HandlerOf(ctx, RangeValue),
		on_change_committed : [Ignore, Handle(HandlerOf(ctx, RangeValue))] ?? Ignore,
	}

	## A Fluent 2 dual-handle `I64` range slider with optional histogram preview,
	## commit-on-release, Escape drag cancel, value tooltips, and tick marks.
	range_slider : Signal(ctx, RangeValue), RangeSliderProps(ctx) -> Elem(ctx)
	range_slider = |value, props| {
		raw_value = value.map(|v| FluentControls.RangeI64.{ low: v.low, high: v.high })
		on_change = props.on_change.from_payload_by(
			Engine.const({}),
			|_, next| Ui.RangeValue.{ low: next.low, high: next.high },
		)
		on_change_committed = match props.on_change_committed {
			Ignore => Ignore
			Handle(h) => Handle(
				h.from_payload_by(
					Engine.const({}),
					|_, next| Ui.RangeValue.{ low: next.low, high: next.high },
				),
			)
		}
		FluentControls.hosted_range_slider(
			raw_value,
			{
				reference: props.reference,
				label: props.label,
				range: props.range,
				step: props.step,
				large_step: props.large_step,
				bins: props.bins,
				ticks: props.ticks,
				tick_frequency: props.tick_frequency,
				show_value_tooltip: props.show_value_tooltip,
				format_value: props.format_value,
				enabled: props.enabled,
				on_change,
				on_change_committed,
			},
		)
	}

	## Set the floating-point step and precision. Supply `format_value` to customise the text on each handle.
	RangeSliderF64Props(ctx) := {
		reference : Str ?? "",
		label : Signal(ctx, Str) ?? Engine.const(""),
		range : { min : F64, max : F64 } ?? { min: 0.0, max: 100.0 },
		step : F64 ?? 1.0,
		precision : U8 ?? 2,
		large_step : [AutoTenPercent, LargeStep(F64)] ?? AutoTenPercent,
		bins : Signal(ctx, List(U32)) ?? Engine.const([]),
		ticks : TickPlacement ?? NoTicks,
		tick_frequency : F64 ?? 0.0,
		show_value_tooltip : Bool ?? Bool.False,
		format_value : (F64 -> Str) ?? |v| FluentControls.format_fixed_f64(v, 2),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		on_change : HandlerOf(ctx, RangeF64),
		on_change_committed : [Ignore, Handle(HandlerOf(ctx, RangeF64))] ?? Ignore,
	}

	## A Fluent 2 dual-handle `F64` range slider with step quantization,
	## commit-on-release, Escape drag cancel, value tooltips, and tick marks.
	range_slider_f64 : Signal(ctx, RangeF64), RangeSliderF64Props(ctx) -> Elem(ctx)
	range_slider_f64 = |value, props| FluentControls.hosted_range_slider_f64(
		value,
		{
			reference: props.reference,
			label: props.label,
			range: props.range,
			step: props.step,
			precision: props.precision,
			large_step: props.large_step,
			bins: props.bins,
			ticks: props.ticks,
			tick_frequency: props.tick_frequency,
			show_value_tooltip: props.show_value_tooltip,
			format_value: props.format_value,
			enabled: props.enabled,
			on_change: props.on_change,
			on_change_committed: props.on_change_committed,
		},
	)

	## A stable native option key and its display label.
	Choice := { key : Str, label : Str }

	## The selected option, if any.
	Selection := [NoSelection, Selected(Str)]

	## Whether a control's label renders visibly above it or serves assistive
	## technology and specs only.
	LabelVisibility : [Visible, AccessibleOnly]

	## Keep the selected option key in `selected` and update it in `on_select`. Set a placeholder for `NoSelection`.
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

	## Keep the selected key in app state. With `AutoRows`, the list reserves space for six options by default.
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

	## Disable an individual choice by passing a signal that returns `Bool.False`.
	RadioProps(ctx) := { enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True) }

	## Use the key of one radio as `selected`. The group reports the new key through `on_select`.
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

	## Day of the week in the Gregorian calendar.
	Weekday : FluentPickers.Weekday

	## Display and editing precision of a time picker (`Minutes` or `Seconds`).
	TimePrecision : FluentPickers.TimePrecision

	## Set `min` and `max` to bound the calendar, or use `is_date_disabled` to exclude particular days.
	DatePickerProps(ctx) := {
		label : Signal(ctx, Str),
		on_change : HandlerOf(ctx, DateSelection),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		min : Signal(ctx, DateLimit) ?? Engine.const(NoLimit),
		max : Signal(ctx, DateLimit) ?? Engine.const(NoLimit),
		today : Signal(ctx, DateSelection) ?? Engine.const(NoDate),
		is_date_disabled : (CivilDate -> Bool) ?? |_| Bool.False,
		first_day_of_week : Weekday ?? Sunday,
		show_today : Bool ?? Bool.True,
		show_clear : Bool ?? Bool.True,
		feedback : Signal(ctx, Feedback) ?? Engine.const(Clear),
		placeholder : Str ?? "YYYY-MM-DD",
		reference : Str ?? "",
	}

	## Enter an optional Gregorian civil date. See `date_field`.
	date_picker : Signal(ctx, DateSelection), DatePickerProps(ctx) -> Elem(ctx)
	date_picker = date_field

	## Enter an optional Gregorian date from 1753 through 9999 in ISO
	## YYYY-MM-DD format. Enter or leaving the field commits a valid date.
	## An empty field clears it. Escape discards the draft. Choose date
	## opens a keyboard-navigable calendar for the same value.
	date_field : Signal(ctx, DateSelection), DatePickerProps(ctx) -> Elem(ctx)
	date_field = |value, props| {
		is_disabled_ui = props.is_date_disabled
		FluentPickers.hosted_date_picker(
			value.map(fluent_date_selection),
			{
				label: props.label,
				on_change: props.on_change.from_payload_by(Engine.const({}), |_, next| ui_date_selection(next)),
				enabled: props.enabled,
				min: props.min.map(fluent_date_limit),
				max: props.max.map(fluent_date_limit),
				today: props.today.map(fluent_date_selection),
				is_date_disabled: |d| is_disabled_ui(Ui.CivilDate.{ year: d.year, month: d.month, day: d.day }),
				first_day_of_week: props.first_day_of_week,
				show_today: props.show_today,
				show_clear: props.show_clear,
				feedback: props.feedback.map(fluent_feedback),
				placeholder: props.placeholder,
				reference: props.reference,
			},
		)
	}

	## Input parts for constructing a [CivilTime] (`second` defaults to `0`).
	CivilTimeParts := { hour : U8, minute : U8, second : U8 ?? 0 }

	## A local clock reading with optional second precision (`second` defaults to `0`).
	CivilTime := { hour : U8, minute : U8, second : U8 ?? 0 }.{

		## Accept hours 0–23 and minutes and seconds 0–59. Other values return `InvalidClockTime`.
		from_parts : CivilTimeParts -> Try(CivilTime, [InvalidClockTime])
		from_parts = |fields|
			if fields.hour < 24 and fields.minute < 60 and fields.second < 60 {
				Ok(CivilTime.{ hour: fields.hour, minute: fields.minute, second: fields.second })
			} else {
				Err(InvalidClockTime)
			}

		## Read a 24-hour clock time with seconds, independent of the picker’s display format.
		parts : CivilTime -> { hour : U8, minute : U8, second : U8 }
		parts = |time| { hour: time.hour, minute: time.minute, second: time.second }

		## 24-hour time text (`HH:MM` when `second == 0`, else `HH:MM:SS`).
		to_iso : CivilTime -> Str
		to_iso = |time|
			if time.second == 0 {
				"${two_digits(time.hour)}:${two_digits(time.minute)}"
			} else {
				"${two_digits(time.hour)}:${two_digits(time.minute)}:${two_digits(time.second)}"
			}

		## Explicit 24-hour ISO text at `Minutes` (`HH:MM`) or `Seconds` (`HH:MM:SS`) precision.
		to_iso_with : CivilTime, TimePrecision -> Str
		to_iso_with = |time, precision| match precision {
			Minutes => "${two_digits(time.hour)}:${two_digits(time.minute)}"
			Seconds => "${two_digits(time.hour)}:${two_digits(time.minute)}:${two_digits(time.second)}"
		}

		is_eq : CivilTime, CivilTime -> Bool
		is_eq = |a, b| a.parts() == b.parts()
	}

	## An optional time of day without a timezone or offset.
	TimeSelection : [NoTime, Time(CivilTime)]

	## The picker uses a 24-hour clock and one-minute steps by default. Use `Seconds` precision to include seconds.
	TimePickerProps(ctx) := {
		label : Signal(ctx, Str),
		on_change : HandlerOf(ctx, TimeSelection),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		minute_increment : U8 ?? 1,
		second_increment : U8 ?? 1,
		precision : TimePrecision ?? Minutes,
		use_24_hour : Bool ?? Bool.True,
		placeholder : Str ?? "HH:MM",
		reference : Str ?? "",
	}

	## Enter an optional local clock time. See `time_field`.
	time_picker : Signal(ctx, TimeSelection), TimePickerProps(ctx) -> Elem(ctx)
	time_picker = time_field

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
			second_increment: props.second_increment,
			precision: props.precision,
			use_24_hour: props.use_24_hour,
			placeholder: props.placeholder,
			reference: props.reference,
		},
	)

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
			choices.map(|items| Engine.Rows.distinct(items.map(|item| { key: item.key, label: item.label }), |choice| choice.key)),
			|row| {
				choice = row.item()
				Ui.option(choice.map(|item| item.label), { key: choice.map(|item| item.key) })
			},
		)

	## A radio button for `radio_group`. A disabled radio cannot be chosen,
	## and a disabled group disables every radio.
	radio : Str, Signal(ctx, Str), RadioProps(ctx) -> Radio(ctx)
	radio = |key, label, props| Radio.{ key, label, enabled: props.enabled }

	## Radio buttons with fixed labels, always available.
	radios : List(Choice) -> List(Radio(ctx))
	radios = |choices| fresh_map(choices, |choice| Ui.radio(choice.key, Engine.const(choice.label), {}))

	## An optional pill badge shown beside a tab's label.
	TabBadge : [NoBadge, Badge(Str)]

	## Optional count badge, icon, close action, and dirty indicator for one tab.
	TabProps(ctx) := {
		badge : Signal(ctx, TabBadge) ?? Engine.const(NoBadge),
		icon : Signal(ctx, CommandIcon) ?? Engine.const(NoIcon),
		closable : Bool ?? Bool.False,
		on_close : [NotClosable, OnClose(HandlerOf(ctx, {}))] ?? NotClosable,
		dirty : Signal(ctx, Bool) ?? Engine.const(Bool.False),
	}

	## One tab: a key fixed for the strip's lifetime and a label, badge, icon, and close state that can change.
	Tab(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		badge : Signal(ctx, TabBadge),
		icon : Signal(ctx, CommandIcon),
		closable : Bool,
		on_close : [NotClosable, OnClose(HandlerOf(ctx, {}))],
		dirty : Signal(ctx, Bool),
	}

	## Visual style for a native tab strip (`Underline`, `Segmented`, or closable `Document` tabs).
	TabStyle : [Underline, Segmented, Document]

	## A native tab strip with an app-owned selection and active page.
	TabsProps(ctx) := {
		label : Signal(ctx, Str),
		selected : Signal(ctx, Str),
		on_select : HandlerOf(ctx, Str),
		style : TabStyle ?? Underline,
		label_visibility : LabelVisibility ?? Visible,
		on_add : [NoAdd, OnAdd(HandlerOf(ctx, {}))] ?? NoAdd,
		add_tooltip : Str ?? "New tab",
		overflow_picker : Bool ?? Bool.False,
		trailing : Elem(ctx) ?? Ui.empty(),
	}

	## Use the selected key to mount the active page, for example with Engine.switch.
	tabs : TabsProps(ctx), List(Tab(ctx)), Elem(ctx) -> Elem(ctx)
	tabs = |props, items, page| {
		overflow_button = if props.overflow_picker {
			menu_items = fresh_map(
				items,
				|item| {
					display = { label: item.label, dirty: item.dirty }.Engine.Signal.map(
						|{ label, dirty }| if (dirty) "● ${label}" else label,
					)
					FluentOverlays.MenuItem.MenuAction({
						key: item.key,
						label: display,
						on_select: props.on_select.from_payload_by(Engine.const({}), |_, _| item.key),
					})
				},
			)
			FluentOverlays.hosted_uncontrolled_menu_button(
				Engine.const(""),
				{ emphasis: Subtle, tooltip: Engine.const("All tabs") },
				menu_items,
			)
		} else {
			Ui.empty()
		}
		strip = FluentControls.hosted_tabs_strip(
			{
				label: props.label,
				selected: props.selected,
				on_select: props.on_select,
				style: props.style,
				label_visibility: props.label_visibility,
				on_add: props.on_add,
				add_tooltip: props.add_tooltip,
				overflow_button,
				trailing: props.trailing,
			},
			fresh_map(
				items,
				|item| FluentControls.TabItem.{
					key: item.key,
					label: item.label,
					badge: item.badge,
					icon: item.icon,
					closable: item.closable,
					on_close: item.on_close,
					dirty: item.dirty,
				},
			),
		)
		tab_panel = Primitive.static_box(
			{
				layout: Primitive.Layout.{ dir: Column, align: Stretch, w: Pct(100.0), min_w: Px(0.0), min_h: Px(0.0) },
				a11y: Primitive.A11y.{ role: Role(TabPanel) },
			},
			[page],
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
			[strip, tab_panel],
		)
	}

	## A tab for `tabs`. A label change renames only this tab.
	tab : Str, Signal(ctx, Str) -> Tab(ctx)
	tab = |key, label| Ui.tab_with(key, label, {})

	## A tab with an optional count badge, icon, close button, and dirty indicator.
	tab_with : Str, Signal(ctx, Str), TabProps(ctx) -> Tab(ctx)
	tab_with = |key, label, props| Tab.{
		key,
		label,
		badge: props.badge,
		icon: props.icon,
		closable: props.closable,
		on_close: props.on_close,
		dirty: props.dirty,
	}

	## Tabs with fixed labels.
	tab_list : List(Choice) -> List(Tab(ctx))
	tab_list = |choices| fresh_map(choices, |choice| Ui.tab(choice.key, Engine.const(choice.label)))

	## How a report column chooses its width (`FitContent` sizes to heading + cells across rows).
	ColumnWidth : [Auto, FitContent, Fixed(U32), Fill, Weighted(U32)]

	## Font choice for table/grid cells (`Default` body UI font, system `Monospace`,
	## or a packaged `.ttf`/`.otf` face from the app's assets directory).
	CellFont : FluentCollections.CellFont

	## Per-column font override (`Inherit` uses the table's `cell_font`).
	ColumnFont : FluentCollections.ColumnFont

	## A report column. Widths, `min_width`, and optional `max_width` (`0` = uncapped)
	## are in device-independent pixels. Set `font` to override the table's
	## `cell_font` for this column while keeping column headers in the standard UI font.
	Column := {
		key : Str,
		heading : Str,
		width : ColumnWidth ?? Auto,
		min_width : U32 ?? 20,
		max_width : U32 ?? 0,
		align : [Start, Center, End] ?? Start,
		numerals : [Proportional, Tabular] ?? Proportional,
		font : ColumnFont ?? Inherit,
	}

	## Semantic tone for a report cell's text or pill badge.
	SemanticTone : [Primary, Secondary, Accent, Positive, Warning, Critical]

	## Presentation for a report cell's text.
	CellPresentation : [Plain, Pill, Heat1, Heat2, Heat3, Heat4, Heat5, Heat6]

	## The column whose header shows a sort arrow, and its direction. The
	## app sorts the rows; the arrow only shows the order it chose.
	ColumnSort : [Unsorted, Ascending(Str), Descending(Str)]

	## One cell in a `Ui.list_view` row or `Ui.tree_grid` node.
	ListCell : FluentCollections.ListCell

	## One selectable row in a `Ui.list_view`.
	ListRow : FluentCollections.ListRow

	## One non-selectable section header row in a `Ui.list_view`.
	ListGroup : FluentCollections.ListGroup

	## One entry in a `Ui.list_view` (`ListRow` or `ListGroup`).
	ListItem : FluentCollections.ListItem

	## Selection mode for `Ui.list_view` (single-select by default, or opt-in multi-select).
	ListMultiSelection(ctx) : [
		SingleMode,
		MultiMode({ selected : Signal(ctx, Set(Str)), on_select : HandlerOf(ctx, Set(Str)) }),
	]

	## Provide a label, column definitions and an `on_select` handler. By default the list shows eight rows.
	ListViewProps(ctx) := {
		label : Signal(ctx, Str),
		columns : List(Column),
		selected : Signal(ctx, Selection) ?? Engine.const(NoSelection),
		on_select : HandlerOf(ctx, Selection),
		multi_selection : ListMultiSelection(ctx) ?? SingleMode,
		on_activate : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		on_row_hover : [Ignore, Handle(HandlerOf(ctx, [NoHover, Hovered(Str)]))] ?? Ignore,
		on_column_press : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		sort : Signal(ctx, ColumnSort) ?? Engine.const(Unsorted),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		visible_rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		density : Density ?? Standard,
		cell_font : CellFont ?? Default,
		label_visibility : LabelVisibility ?? Visible,
	}

	## Show rows in the order supplied and keep their keys stable when sorting.
	## Use `on_column_press` to reorder the rows and set `sort` to show the active column.
	list_view : ListViewProps(ctx), Signal(ctx, List(ListItem)) -> Elem(ctx)
	list_view = |props, items| {
		selection = match props.multi_selection {
			SingleMode =>
				SingleSelect({
					selected: props.selected.map(fluent_selection),
					on_select: props.on_select.from_payload_by(Engine.const({}), |_, sel| ui_selection(sel)),
				})
			MultiMode(multi) => MultiSelect(multi)
		}
		FluentCollections.list_view(
			{
				label: props.label,
				columns: fresh_map(props.columns, fluent_list_column),
				selection,
				on_activate: props.on_activate,
				on_row_hover: props.on_row_hover,
				sort: props.sort,
				on_sort: props.on_column_press,
				enabled: props.enabled,
				visible_rows: props.visible_rows,
				height: props.height,
				density: props.density,
				cell_font: props.cell_font,
				extra_attrs: [Engine.attr("label-visibility", label_visibility_word(props.label_visibility))],
			},
			items,
		)
	}

	## Props for `Ui.list_row`.
	ListRowProps := { key : Str, icon : CommandIcon ?? NoIcon }

	## Props for `Ui.list_cell`.
	ListCellProps := { tone : SemanticTone ?? Primary, presentation : CellPresentation ?? Plain, tooltip : Str ?? "" }

	## A non-selectable section header row inside a `Ui.list_view`.
	list_group : Str, { key : Str } -> ListItem
	list_group = |label, { key }| ListGroup({ key, label })

	## A selectable row inside a `Ui.list_view` with optional leading icon.
	list_row : ListRowProps, List(ListCell) -> ListItem
	list_row = |props, cells| ListRow({ key: props.key, icon: command_icon_display(props.icon), cells })

	## One cell in a `Ui.list_view` row or `Ui.tree_grid` node.
	list_cell : Str, ListCellProps -> ListCell
	list_cell = |value, props| FluentCollections.ListCell.{ text: value, tone: props.tone, presentation: props.presentation, tooltip: props.tooltip }

	## Keep the grid’s viewport, sorting and edit state in a dedicated
	## `Engine.cell(Ui.GridController.init({}))` in the store.
	GridController : FluentDataGrid.GridController

	## Initial configuration for `Ui.GridController.init`.
	GridControllerInit : FluentDataGrid.GridControllerInit

	## Column sticky pinning edge inside a `Ui.data_grid` (`Unpinned`, `PinLeft`, `PinRight`).
	ColumnPin : FluentDataGrid.ColumnPin

	## Direction for one term in a `Ui.MultiSort`.
	SortDirection : FluentDataGrid.SortDirection

	## One column in a multi-column sort specification.
	SortTerm : FluentDataGrid.SortTerm

	## Ordered list of active sort columns (primary sort first).
	MultiSort : FluentDataGrid.MultiSort

	## Gridline border policy (`NoGridLines`, `Horizontal`, `Vertical`, `Both`).
	GridLines : FluentDataGrid.GridLines

	## Fast flat text cell configuration for `Ui.GridColumnDef`.
	TextCellProps(ctx, k, v) : FluentDataGrid.TextCellProps(ctx, k, v)

	## Cell renderer (`TextCell` or arbitrary `CustomCell`).
	CellRenderer(ctx, k, v) : FluentDataGrid.CellRenderer(ctx, k, v)

	## Inline text editor configuration for `Ui.ColumnEditor`.
	TextEditorProps(ctx, k, v) : FluentDataGrid.TextEditorProps(ctx, k, v)

	## Inline numeric editor configuration for `Ui.ColumnEditor`.
	NumberEditorProps(ctx, k, v) : FluentDataGrid.NumberEditorProps(ctx, k, v)

	## Inline choice editor configuration for `Ui.ColumnEditor`.
	ChoiceEditorProps(ctx, k, v) : FluentDataGrid.ChoiceEditorProps(ctx, k, v)

	## Inline date editor configuration for `Ui.ColumnEditor`.
	DateEditorProps(ctx, k, v) : FluentDataGrid.DateEditorProps(ctx, k, v)

	## Inline toggle editor configuration for `Ui.ColumnEditor`.
	ToggleEditorProps(ctx, k, v) : FluentDataGrid.ToggleEditorProps(ctx, k, v)

	## Typed inline editor mounted when editing a cell (`ReadOnly`, `TextEditor`,
	## `NumberEditor`, `ChoiceEditor`, `DateEditor`, `ToggleEditor`, `CustomEditor`).
	ColumnEditor(ctx, k, v) : FluentDataGrid.ColumnEditor(ctx, k, v)

	## Full column declaration for `Ui.data_grid`.
	GridColumnDef(ctx, k, v) : FluentDataGrid.GridColumnDef(ctx, k, v)

	## Off-screen row match returned to UIA `IItemContainerProvider::FindItemByProperty`.
	FindRowMatch : FluentDataGrid.FindRowMatch

	## Keyed incremental table source (`Engine.table_view_counted`) for `Ui.data_grid`.
	TableSourceProps(st, ctx, q, k, v, s) : FluentDataGrid.TableSourceProps(st, ctx, q, k, v, s)

	## User-ordered incremental table source (`Engine.ordered_view_where_counted`) for `Ui.data_grid`.
	OrderedSourceProps(st, ctx, q, k, v) : FluentDataGrid.OrderedSourceProps(st, ctx, q, k, v)

	## Incremental data source (`TableSource` or `OrderedSource`) for `Ui.data_grid`.
	GridSource(st, ctx, q, k, v, s) : FluentDataGrid.GridSource(st, ctx, q, k, v, s)

	## Selection mode for `Ui.data_grid` (`NoSelection`, `SingleRow`, `MultiRow`, `CellRange`).
	GridSelectionMode(st, ctx, k) : FluentDataGrid.GridSelectionMode(st, ctx, k)

	## Props for `CellRange` selection mode on `Ui.data_grid`.
	CellRangeSelectionProps(ctx) : FluentDataGrid.CellRangeSelectionProps(ctx)

	## Props for `SingleRow` selection mode on `Ui.data_grid`.
	SingleRowSelectionProps(ctx) : FluentDataGrid.SingleRowSelectionProps(ctx)

	## Props for `MultiRow` checkbox selection mode on `Ui.data_grid`.
	MultiRowSelectionProps(st, ctx, k) : FluentDataGrid.MultiRowSelectionProps(st, ctx, k)

	## A committed text draft from an inline grid cell editor.
	CellEdit : { draft : Str }

	## A rectangular paste, in mounted view order with a one-based starting row.
	GridPaste : FluentDataGrid.GridPaste

	## Paste validation happens before an app can apply the batch.
	GridPasteError : FluentDataGrid.GridPasteError

	## Four semantic validation feedback tones plus the neutral cleared state.
	## Shared directly across `Ui` controls (`text_field`, `text_area`,
	## `combo_box`, `data_grid`, `date_field`) and `Forms` (`Forms.field`,
	## `Forms.Check`).
	Feedback : FluentControls.Feedback

	## Give each grid its own controller cell and a stable, nonempty `id` unique within its window.
	DataGridProps(st, ctx, q, k, v, s) : FluentDataGrid.DataGridProps(st, ctx, q, k, v, s)

	## Edit a keyed table with pinned columns and a scrolling window of rows.
	## Supply `TableSource` for a query or `OrderedSource` to preserve explicit row order.
	data_grid : DataGridProps(st, ctx, q, k, v, s) -> Elem(ctx)
		where [
			ctx.store : () -> Engine.Reach(ctx, st),
			k.is_eq : k, k -> Bool,
			k.to_hash : k, Hasher -> Hasher,
			q.is_eq : q, q -> Bool,
			s.order_relative_to : s, s -> [Before, Same, After],
		]
	data_grid = FluentDataGrid.data_grid

	## Export visible grid columns and stringified rows to RFC 4180 CSV via `Format.csv_table`,
	## honoring the controller's active column order.
	export_grid_csv : GridController, List({ key : Str, heading : Str }), List(List(Str)), Format.CsvProps -> Str
	export_grid_csv = FluentDataGrid.export_csv

	## A keyed tree item with an optional icon before its label and text tone.
	## The list order defines the order of siblings.
	TreeNode := { key : Str, label : Str, parent : [Root, ChildOf(Str)], icon : CommandIcon ?? NoIcon, tone : SemanticTone ?? Primary }

	## A flat tree entry with controlled expansion ready for `Ui.tree_view`.
	TreeItem : FluentCollections.TreeItem

	## A flat hierarchical grid row ready for `Ui.tree_grid`.
	TreeGridNode : FluentCollections.TreeGridNode

	## Choose whether a branch shows or hides its children.
	Expansion : [Expanded, Collapsed]

	## Use the key and requested state in `on_expand` to update the set of open branches.
	TreeExpansion : { key : Str, expansion : Expansion }

	## A nested tree written in the program: a branch has a key, a label
	## and children, and a leaf a key and a label.
	TreeLiteral := [Branch(Str, Str, List(TreeLiteral)), Leaf(Str, Str)]

	## Keep selection and expansion in app state. With `AutoRows`, the tree reserves space for eight rows by default.
	TreeViewProps(ctx) := {
		label : Signal(ctx, Str),
		selected : Signal(ctx, Selection),
		on_select : HandlerOf(ctx, Selection),
		on_expand : HandlerOf(ctx, TreeExpansion),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		visible_rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		density : Density ?? Standard,
		label_visibility : LabelVisibility ?? Visible,
	}

	## Display a hierarchy with a selection and a set of expanded branches.
	## Pass items from `Ui.tree_nodes`, `Ui.tree_literal`, or a `Signal(ctx, List(Ui.TreeItem))`.
	tree_view : TreeViewProps(ctx), Signal(ctx, List(TreeItem)) -> Elem(ctx)
	tree_view = |props, items| FluentCollections.tree_view(
		{
			label: props.label,
			selected: props.selected.map(fluent_selection),
			on_select: props.on_select.from_payload_by(Engine.const({}), |_, sel| ui_selection(sel)),
			on_toggle: props.on_expand,
			enabled: props.enabled,
			visible_rows: props.visible_rows,
			height: props.height,
			density: props.density,
			extra_attrs: [Engine.attr("label-visibility", label_visibility_word(props.label_visibility))],
		},
		items,
	)

	## Tree items combining a node list and an expanded-key set for `Ui.tree_view`.
	tree_nodes : Signal(ctx, List(TreeNode)), Signal(ctx, Set(Str)) -> Signal(ctx, List(TreeItem))
	tree_nodes = |nodes, expanded|
		{ nodes, expanded }.Signal.map(
			|{ nodes: items, expanded: open }|
				fresh_map(
					items,
					|item| FluentCollections.TreeItem.{
						key: item.key,
						label: item.label,
						parent: item.parent,
						icon: command_icon_display(item.icon),
						tone: item.tone,
						expanded: open.contains(item.key),
					},
				),
		)

	## Fixed tree items from a nested literal, with the branches whose keys
	## `expanded` holds open.
	tree_literal : List(TreeLiteral), Signal(ctx, Set(Str)) -> Signal(ctx, List(TreeItem))
	tree_literal = |items, expanded| tree_nodes(Engine.const(flatten_tree(items, Root)), expanded)

	## Supply columns, the selected key and handlers for selection and branch expansion.
	TreeGridProps(ctx) := {
		label : Signal(ctx, Str),
		columns : List(Column),
		selected : Signal(ctx, Selection),
		on_select : HandlerOf(ctx, Selection),
		on_expand : HandlerOf(ctx, TreeExpansion),
		on_activate : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		on_column_press : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		sort : Signal(ctx, ColumnSort) ?? Engine.const(Unsorted),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		visible_rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		density : Density ?? Standard,
		cell_font : CellFont ?? Default,
		label_visibility : LabelVisibility ?? Visible,
	}

	## Show a hierarchy with multiple columns. Update the nodes in response to
	## `on_expand` and keep each row’s key stable when its position changes.
	tree_grid : TreeGridProps(ctx), Signal(ctx, List(TreeGridNode)) -> Elem(ctx)
	tree_grid = |props, nodes| FluentCollections.tree_grid(
		{
			label: props.label,
			columns: fresh_map(props.columns, fluent_list_column),
			selected: props.selected.map(fluent_selection),
			on_select: props.on_select.from_payload_by(Engine.const({}), |_, sel| ui_selection(sel)),
			on_toggle: props.on_expand,
			on_activate: props.on_activate,
			sort: props.sort,
			on_sort: props.on_column_press,
			enabled: props.enabled,
			visible_rows: props.visible_rows,
			height: props.height,
			density: props.density,
			cell_font: props.cell_font,
			extra_attrs: [Engine.attr("label-visibility", label_visibility_word(props.label_visibility))],
		},
		nodes,
	)

	## Draw one element per row of a table, ordered by `sort` (ties keep the
	## order their keys entered the table): the common case of `Engine.table_view`
	## that keeps every row. A write to some rows costs those rows. Use it for the
	## options of a combo box or list box, the rows of a list view or data grid,
	## and the nodes of a tree view.
	rows_by : Engine.Cell(st, Engine.Table(k, v)), (k, v -> s), (Signal(Engine.ViewRow(ctx, k), k), Engine.State(Engine.ViewRow(ctx, k), v) -> Elem(Engine.ViewRow(ctx, k))) -> Elem(ctx)
		where [ctx.store : () -> Engine.Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
	rows_by = |table, sort, template|
		Engine.table_view(
			table,
			{ query: Engine.const({}), plan: |_| { keep: |_, _| Bool.True, sort }, window: Engine.const(Engine.every_row) },
			template,
		)

	## Receive handles for the files selected by the user.
	FileButtonProps(ctx) := {
		on_files : Engine.FilesHandler(ctx),
		selection : [SingleFile, MultipleFiles] ?? SingleFile,
		filters : List(Files.FileFilter) ?? [],
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		icon : Signal(ctx, CommandIcon) ?? Engine.const(NoIcon),
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Engine.const(""),
	}

	## Open the native Windows file picker. Requires `Grants.files`.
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

	## Handle the chosen folder in `on_folder`. A disabled button cannot open the picker.
	FolderButtonProps(ctx) := {
		on_folder : HandlerOf(ctx, Files.FolderSelection),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		icon : Signal(ctx, CommandIcon) ?? Engine.const(NoIcon),
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Engine.const(""),
	}

	## Open the native Windows folder picker. Requires `Grants.files`. Cancelling preserves the current selection.
	folder_button : Signal(ctx, Str), FolderButtonProps(ctx) -> Elem(ctx)
	folder_button = |title, props| {
		handler = props.on_folder.from_payload_by(
			Engine.const({}),
			|_, { files, refused }| match (files, refused) {
				([file], 0) => FolderChosen(FilesInternal.folder_from_file(file))
				_ => FolderRefused(Unavailable)
			},
		)
		FluentControls.hosted_host_button(
			title,
			{
				spec_kind: "folder-button",
				enabled: props.enabled,
				icon: props.icon,
				emphasis: props.emphasis,
				tooltip: props.tooltip,
				extra_attrs: [Engine.on_files(Change, handler)],
			},
		)
	}

	## Open the native Windows Save As dialog and deliver a deferred `Files.SaveTarget`.
	SaveFileButtonProps(ctx) := {
		on_save : HandlerOf(ctx, Files.SaveFileButtonResult),
		suggested_name : Signal(ctx, Str) ?? Engine.const(""),
		filters : List(Files.FileFilter) ?? [],
		default_extension : [NoDefaultExtension, Extension(Str)] ?? NoDefaultExtension,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		icon : Signal(ctx, CommandIcon) ?? Engine.const(NoIcon),
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Engine.const(""),
	}

	## Open the native Windows Save As dialog without creating or truncating on
	## disk until `target.write(...)` is called. Requires `Grants.files`.
	save_file_button : Signal(ctx, Str), SaveFileButtonProps(ctx) -> Elem(ctx)
	save_file_button = |title, props| {
		handler = props.on_save.from_payload_by(
			Engine.const({}),
			|_, { files, refused }| match (files, refused) {
				([file], 0) => SaveTargetChosen(FilesInternal.save_target_from_file(file))
				([], 0) => SaveTargetCancelled
				(_, 1) => SaveTargetRefused(NotGranted)
				(_, 2) => SaveTargetRefused(NotAllowed)
				(_, 3) => SaveTargetRefused(AccessDenied)
				(_, 4) => SaveTargetRefused(InvalidName)
				(_, 6) => SaveTargetRefused(Refused)
				_ => SaveTargetRefused(Unavailable)
			},
		)
		base = [
			Engine.attr_s("suggested-name", props.suggested_name),
			Engine.attr(
				"default-extension",
				match props.default_extension {
					NoDefaultExtension => ""
					Extension(ext) => ext
				},
			),
			Engine.on_files(Change, handler),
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
				spec_kind: "save-file-button",
				enabled: props.enabled,
				icon: props.icon,
				emphasis: props.emphasis,
				tooltip: props.tooltip,
				extra_attrs,
			},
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

	## Mount content inside a native Explorer file drop target. Requires `Grants.files`.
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

	## Describe an informative graphic or omit a decorative graphic from accessibility views.
	GraphicDescription(ctx) := [Described(GraphicDescriptionProps(ctx)), Decorative]

	## Give the graphic a short accessible name. Add `details` when the label alone cannot convey the data.
	GraphicDescriptionProps(ctx) := {
		label : Signal(ctx, Str),
		details : Signal(ctx, [NoDetails, Details(Str)]) ?? Engine.const(NoDetails),
	}

	## Read-only surfaces stay out of keyboard traversal by default.
	SurfaceInput(ctx) := [ReadOnly, Interactive(SurfaceInputProps(ctx))]

	## Enable pointer and keyboard input independently. Both are off by default.
	SurfaceInputProps(ctx) := {
		pointer : [NoPointer, Pointer(PointerProps(ctx))] ?? NoPointer,
		keys : [NoKeys, FocusedKeys(FocusedKeyProps(ctx))] ?? NoKeys,
	}

	## Set `CaptureOnPress` to follow drags outside the zone. `LatestMove` coalesces motion events.
	PointerProps(ctx) := {
		zone : Str,
		down : [NoHandler, Handle(HandlerOf(ctx, Engine.Pointer))] ?? NoHandler,
		move : [NoHandler, Handle(HandlerOf(ctx, Engine.Pointer))] ?? NoHandler,
		up : [NoHandler, Handle(HandlerOf(ctx, Engine.Pointer))] ?? NoHandler,
		cancel : [NoHandler, Handle(HandlerOf(ctx, Engine.Pointer))] ?? NoHandler,
		capture : [NoCapture, CaptureOnPress] ?? NoCapture,
		move_policy : [EveryMove, LatestMove] ?? EveryMove,
	}

	## Describe the keys to listen for while the surface has focus and handle each match.
	FocusedKeyProps(ctx) := { key : Engine.KeyProps(ctx), handle : HandlerOf(ctx, Engine.Key) }

	## An image's accessible label and dimensions in device-independent pixels.
	AssetImageProps(ctx) := { description : GraphicDescription(ctx), width : U32, height : U32, fit : [Stretch, Contain] ?? Stretch }

	## Show a packaged PNG, JPEG, or BMP asset (`Ui.asset(...)`). Requires
	## `Grants.image_codecs`. An empty path clears the image.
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
	Raster : RasterInternal.Raster

	## `raster` reports the first three cases. `decode_image` reports the rest:
	## `Unavailable` when no decoder is available, `TimedOut` when decoding took
	## longer than 15 seconds, and `Refused` when the request was not admitted or
	## the host could not run it.
	RasterError : [InvalidDimensions, InvalidBytes, TooLarge, UnsupportedFormat, Unreadable, DecodeFailed, Unavailable, TimedOut, Refused]

	## Supply four bytes per pixel in RGBA order, starting at the top left and reading across each row.
	RasterProps : { width : U32, height : U32, rgba : List(U8) }

	## Use `NoImage` to clear the surface or `RasterImage` to display pixel data.
	ImageSource : [NoImage, RasterImage(Raster)]

	## Set the display dimensions in DIPs. `Contain` preserves the aspect ratio and `Stretch` fills the box.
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
		raster_input = with_raster_binding(source, |bind, attachment| Engine.element("ui-image-raster", [bind], [attachment]))
		FluentLayout.hosted_image({
			description: fluent_graphic_description(props.description),
			width: props.width,
			height: props.height,
			fit: props.fit,
			present: source.map(|current| current != NoImage),
			extra_attrs: surface_input(props.input),
			attachments: [raster_input],
		})
	}

	## Validate a top-down row-major RGBA raster before displaying it. Width and
	## height must be in `1..=8192`, total pixels at most `8,388,608` (8 MP), and
	## `rgba.len()` must equal `width * height * 4`.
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
			Ok(RasterInternal.from_raw(props))
		}
	}

	## Decode a PNG, JPEG, or BMP file capability off the UI thread. Requires
	## `Grants.image_codecs` (times out after 15 seconds).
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

	## Texture input for a shader's t0 or t1 slot.
	ShaderTexture := [NoTexture, AssetTexture(Str), RasterTexture(Raster)]

	## Match a shader uniform by name. An explicit value takes precedence over the corresponding built-in value.
	ShaderParameter := { name : Str, value : F32 }

	## A running shader advances while visible. A cap limits presentations per
	## second to 1–240. DisplaySync follows the display refresh rate.
	## Uncapped benchmarks shader throughput at the view's resolution. It can
	## consume substantial GPU power. The screen shows only a preview.
	ShaderAnimation(ctx) := {
		playback : Signal(ctx, [Running, Paused]),
		max_fps : [DisplaySync, Cap(U32), Uncapped] ?? DisplaySync,
	}

	## Average render rate and interval over the last half second of playback.
	## In Uncapped mode these include offscreen frames that the monitor skips.
	ShaderStats : { frames_per_sec : F32, frame_duration_ms : F32 }

	## Give the packaged shader an accessible description and a display size. The default clock is static and filtering is linear.
	ShaderViewProps(ctx) := {
		clock : [Static, Animated(ShaderAnimation(ctx))] ?? Static,
		pointer_uniforms : [Disabled, Enabled] ?? Disabled,
		on_stats : [Ignore, Handle(HandlerOf(ctx, ShaderStats))] ?? Ignore,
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

	## Draw a precompiled `ps_5_0` pixel shader with `Grants.direct3d`.
	## Static views bake once per change. Animated views can read `time` and
	## `dt` in seconds and `frame` in b0. Enable pointer uniforms to read
	## `mouse_x` and `mouse_y` in 0–1 surface coordinates and `mouse_down`
	## as 0 or 1. Explicit parameters take precedence over built-ins.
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
		extra_attrs: surface_input(props.input).concat(shader_attrs(props)),
		attachments: [shader_raster("0", props.texture), shader_raster("1", props.second_texture)],
	})
}

shader_attrs : Ui.ShaderViewProps(ctx) -> List(Engine.Attr(ctx))
shader_attrs = |props| match props.clock {
	Static => []
	Animated(animation) => {
		stats = match props.on_stats {
			Ignore => []
			Handle(handler) => [
				Engine.attr("shader-stats", "enabled"),
				Engine.on("shader-stats", handler.from_payload_by(Engine.const({}), |_, payload| decode_shader_stats(payload))),
			]
		}
		[
			Engine.attr_s("shader-clock", animation.playback.map(|state| if (state == Running) "running" else "paused")),
			Engine.attr(
				"shader-fps",
				match animation.max_fps {
					DisplaySync => "display"
					Uncapped => "uncapped"
					Cap(fps) => fps.to_str()
				},
			),
			Engine.attr("shader-pointer", if (props.pointer_uniforms == Enabled) "enabled" else "disabled"),
		].concat(stats)
	}
}

decode_shader_stats : Str -> Ui.ShaderStats
decode_shader_stats = |payload| match payload.split_on(",") {
	[rate, interval] => match (F32.from_str(rate), F32.from_str(interval)) {
		(Ok(frames_per_sec), Ok(frame_duration_ms)) => { frames_per_sec, frame_duration_ms }
		_ => crash "Invalid shader frame measurements"
	}
	_ => crash "Expected a shader frame rate and interval"
}

## The frame interval uses milliseconds.
expect decode_shader_stats("50,20") == { frames_per_sec: 50.0, frame_duration_ms: 20.0 }

## Apply input declarations to a custom surface's element.
surface_input : Ui.SurfaceInput(ctx) -> List(Engine.Attr(ctx))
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

## Bind raster data to a native image or shader slot through a host service command.
with_raster_binding : Signal(ctx, Ui.ImageSource), (Engine.Attr(Engine.In(ctx, U64)), Elem(Engine.In(ctx, U64)) -> Elem(Engine.In(ctx, U64))) -> Elem(ctx)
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
	RasterImage(raster) => match RasterInternal.data(raster) {
		Raw({ width, height, rgba }) => EngineHost.service_command({
			kind: bind_raster_kind,
			payload: ServiceWire.put_u32(ServiceWire.put_u32(ServiceWire.put_u32(ServiceWire.put_u64([], binding).append(1), width), height), rgba.len().to_u32_wrap()).concat(rgba),
			handles: [],
		})
		Decoded(file) => {
			{ start, len, .. } = FileInternal.file_ref(file)
			EngineHost.service_command({
				kind: bind_raster_kind,
				payload: ServiceWire.put_u64(ServiceWire.put_u64(ServiceWire.put_u64([], binding).append(2), start), len),
				handles: [FileInternal.blob_handle(file)],
			})
		}
	}
}

read_decoded_image : EngineHost.ServiceOutcome -> Try(Ui.Raster, Ui.RasterError)
read_decoded_image = |outcome| match outcome {
	Answered({ tag: 42, payload, handles: [handle] }) =>
		Ok(RasterInternal.from_decoded(FileInternal.decode_single_snapshot(payload, handle) ?? crash "contract: malformed decoded image result"))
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
	FixedColumns(count) => "repeat(${count.max(1).min(128).to_str()},minmax(0px,1fr))"
	AutoFill({ min_width }) => "repeat(auto-fill,minmax(${min_width.max(1).to_str()}px,1fr))"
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
		and grids == [
			"repeat(3,minmax(0px,1fr))",
			"repeat(1,minmax(0px,1fr))",
			"repeat(auto-fill,minmax(220px,1fr))",
			"repeat(auto-fill,minmax(1px,1fr))",
		]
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
	min_width: column.min_width,
	max_width: column.max_width,
	align: column.align,
	numerals: column.numerals,
	font: column.font,
}

fluent_grid_column : Ui.Column, Bool -> FluentDataGrid.GridColumn
fluent_grid_column = |column, sortable| FluentDataGrid.GridColumn.{
	key: column.key,
	heading: column.heading,
	width: column.width,
	align: column.align,
	numerals: column.numerals,
	font: column.font,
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
			listed = Ui.tree_nodes(
				Engine.const([
					Ui.TreeNode.{ key: "docs", label: "Documents", parent: Root, icon: IconGlyph(Folder) },
					Ui.TreeNode.{ key: "cv", label: "CV.docx", parent: ChildOf("docs"), icon: IconAsset("doc.ico") },
				]),
				Engine.const(Set.single("docs")),
			)
			Ui.tree_view({ label: Engine.const("Files"), selected: Engine.const(NoSelection), on_select, on_expand }, listed)
		},
	)
	Bool.True
}

column_width_word : Ui.ColumnWidth -> Str
column_width_word = |width| match width {
	Auto => "auto"
	FitContent => "fit-content"
	Fixed(dip) => dip.to_str()
	Fill => "fill"
	Weighted(weight) => "fill:${weight.max(1).to_str()}"
}

density_word : Ui.Density -> Str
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
		column_width_word(FitContent),
		column_width_word(Fixed(120)),
		column_width_word(Fill),
		column_width_word(Weighted(3)),
		column_width_word(Weighted(0)),
	]
	actual == ["auto", "fit-content", "120", "fill", "fill:3", "fill:1"]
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
	Time(time) => {
		p = time.parts()
		match FluentPickers.CivilTime.from_parts({ hour: p.hour, minute: p.minute, second: p.second }) {
			Ok(converted) => Time(converted)
			Err(_) => NoTime
		}
	}
}

ui_time_selection : FluentPickers.TimeSelection -> Ui.TimeSelection
ui_time_selection = |selection| match selection {
	NoTime => NoTime
	Time(time) => {
		p = time.parts()
		match Ui.CivilTime.from_parts({ hour: p.hour, minute: p.minute, second: p.second }) {
			Ok(converted) => Time(converted)
			Err(_) => NoTime
		}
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
	Info(message) | Warning(message) | Invalid(message) | Success(message) => message
}

## Text field input modes map to the wire words expected by the Windows host.
expect input_mode_word(PlainText) == "plain"

## Password mode encodes as "password" so the host enables ES_PASSWORD masking.
expect input_mode_word(Password) == "password"

## Clear feedback encodes as an empty string and all four semantic tones preserve their message.
expect feedback_text(Clear) == ""
	and feedback_text(Info("Tip")) == "Tip"
	and feedback_text(Warning("Check")) == "Check"
	and feedback_text(Invalid("Required")) == "Required"
	and feedback_text(Success("Saved")) == "Saved"

fluent_feedback : Ui.Feedback -> FluentControls.Feedback
fluent_feedback = |feedback| feedback

decode_copy_result : Str -> Ui.CopyResult
decode_copy_result = |report| match report {
	"copied" => Copied
	"not-granted" => NotGranted
	"not-allowed" => NotAllowed
	"invalid" => InvalidText
	"too-large" => TooLarge
	_ => Unavailable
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

## Encode the canonical 8-segment `scheme;accent;palette;caption;font;border;corners;density`
## appearance string for the host. Each field is `system` or a value:
## `light`/`dark`, `r,g,b`, six `/`-separated colors (light window, surface,
## text, then dark), `accent`/`r,g,b`, `packaged|face|family|asset`,
## `system`/`accent`/`none`/`r,g,b`, `system`/`rounded`/`small-rounded`/`square`,
## and `compact`/`standard`/`comfortable`.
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
	density = density_word(appearance.density)
	"${scheme};${accent};${palette};${caption};${font};${border};${corners};${density}"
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

## Default appearance encodes to the canonical eight-segment wire format.
expect appearance_word({}) == "system;system;system;system;system;system;system;standard"

## Backdrops encode separately from the appearance word, with shader parameters on their own lines.
expect {
	materials = [Solid, Mica, MicaAlt, Acrylic].map(backdrop_word)
	bare = backdrop_word(ShaderBackdrop({ shader: "glow.cso" }))
	tuned = backdrop_word(ShaderBackdrop({ shader: "glow.cso", parameters: [{ name: "hue", value: 0.5 }, { name: "strength", value: 2 }] }))
	materials == ["solid", "mica", "mica-alt", "acrylic"]
		and bare == "shader\nglow.cso"
		and tuned == "shader\nglow.cso\nhue=0.5\nstrength=2"
		and appearance_word({ backdrop: Mica }) == "system;system;system;system;system;system;system;standard"
}

## Custom dark scheme, accent, accent caption, and density encode cleanly in 8 segments.
expect appearance_word({ scheme: Dark, accent: CustomAccent({ red: 1, green: 2, blue: 3 }), caption: AccentCaption, density: Compact }) == "dark;1,2,3;system;accent;system;system;system;compact"

## Custom light/dark palette tokens and custom caption encode cleanly.
expect {
	tokens = |n| { window: { red: n, green: n, blue: n }, surface: { red: n, green: 0, blue: 0 }, text: { red: 0, green: 0, blue: n } }
	word = appearance_word({ scheme: Light, palette: CustomPalette({ light: tokens(9), dark: tokens(8) }), caption: CustomCaption({ red: 4, green: 5, blue: 6 }) })
	word == "light;system;9,9,9/9,0,0/0,0,9/8,8,8/8,0,0/0,0,8;4,5,6;system;system;system;standard"
}

## Packaged appearance fonts encode in the fifth segment with percent-escaped family and asset.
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
	plain == "dark;system;system;system;packaged|regular|App Sans|fonts/App-Regular.ttf;system;system;standard"
		and escaped == "system;system;system;system;packaged|bold-italic|A%7CB%3BC%25D|fonts/100%25%7Csemi%3Bbold.ttf;system;system;standard"
}

## Button emphasis maps Standard, Accent, Subtle, and Critical to wire words.
expect [Standard, Accent, Subtle, Critical].map(button_emphasis_word) == ["standard", "accent", "subtle", "critical"]

## Appearance border, corners, and density encode in segments six, seven, and eight.
expect {
	accent_rounded = appearance_word({
		scheme: Dark,
		border: AccentBorder,
		corners: Rounded,
		density: Compact,
	})
	custom_small = appearance_word({
		font: PackagedFont({ asset: "fonts/App.otf", family: "App Sans" }),
		border: CustomBorder({ red: 12, green: 34, blue: 56 }),
		corners: SmallRounded,
	})
	none_square = appearance_word({
		border: NoBorder,
		corners: Square,
		density: Comfortable,
	})
	accent_rounded == "dark;system;system;system;system;accent;rounded;compact"
		and custom_small == "system;system;system;system;packaged|regular|App Sans|fonts/App.otf;12,34,56;small-rounded;standard"
		and none_square == "system;system;system;system;system;none;square;comfortable"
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
				Engine.const([]),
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
	Document => "document"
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

## Tab styles encode Underline, Segmented, and Document for the native tab painter.
expect tab_style_word(Underline) == "underline" and tab_style_word(Segmented) == "segmented" and tab_style_word(Document) == "document"

## Drop target styles encode DropZone and Borderless for the native drop zone.
expect drop_style_word(DropZone) == "drop-zone" and drop_style_word(Borderless) == "borderless"
command_icon_path : Ui.CommandIcon -> Str
command_icon_path = IconInternal.command_icon_wire

command_icon_display : Ui.CommandIcon -> Str
command_icon_display = |icon| match icon {
	NoIcon => ""
	IconAsset(path) => path
	IconGlyph(glyph) => "glyph:${FluentControls.glyph_to_str(glyph)}"
}

window_title : Ui.WindowTitle -> Str
window_title = |title| match title {
	AppTitle => "app"
	Title(text) => "text:${text}"
}

window_visibility_word : Ui.WindowVisibility -> Str
window_visibility_word = |vis| match vis {
	Visible => "visible"
	Hidden => "hidden"
	Minimized => "minimized"
}

clamp_bound_dip : U32 -> U32
clamp_bound_dip = |dip|
	if dip < 1 {
		1
	} else if dip > 16384 {
		16384
	} else {
		dip
	}

bound_dim_word : Ui.BoundDim -> Str
bound_dim_word = |dim| match dim {
	Unconstrained => "unconstrained"
	Dip(dip) => clamp_bound_dip(dip).to_str()
}

window_bounds_word : Ui.WindowBounds -> Str
window_bounds_word = |bounds| match bounds {
	Unbounded => "unbounded"
	Constrained({ width, height }) => match (width, height) {
		(Unconstrained, Unconstrained) => "unbounded"
		_ => "${bound_dim_word(width)},${bound_dim_word(height)}"
	}
}

close_listener : HandlerOf(ctx, {}) -> Engine.Attr(ctx)
close_listener = |handler| Engine.on("close-request", handler.from_payload_by(Engine.const({}), |_, _| {}))

minimize_listener : HandlerOf(ctx, {}) -> Engine.Attr(ctx)
minimize_listener = |handler| Engine.on("minimize-request", handler.from_payload_by(Engine.const({}), |_, _| {}))

placement_listener : HandlerOf(ctx, Ui.WindowPlacement) -> Engine.Attr(ctx)
placement_listener = |handler| Engine.on(
	"window-placement",
	handler.from_payload_by(
		Engine.const({}),
		|_, raw| Ui.decode_window_placement(raw) ?? crash "contract: malformed window-placement payload",
	),
)

tray_event_listener : HandlerOf(ctx, Tray.Event) -> Engine.Attr(ctx)
tray_event_listener = |handler| Engine.on(
	"tray-event",
	handler.from_payload_by(
		Engine.const({}),
		|_, raw| Tray.decode_event(raw) ?? crash "contract: malformed tray-event payload",
	),
)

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
	with_raster_binding(source, |binding, attachment|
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
	font: props.font,
	width: props.width,
}

encode_file_filters : List(Files.FileFilter) -> Str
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
			low = I64.from_str(low_text) ? |_| InvalidRangePayload
			high = I64.from_str(high_text) ? |_| InvalidRangePayload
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

## Pure-Roc `Ui.data_grid` mounts virtualized `prim-scroll`, sticky headers, tabular numerals, and `Ui.export_grid_csv` via `Format.csv_table`.
expect {
	init_rows = match Engine.Table.from_list([{ key: 1.U64, row: { sku: "A1", total: 100.U64 } }]) {
		Ok(t) => t
		Err(_) => Engine.Table.empty({})
	}
	store = Engine.store(
		UiGridSmoke,
		{
			orders: Engine.table(init_rows),
			grid: Engine.cell(Ui.GridController.init({})),
		}.Engine.Cells,
	)
	cells = store.cells()
	bytes = Engine.mounts(
		Engine.program_store(
			{},
			|_| store,
			|_| Ui.data_grid({
				id: "example",
				label: Engine.const("Orders"),
				controller: cells.grid,
				source: TableSource({
					table: cells.orders,
					query: Engine.const({}),
					plan: |_| { keep: |_, _| Bool.True, sort: |k, _| k },
					row_key: |k| k.to_str(),
				}),
				columns: [
					{ key: "sku", heading: "SKU", width: Fill, sortable: Bool.True, cell: TextCell({ value: |_, r| r.signal().map(|o| o.sku) }) },
					{ key: "total", heading: "Total", width: Fixed(100), align: End, numerals: Tabular, cell: TextCell({ value: |_, r| r.signal().map(|o| o.total.to_str()) }) },
				],
			}),
		),
	)
	csv = Ui.export_grid_csv(Ui.GridController.init({}), [{ key: "sku", heading: "SKU" }, { key: "total", heading: "Total" }], [["A1", "100"]], { line_ending: Lf })
	bytes > 0 and csv == "SKU,Total\nA1,100"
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
				Engine.const([
					Ui.list_group("Q1 2026", { key: "q1" }),
					Ui.list_row({ key: "r1" }, [Ui.list_cell("Jan", {})]),
				]),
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
		and ui_wire_contains(list_group_bytes, "list-group")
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

	FluentLayout.encode_a11y_announce(worker_ev) == "3|polite|action-completed|roc.worker.reconcile|Reconciliation complete"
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

## Folder button accepts defaulted props as well as explicit enabled, icon, and emphasis options.
expect {
	_ = Engine.state(
		{},
		|local| {
			on_folder = local.set_value(|_, _| {})
			defaulted = Ui.folder_button(Engine.const("Pick folder"), { on_folder: on_folder })
			styled = Ui.folder_button(
				Engine.const("Choose & Open"),
				{
					on_folder,
					enabled: Engine.const(Bool.False),
					icon: Engine.const(IconGlyph(Folder)),
					emphasis: Critical,
				},
			)
			Ui.vstack({}, [defaulted, styled])
		},
	)
	Bool.True
}

## `Ui.anchored_tooltip` and `Ui.anchored_flyout` mount coordinate-anchored Fluent 2 overlays cleanly.
expect {
	bytes = ui_mount_wire_bytes(
		|| Engine.state(
			Bool.True,
			|open| Ui.vstack(
				{},
				[
					Ui.anchored_tooltip(
						{
							open: open.signal(),
							anchor: Engine.const(Ui.AnchorRect.{ x: 120.0, y: 64.0, w: 12.0, h: 12.0 }),
							placement: TopStart,
							gap_dip: 6,
						},
						Ui.text(Engine.const("Hover value")),
					),
					Ui.anchored_flyout(
						{
							open: open.signal(),
							anchor: Engine.const(Ui.AnchorRect.{ x: 200.0, y: 80.0 }),
							on_dismiss: open.set_value(|_, _| Bool.False),
							space: WindowSpace,
							placement: Right,
						},
						Ui.text(Engine.const("Inspector")),
					),
				],
			),
		),
	)
	ui_wire_contains(bytes, "overlay-anchor-rect")
		and ui_wire_contains(bytes, "overlay-anchor-space")
		and ui_wire_contains(bytes, "overlay-gap-dip")
		and ui_wire_contains(bytes, "120,64,12,12")
		and ui_wire_contains(bytes, "window")
}

## `Ui.decode_window_placement` parses negative multi-monitor coordinates and all four window modes,
## while rejecting out-of-range DIP sizes, zero DPI, and malformed payloads.
expect {
	[
		Ui.decode_window_placement("-1200,80,1024,720,maximized,144") == Ok({ x: -1200, y: 80, width: 1024, height: 720, mode: Maximized, dpi: 144 }),
		Ui.decode_window_placement("0,0,800,600,normal,96") == Ok({ x: 0, y: 0, width: 800, height: 600, mode: Normal, dpi: 96 }),
		Ui.decode_window_placement("10,-40,1280,720,minimized,120") == Ok({ x: 10, y: -40, width: 1280, height: 720, mode: Minimized, dpi: 120 }),
		Ui.decode_window_placement("0,0,1920,1080,fullscreen,192") == Ok({ x: 0, y: 0, width: 1920, height: 1080, mode: Fullscreen, dpi: 192 }),
		Ui.decode_window_placement("1,2,0,100,normal,96") == Err(InvalidPlacementPayload),
		Ui.decode_window_placement("1,2,16385,100,normal,96") == Err(InvalidPlacementPayload),
		Ui.decode_window_placement("1,2,100,100,normal,0") == Err(InvalidPlacementPayload),
		Ui.decode_window_placement("1,2,100,100,bogus,96") == Err(InvalidPlacementPayload),
		Ui.decode_window_placement("1,2,100") == Err(InvalidPlacementPayload),
	]
		== List.repeat(True, 9)
}

## Upgraded `Ui.CivilTime` seconds, `Ui.date_field`, `Ui.time_field`, `Ui.text_field` adornments/counter,
## and `I64`/`F64` `Ui.range_slider` / `Ui.range_slider_f64` mount cleanly.
expect {
	t_sec = Ui.CivilTime.from_parts({ hour: 14, minute: 30, second: 45 })
	bytes = Engine.mounts(
		Engine.program(
			|| Engine.state(
				{
					text: "hello",
					d: NoDate,
					t: NoTime,
					ri: { low: 10.I64, high: 90.I64 },
					rf: { low: 0.25.F64, high: 0.75.F64 },
				},
				|local| Ui.vstack(
					{ spacing: 8 },
					[
						Ui.text_field(
							local.signal().map(|s| s.text),
							{
								label: Engine.const("Code"),
								leading: TextAffix("#"),
								max_length: MaxChars(20),
								show_counter: Bool.True,
								feedback: Engine.const(Success("Valid")),
								on_input: local.set_value(|s, text| { ..s, text }),
							},
						),
						Ui.date_field(
							local.signal().map(|s| s.d),
							{
								label: Engine.const("Invoice date"),
								first_day_of_week: Monday,
								show_today: Bool.True,
								show_clear: Bool.True,
								feedback: Engine.const(Warning("Past due")),
								on_change: local.set_value(|s, d| { ..s, d }),
							},
						),
						Ui.time_field(
							local.signal().map(|s| s.t),
							{
								label: Engine.const("Dispatch"),
								precision: Seconds,
								second_increment: 15,
								use_24_hour: Bool.True,
								on_change: local.set_value(|s, t| { ..s, t }),
							},
						),
						Ui.range_slider(
							local.signal().map(|s| s.ri),
							{
								label: Engine.const("Quantity"),
								range: { min: 0, max: 100 },
								step: 5,
								ticks: BottomRight,
								tick_frequency: 25,
								show_value_tooltip: Bool.True,
								on_change: local.set_value(|s, ri| { ..s, ri }),
								on_change_committed: Handle(local.set_value(|s, ri| { ..s, ri })),
							},
						),
						Ui.range_slider_f64(
							local.signal().map(|s| s.rf),
							{
								label: Engine.const("Ratio"),
								range: { min: 0.0, max: 1.0 },
								step: 0.05,
								precision: 2,
								ticks: TopLeft,
								tick_frequency: 0.25,
								show_value_tooltip: Bool.True,
								on_change: local.set_value(|s, rf| { ..s, rf }),
								on_change_committed: Handle(local.set_value(|s, rf| { ..s, rf })),
							},
						),
					],
				),
			),
		),
	)
	t_sec.map_ok(|tm| tm.to_iso()) == Ok("14:30:45")
		and bytes > 0
}

## `window_bounds_word` encodes `Unbounded`, single-axis `Constrained`, two-axis `Constrained`,
## and clamps `Dip` dimensions into `1..=16384`; `Ui.window` wires `min-size` and `max-size` attrs.
expect {
	min_bounds : Ui.WindowBounds
	min_bounds = Constrained({ width: Dip(640), height: Dip(480) })
	max_bounds : Ui.WindowBounds
	max_bounds = Constrained({ width: Dip(960) })
	height_only : Ui.WindowBounds
	height_only = Constrained({ height: Dip(360) })
	both_open : Ui.WindowBounds
	both_open = Constrained({})
	clamped_bounds : Ui.WindowBounds
	clamped_bounds = Constrained({ width: Dip(0), height: Dip(99999) })

	win_bytes = ui_mount_wire_bytes(
		|| Ui.window(
			{
				min_size: Engine.const(min_bounds),
				max_size: Engine.const(max_bounds),
			},
			Ui.text(Engine.const("Bounded")),
		),
	)
	default_bytes = ui_mount_wire_bytes(|| Ui.window({}, Ui.text(Engine.const("Unbounded"))))

	[
		window_bounds_word(Unbounded) == "unbounded",
		window_bounds_word(both_open) == "unbounded",
		window_bounds_word(min_bounds) == "640,480",
		window_bounds_word(max_bounds) == "960,unconstrained",
		window_bounds_word(height_only) == "unconstrained,360",
		window_bounds_word(clamped_bounds) == "1,16384",
		ui_wire_contains(win_bytes, "min-size"),
		ui_wire_contains(win_bytes, "640,480"),
		ui_wire_contains(win_bytes, "max-size"),
		ui_wire_contains(win_bytes, "960,unconstrained"),
		ui_wire_contains(default_bytes, "unbounded"),
	]
		== List.repeat(True, 11)
}

## `Ui.Column` forwards `font: Monospace` and `Ui.list_view` forwards `cell_font: PackagedFont(...)`.
expect {
	col : Ui.Column
	col = { key: "delta", heading: "Delta", width: FitContent, align: End, numerals: Tabular, font: Monospace }
	fc = fluent_list_column(col)
	gc = fluent_grid_column(col, Bool.True)
	lv_bytes = ui_mount_wire_bytes(
		|| Engine.state(
			NoSelection,
			|local| Ui.list_view(
				{
					label: Engine.const("Figures"),
					columns: [
						{ key: "label", heading: "Label", width: Fill },
						col,
					],
					selected: local.signal(),
					on_select: local.set_value(|_, next| next),
				},
				Engine.const([
					Ui.list_row({ key: "r1" }, [Ui.list_cell("Total", {}), Ui.list_cell("$12.50", {})]),
				]),
			),
		),
	)
	packaged_bytes = ui_mount_wire_bytes(
		|| Engine.state(
			NoSelection,
			|local| Ui.list_view(
				{
					label: Engine.const("Figures"),
					columns: [
						{ key: "label", heading: "Label", width: Fill },
						{ key: "amount", heading: "Amount", width: FitContent, align: End, numerals: Tabular },
					],
					selected: local.signal(),
					on_select: local.set_value(|_, next| next),
					cell_font: PackagedFont({ asset: "fonts/FiraCode-Regular.ttf", family: "Fira Code" }),
				},
				Engine.const([
					Ui.list_row({ key: "r1" }, [Ui.list_cell("Total", {}), Ui.list_cell("12.50", {})]),
				]),
			),
		),
	)
	fc.font == Monospace
		and gc.font == Monospace
		and ui_wire_contains(lv_bytes, "monospace")
		and ui_wire_contains(packaged_bytes, "fonts/FiraCode-Regular.ttf")
		and ui_wire_contains(packaged_bytes, "Fira Code")
}

## A label preserves the requested optical size when it reaches the layout engine.
expect {
	props = fluent_text_props({ font: PackagedFont({ family: "Example", asset: "test.ttf", size_scale_pct: 92 }) })
	match props.font {
		PackagedFont(face) => face.size_scale_pct == 92
		SystemFont => Bool.False
	}
}

## `Ui.copy_html_button`, `Ui.save_file_button`, and `Ui.TreeNode` tone forward expected wire attributes.
expect {
	copy_html_bytes = ui_mount_wire_bytes(
		|| Engine.state(
			"",
			|local| Ui.copy_html_button(
				Engine.const("Copy Table"),
				{
					html: Engine.const("<table><tr><td>A</td></tr></table>"),
					text: Engine.const("A"),
					on_result: local.set_value(|_, res| Str.inspect(res)),
				},
			),
		),
	)
	save_btn_bytes = ui_mount_wire_bytes(
		|| Engine.state(
			"",
			|local| Ui.save_file_button(
				Engine.const("Export Zip"),
				{
					suggested_name: Engine.const("project.zip"),
					filters: [{ label: "Zip Archive", extensions: ["zip"] }],
					default_extension: Extension("zip"),
					on_save: local.set_value(|_, res| Str.inspect(res)),
				},
			),
		),
	)
	node_default : Ui.TreeNode
	node_default = { key: "k1", label: "Active", parent: Root }
	node_muted : Ui.TreeNode
	node_muted = { key: "k2", label: "Archived", parent: Root, tone: Secondary }
	tree_bytes = ui_mount_wire_bytes(
		|| Engine.state(
			NoSelection,
			|local| Ui.tree_view(
				{
					label: Engine.const("Projects"),
					selected: local.signal(),
					on_select: local.set_value(|_, next| next),
					on_expand: local.set_value(|s, _| s),
				},
				Ui.tree_nodes(Engine.const([node_default, node_muted]), Engine.const(Set.empty())),
			),
		),
	)
	ui_wire_contains(copy_html_bytes, "host-copy-html")
		and ui_wire_contains(copy_html_bytes, "host-copy-html-text")
		and ui_wire_contains(copy_html_bytes, "host-copy-result")
		and ui_wire_contains(save_btn_bytes, "save-file-button")
		and ui_wire_contains(save_btn_bytes, "project.zip")
		and ui_wire_contains(tree_bytes, "@text.primary")
		and ui_wire_contains(tree_bytes, "@text.secondary")
		and decode_copy_result("not-allowed") == NotAllowed
}
