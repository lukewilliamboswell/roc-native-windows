import engine.EngineHost
import Engine
import FluentOverlays

## Windows notification area (system tray) icon, Fluent cursor menu, and clean exit commands.
##
## **When to use:** Keeping an application accessible in the Windows taskbar notification
## area with click/context-menu handling, hide-to-tray behavior, and Explorer restart recovery.
## **Where to start:** Add `Grants.tray` to `grants`, attach `tray: Tray({ ... })` on
## `Ui.window`, and pair it with `Ui.WindowProps.visibility` and `Tray.quit`.
Tray := [].{

	## Icon image shown in the Windows notification area.
	## `AppIcon` uses the executable's embedded icon; `Asset` uses a `Ui.asset(...)` reference.
	IconSource : [AppIcon, Asset(Str)]

	## Pointer or keyboard activation delivered from the notification area icon.
	Event : [Click, DoubleClick, MiddleClick, ContextMenu]

	## Fluent context menu anchored at the tray icon when `open` is `True`.
	MenuProps(ctx) := {
		open : Engine.Signal(ctx, Bool),
		on_dismiss : Engine.HandlerOf(ctx, {}),
		label : Engine.Signal(ctx, Str) ?? Engine.const("Tray menu"),
		items : List(FluentOverlays.MenuItem(ctx)),
	}

	## Declarative system tray icon properties attached to `Ui.window`.
	Props(ctx) := {
		key : Str ?? "main",
		icon : Engine.Signal(ctx, IconSource) ?? Engine.const(AppIcon),
		tooltip : Engine.Signal(ctx, Str),
		on_event : Engine.HandlerOf(ctx, Event),
		menu : [NoMenu, Menu(MenuProps(ctx))] ?? NoMenu,
	}

	## Request clean application exit. When an `Engine.guard_leave` guard is active
	## and the primary window handles `close`, the host restores a hidden window and
	## delivers `close-request` so the app can confirm unsaved changes.
	quit : {} -> Engine.Command
	quit = |_| EngineHost.service_command({ kind: quit_kind, payload: [], handles: [] })

	## Exit the application immediately after the app has confirmed any unsaved changes.
	force_quit : {} -> Engine.Command
	force_quit = |_| EngineHost.service_command({ kind: force_quit_kind, payload: [], handles: [] })

	## Encode an [IconSource] for the host's `tray-icon` wire attribute.
	encode_icon_source : IconSource -> Str
	encode_icon_source = |source| match source {
		AppIcon => "app"
		Asset(ref) => "asset:${ref}"
	}

	## Decode a `"tray-event"` wire payload into a typed [Event].
	decode_event : Str -> Try(Event, [UnknownTrayEvent])
	decode_event = |raw| match raw {
		"click" => Ok(Click)
		"double-click" => Ok(DoubleClick)
		"middle-click" => Ok(MiddleClick)
		"context-menu" => Ok(ContextMenu)
		_ => Err(UnknownTrayEvent)
	}
}

quit_kind : U16
quit_kind = 232

force_quit_kind : U16
force_quit_kind = 233

## Icon source encoding distinguishes embedded app icons from asset references.
expect {
	Tray.encode_icon_source(AppIcon) == "app"
		and Tray.encode_icon_source(Asset("asset-ref:tray.ico")) == "asset:asset-ref:tray.ico"
}

## Tray wire events decode all four shell interactions and reject unknown words.
expect {
	[
		Tray.decode_event("click"),
		Tray.decode_event("double-click"),
		Tray.decode_event("middle-click"),
		Tray.decode_event("context-menu"),
		Tray.decode_event("hover"),
	]
		== [Ok(Click), Ok(DoubleClick), Ok(MiddleClick), Ok(ContextMenu), Err(UnknownTrayEvent)]
}
