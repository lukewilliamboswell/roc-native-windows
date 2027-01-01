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
		scroll_body = TeaRuntime.elem({
			tag: "prim-scroll",
			key: NoKey,
			attrs: [
				attr("scroll-axis", "y"),
				attr("layout-dir", "column"),
				attr("layout-align", "stretch"),
				attr("layout-w", "100%"),
				attr("layout-grow", "1"),
				attr("layout-shrink", "1"),
				attr("layout-min-h", "0"),
				attr("spec-kind", "window-scroll"),
				attr("layout-viewport-fit", "true"),
			],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [content],
		})
		column_children = match props.status_bar {
			NoStatusBar => [scroll_body]
			StatusBar(bar) => [scroll_body, bar]
		}
		main_column = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("layout-dir", "column"),
				attr("layout-align", "stretch"),
				attr("layout-w", "100%"),
				attr("layout-h", "100%"),
				attr("layout-min-w", "0"),
				attr("layout-min-h", "0"),
			],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: column_children,
		})
		frame_children = match props.toast_layer {
			NoToastLayer => [main_column]
			ToastLayer(layer) => [
				main_column,
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [
						attr("layout-dir", "stack"),
						attr("layout-pos", "absolute"),
						attr("layout-inset", "0,0,0,0"),
						attr("layout-align", "stretch"),
						attr("layout-justify", "start"),
						attr("pick", "not-pickable"),
						attr("spec-kind", "toast-layer"),
					],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [layer],
				}),
			]
		}
		root = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("layout-dir", "stack"),
				attr("layout-align", "stretch"),
				attr("layout-w", "100%"),
				attr("layout-h", "100%"),
				attr("layout-min-w", "0"),
				attr("layout-min-h", "0"),
				attr("spec-kind", "window-frame"),
			],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: frame_children,
		})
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
								TeaRuntime.elem({
									tag: "prim-box",
									key: NoKey,
									attrs: [
										attr("overlay-kind", "menu"),
										attr("overlay-open", Look.bool_word(menu_props.open)),
										attr("overlay-placement", "cursor"),
										attr("a11y-name", menu_props.label),
									],
									props: [],
									listeners: [] |> add_tap_listener("overlay-dismiss", menu_props.on_dismiss),
									focus_name: Unnamed,
									children: menu_props.items.map(tea_menu_item),
								}),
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
		attrs = [
			attr("appearance", Look.appearance_word(props.appearance)),
			attr("backdrop", Look.backdrop_word(props.appearance.backdrop)),
			attr("taskbar-progress", Look.win_progress_word(props.taskbar_progress)),
			attr("window-title", Look.win_window_title_word(props.title)),
			attr("window-visibility", Look.win_window_visibility_word(props.visibility)),
			attr("min-size", Look.win_window_bounds_word(props.min_size)),
			attr("max-size", Look.win_window_bounds_word(props.max_size)),
			attr("startup-position", Look.win_startup_position_word(props.startup.position)),
			attr("startup-state", Look.win_startup_state_word(props.startup.state)),
			attr("startup-size", Look.win_startup_size_word(props.startup.size)),
		]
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
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: Look.stack_attrs("column", props).map(|(k, v)| attr(k, v)),
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children,
		})

	## Lay out children horizontally, or vertically below a configured width in DIP.
	hstack : StackProps, List(View(msg)) -> View(msg)
	hstack = |props, children|
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: Look.stack_attrs("row", props).map(|(k, v)| attr(k, v)),
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children,
		})

	## Attach a `data-testid` locator for `Spec` / UI automation queries.
	## Returns `child` unchanged when `id` is empty; otherwise wraps `child`
	## in a minimal stretching container box carrying `data-testid`.
	test_id : Str, View(msg) -> View(msg)
	test_id = |id, child|
		if id.is_empty() {
			child
		} else {
			TeaRuntime.elem({
				tag: "prim-box",
				key: NoKey,
				attrs: [
					attr("layout-dir", "column"),
					attr("layout-align", "stretch"),
					attr("data-testid", id),
				],
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: [child],
			})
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
		label_id = FluentControls.text_field_a11y_id(props.label, "label")
		feedback_id = FluentControls.text_field_a11y_id(props.label, "feedback")
		has_fb = FluentControls.has_feedback(props.feedback)
		is_invalid = FluentControls.is_feedback_invalid(props.feedback)
		box_fill =
			if !props.enabled {
				"@field.disabled.fill"
			} else {
				"@field.rest.fill"
			}
		box_hover_fill = if (props.enabled) "@field.hover.fill" else "@field.disabled.fill"
		box_border =
			if !props.enabled {
				"@field.disabled.border"
			} else {
				match FluentControls.feedback_border_token(props.feedback) {
					OverrideBorder(tok) => tok
					DefaultBorder => "@field.rest.border"
				}
			}
		bottom_h = if (FluentControls.feedback_border_token(props.feedback) != DefaultBorder) "2" else "1"
		bottom_fill =
			if !props.enabled {
				"@field.disabled.border"
			} else {
				match FluentControls.feedback_border_token(props.feedback) {
					OverrideBorder(tok) => tok
					DefaultBorder => "@field.rest.bottom"
				}
			}
		edit_mode = match (props.input_mode, props.password_reveal) {
			(Password, Never) | (Password, ToggleReveal) | (Password, HoldToReveal) => "password"
			(PlainText, _) => "plain"
		}
		var $edit_attrs = [
			attr("edit-value", value),
			attr("placeholder", props.placeholder),
			attr("input-mode", edit_mode),
			attr("edit-multiline", "false"),
			attr("edit-enabled", Look.bool_word(props.enabled)),
			attr("edit-read-only", Look.bool_word(props.read_only)),
			attr("text-align", Look.fluent_text_align_word(props.text_align)),
			attr("text-tabular", Look.numeral_style_word(props.numerals)),
			attr("color", if (props.enabled) "@text.primary" else "@text.disabled"),
			attr("placeholder-color", if (props.enabled) "@field.placeholder" else "@text.disabled"),
			attr("selection-color", "@field.selection"),
			attr("caret-color", if (props.enabled) "@field.caret" else "@text.disabled"),
			attr("layout-pad", "5,6,6,10"),
			attr("layout-grow", "1"),
			attr("layout-shrink", "1"),
			attr("layout-min-h", "30"),
			attr("a11y-role", "text-input"),
			attr("a11y-required", Look.bool_word(props.required)),
		]
		if !props.label.is_empty() {
			$edit_attrs = $edit_attrs
				.append(attr("a11y-name", props.label))
				.append(attr("a11y-labelled-by", label_id))
		}
		if !props.tooltip.is_empty() {
			$edit_attrs = $edit_attrs.append(attr("a11y-description", props.tooltip)).append(attr("tooltip", props.tooltip))
		}
		if !props.enabled {
			$edit_attrs = $edit_attrs.append(attr("a11y-disabled", "true"))
		}
		if is_invalid {
			$edit_attrs = $edit_attrs.append(attr("a11y-invalid", "true"))
		}
		if has_fb {
			$edit_attrs = $edit_attrs.append(attr("a11y-described-by", feedback_id))
		}
		match props.max_length {
			Unlimited => {}
			MaxChars(n) => {
				$edit_attrs = $edit_attrs.append(attr("edit-max-len", n.to_str()))
			}
		}
		var $listeners = [] |> add_text_listener("input", props.on_input)
		match props.on_submit {
			Ignore => {}
			Handle(fn) => {
				$listeners = $listeners.append({ event: "submit", kind: 1, policies: 0, handler: Text(fn) })
			}
		}
		match props.on_blur {
			Ignore => {}
			Handle(m) => {
				$listeners = $listeners.append({ event: "blur", kind: 1, policies: 0, handler: Tap(m) })
			}
		}
		match props.on_focus {
			Ignore => {}
			Handle(m) => {
				$listeners = $listeners.append({ event: "focus", kind: 1, policies: 0, handler: Tap(m) })
			}
		}
		match props.on_focus_change {
			Ignore => {}
			Handle(fn) => {
				$listeners = $listeners.append({ event: "focus-change", kind: 5, policies: 0, handler: Bool(fn) })
			}
		}
		edit_node = TeaRuntime.elem({
			tag: "prim-text-edit",
			key: NoKey,
			attrs: $edit_attrs,
			props: [],
			listeners: $listeners,
			focus_name: if (props.reference.is_empty()) Unnamed else Named(props.reference),
			children: [],
		})
		clear_btn =
			if props.clearable and props.input_mode == PlainText and !props.read_only and props.enabled and !value.is_empty() {
				clear_listeners = match props.on_input {
					Ignored => []
					Handled(fn) => [{ event: "click", kind: 1, policies: 0, handler: Tap(fn("")) }]
				}
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [
						attr("layout-dir", "stack"),
						attr("layout-align", "center"),
						attr("layout-justify", "center"),
						attr("layout-w", "28"),
						attr("layout-h", "24"),
						attr("layout-margin", "0,3,0,0"),
						attr("layout-shrink", "0"),
						attr("fill", "@subtle.transparent"),
						attr("hover-fill", "@subtle.secondary"),
						attr("pressed-fill", "@subtle.tertiary"),
						attr("radius", "4"),
						attr("cursor", "pointer"),
						attr("a11y-role", "button"),
						attr("a11y-name", "Clear text"),
					],
					props: [],
					listeners: clear_listeners,
					focus_name: Unnamed,
					children: [
						TeaRuntime.elem({
							tag: "prim-text",
							key: NoKey,
							attrs: [
								attr("font-family", "Segoe Fluent Icons"),
								attr("font-size", "12"),
								attr("color", "@text.secondary"),
								attr("text-align", "center"),
								attr("text-wrap", "nowrap"),
							],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [TeaRuntime.text("\u(E894)")],
						}),
					],
				})
			} else {
				empty()
			}
		leading_inline = tea_adornment_inline(props.leading, Bool.True, props.enabled)
		trailing_inline = tea_adornment_inline(props.trailing, Bool.False, props.enabled)
		field_box = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("layout-dir", "stack"),
				attr("layout-w", "100%"),
				attr("layout-min-w", "64"),
				attr("layout-h", "32"),
				attr("layout-min-h", "32"),
				attr("fill", box_fill),
				attr("hover-fill", box_hover_fill),
				attr("focus-fill", "@field.focused.fill"),
				attr("disabled-fill", "@field.disabled.fill"),
				attr("border-color", box_border),
				attr("hover-border-color", "@field.hover.border"),
				attr("focus-border-color", "@field.focused.border"),
				attr("disabled-border-color", "@field.disabled.border"),
				attr("border-width", "1"),
				attr("radius", "4"),
				attr("clip", "true"),
			],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [
						attr("layout-dir", "row"),
						attr("layout-align", "center"),
						attr("layout-w", "100%"),
						attr("layout-h", "100%"),
					],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [leading_inline, edit_node, clear_btn, trailing_inline],
				}),
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [
						attr("layout-pos", "absolute"),
						attr("layout-inset", ",0,0,0"),
						attr("layout-h", bottom_h),
						attr("fill", bottom_fill),
					],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [],
				}),
			],
		})
		counter_elem =
			if props.show_counter {
				counter_text = match props.max_length {
					Unlimited => "${value.count_utf8_bytes().to_str()}"
					MaxChars(n) => "${value.count_utf8_bytes().to_str()} / ${n.to_str()}"
				}
				TeaRuntime.elem({
					tag: "prim-text",
					key: NoKey,
					attrs: [
						attr("text-style", "caption"),
						attr("color", "@text.secondary"),
						attr("text-align", "end"),
						attr("layout-w", "100%"),
						attr("layout-margin", "4,0,0,0"),
					],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [TeaRuntime.text(counter_text)],
				})
			} else {
				empty()
			}
		var $col_kids = []
		if has_visible_label {
			$col_kids = $col_kids.append(
				TeaRuntime.elem({
					tag: "prim-text",
					key: NoKey,
					attrs: [
						attr("text-style", "body"),
						attr("color", if (props.enabled) "@text.primary" else "@text.disabled"),
						attr("layout-margin", "0,0,4,0"),
						attr("a11y-id", label_id),
					],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [TeaRuntime.text(props.label)],
				}),
			)
		}
		$col_kids = $col_kids.append(field_box)
		if has_fb {
			$col_kids = $col_kids.append(tea_feedback_row(props.feedback, feedback_id))
		}
		if props.show_counter {
			$col_kids = $col_kids.append(counter_elem)
		}
		var $outer_attrs = [
			attr("spec-kind", "text-field"),
			attr("layout-dir", "column"),
			attr("a11y-read-only", Look.bool_word(props.read_only)),
			attr("a11y-required", Look.bool_word(props.required)),
		]
		if props.width != Natural {
			$outer_attrs = $outer_attrs.append(attr("layout-w", Look.size_spec_word(props.width)))
		}
		if props.width != Natural and props.width != Fill {
			$outer_attrs = $outer_attrs.append(attr("layout-shrink", "0"))
		}
		if !props.label.is_empty() {
			$outer_attrs = $outer_attrs.append(attr("a11y-name", props.label))
		}
		if !props.enabled {
			$outer_attrs = $outer_attrs.append(attr("a11y-disabled", "true"))
		}
		if is_invalid {
			$outer_attrs = $outer_attrs.append(attr("a11y-invalid", "true"))
		}
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: $outer_attrs,
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: $col_kids,
		})
	}

	## Background surface role for `panel` containers.
	PanelSurface : Look.PanelSurface

	## Border style for `panel` containers.
	PanelBorder : Look.PanelBorder

	## Surface, border, padding, sizing, and corner radius for `panel`.
	PanelProps : Look.PanelProps

	## Group related content on a single Fluent 2 surface.
	panel : PanelProps, View(msg) -> View(msg)
	panel = |props, content|
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: Look.panel_attrs(props).map(|(k, v)| attr(k, v)),
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [content],
		})

	## Allowed scroll directions for `scroll_view`.
	ScrollAxis : Look.ScrollAxis

	## Scroll axes, padding, and size constraints for `scroll_view`.
	ScrollViewProps : Look.WinScrollProps

	## Mount content inside an independently scrollable viewport container.
	scroll_view : ScrollViewProps, View(msg) -> View(msg)
	scroll_view = |props, content|
		TeaRuntime.elem({
			tag: "prim-scroll",
			key: NoKey,
			attrs: Look.win_scroll_attrs(props).map(|(k, v)| attr(k, v)),
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [content],
		})

	## Transparent flexible spacer that absorbs leftover space along a stack's main axis.
	spacer : () -> View(msg)
	spacer = ||
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [attr("layout-grow", "1")],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [],
		})

	## Empty zero-footprint placeholder element suited to conditional view branches.
	empty : () -> View(msg)
	empty = || TeaRuntime.text("")

	## Horizontal or vertical orientation for `divider`.
	DividerOrientation : Look.DividerOrientation

	## Orientation options for `divider`.
	DividerProps : Look.DividerProps

	## Subtle 1px hairline separator drawn in the resolved palette divider color.
	divider : DividerProps -> View(msg)
	divider = |props| {
		attrs = match props.orientation {
			Horizontal => [attr("layout-w", "100%"), attr("layout-h", "1"), attr("fill", "@stroke.divider")]
			Vertical => [attr("layout-w", "1"), attr("layout-h", "100%"), attr("fill", "@stroke.divider")]
		}
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs,
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [],
		})
	}

	## Give a child a weighted share of leftover space along its parent stack's main axis.
	flex : U32, View(msg) -> View(msg)
	flex = |weight, child|
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [attr("layout-grow", weight.to_str())],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [child],
		})

	## Spacing and padding for `wrap` containers.
	WrapProps : Look.WinWrapProps

	## Lay out children left-to-right, wrapping onto the next line.
	wrap : WrapProps, List(View(msg)) -> View(msg)
	wrap = |props, children|
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("layout-dir", "row"),
				attr("layout-wrap", "wrap"),
				attr("layout-col-gap", props.spacing_x.to_str()),
				attr("layout-row-gap", props.spacing_y.to_str()),
				attr("layout-pad", Look.padding_word(props.padding)),
				attr("layout-w", "100%"),
			],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children,
		})

	## Automatic or fixed column count rule for `grid`.
	GridColumns : Look.GridColumns

	## Column count, gap, and padding for `grid`.
	GridProps : Look.WinGridProps

	## Lay out children in equal-width column tracks with equalized row heights.
	grid : GridProps, List(View(msg)) -> View(msg)
	grid = |props, children| {
		tracks = match props.columns {
			FixedColumns(count) => "repeat(${count.max(1).min(128).to_str()},minmax(0px,1fr))"
			AutoFill({ min_width }) => "repeat(auto-fill,minmax(${min_width.max(1).to_str()}px,1fr))"
		}
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("layout-dir", "grid"),
				attr("layout-grid-tracks", tracks),
				attr("layout-col-gap", props.column_gap.to_str()),
				attr("layout-row-gap", props.row_gap.to_str()),
				attr("layout-pad", Look.padding_word(props.padding)),
				attr("layout-w", "100%"),
			],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children,
		})
	}

	## Horizontal or vertical axis dividing `split_pane`.
	SplitOrientation : Look.SplitOrientation

	## Orientation, initial split, and minimum pane sizes for `split_pane`.
	SplitPaneProps : Look.SplitPaneProps

	## Mount two resizable panes separated by an interactive splitter bar.
	split_pane : SplitPaneProps, View(msg), View(msg) -> View(msg)
	split_pane = |props, primary, secondary| {
		dir = if (props.orientation == Horizontal) "row" else "column"
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("spec-kind", "split-pane"),
				attr("split-orientation", if (props.orientation == Horizontal) "horizontal" else "vertical"),
				attr("layout-dir", dir),
				attr("layout-align", "stretch"),
				attr("layout-w", "100%"),
				attr("layout-h", Look.size_spec_word(props.height)),
				attr("split-extent", props.initial_primary.to_str()),
				attr("min-first", props.min_primary.to_str()),
				attr("min-second", props.min_secondary.to_str()),
			],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [primary, secondary],
		})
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
		is_h = props.orientation == Horizontal
		dir = if (is_h) "row" else "column"
		ratio_pct = ((if (props.value.ratio > 0.0) props.value.ratio else 0.5).max(0.05).min(0.95) * 100.0)
		(pane1_attrs, pane2_attrs) = match props.collapsed {
			FirstCollapsed => (
				[attr("layout-w", "0"), attr("layout-h", "0"), attr("clip", "true")],
				[attr("layout-grow", "1"), attr("layout-shrink", "1"), attr("layout-min-w", props.min_secondary.to_str()), attr("clip", "true")],
			)
			SecondCollapsed => (
				[attr("layout-grow", "1"), attr("layout-shrink", "1"), attr("layout-min-w", props.min_primary.to_str()), attr("clip", "true")],
				[attr("layout-w", "0"), attr("layout-h", "0"), attr("clip", "true")],
			)
			Expanded =>
				if is_h {
					(
						[attr("layout-w", "${ratio_pct.to_str()}%"), attr("layout-min-w", props.min_primary.to_str()), attr("layout-h", "100%"), attr("clip", "true")],
						[attr("layout-grow", "1"), attr("layout-shrink", "1"), attr("layout-min-w", props.min_secondary.to_str()), attr("layout-h", "100%"), attr("clip", "true")],
					)
				} else {
					(
						[attr("layout-h", "${ratio_pct.to_str()}%"), attr("layout-min-h", props.min_primary.to_str()), attr("layout-w", "100%"), attr("clip", "true")],
						[attr("layout-grow", "1"), attr("layout-shrink", "1"), attr("layout-min-h", props.min_secondary.to_str()), attr("layout-w", "100%"), attr("clip", "true")],
					)
				}
		}
		var $bar_listeners = []
		match props.on_change {
			Ignored => {}
			Handled(fn) => {
				if props.enabled {
					cur = props.value
					$bar_listeners = $bar_listeners
						.append({
							event: "key-down",
							kind: 1,
							policies: 0,
							handler: Filter(
								|raw| {
									step = 0.05
									match Primitive.decode_key(raw) {
										Ok({ key, .. }) if (is_h and key == "ArrowLeft") or (!is_h and key == "ArrowUp") =>
											Ok(fn({ ..cur, ratio: (cur.ratio - step).max(0.05) }))
										Ok({ key, .. }) if (is_h and key == "ArrowRight") or (!is_h and key == "ArrowDown") =>
											Ok(fn({ ..cur, ratio: (cur.ratio + step).min(0.95) }))
										Ok({ key: "Home", .. }) => Ok(fn({ ..cur, ratio: 0.1 }))
										Ok({ key: "End", .. }) => Ok(fn({ ..cur, ratio: 0.9 }))
										_ => Err(Ignore)
									}
								},
							),
						})
						.append({
							event: "a11y-action",
							kind: 1,
							policies: 0,
							handler: Filter(
								|raw| match Primitive.decode_a11y_action(raw) {
									Ok(Decrement) => Ok(fn({ ..cur, ratio: (cur.ratio - 0.05).max(0.05) }))
									Ok(Increment) => Ok(fn({ ..cur, ratio: (cur.ratio + 0.05).min(0.95) }))
									Ok(SetValue(v)) => Ok(fn({ ..cur, ratio: (v / 100.0).max(0.05).min(0.95) }))
									_ => Err(Ignore)
								},
							),
						})
				}
			}
		}
		grip = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("layout-w", if (is_h) "4" else "24"),
				attr("layout-h", if (is_h) "24" else "4"),
				attr("fill", "@stroke.control.strong"),
				attr("radius", "2"),
				attr("state-inherit", "parent"),
			],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [],
		})
		splitter = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("spec-kind", "splitter"),
				attr("layout-dir", "stack"),
				attr("layout-align", "center"),
				attr("layout-justify", "center"),
				attr("layout-w", if (is_h) "16" else "100%"),
				attr("layout-h", if (is_h) "100%" else "16"),
				attr("layout-shrink", "0"),
				attr("fill", "@subtle.transparent"),
				attr("hover-fill", "@control.alt.secondary"),
				attr("pressed-fill", "@control.alt.tertiary"),
				attr("focus-border-color", "@stroke.focus.outer"),
				attr("border-width", "1"),
				attr("cursor", if (!props.enabled) "default" else if (is_h) "ew-resize" else "ns-resize"),
				attr("focusable", Look.bool_word(props.enabled)),
				attr("a11y-role", "separator"),
				attr("a11y-name", props.label),
				attr("a11y-value-min", "0"),
				attr("a11y-value-max", "100"),
				attr("a11y-value-now", ratio_pct.to_str()),
				attr("a11y-actions", if (props.enabled) "increment,decrement,set-value,focus" else ""),
			],
			props: [],
			listeners: $bar_listeners,
			focus_name: Unnamed,
			children: [grip],
		})
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("spec-kind", "split-pane"),
				attr("split-orientation", if (is_h) "horizontal" else "vertical"),
				attr("layout-dir", dir),
				attr("layout-align", "stretch"),
				attr("layout-w", "100%"),
				attr("layout-h", Look.size_spec_word(props.height)),
			],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [
				TeaRuntime.elem({ tag: "prim-box", key: NoKey, attrs: pane1_attrs, props: [], listeners: [], focus_name: Unnamed, children: [primary] }),
				splitter,
				TeaRuntime.elem({ tag: "prim-box", key: NoKey, attrs: pane2_attrs, props: [], listeners: [], focus_name: Unnamed, children: [secondary] }),
			],
		})
	}

	## Build an initial controlled split position. Ratios clamp to `0..=1`.
	split_value : SplitInitial -> SplitValue
	split_value = |initial| match initial {
		Ratio(r) => { ratio: if (r < 0.0) 0.0 else if (r > 1.0) 1.0 else r, offset: 0.0, extent: Unmeasured }
		Primary(px) => { ratio: 0.0, offset: px.to_f64(), extent: Unmeasured }
	}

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
		TeaRuntime.elem({
			tag: "prim-text",
			key: NoKey,
			attrs: [attr("spec-kind", "text")].concat(Look.fluent_text_attrs(props).map(|(k, v)| attr(k, v))),
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [TeaRuntime.text(value)],
		})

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
		sz = props.size.max(8).min(256)
		var $attrs = [
			attr("spec-kind", "icon"),
			attr("font-family", "Segoe Fluent Icons"),
			attr("font-size", sz.to_str()),
			attr("color", semantic_text_color_token(props.tone)),
			attr("text-align", "center"),
			attr("text-wrap", "nowrap"),
		]
		match props.description {
			Decorative => {
				$attrs = $attrs.append(attr("a11y-hidden", "true"))
			}
			Described(d) => {
				$attrs = $attrs.append(attr("a11y-role", "image")).append(attr("a11y-name", d.label))
			}
		}
		TeaRuntime.elem({
			tag: "prim-text",
			key: NoKey,
			attrs: $attrs,
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [TeaRuntime.text(FluentControls.glyph_to_str(props.glyph))],
		})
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
		(bg_tok, border_tok, icon_bg_tok, icon_fg_tok, title_tok, msg_tok) = infobar_tokens(props.severity)
		icon_badge = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("layout-dir", "stack"),
				attr("layout-align", "center"),
				attr("layout-justify", "center"),
				attr("layout-w", "16"),
				attr("layout-h", "16"),
				attr("layout-shrink", "0"),
				attr("fill", icon_bg_tok),
				attr("radius", "8"),
			],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [
				TeaRuntime.elem({
					tag: "prim-shape",
					key: NoKey,
					attrs: [
						attr("layout-w", "12"),
						attr("layout-h", "12"),
						attr("shape-kind", "path"),
						attr("shape-path", FluentControls.info_bar_glyph_path(props.severity)),
						attr("stroke-color", icon_fg_tok),
						attr("stroke-width", "1.5"),
					],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [],
				}),
			],
		})
		var $copy_kids = []
		if !props.title.is_empty() {
			$copy_kids = $copy_kids.append(
				TeaRuntime.elem({
					tag: "prim-text",
					key: NoKey,
					attrs: [attr("text-style", "body-strong"), attr("color", title_tok), attr("text-align", "start"), attr("text-wrap", "wrap")],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [TeaRuntime.text(props.title)],
				}),
			)
		}
		if !props.message.is_empty() {
			$copy_kids = $copy_kids.append(
				TeaRuntime.elem({
					tag: "prim-text",
					key: NoKey,
					attrs: [attr("text-style", "body"), attr("color", msg_tok), attr("text-align", "start"), attr("text-wrap", "wrap")],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [TeaRuntime.text(props.message)],
				}),
			)
		}
		copy_block = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [attr("layout-dir", "column"), attr("layout-gap", "2"), attr("layout-grow", "1"), attr("layout-shrink", "1")],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: $copy_kids,
		})
		var $row_kids = [icon_badge, copy_block]
		match props.action {
			NoAction => {}
			Action(act) => {
				$row_kids = $row_kids.append(tea_button_view(act.label, Press(act.on_press), Bool.True, Standard, NoIcon, Standard, "", "button", []))
			}
		}
		var $root_listeners = []
		match props.dismiss {
			NonDismissible => {}
			Dismissible(m) => {
				$root_listeners = $root_listeners.append({ event: "close", kind: 1, policies: 0, handler: Tap(m) })
				$row_kids = $row_kids.append(
					TeaRuntime.elem({
						tag: "prim-box",
						key: NoKey,
						attrs: [
							attr("spec-kind", "info-bar-close"),
							attr("layout-dir", "row"),
							attr("layout-align", "center"),
							attr("layout-justify", "center"),
							attr("layout-w", "28"),
							attr("layout-h", "28"),
							attr("layout-shrink", "0"),
							attr("fill", "@subtle.transparent"),
							attr("hover-fill", "@subtle.secondary"),
							attr("pressed-fill", "@subtle.tertiary"),
							attr("focus-border-color", "@stroke.focus.outer"),
							attr("border-width", "1"),
							attr("radius", "4"),
							attr("cursor", "pointer"),
							attr("focusable", "true"),
							attr("a11y-role", "button"),
							attr("a11y-name", "Dismiss"),
							attr("a11y-actions", "click,focus"),
						],
						props: [],
						listeners: [{ event: "click", kind: 1, policies: 0, handler: Tap(m) }],
						focus_name: Unnamed,
						children: [
							TeaRuntime.elem({
								tag: "prim-text",
								key: NoKey,
								attrs: [attr("font-family", "Segoe Fluent Icons"), attr("font-size", "12"), attr("color", "@text.primary"), attr("text-align", "center"), attr("text-wrap", "nowrap")],
								props: [],
								listeners: [],
								focus_name: Unnamed,
								children: [TeaRuntime.text("\u(E711)")],
							}),
						],
					}),
				)
			}
		}
		a11y_name = if (props.title.is_empty()) props.message else if (props.message.is_empty()) props.title else "${props.title}: ${props.message}"
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("spec-kind", "info-bar"),
				attr("severity", Look.info_bar_severity_word(props.severity)),
				attr("layout-dir", "row"),
				attr("layout-gap", "12"),
				attr("layout-pad", "12,14,12,14"),
				attr("layout-align", "start"),
				attr("layout-w", "100%"),
				attr("fill", bg_tok),
				attr("border-color", border_tok),
				attr("border-width", "1"),
				attr("radius", "4"),
				attr("a11y-role", "status"),
				attr("a11y-live", "polite"),
				attr("a11y-name", a11y_name),
			],
			props: [],
			listeners: $root_listeners,
			focus_name: Unnamed,
			children: $row_kids,
		})
	}

	## Determinate percentage or indeterminate state for progress indicators.
	Progress : Look.Progress

	## Live-region announcement politeness for `status_text`.
	Announcement : Look.WinAnnouncement

	## Announcement politeness and text styling for `status_text`.
	StatusTextProps : Look.WinStatusTextProps

	## Persistent feedback that announces a changed message without moving focus.
	status_text : Str, StatusTextProps -> View(msg)
	status_text = |message, props| {
		politeness = match props.announcement {
			Quiet => "off"
			Polite => "polite"
			Assertive => "assertive"
		}
		attrs = [attr("spec-kind", "status-text"), attr("a11y-role", "status"), attr("a11y-live", politeness)]
			.concat(Look.fluent_text_attrs(props.text).map(|(k, v)| attr(k, v)))
		TeaRuntime.elem({
			tag: "prim-text",
			key: NoKey,
			attrs,
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [TeaRuntime.text(message)],
		})
	}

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
		bounds = FluentOverlays.dialog_size_bounds(props.size)
		close_listeners = []
			|> add_tap_listener("overlay-dismiss", props.on_close_request)
			|> add_tap_listener("close-request", props.on_close_request)
		title_elem = TeaRuntime.elem({
			tag: "prim-text",
			key: NoKey,
			attrs: [attr("layout-grow", "1"), attr("layout-min-w", "0"), attr("text-style", "subtitle"), attr("text-tone", "primary")],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [TeaRuntime.text(props.title)],
		})
		close_btn =
			if props.dismiss_on_outside {
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [
						attr("spec-kind", "dialog-close"),
						attr("layout-dir", "row"),
						attr("layout-w", "32"),
						attr("layout-h", "32"),
						attr("layout-align", "center"),
						attr("layout-justify", "center"),
						attr("layout-shrink", "0"),
						attr("fill", "@subtle.transparent"),
						attr("hover-fill", "@subtle.secondary"),
						attr("pressed-fill", "@subtle.tertiary"),
						attr("focus-border-color", "@stroke.focus.outer"),
						attr("radius", "4"),
						attr("focusable", "true"),
						attr("a11y-role", "button"),
						attr("a11y-name", "Close dialog"),
						attr("a11y-actions", "click,focus"),
					],
					props: [],
					listeners: [] |> add_tap_listener("click", props.on_close_request),
					focus_name: Unnamed,
					children: [
						TeaRuntime.elem({
							tag: "prim-text",
							key: NoKey,
							attrs: [attr("font-family", "Segoe Fluent Icons"), attr("font-size", "12"), attr("color", "@text.primary"), attr("text-align", "center"), attr("text-wrap", "nowrap")],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [TeaRuntime.text("\u(E8BB)")],
						}),
					],
				})
			} else {
				empty()
			}
		title_row = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [attr("layout-dir", "row"), attr("layout-justify", "space-between"), attr("layout-align", "start"), attr("layout-gap", "12")],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [title_elem, close_btn],
		})
		var $header_kids = [title_row]
		if !props.subtitle.is_empty() {
			$header_kids = $header_kids.append(
				TeaRuntime.elem({
					tag: "prim-text",
					key: NoKey,
					attrs: [attr("text-style", "body"), attr("text-tone", "secondary")],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [TeaRuntime.text(props.subtitle)],
				}),
			)
		}
		header = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("spec-kind", "dialog-header"),
				attr("layout-dir", "column"),
				attr("layout-gap", "4"),
				attr("layout-shrink", "0"),
				attr("layout-pad", "24,24,12,24"),
				attr("fill", "@dialog.content"),
			],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: $header_kids,
		})
		scroll_body = TeaRuntime.elem({
			tag: "prim-scroll",
			key: NoKey,
			attrs: [
				attr("spec-kind", "dialog-body"),
				attr("scroll-axis", "vertical"),
				attr("layout-dir", "column"),
				attr("layout-grow", "1"),
				attr("layout-min-h", "0"),
				attr("layout-pad", "0,24,24,24"),
				attr("fill", "@dialog.content"),
			],
			props: [],
			listeners: [],
			focus_name: if (props.initial_focus.is_empty()) Unnamed else Named(props.initial_focus),
			children: [content],
		})
		areas = match props.footer {
			NoFooter => [header, scroll_body]
			Footer(footer_view) => [
				header,
				scroll_body,
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [
						attr("spec-kind", "dialog-footer"),
						attr("layout-dir", "row"),
						attr("layout-gap", "8"),
						attr("layout-shrink", "0"),
						attr("layout-pad", "24"),
						attr("layout-align", "center"),
						attr("layout-justify", "end"),
						attr("fill", "@dialog.footer"),
						attr("border-color", "@dialog.separator"),
						attr("border-width", "1,0,0,0"),
					],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [footer_view],
				}),
			]
		}
		body =
			if props.open {
				[TeaRuntime.elem({ tag: "prim-box", key: NoKey, attrs: [attr("layout-dir", "column"), attr("layout-grow", "1"), attr("layout-min-h", "0")], props: [], listeners: [], focus_name: Unnamed, children: areas })]
			} else {
				[]
			}
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("overlay-kind", "dialog"),
				attr("overlay-open", Look.bool_word(props.open)),
				attr("overlay-placement", "center"),
				attr("overlay-backdrop", "smoke"),
				attr("overlay-dismiss-on-outside", Look.bool_word(props.dismiss_on_outside)),
				attr("overlay-modal", "true"),
				attr("overlay-min-w", bounds.min_w.to_str()),
				attr("overlay-max-w", bounds.max_w.to_str()),
				attr("overlay-smoke", "@smoke"),
				attr("spec-kind", "dialog"),
				attr("a11y-role", "dialog"),
				attr("a11y-modal", "true"),
				attr("a11y-name", props.title),
				attr("dialog-title", props.title),
				attr("dialog-subtitle", props.subtitle),
				attr("fill", "@dialog.fill"),
				attr("border-color", "@dialog.border"),
				attr("border-width", "1"),
				attr("radius", "8"),
				attr("clip", "true"),
			],
			props: [],
			listeners: close_listeners,
			focus_name: if (props.return_focus.is_empty()) Unnamed else Named(props.return_focus),
			children: body,
		})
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
		surface = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("spec-kind", "flyout"),
				attr("overlay-kind", "flyout"),
				attr("overlay-open", Look.bool_word(props.open)),
				attr("overlay-placement", Look.overlay_placement_word(props.placement)),
				attr("a11y-name", props.label),
				attr("fill", "@menu.fill"),
				attr("border-color", "@menu.border"),
				attr("radius", "8"),
			],
			props: [],
			listeners: match props.on_open_change {
				Ignored => []
				Handled(fn) => [{ event: "overlay-dismiss", kind: 1, policies: 0, handler: Tap(fn(Bool.False)) }]
			},
			focus_name: Unnamed,
			children: if (props.open) [props.content] else [],
		})
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [attr("spec-kind", "flyout-anchor")],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [props.trigger, surface],
		})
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
				empty()
			} else {
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [
						attr("spec-kind", "tooltip"),
						attr("overlay-kind", "tooltip"),
						attr("overlay-open", Look.bool_word(props.open)),
						attr("overlay-placement", Look.overlay_placement_word(props.placement)),
						attr("tooltip-trigger", if (props.open) "controlled" else "automatic"),
						attr("tooltip-delay-ms", props.show_delay_ms.to_str()),
						attr("tooltip-reshow-ms", props.reshow_delay_ms.to_str()),
						attr("tooltip-hide-ms", FluentTokens.control_faster_ms.to_str()),
						attr("layout-dir", "column"),
						attr("layout-pos", "absolute"),
						attr("layout-pad", "6,9,8,9"),
						attr("layout-max-w", "320"),
						attr("fill", "@tooltip.fill"),
						attr("border-color", "@tooltip.border"),
						attr("border-width", "1"),
						attr("radius", "4"),
						attr("a11y-role", "tooltip"),
						attr("a11y-name", props.text),
					],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [
						TeaRuntime.elem({
							tag: "prim-text",
							key: NoKey,
							attrs: [attr("text-style", "caption"), attr("color", "@tooltip.text")],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [TeaRuntime.text(props.text)],
						}),
					],
				})
			}
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [attr("spec-kind", "tooltip-owner")],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [owner, surface],
		})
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
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("spec-kind", "tooltip"),
				attr("overlay-kind", "tooltip"),
				attr("overlay-open", Look.bool_word(props.open)),
				attr("overlay-anchor-rect", Look.anchor_rect_word(props.anchor)),
				attr("overlay-anchor-space", Look.anchor_space_word(props.space)),
				attr("overlay-placement", Look.overlay_placement_word(props.placement)),
				attr("overlay-gap-dip", props.gap_dip.to_str()),
				attr("a11y-name", props.label),
			],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: if (props.open) [content] else [],
		})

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
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("spec-kind", "flyout"),
				attr("overlay-kind", "flyout"),
				attr("overlay-open", Look.bool_word(props.open)),
				attr("overlay-anchor-rect", Look.anchor_rect_word(props.anchor)),
				attr("overlay-anchor-space", Look.anchor_space_word(props.space)),
				attr("overlay-placement", Look.overlay_placement_word(props.placement)),
				attr("overlay-gap-dip", props.gap_dip.to_str()),
				attr("a11y-name", props.label),
				attr("fill", "@menu.fill"),
				attr("border-color", "@menu.border"),
				attr("radius", "8"),
			],
			props: [],
			listeners: [] |> add_tap_listener("overlay-dismiss", props.on_dismiss),
			focus_name: Unnamed,
			children: if (props.open) [content] else [],
		})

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
		TeaRuntime.island({
			key: "tea-menu-button:${title}",
			props: {
				title,
				enabled: props.enabled,
				emphasis: button_emphasis_u8(props.emphasis),
				tooltip: props.tooltip,
				items: flatten_menu_items(items),
			},
			mount: tea_menu_button_island,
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
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [attr("spec-kind", "context-menu"), attr("layout-dir", "column")],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [content, menu_carrier],
		})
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
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("spec-kind", "toolbar"),
				attr("layout-dir", "row"),
				attr("layout-align", "center"),
				attr("layout-gap", "4"),
				attr("a11y-role", "toolbar"),
				attr("a11y-name", props.label),
			],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: items.map(
				|item| match item {
					ToolbarSeparator => divider({ orientation: Vertical })
					ToolbarCommand(btn) =>
						TeaUi.keyed(
							btn.key,
							tea_button_view(btn.title, Press(btn.on_press), btn.enabled, Standard, btn.icon, Subtle, btn.tooltip, "button", []),
						)
				},
			),
		})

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

	tea_text_area_view : Str, TextAreaProps(msg), [PlainTextArea, CodeAreaEditor({ highlight : Str -> List(CodeSpan), line_numbers : Bool })] -> View(msg)
	tea_text_area_view = |value, props, style_kind| {
		read_only = match props.mode {
			ReadOnly => Bool.True
			Editable(_) => Bool.False
		}
		listeners = match props.mode {
			ReadOnly => []
			Editable(fn) => [{ event: "input", kind: 1, policies: 0, handler: Text(fn) }]
		}
		label_id = FluentControls.text_field_a11y_id(props.label, "area-label")
		feedback_id = FluentControls.text_field_a11y_id(props.label, "area-feedback")
		has_fb = FluentControls.has_feedback(props.feedback)
		is_invalid = FluentControls.is_feedback_invalid(props.feedback)
		min_h_dip = (props.rows.max(2) * 20 + 12).to_str()
		(box_h_attrs, outer_h_attrs) = match props.height {
			Fill => ([attr("layout-grow", "1"), attr("layout-shrink", "1"), attr("layout-min-h", "60")], [attr("layout-h", "100%"), attr("layout-grow", "1"), attr("layout-min-h", "60")])
			Fixed(dip) => ([attr("layout-h", dip.to_str())], [])
			AutoRows => ([attr("layout-min-h", min_h_dip)], [])
		}
		box_border =
			if !props.enabled {
				"@field.disabled.border"
			} else {
				match FluentControls.feedback_border_token(props.feedback) {
					OverrideBorder(tok) => tok
					DefaultBorder => "@field.rest.border"
				}
			}
		bottom_h = if (FluentControls.feedback_border_token(props.feedback) != DefaultBorder) "2" else "1"
		bottom_fill =
			if !props.enabled {
				"@field.disabled.border"
			} else {
				match FluentControls.feedback_border_token(props.feedback) {
					OverrideBorder(tok) => tok
					DefaultBorder => "@field.rest.bottom"
				}
			}
		var $edit_attrs = [
			attr("edit-value", value),
			attr("edit-multiline", "true"),
			attr("edit-enabled", Look.bool_word(props.enabled)),
			attr("edit-read-only", Look.bool_word(read_only)),
			attr("color", if (props.enabled) "@text.primary" else "@text.disabled"),
			attr("selection-color", "@field.selection"),
			attr("caret-color", if (props.enabled) "@field.caret" else "@text.disabled"),
			attr("layout-pad", "6,10,6,10"),
			attr("layout-w", "100%"),
			attr("layout-grow", "1"),
			attr("a11y-role", "text-input"),
			attr("a11y-multiline", "true"),
			attr("a11y-read-only", Look.bool_word(read_only)),
		]
		if !props.label.is_empty() {
			$edit_attrs = $edit_attrs.append(attr("a11y-name", props.label)).append(attr("a11y-labelled-by", label_id))
		}
		match style_kind {
			PlainTextArea => {}
			CodeAreaEditor({ highlight, line_numbers }) => {
				$edit_attrs = $edit_attrs.append(attr("font-family", Look.code_font_family))
				spans = Look.encode_code_spans(value, highlight(value), FluentTokens.default_light)
				if !spans.is_empty() {
					$edit_attrs = $edit_attrs.append(attr("edit-spans", spans))
				}
				if line_numbers {
					$edit_attrs = $edit_attrs
						.append(attr("line-numbers", "true"))
						.append(attr("line-number-color", "@text.secondary"))
				}
			}
		}
		if !props.enabled {
			$edit_attrs = $edit_attrs.append(attr("a11y-disabled", "true"))
		}
		if is_invalid {
			$edit_attrs = $edit_attrs.append(attr("a11y-invalid", "true"))
		}
		if has_fb {
			$edit_attrs = $edit_attrs.append(attr("a11y-described-by", feedback_id))
		}
		edit_node = TeaRuntime.elem({
			tag: "prim-text-edit",
			key: NoKey,
			attrs: $edit_attrs,
			props: [],
			listeners,
			focus_name: if (props.reference.is_empty()) Unnamed else Named(props.reference),
			children: [],
		})
		field_box = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("layout-dir", "stack"),
				attr("layout-w", "100%"),
				attr("fill", if (props.enabled) "@field.rest.fill" else "@field.disabled.fill"),
				attr("hover-fill", if (props.enabled) "@field.hover.fill" else "@field.disabled.fill"),
				attr("focus-fill", "@field.focused.fill"),
				attr("disabled-fill", "@field.disabled.fill"),
				attr("border-color", box_border),
				attr("hover-border-color", "@field.hover.border"),
				attr("focus-border-color", "@field.focused.border"),
				attr("disabled-border-color", "@field.disabled.border"),
				attr("border-width", "1"),
				attr("radius", "4"),
				attr("clip", "true"),
			].concat(box_h_attrs),
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [
				edit_node,
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [attr("layout-pos", "absolute"), attr("layout-inset", ",0,0,0"), attr("layout-h", bottom_h), attr("fill", bottom_fill)],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [],
				}),
			],
		})
		var $kids = []
		if !props.label.is_empty() {
			$kids = $kids.append(
				TeaRuntime.elem({
					tag: "prim-text",
					key: NoKey,
					attrs: [attr("text-style", "body"), attr("color", if (props.enabled) "@text.primary" else "@text.disabled"), attr("layout-margin", "0,0,4,0"), attr("a11y-id", label_id)],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [TeaRuntime.text(props.label)],
				}),
			)
		}
		$kids = $kids.append(field_box)
		if has_fb {
			$kids = $kids.append(tea_feedback_row(props.feedback, feedback_id))
		}
		var $outer_attrs = [
			attr(
				"spec-kind",
				match style_kind {
					PlainTextArea => "text-area"
					CodeAreaEditor(_) => "code-area"
				},
			),
			attr("layout-dir", "column"),
			attr("layout-w", "100%"),
			attr("editable", Look.bool_word(!read_only)),
			attr("height", FluentControls.control_height_word(props.height)),
			attr("rows", props.rows.to_str()),
			attr("a11y-read-only", Look.bool_word(read_only)),
		].concat(outer_h_attrs)
		if !props.label.is_empty() {
			$outer_attrs = $outer_attrs.append(attr("a11y-name", props.label))
		}
		if !props.enabled {
			$outer_attrs = $outer_attrs.append(attr("a11y-disabled", "true"))
		}
		if is_invalid {
			$outer_attrs = $outer_attrs.append(attr("a11y-invalid", "true"))
		}
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: $outer_attrs,
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: $kids,
		})
	}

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
		domain = normalize_i64_domain(props.range, props.step)
		low = value.low.max(domain.min).min(domain.max)
		high = value.high.max(low).min(domain.max)
		span = (domain.max - domain.min).max(1).to_f64()
		low_pct = ((low - domain.min).to_f64() / span * 100.0).max(0.0).min(100.0)
		high_pct = ((high - domain.min).to_f64() / span * 100.0).max(low_pct).min(100.0)
		large_delta = match props.large_step {
			AutoTenPercent => ((domain.max - domain.min) // 10).max(domain.step)
			LargeStep(s) => s.max(domain.step)
		}
		tea_range_slider_view({
			label: props.label,
			low_pct,
			high_pct,
			low_now: low.to_str(),
			high_now: high.to_str(),
			low_text: (props.format_value)(low),
			high_text: (props.format_value)(high),
			min_text: domain.min.to_str(),
			max_text: domain.max.to_str(),
			step_text: domain.step.to_str(),
			bins: props.bins,
			ticks: props.ticks,
			tick_count: if (props.tick_frequency > 0) ((domain.max - domain.min) // props.tick_frequency).max(0).min(24).to_u64_wrap() else 0,
			show_value_tooltip: props.show_value_tooltip,
			enabled: props.enabled,
			reference: props.reference,
			on_live: match props.on_change {
				Ignored => Ignored
				Handled(fn) => Handled(
					|frac| {
						steps = (frac * span / domain.step.to_f64()).round_to_i64_try() ?? 0
						picked = domain.min + steps * domain.step
						fn(apply_i64_range({ low, high }, picked.max(domain.min).min(domain.max), domain))
					},
				)
			},
			on_commit: match props.on_change_committed {
				Ignore => match props.on_change {
					Ignored => Ignored
					Handled(fn) => Handled(
						|frac| {
							steps = (frac * span / domain.step.to_f64()).round_to_i64_try() ?? 0
							picked = domain.min + steps * domain.step
							fn(apply_i64_range({ low, high }, picked.max(domain.min).min(domain.max), domain))
						},
					)
				}
				Handle(c) => Handled(
					|frac| {
						steps = (frac * span / domain.step.to_f64()).round_to_i64_try() ?? 0
						picked = domain.min + steps * domain.step
						c(apply_i64_range({ low, high }, picked.max(domain.min).min(domain.max), domain))
					},
				)
			},
			on_step: match props.on_change {
				Ignored => Ignored
				Handled(fn) => Handled(|dir| fn(step_i64_range({ low, high }, dir, domain.step, large_delta, domain)))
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
		format_value : (F64 -> Str) ?? |v| v.to_str(),
		enabled : Bool ?? Bool.True,
		on_change : [Ignored, Handled(RangeF64 -> msg)] ?? Ignored,
		on_change_committed : [Ignore, Handle(RangeF64 -> msg)] ?? Ignore,
	}

	## Fluent 2 dual-handle `F64` range slider.
	range_slider_f64 : RangeF64, RangeSliderF64Props(msg) -> View(msg)
	range_slider_f64 = |value, props| {
		min_v = props.range.min
		max_v = if (props.range.max > min_v) props.range.max else min_v + 1.0
		step_v = if (props.step > 0.0) props.step else 1.0
		low = value.low.max(min_v).min(max_v)
		high = value.high.max(low).min(max_v)
		span = max_v - min_v
		low_pct = ((low - min_v) / span * 100.0).max(0.0).min(100.0)
		high_pct = ((high - min_v) / span * 100.0).max(low_pct).min(100.0)
		large_delta = match props.large_step {
			AutoTenPercent => (span / 10.0).max(step_v)
			LargeStep(s) => if (s > step_v) s else step_v
		}
		_ = props.precision
		tea_range_slider_view({
			label: props.label,
			low_pct,
			high_pct,
			low_now: low.to_str(),
			high_now: high.to_str(),
			low_text: (props.format_value)(low),
			high_text: (props.format_value)(high),
			min_text: min_v.to_str(),
			max_text: max_v.to_str(),
			step_text: step_v.to_str(),
			bins: props.bins,
			ticks: props.ticks,
			tick_count: if (props.tick_frequency > 0.0) ((span / props.tick_frequency).floor_to_i64_try() ?? 0).max(0).min(24).to_u64_wrap() else 0,
			show_value_tooltip: props.show_value_tooltip,
			enabled: props.enabled,
			reference: props.reference,
			on_live: match props.on_change {
				Ignored => Ignored
				Handled(fn) => Handled(
					|frac| {
						steps = (frac * span / step_v).round_to_i64_try() ?? 0
						picked = (min_v + steps.to_f64() * step_v).max(min_v).min(max_v)
						fn(apply_f64_range({ low, high }, picked))
					},
				)
			},
			on_commit: match props.on_change_committed {
				Ignore => match props.on_change {
					Ignored => Ignored
					Handled(fn) => Handled(
						|frac| {
							steps = (frac * span / step_v).round_to_i64_try() ?? 0
							picked = (min_v + steps.to_f64() * step_v).max(min_v).min(max_v)
							fn(apply_f64_range({ low, high }, picked))
						},
					)
				}
				Handle(c) => Handled(
					|frac| {
						steps = (frac * span / step_v).round_to_i64_try() ?? 0
						picked = (min_v + steps.to_f64() * step_v).max(min_v).min(max_v)
						c(apply_f64_range({ low, high }, picked))
					},
				)
			},
			on_step: match props.on_change {
				Ignored => Ignored
				Handled(fn) => Handled(|dir| fn(step_f64_range({ low, high }, dir, step_v, large_delta, min_v, max_v)))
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
		has_fb = FluentControls.has_feedback(props.feedback)
		is_invalid = FluentControls.is_feedback_invalid(props.feedback)
		feedback_id = FluentControls.text_field_a11y_id(props.label, "combo-feedback")
		var $attrs = [
			attr("spec-kind", "combo-box"),
			attr("spec-selected", selection_word(props.selected)),
			attr("a11y-role", "combo-box"),
			attr("label-visibility", label_visibility_word(props.label_visibility)),
		]
		if !props.label.is_empty() {
			$attrs = $attrs.append(attr("a11y-name", props.label))
		}
		if !props.enabled {
			$attrs = $attrs.append(attr("a11y-disabled", "true"))
		}
		if is_invalid {
			$attrs = $attrs.append(attr("a11y-invalid", "true"))
		}
		if !props.tooltip.is_empty() {
			$attrs = $attrs.append(attr("a11y-description", props.tooltip)).append(attr("tooltip", props.tooltip))
		}
		if !props.placeholder.is_empty() {
			$attrs = $attrs.append(attr("placeholder", props.placeholder))
		}
		if has_fb {
			$attrs = $attrs.append(attr("feedback", FluentControls.feedback_message(props.feedback))).append(attr("a11y-described-by", feedback_id))
		}
		combo_node = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: $attrs,
			props: [],
			listeners: [] |> add_selection_listener("select", props.on_select),
			focus_name: Unnamed,
			children: [choices],
		})
		var $outer_attrs = [attr("layout-dir", "column")]
		if props.width != Natural {
			$outer_attrs = $outer_attrs.append(attr("layout-w", Look.size_spec_word(props.width)))
		}
		if props.width != Natural and props.width != Fill {
			$outer_attrs = $outer_attrs.append(attr("layout-shrink", "0"))
		}
		kids =
			if has_fb {
				[combo_node, tea_feedback_row(props.feedback, feedback_id)]
			} else {
				[combo_node]
			}
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: $outer_attrs,
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: kids,
		})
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
	list_box = |props, choices| {
		var $attrs = [
			attr("spec-kind", "list-box"),
			attr("spec-selected", selection_word(props.selected)),
			attr("visible-rows", props.visible_rows.to_str()),
			attr("height", FluentControls.control_height_word(props.height)),
			attr("layout-dir", "column"),
			attr("layout-w", "100%"),
			attr("a11y-role", "list-box"),
		]
		if !props.label.is_empty() {
			$attrs = $attrs.append(attr("a11y-name", props.label))
		}
		if !props.enabled {
			$attrs = $attrs.append(attr("a11y-disabled", "true"))
		}
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: $attrs,
			props: [],
			listeners: [] |> add_selection_listener("select", props.on_select),
			focus_name: Unnamed,
			children: [choices],
		})
	}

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
				TeaRuntime.elem({
					tag: "prim-text",
					key: NoKey,
					attrs: [attr("text-style", "body"), attr("color", if (props.enabled) "@text.primary" else "@text.disabled")],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [TeaRuntime.text(props.label)],
				}),
			)
		}
		for Radio.({ key, label, enabled, .. }) in items {
			item_enabled = props.enabled and enabled
			is_selected = props.selected == key
			circle =
				if is_selected {
					TeaRuntime.elem({
						tag: "prim-box",
						key: NoKey,
						attrs: [
							attr("layout-dir", "stack"),
							attr("layout-align", "center"),
							attr("layout-justify", "center"),
							attr("layout-w", "20"),
							attr("layout-h", "20"),
							attr("layout-shrink", "0"),
							attr("fill", "@accent.default"),
							attr("hover-fill", "@accent.secondary"),
							attr("pressed-fill", "@accent.tertiary"),
							attr("disabled-fill", "@accent.disabled"),
							attr("border-color", "@accent.default"),
							attr("hover-border-color", "@accent.secondary"),
							attr("pressed-border-color", "@accent.tertiary"),
							attr("disabled-border-color", "@accent.disabled"),
							attr("border-width", "1"),
							attr("radius", "10"),
							attr("state-inherit", "parent"),
						],
						props: [],
						listeners: [],
						focus_name: Unnamed,
						children: [
							TeaRuntime.elem({
								tag: "prim-box",
								key: NoKey,
								attrs: [
									attr("layout-w", "10"),
									attr("layout-h", "10"),
									attr("layout-shrink", "0"),
									attr("fill", "@text.on-accent"),
									attr("border-color", "@stroke.control.secondary"),
									attr("disabled-border-color", "@stroke.control.default"),
									attr("border-width", "1"),
									attr("radius", "5"),
									attr("state-inherit", "parent"),
								],
								props: [],
								listeners: [],
								focus_name: Unnamed,
								children: [],
							}),
						],
					})
				} else {
					TeaRuntime.elem({
						tag: "prim-box",
						key: NoKey,
						attrs: [
							attr("layout-dir", "stack"),
							attr("layout-align", "center"),
							attr("layout-justify", "center"),
							attr("layout-w", "20"),
							attr("layout-h", "20"),
							attr("layout-shrink", "0"),
							attr("fill", "@control.alt.secondary"),
							attr("hover-fill", "@control.alt.tertiary"),
							attr("pressed-fill", "@control.alt.quaternary"),
							attr("disabled-fill", "@subtle.disabled"),
							attr("border-color", "@stroke.control.strong"),
							attr("hover-border-color", "@stroke.control.strong"),
							attr("pressed-border-color", "@stroke.control.strong.disabled"),
							attr("disabled-border-color", "@stroke.control.strong.disabled"),
							attr("border-width", "1"),
							attr("radius", "10"),
							attr("state-inherit", "parent"),
						],
						props: [],
						listeners: [],
						focus_name: Unnamed,
						children: [],
					})
				}
			var $item_listeners = []
			match props.on_select {
				Ignored => {}
				Handled(fn) => {
					if item_enabled {
						$item_listeners = $item_listeners.append({ event: "click", kind: 1, policies: 0, handler: Tap(fn(key)) })
					}
					if props.enabled {
						$item_listeners = $item_listeners.append({
							event: "key-down",
							kind: 1,
							policies: 0,
							handler: Filter(
								|raw| match Primitive.decode_key(raw) {
									Ok(key_ev) => match FluentControls.step_radio_selection(enabled_entries, props.selected, key_ev) {
										Ok(next_key) => Ok(fn(next_key))
										Err(_) => Err(Ignore)
									}
									Err(_) => Err(Ignore)
								},
							),
						})
					}
				}
			}
			var $item_attrs = [
				attr("spec-choice-key", key),
				attr("layout-dir", "row"),
				attr("layout-gap", "8"),
				attr("layout-pad", "0,6,0,6"),
				attr("layout-align", "center"),
				attr("layout-min-h", "32"),
				attr("border-color", "@subtle.transparent"),
				attr("focus-border-color", "@stroke.focus.outer"),
				attr("border-width", "1"),
				attr("radius", "7"),
				attr("a11y-role", "radio"),
				attr("a11y-checked", Look.bool_word(is_selected)),
				attr("focusable", Look.bool_word(item_enabled)),
				attr("cursor", if (item_enabled) "pointer" else "default"),
			]
			if !label.is_empty() {
				$item_attrs = $item_attrs.append(attr("a11y-name", label))
			}
			if !item_enabled {
				$item_attrs = $item_attrs.append(attr("a11y-disabled", "true"))
			}
			if item_enabled {
				$item_attrs = $item_attrs.append(attr("a11y-actions", "click,focus"))
			}
			$kids = $kids.append(
				TeaRuntime.elem({
					tag: "prim-box",
					key: Key(key),
					attrs: $item_attrs,
					props: [],
					listeners: $item_listeners,
					focus_name: Unnamed,
					children: [
						circle,
						TeaRuntime.elem({
							tag: "prim-text",
							key: NoKey,
							attrs: [attr("text-style", "body"), attr("color", if (item_enabled) "@text.primary" else "@text.disabled"), attr("state-inherit", "parent")],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [TeaRuntime.text(label)],
						}),
					],
				}),
			)
		}
		var $group_attrs = [
			attr("spec-kind", "radio-group"),
			attr("spec-selected", props.selected),
			attr("layout-dir", "column"),
			attr("layout-gap", "8"),
			attr("layout-w", "100%"),
			attr("a11y-role", "group"),
		]
		if !props.label.is_empty() {
			$group_attrs = $group_attrs.append(attr("a11y-name", props.label))
		}
		if !props.enabled {
			$group_attrs = $group_attrs.append(attr("a11y-disabled", "true"))
		}
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: $group_attrs,
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: $kids,
		})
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
		TeaRuntime.island({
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
		TeaRuntime.island({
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
						TeaRuntime.elem({
							tag: "prim-text",
							key: NoKey,
							attrs: [attr("layout-margin", "0,0,4,0"), attr("text-style", "body"), attr("text-tone", "primary"), attr("text-align", "start"), attr("text-wrap", "wrap")],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [TeaRuntime.text(props.label)],
						}),
					)
				}
			}
		}
		tab_nodes = items.map(
			|Tab.({ key, label, badge: b, icon: ic, closable, on_close, dirty })| {
				is_selected = props.selected == key
				fg_rest = if (is_selected) "@tab.selected.text" else "@tab.text"
				fg_hover = if (is_selected) "@tab.selected.text" else "@text.primary"
				fg_pressed = match props.style {
					Segmented | Document => if (is_selected) "@tab.selected.text" else "@text.tertiary"
					Underline => if (is_selected) "@text.secondary" else "@text.tertiary"
				}
				var $row_kids = []
				glyph_str = match ic {
					IconGlyph(g) => FluentControls.glyph_to_str(g)
					_ => ""
				}
				if !glyph_str.is_empty() {
					$row_kids = $row_kids.append(
						TeaRuntime.elem({
							tag: "prim-text",
							key: NoKey,
							attrs: [
								attr("layout-margin", "0,8,0,0"),
								attr("layout-shrink", "0"),
								attr("font-family", "Segoe Fluent Icons"),
								attr("font-size", "16"),
								attr("color", fg_rest),
								attr("hover-color", fg_hover),
								attr("pressed-color", fg_pressed),
								attr("text-align", "center"),
								attr("text-wrap", "nowrap"),
							],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [TeaRuntime.text(glyph_str)],
						}),
					)
				}
				$row_kids = $row_kids.append(
					TeaRuntime.elem({
						tag: "prim-text",
						key: NoKey,
						attrs: [
							attr("layout-shrink", "0"),
							attr("text-style", if (is_selected) "body-strong" else "body"),
							attr("color", fg_rest),
							attr("hover-color", fg_hover),
							attr("pressed-color", fg_pressed),
							attr("text-align", "center"),
							attr("text-wrap", "nowrap"),
						],
						props: [],
						listeners: [],
						focus_name: Unnamed,
						children: [TeaRuntime.text(label)],
					}),
				)
				if props.style == Document and dirty {
					$row_kids = $row_kids.append(
						TeaRuntime.elem({
							tag: "prim-box",
							key: NoKey,
							attrs: [attr("layout-w", "6"), attr("layout-h", "6"), attr("layout-margin", "0,0,0,6"), attr("layout-shrink", "0"), attr("fill", "@accent.default"), attr("radius", "3")],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [],
						}),
					)
				}
				match b {
					NoBadge => {}
					Badge(badge_t) if !badge_t.is_empty() => {
						$row_kids = $row_kids.append(
							TeaRuntime.elem({
								tag: "prim-box",
								key: NoKey,
								attrs: [
									attr("layout-dir", "row"),
									attr("layout-pad", "1,6,1,6"),
									attr("layout-margin", "0,0,0,6"),
									attr("layout-align", "center"),
									attr("layout-justify", "center"),
									attr("layout-min-w", "18"),
									attr("layout-min-h", "18"),
									attr("layout-shrink", "0"),
									attr("fill", if (is_selected) "@badge.accent.fill" else "@badge.secondary.fill"),
									attr("border-color", if (is_selected) "@badge.accent.border" else "@badge.secondary.border"),
									attr("border-width", "1"),
									attr("radius", "999"),
								],
								props: [],
								listeners: [],
								focus_name: Unnamed,
								children: [
									TeaRuntime.elem({
										tag: "prim-text",
										key: NoKey,
										attrs: [attr("text-style", "badge"), attr("color", if (is_selected) "@badge.accent.text" else "@badge.secondary.text"), attr("text-align", "center"), attr("text-wrap", "nowrap")],
										props: [],
										listeners: [],
										focus_name: Unnamed,
										children: [TeaRuntime.text(badge_t)],
									}),
								],
							}),
						)
					}
					Badge(_) => {}
				}
				if closable {
					close_ls = match on_close {
						NotClosable => []
						OnClose(m) => [{ event: "click", kind: 1, policies: 0, handler: Tap(m) }]
					}
					$row_kids = $row_kids.append(
						TeaRuntime.elem({
							tag: "prim-box",
							key: NoKey,
							attrs: [
								attr("spec-kind", "tab-close"),
								attr("layout-dir", "row"),
								attr("layout-align", "center"),
								attr("layout-justify", "center"),
								attr("layout-w", "22"),
								attr("layout-h", "22"),
								attr("layout-margin", "0,0,0,6"),
								attr("layout-shrink", "0"),
								attr("fill", "@subtle.transparent"),
								attr("hover-fill", "@subtle.secondary"),
								attr("pressed-fill", "@subtle.tertiary"),
								attr("focus-border-color", "@stroke.focus.outer"),
								attr("border-width", "1"),
								attr("radius", "4"),
								attr("cursor", "pointer"),
								attr("focusable", "true"),
								attr("a11y-role", "button"),
								attr("a11y-name", "Close ${label}"),
								attr("a11y-actions", "click,focus"),
							],
							props: [],
							listeners: close_ls,
							focus_name: Unnamed,
							children: [
								TeaRuntime.elem({
									tag: "prim-text",
									key: NoKey,
									attrs: [attr("font-family", "Segoe Fluent Icons"), attr("font-size", "10"), attr("color", "@text.secondary"), attr("text-align", "center"), attr("text-wrap", "nowrap")],
									props: [],
									listeners: [],
									focus_name: Unnamed,
									children: [TeaRuntime.text("\u(E711)")],
								}),
							],
						}),
					)
				}
				content_pad = match props.style {
					Underline | Segmented => "@space.pad-y,@space.pad-x"
					Document => "4,@space.pad-x,4,@space.pad-x"
				}
				indicator = match props.style {
					Underline => [
						TeaRuntime.elem({
							tag: "prim-box",
							key: NoKey,
							attrs: [
								attr("layout-w", "100%"),
								attr("layout-h", "3"),
								attr("fill", if (is_selected) "@tab.selected.indicator" else "@subtle.transparent"),
								attr("radius", "1.5"),
							],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [],
						}),
					]
					Segmented | Document => []
				}
				(tab_fill, tab_hover, tab_pressed, tab_border, tab_radius) = match props.style {
					Underline => ("@subtle.transparent", "@subtle.secondary", "@subtle.tertiary", "@subtle.transparent", "4")
					Segmented =>
						if is_selected {
							("@tab.selected.fill", "@tab.selected.fill", "@tab.selected.fill", "@stroke.control.default", "4")
						} else {
							("@subtle.transparent", "@subtle.secondary", "@subtle.tertiary", "@subtle.transparent", "4")
						}
					Document =>
						if is_selected {
							("@card.default", "@card.default", "@card.default", "@stroke.divider", "6")
						} else {
							("@subtle.transparent", "@subtle.secondary", "@subtle.tertiary", "@subtle.transparent", "6")
						}
				}
				tab_listeners = match props.on_select {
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
						{ event: "a11y-action", kind: 1, policies: 0, handler: Tap(fn(key)) },
					]
				}
				TeaRuntime.elem({
					tag: "prim-box",
					key: Key(key),
					attrs: [
						attr("spec-choice-key", key),
						attr("layout-dir", "column"),
						attr("layout-align", "center"),
						attr("layout-shrink", "0"),
						attr("fill", tab_fill),
						attr("hover-fill", tab_hover),
						attr("pressed-fill", tab_pressed),
						attr("border-color", tab_border),
						attr("focus-border-color", "@stroke.focus.outer"),
						attr("border-width", "1"),
						attr("radius", tab_radius),
						attr("cursor", "pointer"),
						attr("focusable", "true"),
						attr("a11y-role", "tab"),
						attr("a11y-name", label),
						attr("a11y-selected", Look.bool_word(is_selected)),
						attr("a11y-actions", "click,select,focus"),
					],
					props: [],
					listeners: tab_listeners,
					focus_name: Unnamed,
					children: [
						TeaRuntime.elem({
							tag: "prim-box",
							key: NoKey,
							attrs: [attr("layout-dir", "row"), attr("layout-align", "center"), attr("layout-justify", "center"), attr("layout-pad", content_pad), attr("layout-min-h", "30")],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: $row_kids,
						}),
					].concat(indicator),
				})
			},
		)
		add_btn = match props.on_add {
			NoAdd => empty()
			OnAdd(m) =>
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [
						attr("spec-kind", "tab-add"),
						attr("layout-dir", "row"),
						attr("layout-align", "center"),
						attr("layout-justify", "center"),
						attr("layout-w", "32"),
						attr("layout-h", "28"),
						attr("layout-margin", "0,0,0,4"),
						attr("layout-shrink", "0"),
						attr("fill", "@subtle.transparent"),
						attr("hover-fill", "@subtle.secondary"),
						attr("pressed-fill", "@subtle.tertiary"),
						attr("focus-border-color", "@stroke.focus.outer"),
						attr("border-width", "1"),
						attr("radius", "4"),
						attr("cursor", "pointer"),
						attr("focusable", "true"),
						attr("a11y-role", "button"),
						attr("a11y-name", props.add_tooltip),
						attr("a11y-actions", "click,focus"),
						attr("tooltip", props.add_tooltip),
					],
					props: [],
					listeners: [{ event: "click", kind: 1, policies: 0, handler: Tap(m) }],
					focus_name: Unnamed,
					children: [
						TeaRuntime.elem({
							tag: "prim-text",
							key: NoKey,
							attrs: [attr("font-family", "Segoe Fluent Icons"), attr("font-size", "12"), attr("color", "@text.primary"), attr("text-align", "center"), attr("text-wrap", "nowrap")],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [TeaRuntime.text("\u(E710)")],
						}),
					],
				})
		}
		row_paint_attrs = match props.style {
			Underline => []
			Segmented => [attr("fill", "@tab.track.fill"), attr("border-color", "@tab.track.border"), attr("border-width", "1"), attr("radius", "6"), attr("layout-pad", "2")]
			Document => [attr("border-color", "@stroke.divider"), attr("border-width", "0,0,1,0")]
		}
		tab_row = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [attr("layout-dir", "row"), attr("layout-align", "center"), attr("layout-gap", "2"), attr("layout-w", "100%")].concat(row_paint_attrs),
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: tab_nodes.append(add_btn).append(props.trailing),
		})
		strip = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("spec-kind", "tabs-strip"),
				attr("layout-dir", "column"),
				attr("layout-w", "100%"),
				attr("tab-style", Look.tab_style_word(props.style)),
				attr("overflow-picker", Look.bool_word(props.overflow_picker)),
				attr("spec-selected", props.selected),
				attr("a11y-role", "tab-list"),
				attr("a11y-name", props.label),
			],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: $header_nodes.append(tab_row),
		})
		tab_panel = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [attr("layout-dir", "column"), attr("layout-align", "stretch"), attr("layout-w", "100%"), attr("a11y-role", "tab-panel")],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [page],
		})
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("layout-dir", "column"),
				attr("layout-align", "stretch"),
				attr("layout-w", "100%"),
				attr("spec-kind", "tabs"),
				attr("spec-label", props.label),
				attr("spec-selected", props.selected),
			],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [strip, tab_panel],
		})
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
		row_h = collection_row_height(props.density)
		tracks = encode_column_tracks(props.columns, Bool.False)
		total_min_w = columns_min_width(props.columns, Bool.False)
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
						TeaRuntime.elem({
							tag: "prim-box",
							key: Key("group:${key}"),
							attrs: [
								attr("spec-kind", "list-group"),
								attr("spec-row-key", key),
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
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [
								TeaRuntime.elem({
									tag: "prim-text",
									key: NoKey,
									attrs: [attr("text-style", "caption-strong"), attr("color", "@grid.header.text"), attr("text-wrap", "ellipsis")],
									props: [],
									listeners: [],
									focus_name: Unnamed,
									children: [TeaRuntime.text(label)],
								}),
							],
						}),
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
								.append({ event: "click", kind: 1, policies: 0, handler: Tap(m) })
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
								kind: 5,
								policies: 0,
								handler: Bool(|b| fn(if (b) Hovered(key) else NoHover)),
							})
						}
					}
					row_cells = tea_list_row_cells(props.columns, props.cell_font, cells, row_icon, is_sel, is_table)
					$scroll_kids = $scroll_kids.append(
						TeaRuntime.elem({
							tag: "prim-box",
							key: Key("row:${key}"),
							attrs: [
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
								attr("a11y-selected", Look.bool_word(is_sel)),
								attr("a11y-actions", "select,click"),
							],
							props: [],
							listeners: $row_listeners,
							focus_name: Unnamed,
							children: row_cells,
						}),
					)
				}
			}
		}
		var $vp_listeners = []
		match props.multi_selection {
			MultiMode({ selected, on_select }) => {
				match on_select {
					Ignored => {}
					Handled(fn) => {
						$vp_listeners = $vp_listeners.append({ event: "spec-select-clear", kind: 1, policies: 0, handler: Tap(fn(Set.empty())) })
						if props.enabled {
							cur_sel = { focus: Nowhere, anchor: Nowhere, selected: selected.to_list() }
							$vp_listeners = $vp_listeners.append({
								event: "key-down",
								kind: 1,
								policies: 0,
								handler: Filter(
									|raw| match Primitive.decode_key(raw) {
										Ok(key_ev) => match FluentCollections.step_list_selection(row_keys, cur_sel, Extended, 4, key_ev) {
											Ok(next) => Ok(fn(Set.from_list(next.selected)))
											Err(_) => Err(Ignore)
										}
										Err(_) => Err(Ignore)
									},
								),
							})
						}
					}
				}
			}
			SingleMode => {
				match props.on_select {
					Ignored => {}
					Handled(fn) => {
						$vp_listeners = $vp_listeners.append({ event: "spec-select-clear", kind: 1, policies: 0, handler: Tap(fn(NoSelection)) })
						if props.enabled {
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
									|raw| match Primitive.decode_key(raw) {
										Ok(key_ev) => match FluentCollections.step_list_selection(row_keys, cur_sel, Single, 4, key_ev) {
											Ok(next) => match next.selected.first() {
												Ok(k) => Ok(fn(Selected(k)))
												Err(_) => Err(Ignore)
											}
											Err(_) => Err(Ignore)
										}
										Err(_) => Err(Ignore)
									},
								),
							})
						}
					}
				}
			}
		}
		viewport = TeaRuntime.elem({
			tag: "prim-scroll",
			key: NoKey,
			attrs: [
				attr("spec-kind", "collection-viewport"),
				attr("scroll-axis", "both"),
				attr("layout-dir", "column"),
				attr("layout-w", "100%"),
				attr("layout-h", "100%"),
				attr("focusable", Look.bool_word(props.enabled)),
			],
			props: [],
			listeners: $vp_listeners,
			focus_name: Unnamed,
			children: $scroll_kids,
		})
		(root_h_attrs, root_wrap_attrs) = collection_root_attrs(props.height, props.visible_rows, row_h, !props.columns.is_empty())
		var $root_attrs = [
			attr("spec-kind", "list-view"),
			attr("spec-selected", spec_selected),
			attr("label-visibility", label_visibility_word(props.label_visibility)),
			attr("layout-dir", "column"),
			attr("layout-w", "100%"),
			attr("fill", "@grid.bg"),
			attr("border-color", "@grid.border"),
			attr("border-width", "1"),
			attr("radius", "4"),
			attr("clip", "true"),
			attr("a11y-role", if (is_table) "table" else "list"),
			attr("a11y-multi-select", Look.bool_word(is_multi)),
		]
			.concat(root_h_attrs)
			.concat(root_wrap_attrs)
		if !props.label.is_empty() {
			$root_attrs = $root_attrs.append(attr("a11y-name", props.label))
		}
		if !props.enabled {
			$root_attrs = $root_attrs.append(attr("a11y-disabled", "true"))
		}
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: $root_attrs,
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [viewport],
		})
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
	list_row = |props, cells| ListRow({ key: props.key, icon: IconInternal.command_icon_wire(props.icon), cells })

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
		row_h = collection_row_height(props.density)
		entries = items.map(|it| { key: it.key, parent: it.parent, expanded: it.expanded })
		visible_rows = FluentCollections.flatten_tree_visible(entries) ?? []
		var $by_key = Dict.empty()
		for it in items {
			$by_key = $by_key.insert(it.key, it)
		}
		item_map = $by_key
		spec_expanded = Str.join_with(visible_rows.keep_if(|r| r.has_children and r.is_expanded).map(|r| r.key), ",")
		spec_all = Str.join_with(visible_rows.map(|r| r.key), ",")
		spec_selected = match props.selected {
			Selected(k) if visible_rows.any(|r| r.key == k) => k
			_ => ""
		}
		row_elems = visible_rows.map(
			|vrow| {
				item = item_map.get(vrow.key) ?? FluentCollections.TreeItem.{ key: vrow.key, label: vrow.key, parent: vrow.parent, expanded: vrow.is_expanded, icon: "", icon_tone: Secondary, tone: Primary, metadata: "", badge: NoBadge, status: NoStatus, tooltip: "" }
				is_sel = props.selected == Selected(vrow.key)
				pill = TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [
						attr("layout-w", "3"),
						attr("layout-h", "16"),
						attr("radius", "1.5"),
						attr("layout-shrink", "0"),
						attr("fill", if (is_sel) "@accent.default" else "#00000000"),
					],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [],
				})
				indent = TeaRuntime.elem({ tag: "prim-box", key: NoKey, attrs: [attr("layout-w", (vrow.depth * 24).to_str()), attr("layout-shrink", "0")], props: [], listeners: [], focus_name: Unnamed, children: [] })
				chevron =
					if vrow.has_children {
						chev_ls = match props.on_expand {
							Ignored => []
							Handled(fn) => [{ event: "click", kind: 1, policies: 0, handler: Tap(fn({ key: vrow.key, expansion: if (vrow.is_expanded) Collapsed else Expanded })) }]
						}
						TeaRuntime.elem({
							tag: "prim-box",
							key: NoKey,
							attrs: [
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
							props: [],
							listeners: chev_ls,
							focus_name: Unnamed,
							children: [
								TeaRuntime.elem({
									tag: "prim-text",
									key: NoKey,
									attrs: [attr("font-family", "Segoe Fluent Icons"), attr("font-size", "12"), attr("color", "@text.secondary")],
									props: [],
									listeners: [],
									focus_name: Unnamed,
									children: [TeaRuntime.text(FluentCollections.tree_chevron_glyph(vrow))],
								}),
							],
						})
					} else {
						TeaRuntime.elem({ tag: "prim-box", key: NoKey, attrs: [attr("layout-w", "24"), attr("layout-h", "24"), attr("layout-shrink", "0"), attr("pick", "none"), attr("a11y-hidden", "true")], props: [], listeners: [], focus_name: Unnamed, children: [] })
					}
				var $row_kids = [pill, indent, chevron]
				if item.icon.starts_with("glyph:") {
					$row_kids = $row_kids.append(
						TeaRuntime.elem({
							tag: "prim-text",
							key: NoKey,
							attrs: [attr("font-family", "Segoe Fluent Icons"), attr("font-size", "16"), attr("color", semantic_text_color_token(item.icon_tone)), attr("layout-shrink", "0"), attr("a11y-hidden", "true")],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [TeaRuntime.text(item.icon.drop_prefix("glyph:"))],
						}),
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
					TeaRuntime.elem({
						tag: "prim-text",
						key: NoKey,
						attrs: [attr("text-style", "body"), attr("color", semantic_text_color_token(item.tone)), attr("text-wrap", "ellipsis"), attr("layout-grow", "1"), attr("layout-min-w", "0")],
						props: [],
						listeners: [],
						focus_name: Unnamed,
						children: [TeaRuntime.text(item.label)],
					}),
				)
				match item.badge {
					Badge({ label: badge_label, tone: badge_tone }) if !badge_label.is_empty() => {
						$row_kids = $row_kids.append(
							TeaRuntime.elem({
								tag: "prim-box",
								key: NoKey,
								attrs: [
									attr("layout-dir", "row"),
									attr("layout-align", "center"),
									attr("layout-justify", "center"),
									attr("layout-h", "19"),
									attr("layout-pad", "0,6"),
									attr("radius", "4"),
									attr("layout-shrink", "0"),
									attr("fill", FluentCollections.tree_badge_fill_token(badge_tone)),
								],
								props: [],
								listeners: [],
								focus_name: Unnamed,
								children: [
									TeaRuntime.elem({
										tag: "prim-text",
										key: NoKey,
										attrs: [attr("text-style", "caption"), attr("color", FluentCollections.tree_badge_text_token(badge_tone))],
										props: [],
										listeners: [],
										focus_name: Unnamed,
										children: [TeaRuntime.text(badge_label)],
									}),
								],
							}),
						)
					}
					_ => {}
				}
				if !item.metadata.is_empty() {
					$row_kids = $row_kids.append(
						TeaRuntime.elem({
							tag: "prim-text",
							key: NoKey,
							attrs: [attr("text-style", "caption"), attr("color", "@text.secondary"), attr("text-tabular", "true"), attr("layout-shrink", "0")],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [TeaRuntime.text(item.metadata)],
						}),
					)
				}
				match item.status {
					Status({ icon: status_icon, tone: status_tone, tooltip: status_tooltip }) if !status_icon.is_empty() => {
						var $status_attrs = [
							attr("layout-shrink", "0"),
							attr("a11y-hidden", "true"),
						]
						if !status_tooltip.is_empty() {
							$status_attrs = $status_attrs.append(attr("tooltip", status_tooltip))
						}
						if status_icon.starts_with("glyph:") {
							$row_kids = $row_kids.append(
								TeaRuntime.elem({
									tag: "prim-text",
									key: NoKey,
									attrs: [attr("font-family", "Segoe Fluent Icons"), attr("font-size", "14"), attr("color", semantic_text_color_token(status_tone))].concat($status_attrs),
									props: [],
									listeners: [],
									focus_name: Unnamed,
									children: [TeaRuntime.text(status_icon.drop_prefix("glyph:"))],
								}),
							)
						} else {
							$row_kids = $row_kids.append(
								TeaRuntime.elem({
									tag: "prim-image",
									key: NoKey,
									attrs: [attr("src", status_icon), attr("layout-w", "14"), attr("layout-h", "14")].concat($status_attrs),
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
							.append({ event: "click", kind: 1, policies: 0, handler: Tap(m) })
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
				var $row_attrs = [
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
					attr("a11y-selected", Look.bool_word(is_sel)),
					attr("a11y-actions", if (vrow.has_children) "select,click,expand,collapse" else "select,click"),
				]
				if !item.tooltip.is_empty() {
					$row_attrs = $row_attrs.append(attr("tooltip", item.tooltip))
				}
				if vrow.has_children {
					$row_attrs = $row_attrs.append(attr("a11y-expanded", Look.bool_word(vrow.is_expanded)))
				}
				TeaRuntime.elem({
					tag: "prim-box",
					key: Key(vrow.key),
					attrs: $row_attrs,
					props: [],
					listeners: $row_listeners,
					focus_name: Unnamed,
					children: $row_kids,
				})
			},
		)
		var $vp_listeners = []
		match props.on_select {
			Ignored => {}
			Handled(fn) => {
				$vp_listeners = $vp_listeners.append({ event: "spec-select-clear", kind: 1, policies: 0, handler: Tap(fn(NoSelection)) })
				if props.enabled {
					cur_k = match props.selected {
						Selected(k) => k
						NoSelection => ""
					}
					$vp_listeners = $vp_listeners.append({
						event: "key-down",
						kind: 1,
						policies: 0,
						handler: Filter(
							|raw| match Primitive.decode_key(raw) {
								Ok(key_ev) => match FluentCollections.step_tree_key(visible_rows, cur_k, key_ev) {
									Ok(Select(next_k)) | Ok(Focus(next_k)) => Ok(fn(Selected(next_k)))
									_ => Err(Ignore)
								}
								Err(_) => Err(Ignore)
							},
						),
					})
				}
			}
		}
		viewport = TeaRuntime.elem({
			tag: "prim-scroll",
			key: NoKey,
			attrs: [
				attr("spec-kind", "collection-viewport"),
				attr("scroll-axis", "both"),
				attr("layout-dir", "column"),
				attr("layout-w", "100%"),
				attr("layout-h", "100%"),
				attr("focusable", Look.bool_word(props.enabled)),
			],
			props: [],
			listeners: $vp_listeners,
			focus_name: Unnamed,
			children: row_elems,
		})
		(root_h_attrs, root_wrap_attrs) = collection_root_attrs(props.height, props.visible_rows, row_h, Bool.False)
		var $root_attrs = [
			attr("spec-kind", "tree-view"),
			attr("spec-selected", spec_selected),
			attr("spec-expanded-keys", spec_expanded),
			attr("spec-all-keys", spec_all),
			attr("label-visibility", label_visibility_word(props.label_visibility)),
			attr("layout-dir", "column"),
			attr("layout-w", "100%"),
			attr("fill", "@grid.bg"),
			attr("border-color", "@grid.border"),
			attr("border-width", "1"),
			attr("radius", "4"),
			attr("clip", "true"),
			attr("a11y-role", "tree"),
		]
			.concat(root_h_attrs)
			.concat(root_wrap_attrs)
		if !props.label.is_empty() {
			$root_attrs = $root_attrs.append(attr("a11y-name", props.label))
		}
		if !props.enabled {
			$root_attrs = $root_attrs.append(attr("a11y-disabled", "true"))
		}
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: $root_attrs,
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [viewport],
		})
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
		row_h = collection_row_height(props.density)
		tracks = encode_column_tracks(props.columns, Bool.True)
		total_min_w = columns_min_width(props.columns, Bool.True)
		entries = nodes.map(|n| { key: n.key, parent: n.parent, expanded: n.expanded })
		visible_rows = FluentCollections.flatten_tree_visible(entries) ?? []
		var $by_key = Dict.empty()
		for n in nodes {
			$by_key = $by_key.insert(n.key, n)
		}
		node_map = $by_key
		spec_expanded = Str.join_with(visible_rows.keep_if(|r| r.has_children and r.is_expanded).map(|r| r.key), ",")
		spec_all = Str.join_with(visible_rows.map(|r| r.key), ",")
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
						.append({ event: "click", kind: 1, policies: 0, handler: Tap(m) })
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
				Handled(fn) => [{ event: "click", kind: 1, policies: 0, handler: Tap(fn({ key: vrow.key, expansion: if (vrow.is_expanded) Collapsed else Expanded })) }]
			}
			row_cells = tea_tree_grid_cells(props.columns, props.cell_font, vrow, node, is_sel, chev_listeners)
			var $row_attrs = [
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
				attr("a11y-role", "tree-item"),
				attr("a11y-name", row_name),
				attr("a11y-level", (vrow.depth + 1).to_str()),
				attr("a11y-pos-in-set", vrow.position.to_str()),
				attr("a11y-set-size", vrow.set_size.to_str()),
				attr("a11y-selected", Look.bool_word(is_sel)),
				attr("a11y-actions", if (vrow.has_children) "select,click,expand,collapse" else "select,click"),
			]
			if vrow.has_children {
				$row_attrs = $row_attrs.append(attr("a11y-expanded", Look.bool_word(vrow.is_expanded)))
			}
			$scroll_kids = $scroll_kids.append(
				TeaRuntime.elem({
					tag: "prim-box",
					key: Key(vrow.key),
					attrs: $row_attrs,
					props: [],
					listeners: $row_listeners,
					focus_name: Unnamed,
					children: row_cells,
				}),
			)
		}
		var $vp_listeners = []
		match props.on_select {
			Ignored => {}
			Handled(fn) => {
				$vp_listeners = $vp_listeners.append({ event: "spec-select-clear", kind: 1, policies: 0, handler: Tap(fn(NoSelection)) })
				if props.enabled {
					cur_k = match props.selected {
						Selected(k) => k
						NoSelection => ""
					}
					$vp_listeners = $vp_listeners.append({
						event: "key-down",
						kind: 1,
						policies: 0,
						handler: Filter(
							|raw| match Primitive.decode_key(raw) {
								Ok(key_ev) => match FluentCollections.step_tree_key(visible_rows, cur_k, key_ev) {
									Ok(Select(next_k)) | Ok(Focus(next_k)) => Ok(fn(Selected(next_k)))
									_ => Err(Ignore)
								}
								Err(_) => Err(Ignore)
							},
						),
					})
				}
			}
		}
		viewport = TeaRuntime.elem({
			tag: "prim-scroll",
			key: NoKey,
			attrs: [
				attr("spec-kind", "collection-viewport"),
				attr("scroll-axis", "both"),
				attr("layout-dir", "column"),
				attr("layout-w", "100%"),
				attr("layout-h", "100%"),
				attr("focusable", Look.bool_word(props.enabled)),
			],
			props: [],
			listeners: $vp_listeners,
			focus_name: Unnamed,
			children: $scroll_kids,
		})
		(root_h_attrs, root_wrap_attrs) = collection_root_attrs(props.height, props.visible_rows, row_h, !props.columns.is_empty())
		var $root_attrs = [
			attr("spec-kind", "tree-grid"),
			attr("spec-selected", spec_selected),
			attr("spec-expanded-keys", spec_expanded),
			attr("spec-all-keys", spec_all),
			attr("label-visibility", label_visibility_word(props.label_visibility)),
			attr("layout-dir", "column"),
			attr("layout-w", "100%"),
			attr("fill", "@grid.bg"),
			attr("border-color", "@grid.border"),
			attr("border-width", "1"),
			attr("radius", "4"),
			attr("clip", "true"),
			attr("a11y-role", "tree-grid"),
		]
			.concat(root_h_attrs)
			.concat(root_wrap_attrs)
		if !props.label.is_empty() {
			$root_attrs = $root_attrs.append(attr("a11y-name", props.label))
		}
		if !props.enabled {
			$root_attrs = $root_attrs.append(attr("a11y-disabled", "true"))
		}
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: $root_attrs,
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [viewport],
		})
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
		base_attrs = [
			attr("spec-kind", "file-drop-target"),
			attr("label", props.label),
			attr("a11y-name", props.label),
			attr("a11y-role", "region"),
			attr("drop-style", if (props.style == Borderless) "borderless" else "drop-zone"),
			attr("label-visibility", label_visibility_word(props.label_visibility)),
			attr("layout-dir", "column"),
			attr("layout-align", "stretch"),
			attr("layout-w", "100%"),
			attr("radius", props.radius.to_str()),
		]
		styled_attrs = match props.style {
			DropZone => base_attrs
				.append(attr("layout-gap", "6"))
				.append(attr("layout-pad", "12"))
				.append(attr("fill", "@layer.default"))
				.append(attr("border-color", "@stroke.control.default"))
				.append(attr("border-width", "1"))
			Borderless => base_attrs
		}
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: styled_attrs,
			props: [],
			listeners: [] |> add_files_listener("drop", props.on_files),
			focus_name: Unnamed,
			children: [content],
		})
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
			attrs: [
				attr("spec-kind", "asset-image"),
				attr("asset", path),
				attr("image-fit", if (props.fit == Contain) "contain" else "fill"),
				attr("layout-w", props.width.to_str()),
				attr("layout-h", props.height.to_str()),
			].concat(graphic_attrs(props.description)),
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
		(attrs, listeners) = surface_input(props.input)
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
			attrs: [
				attr("spec-kind", "image"),
				attr("width", props.width.to_str()),
				attr("height", props.height.to_str()),
				attr("fit", if (props.fit == Contain) "contain" else "fill"),
				attr("graphic-present", Look.bool_word(source != NoImage)),
				attr("image-fit", if (props.fit == Contain) "contain" else "fill"),
				attr("layout-w", props.width.to_str()),
				attr("layout-h", props.height.to_str()),
			].concat(graphic_attrs(props.description)).concat(attrs),
			props: [],
			listeners,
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
		(in_attrs, in_listeners) = surface_input(props.input)
		(clk_attrs, clk_listeners) = shader_clock_parts(props)
		width_str = match props.width {
			Fixed(dip) => dip.to_str()
			Fill => "100%"
		}
		attrs = [
			attr("spec-kind", "shader-view"),
			attr("shader", props.shader),
			attr("layout-w", width_str),
			attr("layout-h", props.height.to_str()),
			attr("texture", shader_texture(props.texture)),
			attr("second-texture", shader_texture(props.second_texture)),
			attr("parameters", encode_shader_params(props.parameters)),
			attr("sampling", if (props.sampling == Nearest) "nearest" else "linear"),
		]
			.concat(graphic_attrs(props.description))
			.concat(in_attrs)
			.concat(clk_attrs)
		raster_children = tea_shader_raster_child("0", props.texture).concat(tea_shader_raster_child("1", props.second_texture))
		TeaRuntime.elem({
			tag: "prim-image",
			key: NoKey,
			attrs,
			props: [],
			listeners: in_listeners.concat(clk_listeners),
			focus_name: Unnamed,
			children: raster_children,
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
		track =
			if props.checked {
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [
						attr("layout-dir", "row"),
						attr("layout-align", "center"),
						attr("layout-justify", "end"),
						attr("layout-pad", "0,4,0,4"),
						attr("layout-w", "40"),
						attr("layout-h", "20"),
						attr("layout-shrink", "0"),
						attr("fill", "@toggle.on.fill"),
						attr("hover-fill", "@accent.secondary"),
						attr("pressed-fill", "@accent.tertiary"),
						attr("disabled-fill", "@accent.disabled"),
						attr("border-color", "@toggle.on.fill"),
						attr("hover-border-color", "@accent.secondary"),
						attr("pressed-border-color", "@accent.tertiary"),
						attr("disabled-border-color", "@accent.disabled"),
						attr("border-width", "1"),
						attr("radius", "10"),
						attr("state-inherit", "parent"),
					],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [
						TeaRuntime.elem({
							tag: "prim-box",
							key: NoKey,
							attrs: [attr("layout-w", "12"), attr("layout-h", "12"), attr("layout-shrink", "0"), attr("fill", "@toggle.on.knob"), attr("disabled-fill", "@text.on-accent.disabled"), attr("radius", "6"), attr("state-inherit", "parent")],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [],
						}),
					],
				})
			} else {
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [
						attr("layout-dir", "row"),
						attr("layout-align", "center"),
						attr("layout-justify", "start"),
						attr("layout-pad", "0,3,0,3"),
						attr("layout-w", "40"),
						attr("layout-h", "20"),
						attr("layout-shrink", "0"),
						attr("fill", "@toggle.off.fill"),
						attr("hover-fill", "@control.alt.tertiary"),
						attr("pressed-fill", "@control.alt.quaternary"),
						attr("disabled-fill", "@subtle.disabled"),
						attr("border-color", "@toggle.off.border"),
						attr("hover-border-color", "@toggle.off.border"),
						attr("pressed-border-color", "@toggle.off.border"),
						attr("disabled-border-color", "@stroke.control.strong.disabled"),
						attr("border-width", "1"),
						attr("radius", "10"),
						attr("state-inherit", "parent"),
					],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [
						TeaRuntime.elem({
							tag: "prim-box",
							key: NoKey,
							attrs: [attr("layout-w", "12"), attr("layout-h", "12"), attr("layout-shrink", "0"), attr("fill", "@toggle.off.knob"), attr("disabled-fill", "@text.disabled"), attr("radius", "6"), attr("state-inherit", "parent")],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [],
						}),
					],
				})
			}
		var $listeners = []
		match props.on_change {
			Ignored => {}
			Handled(fn) => {
				next = if (props.enabled) !props.checked else props.checked
				$listeners = $listeners
					.append({ event: "click", kind: 1, policies: 0, handler: Tap(fn(next)) })
					.append({
						event: "key-down",
						kind: 1,
						policies: 0,
						handler: Filter(
							|raw| match Primitive.decode_key(raw) {
								Ok({ key, .. }) if props.enabled and (key == " " or key == "Enter") => Ok(fn(!props.checked))
								_ => Err(Ignore)
							},
						),
					})
			}
		}
		var $attrs = [
			attr("spec-kind", "toggle-switch"),
			attr("layout-dir", "row"),
			attr("layout-gap", "12"),
			attr("layout-pad", "0,6,0,6"),
			attr("layout-align", "center"),
			attr("layout-min-h", "32"),
			attr("border-color", "@subtle.transparent"),
			attr("focus-border-color", "@stroke.focus.outer"),
			attr("border-width", "1"),
			attr("radius", "7"),
			attr("a11y-role", "checkbox"),
			attr("a11y-checked", Look.bool_word(props.checked)),
			attr("focusable", Look.bool_word(props.enabled)),
			attr("cursor", if (props.enabled) "pointer" else "default"),
		]
		if !title.is_empty() {
			$attrs = $attrs.append(attr("a11y-name", title))
		}
		if !props.enabled {
			$attrs = $attrs.append(attr("a11y-disabled", "true"))
		} else {
			$attrs = $attrs.append(attr("a11y-actions", "click,focus"))
		}
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: $attrs,
			props: [],
			listeners: $listeners,
			focus_name: Unnamed,
			children: [
				track,
				TeaRuntime.elem({
					tag: "prim-text",
					key: NoKey,
					attrs: [attr("text-style", "body"), attr("color", if (props.enabled) "@text.primary" else "@text.disabled"), attr("state-inherit", "parent")],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [TeaRuntime.text(title)],
				}),
			],
		})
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
		domain = normalize_i32_domain(props.range, props.step)
		clamped = value.max(domain.min).min(domain.max)
		span = (domain.max - domain.min).max(1).to_f64()
		pct = ((clamped - domain.min).to_f64() / span * 100.0).max(0.0).min(100.0)
		pct_str = "${pct.to_str()}%"
		thumb_inset = "0,,,${pct_str}"
		dot_scale = if (props.enabled) "0.86" else "1.167"
		inner_dot = TeaRuntime.elem({
			tag: "prim-shape",
			key: NoKey,
			attrs: [
				attr("layout-w", "12"),
				attr("layout-h", "12"),
				attr("shape-kind", "circle"),
				attr("fill", if (props.enabled) "@slider.thumb.inner" else "@slider.disabled.fill"),
				attr("hover-fill", "@slider.thumb.inner.hover"),
				attr("pressed-fill", "@slider.thumb.inner.pressed"),
				attr("scale", dot_scale),
				attr("state-inherit", "parent"),
			],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [],
		})
		thumb = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("layout-dir", "stack"),
				attr("layout-align", "center"),
				attr("layout-justify", "center"),
				attr("layout-pos", "absolute"),
				attr("layout-margin", "5,0,0,-11"),
				attr("layout-w", "22"),
				attr("layout-h", "22"),
				attr("layout-inset", thumb_inset),
				attr("fill", "@slider.thumb.fill"),
				attr("border-color", if (props.enabled) "@slider.thumb.border" else "@slider.thumb.fill"),
				attr("border-width", "1"),
				attr("radius", "11"),
				attr("cursor", if (props.enabled) "ew-resize" else "default"),
				attr("state-inherit", "parent"),
			],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [inner_dot],
		})
		var $track_listeners = []
		var $root_listeners = []
		match props.on_change {
			Ignored => {}
			Handled(fn) => {
				if props.enabled {
					$track_listeners = $track_listeners
						.append({
							event: "pointer-down",
							kind: 1,
							policies: 0,
							handler: Filter(
								|raw| match Primitive.decode_pointer(raw) {
									Ok(ptr) if ptr.button == 0 => Ok(fn(i32_from_frac(ptr.x_frac, domain)))
									_ => Err(Ignore)
								},
							),
						})
						.append({
							event: "pointer-move",
							kind: 1,
							policies: 0,
							handler: Filter(
								|raw| match Primitive.decode_pointer(raw) {
									Ok(ptr) if ptr.button == 0 => Ok(fn(i32_from_frac(ptr.x_frac, domain)))
									_ => Err(Ignore)
								},
							),
						})
					$root_listeners = $root_listeners
						.append({
							event: "key-down",
							kind: 1,
							policies: 0,
							handler: Filter(
								|raw| match Primitive.decode_key(raw) {
									Ok(key_ev) => match FluentControls.step_slider_key(clamped, key_ev, domain) {
										Ok(next_val) => Ok(fn(next_val))
										Err(_) => Err(Ignore)
									}
									Err(_) => Err(Ignore)
								},
							),
						})
						.append({
							event: "a11y-action",
							kind: 1,
							policies: 0,
							handler: Filter(
								|raw| match Primitive.decode_a11y_action(raw) {
									Ok(act) => match FluentControls.apply_a11y_single_slider_action(clamped, act, domain) {
										Ok(next_val) => Ok(fn(next_val))
										Err(_) => Err(Ignore)
									}
									Err(_) => Err(Ignore)
								},
							),
						})
				}
			}
		}
		travel_overlay = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [attr("layout-dir", "stack"), attr("layout-pos", "absolute"), attr("layout-inset", "0,9,0,9"), attr("state-inherit", "parent")],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [
						attr("layout-pos", "absolute"),
						attr("layout-inset", "14,,,0"),
						attr("layout-margin", "0,0,0,-9"),
						attr("layout-w", pct_str),
						attr("layout-h", "4"),
						attr("fill", if (props.enabled) "@slider.fill" else "@slider.disabled.fill"),
						attr("hover-fill", "@slider.fill.hover"),
						attr("pressed-fill", "@slider.fill.pressed"),
						attr("radius", "2"),
						attr("state-inherit", "parent"),
					],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [],
				}),
				thumb,
			],
		})
		track = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("layout-dir", "stack"),
				attr("layout-w", "100%"),
				attr("layout-h", "32"),
				attr("border-color", "@subtle.transparent"),
				attr("focus-border-color", "@stroke.focus.outer"),
				attr("border-width", "1"),
				attr("radius", "4"),
				attr("cursor", if (props.enabled) "ew-resize" else "default"),
				attr("capture-pointer", "on-press"),
				attr("state-inherit", "parent"),
			],
			props: [],
			listeners: $track_listeners,
			focus_name: Unnamed,
			children: [
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [
						attr("layout-pos", "absolute"),
						attr("layout-inset", "14,0,,0"),
						attr("layout-h", "4"),
						attr("fill", if (props.enabled) "@slider.track" else "@slider.disabled.track"),
						attr("hover-fill", "@slider.track.hover"),
						attr("radius", "2"),
						attr("state-inherit", "parent"),
					],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [],
				}),
				travel_overlay,
			],
		})
		var $kids = []
		if props.label_visibility == Visible and !props.label.is_empty() {
			$kids = $kids.append(
				TeaRuntime.elem({
					tag: "prim-text",
					key: NoKey,
					attrs: [attr("text-style", "body"), attr("color", if (props.enabled) "@text.primary" else "@text.disabled")],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [TeaRuntime.text(props.label)],
				}),
			)
		}
		$kids = $kids.append(track)
		var $root_attrs = [
			attr("spec-kind", "slider"),
			attr("layout-dir", "column"),
			attr("layout-gap", "4"),
			attr("layout-w", "100%"),
			attr("focusable", Look.bool_word(props.enabled)),
			attr("a11y-role", "slider"),
			attr("a11y-value-min", domain.min.to_str()),
			attr("a11y-value-max", domain.max.to_str()),
			attr("a11y-value-step", domain.step.to_str()),
			attr("a11y-value-now", clamped.to_str()),
			attr("a11y-value-text", clamped.to_str()),
		]
		if !props.label.is_empty() {
			$root_attrs = $root_attrs.append(attr("a11y-name", props.label))
		}
		if !props.enabled {
			$root_attrs = $root_attrs.append(attr("a11y-disabled", "true"))
		} else {
			$root_attrs = $root_attrs.append(attr("a11y-actions", "increment,decrement,set-value,focus"))
		}
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: $root_attrs,
			props: [],
			listeners: $root_listeners,
			focus_name: if (props.reference.is_empty()) Unnamed else Named(props.reference),
			children: $kids,
		})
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
		slot_h = props.height.max(3)
		fill_token = progress_tone_token(props.tone)
		frac = FluentControls.progress_fraction(progress)
		bar_opacity = if (frac == Hidden) "0" else "1"
		pct_str = match frac {
			Fraction(f) => "${(f * 100.0).to_str()}%"
			_ => "0%"
		}
		inner_children = match frac {
			Indeterminate => [
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [attr("layout-pos", "absolute"), attr("layout-inset", "0,,,8%"), attr("layout-w", "40%"), attr("layout-h", "100%"), attr("fill", fill_token), attr("radius", "1.5")],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [],
				}),
			]
			Fraction(_) => [
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [
						attr("layout-pos", "absolute"),
						attr("layout-inset", "0,,,0"),
						attr("layout-w", pct_str),
						attr("layout-h", "100%"),
						attr("fill", fill_token),
						attr("radius", "1.5"),
						attr("transition", "width:167:ease-out"),
					],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [],
				}),
			]
			Hidden => []
		}
		var $attrs = [
			attr("spec-kind", "progress-bar"),
			attr("spec-progress", FluentControls.progress_word(progress)),
			attr("layout-dir", "stack"),
			attr("layout-w", "100%"),
			attr("layout-h", slot_h.to_str()),
			attr("opacity", bar_opacity),
			attr("a11y-role", "progress-bar"),
		]
		if !props.label.is_empty() {
			$attrs = $attrs.append(attr("a11y-name", props.label))
		}
		match frac {
			Fraction(f) => {
				pct_int = (f.to_f64() * 100.0).round_to_i64_try() ?? 0
				$attrs = $attrs
					.append(attr("a11y-value-min", "0"))
					.append(attr("a11y-value-max", "100"))
					.append(attr("a11y-value-now", pct_int.to_str()))
					.append(attr("a11y-value-text", "${pct_int.to_str()}%"))
			}
			Indeterminate => {
				$attrs = $attrs.append(attr("a11y-value-text", "Indeterminate"))
			}
			Hidden => {}
		}
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: $attrs,
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [attr("layout-pos", "absolute"), attr("layout-inset", "0,0,,0"), attr("layout-h", "3"), attr("fill", "@progress.track"), attr("radius", "1.5")],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [],
				}),
			].concat(inner_children),
		})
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
		sz = props.size.max(16).to_f32()
		stroke_w = (sz * 0.09375).max(3.0)
		ring_r = (sz - stroke_w) / 2.0
		frac = FluentControls.progress_fraction(progress)
		var $shape_attrs = [
			attr("layout-w", "100%"),
			attr("layout-h", "100%"),
			attr("shape-kind", "path"),
			attr("stroke-color", progress_tone_token(props.tone)),
			attr("stroke-cap", "round"),
			attr("pick", "none"),
		]
		match frac {
			Hidden => {
				$shape_attrs = $shape_attrs.append(attr("opacity", "0"))
			}
			Fraction(f) => {
				$shape_attrs = $shape_attrs
					.append(attr("shape-path", progress_ring_arc(sz, ring_r, f)))
					.append(attr("stroke-width", stroke_w.to_str()))
			}
			Indeterminate => {
				spin_tx = Primitive.encode_transform(Primitive.Transform2D.{ rotate_deg: 720.0 })
				spin_anim = Primitive.encode_transitions([{ prop: "transform", duration_ms: 1500, ease: Linear, repeat: Loop }])
				$shape_attrs = $shape_attrs
					.append(attr("shape-path", progress_ring_arc(sz, ring_r, 0.25)))
					.append(attr("stroke-width", stroke_w.to_str()))
					.append(attr("transform", spin_tx))
					.append(attr("transition", spin_anim))
			}
		}
		var $attrs = [
			attr("spec-kind", "progress-ring"),
			attr("spec-progress", FluentControls.progress_word(progress)),
			attr("layout-w", sz.to_str()),
			attr("layout-h", sz.to_str()),
			attr("a11y-role", "progress-bar"),
		]
		if !props.label.is_empty() {
			$attrs = $attrs.append(attr("a11y-name", props.label))
		}
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: $attrs,
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [
				TeaRuntime.elem({
					tag: "prim-shape",
					key: NoKey,
					attrs: $shape_attrs,
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [],
				}),
			],
		})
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
			TeaRuntime.elem({
				tag: "prim-text",
				key: NoKey,
				attrs: [attr("text-style", "body"), attr("color", if (props.enabled) "@text.primary" else "@text.disabled"), attr("text-align", "start"), attr("text-wrap", "wrap")],
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: [TeaRuntime.text(props.title)],
			}),
		]
		if !props.subtitle.is_empty() {
			$title_kids = $title_kids.append(
				TeaRuntime.elem({
					tag: "prim-text",
					key: NoKey,
					attrs: [attr("text-style", "caption"), attr("color", if (props.enabled) "@text.secondary" else "@text.disabled"), attr("text-align", "start"), attr("text-wrap", "wrap")],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [TeaRuntime.text(props.subtitle)],
				}),
			)
		}
		chevron_btn = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("layout-dir", "row"),
				attr("layout-align", "center"),
				attr("layout-justify", "center"),
				attr("layout-w", "32"),
				attr("layout-h", "32"),
				attr("layout-shrink", "0"),
				attr("fill", "@subtle.transparent"),
				attr("hover-fill", "@subtle.secondary"),
				attr("pressed-fill", "@subtle.tertiary"),
				attr("radius", "4"),
				attr("state-inherit", "parent"),
			],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [
				TeaRuntime.elem({
					tag: "prim-shape",
					key: NoKey,
					attrs: [
						attr("layout-w", "12"),
						attr("layout-h", "12"),
						attr("shape-kind", "path"),
						attr("shape-path", FluentControls.expander_chevron_path(props.expanded)),
						attr("stroke-color", if (props.enabled) "@text.primary" else "@text.disabled"),
						attr("stroke-width", "1.5"),
					],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [],
				}),
			],
		})
		var $header_listeners = []
		match props.on_toggle {
			Ignored => {}
			Handled(fn) => {
				if props.enabled {
					$header_listeners = $header_listeners
						.append({ event: "click", kind: 1, policies: 0, handler: Tap(fn(!props.expanded)) })
						.append({
							event: "key-down",
							kind: 1,
							policies: 0,
							handler: Filter(
								|raw| match Primitive.decode_key(raw) {
									Ok({ key, .. }) if key == " " or key == "Enter" => Ok(fn(!props.expanded))
									_ => Err(Ignore)
								},
							),
						})
						.append({
							event: "a11y-action",
							kind: 1,
							policies: 0,
							handler: Filter(
								|raw| match Primitive.decode_a11y_action(raw) {
									Ok(Click) => Ok(fn(!props.expanded))
									Ok(Expand) => Ok(fn(Bool.True))
									Ok(Collapse) => Ok(fn(Bool.False))
									_ => Err(Ignore)
								},
							),
						})
				}
			}
		}
		var $header_attrs = [
			attr("spec-kind", "expander"),
			attr("layout-dir", "row"),
			attr("layout-gap", "20"),
			attr("layout-pad", "5,8,5,16"),
			attr("layout-align", "center"),
			attr("layout-justify", "space-between"),
			attr("layout-w", "100%"),
			attr("layout-min-h", "42"),
			attr("fill", "@card.default"),
			attr("border-color", "@stroke.card.default"),
			attr("focus-border-color", "@stroke.focus.outer"),
			attr("border-width", "1"),
			attr("radius", "4"),
			attr("focusable", Look.bool_word(props.enabled)),
			attr("cursor", if (props.enabled) "pointer" else "default"),
			attr("a11y-role", "button"),
			attr("a11y-expanded", Look.bool_word(props.expanded)),
		]
		if !props.title.is_empty() {
			$header_attrs = $header_attrs.append(attr("a11y-name", props.title))
		}
		if !props.subtitle.is_empty() {
			$header_attrs = $header_attrs.append(attr("a11y-description", props.subtitle))
		}
		if !props.enabled {
			$header_attrs = $header_attrs.append(attr("a11y-disabled", "true"))
		} else {
			$header_attrs = $header_attrs.append(attr("a11y-actions", "click,focus"))
		}
		header = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: $header_attrs,
			props: [],
			listeners: $header_listeners,
			focus_name: Unnamed,
			children: [
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [attr("layout-dir", "column"), attr("layout-gap", "2"), attr("layout-grow", "1"), attr("layout-shrink", "1"), attr("state-inherit", "parent")],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: $title_kids,
				}),
				chevron_btn,
			],
		})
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
		label_id = FluentControls.text_field_a11y_id(props.label, "search-label")
		query_listeners = match props.on_submit {
			Ignored => []
			Handled(fn) => if (props.enabled) [{ event: "click", kind: 1, policies: 0, handler: Tap(fn(value)) }] else []
		}
		can_submit = match props.on_submit {
			Ignored => Bool.False
			Handled(_) => Bool.True
		}
		query_btn = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("layout-dir", "stack"),
				attr("layout-align", "center"),
				attr("layout-justify", "center"),
				attr("layout-w", "28"),
				attr("layout-h", "24"),
				attr("layout-margin", "0,0,0,4"),
				attr("layout-shrink", "0"),
				attr("fill", "@subtle.transparent"),
				attr("hover-fill", "@subtle.secondary"),
				attr("pressed-fill", "@subtle.tertiary"),
				attr("radius", "4"),
				attr("cursor", if (props.enabled and can_submit) "pointer" else "default"),
			],
			props: [],
			listeners: query_listeners,
			focus_name: Unnamed,
			children: [
				TeaRuntime.elem({
					tag: "prim-text",
					key: NoKey,
					attrs: [attr("font-family", "Segoe Fluent Icons"), attr("font-size", "12"), attr("color", if (props.enabled) "@text.secondary" else "@text.disabled"), attr("text-align", "center"), attr("text-wrap", "nowrap")],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [TeaRuntime.text("\u(E721)")],
				}),
			],
		})
		clear_btn =
			if props.enabled and !value.is_empty() {
				clear_ls = match props.on_input {
					Ignored => []
					Handled(fn) => [{ event: "click", kind: 1, policies: 0, handler: Tap(fn("")) }]
				}
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [
						attr("layout-dir", "stack"),
						attr("layout-align", "center"),
						attr("layout-justify", "center"),
						attr("layout-w", "28"),
						attr("layout-h", "24"),
						attr("layout-margin", "0,3,0,0"),
						attr("layout-shrink", "0"),
						attr("fill", "@subtle.transparent"),
						attr("hover-fill", "@subtle.secondary"),
						attr("pressed-fill", "@subtle.tertiary"),
						attr("radius", "4"),
						attr("cursor", "pointer"),
						attr("a11y-role", "button"),
						attr("a11y-name", "Clear search"),
					],
					props: [],
					listeners: clear_ls,
					focus_name: Unnamed,
					children: [
						TeaRuntime.elem({
							tag: "prim-text",
							key: NoKey,
							attrs: [attr("font-family", "Segoe Fluent Icons"), attr("font-size", "12"), attr("color", "@text.secondary"), attr("text-align", "center"), attr("text-wrap", "nowrap")],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [TeaRuntime.text("\u(E894)")],
						}),
					],
				})
			} else {
				empty()
			}
		var $edit_attrs = [
			attr("edit-value", value),
			attr("placeholder", props.placeholder),
			attr("edit-multiline", "false"),
			attr("edit-enabled", Look.bool_word(props.enabled)),
			attr("color", if (props.enabled) "@text.primary" else "@text.disabled"),
			attr("placeholder-color", if (props.enabled) "@field.placeholder" else "@text.disabled"),
			attr("selection-color", "@field.selection"),
			attr("caret-color", if (props.enabled) "@field.caret" else "@text.disabled"),
			attr("layout-pad", "5,4,6,4"),
			attr("layout-grow", "1"),
			attr("layout-shrink", "1"),
			attr("layout-min-h", "30"),
			attr("a11y-role", "searchbox"),
		]
		if !props.label.is_empty() {
			$edit_attrs = $edit_attrs.append(attr("a11y-name", props.label)).append(attr("a11y-labelled-by", label_id))
		}
		if !props.enabled {
			$edit_attrs = $edit_attrs.append(attr("a11y-disabled", "true"))
		}
		var $edit_listeners = []
			|> add_text_listener("input", props.on_input)
			|> add_text_listener("submit", props.on_submit)
		match props.on_input {
			Ignored => {}
			Handled(fn) => {
				if props.enabled {
					$edit_listeners = $edit_listeners.append({
						event: "key-down",
						kind: 1,
						policies: 0,
						handler: Filter(
							|raw| match Primitive.decode_key(raw) {
								Ok({ key: "Escape", .. }) => Ok(fn(""))
								_ => Err(Ignore)
							},
						),
					})
				}
			}
		}
		edit_node = TeaRuntime.elem({
			tag: "prim-text-edit",
			key: NoKey,
			attrs: $edit_attrs,
			props: [],
			listeners: $edit_listeners,
			focus_name: Unnamed,
			children: [],
		})
		field_box = TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("layout-dir", "stack"),
				attr("layout-w", "100%"),
				attr("layout-h", "32"),
				attr("layout-min-h", "32"),
				attr("fill", if (props.enabled) "@field.rest.fill" else "@field.disabled.fill"),
				attr("hover-fill", if (props.enabled) "@field.hover.fill" else "@field.disabled.fill"),
				attr("focus-fill", "@field.focused.fill"),
				attr("border-color", if (props.enabled) "@field.rest.border" else "@field.disabled.border"),
				attr("hover-border-color", "@field.hover.border"),
				attr("focus-border-color", "@field.focused.border"),
				attr("border-width", "1"),
				attr("radius", "4"),
				attr("clip", "true"),
			],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: [
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [attr("layout-dir", "row"), attr("layout-align", "center"), attr("layout-w", "100%"), attr("layout-h", "100%")],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [query_btn, edit_node, clear_btn],
				}),
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [attr("layout-pos", "absolute"), attr("layout-inset", ",0,0,0"), attr("layout-h", "1"), attr("fill", if (props.enabled) "@field.rest.bottom" else "@field.disabled.border")],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [],
				}),
			],
		})
		var $kids = []
		if !props.label.is_empty() {
			$kids = $kids.append(
				TeaRuntime.elem({
					tag: "prim-text",
					key: NoKey,
					attrs: [attr("text-style", "body"), attr("color", if (props.enabled) "@text.primary" else "@text.disabled"), attr("layout-margin", "0,0,4,0"), attr("a11y-id", label_id)],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [TeaRuntime.text(props.label)],
				}),
			)
		}
		$kids = $kids.append(field_box)
		var $outer_attrs = [attr("spec-kind", "search-box"), attr("layout-dir", "column"), attr("layout-w", "100%")]
		if !props.label.is_empty() {
			$outer_attrs = $outer_attrs.append(attr("a11y-name", props.label))
		}
		if !props.enabled {
			$outer_attrs = $outer_attrs.append(attr("a11y-disabled", "true"))
		}
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: $outer_attrs,
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: $kids,
		})
	}

	# --- BEGIN GENERATED CONTROLS ---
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
	# --- END GENERATED CONTROLS ---
}

