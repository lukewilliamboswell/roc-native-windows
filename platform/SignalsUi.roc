import Effect
import FileInternal
import Files
import FilesInternal
import FluentCollections
import FluentControls
import FluentLayout
import FluentOverlays
import FluentPickers
import IconInternal
import Look
import Primitive
import Program
import ProgramCore
import RasterInternal
import ServiceWire
import Signals exposing [Elem, Handler, HandlerOf, Signal]
import SystemFacts
import Tray

## Native Fluent 2 Windows controls, layout containers, dialogs, and packaged assets
## built on reactive `Signals`.
##
## **When to use:** You are building a reactive Windows UI with `Signals.program`
## or `Signals.program_store` and want Fluent 2 controls, layouts, overlays, or
## virtualized lists and trees.
## **Where to start:** Wrap your root view in `SignalsUi.window`, compose layout
## with `vstack`/`hstack`/`panel`, and bind controls directly to `Signal`s.
SignalsUi := [].{

	# --- Reactive Types ---

	## Reactive UI element tree node mounted within context `ctx`.
	Elem(ctx) : Signals.Elem(ctx)

	## Reactive value tracked within context `ctx`.
	Signal(ctx, a) : Signals.Signal(ctx, a)

	## Event callback expecting no decoded payload.
	Handler(ctx) : Signals.Handler(ctx)

	## Event callback receiving a decoded payload of type `a`.
	HandlerOf(ctx, a) : Signals.HandlerOf(ctx, a)

	## Lift a plain constant value into a constant `Signal`.
	const : a -> Signal(ctx, a)
	const = Signals.const

	# --- Shared Windows Look & Value Types ---

	## Window visibility state (hidden, shown, minimized, or maximized).
	WindowVisibility : Look.WinWindowVisibility

	## Window presentation mode (windowed or fullscreen).
	WindowMode : Look.WinWindowMode

	## Decoded window position, size, mode, and display DPI.
	WindowPlacement : Look.WinWindowPlacement

	## Decode a host `"window-placement"` payload (`"<x>,<y>,<width>,<height>,<mode>,<dpi>"`).
	decode_window_placement : Str -> Try(WindowPlacement, [InvalidPlacementPayload])
	decode_window_placement = Look.decode_window_placement

	## One optional axis bound in DIPs for minimum or maximum window size.
	BoundDim : Look.WinBoundDim

	## Width and height constraints for window bounds.
	WindowBoundAxes : Look.WinWindowBoundAxes

	## Minimum or maximum window size specification.
	WindowBounds : Look.WinWindowBounds

	## Top-level window properties for `SignalsUi.window`.
	WindowProps(ctx) := {
		appearance : Signal(ctx, AppearanceProps) ?? Signals.const({}),
		status_bar : [NoStatusBar, StatusBar(Elem(ctx))] ?? NoStatusBar,
		toast_layer : [NoToastLayer, ToastLayer(Elem(ctx))] ?? NoToastLayer,
		taskbar_progress : Signal(ctx, Progress) ?? Signals.const(Idle),
		title : Signal(ctx, WindowTitle) ?? Signals.const(AppTitle),
		close : [UseDefaultClose, Handle(HandlerOf(ctx, {}))] ?? UseDefaultClose,
		startup : WindowStartup ?? {},
		min_size : Signal(ctx, WindowBounds) ?? Signals.const(Unbounded),
		max_size : Signal(ctx, WindowBounds) ?? Signals.const(Unbounded),
		visibility : Signal(ctx, WindowVisibility) ?? Signals.const(Visible),
		on_minimize : [UseDefaultMinimize, Handle(HandlerOf(ctx, {}))] ?? UseDefaultMinimize,
		on_system_facts : [Ignore, Handle(HandlerOf(ctx, SystemFacts))] ?? Ignore,
		on_placement_change : [IgnorePlacement, Handle(HandlerOf(ctx, WindowPlacement))] ?? IgnorePlacement,
		tray : [NoTray, Tray(Tray.Props(ctx))] ?? NoTray,
	}

	## Initial window position, size, and state at launch.
	WindowStartup : Look.WinWindowStartup

	## Window title text or default application title.
	WindowTitle : Look.WinWindowTitle

	## Three-channel 8-bit sRGB color value.
	Rgb : Look.Rgb

	## Three-color window appearance override palette.
	Tokens : Look.WinTokens

	## Fluent 2 layout density scale (`Compact`, `Standard`, or `Comfortable`).
	Density : Look.Density

	## Window backdrop, density, and palette overrides.
	AppearanceProps : Look.AppearanceProps

	## Native Windows backdrop material or custom shader backdrop.
	Backdrop : Look.Backdrop

	## Configuration for an HLSL window shader backdrop.
	ShaderBackdropProps : Look.ShaderBackdropProps

	## Configure the app's outermost window or declare a member of `SignalsUi.windows`.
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
					Signals.attr("spec-kind", "window-scroll"),
					Signals.attr("layout-viewport-fit", "true"),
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
						extra_attrs: [Signals.attr("spec-kind", "toast-layer")],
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
				extra_attrs: [Signals.attr("spec-kind", "window-frame")],
			},
			frame_children,
		)
		body = Signals.element("ui-window-content", [], [root])
		tray_chrome = match props.tray {
			NoTray => []
			Tray(tray_props) => {
				tray_menu = match tray_props.menu {
					NoMenu => []
					Menu(menu_props) => [
						Signals.element(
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
					Signals.element(
						"ui-tray",
						[
							Signals.attr("tray-key", tray_props.key),
							Signals.attr_s("tray-icon", tray_props.icon.map(Tray.encode_icon_source)),
							Signals.attr_s("tray-tooltip", tray_props.tooltip),
							tray_event_listener(tray_props.on_event),
						],
						tray_menu,
					),
				]
			}
		}
		attrs = [
			Signals.attr_s("appearance", props.appearance.map(Look.appearance_word)),
			Signals.attr_s("backdrop", props.appearance.map(|a| Look.backdrop_word(a.backdrop))),
			Signals.attr_s("taskbar-progress", props.taskbar_progress.map(Look.win_progress_word)),
			Signals.attr_s("window-title", props.title.map(Look.win_window_title_word)),
			Signals.attr_s("window-visibility", props.visibility.map(Look.win_window_visibility_word)),
			Signals.attr_s("min-size", props.min_size.map(Look.win_window_bounds_word)),
			Signals.attr_s("max-size", props.max_size.map(Look.win_window_bounds_word)),
			Signals.attr("startup-position", Look.win_startup_position_word(props.startup.position)),
			Signals.attr("startup-state", Look.win_startup_state_word(props.startup.state)),
			Signals.attr("startup-size", Look.win_startup_size_word(props.startup.size)),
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
				Signals.on(
					"roc-system-facts",
					handler.from_payload_by(Signals.const({}), |_, payload| SystemFacts.decode(payload) ?? crash "Invalid window system facts"),
				),
			)
		}
		Signals.element("ui-window", with_facts, [body].concat(tray_chrome))
	}

	## Reference an asset declared in the app's assets.json catalog.
	asset : Str -> Str
	asset = Look.asset

	## Edge insets in DIPs for containers and panels.
	Padding : Look.Padding

	## Natural, fixed-DIP, or fill sizing rule along an axis.
	SizeSpec : Look.SizeSpec

	## Automatic, fixed-DIP, or fill height rule for scrollable controls.
	ControlHeight : Look.ControlHeight

	## Fixed-DIP or fill width constraint.
	Width : Look.Width

	## Cross-axis alignment inside `vstack` and `hstack`.
	StackAlign : Look.StackAlign

	## Main-axis distribution inside `vstack` and `hstack`.
	StackJustify : Look.StackJustify

	## Spacing, padding, breakpoint, alignment, and justification for stacks.
	StackProps : Look.StackProps

	## Lay out children vertically.
	vstack : StackProps, List(Elem(ctx)) -> Elem(ctx)
	vstack = |props, children| {
		fl_props = fluent_stack_props(props)
		if props.test_id.is_empty() {
			FluentLayout.hosted_vstack(fl_props, children)
		} else {
			Primitive.static_box(
				{
					layout: FluentLayout.stack_layout(Column, fl_props),
					extra_attrs: [Signals.test_id(props.test_id)],
				},
				children,
			)
		}
	}

	## Lay out children horizontally, or vertically below a configured width in DIP.
	hstack : StackProps, List(Elem(ctx)) -> Elem(ctx)
	hstack = |props, children| {
		fl_props = fluent_stack_props(props)
		if props.test_id.is_empty() {
			FluentLayout.hosted_hstack(fl_props, children)
		} else {
			Primitive.static_box(
				{
					layout: FluentLayout.stack_layout(Row, fl_props),
					extra_attrs: [Signals.test_id(props.test_id)],
				},
				children,
			)
		}
	}

	## Attach a `data-testid` locator for `Spec` / UI automation queries.
	## Returns `child` unchanged when `id` is empty; otherwise wraps `child`
	## in a minimal stretching container box carrying `Signals.test_id(id)`.
	test_id : Str, Elem(ctx) -> Elem(ctx)
	test_id = |id, child|
		if id.is_empty() {
			child
		} else {
			Primitive.static_box(
				{
					layout: Primitive.Layout.{ dir: Column, align: Stretch },
					extra_attrs: [Signals.test_id(id)],
				},
				[child],
			)
		}

	## A label whose text follows a signal.
	text : Signal(ctx, Str) -> Elem(ctx)
	text = |value| text_with(value, {})

	## Built-in Segoe Fluent icon glyph.
	Glyph : Look.Glyph

	## Optional icon shown in buttons, tabs, menus, and toolbars.
	CommandIcon : Look.CommandIcon

	## Visual prominence of a button (`Standard`, `Accent`, `Subtle`, or `Critical`).
	ButtonEmphasis : Look.ButtonEmphasis

	## A button's action, availability, Enter-key default, icon, emphasis, and tooltip.
	ButtonProps(ctx) := {
		on_press : HandlerOf(ctx, Signals.Click),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		enter_action : [Standard, WindowDefault] ?? Standard,
		icon : Signal(ctx, CommandIcon) ?? Signals.const(NoIcon),
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
	}

	## A Fluent 2 push button.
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

	## Optional prefix or suffix adornment rendered inside a text field.
	TextAdornment(ctx) : FluentControls.TextAdornment(ctx)

	## Reveal-button behavior for masked password fields.
	PasswordRevealMode : Look.PasswordRevealMode

	## Optional character count limit for text entry controls.
	MaxLength : Primitive.MaxLength

	## Validation feedback message and tone attached to an input control.
	Feedback : Look.Feedback

	## A text field sends the current value after each edit.
	TextFieldProps(ctx) := {
		on_input : Handler(ctx),
		placeholder : Str ?? "",
		label : Signal(ctx, Str),
		label_visibility : LabelVisibility ?? Visible,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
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
		feedback : Signal(ctx, Feedback) ?? Signals.const(Clear),
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
		width : SizeSpec ?? Fill,
		reference : Str ?? "",
		on_blur : [Ignore, Handle(HandlerOf(ctx, {}))] ?? Ignore,
		on_focus : [Ignore, Handle(HandlerOf(ctx, {}))] ?? Ignore,
		on_focus_change : [Ignore, Handle(HandlerOf(ctx, Bool))] ?? Ignore,
		on_submit : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
	}

	## A single-line editable field. Enter submits via `on_submit` when enabled and editable.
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

	## Background surface role for `panel` containers.
	PanelSurface : Look.PanelSurface

	## Border style for `panel` containers.
	PanelBorder : Look.PanelBorder

	## Surface, border, padding, sizing, and corner radius for `panel`.
	PanelProps : Look.PanelProps

	## Group related content on a single Fluent 2 surface.
	panel : PanelProps, Elem(ctx) -> Elem(ctx)
	panel = |props, content| {
		fl_props = {
			surface: fluent_panel_surface(props.surface),
			border: props.border,
			padding: fluent_padding(props.padding),
			width: props.width,
			min_width: props.min_width,
			max_width: props.max_width,
			height: props.height,
			min_height: props.min_height,
			radius: props.radius,
		}
		if props.test_id.is_empty() {
			FluentLayout.hosted_panel(fl_props, content)
		} else {
			extra_attrs = match fl_props.surface {
				ShaderSurface(shader) => [
					Signals.attr("spec-kind", "panel"),
					Signals.attr("backdrop", FluentLayout.encode_shader_backdrop(shader)),
					Signals.test_id(props.test_id),
				]
				_ => [
					Signals.attr("spec-kind", "panel"),
					Signals.test_id(props.test_id),
				]
			}
			Primitive.static_box(
				{
					layout: FluentLayout.panel_layout(fl_props),
					paint: FluentLayout.static_panel_paint(fl_props.surface, fl_props.border, fl_props.radius),
					extra_attrs,
				},
				[content],
			)
		}
	}

	## Allowed scroll directions for `scroll_view`.
	ScrollAxis : Look.ScrollAxis

	## Scroll axes, padding, and size constraints for `scroll_view`.
	ScrollViewProps : Look.WinScrollProps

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

	## Transparent flexible spacer that absorbs leftover space along a stack's main axis.
	spacer : () -> Elem(ctx)
	spacer = || FluentLayout.hosted_spacer()

	## Empty zero-footprint placeholder element suited to `Signals.when` false branches.
	empty : () -> Elem(ctx)
	empty = || FluentLayout.hosted_empty()

	## Horizontal or vertical orientation for `divider`.
	DividerOrientation : Look.DividerOrientation

	## Orientation options for `divider`.
	DividerProps : Look.DividerProps

	## Subtle 1px hairline separator drawn in the resolved palette divider color.
	divider : DividerProps -> Elem(ctx)
	divider = |props| FluentControls.hosted_divider({ orientation: props.orientation })

	## Give a child a weighted share of leftover space along its parent stack's main axis.
	flex : U32, Elem(ctx) -> Elem(ctx)
	flex = |weight, child| FluentLayout.hosted_flex(weight, child)

	## Spacing and padding for `wrap` containers.
	WrapProps : Look.WinWrapProps

	## Lay out children left-to-right, wrapping onto the next line.
	wrap : WrapProps, List(Elem(ctx)) -> Elem(ctx)
	wrap = |props, children| FluentLayout.hosted_wrap(
		{
			spacing_x: props.spacing_x,
			spacing_y: props.spacing_y,
			padding: fluent_padding(props.padding),
		},
		children,
	)

	## Automatic or fixed column count rule for `grid`.
	GridColumns : Look.GridColumns

	## Column count, gap, and padding for `grid`.
	GridProps : Look.WinGridProps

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

	## Horizontal or vertical axis dividing `split_pane`.
	SplitOrientation : Look.SplitOrientation

	## Orientation, initial split, and minimum pane sizes for `split_pane`.
	SplitPaneProps : Look.SplitPaneProps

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

	## Pane split position expressed in DIPs or percentage.
	SplitExtent : FluentLayout.SplitExtent

	## Controlled split position passed to `controlled_split_pane`.
	SplitValue : FluentLayout.SplitValue

	## Initial primary pane size for uncontrolled `split_pane`.
	SplitInitial : FluentLayout.SplitInitial

	## Collapse state of a controlled split pane.
	SplitCollapse : FluentLayout.SplitCollapse

	## Controlled, collapsible two-pane split container properties.
	ControlledSplitPaneProps(ctx) := {
		value : Signal(ctx, SplitValue),
		on_change : HandlerOf(ctx, SplitValue),
		orientation : SplitOrientation ?? Horizontal,
		min_primary : U32 ?? 140,
		min_secondary : U32 ?? 180,
		collapsed : Signal(ctx, SplitCollapse) ?? Signals.const(Expanded),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		label : Signal(ctx, Str) ?? Signals.const("Splitter"),
		height : SizeSpec ?? Fill,
	}

	## Mount two resizable panes whose position and collapse state are controlled by app signals.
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

	## Build an initial controlled split position. Ratios clamp to `0..=1`.
	split_value : SplitInitial -> SplitValue
	split_value = FluentLayout.split_value

	## Mount a keyed collection of independent Windows windows.
	windows : Elem(ctx) -> Elem(ctx)
	windows = |declarations| Signals.element("ui-windows", [], [declarations])

	## Packaged custom font asset and family properties.
	WindowFontProps : Look.PackagedFontProps

	## Packaged font asset, family name, and scale percentage.
	PackagedFontProps : Look.WinPackagedFontProps

	## Font selection for text (system font or packaged font).
	TextFont : Look.WinTextFont

	## Semantic foreground tone for Fluent text.
	TextTone : Look.TextTone

	## Fluent 2 typographic role (`Body`, `Caption`, `Title`, etc.).
	TextStyle : Look.FluentTextStyle

	## Horizontal alignment for rendered text.
	TextAlign : Look.FluentTextAlign

	## Wrapping or ellipsis behavior when text exceeds available width.
	TextOverflow : Look.FluentTextOverflow

	## Proportional or tabular digit metrics.
	NumeralStyle : Look.NumeralStyle

	## Typography, tone, alignment, overflow, and font options for `text_with`.
	TextProps : Look.FluentTextProps

	## Styled Fluent 2 text node over `FluentLayout.hosted_text_with`.
	text_with : Signal(ctx, Str), TextProps -> Elem(ctx)
	text_with = |value, props| FluentLayout.hosted_text_with(value, fluent_text_props(props))

	## Properties for a standalone vector icon rendered with Segoe Fluent Icons.
	IconProps(ctx) := {
		glyph : Signal(ctx, Glyph),
		size : U32 ?? 16,
		tone : Signal(ctx, SemanticTone) ?? Signals.const(Primary),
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
		tone : Signal(ctx, SemanticTone) ?? Signals.const(Accent),
	}

	## A compact rounded pill badge with semantic coloring.
	badge : Signal(ctx, Str), BadgeProps(ctx) -> Elem(ctx)
	badge = |label, props| FluentControls.hosted_badge(label, { tone: props.tone })

	## Severity level and color treatment for `info_bar`.
	InfoBarSeverity : Look.InfoBarSeverity

	## Optional action button inside an inline notification banner.
	InfoBarAction(ctx) := [NoAction, Action({ label : Signal(ctx, Str), on_press : HandlerOf(ctx, Signals.Click) })]

	## Configuration for a Fluent inline notification banner.
	InfoBarProps(ctx) := {
		severity : Signal(ctx, InfoBarSeverity) ?? Signals.const(Informational),
		title : Signal(ctx, Str),
		message : Signal(ctx, Str) ?? Signals.const(""),
		dismiss : [NonDismissible, Dismissible(HandlerOf(ctx, {}))] ?? NonDismissible,
		action : InfoBarAction(ctx) ?? NoAction,
	}

	## Fluent inline notification banner with severity styling, optional action and dismiss button.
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

	## Determinate percentage or indeterminate state for progress indicators.
	Progress : Look.Progress

	## Name the task for screen readers. The bar is 16 DIPs high by default.
	ProgressBarProps(ctx) := {
		label : Signal(ctx, Str),
		height : U32 ?? 16,
		tone : Signal(ctx, SemanticTone) ?? Signals.const(Accent),
	}

	## Show a Fluent 2 progress bar indicator.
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
		tone : Signal(ctx, SemanticTone) ?? Signals.const(Accent),
	}

	## Show a Fluent 2 progress ring.
	progress_ring : Signal(ctx, Progress), ProgressRingProps(ctx) -> Elem(ctx)
	progress_ring = |progress, props| FluentControls.hosted_progress_ring(
		progress.map(fluent_progress),
		{
			label: props.label,
			size: props.size,
			tone: props.tone,
		},
	)

	## Live-region announcement politeness for `status_text`.
	Announcement : FluentLayout.Announcement

	## Choose `Quiet` for changes that remain silent. The default is `Polite`.
	StatusTextProps := { announcement : Announcement ?? Polite, text : TextProps ?? {} }

	## Persistent feedback that announces a changed message without moving focus.
	status_text : Signal(ctx, Str), StatusTextProps -> Elem(ctx)
	status_text = |message, props| FluentLayout.hosted_status_text(
		message,
		{ announcement: props.announcement, text: fluent_text_props(props.text) },
	)

	## UIA interruption priority for `announce`.
	AnnouncementPoliteness : FluentLayout.AnnouncementPoliteness

	## Semantic notification kind for `announce`.
	AnnouncementKind : FluentLayout.AnnouncementKind

	## Imperative UIA announcement payload.
	AnnouncementEvent : FluentLayout.AnnouncementEvent

	## Invisible zero-footprint announcement anchor for imperative notifications.
	announce : Signal(ctx, AnnouncementEvent) -> Elem(ctx)
	announce = FluentLayout.hosted_announce

	## Width preset or custom DIP width for modal `dialog`.
	DialogSize : Look.DialogSize

	## Keep `open` in app state and update it in `on_close_request`.
	DialogProps(ctx) := {
		title : Signal(ctx, Str),
		open : Signal(ctx, Bool),
		on_close_request : HandlerOf(ctx, {}),
		subtitle : Signal(ctx, Str) ?? Signals.const(""),
		footer : [NoFooter, Footer(Elem(ctx))] ?? NoFooter,
		size : DialogSize ?? Standard,
		dismiss_on_outside : Bool ?? Bool.False,
		initial_focus : Str ?? "",
		return_focus : Str ?? "",
	}

	## Present an owned modal Fluent 2 ContentDialog while `open` is true.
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

	## Preferred placement edge for flyouts and tooltips.
	OverlayPlacement : Look.OverlayPlacement

	## Configuration for a light-dismissing Fluent 2 flyout anchored to a trigger element.
	FlyoutProps(ctx) := {
		trigger : Elem(ctx),
		content : Elem(ctx),
		open : Signal(ctx, Bool),
		on_open_change : HandlerOf(ctx, Bool),
		label : Signal(ctx, Str) ?? Signals.const(""),
		placement : OverlayPlacement ?? Top,
	}

	## Mount a trigger element with a Fluent 2 flyout popup anchored to it.
	flyout : FlyoutProps(ctx) -> Elem(ctx)
	flyout = |props| {
		on_dismiss = props.on_open_change.from_payload_by(Signals.const({}), |_, _| Bool.False)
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
				extra_attrs: [Signals.attr("spec-kind", "flyout-anchor")],
			},
			[props.trigger, surface],
		)
	}

	## Controlled or automatic visibility rule for `tooltip`.
	TooltipVisibility(ctx) : FluentOverlays.TooltipVisibility(ctx)

	## Configuration for a standalone Fluent 2 tooltip attached to any element.
	TooltipProps(ctx) := {
		text : Signal(ctx, Str),
		visibility : TooltipVisibility(ctx) ?? Automatic,
		placement : OverlayPlacement ?? Top,
		show_delay_ms : U32 ?? 800,
		reshow_delay_ms : U32 ?? 600,
	}

	## Attach a Fluent 2 tooltip to any element.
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

	## Bounding rectangle in DIPs for anchored overlays.
	AnchorRect : Look.AnchorRect

	## Coordinate space (parent or window) for `AnchorRect`.
	AnchorSpace : Look.AnchorSpace

	## Configuration for a click-through Fluent 2 tooltip anchored to a coordinate `AnchorRect`.
	AnchoredTooltipProps(ctx) := {
		open : Signal(ctx, Bool),
		anchor : Signal(ctx, AnchorRect),
		placement : OverlayPlacement ?? Top,
		space : AnchorSpace ?? ParentSpace,
		gap_dip : U32 ?? 8,
		label : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Mount a click-through, non-focusable Fluent 2 tooltip anchored to a coordinate rectangle.
	anchored_tooltip : AnchoredTooltipProps(ctx), Elem(ctx) -> Elem(ctx)
	anchored_tooltip = |props, content| FluentOverlays.hosted_anchored_tooltip(
		{
			open: props.open,
			anchor: props.anchor.map(fluent_anchor_rect),
			placement: props.placement,
			space: props.space,
			gap_dip: props.gap_dip,
			label: props.label,
		},
		content,
	)

	## Configuration for a focusable, light-dismissing Fluent 2 flyout anchored to a coordinate `AnchorRect`.
	AnchoredFlyoutProps(ctx) := {
		open : Signal(ctx, Bool),
		anchor : Signal(ctx, AnchorRect),
		on_dismiss : HandlerOf(ctx, {}),
		placement : OverlayPlacement ?? BottomStart,
		space : AnchorSpace ?? ParentSpace,
		gap_dip : U32 ?? 8,
		label : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Mount a focusable, light-dismissing Fluent 2 flyout anchored to a coordinate rectangle.
	anchored_flyout : AnchoredFlyoutProps(ctx), Elem(ctx) -> Elem(ctx)
	anchored_flyout = |props, content| FluentOverlays.hosted_anchored_flyout(
		{
			open: props.open,
			anchor: props.anchor.map(fluent_anchor_rect),
			on_dismiss: props.on_dismiss,
			placement: props.placement,
			space: props.space,
			gap_dip: props.gap_dip,
			label: props.label,
		},
		content,
	)

	## One selectable action inside a dropdown or context menu.
	MenuActionProps(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		shortcut : Str ?? "",
		icon : CommandIcon ?? NoIcon,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		checked : Signal(ctx, Bool) ?? Signals.const(Bool.False),
		on_select : HandlerOf(ctx, {}),
	}

	## One checkable toggle item inside a dropdown or context menu.
	MenuToggleProps(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		checked : Signal(ctx, Bool),
		on_toggle : HandlerOf(ctx, Bool),
		shortcut : Str ?? "",
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
	}

	## One item that opens a cascading submenu inside a dropdown or context menu.
	MenuSubmenuProps(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		items : List(MenuItem(ctx)),
		icon : CommandIcon ?? NoIcon,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
	}

	## An action, checkable toggle, cascading submenu, or separator inside a popup menu.
	MenuItem(ctx) := [
		MenuAction(MenuActionProps(ctx)),
		MenuToggle(MenuToggleProps(ctx)),
		MenuSubmenu(MenuSubmenuProps(ctx)),
		MenuSeparator,
	]

	## Availability, emphasis and tooltip of a dropdown menu button.
	MenuButtonProps(ctx) := {
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Push button with a trailing chevron that opens a Fluent 2 popup menu.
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

	## Accessible name of a toolbar.
	ToolbarProps(ctx) := { label : Signal(ctx, Str) }

	## A toolbar command's stable key, click handler and controlled availability.
	ToolbarButtonProps(ctx) := {
		key : Str,
		on_press : HandlerOf(ctx, Signals.Click),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		icon : Signal(ctx, CommandIcon) ?? Signals.const(NoIcon),
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Combine commands from `toolbar_button` with `ToolbarSeparator`.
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

	## Outcome reported after invoking a clipboard copy button.
	CopyResult : Look.CopyResult

	## Properties for `copy_button`.
	CopyButtonProps(ctx) := {
		text : Signal(ctx, Str),
		on_result : HandlerOf(ctx, CopyResult),
		shortcut : [NoShortcut, CtrlShiftC] ?? NoShortcut,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		icon : Signal(ctx, CommandIcon) ?? Signals.const(NoIcon),
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Native button that copies plain UTF-8 text to the clipboard (`Grants.clipboard`).
	copy_button : Signal(ctx, Str), CopyButtonProps(ctx) -> Elem(ctx)
	copy_button = |title, props| {
		on_result = props.on_result.from_payload_by(Signals.const({}), |_, report| Look.decode_copy_result(report))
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
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		icon : Signal(ctx, CommandIcon) ?? Signals.const(NoIcon),
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Native button that writes HTML and fallback text to the clipboard (`Grants.clipboard`).
	copy_html_button : Signal(ctx, Str), CopyHtmlButtonProps(ctx) -> Elem(ctx)
	copy_html_button = |title, props| {
		on_result = props.on_result.from_payload_by(Signals.const({}), |_, report| Look.decode_copy_result(report))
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
		on_press : HandlerOf(ctx, Signals.Click),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Keyboard-focusable accessible hyperlink button.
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
		subtitle : Signal(ctx, Str) ?? Signals.const(""),
		expanded : Signal(ctx, Bool),
		on_toggle : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
	}

	## Fluent Windows 11 settings accordion card whose header toggles its body.
	expander : ExpanderProps(ctx), Elem(ctx) -> Elem(ctx)
	expander = |props, body| {
		header = FluentControls.hosted_expander_header({
			title: props.title,
			subtitle: props.subtitle,
			expanded: props.expanded,
			on_toggle: props.on_toggle,
			enabled: props.enabled,
		})
		body_section = Signals.when(
			props.expanded,
			|| panel({ surface: Inset, border: Subtle, padding: 16, width: Fill, radius: 4 }, body),
			|| empty(),
		)
		FluentLayout.hosted_vstack({ spacing: 0, padding: 0, align: Stretch }, [header, body_section])
	}

	## Read-only preview or editor that sends its entire LF-delimited draft.
	TextAreaProps(ctx) := {
		label : Signal(ctx, Str),
		rows : U32 ?? 5,
		height : ControlHeight ?? AutoRows,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		mode : [ReadOnly, Editable(HandlerOf(ctx, Str))] ?? ReadOnly,
		reference : Str ?? "",
		feedback : Signal(ctx, Feedback) ?? Signals.const(Clear),
	}

	## Wrapped, selectable multiline edit control.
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

	## Semantic syntax-highlighting token categories for `code_area`.
	CodeToken : Look.CodeToken

	## UTF-8 byte range inside editor text assigned a semantic [CodeToken].
	CodeSpan : Look.CodeSpan

	## Configuration for a monospace, syntax-highlighted multiline code editor.
	CodeAreaProps(ctx) := {
		label : Signal(ctx, Str),
		rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		mode : [ReadOnly, Editable(HandlerOf(ctx, Str))] ?? ReadOnly,
		reference : Str ?? "",
		feedback : Signal(ctx, Feedback) ?? Signals.const(Clear),
		highlight : Str -> List(CodeSpan) ?? |_| [],
		line_numbers : Bool ?? Bool.True,
	}

	## Monospace multiline code editor with theme-aware syntax highlighting.
	code_area : Signal(ctx, Str), CodeAreaProps(ctx) -> Elem(ctx)
	code_area = |value, props| FluentControls.hosted_code_area(
		value,
		{
			label: props.label,
			rows: props.rows,
			height: props.height,
			enabled: props.enabled,
			mode: props.mode,
			reference: props.reference,
			feedback: props.feedback.map(fluent_feedback),
			highlight: props.highlight,
			line_numbers: props.line_numbers,
		},
	)

	## Configuration for a Fluent search input with clear button and submit handler.
	SearchBoxProps(ctx) := {
		label : Signal(ctx, Str),
		placeholder : Str ?? "Search...",
		on_input : HandlerOf(ctx, Str),
		on_submit : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
	}

	## Fluent search field with clear button, search button, Escape-to-clear and Enter-to-submit.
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

	## Checkbox sends its new checked state as a Bool.
	CheckboxProps(ctx) := {
		checked : Signal(ctx, Bool),
		on_change : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
	}

	## Check box with a text label.
	checkbox : Signal(ctx, Str), CheckboxProps(ctx) -> Elem(ctx)
	checkbox = |title, props| FluentControls.hosted_checkbox(
		title,
		{
			checked: props.checked,
			on_change: props.on_change,
			enabled: props.enabled,
		},
	)

	## Toggle switch sends its new on state as a Bool.
	ToggleSwitchProps(ctx) := {
		checked : Signal(ctx, Bool),
		on_change : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
	}

	## On/off switch with a text label.
	toggle_switch : Signal(ctx, Str), ToggleSwitchProps(ctx) -> Elem(ctx)
	toggle_switch = |title, props| FluentControls.hosted_toggle_switch(
		title,
		{
			checked: props.checked,
			on_change: props.on_change,
			enabled: props.enabled,
		},
	)

	## Tri-state check state (`Unchecked`, `Checked`, or `Mixed`).
	CheckState : Look.CheckState

	## Tri-state aggregate checkbox props.
	AggregateCheckboxProps(ctx) := {
		state : Signal(ctx, CheckState),
		on_change : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
	}

	## Activation requests true from Unchecked or Mixed and false from Checked.
	aggregate_checkbox : Signal(ctx, Str), AggregateCheckboxProps(ctx) -> Elem(ctx)
	aggregate_checkbox = |title, props| FluentControls.hosted_aggregate_checkbox(
		title,
		{
			state: props.state,
			on_change: props.on_change,
			enabled: props.enabled,
		},
	)

	## Bounds and keyboard step for an integer slider.
	SliderProps(ctx) := {
		label : Signal(ctx, Str),
		label_visibility : LabelVisibility ?? Visible,
		on_change : HandlerOf(ctx, I32),
		range : { min : I32, max : I32 } ?? { min: 0, max: 100 },
		step : I32 ?? 1,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		reference : Str ?? "",
	}

	## Horizontal Fluent 2 slider controlled by an integer signal.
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

	## Tick mark visibility and placement on `range_slider`.
	TickPlacement : Look.TickPlacement

	## Low and high integer bounds for `range_slider`.
	RangeValue : Look.RangeValue

	## Low and high floating-point bounds for `range_slider_f64`.
	RangeF64 : Look.RangeF64

	## Props for dual-handle `I64` `range_slider`.
	RangeSliderProps(ctx) := {
		reference : Str ?? "",
		label : Signal(ctx, Str) ?? Signals.const(""),
		range : { min : I64, max : I64 } ?? { min: 0, max: 100 },
		step : I64 ?? 1,
		large_step : [AutoTenPercent, LargeStep(I64)] ?? AutoTenPercent,
		bins : Signal(ctx, List(U32)) ?? Signals.const([]),
		ticks : TickPlacement ?? NoTicks,
		tick_frequency : I64 ?? 0,
		show_value_tooltip : Bool ?? Bool.False,
		format_value : (I64 -> Str) ?? |v| v.to_str(),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		on_change : HandlerOf(ctx, RangeValue),
		on_change_committed : [Ignore, Handle(HandlerOf(ctx, RangeValue))] ?? Ignore,
	}

	## Fluent 2 dual-handle `I64` range slider.
	range_slider : Signal(ctx, RangeValue), RangeSliderProps(ctx) -> Elem(ctx)
	range_slider = |value, props| {
		raw_value = value.map(|v| FluentControls.RangeI64.{ low: v.low, high: v.high })
		on_change = props.on_change.from_payload_by(Signals.const({}), |_, next| Look.RangeValue.{ low: next.low, high: next.high })
		on_change_committed = match props.on_change_committed {
			Ignore => Ignore
			Handle(h) => Handle(h.from_payload_by(Signals.const({}), |_, next| Look.RangeValue.{ low: next.low, high: next.high }))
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

	## Props for dual-handle `F64` `range_slider_f64`.
	RangeSliderF64Props(ctx) := {
		reference : Str ?? "",
		label : Signal(ctx, Str) ?? Signals.const(""),
		range : { min : F64, max : F64 } ?? { min: 0.0, max: 100.0 },
		step : F64 ?? 1.0,
		precision : U8 ?? 2,
		large_step : [AutoTenPercent, LargeStep(F64)] ?? AutoTenPercent,
		bins : Signal(ctx, List(U32)) ?? Signals.const([]),
		ticks : TickPlacement ?? NoTicks,
		tick_frequency : F64 ?? 0.0,
		show_value_tooltip : Bool ?? Bool.False,
		format_value : (F64 -> Str) ?? |v| FluentControls.format_fixed_f64(v, 2),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		on_change : HandlerOf(ctx, RangeF64),
		on_change_committed : [Ignore, Handle(HandlerOf(ctx, RangeF64))] ?? Ignore,
	}

	## Fluent 2 dual-handle `F64` range slider.
	range_slider_f64 : Signal(ctx, RangeF64), RangeSliderF64Props(ctx) -> Elem(ctx)
	range_slider_f64 = |value, props| {
		raw_value = value.map(|v| FluentControls.RangeF64.{ low: v.low, high: v.high })
		on_change = props.on_change.from_payload_by(Signals.const({}), |_, next| Look.RangeF64.{ low: next.low, high: next.high })
		on_change_committed = match props.on_change_committed {
			Ignore => Ignore
			Handle(h) => Handle(h.from_payload_by(Signals.const({}), |_, next| Look.RangeF64.{ low: next.low, high: next.high }))
		}
		FluentControls.hosted_range_slider_f64(
			raw_value,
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
				on_change,
				on_change_committed,
			},
		)
	}

	## Key and display label pair for pickers and radio groups.
	Choice : Look.Choice

	## Selected item key or `NoSelection`.
	Selection : Look.WinSelection

	## Whether a control's accessible label is also rendered visually.
	LabelVisibility : Look.LabelVisibility

	## Props for `combo_box`.
	ComboBoxProps(ctx) := {
		label : Signal(ctx, Str),
		selected : Signal(ctx, Selection),
		on_select : HandlerOf(ctx, Selection),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		width : SizeSpec ?? Fill,
		placeholder : Str ?? "",
		feedback : Signal(ctx, Feedback) ?? Signals.const(Clear),
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
		label_visibility : LabelVisibility ?? Visible,
	}

	## Select one of a short list of options with a Fluent 2 dropdown.
	combo_box : ComboBoxProps(ctx), Elem(ctx) -> Elem(ctx)
	combo_box = |props, choices| FluentControls.hosted_combo_box(
		{
			label: props.label,
			selected: props.selected.map(fluent_selection),
			on_select: props.on_select.from_payload_by(Signals.const({}), |_, sel| ui_selection(sel)),
			enabled: props.enabled,
			width: props.width,
			placeholder: props.placeholder,
			feedback: props.feedback.map(fluent_feedback),
			tooltip: props.tooltip,
			label_visibility: props.label_visibility,
		},
		choices,
	)

	## Props for `list_box`.
	ListBoxProps(ctx) := {
		label : Signal(ctx, Str),
		selected : Signal(ctx, Selection),
		on_select : HandlerOf(ctx, Selection),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		visible_rows : U32 ?? 6,
		height : ControlHeight ?? AutoRows,
	}

	## Select one option from a visible scrollable Fluent 2 list of child options.
	list_box : ListBoxProps(ctx), Elem(ctx) -> Elem(ctx)
	list_box = |props, choices| FluentControls.hosted_list_box(
		{
			label: props.label,
			selected: props.selected.map(fluent_selection),
			on_select: props.on_select.from_payload_by(Signals.const({}), |_, sel| ui_selection(sel)),
			enabled: props.enabled,
			visible_rows: props.visible_rows,
			height: props.height,
		},
		choices,
	)

	## One radio button for `radio_group`.
	Radio(ctx) := { key : Str, label : Signal(ctx, Str), enabled : Signal(ctx, Bool) }

	## Disable an individual choice by passing a signal returning `Bool.False`.
	RadioProps(ctx) := { enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True) }

	## Props for `radio_group`.
	RadioGroupProps(ctx) := {
		label : Signal(ctx, Str),
		selected : Signal(ctx, Str),
		on_select : HandlerOf(ctx, Str),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
	}

	## Select a required key from a group of Fluent 2 radio buttons.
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

	## Gregorian calendar date (year, month, day).
	CivilDate : Look.CivilDate

	## Selected calendar date or `NoDate`.
	DateSelection : Look.DateSelection

	## Optional inclusive calendar date bound.
	DateLimit : Look.WinDateLimit

	## Day of the week used for calendar configuration.
	Weekday : Look.Weekday

	## Minute or second precision for `time_picker`.
	TimePrecision : Look.WinTimePrecision

	## Props for `date_picker` and `date_field`.
	DatePickerProps(ctx) := {
		label : Signal(ctx, Str),
		on_change : HandlerOf(ctx, DateSelection),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		min : Signal(ctx, DateLimit) ?? Signals.const(NoLimit),
		max : Signal(ctx, DateLimit) ?? Signals.const(NoLimit),
		today : Signal(ctx, DateSelection) ?? Signals.const(NoDate),
		is_date_disabled : (CivilDate -> Bool) ?? |_| Bool.False,
		first_day_of_week : Weekday ?? Sunday,
		show_today : Bool ?? Bool.True,
		show_clear : Bool ?? Bool.True,
		feedback : Signal(ctx, Feedback) ?? Signals.const(Clear),
		placeholder : Str ?? "YYYY-MM-DD",
		reference : Str ?? "",
	}

	## Enter an optional Gregorian civil date.
	date_picker : Signal(ctx, DateSelection), DatePickerProps(ctx) -> Elem(ctx)
	date_picker = date_field

	## Enter an optional Gregorian date in ISO `YYYY-MM-DD` format or pick from calendar.
	date_field : Signal(ctx, DateSelection), DatePickerProps(ctx) -> Elem(ctx)
	date_field = |value, props| {
		is_disabled_ui = props.is_date_disabled
		FluentPickers.hosted_date_picker(
			value.map(fluent_date_selection),
			{
				label: props.label,
				on_change: props.on_change.from_payload_by(Signals.const({}), |_, next| ui_date_selection(next)),
				enabled: props.enabled,
				min: props.min.map(fluent_date_limit),
				max: props.max.map(fluent_date_limit),
				today: props.today.map(fluent_date_selection),
				is_date_disabled: |d| is_disabled_ui(Look.CivilDate.{ year: d.year, month: d.month, day: d.day }),
				first_day_of_week: props.first_day_of_week,
				show_today: props.show_today,
				show_clear: props.show_clear,
				feedback: props.feedback.map(fluent_feedback),
				placeholder: props.placeholder,
				reference: props.reference,
			},
		)
	}

	## Hour, minute, and second fields used to construct `CivilTime`.
	CivilTimeParts : Look.CivilTimeParts

	## Local clock time (hour, minute, second).
	CivilTime : Look.CivilTime

	## Selected clock time or `NoTime`.
	TimeSelection : Look.TimeSelection

	## Props for `time_picker` and `time_field`.
	TimePickerProps(ctx) := {
		label : Signal(ctx, Str),
		on_change : HandlerOf(ctx, TimeSelection),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		minute_increment : U8 ?? 1,
		second_increment : U8 ?? 1,
		precision : TimePrecision ?? Minutes,
		use_24_hour : Bool ?? Bool.True,
		placeholder : Str ?? "HH:MM",
		reference : Str ?? "",
	}

	## Enter an optional local clock time.
	time_picker : Signal(ctx, TimeSelection), TimePickerProps(ctx) -> Elem(ctx)
	time_picker = time_field

	## Enter an optional local clock time in 24-hour or 12-hour format.
	time_field : Signal(ctx, TimeSelection), TimePickerProps(ctx) -> Elem(ctx)
	time_field = |value, props| FluentPickers.hosted_time_picker(
		value.map(fluent_time_selection),
		{
			label: props.label,
			on_change: props.on_change.from_payload_by(Signals.const({}), |_, next| ui_time_selection(next)),
			enabled: props.enabled,
			minute_increment: props.minute_increment,
			second_increment: props.second_increment,
			precision: props.precision,
			use_24_hour: props.use_24_hour,
			placeholder: props.placeholder,
			reference: props.reference,
		},
	)

	## Key of one option of a `combo_box` or `list_box`.
	OptionProps(ctx) := { key : Signal(ctx, Str) }

	## One option of a `combo_box` or `list_box`, shown with `label`.
	option : Signal(ctx, Str), OptionProps(ctx) -> Elem(ctx)
	option = |label, props|
		Signals.element("ui-choice", [Signals.attr_s("key", props.key), Signals.attr_s("label", label)], [])

	## Fixed list of options, in order.
	options : List(Choice) -> Elem(ctx)
	options = |choices| options_s(Signals.const(choices))

	## Options that follow a list, matched by key across changes.
	options_s : Signal(ctx, List(Choice)) -> Elem(ctx)
	options_s = |choices|
		Signals.each(
			choices.map(|items| Signals.Rows.distinct(items.map(|item| { key: item.key, label: item.label }), |choice| choice.key)),
			|row| {
				choice = row.item()
				option(choice.map(|item| item.label), { key: choice.map(|item| item.key) })
			},
		)

	## A radio button for `radio_group`.
	radio : Str, Signal(ctx, Str), RadioProps(ctx) -> Radio(ctx)
	radio = |key, label, props| Radio.{ key, label, enabled: props.enabled }

	## Radio buttons with fixed labels, always available.
	radios : List(Choice) -> List(Radio(ctx))
	radios = |choices| fresh_map(choices, |choice| radio(choice.key, Signals.const(choice.label), {}))

	## Optional badge text displayed on a `tab`.
	TabBadge : Look.TabBadge

	## Optional count badge, icon, close action, and dirty indicator for one tab.
	TabProps(ctx) := {
		badge : Signal(ctx, TabBadge) ?? Signals.const(NoBadge),
		icon : Signal(ctx, CommandIcon) ?? Signals.const(NoIcon),
		closable : Bool ?? Bool.False,
		on_close : [NotClosable, OnClose(HandlerOf(ctx, {}))] ?? NotClosable,
		dirty : Signal(ctx, Bool) ?? Signals.const(Bool.False),
	}

	## One tab item in `tabs`.
	Tab(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		badge : Signal(ctx, TabBadge),
		icon : Signal(ctx, CommandIcon),
		closable : Bool,
		on_close : [NotClosable, OnClose(HandlerOf(ctx, {}))],
		dirty : Signal(ctx, Bool),
	}

	## Visual tab strip style (`Underline`, `Segmented`, or `Document`).
	TabStyle : Look.TabStyle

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
		trailing : Elem(ctx) ?? empty(),
	}

	## Mount a Fluent tab strip and active tab panel.
	tabs : TabsProps(ctx), List(Tab(ctx)), Elem(ctx) -> Elem(ctx)
	tabs = |props, items, page| {
		overflow_button = if props.overflow_picker {
			menu_items = fresh_map(
				items,
				|item| {
					display = { label: item.label, dirty: item.dirty }.Signals.Signal.map(
						|{ label, dirty }| if (dirty) "● ${label}" else label,
					)
					FluentOverlays.MenuItem.MenuAction({
						key: item.key,
						label: display,
						on_select: props.on_select.from_payload_by(Signals.const({}), |_, _| item.key),
					})
				},
			)
			FluentOverlays.hosted_uncontrolled_menu_button(
				Signals.const(""),
				{ emphasis: Subtle, tooltip: Signals.const("All tabs") },
				menu_items,
			)
		} else {
			empty()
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
				layout: Primitive.Layout.{
					dir: Column,
					align: Stretch,
					gap: if (props.style == Document) 0.0 else 8.0,
					w: Pct(100.0),
					min_w: Px(0.0),
					min_h: Px(0.0),
				},
				extra_attrs: [
					Signals.attr("spec-kind", "tabs"),
					Signals.attr_s("spec-label", props.label),
					Signals.attr_s("spec-selected", props.selected),
				],
			},
			[strip, tab_panel],
		)
	}

	## A tab for `tabs`.
	tab : Str, Signal(ctx, Str) -> Tab(ctx)
	tab = |key, label| tab_with(key, label, {})

	## A tab with optional count badge, icon, close button, and dirty indicator.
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
	tab_list = |choices| fresh_map(choices, |choice| tab(choice.key, Signals.const(choice.label)))

	## Column sizing rule for `list_view` and `tree_grid`.
	ColumnWidth : Look.WinColumnWidth

	## Font override applied to table cells.
	CellFont : FluentCollections.CellFont

	## Column-level font override for list and grid cells.
	ColumnFont : FluentCollections.ColumnFont

	## Column descriptor for `list_view` and `tree_grid`.
	Column : Look.WinColumn

	## Semantic color tone for badges, cells, and tree nodes.
	SemanticTone : Look.SemanticTone

	## Visual cell style (plain text, pill, or heat-map tint).
	CellPresentation : Look.CellPresentation

	## Active sort column key and direction.
	ColumnSort : Look.ColumnSort

	## Cell value and presentation inside a `ListRow`.
	ListCell : FluentCollections.ListCell

	## One row entry in a `list_view`.
	ListRow : FluentCollections.ListRow

	## Collapsible section header and rows in a `list_group`.
	ListGroup : FluentCollections.ListGroup

	## Top-level item (single row or group) inside a `list_view`.
	ListItem : FluentCollections.ListItem

	## Selection mode for `list_view`.
	ListMultiSelection(ctx) : [
		SingleMode,
		MultiMode({ selected : Signal(ctx, Set(Str)), on_select : HandlerOf(ctx, Set(Str)) }),
	]

	## Props for `list_view`.
	ListViewProps(ctx) := {
		label : Signal(ctx, Str),
		columns : List(Column),
		selected : Signal(ctx, Selection) ?? Signals.const(NoSelection),
		on_select : HandlerOf(ctx, Selection),
		multi_selection : ListMultiSelection(ctx) ?? SingleMode,
		on_activate : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		on_row_hover : [Ignore, Handle(HandlerOf(ctx, [NoHover, Hovered(Str)]))] ?? Ignore,
		on_column_press : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		sort : Signal(ctx, ColumnSort) ?? Signals.const(Unsorted),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		visible_rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		density : Density ?? Standard,
		cell_font : CellFont ?? Default,
		label_visibility : LabelVisibility ?? Visible,
	}

	## Multi-column Fluent 2 list view.
	list_view : ListViewProps(ctx), Signal(ctx, List(ListItem)) -> Elem(ctx)
	list_view = |props, items| {
		selection = match props.multi_selection {
			SingleMode =>
				SingleSelect({
					selected: props.selected.map(fluent_selection),
					on_select: props.on_select.from_payload_by(Signals.const({}), |_, sel| ui_selection(sel)),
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
				extra_attrs: [Signals.attr("label-visibility", label_visibility_word(props.label_visibility))],
			},
			items,
		)
	}

	## Key and icon properties for `list_row`.
	ListRowProps : Look.ListRowProps

	## Tone, presentation, and tooltip properties for `list_cell`.
	ListCellProps : Look.ListCellProps

	## Non-selectable section header row inside a `list_view`.
	list_group : Str, { key : Str } -> ListItem
	list_group = |label, { key }| ListGroup({ key, label })

	## Selectable row inside a `list_view` with optional leading icon.
	list_row : ListRowProps, List(ListCell) -> ListItem
	list_row = |props, cells| ListRow({ key: props.key, icon: command_icon_display(props.icon), cells })

	## One cell in a `list_view` row or `tree_grid` node.
	list_cell : Str, ListCellProps -> ListCell
	list_cell = |value, props| FluentCollections.ListCell.{ text: value, tone: props.tone, presentation: props.presentation, tooltip: props.tooltip }

	## Payload for a subtle pill badge displayed on a `TreeNode`.
	TreeBadgeProps : Look.TreeBadgeProps

	## Optional subtle pill badge displayed on a `TreeNode`.
	TreeBadge : Look.TreeBadge

	## Payload for a trailing status indicator displayed on a `TreeNode`.
	TreeStatusProps : Look.TreeStatusProps

	## Optional trailing status indicator displayed on a `TreeNode`.
	TreeStatus : Look.TreeStatus

	## Flat node descriptor passed to `tree_nodes`.
	TreeNode : Look.TreeNode

	## Resolved node item rendered by `tree_view`.
	TreeItem : FluentCollections.TreeItem

	## Multi-column row node rendered by `tree_grid`.
	TreeGridNode : FluentCollections.TreeGridNode

	## Expanded or collapsed state of a tree branch.
	Expansion : Look.Expansion

	## Toggle event payload emitted by `tree_view` and `tree_grid`.
	TreeExpansion : Look.TreeExpansion

	## Nested literal tree node accepted by `tree_literal`.
	TreeLiteral : Look.TreeLiteral

	## Props for `tree_view`.
	TreeViewProps(ctx) := {
		label : Signal(ctx, Str),
		selected : Signal(ctx, Selection),
		on_select : HandlerOf(ctx, Selection),
		on_expand : HandlerOf(ctx, TreeExpansion),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		visible_rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		density : Density ?? Standard,
		label_visibility : LabelVisibility ?? Visible,
	}

	## Display a hierarchy with a selection and a set of expanded branches.
	tree_view : TreeViewProps(ctx), Signal(ctx, List(TreeItem)) -> Elem(ctx)
	tree_view = |props, items| FluentCollections.tree_view(
		{
			label: props.label,
			selected: props.selected.map(fluent_selection),
			on_select: props.on_select.from_payload_by(Signals.const({}), |_, sel| ui_selection(sel)),
			on_toggle: props.on_expand,
			enabled: props.enabled,
			visible_rows: props.visible_rows,
			height: props.height,
			density: props.density,
			extra_attrs: [Signals.attr("label-visibility", label_visibility_word(props.label_visibility))],
		},
		items,
	)

	## Tree items combining a node list and an expanded-key set for `tree_view`.
	tree_nodes : Signal(ctx, List(TreeNode)), Signal(ctx, Set(Str)) -> Signal(ctx, List(TreeItem))
	tree_nodes = |nodes, expanded|
		{ nodes, expanded }.Signals.Signal.map(
			|{ nodes: items, expanded: open }|
				fresh_map(
					items,
					|item| FluentCollections.TreeItem.{
						key: item.key,
						label: item.label,
						parent: item.parent,
						icon: command_icon_display(item.icon),
						icon_tone: item.icon_tone,
						tone: item.tone,
						metadata: item.metadata,
						badge: tree_badge_to_item(item.badge),
						status: tree_status_to_item(item.status),
						tooltip: item.tooltip,
						expanded: open.contains(item.key),
					},
				),
		)

	## Fixed tree items from a nested literal, with the branches whose keys `expanded` holds open.
	tree_literal : List(TreeLiteral), Signal(ctx, Set(Str)) -> Signal(ctx, List(TreeItem))
	tree_literal = |items, expanded| tree_nodes(Signals.const(flatten_tree(items, Root)), expanded)

	## Props for `tree_grid`.
	TreeGridProps(ctx) := {
		label : Signal(ctx, Str),
		columns : List(Column),
		selected : Signal(ctx, Selection),
		on_select : HandlerOf(ctx, Selection),
		on_expand : HandlerOf(ctx, TreeExpansion),
		on_activate : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		on_column_press : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		sort : Signal(ctx, ColumnSort) ?? Signals.const(Unsorted),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		visible_rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		density : Density ?? Standard,
		cell_font : CellFont ?? Default,
		label_visibility : LabelVisibility ?? Visible,
	}

	## Show a hierarchy with multiple columns.
	tree_grid : TreeGridProps(ctx), Signal(ctx, List(TreeGridNode)) -> Elem(ctx)
	tree_grid = |props, nodes| FluentCollections.tree_grid(
		{
			label: props.label,
			columns: fresh_map(props.columns, fluent_list_column),
			selected: props.selected.map(fluent_selection),
			on_select: props.on_select.from_payload_by(Signals.const({}), |_, sel| ui_selection(sel)),
			on_toggle: props.on_expand,
			on_activate: props.on_activate,
			sort: props.sort,
			on_sort: props.on_column_press,
			enabled: props.enabled,
			visible_rows: props.visible_rows,
			height: props.height,
			density: props.density,
			cell_font: props.cell_font,
			extra_attrs: [Signals.attr("label-visibility", label_visibility_word(props.label_visibility))],
		},
		nodes,
	)

	## Draw one element per row of a table, ordered by `sort`.
	rows_by : Signals.Cell(st, Signals.Table(k, v)), (k, v -> s), (Signal(Signals.ViewRow(ctx, k), k), Signals.State(Signals.ViewRow(ctx, k), v) -> Elem(Signals.ViewRow(ctx, k))) -> Elem(ctx)
		where [ctx.store : () -> Signals.Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
	rows_by = |table, sort, template|
		Signals.table_view(
			table,
			{ query: Signals.const({}), plan: |_| { keep: |_, _| Bool.True, sort }, window: Signals.const(Signals.every_row) },
			template,
		)

	## Receive handles for the files selected by the user.
	FileButtonProps(ctx) := {
		on_files : Signals.FilesHandler(ctx),
		selection : [SingleFile, MultipleFiles] ?? SingleFile,
		filters : List(Files.FileFilter) ?? [],
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		icon : Signal(ctx, CommandIcon) ?? Signals.const(NoIcon),
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Open the native Windows file picker. Requires `Grants.files`.
	file_button : Signal(ctx, Str), FileButtonProps(ctx) -> Elem(ctx)
	file_button = |title, props| {
		base = [
			Signals.attr("multiple", bool_word(props.selection == MultipleFiles)),
			Signals.on_files(Change, props.on_files),
		]
		encoded = Look.encode_file_filters(props.filters.map(|FilesInternal.FileFilter.({ label, extensions })| { label, extensions }))
		extra_attrs = if encoded.is_empty() {
			base
		} else {
			base.append(Signals.attr("filters", encoded))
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

	## Handle the chosen folder in `on_folder`.
	FolderButtonProps(ctx) := {
		on_folder : HandlerOf(ctx, Files.FolderSelection),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		icon : Signal(ctx, CommandIcon) ?? Signals.const(NoIcon),
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Open the native Windows folder picker. Requires `Grants.files`.
	folder_button : Signal(ctx, Str), FolderButtonProps(ctx) -> Elem(ctx)
	folder_button = |title, props| {
		handler = props.on_folder.from_payload_by(
			Signals.const({}),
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
				extra_attrs: [Signals.on_files(Change, handler)],
			},
		)
	}

	## Open the native Windows Save As dialog and deliver a deferred `Files.SaveTarget`.
	SaveFileButtonProps(ctx) := {
		on_save : HandlerOf(ctx, Files.SaveFileButtonResult),
		suggested_name : Signal(ctx, Str) ?? Signals.const(""),
		filters : List(Files.FileFilter) ?? [],
		default_extension : [NoDefaultExtension, Extension(Str)] ?? NoDefaultExtension,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		icon : Signal(ctx, CommandIcon) ?? Signals.const(NoIcon),
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Open the native Windows Save As dialog (`Grants.files`).
	save_file_button : Signal(ctx, Str), SaveFileButtonProps(ctx) -> Elem(ctx)
	save_file_button = |title, props| {
		handler = props.on_save.from_payload_by(
			Signals.const({}),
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
			Signals.attr_s("suggested-name", props.suggested_name),
			Signals.attr(
				"default-extension",
				match props.default_extension {
					NoDefaultExtension => ""
					Extension(ext) => ext
				},
			),
			Signals.on_files(Change, handler),
		]
		encoded = Look.encode_file_filters(props.filters.map(|FilesInternal.FileFilter.({ label, extensions })| { label, extensions }))
		extra_attrs = if encoded.is_empty() {
			base
		} else {
			base.append(Signals.attr("filters", encoded))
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

	## Visual border style for `file_drop_target`.
	DropTargetStyle : Look.DropTargetStyle

	## A labeled area that receives Explorer file drops.
	FileDropTargetProps(ctx) := {
		label : Signal(ctx, Str),
		on_files : Signals.FilesHandler(ctx),
		style : DropTargetStyle ?? DropZone,
		label_visibility : LabelVisibility ?? Visible,
		radius : U32 ?? 8,
	}

	## Mount content inside a native Explorer file drop target (`Grants.files`).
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

	## Give the graphic a short accessible name and optional details.
	GraphicDescriptionProps(ctx) := {
		label : Signal(ctx, Str),
		details : Signal(ctx, [NoDetails, Details(Str)]) ?? Signals.const(NoDetails),
	}

	## Read-only surfaces stay out of keyboard traversal by default.
	SurfaceInput(ctx) := [ReadOnly, Interactive(SurfaceInputProps(ctx))]

	## Enable pointer and keyboard input independently.
	SurfaceInputProps(ctx) := {
		pointer : [NoPointer, Pointer(PointerProps(ctx))] ?? NoPointer,
		keys : [NoKeys, FocusedKeys(FocusedKeyProps(ctx))] ?? NoKeys,
	}

	## Pointer binding props for interactive surfaces.
	PointerProps(ctx) := {
		zone : Str,
		down : [NoHandler, Handle(HandlerOf(ctx, Signals.Pointer))] ?? NoHandler,
		move : [NoHandler, Handle(HandlerOf(ctx, Signals.Pointer))] ?? NoHandler,
		up : [NoHandler, Handle(HandlerOf(ctx, Signals.Pointer))] ?? NoHandler,
		cancel : [NoHandler, Handle(HandlerOf(ctx, Signals.Pointer))] ?? NoHandler,
		capture : [NoCapture, CaptureOnPress] ?? NoCapture,
		move_policy : [EveryMove, LatestMove] ?? EveryMove,
	}

	## Focused keyboard binding for interactive surfaces.
	FocusedKeyProps(ctx) := { key : Signals.KeyProps(ctx), handle : HandlerOf(ctx, Signals.Key) }

	## An image's accessible description, dimensions in DIPs, and fit mode.
	AssetImageProps(ctx) := { description : GraphicDescription(ctx), width : U32, height : U32, fit : [Stretch, Contain] ?? Stretch }

	## Show a packaged PNG, JPEG, or BMP asset (`SignalsUi.asset(...)`) via `FluentLayout.hosted_asset_image`.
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

	## Validated immutable RGBA pixel image.
	Raster : Look.Raster

	## Validation or decode error from `raster` or `decode_image`.
	RasterError : Look.RasterError

	## Width, height, and row-major RGBA bytes for `raster`.
	RasterProps : Look.RasterProps

	## Optional raster image bound to an `image` surface.
	ImageSource : Look.ImageSource

	## Display dimensions, fit mode, description, and input for `image`.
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
		raster_input = with_raster_binding(source, |bind, attachment| Signals.element("ui-image-raster", [bind], [attachment]))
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

	## Validate a top-down row-major RGBA raster before displaying it.
	raster : RasterProps -> Try(Raster, RasterError)
	raster = Look.raster

	## Decode a PNG, JPEG, or BMP file capability off the UI thread (`Grants.image_codecs`).
	decode_image : Files.File -> Effect.Ask(Raster, RasterError)
	decode_image = |file| {
		{ start, len, .. } = FileInternal.file_ref(file)
		Effect.ask(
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

	## Texture slot input bound to `shader_view`.
	ShaderTexture : Look.ShaderTexture

	## Uniform parameter value passed to `shader_view`.
	ShaderParameter : Look.ShaderParameter

	## Texture filtering mode for `shader_view`.
	Sampling : Look.Sampling

	## Animation cadence and FPS cap for an animated `shader_view`.
	ShaderAnimation(ctx) := {
		playback : Signal(ctx, [Running, Paused]),
		max_fps : [DisplaySync, Cap(U32), Uncapped] ?? DisplaySync,
	}

	## Compiled shader instruction and register statistics.
	ShaderStats : Look.ShaderStats

	## Give the packaged shader an accessible description, display size, textures, and uniforms.
	ShaderViewProps(ctx) := {
		clock : [Static, Animated(ShaderAnimation(ctx))] ?? Static,
		pointer_uniforms : [Disabled, Enabled] ?? Disabled,
		on_stats : [Ignore, Handle(HandlerOf(ctx, ShaderStats))] ?? Ignore,
		description : GraphicDescription(ctx),
		shader : Str,
		width : Width,
		height : U32,
		texture : Signal(ctx, ShaderTexture) ?? Signals.const(NoTexture),
		second_texture : Signal(ctx, ShaderTexture) ?? Signals.const(NoTexture),
		parameters : Signal(ctx, List(ShaderParameter)) ?? Signals.const([]),
		sampling : Sampling ?? Linear,
		input : SurfaceInput(ctx) ?? ReadOnly,
	}

	## Draw a precompiled `ps_5_0` pixel shader with `Grants.direct3d` via `FluentLayout.hosted_shader_view`.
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

# --- Internal Helpers ---

shader_attrs : SignalsUi.ShaderViewProps(ctx) -> List(Signals.Attr(ctx))
shader_attrs = |props| match props.clock {
	Static => []
	Animated(animation) => {
		stats = match props.on_stats {
			Ignore => []
			Handle(handler) => [
				Signals.attr("shader-stats", "enabled"),
				Signals.on("shader-stats", handler.from_payload_by(Signals.const({}), |_, payload| Look.decode_shader_stats(payload))),
			]
		}
		[
			Signals.attr_s("shader-clock", animation.playback.map(|state| if (state == Running) "running" else "paused")),
			Signals.attr(
				"shader-fps",
				match animation.max_fps {
					DisplaySync => "display"
					Uncapped => "uncapped"
					Cap(fps) => fps.to_str()
				},
			),
			Signals.attr("shader-pointer", if (props.pointer_uniforms == Enabled) "enabled" else "disabled"),
		].concat(stats)
	}
}

surface_input : SignalsUi.SurfaceInput(ctx) -> List(Signals.Attr(ctx))
surface_input = |input| match input {
	ReadOnly => []
	Interactive(props) => {
		pointer = match props.pointer {
			NoPointer => []
			Pointer(binding) => {
				down = match (binding.down, binding.capture) {
					(Handle(handler), CaptureOnPress) => [Signals.on_pointer_capture(handler)]
					(Handle(handler), NoCapture) => [Signals.on_pointer(Down, handler)]
					(NoHandler, _) => []
				}
				move = match (binding.move, binding.move_policy) {
					(Handle(handler), LatestMove) => [Signals.on_pointer_paced(handler)]
					(Handle(handler), EveryMove) => [Signals.on_pointer(Move, handler)]
					(NoHandler, _) => []
				}
				[Signals.prop(Signals.Prop.pointer_zone, binding.zone)]
					.concat(down).concat(move)
					.concat(pointer_handler(Up, binding.up))
					.concat(pointer_handler(Cancel, binding.cancel))
			}
		}
		match props.keys {
			NoKeys => pointer
			FocusedKeys(binding) => pointer.append(Signals.on_key(binding.key, binding.handle))
		}
	}
}

with_raster_binding : Signal(ctx, SignalsUi.ImageSource), (Signals.Attr(Signals.In(ctx, U64)), Elem(Signals.In(ctx, U64)) -> Elem(Signals.In(ctx, U64))) -> Elem(ctx)
with_raster_binding = |source, build| Signals.state(
	0.U64,
	|local| {
		update = { binding: local.signal(), source: source.lift() }.Signals.Signal
		bind = Signals.on("roc-raster-bind", local.set_value(|_, token| U64.from_str(token) ?? 0))
		attachment = Signals.watch(
			update,
			|{ binding, source: current }| if (binding == 0) [] else [Signals.command(bind_raster_command(binding, current))],
			Signals.ignore({}),
		)
		build(bind, attachment)
	},
)

fluent_padding : Look.Padding -> FluentLayout.Padding
fluent_padding = |padding| match padding {
	Uniform(all) => Uniform(all)
	Axes(axes) => Axes(axes)
	Edges(edges) => Edges(edges)
}

fluent_stack_props : Look.StackProps -> FluentLayout.StackProps
fluent_stack_props = |props| {
	spacing: props.spacing,

	## Edge insets in DIPs for containers and panels.
	padding: fluent_padding(props.padding),
	stack_below: props.stack_below,
	align: props.align,
	justify: props.justify,
}

fluent_shader_parameters : List(Look.ShaderParameter) -> List(FluentLayout.ShaderParameter)
fluent_shader_parameters = |params| params.map(|p| { name: p.name, value: p.value })

fluent_panel_surface : Look.PanelSurface -> FluentLayout.PanelSurface
fluent_panel_surface = |surface| match surface {
	Inset => Inset
	Elevated => Elevated
	AccentTint => AccentTint
	Transparent => Transparent
	ShaderSurface(shader) => ShaderSurface({ shader: shader.shader, parameters: fluent_shader_parameters(shader.parameters) })
}

fluent_graphic_description : SignalsUi.GraphicDescription(ctx) -> FluentLayout.GraphicDescription(ctx)
fluent_graphic_description = |description| match description {
	Decorative => Decorative
	Described(props) => Described({ label: props.label, details: props.details })
}

fluent_anchor_rect : Look.AnchorRect -> FluentOverlays.AnchorRect
fluent_anchor_rect = |r| FluentOverlays.AnchorRect.{ x: r.x, y: r.y, w: r.w, h: r.h }

decode_image_kind : U16
decode_image_kind = 41

bind_raster_kind : U16
bind_raster_kind = 120

bind_raster_command : U64, Look.ImageSource -> Effect.Command
bind_raster_command = |binding, source| match source {
	NoImage => Effect.service_command({
		kind: bind_raster_kind,
		payload: ServiceWire.put_u64([], binding).append(0),
		handles: [],
	})
	RasterImage(raster) => match RasterInternal.data(raster) {
		Raw({ width, height, rgba }) => Effect.service_command({
			kind: bind_raster_kind,
			payload: ServiceWire.put_u32(ServiceWire.put_u32(ServiceWire.put_u32(ServiceWire.put_u64([], binding).append(1), width), height), rgba.len().to_u32_wrap()).concat(rgba),
			handles: [],
		})
		Decoded(file) => {
			{ start, len, .. } = FileInternal.file_ref(file)
			Effect.service_command({
				kind: bind_raster_kind,
				payload: ServiceWire.put_u64(ServiceWire.put_u64(ServiceWire.put_u64([], binding).append(2), start), len),
				handles: [FileInternal.blob_handle(file)],
			})
		}
	}
}

read_decoded_image : Effect.Outcome -> Try(Look.Raster, Look.RasterError)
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

bool_word : Bool -> Str
bool_word = |value| if (value) "true" else "false"

fresh_map : List(item), (item -> out) -> List(out)
fresh_map = |items, make| items.fold(List.with_capacity(items.len()), |built, item| built.append(make(item)))

fluent_list_column : Look.WinColumn -> FluentCollections.Column
fluent_list_column = |column| FluentCollections.Column.{
	key: column.key,
	heading: column.heading,

	## Fixed-DIP or fill width constraint.
	width: column.width,
	min_width: column.min_width,
	max_width: column.max_width,
	align: column.align,
	numerals: column.numerals,
	font: match column.font {
		Inherit => Inherit
		Default => Default
		Monospace => Monospace
		PackagedFont(f) => PackagedFont(FluentLayout.PackagedFontProps.{ asset: f.asset, family: f.family, face: f.face, size_scale_pct: f.size_scale_pct })
	},
}

fluent_selection : Look.WinSelection -> FluentControls.Selection
fluent_selection = |selection| match selection {
	NoSelection => NoSelection
	Selected(key) => Selected(key)
}

ui_selection : FluentControls.Selection -> Look.WinSelection
ui_selection = |selection| match selection {
	NoSelection => NoSelection
	Selected(key) => Selected(key)
}

fluent_feedback : Look.Feedback -> FluentControls.Feedback
fluent_feedback = |fb| match fb {
	Clear => Clear
	Info(s) => Info(s)
	Warning(s) => Warning(s)
	Invalid(s) => Invalid(s)
	Success(s) => Success(s)
}

fluent_progress : Look.Progress -> FluentControls.Progress
fluent_progress = |p| match p {
	Idle => Idle
	Indeterminate => Indeterminate
	Determinate({ completed, total }) => Determinate({ completed, total })
}

flatten_tree : List(Look.TreeLiteral), [Root, ChildOf(Str)] -> List(Look.TreeNode)
flatten_tree = |items, parent|
	items.join_map(
		|item| match item {
			Leaf(key, label) => [Look.TreeNode.{ key, label, parent, icon: NoIcon }]
			Branch(key, label, children) => [Look.TreeNode.{ key, label, parent, icon: NoIcon }].concat(flatten_tree(children, ChildOf(key)))
		},
	)

label_visibility_word : Look.LabelVisibility -> Str
label_visibility_word = |visibility| match visibility {
	Visible => "visible"
	AccessibleOnly => "accessible-only"
}

command_icon_display : Look.CommandIcon -> Str
command_icon_display = |icon| match icon {
	NoIcon => ""
	IconAsset(path) => path
	IconGlyph(glyph) => "glyph:${FluentControls.glyph_to_str(glyph)}"
}

tree_badge_to_item : Look.TreeBadge -> FluentCollections.TreeItemBadge
tree_badge_to_item = |badge| match badge {
	NoBadge => NoBadge
	Badge({ label, tone }) => Badge({ label, tone })
}

tree_status_to_item : Look.TreeStatus -> FluentCollections.TreeItemStatus
tree_status_to_item = |status| match status {
	NoStatus => NoStatus
	Status({ icon, tone, tooltip }) => Status({ icon: command_icon_display(icon), tone, tooltip })
}

close_listener : HandlerOf(ctx, {}) -> Signals.Attr(ctx)
close_listener = |handler| Signals.on("close-request", handler.from_payload_by(Signals.const({}), |_, _| {}))

minimize_listener : HandlerOf(ctx, {}) -> Signals.Attr(ctx)
minimize_listener = |handler| Signals.on("minimize-request", handler.from_payload_by(Signals.const({}), |_, _| {}))

placement_listener : HandlerOf(ctx, Look.WinWindowPlacement) -> Signals.Attr(ctx)
placement_listener = |handler| Signals.on(
	"window-placement",
	handler.from_payload_by(
		Signals.const({}),
		|_, raw| Look.decode_window_placement(raw) ?? crash "contract: malformed window-placement payload",
	),
)

tray_event_listener : HandlerOf(ctx, Tray.Event) -> Signals.Attr(ctx)
tray_event_listener = |handler| Signals.on(
	"tray-event",
	handler.from_payload_by(
		Signals.const({}),
		|_, raw| Tray.decode_event(raw) ?? crash "contract: malformed tray-event payload",
	),
)

pointer_handler : [Down, Move, Up, Cancel], [NoHandler, Handle(HandlerOf(ctx, Signals.Pointer))] -> List(Signals.Attr(ctx))
pointer_handler = |phase, binding| match binding {
	NoHandler => []
	Handle(handler) => [Signals.on_pointer(phase, handler)]
}

shader_texture : Look.ShaderTexture -> Str
shader_texture = |texture| match texture {
	NoTexture => ""
	AssetTexture(path) => "asset:${path}"
	RasterTexture(_) => "raster"
}

shader_raster : Str, Signal(ctx, Look.ShaderTexture) -> Elem(ctx)
shader_raster = |slot, texture| {
	source = texture.map(
		|value| match value {
			RasterTexture(raster) => RasterImage(raster)
			_ => NoImage
		},
	)
	with_raster_binding(source, |binding, attachment|
		Signals.element("ui-shader-raster", [Signals.attr("slot", slot), binding], [attachment]))
}

shader_parameters : List(Look.ShaderParameter) -> Str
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

fluent_text_props : Look.FluentTextProps -> FluentLayout.TextProps
fluent_text_props = |props| {
	overflow: props.overflow,
	style: props.style,
	tone: props.tone,
	align: props.align,
	numerals: props.numerals,
	font: match props.font {
		SystemFont => SystemFont
		PackagedFont(f) => PackagedFont(FluentLayout.PackagedFontProps.{ asset: f.asset, family: f.family, face: f.face, size_scale_pct: f.size_scale_pct })
	},

	## Fixed-DIP or fill width constraint.
	width: props.width,
}

fluent_menu_item : SignalsUi.MenuItem(ctx) -> FluentOverlays.MenuItem(ctx)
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

fluent_date_limit : Look.WinDateLimit -> FluentPickers.DateLimit
fluent_date_limit = |limit| match limit {
	NoLimit => NoLimit
	Limit(date) =>
		match FluentPickers.CivilDate.from_parts(date.parts()) {
			Ok(converted) => Limit(converted)
			Err(_) => NoLimit
		}
}

fluent_date_selection : Look.DateSelection -> FluentPickers.DateSelection
fluent_date_selection = |selection| match selection {
	NoDate => NoDate
	Date(date) =>
		match FluentPickers.CivilDate.from_parts(date.parts()) {
			Ok(converted) => Date(converted)
			Err(_) => NoDate
		}
}

ui_date_selection : FluentPickers.DateSelection -> Look.DateSelection
ui_date_selection = |selection| match selection {
	NoDate => NoDate
	Date(date) =>
		match Look.CivilDate.from_parts(date.parts()) {
			Ok(converted) => Date(converted)
			Err(_) => NoDate
		}
}

fluent_time_selection : Look.TimeSelection -> FluentPickers.TimeSelection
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

ui_time_selection : FluentPickers.TimeSelection -> Look.TimeSelection
ui_time_selection = |selection| match selection {
	NoTime => NoTime
	Time(time) => {
		p = time.parts()
		match Look.CivilTime.from_parts({ hour: p.hour, minute: p.minute, second: p.second }) {
			Ok(converted) => Time(converted)
			Err(_) => NoTime
		}
	}
}

# --- Wire & Integration Tests ---

ui_mount_wire_bytes : (() -> Elem(Signals.Root)) -> List(U8)
ui_mount_wire_bytes = |view| {
	(_, commands, _) = (Program.driver(ProgramCore.program(|| view())).init)([], [])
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

## `SignalsUi.empty` mounts identically to an empty text placeholder and works in `Signals.when` false branches.
expect {
	empty_bytes = ui_mount_wire_bytes(|| SignalsUi.empty())
	text_bytes = ui_mount_wire_bytes(|| Signals.text(""))
	when_bytes = ui_mount_wire_bytes(
		|| Signals.when(
			Signals.const(Bool.False),
			|| SignalsUi.text(Signals.const("Hidden")),
			|| SignalsUi.empty(),
		),
	)
	empty_bytes == text_bytes and !ui_wire_contains(when_bytes, "Hidden")
}

## `SignalsUi.combo_box` and `SignalsUi.text_field` default to `Fill` (`100%`) and accept `Fixed(240)` and `Natural`.
expect {
	cb_fill = ui_mount_wire_bytes(
		|| Signals.state(
			NoSelection,
			|local| SignalsUi.combo_box(
				{ label: Signals.const("Mode"), selected: local.signal(), on_select: local.set_value(|_, next| next) },
				SignalsUi.options([{ key: "a", label: "Alpha" }]),
			),
		),
	)
	cb_fixed = ui_mount_wire_bytes(
		|| Signals.state(
			NoSelection,
			|local| SignalsUi.combo_box(
				{ label: Signals.const("Mode"), selected: local.signal(), on_select: local.set_value(|_, next| next), width: Fixed(240) },
				SignalsUi.options([{ key: "a", label: "Alpha" }]),
			),
		),
	)
	cb_natural = ui_mount_wire_bytes(
		|| Signals.state(
			NoSelection,
			|local| SignalsUi.combo_box(
				{ label: Signals.const("Mode"), selected: local.signal(), on_select: local.set_value(|_, next| next), width: Natural },
				SignalsUi.options([{ key: "a", label: "Alpha" }]),
			),
		),
	)
	tf_fill = ui_mount_wire_bytes(
		|| Signals.state(
			"",
			|local| SignalsUi.text_field(local.signal(), { label: Signals.const("Query"), on_input: local.set_value(|_, next| next) }),
		),
	)
	tf_fixed = ui_mount_wire_bytes(
		|| Signals.state(
			"",
			|local| SignalsUi.text_field(local.signal(), { label: Signals.const("Query"), on_input: local.set_value(|_, next| next), width: Fixed(240) }),
		),
	)
	ui_wire_contains(cb_fill, "layout-w")
		and ui_wire_contains(cb_fill, "100%")
		and !ui_wire_contains(cb_fill, "layout-shrink")
		and ui_wire_contains(cb_fixed, "240")
		and ui_wire_contains(cb_fixed, "layout-shrink")
		and !ui_wire_contains(cb_fixed, "100%")
		and !ui_wire_contains(cb_natural, "layout-w")
		and ui_wire_contains(tf_fill, "100%")
		and ui_wire_contains(tf_fixed, "240")
}

## `SignalsUi.window` wires `window-scroll`, `layout-viewport-fit`, `min-size`, `max-size`, `status_bar`, and `toast_layer`.
expect {
	win_bytes = ui_mount_wire_bytes(
		|| SignalsUi.window(
			{
				min_size: Signals.const(Constrained({ width: Dip(640), height: Dip(480) })),
				max_size: Signals.const(Constrained({ width: Dip(960) })),
				status_bar: StatusBar(SignalsUi.text(Signals.const("Ready"))),
				toast_layer: ToastLayer(SignalsUi.text(Signals.const("Toast"))),
			},
			SignalsUi.vstack(
				{ spacing: 12, padding: 16, stack_below: 640 },
				[SignalsUi.text(Signals.const("Hello"))],
			),
		),
	)
	ui_wire_contains(win_bytes, "window-scroll")
		and ui_wire_contains(win_bytes, "layout-viewport-fit")
		and ui_wire_contains(win_bytes, "toast-layer")
		and ui_wire_contains(win_bytes, "min-size")
		and ui_wire_contains(win_bytes, "640,480")
		and ui_wire_contains(win_bytes, "max-size")
		and ui_wire_contains(win_bytes, "960,unconstrained")
		and ui_wire_contains(win_bytes, "layout-gap")
		and ui_wire_contains(win_bytes, "layout-pad")
}

## `SignalsUi.asset_image` and `SignalsUi.shader_view` emit Windows `prim-image` wire attributes.
expect {
	img_bytes = ui_mount_wire_bytes(
		|| SignalsUi.asset_image(
			Signals.const(SignalsUi.asset("hero.png")),
			{ description: Described({ label: Signals.const("Hero") }), width: 120, height: 80 },
		),
	)
	sh_bytes = ui_mount_wire_bytes(
		|| SignalsUi.shader_view({
			description: Described({ label: Signals.const("Glow") }),
			shader: SignalsUi.asset("glow.cso"),
			width: 240,
			height: 120,
			clock: Animated({ playback: Signals.const(Running), max_fps: Cap(30) }),
			parameters: Signals.const([{ name: "hue", value: 0.5 }]),
		}),
	)
	ui_wire_contains(img_bytes, "prim-image")
		and ui_wire_contains(img_bytes, "asset-ref:hero.png")
		and ui_wire_contains(img_bytes, "a11y-name")
		and ui_wire_contains(sh_bytes, "prim-image")
		and ui_wire_contains(sh_bytes, "shader-view")
		and ui_wire_contains(sh_bytes, "asset-ref:glow.cso")
		and ui_wire_contains(sh_bytes, "shader-clock")
		and ui_wire_contains(sh_bytes, "shader-fps")
}

## Dialogs, anchored overlays, copy_html_button, save_file_button, and TreeNode tone emit expected wire attributes.
expect {
	dlg_bytes = ui_mount_wire_bytes(
		|| Signals.state(
			Bool.True,
			|open| SignalsUi.dialog(
				{
					title: Signals.const("Confirm"),
					open: open.signal(),
					on_close_request: open.set_value(|_, _| Bool.False),
					footer: Footer(SignalsUi.text(Signals.const("Actions"))),
				},
				SignalsUi.text(Signals.const("Body")),
			),
		),
	)
	copy_html_bytes = ui_mount_wire_bytes(
		|| Signals.state(
			"",
			|local| SignalsUi.copy_html_button(
				Signals.const("Copy Table"),
				{
					html: Signals.const("<table><tr><td>A</td></tr></table>"),
					text: Signals.const("A"),
					on_result: local.set_value(|_, res| Str.inspect(res)),
				},
			),
		),
	)
	save_btn_bytes = ui_mount_wire_bytes(
		|| Signals.state(
			"",
			|local| SignalsUi.save_file_button(
				Signals.const("Export Zip"),
				{
					suggested_name: Signals.const("project.zip"),
					filters: [{ label: "Zip Archive", extensions: ["zip"] }],
					default_extension: Extension("zip"),
					on_save: local.set_value(|_, res| Str.inspect(res)),
				},
			),
		),
	)
	ui_wire_contains(dlg_bytes, "@dialog.fill")
		and ui_wire_contains(dlg_bytes, "@dialog.footer")
		and ui_wire_contains(copy_html_bytes, "host-copy-html")
		and ui_wire_contains(copy_html_bytes, "host-copy-html-text")
		and ui_wire_contains(copy_html_bytes, "host-copy-result")
		and ui_wire_contains(save_btn_bytes, "save-file-button")
		and ui_wire_contains(save_btn_bytes, "project.zip")
}

## `SignalsUi.vstack`, `hstack`, `panel`, and `test_id` emit `data-testid` when non-empty and omit it when empty.
expect {
	plain_bytes = ui_mount_wire_bytes(
		|| SignalsUi.vstack(
			{},
			[
				SignalsUi.hstack({}, [SignalsUi.panel({}, SignalsUi.test_id("", SignalsUi.badge(Signals.const("OK"), {})))]),
			],
		),
	)
	tid_bytes = ui_mount_wire_bytes(
		|| SignalsUi.vstack(
			{ test_id: "root-stack" },
			[
				SignalsUi.hstack(
					{ test_id: "row-stack" },
					[
						SignalsUi.panel({ test_id: "card-panel" }, SignalsUi.test_id("status-badge", SignalsUi.badge(Signals.const("OK"), {}))),
					],
				),
			],
		),
	)
	!ui_wire_contains(plain_bytes, "data-testid")
		and ui_wire_contains(tid_bytes, "data-testid")
		and ui_wire_contains(tid_bytes, "root-stack")
		and ui_wire_contains(tid_bytes, "row-stack")
		and ui_wire_contains(tid_bytes, "card-panel")
		and ui_wire_contains(tid_bytes, "status-badge")
}

## `SignalsUi.code_area` emits monospace `font-family`, reactive `edit-spans`, and optional `line-numbers`; plain `text_area` omits them.
expect {
	plain_area = ui_mount_wire_bytes(
		|| SignalsUi.text_area(Signals.const("let x = 1"), { label: Signals.const("Notes") }),
	)
	highlighted_area = ui_mount_wire_bytes(
		|| SignalsUi.code_area(
			Signals.const("let x = 1"),
			{
				label: Signals.const("Expr"),
				highlight: |_| [{ start: 0, len: 3, token: Keyword }, { start: 8, len: 1, token: NumberLit }],
			},
		),
	)
	no_gutter_area = ui_mount_wire_bytes(
		|| SignalsUi.code_area(
			Signals.const("let x = 1"),
			{
				label: Signals.const("Expr"),
				line_numbers: Bool.False,
			},
		),
	)
	!ui_wire_contains(plain_area, "edit-spans")
		and !ui_wire_contains(plain_area, "line-numbers")
		and ui_wire_contains(highlighted_area, "code-area")
		and ui_wire_contains(highlighted_area, "Cascadia Mono, Consolas, monospace")
		and ui_wire_contains(highlighted_area, "edit-spans")
		and ui_wire_contains(highlighted_area, "0,3,#")
		and ui_wire_contains(highlighted_area, "8,1,#")
		and ui_wire_contains(highlighted_area, "line-numbers")
		and ui_wire_contains(highlighted_area, "line-number-color")
		and ui_wire_contains(highlighted_area, "@text.secondary")
		and !ui_wire_contains(no_gutter_area, "line-numbers")
		and !ui_wire_contains(no_gutter_area, "line-number-color")
}

## `SignalsUi.tree_nodes` forwards optional badge, metadata, status, icon tone, and tooltip fields cleanly.
expect {
	default_wire = ui_mount_wire_bytes(
		|| Signals.state(
			NoSelection,
			|sel| SignalsUi.tree_view(
				{
					label: Signals.const("Workspace"),
					selected: sel.signal(),
					on_select: sel.set_value(|_, next| next),
					on_expand: sel.set_value(|cur, _| cur),
				},
				SignalsUi.tree_nodes(
					Signals.const([
						SignalsUi.TreeNode.{ key: "root", label: "Root", parent: Root },
						SignalsUi.TreeNode.{ key: "leaf", label: "plain.csv", parent: ChildOf("root") },
					]),
					Signals.const(Set.single("root")),
				),
			),
		),
	)
	rich_wire = ui_mount_wire_bytes(
		|| Signals.state(
			Selected("sell"),
			|sel| SignalsUi.tree_view(
				{
					label: Signals.const("Ratecards"),
					selected: sel.signal(),
					on_select: sel.set_value(|_, next| next),
					on_expand: sel.set_value(|cur, _| cur),
				},
				SignalsUi.tree_nodes(
					Signals.const([
						SignalsUi.TreeNode.{ key: "grp", label: "Rates", parent: Root, icon: IconGlyph(Folder) },
						SignalsUi.TreeNode.{
							key: "sell",
							label: "ratecard_sell.csv",
							parent: ChildOf("grp"),
							icon: IconGlyph(File),
							icon_tone: Accent,
							metadata: "18 rows",
							badge: Badge({ label: "Sell" }),
							status: Status({ icon: IconGlyph(Warning), tone: Warning, tooltip: "Missing zone" }),
							tooltip: "rates/ratecard_sell.csv",
						},
					]),
					Signals.const(Set.single("grp")),
				),
			),
		),
	)
	!ui_wire_contains(default_wire, "text-tabular")
		and !ui_wire_contains(default_wire, "rates/")
		and ui_wire_contains(default_wire, "24")
		and ui_wire_contains(rich_wire, "Sell")
		and ui_wire_contains(rich_wire, "18 rows")
		and ui_wire_contains(rich_wire, "text-tabular")
		and ui_wire_contains(rich_wire, "@text.accent")
		and ui_wire_contains(rich_wire, "@text.warning")
		and ui_wire_contains(rich_wire, "\u(E7BA)")
		and ui_wire_contains(rich_wire, "Missing zone")
		and ui_wire_contains(rich_wire, "rates/ratecard_sell.csv")
		and ui_wire_contains(rich_wire, "ratecard_sell.csv, Sell, 18 rows")
}
