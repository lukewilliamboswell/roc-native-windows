import Effect
import FileInternal
import Files
import FilesInternal
import FluentCollections
import FluentControls
import FluentLayout
import FluentOverlays
import FluentPickers
import FluentTokens
import IconInternal
import ListWords
import Look
import Primitive
import Program
import RasterInternal
import ServiceWire
import Signals
import SystemFacts
import Tea
import TeaRuntime
import Tray
import UiAttrs
import UiWords

## Native Fluent 2 Windows controls, layout containers, dialogs, and packaged assets
## built on immutable TEA `View(msg)` trees.
##
## **When to use:** You are building a TEA app with `Tea.program*` and want
## declarative `View(msg)` controls, layouts, overlays, and SceneHost wire
## parity with `SignalsUi`.
## **Where to start:** Return `TeaUi.window` from `view` and build child
## trees with `TeaUi.vstack`, `TeaUi.hstack`, `TeaUi.button`, and `TeaUi.text`.
TeaUi := [].{

	# --- View & TEA Composition Helpers ---

	## Declarative TEA view node producing messages of type `msg`.
	View(msg) : Tea.View(msg)

	## Combine a list of sibling views without adding a wrapper element.
	fragment = Tea.fragment

	## Attach a stable diff key to a child view for keyed list updates.
	keyed = Tea.keyed

	## Memoize a subtree builder by comparing an equality key across renders.
	lazy = Tea.lazy

	## Adapt a child view's message type via a mapping function.
	map_view = Tea.map_view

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

	## Tray menu item/properties for `TeaUi.WindowProps.tray`.
	TrayMenuProps(msg) := {
		open : Bool,
		on_dismiss : [Ignored, Handled(msg)] ?? Ignored,
		label : Str ?? "Tray menu",
		items : List(MenuItem(msg)),
	}

	## Tray icon properties for `TeaUi.WindowProps.tray`.
	TrayProps(msg) := {
		key : Str ?? "main",
		icon : Tray.IconSource ?? AppIcon,
		tooltip : Str ?? "",
		on_event : [Ignored, Handled(Tray.Event -> msg)] ?? Ignored,
		menu : [NoMenu, Menu(TrayMenuProps(msg))] ?? NoMenu,
	}

	## Top-level window properties for `TeaUi.window`.
	WindowProps(msg) := {
		appearance : AppearanceProps ?? {},
		status_bar : [NoStatusBar, StatusBar(View(msg))] ?? NoStatusBar,
		toast_layer : [NoToastLayer, ToastLayer(View(msg))] ?? NoToastLayer,
		taskbar_progress : Progress ?? Idle,
		title : WindowTitle ?? AppTitle,
		close : [UseDefaultClose, Handle(msg)] ?? UseDefaultClose,
		startup : WindowStartup ?? {},
		min_size : WindowBounds ?? Unbounded,
		max_size : WindowBounds ?? Unbounded,
		visibility : WindowVisibility ?? Visible,
		on_minimize : [UseDefaultMinimize, Handle(msg)] ?? UseDefaultMinimize,
		on_system_facts : [Ignore, Handle(SystemFacts -> msg)] ?? Ignore,
		on_placement_change : [IgnorePlacement, Handle(WindowPlacement -> msg)] ?? IgnorePlacement,
		tray : [NoTray, Tray(TrayProps(msg))] ?? NoTray,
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

	## Configure the app's outermost window or declare a member of `TeaUi.windows`.
	window : WindowProps(msg), View(msg) -> View(msg)
	window = |props, content| {
		scroll_body = tea_scroll(
			{
				axis: Y,
				layout: UiAttrs.window_scroll_layout,
				extra_attrs: [
					attr("spec-kind", "window-scroll"),
					attr("layout-viewport-fit", "true"),
				],
			},
			[content],
		)
		column_children = match props.status_bar {
			NoStatusBar => [scroll_body]
			StatusBar(bar) => [scroll_body, bar]
		}
		main_column = tea_box({ layout: UiAttrs.window_main_column_layout }, column_children)
		frame_children = match props.toast_layer {
			NoToastLayer => [main_column]
			ToastLayer(layer) => [
				main_column,
				tea_box(
					{
						layout: UiAttrs.window_toast_layer_layout,
						extra_attrs: [
							attr("pick", "none"),
							attr("spec-kind", "toast-layer"),
						],
					},
					[layer],
				),
			]
		}
		root = tea_box(
			{
				layout: UiAttrs.window_frame_layout,
				extra_attrs: [attr("spec-kind", "window-frame")],
			},
			frame_children,
		)
		body = TeaRuntime.elem({
			tag: "ui-window-content",
			key: NoKey,
			attrs: [],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [root],
		})
		tray_chrome = match props.tray {
			NoTray => []
			Tray(tray_props) => {
				tray_menu = match tray_props.menu {
					NoMenu => []
					Menu(menu_props) => [
						TeaRuntime.elem({
							tag: "ui-tray-menu",
							key: NoKey,
							attrs: [],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [
								tea_box(
									{
										layout: UiAttrs.menu_surface_layout(Cursor),
										paint: UiAttrs.menu_surface_paint,
										a11y: Primitive.A11y.{ role: Role(Menu) },
										extra_attrs: []
											|> UiAttrs.overlay_root_attrs(attr, Menu, menu_props.open, Cursor)
											.append(attr("spec-kind", "menu"))
											.append(attr("a11y-name", menu_props.label)),
										listeners: [] |> add_tap_listener("overlay-dismiss", menu_props.on_dismiss),
									},
									if (menu_props.open) menu_props.items.map(tea_menu_item) else [tea_overlay_empty()],
								),
							],
						}),
					]
				}
				[
					TeaRuntime.elem({
						tag: "ui-tray",
						key: NoKey,
						attrs: [
							attr("tray-key", tray_props.key),
							attr("tray-icon", Tray.encode_icon_source(tray_props.icon)),
							attr("tray-tooltip", tray_props.tooltip),
						],
						props: [],
						listeners: match tray_props.on_event {
							Ignored => []
							Handled(fn) => [{ event: "tray-event", kind: 1, policies: 0, handler: Text(|raw| fn(Tray.decode_event(raw) ?? crash "contract: malformed tray-event payload")) }]
						},
						focus_name: Unnamed,
						children: tray_menu,
					}),
				]
			}
		}
		attrs = UiAttrs.window_attrs(
			[],
			attr,
			{
				appearance: props.appearance,
				taskbar_progress: props.taskbar_progress,
				title: props.title,
				visibility: props.visibility,
				min_size: props.min_size,
				max_size: props.max_size,
				startup: props.startup,
			},
		)
		var $listeners = []
		match props.close {
			UseDefaultClose => {}
			Handle(m) => {
				$listeners = $listeners.append({ event: "close-request", kind: 1, policies: 0, handler: Tap(m) })
			}
		}
		match props.on_minimize {
			UseDefaultMinimize => {}
			Handle(m) => {
				$listeners = $listeners.append({ event: "minimize-request", kind: 1, policies: 0, handler: Tap(m) })
			}
		}
		match props.on_placement_change {
			IgnorePlacement => {}
			Handle(fn) => {
				$listeners = $listeners.append({
					event: "window-placement",
					kind: 1,
					policies: 0,
					handler: Text(|raw| fn(Look.decode_window_placement(raw) ?? crash "contract: malformed window-placement payload")),
				})
			}
		}
		match props.on_system_facts {
			Ignore => {}
			Handle(fn) => {
				$listeners = $listeners.append({
					event: "roc-system-facts",
					kind: 1,
					policies: 0,
					handler: Text(|raw| fn(SystemFacts.decode(raw) ?? crash "contract: invalid window system facts")),
				})
			}
		}
		TeaRuntime.elem({
			tag: "ui-window",
			key: NoKey,
			attrs,
			props: [],
			listeners: $listeners,
			focus_name: Unnamed,
			children: [body].concat(tray_chrome),
		})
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
	vstack : StackProps, List(View(msg)) -> View(msg)
	vstack = |props, children|
		tea_box(
			{
				layout: UiAttrs.stack_layout_props(Column, props),
				extra_attrs: UiAttrs.test_id_attrs([], attr, props.test_id),
			},
			children,
		)

	## Lay out children horizontally, or vertically below a configured width in DIP.
	hstack : StackProps, List(View(msg)) -> View(msg)
	hstack = |props, children|
		tea_box(
			{
				layout: UiAttrs.stack_layout_props(Row, props),
				extra_attrs: UiAttrs.test_id_attrs([], attr, props.test_id),
			},
			children,
		)

	## Attach a `data-testid` locator for `Spec` / UI automation queries.
	## Returns `child` unchanged when `id` is empty; otherwise wraps `child`
	## in a minimal stretching container box carrying `data-testid`.
	test_id : Str, View(msg) -> View(msg)
	test_id = |id, child|
		if id.is_empty() {
			child
		} else {
			tea_box(
				{
					layout: UiAttrs.test_id_layout,
					extra_attrs: [attr("data-testid", id)],
				},
				[child],
			)
		}

	## A label whose text is rendered as body Fluent 2 text.
	text : Str -> View(msg)
	text = |value| text_with(value, {})

	## Built-in Segoe Fluent icon glyph.
	Glyph : Look.Glyph

	## Optional icon shown in buttons, tabs, menus, and toolbars.
	CommandIcon : Look.CommandIcon

	## Visual prominence of a button (`Standard`, `Accent`, `Subtle`, or `Critical`).
	ButtonEmphasis : Look.ButtonEmphasis

	## Optional prefix or suffix adornment rendered inside a text field.
	TextAdornment : [NoAdornment, TextAffix(Str), IconAdornment(CommandIcon)]

	## Reveal-button behavior for masked password fields.
	PasswordRevealMode : Look.PasswordRevealMode

	## Optional character count limit for text entry controls.
	MaxLength : Look.MaxLength

	## Validation feedback message and tone attached to an input control.
	Feedback : Look.Feedback

	## A single-line editable field.
	TextFieldProps(msg) := {
		on_input : [Ignored, Handled(Str -> msg)] ?? Ignored,
		placeholder : Str ?? "",
		label : Str,
		label_visibility : LabelVisibility ?? Visible,
		enabled : Bool ?? Bool.True,
		read_only : Bool ?? Bool.False,
		input_mode : [PlainText, Password] ?? PlainText,
		password_reveal : PasswordRevealMode ?? Never,
		leading : TextAdornment ?? NoAdornment,
		trailing : TextAdornment ?? NoAdornment,
		clearable : Bool ?? Bool.True,
		max_length : MaxLength ?? Unlimited,
		show_counter : Bool ?? Bool.False,
		text_align : [Start, Center, End] ?? Start,
		numerals : [Proportional, Tabular] ?? Proportional,
		required : Bool ?? Bool.False,
		feedback : Feedback ?? Clear,
		tooltip : Str ?? "",
		width : SizeSpec ?? Fill,
		reference : Str ?? "",
		on_blur : [Ignore, Handle(msg)] ?? Ignore,
		on_focus : [Ignore, Handle(msg)] ?? Ignore,
		on_focus_change : [Ignore, Handle(Bool -> msg)] ?? Ignore,
		on_submit : [Ignore, Handle(Str -> msg)] ?? Ignore,
	}

	## A single-line editable field over `prim-text-edit`.
	text_field : Str, TextFieldProps(msg) -> View(msg)
	text_field = |value, props| {
		has_visible_label = match props.label_visibility {
			AccessibleOnly => Bool.False
			Visible => !props.label.is_empty()
		}
		label_id = UiAttrs.text_field_a11y_id(props.label, "label")
		feedback_id = UiAttrs.text_field_a11y_id(props.label, "feedback")
		has_fb = UiAttrs.has_feedback(props.feedback)
		is_invalid = UiAttrs.is_feedback_invalid(props.feedback)
		edit_mode : Primitive.TextEditMode
		edit_mode = match (props.input_mode, props.password_reveal) {
			(Password, Never) => Password
			_ => Plain
		}
		var $edit_extra = []
			|> UiAttrs.add_non_empty(attr, "a11y-name", props.label)
			|> UiAttrs.add_non_empty(attr, "a11y-description", props.tooltip)
			|> UiAttrs.add_if(attr, !props.enabled, "a11y-disabled", "true")
			|> UiAttrs.add_if(attr, is_invalid, "a11y-invalid", "true")
			|> UiAttrs.add_if(attr, !props.label.is_empty(), "a11y-labelled-by", label_id)
			|> UiAttrs.add_if(attr, has_fb, "a11y-described-by", feedback_id)
		match (props.input_mode, props.password_reveal) {
			(Password, ToggleReveal) | (Password, HoldToReveal) => {
				$edit_extra = $edit_extra.append(attr("input-mode", "password"))
			}
			_ => {}
		}
		var $listeners = match props.on_input {
			Ignored => [{ event: "input", kind: 1, policies: 0, handler: Filter(|_| Err(Ignore)) }]
			Handled(fn) => [{ event: "input", kind: 1, policies: 0, handler: Text(fn) }]
		}
		$listeners = $listeners.append(
			match props.on_focus_change {
				Ignore => { event: "focus-change", kind: 1, policies: 0, handler: Filter(|_| Err(Ignore)) }
				Handle(fn) => { event: "focus-change", kind: 1, policies: 0, handler: Text(|raw| fn(raw == "true")) }
			},
		)
		match props.on_focus {
			Ignore => {}
			Handle(m) => {
				$listeners = $listeners.append({ event: "focus", kind: 1, policies: 0, handler: Tap(m) })
			}
		}
		match props.on_blur {
			Ignore => {}
			Handle(m) => {
				$listeners = $listeners.append({ event: "blur", kind: 1, policies: 0, handler: Tap(m) })
			}
		}
		match props.on_submit {
			Ignore => {}
			Handle(fn) => {
				$listeners = $listeners.append({ event: "edit-submit", kind: 1, policies: 0, handler: Tap(fn(value)) })
			}
		}
		edit_node = tea_text_edit({
			value,
			placeholder: props.placeholder,
			input_mode: edit_mode,
			multiline: Bool.False,
			read_only: props.read_only,
			max_length: props.max_length,
			enabled: props.enabled,
			layout: UiAttrs.field_edit_layout,
			style: UiAttrs.field_edit_style(props.enabled, props.text_align, props.numerals),
			a11y: Primitive.A11y.{ role: Role(TextInput), required: props.required },
			extra_attrs: $edit_extra,
			listeners: $listeners,
		})
		var $row_kids = []
		match tea_adornment_inline(props.leading, Bool.True) {
			Ok(node) => {
				$row_kids = $row_kids.append(node)
			}
			Err(_) => {}
		}
		$row_kids = $row_kids.append(edit_node)
		match tea_adornment_inline(props.trailing, Bool.False) {
			Ok(node) => {
				$row_kids = $row_kids.append(node)
			}
			Err(_) => {}
		}
		field_box = tea_box(
			{
				layout: UiAttrs.field_box_layout,
				paint: UiAttrs.field_box_paint(Bool.False, props.enabled, props.feedback),
			},
			[
				tea_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							align: Center,
							w: Pct(100.0),
							h: Pct(100.0),
						},
					},
					$row_kids,
				),
				tea_box(
					{
						layout: UiAttrs.field_bottom_bar_layout(Bool.False, props.feedback),
						paint: UiAttrs.field_bottom_bar_paint(Bool.False, props.enabled, props.feedback),
					},
					[],
				),
			],
		)
		var $col_kids = []
		if has_visible_label {
			$col_kids = $col_kids.append(
				tea_text(
					props.label,
					{
						layout: UiAttrs.field_label_layout,
						style: UiAttrs.field_label_text_paint(props.enabled),
						a11y: Primitive.A11y.{ id: label_id },
					},
				),
			)
		}
		$col_kids = $col_kids.append(field_box)
		if props.show_counter {
			n_chars = UiAttrs.count_unicode_scalars(value)
			(counter_text, counter_color) = match props.max_length {
				MaxChars(limit) if limit > 0 => {
					lim_u64 = limit.to_u64()
					c_tok =
						if n_chars >= lim_u64 {
							"@text.critical"
						} else if n_chars * 10 >= lim_u64 * 9 {
							"@text.warning"
						} else {
							"@text.secondary"
						}
					("${n_chars.to_str()} / ${lim_u64.to_str()}", c_tok)
				}
				_ => (n_chars.to_str(), "@text.secondary")
			}
			counter_elem = tea_text(
				counter_text,
				{
					layout: Primitive.Layout.{ layout_margin: Primitive.Edges.{ top: 4.0, left: 8.0 }, shrink: 0.0 },
					style: Primitive.TextPaint.{
						text_style: "caption",
						color_token: counter_color,
						align: End,
						wrap: NoWrap,
						numerals: Tabular,
					},
				},
			)
			footer_kids =
				if has_fb {
					[tea_feedback_text(props.label, props.feedback, feedback_id, Bool.True), counter_elem]
				} else {
					[counter_elem]
				}
			$col_kids = $col_kids.append(
				tea_box(
					{ layout: Primitive.Layout.{ dir: Row, justify: Between, align: Start, w: Pct(100.0) } },
					footer_kids,
				),
			)
		} else if has_fb {
			$col_kids = $col_kids.append(tea_feedback_text(props.label, props.feedback, feedback_id, Bool.True))
		}
		body_width : Primitive.Dim
		body_width = match props.width {
			Natural => Auto
			Fixed(_) | Fill => Pct(100.0)
		}
		inner_body = tea_box({ layout: Primitive.Layout.{ dir: Column, w: body_width } }, $col_kids)
		tea_box(
			{
				layout: UiAttrs.control_width_layout(props.width),
				a11y: Primitive.A11y.{ read_only: props.read_only, required: props.required },
				extra_attrs: [attr("spec-kind", "text-field")]
					|> UiAttrs.add_non_empty(attr, "a11y-name", props.label)
					|> UiAttrs.add_if(attr, !props.enabled, "a11y-disabled", "true")
					|> UiAttrs.add_if(attr, is_invalid, "a11y-invalid", "true"),
				focus_name: if (props.reference.is_empty()) Unnamed else Named(props.reference),
			},
			[inner_body],
		)
	}

	## Background surface role for `panel` containers.
	PanelSurface : Look.PanelSurface

	## Border style for `panel` containers.
	PanelBorder : Look.PanelBorder

	## Surface, border, padding, sizing, and corner radius for `panel`.
	PanelProps : Look.PanelProps

	## Group related content on a single Fluent 2 surface.
	panel : PanelProps, View(msg) -> View(msg)
	panel = |props, content| {
		surface = match props.surface {
			Inset => Inset
			Elevated => Elevated
			AccentTint => AccentTint
			Transparent => Transparent
			ShaderSurface(s) => ShaderSurface(s)
		}
		tea_box(
			{
				layout: UiAttrs.panel_layout_props(props),
				paint: UiAttrs.panel_paint(surface, props.border, props.radius),
				extra_attrs: UiAttrs.panel_extra_attrs_props([], attr, props),
			},
			[content],
		)
	}

	## Allowed scroll directions for `scroll_view`.
	ScrollAxis : Look.ScrollAxis

	## Scroll axes, padding, and size constraints for `scroll_view`.
	ScrollViewProps : Look.WinScrollProps

	## Mount content inside an independently scrollable viewport container.
	scroll_view : ScrollViewProps, View(msg) -> View(msg)
	scroll_view = |props, content|
		tea_scroll(
			{
				axis: UiAttrs.scroll_axis(props.axis),
				layout: UiAttrs.scroll_view_layout_props(props),
				extra_attrs: UiAttrs.scroll_view_extra_attrs([], attr),
			},
			[content],
		)

	## Transparent flexible spacer that absorbs leftover space along a stack's main axis.
	spacer : () -> View(msg)
	spacer = || tea_box({ layout: UiAttrs.spacer_layout }, [])

	## Empty zero-footprint placeholder element suited to conditional view branches.
	empty : () -> View(msg)
	empty = || TeaRuntime.text("")

	## Horizontal or vertical orientation for `divider`.
	DividerOrientation : Look.DividerOrientation

	## Orientation options for `divider`.
	DividerProps : Look.DividerProps

	## Subtle 1px hairline separator drawn in the resolved palette divider color.
	divider : DividerProps -> View(msg)
	divider = |props|
		tea_box(
			{
				layout: UiAttrs.divider_layout(props.orientation),
				paint: UiAttrs.divider_paint,
				extra_attrs: [attr("spec-kind", "divider")],
			},
			[],
		)

	## Give a child a weighted share of leftover space along its parent stack's main axis.
	flex : U32, View(msg) -> View(msg)
	flex = |weight, child| tea_box({ layout: UiAttrs.flex_layout(weight) }, [child])

	## Spacing and padding for `wrap` containers.
	WrapProps : Look.WinWrapProps

	## Lay out children left-to-right, wrapping onto the next line.
	wrap : WrapProps, List(View(msg)) -> View(msg)
	wrap = |props, children| tea_box({ layout: UiAttrs.wrap_layout_props(props) }, children)

	## Automatic or fixed column count rule for `grid`.
	GridColumns : Look.GridColumns

	## Column count, gap, and padding for `grid`.
	GridProps : Look.WinGridProps

	## Lay out children in equal-width column tracks with equalized row heights.
	grid : GridProps, List(View(msg)) -> View(msg)
	grid = |props, children|
		tea_box(
			{
				layout: UiAttrs.grid_layout_props(props),
				extra_attrs: UiAttrs.grid_extra_attrs([], attr),
			},
			children,
		)

	## Horizontal or vertical axis dividing `split_pane`.
	SplitOrientation : Look.SplitOrientation

	## Orientation, initial split, and minimum pane sizes for `split_pane`.
	SplitPaneProps : Look.SplitPaneProps

	## Mount two resizable panes separated by an interactive splitter bar.
	split_pane : SplitPaneProps, View(msg), View(msg) -> View(msg)
	split_pane = |props, primary, secondary| {
		orientation = props.orientation
		initial = UiAttrs.clamp_split_value(
			UiAttrs.split_value(Primary(props.initial_primary)),
			props.min_primary,
			props.min_secondary,
		)
		layouts = UiAttrs.split_pane_child_layout(initial, Expanded, orientation, props.min_primary, props.min_secondary)
		pane = |layout, content| tea_box({ layout, paint: Primitive.Paint.{ clip: Bool.True } }, [content])
		tea_box(
			{
				layout: UiAttrs.split_pane_layout(orientation, props.height),
				paint: Primitive.Paint.{ clip: Bool.True },
				extra_attrs: UiAttrs.split_pane_extra_attrs_props([], attr, props),
			},
			[
				pane(layouts.first, primary),
				pane(layouts.second, secondary),
			],
		)
	}

	## Pane split position expressed in DIPs or percentage.
	SplitExtent : Look.SplitExtent

	## Controlled split position passed to `controlled_split_pane`.
	SplitValue : Look.SplitValue

	## Initial primary pane size for uncontrolled `split_pane`.
	SplitInitial : Look.SplitInitial

	## Collapse state of a controlled split pane.
	SplitCollapse : [Expanded, FirstCollapsed, SecondCollapsed]

	## Controlled, collapsible two-pane split container properties.
	ControlledSplitPaneProps(msg) := {
		value : SplitValue,
		on_change : [Ignored, Handled(SplitValue -> msg)] ?? Ignored,
		orientation : SplitOrientation ?? Horizontal,
		min_primary : U32 ?? 140,
		min_secondary : U32 ?? 180,
		collapsed : SplitCollapse ?? Expanded,
		enabled : Bool ?? Bool.True,
		label : Str ?? "Splitter",
		height : SizeSpec ?? Fill,
	}

	## Mount two resizable panes with controlled position and collapse state.
	controlled_split_pane : ControlledSplitPaneProps(msg), View(msg), View(msg) -> View(msg)
	controlled_split_pane = |props, primary, secondary| {
		orientation = props.orientation
		is_h = orientation == Horizontal
		layouts = UiAttrs.split_pane_child_layout(props.value, props.collapsed, orientation, props.min_primary, props.min_secondary)
		pane = |layout, content| tea_box({ layout, paint: Primitive.Paint.{ clip: Bool.True } }, [content])
		empty_slot = || tea_box({ layout: Primitive.Layout.{ w: Px(0.0), h: Px(0.0) } }, [])
		size_listeners = match props.on_change {
			Ignored => []
			Handled(fn) => {
				cur = props.value
				[
					{
						event: "size",
						kind: 7,
						policies: 8,
						handler: Size(|sz| fn(FluentLayout.measure_split_extent(cur, sz, orientation))),
					},
				]
			}
		}
		splitter_slot = match props.collapsed {
			FirstCollapsed | SecondCollapsed => empty_slot()
			Expanded => {
				strip = UiAttrs.splitter_strip_dip.to_f32_wrap()
				strip_layout =
					if is_h {
						Primitive.Layout.{ dir: Column, align: Stretch, w: Px(strip), min_w: Px(strip), shrink: 0.0 }
					} else {
						Primitive.Layout.{ dir: Column, align: Stretch, h: Px(strip), min_h: Px(strip), shrink: 0.0 }
					}
				grip_layout =
					if is_h {
						Primitive.Layout.{ w: Px(4.0), h: Px(24.0) }
					} else {
						Primitive.Layout.{ w: Px(24.0), h: Px(4.0) }
					}
				grip = tea_box(
					{
						layout: grip_layout,
						paint: Primitive.Paint.{
							fill_token: "@stroke.control.strong",
							radius: 2.0,
							opacity: if (props.enabled) 1.0 else FluentLayout.splitter_disabled_grip_opacity,
						},
					},
					[],
				)
				ring_wrapper = tea_box(
					{
						layout: Primitive.Layout.{
							dir: Column,
							align: Center,
							justify: Center,
							grow: 1.0,
							layout_margin: Primitive.edges_all(2.0),
						},
					},
					[grip],
				)
				bar_listeners = match props.on_change {
					Ignored => []
					Handled(fn) => {
						cur = props.value
						enabled = props.enabled
						min_first = props.min_primary
						min_second = props.min_secondary
						[
							{
								event: "pointer-down",
								kind: 1,
								policies: 0,
								handler: Filter(|_| Err(Ignore)),
							},
							{
								event: "pointer-move",
								kind: 1,
								policies: 0,
								handler: Filter(
									|raw| {
										if !enabled {
											return Err(Ignore)
										}
										match Primitive.decode_pointer(raw) {
											Ok(ptr) if ptr.button == 0 => {
												axis = if (is_h) ptr.x_dip else ptr.y_dip
												Ok(fn(FluentLayout.split_drag_value(cur, UiAttrs.splitter_strip_dip / 2.0, axis, min_first, min_second)))
											}
											_ => Err(Ignore)
										}
									},
								),
							},
							{
								event: "pointer-up",
								kind: 1,
								policies: 0,
								handler: Filter(|_| Err(Ignore)),
							},
							{
								event: "hover-change",
								kind: 1,
								policies: 0,
								handler: Filter(|_| Err(Ignore)),
							},
							{
								event: "focus-change",
								kind: 1,
								policies: 0,
								handler: Filter(|_| Err(Ignore)),
							},
							{
								event: "key-down",
								kind: 1,
								policies: 0,
								handler: Filter(
									|raw| {
										if !enabled {
											return Err(Ignore)
										}
										match Primitive.decode_key(raw) {
											Ok(key_ev) =>
												match FluentLayout.step_split_key(cur, key_ev, orientation, min_first, min_second) {
													Ok(next) => Ok(fn(next))
													Err(_) => Err(Ignore)
												}
											Err(_) => Err(Ignore)
										}
									},
								),
							},
							{
								event: "a11y-action",
								kind: 1,
								policies: 0,
								handler: Filter(
									|raw| {
										if !enabled {
											return Err(Ignore)
										}
										match Primitive.decode_a11y_action(raw) {
											Ok(action) =>
												match FluentLayout.apply_split_a11y_action(cur, action, min_first, min_second) {
													Ok(next) => Ok(fn(next))
													Err(_) => Err(Ignore)
												}
											Err(_) => Err(Ignore)
										}
									},
								),
							},
						]
					}
				}
				resize_cursor = if (is_h) "ew-resize" else "ns-resize"
				overlay_hit = tea_box(
					{
						layout: FluentLayout.fill_layer_layout,
						a11y: Primitive.A11y.{
							role: Role(Splitter),
							name: props.label,
							disabled: !props.enabled,
							value_min: Val(props.min_primary.to_f64()),
							value_now: match FluentLayout.split_first_length(props.value) {
								Length(length) => Val(length)
								Unknown => Unset
							},
							value_max: match FluentLayout.split_max_length(props.value, props.min_primary, props.min_secondary) {
								Bounded(max) => Val(max)
								Unbounded => Unset
							},
							value_step: Val(FluentLayout.splitter_step_dip),
							actions: if (props.enabled) [Focus, SetValue, Increment, Decrement] else [],
						},
						extra_attrs: [attr("capture-pointer", "on-press")]
							|> UiAttrs.add_if(attr, props.enabled, "focusable", "true")
							|> UiAttrs.add_if(attr, props.enabled, "cursor", resize_cursor),
						listeners: bar_listeners,
					},
					[],
				)
				tea_box(
					{
						layout: strip_layout,
						paint: Primitive.Paint.{
							transitions: [{ prop: "fill", duration_ms: FluentTokens.brush_transition_ms, ease: EaseOut }],
						},
						extra_attrs: [attr("spec-kind", "splitter")],
					},
					[ring_wrapper, overlay_hit],
				)
			}
		}
		first_slot = if (props.collapsed == FirstCollapsed) empty_slot() else pane(layouts.first, primary)
		second_slot = if (props.collapsed == SecondCollapsed) empty_slot() else pane(layouts.second, secondary)
		tea_box(
			{
				layout: UiAttrs.split_pane_layout(orientation, props.height),
				paint: Primitive.Paint.{ clip: Bool.True },
				extra_attrs: [
					attr("spec-kind", "split-pane"),
					attr("split-orientation", if (is_h) "horizontal" else "vertical"),
				],
				listeners: size_listeners,
			},
			[first_slot, splitter_slot, second_slot],
		)
	}

	## Build an initial controlled split position. Ratios clamp to `0..=1`.
	split_value : SplitInitial -> SplitValue
	split_value = UiAttrs.split_value

	## Mount a keyed collection of independent Windows windows.
	windows : View(msg) -> View(msg)
	windows = |declarations|
		TeaRuntime.elem({
			tag: "ui-windows",
			key: NoKey,
			attrs: [],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [declarations],
		})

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

	## Styled Fluent 2 text node over `prim-text`.
	text_with : Str, TextProps -> View(msg)
	text_with = |value, props|
		tea_text(
			value,
			{
				layout: UiAttrs.text_layout(props.width),
				style: UiAttrs.text_paint(props),
				extra_attrs: UiAttrs.text_extra_attrs([], attr, props),
			},
		)

	## Props for a standalone Segoe Fluent Icons vector icon.
	IconProps := {
		glyph : Glyph,
		size : U32 ?? 16,
		tone : SemanticTone ?? Primary,
		description : GraphicDescription ?? Decorative,
	}

	## Render a crisp vector glyph tinted with the palette's semantic tone.
	icon : IconProps -> View(msg)
	icon = |props| {
		a11y = match props.description {
			Decorative => Primitive.A11y.{}
			Described(d) => Primitive.A11y.{
				role: Role(Image),
				name: d.label,
				description: match d.details {
					NoDetails => ""
					Details(s) => s
				},
			}
		}
		tea_box(
			{
				layout: UiAttrs.icon_layout(props.size),
				a11y,
				extra_attrs: [attr("spec-kind", "icon")],
			},
			[
				tea_text(
					UiAttrs.glyph_to_str(props.glyph),
					{ style: UiAttrs.icon_text_paint(props.size, props.tone) },
				),
			],
		)
	}

	## Severity level and color treatment for `info_bar`.
	InfoBarSeverity : Look.InfoBarSeverity

	## Optional action button configuration inside `info_bar`.
	InfoBarAction(msg) := [NoAction, Action({ label : Str, on_press : [Ignored, Handled(Look.Click -> msg)] })]

	## Configuration for a Fluent inline notification banner.
	InfoBarProps(msg) := {
		severity : InfoBarSeverity ?? Informational,
		title : Str,
		message : Str ?? "",
		dismiss : [NonDismissible, Dismissible(msg)] ?? NonDismissible,
		action : InfoBarAction(msg) ?? NoAction,
	}

	## Fluent inline notification banner with severity styling, optional action and dismiss button.
	info_bar : InfoBarProps(msg) -> View(msg)
	info_bar = |props| {
		tok = UiAttrs.infobar_tokens(props.severity)
		icon_badge = tea_box(
			{
				layout: UiAttrs.infobar_icon_badge_layout,
				paint: Primitive.Paint.{ fill_token: tok.icon_bg, radius: 8.0 },
			},
			[
				tea_shape({
					layout: Primitive.Layout.{ w: Px(12.0), h: Px(12.0) },
					shape: Primitive.ShapePaint.{
						kind: Path(tok.glyph_path),
						stroke_token: tok.icon_fg,
						stroke_width: 1.5,
					},
				}),
			],
		)
		var $copy_kids = []
		if !props.title.is_empty() {
			$copy_kids = $copy_kids.append(
				tea_text(
					props.title,
					{
						style: Primitive.TextPaint.{
							text_style: "body-strong",
							color_token: tok.title,
							align: Start,
							wrap: Wrap,
						},
					},
				),
			)
		}
		if !props.message.is_empty() {
			$copy_kids = $copy_kids.append(
				tea_text(
					props.message,
					{
						style: Primitive.TextPaint.{
							text_style: "body",
							color_token: tok.message,
							align: Start,
							wrap: Wrap,
						},
					},
				),
			)
		}
		copy_block = tea_box(
			{
				layout: Primitive.Layout.{ dir: Column, gap: 2.0, grow: 1.0, shrink: 1.0 },
			},
			$copy_kids,
		)
		var $row_kids = [icon_badge, copy_block]
		match props.action {
			NoAction => {}
			Action(act) => {
				$row_kids = $row_kids.append(tea_button_view(act.label, Press(act.on_press), Bool.True, Standard, NoIcon, Standard, "", "button", []))
			}
		}
		match props.dismiss {
			NonDismissible => {}
			Dismissible(m) => {
				$row_kids = $row_kids.append(
					tea_box(
						{
							layout: UiAttrs.infobar_dismiss_layout,
							paint: UiAttrs.infobar_dismiss_paint,
							a11y: Primitive.A11y.{
								role: Role(Button),
								name: "Close",
								actions: [Click, Focus],
							},
							extra_attrs: [
								attr("focusable", "true"),
								attr("capture-pointer", "on-press"),
							],
							listeners: [{ event: "click", kind: 1, policies: 0, handler: Tap(m) }],
						},
						[
							tea_shape({
								layout: Primitive.Layout.{ w: Px(16.0), h: Px(16.0) },
								shape: Primitive.ShapePaint.{
									kind: Path("M2 2 L14 14 M14 2 L2 14"),
									stroke_token: "@text.primary",
									stroke_width: 1.5,
								},
							}),
						],
					),
				)
			}
		}
		announce_in = FluentControls.info_bar_announcement_input(props.severity, props.title, props.message)
		announce_str = FluentLayout.encode_a11y_announce(
			FluentLayout.step_announcement_tracker(FluentLayout.initial_announcement_tracker, announce_in).current,
		)
		$row_kids = $row_kids.append(
			tea_box(
				{
					layout: Primitive.Layout.{ pos: Absolute, w: Px(0.0), h: Px(0.0), shrink: 0.0 },
					extra_attrs: [attr("spec-kind", "announce")]
						|> UiAttrs.add_non_empty(attr, "a11y-announce", announce_str),
				},
				[],
			),
		)
		tea_box(
			{
				layout: UiAttrs.infobar_layout,
				paint: UiAttrs.infobar_paint(props.severity),
				a11y: UiAttrs.infobar_a11y(props.severity, props.title, props.message),
				extra_attrs: [attr("spec-kind", "info-bar")],
			},
			$row_kids,
		)
	}

	## Determinate percentage or indeterminate state for progress indicators.
	Progress : Look.Progress

	## Live-region announcement politeness for `status_text`.
	Announcement : Look.WinAnnouncement

	## Announcement politeness and text styling for `status_text`.
	StatusTextProps : Look.WinStatusTextProps

	## Persistent feedback that announces a changed message without moving focus.
	status_text : Str, StatusTextProps -> View(msg)
	status_text = |message, props|
		TeaRuntime.elem({
			tag: "prim-text",
			key: NoKey,
			attrs: UiAttrs.status_text_attrs([], attr, props),
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [TeaRuntime.text(message)],
		})

	## UIA interruption priority for `announce`.
	AnnouncementPoliteness : Look.AnnouncementPoliteness

	## Semantic notification kind for `announce`.
	AnnouncementKind : Look.AnnouncementKind

	## Imperative UIA announcement payload.
	AnnouncementEvent : Look.WinAnnouncementEvent

	## Width preset or custom DIP width for modal `dialog`.
	DialogSize : Look.DialogSize

	## Keep `open` in model state and update it in `on_close_request`.
	DialogProps(msg) := {
		title : Str,
		open : Bool,
		on_close_request : [Ignored, Handled(msg)] ?? Ignored,
		subtitle : Str ?? "",
		footer : [NoFooter, Footer(View(msg))] ?? NoFooter,
		size : DialogSize ?? Standard,
		dismiss_on_outside : Bool ?? Bool.False,
		initial_focus : Str ?? "",
		return_focus : Str ?? "",
	}

	## Present an owned modal Fluent 2 ContentDialog while `open` is true.
	dialog : DialogProps(msg), View(msg) -> View(msg)
	dialog = |props, content| {
		close_listeners = []
			|> add_tap_listener("overlay-dismiss", props.on_close_request)
			|> add_tap_listener("close-request", props.on_close_request)
		body =
			if props.open {
				title_elem = tea_text(
					props.title,
					{
						layout: Primitive.Layout.{ grow: 1.0, min_w: Px(0.0) },
						style: Primitive.TextPaint.{ text_style: "subtitle", text_tone: "primary" },
					},
				)
				close_btn =
					if props.dismiss_on_outside {
						tea_box(
							{
								layout: Primitive.Layout.{
									dir: Row,
									w: Px(32.0),
									h: Px(32.0),
									align: Center,
									justify: Center,
									shrink: 0.0,
								},
								paint: Primitive.Paint.{
									fill_token: "@subtle.transparent",
									hover_fill: "@subtle.secondary",
									pressed_fill: "@subtle.tertiary",
									focus_border: "@stroke.focus.outer",
									radius: 4.0,
								},
								a11y: Primitive.A11y.{ role: Role(Button), name: "Close dialog" },
								extra_attrs: [
									attr("focusable", "true"),
									attr("capture-pointer", "on-press"),
									attr("spec-kind", "dialog-close"),
									attr("a11y-actions", "click,focus"),
								],
								listeners: [] |> add_tap_listener("click", props.on_close_request),
							},
							[
								tea_text(
									"\u(E8BB)",
									{
										style: Primitive.TextPaint.{
											font_family: "Segoe Fluent Icons",
											font_size: 12.0,
											color_token: "@text.primary",
											align: Center,
											wrap: NoWrap,
										},
									},
								),
							],
						)
					} else {
						tea_overlay_empty()
					}
				title_row = tea_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							justify: Between,
							align: Start,
							gap: 12.0,
						},
					},
					[title_elem, close_btn],
				)
				header_kids =
					if props.subtitle.is_empty() {
						[title_row, tea_overlay_empty()]
					} else {
						[
							title_row,
							tea_text(
								props.subtitle,
								{ style: Primitive.TextPaint.{ text_style: "body", text_tone: "secondary" } },
							),
						]
					}
				header = tea_box(
					{
						layout: UiAttrs.dialog_header_layout,
						paint: UiAttrs.dialog_header_paint,
						extra_attrs: [attr("spec-kind", "dialog-header")],
					},
					header_kids,
				)
				scroll_body = tea_scroll(
					{
						axis: Y,
						layout: UiAttrs.dialog_body_layout,
						paint: UiAttrs.dialog_body_paint,
						extra_attrs: [attr("spec-kind", "dialog-body")],
						focus_name: if (props.initial_focus.is_empty()) Unnamed else Named(props.initial_focus),
					},
					[content],
				)
				areas = match props.footer {
					NoFooter => [header, scroll_body]
					Footer(footer_view) => [
						header,
						scroll_body,
						tea_box(
							{
								layout: UiAttrs.dialog_footer_layout,
								paint: UiAttrs.dialog_footer_paint,
								extra_attrs: [attr("spec-kind", "dialog-footer")],
							},
							[footer_view],
						),
					]
				}
				[tea_box({ layout: Primitive.Layout.{ dir: Column, grow: 1.0, min_h: Px(0.0) } }, areas)]
			} else {
				[tea_overlay_empty()]
			}
		tea_box(
			{
				layout: UiAttrs.dialog_layout(props.size),
				paint: UiAttrs.dialog_paint,
				a11y: Primitive.A11y.{ role: Role(Dialog) },
				extra_attrs: UiAttrs.dialog_extra_attrs(
					[],
					attr,
					{
						open: props.open,
						size: props.size,
						dismiss_on_outside: props.dismiss_on_outside,
						title: props.title,
						subtitle: props.subtitle,
					},
				),
				listeners: close_listeners,
				focus_name: if (props.return_focus.is_empty()) Unnamed else Named(props.return_focus),
			},
			body,
		)
	}

	## Preferred placement edge for flyouts and tooltips.
	OverlayPlacement : Look.OverlayPlacement

	## Configuration for a light-dismissing Fluent 2 flyout anchored to a trigger view.
	FlyoutProps(msg) := {
		trigger : View(msg),
		content : View(msg),
		open : Bool,
		on_open_change : [Ignored, Handled(Bool -> msg)] ?? Ignored,
		label : Str ?? "",
		placement : OverlayPlacement ?? Top,
	}

	## Mount a trigger view with a Fluent 2 flyout popup anchored to it.
	flyout : FlyoutProps(msg) -> View(msg)
	flyout = |props| {
		surface = tea_box(
			{
				layout: UiAttrs.flyout_layout(props.placement),
				paint: UiAttrs.flyout_paint,
				a11y: Primitive.A11y.{ role: Role(Group) },
				extra_attrs: []
					|> UiAttrs.overlay_root_attrs(attr, Flyout, props.open, props.placement)
					.append(attr("spec-kind", "flyout"))
					.append(attr("a11y-name", props.label)),
				listeners: match props.on_open_change {
					Ignored => []
					Handled(fn) => [{ event: "overlay-dismiss", kind: 1, policies: 0, handler: Tap(fn(Bool.False)) }]
				},
			},
			if (props.open) [props.content] else [tea_overlay_empty()],
		)
		tea_box({ extra_attrs: [attr("spec-kind", "flyout-anchor")] }, [props.trigger, surface])
	}

	## Configuration for a standalone Fluent 2 tooltip attached to any view.
	TooltipProps := {
		text : Str,
		open : Bool ?? Bool.False,
		placement : OverlayPlacement ?? Top,
		show_delay_ms : U32 ?? 800,
		reshow_delay_ms : U32 ?? 600,
	}

	## Attach a Fluent 2 tooltip to any view.
	tooltip : TooltipProps, View(msg) -> View(msg)
	tooltip = |props, owner| {
		surface =
			if props.text.is_empty() {
				tea_overlay_empty()
			} else {
				trigger_mode = if (props.open) Controlled else Automatic
				tea_box(
					{
						layout: UiAttrs.tooltip_layout(props.placement),
						paint: UiAttrs.tooltip_paint,
						a11y: Primitive.A11y.{ role: Role(Tooltip) },
						extra_attrs: []
							|> UiAttrs.overlay_root_attrs(attr, Tooltip, props.open, props.placement)
							|> UiAttrs.tooltip_extra_attrs(attr, trigger_mode, props.show_delay_ms, props.reshow_delay_ms)
							.append(attr("a11y-name", props.text)),
					},
					[tea_text(props.text, { style: UiAttrs.tooltip_text_paint })],
				)
			}
		tea_box({ extra_attrs: [attr("spec-kind", "tooltip-owner")] }, [owner, surface])
	}

	## Bounding rectangle in DIPs for anchored overlays.
	AnchorRect : Look.AnchorRect

	## Coordinate space (parent or window) for `AnchorRect`.
	AnchorSpace : Look.AnchorSpace

	## Configuration for a click-through Fluent 2 tooltip anchored to a coordinate `AnchorRect`.
	AnchoredTooltipProps := {
		open : Bool,
		anchor : AnchorRect,
		placement : OverlayPlacement ?? Top,
		space : AnchorSpace ?? ParentSpace,
		gap_dip : U32 ?? 8,
		label : Str ?? "",
	}

	## Mount a click-through Fluent 2 tooltip anchored to a coordinate rectangle.
	anchored_tooltip : AnchoredTooltipProps, View(msg) -> View(msg)
	anchored_tooltip = |props, content|
		tea_box(
			{
				layout: UiAttrs.tooltip_layout(props.placement),
				paint: UiAttrs.tooltip_paint,
				a11y: Primitive.A11y.{ role: Role(Tooltip) },
				extra_attrs: []
					|> UiAttrs.overlay_root_attrs(attr, Tooltip, props.open, props.placement)
					.append(attr("spec-kind", "tooltip"))
					.append(attr("tooltip-trigger", "controlled"))
					|> UiAttrs.anchored_overlay_extra_attrs(attr, props.anchor, props.space, props.gap_dip)
					.append(attr("a11y-name", props.label)),
			},
			if (props.open) [content] else [tea_overlay_empty()],
		)

	## Configuration for a focusable, light-dismissing Fluent 2 flyout anchored to a coordinate `AnchorRect`.
	AnchoredFlyoutProps(msg) := {
		open : Bool,
		anchor : AnchorRect,
		on_dismiss : [Ignored, Handled(msg)] ?? Ignored,
		placement : OverlayPlacement ?? BottomStart,
		space : AnchorSpace ?? ParentSpace,
		gap_dip : U32 ?? 8,
		label : Str ?? "",
	}

	## Mount a focusable, light-dismissing Fluent 2 flyout anchored to a coordinate rectangle.
	anchored_flyout : AnchoredFlyoutProps(msg), View(msg) -> View(msg)
	anchored_flyout = |props, content|
		tea_box(
			{
				layout: UiAttrs.flyout_layout(props.placement),
				paint: UiAttrs.flyout_paint,
				a11y: Primitive.A11y.{ role: Role(Group) },
				extra_attrs: []
					|> UiAttrs.overlay_root_attrs(attr, Flyout, props.open, props.placement)
					.append(attr("spec-kind", "flyout"))
					|> UiAttrs.anchored_overlay_extra_attrs(attr, props.anchor, props.space, props.gap_dip)
					.append(attr("a11y-name", props.label)),
				listeners: [] |> add_tap_listener("overlay-dismiss", props.on_dismiss),
			},
			if (props.open) [content] else [tea_overlay_empty()],
		)

	## One selectable action inside a dropdown or context menu.
	MenuActionProps(msg) := {
		key : Str,
		label : Str,
		shortcut : Str ?? "",
		icon : CommandIcon ?? NoIcon,
		enabled : Bool ?? Bool.True,
		checked : Bool ?? Bool.False,
		on_select : [Ignored, Handled(msg)] ?? Ignored,
	}

	## One checkable toggle item inside a dropdown or context menu.
	MenuToggleProps(msg) := {
		key : Str,
		label : Str,
		checked : Bool,
		on_toggle : [Ignored, Handled(Bool -> msg)] ?? Ignored,
		shortcut : Str ?? "",
		enabled : Bool ?? Bool.True,
	}

	## One item that opens a cascading submenu inside a dropdown or context menu.
	MenuSubmenuProps(msg) := {
		key : Str,
		label : Str,
		items : List(MenuItem(msg)),
		icon : CommandIcon ?? NoIcon,
		enabled : Bool ?? Bool.True,
	}

	## An action, checkable toggle, cascading submenu, or separator inside a popup menu.
	MenuItem(msg) : [
		MenuAction(MenuActionProps(msg)),
		MenuToggle(MenuToggleProps(msg)),
		MenuSubmenu(MenuSubmenuProps(msg)),
		MenuSeparator,
	]

	## Availability, emphasis and tooltip of a dropdown menu button.
	MenuButtonProps := {
		enabled : Bool ?? Bool.True,
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Str ?? "",
	}

	## Push button with a trailing chevron that opens a Fluent 2 popup menu.
	menu_button : Str, MenuButtonProps, List(MenuItem(msg)) -> View(msg)
	menu_button = |title, props, items|
		TeaRuntime.island_carrier({
			key: "tea-menu-button:${title}:${button_emphasis_u8(props.emphasis).to_str()}",
			props: {
				title,
				enabled: props.enabled,
				emphasis: button_emphasis_u8(props.emphasis),
				tooltip: props.tooltip,
				items: flatten_menu_items(items),
			},
			mount: menu_button_island_for(props.emphasis),
			on_emit: |ev| find_menu_msg(items, ev),
		})

	## Attach a right-click and Shift+F10 Fluent 2 context menu to a child view.
	context_menu : List(MenuItem(msg)), View(msg) -> View(msg)
	context_menu = |items, content| {
		flat = flatten_menu_items(items)
		menu_carrier = TeaRuntime.island_carrier({
			key: "tea-context-menu:${flat.len().to_str()}",
			props: {
				title: "",
				enabled: Bool.True,
				emphasis: 0,
				tooltip: "",
				items: flat,
			},
			mount: tea_context_menu_island,
			on_emit: |ev| find_menu_msg(items, ev),
		})
		tea_box({ extra_attrs: [attr("spec-kind", "context-menu")] }, [content, menu_carrier])
	}

	## Accessible label configuration for `toolbar`.
	ToolbarProps := { label : Str }

	## A toolbar command's stable key, click handler and controlled availability.
	ToolbarButtonProps(msg) := {
		key : Str,
		on_press : [Ignored, Handled(Look.Click -> msg)] ?? Ignored,
		enabled : Bool ?? Bool.True,
		icon : CommandIcon ?? NoIcon,
		tooltip : Str ?? "",
	}

	## Combine commands from `toolbar_button` with `ToolbarSeparator`.
	ToolbarItem(msg) := [
		ToolbarCommand({ key : Str, title : Str, on_press : [Ignored, Handled(Look.Click -> msg)], enabled : Bool, icon : CommandIcon, tooltip : Str }),
		ToolbarSeparator,
	]

	## A Fluent 2 command toolbar.
	toolbar : ToolbarProps, List(ToolbarItem(msg)) -> View(msg)
	toolbar = |props, items|
		tea_box(
			{
				layout: UiAttrs.toolbar_layout,
				a11y: Primitive.A11y.{ role: Role(Toolbar) },
				extra_attrs: [attr("spec-kind", "toolbar")]
					|> UiAttrs.add_non_empty(attr, "a11y-name", props.label),
			},
			items.map(
				|item| match item {
					ToolbarSeparator =>
						tea_box(
							{
								layout: UiAttrs.toolbar_separator_layout,
								paint: UiAttrs.toolbar_separator_paint,
							},
							[],
						)
					ToolbarCommand(btn) => tea_toolbar_button_view(btn)
				},
			),
		)

	## A text-bearing command inside a toolbar.
	toolbar_button : Str, ToolbarButtonProps(msg) -> ToolbarItem(msg)
	toolbar_button = |title, props| ToolbarCommand({
		key: props.key,
		title,
		on_press: props.on_press,
		enabled: props.enabled,
		icon: props.icon,
		tooltip: props.tooltip,
	})

	## A divider between command groups.
	toolbar_separator : () -> ToolbarItem(msg)
	toolbar_separator = || ToolbarSeparator

	## Outcome reported after invoking a clipboard copy button.
	CopyResult : Look.CopyResult

	## Tri-state check state (`Unchecked`, `Checked`, or `Mixed`).
	CheckState : Look.CheckState

	## Read-only preview or editor that sends its entire LF-delimited draft.
	TextAreaProps(msg) := {
		label : Str,
		rows : U32 ?? 5,
		height : ControlHeight ?? AutoRows,
		enabled : Bool ?? Bool.True,
		mode : [ReadOnly, Editable(Str -> msg)] ?? ReadOnly,
		reference : Str ?? "",
		feedback : Feedback ?? Clear,
	}

	## Wrapped, selectable multiline edit control.
	text_area : Str, TextAreaProps(msg) -> View(msg)
	text_area = |value, props| tea_text_area_view(value, props, PlainTextArea)

	## Semantic syntax-highlighting token categories for `code_area`.
	CodeToken : Look.CodeToken

	## UTF-8 byte range inside editor text assigned a semantic [CodeToken].
	CodeSpan : Look.CodeSpan

	## Configuration for a monospace, syntax-highlighted multiline code editor.
	CodeAreaProps(msg) := {
		label : Str,
		rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		enabled : Bool ?? Bool.True,
		mode : [ReadOnly, Editable(Str -> msg)] ?? ReadOnly,
		reference : Str ?? "",
		feedback : Feedback ?? Clear,
		highlight : Str -> List(CodeSpan) ?? |_| [],
		line_numbers : Bool ?? Bool.True,
	}

	## Monospace multiline code editor with theme-aware syntax highlighting.
	code_area : Str, CodeAreaProps(msg) -> View(msg)
	code_area = |value, props| tea_text_area_view(
		value,
		{
			label: props.label,
			rows: props.rows,
			height: props.height,
			enabled: props.enabled,
			mode: props.mode,
			reference: props.reference,
			feedback: props.feedback,
		},
		CodeAreaEditor({ highlight: props.highlight, line_numbers: props.line_numbers }),
	)

	## Tick mark visibility and placement on `range_slider`.
	TickPlacement : Look.TickPlacement

	## Low and high integer bounds for `range_slider`.
	RangeValue : Look.RangeValue

	## Low and high floating-point bounds for `range_slider_f64`.
	RangeF64 : Look.RangeF64

	## Props for dual-handle `I64` `range_slider`.
	RangeSliderProps(msg) := {
		reference : Str ?? "",
		label : Str ?? "",
		range : { min : I64, max : I64 } ?? { min: 0, max: 100 },
		step : I64 ?? 1,
		large_step : [AutoTenPercent, LargeStep(I64)] ?? AutoTenPercent,
		bins : List(U32) ?? [],
		ticks : TickPlacement ?? NoTicks,
		tick_frequency : I64 ?? 0,
		show_value_tooltip : Bool ?? Bool.False,
		format_value : (I64 -> Str) ?? |v| v.to_str(),
		enabled : Bool ?? Bool.True,
		on_change : [Ignored, Handled(RangeValue -> msg)] ?? Ignored,
		on_change_committed : [Ignore, Handle(RangeValue -> msg)] ?? Ignore,
	}

	## Fluent 2 dual-handle `I64` range slider.
	range_slider : RangeValue, RangeSliderProps(msg) -> View(msg)
	range_slider = |value, props| {
		domain = UiAttrs.normalize_i64_domain(props.range, props.step, props.large_step)
		clamped = UiAttrs.clamp_i64_range({ low: value.low, high: value.high }, domain)
		low_frac = UiAttrs.frac_from_i64(clamped.low, domain)
		high_frac = UiAttrs.frac_from_i64(clamped.high, domain)
		make_range = |r| Look.RangeValue.{ low: r.low, high: r.high }
		tea_range_slider_view({
			label: props.label,
			low_frac,
			high_frac,
			low_now: clamped.low.to_str(),
			high_now: clamped.high.to_str(),
			low_text: (props.format_value)(clamped.low),
			high_text: (props.format_value)(clamped.high),
			min_text: domain.min.to_str(),
			max_text: domain.max.to_str(),
			step_f64: domain.step.to_f64(),
			bins: props.bins,
			ticks: props.ticks,
			tick_path: UiAttrs.build_tick_path(domain.min.to_f64(), domain.max.to_f64(), props.tick_frequency.to_f64()),
			enabled: props.enabled,
			reference: props.reference,
			on_live: match props.on_change {
				Ignored => Ignored
				Handled(fn) => Handled(
					|frac| {
						thumb = UiAttrs.choose_i64_drag_thumb(frac, clamped, domain)
						picked = UiAttrs.i64_from_frac(frac, domain)
						fn(make_range(UiAttrs.apply_i64_range(clamped, thumb, picked, domain)))
					},
				)
			},
			on_commit: match props.on_change_committed {
				Ignore => match props.on_change {
					Ignored => Ignored
					Handled(fn) => Handled(
						|frac| {
							thumb = UiAttrs.choose_i64_drag_thumb(frac, clamped, domain)
							picked = UiAttrs.i64_from_frac(frac, domain)
							fn(make_range(UiAttrs.apply_i64_range(clamped, thumb, picked, domain)))
						},
					)
				}
				Handle(c) => Handled(
					|frac| {
						thumb = UiAttrs.choose_i64_drag_thumb(frac, clamped, domain)
						picked = UiAttrs.i64_from_frac(frac, domain)
						c(make_range(UiAttrs.apply_i64_range(clamped, thumb, picked, domain)))
					},
				)
			},
			on_thumb_key: match props.on_change {
				Ignored => Ignored
				Handled(fn) => Handled(
					|thumb, key_ev| UiAttrs.step_i64_range(clamped, thumb, key_ev, domain).map_ok(|next| fn(make_range(next))),
				)
			},
			on_thumb_a11y: match props.on_change {
				Ignored => Ignored
				Handled(fn) => Handled(
					|thumb, act| UiAttrs.apply_i64_a11y_range(clamped, thumb, act, domain).map_ok(|next| fn(make_range(next))),
				)
			},
		})
	}

	## Props for dual-handle `F64` `range_slider_f64`.
	RangeSliderF64Props(msg) := {
		reference : Str ?? "",
		label : Str ?? "",
		range : { min : F64, max : F64 } ?? { min: 0.0, max: 100.0 },
		step : F64 ?? 1.0,
		precision : U8 ?? 2,
		large_step : [AutoTenPercent, LargeStep(F64)] ?? AutoTenPercent,
		bins : List(U32) ?? [],
		ticks : TickPlacement ?? NoTicks,
		tick_frequency : F64 ?? 0.0,
		show_value_tooltip : Bool ?? Bool.False,
		format_value : (F64 -> Str) ?? |v| UiAttrs.format_fixed_f64(v, 2),
		enabled : Bool ?? Bool.True,
		on_change : [Ignored, Handled(RangeF64 -> msg)] ?? Ignored,
		on_change_committed : [Ignore, Handle(RangeF64 -> msg)] ?? Ignore,
	}

	## Fluent 2 dual-handle `F64` range slider.
	range_slider_f64 : RangeF64, RangeSliderF64Props(msg) -> View(msg)
	range_slider_f64 = |value, props| {
		domain = UiAttrs.normalize_f64_domain(props.range, props.step, props.large_step, props.precision)
		clamped = UiAttrs.clamp_f64_range({ low: value.low, high: value.high }, domain)
		low_frac = UiAttrs.frac_from_f64(clamped.low, domain)
		high_frac = UiAttrs.frac_from_f64(clamped.high, domain)
		make_range = |r| Look.RangeF64.{ low: r.low, high: r.high }
		tea_range_slider_view({
			label: props.label,
			low_frac,
			high_frac,
			low_now: clamped.low.to_str(),
			high_now: clamped.high.to_str(),
			low_text: (props.format_value)(clamped.low),
			high_text: (props.format_value)(clamped.high),
			min_text: domain.min.to_str(),
			max_text: domain.max.to_str(),
			step_f64: domain.step,
			bins: props.bins,
			ticks: props.ticks,
			tick_path: UiAttrs.build_tick_path(domain.min, domain.max, props.tick_frequency),
			enabled: props.enabled,
			reference: props.reference,
			on_live: match props.on_change {
				Ignored => Ignored
				Handled(fn) => Handled(
					|frac| {
						thumb = UiAttrs.choose_f64_drag_thumb(frac, clamped, domain)
						picked = UiAttrs.f64_from_frac(frac, domain)
						fn(make_range(UiAttrs.apply_f64_range(clamped, thumb, picked, domain)))
					},
				)
			},
			on_commit: match props.on_change_committed {
				Ignore => match props.on_change {
					Ignored => Ignored
					Handled(fn) => Handled(
						|frac| {
							thumb = UiAttrs.choose_f64_drag_thumb(frac, clamped, domain)
							picked = UiAttrs.f64_from_frac(frac, domain)
							fn(make_range(UiAttrs.apply_f64_range(clamped, thumb, picked, domain)))
						},
					)
				}
				Handle(c) => Handled(
					|frac| {
						thumb = UiAttrs.choose_f64_drag_thumb(frac, clamped, domain)
						picked = UiAttrs.f64_from_frac(frac, domain)
						c(make_range(UiAttrs.apply_f64_range(clamped, thumb, picked, domain)))
					},
				)
			},
			on_thumb_key: match props.on_change {
				Ignored => Ignored
				Handled(fn) => Handled(
					|thumb, key_ev| UiAttrs.step_f64_range(clamped, thumb, key_ev, domain).map_ok(|next| fn(make_range(next))),
				)
			},
			on_thumb_a11y: match props.on_change {
				Ignored => Ignored
				Handled(fn) => Handled(
					|thumb, act| UiAttrs.apply_f64_a11y_range(clamped, thumb, act, domain).map_ok(|next| fn(make_range(next))),
				)
			},
		})
	}

	## Key and display label pair for pickers and radio groups.
	Choice : Look.Choice

	## Selected item key or `NoSelection`.
	Selection : Look.WinSelection

	## Whether a control's accessible label is also rendered visually.
	LabelVisibility : Look.LabelVisibility

	## Props for `combo_box`.
	ComboBoxProps(msg) := {
		label : Str,
		selected : Selection,
		on_select : [Ignored, Handled(Selection -> msg)] ?? Ignored,
		enabled : Bool ?? Bool.True,
		width : SizeSpec ?? Fill,
		placeholder : Str ?? "",
		feedback : Feedback ?? Clear,
		tooltip : Str ?? "",
		label_visibility : LabelVisibility ?? Visible,
	}

	## Select one of a short list of options with a Fluent 2 dropdown.
	combo_box : ComboBoxProps(msg), View(msg) -> View(msg)
	combo_box = |props, choices| {
		has_fb = UiAttrs.has_feedback(props.feedback)
		feedback_id = UiAttrs.text_field_a11y_id(props.label, "combo-feedback")
		combo_node = tea_box(
			{
				extra_attrs: UiAttrs.combo_box_extra_attrs(
					[],
					attr,
					{
						selected: props.selected,
						label: props.label,
						enabled: props.enabled,
						placeholder: props.placeholder,
						tooltip: props.tooltip,
						feedback: props.feedback,
						label_visibility: props.label_visibility,
					},
				),
				listeners: [] |> add_selection_listener("select", props.on_select),
			},
			[choices],
		)
		kids =
			if has_fb {
				[combo_node, tea_feedback_text(props.label, props.feedback, feedback_id, Bool.False)]
			} else {
				[combo_node]
			}
		tea_box({ layout: UiAttrs.combo_box_layout(props.width) }, kids)
	}

	## Props for `list_box`.
	ListBoxProps(msg) := {
		label : Str,
		selected : Selection,
		on_select : [Ignored, Handled(Selection -> msg)] ?? Ignored,
		enabled : Bool ?? Bool.True,
		visible_rows : U32 ?? 6,
		height : ControlHeight ?? AutoRows,
	}

	## Select one option from a visible scrollable Fluent 2 list of child options.
	list_box : ListBoxProps(msg), View(msg) -> View(msg)
	list_box = |props, choices|
		tea_box(
			{
				layout: UiAttrs.list_box_layout,
				extra_attrs: UiAttrs.list_box_extra_attrs(
					[],
					attr,
					{
						selected: props.selected,
						visible_rows: props.visible_rows,
						height: props.height,
						label: props.label,
						enabled: props.enabled,
					},
				),
				listeners: [] |> add_selection_listener("select", props.on_select),
			},
			[choices],
		)

	## One radio button for `radio_group`.
	Radio(msg) := { key : Str, label : Str, enabled : Bool, msg_phantom : List(msg) }

	## Availability options for a single `radio` item.
	RadioProps := { enabled : Bool ?? Bool.True }

	## Props for `radio_group`.
	RadioGroupProps(msg) := {
		label : Str,
		selected : Str,
		on_select : [Ignored, Handled(Str -> msg)] ?? Ignored,
		enabled : Bool ?? Bool.True,
	}

	## Select a required key from a group of Fluent 2 radio buttons.
	radio_group : RadioGroupProps(msg), List(Radio(msg)) -> View(msg)
	radio_group = |props, items| {
		enabled_entries = items.map(|Radio.({ key, enabled, .. })| { key, enabled })
		var $kids = []
		if !props.label.is_empty() {
			$kids = $kids.append(
				tea_text(props.label, { style: UiAttrs.control_label_text_paint }),
			)
		}
		for Radio.({ key, label, enabled, .. }) in items {
			item_enabled = props.enabled and enabled
			is_selected = props.selected == key
			circle_kids =
				if is_selected {
					[
						tea_box(
							{
								layout: UiAttrs.radio_dot_layout,
								paint: UiAttrs.radio_dot_paint,
								extra_attrs: [attr("state-inherit", "parent")],
							},
							[],
						),
					]
				} else {
					[]
				}
			circle = tea_box(
				{
					layout: UiAttrs.radio_circle_layout,
					paint: UiAttrs.radio_circle_paint(is_selected),
					extra_attrs: [attr("state-inherit", "parent")],
				},
				circle_kids,
			)
			item_listeners = match props.on_select {
				Ignored => []
				Handled(fn) => [
					{
						event: "click",
						kind: 1,
						policies: 0,
						handler: Filter(|_| if (item_enabled) Ok(fn(key)) else Err(Ignore)),
					},
					{
						event: "key-down",
						kind: 1,
						policies: 0,
						handler: Filter(
							|raw| {
								if !props.enabled {
									return Err(Ignore)
								}
								match Primitive.decode_key(raw) {
									Ok(key_ev) => match FluentControls.step_radio_selection(enabled_entries, props.selected, key_ev) {
										Ok(next_key) => Ok(fn(next_key))
										Err(_) => Err(Ignore)
									}
									Err(_) => Err(Ignore)
								}
							},
						),
					},
				]
			}
			$kids = $kids.append(
				tea_box(
					{
						key: Key(key),
						layout: UiAttrs.radio_item_layout,
						paint: UiAttrs.radio_item_paint,
						a11y: Primitive.A11y.{ role: Role(Radio) },
						extra_attrs: [
							attr("spec-choice-key", key),
							attr("capture-pointer", "on-press"),
							attr("a11y-checked", UiAttrs.bool_word(is_selected)),
							attr("cursor", if (item_enabled) "pointer" else "default"),
						]
							|> UiAttrs.add_if(attr, item_enabled, "focusable", "true")
							|> UiAttrs.add_non_empty(attr, "a11y-name", label)
							|> UiAttrs.add_if(attr, !item_enabled, "a11y-disabled", "true")
							|> UiAttrs.add_if(attr, item_enabled, "a11y-actions", "click,focus"),
						listeners: item_listeners,
					},
					[
						circle,
						tea_text(
							label,
							{
								layout: Primitive.Layout.{ shrink: 1.0 },
								style: UiAttrs.control_label_text_paint,
							},
						),
					],
				),
			)
		}
		tea_box(
			{
				layout: UiAttrs.radio_group_layout,
				a11y: Primitive.A11y.{ role: Role(Group) },
				extra_attrs: [
					attr("spec-kind", "radio-group"),
					attr("spec-selected", props.selected),
				]
					|> UiAttrs.add_non_empty(attr, "a11y-name", props.label)
					|> UiAttrs.add_if(attr, !props.enabled, "a11y-disabled", "true"),
			},
			$kids,
		)
	}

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
	DatePickerProps(msg) := {
		label : Str,
		on_change : [Ignored, Handled(DateSelection -> msg)] ?? Ignored,
		enabled : Bool ?? Bool.True,
		min : DateLimit ?? NoLimit,
		max : DateLimit ?? NoLimit,
		today : DateSelection ?? NoDate,
		is_date_disabled : (CivilDate -> Bool) ?? |_| Bool.False,
		first_day_of_week : Weekday ?? Sunday,
		show_today : Bool ?? Bool.True,
		show_clear : Bool ?? Bool.True,
		feedback : Feedback ?? Clear,
		placeholder : Str ?? "YYYY-MM-DD",
		reference : Str ?? "",
	}

	## Enter an optional Gregorian civil date.
	date_picker : DateSelection, DatePickerProps(msg) -> View(msg)
	date_picker = date_field

	## Enter an optional Gregorian date in ISO `YYYY-MM-DD` format or pick from calendar.
	date_field : DateSelection, DatePickerProps(msg) -> View(msg)
	date_field = |value, props| {
		(fb_kind, fb_msg) = encode_feedback_pair(props.feedback)
		is_disabled = props.is_date_disabled
		disabled_dates =
			match value {
				Date(d) if is_disabled(d) => [Look.date_word(d)]
				_ => []
			}
		emit_date = match props.on_change {
			Ignored => Bool.False
			Handled(_) => Bool.True
		}
		base_key = if (props.reference.is_empty()) "tea-date-picker:${props.label}" else "tea-date-picker:${props.reference}"
		TeaRuntime.island_carrier({
			key: "${base_key}|${weekday_word(props.first_day_of_week)}|${Look.bool_word(props.show_today)}|${Look.bool_word(props.show_clear)}|${props.placeholder}|${props.reference}",
			props: {
				value_iso: Look.date_selection_word(value),
				label: props.label,
				enabled: props.enabled,
				emit_on_change: emit_date,
				min_iso: date_limit_word(props.min),
				max_iso: date_limit_word(props.max),
				today_iso: Look.date_selection_word(props.today),
				disabled_dates,
				first_day: weekday_u8(props.first_day_of_week),
				show_today: props.show_today,
				show_clear: props.show_clear,
				fb_kind,
				fb_msg,
				placeholder: props.placeholder,
				reference: props.reference,
			},
			mount: make_date_picker_island({
				first_day_of_week: props.first_day_of_week,
				show_today: props.show_today,
				show_clear: props.show_clear,
				placeholder: props.placeholder,
				reference: props.reference,
				disabled_dates,
				is_date_disabled: is_disabled,
			}),
			on_emit: |iso|
				match props.on_change {
					Ignored => crash "unreachable: date_picker island emit with Ignored on_change"
					Handled(fn) => fn(Look.parse_date_selection(iso) ?? NoDate)
				},
		})
	}

	## Hour, minute, and second fields used to construct `CivilTime`.
	CivilTimeParts : Look.CivilTimeParts

	## Local clock time (hour, minute, second).
	CivilTime : Look.CivilTime

	## Selected clock time or `NoTime`.
	TimeSelection : Look.TimeSelection

	## Props for `time_picker` and `time_field`.
	TimePickerProps(msg) := {
		label : Str,
		on_change : [Ignored, Handled(TimeSelection -> msg)] ?? Ignored,
		enabled : Bool ?? Bool.True,
		minute_increment : U8 ?? 1,
		second_increment : U8 ?? 1,
		precision : TimePrecision ?? Minutes,
		use_24_hour : Bool ?? Bool.True,
		placeholder : Str ?? "HH:MM",
		reference : Str ?? "",
	}

	## Enter an optional local clock time.
	time_picker : TimeSelection, TimePickerProps(msg) -> View(msg)
	time_picker = time_field

	## Enter an optional local clock time in 24-hour or 12-hour format.
	time_field : TimeSelection, TimePickerProps(msg) -> View(msg)
	time_field = |value, props| {
		emit_time = match props.on_change {
			Ignored => Bool.False
			Handled(_) => Bool.True
		}
		base_key = if (props.reference.is_empty()) "tea-time-picker:${props.label}" else "tea-time-picker:${props.reference}"
		prec_word = if (props.precision == Seconds) "s" else "m"
		TeaRuntime.island_carrier({
			key: "${base_key}|${props.minute_increment.to_str()}|${props.second_increment.to_str()}|${prec_word}|${Look.bool_word(props.use_24_hour)}|${props.placeholder}|${props.reference}",
			props: {
				value_iso: Look.time_selection_word(value),
				label: props.label,
				enabled: props.enabled,
				emit_on_change: emit_time,
				minute_increment: props.minute_increment,
				second_increment: props.second_increment,
				precision_sec: props.precision == Seconds,
				use_24_hour: props.use_24_hour,
				placeholder: props.placeholder,
				reference: props.reference,
			},
			mount: make_time_picker_island({
				minute_increment: props.minute_increment,
				second_increment: props.second_increment,
				precision: props.precision,
				use_24_hour: props.use_24_hour,
				placeholder: props.placeholder,
				reference: props.reference,
			}),
			on_emit: |iso|
				match props.on_change {
					Ignored => crash "unreachable: time_picker island emit with Ignored on_change"
					Handled(fn) => fn(Look.parse_time_selection(iso) ?? NoTime)
				},
		})
	}

	## Stable key property for an `option` entry.
	OptionProps := { key : Str }

	## One option of a `combo_box` or `list_box`, shown with `label`.
	option : Str, OptionProps -> View(msg)
	option = |label, props|
		TeaRuntime.elem({
			tag: "ui-choice",
			key: Key(props.key),
			attrs: [attr("key", props.key), attr("label", label)],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [],
		})

	## Fixed list of options, in order.
	options : List(Choice) -> View(msg)
	options = |choices| fragment(choices.map(|c| option(c.label, { key: c.key })))

	## A radio button for `radio_group`.
	radio : Str, Str, RadioProps -> Radio(msg)
	radio = |key, label, props| Radio.{ key, label, enabled: props.enabled, msg_phantom: [] }

	## Radio buttons with fixed labels, always available.
	radios : List(Choice) -> List(Radio(msg))
	radios = |choices| choices.map(|c| radio(c.key, c.label, {}))

	## Optional badge text displayed on a `tab`.
	TabBadge : Look.TabBadge

	## Optional count badge, icon, close action, and dirty indicator for one tab.
	TabProps(msg) := {
		badge : TabBadge ?? NoBadge,
		icon : CommandIcon ?? NoIcon,
		closable : Bool ?? Bool.False,
		on_close : [NotClosable, OnClose(msg)] ?? NotClosable,
		dirty : Bool ?? Bool.False,
	}

	## One tab item in `tabs`.
	Tab(msg) := {
		key : Str,
		label : Str,
		badge : TabBadge,
		icon : CommandIcon,
		closable : Bool,
		on_close : [NotClosable, OnClose(msg)],
		dirty : Bool,
	}

	## Visual tab strip style (`Underline`, `Segmented`, or `Document`).
	TabStyle : Look.TabStyle

	## A native tab strip with an app-owned selection and active page.
	TabsProps(msg) := {
		label : Str,
		selected : Str,
		on_select : [Ignored, Handled(Str -> msg)] ?? Ignored,
		style : TabStyle ?? Underline,
		label_visibility : LabelVisibility ?? Visible,
		on_add : [NoAdd, OnAdd(msg)] ?? NoAdd,
		add_tooltip : Str ?? "New tab",
		overflow_picker : Bool ?? Bool.False,
		trailing : View(msg) ?? empty(),
	}

	## Mount a Fluent tab strip and active tab panel.
	tabs : TabsProps(msg), List(Tab(msg)), View(msg) -> View(msg)
	tabs = |props, items, page| {
		tab_keys = items.map(|Tab.({ key, .. })| key)
		var $header_nodes = []
		match props.label_visibility {
			AccessibleOnly => {}
			Visible => {
				if !props.label.is_empty() {
					$header_nodes = $header_nodes.append(
						tea_text(
							props.label,
							{
								layout: UiAttrs.field_label_layout,
								style: Primitive.TextPaint.{
									text_style: "body",
									text_tone: "primary",
									align: Start,
									wrap: Wrap,
								},
							},
						),
					)
				}
			}
		}
		tab_nodes = items.map(
			|Tab.({ key, label, badge: b, icon: ic, closable, on_close, dirty })| {
				is_selected = props.selected == key
				text_paint = UiAttrs.tab_item_text_paint(props.style, is_selected)
				var $row_kids = []
				glyph_str = match ic {
					IconGlyph(g) => UiAttrs.glyph_to_str(g)
					_ => ""
				}
				if !glyph_str.is_empty() {
					$row_kids = $row_kids.append(
						tea_text(
							glyph_str,
							{
								layout: Primitive.Layout.{
									layout_margin: Primitive.Edges.{ top: 0.0, right: 8.0, bottom: 0.0, left: 0.0 },
									shrink: 0.0,
								},
								style: Primitive.TextPaint.{
									font_family: "Segoe Fluent Icons",
									font_size: 16.0,
									color_token: text_paint.color_token,
									hover_color: text_paint.hover_color,
									pressed_color: text_paint.pressed_color,
									align: Center,
									wrap: NoWrap,
								},
							},
						),
					)
				}
				$row_kids = $row_kids.append(
					tea_text(
						label,
						{
							layout: if (props.style == Document) Primitive.Layout.{ grow: 1.0, shrink: 1.0, min_w: Px(0.0) } else Primitive.Layout.{},
							style: text_paint,
						},
					),
				)
				match b {
					NoBadge => {}
					Badge(badge_t) if !badge_t.is_empty() => {
						$row_kids = $row_kids.append(
							tea_box(
								{
									layout: Primitive.Layout.{
										dir: Row,
										pad: Primitive.Edges.{ top: 1.0, right: 6.0, bottom: 1.0, left: 6.0 },
										layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 0.0, left: 6.0 },
										align: Center,
										justify: Center,
										min_w: Px(18.0),
										min_h: Px(18.0),
										shrink: 0.0,
									},
									paint: Primitive.Paint.{
										fill_token: if (is_selected) "@badge.accent.fill" else "@badge.secondary.fill",
										border_token: if (is_selected) "@badge.accent.border" else "@badge.secondary.border",
										border_width: Uniform(1.0),
										radius: 999.0,
									},
								},
								[
									tea_text(
										badge_t,
										{
											style: Primitive.TextPaint.{
												text_style: "badge",
												color_token: if (is_selected) "@badge.accent.text" else "@badge.secondary.text",
												align: Center,
												wrap: NoWrap,
											},
										},
									),
								],
							),
						)
					}
					Badge(_) => {}
				}
				if props.style == Document and dirty {
					$row_kids = $row_kids.append(
						tea_box(
							{
								layout: Primitive.Layout.{
									w: Px(6.0),
									h: Px(6.0),
									shrink: 0.0,
									layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 0.0, left: 6.0 },
								},
								paint: Primitive.Paint.{ fill_token: "@accent.default", radius: 3.0 },
								extra_attrs: [attr("spec-kind", "tab-dirty")],
							},
							[],
						),
					)
				}
				match (props.style, closable, on_close) {
					(Document, Bool.True, OnClose(m)) => {
						$row_kids = $row_kids.append(
							tea_box(
								{
									layout: Primitive.Layout.{
										dir: Row,
										w: Px(22.0),
										h: Px(22.0),
										align: Center,
										justify: Center,
										shrink: 0.0,
										layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 0.0, left: 4.0 },
									},
									paint: Primitive.Paint.{
										fill_token: "@subtle.transparent",
										hover_fill: "@subtle.secondary",
										pressed_fill: "@subtle.tertiary",
										border_token: "@subtle.transparent",
										focus_border: "@stroke.focus.outer",
										border_width: Uniform(1.0),
										radius: 4.0,
										cursor: Pointer,
										transitions: UiAttrs.faster_fill_transitions,
									},
									a11y: Primitive.A11y.{ role: Role(Button), name: "Close ${label}", actions: [Click, Focus] },
									extra_attrs: [
										attr("focusable", "true"),
										attr("capture-pointer", "on-press"),
										attr("spec-kind", "tab-close"),
										attr("tooltip", "Close ${label}"),
									],
									listeners: [
										{ event: "click", kind: 1, policies: 0, handler: Tap(m) },
										{ event: "key-down", kind: 1, policies: 0, handler: Filter(|_| Err(Ignore)) },
									],
								},
								[
									tea_text(
										"\u(E711)",
										{
											style: Primitive.TextPaint.{
												font_family: "Segoe Fluent Icons",
												font_size: 10.0,
												color_token: "@text.secondary",
												hover_color: "@text.primary",
												align: Center,
												wrap: NoWrap,
											},
										},
									),
								],
							),
						)
					}
					_ => {}
				}
				content_pad_token = match props.style {
					Underline | Segmented => "@space.pad-y,@space.pad-x"
					Document => "4,@space.pad-x,4,@space.pad-x"
				}
				content_row = tea_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							pad_token: content_pad_token,
							align: Center,
							justify: if (props.style == Document) Start else Center,
							w: if (props.style == Document) Pct(100.0) else Auto,
						},
						extra_attrs: [attr("state-inherit", "parent")],
					},
					$row_kids,
				)
				indicator_nodes = match props.style {
					Segmented | Document => []
					Underline => [
						tea_box(
							{
								layout: UiAttrs.tab_underline_indicator_layout,
								paint: UiAttrs.tab_underline_indicator_paint(Bool.True),
								extra_attrs: [attr("opacity", if (is_selected) "1" else "0")],
							},
							[],
						),
					]
				}
				var $tab_props = []
				var $tab_listeners = match props.on_select {
					Ignored => []
					Handled(fn) => [
						{ event: "click", kind: 1, policies: 0, handler: Tap(fn(key)) },
						{
							event: "key-down",
							kind: 1,
							policies: 0,
							handler: Filter(
								|raw| match Primitive.decode_key(raw) {
									Ok(key_ev) => match FluentControls.step_tab_selection(tab_keys, props.selected, key_ev) {
										Ok(next_key) => Ok(fn(next_key))
										Err(_) => Err(Ignore)
									}
									Err(_) => Err(Ignore)
								},
							),
						},
						{
							event: "a11y-action",
							kind: 1,
							policies: 0,
							handler: Filter(
								|raw| match Primitive.decode_a11y_action(raw) {
									Ok(Click) => Ok(fn(key))
									_ => Err(Ignore)
								},
							),
						},
					]
				}
				match (closable, on_close) {
					(Bool.True, OnClose(m)) => {
						$tab_props = $tab_props.append({ id: 4, value: Look.Chord.keymap_word([Look.control("F4")]) })
						$tab_listeners = $tab_listeners
							.append({ event: "middle-click", kind: 1, policies: 0, handler: Tap(m) })
							.append({ event: "keydown", kind: 4, policies: 0, handler: Key(|_| m) })
					}
					_ => {}
				}
				var $tab_extra = [
					attr("focusable", "true"),
					attr("capture-pointer", "on-press"),
					attr("spec-choice-key", key),
					attr("a11y-selected", UiAttrs.bool_word(is_selected)),
				]
					|> UiAttrs.add_non_empty(attr, "a11y-name", label)
				match ic {
					IconAsset(path) if !path.is_empty() => {
						$tab_extra = $tab_extra.append(attr("command-icon", path))
					}
					_ => {}
				}
				tea_box(
					{
						key: Key(key),
						layout: UiAttrs.tab_item_layout(props.style),
						paint: UiAttrs.tab_item_paint(props.style, is_selected),
						a11y: Primitive.A11y.{ role: Role(Tab), actions: [Click, Focus] },
						extra_attrs: $tab_extra,
						props: $tab_props,
						listeners: $tab_listeners,
					},
					[content_row].concat(indicator_nodes),
				)
			},
		)
		row_paint = UiAttrs.tab_strip_row_paint(props.style)
		tab_row = match props.style {
			Document => {
				add_btn = match props.on_add {
					NoAdd => empty()
					OnAdd(m) =>
						tea_box(
							{
								layout: Primitive.Layout.{
									dir: Row,
									align: Center,
									justify: Center,
									w: Px(32.0),
									h: Px(28.0),
									shrink: 0.0,
									layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 0.0, left: 4.0 },
								},
								paint: Primitive.Paint.{
									fill_token: "@subtle.transparent",
									hover_fill: "@subtle.secondary",
									pressed_fill: "@subtle.tertiary",
									focus_border: "@stroke.focus.outer",
									border_width: Uniform(1.0),
									radius: 4.0,
									cursor: Pointer,
									transitions: UiAttrs.faster_fill_transitions,
								},
								a11y: Primitive.A11y.{ role: Role(Button), name: props.add_tooltip, actions: [Click, Focus] },
								extra_attrs: [
									attr("focusable", "true"),
									attr("capture-pointer", "on-press"),
									attr("spec-kind", "tab-add"),
									attr("tooltip", props.add_tooltip),
								],
								listeners: [{ event: "click", kind: 1, policies: 0, handler: Tap(m) }],
							},
							[
								tea_text(
									"\u(E710)",
									{
										style: Primitive.TextPaint.{
											font_family: "Segoe Fluent Icons",
											font_size: 12.0,
											color_token: "@text.primary",
											align: Center,
											wrap: NoWrap,
										},
									},
								),
							],
						)
				}
				overflow_btn =
					if props.overflow_picker {
						menu_items = items.map(
							|Tab.({ key, label, dirty, .. })| MenuAction(
								MenuActionProps.{
									key,
									label: if (dirty) "● ${label}" else label,
									on_select: match props.on_select {
										Ignored => Ignored
										Handled(fn) => Handled(fn(key))
									},
								},
							),
						)
						TeaUi.menu_button("", { emphasis: Subtle, tooltip: "All tabs" }, menu_items)
					} else {
						empty()
					}
				tea_box(
					{
						layout: UiAttrs.tab_strip_row_layout(Document),
						paint: row_paint,
					},
					[
						tea_scroll(
							{
								axis: X,
								layout: Primitive.Layout.{
									dir: Row,
									gap: 2.0,
									align: End,
									grow: 1.0,
									shrink: 1.0,
									min_w: Px(0.0),
								},
							},
							tab_nodes.append(add_btn),
						),
						overflow_btn,
						props.trailing,
					],
				)
			}
			Underline | Segmented =>
				tea_box(
					{
						layout: UiAttrs.tab_strip_row_layout(props.style),
						paint: row_paint,
					},
					tab_nodes,
				)
		}
		strip = tea_box(
			{
				layout: UiAttrs.tab_strip_root_layout(props.style),
				a11y: Primitive.A11y.{ role: Role(TabList) },
				extra_attrs: [attr("spec-kind", "tabs-strip")]
					|> UiAttrs.add_non_empty(attr, "a11y-name", props.label),
			},
			$header_nodes.append(tab_row),
		)
		tab_panel = tea_box(
			{
				layout: Primitive.Layout.{ dir: Column, align: Stretch, w: Pct(100.0), min_w: Px(0.0), min_h: Px(0.0) },
				a11y: Primitive.A11y.{ role: Role(TabPanel) },
			},
			[page],
		)
		tea_box(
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
					attr("spec-kind", "tabs"),
					attr("spec-label", props.label),
					attr("spec-selected", props.selected),
				],
			},
			[strip, tab_panel],
		)
	}

	## A tab for `tabs`.
	tab : Str, Str -> Tab(msg)
	tab = |key, label| tab_with(key, label, {})

	## A tab with optional count badge, icon, close button, and dirty indicator.
	tab_with : Str, Str, TabProps(msg) -> Tab(msg)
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
	tab_list : List(Choice) -> List(Tab(msg))
	tab_list = |choices| choices.map(|c| tab(c.key, c.label))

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
	ListMultiSelection(msg) : [
		SingleMode,
		MultiMode({ selected : Set(Str), on_select : [Ignored, Handled(Set(Str) -> msg)] }),
	]

	## Props for `list_view`.
	ListViewProps(msg) := {
		label : Str,
		columns : List(Column),
		selected : Selection ?? NoSelection,
		on_select : [Ignored, Handled(Selection -> msg)] ?? Ignored,
		multi_selection : ListMultiSelection(msg) ?? SingleMode,
		on_activate : [Ignore, Handle(Str -> msg)] ?? Ignore,
		on_row_hover : [Ignore, Handle([NoHover, Hovered(Str)] -> msg)] ?? Ignore,
		on_column_press : [Ignore, Handle(Str -> msg)] ?? Ignore,
		sort : ColumnSort ?? Unsorted,
		enabled : Bool ?? Bool.True,
		visible_rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		density : Density ?? Standard,
		cell_font : CellFont ?? Default,
		label_visibility : LabelVisibility ?? Visible,
	}

	## Multi-column Fluent 2 list view.
	list_view : ListViewProps(msg), List(ListItem) -> View(msg)
	list_view = |props, items| {
		row_h = UiAttrs.collection_row_height(props.density)
		tracks = UiAttrs.encode_win_column_tracks(props.columns, Bool.False)
		total_min_w = UiAttrs.win_columns_min_width(props.columns, Bool.False)
		is_table = props.columns.len() > 1
		is_multi = match props.multi_selection {
			MultiMode(_) => Bool.True
			SingleMode => Bool.False
		}
		var $row_keys = []
		for it in items {
			match it {
				ListRow({ key, .. }) => {
					$row_keys = $row_keys.append(key)
				}
				ListGroup(_) => {}
			}
		}
		row_keys = $row_keys
		spec_selected = match props.multi_selection {
			MultiMode({ selected, .. }) => Str.join_with(row_keys.keep_if(|k| selected.contains(k)), ",")
			SingleMode =>
				match props.selected {
					Selected(k) if row_keys.contains(k) => k
					_ => ""
				}
		}
		var $scroll_kids = []
		if !props.columns.is_empty() {
			$scroll_kids = $scroll_kids.append(tea_column_header_bar(props.columns, tracks, total_min_w, props.sort, props.on_column_press, props.enabled))
		}
		for item in items {
			match item {
				ListGroup({ key, label }) => {
					$scroll_kids = $scroll_kids.append(
						tea_box(
							{
								key: Key("group:${key}"),
								extra_attrs: [
									attr("spec-kind", "list-group"),
									attr("spec-row-key", "group:${key}"),
									attr("layout-dir", "row"),
									attr("layout-align", "center"),
									attr("layout-pad", "0,12"),
									attr("layout-h", row_h.to_str()),
									attr("layout-w", "100%"),
									attr("layout-min-w", total_min_w.to_str()),
									attr("fill", "@grid.header.bg"),
									attr("border-color", "@grid.line"),
									attr("border-width", "0,0,1,0"),
									attr("a11y-role", "group"),
									attr("a11y-name", label),
								],
							},
							[
								tea_text(
									label,
									{
										extra_attrs: [
											attr("text-style", "caption-strong"),
											attr("color", "@grid.header.text"),
											attr("text-wrap", "ellipsis"),
										],
									},
								),
							],
						),
					)
				}
				ListRow({ key, icon: row_icon, cells }) => {
					is_sel = match props.multi_selection {
						MultiMode({ selected, .. }) => selected.contains(key)
						SingleMode => props.selected == Selected(key)
					}
					row_name = match cells.first() {
						Ok(c) => c.text
						Err(_) => key
					}
					var $row_listeners = []
					sel_msg_opt = match props.multi_selection {
						MultiMode({ selected, on_select }) => match on_select {
							Ignored => Err(None)
							Handled(fn) =>
								if !props.enabled {
									Ok(fn(selected))
								} else if selected.contains(key) {
									Ok(fn(selected.remove(key)))
								} else {
									Ok(fn(selected.insert(key)))
								}
						}
						SingleMode => match props.on_select {
							Ignored => Err(None)
							Handled(fn) => Ok(fn(if (props.enabled) Selected(key) else NoSelection))
						}
					}
					match sel_msg_opt {
						Ok(m) => {
							$row_listeners = $row_listeners
								.append({ event: "click", kind: 10, policies: 0, handler: Click(|_| m) })
								.append({ event: "a11y-select", kind: 1, policies: 0, handler: Tap(m) })
						}
						Err(_) => {}
					}
					match props.on_activate {
						Ignore => {}
						Handle(fn) => {
							$row_listeners = $row_listeners.append({ event: "double-click", kind: 1, policies: 0, handler: Tap(fn(key)) })
						}
					}
					match props.on_row_hover {
						Ignore => {}
						Handle(fn) => {
							$row_listeners = $row_listeners.append({
								event: "hover-change",
								kind: 1,
								policies: 0,
								handler: Text(|raw| fn(if (raw == "true") Hovered(key) else NoHover)),
							})
						}
					}
					row_cells = tea_list_row_cells(props.columns, props.cell_font, cells, row_icon, is_sel, is_table)
					$scroll_kids = $scroll_kids.append(
						tea_box(
							{
								key: Key("row:${key}"),
								extra_attrs: [
									attr("spec-kind", "list-row"),
									attr("spec-row-key", key),
									attr("layout-display", "grid"),
									attr("layout-grid-tracks", tracks),
									attr("layout-h", row_h.to_str()),
									attr("layout-w", "100%"),
									attr("layout-min-w", total_min_w.to_str()),
									attr("fill", if (is_sel) "@grid.row.selected" else "@grid.row.bg"),
									attr("hover-fill", "@grid.row.hover"),
									attr("cursor", "pointer"),
									attr("a11y-role", if (is_table) "row" else "list-item"),
									attr("a11y-name", row_name),
									attr("a11y-selected", UiAttrs.bool_word(is_sel)),
									attr("a11y-actions", "select,click"),
								],
								listeners: $row_listeners,
							},
							row_cells,
						),
					)
				}
			}
		}
		var $root_listeners = []
		var $vp_listeners = [
			{ event: "viewport-window", kind: 1, policies: 0, handler: Filter(|_| Err(Ignore)) },
		]
		match props.multi_selection {
			MultiMode({ selected, on_select }) => {
				match on_select {
					Ignored => {}
					Handled(fn) => {
						$root_listeners = $root_listeners.append({ event: "spec-select-clear", kind: 1, policies: 0, handler: Tap(fn(Set.empty())) })
						cur_list = row_keys.keep_if(|k| selected.contains(k))
						cur_focus = match cur_list.first() {
							Ok(k) => At(k)
							Err(_) => Nowhere
						}
						cur_sel = { focus: cur_focus, anchor: cur_focus, selected: cur_list }
						$vp_listeners = $vp_listeners.append({
							event: "key-down",
							kind: 1,
							policies: 0,
							handler: Filter(
								|raw| {
									if !props.enabled {
										return Err(Ignore)
									}
									match Primitive.decode_key(raw) {
										Ok(key_ev) => match FluentCollections.step_list_selection(row_keys, cur_sel, Extended, props.visible_rows.max(1).to_u64(), key_ev) {
											Ok(next) => Ok(fn(Set.from_list(next.selected)))
											Err(_) => Err(Ignore)
										}
										Err(_) => Err(Ignore)
									}
								},
							),
						})
					}
				}
			}
			SingleMode => {
				match props.on_select {
					Ignored => {}
					Handled(fn) => {
						$root_listeners = $root_listeners.append({ event: "spec-select-clear", kind: 1, policies: 0, handler: Tap(fn(NoSelection)) })
						cur_key = match props.selected {
							Selected(k) => k
							NoSelection => ""
						}
						cur_sel = if (cur_key.is_empty()) { focus: Nowhere, anchor: Nowhere, selected: [] } else { focus: At(cur_key), anchor: At(cur_key), selected: [cur_key] }
						$vp_listeners = $vp_listeners.append({
							event: "key-down",
							kind: 1,
							policies: 0,
							handler: Filter(
								|raw| {
									if !props.enabled {
										return Err(Ignore)
									}
									match Primitive.decode_key(raw) {
										Ok(key_ev) => match FluentCollections.step_list_selection(row_keys, cur_sel, Single, props.visible_rows.max(1).to_u64(), key_ev) {
											Ok(next) => match next.selected.first() {
												Ok(k) => Ok(fn(Selected(k)))
												Err(_) => Err(Ignore)
											}
											Err(_) => Err(Ignore)
										}
										Err(_) => Err(Ignore)
									}
								},
							),
						})
					}
				}
			}
		}
		match props.on_activate {
			Ignore => {}
			Handle(fn) => {
				$vp_listeners = $vp_listeners.append({ event: "collection-activate", kind: 1, policies: 0, handler: Tap(fn(spec_selected)) })
			}
		}
		header_h = if (props.columns.is_empty()) 0.0 else UiAttrs.collection_header_height
		viewport = tea_scroll(
			{
				axis: Both,
				layout: UiAttrs.collection_scroll_layout(props.height, props.visible_rows, row_h, header_h + UiAttrs.collection_horizontal_gutter),
				paint: Primitive.Paint.{
					fill_token: "@grid.bg",
					border_token: "@grid.border",
					border_width: Uniform(1.0),
					radius: 6.0,
					clip: Bool.True,
				},
				extra_attrs: [
					attr("scrollbar-mode", "gutter"),
					attr("virtual-row-height", row_h.to_str()),
					attr("virtual-window-start", "0"),
					attr("virtual-count", items.len().to_str()),
					attr("spec-kind", "collection-viewport"),
					attr("focusable", "true"),
					attr("layout-grid-sync", "true"),
				],
				listeners: $vp_listeners,
			},
			$scroll_kids,
		)
		tea_box(
			{
				layout: UiAttrs.collection_root_layout(props.height),
				extra_attrs: [
					attr("spec-kind", "list-view"),
					attr("density", UiAttrs.collection_density_word(props.density)),
					attr("spec-label", props.label),
					attr("spec-selected", spec_selected),
					attr("spec-sort", FluentCollections.sort_word(props.sort)),
					attr("a11y-role", if (is_table) "table" else "list"),
					attr("a11y-row-count", row_keys.len().to_str()),
					attr("a11y-col-count", props.columns.len().max(1).to_str()),
					attr("label-visibility", label_visibility_word(props.label_visibility)),
				]
					|> UiAttrs.add_non_empty(attr, "a11y-name", props.label)
					|> UiAttrs.add_if(attr, !props.enabled, "a11y-disabled", "true")
					|> UiAttrs.add_if(attr, is_multi, "a11y-multiselectable", "true"),
				listeners: $root_listeners,
			},
			[viewport],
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
	TreeViewProps(msg) := {
		label : Str,
		selected : Selection,
		on_select : [Ignored, Handled(Selection -> msg)] ?? Ignored,
		on_expand : [Ignored, Handled(TreeExpansion -> msg)] ?? Ignored,
		enabled : Bool ?? Bool.True,
		visible_rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		density : Density ?? Standard,
		label_visibility : LabelVisibility ?? Visible,
	}

	## Display a hierarchy with a selection and a set of expanded branches.
	tree_view : TreeViewProps(msg), List(TreeItem) -> View(msg)
	tree_view = |props, items| {
		row_h = UiAttrs.collection_row_height(props.density)
		var $entries = List.with_capacity(items.len())
		var $by_key = Dict.empty()
		var $all_keys = List.with_capacity(items.len())
		var $has_child = Set.empty()
		for it in items {
			$entries = $entries.append({ key: it.key, parent: it.parent, expanded: it.expanded })
			$by_key = $by_key.insert(it.key, it)
			$all_keys = $all_keys.append(it.key)
			match it.parent {
				ChildOf(p) => {
					$has_child = $has_child.insert(p)
				}
				Root => {}
			}
		}
		var $expanded_keys = []
		for it in items {
			if it.expanded and $has_child.contains(it.key) {
				$expanded_keys = $expanded_keys.append(it.key)
			}
		}
		item_map = $by_key
		visible_rows = FluentCollections.flatten_tree_visible($entries) ?? []
		spec_expanded = Str.join_with($expanded_keys, "\u(001F)")
		spec_all = Str.join_with($all_keys, "\u(001F)")
		spec_selected = match props.selected {
			Selected(k) if visible_rows.any(|r| r.key == k) => k
			_ => ""
		}
		row_elems = visible_rows.map(
			|vrow| {
				item = item_map.get(vrow.key) ?? FluentCollections.TreeItem.{ key: vrow.key, label: vrow.key, parent: vrow.parent, expanded: vrow.is_expanded, icon: "", icon_tone: Secondary, tone: Primary, metadata: "", badge: NoBadge, status: NoStatus, tooltip: "" }
				is_sel = props.selected == Selected(vrow.key)
				pill = tea_box(
					{
						extra_attrs: [
							attr("layout-w", "3"),
							attr("layout-h", "16"),
							attr("radius", "1.5"),
							attr("layout-shrink", "0"),
							attr("fill", if (is_sel) "@accent.default" else "#00000000"),
						],
					},
					[],
				)
				indent = tea_box({ extra_attrs: [attr("layout-w", (vrow.depth * 24).to_str()), attr("layout-shrink", "0")] }, [])
				chevron =
					if vrow.has_children {
						chev_ls = match props.on_expand {
							Ignored => []
							Handled(fn) => [{ event: "click", kind: 10, policies: 0, handler: Click(|_| fn({ key: vrow.key, expansion: if (vrow.is_expanded) Collapsed else Expanded })) }]
						}
						tea_box(
							{
								extra_attrs: [
									attr("layout-w", "24"),
									attr("layout-h", "24"),
									attr("layout-align", "center"),
									attr("layout-justify", "center"),
									attr("layout-shrink", "0"),
									attr("radius", "4"),
									attr("hover-fill", "@subtle.secondary"),
									attr("cursor", "pointer"),
									attr("a11y-hidden", "true"),
								],
								listeners: chev_ls,
							},
							[
								tea_text(
									FluentCollections.tree_chevron_glyph(vrow),
									{
										extra_attrs: [
											attr("font-family", "Segoe Fluent Icons"),
											attr("font-size", "12"),
											attr("color", "@text.secondary"),
										],
									},
								),
							],
						)
					} else {
						tea_box({ extra_attrs: [attr("layout-w", "24"), attr("layout-h", "24"), attr("layout-shrink", "0"), attr("pick", "none"), attr("a11y-hidden", "true")] }, [])
					}
				var $row_kids = [pill, indent, chevron]
				if item.icon.starts_with("glyph:") {
					$row_kids = $row_kids.append(
						tea_text(
							item.icon.drop_prefix("glyph:"),
							{
								extra_attrs: [
									attr("font-family", "Segoe Fluent Icons"),
									attr("font-size", "16"),
									attr("color", UiAttrs.semantic_text_token(item.icon_tone)),
									attr("layout-shrink", "0"),
									attr("a11y-hidden", "true"),
								],
							},
						),
					)
				} else if !item.icon.is_empty() {
					$row_kids = $row_kids.append(
						TeaRuntime.elem({
							tag: "prim-image",
							key: NoKey,
							attrs: [attr("src", item.icon), attr("layout-w", "16"), attr("layout-h", "16"), attr("layout-shrink", "0"), attr("a11y-hidden", "true")],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [],
						}),
					)
				}
				$row_kids = $row_kids.append(
					tea_text(
						item.label,
						{
							extra_attrs: [
								attr("text-style", "body"),
								attr("color", UiAttrs.semantic_text_token(item.tone)),
								attr("text-wrap", "ellipsis"),
								attr("layout-grow", "1"),
								attr("layout-min-w", "0"),
							],
						},
					),
				)
				match item.badge {
					Badge({ label: badge_label, tone: badge_tone }) if !badge_label.is_empty() => {
						$row_kids = $row_kids.append(
							tea_box(
								{
									extra_attrs: [
										attr("layout-dir", "row"),
										attr("layout-align", "center"),
										attr("layout-justify", "center"),
										attr("layout-h", "19"),
										attr("layout-pad", "0,6"),
										attr("radius", "4"),
										attr("layout-shrink", "0"),
										attr("fill", UiAttrs.tree_badge_fill_token(badge_tone)),
									],
								},
								[
									tea_text(
										badge_label,
										{
											extra_attrs: [
												attr("text-style", "caption"),
												attr("color", UiAttrs.tree_badge_text_token(badge_tone)),
											],
										},
									),
								],
							),
						)
					}
					_ => {}
				}
				if !item.metadata.is_empty() {
					$row_kids = $row_kids.append(
						tea_text(
							item.metadata,
							{
								extra_attrs: [
									attr("text-style", "caption"),
									attr("color", "@text.secondary"),
									attr("text-tabular", "true"),
									attr("layout-shrink", "0"),
								],
							},
						),
					)
				}
				match item.status {
					Status({ icon: status_icon, tone: status_tone, tooltip: status_tooltip }) if !status_icon.is_empty() => {
						status_attrs = [attr("layout-shrink", "0"), attr("a11y-hidden", "true")]
							|> UiAttrs.add_non_empty(attr, "tooltip", status_tooltip)
						if status_icon.starts_with("glyph:") {
							$row_kids = $row_kids.append(
								tea_text(
									status_icon.drop_prefix("glyph:"),
									{
										extra_attrs: [
											attr("font-family", "Segoe Fluent Icons"),
											attr("font-size", "14"),
											attr("color", UiAttrs.semantic_text_token(status_tone)),
										].concat(status_attrs),
									},
								),
							)
						} else {
							$row_kids = $row_kids.append(
								TeaRuntime.elem({
									tag: "prim-image",
									key: NoKey,
									attrs: [attr("src", status_icon), attr("layout-w", "14"), attr("layout-h", "14")].concat(status_attrs),
									props: [],
									listeners: [],
									focus_name: Unnamed,
									children: [],
								}),
							)
						}
					}
					_ => {}
				}
				var $row_listeners = []
				match props.on_select {
					Ignored => {}
					Handled(fn) => {
						m = fn(if (props.enabled) Selected(vrow.key) else NoSelection)
						$row_listeners = $row_listeners
							.append({ event: "click", kind: 10, policies: 0, handler: Click(|_| m) })
							.append({ event: "a11y-select", kind: 1, policies: 0, handler: Tap(m) })
					}
				}
				match props.on_expand {
					Ignored => {}
					Handled(fn) => {
						$row_listeners = $row_listeners
							.append({ event: "a11y-expand", kind: 1, policies: 0, handler: Tap(fn({ key: vrow.key, expansion: Expanded })) })
							.append({ event: "a11y-collapse", kind: 1, policies: 0, handler: Tap(fn({ key: vrow.key, expansion: Collapsed })) })
					}
				}
				row_attrs = [
					attr("spec-kind", "tree-item"),
					attr("spec-row-key", vrow.key),
					attr("spec-expanded", if (!vrow.has_children) "leaf" else if (vrow.is_expanded) "true" else "false"),
					attr("layout-dir", "row"),
					attr("layout-align", "center"),
					attr("layout-pad", "0,8,0,4"),
					attr("layout-gap", "8"),
					attr("layout-h", row_h.to_str()),
					attr("layout-w", "100%"),
					attr("radius", "4"),
					attr("fill", if (is_sel) "@grid.row.selected" else "@grid.row.bg"),
					attr("hover-fill", "@grid.row.hover"),
					attr("cursor", "pointer"),
					attr("a11y-role", "tree-item"),
					attr("a11y-name", FluentCollections.tree_row_a11y_name(item.label, item.badge, item.metadata)),
					attr("a11y-level", (vrow.depth + 1).to_str()),
					attr("a11y-pos-in-set", vrow.position.to_str()),
					attr("a11y-set-size", vrow.set_size.to_str()),
					attr("a11y-selected", UiAttrs.bool_word(is_sel)),
					attr("a11y-actions", if (vrow.has_children) "select,click,expand,collapse" else "select,click"),
				]
					|> UiAttrs.add_non_empty(attr, "tooltip", item.tooltip)
					|> UiAttrs.add_if(attr, vrow.has_children, "a11y-expanded", UiAttrs.bool_word(vrow.is_expanded))
				tea_box(
					{
						key: Key(vrow.key),
						extra_attrs: row_attrs,
						listeners: $row_listeners,
					},
					$row_kids,
				)
			},
		)
		var $root_listeners = []
		var $vp_listeners = [
			{ event: "viewport-window", kind: 1, policies: 0, handler: Filter(|_| Err(Ignore)) },
		]
		cur_k = match props.selected {
			Selected(k) => k
			NoSelection => ""
		}
		match props.on_select {
			Ignored => {}
			Handled(fn) => {
				$root_listeners = $root_listeners.append({ event: "spec-select-clear", kind: 1, policies: 0, handler: Tap(fn(NoSelection)) })
				$vp_listeners = $vp_listeners.append({
					event: "key-down",
					kind: 1,
					policies: 0,
					handler: Filter(
						|raw| {
							if !props.enabled {
								return Err(Ignore)
							}
							match Primitive.decode_key(raw) {
								Ok(key_ev) => match FluentCollections.step_tree_key(visible_rows, cur_k, key_ev) {
									Ok(Select(next_k)) | Ok(Focus(next_k)) => Ok(fn(Selected(next_k)))
									_ => Err(Ignore)
								}
								Err(_) => Err(Ignore)
							}
						},
					),
				})
			}
		}
		match props.on_expand {
			Ignored => {}
			Handled(fn) => {
				$vp_listeners = $vp_listeners
					.append({
						event: "collection-expand",
						kind: 1,
						policies: 0,
						handler: Filter(|_| if (props.enabled and !cur_k.is_empty()) Ok(fn({ key: cur_k, expansion: Expanded })) else Err(Ignore)),
					})
					.append({
						event: "collection-collapse",
						kind: 1,
						policies: 0,
						handler: Filter(|_| if (props.enabled and !cur_k.is_empty()) Ok(fn({ key: cur_k, expansion: Collapsed })) else Err(Ignore)),
					})
			}
		}
		viewport = tea_scroll(
			{
				axis: Y,
				layout: UiAttrs.collection_scroll_layout(props.height, props.visible_rows, row_h, 0.0),
				paint: Primitive.Paint.{
					fill_token: "@grid.bg",
					border_token: "@grid.border",
					border_width: Uniform(1.0),
					radius: 6.0,
					clip: Bool.True,
				},
				extra_attrs: [
					attr("scrollbar-mode", "gutter"),
					attr("virtual-row-height", row_h.to_str()),
					attr("virtual-window-start", "0"),
					attr("virtual-count", visible_rows.len().to_str()),
					attr("spec-kind", "collection-viewport"),
					attr("focusable", "true"),
				],
				listeners: $vp_listeners,
			},
			row_elems,
		)
		tea_box(
			{
				layout: UiAttrs.collection_root_layout(props.height),
				extra_attrs: [
					attr("spec-kind", "tree-view"),
					attr("density", UiAttrs.collection_density_word(props.density)),
					attr("spec-label", props.label),
					attr("spec-selected", spec_selected),
					attr("spec-expanded-keys", spec_expanded),
					attr("spec-all-keys", spec_all),
					attr("a11y-role", "tree"),
					attr("label-visibility", label_visibility_word(props.label_visibility)),
				]
					|> UiAttrs.add_non_empty(attr, "a11y-name", props.label)
					|> UiAttrs.add_if(attr, !props.enabled, "a11y-disabled", "true"),
				listeners: $root_listeners,
			},
			[viewport],
		)
	}

	## Tree items combining a node list and an expanded-key set for `tree_view`.
	tree_nodes : List(TreeNode), Set(Str) -> List(TreeItem)
	tree_nodes = |nodes, expanded|
		nodes.map(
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
				expanded: expanded.contains(item.key),
			},
		)

	## Fixed tree items from a nested literal, with the branches whose keys `expanded` holds open.
	tree_literal : List(TreeLiteral), Set(Str) -> List(TreeItem)
	tree_literal = |items, expanded| tree_nodes(flatten_tree(items, Root), expanded)

	## Props for `tree_grid`.
	TreeGridProps(msg) := {
		label : Str,
		columns : List(Column),
		selected : Selection,
		on_select : [Ignored, Handled(Selection -> msg)] ?? Ignored,
		on_expand : [Ignored, Handled(TreeExpansion -> msg)] ?? Ignored,
		on_activate : [Ignore, Handle(Str -> msg)] ?? Ignore,
		on_column_press : [Ignore, Handle(Str -> msg)] ?? Ignore,
		sort : ColumnSort ?? Unsorted,
		enabled : Bool ?? Bool.True,
		visible_rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		density : Density ?? Standard,
		cell_font : CellFont ?? Default,
		label_visibility : LabelVisibility ?? Visible,
	}

	## Show a hierarchy with multiple columns.
	tree_grid : TreeGridProps(msg), List(TreeGridNode) -> View(msg)
	tree_grid = |props, nodes| {
		row_h = UiAttrs.collection_row_height(props.density)
		tracks = UiAttrs.encode_win_column_tracks(props.columns, Bool.True)
		total_min_w = UiAttrs.win_columns_min_width(props.columns, Bool.True)
		var $entries = List.with_capacity(nodes.len())
		var $by_key = Dict.empty()
		var $all_keys = List.with_capacity(nodes.len())
		var $has_child = Set.empty()
		for n in nodes {
			$entries = $entries.append({ key: n.key, parent: n.parent, expanded: n.expanded })
			$by_key = $by_key.insert(n.key, n)
			$all_keys = $all_keys.append(n.key)
			match n.parent {
				ChildOf(p) => {
					$has_child = $has_child.insert(p)
				}
				Root => {}
			}
		}
		var $expanded_keys = []
		for n in nodes {
			if n.expanded and $has_child.contains(n.key) {
				$expanded_keys = $expanded_keys.append(n.key)
			}
		}
		node_map = $by_key
		visible_rows = FluentCollections.flatten_tree_visible($entries) ?? []
		spec_expanded = Str.join_with($expanded_keys, "\u(001F)")
		spec_all = Str.join_with($all_keys, "\u(001F)")
		spec_selected = match props.selected {
			Selected(k) if visible_rows.any(|r| r.key == k) => k
			_ => ""
		}
		var $scroll_kids = []
		if !props.columns.is_empty() {
			$scroll_kids = $scroll_kids.append(tea_column_header_bar(props.columns, tracks, total_min_w, props.sort, props.on_column_press, props.enabled))
		}
		for vrow in visible_rows {
			node = node_map.get(vrow.key) ?? FluentCollections.TreeGridNode.{ key: vrow.key, parent: vrow.parent, expanded: vrow.is_expanded, icon: "", cells: [] }
			is_sel = props.selected == Selected(vrow.key)
			row_name = match node.cells.first() {
				Ok(c) => c.text
				Err(_) => vrow.key
			}
			var $row_listeners = []
			match props.on_select {
				Ignored => {}
				Handled(fn) => {
					m = fn(if (props.enabled) Selected(vrow.key) else NoSelection)
					$row_listeners = $row_listeners
						.append({ event: "click", kind: 10, policies: 0, handler: Click(|_| m) })
						.append({ event: "a11y-select", kind: 1, policies: 0, handler: Tap(m) })
				}
			}
			match props.on_expand {
				Ignored => {}
				Handled(fn) => {
					$row_listeners = $row_listeners
						.append({ event: "a11y-expand", kind: 1, policies: 0, handler: Tap(fn({ key: vrow.key, expansion: Expanded })) })
						.append({ event: "a11y-collapse", kind: 1, policies: 0, handler: Tap(fn({ key: vrow.key, expansion: Collapsed })) })
				}
			}
			match props.on_activate {
				Ignore => {}
				Handle(fn) => {
					$row_listeners = $row_listeners.append({ event: "double-click", kind: 1, policies: 0, handler: Tap(fn(vrow.key)) })
				}
			}
			chev_listeners = match props.on_expand {
				Ignored => []
				Handled(fn) => [{ event: "click", kind: 10, policies: 0, handler: Click(|_| fn({ key: vrow.key, expansion: if (vrow.is_expanded) Collapsed else Expanded })) }]
			}
			row_cells = tea_tree_grid_cells(props.columns, props.cell_font, vrow, node, is_sel, chev_listeners)
			row_attrs = [
				attr("spec-kind", "tree-item"),
				attr("spec-row-key", vrow.key),
				attr("spec-expanded", if (!vrow.has_children) "leaf" else if (vrow.is_expanded) "true" else "false"),
				attr("layout-display", "grid"),
				attr("layout-grid-tracks", tracks),
				attr("layout-h", row_h.to_str()),
				attr("layout-w", "100%"),
				attr("layout-min-w", total_min_w.to_str()),
				attr("fill", if (is_sel) "@grid.row.selected" else "@grid.row.bg"),
				attr("hover-fill", "@grid.row.hover"),
				attr("cursor", "pointer"),
				attr("a11y-role", "row"),
				attr("a11y-name", row_name),
				attr("a11y-level", (vrow.depth + 1).to_str()),
				attr("a11y-pos-in-set", vrow.position.to_str()),
				attr("a11y-set-size", vrow.set_size.to_str()),
				attr("a11y-selected", UiAttrs.bool_word(is_sel)),
				attr("a11y-actions", if (vrow.has_children) "select,click,expand,collapse" else "select,click"),
			]
				|> UiAttrs.add_if(attr, vrow.has_children, "a11y-expanded", UiAttrs.bool_word(vrow.is_expanded))
			$scroll_kids = $scroll_kids.append(
				tea_box(
					{
						key: Key(vrow.key),
						extra_attrs: row_attrs,
						listeners: $row_listeners,
					},
					row_cells,
				),
			)
		}
		var $root_listeners = []
		var $vp_listeners = [
			{ event: "viewport-window", kind: 1, policies: 0, handler: Filter(|_| Err(Ignore)) },
		]
		match props.on_select {
			Ignored => {}
			Handled(fn) => {
				$root_listeners = $root_listeners.append({ event: "spec-select-clear", kind: 1, policies: 0, handler: Tap(fn(NoSelection)) })
				cur_k = match props.selected {
					Selected(k) => k
					NoSelection => ""
				}
				$vp_listeners = $vp_listeners.append({
					event: "key-down",
					kind: 1,
					policies: 0,
					handler: Filter(
						|raw| {
							if !props.enabled {
								return Err(Ignore)
							}
							match Primitive.decode_key(raw) {
								Ok(key_ev) => match FluentCollections.step_tree_key(visible_rows, cur_k, key_ev) {
									Ok(Select(next_k)) | Ok(Focus(next_k)) => Ok(fn(Selected(next_k)))
									_ => Err(Ignore)
								}
								Err(_) => Err(Ignore)
							}
						},
					),
				})
			}
		}
		match props.on_activate {
			Ignore => {}
			Handle(fn) => {
				$vp_listeners = $vp_listeners.append({ event: "collection-activate", kind: 1, policies: 0, handler: Tap(fn(spec_selected)) })
			}
		}
		header_h = if (props.columns.is_empty()) 0.0 else UiAttrs.collection_header_height
		viewport = tea_scroll(
			{
				axis: Both,
				layout: UiAttrs.collection_scroll_layout(props.height, props.visible_rows, row_h, header_h + UiAttrs.collection_horizontal_gutter),
				paint: Primitive.Paint.{
					fill_token: "@grid.bg",
					border_token: "@grid.border",
					border_width: Uniform(1.0),
					radius: 6.0,
					clip: Bool.True,
				},
				extra_attrs: [
					attr("scrollbar-mode", "gutter"),
					attr("virtual-row-height", row_h.to_str()),
					attr("virtual-window-start", "0"),
					attr("virtual-count", visible_rows.len().to_str()),
					attr("spec-kind", "collection-viewport"),
					attr("focusable", "true"),
					attr("layout-grid-sync", "true"),
				],
				listeners: $vp_listeners,
			},
			$scroll_kids,
		)
		tea_box(
			{
				layout: UiAttrs.collection_root_layout(props.height),
				extra_attrs: [
					attr("spec-kind", "tree-grid"),
					attr("density", UiAttrs.collection_density_word(props.density)),
					attr("spec-label", props.label),
					attr("spec-selected", spec_selected),
					attr("spec-sort", FluentCollections.sort_word(props.sort)),
					attr("spec-expanded-keys", spec_expanded),
					attr("spec-all-keys", spec_all),
					attr("a11y-role", "tree-grid"),
					attr("a11y-row-count", visible_rows.len().to_str()),
					attr("a11y-col-count", props.columns.len().max(1).to_str()),
					attr("label-visibility", label_visibility_word(props.label_visibility)),
				]
					|> UiAttrs.add_non_empty(attr, "a11y-name", props.label)
					|> UiAttrs.add_if(attr, !props.enabled, "a11y-disabled", "true"),
				listeners: $root_listeners,
			},
			[viewport],
		)
	}

	## Receive handles for the files selected by the user.
	FileButtonProps(msg) := {
		on_files : [Ignored, Handled(FileInternal.Received -> msg)] ?? Ignored,
		selection : [SingleFile, MultipleFiles] ?? SingleFile,
		filters : List(Files.FileFilter) ?? [],
		enabled : Bool ?? Bool.True,
		icon : CommandIcon ?? NoIcon,
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Str ?? "",
	}

	## Open the native Windows file picker (`Grants.files`).
	file_button : Str, FileButtonProps(msg) -> View(msg)
	file_button = |title, props| {
		encoded = Look.encode_file_filters(props.filters.map(|FilesInternal.FileFilter.({ label, extensions })| { label, extensions }))
		var $attrs = [attr("multiple", Look.bool_word(props.selection == MultipleFiles))]
		if !encoded.is_empty() {
			$attrs = $attrs.append(attr("filters", encoded))
		}
		tea_button_view_with(
			title,
			HostAction,
			props.enabled,
			Standard,
			props.icon,
			props.emphasis,
			props.tooltip,
			"file-button",
			$attrs,
			[] |> add_files_listener("change", props.on_files),
		)
	}

	## Handle the chosen folder in `on_folder`.
	FolderButtonProps(msg) := {
		on_folder : [Ignored, Handled(Files.FolderSelection -> msg)] ?? Ignored,
		enabled : Bool ?? Bool.True,
		icon : CommandIcon ?? NoIcon,
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Str ?? "",
	}

	## Open the native Windows folder picker (`Grants.files`).
	folder_button : Str, FolderButtonProps(msg) -> View(msg)
	folder_button = |title, props| {
		listeners = match props.on_folder {
			Ignored => []
			Handled(fn) => [
				{
					event: "change",
					kind: FileInternal.event_kind,
					policies: 0,
					handler: Files(
						|{ files, refused }| fn(
							match (files, refused) {
								([file], 0) => FolderChosen(FilesInternal.folder_from_file(file))
								_ => FolderRefused(Unavailable)
							},
						),
					),
				},
			]
		}
		tea_button_view_with(title, HostAction, props.enabled, Standard, props.icon, props.emphasis, props.tooltip, "folder-button", [], listeners)
	}

	## Open the native Windows Save As dialog and deliver a deferred `Files.SaveTarget`.
	SaveFileButtonProps(msg) := {
		on_save : [Ignored, Handled(Files.SaveFileButtonResult -> msg)] ?? Ignored,
		suggested_name : Str ?? "",
		filters : List(Files.FileFilter) ?? [],
		default_extension : [NoDefaultExtension, Extension(Str)] ?? NoDefaultExtension,
		enabled : Bool ?? Bool.True,
		icon : CommandIcon ?? NoIcon,
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Str ?? "",
	}

	## Open the native Windows Save As dialog (`Grants.files`).
	save_file_button : Str, SaveFileButtonProps(msg) -> View(msg)
	save_file_button = |title, props| {
		encoded = Look.encode_file_filters(props.filters.map(|FilesInternal.FileFilter.({ label, extensions })| { label, extensions }))
		var $attrs = [
			attr("suggested-name", props.suggested_name),
			attr(
				"default-extension",
				match props.default_extension {
					NoDefaultExtension => ""
					Extension(ext) => ext
				},
			),
		]
		if !encoded.is_empty() {
			$attrs = $attrs.append(attr("filters", encoded))
		}
		listeners = match props.on_save {
			Ignored => []
			Handled(fn) => [
				{
					event: "change",
					kind: FileInternal.event_kind,
					policies: 0,
					handler: Files(
						|{ files, refused }| fn(
							match (files, refused) {
								([file], 0) => SaveTargetChosen(FilesInternal.save_target_from_file(file))
								([], 0) => SaveTargetCancelled
								(_, 1) => SaveTargetRefused(NotGranted)
								(_, 2) => SaveTargetRefused(NotAllowed)
								(_, 3) => SaveTargetRefused(AccessDenied)
								(_, 4) => SaveTargetRefused(InvalidName)
								(_, 6) => SaveTargetRefused(Refused)
								_ => SaveTargetRefused(Unavailable)
							},
						),
					),
				},
			]
		}
		tea_button_view_with(title, HostAction, props.enabled, Standard, props.icon, props.emphasis, props.tooltip, "save-file-button", $attrs, listeners)
	}

	## Visual border style for `file_drop_target`.
	DropTargetStyle : Look.DropTargetStyle

	## A labeled area that receives Explorer file drops.
	FileDropTargetProps(msg) := {
		label : Str,
		on_files : [Ignored, Handled(FileInternal.Received -> msg)] ?? Ignored,
		style : DropTargetStyle ?? DropZone,
		label_visibility : LabelVisibility ?? Visible,
		radius : U32 ?? 8,
	}

	## Mount content inside a native Explorer file drop target (`Grants.files`).
	file_drop_target : FileDropTargetProps(msg), View(msg) -> View(msg)
	file_drop_target = |props, content| {
		children = match props.label_visibility {
			Visible => [
				tea_text(
					props.label,
					{ style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary" } },
				),
				content,
			]
			AccessibleOnly => [content]
		}
		tea_box(
			{
				layout: UiAttrs.file_drop_target_layout(props.style),
				paint: UiAttrs.file_drop_target_paint(props.style, props.radius),
				a11y: UiAttrs.file_drop_target_a11y,
				extra_attrs: []
					|> UiAttrs.file_drop_target_extra_attrs(attr, props.style, props.label_visibility)
					.append(attr("label", props.label))
					.append(attr("a11y-name", props.label)),
				listeners: [] |> add_files_listener("drop", props.on_files),
			},
			children,
		)
	}

	## Describe an informative graphic or omit a decorative graphic from accessibility views.
	GraphicDescription := [Described(GraphicDescriptionProps), Decorative]

	## Give the graphic a short accessible name and optional details.
	GraphicDescriptionProps := {
		label : Str,
		details : [NoDetails, Details(Str)] ?? NoDetails,
	}

	## Read-only surfaces stay out of keyboard traversal by default.
	SurfaceInput(msg) := [ReadOnly, Interactive(SurfaceInputProps(msg))]

	## Enable pointer and keyboard input independently.
	SurfaceInputProps(msg) := {
		pointer : [NoPointer, Pointer(PointerProps(msg))] ?? NoPointer,
		keys : [NoKeys, FocusedKeys(FocusedKeyProps(msg))] ?? NoKeys,
	}

	## Pointer binding props for interactive surfaces.
	PointerProps(msg) := {
		zone : Str,
		down : [NoHandler, Handle(Look.Pointer -> msg)] ?? NoHandler,
		move : [NoHandler, Handle(Look.Pointer -> msg)] ?? NoHandler,
		up : [NoHandler, Handle(Look.Pointer -> msg)] ?? NoHandler,
		cancel : [NoHandler, Handle(Look.Pointer -> msg)] ?? NoHandler,
		capture : [NoCapture, CaptureOnPress] ?? NoCapture,
		move_policy : [EveryMove, LatestMove] ?? EveryMove,
	}

	## Focused keyboard binding for interactive surfaces.
	FocusedKeyProps(msg) := { chords : List(Look.Chord), handle : Look.Key -> msg }

	## An image's accessible description, dimensions in DIPs, and fit mode.
	AssetImageProps := { description : GraphicDescription, width : U32, height : U32, fit : [Stretch, Contain] ?? Stretch }

	## Show a packaged PNG, JPEG, or BMP asset (`TeaUi.asset(...)`) over `prim-image`.
	asset_image : Str, AssetImageProps -> View(msg)
	asset_image = |path, props|
		TeaRuntime.elem({
			tag: "prim-image",
			key: NoKey,
			attrs: UiAttrs.asset_image_attrs(
				[],
				attr,
				{
					asset: path,
					width: props.width,
					height: props.height,
					fit: props.fit,
					description: ui_graphic_description(props.description),
				},
			),
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [],
		})

	## Validated immutable RGBA pixel image.
	Raster : Look.Raster

	## Validation or decode error from `raster` or `decode_image`.
	RasterError : Look.RasterError

	## Width, height, and row-major RGBA bytes for `raster`.
	RasterProps : Look.RasterProps

	## Optional raster image bound to an `image` surface.
	ImageSource : Look.ImageSource

	## Display dimensions, fit mode, description, and input for `image`.
	ImageProps(msg) := {
		description : GraphicDescription,
		width : U32,
		height : U32,
		fit : [Stretch, Contain] ?? Stretch,
		input : SurfaceInput(msg) ?? ReadOnly,
	}

	## Show immutable app-produced or decoded raster data over `prim-image`.
	image : ImageSource, ImageProps(msg) -> View(msg)
	image = |source, props| {
		(in_attrs, in_props, in_listeners) = surface_input(props.input)
		raster_child = TeaRuntime.elem({
			tag: "ui-image-raster",
			key: Key(raster_source_key(source)),
			attrs: [],
			props: [],
			listeners: [
				{
					event: "roc-raster-bind",
					kind: 1,
					policies: 0,
					handler: SideEffect(|token| bind_raster_command(U64.from_str(token) ?? 0, source)),
				},
			],
			focus_name: Unnamed,
			children: [],
		})
		TeaRuntime.elem({
			tag: "prim-image",
			key: NoKey,
			attrs: UiAttrs.image_attrs(
				[],
				attr,
				{
					width: props.width,
					height: props.height,
					fit: props.fit,
					present: source != NoImage,
					description: ui_graphic_description(props.description),
				},
			)
				|> append_attrs(in_attrs),
			props: in_props,
			listeners: in_listeners,
			focus_name: Unnamed,
			children: [raster_child],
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
	ShaderAnimation := {
		playback : [Running, Paused],
		max_fps : [DisplaySync, Cap(U32), Uncapped] ?? DisplaySync,
	}

	## Compiled shader instruction and register statistics.
	ShaderStats : Look.ShaderStats

	## Give the packaged shader an accessible description, display size, textures, and uniforms.
	ShaderViewProps(msg) := {
		clock : [Static, Animated(ShaderAnimation)] ?? Static,
		pointer_uniforms : [Disabled, Enabled] ?? Disabled,
		on_stats : [Ignore, Handle(ShaderStats -> msg)] ?? Ignore,
		description : GraphicDescription,
		shader : Str,
		width : Width,
		height : U32,
		texture : ShaderTexture ?? NoTexture,
		second_texture : ShaderTexture ?? NoTexture,
		parameters : List(ShaderParameter) ?? [],
		sampling : Sampling ?? Linear,
		input : SurfaceInput(msg) ?? ReadOnly,
	}

	## Draw a precompiled `ps_5_0` pixel shader over `prim-image` (`spec-kind="shader-view"`).
	shader_view : ShaderViewProps(msg) -> View(msg)
	shader_view = |props| {
		(in_attrs, in_props, in_listeners) = surface_input(props.input)
		(clk_attrs, clk_listeners) = shader_clock_parts(props)
		attrs = UiAttrs.shader_view_attrs(
			[],
			attr,
			{
				shader: props.shader,
				width: match props.width {
					Fixed(dip) => Fixed(dip)
					Fill => Fill
				},
				height: props.height,
				texture: shader_texture(props.texture),
				second_texture: shader_texture(props.second_texture),
				parameters: props.parameters,
				sampling: props.sampling,
				description: ui_graphic_description(props.description),
			},
		)
			|> append_attrs(in_attrs)
			|> append_attrs(clk_attrs)
		TeaRuntime.elem({
			tag: "prim-image",
			key: NoKey,
			attrs,
			props: in_props,
			listeners: in_listeners.concat(clk_listeners),
			focus_name: Unnamed,
			children: [
				tea_shader_raster_child("0", props.texture),
				tea_shader_raster_child("1", props.second_texture),
			],
		})
	}

	## Configuration options for `checkbox`.
	CheckboxProps(msg) := {
		checked : Bool ?? Bool.False,
		on_change : [Ignored, Handled(Bool -> msg)] ?? Ignored,
		enabled : Bool ?? Bool.True,
	}

	## A Fluent 2 check box with a text label.
	checkbox : Str, CheckboxProps(msg) -> View(msg)
	checkbox = |title, props| tea_checkbox_view(title, if (props.checked) Checked else Unchecked, props.on_change, props.enabled)

	## Configuration options for `toggle_switch`.
	ToggleSwitchProps(msg) := {
		checked : Bool ?? Bool.False,
		on_change : [Ignored, Handled(Bool -> msg)] ?? Ignored,
		enabled : Bool ?? Bool.True,
	}

	## A Fluent 2 on/off switch with a text label.
	toggle_switch : Str, ToggleSwitchProps(msg) -> View(msg)
	toggle_switch = |title, props| {
		track = tea_box(
			{
				layout: UiAttrs.toggle_track_layout(props.checked),
				paint: UiAttrs.toggle_track_paint(props.checked),
				extra_attrs: [attr("state-inherit", "parent")],
			},
			[
				tea_box(
					{
						layout: UiAttrs.toggle_knob_layout,
						paint: UiAttrs.toggle_knob_paint(props.checked),
						extra_attrs: [attr("state-inherit", "parent")],
					},
					[],
				),
			],
		)
		listeners = match props.on_change {
			Ignored => []
			Handled(fn) => [
				{
					event: "click",
					kind: 1,
					policies: 0,
					handler: Filter(|_| if (props.enabled) Ok(fn(!props.checked)) else Err(Ignore)),
				},
			]
		}
		tea_box(
			{
				layout: UiAttrs.toggle_root_layout,
				paint: UiAttrs.toggle_root_paint,
				a11y: Primitive.A11y.{ role: Role(CheckBox) },
				extra_attrs: [
					attr("spec-kind", "toggle-switch"),
					attr("capture-pointer", "on-press"),
					attr("a11y-checked", UiAttrs.bool_word(props.checked)),
					attr("cursor", if (props.enabled) "pointer" else "default"),
				]
					|> UiAttrs.add_if(attr, props.enabled, "focusable", "true")
					|> UiAttrs.add_non_empty(attr, "a11y-name", title)
					|> UiAttrs.add_if(attr, !props.enabled, "a11y-disabled", "true")
					|> UiAttrs.add_if(attr, props.enabled, "a11y-actions", "click,focus"),
				listeners,
			},
			[
				track,
				tea_text(
					title,
					{
						layout: Primitive.Layout.{ shrink: 1.0 },
						style: UiAttrs.control_label_text_paint,
					},
				),
			],
		)
	}

	## Configuration options for `aggregate_checkbox`.
	AggregateCheckboxProps(msg) := {
		state : CheckState ?? Unchecked,
		on_change : [Ignored, Handled(Bool -> msg)] ?? Ignored,
		enabled : Bool ?? Bool.True,
	}

	## A tri-state (`Unchecked`, `Checked`, `Mixed`) Fluent 2 checkbox.
	aggregate_checkbox : Str, AggregateCheckboxProps(msg) -> View(msg)
	aggregate_checkbox = |title, props| tea_checkbox_view(title, props.state, props.on_change, props.enabled)

	## Configuration options for `slider`.
	SliderProps(msg) := {
		label : Str ?? "",
		label_visibility : LabelVisibility ?? Visible,
		on_change : [Ignored, Handled(I32 -> msg)] ?? Ignored,
		range : { min : I32, max : I32 } ?? { min: 0, max: 100 },
		step : I32 ?? 1,
		enabled : Bool ?? Bool.True,
		reference : Str ?? "",
	}

	## A horizontal Fluent 2 integer slider.
	slider : I32, SliderProps(msg) -> View(msg)
	slider = |value, props| {
		domain = UiAttrs.normalize_i32_domain(props.range, props.step)
		clamped = value.max(domain.min).min(domain.max)
		pct_str = "${(UiAttrs.frac_from_i32(clamped, domain) * 100.0).to_str()}%"
		thumb_inset = "0,,,${pct_str}"
		dot_scale = if (props.enabled) "0.86" else "1.167"
		inner_dot = tea_shape({
			layout: Primitive.Layout.{ w: Px(12.0), h: Px(12.0) },
			shape: UiAttrs.slider_thumb_dot_paint,
			extra_attrs: [
				attr("state-inherit", "parent"),
				attr("scale", dot_scale),
			],
		})
		thumb = tea_box(
			{
				layout: UiAttrs.slider_thumb_layout,
				paint: { ..UiAttrs.slider_thumb_paint, focus_border: "" },
				extra_attrs: [
					attr("state-inherit", "parent"),
					attr("layout-inset", thumb_inset),
					attr("cursor", if (props.enabled) "ew-resize" else "default"),
				],
			},
			[inner_dot],
		)
		(track_listeners, root_listeners) = match props.on_change {
			Ignored => ([], [])
			Handled(fn) => (
				[
					{
						event: "pointer-down",
						kind: 1,
						policies: 0,
						handler: Filter(
							|raw| {
								if !props.enabled {
									return Err(Ignore)
								}
								match Primitive.decode_pointer(raw) {
									Ok(ptr) if ptr.button == 0 => Ok(fn(UiAttrs.i32_from_frac(ptr.x_frac, domain)))
									_ => Err(Ignore)
								}
							},
						),
					},
					{
						event: "pointer-move",
						kind: 1,
						policies: 0,
						handler: Filter(
							|raw| {
								if !props.enabled {
									return Err(Ignore)
								}
								match Primitive.decode_pointer(raw) {
									Ok(ptr) if ptr.button == 0 => Ok(fn(UiAttrs.i32_from_frac(ptr.x_frac, domain)))
									_ => Err(Ignore)
								}
							},
						),
					},
					{
						event: "pointer-up",
						kind: 1,
						policies: 0,
						handler: Filter(|_| Err(Ignore)),
					},
				],
				[
					{
						event: "key-down",
						kind: 1,
						policies: 0,
						handler: Filter(
							|raw| {
								if !props.enabled {
									return Err(Ignore)
								}
								match Primitive.decode_key(raw) {
									Ok(key_ev) => match UiAttrs.step_i32_slider_key(clamped, key_ev, domain) {
										Ok(next_val) => Ok(fn(next_val))
										Err(_) => Err(Ignore)
									}
									Err(_) => Err(Ignore)
								}
							},
						),
					},
					{
						event: "a11y-action",
						kind: 1,
						policies: 0,
						handler: Filter(
							|raw| {
								if !props.enabled {
									return Err(Ignore)
								}
								match Primitive.decode_a11y_action(raw) {
									Ok(act) => match UiAttrs.apply_i32_a11y_slider_action(clamped, act, domain) {
										Ok(next_val) => Ok(fn(next_val))
										Err(_) => Err(Ignore)
									}
									Err(_) => Err(Ignore)
								}
							},
						),
					},
				],
			)
		}
		travel_overlay = tea_box(
			{
				layout: UiAttrs.slider_travel_layout,
				extra_attrs: [
					attr("capture-pointer", "on-press"),
					attr("state-inherit", "parent"),
				],
				listeners: track_listeners,
			},
			[
				tea_box(
					{
						layout: Primitive.Layout.{
							pos: Absolute,
							inset: Primitive.Insets.{ top: Px(14.0), left: Px(0.0) },
							layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 0.0, left: -3.0 },
							h: Px(4.0),
						},
						paint: UiAttrs.slider_fill_paint,
						extra_attrs: [
							attr("state-inherit", "parent"),
							attr("layout-w", pct_str),
						],
					},
					[],
				),
				thumb,
			],
		)
		track = tea_box(
			{
				layout: UiAttrs.slider_track_layout,
				paint: Primitive.Paint.{
					border_token: "@subtle.transparent",
					focus_border: "@stroke.focus.outer",
					border_width: Uniform(1.0),
					radius: 4.0,
				},
				extra_attrs: [
					attr("capture-pointer", "on-press"),
					attr("state-inherit", "parent"),
					attr("cursor", if (props.enabled) "pointer" else "default"),
				],
				listeners: track_listeners,
			},
			[
				tea_box(
					{
						layout: UiAttrs.slider_rail_layout,
						paint: UiAttrs.slider_rail_paint,
						extra_attrs: [attr("state-inherit", "parent")],
					},
					[],
				),
				travel_overlay,
			],
		)
		kids =
			if props.label_visibility == Visible and !props.label.is_empty() {
				[tea_text(props.label, { style: UiAttrs.control_label_text_paint }), track]
			} else {
				[track]
			}
		tea_box(
			{
				layout: Primitive.Layout.{ dir: Column, gap: 4.0, w: Pct(100.0) },
				a11y: Primitive.A11y.{
					role: Role(Slider),
					value_min: Val(domain.min.to_f64()),
					value_max: Val(domain.max.to_f64()),
					value_step: Val(domain.step.to_f64()),
				},
				extra_attrs: [
					attr("spec-kind", "slider"),
					attr("a11y-value-now", clamped.to_str()),
					attr("a11y-value-text", clamped.to_str()),
				]
					|> UiAttrs.add_if(attr, props.enabled, "focusable", "true")
					|> UiAttrs.add_non_empty(attr, "a11y-name", props.label)
					|> UiAttrs.add_if(attr, !props.enabled, "a11y-disabled", "true")
					|> UiAttrs.add_if(attr, props.enabled, "a11y-actions", "focus,set-value,increment,decrement"),
				listeners: root_listeners,
				focus_name: if (props.reference.is_empty()) Unnamed else Named(props.reference),
			},
			kids,
		)
	}

	## Configuration options for `progress_bar`.
	ProgressBarProps := {
		label : Str ?? "",
		height : U32 ?? 16,
		tone : SemanticTone ?? Accent,
	}

	## A Fluent 2 horizontal progress bar indicator.
	progress_bar : Progress, ProgressBarProps -> View(msg)
	progress_bar = |progress, props| {
		frac = UiAttrs.progress_fraction(progress)
		visible = frac != Hidden
		track_visible = match frac {
			Fraction(_) => Bool.True
			_ => Bool.False
		}
		bar_child = match frac {
			Indeterminate =>
				tea_box(
					{
						layout: Primitive.Layout.{
							pos: Absolute,
							inset: Primitive.Insets.{ top: Px(0.0), right: Px(0.0), bottom: Px(0.0), left: Px(0.0) },
							w: Pct(100.0),
							h: Pct(100.0),
						},
						paint: Primitive.Paint.{
							fill_token: UiAttrs.progress_tone_token(props.tone),
							radius: 1.5,
						},
						extra_attrs: [attr("progress-sweep", "indeterminate")],
					},
					[],
				)
			Fraction(f) =>
				tea_box(
					{
						layout: UiAttrs.progress_bar_fill_layout(f),
						paint: UiAttrs.progress_bar_fill_paint(props.tone),
					},
					[],
				)
			Hidden =>
				tea_box(
					{
						layout: UiAttrs.progress_bar_fill_layout(0.0),
						paint: UiAttrs.progress_bar_fill_paint(props.tone),
					},
					[],
				)
		}
		bar_box = tea_box(
			{
				layout: UiAttrs.progress_bar_box_layout,
				paint: Primitive.Paint.{ radius: 1.5, clip: Bool.True },
				extra_attrs: [attr("opacity", if (visible) "1" else "0")],
			},
			[
				tea_box(
					{
						layout: UiAttrs.progress_bar_track_layout,
						paint: Primitive.Paint.{ fill_token: "@progress.track", radius: 0.5 },
						extra_attrs: [attr("opacity", if (track_visible) "1" else "0")],
					},
					[],
				),
				bar_child,
			],
		)
		tea_box(
			{
				layout: UiAttrs.progress_bar_root_layout(props.height),
				extra_attrs: [
					attr("spec-kind", "progress-bar"),
					attr("spec-progress", UiAttrs.progress_word(progress)),
				]
					|> UiAttrs.progress_a11y_attrs(attr, progress, props.label),
			},
			[bar_box],
		)
	}

	## Configuration options for `progress_ring`.
	ProgressRingProps := {
		label : Str ?? "",
		size : U32 ?? 32,
		tone : SemanticTone ?? Accent,
	}

	## A circular Fluent 2 progress ring.
	progress_ring : Progress, ProgressRingProps -> View(msg)
	progress_ring = |progress, props| {
		metrics = UiAttrs.progress_ring_metrics(props.size)
		frac = UiAttrs.progress_fraction(progress)
		shape_extra = match frac {
			Hidden => [attr("opacity", "0")]
			Fraction(f) =>
				([] |> UiAttrs.add_non_empty(attr, "shape-path", UiAttrs.progress_ring_arc(metrics.size, metrics.radius, f)))
					.append(attr("stroke-width", metrics.stroke_w.to_str()))
			Indeterminate => [
				attr("shape-path", UiAttrs.progress_ring_arc(metrics.size, metrics.radius, 0.25)),
				attr("stroke-width", metrics.stroke_w.to_str()),
				attr("transform", UiAttrs.progress_ring_spin_transform),
				attr("transition", UiAttrs.progress_ring_spin_transition),
			]
		}
		tea_box(
			{
				layout: Primitive.Layout.{ w: Px(metrics.size), h: Px(metrics.size) },
				extra_attrs: [
					attr("spec-kind", "progress-ring"),
					attr("spec-progress", UiAttrs.progress_word(progress)),
				]
					|> UiAttrs.progress_a11y_attrs(attr, progress, props.label),
			},
			[
				tea_shape({
					layout: Primitive.Layout.{ w: Pct(100.0), h: Pct(100.0) },
					shape: Primitive.ShapePaint.{
						kind: Path(""),
						stroke_token: UiAttrs.progress_tone_token(props.tone),
						stroke_cap: Round,
					},
					extra_attrs: [attr("pick", "none")].concat(shape_extra),
				}),
			],
		)
	}

	## Configuration options for `expander`.
	ExpanderProps(msg) := {
		title : Str ?? "",
		subtitle : Str ?? "",
		expanded : Bool ?? Bool.False,
		on_toggle : [Ignored, Handled(Bool -> msg)] ?? Ignored,
		enabled : Bool ?? Bool.True,
	}

	## A Fluent Windows 11 settings accordion card whose header toggles its body.
	expander : ExpanderProps(msg), View(msg) -> View(msg)
	expander = |props, content| {
		var $title_kids = [
			tea_text(props.title, { style: UiAttrs.control_label_text_paint }),
		]
		if !props.subtitle.is_empty() {
			$title_kids = $title_kids.append(
				tea_text(
					props.subtitle,
					{
						style: Primitive.TextPaint.{
							text_style: "caption",
							color_token: "@text.secondary",
							disabled_color: "@text.disabled",
							align: Start,
							wrap: Wrap,
						},
					},
				),
			)
		}
		chevron_btn = tea_box(
			{
				layout: UiAttrs.expander_chevron_box_layout,
				paint: UiAttrs.expander_chevron_box_paint,
				extra_attrs: [attr("state-inherit", "parent")],
			},
			[
				tea_shape({
					layout: Primitive.Layout.{ w: Px(12.0), h: Px(12.0), shrink: 0.0 },
					shape: Primitive.ShapePaint.{
						kind: Path(UiAttrs.expander_chevron_path(props.expanded)),
						stroke_token: if (props.enabled) "@text.primary" else "@text.disabled",
						stroke_width: 1.5,
					},
				}),
			],
		)
		header_listeners = match props.on_toggle {
			Ignored => []
			Handled(fn) => [
				{
					event: "click",
					kind: 1,
					policies: 0,
					handler: Filter(|_| if (props.enabled) Ok(fn(!props.expanded)) else Err(Ignore)),
				},
				{
					event: "key-down",
					kind: 1,
					policies: 0,
					handler: Filter(
						|raw| {
							if !props.enabled {
								return Err(Ignore)
							}
							match Primitive.decode_key(raw) {
								Ok({ key, .. }) if key == " " or key == "Space" or key == "Enter" => Ok(fn(!props.expanded))
								_ => Err(Ignore)
							}
						},
					),
				},
				{
					event: "a11y-action",
					kind: 1,
					policies: 0,
					handler: Filter(
						|raw| {
							if !props.enabled {
								return Err(Ignore)
							}
							match Primitive.decode_a11y_action(raw) {
								Ok(Click) => Ok(fn(!props.expanded))
								Ok(Expand) => Ok(fn(Bool.True))
								Ok(Collapse) => Ok(fn(Bool.False))
								_ => Err(Ignore)
							}
						},
					),
				},
			]
		}
		header = tea_box(
			{
				layout: UiAttrs.expander_header_layout,
				paint: UiAttrs.expander_header_paint,
				a11y: Primitive.A11y.{ role: Role(Button) },
				extra_attrs: [
					attr("spec-kind", "expander"),
					attr("capture-pointer", "on-press"),
					attr("a11y-expanded", UiAttrs.bool_word(props.expanded)),
					attr("cursor", if (props.enabled) "pointer" else "default"),
				]
					|> UiAttrs.add_if(attr, props.enabled, "focusable", "true")
					|> UiAttrs.add_non_empty(attr, "a11y-name", props.title)
					|> UiAttrs.add_non_empty(attr, "a11y-description", props.subtitle)
					|> UiAttrs.add_if(attr, !props.enabled, "a11y-disabled", "true")
					|> UiAttrs.add_if(attr, props.enabled, "a11y-actions", "click,focus"),
				listeners: header_listeners,
			},
			[
				tea_box(
					{
						layout: Primitive.Layout.{ dir: Column, gap: 2.0, grow: 1.0, shrink: 1.0 },
						extra_attrs: [attr("state-inherit", "parent")],
					},
					$title_kids,
				),
				chevron_btn,
			],
		)
		body_section =
			if props.expanded {
				panel({ surface: Inset, border: Subtle, padding: 16, width: Fill, radius: 4 }, content)
			} else {
				empty()
			}
		vstack({ spacing: 0, padding: 0, align: Stretch }, [header, body_section])
	}

	## Configuration options for `search_box`.
	SearchBoxProps(msg) := {
		label : Str ?? "",
		placeholder : Str ?? "Search...",
		on_input : [Ignored, Handled(Str -> msg)] ?? Ignored,
		on_submit : [Ignored, Handled(Str -> msg)] ?? Ignored,
		enabled : Bool ?? Bool.True,
	}

	## A Fluent search field with clear button and submit support.
	search_box : Str, SearchBoxProps(msg) -> View(msg)
	search_box = |value, props| {
		label_id = UiAttrs.text_field_a11y_id(props.label, "search-label")
		(can_submit, query_listeners) = match props.on_submit {
			Ignored => (Bool.False, [])
			Handled(fn) => (
				Bool.True,
				[
					{
						event: "click",
						kind: 1,
						policies: 0,
						handler: Filter(|_| if (props.enabled) Ok(fn(value)) else Err(Ignore)),
					},
				],
			)
		}
		query_paint = if can_submit {
			{ ..UiAttrs.adornment_button_paint, disabled_fill: "@subtle.disabled", cursor: Default }
		} else {
			Primitive.Paint.{ radius: 4.0 }
		}
		query_btn = tea_box(
			{
				layout: UiAttrs.field_clear_button_layout,
				paint: query_paint,
				extra_attrs: [attr("cursor", if (props.enabled and can_submit) "pointer" else "default")]
					|> UiAttrs.add_if(attr, !props.enabled, "a11y-disabled", "true"),
				listeners: query_listeners,
			},
			[
				tea_text(
					"\u(E721)",
					{
						style: Primitive.TextPaint.{
							font_family: "Segoe Fluent Icons",
							font_size: 12.0,
							color_token: "@text.secondary",
							hover_color: "@text.secondary",
							pressed_color: if (can_submit) "@text.tertiary" else "@text.secondary",
							disabled_color: "@text.disabled",
							align: Center,
							wrap: NoWrap,
						},
					},
				),
			],
		)
		var $edit_listeners = [
			match props.on_input {
				Ignored => { event: "input", kind: 1, policies: 0, handler: Filter(|_| Err(Ignore)) }
				Handled(fn) => { event: "input", kind: 1, policies: 0, handler: Text(fn) }
			},
			{ event: "focus-change", kind: 1, policies: 0, handler: Filter(|_| Err(Ignore)) },
			match props.on_input {
				Ignored => { event: "edit-clear", kind: 1, policies: 0, handler: Filter(|_| Err(Ignore)) }
				Handled(fn) => {
					event: "edit-clear",
					kind: 1,
					policies: 0,
					handler: Filter(|_| if (props.enabled) Ok(fn("")) else Err(Ignore)),
				}
			},
		]
		match props.on_submit {
			Ignored => {}
			Handled(fn) => {
				$edit_listeners = $edit_listeners.append({ event: "edit-submit", kind: 1, policies: 0, handler: Tap(fn(value)) })
			}
		}
		edit_node = tea_text_edit({
			value,
			placeholder: props.placeholder,
			input_mode: Plain,
			multiline: Bool.False,
			enabled: props.enabled,
			layout: UiAttrs.search_edit_layout,
			style: UiAttrs.field_edit_style(props.enabled, Start, Proportional),
			a11y: Primitive.A11y.{ role: Role(TextInput) },
			extra_attrs: []
				|> UiAttrs.add_non_empty(attr, "a11y-name", props.label)
				|> UiAttrs.add_if(attr, !props.enabled, "a11y-disabled", "true")
				|> UiAttrs.add_if(attr, !props.label.is_empty(), "a11y-labelled-by", label_id),
			listeners: $edit_listeners,
		})
		var $row_kids = [query_btn, edit_node]
		if props.enabled and !value.is_empty() {
			clear_ls = match props.on_input {
				Ignored => []
				Handled(fn) => [{ event: "click", kind: 1, policies: 0, handler: Tap(fn("")) }]
			}
			$row_kids = $row_kids.append(
				tea_box(
					{
						layout: UiAttrs.field_clear_button_layout,
						paint: { ..UiAttrs.adornment_button_paint, disabled_fill: "@subtle.disabled" },
						extra_attrs: [attr("capture-pointer", "on-press")],
						listeners: clear_ls,
					},
					[
						tea_text(
							"\u(E894)",
							{
								style: Primitive.TextPaint.{
									font_family: "Segoe Fluent Icons",
									font_size: 12.0,
									color_token: "@text.secondary",
									hover_color: "@text.secondary",
									pressed_color: "@text.tertiary",
									disabled_color: "@text.disabled",
									align: Center,
									wrap: NoWrap,
								},
							},
						),
					],
				),
			)
		}
		field_box = tea_box(
			{
				layout: UiAttrs.search_box_field_layout,
				paint: UiAttrs.field_box_paint(Bool.False, props.enabled, Clear),
			},
			[
				tea_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							align: Center,
							pad: Primitive.Edges.{ top: 0.0, right: 4.0, bottom: 0.0, left: 4.0 },
							w: Pct(100.0),
							h: Pct(100.0),
						},
					},
					$row_kids,
				),
				tea_box(
					{
						layout: UiAttrs.field_bottom_bar_layout(Bool.False, Clear),
						paint: UiAttrs.field_bottom_bar_paint(Bool.False, props.enabled, Clear),
					},
					[],
				),
			],
		)
		var $kids = []
		if !props.label.is_empty() {
			$kids = $kids.append(
				tea_text(
					props.label,
					{
						layout: UiAttrs.field_label_layout,
						style: UiAttrs.field_label_text_paint(props.enabled),
						a11y: Primitive.A11y.{ id: label_id },
					},
				),
			)
		}
		$kids = $kids.append(field_box)
		inner_body = tea_box({ layout: Primitive.Layout.{ dir: Column, w: Pct(100.0) } }, $kids)
		tea_box(
			{
				layout: Primitive.Layout.{ dir: Column, w: Pct(100.0) },
				extra_attrs: [attr("spec-kind", "search-box")]
					|> UiAttrs.add_non_empty(attr, "a11y-name", props.label)
					|> UiAttrs.add_if(attr, !props.enabled, "a11y-disabled", "true"),
			},
			[inner_body],
		)
	}

	## Configuration options for `button`.
	ButtonProps(msg) := {
		on_press : [Ignored, Handled(Look.Click -> msg)] ?? Ignored,
		enabled : Bool ?? Bool.True,
		enter_action : [Standard, WindowDefault] ?? Standard,
		icon : CommandIcon ?? NoIcon,
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Str ?? "",
	}

	## A Fluent 2 push button whose label, enter action, and emphasis follow Windows tokens.
	button : Str, ButtonProps(msg) -> View(msg)
	button = |title, props| tea_button_view(title, Press(props.on_press), props.enabled, props.enter_action, props.icon, props.emphasis, props.tooltip, "button", [])

	## Configuration options for `link`.
	LinkProps(msg) := {
		on_press : [Ignored, Handled(Look.Click -> msg)] ?? Ignored,
		enabled : Bool ?? Bool.True,
		tooltip : Str ?? "",
	}

	## A keyboard-focusable accessible Fluent 2 hyperlink button.
	link : Str, LinkProps(msg) -> View(msg)
	link = |label, props| tea_link_view(label, props.on_press, props.enabled, props.tooltip)

	## Configuration options for `badge`.
	BadgeProps := {
		tone : SemanticTone ?? Accent,
	}

	## A compact rounded pill badge with semantic coloring.
	badge : Str, BadgeProps -> View(msg)
	badge = |label, props| tea_badge_view(label, props.tone)

	## Configuration options for `copy_button`.
	CopyButtonProps(msg) := {
		text : Str ?? "",
		on_result : [Ignored, Handled(CopyResult -> msg)] ?? Ignored,
		shortcut : [NoShortcut, CtrlShiftC] ?? NoShortcut,
		enabled : Bool ?? Bool.True,
		icon : CommandIcon ?? NoIcon,
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Str ?? "",
	}

	## A native button that writes plain UTF-8 text to the clipboard (`Grants.clipboard`).
	copy_button : Str, CopyButtonProps(msg) -> View(msg)
	copy_button = |title, props| tea_button_view(
		title,
		HostCopy({ text: props.text, on_result: props.on_result }),
		props.enabled,
		Standard,
		props.icon,
		props.emphasis,
		props.tooltip,
		"button",
		if (props.shortcut == CtrlShiftC) [attr("host-copy-shortcut", "ctrl-shift-c")] else [],
	)

	## Configuration options for `copy_html_button`.
	CopyHtmlButtonProps(msg) := {
		html : Str ?? "",
		text : Str ?? "",
		on_result : [Ignored, Handled(CopyResult -> msg)] ?? Ignored,
		enabled : Bool ?? Bool.True,
		icon : CommandIcon ?? NoIcon,
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Str ?? "",
	}

	## A native button that writes HTML and fallback plain text (`Grants.clipboard`).
	copy_html_button : Str, CopyHtmlButtonProps(msg) -> View(msg)
	copy_html_button = |title, props| tea_button_view(
		title,
		HostCopyHtml({ html: props.html, text: props.text, on_result: props.on_result }),
		props.enabled,
		Standard,
		props.icon,
		props.emphasis,
		props.tooltip,
		"button",
		[],
	)
}