attr : Str, Str -> TeaRuntime.Attr
attr = |name, value| { name, value }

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

add_bool_listener : List(TeaRuntime.Listener(msg)), Str, [Ignored, Handled(Bool -> msg)] -> List(TeaRuntime.Listener(msg))
add_bool_listener = |listeners, event, choice| match choice {
	Ignored => listeners
	Handled(fn) => listeners.append({ event, kind: 5, policies: 0, handler: Bool(fn) })
}

add_text_listener : List(TeaRuntime.Listener(msg)), Str, [Ignored, Handled(Str -> msg)] -> List(TeaRuntime.Listener(msg))
add_text_listener = |listeners, event, choice| match choice {
	Ignored => listeners
	Handled(fn) => listeners.append({ event, kind: 1, policies: 0, handler: Text(fn) })
}

add_i32_listener : List(TeaRuntime.Listener(msg)), Str, [Ignored, Handled(I32 -> msg)] -> List(TeaRuntime.Listener(msg))
add_i32_listener = |listeners, event, choice| match choice {
	Ignored => listeners
	Handled(fn) => listeners.append({ event, kind: 1, policies: 0, handler: Text(|raw| fn(I32.from_str(raw) ?? 0)) })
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

add_date_listener : List(TeaRuntime.Listener(msg)), Str, [Ignored, Handled(Look.DateSelection -> msg)] -> List(TeaRuntime.Listener(msg))
add_date_listener = |listeners, event, choice| match choice {
	Ignored => listeners
	Handled(fn) => listeners.append({ event, kind: 1, policies: 0, handler: Text(|raw| fn(Look.parse_date_selection(raw) ?? NoDate)) })
}

add_time_listener : List(TeaRuntime.Listener(msg)), Str, [Ignored, Handled(Look.TimeSelection -> msg)] -> List(TeaRuntime.Listener(msg))
add_time_listener = |listeners, event, choice| match choice {
	Ignored => listeners
	Handled(fn) => listeners.append({ event, kind: 1, policies: 0, handler: Text(|raw| fn(Look.parse_time_selection(raw) ?? NoTime)) })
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
	glyph_text = match icon {
		IconGlyph(glyph) => FluentControls.glyph_to_str(glyph)
		_ => ""
	}
	has_glyph = !glyph_text.is_empty()
	has_title = !title.is_empty()
	(bg, hover_bg, pressed_bg, dis_bg, border, hover_border, pressed_border, dis_border, fg, fg_hover, fg_pressed, fg_dis) = match emphasis {
		Standard => {
			rest_border = if (enter_action == WindowDefault) "@accent.default" else "@stroke.control.default"
			(
				"@control.default",
				"@control.secondary",
				"@control.tertiary",
				"@control.disabled",
				rest_border,
				rest_border,
				"@stroke.control.default",
				"@stroke.control.disabled",
				"@text.primary",
				"@text.primary",
				"@text.secondary",
				"@text.disabled",
			)
		}
		Accent => (
			"@accent.default",
			"@accent.secondary",
			"@accent.tertiary",
			"@accent.disabled",
			"@stroke.control.on-accent.default",
			"@stroke.control.on-accent.default",
			"@subtle.transparent",
			"@subtle.transparent",
			"@text.on-accent",
			"@text.on-accent",
			"@text.on-accent.secondary",
			"@text.on-accent.disabled",
		)
		Subtle => (
			"@subtle.transparent",
			"@subtle.secondary",
			"@subtle.tertiary",
			"@subtle.disabled",
			"@subtle.transparent",
			"@subtle.secondary",
			"@subtle.tertiary",
			"@subtle.disabled",
			"@text.primary",
			"@text.primary",
			"@text.secondary",
			"@text.disabled",
		)
		Critical => (
			"@critical.default",
			"@critical.secondary",
			"@critical.tertiary",
			"@critical.disabled",
			"@stroke.control.on-accent.default",
			"@stroke.control.on-accent.default",
			"@subtle.transparent",
			"@subtle.transparent",
			"@text.on-accent",
			"@text.on-accent",
			"@text.on-accent.secondary",
			"@text.on-accent.disabled",
		)
	}
	pad_str = if (has_glyph and !has_title) "@space.pad-y,@space.pad-y,@space.pad-y,@space.pad-y" else "@space.pad-y,@space.pad-x,@space.pad-y,@space.pad-x"
	(action_attrs, action_listeners) = match action {
		Press(on_press) => (
			[],
			if (enabled) ([] |> add_click_listener("click", on_press)) else [],
		)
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
	var $attrs = [
		attr("spec-kind", spec_kind),
		attr("layout-dir", "row"),
		attr("layout-align", "center"),
		attr("layout-justify", "center"),
		attr("layout-shrink", "0"),
		attr("layout-min-h", "@size.control-h"),
		attr("layout-pad", pad_str),
		attr("fill", if (enabled) bg else dis_bg),
		attr("hover-fill", if (enabled) hover_bg else dis_bg),
		attr("pressed-fill", if (enabled) pressed_bg else dis_bg),
		attr("border-color", if (enabled) border else dis_border),
		attr("hover-border-color", if (enabled) hover_border else dis_border),
		attr("pressed-border-color", if (enabled) pressed_border else dis_border),
		attr("focus-border-color", "@stroke.focus.outer"),
		attr("border-width", "1"),
		attr("radius", "4"),
		attr("clip", "true"),
		attr("focusable", Look.bool_word(enabled)),
		attr("capture-pointer", "on-press"),
		attr("cursor", if (enabled) "pointer" else "default"),
		attr("a11y-role", "button"),
	]
	if has_glyph and has_title {
		$attrs = $attrs.append(attr("layout-gap", "@space.gap"))
	} else if has_glyph and !has_title {
		$attrs = $attrs.append(attr("layout-min-w", "@size.control-h"))
	}
	if enter_action == WindowDefault {
		$attrs = $attrs.append(attr("window-default", "true"))
	}
	a11y_name = if (title.is_empty()) tooltip else title
	if !a11y_name.is_empty() {
		$attrs = $attrs.append(attr("a11y-name", a11y_name))
	}
	if !tooltip.is_empty() {
		$attrs = $attrs.append(attr("tooltip", tooltip))
		if !title.is_empty() and tooltip != title {
			$attrs = $attrs.append(attr("a11y-description", tooltip))
		}
	}
	if !enabled {
		$attrs = $attrs.append(attr("a11y-disabled", "true"))
	} else {
		$attrs = $attrs.append(attr("a11y-actions", "click,focus"))
	}
	match icon {
		IconAsset(asset_path) if !asset_path.is_empty() => {
			$attrs = $attrs.append(attr("command-icon", asset_path))
		}
		_ => {}
	}
	$attrs = $attrs.concat(action_attrs).concat(extra_attrs)
	var $kids = []
	if has_glyph {
		$kids = $kids.append(
			TeaRuntime.elem({
				tag: "prim-text",
				key: NoKey,
				attrs: [
					attr("font-family", "Segoe Fluent Icons"),
					attr("font-size", "16"),
					attr("color", if (enabled) fg else fg_dis),
					attr("hover-color", if (enabled) fg_hover else fg_dis),
					attr("pressed-color", if (enabled) fg_pressed else fg_dis),
					attr("text-align", "center"),
					attr("text-wrap", "nowrap"),
					attr("layout-shrink", "0"),
					attr("state-inherit", "parent"),
				],
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: [TeaRuntime.text(glyph_text)],
			}),
		)
	}
	if has_title {
		$kids = $kids.append(
			TeaRuntime.elem({
				tag: "prim-text",
				key: NoKey,
				attrs: [
					attr("text-style", "body"),
					attr("color", if (enabled) fg else fg_dis),
					attr("hover-color", if (enabled) fg_hover else fg_dis),
					attr("pressed-color", if (enabled) fg_pressed else fg_dis),
					attr("text-align", "center"),
					attr("text-wrap", "ellipsis"),
					attr("layout-shrink", "0"),
					attr("state-inherit", "parent"),
				],
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: [TeaRuntime.text(title)],
			}),
		)
	}
	TeaRuntime.elem({
		tag: "prim-box",
		key: NoKey,
		attrs: $attrs,
		props: [],
		listeners: action_listeners.concat(extra_listeners),
		focus_name: Unnamed,
		children: $kids,
	})
}

tea_link_view : Str, [Ignored, Handled(Look.Click -> msg)], Bool, Str -> TeaUi.View(msg)
tea_link_view = |label, on_press, enabled, tooltip| {
	var $attrs = [
		attr("spec-kind", "link"),
		attr("layout-dir", "row"),
		attr("layout-align", "center"),
		attr("layout-pad", "6,8,6,8"),
		attr("layout-shrink", "0"),
		attr("fill", "@subtle.transparent"),
		attr("hover-fill", "@subtle.secondary"),
		attr("pressed-fill", "@subtle.tertiary"),
		attr("border-color", "@subtle.transparent"),
		attr("focus-border-color", "@stroke.focus.outer"),
		attr("border-width", "1"),
		attr("radius", "4"),
		attr("focusable", Look.bool_word(enabled)),
		attr("capture-pointer", "on-press"),
		attr("cursor", if (enabled) "pointer" else "default"),
		attr("a11y-role", "link"),
	]
	a11y_name = if (label.is_empty()) tooltip else label
	if !a11y_name.is_empty() {
		$attrs = $attrs.append(attr("a11y-name", a11y_name))
	}
	if !tooltip.is_empty() {
		$attrs = $attrs.append(attr("tooltip", tooltip))
	}
	if !enabled {
		$attrs = $attrs.append(attr("a11y-disabled", "true"))
	} else {
		$attrs = $attrs.append(attr("a11y-actions", "click,focus"))
	}
	listeners = if (enabled) ([] |> add_click_listener("click", on_press)) else []
	TeaRuntime.elem({
		tag: "prim-box",
		key: NoKey,
		attrs: $attrs,
		props: [],
		listeners,
		focus_name: Unnamed,
		children: [
			TeaRuntime.elem({
				tag: "prim-text",
				key: NoKey,
				attrs: [
					attr("text-style", "body"),
					attr("color", if (enabled) "@text.accent" else "@text.disabled"),
					attr("hover-color", if (enabled) "@text.accent.secondary" else "@text.disabled"),
					attr("pressed-color", if (enabled) "@text.accent.tertiary" else "@text.disabled"),
					attr("text-wrap", "ellipsis"),
					attr("state-inherit", "parent"),
				],
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: [TeaRuntime.text(label)],
			}),
		],
	})
}

tea_badge_view : Str, Look.SemanticTone -> TeaUi.View(msg)
tea_badge_view = |label, tone| {
	(bg, border, text_tok) = match tone {
		Accent => ("@badge.accent.fill", "@badge.accent.border", "@badge.accent.text")
		Primary => ("@badge.primary.fill", "@badge.primary.border", "@badge.primary.text")
		Secondary => ("@badge.secondary.fill", "@badge.secondary.border", "@badge.secondary.text")
		Positive => ("@badge.success.fill", "@badge.success.border", "@badge.success.text")
		Warning => ("@badge.warning.fill", "@badge.warning.border", "@badge.warning.text")
		Critical => ("@badge.critical.fill", "@badge.critical.border", "@badge.critical.text")
	}
	var $attrs = [
		attr("spec-kind", "badge"),
		attr("layout-dir", "row"),
		attr("layout-align", "center"),
		attr("layout-justify", "center"),
		attr("layout-pad", "2,8,2,8"),
		attr("layout-min-h", "20"),
		attr("layout-shrink", "0"),
		attr("fill", bg),
		attr("border-color", border),
		attr("border-width", "1"),
		attr("radius", "10"),
		attr("a11y-role", "text"),
	]
	if !label.is_empty() {
		$attrs = $attrs.append(attr("a11y-name", label))
	}
	TeaRuntime.elem({
		tag: "prim-box",
		key: NoKey,
		attrs: $attrs,
		props: [],
		listeners: [],
		focus_name: Unnamed,
		children: [
			TeaRuntime.elem({
				tag: "prim-text",
				key: NoKey,
				attrs: [attr("text-style", "caption-strong"), attr("color", text_tok), attr("text-wrap", "nowrap")],
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: [TeaRuntime.text(label)],
			}),
		],
	})
}

tea_checkbox_view : Str, Look.CheckState, [Ignored, Handled(Bool -> msg)], Bool -> TeaUi.View(msg)
tea_checkbox_view = |title, state, on_change, enabled| {
	checked_or_mixed = state != Unchecked
	box_fill =
		if !enabled {
			if (checked_or_mixed) "@accent.disabled" else "@subtle.transparent"
		} else if checked_or_mixed {
			"@checkbox.checked.fill"
		} else {
			"@checkbox.unchecked.fill"
		}
	box_border =
		if !enabled {
			"@stroke.control.strong.disabled"
		} else if checked_or_mixed {
			"@checkbox.checked.fill"
		} else {
			"@checkbox.unchecked.border"
		}
	glyph_path = FluentControls.checkbox_glyph_path(state)
	check_box = TeaRuntime.elem({
		tag: "prim-box",
		key: NoKey,
		attrs: [
			attr("layout-dir", "row"),
			attr("layout-align", "center"),
			attr("layout-justify", "center"),
			attr("layout-w", "18"),
			attr("layout-h", "18"),
			attr("layout-shrink", "0"),
			attr("fill", box_fill),
			attr("border-color", box_border),
			attr("border-width", "1"),
			attr("radius", "4"),
			attr("state-inherit", "parent"),
		],
		props: [],
		listeners: [],
		focus_name: Unnamed,
		children: if glyph_path.is_empty() {
			[]
		} else {
			[
				TeaRuntime.elem({
					tag: "prim-shape",
					key: NoKey,
					attrs: [
						attr("layout-w", "12"),
						attr("layout-h", "12"),
						attr("shape-kind", "path"),
						attr("shape-path", glyph_path),
						attr("stroke-color", if (enabled) "@checkbox.checked.fg" else "@text.on-accent.disabled"),
						attr("stroke-width", "1.6"),
					],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [],
				}),
			]
		},
	})
	next_val = FluentControls.next_check_value(state)
	var $listeners = []
	match on_change {
		Ignored => {}
		Handled(fn) => {
			if enabled {
				$listeners = $listeners
					.append({ event: "click", kind: 1, policies: 0, handler: Tap(fn(next_val)) })
					.append({
						event: "key-down",
						kind: 1,
						policies: 0,
						handler: Filter(
							|raw| match Primitive.decode_key(raw) {
								Ok({ key, .. }) if key == " " or key == "Space" or key == "Enter" => Ok(fn(next_val))
								_ => Err(Ignore)
							},
						),
					})
					.append({
						event: "a11y-action",
						kind: 1,
						policies: 0,
						handler: Filter(
							|raw| match Primitive.decode_a11y_action(raw) {
								Ok(Click) => Ok(fn(next_val))
								_ => Err(Ignore)
							},
						),
					})
			}
		}
	}
	var $attrs = [
		attr("spec-kind", "checkbox"),
		attr("layout-dir", "row"),
		attr("layout-gap", "8"),
		attr("layout-pad", "4,4,4,4"),
		attr("layout-align", "center"),
		attr("layout-min-h", "32"),
		attr("border-color", "@subtle.transparent"),
		attr("focus-border-color", "@stroke.focus.outer"),
		attr("border-width", "1"),
		attr("radius", "4"),
		attr("focusable", Look.bool_word(enabled)),
		attr("capture-pointer", "on-press"),
		attr("cursor", if (enabled) "pointer" else "default"),
		attr("a11y-role", "checkbox"),
		attr(
			"a11y-checked",
			match state {
				Checked => "true"
				Unchecked => "false"
				Mixed => "mixed"
			},
		),
	]
	if !title.is_empty() {
		$attrs = $attrs.append(attr("a11y-name", title))
	}
	if !enabled {
		$attrs = $attrs.append(attr("a11y-disabled", "true"))
	} else {
		$attrs = $attrs.append(attr("a11y-actions", "toggle,click,focus"))
	}
	var $kids = [check_box]
	if !title.is_empty() {
		$kids = $kids.append(
			TeaRuntime.elem({
				tag: "prim-text",
				key: NoKey,
				attrs: [attr("text-style", "body"), attr("color", if (enabled) "@text.primary" else "@text.disabled"), attr("text-wrap", "wrap"), attr("layout-shrink", "1")],
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: [TeaRuntime.text(title)],
			}),
		)
	}
	TeaRuntime.elem({
		tag: "prim-box",
		key: NoKey,
		attrs: $attrs,
		props: [],
		listeners: $listeners,
		focus_name: Unnamed,
		children: $kids,
	})
}

tea_adornment_inline : TeaUi.TextAdornment, Bool, Bool -> TeaUi.View(msg)
tea_adornment_inline = |adornment, is_leading, enabled| {
	pad = if (is_leading) "0,2,0,10" else "0,10,0,2"
	color = if (enabled) "@text.secondary" else "@text.disabled"
	match adornment {
		NoAdornment => TeaUi.empty()
		TextAffix(text) =>
			if text.is_empty() {
				TeaUi.empty()
			} else {
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [attr("layout-dir", "row"), attr("layout-align", "center"), attr("layout-pad", pad), attr("layout-shrink", "0")],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [
						TeaRuntime.elem({
							tag: "prim-text",
							key: NoKey,
							attrs: [attr("text-style", "body"), attr("color", color), attr("text-wrap", "nowrap")],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [TeaRuntime.text(text)],
						}),
					],
				})
			}
		IconAdornment(ic) => match ic {
			NoIcon => TeaUi.empty()
			IconGlyph(glyph) =>
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [attr("layout-dir", "row"), attr("layout-align", "center"), attr("layout-pad", pad), attr("layout-shrink", "0")],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [
						TeaRuntime.elem({
							tag: "prim-text",
							key: NoKey,
							attrs: [attr("font-family", "Segoe Fluent Icons"), attr("font-size", "14"), attr("color", color), attr("text-wrap", "nowrap")],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [TeaRuntime.text(FluentControls.glyph_to_str(glyph))],
						}),
					],
				})
			IconAsset(asset_path) =>
				if asset_path.is_empty() {
					TeaUi.empty()
				} else {
					TeaRuntime.elem({
						tag: "prim-box",
						key: NoKey,
						attrs: [attr("layout-dir", "row"), attr("layout-align", "center"), attr("layout-pad", pad), attr("layout-shrink", "0"), attr("command-icon", asset_path)],
						props: [],
						listeners: [],
						focus_name: Unnamed,
						children: [],
					})
				}
		}
	}
}

