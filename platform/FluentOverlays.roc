import Clock
import Effect
import FluentControls
import FluentTokens
import IconInternal
import Look
import Primitive
import Program
import Signals exposing [Attr, Elem, HandlerOf, Signal]
import SystemFacts

## Pure-Roc Fluent 2 overlay surfaces (menu, flyout, tooltip, and ContentDialog)
## composed from `Primitive` `prim-box` overlay nodes. Overlay roots carry the
## `overlay-*` wire markers the Win32 overlay host lifts into popup surfaces and
## receive `overlay-dismiss` (Escape, click outside, dialog close) back.
FluentOverlays := [].{

	## Straight-alpha sRGB color (`#RRGGBBAA` on the wire).
	Rgba : SystemFacts.Rgba

	## Which Fluent overlay surface a `prim-box` root is (`overlay-kind`).
	OverlayKind : [Menu, Flyout, Tooltip, Dialog]

	## Where the host places an overlay relative to its anchor (`overlay-placement`).
	Placement : [
		TopStart,
		Top,
		TopEnd,
		BottomStart,
		Bottom,
		BottomEnd,
		LeftStart,
		Left,
		RightStart,
		Right,
		Auto,
		Cursor,
		Center,
	]

	## Virtual anchor box in DIPs for coordinate-anchored overlays
	## (`overlay-anchor-rect`). Zero `w` or `h` represents a point anchor
	## (for example a chart crosshair or hovered mark coordinate).
	AnchorRect : Look.AnchorRect

	## Coordinate origin of an [AnchorRect] (`overlay-anchor-space`).
	AnchorSpace : [ParentSpace, WindowSpace]

	## Width preset for a modal Fluent 2 ContentDialog.
	DialogSize : [Compact, Standard, Wide, Max, Custom(U32)]

	## Material behind an overlay surface (`overlay-backdrop`).
	Backdrop : [Acrylic, Solid, Smoke]

	## Colors for one menu item interaction state.
	MenuItemStateTokens : FluentTokens.MenuItemStateTokens

	## Chevron colors of a menu (drop-down) button.
	MenuButtonChevronTokens : FluentTokens.MenuButtonChevronTokens

	## Resolved MenuFlyout presenter, item, separator and menu-button chevron tokens.
	MenuTokens : FluentTokens.MenuTokens

	## Resolved FlyoutPresenter surface tokens.
	FlyoutTokens : FluentTokens.FlyoutTokens

	## Resolved ToolTip surface and text tokens.
	TooltipTokens : FluentTokens.TooltipTokens

	## Resolved ContentDialog smoke, surface, area, and text tokens.
	DialogTokens : FluentTokens.DialogTokens

	## Complete overlay token set: the shared Fluent tokens plus every overlay surface.
	OverlayTokens : {
		base : FluentTokens.Tokens,
		dark : Bool,
		high_contrast : Bool,
		reduced_motion : Bool,
		menu : MenuTokens,
		flyout : FlyoutTokens,
		tooltip : TooltipTokens,
		dialog : DialogTokens,
	}

	## One command inside a menu (`MenuFlyoutItem`).
	MenuActionProps(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		on_select : HandlerOf(ctx, {}),
		shortcut : Str ?? "",
		icon : IconInternal.CommandIcon ?? NoIcon,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
	}

	## One checkable item inside a menu (`ToggleMenuFlyoutItem`).
	MenuToggleProps(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		checked : Signal(ctx, Bool),
		on_toggle : HandlerOf(ctx, Bool),
		shortcut : Str ?? "",
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
	}

	## One item that opens a cascading submenu (`MenuFlyoutSubItem`).
	MenuSubmenuProps(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		items : List(MenuItem(ctx)),
		icon : IconInternal.CommandIcon ?? NoIcon,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
	}

	## An action, toggle, submenu or separator inside a menu surface.
	MenuItem(ctx) := [
		MenuAction(MenuActionProps(ctx)),
		MenuToggle(MenuToggleProps(ctx)),
		MenuSubmenu(MenuSubmenuProps(ctx)),
		MenuSeparator,
	]

	## Keyboard focus within one menu level: no item, or the item at an index.
	MenuFocus : [NoFocus, Focused(U64)]

	## What a menu row is, for keyboard navigation. A submenu records the first
	## focusable item of its own level so opening it can focus that item.
	MenuEntryKind : [Action, Toggle, Submenu(MenuFocus), Separator]

	## One menu row as keyboard navigation sees it.
	MenuEntry : {
		kind : MenuEntryKind,
		enabled : Bool,
		label : Str,
	}

	## Whether a menu level is the top-level presenter or a cascading submenu.
	MenuLevel : [RootMenu, NestedMenu]

	## The effect of one key press inside an open menu level.
	MenuKeyAction : [Move(U64), OpenSubmenu(U64), CloseSubmenu, Dismiss, Invoke(U64)]

	## Resolved visual state of one menu row.
	MenuItemVisual : [Rest, Hover, Pressed, SubmenuOpen, Disabled]

	## Props for `FluentOverlays.menu_surface`. `reference` is a focus-reference
	## prefix unique among live elements; menu rows register `<reference>/item/...`.
	MenuSurfaceProps(ctx) := {
		reference : Str,
		open : Signal(ctx, Bool),
		on_dismiss : HandlerOf(ctx, {}),
		label : Signal(ctx, Str) ?? Signals.const(""),
		placement : Placement ?? BottomStart,
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Props for `FluentOverlays.menu_button`. `reference` names the button for
	## focus return and prefixes its menu's focus references.
	MenuButtonProps(ctx) := {
		reference : Str,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		emphasis : FluentControls.ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Props for `FluentOverlays.hosted_uncontrolled_menu_button`, matching
	## `Ui.MenuButtonProps` (no caller-supplied `reference` or `open` signal).
	UncontrolledMenuButtonProps(ctx) := {
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		emphasis : FluentControls.ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Props for `FluentOverlays.context_menu`. The caller owns whether the menu is open.
	ContextMenuProps(ctx) := {
		reference : Str,
		open : Signal(ctx, Bool),
		on_open_change : HandlerOf(ctx, Bool),
		label : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Props for `FluentOverlays.flyout`. `label` names the surface for UIA.
	## Layout defaults match WinUI `FlyoutPresenter` (`pad: 15/16/17/16`, `min: 96x40`,
	## `max: 456x758`), and may be overridden for compact steppers or wide multi-month pickers.
	FlyoutProps(ctx) := {
		open : Signal(ctx, Bool),
		on_dismiss : HandlerOf(ctx, {}),
		label : Signal(ctx, Str) ?? Signals.const(""),
		placement : Placement ?? Top,
		pad : Primitive.Edges ?? Primitive.Edges.{ top: 15.0, right: 16.0, bottom: 17.0, left: 16.0 },
		min_w : Primitive.Dim ?? Px(96.0),
		min_h : Primitive.Dim ?? Px(40.0),
		max_w : Primitive.Dim ?? Px(456.0),
		max_h : Primitive.Dim ?? Px(758.0),
	}

	## Whether the host shows a tooltip on hover / keyboard focus after its delay,
	## or the caller decides.
	TooltipVisibility(ctx) : [Automatic, Controlled(Signal(ctx, Bool))]

	## Props for `FluentOverlays.tooltip`. Delays default to 800 ms to show
	## (2x the 400 ms mouse hover time), 600 ms to re-show, and the 83 ms
	## `controlFaster` fade out.
	TooltipProps(ctx) := {
		text : Signal(ctx, Str),
		visibility : TooltipVisibility(ctx) ?? Automatic,
		placement : Placement ?? Top,
		show_delay_ms : U32 ?? 800,
		reshow_delay_ms : U32 ?? 600,
	}

	## Props for `FluentOverlays.hosted_anchored_tooltip`: a click-through,
	## non-focusable Fluent 2 Acrylic tooltip anchored to a reactive [AnchorRect].
	AnchoredTooltipProps(ctx) := {
		open : Signal(ctx, Bool),
		anchor : Signal(ctx, AnchorRect),
		space : AnchorSpace ?? ParentSpace,
		placement : Placement ?? Top,
		gap_dip : U32 ?? 8,
		label : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Props for `FluentOverlays.hosted_anchored_flyout`: a focusable,
	## light-dismissing Fluent 2 Acrylic flyout anchored to a reactive [AnchorRect].
	AnchoredFlyoutProps(ctx) := {
		open : Signal(ctx, Bool),
		anchor : Signal(ctx, AnchorRect),
		on_dismiss : HandlerOf(ctx, {}),
		space : AnchorSpace ?? ParentSpace,
		placement : Placement ?? Top,
		gap_dip : U32 ?? 8,
		label : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Props for `FluentOverlays.dialog` and `FluentOverlays.hosted_dialog`.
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

	## `HKCU\Control Panel\Desktop\MenuShowDelay` default: hover delay before a submenu opens.
	menu_show_delay_ms : U32
	menu_show_delay_ms = 400

	## Derive every overlay token from a [SystemFacts] snapshot via [FluentTokens.derive].
	derive : SystemFacts -> OverlayTokens
	derive = |facts| {
		base = FluentTokens.derive(facts)
		{
			base,
			dark: base.dark,
			high_contrast: base.high_contrast,
			reduced_motion: base.reduced_motion,
			menu: base.overlay.menu,
			flyout: base.overlay.flyout,
			tooltip: base.overlay.tooltip,
			dialog: base.overlay.dialog,
		}
	}

	## Convenience default Light overlay tokens.
	default_light : OverlayTokens
	default_light = derive(SystemFacts.default_light)

	## Convenience default Dark overlay tokens.
	default_dark : OverlayTokens
	default_dark = derive(SystemFacts.default_dark)

	## Pure-Roc Fluent 2 MenuFlyout presenter: radius 8, 1 DIP
	## `stroke.surface.flyout` border (2 DIP `windowText` in HC), acrylic, 32 DIP
	## min height, keyboard navigation with wrapping, Home/End, cascading
	## submenus and type-ahead, `a11y-role="menu"` with `menu-item` rows.
	menu_surface : MenuSurfaceProps(ctx), List(MenuItem(ctx)), Signal(ctx, OverlayTokens) -> Elem(ctx)
	menu_surface = |props, items, tokens| {
		dismiss = props.on_dismiss.from_payload_by(Signals.const({}), |_, _| {})
		Primitive.box(
			{
				layout: props.open.map(|open| overlay_layout(open, props.placement, menu_open_layout)),
				paint: { open: props.open, tokens }.Signals.Signal.map(
					|{ open, tokens: t }| surface_paint(open, t.menu.fill, t.menu.border, t.menu.border_width, 8.0, Bool.False),
				),
				a11y: props.label.map(|name| Primitive.A11y.{ role: Role(Menu), name }),
				extra_attrs: overlay_root_attrs(Menu, props.open, props.placement, tokens)
					.concat([
						Signals.attr("spec-kind", "menu"),
						Signals.on("overlay-dismiss", dismiss),
					])
					.concat(props.extra_attrs),
			},
			[
				Signals.when(
					props.open,
					|| menu_tree(props.reference, items, props.on_dismiss, tokens),
					|| empty_elem(),
				),
			],
		)
	}

	## Self-hosted MenuFlyout presenter using host-resolved `@menu.*` tokens with
	## zero `roc-system-facts` subscriptions.
	hosted_menu_surface : MenuSurfaceProps(ctx), List(MenuItem(ctx)) -> Elem(ctx)
	hosted_menu_surface = |props, items| {
		dismiss = props.on_dismiss.from_payload_by(Signals.const({}), |_, _| {})
		Primitive.static_box(
			{
				layout: menu_open_layout(placement_inset(props.placement)),
				paint: Primitive.Paint.{
					fill_token: "@menu.fill",
					border_token: "@menu.border",
					border_width: Uniform(1.0),
					radius: 8.0,
				},
				a11y: Primitive.A11y.{ role: Role(Menu) },
				extra_attrs: hosted_overlay_root_attrs(Menu, props.open, props.placement)
					.concat([
						Signals.attr("spec-kind", "menu"),
						Signals.attr_s("a11y-name", props.label),
						Signals.on("overlay-dismiss", dismiss),
					])
					.concat(props.extra_attrs),
			},
			[
				Signals.when(
					props.open,
					|| hosted_menu_tree(props.reference, items, props.on_dismiss),
					|| empty_elem(),
				),
			],
		)
	}

	## Pure-Roc Fluent 2 DropDownButton: a Standard button body
	## with a trailing 12 DIP down chevron (`U+E96E` fallback glyph at 8), opening
	## its menu `BottomStart` on click, Space / Enter, Alt+Down or F4, exposing
	## `a11y-expanded` and returning focus to the button when the menu closes.
	menu_button : Signal(ctx, Str), MenuButtonProps(ctx), List(MenuItem(ctx)), Signal(ctx, OverlayTokens) -> Elem(ctx)
	menu_button = |title, props, items, tokens| menu_button_view(title, props, items, tokens)

	## Self-hosted `menu_button` styled with host-resolved `@control.*` /
	## `@accent.*` / `@subtle.*` / `@critical.*` state-paint tokens and zero
	## `roc-system-facts` subscriptions.
	hosted_menu_button : Signal(ctx, Str), MenuButtonProps(ctx), List(MenuItem(ctx)) -> Elem(ctx)
	hosted_menu_button = |title, props, items| hosted_menu_button_view(title, props, items)

	## Self-hosted uncontrolled `menu_button` for `Ui.menu_button`: manages its
	## own `open : Bool` state internally via `Signals.state` without requiring a
	## caller `reference` or `roc-system-facts` subscription.
	hosted_uncontrolled_menu_button : Signal(ctx, Str), UncontrolledMenuButtonProps(ctx), List(MenuItem(ctx)) -> Elem(ctx)
	hosted_uncontrolled_menu_button = |title, props, items| FluentOverlays.hosted_menu_button(
		title,
		{
			reference: "",
			enabled: props.enabled,
			emphasis: props.emphasis,
			tooltip: props.tooltip,
		},
		items,
	)

	## Pure-Roc Fluent 2 context menu:
	## opens on right-click (`button == 2`), Shift+F10 or the ContextMenu key on
	## `content`, placed at the cursor (`overlay-placement="cursor"`).
	context_menu : ContextMenuProps(ctx), List(MenuItem(ctx)), Elem(ctx), Signal(ctx, OverlayTokens) -> Elem(ctx)
	context_menu = |props, items, content, tokens| {
		on_pointer = props.on_open_change.from_payload_by(
			props.open,
			|open, ev| match ev {
				Ok(ptr) if ptr.button == 2 => Bool.True
				_ => open
			},
		)
		on_key = props.on_open_change.from_payload_by(
			props.open,
			|open, ev| match ev {
				Ok(key_ev) if FluentOverlays.is_context_menu_key(key_ev) => Bool.True
				_ => open
			},
		)
		close = props.on_open_change.from_payload_by(Signals.const({}), |_, _| Bool.False)
		Primitive.box(
			{
				layout: Signals.const(Primitive.Layout.{ dir: Column }),
				input: {
					on_pointer_down: Handle(on_pointer),
					on_key_down: Handle(on_key),
				},
				extra_attrs: [Signals.attr("spec-kind", "context-menu")],
			},
			[
				content,
				FluentOverlays.menu_surface(
					{
						reference: props.reference,
						open: props.open,
						on_dismiss: close,
						label: props.label,
						placement: Cursor,
					},
					items,
					tokens,
				),
			],
		)
	}

	## Self-hosted controlled context menu using host-resolved `@menu.*` tokens
	## with zero `roc-system-facts` subscriptions.
	hosted_context_menu : ContextMenuProps(ctx), List(MenuItem(ctx)), Elem(ctx) -> Elem(ctx)
	hosted_context_menu = |props, items, content| {
		on_pointer = props.on_open_change.from_payload_by(
			props.open,
			|open, ev| match ev {
				Ok(ptr) if ptr.button == 2 => Bool.True
				_ => open
			},
		)
		on_key = props.on_open_change.from_payload_by(
			props.open,
			|open, ev| match ev {
				Ok(key_ev) if FluentOverlays.is_context_menu_key(key_ev) => Bool.True
				_ => open
			},
		)
		close = props.on_open_change.from_payload_by(Signals.const({}), |_, _| Bool.False)
		Primitive.static_box(
			{
				input: {
					on_pointer_down: Handle(on_pointer),
					on_key_down: Handle(on_key),
				},
				extra_attrs: [Signals.attr("spec-kind", "context-menu")],
			},
			[
				content,
				FluentOverlays.hosted_menu_surface(
					{
						reference: props.reference,
						open: props.open,
						on_dismiss: close,
						label: props.label,
						placement: Cursor,
					},
					items,
				),
			],
		)
	}

	## Self-hosted uncontrolled context menu for `Ui.context_menu`. Keeps
	## `content : Elem(ctx)` directly in `ctx` while managing open state inside
	## its token-styled child menu surface (`overlay-placement="cursor"`),
	## opening on `overlay-open-request` or `context-menu` and closing on
	## `overlay-dismiss` or item selection with zero `roc-system-facts`.
	hosted_uncontrolled_context_menu : List(MenuItem(ctx)), Elem(ctx) -> Elem(ctx)
	hosted_uncontrolled_context_menu = |items, content| {
		menu_carrier = Signals.state(
			Bool.False,
			|local| {
				open = local.signal()
				on_open = local.set_value(|_, _| Bool.True)
				on_dismiss = local.set_value(|_, _| Bool.False)
				FluentOverlays.hosted_menu_surface(
					{
						reference: "",
						open,
						on_dismiss,
						placement: Cursor,
						extra_attrs: [
							Signals.on("overlay-open-request", on_open),
							Signals.on("context-menu", on_open),
						],
					},
					lift_items(items),
				)
			},
		)
		Primitive.static_box(
			{
				extra_attrs: [Signals.attr("spec-kind", "context-menu")],
			},
			[content, menu_carrier],
		)
	}

	## Pure-Roc Fluent 2 Flyout: radius 8, acrylic, 1 DIP
	## `stroke.surface.flyout` border (2 DIP `windowText` in HC), WinUI content
	## padding 16 / 15 / 16 / 17 inside the border, 96 x 40 min and 456 x 758 max,
	## `shadow.flyout`, light dismiss and Escape (`overlay-dismiss`).
	flyout : FlyoutProps(ctx), Elem(ctx), Signal(ctx, OverlayTokens) -> Elem(ctx)
	flyout = |props, content, tokens| {
		dismiss = props.on_dismiss.from_payload_by(Signals.const({}), |_, _| {})
		open_layout = |inset| flyout_open_layout_sized(
			inset,
			{
				pad: props.pad,
				min_w: props.min_w,
				min_h: props.min_h,
				max_w: props.max_w,
				max_h: props.max_h,
			},
		)
		Primitive.box(
			{
				layout: props.open.map(|open| overlay_layout(open, props.placement, open_layout)),
				paint: { open: props.open, tokens }.Signals.Signal.map(
					|{ open, tokens: t }| surface_paint(open, t.flyout.fill, t.flyout.border, t.flyout.border_width, 8.0, Bool.True),
				),
				a11y: props.label.map(|name| Primitive.A11y.{ role: Role(Group), name }),
				extra_attrs: overlay_root_attrs(Flyout, props.open, props.placement, tokens)
					.concat([
						Signals.attr("spec-kind", "flyout"),
						Signals.on("overlay-dismiss", dismiss),
					]),
			},
			[Signals.when(props.open, || content, || empty_elem())],
		)
	}

	## Self-hosted Flyout using host-resolved `@menu.fill` / `@menu.border`
	## tokens with zero `roc-system-facts` subscriptions.
	hosted_flyout : FlyoutProps(ctx), Elem(ctx) -> Elem(ctx)
	hosted_flyout = |props, content| {
		dismiss = props.on_dismiss.from_payload_by(Signals.const({}), |_, _| {})
		Primitive.static_box(
			{
				layout: flyout_open_layout_sized(
					placement_inset(props.placement),
					{
						pad: props.pad,
						min_w: props.min_w,
						min_h: props.min_h,
						max_w: props.max_w,
						max_h: props.max_h,
					},
				),
				paint: Primitive.Paint.{
					fill_token: "@menu.fill",
					border_token: "@menu.border",
					border_width: Uniform(1.0),
					radius: 8.0,
					clip: Bool.True,
				},
				a11y: Primitive.A11y.{ role: Role(Group) },
				extra_attrs: hosted_overlay_root_attrs(Flyout, props.open, props.placement)
					.concat([
						Signals.attr("spec-kind", "flyout"),
						Signals.attr_s("a11y-name", props.label),
						Signals.on("overlay-dismiss", dismiss),
					]),
			},
			[Signals.when(props.open, || content, || empty_elem())],
		)
	}

	## Pure-Roc Fluent 2 ToolTip attached to `owner`: radius 4,
	## acrylic, 1 DIP `stroke.surface.flyout` border, padding 9 / 6 / 9 / 8 inside
	## the border, `caption` text in `text.primary`, 320 DIP max width,
	## `shadow.tooltip`, never focusable, `a11y-role="tooltip"`.
	tooltip : TooltipProps(ctx), Elem(ctx), Signal(ctx, OverlayTokens) -> Elem(ctx)
	tooltip = |props, owner, tokens| {
		open = match props.visibility {
			Automatic => Signals.const(Bool.False)
			Controlled(signal) => signal
		}
		has_text = props.text.map(|text| !text.is_empty())
		trigger = match props.visibility {
			Automatic => "automatic"
			Controlled(_) => "controlled"
		}
		surface = Primitive.box(
			{
				layout: Signals.const(
					Primitive.Layout.{
						dir: Column,
						pos: Absolute,
						inset: placement_inset(props.placement),
						pad: Primitive.Edges.{ top: 6.0, right: 9.0, bottom: 8.0, left: 9.0 },
						max_w: Px(320.0),
					},
				),
				paint: tokens.map(
					|t| Primitive.Paint.{
						fill: Color(t.tooltip.fill),
						border_color: Color(t.tooltip.border),
						border_width: Uniform(t.tooltip.border_width),
						radius: 4.0,
					},
				),
				a11y: props.text.map(|name| Primitive.A11y.{ role: Role(Tooltip), name }),
				extra_attrs: overlay_root_attrs(Tooltip, open, props.placement, tokens)
					.concat([
						Signals.attr("spec-kind", "tooltip"),
						Signals.attr("tooltip-trigger", trigger),
						Signals.attr("tooltip-delay-ms", props.show_delay_ms.to_str()),
						Signals.attr("tooltip-reshow-ms", props.reshow_delay_ms.to_str()),
						Signals.attr_s(
							"tooltip-hide-ms",
							tokens.map(|t| if (t.reduced_motion) "0" else FluentTokens.control_faster_ms.to_str()),
						),
					]),
			},
			[
				Primitive.text(
					props.text,
					{
						style: tokens.map(
							|t| text_paint(t.base.typography.caption, t.tooltip.text, Wrap),
						),
					},
				),
			],
		)
		Primitive.box(
			{
				layout: Signals.const(Primitive.Layout.{ dir: Column }),
				extra_attrs: [Signals.attr("spec-kind", "tooltip-owner")],
			},
			[owner, Signals.when(has_text, || surface, || empty_elem())],
		)
	}

	## Self-hosted ToolTip attached to `owner` using host-resolved `@tooltip.*`
	## tokens with zero `roc-system-facts` subscriptions.
	hosted_tooltip : TooltipProps(ctx), Elem(ctx) -> Elem(ctx)
	hosted_tooltip = |props, owner| {
		open = match props.visibility {
			Automatic => Signals.const(Bool.False)
			Controlled(signal) => signal
		}
		has_text = props.text.map(|text| !text.is_empty())
		trigger = match props.visibility {
			Automatic => "automatic"
			Controlled(_) => "controlled"
		}
		surface = Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Column,
					pos: Absolute,
					inset: placement_inset(props.placement),
					pad: Primitive.Edges.{ top: 6.0, right: 9.0, bottom: 8.0, left: 9.0 },
					max_w: Px(320.0),
				},
				paint: Primitive.Paint.{
					fill_token: "@tooltip.fill",
					border_token: "@tooltip.border",
					border_width: Uniform(1.0),
					radius: 4.0,
				},
				a11y: Primitive.A11y.{ role: Role(Tooltip) },
				extra_attrs: hosted_overlay_root_attrs(Tooltip, open, props.placement)
					.concat([
						Signals.attr("spec-kind", "tooltip"),
						Signals.attr_s("a11y-name", props.text),
						Signals.attr("tooltip-trigger", trigger),
						Signals.attr("tooltip-delay-ms", props.show_delay_ms.to_str()),
						Signals.attr("tooltip-reshow-ms", props.reshow_delay_ms.to_str()),
						Signals.attr("tooltip-hide-ms", FluentTokens.control_faster_ms.to_str()),
					]),
			},
			[
				Primitive.static_text(
					props.text,
					{
						style: Primitive.TextPaint.{
							text_style: "caption",
							color_token: "@tooltip.text",
						},
					},
				),
			],
		)
		Primitive.static_box(
			{
				extra_attrs: [Signals.attr("spec-kind", "tooltip-owner")],
			},
			[owner, Signals.when(has_text, || surface, || empty_elem())],
		)
	}

	## Self-hosted coordinate-anchored Fluent 2 ToolTip styled with host-resolved
	## `@tooltip.*` tokens. Accepts an arbitrary `Elem(ctx)` body (e.g. a
	## multi-series chart crosshair readout), is click-through (`WS_EX_TRANSPARENT`),
	## and repositions smoothly at 60 fps without recreating its popup HWND.
	hosted_anchored_tooltip : AnchoredTooltipProps(ctx), Elem(ctx) -> Elem(ctx)
	hosted_anchored_tooltip = |props, content| Primitive.static_box(
		{
			layout: Primitive.Layout.{
				dir: Column,
				pos: Absolute,
				inset: placement_inset(props.placement),
				pad: Primitive.Edges.{ top: 6.0, right: 9.0, bottom: 8.0, left: 9.0 },
				max_w: Px(320.0),
			},
			paint: Primitive.Paint.{
				fill_token: "@tooltip.fill",
				border_token: "@tooltip.border",
				border_width: Uniform(1.0),
				radius: 4.0,
			},
			a11y: Primitive.A11y.{ role: Role(Tooltip) },
			extra_attrs: hosted_overlay_root_attrs(Tooltip, props.open, props.placement)
				.concat([
					Signals.attr("spec-kind", "tooltip"),
					Signals.attr("tooltip-trigger", "controlled"),
					Signals.attr_s("overlay-anchor-rect", props.anchor.map(FluentOverlays.encode_anchor_rect)),
					Signals.attr("overlay-anchor-space", FluentOverlays.encode_anchor_space(props.space)),
					Signals.attr("overlay-gap-dip", props.gap_dip.to_str()),
					Signals.attr_s("a11y-name", props.label),
				]),
		},
		[Signals.when(props.open, || content, || empty_elem())],
	)

	## Self-hosted coordinate-anchored Fluent 2 Flyout styled with host-resolved
	## `@menu.*` tokens. Focusable and light-dismissing on outside clicks or Escape,
	## suitable for chart mark drill-down popovers and canvas inspectors.
	hosted_anchored_flyout : AnchoredFlyoutProps(ctx), Elem(ctx) -> Elem(ctx)
	hosted_anchored_flyout = |props, content| {
		dismiss = props.on_dismiss.from_payload_by(Signals.const({}), |_, _| {})
		Primitive.static_box(
			{
				layout: flyout_open_layout(placement_inset(props.placement)),
				paint: Primitive.Paint.{
					fill_token: "@menu.fill",
					border_token: "@menu.border",
					border_width: Uniform(1.0),
					radius: 8.0,
					clip: Bool.True,
				},
				a11y: Primitive.A11y.{ role: Role(Group) },
				extra_attrs: hosted_overlay_root_attrs(Flyout, props.open, props.placement)
					.concat([
						Signals.attr("spec-kind", "flyout"),
						Signals.attr_s("overlay-anchor-rect", props.anchor.map(FluentOverlays.encode_anchor_rect)),
						Signals.attr("overlay-anchor-space", FluentOverlays.encode_anchor_space(props.space)),
						Signals.attr("overlay-gap-dip", props.gap_dip.to_str()),
						Signals.attr_s("a11y-name", props.label),
						Signals.on("overlay-dismiss", dismiss),
					]),
			},
			[Signals.when(props.open, || content, || empty_elem())],
		)
	}

	## Pure-Roc Fluent 2 ContentDialog: modal, centered over a
	## `background.smoke.default` smoke layer, 320..548 wide and 184..756 tall,
	## radius 8, 1 DIP `stroke.surface.default` border (2 DIP `windowText` in HC),
	## a 24 DIP `background.layer.alt` content area with a `subtitle` title and
	## optional `text.secondary` subtitle, and a separated 24 DIP command area on
	## `background.solid.base` with 8 DIP between buttons.
	dialog : DialogProps(ctx), Elem(ctx), Signal(ctx, OverlayTokens) -> Elem(ctx)
	dialog = |props, content, tokens| dialog_view(props, content, tokens)

	## Self-hosted Fluent 2 ContentDialog for `Ui.dialog`. Keeps `content` and
	## optional `footer` directly in `ctx` and styles every region with
	## host-resolved `@dialog.*` / `@smoke` tokens (`OverlayBridge` supplies live
	## `SceneTokens` automatically with zero `roc-system-facts` subscriptions).
	hosted_dialog : DialogProps(ctx), Elem(ctx) -> Elem(ctx)
	hosted_dialog = |props, content| hosted_dialog_view(props, content)

	# --- Pure helpers (exported for unit testing) ---

	## Encode an [OverlayKind] as its `overlay-kind` wire word.
	encode_kind : OverlayKind -> Str
	encode_kind = |kind| match kind {
		Menu => "menu"
		Flyout => "flyout"
		Tooltip => "tooltip"
		Dialog => "dialog"
	}

	## Encode a [Placement] as its canonical `overlay-placement` wire word.
	encode_placement : Placement -> Str
	encode_placement = |placement| match placement {
		TopStart => "top-start"
		Top => "top"
		TopEnd => "top-end"
		BottomStart => "bottom-start"
		Bottom => "bottom"
		BottomEnd => "bottom-end"
		LeftStart => "left-start"
		Left => "left"
		RightStart => "right-start"
		Right => "right"
		Auto => "auto"
		Cursor => "cursor"
		Center => "center"
	}

	## Encode an [AnchorRect] as its `overlay-anchor-rect` wire string (`"x,y,w,h"`),
	## clamping negative sizes to `0`.
	encode_anchor_rect : AnchorRect -> Str
	encode_anchor_rect = |rect| {
		w = if (rect.w < 0.0) 0.0 else rect.w
		h = if (rect.h < 0.0) 0.0 else rect.h
		"${rect.x.to_str()},${rect.y.to_str()},${w.to_str()},${h.to_str()}"
	}

	## Encode an [AnchorSpace] as its `overlay-anchor-space` wire word.
	encode_anchor_space : AnchorSpace -> Str
	encode_anchor_space = |space| match space {
		ParentSpace => "parent"
		WindowSpace => "window"
	}

	## Minimum and maximum width bounds in DIPs for a [DialogSize] preset.
	## The host additionally clamps dialogs to `owner_client_rect.inset(12 * scale)`.
	dialog_size_bounds : DialogSize -> { min_w : U32, max_w : U32 }
	dialog_size_bounds = |size| match size {
		Compact => { min_w: 320, max_w: 360 }
		Standard => { min_w: 320, max_w: 548 }
		Wide => { min_w: 480, max_w: 760 }
		Max => { min_w: 480, max_w: 1200 }
		Custom(w) => {
			clamped = if (w < 320) 320 else if (w > 1200) 1200 else w
			{ min_w: 320, max_w: clamped }
		}
	}

	## Encode a [Backdrop] as its `overlay-backdrop` wire word.
	encode_backdrop : Backdrop -> Str
	encode_backdrop = |backdrop| match backdrop {
		Acrylic => "acrylic"
		Solid => "solid"
		Smoke => "smoke"
	}

	## The backdrop an overlay kind paints: dialogs sit on smoke; the other
	## surfaces are acrylic, or solid `window` under High Contrast.
	backdrop_for : OverlayKind, OverlayTokens -> Backdrop
	backdrop_for = |kind, tokens| match kind {
		Dialog => Smoke
		_ => if (tokens.high_contrast) Solid else Acrylic
	}

	## Whether the host light-dismisses an overlay kind on an outside press
	## (menus and flyouts light-dismiss; dialogs do not; tooltips never take input).
	dismisses_on_outside : OverlayKind -> Bool
	dismisses_on_outside = |kind| match kind {
		Menu | Flyout => Bool.True
		Tooltip | Dialog => Bool.False
	}

	## The `paint-shadow` preset of an overlay kind (`shadow.tooltip`,
	## `shadow.flyout`, `shadow.dialog`); none under High Contrast.
	shadow_preset : OverlayKind, OverlayTokens -> [NoShadow, Shadow(Str)]
	shadow_preset = |kind, tokens| {
		if tokens.high_contrast {
			return NoShadow
		}
		name = match kind {
			Tooltip => "tooltip"
			Menu | Flyout => "flyout"
			Dialog => "dialog"
		}
		scheme = if (tokens.dark) "dark" else "light"
		Shadow("${name}-${scheme}")
	}

	## Whether a menu row takes keyboard focus (enabled and not a separator).
	is_focusable_entry : MenuEntry -> Bool
	is_focusable_entry = |entry| entry.enabled and entry.kind != Separator

	## Whether a menu panel container itself should accept keyboard focus:
	## only when the level has zero enabled non-separator items, so focus
	## starts on and stays strictly on `MenuItem`s whenever items exist.
	menu_panel_focusable : List(MenuEntry) -> Bool
	menu_panel_focusable = |entries| !entries.any(FluentOverlays.is_focusable_entry)

	## The first focusable row of a menu level, or `NoFocus` when every row is
	## disabled or a separator.
	first_focusable : List(MenuEntry) -> MenuFocus
	first_focusable = |entries| scan_focusable(entries, 0, Next)

	## Step keyboard focus within one menu level: Down/Up move to
	## the next/previous focusable row and wrap, skipping separators and disabled
	## rows (from `NoFocus` Down picks the first, Up the last); Home/End jump;
	## Right opens a focused submenu; Left closes a submenu; Escape closes a
	## submenu or dismisses the menu; Enter/Space invoke (or open) the focused
	## row; a single character moves to the next row whose label starts with it.
	step_menu_focus : List(MenuEntry), MenuFocus, Primitive.KeyEvent, MenuLevel -> Try(MenuKeyAction, [Ignored])
	step_menu_focus = |entries, focus, key_ev, level| {
		if key_ev.mods.ctrl or key_ev.mods.alt or key_ev.mods.meta {
			return Err(Ignored)
		}
		count = entries.len()
		last = if (count == 0) 0 else count - 1
		key = key_ev.key
		if key == "ArrowDown" {
			start = match focus {
				Focused(idx) => idx + 1
				NoFocus => 0
			}
			move_to(scan_focusable(entries, start, Next))
		} else if key == "ArrowUp" {
			start = match focus {
				Focused(idx) => if (idx == 0) last else idx - 1
				NoFocus => last
			}
			move_to(scan_focusable(entries, start, Prev))
		} else if key == "Home" {
			move_to(scan_focusable(entries, 0, Next))
		} else if key == "End" {
			move_to(scan_focusable(entries, last, Prev))
		} else if key == "ArrowRight" {
			match focused_entry(entries, focus) {
				Ok((idx, entry)) if is_submenu_entry(entry) => Ok(OpenSubmenu(idx))
				_ => Err(Ignored)
			}
		} else if key == "ArrowLeft" {
			match level {
				NestedMenu => Ok(CloseSubmenu)
				RootMenu => Err(Ignored)
			}
		} else if key == "Escape" {
			match level {
				NestedMenu => Ok(CloseSubmenu)
				RootMenu => Ok(Dismiss)
			}
		} else if key == "Enter" or key == "Space" or key == " " {
			match focused_entry(entries, focus) {
				Ok((idx, entry)) => if (is_submenu_entry(entry)) Ok(OpenSubmenu(idx)) else Ok(Invoke(idx))
				Err(_) => Err(Ignored)
			}
		} else {
			match type_ahead_byte(key) {
				Ok(byte) => {
					start = match focus {
						Focused(idx) => idx + 1
						NoFocus => 0
					}
					move_to(scan_type_ahead(entries, start, byte))
				}
				Err(_) => Err(Ignored)
			}
		}
	}

	## Resolve a menu row's visual state with precedence
	## Disabled > Pressed > Hover (pointer or keyboard focus) > SubmenuOpen > Rest.
	menu_item_visual : Bool, Bool, Bool, Bool -> MenuItemVisual
	menu_item_visual = |enabled, active, pressed, submenu_open|
		if !enabled {
			Disabled
		} else if pressed {
			Pressed
		} else if active {
			Hover
		} else if submenu_open {
			SubmenuOpen
		} else {
			Rest
		}

	## The colors of one menu row state.
	menu_item_tokens : MenuTokens, MenuItemVisual -> MenuItemStateTokens
	menu_item_tokens = |menu, visual| match visual {
		Rest => menu.rest
		Hover => menu.hover
		Pressed => menu.pressed
		SubmenuOpen => menu.submenu_open
		Disabled => menu.disabled
	}

	## Label indent of a menu level in DIPs: 0 with neither checks nor
	## icons, 28 with either, 56 with both.
	menu_label_indent : Bool, Bool -> F32
	menu_label_indent = |has_check, has_icon| (if (has_check) 28.0 else 0.0) + (if (has_icon) 28.0 else 0.0)

	## Whether a key opens a menu button's menu besides click / Space / Enter:
	## Alt+Down or F4 (matching SplitButton and ComboBox).
	is_menu_open_key : Primitive.KeyEvent -> Bool
	is_menu_open_key = |key_ev|
		(key_ev.key == "ArrowDown" and key_ev.mods.alt and !key_ev.mods.ctrl)
			or (key_ev.key == "F4" and !key_ev.mods.alt and !key_ev.mods.ctrl and !key_ev.mods.shift)

	## Whether a key requests a context menu: Shift+F10 or the ContextMenu
	## (Application) key.
	is_context_menu_key : Primitive.KeyEvent -> Bool
	is_context_menu_key = |key_ev|
		(key_ev.key == "F10" and key_ev.mods.shift and !key_ev.mods.ctrl and !key_ev.mods.alt)
			or key_ev.key == "ContextMenu"

	## Apply a UIA `a11y-action` (`Expand`, `Collapse`, `Click`) to a menu button's `open` flag.
	apply_menu_button_a11y_action : Bool, Bool, Try(Primitive.A11yActionEvent, Primitive.A11yActionDecodeError) -> Bool
	apply_menu_button_a11y_action = |open, enabled, ev|
		if !enabled {
			open
		} else {
			match ev {
				Ok(Expand) => Bool.True
				Ok(Collapse) => Bool.False
				Ok(Click) => !open
				_ => open
			}
		}
}

MenuNav : {
	open : List(U64),
	active : [NoActive, ActiveAt(List(U64))],
	pressed : [NoPress, PressedAt(List(U64))],
	pending : [NoPending, PendingAt(List(U64))],
	keyboard : Bool,
}

initial_nav : MenuNav
initial_nav = { open: [], active: NoActive, pressed: NoPress, pending: NoPending, keyboard: Bool.False }

bool_word : Bool -> Str
bool_word = |value| if (value) "true" else "false"

empty_elem : () -> Elem(ctx)
empty_elem = || Primitive.static_box({ layout: Primitive.Layout.{ pos: Absolute, w: Px(0.0), h: Px(0.0) } }, [])

text_paint : FluentTokens.TextStyle, SystemFacts.Rgba, Primitive.TextWrap -> Primitive.TextPaint
text_paint = |preset, color, wrap| text_paint_aligned(preset, color, Start, wrap)

text_paint_aligned : FluentTokens.TextStyle, SystemFacts.Rgba, Primitive.TextAlign, Primitive.TextWrap -> Primitive.TextPaint
text_paint_aligned = |preset, color, align, wrap| Primitive.TextPaint.{
	font_family: preset.font_family,
	font_size: preset.font_size,
	font_weight: preset.font_weight,
	color,
	align,
	wrap,
}

glyph_paint : F32, SystemFacts.Rgba -> Primitive.TextPaint
glyph_paint = |size, color| Primitive.TextPaint.{
	font_family: "Segoe Fluent Icons",
	font_size: size,
	font_weight: 400,
	color,
	align: Center,
	wrap: NoWrap,
}

motion_transitions : Bool, List(Primitive.Transition) -> List(Primitive.Transition)
motion_transitions = |reduced_motion, items| if (reduced_motion) [] else items

## Wire markers shared by every overlay root (`overlay-*`, `paint-shadow`).
overlay_root_attrs : FluentOverlays.OverlayKind, Signal(ctx, Bool), FluentOverlays.Placement, Signal(ctx, FluentOverlays.OverlayTokens) -> List(Attr(ctx))
overlay_root_attrs = |kind, open, placement, tokens| [
	Signals.attr("overlay-kind", FluentOverlays.encode_kind(kind)),
	Signals.attr_s("overlay-open", open.map(bool_word)),
	Signals.attr("overlay-placement", FluentOverlays.encode_placement(placement)),
	Signals.attr_s("overlay-backdrop", tokens.map(|t| FluentOverlays.encode_backdrop(FluentOverlays.backdrop_for(kind, t)))),
	Signals.attr("overlay-dismiss-on-outside", bool_word(FluentOverlays.dismisses_on_outside(kind))),
	Signals.attr("overlay-modal", bool_word(kind == Dialog)),
	Signals.attr_presence(
		"paint-shadow",
		tokens.map(
			|t| match FluentOverlays.shadow_preset(kind, t) {
				Shadow(name) => Present(name)
				NoShadow => Absent
			},
		),
	),
]

## Static wire markers for hosted overlay roots (`OverlayBridge` supplies live
## dark/HC/shadow palette from `SceneTokens` automatically).
hosted_overlay_root_attrs : FluentOverlays.OverlayKind, Signal(ctx, Bool), FluentOverlays.Placement -> List(Attr(ctx))
hosted_overlay_root_attrs = |kind, open, placement| [
	Signals.attr("overlay-kind", FluentOverlays.encode_kind(kind)),
	Signals.attr_s("overlay-open", open.map(bool_word)),
	Signals.attr("overlay-placement", FluentOverlays.encode_placement(placement)),
	Signals.attr("overlay-backdrop", if (kind == Dialog) "smoke" else "acrylic"),
	Signals.attr("overlay-dismiss-on-outside", bool_word(FluentOverlays.dismisses_on_outside(kind))),
	Signals.attr("overlay-modal", bool_word(kind == Dialog)),
]

## In-scene fallback position of an overlay root relative to its anchor parent.
## The overlay host replaces it with monitor-aware placement.
placement_inset : FluentOverlays.Placement -> Primitive.Insets
placement_inset = |placement| match placement {
	BottomStart | Bottom | BottomEnd => Primitive.Insets.{ top: Pct(100.0), left: Px(0.0) }
	TopStart | Top | TopEnd => Primitive.Insets.{ bottom: Pct(100.0), left: Px(0.0) }
	RightStart | Right => Primitive.Insets.{ top: Px(0.0), left: Pct(100.0) }
	LeftStart | Left => Primitive.Insets.{ top: Px(0.0), right: Pct(100.0) }
	Auto | Cursor | Center => Primitive.Insets.{ top: Px(0.0), left: Px(0.0) }
}

## Layout of an overlay root: out of flow, sized by `open_layout` while open
## and collapsed to nothing while closed.
overlay_layout : Bool, FluentOverlays.Placement, (Primitive.Insets -> Primitive.Layout) -> Primitive.Layout
overlay_layout = |open, placement, open_layout| {
	inset = placement_inset(placement)
	if open {
		open_layout(inset)
	} else {
		Primitive.Layout.{ pos: Absolute, inset, w: Px(0.0), h: Px(0.0) }
	}
}

## MenuFlyoutPresenter layout: padding 0 / 2 / 0 / 2, min 96 x 32.
menu_open_layout : Primitive.Insets -> Primitive.Layout
menu_open_layout = |inset| Primitive.Layout.{
	dir: Column,
	pos: Absolute,
	inset,
	pad: Primitive.Edges.{ top: 2.0, bottom: 2.0 },
	min_w: Px(96.0),
	min_h: Px(32.0),
}

## FlyoutPresenter layout with configurable padding and min/max bounds.
flyout_open_layout_sized : Primitive.Insets, { pad : Primitive.Edges, min_w : Primitive.Dim, min_h : Primitive.Dim, max_w : Primitive.Dim, max_h : Primitive.Dim } -> Primitive.Layout
flyout_open_layout_sized = |inset, sizing| Primitive.Layout.{
	dir: Column,
	pos: Absolute,
	inset,
	pad: sizing.pad,
	min_w: sizing.min_w,
	min_h: sizing.min_h,
	max_w: sizing.max_w,
	max_h: sizing.max_h,
}

## FlyoutPresenter layout: WinUI padding 16 / 15 / 16 / 17 inside the border, min 96 x 40, max 456 x 758.
flyout_open_layout : Primitive.Insets -> Primitive.Layout
flyout_open_layout = |inset| flyout_open_layout_sized(
	inset,
	{
		pad: Primitive.Edges.{ top: 15.0, right: 16.0, bottom: 17.0, left: 16.0 },
		min_w: Px(96.0),
		min_h: Px(40.0),
		max_w: Px(456.0),
		max_h: Px(758.0),
	},
)

## ContentDialog layout with configurable `min_w`/`max_w` bounds.
dialog_open_layout_sized : Primitive.Insets, U32, U32 -> Primitive.Layout
dialog_open_layout_sized = |inset, min_w, max_w| Primitive.Layout.{
	dir: Column,
	pos: Absolute,
	inset,
	min_w: Px(min_w.to_f32()),
	max_w: Px(max_w.to_f32()),
	min_h: Px(184.0),
	max_h: Px(756.0),
}

## Paint of an overlay surface: nothing while closed so a host without an
## overlay layer draws no stray chrome. Acrylic surfaces fill with the opaque
## `material.acrylic.default.fallback`; a host that composes the real acrylic
## backdrop (`overlay-backdrop="acrylic"`) draws the material in its place.
surface_paint : Bool, SystemFacts.Rgba, SystemFacts.Rgba, F32, F32, Bool -> Primitive.Paint
surface_paint = |open, fill, border, border_width, radius, clip|
	if open {
		Primitive.Paint.{
			fill: Color(fill),
			border_color: Color(border),
			border_width: Uniform(border_width),
			radius,
			clip,
		}
	} else {
		Primitive.Paint.{}
	}

# --- Keyboard navigation helpers ---

scan_focusable : List(FluentOverlays.MenuEntry), U64, [Next, Prev] -> FluentOverlays.MenuFocus
scan_focusable = |entries, start, dir| {
	count = entries.len()
	if count == 0 {
		return NoFocus
	}
	var $idx = start % count
	var $step = 0.U64
	while $step < count {
		match entries.get($idx) {
			Ok(entry) if FluentOverlays.is_focusable_entry(entry) => return Focused($idx)
			_ => {}
		}
		$idx = match dir {
			Next => ($idx + 1) % count
			Prev => if ($idx == 0) count - 1 else $idx - 1
		}
		$step = $step + 1
	}
	NoFocus
}

scan_type_ahead : List(FluentOverlays.MenuEntry), U64, U8 -> FluentOverlays.MenuFocus
scan_type_ahead = |entries, start, byte| {
	count = entries.len()
	if count == 0 {
		return NoFocus
	}
	var $idx = start % count
	var $step = 0.U64
	while $step < count {
		match entries.get($idx) {
			Ok(entry) if FluentOverlays.is_focusable_entry(entry) and label_starts_with(entry.label, byte) => return Focused($idx)
			_ => {}
		}
		$idx = ($idx + 1) % count
		$step = $step + 1
	}
	NoFocus
}

is_submenu_entry : FluentOverlays.MenuEntry -> Bool
is_submenu_entry = |entry| match entry.kind {
	Submenu(_) => Bool.True
	_ => Bool.False
}

move_to : FluentOverlays.MenuFocus -> Try(FluentOverlays.MenuKeyAction, [Ignored])
move_to = |focus| match focus {
	Focused(idx) => Ok(Move(idx))
	NoFocus => Err(Ignored)
}

focused_entry : List(FluentOverlays.MenuEntry), FluentOverlays.MenuFocus -> Try((U64, FluentOverlays.MenuEntry), [NotFocusable])
focused_entry = |entries, focus| match focus {
	Focused(idx) =>
		match entries.get(idx) {
			Ok(entry) if FluentOverlays.is_focusable_entry(entry) => Ok((idx, entry))
			_ => Err(NotFocusable)
		}
	NoFocus => Err(NotFocusable)
}

## A single printable ASCII key, lower-cased, for type-ahead.
type_ahead_byte : Str -> Try(U8, [NotTypeAhead])
type_ahead_byte = |key| match key.to_utf8() {
	[byte] if byte > 0x20 and byte < 0x7F => Ok(ascii_lower(byte))
	_ => Err(NotTypeAhead)
}

ascii_lower : U8 -> U8
ascii_lower = |byte| if (byte >= 'A' and byte <= 'Z') byte + 32 else byte

label_starts_with : Str, U8 -> Bool
label_starts_with = |label, byte| match label.trim().to_utf8() {
	[first, ..] => ascii_lower(first) == byte
	[] => Bool.False
}

# --- Menu navigation state reducers ---

## Whether `path` is a prefix of `list` (so the submenu at `path` is open).
has_prefix : List(U64), List(U64) -> Bool
has_prefix = |list, path| list.len() >= path.len() and list.take_first(path.len()) == path

focus_in_level : MenuNav, List(U64) -> FluentOverlays.MenuFocus
focus_in_level = |nav, chain| match nav.active {
	ActiveAt(path) if path.len() == chain.len() + 1 and has_prefix(path, chain) =>
		match path.last() {
			Ok(idx) => Focused(idx)
			Err(_) => NoFocus
		}
	_ => NoFocus
}

## Close the submenu opened from the row at `chain`, returning focus to that row.
## Idempotent so a key-down Escape and the host's `overlay-dismiss` compose.
nav_close_sub : MenuNav, List(U64) -> MenuNav
nav_close_sub = |nav, chain|
	if has_prefix(nav.open, chain) {
		{ ..nav, open: chain.drop_last(1), active: ActiveAt(chain), pending: NoPending }
	} else {
		nav
	}

## Open the submenu of the row at `path` without moving focus (pointer).
nav_open_sub : MenuNav, List(U64) -> MenuNav
nav_open_sub = |nav, path|
	if has_prefix(nav.open, path) {
		{ ..nav, pending: NoPending }
	} else {
		{ ..nav, open: path, pending: NoPending }
	}

## Apply a UIA `a11y-action` (`Expand`, `Collapse`, `Click`) to a submenu trigger row.
nav_on_a11y_action : MenuNav, List(U64), Bool, Try(Primitive.A11yActionEvent, Primitive.A11yActionDecodeError) -> MenuNav
nav_on_a11y_action = |nav, path, enabled, ev|
	if !enabled {
		nav
	} else {
		match ev {
			Ok(Expand) => nav_open_sub(nav, path)
			Ok(Collapse) => nav_close_sub(nav, path)
			Ok(Click) => if (has_prefix(nav.open, path)) nav_close_sub(nav, path) else nav_open_sub(nav, path)
			_ => nav
		}
	}

## Pointer hover enters or leaves the row at `path`.
nav_hover : MenuNav, List(U64), Bool, Bool -> MenuNav
nav_hover = |nav, path, is_submenu, hovered|
	if hovered {
		open = if (has_prefix(nav.open, path)) nav.open else path.drop_last(1)
		pending = if (is_submenu and !has_prefix(open, path)) PendingAt(path) else NoPending
		{ ..nav, open, active: ActiveAt(path), pending, keyboard: Bool.False }
	} else {
		{
			..nav,
			pressed: if (nav.pressed == PressedAt(path)) NoPress else nav.pressed,
			pending: if (nav.pending == PendingAt(path)) NoPending else nav.pending,
		}
	}

## The hover delay for the submenu at `path` elapsed: open it if still pending.
nav_hover_elapsed : MenuNav, List(U64) -> MenuNav
nav_hover_elapsed = |nav, path|
	if nav.pending == PendingAt(path) {
		{ ..nav, open: path, pending: NoPending }
	} else {
		nav
	}

## Apply one key to the menu level whose rows hang off `chain`.
nav_on_key : MenuNav, List(U64), List(FluentOverlays.MenuEntry), Primitive.KeyEvent -> MenuNav
nav_on_key = |nav, chain, entries, key_ev| {
	level = if (chain.is_empty()) RootMenu else NestedMenu
	match FluentOverlays.step_menu_focus(entries, focus_in_level(nav, chain), key_ev, level) {
		Ok(Move(idx)) => { ..nav, open: chain, active: ActiveAt(chain.append(idx)), pending: NoPending, keyboard: Bool.True }
		Ok(OpenSubmenu(idx)) => {
			sub = chain.append(idx)
			active = match entries.get(idx) {
				Ok(entry) =>
					match entry.kind {
						Submenu(Focused(first)) => ActiveAt(sub.append(first))
						_ => NoActive
					}
				Err(_) => NoActive
			}
			{ ..nav, open: sub, active, pending: NoPending, keyboard: Bool.True }
		}
		Ok(CloseSubmenu) => {
			closed = nav_close_sub(nav, chain)
			{ ..closed, keyboard: Bool.True }
		}
		# Escape at the top level and Enter / Space reach the host as `overlay-dismiss`
		# and a synthesized `click` on the focused row.
		Ok(Dismiss) | Ok(Invoke(_)) | Err(Ignored) => nav
	}
}

path_suffix : List(U64) -> Str
path_suffix = |path| path.fold("", |text, idx| "${text}/${idx.to_str()}")

panel_ref : Str, List(U64) -> Str
panel_ref = |reference, chain| if (reference.is_empty()) "" else "${reference}/menu${path_suffix(chain)}"

item_ref : Str, List(U64) -> Str
item_ref = |reference, path| if (reference.is_empty()) "" else "${reference}/item${path_suffix(path)}"

## The element keyboard focus should be on: the active row, else the deepest open panel.
focus_target : Str, MenuNav -> [NoTarget, Target(Str)]
focus_target = |reference, nav|
	if reference.is_empty() {
		NoTarget
	} else {
		match nav.active {
			ActiveAt(path) => Target(item_ref(reference, path))
			NoActive => Target(panel_ref(reference, nav.open))
		}
	}

# --- Menu rendering ---

lift_items : List(FluentOverlays.MenuItem(ctx)) -> List(FluentOverlays.MenuItem(Signals.In(ctx, s)))
lift_items = |items| items.map(
	|item| match item {
		MenuAction(p) =>
			MenuAction({
				key: p.key,
				label: p.label.lift(),
				on_select: p.on_select.lift(),
				shortcut: p.shortcut,
				icon: p.icon,
				enabled: p.enabled.lift(),
			})
		MenuToggle(p) =>
			MenuToggle({
				key: p.key,
				label: p.label.lift(),
				checked: p.checked.lift(),
				on_toggle: p.on_toggle.lift(),
				shortcut: p.shortcut,
				enabled: p.enabled.lift(),
			})
		MenuSubmenu(p) =>
			MenuSubmenu({
				key: p.key,
				label: p.label.lift(),
				items: lift_items(p.items),
				icon: p.icon,
				enabled: p.enabled.lift(),
			})
		MenuSeparator => MenuSeparator
	},
)

entry_of : FluentOverlays.MenuEntryKind, Signal(ctx, Str), Signal(ctx, Bool) -> Signal(ctx, FluentOverlays.MenuEntry)
entry_of = |kind, label, enabled| { label, enabled }.Signals.Signal.map(|{ label: text, enabled: on }| { kind, enabled: on, label: text })

entry_signal : FluentOverlays.MenuItem(ctx) -> Signal(ctx, FluentOverlays.MenuEntry)
entry_signal = |item| match item {
	MenuAction(p) => entry_of(Action, p.label, p.enabled)
	MenuToggle(p) => entry_of(Toggle, p.label, p.enabled)
	MenuSubmenu(p) =>
		{ label: p.label, enabled: p.enabled, children: entries_signal(p.items) }.Signals.Signal.map(
			|{ label: text, enabled: on, children }| { kind: Submenu(FluentOverlays.first_focusable(children)), enabled: on, label: text },
		)
	MenuSeparator => Signals.const({ kind: Separator, enabled: Bool.False, label: "" })
}

entries_signal : List(FluentOverlays.MenuItem(ctx)) -> Signal(ctx, List(FluentOverlays.MenuEntry))
entries_signal = |items| items.fold(
	Signals.const([]),
	|acc, item| { list: acc, entry: entry_signal(item) }.Signals.Signal.map(|{ list, entry }| list.append(entry)),
)

is_toggle_item : FluentOverlays.MenuItem(ctx) -> Bool
is_toggle_item = |item| match item {
	MenuToggle(_) => Bool.True
	_ => Bool.False
}

has_item_icon : FluentOverlays.MenuItem(ctx) -> Bool
has_item_icon = |item| match item {
	MenuAction(p) => is_some_icon(p.icon)
	MenuSubmenu(p) => is_some_icon(p.icon)
	_ => Bool.False
}

is_some_icon : IconInternal.CommandIcon -> Bool
is_some_icon = |icon| match icon {
	NoIcon => Bool.False
	_ => Bool.True
}

## One menu tree (root presenter plus cascading submenus) sharing one navigation state.
menu_tree : Str, List(FluentOverlays.MenuItem(ctx)), HandlerOf(ctx, {}), Signal(ctx, FluentOverlays.OverlayTokens) -> Elem(ctx)
menu_tree = |reference, items, on_dismiss, tokens| Signals.state(
	initial_nav,
	|local| {
		items_l = lift_items(items)
		dismiss_l = on_dismiss.lift()
		tokens_l = tokens.lift()
		nav = local.signal()
		focus_site = Signals.watch(
			nav.map(|current| focus_target(reference, current)),
			|target| match target {
				Target(name) => [Effect.command(Focus(name))]
				NoTarget => []
			},
			Signals.ignore({}),
		)
		hover_site = Signals.watch_latest(
			nav.map(|current| current.pending),
			|pending| match pending {
				PendingAt(_) => [Clock.timer(FluentOverlays.menu_show_delay_ms)]
				NoPending => []
			},
			local.on_result(
				|current, pending, result| match (pending, result) {
					(PendingAt(path), Ok(_)) => nav_hover_elapsed(current, path)
					_ => current
				},
			),
		)
		Primitive.box(
			{ layout: Signals.const(Primitive.Layout.{ dir: Column }) },
			[menu_panel(reference, local, [], items_l, dismiss_l, tokens_l), focus_site, hover_site],
		)
	},
)

## One focusable menu level holding its rows; it takes focus while no row is active.
menu_panel : Str, Signals.State(ctx, MenuNav), List(U64), List(FluentOverlays.MenuItem(ctx)), HandlerOf(ctx, {}), Signal(ctx, FluentOverlays.OverlayTokens) -> Elem(ctx)
menu_panel = |reference, local, chain, items, dismiss, tokens| {
	entries = entries_signal(items)
	on_key = local.set_value_by(
		entries,
		|nav, current_entries, ev| match ev {
			Ok(key_ev) => nav_on_key(nav, chain, current_entries, key_ev)
			Err(_) => nav
		},
	)
	columns = { has_check: items.any(is_toggle_item), has_icon: items.any(has_item_icon) }
	var $rows = List.with_capacity(items.len())
	var $idx = 0.U64
	for item in items {
		$rows = $rows.append(menu_row(reference, local, chain.append($idx), item, columns, entries, dismiss, tokens))
		$idx = $idx + 1
	}
	Primitive.box(
		{
			layout: Signals.const(Primitive.Layout.{ dir: Column }),
			input: { focusable: entries.map(FluentOverlays.menu_panel_focusable), on_key_down: Handle(on_key) },
			reference: panel_ref(reference, chain),
		},
		$rows,
	)
}

menu_row : Str, Signals.State(ctx, MenuNav), List(U64), FluentOverlays.MenuItem(ctx), { has_check : Bool, has_icon : Bool }, Signal(ctx, List(FluentOverlays.MenuEntry)), HandlerOf(ctx, {}), Signal(ctx, FluentOverlays.OverlayTokens) -> Elem(ctx)
menu_row = |reference, local, path, item, columns, entries, dismiss, tokens| {
	dismiss_click = dismiss.from_payload_by(Signals.const({}), |_, _| {})
	match item {
		MenuSeparator => menu_separator(tokens)
		MenuAction(p) =>
			menu_item_box(
				{ reference, local, path, columns, entries, tokens },
				{
					label: p.label,
					enabled: p.enabled,
					icon: p.icon,
					shortcut: p.shortcut,
					checked: NoCheck,
					on_click: p.on_select.from_payload_by(Signals.const({}), |_, _| {}).also(dismiss_click),
					submenu: NoSubmenu,
				},
				dismiss,
			)
		MenuToggle(p) =>
			menu_item_box(
				{ reference, local, path, columns, entries, tokens },
				{
					label: p.label,
					enabled: p.enabled,
					icon: NoIcon,
					shortcut: p.shortcut,
					checked: CheckOf(p.checked),
					on_click: p.on_toggle.from_payload_by(p.checked, |checked, _| !checked).also(dismiss_click),
					submenu: NoSubmenu,
				},
				dismiss,
			)
		MenuSubmenu(p) =>
			menu_item_box(
				{ reference, local, path, columns, entries, tokens },
				{
					label: p.label,
					enabled: p.enabled,
					icon: p.icon,
					shortcut: "",
					checked: NoCheck,
					on_click: local.set_value(|nav, _| nav_open_sub(nav, path)),
					submenu: Submenu(p.items),
				},
				dismiss,
			)
	}
}

## 1 DIP `stroke.divider.default` line with 1 DIP above and below, spanning the presenter.
menu_separator : Signal(ctx, FluentOverlays.OverlayTokens) -> Elem(ctx)
menu_separator = |tokens| Primitive.box(
	{
		layout: Signals.const(
			Primitive.Layout.{
				h: Px(1.0),
				min_h: Px(1.0),
				shrink: 0.0,
				layout_margin: Primitive.Edges.{ top: 1.0, bottom: 1.0 },
			},
		),
		paint: tokens.map(|t| Primitive.Paint.{ fill: Color(t.menu.separator) }),
		extra_attrs: [Signals.attr("a11y-role", "separator")],
	},
	[],
)

menu_item_box :
	{
		reference : Str,
		local : Signals.State(ctx, MenuNav),
		path : List(U64),
		columns : { has_check : Bool, has_icon : Bool },
		entries : Signal(ctx, List(FluentOverlays.MenuEntry)),
		tokens : Signal(ctx, FluentOverlays.OverlayTokens),
	},
	{
		label : Signal(ctx, Str),
		enabled : Signal(ctx, Bool),
		icon : IconInternal.CommandIcon,
		shortcut : Str,
		checked : [NoCheck, CheckOf(Signal(ctx, Bool))],
		on_click : HandlerOf(ctx, Signals.Click),
		submenu : [NoSubmenu, Submenu(List(FluentOverlays.MenuItem(ctx)))],
	},
	HandlerOf(ctx, {}) -> Elem(ctx)
menu_item_box = |site, row, dismiss| {
	{ reference, local, path, columns, entries, tokens } = site
	chain = path.drop_last(1)
	is_submenu = match row.submenu {
		Submenu(_) => Bool.True
		NoSubmenu => Bool.False
	}
	checked = match row.checked {
		CheckOf(signal) => signal
		NoCheck => Signals.const(Bool.False)
	}
	nav = local.signal()
	sub_open = nav.map(|current| is_submenu and has_prefix(current.open, path))

	on_hover = local.set_value(|current, hovered| nav_hover(current, path, is_submenu, hovered))
	on_down = local.set_value(
		|current, ev| match ev {
			Ok(ptr) if ptr.button == 0 => { ..current, pressed: PressedAt(path) }
			_ => current
		},
	)
	on_up = local.set_value(|current, _| { ..current, pressed: NoPress })
	on_key = local.set_value_by(
		entries,
		|current, current_entries, ev| match ev {
			Ok(key_ev) => nav_on_key(current, chain, current_entries, key_ev)
			Err(_) => current
		},
	)
	on_a11y = local.set_value_by(
		row.enabled,
		|current, enabled, ev| nav_on_a11y_action(current, path, enabled, ev),
	)

	visual = { nav, enabled: row.enabled, tokens }.Signals.Signal.map(
		|{ nav: current, enabled, tokens: t }| {
			active = current.active == ActiveAt(path)
			state = FluentOverlays.menu_item_visual(
				enabled,
				active,
				current.pressed == PressedAt(path),
				is_submenu and has_prefix(current.open, path),
			)
			{
				colors: FluentOverlays.menu_item_tokens(t.menu, state),
				focus_ring: if (active and current.keyboard and enabled) Color(t.base.focus_outer) else NoBorder,
				reduced_motion: t.reduced_motion,
				typography: t.base.typography,
			}
		},
	)
	paint = visual.map(
		|v| Primitive.Paint.{
			fill: if (v.colors.fill.a > 0) Color(v.colors.fill) else NoFill,
			border_color: v.focus_ring,
			border_width: Uniform(2.0),
			radius: 4.0,
			transitions: motion_transitions(v.reduced_motion, [{ prop: "fill", duration_ms: FluentTokens.control_faster_ms, ease: EaseOut }]),
		},
	)
	a11y = { label: row.label, enabled: row.enabled, checked, sub_open }.Signals.Signal.map(
		|{ label, enabled, checked: is_checked, sub_open: open }| Primitive.A11y.{
			role: Role(MenuItem),
			name: label,
			disabled: !enabled,
			checked: match row.checked {
				CheckOf(_) => Checked(if (is_checked) Checked else Unchecked)
				NoCheck => Unset
			},
			expanded: if (is_submenu) Expanded(open) else Unset,
			actions: if (enabled) [Click, Focus] else [],
		},
	)

	check_slot =
		if columns.has_check {
			[
				Primitive.text(
					checked.map(|on| if (on) "\u(E73E)" else ""),
					{
						layout: Signals.const(
							Primitive.Layout.{
								w: Px(12.0),
								shrink: 0.0,
								layout_margin: Primitive.Edges.{ right: 16.0 },
							},
						),
						style: visual.map(|v| glyph_paint(12.0, v.colors.glyph)),
					},
				),
			]
		} else {
			[]
		}
	icon_glyph = match row.icon {
		IconGlyph(glyph) => FluentControls.glyph_to_str(glyph)
		_ => ""
	}
	icon_attrs = match row.icon {
		IconAsset(asset) if !asset.is_empty() => [Signals.attr("command-icon", asset)]
		_ => []
	}
	icon_slot =
		if columns.has_icon {
			[
				Primitive.box(
					{
						layout: Signals.const(
							Primitive.Layout.{
								w: Px(16.0),
								h: Px(16.0),
								shrink: 0.0,
								align: Center,
								justify: Center,
								layout_margin: Primitive.Edges.{ right: 12.0 },
							},
						),
						extra_attrs: icon_attrs,
					},
					[Primitive.text(Signals.const(icon_glyph), { style: visual.map(|v| glyph_paint(16.0, v.colors.label)) })],
				),
			]
		} else {
			[]
		}
	label_elem = Primitive.text(
		row.label,
		{
			layout: Signals.const(Primitive.Layout.{ grow: 1.0 }),
			style: visual.map(|v| text_paint(v.typography.body, v.colors.label, NoWrap)),
		},
	)
	accelerator_top = match row.checked {
		CheckOf(_) => 0.0
		NoCheck => 4.0
	}
	trailing =
		if is_submenu {
			[
				Primitive.text(
					Signals.const("\u(E974)"),
					{
						layout: Signals.const(
							Primitive.Layout.{
								w: Px(12.0),
								shrink: 0.0,
								layout_margin: Primitive.Edges.{ left: 24.0, bottom: -1.0 },
							},
						),
						style: visual.map(|v| glyph_paint(12.0, v.colors.chevron)),
					},
				),
			]
		} else if row.shortcut.is_empty() {
			[]
		} else {
			[
				Primitive.text(
					Signals.const(row.shortcut),
					{
						layout: Signals.const(
							Primitive.Layout.{
								shrink: 0.0,
								layout_margin: Primitive.Edges.{ top: accelerator_top, left: 24.0 },
							},
						),
						style: visual.map(|v| text_paint_aligned(v.typography.caption, v.colors.accelerator, End, NoWrap)),
					},
				),
			]
		}
	submenu_elems = match row.submenu {
		Submenu(sub_items) => [submenu_overlay(reference, local, path, sub_items, row.label, sub_open, dismiss, tokens)]
		NoSubmenu => []
	}

	Primitive.box(
		{
			# Item margin 4 / 2 / 4 / 2 and WinUI narrow padding 11 / 4 / 11 / 5,
			# less the 2 DIP focus-ring border reserved on every side.
			layout: Signals.const(
				Primitive.Layout.{
					dir: Row,
					align: Center,
					layout_margin: Primitive.Edges.{ top: 2.0, right: 4.0, bottom: 2.0, left: 4.0 },
					pad: Primitive.Edges.{ top: 2.0, right: 9.0, bottom: 3.0, left: 9.0 },
					min_h: Px(29.0),
				},
			),
			paint,
			a11y,
			input: {
				focusable: row.enabled,
				capture_pointer: CaptureOnPress,
				on_click: OnClick(row.on_click),
				on_hover_change: Handle(on_hover),
				on_pointer_down: Handle(on_down),
				on_pointer_up: Handle(on_up),
				on_key_down: Handle(on_key),
				on_a11y_action: if (is_submenu) Handle(on_a11y) else NoHandler,
			},
			reference: item_ref(reference, path),
		},
		check_slot.concat(icon_slot).concat([label_elem]).concat(trailing).concat(submenu_elems),
	)
}

## A cascading submenu presenter anchored to its parent row.
submenu_overlay : Str, Signals.State(ctx, MenuNav), List(U64), List(FluentOverlays.MenuItem(ctx)), Signal(ctx, Str), Signal(ctx, Bool), HandlerOf(ctx, {}), Signal(ctx, FluentOverlays.OverlayTokens) -> Elem(ctx)
submenu_overlay = |reference, local, path, items, label, open, dismiss, tokens| Primitive.box(
	{
		layout: open.map(|is_open| overlay_layout(is_open, RightStart, menu_open_layout)),
		paint: { open, tokens }.Signals.Signal.map(
			|{ open: is_open, tokens: t }| surface_paint(is_open, t.menu.fill, t.menu.border, t.menu.border_width, 8.0, Bool.False),
		),
		a11y: label.map(|name| Primitive.A11y.{ role: Role(Menu), name }),
		extra_attrs: overlay_root_attrs(Menu, open, RightStart, tokens)
			.concat([
				Signals.attr("spec-kind", "menu"),
				Signals.on("overlay-dismiss", local.set_value(|nav, _| nav_close_sub(nav, path))),
			]),
	},
	[
		Signals.when(
			open,
			|| menu_panel(reference, local, path, items, dismiss, tokens),
			|| empty_elem(),
		),
	],
)

MenuButtonState : {
	open : Bool,
	hovered : Bool,
	pressed : Bool,
	focused : Bool,
}

menu_button_view : Signal(ctx, Str), FluentOverlays.MenuButtonProps(ctx), List(FluentOverlays.MenuItem(ctx)), Signal(ctx, FluentOverlays.OverlayTokens) -> Elem(ctx)
menu_button_view = |title, props, items, tokens| Signals.state(
	{ open: Bool.False, hovered: Bool.False, pressed: Bool.False, focused: Bool.False },
	|local| {
		title_l = title.lift()
		enabled_l = props.enabled.lift()
		tooltip_l = props.tooltip.lift()
		tokens_l = tokens.lift()
		emphasis = props.emphasis
		state = local.signal()

		on_hover = local.set_value(|s, hovered| { ..s, hovered, pressed: if (hovered) s.pressed else Bool.False })
		on_focus = local.set_value(|s, focused| { ..s, focused, pressed: if (focused) s.pressed else Bool.False })
		on_down = local.set_value(
			|s, ev| match ev {
				Ok(ptr) if ptr.button == 0 => { ..s, pressed: Bool.True }
				_ => s
			},
		)
		on_up = local.set_value(|s, _| { ..s, pressed: Bool.False })
		on_click = local.set_value_by(
			enabled_l,
			|s, enabled, _| if (enabled) { ..s, open: !s.open, pressed: Bool.False } else { ..s, pressed: Bool.False },
		)
		on_key = local.set_value_by(
			enabled_l,
			|s, enabled, ev| match ev {
				Ok(key_ev) if enabled and FluentOverlays.is_menu_open_key(key_ev) => { ..s, open: Bool.True }
				_ => s
			},
		)
		on_a11y = local.set_value_by(
			enabled_l,
			|s, enabled, ev| { ..s, open: FluentOverlays.apply_menu_button_a11y_action(s.open, enabled, ev), pressed: Bool.False },
		)
		on_dismiss = local.set_value(|s, _| { ..s, open: Bool.False })

		visual = { local: state, enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
			|{ local: s, enabled, tokens: t }| {
				vs = FluentControls.control_visual_state(enabled, s.hovered, s.pressed)
				variant = match emphasis {
					Standard => t.base.button.standard
					Accent => t.base.button.accent
					Subtle => t.base.button.subtle
					Critical => t.base.button.critical
				}
				colors = match vs {
					Rest => variant.rest
					Hover => variant.hover
					Pressed => variant.pressed
					Disabled => variant.disabled
				}
				chevron = match vs {
					Rest => t.menu.button_chevron.rest
					Hover => t.menu.button_chevron.hover
					Pressed => t.menu.button_chevron.pressed
					Disabled => t.menu.button_chevron.disabled
				}
				{ colors, chevron, focused: s.focused, t }
			},
		)
		paint = visual.map(
			|v| {
				border_color =
					if v.focused {
						Color(v.t.base.focus_outer)
					} else if v.t.high_contrast or v.colors.border.a > 0 {
						Color(v.colors.border)
					} else {
						NoBorder
					}
				Primitive.Paint.{
					fill: if (v.colors.fill.a > 0) Color(v.colors.fill) else NoFill,
					border_color,
					border_width: Uniform(if (v.focused) 2.0 else 1.0),
					radius: 4.0,
					transitions: motion_transitions(v.t.reduced_motion, [{ prop: "fill", duration_ms: FluentTokens.brush_transition_ms, ease: EaseOut }]),
				}
			},
		)
		# Elevation border: a 1 DIP bottom (Light) or top (Dark Standard) band.
		show_elev = visual.map(
			|v| !v.t.high_contrast and !v.focused and v.colors.bottom_border != v.colors.border and v.colors.bottom_border.a > 0,
		)
		elev_layout = { show: show_elev, tokens: tokens_l }.Signals.Signal.map(
			|{ show, tokens: t }|
				if !show {
					Primitive.Layout.{ pos: Absolute, h: Px(0.0) }
				} else if t.dark and emphasis == Standard {
					Primitive.Layout.{ pos: Absolute, inset: Primitive.Insets.{ top: Px(0.0), right: Px(0.0), left: Px(0.0) }, h: Px(1.0) }
				} else {
					Primitive.Layout.{ pos: Absolute, inset: Primitive.Insets.{ right: Px(0.0), bottom: Px(0.0), left: Px(0.0) }, h: Px(1.0) }
				},
		)
		elev_paint = { show: show_elev, visual }.Signals.Signal.map(
			|{ show, visual: v }| Primitive.Paint.{ fill: if (show) Color(v.colors.bottom_border) else NoFill },
		)
		a11y = { title: title_l, enabled: enabled_l, tooltip: tooltip_l, local: state }.Signals.Signal.map(
			|{ title: name, enabled, tooltip: desc, local: s }| Primitive.A11y.{
				role: Role(Button),
				name: if (name.is_empty()) desc else name,
				description: desc,
				disabled: !enabled,
				expanded: Expanded(s.open),
				actions: if (enabled) [Click, Focus] else [],
			},
		)
		focus_return = Signals.watch_changes(
			state.map(|s| s.open),
			|open| if (open or props.reference.is_empty()) [] else [Effect.command(Focus(props.reference))],
			Signals.ignore({}),
		)
		menu = FluentOverlays.menu_surface(
			{
				reference: if (props.reference.is_empty()) "" else "${props.reference}/menu",
				open: state.map(|s| s.open),
				on_dismiss,
				label: title_l,
				placement: BottomStart,
			},
			lift_items(items),
			tokens_l,
		)

		Primitive.box(
			{
				layout: Signals.const(
					Primitive.Layout.{
						dir: Row,
						gap: 8.0,
						pad: Primitive.Edges.{ top: 5.0, right: 11.0, bottom: 6.0, left: 11.0 },
						align: Center,
						justify: Center,
						min_h: Px(32.0),
					},
				),
				paint,
				a11y,
				input: {
					focusable: enabled_l,
					capture_pointer: CaptureOnPress,
					on_click: OnClick(on_click),
					on_hover_change: Handle(on_hover),
					on_focus_change: Handle(on_focus),
					on_pointer_down: Handle(on_down),
					on_pointer_up: Handle(on_up),
					on_key_down: Handle(on_key),
					on_a11y_action: Handle(on_a11y),
				},
				reference: props.reference,
				extra_attrs: [
					Signals.attr("spec-kind", "menu-button"),
					Signals.attr_s("tooltip", tooltip_l),
				],
			},
			[
				Primitive.text(title_l, { style: visual.map(|v| text_paint_aligned(v.t.base.typography.body, v.colors.text, Center, Ellipsis)) }),
				# AnimatedChevronDownSmall fallback: U+E96E at 8 DIP in a 12 x 12 box.
				Primitive.text(
					Signals.const("\u(E96E)"),
					{
						layout: Signals.const(Primitive.Layout.{ w: Px(12.0), h: Px(12.0), shrink: 0.0 }),
						style: visual.map(|v| glyph_paint(8.0, v.chevron)),
					},
				),
				Primitive.box({ layout: elev_layout, paint: elev_paint }, []),
				menu,
				focus_return,
			],
		)
	},
)

## Token-driven menu tree (root presenter plus cascading submenus) with zero
## `roc-system-facts` subscriptions.
hosted_menu_tree : Str, List(FluentOverlays.MenuItem(ctx)), HandlerOf(ctx, {}) -> Elem(ctx)
hosted_menu_tree = |reference, items, on_dismiss| Signals.state(
	initial_nav,
	|local| {
		items_l = lift_items(items)
		dismiss_l = on_dismiss.lift()
		nav = local.signal()
		focus_site = Signals.watch(
			nav.map(|current| focus_target(reference, current)),
			|target| match target {
				Target(name) => [Effect.command(Focus(name))]
				NoTarget => []
			},
			Signals.ignore({}),
		)
		hover_site = Signals.watch_latest(
			nav.map(|current| current.pending),
			|pending| match pending {
				PendingAt(_) => [Clock.timer(FluentOverlays.menu_show_delay_ms)]
				NoPending => []
			},
			local.on_result(
				|current, pending, result| match (pending, result) {
					(PendingAt(path), Ok(_)) => nav_hover_elapsed(current, path)
					_ => current
				},
			),
		)
		Primitive.static_box(
			{},
			[hosted_menu_panel(reference, local, [], items_l, dismiss_l), focus_site, hover_site],
		)
	},
)

hosted_menu_panel : Str, Signals.State(ctx, MenuNav), List(U64), List(FluentOverlays.MenuItem(ctx)), HandlerOf(ctx, {}) -> Elem(ctx)
hosted_menu_panel = |reference, local, chain, items, dismiss| {
	entries = entries_signal(items)
	on_key = local.set_value_by(
		entries,
		|nav, current_entries, ev| match ev {
			Ok(key_ev) => nav_on_key(nav, chain, current_entries, key_ev)
			Err(_) => nav
		},
	)
	columns = { has_check: items.any(is_toggle_item), has_icon: items.any(has_item_icon) }
	var $rows = List.with_capacity(items.len())
	var $idx = 0.U64
	for item in items {
		$rows = $rows.append(hosted_menu_row(reference, local, chain.append($idx), item, columns, entries, dismiss))
		$idx = $idx + 1
	}
	Primitive.static_box(
		{
			input: { focusable: FocusableS(entries.map(FluentOverlays.menu_panel_focusable)), on_key_down: Handle(on_key) },
			reference: panel_ref(reference, chain),
		},
		$rows,
	)
}

hosted_menu_row : Str, Signals.State(ctx, MenuNav), List(U64), FluentOverlays.MenuItem(ctx), { has_check : Bool, has_icon : Bool }, Signal(ctx, List(FluentOverlays.MenuEntry)), HandlerOf(ctx, {}) -> Elem(ctx)
hosted_menu_row = |reference, local, path, item, columns, entries, dismiss| {
	dismiss_click = dismiss.from_payload_by(Signals.const({}), |_, _| {})
	match item {
		MenuSeparator => hosted_menu_separator({})
		MenuAction(p) =>
			hosted_menu_item_box(
				{ reference, local, path, columns, entries },
				{
					label: p.label,
					enabled: p.enabled,
					icon: p.icon,
					shortcut: p.shortcut,
					checked: NoCheck,
					on_click: p.on_select.from_payload_by(Signals.const({}), |_, _| {}).also(dismiss_click),
					submenu: NoSubmenu,
				},
				dismiss,
			)
		MenuToggle(p) =>
			hosted_menu_item_box(
				{ reference, local, path, columns, entries },
				{
					label: p.label,
					enabled: p.enabled,
					icon: NoIcon,
					shortcut: p.shortcut,
					checked: CheckOf(p.checked),
					on_click: p.on_toggle.from_payload_by(p.checked, |checked, _| !checked).also(dismiss_click),
					submenu: NoSubmenu,
				},
				dismiss,
			)
		MenuSubmenu(p) =>
			hosted_menu_item_box(
				{ reference, local, path, columns, entries },
				{
					label: p.label,
					enabled: p.enabled,
					icon: p.icon,
					shortcut: "",
					checked: NoCheck,
					on_click: local.set_value(|nav, _| nav_open_sub(nav, path)),
					submenu: Submenu(p.items),
				},
				dismiss,
			)
	}
}

hosted_menu_separator : {} -> Elem(ctx)
hosted_menu_separator = |{}| Primitive.static_box(
	{
		layout: Primitive.Layout.{
			h: Px(1.0),
			min_h: Px(1.0),
			shrink: 0.0,
			layout_margin: Primitive.Edges.{ top: 1.0, bottom: 1.0 },
		},
		paint: Primitive.Paint.{ fill_token: "@menu.separator" },
		extra_attrs: [Signals.attr("a11y-role", "separator")],
	},
	[],
)

hosted_menu_item_box :
	{
		reference : Str,
		local : Signals.State(ctx, MenuNav),
		path : List(U64),
		columns : { has_check : Bool, has_icon : Bool },
		entries : Signal(ctx, List(FluentOverlays.MenuEntry)),
	},
	{
		label : Signal(ctx, Str),
		enabled : Signal(ctx, Bool),
		icon : IconInternal.CommandIcon,
		shortcut : Str,
		checked : [NoCheck, CheckOf(Signal(ctx, Bool))],
		on_click : HandlerOf(ctx, Signals.Click),
		submenu : [NoSubmenu, Submenu(List(FluentOverlays.MenuItem(ctx)))],
	},
	HandlerOf(ctx, {}) -> Elem(ctx)
hosted_menu_item_box = |site, row, dismiss| {
	{ reference, local, path, columns, entries } = site
	chain = path.drop_last(1)
	is_submenu = match row.submenu {
		Submenu(_) => Bool.True
		NoSubmenu => Bool.False
	}
	checked = match row.checked {
		CheckOf(signal) => signal
		NoCheck => Signals.const(Bool.False)
	}
	nav = local.signal()
	sub_open = nav.map(|current| is_submenu and has_prefix(current.open, path))

	on_hover = local.set_value(|current, hovered| nav_hover(current, path, is_submenu, hovered))
	on_key = local.set_value_by(
		entries,
		|current, current_entries, ev| match ev {
			Ok(key_ev) => nav_on_key(current, chain, current_entries, key_ev)
			Err(_) => current
		},
	)
	on_a11y = local.set_value_by(
		row.enabled,
		|current, enabled, ev| nav_on_a11y_action(current, path, enabled, ev),
	)

	check_slot =
		if columns.has_check {
			[
				Primitive.static_text(
					checked.map(|on| if (on) "\u(E73E)" else ""),
					{
						layout: Primitive.Layout.{
							w: Px(12.0),
							shrink: 0.0,
							layout_margin: Primitive.Edges.{ right: 16.0 },
						},
						style: Primitive.TextPaint.{
							font_family: "Segoe Fluent Icons",
							font_size: 12.0,
							color_token: "@text.primary",
							disabled_color: "@text.disabled",
							align: Center,
							wrap: NoWrap,
						},
					},
				),
			]
		} else {
			[]
		}
	icon_glyph = match row.icon {
		IconGlyph(glyph) => FluentControls.glyph_to_str(glyph)
		_ => ""
	}
	icon_attrs = match row.icon {
		IconAsset(asset) if !asset.is_empty() => [Signals.attr("command-icon", asset)]
		_ => []
	}
	icon_slot =
		if columns.has_icon {
			[
				Primitive.static_box(
					{
						layout: Primitive.Layout.{
							w: Px(16.0),
							h: Px(16.0),
							shrink: 0.0,
							align: Center,
							justify: Center,
							layout_margin: Primitive.Edges.{ right: 12.0 },
						},
						extra_attrs: icon_attrs,
					},
					[
						Primitive.static_text_literal(
							icon_glyph,
							{
								style: Primitive.TextPaint.{
									font_family: "Segoe Fluent Icons",
									font_size: 16.0,
									color_token: "@text.primary",
									disabled_color: "@text.disabled",
									align: Center,
									wrap: NoWrap,
								},
							},
						),
					],
				),
			]
		} else {
			[]
		}
	label_elem = Primitive.static_text(
		row.label,
		{
			layout: Primitive.Layout.{ grow: 1.0 },
			style: Primitive.TextPaint.{
				text_style: "body",
				text_tone: "primary",
				wrap: NoWrap,
				disabled_color: "@text.disabled",
			},
		},
	)
	accelerator_top = match row.checked {
		CheckOf(_) => 0.0
		NoCheck => 4.0
	}
	trailing =
		if is_submenu {
			[
				Primitive.static_text_literal(
					"\u(E974)",
					{
						layout: Primitive.Layout.{
							w: Px(12.0),
							shrink: 0.0,
							layout_margin: Primitive.Edges.{ left: 24.0, bottom: -1.0 },
						},
						style: Primitive.TextPaint.{
							font_family: "Segoe Fluent Icons",
							font_size: 12.0,
							color_token: "@text.secondary",
							disabled_color: "@text.disabled",
							align: Center,
							wrap: NoWrap,
						},
					},
				),
			]
		} else if row.shortcut.is_empty() {
			[]
		} else {
			[
				Primitive.static_text_literal(
					row.shortcut,
					{
						layout: Primitive.Layout.{
							shrink: 0.0,
							layout_margin: Primitive.Edges.{ top: accelerator_top, left: 24.0 },
						},
						style: Primitive.TextPaint.{
							text_style: "caption",
							text_tone: "secondary",
							align: End,
							wrap: NoWrap,
							disabled_color: "@text.disabled",
						},
					},
				),
			]
		}
	submenu_elems = match row.submenu {
		Submenu(sub_items) => [hosted_submenu_overlay(reference, local, path, sub_items, row.label, sub_open, dismiss)]
		NoSubmenu => []
	}
	checked_attr = match row.checked {
		CheckOf(sig) => [Signals.attr_s("a11y-checked", sig.map(|on| if (on) "checked" else "unchecked"))]
		NoCheck => []
	}
	expanded_attr = if is_submenu {
		[Signals.attr_s("a11y-expanded", sub_open.map(bool_word))]
	} else {
		[]
	}

	Primitive.static_box(
		{
			layout: Primitive.Layout.{
				dir: Row,
				align: Center,
				layout_margin: Primitive.Edges.{ top: 2.0, right: 4.0, bottom: 2.0, left: 4.0 },
				pad: Primitive.Edges.{ top: 2.0, right: 9.0, bottom: 3.0, left: 9.0 },
				min_h: Px(29.0),
			},
			paint: Primitive.Paint.{
				border_width: Uniform(2.0),
				radius: 4.0,
				hover_fill: "@menu.item.hover",
				pressed_fill: "@menu.item.pressed",
				disabled_fill: "@subtle.disabled",
				focus_fill: "@menu.item.hover",
				focus_border: "@stroke.focus.outer",
				transitions: [{ prop: "fill", duration_ms: FluentTokens.control_faster_ms, ease: EaseOut }],
			},
			a11y: Primitive.A11y.{ role: Role(MenuItem) },
			input: {
				focusable: FocusableS(row.enabled),
				capture_pointer: CaptureOnPress,
				on_click: OnClick(row.on_click),
				on_hover_change: Handle(on_hover),
				on_key_down: Handle(on_key),
				on_a11y_action: if (is_submenu) Handle(on_a11y) else NoHandler,
			},
			reference: item_ref(reference, path),
			extra_attrs: [
				Signals.attr_s("a11y-name", row.label),
				Signals.attr_presence("a11y-disabled", row.enabled.map(|en| if (en) Absent else Present("true"))),
				Signals.attr_presence("a11y-actions", row.enabled.map(|en| if (en) Present("click,focus") else Absent)),
				Signals.attr_presence("fill", sub_open.map(|open| if (open) Present("@menu.item.hover") else Absent)),
			]
				.concat(checked_attr)
				.concat(expanded_attr),
		},
		check_slot.concat(icon_slot).concat([label_elem]).concat(trailing).concat(submenu_elems),
	)
}

hosted_submenu_overlay : Str, Signals.State(ctx, MenuNav), List(U64), List(FluentOverlays.MenuItem(ctx)), Signal(ctx, Str), Signal(ctx, Bool), HandlerOf(ctx, {}) -> Elem(ctx)
hosted_submenu_overlay = |reference, local, path, items, label, open, dismiss| Primitive.static_box(
	{
		layout: menu_open_layout(placement_inset(RightStart)),
		paint: Primitive.Paint.{
			fill_token: "@menu.fill",
			border_token: "@menu.border",
			border_width: Uniform(1.0),
			radius: 8.0,
		},
		a11y: Primitive.A11y.{ role: Role(Menu) },
		extra_attrs: hosted_overlay_root_attrs(Menu, open, RightStart)
			.concat([
				Signals.attr("spec-kind", "menu"),
				Signals.attr_s("a11y-name", label),
				Signals.on("overlay-dismiss", local.set_value(|nav, _| nav_close_sub(nav, path))),
			]),
	},
	[
		Signals.when(
			open,
			|| hosted_menu_panel(reference, local, path, items, dismiss),
			|| empty_elem(),
		),
	],
)

HostedMenuButtonTokens : {
	box_paint : Primitive.Paint,
	text_paint : Primitive.TextPaint,
	chevron_paint : Primitive.TextPaint,
}

hosted_menu_button_tokens : FluentControls.ButtonEmphasis -> HostedMenuButtonTokens
hosted_menu_button_tokens = |emphasis| {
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

hosted_menu_button_view : Signal(ctx, Str), FluentOverlays.MenuButtonProps(ctx), List(FluentOverlays.MenuItem(ctx)) -> Elem(ctx)
hosted_menu_button_view = |title, props, items| Signals.state(
	Bool.False,
	|local| {
		title_l = title.lift()
		enabled_l = props.enabled.lift()
		tooltip_l = props.tooltip.lift()
		open_sig = local.signal()
		chrome = hosted_menu_button_tokens(props.emphasis)

		on_click = local.set_value_by(enabled_l, |open, enabled, _| if (enabled) !open else open)
		on_key = local.set_value_by(
			enabled_l,
			|open, enabled, ev| match ev {
				Ok(key_ev) if enabled and FluentOverlays.is_menu_open_key(key_ev) => Bool.True
				_ => open
			},
		)
		on_a11y = local.set_value_by(
			enabled_l,
			|open, enabled, ev| FluentOverlays.apply_menu_button_a11y_action(open, enabled, ev),
		)
		on_dismiss = local.set_value(|_, _| Bool.False)
		a11y_name = { title: title_l, tooltip: tooltip_l }.Signals.Signal.map(|{ title: name, tooltip: desc }| if (name.is_empty()) desc else name)
		focus_return = Signals.watch_changes(
			open_sig,
			|open| if (open or props.reference.is_empty()) [] else [Effect.command(Focus(props.reference))],
			Signals.ignore({}),
		)
		menu = FluentOverlays.hosted_menu_surface(
			{
				reference: if (props.reference.is_empty()) "" else "${props.reference}/menu",
				open: open_sig,
				on_dismiss,
				label: title_l,
				placement: BottomStart,
			},
			lift_items(items),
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
				reference: props.reference,
				extra_attrs: [
					Signals.attr("spec-kind", "menu-button"),
					Signals.attr_s("tooltip", tooltip_l),
					Signals.attr_s("a11y-name", a11y_name),
					Signals.attr_presence("a11y-description", tooltip_l.map(|desc| if (desc.is_empty()) Absent else Present(desc))),
					Signals.attr_presence("a11y-disabled", enabled_l.map(|en| if (en) Absent else Present("true"))),
					Signals.attr_s("a11y-expanded", open_sig.map(bool_word)),
					Signals.attr_presence("a11y-actions", enabled_l.map(|en| if (en) Present("click,focus") else Absent)),
				],
			},
			[
				Primitive.static_text(title_l, { layout: Primitive.Layout.{ shrink: 0.0 }, style: chrome.text_paint }),
				# AnimatedChevronDownSmall fallback: U+E96E at 8 DIP in a 12 x 12 box.
				Primitive.static_text_literal(
					"\u(E96E)",
					{
						layout: Primitive.Layout.{ w: Px(12.0), h: Px(12.0), shrink: 0.0 },
						style: chrome.chevron_paint,
					},
				),
				menu,
				focus_return,
			],
		)
	},
)

hosted_dialog_view : FluentOverlays.DialogProps(ctx), Elem(ctx) -> Elem(ctx)
hosted_dialog_view = |props, content| {
	close = props.on_close_request.from_payload_by(Signals.const({}), |_, _| {})
	bounds = FluentOverlays.dialog_size_bounds(props.size)
	has_subtitle = props.subtitle.map(|text| !text.is_empty())
	title_elem = Primitive.static_text(
		props.title,
		{
			layout: Primitive.Layout.{ grow: 1.0, min_w: Px(0.0) },
			style: Primitive.TextPaint.{ text_style: "subtitle", text_tone: "primary" },
		},
	)
	close_button = if props.dismiss_on_outside {
		Primitive.static_box(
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
				input: {
					focusable: Focusable,
					capture_pointer: CaptureOnPress,
					on_click: OnClickRaw(close),
				},
				extra_attrs: [
					Signals.attr("spec-kind", "dialog-close"),
					Signals.attr("a11y-actions", "click,focus"),
				],
			},
			[
				Primitive.static_text_literal(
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
		empty_elem()
	}
	title_row = Primitive.static_box(
		{
			layout: Primitive.Layout.{
				dir: Row,
				justify: Between,
				align: Start,
				gap: 12.0,
			},
		},
		[title_elem, close_button],
	)
	subtitle_elem = Signals.when(
		has_subtitle,
		|| Primitive.static_text(
			props.subtitle,
			{ style: Primitive.TextPaint.{ text_style: "body", text_tone: "secondary" } },
		),
		|| empty_elem(),
	)
	header = Primitive.static_box(
		{
			layout: Primitive.Layout.{
				dir: Column,
				gap: 4.0,
				shrink: 0.0,
				pad: Primitive.Edges.{ top: 24.0, right: 24.0, bottom: 12.0, left: 24.0 },
			},
			paint: Primitive.Paint.{ fill_token: "@dialog.content" },
			extra_attrs: [Signals.attr("spec-kind", "dialog-header")],
		},
		[title_row, subtitle_elem],
	)
	scroll_body = Primitive.static_scroll(
		{
			axis: Y,
			layout: Primitive.Layout.{
				dir: Column,
				grow: 1.0,
				min_h: Px(0.0),
				pad: Primitive.Edges.{ top: 0.0, right: 24.0, bottom: 24.0, left: 24.0 },
			},
			paint: Primitive.Paint.{ fill_token: "@dialog.content" },
			extra_attrs: [Signals.attr("spec-kind", "dialog-body")],
		},
		[content],
	)
	areas = match props.footer {
		NoFooter => [header, scroll_body]
		Footer(footer) => [
			header,
			scroll_body,
			Primitive.static_box(
				{
					layout: Primitive.Layout.{
						dir: Row,
						gap: 8.0,
						shrink: 0.0,
						pad: Primitive.edges_all(24.0),
						align: Center,
						justify: End,
					},
					paint: Primitive.Paint.{
						fill_token: "@dialog.footer",
						border_token: "@dialog.separator",
						border_width: PerEdge(Primitive.Edges.{ top: 1.0 }),
					},
					extra_attrs: [Signals.attr("spec-kind", "dialog-footer")],
				},
				[footer],
			),
		]
	}
	body = Signals.when(
		props.open,
		|| Primitive.static_box({ layout: Primitive.Layout.{ dir: Column, grow: 1.0, min_h: Px(0.0) } }, areas),
		|| empty_elem(),
	)
	children = if props.initial_focus.is_empty() and props.return_focus.is_empty() {
		[body]
	} else {
		focus_sync = Signals.watch_changes(
			props.open,
			|is_open|
				if is_open and !props.initial_focus.is_empty() {
					[Effect.command(Focus(props.initial_focus))]
				} else if !is_open and !props.return_focus.is_empty() {
					[Effect.command(Focus(props.return_focus))]
				} else {
					[]
				},
			Signals.ignore({}),
		)
		[body, focus_sync]
	}
	Primitive.static_box(
		{
			layout: dialog_open_layout_sized(placement_inset(Center), bounds.min_w, bounds.max_w),
			paint: Primitive.Paint.{
				fill_token: "@dialog.fill",
				border_token: "@dialog.border",
				border_width: Uniform(1.0),
				radius: 8.0,
				clip: Bool.True,
			},
			a11y: Primitive.A11y.{ role: Role(Dialog) },
			extra_attrs: [
				Signals.attr("overlay-kind", "dialog"),
				Signals.attr_s("overlay-open", props.open.map(bool_word)),
				Signals.attr("overlay-placement", "center"),
				Signals.attr("overlay-backdrop", "smoke"),
				Signals.attr("overlay-dismiss-on-outside", bool_word(props.dismiss_on_outside)),
				Signals.attr("overlay-modal", "true"),
				Signals.attr("overlay-min-w", bounds.min_w.to_str()),
				Signals.attr("overlay-max-w", bounds.max_w.to_str()),
				Signals.attr("spec-kind", "dialog"),
				Signals.attr("a11y-modal", "true"),
				Signals.attr_s("a11y-name", props.title),
				Signals.attr_s("dialog-title", props.title),
				Signals.attr_s("dialog-subtitle", props.subtitle),
				Signals.attr("overlay-smoke", "@smoke"),
				Signals.on("overlay-dismiss", close),
				Signals.on("close-request", close),
			],
		},
		children,
	)
}

dialog_view : FluentOverlays.DialogProps(ctx), Elem(ctx), Signal(ctx, FluentOverlays.OverlayTokens) -> Elem(ctx)
dialog_view = |props, content, tokens| {
	close = props.on_close_request.from_payload_by(Signals.const({}), |_, _| {})
	bounds = FluentOverlays.dialog_size_bounds(props.size)
	has_footer = match props.footer {
		NoFooter => Bool.False
		Footer(_) => Bool.True
	}
	has_subtitle = props.subtitle.map(|text| !text.is_empty())
	title_elem = Primitive.text(
		props.title,
		{ style: tokens.map(|t| text_paint(t.base.typography.subtitle, t.dialog.title, Wrap)) },
	)
	subtitle_elem = Signals.when(
		has_subtitle,
		|| Primitive.text(
			props.subtitle,
			{ style: tokens.map(|t| text_paint(t.base.typography.body, t.dialog.subtitle, Wrap)) },
		),
		|| empty_elem(),
	)
	header = Primitive.box(
		{ layout: Signals.const(Primitive.Layout.{ dir: Column, gap: 4.0 }) },
		[title_elem, subtitle_elem],
	)
	content_area = Primitive.box(
		{
			layout: Signals.const(
				Primitive.Layout.{
					dir: Column,
					gap: 12.0,
					pad: Primitive.edges_all(24.0),
					grow: 1.0,
				},
			),
			paint: tokens.map(
				|t| Primitive.Paint.{
					fill: Color(t.dialog.content_fill),
					border_color: if (has_footer) Color(t.dialog.separator) else NoBorder,
					border_width: PerEdge(Primitive.Edges.{ bottom: if (has_footer) 1.0 else 0.0 }),
				},
			),
		},
		[header, content],
	)
	areas = match props.footer {
		NoFooter => [content_area]
		Footer(footer) => [
			content_area,
			Primitive.box(
				{
					layout: Signals.const(
						Primitive.Layout.{
							dir: Row,
							gap: 8.0,
							pad: Primitive.edges_all(24.0),
							align: Center,
							justify: End,
						},
					),
					extra_attrs: [Signals.attr("spec-kind", "dialog-footer")],
				},
				[footer],
			),
		]
	}
	body = Signals.when(
		props.open,
		|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ dir: Column, grow: 1.0 }) }, areas),
		|| empty_elem(),
	)
	Primitive.box(
		{
			layout: props.open.map(|open| overlay_layout(open, Center, |inset| dialog_open_layout_sized(inset, bounds.min_w, bounds.max_w))),
			paint: { open: props.open, tokens }.Signals.Signal.map(
				|{ open, tokens: t }| surface_paint(open, t.dialog.fill, t.dialog.border, t.dialog.border_width, 8.0, Bool.True),
			),
			a11y: props.title.map(|name| Primitive.A11y.{ role: Role(Dialog), name }),
			extra_attrs: overlay_root_attrs(Dialog, props.open, Center, tokens)
				.concat([
					Signals.attr("overlay-dismiss-on-outside", bool_word(props.dismiss_on_outside)),
					Signals.attr("overlay-min-w", bounds.min_w.to_str()),
					Signals.attr("overlay-max-w", bounds.max_w.to_str()),
					Signals.attr("spec-kind", "dialog"),
					Signals.attr("a11y-modal", "true"),
					Signals.attr_s("overlay-smoke", tokens.map(|t| FluentTokens.format_rgba(t.dialog.smoke))),
					Signals.on("overlay-dismiss", close),
				]),
		},
		[body],
	)
}

## Overlay wire encoders, backdrops, light dismiss and shadow presets match the overlay host contract.
expect {
	light = FluentOverlays.default_light
	dark = FluentOverlays.default_dark
	hc = FluentOverlays.derive({ ..SystemFacts.default_dark, high_contrast: HighContrast(aquatic_palette) })
	kinds = [Menu, Flyout, Tooltip, Dialog]
	[Menu, Flyout, Tooltip, Dialog].map(FluentOverlays.encode_kind) == ["menu", "flyout", "tooltip", "dialog"]
		and [BottomStart, Bottom, Top, RightStart, Auto, Cursor, Center].map(FluentOverlays.encode_placement)
			== ["bottom-start", "bottom", "top", "right-start", "auto", "cursor", "center"]
		and [Acrylic, Solid, Smoke].map(FluentOverlays.encode_backdrop) == ["acrylic", "solid", "smoke"]
		and kinds.map(|kind| FluentOverlays.backdrop_for(kind, light)) == [Acrylic, Acrylic, Acrylic, Smoke]
		and kinds.map(|kind| FluentOverlays.backdrop_for(kind, hc)) == [Solid, Solid, Solid, Smoke]
		and kinds.map(FluentOverlays.dismisses_on_outside) == [Bool.True, Bool.True, Bool.False, Bool.False]
		and kinds.map(|kind| FluentOverlays.shadow_preset(kind, light))
			== [Shadow("flyout-light"), Shadow("flyout-light"), Shadow("tooltip-light"), Shadow("dialog-light")]
		and kinds.map(|kind| FluentOverlays.shadow_preset(kind, dark))
			== [Shadow("flyout-dark"), Shadow("flyout-dark"), Shadow("tooltip-dark"), Shadow("dialog-dark")]
		and kinds.map(|kind| FluentOverlays.shadow_preset(kind, hc)) == [NoShadow, NoShadow, NoShadow, NoShadow]
}

## Light overlay tokens match Fluent 2 Light surface and material colors.
expect {
	t = FluentOverlays.default_light
	hex = FluentTokens.format_rgba
	[
		hex(t.menu.fill),
		hex(t.menu.border),
		hex(t.menu.separator),
		hex(t.menu.rest.fill),
		hex(t.menu.hover.fill),
		hex(t.menu.pressed.fill),
		hex(t.menu.rest.label),
		hex(t.menu.rest.accelerator),
		hex(t.menu.pressed.chevron),
		hex(t.menu.disabled.label),
		hex(t.flyout.fill),
		hex(t.flyout.border),
		hex(t.tooltip.fill),
		hex(t.tooltip.border),
		hex(t.tooltip.text),
		hex(t.dialog.smoke),
		hex(t.dialog.fill),
		hex(t.dialog.border),
		hex(t.dialog.content_fill),
		hex(t.dialog.separator),
		hex(t.dialog.title),
		hex(t.dialog.subtitle),
	]
		== [
			"#F9F9F9FF",
			"#0000000F",
			"#0000000F",
			"#FFFFFF00",
			"#00000009",
			"#00000006",
			"#000000E4",
			"#0000009E",
			"#00000072",
			"#0000005C",
			"#F9F9F9FF",
			"#0000000F",
			"#F9F9F9FF",
			"#0000000F",
			"#000000E4",
			"#0000004D",
			"#F3F3F3FF",
			"#75757566",
			"#FFFFFFFF",
			"#0000000F",
			"#000000E4",
			"#0000009E",
		]
		and [t.menu.border_width, t.flyout.border_width, t.tooltip.border_width, t.dialog.border_width] == [1.0, 1.0, 1.0, 1.0]
		and !t.high_contrast
		and !t.dark
}

## Dark overlay tokens match Fluent 2 Dark surface and material colors.
expect {
	t = FluentOverlays.default_dark
	hex = FluentTokens.format_rgba
	[
		hex(t.menu.fill),
		hex(t.menu.border),
		hex(t.menu.separator),
		hex(t.menu.hover.fill),
		hex(t.menu.pressed.fill),
		hex(t.menu.rest.label),
		hex(t.menu.rest.accelerator),
		hex(t.menu.button_chevron.hover),
		hex(t.flyout.fill),
		hex(t.flyout.border),
		hex(t.tooltip.text),
		hex(t.dialog.smoke),
		hex(t.dialog.fill),
		hex(t.dialog.border),
		hex(t.dialog.content_fill),
		hex(t.dialog.separator),
		hex(t.dialog.subtitle),
	]
		== [
			"#2C2C2CFF",
			"#00000033",
			"#FFFFFF15",
			"#FFFFFF0F",
			"#FFFFFF0A",
			"#FFFFFFFF",
			"#FFFFFFC5",
			"#FFFFFF87",
			"#2C2C2CFF",
			"#00000033",
			"#FFFFFFFF",
			"#0000004D",
			"#202020FF",
			"#75757566",
			"#FFFFFF0D",
			"#00000019",
			"#FFFFFFC5",
		]
		and t.dark
}

## Aquatic High Contrast overlay tokens follow each spec's HC table: solid window
## surfaces, windowText borders (2 DIP menu / flyout / dialog, 1 DIP tooltip),
## highlight rows and an 80 % window smoke.
expect {
	t = FluentOverlays.derive({ ..SystemFacts.default_dark, high_contrast: HighContrast(aquatic_palette) })
	hex = FluentTokens.format_rgba
	[
		hex(t.menu.fill),
		hex(t.menu.border),
		hex(t.menu.separator),
		hex(t.menu.rest.fill),
		hex(t.menu.rest.label),
		hex(t.menu.rest.accelerator),
		hex(t.menu.hover.fill),
		hex(t.menu.hover.label),
		hex(t.menu.pressed.chevron),
		hex(t.menu.submenu_open.label),
		hex(t.menu.disabled.label),
		hex(t.menu.button_chevron.hover),
		hex(t.flyout.fill),
		hex(t.flyout.border),
		hex(t.tooltip.fill),
		hex(t.tooltip.border),
		hex(t.tooltip.text),
		hex(t.dialog.smoke),
		hex(t.dialog.fill),
		hex(t.dialog.border),
		hex(t.dialog.content_fill),
		hex(t.dialog.separator),
		hex(t.dialog.title),
	]
		== [
			"#202020FF",
			"#FFFFFFFF",
			"#FFFFFFFF",
			"#00000000",
			"#FFFFFFFF",
			"#FFFFFFFF",
			"#8EE3F0FF",
			"#263B50FF",
			"#263B50FF",
			"#8EE3F0FF",
			"#A6A6A6FF",
			"#8EE3F0FF",
			"#202020FF",
			"#FFFFFFFF",
			"#202020FF",
			"#FFFFFFFF",
			"#FFFFFFFF",
			"#202020CC",
			"#202020FF",
			"#FFFFFFFF",
			"#202020FF",
			"#FFFFFFFF",
			"#FFFFFFFF",
		]
		and [t.menu.border_width, t.flyout.border_width, t.tooltip.border_width, t.dialog.border_width] == [2.0, 2.0, 1.0, 2.0]
		and t.high_contrast
}

## Menu keyboard navigation wraps, skips separators and disabled rows, jumps with
## Home/End, opens and closes submenus, dismisses, invokes and type-aheads.
expect {
	k = |key| Primitive.KeyEvent.{ key, mods: Primitive.KeyMods.{} }
	step = |focus, key, level| FluentOverlays.step_menu_focus(sample_entries, focus, k(key), level)
	ctrl_down = FluentOverlays.step_menu_focus(sample_entries, Focused(0), Primitive.KeyEvent.{ key: "ArrowDown", mods: Primitive.KeyMods.{ ctrl: Bool.True } }, RootMenu)
	step(NoFocus, "ArrowDown", RootMenu) == Ok(Move(0))
		and step(NoFocus, "ArrowUp", RootMenu) == Ok(Move(5))
		and step(Focused(0), "ArrowDown", RootMenu) == Ok(Move(3))
		and step(Focused(3), "ArrowUp", RootMenu) == Ok(Move(0))
		and step(Focused(5), "ArrowDown", RootMenu) == Ok(Move(0))
		and step(Focused(0), "ArrowUp", RootMenu) == Ok(Move(5))
		and step(Focused(3), "Home", RootMenu) == Ok(Move(0))
		and step(Focused(0), "End", RootMenu) == Ok(Move(5))
		and step(Focused(4), "ArrowRight", RootMenu) == Ok(OpenSubmenu(4))
		and step(Focused(0), "ArrowRight", RootMenu) == Err(Ignored)
		and step(Focused(0), "ArrowLeft", RootMenu) == Err(Ignored)
		and step(Focused(0), "ArrowLeft", NestedMenu) == Ok(CloseSubmenu)
		and step(Focused(0), "Escape", RootMenu) == Ok(Dismiss)
		and step(NoFocus, "Escape", NestedMenu) == Ok(CloseSubmenu)
		and step(Focused(0), "Enter", RootMenu) == Ok(Invoke(0))
		and step(Focused(3), "Space", RootMenu) == Ok(Invoke(3))
		and step(Focused(4), "Enter", RootMenu) == Ok(OpenSubmenu(4))
		and step(NoFocus, "Enter", RootMenu) == Err(Ignored)
		and step(Focused(2), "Enter", RootMenu) == Err(Ignored)
		and step(Focused(0), "e", RootMenu) == Ok(Move(4))
		and step(Focused(4), "e", RootMenu) == Ok(Move(5))
		and step(Focused(5), "e", RootMenu) == Ok(Move(4))
		and step(NoFocus, "S", RootMenu) == Ok(Move(3))
		and step(Focused(0), "z", RootMenu) == Err(Ignored)
		and step(Focused(0), "Tab", RootMenu) == Err(Ignored)
		and ctrl_down == Err(Ignored)
}

## Empty and fully disabled menus still open: arrows find nothing, Escape still dismisses.
expect {
	k = |key| Primitive.KeyEvent.{ key, mods: Primitive.KeyMods.{} }
	disabled = [
		{ kind: Action, enabled: Bool.False, label: "Cut" },
		{ kind: Separator, enabled: Bool.False, label: "" },
		{ kind: Action, enabled: Bool.False, label: "Copy" },
	]
	["ArrowDown", "ArrowUp", "Home", "End", "Enter", "c"].all(|key| FluentOverlays.step_menu_focus([], NoFocus, k(key), RootMenu) == Err(Ignored))
		and FluentOverlays.step_menu_focus([], NoFocus, k("Escape"), RootMenu) == Ok(Dismiss)
		and ["ArrowDown", "ArrowUp", "Home", "End", "c"].all(|key| FluentOverlays.step_menu_focus(disabled, NoFocus, k(key), RootMenu) == Err(Ignored))
		and FluentOverlays.first_focusable(disabled) == NoFocus
		and FluentOverlays.first_focusable([]) == NoFocus
		and FluentOverlays.first_focusable(sample_entries) == Focused(0)
}

## Menu navigation state opens submenus onto their first row, closes them back to
## their row idempotently, follows hover, and resolves the focus target.
expect {
	k = |key| Primitive.KeyEvent.{ key, mods: Primitive.KeyMods.{} }
	at_export = { ..initial_nav, active: ActiveAt([4]) }
	opened = nav_on_key(at_export, [], sample_entries, k("ArrowRight"))
	closed = nav_on_key(opened, [4], sample_sub_entries, k("ArrowLeft"))
	moved = nav_on_key(opened, [4], sample_sub_entries, k("ArrowDown"))
	hovered = nav_hover(initial_nav, [4], Bool.True, Bool.True)
	elapsed = nav_hover_elapsed(hovered, [4])
	left_sibling = nav_hover(elapsed, [0], Bool.False, Bool.True)
	opened.open == [4]
		and opened.active == ActiveAt([4, 1])
		and opened.keyboard
		and closed.open == []
		and closed.active == ActiveAt([4])
		and nav_close_sub(closed, [4]) == closed
		and moved.active == ActiveAt([4, 2])
		and moved.open == [4]
		and hovered.pending == PendingAt([4])
		and hovered.open == []
		and !hovered.keyboard
		and elapsed.open == [4]
		and elapsed.pending == NoPending
		and nav_hover_elapsed(left_sibling, [4]) == left_sibling
		and left_sibling.open == []
		and left_sibling.active == ActiveAt([0])
		and focus_target("file", initial_nav) == Target("file/menu")
		and focus_target("file", opened) == Target("file/item/4/1")
		and focus_target("file", { ..initial_nav, open: [4] }) == Target("file/menu/4")
		and focus_target("", opened) == NoTarget
		and focus_in_level(opened, [4]) == Focused(1)
		and focus_in_level(opened, []) == NoFocus
}

## Row visual precedence, label indents, and opening/context-menu keys match Fluent 2 menu rules.
expect {
	k = |key, mods| Primitive.KeyEvent.{ key, mods }
	none = Primitive.KeyMods.{}
	FluentOverlays.menu_item_visual(Bool.False, Bool.True, Bool.True, Bool.True) == Disabled
		and FluentOverlays.menu_item_visual(Bool.True, Bool.True, Bool.True, Bool.False) == Pressed
		and FluentOverlays.menu_item_visual(Bool.True, Bool.True, Bool.False, Bool.True) == Hover
		and FluentOverlays.menu_item_visual(Bool.True, Bool.False, Bool.False, Bool.True) == SubmenuOpen
		and FluentOverlays.menu_item_visual(Bool.True, Bool.False, Bool.False, Bool.False) == Rest
		and FluentOverlays.menu_item_tokens(FluentOverlays.default_light.menu, Hover) == FluentOverlays.default_light.menu.hover
		and [
			FluentOverlays.menu_label_indent(Bool.False, Bool.False),
			FluentOverlays.menu_label_indent(Bool.True, Bool.False),
			FluentOverlays.menu_label_indent(Bool.False, Bool.True),
			FluentOverlays.menu_label_indent(Bool.True, Bool.True),
		]
			== [0.0, 28.0, 28.0, 56.0]
		and FluentOverlays.is_menu_open_key(k("ArrowDown", { alt: Bool.True }))
		and FluentOverlays.is_menu_open_key(k("F4", none))
		and !FluentOverlays.is_menu_open_key(k("ArrowDown", none))
		and !FluentOverlays.is_menu_open_key(k("F4", { alt: Bool.True }))
		and FluentOverlays.is_context_menu_key(k("F10", { shift: Bool.True }))
		and FluentOverlays.is_context_menu_key(k("ContextMenu", none))
		and !FluentOverlays.is_context_menu_key(k("F10", none))
}

## Every overlay composes and mounts cleanly via Signals.mounts: open and closed
## menus with toggles, icons and a cascading submenu, a hosted menu button, a
## context menu, a flyout, automatic and controlled tooltips, and dialogs with
## and without a footer.
expect {
	bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				{ open: Bool.True, grid: Bool.False, count: 0.U32 },
				|local| {
					tokens = Signals.const(FluentOverlays.default_light)
					hc_tokens = Signals.const(FluentOverlays.derive({ ..SystemFacts.default_light, high_contrast: HighContrast(aquatic_palette) }))
					on_unit = local.set_value(|s, _| { ..s, count: s.count + 1 })
					on_grid = local.set_value(|s, grid| { ..s, grid })
					on_open = local.set_value(|s, open| { ..s, open })
					close = local.set_value(|s, _| { ..s, open: Bool.False })
					open = local.signal().map(|s| s.open)
					items = sample_items(on_unit, on_grid, local.signal().map(|s| s.grid))
					Primitive.box(
						{ layout: Signals.const(Primitive.Layout.{ dir: Column, gap: 12.0 }) },
						[
							FluentOverlays.menu_button(Signals.const("File"), { reference: "file-menu" }, items, tokens),
							FluentOverlays.menu_button(Signals.const("Edit"), { reference: "edit-menu", emphasis: Accent, tooltip: Signals.const("Edit commands") }, items, hc_tokens),
							FluentOverlays.hosted_menu_button(Signals.const("View"), { reference: "view-menu", enabled: Signals.const(Bool.False) }, items),
							FluentOverlays.menu_surface({ reference: "open-menu", open, on_dismiss: close, label: Signals.const("Actions") }, items, tokens),
							FluentOverlays.menu_surface({ reference: "", open: Signals.const(Bool.True), on_dismiss: close }, [], hc_tokens),
							FluentOverlays.context_menu(
								{ reference: "canvas-menu", open, on_open_change: on_open, label: Signals.const("Canvas") },
								items,
								Primitive.text(Signals.const("Right-click me"), {}),
								tokens,
							),
							FluentOverlays.flyout(
								{ open, on_dismiss: close, label: Signals.const("Options"), placement: BottomStart },
								Primitive.text(Signals.const("Flyout body"), {}),
								tokens,
							),
							FluentOverlays.flyout({ open: Signals.const(Bool.False), on_dismiss: close }, Primitive.text(Signals.const("Hidden"), {}), hc_tokens),
							FluentOverlays.tooltip({ text: Signals.const("Save the document (Ctrl+S)") }, Primitive.text(Signals.const("Save"), {}), tokens),
							FluentOverlays.tooltip(
								{ text: Signals.const("Pinned tip"), visibility: Controlled(open), placement: Bottom },
								Primitive.text(Signals.const("Owner"), {}),
								Signals.const(FluentOverlays.derive({ ..SystemFacts.default_dark, reduced_motion: Bool.True })),
							),
							FluentOverlays.tooltip({ text: Signals.const("") }, Primitive.text(Signals.const("No tip"), {}), tokens),
							FluentOverlays.dialog(
								{
									title: Signals.const("Delete file?"),
									subtitle: Signals.const("This cannot be undone."),
									open,
									on_close_request: close,
									footer: Footer(Primitive.text(Signals.const("Buttons"), {})),
								},
								Primitive.text(Signals.const("report.docx will be deleted."), {}),
								tokens,
							),
							FluentOverlays.dialog(
								{ title: Signals.const("Closed"), open: Signals.const(Bool.False), on_close_request: close },
								Primitive.text(Signals.const("Hidden"), {}),
								hc_tokens,
							),
						],
					)
				},
			),
		),
	)
	bytes > 0
}