tea_text_area_view : Str, TeaUi.TextAreaProps(msg), [PlainTextArea, CodeAreaEditor({ highlight : Str -> List(Look.CodeSpan), line_numbers : Bool })] -> TeaUi.View(msg)
tea_text_area_view = |value, props, style_kind| {
	read_only = match props.mode {
		ReadOnly => Bool.True
		Editable(_) => Bool.False
	}
	edit_listeners = [
		match props.mode {
			ReadOnly => { event: "input", kind: 1, policies: 0, handler: Filter(|_| Err(Ignore)) }
			Editable(fn) => { event: "input", kind: 1, policies: 0, handler: Text(fn) }
		},
		{ event: "focus-change", kind: 1, policies: 0, handler: Filter(|_| Err(Ignore)) },
	]
	label_id = UiAttrs.text_field_a11y_id(props.label, "area-label")
	feedback_id = UiAttrs.text_field_a11y_id(props.label, "area-feedback")
	has_fb = UiAttrs.has_feedback(props.feedback)
	is_invalid = UiAttrs.is_feedback_invalid(props.feedback)
	box_fb = if (is_invalid) Invalid("") else Clear
	layouts = UiAttrs.text_area_layouts(props.height, props.rows)
	var $edit_extra = []
		|> UiAttrs.add_non_empty(attr, "a11y-name", props.label)
		|> UiAttrs.add_if(attr, !props.enabled, "a11y-disabled", "true")
		|> UiAttrs.add_if(attr, is_invalid, "a11y-invalid", "true")
		|> UiAttrs.add_if(attr, !props.label.is_empty(), "a11y-labelled-by", label_id)
		|> UiAttrs.add_if(attr, has_fb, "a11y-described-by", feedback_id)
	match style_kind {
		PlainTextArea => {}
		CodeAreaEditor({ highlight, line_numbers }) => {
			$edit_extra = $edit_extra.append(attr("font-family", Look.code_font_family))
			spans = Look.encode_code_spans(value, highlight(value), FluentTokens.default_light)
			if !spans.is_empty() {
				$edit_extra = $edit_extra.append(attr("edit-spans", spans))
			}
			if line_numbers {
				$edit_extra = $edit_extra
					.append(attr("line-numbers", "true"))
					.append(attr("line-number-color", "@text.secondary"))
			}
		}
	}
	edit_node = tea_text_edit({
		value,
		input_mode: Plain,
		multiline: Bool.True,
		read_only,
		enabled: props.enabled,
		layout: layouts.edit,
		style: UiAttrs.field_edit_style(props.enabled, Start, Proportional),
		a11y: Primitive.A11y.{ role: Role(TextInput) },
		extra_attrs: $edit_extra,
		listeners: edit_listeners,
	})
	field_box = tea_box(
		{
			layout: layouts.box,
			paint: UiAttrs.field_box_paint(Bool.False, props.enabled, box_fb),
		},
		[
			edit_node,
			tea_box(
				{
					layout: UiAttrs.field_bottom_bar_layout(Bool.False, box_fb),
					paint: UiAttrs.field_bottom_bar_paint(Bool.False, props.enabled, box_fb),
				},
				[],
			),
		],
	)
	var $kids = []
	if !props.label.is_empty() {
		$kids = $kids.append(
			tea_text(
				props.label,
				{
					layout: UiAttrs.field_label_layout,
					style: UiAttrs.field_label_text_paint(props.enabled),
					a11y: Primitive.A11y.{ id: label_id },
				},
			),
		)
	}
	$kids = $kids.append(field_box)
	if has_fb {
		$kids = $kids.append(tea_feedback_text(props.label, props.feedback, feedback_id, Bool.False))
	}
	inner_body = tea_box({ layout: layouts.outer }, $kids)
	outer_listeners = match style_kind {
		PlainTextArea => []
		CodeAreaEditor(_) => [{ event: "roc-system-facts", kind: 1, policies: 0, handler: Filter(|_| Err(Ignore)) }]
	}
	tea_box(
		{
			layout: layouts.outer,
			a11y: Primitive.A11y.{ read_only },
			extra_attrs: [
				attr(
					"spec-kind",
					match style_kind {
						PlainTextArea => "text-area"
						CodeAreaEditor(_) => "code-area"
					},
				),
				attr("editable", UiAttrs.bool_word(!read_only)),
				attr("height", UiAttrs.control_height_word(props.height)),
				attr("rows", props.rows.to_str()),
			]
				|> UiAttrs.add_non_empty(attr, "a11y-name", props.label)
				|> UiAttrs.add_if(attr, !props.enabled, "a11y-disabled", "true")
				|> UiAttrs.add_if(attr, is_invalid, "a11y-invalid", "true"),
			listeners: outer_listeners,
			focus_name: if (props.reference.is_empty()) Unnamed else Named(props.reference),
		},
		[inner_body],
	)
}