tea_feedback_row : Look.Feedback, Str -> TeaUi.View(msg)
tea_feedback_row = |feedback, a11y_id|
	if !FluentControls.has_feedback(feedback) {
		TeaUi.empty()
	} else {
		color = FluentControls.feedback_color_token(feedback)
		glyph = FluentControls.feedback_glyph(feedback)
		msg = FluentControls.feedback_message(feedback)
		role = match feedback {
			Invalid(_) => "alert"
			_ => "status"
		}
		var $kids = []
		if !glyph.is_empty() {
			$kids = $kids.append(
				TeaRuntime.elem({
					tag: "prim-text",
					key: NoKey,
					attrs: [attr("font-family", "Segoe Fluent Icons"), attr("font-size", "12"), attr("color", color), attr("layout-shrink", "0"), attr("a11y-hidden", "true")],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [TeaRuntime.text(glyph)],
				}),
			)
		}
		$kids = $kids.append(
			TeaRuntime.elem({
				tag: "prim-text",
				key: NoKey,
				attrs: [attr("text-style", "caption"), attr("color", color), attr("text-wrap", "wrap"), attr("layout-shrink", "1")],
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: [TeaRuntime.text(msg)],
			}),
		)
		TeaRuntime.elem({
			tag: "prim-box",
			key: NoKey,
			attrs: [
				attr("spec-kind", "feedback"),
				attr("layout-dir", "row"),
				attr("layout-gap", "6"),
				attr("layout-align", "center"),
				attr("layout-margin", "4,0,0,0"),
				attr("a11y-id", a11y_id),
				attr("a11y-role", role),
				attr("a11y-name", msg),
			],
			props: [],
			listeners: [],
			focus_name: Unnamed,
			children: $kids,
		})
	}