## Uncontrolled self-hosted overlay wrappers (`hosted_uncontrolled_menu_button`,
## `hosted_uncontrolled_context_menu`, and `hosted_dialog`) compile in any `ctx`,
## keep `Elem(ctx)` children without lifting, and mount cleanly via Signals.mounts.
expect {
	menu_btn_bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				{ grid: Bool.False, count: 0.U32 },
				|local| {
					on_unit = local.set_value(|s, _| { ..s, count: s.count + 1 })
					on_grid = local.set_value(|s, grid| { ..s, grid })
					items = sample_items(on_unit, on_grid, local.signal().map(|s| s.grid))
					FluentOverlays.hosted_uncontrolled_menu_button(
						Signals.const("Actions"),
						{ emphasis: Accent, tooltip: Signals.const("Open actions") },
						items,
					)
				},
			),
		),
	)
	ctx_menu_bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				{ grid: Bool.False, count: 0.U32 },
				|local| {
					on_unit = local.set_value(|s, _| { ..s, count: s.count + 1 })
					on_grid = local.set_value(|s, grid| { ..s, grid })
					items = sample_items(on_unit, on_grid, local.signal().map(|s| s.grid))
					FluentOverlays.hosted_uncontrolled_context_menu(
						items,
						Primitive.text(local.signal().map(|s| "Clicks: ${s.count.to_str()}"), {}),
					)
				},
			),
		),
	)
	dialog_bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				{ open: Bool.True, closed_count: 0.U32 },
				|local| {
					open = local.signal().map(|s| s.open)
					on_close = local.set_value(|s, _| { open: Bool.False, closed_count: s.closed_count + 1 })
					Primitive.box(
						{ layout: Signals.const(Primitive.Layout.{ dir: Column }) },
						[
							FluentOverlays.hosted_dialog(
								{
									title: Signals.const("Confirm action"),
									subtitle: Signals.const("Are you sure?"),
									open,
									on_close_request: on_close,
									footer: Footer(Primitive.text(Signals.const("OK"), {})),
								},
								Primitive.text(local.signal().map(|s| "Closed: ${s.closed_count.to_str()}"), {}),
							),
							FluentOverlays.hosted_dialog(
								{
									title: Signals.const("Simple dialog"),
									open: Signals.const(Bool.False),
									on_close_request: on_close,
								},
								Primitive.text(Signals.const("No footer"), {}),
							),
						],
					)
				},
			),
		),
	)
	menu_btn_bytes > 0 and ctx_menu_bytes > 0 and dialog_bytes > 0
}