attr : Str, Str -> TeaRuntime.Attr
attr = |name, value| { name, value }

append_attrs : List(TeaRuntime.Attr), List(TeaRuntime.Attr) -> List(TeaRuntime.Attr)
append_attrs = |dst, extra| {
	if extra.is_empty() {
		return dst
	}
	var $out = dst
	for a in extra {
		$out = $out.append(a)
	}
	$out
}

default_prim_layout : Primitive.Layout
default_prim_layout = Primitive.Layout.{}

default_prim_paint : Primitive.Paint
default_prim_paint = Primitive.Paint.{}

default_prim_a11y : Primitive.A11y
default_prim_a11y = Primitive.A11y.{}

default_prim_text_paint : Primitive.TextPaint
default_prim_text_paint = Primitive.TextPaint.{}

TeaBoxProps(msg) := {
	layout : Primitive.Layout ?? {},
	paint : Primitive.Paint ?? {},
	a11y : Primitive.A11y ?? {},
	extra_attrs : List(TeaRuntime.Attr) ?? [],
	props : List(TeaRuntime.Prop) ?? [],
	listeners : List(TeaRuntime.Listener(msg)) ?? [],
	focus_name : TeaRuntime.FocusName ?? Unnamed,
	key : [NoKey, Key(Str)] ?? NoKey,
}