semantic_text_color_token : Look.SemanticTone -> Str
semantic_text_color_token = |tone| match tone {
	Accent => "@text.accent"
	Primary => "@text.primary"
	Secondary => "@text.secondary"
	Positive => "@text.success"
	Warning => "@text.warning"
	Critical => "@text.critical"
}

infobar_tokens : Look.InfoBarSeverity -> (Str, Str, Str, Str, Str, Str)
infobar_tokens = |severity| match severity {
	Informational => ("@infobar.info.fill", "@infobar.info.border", "@infobar.info.icon-bg", "@infobar.info.icon-fg", "@infobar.info.title", "@infobar.info.message")
	Positive => ("@infobar.success.fill", "@infobar.success.border", "@infobar.success.icon-bg", "@infobar.success.icon-fg", "@infobar.success.title", "@infobar.success.message")
	Warning => ("@infobar.warning.fill", "@infobar.warning.border", "@infobar.warning.icon-bg", "@infobar.warning.icon-fg", "@infobar.warning.title", "@infobar.warning.message")
	Critical => ("@infobar.error.fill", "@infobar.error.border", "@infobar.error.icon-bg", "@infobar.error.icon-fg", "@infobar.error.title", "@infobar.error.message")
}

progress_tone_token : Look.SemanticTone -> Str
progress_tone_token = |tone| match tone {
	Accent => "@progress.fill"
	Primary => "@text.primary"
	Secondary => "@text.secondary"
	Positive => "@text.success"
	Warning => "@text.warning"
	Critical => "@text.critical"
}