## Zero-facts hosted overlays (`hosted_menu_button`, `hosted_menu_surface`,
## `hosted_context_menu`, `hosted_flyout`, `hosted_tooltip`, `hosted_dialog`) use
## host-resolved `@token` state-paint attributes and mount cleanly.
expect {
	std = hosted_menu_button_tokens(Standard)
	acc = hosted_menu_button_tokens(Accent)
	sub = hosted_menu_button_tokens(Subtle)
	crit = hosted_menu_button_tokens(Critical)
	hosted_bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				{ open: Bool.True, grid: Bool.False, count: 0.U32 },
				|local| {
					on_unit = local.set_value(|s, _| { ..s, count: s.count + 1 })
					on_grid = local.set_value(|s, grid| { ..s, grid })
					on_open = local.set_value(|s, open| { ..s, open })
					close = local.set_value(|s, _| { ..s, open: Bool.False })
					open = local.signal().map(|s| s.open)
					items = sample_items(on_unit, on_grid, local.signal().map(|s| s.grid))
					Primitive.static_box(
						{ layout: { dir: Column, gap: 8.0 } },
						[
							FluentOverlays.hosted_menu_button(Signals.const("Standard"), { reference: "h-std" }, items),
							FluentOverlays.hosted_menu_button(Signals.const("Accent"), { reference: "h-acc", emphasis: Accent }, items),
							FluentOverlays.hosted_menu_button(Signals.const("Subtle"), { reference: "h-sub", emphasis: Subtle }, items),
							FluentOverlays.hosted_menu_button(Signals.const("Danger"), { reference: "h-crit", emphasis: Critical }, items),
							FluentOverlays.hosted_menu_surface({ reference: "h-menu", open, on_dismiss: close, label: Signals.const("Actions") }, items),
							FluentOverlays.hosted_context_menu(
								{ reference: "h-ctx", open, on_open_change: on_open, label: Signals.const("Context") },
								items,
								Primitive.static_text_literal("Context target", {}),
							),
							FluentOverlays.hosted_flyout(
								{ open, on_dismiss: close, label: Signals.const("Flyout"), placement: BottomStart },
								Primitive.static_text_literal("Body", {}),
							),
							FluentOverlays.hosted_tooltip(
								{ text: Signals.const("Tooltip hint"), visibility: Controlled(open), placement: Top },
								Primitive.static_text_literal("Hover target", {}),
							),
							FluentOverlays.hosted_dialog(
								{
									title: Signals.const("Hosted dialog"),
									subtitle: Signals.const("Zero facts"),
									open,
									on_close_request: close,
									footer: Footer(Primitive.static_text_literal("Close", {})),
								},
								Primitive.static_text_literal("Dialog body", {}),
							),
						],
					)
				},
			),
		),
	)
	(std.box_paint.fill_token, std.box_paint.hover_fill, std.box_paint.pressed_fill, std.box_paint.disabled_fill, std.box_paint.border_token)
		== ("@control.default", "@control.secondary", "@control.tertiary", "@control.disabled", "@stroke.control.default")
		and (acc.box_paint.fill_token, acc.box_paint.hover_fill, acc.text_paint.color_token)
			== ("@accent.default", "@accent.secondary", "@text.on-accent")
		and (sub.box_paint.fill_token, sub.box_paint.hover_fill, sub.box_paint.border_token)
			== ("@subtle.transparent", "@subtle.secondary", "")
		and (crit.box_paint.fill_token, crit.box_paint.hover_fill, crit.text_paint.color_token)
			== ("@critical.default", "@critical.secondary", "@critical.text")
		and hosted_bytes > 0
}