tea_box : TeaBoxProps(msg), List(TeaUi.View(msg)) -> TeaUi.View(msg)
tea_box = |cfg, children| {
	has_layout = cfg.layout != default_prim_layout
	has_paint = cfg.paint != default_prim_paint
	has_a11y = cfg.a11y != default_prim_a11y
	attrs =
		if !has_layout and !has_paint and !has_a11y {
			cfg.extra_attrs
		} else {
			cap = (if (has_layout) 4 else 0) + (if (has_paint) 4 else 0) + (if (has_a11y) 2 else 0) + cfg.extra_attrs.len()
			var $out = List.with_capacity(cap)
			if has_layout {
				$out = Primitive.append_static_layout_attrs_with($out, cfg.layout, attr)
			}
			if has_paint {
				$out = Primitive.append_static_paint_attrs_with($out, cfg.paint, attr)
			}
			if has_a11y {
				$out = Primitive.append_static_a11y_attrs_with($out, cfg.a11y, attr)
			}
			append_attrs($out, cfg.extra_attrs)
		}
	TeaRuntime.elem({
		tag: "prim-box",
		key: cfg.key,
		attrs,
		props: cfg.props,
		listeners: cfg.listeners,
		focus_name: cfg.focus_name,
		children,
	})
}

TeaTextProps(msg) := {
	layout : Primitive.Layout ?? {},
	style : Primitive.TextPaint ?? {},
	a11y : Primitive.A11y ?? {},
	extra_attrs : List(TeaRuntime.Attr) ?? [],
	listeners : List(TeaRuntime.Listener(msg)) ?? [],
	key : [NoKey, Key(Str)] ?? NoKey,
}