progress_ring_arc : F32, F32, F32 -> Str
progress_ring_arc = |size, radius, fraction| {
	c = size.to_f64() / 2.0
	r = radius.to_f64()
	start = "M ${c.to_str()} ${(c - r).to_str()}"
	arc = |large, x, y| "A ${r.to_str()} ${r.to_str()} 0 ${large} 1 ${x.to_str()} ${y.to_str()}"
	if fraction <= 0.0 {
		""
	} else if fraction >= 1.0 {
		"${start} ${arc("1", c, c + r)} ${arc("1", c, c - r)}"
	} else {
		radians = fraction.to_f64() * F64.tau
		"${start} ${arc(if (fraction > 0.5) "1" else "0", c + r * radians.sin(), c - r * radians.cos())}"
	}
}

I32Domain : { min : I32, max : I32, step : I32 }

normalize_i32_domain : { min : I32, max : I32 }, I32 -> I32Domain
normalize_i32_domain = |{ min, max }, raw_step| {
	step = raw_step.max(1)
	if max <= min {
		{ min, max: min + step, step }
	} else {
		{ min, max, step }
	}
}

i32_from_frac : F64, I32Domain -> I32
i32_from_frac = |frac, domain| {
	clamped = frac.max(0.0).min(1.0)
	span = (domain.max - domain.min).to_f64()
	steps = (clamped * span / domain.step.to_f64()).round_to_i64_try() ?? 0
	(domain.min.to_i64() + steps * domain.step.to_i64()).max(domain.min.to_i64()).min(domain.max.to_i64()).to_i32_wrap()
}