## UIA `Expand`, `Collapse`, and `Click` actions open, close, and toggle `menu_button` and
## `submenu` triggers while respecting `enabled` and ignoring unrelated actions.
expect {
	sub_opened = nav_on_a11y_action(initial_nav, [4], Bool.True, Ok(Expand))
	sub_closed = nav_on_a11y_action(sub_opened, [4], Bool.True, Ok(Collapse))
	sub_toggled_on = nav_on_a11y_action(initial_nav, [4], Bool.True, Ok(Click))
	sub_toggled_off = nav_on_a11y_action(sub_toggled_on, [4], Bool.True, Ok(Click))
	sub_disabled = nav_on_a11y_action(initial_nav, [4], Bool.False, Ok(Expand))
	sub_ignored = nav_on_a11y_action(initial_nav, [4], Bool.True, Err(UnknownAction("noop")))

	FluentOverlays.apply_menu_button_a11y_action(Bool.False, Bool.True, Ok(Expand)) == Bool.True
		and FluentOverlays.apply_menu_button_a11y_action(Bool.True, Bool.True, Ok(Expand)) == Bool.True
		and FluentOverlays.apply_menu_button_a11y_action(Bool.True, Bool.True, Ok(Collapse)) == Bool.False
		and FluentOverlays.apply_menu_button_a11y_action(Bool.False, Bool.True, Ok(Collapse)) == Bool.False
		and FluentOverlays.apply_menu_button_a11y_action(Bool.False, Bool.True, Ok(Click)) == Bool.True
		and FluentOverlays.apply_menu_button_a11y_action(Bool.True, Bool.True, Ok(Click)) == Bool.False
		and FluentOverlays.apply_menu_button_a11y_action(Bool.False, Bool.False, Ok(Expand)) == Bool.False
		and FluentOverlays.apply_menu_button_a11y_action(Bool.True, Bool.False, Ok(Collapse)) == Bool.True
		and FluentOverlays.apply_menu_button_a11y_action(Bool.False, Bool.True, Ok(Increment)) == Bool.False
		and FluentOverlays.apply_menu_button_a11y_action(Bool.True, Bool.True, Err(UnknownAction("bad"))) == Bool.True
		and sub_opened.open == [4]
		and sub_closed.open == []
		and sub_toggled_on.open == [4]
		and sub_toggled_off.open == []
		and sub_disabled.open == []
		and sub_ignored.open == []
}