tea_text : Str, TeaTextProps(msg) -> TeaUi.View(msg)
tea_text = |value, cfg| {
	has_layout = cfg.layout != default_prim_layout
	has_style = cfg.style != default_prim_text_paint
	has_a11y = cfg.a11y != default_prim_a11y
	cap = (if (has_layout) 2 else 0) + (if (has_style) 4 else 0) + (if (has_a11y) 2 else 0) + cfg.extra_attrs.len()
	var $out = List.with_capacity(cap)
	if has_layout {
		$out = Primitive.append_static_layout_attrs_with($out, cfg.layout, attr)
	}
	if has_style {
		$out = Primitive.append_static_text_paint_attrs_with($out, cfg.style, attr)
	}
	if has_a11y {
		$out = Primitive.append_static_a11y_attrs_with($out, cfg.a11y, attr)
	}
	attrs = append_attrs($out, cfg.extra_attrs)
	TeaRuntime.elem({
		tag: "prim-text",
		key: cfg.key,
		attrs,
		props: [],
		listeners: cfg.listeners,
		focus_name: Unnamed,
		children: [TeaRuntime.text(value)],
	})
}

TeaShapeProps(msg) := {
	layout : Primitive.Layout ?? {},
	shape : Primitive.ShapePaint,
	a11y : Primitive.A11y ?? {},
	extra_attrs : List(TeaRuntime.Attr) ?? [],
	listeners : List(TeaRuntime.Listener(msg)) ?? [],
	key : [NoKey, Key(Str)] ?? NoKey,
}

tea_shape : TeaShapeProps(msg) -> TeaUi.View(msg)
tea_shape = |cfg| {
	has_layout = cfg.layout != default_prim_layout
	has_a11y = cfg.a11y != default_prim_a11y
	cap = (if (has_layout) 2 else 0) + 4 + (if (has_a11y) 2 else 0) + cfg.extra_attrs.len()
	var $out = List.with_capacity(cap)
	if has_layout {
		$out = Primitive.append_static_layout_attrs_with($out, cfg.layout, attr)
	}
	$out = Primitive.append_static_shape_paint_attrs_with($out, cfg.shape, attr)
	if has_a11y {
		$out = Primitive.append_static_a11y_attrs_with($out, cfg.a11y, attr)
	}
	attrs = append_attrs($out, cfg.extra_attrs)
	TeaRuntime.elem({
		tag: "prim-shape",
		key: cfg.key,
		attrs,
		props: [],
		listeners: cfg.listeners,
		focus_name: Unnamed,
		children: [],
	})
}

TeaScrollProps(msg) := {
	axis : Primitive.ScrollAxis ?? Y,
	layout : Primitive.Layout ?? {},
	paint : Primitive.Paint ?? {},
	a11y : Primitive.A11y ?? {},
	extra_attrs : List(TeaRuntime.Attr) ?? [],
	listeners : List(TeaRuntime.Listener(msg)) ?? [],
	focus_name : TeaRuntime.FocusName ?? Unnamed,
	key : [NoKey, Key(Str)] ?? NoKey,
}

tea_scroll : TeaScrollProps(msg), List(TeaUi.View(msg)) -> TeaUi.View(msg)
tea_scroll = |cfg, children| {
	has_axis = cfg.axis != Y
	has_layout = cfg.layout != default_prim_layout
	has_paint = cfg.paint != default_prim_paint
	has_a11y = cfg.a11y != default_prim_a11y
	cap = (if (has_axis) 1 else 0) + (if (has_layout) 4 else 0) + (if (has_paint) 4 else 0) + (if (has_a11y) 2 else 0) + cfg.extra_attrs.len()
	var $attrs = List.with_capacity(cap)
	if has_axis {
		$attrs = $attrs.append(attr("scroll-axis", Primitive.encode_scroll_axis(cfg.axis)))
	}
	if has_layout {
		$attrs = Primitive.append_static_layout_attrs_with($attrs, cfg.layout, attr)
	}
	if has_paint {
		$attrs = Primitive.append_static_paint_attrs_with($attrs, cfg.paint, attr)
	}
	if has_a11y {
		$attrs = Primitive.append_static_a11y_attrs_with($attrs, cfg.a11y, attr)
	}
	$attrs = append_attrs($attrs, cfg.extra_attrs)
	TeaRuntime.elem({
		tag: "prim-scroll",
		key: cfg.key,
		attrs: $attrs,
		props: [],
		listeners: cfg.listeners,
		focus_name: cfg.focus_name,
		children,
	})
}

TeaTextEditProps(msg) := {
	value : Str,
	placeholder : Str ?? "",
	input_mode : Primitive.TextEditMode ?? Plain,
	multiline : Bool ?? Bool.False,
	read_only : Bool ?? Bool.False,
	max_length : Primitive.MaxLength ?? Unlimited,
	enabled : Bool ?? Bool.True,
	layout : Primitive.Layout ?? {},
	style : Primitive.TextEditStyle ?? {},
	a11y : Primitive.A11y ?? {},
	extra_attrs : List(TeaRuntime.Attr) ?? [],
	listeners : List(TeaRuntime.Listener(msg)) ?? [],
	focus_name : TeaRuntime.FocusName ?? Unnamed,
	key : [NoKey, Key(Str)] ?? NoKey,
}

tea_text_edit : TeaTextEditProps(msg) -> TeaUi.View(msg)
tea_text_edit = |cfg| {
	effective_a11y = if cfg.read_only {
		{ ..cfg.a11y, read_only: Bool.True }
	} else {
		cfg.a11y
	}
	var $attrs = List.with_capacity(14 + cfg.extra_attrs.len())
	if cfg.read_only {
		$attrs = $attrs.append(attr("edit-read-only", "true"))
	}
	$attrs = $attrs.append(attr("value", cfg.value))
	if !cfg.placeholder.is_empty() {
		$attrs = $attrs.append(attr("placeholder", cfg.placeholder))
	}
	if cfg.input_mode != Plain {
		$attrs = $attrs.append(attr("input-mode", "password"))
	}
	if cfg.multiline {
		$attrs = $attrs.append(attr("multiline", "true"))
	}
	match cfg.max_length {
		Unlimited => {}
		MaxChars(limit) => {
			$attrs = $attrs.append(attr("max-length", limit.to_str()))
		}
	}
	$attrs = $attrs.append(attr("enabled", UiAttrs.bool_word(cfg.enabled)))
	$attrs = $attrs
		|> Primitive.append_static_text_edit_style_attrs_with(cfg.style, attr)
		|> Primitive.append_static_layout_attrs_with(cfg.layout, attr)
		|> Primitive.append_static_a11y_attrs_with(effective_a11y, attr)
		|> append_attrs(cfg.extra_attrs)
	TeaRuntime.elem({
		tag: "prim-text-edit",
		key: cfg.key,
		attrs: $attrs,
		props: [],
		listeners: cfg.listeners,
		focus_name: cfg.focus_name,
		children: [],
	})
}