I64Domain : { min : I64, max : I64, step : I64 }

normalize_i64_domain : { min : I64, max : I64 }, I64 -> I64Domain
normalize_i64_domain = |{ min, max }, raw_step| {
	step = raw_step.max(1)
	if max <= min {
		{ min, max: min + step, step }
	} else {
		{ min, max, step }
	}
}

apply_i64_range : { low : I64, high : I64 }, I64, I64Domain -> Look.RangeValue
apply_i64_range = |{ low, high }, picked, domain| {
	v = picked.max(domain.min).min(domain.max)
	if (v - low).abs() <= (v - high).abs() {
		Look.RangeValue.{ low: v.min(high), high }
	} else {
		Look.RangeValue.{ low, high: v.max(low) }
	}
}

step_i64_range : { low : I64, high : I64 }, [StepSmall(I64), StepLarge(I64), StepHome, StepEnd], I64, I64, I64Domain -> Look.RangeValue
step_i64_range = |{ low, high }, dir, step, large, domain| match dir {
	StepSmall(s) => Look.RangeValue.{ low: (low + s * step).max(domain.min).min(high), high }
	StepLarge(s) => Look.RangeValue.{ low, high: (high + s * large).max(low).min(domain.max) }
	StepHome => Look.RangeValue.{ low: domain.min, high }
	StepEnd => Look.RangeValue.{ low, high: domain.max }
}

