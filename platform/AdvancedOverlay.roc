import Engine exposing [Elem, HandlerOf, Signal]
import FluentOverlays
import IconInternal

## Borderless DirectComposition Fluent 2 overlay presenters styled with
## host-resolved semantic tokens (`@menu.*`, `@tooltip.*`, `@dialog.*`).
AdvancedOverlay := [].{
	# --- Fluent 2 Host-Tokenized Overlays ---

	## A Windows 11 Segoe Fluent Icons glyph or explicit Unicode codepoint.
	Glyph : IconInternal.Glyph

	## An optional ICO asset or Segoe Fluent vector glyph for menu items.
	CommandIcon : IconInternal.CommandIcon

	## Where the host places an overlay relative to its anchor (`overlay-placement`).
	Placement : FluentOverlays.Placement

	## Whether a tooltip opens automatically on hover/focus or is controlled by a signal.
	TooltipVisibility(ctx) : FluentOverlays.TooltipVisibility(ctx)

	## One command inside a `menu_surface`.
	MenuActionProps(ctx) : FluentOverlays.MenuActionProps(ctx)

	## One checkable item inside a `menu_surface`.
	MenuToggleProps(ctx) : FluentOverlays.MenuToggleProps(ctx)

	## One item that opens a cascading submenu inside a `menu_surface`.
	MenuSubmenuProps(ctx) : FluentOverlays.MenuSubmenuProps(ctx)

	## An action, toggle, submenu, or separator inside a `menu_surface`.
	MenuItem(ctx) : FluentOverlays.MenuItem(ctx)

	## Props for `Advanced.Overlay.menu_surface` (host-tokenized Fluent 2 MenuFlyout).
	MenuSurfaceProps(ctx) := {
		reference : Str,
		open : Signal(ctx, Bool),
		on_dismiss : HandlerOf(ctx, {}),
		label : Signal(ctx, Str) ?? Engine.const(""),
		placement : Placement ?? BottomStart,
	}

	## Emit a Fluent 2 MenuFlyout presenter styled with host-resolved `@menu.*`
	## tokens (zero `SystemFacts` subscriptions).
	menu_surface : MenuSurfaceProps(ctx), List(MenuItem(ctx)) -> Elem(ctx)
	menu_surface = |props, items| FluentOverlays.hosted_menu_surface(
		{
			reference: props.reference,
			open: props.open,
			on_dismiss: props.on_dismiss,
			label: props.label,
			placement: props.placement,
		},
		items,
	)

	## Props for `Advanced.Overlay.flyout` (host-tokenized Fluent 2 Flyout).
	FlyoutProps(ctx) := {
		open : Signal(ctx, Bool),
		on_dismiss : HandlerOf(ctx, {}),
		label : Signal(ctx, Str) ?? Engine.const(""),
		placement : Placement ?? Top,
	}

	## Emit a Fluent 2 Flyout presenter styled with host-resolved `@menu.*`
	## tokens (zero `SystemFacts` subscriptions).
	flyout : FlyoutProps(ctx), Elem(ctx) -> Elem(ctx)
	flyout = |props, content| FluentOverlays.hosted_flyout(
		{
			open: props.open,
			on_dismiss: props.on_dismiss,
			label: props.label,
			placement: props.placement,
		},
		content,
	)

	## Props for `Advanced.Overlay.tooltip` (host-tokenized Fluent 2 ToolTip).
	TooltipProps(ctx) := {
		text : Signal(ctx, Str),
		visibility : TooltipVisibility(ctx) ?? Automatic,
		placement : Placement ?? Top,
		show_delay_ms : U32 ?? 800,
		reshow_delay_ms : U32 ?? 600,
	}

	## Attach a Fluent 2 ToolTip to `owner`, styled with host-resolved
	## `@tooltip.*` tokens (zero `SystemFacts` subscriptions).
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

	## Props for `Advanced.Overlay.dialog` (host-tokenized Fluent 2 ContentDialog).
	DialogProps(ctx) := {
		title : Signal(ctx, Str),
		open : Signal(ctx, Bool),
		on_close_request : HandlerOf(ctx, {}),
		subtitle : Signal(ctx, Str) ?? Engine.const(""),
		footer : [NoFooter, Footer(Elem(ctx))] ?? NoFooter,
	}

	## Emit a Fluent 2 ContentDialog styled with host-resolved `@dialog.*` and
	## `@smoke` tokens (zero `SystemFacts` subscriptions).
	dialog : DialogProps(ctx), Elem(ctx) -> Elem(ctx)
	dialog = |props, content| FluentOverlays.hosted_dialog(
		{
			title: props.title,
			open: props.open,
			on_close_request: props.on_close_request,
			subtitle: props.subtitle,
			footer: props.footer,
		},
		content,
	)
}