tea_overlay_empty : () -> TeaUi.View(msg)
tea_overlay_empty = || tea_box({ layout: Primitive.Layout.{ pos: Absolute, w: Px(0.0), h: Px(0.0) } }, [])

ui_graphic_description : TeaUi.GraphicDescription -> [Decorative, Described({ label : Str, details : Str })]
ui_graphic_description = |desc| match desc {
	Decorative => Decorative
	Described(d) => Described({
		label: d.label,
		details: match d.details {
			NoDetails => ""
			Details(s) => s
		},
	})
}

add_tap_listener : List(TeaRuntime.Listener(msg)), Str, [Ignored, Handled(msg)] -> List(TeaRuntime.Listener(msg))
add_tap_listener = |listeners, event, choice| match choice {
	Ignored => listeners
	Handled(m) => listeners.append({ event, kind: 1, policies: 0, handler: Tap(m) })
}

add_click_listener : List(TeaRuntime.Listener(msg)), Str, [Ignored, Handled(Look.Click -> msg)] -> List(TeaRuntime.Listener(msg))
add_click_listener = |listeners, event, choice| match choice {
	Ignored => listeners
	Handled(fn) => listeners.append({ event, kind: 10, policies: 0, handler: Click(fn) })
}

add_copy_result_listener : List(TeaRuntime.Listener(msg)), [Ignored, Handled(Look.CopyResult -> msg)] -> List(TeaRuntime.Listener(msg))
add_copy_result_listener = |listeners, choice| match choice {
	Ignored => listeners
	Handled(fn) => listeners.append({ event: "host-copy-result", kind: 1, policies: 0, handler: Text(|raw| fn(Look.decode_copy_result(raw))) })
}

add_selection_listener : List(TeaRuntime.Listener(msg)), Str, [Ignored, Handled(Look.WinSelection -> msg)] -> List(TeaRuntime.Listener(msg))
add_selection_listener = |listeners, event, choice| match choice {
	Ignored => listeners
	Handled(fn) => listeners.append({ event, kind: 1, policies: 0, handler: Text(|raw| fn(if (raw.is_empty()) NoSelection else Selected(raw))) })
}

add_files_listener : List(TeaRuntime.Listener(msg)), Str, [Ignored, Handled(FileInternal.Received -> msg)] -> List(TeaRuntime.Listener(msg))
add_files_listener = |listeners, event, choice| match choice {
	Ignored => listeners
	Handled(fn) => listeners.append({ event, kind: FileInternal.event_kind, policies: 0, handler: Files(fn) })
}

tea_button_view : Str, [Press([Ignored, Handled(Look.Click -> msg)]), HostCopy({ text : Str, on_result : [Ignored, Handled(Look.CopyResult -> msg)] }), HostCopyHtml({ html : Str, text : Str, on_result : [Ignored, Handled(Look.CopyResult -> msg)] }), HostAction], Bool, [Standard, WindowDefault], Look.CommandIcon, Look.ButtonEmphasis, Str, Str, List(TeaRuntime.Attr) -> TeaUi.View(msg)
tea_button_view = |title, action, enabled, enter_action, icon, emphasis, tooltip, spec_kind, extra_attrs|
	tea_button_view_with(title, action, enabled, enter_action, icon, emphasis, tooltip, spec_kind, extra_attrs, [])

tea_button_view_with : Str, [Press([Ignored, Handled(Look.Click -> msg)]), HostCopy({ text : Str, on_result : [Ignored, Handled(Look.CopyResult -> msg)] }), HostCopyHtml({ html : Str, text : Str, on_result : [Ignored, Handled(Look.CopyResult -> msg)] }), HostAction], Bool, [Standard, WindowDefault], Look.CommandIcon, Look.ButtonEmphasis, Str, Str, List(TeaRuntime.Attr), List(TeaRuntime.Listener(msg)) -> TeaUi.View(msg)
tea_button_view_with = |title, action, enabled, enter_action, icon, emphasis, tooltip, spec_kind, extra_attrs, extra_listeners| {
	recipe = UiAttrs.button_recipe(emphasis, enter_action)
	glyph_text = match icon {
		IconGlyph(glyph) => UiAttrs.glyph_to_str(glyph)
		_ => ""
	}
	has_glyph = !glyph_text.is_empty()
	has_title = !title.is_empty()
	(action_attrs, action_listeners) = match action {
		Press(on_press) => ([], [] |> add_click_listener("click", on_press))
		HostCopy({ text, on_result }) => (
			[attr("host-copy", text)],
			[] |> add_copy_result_listener(on_result),
		)
		HostCopyHtml({ html, text, on_result }) => (
			[attr("host-copy-html", html), attr("host-copy-html-text", text)],
			[] |> add_copy_result_listener(on_result),
		)
		HostAction => ([], [])
	}
	a11y_name = if (title.is_empty()) tooltip else title
	var $extra = [
		attr("spec-kind", spec_kind),
		attr("layout-pad", UiAttrs.button_pad_str(has_glyph, has_title)),
		attr("capture-pointer", "on-press"),
		attr("cursor", if (enabled) "pointer" else "default"),
	]
		|> UiAttrs.add_if(attr, has_glyph and has_title, "layout-gap", "@space.gap")
		|> UiAttrs.add_if(attr, has_glyph and !has_title, "layout-min-w", "@size.control-h")
		|> UiAttrs.add_if(attr, enabled, "focusable", "true")
		|> UiAttrs.add_non_empty(attr, "a11y-name", a11y_name)
		|> UiAttrs.add_non_empty(attr, "a11y-description", tooltip)
		|> UiAttrs.add_non_empty(attr, "tooltip", tooltip)
		|> UiAttrs.add_if(attr, !enabled, "a11y-disabled", "true")
		|> UiAttrs.add_if(attr, enabled, "a11y-actions", "click,focus")
		|> UiAttrs.add_if(attr, enter_action == WindowDefault, "window-default", "true")
	match icon {
		IconAsset(asset_path) if !asset_path.is_empty() => {
			$extra = $extra.append(attr("command-icon", asset_path))
		}
		_ => {}
	}
	$extra = $extra |> append_attrs(action_attrs) |> append_attrs(extra_attrs)
	var $kids = []
	if has_glyph {
		$kids = $kids.append(
			tea_text(
				glyph_text,
				{
					layout: Primitive.Layout.{ shrink: 0.0 },
					style: UiAttrs.button_glyph_text_paint(recipe),
				},
			),
		)
	}
	if has_title {
		$kids = $kids.append(
			tea_text(
				title,
				{
					layout: Primitive.Layout.{ shrink: 0.0 },
					style: UiAttrs.button_label_text_paint(recipe),
				},
			),
		)
	}
	tea_box(
		{
			layout: UiAttrs.button_layout,
			paint: recipe.paint,
			a11y: Primitive.A11y.{ role: Role(Button) },
			extra_attrs: $extra,
			listeners: action_listeners.concat(extra_listeners),
		},
		$kids,
	)
}

tea_toolbar_button_view : { key : Str, title : Str, on_press : [Ignored, Handled(Look.Click -> msg)], enabled : Bool, icon : Look.CommandIcon, tooltip : Str } -> TeaUi.View(msg)
tea_toolbar_button_view = |btn| {
	recipe = UiAttrs.button_recipe(Subtle, Standard)
	glyph_text = match btn.icon {
		IconGlyph(glyph) => UiAttrs.glyph_to_str(glyph)
		_ => ""
	}
	has_glyph = !glyph_text.is_empty()
	has_title = !btn.title.is_empty()
	a11y_name = if (btn.title.is_empty()) btn.tooltip else btn.title
	var $extra = [
		attr("spec-kind", "toolbar-button"),
		attr("command-key", btn.key),
		attr("layout-pad", UiAttrs.button_pad_str(has_glyph, has_title)),
		attr("capture-pointer", "on-press"),
		attr("cursor", if (btn.enabled) "pointer" else "default"),
	]
		|> UiAttrs.add_if(attr, has_glyph and has_title, "layout-gap", "@space.gap")
		|> UiAttrs.add_if(attr, has_glyph and !has_title, "layout-min-w", "@size.control-h")
		|> UiAttrs.add_if(attr, btn.enabled, "focusable", "true")
		|> UiAttrs.add_non_empty(attr, "a11y-name", a11y_name)
		|> UiAttrs.add_non_empty(attr, "a11y-description", btn.tooltip)
		|> UiAttrs.add_non_empty(attr, "tooltip", btn.tooltip)
		|> UiAttrs.add_if(attr, !btn.enabled, "a11y-disabled", "true")
		|> UiAttrs.add_if(attr, btn.enabled, "a11y-actions", "click,focus")
	match btn.icon {
		IconAsset(asset_path) if !asset_path.is_empty() => {
			$extra = $extra.append(attr("command-icon", asset_path))
		}
		_ => {}
	}
	var $kids = []
	if has_glyph {
		$kids = $kids.append(
			tea_text(
				glyph_text,
				{
					layout: Primitive.Layout.{ shrink: 0.0 },
					style: UiAttrs.button_glyph_text_paint(recipe),
				},
			),
		)
	}
	if has_title {
		$kids = $kids.append(
			tea_text(
				btn.title,
				{
					layout: Primitive.Layout.{ shrink: 0.0 },
					style: UiAttrs.button_label_text_paint(recipe),
				},
			),
		)
	}
	tea_box(
		{
			key: Key(btn.key),
			layout: UiAttrs.button_layout,
			paint: UiAttrs.toolbar_button_paint,
			a11y: Primitive.A11y.{ role: Role(Button) },
			extra_attrs: $extra,
			listeners: [] |> add_click_listener("click", btn.on_press),
		},
		$kids,
	)
}

tea_link_view : Str, [Ignored, Handled(Look.Click -> msg)], Bool, Str -> TeaUi.View(msg)
tea_link_view = |label, on_press, enabled, tooltip|
	tea_box(
		{
			layout: UiAttrs.link_layout,
			paint: UiAttrs.link_paint,
			a11y: Primitive.A11y.{ role: Role(Link) },
			extra_attrs: [
				attr("spec-kind", "link"),
				attr("capture-pointer", "on-press"),
				attr("cursor", if (enabled) "pointer" else "default"),
			]
				|> UiAttrs.add_if(attr, enabled, "focusable", "true")
				|> UiAttrs.add_non_empty(attr, "a11y-name", label)
				|> UiAttrs.add_non_empty(attr, "a11y-description", tooltip)
				|> UiAttrs.add_non_empty(attr, "tooltip", tooltip)
				|> UiAttrs.add_if(attr, !enabled, "a11y-disabled", "true")
				|> UiAttrs.add_if(attr, enabled, "a11y-actions", "click,focus"),
			listeners: [] |> add_click_listener("click", on_press),
		},
		[
			tea_text(
				label,
				{
					layout: Primitive.Layout.{ shrink: 0.0 },
					style: UiAttrs.link_text_paint,
				},
			),
		],
	)

tea_badge_view : Str, Look.SemanticTone -> TeaUi.View(msg)
tea_badge_view = |label, tone|
	tea_box(
		{
			layout: UiAttrs.badge_layout,
			paint: UiAttrs.badge_paint(tone),
			extra_attrs: [attr("spec-kind", "badge")] |> UiAttrs.add_non_empty(attr, "a11y-name", label),
		},
		[
			tea_text(label, { style: UiAttrs.badge_text_paint(tone) }),
		],
	)

tea_checkbox_view : Str, Look.CheckState, [Ignored, Handled(Bool -> msg)], Bool -> TeaUi.View(msg)
tea_checkbox_view = |title, state, on_change, enabled| {
	checked_or_mixed = state != Unchecked
	glyph_path = UiAttrs.checkbox_glyph_path(state)
	check_box = tea_box(
		{
			layout: UiAttrs.checkbox_box_layout,
			paint: UiAttrs.checkbox_box_paint(checked_or_mixed),
			extra_attrs: [attr("state-inherit", "parent")],
		},
		if glyph_path.is_empty() {
			[]
		} else {
			[
				tea_shape({
					layout: Primitive.Layout.{ w: Px(12.0), h: Px(12.0) },
					shape: Primitive.ShapePaint.{
						kind: Path(glyph_path),
						stroke_token: if (enabled) "@checkbox.checked.fg" else "@text.on-accent.disabled",
						stroke_width: 1.6,
					},
				}),
			]
		},
	)
	next_val = UiAttrs.next_check_value(state)
	listeners = match on_change {
		Ignored => []
		Handled(fn) => [
			{
				event: "click",
				kind: 1,
				policies: 0,
				handler: Filter(|_| if (enabled) Ok(fn(next_val)) else Err(Ignore)),
			},
		]
	}
	tea_box(
		{
			layout: UiAttrs.checkbox_root_layout,
			paint: UiAttrs.checkbox_root_paint,
			a11y: Primitive.A11y.{ role: Role(CheckBox) },
			extra_attrs: [
				attr("spec-kind", "checkbox"),
				attr("capture-pointer", "on-press"),
				attr("cursor", if (enabled) "pointer" else "default"),
				attr(
					"a11y-checked",
					match state {
						Checked => "true"
						Unchecked => "false"
						Mixed => "mixed"
					},
				),
			]
				|> UiAttrs.add_if(attr, enabled, "focusable", "true")
				|> UiAttrs.add_non_empty(attr, "a11y-name", title)
				|> UiAttrs.add_if(attr, !enabled, "a11y-disabled", "true")
				|> UiAttrs.add_if(attr, enabled, "a11y-actions", "click,focus"),
			listeners,
		},
		[
			check_box,
			tea_text(
				title,
				{
					layout: Primitive.Layout.{ shrink: 1.0, min_w: Px(0.0) },
					style: UiAttrs.control_label_text_paint,
				},
			),
		],
	)
}

tea_adornment_inline : TeaUi.TextAdornment, Bool -> Try(TeaUi.View(msg), [Empty])
tea_adornment_inline = |adornment, is_leading| match adornment {
	NoAdornment => Err(Empty)
	TextAffix(text) =>
		if text.is_empty() {
			Err(Empty)
		} else {
			Ok(
				tea_text(
					text,
					{
						layout: UiAttrs.adornment_affix_layout(is_leading),
						style: UiAttrs.adornment_text_paint,
						a11y: Primitive.A11y.{ hidden: Bool.True },
					},
				),
			)
		}
	IconAdornment(ic) => match ic {
		NoIcon => Err(Empty)
		IconGlyph(glyph) =>
			Ok(
				tea_text(
					UiAttrs.glyph_to_str(glyph),
					{
						layout: UiAttrs.adornment_affix_layout(is_leading),
						style: UiAttrs.adornment_glyph_paint,
						a11y: Primitive.A11y.{ hidden: Bool.True },
					},
				),
			)
		IconAsset(asset_path) =>
			if asset_path.is_empty() {
				Err(Empty)
			} else {
				Ok(
					tea_box(
						{
							layout: UiAttrs.adornment_affix_layout(is_leading),
							extra_attrs: [attr("command-icon", asset_path)],
						},
						[],
					),
				)
			}
	}
}

tea_feedback_text : Str, Look.Feedback, Str, Bool -> TeaUi.View(msg)
tea_feedback_text = |label, feedback, a11y_id, grow| {
	announce_in = FluentControls.validation_announcement_input(label, feedback)
	announce_str = FluentLayout.encode_a11y_announce(
		FluentLayout.step_announcement_tracker(FluentLayout.initial_announcement_tracker, announce_in).current,
	)
	layout =
		if grow {
			UiAttrs.feedback_layout
		} else {
			Primitive.Layout.{ layout_margin: Primitive.Edges.{ top: 4.0, right: 0.0, bottom: 0.0, left: 0.0 } }
		}
	tea_text(
		UiAttrs.feedback_message(feedback),
		{
			layout,
			style: UiAttrs.feedback_text_paint(feedback),
			a11y: Primitive.A11y.{
				id: a11y_id,
				role: Role(UiAttrs.feedback_a11y_role(feedback)),
				live: UiAttrs.feedback_a11y_live(feedback),
			},
			extra_attrs: [] |> UiAttrs.add_non_empty(attr, "a11y-announce", announce_str),
		},
	)
}

tea_range_slider_view : {
	label : Str,
	low_frac : F64,
	high_frac : F64,
	low_now : Str,
	high_now : Str,
	low_text : Str,
	high_text : Str,
	min_text : Str,
	max_text : Str,
	step_f64 : F64,
	bins : List(U32),
	ticks : TeaUi.TickPlacement,
	tick_path : Str,
	enabled : Bool,
	reference : Str,
	on_live : [Ignored, Handled(F64 -> msg)],
	on_commit : [Ignored, Handled(F64 -> msg)],
	on_thumb_key : [Ignored, Handled((UiAttrs.SliderThumb, Primitive.KeyEvent -> Try(msg, [Ignored])))],
	on_thumb_a11y : [Ignored, Handled((UiAttrs.SliderThumb, Primitive.A11yActionEvent -> Try(msg, [Ignored])))],
} -> TeaUi.View(msg)
tea_range_slider_view = |cfg| {
	low_pct = (cfg.low_frac * 100.0).max(0.0).min(100.0)
	high_pct = (cfg.high_frac * 100.0).max(low_pct).min(100.0)
	active_w_pct = (high_pct - low_pct).max(0.0)
	dot_scale = if (cfg.enabled) "0.86" else "1.167"
	make_thumb = |thumb, pct, val_now, val_min, val_max, val_text| {
		prefix = match thumb {
			LowThumb => "Minimum"
			HighThumb => "Maximum"
		}
		thumb_name = if (cfg.label.is_empty()) prefix else "${prefix} ${cfg.label}"
		var $thumb_listeners = [
			{ event: "focus-change", kind: 1, policies: 0, handler: Filter(|_| Err(Ignore)) },
		]
		match cfg.on_thumb_key {
			Ignored => {}
			Handled(fn) => {
				$thumb_listeners = $thumb_listeners.append({
					event: "key-down",
					kind: 1,
					policies: 0,
					handler: Filter(
						|raw| {
							if !cfg.enabled {
								return Err(Ignore)
							}
							match Primitive.decode_key(raw) {
								Ok(key_ev) => match fn(thumb, key_ev) {
									Ok(m) => Ok(m)
									Err(_) => Err(Ignore)
								}
								Err(_) => Err(Ignore)
							}
						},
					),
				})
			}
		}
		match cfg.on_thumb_a11y {
			Ignored => {}
			Handled(fn) => {
				$thumb_listeners = $thumb_listeners.append({
					event: "a11y-action",
					kind: 1,
					policies: 0,
					handler: Filter(
						|raw| {
							if !cfg.enabled {
								return Err(Ignore)
							}
							match Primitive.decode_a11y_action(raw) {
								Ok(act) => match fn(thumb, act) {
									Ok(m) => Ok(m)
									Err(_) => Err(Ignore)
								}
								Err(_) => Err(Ignore)
							}
						},
					),
				})
			}
		}
		inner_dot = tea_shape({
			layout: Primitive.Layout.{ w: Px(12.0), h: Px(12.0) },
			shape: UiAttrs.slider_thumb_dot_paint,
			extra_attrs: [
				attr("state-inherit", "parent"),
				attr("scale", dot_scale),
			],
		})
		tea_box(
			{
				layout: UiAttrs.slider_thumb_layout,
				paint: UiAttrs.slider_thumb_paint,
				a11y: Primitive.A11y.{
					role: Role(Slider),
					value_step: Val(cfg.step_f64),
				},
				extra_attrs: [
					attr("layout-inset", "0,,,${pct.to_str()}%"),
					attr("cursor", if (cfg.enabled) "ew-resize" else "default"),
					attr("a11y-name", thumb_name),
					attr("a11y-value-now", val_now),
					attr("a11y-value-min", val_min),
					attr("a11y-value-max", val_max),
					attr("a11y-value-text", val_text),
				]
					|> UiAttrs.add_if(attr, cfg.enabled, "focusable", "true")
					|> UiAttrs.add_if(attr, !cfg.enabled, "a11y-disabled", "true")
					|> UiAttrs.add_if(attr, cfg.enabled, "a11y-actions", "focus,set-value,increment,decrement"),
				listeners: $thumb_listeners,
			},
			[inner_dot],
		)
	}
	var $track_listeners = []
	match cfg.on_live {
		Ignored => {}
		Handled(fn) => {
			$track_listeners = $track_listeners
				.append({
					event: "pointer-down",
					kind: 1,
					policies: 0,
					handler: Filter(
						|raw| {
							if !cfg.enabled {
								return Err(Ignore)
							}
							match Primitive.decode_pointer(raw) {
								Ok(ptr) if ptr.button == 0 => Ok(fn(ptr.x_frac))
								_ => Err(Ignore)
							}
						},
					),
				})
				.append({
					event: "pointer-move",
					kind: 1,
					policies: 0,
					handler: Filter(
						|raw| {
							if !cfg.enabled {
								return Err(Ignore)
							}
							match Primitive.decode_pointer(raw) {
								Ok(ptr) if ptr.button == 0 => Ok(fn(ptr.x_frac))
								_ => Err(Ignore)
							}
						},
					),
				})
		}
	}
	match cfg.on_commit {
		Ignored => {}
		Handled(fn) => {
			$track_listeners = $track_listeners.append({
				event: "pointer-up",
				kind: 1,
				policies: 0,
				handler: Filter(
					|raw| {
						if !cfg.enabled {
							return Err(Ignore)
						}
						match Primitive.decode_pointer(raw) {
							Ok(ptr) if ptr.button == 0 => Ok(fn(ptr.x_frac))
							_ => Err(Ignore)
						}
					},
				),
			})
		}
	}
	var $track_kids = [
		tea_box(
			{
				layout: UiAttrs.slider_rail_layout,
				paint: UiAttrs.slider_rail_paint,
				extra_attrs: [attr("state-inherit", "parent")],
			},
			[],
		),
	]
	if cfg.ticks != NoTicks and !cfg.tick_path.is_empty() {
		tick_row = |top_dip, token| tea_shape({
			layout: Primitive.Layout.{
				pos: Absolute,
				inset: Primitive.Insets.{ top: Px(top_dip), right: Px(9.0), left: Px(9.0) },
				h: Px(4.0),
			},
			shape: Primitive.ShapePaint.{
				kind: Path(cfg.tick_path),
				stroke_token: token,
				stroke_width: 1.0,
			},
			a11y: Primitive.A11y.{ hidden: Bool.True },
			extra_attrs: [attr("pick", "none")],
		})
		match cfg.ticks {
			NoTicks => {}
			TopLeft => {
				$track_kids = $track_kids.append(tick_row(6.0, "@control.strong.default"))
			}
			BottomRight => {
				$track_kids = $track_kids.append(tick_row(22.0, "@control.strong.default"))
			}
			Inline => {
				$track_kids = $track_kids.append(tick_row(14.0, "@field.focused.fill"))
			}
			Outside => {
				$track_kids = $track_kids.append(
					tea_box(
						{
							layout: Primitive.Layout.{ pos: Absolute, inset: Primitive.Insets.{ top: Px(0.0), right: Px(0.0), bottom: Px(0.0), left: Px(0.0) } },
							a11y: Primitive.A11y.{ hidden: Bool.True },
						},
						[tick_row(6.0, "@control.strong.default"), tick_row(22.0, "@control.strong.default")],
					),
				)
			}
		}
	}
	$track_kids = $track_kids.append(
		tea_box(
			{
				layout: UiAttrs.slider_travel_layout,
				extra_attrs: [attr("state-inherit", "parent")],
			},
			[
				tea_box(
					{
						layout: Primitive.Layout.{ pos: Absolute, h: Px(4.0) },
						paint: { ..UiAttrs.slider_fill_paint, radius: 0.0 },
						extra_attrs: [
							attr("state-inherit", "parent"),
							attr("layout-inset", "14,,,${low_pct.to_str()}%"),
							attr("layout-w", "${active_w_pct.to_str()}%"),
						],
					},
					[],
				),
				make_thumb(LowThumb, low_pct, cfg.low_now, cfg.min_text, cfg.high_now, cfg.low_text),
				make_thumb(HighThumb, high_pct, cfg.high_now, cfg.low_now, cfg.max_text, cfg.high_text),
			],
		),
	)
	track = tea_box(
		{
			layout: UiAttrs.slider_track_layout,
			extra_attrs: [
				attr("capture-pointer", "on-press"),
				attr("state-inherit", "parent"),
				attr("cursor", if (cfg.enabled) "pointer" else "default"),
			],
			listeners: $track_listeners,
		},
		$track_kids,
	)
	var $kids = []
	if !cfg.label.is_empty() {
		$kids = $kids.append(
			tea_text(
				cfg.label,
				{
					layout: UiAttrs.field_label_layout,
					style: UiAttrs.control_label_text_paint,
				},
			),
		)
	}
	if !cfg.bins.is_empty() {
		count = cfg.bins.len()
		max_bin = cfg.bins.fold(0.U32, U32.max).to_f32()
		active_tok = if (cfg.enabled) "@slider.fill" else "@slider.disabled.fill"
		muted_tok = "@slider.disabled.track"
		var $bars = List.with_capacity(count)
		var $idx = 0.U64
		for bin in cfg.bins {
			pct = if (bin == 0 or max_bin <= 0.0) 0.0 else (bin.to_f32() / max_bin * 100.0).max(8.0)
			center = ($idx.to_f64() + 0.5) / count.to_f64()
			in_range = center >= cfg.low_frac and center <= cfg.high_frac
			$bars = $bars.append(
				tea_box(
					{
						layout: Primitive.Layout.{ grow: 1.0, shrink: 1.0 },
						paint: Primitive.Paint.{ fill_token: if (in_range) active_tok else muted_tok, radius: 2.0 },
						extra_attrs: [attr("layout-h", "${pct.to_str()}%")],
					},
					[],
				),
			)
			$idx = $idx + 1
		}
		$kids = $kids.append(
			tea_box(
				{
					layout: Primitive.Layout.{
						dir: Row,
						gap: 2.0,
						align: End,
						layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 4.0, left: 0.0 },
						w: Pct(100.0),
						h: Px(44.0),
					},
					a11y: Primitive.A11y.{ hidden: Bool.True },
				},
				$bars,
			),
		)
	}
	$kids = $kids.append(track)
	tea_box(
		{
			layout: Primitive.Layout.{ dir: Column, w: Pct(100.0) },
			a11y: Primitive.A11y.{ role: Role(Group) },
			extra_attrs: [attr("spec-kind", "range-slider")]
				|> UiAttrs.add_non_empty(attr, "a11y-name", cfg.label)
				|> UiAttrs.add_if(attr, !cfg.enabled, "a11y-disabled", "true"),
			focus_name: if (cfg.reference.is_empty()) Unnamed else Named(cfg.reference),
		},
		$kids,
	)
}

tea_column_header_bar : List(Look.WinColumn), Str, F32, Look.ColumnSort, [Ignore, Handle(Str -> msg)], Bool -> TeaRuntime.VNode(msg)
tea_column_header_bar = |columns, tracks, total_min_w, sort, on_sort, _enabled| {
	var $cells = List.with_capacity(columns.len())
	var $idx = 0.U64
	for col in columns {
		col_key = col.key
		col_idx = $idx
		(cell_attrs, cell_listeners) = match on_sort {
			Ignore => ([], [])
			Handle(fn) => (
				[attr("cursor", "pointer"), attr("hover-fill", "@grid.header.hover"), attr("pressed-fill", "@grid.header.pressed")],
				[{ event: "click", kind: 10, policies: 0, handler: Click(|_| fn(col_key)) }],
			)
		}
		a11y_sort = match sort {
			Ascending(k) if k == col_key => "ascending"
			Descending(k) if k == col_key => "descending"
			_ => "none"
		}
		glyph = FluentCollections.header_sort_glyph(col_key, sort)
		align_str = UiAttrs.cell_align_word(col.align)
		num_str = UiAttrs.cell_numerals_word(col.numerals)
		var $cell_kids = [
			tea_text(
				col.heading,
				{
					extra_attrs: [
						attr("text-style", "caption-strong"),
						attr("color", "@grid.header.text"),
						attr("text-align", align_str),
						attr("text-numerals", num_str),
						attr("text-wrap", "ellipsis"),
						attr(if (col.align == Start) "layout-grow" else "layout-shrink", "1"),
						attr("layout-min-w", "0"),
					],
				},
			),
		]
		if !glyph.is_empty() {
			$cell_kids = $cell_kids.append(
				tea_box(
					{ extra_attrs: [attr("layout-pad", "0,0,0,4"), attr("layout-shrink", "0")] },
					[
						tea_text(
							glyph,
							{
								extra_attrs: [
									attr("font-family", "Segoe Fluent Icons"),
									attr("font-size", "10"),
									attr("color", "@grid.header.text"),
									attr("a11y-hidden", "true"),
								],
							},
						),
					],
				),
			)
		}
		$cells = $cells.append(
			tea_box(
				{
					key: Key(col_key),
					extra_attrs: [
						attr("spec-kind", "collection-column-header"),
						attr("spec-col-key", col_key),
						attr("layout-dir", "row"),
						attr("layout-align", "center"),
						attr("layout-justify", align_str),
						attr("layout-pad", UiAttrs.collection_header_pad(col_idx, columns.len())),
						attr("layout-h", "100%"),
						attr("layout-min-w", "0"),
						attr("clip", "true"),
						attr("fill", "@grid.header.bg"),
						attr("a11y-role", "column-header"),
						attr("a11y-name", col.heading),
						attr("a11y-col-index", col_idx.to_str()),
						attr("a11y-sort", a11y_sort),
					].concat(cell_attrs),
					listeners: cell_listeners,
				},
				$cell_kids,
			),
		)
		$idx = $idx + 1
	}
	tea_box(
		{
			extra_attrs: [
				attr("layout-display", "grid"),
				attr("layout-grid-tracks", tracks),
				attr("layout-h", UiAttrs.collection_header_height.to_str()),
				attr("layout-w", "100%"),
				attr("layout-min-w", total_min_w.to_str()),
				attr("layout-sticky", "top"),
				attr("fill", "@grid.header.bg"),
				attr("border-color", "@grid.line"),
				attr("border-width", "0,0,1,0"),
				attr("a11y-role", "header"),
			],
		},
		$cells,
	)
}

tea_render_styled_cell : FluentCollections.ListCell, [Start, Center, End], [Proportional, Tabular], FluentCollections.CellFont -> TeaRuntime.VNode(msg)
tea_render_styled_cell = |cell, align, numerals, font| {
	align_str = UiAttrs.cell_align_word(align)
	num_str = UiAttrs.cell_numerals_word(numerals)
	f = match font {
		Default => Default
		Monospace => Monospace
		PackagedFont(pf) => PackagedFont({ asset: pf.asset, family: pf.family, face: pf.face, size_scale_pct: pf.size_scale_pct })
	}
	tea_box(
		{
			extra_attrs: [
				attr("layout-dir", "row"),
				attr("layout-align", "center"),
				attr("layout-justify", align_str),
				attr("layout-grow", "1"),
				attr("layout-min-w", "0"),
			],
		},
		[
			tea_box(
				{
					extra_attrs: [
						attr("fill", UiAttrs.cell_pill_fill_token(cell.tone, cell.presentation)),
						attr("layout-pad", if (cell.presentation == Pill) "2,8" else "0"),
						attr("radius", if (cell.presentation == Pill) "10" else "0"),
						attr("layout-min-w", "0"),
					],
				},
				[
					tea_text(
						cell.text,
						{
							extra_attrs: UiAttrs.cell_font_attrs_with([], attr, f).concat([
								attr("color", UiAttrs.semantic_text_token(cell.tone)),
								attr("text-align", align_str),
								attr("text-numerals", num_str),
								attr("text-wrap", "ellipsis"),
								attr("layout-min-w", "0"),
							]),
						},
					),
				],
			),
		],
	)
}

tea_optional_icon : Str, Str -> Try(TeaRuntime.VNode(msg), [Empty])
tea_optional_icon = |icon, margin_str| {
	margin_attrs = if (margin_str.is_empty()) [] else [attr("layout-margin", margin_str)]
	if icon.is_empty() {
		Err(Empty)
	} else if icon.starts_with("glyph:") {
		Ok(
			tea_text(
				icon.drop_prefix("glyph:"),
				{
					extra_attrs: [
						attr("font-family", "Segoe Fluent Icons"),
						attr("font-size", "14"),
						attr("color", "@text.secondary"),
						attr("a11y-hidden", "true"),
					].concat(margin_attrs),
				},
			),
		)
	} else {
		Ok(
			TeaRuntime.elem({
				tag: "prim-image",
				key: NoKey,
				attrs: [attr("src", icon), attr("layout-w", "16"), attr("layout-h", "16"), attr("layout-shrink", "0"), attr("a11y-hidden", "true")].concat(margin_attrs),
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: [],
			}),
		)
	}
}

tea_resolve_cell_font : [Inherit, Default, Monospace, PackagedFont(Look.WinPackagedFontProps)], FluentCollections.CellFont -> FluentCollections.CellFont
tea_resolve_cell_font = |col_font, table_font| match col_font {
	Inherit => table_font
	Default => Default
	Monospace => Monospace
	PackagedFont(pf) => PackagedFont(FluentLayout.PackagedFontProps.{ asset: pf.asset, family: pf.family, face: pf.face, size_scale_pct: pf.size_scale_pct })
}