apply_f64_range : Look.RangeF64, F64 -> Look.RangeF64
apply_f64_range = |{ low, high }, v|
	if (v - low).abs() <= (v - high).abs() {
		{ low: v.min(high), high }
	} else {
		{ low, high: v.max(low) }
	}

step_f64_range : Look.RangeF64, [StepSmall(I64), StepLarge(I64), StepHome, StepEnd], F64, F64, F64, F64 -> Look.RangeF64
step_f64_range = |{ low, high }, dir, step_v, large, min_v, max_v| match dir {
	StepSmall(s) => { low: (low + s.to_f64() * step_v).max(min_v).min(high), high }
	StepLarge(s) => { low, high: (high + s.to_f64() * large).max(low).min(max_v) }
	StepHome => { low: min_v, high }
	StepEnd => { low, high: max_v }
}

tea_range_slider_view : {
	label : Str,
	low_pct : F64,
	high_pct : F64,
	low_now : Str,
	high_now : Str,
	low_text : Str,
	high_text : Str,
	min_text : Str,
	max_text : Str,
	step_text : Str,
	bins : List(U32),
	ticks : Look.TickPlacement,
	tick_count : U64,
	show_value_tooltip : Bool,
	enabled : Bool,
	reference : Str,
	on_live : [Ignored, Handled(F64 -> msg)],
	on_commit : [Ignored, Handled(F64 -> msg)],
	on_step : [Ignored, Handled([StepSmall(I64), StepLarge(I64), StepHome, StepEnd] -> msg)],
} -> TeaUi.View(msg)
tea_range_slider_view = |cfg| {
	active_w_pct = (cfg.high_pct - cfg.low_pct).max(0.0).min(100.0)
	make_thumb = |pct, role_name, val_now, val_text| TeaRuntime.elem({
		tag: "prim-box",
		key: NoKey,
		attrs: [
			attr("layout-dir", "stack"),
			attr("layout-align", "center"),
			attr("layout-justify", "center"),
			attr("layout-pos", "absolute"),
			attr("layout-inset", "6,,,${pct.to_str()}%"),
			attr("layout-margin", "0,0,0,-10"),
			attr("layout-w", "20"),
			attr("layout-h", "20"),
			attr("fill", "@slider.thumb.fill"),
			attr("border-color", "@slider.thumb.border"),
			attr("border-width", "1"),
			attr("radius", "10"),
			attr("a11y-role", "slider"),
			attr("a11y-name", role_name),
			attr("a11y-value-now", val_now),
			attr("a11y-value-min", cfg.min_text),
			attr("a11y-value-max", cfg.max_text),
			attr("a11y-value-text", val_text),
		],
		props: [],
		listeners: [],
		focus_name: Unnamed,
		children: [
			TeaRuntime.elem({
				tag: "prim-box",
				key: NoKey,
				attrs: [
					attr("layout-w", "10"),
					attr("layout-h", "10"),
					attr("fill", if (cfg.enabled) "@slider.thumb.inner" else "@slider.disabled.fill"),
					attr("radius", "5"),
				],
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: [],
			}),
		],
	})
	var $track_listeners = []
	if cfg.enabled {
		match cfg.on_live {
			Ignored => {}
			Handled(fn) => {
				$track_listeners = $track_listeners
					.append({
						event: "pointer-down",
						kind: 1,
						policies: 0,
						handler: Filter(
							|raw| match Primitive.decode_pointer(raw) {
								Ok(ptr) if ptr.button == 0 => Ok(fn(ptr.x_frac))
								_ => Err(Ignore)
							},
						),
					})
					.append({
						event: "pointer-move",
						kind: 1,
						policies: 0,
						handler: Filter(
							|raw| match Primitive.decode_pointer(raw) {
								Ok(ptr) if ptr.button == 0 => Ok(fn(ptr.x_frac))
								_ => Err(Ignore)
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
						|raw| match Primitive.decode_pointer(raw) {
							Ok(ptr) if ptr.button == 0 => Ok(fn(ptr.x_frac))
							_ => Err(Ignore)
						},
					),
				})
			}
		}
	}
	var $root_listeners = []
	if cfg.enabled {
		match cfg.on_step {
			Ignored => {}
			Handled(fn) => {
				$root_listeners = $root_listeners.append({
					event: "key-down",
					kind: 1,
					policies: 0,
					handler: Filter(
						|raw| match Primitive.decode_key(raw) {
							Ok({ key: "ArrowLeft", .. }) | Ok({ key: "ArrowDown", .. }) => Ok(fn(StepSmall(-1)))
							Ok({ key: "ArrowRight", .. }) | Ok({ key: "ArrowUp", .. }) => Ok(fn(StepSmall(1)))
							Ok({ key: "PageDown", .. }) => Ok(fn(StepLarge(-1)))
							Ok({ key: "PageUp", .. }) => Ok(fn(StepLarge(1)))
							Ok({ key: "Home", .. }) => Ok(fn(StepHome))
							Ok({ key: "End", .. }) => Ok(fn(StepEnd))
							_ => Err(Ignore)
						},
					),
				})
			}
		}
	}
	track = TeaRuntime.elem({
		tag: "prim-box",
		key: NoKey,
		attrs: [
			attr("layout-dir", "stack"),
			attr("layout-w", "100%"),
			attr("layout-h", "32"),
			attr("border-color", "@subtle.transparent"),
			attr("focus-border-color", "@stroke.focus.outer"),
			attr("border-width", "1"),
			attr("radius", "4"),
			attr("cursor", if (cfg.enabled) "ew-resize" else "default"),
			attr("capture-pointer", "on-press"),
		],
		props: [],
		listeners: $track_listeners,
		focus_name: Unnamed,
		children: [
			TeaRuntime.elem({
				tag: "prim-box",
				key: NoKey,
				attrs: [
					attr("layout-pos", "absolute"),
					attr("layout-inset", "14,0,,0"),
					attr("layout-h", "4"),
					attr("fill", if (cfg.enabled) "@slider.track" else "@slider.disabled.track"),
					attr("radius", "2"),
				],
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: [],
			}),
			TeaRuntime.elem({
				tag: "prim-box",
				key: NoKey,
				attrs: [
					attr("layout-dir", "stack"),
					attr("layout-pos", "absolute"),
					attr("layout-inset", "0,9,0,9"),
				],
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: [
					TeaRuntime.elem({
						tag: "prim-box",
						key: NoKey,
						attrs: [
							attr("layout-pos", "absolute"),
							attr("layout-inset", "14,,,${cfg.low_pct.to_str()}%"),
							attr("layout-w", "${active_w_pct.to_str()}%"),
							attr("layout-h", "4"),
							attr("fill", if (cfg.enabled) "@slider.fill" else "@slider.disabled.fill"),
							attr("radius", "2"),
						],
						props: [],
						listeners: [],
						focus_name: Unnamed,
						children: [],
					}),
					make_thumb(cfg.low_pct, if (cfg.label.is_empty()) "Low" else "${cfg.label} minimum", cfg.low_now, cfg.low_text),
					make_thumb(cfg.high_pct, if (cfg.label.is_empty()) "High" else "${cfg.label} maximum", cfg.high_now, cfg.high_text),
				],
			}),
		],
	})
	var $kids = []
	if !cfg.label.is_empty() or cfg.show_value_tooltip {
		header_text =
			if !cfg.label.is_empty() and cfg.show_value_tooltip {
				"${cfg.label}: ${cfg.low_text} – ${cfg.high_text}"
			} else if !cfg.label.is_empty() {
				cfg.label
			} else {
				"${cfg.low_text} – ${cfg.high_text}"
			}
		$kids = $kids.append(
			TeaRuntime.elem({
				tag: "prim-text",
				key: NoKey,
				attrs: [attr("text-style", "body"), attr("color", if (cfg.enabled) "@text.primary" else "@text.disabled")],
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: [TeaRuntime.text(header_text)],
			}),
		)
	}
	if !cfg.bins.is_empty() {
		max_bin = cfg.bins.fold(1.U32, |m, b| if (b > m) b else m)
		var $bars = List.with_capacity(cfg.bins.len())
		for bin in cfg.bins {
			bar_h = (((bin.to_f64() / max_bin.to_f64()) * 16.0).round_to_i64_try() ?? 2).max(2).to_str()
			$bars = $bars.append(
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [attr("layout-grow", "1"), attr("layout-h", bar_h), attr("fill", "@slider.track"), attr("radius", "1")],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [],
				}),
			)
		}
		$kids = $kids.append(
			TeaRuntime.elem({
				tag: "prim-box",
				key: NoKey,
				attrs: [attr("layout-dir", "row"), attr("layout-align", "end"), attr("layout-gap", "2"), attr("layout-w", "100%"), attr("layout-h", "18")],
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: $bars,
			}),
		)
	}
	$kids = $kids.append(track)
	if cfg.ticks != NoTicks and cfg.tick_count > 0 {
		tick_total = cfg.tick_count.min(24)
		var $ticks = []
		var $ti = 0.U64
		while $ti <= tick_total {
			$ticks = $ticks.append(
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [attr("layout-w", "1"), attr("layout-h", "4"), attr("fill", "@text.tertiary")],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [],
				}),
			)
			$ti = $ti + 1
		}
		$kids = $kids.append(
			TeaRuntime.elem({
				tag: "prim-box",
				key: NoKey,
				attrs: [attr("layout-dir", "row"), attr("layout-justify", "space-between"), attr("layout-pad", "0,9,0,9"), attr("layout-w", "100%")],
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: $ticks,
			}),
		)
	}
	var $root_attrs = [
		attr("spec-kind", "range-slider"),
		attr("layout-dir", "column"),
		attr("layout-gap", "4"),
		attr("layout-w", "100%"),
		attr("focusable", Look.bool_word(cfg.enabled)),
		attr("a11y-role", "group"),
		attr("a11y-value-min", cfg.min_text),
		attr("a11y-value-max", cfg.max_text),
		attr("a11y-value-step", cfg.step_text),
		attr("a11y-value-text", "${cfg.low_text} – ${cfg.high_text}"),
	]
	if !cfg.label.is_empty() {
		$root_attrs = $root_attrs.append(attr("a11y-name", cfg.label))
	}
	if !cfg.enabled {
		$root_attrs = $root_attrs.append(attr("a11y-disabled", "true"))
	}
	TeaRuntime.elem({
		tag: "prim-box",
		key: NoKey,
		attrs: $root_attrs,
		props: [],
		listeners: $root_listeners,
		focus_name: if (cfg.reference.is_empty()) Unnamed else Named(cfg.reference),
		children: $kids,
	})
}

collection_row_height : Look.Density -> U32
collection_row_height = |density| match density {
	Compact => 28
	Standard => 32
	Comfortable => 40
}

encode_column_tracks : List(Look.WinColumn), Bool -> Str
encode_column_tracks = |columns, is_tree_grid| {
	if columns.is_empty() {
		return "minmax(0,1fr)"
	}
	var $tracks = List.with_capacity(columns.len())
	var $idx = 0.U64
	for col in columns {
		floor_dip = if (is_tree_grid and $idx == 0) 100.0.F32 else 20.0.F32
		min_w = col.min_width.max(20).to_f32().max(floor_dip)
		track = match col.width {
			Fixed(dip) => Px(dip.to_f32().max(min_w))
			Auto => MinMax(MinPx(min_w.max(80.0)), MaxFr(1.0))
			FitContent =>
				if col.max_width > 0 {
					MinMax(MinPx(min_w), FitContentPx(col.max_width.to_f32().max(min_w)))
				} else {
					MinMax(MinPx(min_w), MaxContent)
				}
			Fill => MinMax(MinPx(min_w), MaxFr(1.0))
			Weighted(w) => MinMax(MinPx(min_w), MaxFr(w.max(1).to_f32()))
		}
		$tracks = $tracks.append(track)
		$idx = $idx + 1
	}
	Primitive.encode_grid_tracks($tracks)
}

columns_min_width : List(Look.WinColumn), Bool -> U32
columns_min_width = |columns, is_tree_grid| {
	var $sum = 0.0.F32
	var $idx = 0.U64
	for col in columns {
		floor_dip = if (is_tree_grid and $idx == 0) 100.0.F32 else 20.0.F32
		min_w = col.min_width.max(20).to_f32().max(floor_dip)
		col_min = match col.width {
			Fixed(dip) => dip.to_f32().max(min_w)
			Auto => min_w.max(80.0)
			FitContent | Fill | Weighted(_) => min_w
		}
		$sum = $sum + col_min
		$idx = $idx + 1
	}
	(($sum.to_f64() + 0.999999).floor_to_i64_try() ?? 0).max(0).to_u32_wrap()
}

collection_root_attrs : Look.ControlHeight, U32, U32, Bool -> (List(TeaRuntime.Attr), List(TeaRuntime.Attr))
collection_root_attrs = |height, visible_rows, row_h, has_header| {
	extra_h = if (has_header) 36 else 0
	match height {
		Fill => (
			[attr("layout-dir", "column"), attr("layout-w", "100%"), attr("layout-grow", "1"), attr("layout-min-w", "0"), attr("layout-min-h", "0")],
			[attr("layout-grow", "1"), attr("layout-min-h", "0"), attr("layout-w", "100%")],
		)
		Fixed(px) => (
			[attr("layout-dir", "column"), attr("layout-w", "100%"), attr("layout-min-w", "0")],
			[attr("layout-h", px.max(48).to_str()), attr("layout-w", "100%")],
		)
		AutoRows => {
			h = visible_rows.max(1) * row_h + extra_h + 2
			(
				[attr("layout-dir", "column"), attr("layout-w", "100%"), attr("layout-min-w", "0")],
				[attr("layout-h", h.to_str()), attr("layout-w", "100%")],
			)
		}
	}
}