## All 12 canonical placements, coordinate anchor encoders, `DialogSize` presets,
## coordinate-anchored tooltips/flyouts, and the 3-region upgraded `hosted_dialog`
## encode and mount cleanly.
expect {
	placements = [
		TopStart,
		Top,
		TopEnd,
		BottomStart,
		Bottom,
		BottomEnd,
		LeftStart,
		Left,
		RightStart,
		Right,
		Auto,
		Cursor,
		Center,
	]
	encoded_placements = placements.map(FluentOverlays.encode_placement)
	expected_placements = [
		"top-start",
		"top",
		"top-end",
		"bottom-start",
		"bottom",
		"bottom-end",
		"left-start",
		"left",
		"right-start",
		"right",
		"auto",
		"cursor",
		"center",
	]
	pt = FluentOverlays.AnchorRect.{ x: 120.0, y: 48.0 }
	box = FluentOverlays.AnchorRect.{ x: 10.0, y: 20.0, w: 80.0, h: 32.0 }
	neg = FluentOverlays.AnchorRect.{ x: 5.0, y: 6.0, w: -4.0, h: -2.0 }
	size_bounds = [Compact, Standard, Wide, Max].map(FluentOverlays.dialog_size_bounds)
	mounted = Program.mounts(
		Signals.program(
			|| Signals.state(
				{ open: Bool.True, anchor: pt },
				|local| {
					open = local.signal().map(|s| s.open)
					anchor = local.signal().map(|s| s.anchor)
					close = local.set_value(|s, _| { ..s, open: Bool.False })
					Primitive.static_box(
						{ layout: { dir: Column, gap: 8.0 } },
						[
							FluentOverlays.hosted_anchored_tooltip(
								{
									open,
									anchor,
									space: ParentSpace,
									placement: TopEnd,
									gap_dip: 8,
									label: Signals.const("Crosshair readout"),
								},
								Primitive.static_text_literal("Series A: 42.5", {}),
							),
							FluentOverlays.hosted_anchored_flyout(
								{
									open,
									anchor,
									on_dismiss: close,
									space: WindowSpace,
									placement: LeftStart,
									gap_dip: 6,
									label: Signals.const("Point drill-down"),
								},
								Primitive.static_text_literal("Inspect point", {}),
							),
							FluentOverlays.hosted_dialog(
								{
									title: Signals.const("Export Workspace"),
									subtitle: Signals.const("Choose output format and options."),
									open,
									on_close_request: close,
									size: Wide,
									dismiss_on_outside: Bool.True,
									initial_focus: "export-confirm",
									return_focus: "export-trigger",
									footer: Footer(Primitive.static_text_literal("Export", {})),
								},
								Primitive.static_text_literal("Scrollable dialog body content", {}),
							),
						],
					)
				},
			),
		),
	)
	encoded_placements == expected_placements
		and FluentOverlays.encode_anchor_rect(pt) == "120,48,0,0"
		and FluentOverlays.encode_anchor_rect(box) == "10,20,80,32"
		and FluentOverlays.encode_anchor_rect(neg) == "5,6,0,0"
		and [ParentSpace, WindowSpace].map(FluentOverlays.encode_anchor_space) == ["parent", "window"]
		and size_bounds == [
			{ min_w: 320, max_w: 360 },
			{ min_w: 320, max_w: 548 },
			{ min_w: 480, max_w: 760 },
			{ min_w: 480, max_w: 1200 },
		]
		and mounted > 0
}