tea_list_row_cells : List(Look.WinColumn), FluentCollections.CellFont, List(FluentCollections.ListCell), Str, Bool, Bool -> List(TeaRuntime.VNode(msg))
tea_list_row_cells = |columns, table_font, cells, icon, is_sel, is_table| {
	col_list = if (columns.is_empty()) [Look.WinColumn.{ key: "value", heading: "" }] else columns
	var $out = List.with_capacity(col_list.len())
	var $idx = 0.U64
	for col in col_list {
		c_idx = $idx
		cell = cells.get(c_idx) ?? FluentCollections.ListCell.{ text: "" }
		var $kids = []
		if c_idx == 0 {
			$kids = $kids.append(
				tea_box(
					{
						extra_attrs: [
							attr("layout-w", "3"),
							attr("layout-h", "16"),
							attr("layout-margin", "0,6,0,0"),
							attr("radius", "1.5"),
							attr("layout-shrink", "0"),
							attr("fill", if (is_sel) "@accent.default" else "#00000000"),
						],
					},
					[],
				),
			)
			match tea_optional_icon(icon, "0,6,0,0") {
				Ok(ic_node) => {
					$kids = $kids.append(ic_node)
				}
				Err(_) => {}
			}
		}
		$kids = $kids.append(tea_render_styled_cell(cell, col.align, col.numerals, tea_resolve_cell_font(col.font, table_font)))
		var $attrs = [
			attr("layout-dir", "row"),
			attr("layout-align", "center"),
			attr("layout-pad", UiAttrs.collection_cell_pad(c_idx, col_list.len())),
			attr("layout-w", "100%"),
			attr("layout-h", "100%"),
			attr("layout-min-w", "0"),
			attr("clip", "true"),
			attr("fill", UiAttrs.cell_bg_fill_token(cell.presentation)),
			attr("border-color", "@grid.line"),
			attr("border-width", if (UiAttrs.is_heat_presentation(cell.presentation)) "0" else "0,0,1,0"),
		]
			|> UiAttrs.add_non_empty(attr, "tooltip", cell.tooltip)
			|> UiAttrs.add_non_empty(attr, "a11y-description", cell.tooltip)
		if is_table {
			$attrs = $attrs
				.append(attr("a11y-role", "cell"))
				.append(attr("a11y-col-index", c_idx.to_str()))
				.append(attr("a11y-value-text", cell.text))
		}
		$out = $out.append(tea_box({ extra_attrs: $attrs }, $kids))
		$idx = $idx + 1
	}
	$out
}

tea_tree_grid_cells : List(Look.WinColumn), FluentCollections.CellFont, FluentCollections.VisibleTreeRow, FluentCollections.TreeGridNode, Bool, List(TeaRuntime.Listener(msg)) -> List(TeaRuntime.VNode(msg))
tea_tree_grid_cells = |columns, table_font, vrow, node, is_sel, chev_listeners| {
	col_list = if (columns.is_empty()) [Look.WinColumn.{ key: "name", heading: "" }] else columns
	var $out = List.with_capacity(col_list.len())
	var $idx = 0.U64
	for col in col_list {
		c_idx = $idx
		cell = node.cells.get(c_idx) ?? FluentCollections.ListCell.{ text: "" }
		var $kids = []
		if c_idx == 0 {
			$kids = $kids
				.append(
					tea_box(
						{
							extra_attrs: [
								attr("layout-w", "3"),
								attr("layout-h", "16"),
								attr("radius", "1.5"),
								attr("layout-shrink", "0"),
								attr("fill", if (is_sel) "@accent.default" else "#00000000"),
							],
						},
						[],
					),
				)
				.append(tea_box({ extra_attrs: [attr("layout-w", (vrow.depth * 16).to_str()), attr("layout-shrink", "0")] }, []))
			if vrow.has_children {
				$kids = $kids.append(
					tea_box(
						{
							extra_attrs: [
								attr("layout-w", "22"),
								attr("layout-h", "22"),
								attr("layout-align", "center"),
								attr("layout-justify", "center"),
								attr("layout-shrink", "0"),
								attr("radius", "4"),
								attr("hover-fill", "@subtle.secondary"),
								attr("cursor", "pointer"),
								attr("a11y-hidden", "true"),
							],
							listeners: chev_listeners,
						},
						[
							tea_text(
								FluentCollections.tree_chevron_glyph(vrow),
								{
									extra_attrs: [
										attr("font-family", "Segoe Fluent Icons"),
										attr("font-size", "10"),
										attr("color", "@text.secondary"),
									],
								},
							),
						],
					),
				)
			} else {
				$kids = $kids.append(
					tea_box(
						{ extra_attrs: [attr("layout-w", "22"), attr("layout-h", "22"), attr("layout-shrink", "0"), attr("pick", "none"), attr("a11y-hidden", "true")] },
						[],
					),
				)
			}
			match tea_optional_icon(node.icon, "") {
				Ok(ic_node) => {
					$kids = $kids.append(ic_node)
				}
				Err(_) => {}
			}
		}
		$kids = $kids.append(tea_render_styled_cell(cell, col.align, col.numerals, tea_resolve_cell_font(col.font, table_font)))
		attrs = [
			attr("layout-dir", "row"),
			attr("layout-align", "center"),
			attr("layout-pad", UiAttrs.collection_cell_pad(c_idx, col_list.len())),
			attr("layout-gap", "4"),
			attr("layout-w", "100%"),
			attr("layout-h", "100%"),
			attr("layout-min-w", "0"),
			attr("clip", "true"),
			attr("fill", UiAttrs.cell_bg_fill_token(cell.presentation)),
			attr("border-color", "@grid.line"),
			attr("border-width", if (UiAttrs.is_heat_presentation(cell.presentation)) "0" else "0,0,1,0"),
			attr("a11y-role", "cell"),
			attr("a11y-col-index", c_idx.to_str()),
			attr("a11y-value-text", cell.text),
		]
			|> UiAttrs.add_non_empty(attr, "tooltip", cell.tooltip)
			|> UiAttrs.add_non_empty(attr, "a11y-description", cell.tooltip)
		$out = $out.append(tea_box({ extra_attrs: attrs }, $kids))
		$idx = $idx + 1
	}
	$out
}

tea_shader_raster_child : Str, Look.ShaderTexture -> TeaRuntime.VNode(msg)
tea_shader_raster_child = |slot, texture| {
	source = match texture {
		RasterTexture(raster) => RasterImage(raster)
		NoTexture | AssetTexture(_) => NoImage
	}
	TeaRuntime.elem({
		tag: "ui-shader-raster",
		key: Key("${slot}:${raster_source_key(source)}"),
		attrs: [attr("slot", slot)],
		props: [],
		listeners: [
			{
				event: "roc-raster-bind",
				kind: 1,
				policies: 0,
				handler: SideEffect(|token| bind_raster_command(U64.from_str(token) ?? 0, source)),
			},
		],
		focus_name: Unnamed,
		children: [],
	})
}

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

raster_source_key : Look.ImageSource -> Str
raster_source_key = |source| match source {
	NoImage => "none"
	RasterImage(raster) => match RasterInternal.data(raster) {
		Raw({ width, height, rgba }) => {
			n = rgba.len()
			var $hash = 2166136261.U64
			if n > 0 {
				step = (n // 16).max(1)
				var $i = 0.U64
				while $i < n {
					b = (rgba.get($i) ?? 0).to_u64()
					$hash = ($hash * 31.U64 + b) % 2147483647.U64
					$i = $i + step
				}
			}
			"raw:${width.to_str()}x${height.to_str()}:${n.to_str()}:${$hash.to_str()}"
		}
		Decoded(file) => {
			{ start, len, .. } = FileInternal.file_ref(file)
			"dec:${start.to_str()}:${len.to_str()}"
		}
	}
}

button_emphasis_u8 : Look.ButtonEmphasis -> U8
button_emphasis_u8 = |e| match e {
	Standard => 0
	Accent => 1
	Subtle => 2
	Critical => 3
}

encode_feedback_pair : Look.Feedback -> (U8, Str)
encode_feedback_pair = |fb| match fb {
	Clear => (0, "")
	Info(m) => (1, m)
	Warning(m) => (2, m)
	Invalid(m) => (3, m)
	Success(m) => (4, m)
}

decode_feedback_pair : U8, Str -> FluentControls.Feedback
decode_feedback_pair = |kind, msg| match kind {
	1 => Info(msg)
	2 => Warning(msg)
	3 => Invalid(msg)
	4 => Success(msg)
	_ => Clear
}

weekday_u8 : Look.Weekday -> U8
weekday_u8 = |w| match w {
	Sunday => 0
	Monday => 1
	Tuesday => 2
	Wednesday => 3
	Thursday => 4
	Friday => 5
	Saturday => 6
}

TeaMenuButtonTag := [TeaMenuButton]

MenuItemData : {
	kind : U8,
	idx : U64,
	key : Str,
	label : Str,
	shortcut : Str,
	glyph : Str,
	asset : Str,
	checked : Bool,
	enabled : Bool,
	has_handler : Bool,
	depth : U8,
}

MenuEmitEvent : [ActIdx(U64), TogIdx(U64, Bool)]

MenuButtonIslandProps : {
	title : Str,
	enabled : Bool,
	emphasis : U8,
	tooltip : Str,
	items : List(MenuItemData),
}

flatten_menu_step : List(TeaUi.MenuItem(msg)), U8, U64 -> (List(MenuItemData), U64)
flatten_menu_step = |items, depth, start_idx| {
	var $out = []
	var $idx = start_idx
	for item in items {
		cur = $idx
		$idx = $idx + 1
		match item {
			MenuSeparator => {
				$out = $out.append({ kind: 0, idx: cur, key: "", label: "", shortcut: "", glyph: "", asset: "", checked: Bool.False, enabled: Bool.False, has_handler: Bool.False, depth })
			}
			MenuAction(p) => {
				(glyph, asset) = match p.icon {
					NoIcon => ("", "")
					IconGlyph(g) => (FluentControls.glyph_to_str(g), "")
					IconAsset(a) => ("", a)
				}
				has_h = match p.on_select {
					Ignored => Bool.False
					Handled(_) => Bool.True
				}
				$out = $out.append({ kind: 1, idx: cur, key: p.key, label: p.label, shortcut: p.shortcut, glyph, asset, checked: p.checked, enabled: p.enabled, has_handler: has_h, depth })
			}
			MenuToggle(p) => {
				has_h = match p.on_toggle {
					Ignored => Bool.False
					Handled(_) => Bool.True
				}
				$out = $out.append({ kind: 2, idx: cur, key: p.key, label: p.label, shortcut: p.shortcut, glyph: "", asset: "", checked: p.checked, enabled: p.enabled, has_handler: has_h, depth })
			}
			MenuSubmenu(p) => {
				(glyph, asset) = match p.icon {
					NoIcon => ("", "")
					IconGlyph(g) => (FluentControls.glyph_to_str(g), "")
					IconAsset(a) => ("", a)
				}
				$out = $out.append({ kind: 3, idx: cur, key: p.key, label: p.label, shortcut: "", glyph, asset, checked: Bool.False, enabled: p.enabled, has_handler: Bool.False, depth })
				(sub_items, next_idx) = flatten_menu_step(p.items, depth + 1, $idx)
				$out = $out.concat(sub_items)
				$idx = next_idx
			}
		}
	}
	($out, $idx)
}

flatten_menu_items : List(TeaUi.MenuItem(msg)) -> List(MenuItemData)
flatten_menu_items = |items| {
	(flat, _) = flatten_menu_step(items, 0, 0)
	flat
}

find_menu_msg_step : List(TeaUi.MenuItem(msg)), U64, MenuEmitEvent -> (Try(msg, [NotHere]), U64)
find_menu_msg_step = |items, start_idx, ev| {
	var $idx = start_idx
	for item in items {
		cur = $idx
		$idx = $idx + 1
		match item {
			MenuSeparator => {}
			MenuAction(p) =>
				match ev {
					ActIdx(target) if target == cur =>
						match p.on_select {
							Handled(m) => {
								return (Ok(m), $idx)
							}
							Ignored => {}
						}
					_ => {}
				}
			MenuToggle(p) =>
				match ev {
					TogIdx(target, next_val) if target == cur =>
						match p.on_toggle {
							Handled(fn) => {
								return (Ok(fn(next_val)), $idx)
							}
							Ignored => {}
						}
					_ => {}
				}
			MenuSubmenu(p) => {
				(res, next_idx) = find_menu_msg_step(p.items, $idx, ev)
				$idx = next_idx
				match res {
					Ok(m) => {
						return (Ok(m), $idx)
					}
					Err(NotHere) => {}
				}
			}
		}
	}
	(Err(NotHere), $idx)
}

find_menu_msg : List(TeaUi.MenuItem(msg)), MenuEmitEvent -> msg
find_menu_msg = |items, ev| {
	(res, _) = find_menu_msg_step(items, 0, ev)
	match res {
		Ok(m) => m
		Err(NotHere) => crash "unreachable: menu_button island emitted for missing handler"
	}
}

menu_island_store = Signals.store(
	TeaMenuButtonTag.TeaMenuButton,
	{
		props: Signals.cell({ title: "", enabled: Bool.True, emphasis: 0.U8, tooltip: "", items: [] }),
		emit: Signals.outbox_cell({}),
	}.Signals.Cells,
)

menu_island_cells : {
	props : Signals.Cell(_, MenuButtonIslandProps),
	emit : Signals.OutboxCell(_, MenuEmitEvent),
}
menu_island_cells = menu_island_store.cells()

MenuButtonChrome : {
	box_paint : Primitive.Paint,
	text_paint : Primitive.TextPaint,
	chevron_paint : Primitive.TextPaint,
}

menu_button_island_chrome : Look.ButtonEmphasis -> MenuButtonChrome
menu_button_island_chrome = |emphasis| {
	transitions = [{ prop: "fill", duration_ms: FluentTokens.brush_transition_ms, ease: EaseOut }]
	match emphasis {
		Standard => {
			box_paint: Primitive.Paint.{
				fill_token: "@control.default",
				border_token: "@stroke.control.default",
				border_width: Uniform(1.0),
				radius: 4.0,
				hover_fill: "@control.secondary",
				pressed_fill: "@control.tertiary",
				disabled_fill: "@control.disabled",
				hover_border: "@stroke.control.default",
				pressed_border: "@stroke.control.default",
				disabled_border: "@stroke.control.disabled",
				focus_border: "@stroke.focus.outer",
				transitions,
			},
			text_paint: Primitive.TextPaint.{
				text_style: "body",
				color_token: "@text.primary",
				hover_color: "@text.primary",
				pressed_color: "@text.secondary",
				disabled_color: "@text.disabled",
				align: Center,
				wrap: Ellipsis,
			},
			chevron_paint: Primitive.TextPaint.{
				font_family: "Segoe Fluent Icons",
				font_size: 8.0,
				color_token: "@text.secondary",
				hover_color: "@text.secondary",
				pressed_color: "@text.tertiary",
				disabled_color: "@text.disabled",
				align: Center,
				wrap: NoWrap,
			},
		}
		Accent => {
			box_paint: Primitive.Paint.{
				fill_token: "@accent.default",
				border_token: "@stroke.control.on-accent.default",
				border_width: Uniform(1.0),
				radius: 4.0,
				hover_fill: "@accent.secondary",
				pressed_fill: "@accent.tertiary",
				disabled_fill: "@accent.disabled",
				hover_border: "@stroke.control.on-accent.default",
				pressed_border: "@stroke.control.on-accent.secondary",
				disabled_border: "@stroke.control.disabled",
				focus_border: "@stroke.focus.outer",
				transitions,
			},
			text_paint: Primitive.TextPaint.{
				text_style: "body",
				color_token: "@text.on-accent",
				hover_color: "@text.on-accent",
				pressed_color: "@text.on-accent.secondary",
				disabled_color: "@text.on-accent.disabled",
				align: Center,
				wrap: Ellipsis,
			},
			chevron_paint: Primitive.TextPaint.{
				font_family: "Segoe Fluent Icons",
				font_size: 8.0,
				color_token: "@text.on-accent",
				hover_color: "@text.on-accent",
				pressed_color: "@text.on-accent.secondary",
				disabled_color: "@text.on-accent.disabled",
				align: Center,
				wrap: NoWrap,
			},
		}
		Subtle => {
			box_paint: Primitive.Paint.{
				fill_token: "@subtle.transparent",
				border_width: Uniform(1.0),
				radius: 4.0,
				hover_fill: "@subtle.secondary",
				pressed_fill: "@subtle.tertiary",
				disabled_fill: "@subtle.disabled",
				focus_border: "@stroke.focus.outer",
				transitions,
			},
			text_paint: Primitive.TextPaint.{
				text_style: "body",
				color_token: "@text.primary",
				hover_color: "@text.primary",
				pressed_color: "@text.secondary",
				disabled_color: "@text.disabled",
				align: Center,
				wrap: Ellipsis,
			},
			chevron_paint: Primitive.TextPaint.{
				font_family: "Segoe Fluent Icons",
				font_size: 8.0,
				color_token: "@text.secondary",
				hover_color: "@text.secondary",
				pressed_color: "@text.tertiary",
				disabled_color: "@text.disabled",
				align: Center,
				wrap: NoWrap,
			},
		}
		Critical => {
			box_paint: Primitive.Paint.{
				fill_token: "@critical.default",
				border_token: "@stroke.control.on-accent.default",
				border_width: Uniform(1.0),
				radius: 4.0,
				hover_fill: "@critical.secondary",
				pressed_fill: "@critical.tertiary",
				disabled_fill: "@critical.disabled",
				hover_border: "@stroke.control.on-accent.default",
				pressed_border: "@stroke.control.on-accent.secondary",
				disabled_border: "@stroke.control.disabled",
				focus_border: "@stroke.focus.outer",
				transitions,
			},
			text_paint: Primitive.TextPaint.{
				text_style: "body",
				color_token: "@critical.text",
				hover_color: "@critical.text",
				pressed_color: "@critical.text.secondary",
				disabled_color: "@text.on-accent.disabled",
				align: Center,
				wrap: Ellipsis,
			},
			chevron_paint: Primitive.TextPaint.{
				font_family: "Segoe Fluent Icons",
				font_size: 8.0,
				color_token: "@critical.text",
				hover_color: "@critical.text",
				pressed_color: "@critical.text.secondary",
				disabled_color: "@text.on-accent.disabled",
				align: Center,
				wrap: NoWrap,
			},
		}
	}
}

island_menu_popup_rows : Signals.Signal(ctx, MenuButtonIslandProps), Signals.HandlerOf(ctx, Signals.Click), Signals.HandlerOf(ctx, MenuEmitEvent) -> Signals.Elem(ctx)
island_menu_popup_rows = |props_l, close_click, emit_post| Signals.each(
	props_l.map(|p| Signals.Rows.distinct(p.items, |it| "${it.idx.to_str()}:${it.key}")),
	|row_ref| {
		it_r = row_ref.item()
		close_r = close_click.lift_row()
		emit_r = emit_post.lift_row()
		row_view = |clickable| Signals.element(
			"prim-box",
			[
				Signals.attr("spec-kind", "menu-item"),
				Signals.attr("layout-dir", "row"),
				Signals.attr("layout-align", "center"),
				Signals.attr("layout-gap", "10"),
				Signals.attr_s("layout-pad", it_r.map(|it| "6,12,6,${(12 + it.depth.to_u32() * 14).to_str()}")),
				Signals.attr("hover-fill", "@menu.item.hover"),
				Signals.attr("pressed-fill", "@menu.item.pressed"),
				Signals.attr("radius", "4"),
				Signals.attr_s("cursor", it_r.map(|it| if (it.enabled) "pointer" else "default")),
				Signals.attr_s("a11y-name", it_r.map(|it| it.label)),
			].concat(if (clickable) [Signals.on_click(close_r.also(emit_r.from_payload_by(it_r, |it, _| if (it.kind == 2) TogIdx(it.idx, !it.checked) else ActIdx(it.idx))))] else []),
			[
				Signals.element(
					"prim-text",
					[Signals.attr("font-family", "Segoe Fluent Icons"), Signals.attr("font-size", "12"), Signals.attr("color", "@text.primary"), Signals.attr("layout-w", "14")],
					[Signals.text_s(it_r.map(|it| if (it.checked) "\u(E73E)" else it.glyph))],
				),
				Signals.element(
					"prim-text",
					[Signals.attr("text-style", "body"), Signals.attr_s("color", it_r.map(|it| if (it.enabled) "@text.primary" else "@text.disabled")), Signals.attr("layout-grow", "1")],
					[Signals.text_s(it_r.map(|it| it.label))],
				),
				Signals.element(
					"prim-text",
					[Signals.attr("text-style", "caption"), Signals.attr("color", "@text.secondary")],
					[Signals.text_s(it_r.map(|it| if (it.kind == 3) "\u(E76C)" else it.shortcut))],
				),
			],
		)
		Signals.element(
			"prim-box",
			[Signals.attr("layout-dir", "column"), Signals.attr("layout-w", "100%")],
			[
				Signals.when(
					it_r.map(|it| it.kind == 0),
					|| Signals.element(
						"prim-box",
						[Signals.attr("spec-kind", "menu-separator"), Signals.attr("layout-h", "1"), Signals.attr("layout-margin", "1,0,1,0"), Signals.attr("fill", "@menu.separator"), Signals.attr("a11y-role", "separator")],
						[],
					),
					|| Signals.when(
						it_r.map(|it| it.enabled and it.has_handler),
						|| row_view(Bool.True),
						|| row_view(Bool.False),
					),
				),
			],
		)
	},
)

make_menu_button_island : Look.ButtonEmphasis -> TeaRuntime.Island(MenuButtonIslandProps, MenuEmitEvent)
make_menu_button_island = |emphasis| {
	chrome = menu_button_island_chrome(emphasis)
	TeaRuntime.island_store({
		start: || menu_island_store.sending([
			menu_island_cells.emit.sent_by(
				Signals.on_post(
					|ev| [Signals.command(TeaRuntime.emit_to_tea(ev))],
					Signals.ignore({}),
				),
			),
		]),
		on_props: Signals.handle(|p| [menu_island_cells.props.set(p)]),
		view: || Signals.state(
			Bool.False,
			|is_open| {
				props_l = menu_island_cells.props.signal().lift()
				emit_post = Signals.handle(|ev| [menu_island_cells.emit.post(ev)]).lift()
				open_s = is_open.signal()
				title_l = props_l.map(|p| p.title)
				enabled_l = props_l.map(|p| p.enabled)
				tooltip_l = props_l.map(|p| p.tooltip)
				a11y_name = props_l.map(|p| if (p.title.is_empty()) p.tooltip else p.title)
				on_click = is_open.set_value_by(enabled_l, |open, enabled, _| if (enabled) !open else open)
				on_key = is_open.set_value_by(
					enabled_l,
					|open, enabled, ev| match ev {
						Ok(key_ev) if enabled and FluentOverlays.is_menu_open_key(key_ev) => Bool.True
						_ => open
					},
				)
				on_a11y = is_open.set_value_by(
					enabled_l,
					|open, enabled, ev| FluentOverlays.apply_menu_button_a11y_action(open, enabled, ev),
				)
				close_open = is_open.set_value(|_, _| Bool.False)
				close_click = is_open.set_value(|_, _| Bool.False)
				menu = Primitive.static_box(
					{
						layout: UiAttrs.menu_surface_layout(BottomStart),
						paint: UiAttrs.menu_surface_paint,
						a11y: Primitive.A11y.{ role: Role(Menu) },
						extra_attrs: [
							Signals.attr("overlay-kind", "menu"),
							Signals.attr_s("overlay-open", open_s.map(Look.bool_word)),
							Signals.attr("overlay-placement", "bottom-start"),
							Signals.attr("overlay-backdrop", "acrylic"),
							Signals.attr("overlay-dismiss-on-outside", "true"),
							Signals.attr("overlay-modal", "false"),
							Signals.attr("spec-kind", "menu"),
							Signals.attr_s("a11y-name", title_l),
							Signals.on("overlay-dismiss", close_open),
						],
					},
					[
						Signals.when(
							open_s,
							|| island_menu_popup_rows(props_l, close_click, emit_post),
							|| Primitive.static_box({ layout: Primitive.Layout.{ pos: Absolute, w: Px(0.0), h: Px(0.0) } }, []),
						),
					],
				)
				Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							gap_token: "@space.gap",
							pad_token: "@space.pad-y,@space.pad-x",
							align: Center,
							justify: Center,
							shrink: 0.0,
							min_h_token: "@size.control-h",
						},
						paint: chrome.box_paint,
						a11y: Primitive.A11y.{ role: Role(Button) },
						input: {
							focusable: FocusableS(enabled_l),
							capture_pointer: CaptureOnPress,
							on_click: OnClick(on_click),
							on_key_down: Handle(on_key),
							on_a11y_action: Handle(on_a11y),
						},
						extra_attrs: [
							Signals.attr("spec-kind", "menu-button"),
							Signals.attr_s("tooltip", tooltip_l),
							Signals.attr_s("a11y-name", a11y_name),
							Signals.attr_presence("a11y-description", tooltip_l.map(|desc| if (desc.is_empty()) Absent else Present(desc))),
							Signals.attr_presence("a11y-disabled", enabled_l.map(|en| if (en) Absent else Present("true"))),
							Signals.attr_s("a11y-expanded", open_s.map(Look.bool_word)),
							Signals.attr_presence("a11y-actions", enabled_l.map(|en| if (en) Present("click,focus") else Absent)),
						],
					},
					[
						Primitive.static_text(title_l, { layout: Primitive.Layout.{ shrink: 0.0 }, style: chrome.text_paint }),
						Primitive.static_text_literal(
							"\u(E96E)",
							{
								layout: Primitive.Layout.{ w: Px(12.0), h: Px(12.0), shrink: 0.0 },
								style: chrome.chevron_paint,
							},
						),
						menu,
					],
				)
			},
		),
	})
}

menu_button_island_standard : TeaRuntime.Island(MenuButtonIslandProps, MenuEmitEvent)
menu_button_island_standard = make_menu_button_island(Standard)

menu_button_island_accent : TeaRuntime.Island(MenuButtonIslandProps, MenuEmitEvent)
menu_button_island_accent = make_menu_button_island(Accent)

menu_button_island_subtle : TeaRuntime.Island(MenuButtonIslandProps, MenuEmitEvent)
menu_button_island_subtle = make_menu_button_island(Subtle)

menu_button_island_critical : TeaRuntime.Island(MenuButtonIslandProps, MenuEmitEvent)
menu_button_island_critical = make_menu_button_island(Critical)

menu_button_island_for : Look.ButtonEmphasis -> TeaRuntime.Island(MenuButtonIslandProps, MenuEmitEvent)
menu_button_island_for = |emphasis| match emphasis {
	Standard => menu_button_island_standard
	Accent => menu_button_island_accent
	Subtle => menu_button_island_subtle
	Critical => menu_button_island_critical
}

TeaContextMenuTag := [TeaContextMenu]

context_menu_island_store = Signals.store(
	TeaContextMenuTag.TeaContextMenu,
	{
		props: Signals.cell({ title: "", enabled: Bool.True, emphasis: 0.U8, tooltip: "", items: [] }),
		emit: Signals.outbox_cell({}),
	}.Signals.Cells,
)

context_menu_island_cells : {
	props : Signals.Cell(_, MenuButtonIslandProps),
	emit : Signals.OutboxCell(_, MenuEmitEvent),
}
context_menu_island_cells = context_menu_island_store.cells()

tea_context_menu_island : TeaRuntime.Island(MenuButtonIslandProps, MenuEmitEvent)
tea_context_menu_island = TeaRuntime.island_store({
	start: || context_menu_island_store.sending([
		context_menu_island_cells.emit.sent_by(
			Signals.on_post(
				|ev| [Signals.command(TeaRuntime.emit_to_tea(ev))],
				Signals.ignore({}),
			),
		),
	]),
	on_props: Signals.handle(|p| [context_menu_island_cells.props.set(p)]),
	view: || Signals.state(
		Bool.False,
		|is_open| {
			props_l = context_menu_island_cells.props.signal().lift()
			emit_post = Signals.handle(|ev| [context_menu_island_cells.emit.post(ev)]).lift()
			open_s = is_open.signal()
			open_req = is_open.set_value(|_, _| Bool.True)
			close_req = is_open.set_value(|_, _| Bool.False)
			close_click = is_open.set_value(|_, _| Bool.False)
			Primitive.static_box(
				{
					layout: UiAttrs.menu_surface_layout(Cursor),
					paint: UiAttrs.menu_surface_paint,
					a11y: Primitive.A11y.{ role: Role(Menu) },
					extra_attrs: [
						Signals.attr("overlay-kind", "menu"),
						Signals.attr_s("overlay-open", open_s.map(Look.bool_word)),
						Signals.attr("overlay-placement", "cursor"),
						Signals.attr("overlay-backdrop", "acrylic"),
						Signals.attr("overlay-dismiss-on-outside", "true"),
						Signals.attr("overlay-modal", "false"),
						Signals.attr("spec-kind", "menu"),
						Signals.attr("a11y-name", ""),
						Signals.on("overlay-dismiss", close_req),
						Signals.on("overlay-open-request", open_req),
						Signals.on("context-menu", open_req),
					],
				},
				[
					Signals.when(
						open_s,
						|| island_menu_popup_rows(props_l, close_click, emit_post),
						|| Primitive.static_box({ layout: Primitive.Layout.{ pos: Absolute, w: Px(0.0), h: Px(0.0) } }, []),
					),
				],
			)
		},
	),
})

TeaDatePickerTag := [TeaDatePicker]

DateIslandProps : {
	value_iso : Str,
	label : Str,
	enabled : Bool,
	emit_on_change : Bool,
	min_iso : Str,
	max_iso : Str,
	today_iso : Str,
	disabled_dates : List(Str),
	first_day : U8,
	show_today : Bool,
	show_clear : Bool,
	fb_kind : U8,
	fb_msg : Str,
	placeholder : Str,
	reference : Str,
}

date_island_store = Signals.store(
	TeaDatePickerTag.TeaDatePicker,
	{
		props: Signals.cell({
			value_iso: "",
			label: "",
			enabled: Bool.True,
			emit_on_change: Bool.False,
			min_iso: "",
			max_iso: "",
			today_iso: "",
			disabled_dates: [],
			first_day: 0.U8,
			show_today: Bool.True,
			show_clear: Bool.True,
			fb_kind: 0.U8,
			fb_msg: "",
			placeholder: "YYYY-MM-DD",
			reference: "",
		}),
		emit: Signals.outbox_cell({}),
	}.Signals.Cells,
)

date_island_cells : {
	props : Signals.Cell(_, DateIslandProps),
	emit : Signals.OutboxCell(_, Str),
}
date_island_cells = date_island_store.cells()

parse_fluent_date_sel : Str -> FluentPickers.DateSelection
parse_fluent_date_sel = |iso| match Look.parse_date_selection(iso) {
	Ok(Date(d)) => match FluentPickers.CivilDate.from_parts(d.parts()) {
		Ok(fd) => Date(fd)
		Err(_) => NoDate
	}
	_ => NoDate
}

format_fluent_date_sel : FluentPickers.DateSelection -> Str
format_fluent_date_sel = |sel| match sel {
	NoDate => ""
	Date(d) => match Look.CivilDate.from_parts(d.parts()) {
		Ok(ld) => Look.date_word(ld)
		Err(_) => ""
	}
}

make_date_picker_island : {
	first_day_of_week : Look.Weekday,
	show_today : Bool,
	show_clear : Bool,
	placeholder : Str,
	reference : Str,
	disabled_dates : List(Str),
	is_date_disabled : Look.CivilDate -> Bool,
} -> TeaRuntime.Island(DateIslandProps, Str)
make_date_picker_island = |cfg| TeaRuntime.island_store({
	start: || date_island_store.sending([
		date_island_cells.emit.sent_by(
			Signals.on_post(
				|iso| [Signals.command(TeaRuntime.emit_to_tea(iso))],
				Signals.ignore({}),
			),
		),
	]),
	on_props: Signals.handle(|p| [date_island_cells.props.set(p)]),
	view: || {
		p_s = date_island_cells.props.signal()
		is_disabled_ui = cfg.is_date_disabled
		fixed_disabled = cfg.disabled_dates
		date_limit = |iso| match parse_fluent_date_sel(iso) {
			NoDate => NoLimit
			Date(fd) => Limit(fd)
		}
		FluentPickers.hosted_date_picker(
			p_s.map(|p| parse_fluent_date_sel(p.value_iso)),
			{
				label: p_s.map(|p| p.label),
				on_change: Signals.handle_by(
					p_s,
					|p, next| if (p.emit_on_change) [date_island_cells.emit.post(format_fluent_date_sel(next))] else [],
				),
				enabled: p_s.map(|p| p.enabled),
				min: p_s.map(|p| date_limit(p.min_iso)),
				max: p_s.map(|p| date_limit(p.max_iso)),
				today: p_s.map(|p| parse_fluent_date_sel(p.today_iso)),
				is_date_disabled: |d| match Look.CivilDate.from_parts(d.parts()) {
					Ok(ld) => is_disabled_ui(ld) or fixed_disabled.contains(Look.date_word(ld))
					Err(_) => Bool.False
				},
				first_day_of_week: cfg.first_day_of_week,
				show_today: cfg.show_today,
				show_clear: cfg.show_clear,
				feedback: p_s.map(|p| decode_feedback_pair(p.fb_kind, p.fb_msg)),
				placeholder: cfg.placeholder,
				reference: cfg.reference,
			},
		)
	},
})

TeaTimePickerTag := [TeaTimePicker]

TimeIslandProps : {
	value_iso : Str,
	label : Str,
	enabled : Bool,
	emit_on_change : Bool,
	minute_increment : U8,
	second_increment : U8,
	precision_sec : Bool,
	use_24_hour : Bool,
	placeholder : Str,
	reference : Str,
}

time_island_store = Signals.store(
	TeaTimePickerTag.TeaTimePicker,
	{
		props: Signals.cell({
			value_iso: "",
			label: "",
			enabled: Bool.True,
			emit_on_change: Bool.False,
			minute_increment: 1.U8,
			second_increment: 1.U8,
			precision_sec: Bool.False,
			use_24_hour: Bool.True,
			placeholder: "HH:MM",
			reference: "",
		}),
		emit: Signals.outbox_cell({}),
	}.Signals.Cells,
)

time_island_cells : {
	props : Signals.Cell(_, TimeIslandProps),
	emit : Signals.OutboxCell(_, Str),
}
time_island_cells = time_island_store.cells()

parse_fluent_time_sel : Str -> FluentPickers.TimeSelection
parse_fluent_time_sel = |iso| match Look.parse_time_selection(iso) {
	Ok(Time(t)) => {
		p = t.parts()
		match FluentPickers.CivilTime.from_parts({ hour: p.hour, minute: p.minute, second: p.second }) {
			Ok(ft) => Time(ft)
			Err(_) => NoTime
		}
	}
	_ => NoTime
}

format_fluent_time_sel : FluentPickers.TimeSelection -> Str
format_fluent_time_sel = |sel| match sel {
	NoTime => ""
	Time(t) => {
		p = t.parts()
		match Look.CivilTime.from_parts({ hour: p.hour, minute: p.minute, second: p.second }) {
			Ok(lt) => Look.time_word(lt)
			Err(_) => ""
		}
	}
}