tea_column_header_bar : List(Look.WinColumn), Str, U32, Look.ColumnSort, [Ignore, Handle(Str -> msg)], Bool -> TeaRuntime.VNode(msg)
tea_column_header_bar = |columns, tracks, total_min_w, sort, on_sort, enabled| {
	var $cells = List.with_capacity(columns.len())
	var $idx = 0.U64
	for col in columns {
		col_key = col.key
		col_idx = $idx
		(cell_attrs, cell_listeners) = match on_sort {
			Ignore => ([], [])
			Handle(fn) => (
				[attr("cursor", if (enabled) "pointer" else "default"), attr("hover-fill", "@grid.header.hover"), attr("pressed-fill", "@grid.header.pressed")],
				if (enabled) [{ event: "click", kind: 1, policies: 0, handler: Tap(fn(col_key)) }] else [],
			)
		}
		a11y_sort = match sort {
			Ascending(k) if k == col_key => "ascending"
			Descending(k) if k == col_key => "descending"
			_ => "none"
		}
		glyph = FluentCollections.header_sort_glyph(col_key, sort)
		align_str = Look.fluent_text_align_word(col.align)
		num_str = Look.numeral_style_word(col.numerals)
		var $cell_kids = [
			TeaRuntime.elem({
				tag: "prim-text",
				key: NoKey,
				attrs: [
					attr("text-style", "caption-strong"),
					attr("color", "@grid.header.text"),
					attr("text-align", align_str),
					attr("text-numerals", num_str),
					attr("text-wrap", "ellipsis"),
					attr(if (col.align == Start) "layout-grow" else "layout-shrink", "1"),
					attr("layout-min-w", "0"),
				],
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: [TeaRuntime.text(col.heading)],
			}),
		]
		if !glyph.is_empty() {
			$cell_kids = $cell_kids.append(
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [attr("layout-pad", "0,0,0,4"), attr("layout-shrink", "0")],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [
						TeaRuntime.elem({
							tag: "prim-text",
							key: NoKey,
							attrs: [attr("font-family", "Segoe Fluent Icons"), attr("font-size", "10"), attr("color", "@grid.header.text"), attr("a11y-hidden", "true")],
							props: [],
							listeners: [],
							focus_name: Unnamed,
							children: [TeaRuntime.text(glyph)],
						}),
					],
				}),
			)
		}
		$cells = $cells.append(
			TeaRuntime.elem({
				tag: "prim-box",
				key: Key(col_key),
				attrs: [
					attr("spec-kind", "collection-column-header"),
					attr("spec-col-key", col_key),
					attr("layout-dir", "row"),
					attr("layout-align", "center"),
					attr("layout-justify", align_str),
					attr("layout-pad", if (col_idx == 0) "0,8" else "0,4"),
					attr("layout-h", "100%"),
					attr("layout-min-w", "0"),
					attr("clip", "true"),
					attr("fill", "@grid.header.bg"),
					attr("a11y-role", "column-header"),
					attr("a11y-name", col.heading),
					attr("a11y-col-index", col_idx.to_str()),
					attr("a11y-sort", a11y_sort),
				].concat(cell_attrs),
				props: [],
				listeners: cell_listeners,
				focus_name: Unnamed,
				children: $cell_kids,
			}),
		)
		$idx = $idx + 1
	}
	TeaRuntime.elem({
		tag: "prim-box",
		key: NoKey,
		attrs: [
			attr("layout-display", "grid"),
			attr("layout-grid-tracks", tracks),
			attr("layout-h", "36"),
			attr("layout-w", "100%"),
			attr("layout-min-w", total_min_w.to_str()),
			attr("layout-sticky", "top"),
			attr("fill", "@grid.header.bg"),
			attr("border-color", "@grid.line"),
			attr("border-width", "0,0,1,0"),
			attr("a11y-role", "header"),
		],
		props: [],
		listeners: [],
		focus_name: Unnamed,
		children: $cells,
	})
}

tea_cell_font_attrs : FluentCollections.CellFont -> List(TeaRuntime.Attr)
tea_cell_font_attrs = |font| match font {
	Default => [attr("text-style", "body")]
	Monospace => [attr("text-style", "monospace")]
	PackagedFont(pf) => {
		var $attrs = [attr("text-style", "body")]
		if !pf.asset.is_empty() {
			$attrs = $attrs.append(attr("font-asset", pf.asset))
		}
		if !pf.family.is_empty() {
			$attrs = $attrs.append(attr("font-family", pf.family))
		}
		if pf.size_scale_pct != 100 {
			$attrs = $attrs.append(attr("font-size-scale", FluentLayout.format_size_scale_pct(pf.size_scale_pct)))
		}
		match pf.face {
			Regular => $attrs
			Bold => $attrs.append(attr("font-weight", "700"))
			Italic => $attrs.append(attr("text-italic", "true"))
			BoldItalic => $attrs.append(attr("font-weight", "700")).append(attr("text-italic", "true"))
		}
	}
}

tea_render_styled_cell : FluentCollections.ListCell, [Start, Center, End], [Proportional, Tabular], FluentCollections.CellFont -> TeaRuntime.VNode(msg)
tea_render_styled_cell = |cell, align, numerals, font| {
	align_str = Look.fluent_text_align_word(align)
	num_str = Look.numeral_style_word(numerals)
	pill_fill = match cell.presentation {
		Pill => match cell.tone {
			Positive => "@badge.success.fill"
			Warning => "@badge.warning.fill"
			Critical => "@badge.critical.fill"
			Accent | Primary | Secondary => "@subtle.secondary"
		}
		Plain | Heat1 | Heat2 | Heat3 | Heat4 | Heat5 | Heat6 => "#00000000"
	}
	TeaRuntime.elem({
		tag: "prim-box",
		key: NoKey,
		attrs: [attr("layout-dir", "row"), attr("layout-align", "center"), attr("layout-justify", align_str), attr("layout-grow", "1"), attr("layout-min-w", "0")],
		props: [],
		listeners: [],
		focus_name: Unnamed,
		children: [
			TeaRuntime.elem({
				tag: "prim-box",
				key: NoKey,
				attrs: [
					attr("fill", pill_fill),
					attr("layout-pad", if (cell.presentation == Pill) "2,8" else "0"),
					attr("radius", if (cell.presentation == Pill) "10" else "0"),
					attr("layout-min-w", "0"),
				],
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: [
					TeaRuntime.elem({
						tag: "prim-text",
						key: NoKey,
						attrs: tea_cell_font_attrs(font).concat([
							attr("color", semantic_text_color_token(cell.tone)),
							attr("text-align", align_str),
							attr("text-numerals", num_str),
							attr("text-wrap", "ellipsis"),
							attr("layout-min-w", "0"),
						]),
						props: [],
						listeners: [],
						focus_name: Unnamed,
						children: [TeaRuntime.text(cell.text)],
					}),
				],
			}),
		],
	})
}

tea_cell_bg_token : FluentCollections.CellPresentation -> (Str, Str)
tea_cell_bg_token = |pres| match pres {
	Heat1 => ("#0078D414", "0")
	Heat2 => ("#0078D426", "0")
	Heat3 => ("#0078D43D", "0")
	Heat4 => ("#0078D459", "0")
	Heat5 => ("#0078D475", "0")
	Heat6 => ("#0078D494", "0")
	Plain | Pill => ("#00000000", "0,0,1,0")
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
				TeaRuntime.elem({
					tag: "prim-box",
					key: NoKey,
					attrs: [
						attr("layout-w", "3"),
						attr("layout-h", "16"),
						attr("radius", "1.5"),
						attr("layout-shrink", "0"),
						attr("fill", if (is_sel) "@accent.default" else "#00000000"),
					],
					props: [],
					listeners: [],
					focus_name: Unnamed,
					children: [],
				}),
			)
			if !icon.is_empty() {
				$kids = $kids.append(
					TeaRuntime.elem({
						tag: "prim-text",
						key: NoKey,
						attrs: [attr("font-family", "Segoe Fluent Icons"), attr("font-size", "14"), attr("color", "@text.secondary"), attr("layout-shrink", "0"), attr("a11y-hidden", "true")],
						props: [],
						listeners: [],
						focus_name: Unnamed,
						children: [TeaRuntime.text(icon)],
					}),
				)
			}
		}
		$kids = $kids.append(tea_render_styled_cell(cell, col.align, col.numerals, tea_resolve_cell_font(col.font, table_font)))
		(bg_tok, bw) = tea_cell_bg_token(cell.presentation)
		var $attrs = [
			attr("layout-dir", "row"),
			attr("layout-align", "center"),
			attr("layout-pad", if (c_idx == 0) "0,8,0,4" else "0,4"),
			attr("layout-gap", "6"),
			attr("layout-w", "100%"),
			attr("layout-h", "100%"),
			attr("layout-min-w", "0"),
			attr("clip", "true"),
			attr("fill", bg_tok),
			attr("border-color", "@grid.line"),
			attr("border-width", bw),
		]
		if !cell.tooltip.is_empty() {
			$attrs = $attrs.append(attr("tooltip", cell.tooltip)).append(attr("a11y-description", cell.tooltip))
		}
		if is_table {
			$attrs = $attrs
				.append(attr("a11y-role", "cell"))
				.append(attr("a11y-col-index", c_idx.to_str()))
				.append(attr("a11y-value-text", cell.text))
		}
		$out = $out.append(
			TeaRuntime.elem({
				tag: "prim-box",
				key: NoKey,
				attrs: $attrs,
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: $kids,
			}),
		)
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
					TeaRuntime.elem({
						tag: "prim-box",
						key: NoKey,
						attrs: [
							attr("layout-w", "3"),
							attr("layout-h", "16"),
							attr("radius", "1.5"),
							attr("layout-shrink", "0"),
							attr("fill", if (is_sel) "@accent.default" else "#00000000"),
						],
						props: [],
						listeners: [],
						focus_name: Unnamed,
						children: [],
					}),
				)
				.append(
					TeaRuntime.elem({
						tag: "prim-box",
						key: NoKey,
						attrs: [attr("layout-w", (vrow.depth * 16).to_str()), attr("layout-shrink", "0")],
						props: [],
						listeners: [],
						focus_name: Unnamed,
						children: [],
					}),
				)
			if vrow.has_children {
				$kids = $kids.append(
					TeaRuntime.elem({
						tag: "prim-box",
						key: NoKey,
						attrs: [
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
						props: [],
						listeners: chev_listeners,
						focus_name: Unnamed,
						children: [
							TeaRuntime.elem({
								tag: "prim-text",
								key: NoKey,
								attrs: [attr("font-family", "Segoe Fluent Icons"), attr("font-size", "10"), attr("color", "@text.secondary")],
								props: [],
								listeners: [],
								focus_name: Unnamed,
								children: [TeaRuntime.text(FluentCollections.tree_chevron_glyph(vrow))],
							}),
						],
					}),
				)
			} else {
				$kids = $kids.append(
					TeaRuntime.elem({
						tag: "prim-box",
						key: NoKey,
						attrs: [attr("layout-w", "22"), attr("layout-h", "22"), attr("layout-shrink", "0"), attr("pick", "none"), attr("a11y-hidden", "true")],
						props: [],
						listeners: [],
						focus_name: Unnamed,
						children: [],
					}),
				)
			}
			if !node.icon.is_empty() {
				$kids = $kids.append(
					TeaRuntime.elem({
						tag: "prim-text",
						key: NoKey,
						attrs: [attr("font-family", "Segoe Fluent Icons"), attr("font-size", "14"), attr("color", "@text.secondary"), attr("layout-shrink", "0"), attr("a11y-hidden", "true")],
						props: [],
						listeners: [],
						focus_name: Unnamed,
						children: [TeaRuntime.text(node.icon)],
					}),
				)
			}
		}
		$kids = $kids.append(tea_render_styled_cell(cell, col.align, col.numerals, tea_resolve_cell_font(col.font, table_font)))
		(bg_tok, bw) = tea_cell_bg_token(cell.presentation)
		var $attrs = [
			attr("layout-dir", "row"),
			attr("layout-align", "center"),
			attr("layout-pad", if (c_idx == 0) "0,8,0,4" else "0,4"),
			attr("layout-gap", "4"),
			attr("layout-w", "100%"),
			attr("layout-h", "100%"),
			attr("layout-min-w", "0"),
			attr("clip", "true"),
			attr("fill", bg_tok),
			attr("border-color", "@grid.line"),
			attr("border-width", bw),
			attr("a11y-role", "cell"),
			attr("a11y-col-index", c_idx.to_str()),
			attr("a11y-value-text", cell.text),
		]
		if !cell.tooltip.is_empty() {
			$attrs = $attrs.append(attr("tooltip", cell.tooltip)).append(attr("a11y-description", cell.tooltip))
		}
		$out = $out.append(
			TeaRuntime.elem({
				tag: "prim-box",
				key: NoKey,
				attrs: $attrs,
				props: [],
				listeners: [],
				focus_name: Unnamed,
				children: $kids,
			}),
		)
		$idx = $idx + 1
	}
	$out
}

tea_shader_raster_child : Str, Look.ShaderTexture -> List(TeaRuntime.VNode(msg))
tea_shader_raster_child = |slot, texture| match texture {
	RasterTexture(raster) => {
		source = RasterImage(raster)
		[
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
			}),
		]
	}
	NoTexture | AssetTexture(_) => []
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

tea_menu_button_island : TeaRuntime.Island(MenuButtonIslandProps, MenuEmitEvent)
tea_menu_button_island = TeaRuntime.island_store({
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
			toggle_open = is_open.set_value_by(props_l, |cur, p, _| if (p.enabled) !cur else Bool.False)
			close_open = is_open.set_value(|_, _| Bool.False)
			bg_s = props_l.map(|p| if (!p.enabled) "@control.disabled" else if (p.emphasis == 1) "@accent.default" else if (p.emphasis == 2) "@subtle.transparent" else if (p.emphasis == 3) "@critical.default" else "@control.default")
			fg_s = props_l.map(|p| if (!p.enabled) "@text.disabled" else if (p.emphasis == 1 or p.emphasis == 3) "@text.on-accent" else "@text.primary")
			btn = Signals.element(
				"prim-box",
				[
					Signals.attr("spec-kind", "menu-button"),
					Signals.attr("layout-dir", "row"),
					Signals.attr("layout-align", "center"),
					Signals.attr("layout-gap", "@space.gap"),
					Signals.attr("layout-pad", "@space.pad-y,@space.pad-x,@space.pad-y,@space.pad-x"),
					Signals.attr("layout-min-h", "@size.control-h"),
					Signals.attr_s("fill", bg_s),
					Signals.attr("border-color", "@stroke.control.default"),
					Signals.attr("focus-border-color", "@stroke.focus.outer"),
					Signals.attr("border-width", "1"),
					Signals.attr("radius", "4"),
					Signals.attr_s("focusable", props_l.map(|p| Look.bool_word(p.enabled))),
					Signals.attr_s("cursor", props_l.map(|p| if (p.enabled) "pointer" else "default")),
					Signals.attr("a11y-role", "button"),
					Signals.attr_s("a11y-name", props_l.map(|p| if (p.title.is_empty()) p.tooltip else p.title)),
					Signals.attr_s("a11y-expanded", open_s.map(Look.bool_word)),
					Signals.attr_presence("tooltip", props_l.map(|p| if (p.tooltip.is_empty()) Absent else Present(p.tooltip))),
					Signals.on_click(toggle_open),
				],
				[
					Signals.element(
						"prim-text",
						[Signals.attr("text-style", "body"), Signals.attr_s("color", fg_s)],
						[Signals.text_s(props_l.map(|p| p.title))],
					),
					Signals.element(
						"prim-text",
						[Signals.attr("font-family", "Segoe Fluent Icons"), Signals.attr("font-size", "10"), Signals.attr_s("color", fg_s)],
						[Signals.text("\u(E70D)")],
					),
				],
			)
			popup = Signals.when(
				open_s,
				|| {
					popup_rows = Signals.each(
						props_l.map(|p| Signals.Rows.distinct(p.items, |it| "${it.idx.to_str()}:${it.key}")),
						|row_ref| {
							it_r = row_ref.item()
							close_r = close_open.lift_row()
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
					Signals.element(
						"prim-box",
						[
							Signals.attr("spec-kind", "menu"),
							Signals.attr("overlay-kind", "menu"),
							Signals.attr("overlay-open", "true"),
							Signals.attr("overlay-placement", "bottom-start"),
							Signals.attr("overlay-backdrop", "acrylic"),
							Signals.attr("layout-dir", "column"),
							Signals.attr("layout-pad", "2,0,2,0"),
							Signals.attr("layout-min-w", "160"),
							Signals.attr("fill", "@menu.fill"),
							Signals.attr("border-color", "@menu.border"),
							Signals.attr("border-width", "1"),
							Signals.attr("radius", "8"),
							Signals.attr("a11y-role", "menu"),
							Signals.on("overlay-dismiss", is_open.set_value(|_, _| Bool.False)),
						],
						[popup_rows],
					)
				},
				|| Signals.element("prim-box", [Signals.attr("layout-w", "0"), Signals.attr("layout-h", "0")], []),
			)
			Signals.element("prim-box", [Signals.attr("layout-dir", "column")], [btn, popup])
		},
	),
})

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
			popup_rows = Signals.each(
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
			Signals.element(
				"prim-box",
				[
					Signals.attr("spec-kind", "menu"),
					Signals.attr("overlay-kind", "menu"),
					Signals.attr_s("overlay-open", open_s.map(Look.bool_word)),
					Signals.attr("overlay-placement", "cursor"),
					Signals.attr("overlay-backdrop", "acrylic"),
					Signals.attr("layout-dir", "column"),
					Signals.attr("layout-pad", "2,0,2,0"),
					Signals.attr("layout-min-w", "128"),
					Signals.attr("fill", "@menu.fill"),
					Signals.attr("border-color", "@menu.border"),
					Signals.attr("border-width", "1"),
					Signals.attr("radius", "8"),
					Signals.attr("clip", "true"),
					Signals.attr("a11y-role", "menu"),
					Signals.attr("a11y-name", "Context menu"),
					Signals.on("overlay-open-request", open_req),
					Signals.on("context-menu", open_req),
					Signals.on("overlay-dismiss", close_req),
				],
				[
					Signals.when(
						open_s,
						|| popup_rows,
						|| Signals.element("prim-box", [Signals.attr("layout-w", "0"), Signals.attr("layout-h", "0")], []),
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

selection_word : Look.WinSelection -> Str
selection_word = |sel| match sel {
	NoSelection => ""
	Selected(key) => key
}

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

density_word : Look.Density -> Str
density_word = |d| match d {
	Compact => "compact"
	Standard => "standard"
	Comfortable => "comfortable"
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

encode_shader_params : List(Look.ShaderParameter) -> Str
encode_shader_params = |params|
	Str.join_with(
		params.map(|p| if (p.name.contains("=") or p.name.contains("\n") or p.name.contains("\r")) "invalid shader parameter" else "${p.name}=${p.value.to_str()}"),
		"\n",
	)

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

graphic_attrs : TeaUi.GraphicDescription -> List(TeaRuntime.Attr)
graphic_attrs = |desc| match desc {
	Decorative => [attr("a11y-hidden", "true")]
	Described(props) => {
		base = [attr("a11y-role", "image"), attr("a11y-name", props.label)]
		match props.details {
			NoDetails => base
			Details(d) => base.append(attr("a11y-description", d))
		}
	}
}

surface_input : TeaUi.SurfaceInput(msg) -> (List(TeaRuntime.Attr), List(TeaRuntime.Listener(msg)))
surface_input = |input| match input {
	ReadOnly => ([], [])
	Interactive(props) => {
		(p_attrs, p_listeners) = match props.pointer {
			NoPointer => ([], [])
			Pointer(b) => {
				var $ls = []
				match b.down {
					NoHandler => {}
					Handle(fn) => {
						$ls = $ls.append({ event: "pointer-down", kind: 3, policies: if (b.capture == CaptureOnPress) 4 else 0, handler: Pointer(fn) })
					}
				}
				match b.move {
					NoHandler => {}
					Handle(fn) => {
						$ls = $ls.append({ event: "pointer-move", kind: 3, policies: if (b.move_policy == LatestMove) 8 else 0, handler: Pointer(fn) })
					}
				}
				match b.up {
					NoHandler => {}
					Handle(fn) => {
						$ls = $ls.append({ event: "pointer-up", kind: 3, policies: 0, handler: Pointer(fn) })
					}
				}
				match b.cancel {
					NoHandler => {}
					Handle(fn) => {
						$ls = $ls.append({ event: "pointer-cancel", kind: 3, policies: 0, handler: Pointer(fn) })
					}
				}
				([attr("pointer-zone", b.zone)], $ls)
			}
		}
		match props.keys {
			NoKeys => (p_attrs, p_listeners)
			FocusedKeys(k) => (
				p_attrs.append(attr("keymap-down", Look.Chord.keymap_word(k.chords))).append(attr("focusable", "true")),
				p_listeners.append({ event: "keydown", kind: 4, policies: 0, handler: Key(k.handle) }),
			)
		}
	}
}

encode_columns : List(Look.WinColumn) -> Str
encode_columns = |cols| Str.join_with(cols.map(|c| "${c.key}:${c.heading}"), "\n")

encode_list_items : List(FluentCollections.ListItem) -> Str
encode_list_items = |items|
	Str.join_with(
		items.map(
			|it| match it {
				ListGroup({ key, label }) => "G\t${key}\t${label}"
				ListRow({ key, cells, .. }) =>
					"R\t${key}\t${Str.join_with(cells.map(|c| c.text), "\t")}"
			},
		),
		"\n",
	)

encode_tree_items : List(FluentCollections.TreeItem) -> Str
encode_tree_items = |items|
	Str.join_with(
		items.map(|it| "${it.key}\t${if (it.expanded) "1" else "0"}\t${it.label}"),
		"\n",
	)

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

## Protocol 28 `LISTEN` listener `kind` bytes and `TeaUi.context_menu` open/dismiss wiring match host expectations (`close-request` = 1, `click` = 10 & 1, `focus-change` = 5, `pointer-down` = 3, `keydown` = 4, `overlay-open-request` = 1, `overlay-dismiss` = 1).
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
		and tea_wire_has_listen_kind(listen_bytes, "focus-change", 5)
		and tea_wire_has_listen_kind(listen_bytes, "pointer-down", 3)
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
	filter_ids = s0.handlers.to_list().keep_oks(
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
	tab_key_ids = s0.handlers.to_list().keep_oks(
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