## `menu_panel_focusable` is `False` whenever enabled items exist and `True` only when zero
## enabled items exist; `hosted_flyout` supports compact and wide layout overrides.
expect {
	enabled_action : FluentOverlays.MenuEntry
	enabled_action = { kind: Action, enabled: Bool.True, label: "Open" }
	disabled_action : FluentOverlays.MenuEntry
	disabled_action = { kind: Action, enabled: Bool.False, label: "Disabled" }
	sep : FluentOverlays.MenuEntry
	sep = { kind: Separator, enabled: Bool.True, label: "" }

	compact_layout = flyout_open_layout_sized(
		placement_inset(RightStart),
		{
			pad: Primitive.edges_all(4.0),
			min_w: Px(36.0),
			min_h: Px(40.0),
			max_w: Px(44.0),
			max_h: Px(758.0),
		},
	)
	wide_layout = flyout_open_layout_sized(
		placement_inset(BottomStart),
		{
			pad: Primitive.Edges.{ top: 15.0, right: 16.0, bottom: 17.0, left: 16.0 },
			min_w: Px(96.0),
			min_h: Px(40.0),
			max_w: Px(760.0),
			max_h: Px(758.0),
		},
	)

	mounted = Program.mounts(
		Signals.program(
			|| Signals.state(
				Bool.True,
				|local| {
					close = local.set_value(|_, _| Bool.False)
					Primitive.static_box(
						{},
						[
							FluentOverlays.hosted_flyout(
								{
									open: local.signal(),
									on_dismiss: close,
									placement: RightStart,
									pad: Primitive.edges_all(4.0),
									min_w: Px(36.0),
									max_w: Px(44.0),
								},
								Primitive.static_text_literal("+", {}),
							),
							FluentOverlays.hosted_flyout(
								{
									open: local.signal(),
									on_dismiss: close,
									placement: BottomStart,
									max_w: Px(760.0),
								},
								Primitive.static_text_literal("Wide", {}),
							),
							FluentOverlays.hosted_menu_surface(
								{ reference: "m1", open: local.signal(), on_dismiss: close },
								[MenuAction({ key: "a", label: Signals.const("Action"), on_select: close })],
							),
							FluentOverlays.hosted_menu_surface(
								{ reference: "m2", open: local.signal(), on_dismiss: close },
								[],
							),
						],
					)
				},
			),
		),
	)

	FluentOverlays.menu_panel_focusable([])
		and FluentOverlays.menu_panel_focusable([sep, disabled_action])
		and !FluentOverlays.menu_panel_focusable([sep, disabled_action, enabled_action])
		and compact_layout.min_w == Px(36.0)
		and compact_layout.max_w == Px(44.0)
		and compact_layout.pad == Primitive.edges_all(4.0)
		and wide_layout.max_w == Px(760.0)
		and mounted > 0
}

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