make_time_picker_island : {
	minute_increment : U8,
	second_increment : U8,
	precision : Look.TimePrecision,
	use_24_hour : Bool,
	placeholder : Str,
	reference : Str,
} -> TeaRuntime.Island(TimeIslandProps, Str)
make_time_picker_island = |cfg| TeaRuntime.island_store({
	start: || time_island_store.sending([
		time_island_cells.emit.sent_by(
			Signals.on_post(
				|iso| [Signals.command(TeaRuntime.emit_to_tea(iso))],
				Signals.ignore({}),
			),
		),
	]),
	on_props: Signals.handle(|p| [time_island_cells.props.set(p)]),
	view: || {
		p_s = time_island_cells.props.signal()
		FluentPickers.hosted_time_picker(
			p_s.map(|p| parse_fluent_time_sel(p.value_iso)),
			{
				label: p_s.map(|p| p.label),
				on_change: Signals.handle_by(
					p_s,
					|p, next| if (p.emit_on_change) [time_island_cells.emit.post(format_fluent_time_sel(next))] else [],
				),
				enabled: p_s.map(|p| p.enabled),
				minute_increment: cfg.minute_increment,
				second_increment: cfg.second_increment,
				precision: cfg.precision,
				use_24_hour: cfg.use_24_hour,
				placeholder: cfg.placeholder,
				reference: cfg.reference,
			},
		)
	},
})

label_visibility_word : Look.LabelVisibility -> Str
label_visibility_word = |v| match v {
	Visible => "visible"
	AccessibleOnly => "accessible-only"
}

weekday_word : Look.Weekday -> Str
weekday_word = |w| match w {
	Sunday => "sunday"
	Monday => "monday"
	Tuesday => "tuesday"
	Wednesday => "wednesday"
	Thursday => "thursday"
	Friday => "friday"
	Saturday => "saturday"
}

sort_word : Look.ColumnSort -> Str
sort_word = |s| match s {
	Unsorted => ""
	Ascending(key) => "+${key}"
	Descending(key) => "-${key}"
}

date_limit_word : Look.WinDateLimit -> Str
date_limit_word = |lim| match lim {
	NoLimit => ""
	Limit(d) => Look.date_word(d)
}

shader_texture : Look.ShaderTexture -> Str
shader_texture = |t| match t {
	NoTexture => ""
	AssetTexture(path) => "asset:${path}"
	RasterTexture(_) => "raster"
}

shader_clock_parts : TeaUi.ShaderViewProps(msg) -> (List(TeaRuntime.Attr), List(TeaRuntime.Listener(msg)))
shader_clock_parts = |props| match props.clock {
	Static => ([], [])
	Animated(animation) => {
		(stats_attrs, stats_listeners) = match props.on_stats {
			Ignore => ([], [])
			Handle(fn) => (
				[attr("shader-stats", "enabled")],
				[{ event: "shader-stats", kind: 1, policies: 0, handler: Text(|raw| fn(Look.decode_shader_stats(raw))) }],
			)
		}
		attrs = [
			attr("shader-clock", if (animation.playback == Running) "running" else "paused"),
			attr(
				"shader-fps",
				match animation.max_fps {
					DisplaySync => "display"
					Uncapped => "uncapped"
					Cap(fps) => fps.to_str()
				},
			),
			attr("shader-pointer", if (props.pointer_uniforms == Enabled) "enabled" else "disabled"),
		].concat(stats_attrs)
		(attrs, stats_listeners)
	}
}

surface_input : TeaUi.SurfaceInput(msg) -> (List(TeaRuntime.Attr), List(TeaRuntime.Prop), List(TeaRuntime.Listener(msg)))
surface_input = |input| match input {
	ReadOnly => ([], [], [])
	Interactive(props) => {
		(p_props, p_listeners) = match props.pointer {
			NoPointer => ([], [])
			Pointer(b) => {
				var $ls = []
				match b.down {
					NoHandler => {}
					Handle(fn) => {
						$ls = $ls.append({ event: "pointerdown", kind: 3, policies: if (b.capture == CaptureOnPress) 4 else 0, handler: Pointer(fn) })
					}
				}
				match b.move {
					NoHandler => {}
					Handle(fn) => {
						$ls = $ls.append({ event: "pointermove", kind: 3, policies: if (b.move_policy == LatestMove) 8 else 0, handler: Pointer(fn) })
					}
				}
				match b.up {
					NoHandler => {}
					Handle(fn) => {
						$ls = $ls.append({ event: "pointerup", kind: 3, policies: 0, handler: Pointer(fn) })
					}
				}
				match b.cancel {
					NoHandler => {}
					Handle(fn) => {
						$ls = $ls.append({ event: "pointercancel", kind: 3, policies: 0, handler: Pointer(fn) })
					}
				}
				([{ id: 3, value: b.zone }], $ls)
			}
		}
		match props.keys {
			NoKeys => ([], p_props, p_listeners)
			FocusedKeys(k) => (
				[attr("focusable", "true")],
				p_props.append({ id: 4, value: Look.Chord.keymap_word(k.chords) }),
				p_listeners.append({ event: "keydown", kind: 4, policies: 0, handler: Key(k.handle) }),
			)
		}
	}
}

flatten_tree : List(Look.TreeLiteral), [Root, ChildOf(Str)] -> List(Look.TreeNode)
flatten_tree = |items, parent|
	items.join_map(
		|item| match item {
			Leaf(key, label) => [Look.TreeNode.{ key, label, parent, icon: NoIcon }]
			Branch(key, label, children) => [Look.TreeNode.{ key, label, parent, icon: NoIcon }].concat(flatten_tree(children, ChildOf(key)))
		},
	)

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

tea_menu_row_view : Str, Str, Bool, Bool, Bool, Look.CommandIcon, [NoSubmenu, Submenu(List(TeaRuntime.VNode(msg)))], List(TeaRuntime.Listener(msg)) -> TeaRuntime.VNode(msg)
tea_menu_row_view = |label, shortcut, enabled, checked, is_toggle, icon, submenu, listeners| {
	glyph_text = if checked {
		"\u(E73E)"
	} else {
		match icon {
			IconGlyph(g) => FluentControls.glyph_to_str(g)
			_ => ""
		}
	}
	fg = if (enabled) "@text.primary" else "@text.disabled"
	var $kids = [
		TeaRuntime.elem({
			tag: "prim-text",
			key: NoKey,
			attrs: [attr("font-family", "Segoe Fluent Icons"), attr("font-size", "12"), attr("color", fg), attr("layout-w", "14"), attr("layout-shrink", "0")],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [TeaRuntime.text(glyph_text)],
		}),
		TeaRuntime.elem({
			tag: "prim-text",
			key: NoKey,
			attrs: [attr("text-style", "body"), attr("color", fg), attr("text-wrap", "ellipsis"), attr("layout-grow", "1")],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [TeaRuntime.text(label)],
		}),
	]
	trailing_str = match submenu {
		Submenu(_) => "\u(E76C)"
		NoSubmenu => shortcut
	}
	if !trailing_str.is_empty() {
		$kids = $kids.append(
			TeaRuntime.elem({
				tag: "prim-text",
				key: NoKey,
				attrs: [attr("text-style", "caption"), attr("color", "@text.secondary"), attr("layout-shrink", "0")],
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: [TeaRuntime.text(trailing_str)],
			}),
		)
	}
	var $attrs = [
		attr(
			"spec-kind",
			if (is_toggle) "menu-toggle" else match submenu {
				Submenu(_) => "menu-submenu"
				_ => "menu-item"
			},
		),
		attr("layout-dir", "row"),
		attr("layout-align", "center"),
		attr("layout-gap", "10"),
		attr("layout-pad", "6,12,6,12"),
		attr("hover-fill", "@menu.item.hover"),
		attr("pressed-fill", "@menu.item.pressed"),
		attr("border-color", "@subtle.transparent"),
		attr("focus-border-color", "@stroke.focus.outer"),
		attr("border-width", "1"),
		attr("radius", "4"),
		attr("focusable", Look.bool_word(enabled)),
		attr("cursor", if (enabled) "pointer" else "default"),
		attr("a11y-role", "menu-item"),
		attr("a11y-name", label),
		attr("spec-label", label),
	]
	if is_toggle {
		$attrs = $attrs.append(attr("spec-selected", Look.bool_word(checked))).append(attr("a11y-checked", Look.bool_word(checked)))
	}
	if !enabled {
		$attrs = $attrs.append(attr("a11y-disabled", "true"))
	}
	match icon {
		IconAsset(path) if !path.is_empty() => {
			$attrs = $attrs.append(attr("command-icon", path))
		}
		_ => {}
	}
	match submenu {
		NoSubmenu =>
			TeaRuntime.elem({
				tag: "prim-box",
				key: NoKey,
				attrs: $attrs,
				props: [],
				listeners: if (enabled) listeners else [],
				focus_name: Unnamed,
				children: $kids,
			})
		Submenu(sub_nodes) =>
			TeaRuntime.elem({
				tag: "prim-box",
				key: NoKey,
				attrs: [attr("layout-dir", "column")],
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: [
					TeaRuntime.elem({
						tag: "prim-box",
						key: NoKey,
						attrs: $attrs,
						props: [],
						listeners: [],
						focus_name: Unnamed,
						children: $kids,
					}),
					TeaRuntime.elem({
						tag: "prim-box",
						key: NoKey,
						attrs: [
							attr("overlay-kind", "menu"),
							attr("overlay-placement", "right-start"),
							attr("overlay-backdrop", "acrylic"),
							attr("layout-dir", "column"),
							attr("layout-pad", "2,0,2,0"),
							attr("layout-min-w", "128"),
							attr("fill", "@menu.fill"),
							attr("border-color", "@menu.border"),
							attr("border-width", "1"),
							attr("radius", "8"),
						],
						props: [],
						listeners: [],
						focus_name: Unnamed,
						children: sub_nodes,
					}),
				],
			})
	}
}

tea_menu_item : TeaUi.MenuItem(msg) -> TeaRuntime.VNode(msg)
tea_menu_item = |item| match item {
	MenuSeparator =>
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [attr("spec-kind", "menu-separator"), attr("layout-h", "1"), attr("layout-margin", "1,0,1,0"), attr("fill", "@menu.separator"), attr("a11y-role", "separator")],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [],
		})
	MenuAction(MenuActionProps.({ key, label, shortcut, icon, enabled, checked, on_select })) =>
		TeaUi.keyed(key, tea_menu_row_view(label, shortcut, enabled, checked, Bool.False, icon, NoSubmenu, [] |> add_tap_listener("click", on_select)))
	MenuToggle(MenuToggleProps.({ key, label, checked, on_toggle, shortcut, enabled })) => {
		ls = match on_toggle {
			Ignored => []
			Handled(fn) => [{ event: "click", kind: 1, policies: 0, handler: Tap(fn(!checked)) }]
		}
		TeaUi.keyed(key, tea_menu_row_view(label, shortcut, enabled, checked, Bool.True, NoIcon, NoSubmenu, ls))
	}
	MenuSubmenu(MenuSubmenuProps.({ key, label, items, icon, enabled })) =>
		TeaUi.keyed(key, tea_menu_row_view(label, "", enabled, Bool.False, Bool.False, icon, Submenu(items.map(tea_menu_item)), []))
}

decode_image_kind : U16
decode_image_kind = 41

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

# --- Wire & Integration Tests ---

tea_mount_wire_bytes : (() -> TeaUi.View({})) -> List(U8)
tea_mount_wire_bytes = |view| {
	prog = Tea.program({ init: || ({}, Tea.none()), update: |m, _| (m, Tea.none()), view: |_| view() })
	(_, commands, _) = (Program.driver(prog).init)([], [])
	commands
}

tea_wire_has_bytes : List(U8), List(U8) -> Bool
tea_wire_has_bytes = |haystack, needle| {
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

tea_wire_contains : List(U8), Str -> Bool
tea_wire_contains = |haystack, needle_str| tea_wire_has_bytes(haystack, needle_str.to_utf8())

tea_wire_has_listen_kind : List(U8), Str, U8 -> Bool
tea_wire_has_listen_kind = |haystack, event, kind| {
	ev_bytes = event.to_utf8()
	needle = ServiceWire.put_u32([], ev_bytes.len().to_u32_wrap()).concat(ev_bytes).append(kind)
	tea_wire_has_bytes(haystack, needle)
}

## `TeaUi.empty` mounts cleanly; `TeaUi.combo_box` and `TeaUi.text_field` default to `100%` (`Fill`) and emit `240` + `layout-shrink` when `Fixed(240)`.
expect {
	cb_fill = tea_mount_wire_bytes(|| TeaUi.combo_box({ label: "Mode", selected: NoSelection }, TeaUi.options([{ key: "a", label: "Alpha" }])))
	cb_fixed = tea_mount_wire_bytes(|| TeaUi.combo_box({ label: "Mode", selected: NoSelection, width: Fixed(240) }, TeaUi.options([{ key: "a", label: "Alpha" }])))
	cb_natural = tea_mount_wire_bytes(|| TeaUi.combo_box({ label: "Mode", selected: NoSelection, width: Natural }, TeaUi.options([{ key: "a", label: "Alpha" }])))
	tf_fill = tea_mount_wire_bytes(|| TeaUi.text_field("", { label: "Query" }))
	tf_fixed = tea_mount_wire_bytes(|| TeaUi.text_field("", { label: "Query", width: Fixed(240) }))
	tea_wire_contains(cb_fill, "layout-w")
		and tea_wire_contains(cb_fill, "100%")
		and !tea_wire_contains(cb_fill, "layout-shrink")
		and tea_wire_contains(cb_fixed, "240")
		and tea_wire_contains(cb_fixed, "layout-shrink")
		and !tea_wire_contains(cb_fixed, "100%")
		and !tea_wire_contains(cb_natural, "layout-w")
		and tea_wire_contains(tf_fill, "100%")
		and tea_wire_contains(tf_fixed, "240")
}

## `TeaUi.window` emits `window-scroll`, `layout-viewport-fit`, `toast-layer`, `ui-tray`, `layout-gap`, `layout-pad`, `layout-stack-below`.
expect {
	win_bytes = tea_mount_wire_bytes(
		|| TeaUi.window(
			{
				min_size: Constrained({ width: Dip(640), height: Dip(480) }),
				max_size: Constrained({ width: Dip(960) }),
				status_bar: StatusBar(TeaUi.text("Ready")),
				toast_layer: ToastLayer(TeaUi.text("Toast")),
				tray: Tray({ tooltip: "App" }),
			},
			TeaUi.hstack(
				{ spacing: 12, padding: 16, stack_below: 640 },
				[TeaUi.button("Save", { emphasis: Accent, enter_action: WindowDefault, tooltip: "Save" })],
			),
		),
	)
	tea_wire_contains(win_bytes, "window-scroll")
		and tea_wire_contains(win_bytes, "layout-viewport-fit")
		and tea_wire_contains(win_bytes, "toast-layer")
		and tea_wire_contains(win_bytes, "ui-tray")
		and tea_wire_contains(win_bytes, "layout-gap")
		and tea_wire_contains(win_bytes, "layout-pad")
		and tea_wire_contains(win_bytes, "layout-stack-below")
		and tea_wire_contains(win_bytes, "window-default")
		and tea_wire_contains(win_bytes, "@accent.default")
}

## `TeaUi.asset_image`, `TeaUi.shader_view`, `TeaUi.dialog`, `TeaUi.copy_button`, and `TeaUi.image` emit SceneHost wire attributes and `ui-shader-raster` child nodes.
expect {
	img_bytes = tea_mount_wire_bytes(
		|| TeaUi.asset_image(
			TeaUi.asset("hero.png"),
			{ description: Described({ label: "Hero" }), width: 120, height: 80 },
		),
	)
	px_raster = TeaUi.raster({ width: 1, height: 1, rgba: [255, 0, 0, 255] }) ?? crash "raster failed"
	sh_bytes = tea_mount_wire_bytes(
		|| TeaUi.shader_view({
			description: Described({ label: "Glow" }),
			shader: TeaUi.asset("glow.cso"),
			width: 240,
			height: 120,
			texture: RasterTexture(px_raster),
			second_texture: RasterTexture(px_raster),
			clock: Animated({ playback: Running, max_fps: Cap(30) }),
			parameters: [{ name: "hue", value: 0.5 }],
		}),
	)
	dlg_bytes = tea_mount_wire_bytes(
		|| TeaUi.dialog(
			{ title: "Confirm", open: Bool.True, footer: Footer(TeaUi.text("Actions")) },
			TeaUi.text("Body"),
		),
	)
	copy_bytes = tea_mount_wire_bytes(
		|| TeaUi.copy_button("Copy", { text: "hello", shortcut: CtrlShiftC }),
	)
	raster_bytes = tea_mount_wire_bytes(
		|| TeaUi.image(RasterImage(px_raster), { description: Described({ label: "Pixel" }), width: 16, height: 16 }),
	)
	tea_wire_contains(img_bytes, "prim-image")
		and tea_wire_contains(img_bytes, "asset-ref:hero.png")
		and tea_wire_contains(img_bytes, "a11y-name")
		and tea_wire_contains(sh_bytes, "prim-image")
		and tea_wire_contains(sh_bytes, "shader-view")
		and tea_wire_contains(sh_bytes, "asset-ref:glow.cso")
		and tea_wire_contains(sh_bytes, "shader-clock")
		and tea_wire_contains(sh_bytes, "shader-fps")
		and tea_wire_contains(sh_bytes, "ui-shader-raster")
		and tea_wire_has_listen_kind(sh_bytes, "roc-raster-bind", 1)
		and tea_wire_contains(dlg_bytes, "@dialog.fill")
		and tea_wire_contains(dlg_bytes, "@dialog.footer")
		and tea_wire_contains(copy_bytes, "host-copy-shortcut")
		and tea_wire_contains(copy_bytes, "host-copy")
		and tea_wire_contains(raster_bytes, "prim-image")
		and tea_wire_contains(raster_bytes, "ui-image-raster")
		and tea_wire_has_listen_kind(raster_bytes, "roc-raster-bind", 1)
}

## Protocol 28 `LISTEN` listener `kind` bytes and `TeaUi.context_menu` open/dismiss wiring match host expectations (`close-request` = 1, `click` = 10 & 1, `focus-change` = 1, `pointerdown` = 3, `keydown` = 4, `overlay-open-request` = 1, `overlay-dismiss` = 1).
expect {
	px = TeaUi.raster({ width: 1, height: 1, rgba: [255, 255, 255, 255] }) ?? crash "raster failed"
	listen_bytes = tea_mount_wire_bytes(
		|| TeaUi.window(
			{ close: Handle({}) },
			TeaUi.context_menu(
				[MenuAction({ key: "inspect", label: "Inspect", on_select: Handled({}) })],
				TeaUi.vstack(
					{ spacing: 8 },
					[
						TeaUi.button("Go", { on_press: Handled(|_| {}) }),
						TeaUi.checkbox("Agree", { checked: Bool.True, on_change: Handled(|_| {}) }),
						TeaUi.text_field("x", { label: "Input", on_input: Handled(|_| {}), on_focus_change: Handle(|_| {}) }),
						TeaUi.image(
							RasterImage(px),
							{
								description: Decorative,
								width: 32,
								height: 32,
								input: Interactive({
									pointer: Pointer({ zone: "img", down: Handle(|_| {}) }),
									keys: FocusedKeys({ chords: [], handle: |_| {} }),
								}),
							},
						),
					],
				),
			),
		),
	)
	tea_wire_has_listen_kind(listen_bytes, "close-request", 1)
		and tea_wire_has_listen_kind(listen_bytes, "click", 10)
		and tea_wire_has_listen_kind(listen_bytes, "click", 1)
		and tea_wire_has_listen_kind(listen_bytes, "input", 1)
		and tea_wire_has_listen_kind(listen_bytes, "focus-change", 1)
		and tea_wire_has_listen_kind(listen_bytes, "pointerdown", 3)
		and tea_wire_has_listen_kind(listen_bytes, "keydown", 4)
		and tea_wire_has_listen_kind(listen_bytes, "overlay-open-request", 1)
		and tea_wire_has_listen_kind(listen_bytes, "overlay-dismiss", 1)
		and tea_wire_contains(listen_bytes, "cursor")
		and tea_wire_contains(listen_bytes, "context-menu")
}

## `TeaUi.vstack`, `hstack`, `panel`, and `test_id` emit `data-testid` when non-empty and omit it when empty.
expect {
	plain_bytes = tea_mount_wire_bytes(
		|| TeaUi.vstack(
			{},
			[
				TeaUi.hstack({}, [TeaUi.panel({}, TeaUi.test_id("", TeaUi.badge("OK", {})))]),
			],
		),
	)
	tid_bytes = tea_mount_wire_bytes(
		|| TeaUi.vstack(
			{ test_id: "root-stack" },
			[
				TeaUi.hstack(
					{ test_id: "row-stack" },
					[
						TeaUi.panel({ test_id: "card-panel" }, TeaUi.test_id("status-badge", TeaUi.badge("OK", {}))),
					],
				),
			],
		),
	)
	!tea_wire_contains(plain_bytes, "data-testid")
		and tea_wire_contains(tid_bytes, "data-testid")
		and tea_wire_contains(tid_bytes, "root-stack")
		and tea_wire_contains(tid_bytes, "row-stack")
		and tea_wire_contains(tid_bytes, "card-panel")
		and tea_wire_contains(tid_bytes, "status-badge")
}

## `TeaUi.tabs` emits `spec-kind`, `spec-label`, and `spec-selected` on the outer tabs container for `Spec` locators, and `range_slider` thumbs emit `a11y-value-now`.
expect {
	tab_bytes = tea_mount_wire_bytes(
		|| TeaUi.tabs(
			{ label: "Gallery", selected: "torus" },
			[TeaUi.tab("plasma", "Plasma"), TeaUi.tab("torus", "Torus")],
			TeaUi.range_slider({ low: 15, high: 85 }, { label: "Cut", range: { min: 0, max: 100 } }),
		),
	)
	tea_wire_contains(tab_bytes, "tabs")
		and tea_wire_contains(tab_bytes, "spec-label")
		and tea_wire_contains(tab_bytes, "Gallery")
		and tea_wire_contains(tab_bytes, "spec-selected")
		and tea_wire_contains(tab_bytes, "torus")
		and tea_wire_contains(tab_bytes, "spec-choice-key")
		and tea_wire_contains(tab_bytes, "a11y-value-now")
}

## Fluent 2 self-hosted controls in `TeaUi` emit real `prim-*` visual trees, Fluent tokens, and no legacy `ui-*` wrappers.
expect {
	controls_bytes = tea_mount_wire_bytes(
		|| TeaUi.vstack(
			{ spacing: 8 },
			[
				TeaUi.checkbox("Agree", { checked: Bool.True }),
				TeaUi.toggle_switch("Dark", { checked: Bool.True }),
				TeaUi.slider(50, { label: "Vol", range: { min: 0, max: 100 } }),
				TeaUi.range_slider({ low: 20, high: 80 }, { label: "Range", range: { min: 0, max: 100 }, show_value_tooltip: Bool.True }),
				TeaUi.progress_bar(Determinate({ completed: 50, total: 100 }), { label: "Load" }),
				TeaUi.progress_ring(Determinate({ completed: 75, total: 100 }), { label: "Spin" }),
				TeaUi.info_bar({ severity: Warning, title: "Warn", message: "Watch out" }),
				TeaUi.expander({ title: "Details", expanded: Bool.True }, TeaUi.text("Inner")),
				TeaUi.text_field("abc", { label: "Name", feedback: Warning("Check") }),
				TeaUi.text_area("line", { label: "Notes" }),
				TeaUi.code_area("let x = 1", { label: "Code", highlight: |_| [{ start: 0, len: 3, token: Keyword }] }),
				TeaUi.search_box("q", { label: "Find" }),
				TeaUi.radio_group({ label: "Pick", selected: "a" }, TeaUi.radios([{ key: "a", label: "Alpha" }])),
				TeaUi.tabs({ label: "Tabs", selected: "t1" }, [TeaUi.tab("t1", "T1")], TeaUi.text("One")),
				TeaUi.list_view(
					{ label: "Items", columns: [{ key: "name", heading: "Name" }], selected: Selected("r1") },
					[TeaUi.list_row({ key: "r1" }, [{ text: "Row 1" }])],
				),
				TeaUi.tree_grid(
					{ label: "Tree", columns: [{ key: "name", heading: "Name" }], selected: Selected("n1") },
					[{ key: "n1", parent: Root, expanded: Bool.True, cells: [{ text: "Node 1" }] }],
				),
				TeaUi.menu_button("Actions", {}, [MenuAction({ key: "a1", label: "Run" })]),
				TeaUi.date_picker(NoDate, { label: "Date" }),
				TeaUi.time_picker(NoTime, { label: "Time" }),
			],
		),
	)
	tea_wire_contains(controls_bytes, "prim-box")
		and tea_wire_contains(controls_bytes, "prim-text-edit")
		and tea_wire_contains(controls_bytes, "prim-shape")
		and tea_wire_contains(controls_bytes, "@checkbox.checked.fill")
		and tea_wire_contains(controls_bytes, "@toggle.on.fill")
		and tea_wire_contains(controls_bytes, "@slider.thumb.fill")
		and tea_wire_contains(controls_bytes, "@progress.fill")
		and tea_wire_contains(controls_bytes, "@infobar.warning.fill")
		and tea_wire_contains(controls_bytes, "@card.default")
		and tea_wire_contains(controls_bytes, "@field.rest.fill")
		and tea_wire_contains(controls_bytes, "@tab.selected.indicator")
		and tea_wire_contains(controls_bytes, "@grid.header.bg")
		and tea_wire_contains(controls_bytes, "menu-button")
		and tea_wire_contains(controls_bytes, "date-picker")
		and tea_wire_contains(controls_bytes, "time-picker")
		and tea_wire_contains(controls_bytes, "code-area")
		and tea_wire_contains(controls_bytes, "Cascadia Mono, Consolas, monospace")
		and tea_wire_contains(controls_bytes, "edit-spans")
		and tea_wire_contains(controls_bytes, "line-numbers")
		and tea_wire_contains(controls_bytes, "line-number-color")
		and !tea_wire_contains(controls_bytes, "ui-vstack")
}

## `TeaUi.code_area` omits `line-numbers` when disabled; plain `text_area` omits them too.
expect {
	plain_area = tea_mount_wire_bytes(|| TeaUi.text_area("line", { label: "Notes" }))
	no_gutter_code = tea_mount_wire_bytes(|| TeaUi.code_area("let x = 1", { label: "Code", line_numbers: Bool.False }))
	!tea_wire_contains(plain_area, "line-numbers")
		and !tea_wire_contains(plain_area, "line-number-color")
		and !tea_wire_contains(no_gutter_code, "line-numbers")
		and !tea_wire_contains(no_gutter_code, "line-number-color")
}

tea_wire_count_bytes : List(U8), List(U8) -> U64
tea_wire_count_bytes = |haystack, needle| {
	n_len = needle.len()
	h_len = haystack.len()
	if n_len == 0 or n_len > h_len {
		return 0
	}
	var $count = 0.U64
	var $i = 0.U64
	limit = h_len - n_len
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
			$count = $count + 1
			$i = $i + n_len
		} else {
			$i = $i + 1
		}
	}
	$count
}

## `TeaUi.panel` emits `@stroke.card.default`, `@badge.accent.fill`, `spec-kind` `"panel"`, and `backdrop` `"shader\n..."` for `ShaderSurface`.
expect {
	shader_bytes = tea_mount_wire_bytes(
		|| TeaUi.panel(
			{
				surface: ShaderSurface({ shader: "glow.cso", parameters: [{ name: "hue", value: 0.5 }] }),
				border: Subtle,
				width: Fixed(200),
				height: Fill,
			},
			TeaUi.text("Panel"),
		),
	)
	accent_bytes = tea_mount_wire_bytes(
		|| TeaUi.panel(
			{ surface: AccentTint, border: Outline },
			TeaUi.text("Accent"),
		),
	)
	tea_wire_contains(shader_bytes, "spec-kind")
		and tea_wire_contains(shader_bytes, "panel")
		and tea_wire_contains(shader_bytes, "@card.default")
		and tea_wire_contains(shader_bytes, "@stroke.card.default")
		and tea_wire_contains(shader_bytes, "shader\nglow.cso\nhue=0.5")
		and tea_wire_contains(shader_bytes, "layout-shrink")
		and tea_wire_contains(shader_bytes, "layout-grow")
		and tea_wire_contains(accent_bytes, "@badge.accent.fill")
		and tea_wire_contains(accent_bytes, "@stroke.surface")
}

## `TeaUi.range_slider` emits `"capture-pointer"` `"on-press"`, emits `"pointer-move"` `LISTEN` once, and ignores hover `"pointer-move"` `"0.5,0.5,50,10,255"`.
expect {
	rs_prog = Tea.program({
		init: || ({ updates: 0.U64, range: Look.RangeValue.{ low: 20, high: 80 } }, Tea.none()),
		update: |m, next| ({ updates: m.updates + 1, range: next }, Tea.none()),
		view: |m| TeaUi.range_slider(
			m.range,
			{
				label: "Cut",
				range: { min: 0, max: 100 },
				on_change: Handled(|r| r),
			},
		),
	})
	d = Program.driver(rs_prog)
	(s0, b0, w0) = (d.init)([], [])
	move_listen = ServiceWire.put_u32([], "pointer-move".to_utf8().len().to_u32_wrap()).concat("pointer-move".to_utf8()).append(1)
	move_count = tea_wire_count_bytes(b0, move_listen)
	filter_ids = Box.unbox(s0.rt).handlers.to_list().keep_oks(
		|(k, h)| match h {
			Filter(_) => Ok(((k // 4294967296).to_u32_wrap(), (k % 4294967296).to_u32_wrap()))
			_ => Err(NotFilter)
		},
	)
	var $hover_ok = !filter_ids.is_empty()
	for (nid, hid) in filter_ids {
		(s_hov, b_hov, _w_hov) = (d.event)(s0, b0, w0, nid, hid, "0.5,0.5,50,10,255".to_utf8())
		if Box.unbox(s_hov.model).updates != 0 or s_hov.dirty or !b_hov.is_empty() {
			$hover_ok = Bool.False
		}
	}
	var $drag_updates = 0.U64
	for (nid, hid) in filter_ids {
		(s_drag, _b_drag, _w_drag) = (d.event)(s0, b0, w0, nid, hid, "0.5,0.5,50,10,0".to_utf8())
		$drag_updates = $drag_updates + Box.unbox(s_drag.model).updates
	}
	tea_wire_contains(b0, "capture-pointer")
		and tea_wire_contains(b0, "on-press")
		and tea_wire_contains(b0, "focus-border-color")
		and move_count == 1
		and $hover_ok
		and $drag_updates > 0
}

## `TeaUi.tabs` ignores `"Tab|"` `key-down` without firing `on_select`, while advancing on `"ArrowLeft|"`.
expect {
	tabs_prog = Tea.program({
		init: || ({ updates: 0.U64, selected: "b" }, Tea.none()),
		update: |m, next| ({ updates: m.updates + 1, selected: next }, Tea.none()),
		view: |m| TeaUi.tabs(
			{ label: "Nav", selected: m.selected, on_select: Handled(|k| k) },
			[TeaUi.tab("a", "A"), TeaUi.tab("b", "B")],
			TeaUi.text("Page"),
		),
	})
	d = Program.driver(tabs_prog)
	(s0, b0, w0) = (d.init)([], [])
	tab_key_ids = Box.unbox(s0.rt).handlers.to_list().keep_oks(
		|(k, h)| match h {
			Filter(_) => Ok(((k // 4294967296).to_u32_wrap(), (k % 4294967296).to_u32_wrap()))
			_ => Err(NotFilter)
		},
	)
	var $tab_ignored = !tab_key_ids.is_empty()
	for (nid, hid) in tab_key_ids {
		(s1, b1, _w1) = (d.event)(s0, b0, w0, nid, hid, "Tab|".to_utf8())
		if Box.unbox(s1.model).updates != 0 or Box.unbox(s1.model).selected != "b" or s1.dirty or !b1.is_empty() {
			$tab_ignored = Bool.False
		}
	}
	(first_nid, first_hid) = tab_key_ids.first() ?? (0, 0)
	(s2, _b2, _w2) = (d.event)(s0, b0, w0, first_nid, first_hid, "ArrowLeft|".to_utf8())
	$tab_ignored
		and Box.unbox(s2.model).updates == 1
		and Box.unbox(s2.model).selected == "a"
}

## `TeaUi.tree_nodes` and `TeaUi.tree_view` preserve minimal default nodes with 24 DIP indentation and render badge, metadata, status glyph, tooltip, and combined `a11y-name`.
expect {
	tree_wire = |nodes| {
		prog = Tea.program({
			init: || (NoSelection, Tea.none()),
			update: |_, next| (next, Tea.none()),
			view: |sel| TeaUi.tree_view(
				{ label: "Ratecards", selected: sel },
				TeaUi.tree_nodes(nodes, Set.single("grp")),
			),
		})
		d = Program.driver(prog)
		(_, bytes, _) = (d.init)([], [])
		bytes
	}
	default_wire = tree_wire([
		TeaUi.TreeNode.{ key: "grp", label: "Rates", parent: Root },
		TeaUi.TreeNode.{ key: "leaf", label: "plain.csv", parent: ChildOf("grp") },
	])
	rich_wire = tree_wire([
		TeaUi.TreeNode.{ key: "grp", label: "Rates", parent: Root, icon: IconGlyph(Folder) },
		TeaUi.TreeNode.{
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
	])
	!tea_wire_contains(default_wire, "tooltip")
		and !tea_wire_contains(default_wire, "text-tabular")
		and tea_wire_contains(default_wire, "24")
		and tea_wire_contains(rich_wire, "Sell")
		and tea_wire_contains(rich_wire, "18 rows")
		and tea_wire_contains(rich_wire, "text-tabular")
		and tea_wire_contains(rich_wire, "@text.accent")
		and tea_wire_contains(rich_wire, "@text.warning")
		and tea_wire_contains(rich_wire, "\u(E7BA)")
		and tea_wire_contains(rich_wire, "Missing zone")
		and tea_wire_contains(rich_wire, "rates/ratecard_sell.csv")
		and tea_wire_contains(rich_wire, "ratecard_sell.csv, Sell, 18 rows")
}