sample_items : HandlerOf(ctx, {}), HandlerOf(ctx, Bool), Signal(ctx, Bool) -> List(FluentOverlays.MenuItem(ctx))
sample_items = |on_unit, on_grid, grid| menu_items([
	MenuAction({ key: "new", label: Signals.const("New"), shortcut: "Ctrl+N", icon: IconGlyph(Add), on_select: on_unit }),
	MenuAction({ key: "save", label: Signals.const("Save"), enabled: Signals.const(Bool.False), on_select: on_unit }),
	MenuSeparator,
	MenuToggle({ key: "grid", label: Signals.const("Show grid"), checked: grid, on_toggle: on_grid }),
	MenuSubmenu({
		key: "export",
		label: Signals.const("Export"),
		items: [
			MenuAction({ key: "pdf", label: Signals.const("PDF"), on_select: on_unit }),
			MenuSubmenu({ key: "image", label: Signals.const("Image"), items: [MenuAction({ key: "png", label: Signals.const("PNG"), on_select: on_unit })] }),
		],
	}),
])

menu_items : List(FluentOverlays.MenuItem(ctx)) -> List(FluentOverlays.MenuItem(ctx))
menu_items = |items| items

sample_entries : List(FluentOverlays.MenuEntry)
sample_entries = [
	{ kind: Action, enabled: Bool.True, label: "Open" },
	{ kind: Separator, enabled: Bool.False, label: "" },
	{ kind: Action, enabled: Bool.False, label: "Save" },
	{ kind: Toggle, enabled: Bool.True, label: "Show grid" },
	{ kind: Submenu(Focused(1)), enabled: Bool.True, label: "Export" },
	{ kind: Action, enabled: Bool.True, label: "exit" },
]

sample_sub_entries : List(FluentOverlays.MenuEntry)
sample_sub_entries = [
	{ kind: Action, enabled: Bool.False, label: "PDF" },
	{ kind: Action, enabled: Bool.True, label: "PNG" },
	{ kind: Action, enabled: Bool.True, label: "SVG" },
]
