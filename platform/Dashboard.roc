import engine.EngineHost
import App
import Clock
import Effect
import FileInternal
import FluentControls
import FluentLayout
import FluentOverlays
import FluentTokens
import Geometry
import IconInternal
import Look
import Primitive
import Program
import RasterInternal
import ServiceWire
import Signals exposing [Attr, Elem, HandlerOf, Signal]
import SignalsUi
import System

## Adapt a window's layout and navigation to its width.
##
## **When to use:** You need a navigation pane, command bar, status bar or
## a dashboard whose panels change at different window widths.
## **Where to start:** Pass `Dashboard.breakpoint_queries` to
## `Signals.program_store` and call `Dashboard.initial_breakpoint` with
## the boot facts. Use the result to lay out `Dashboard.navigation_view`.
Dashboard := [].{

	# =========================================================================
	# Breakpoints & Density
	# =========================================================================

	## WinUI 3 responsive viewport width classes (`< 640`, `640..1007`,
	## `1008..1439`, and `>= 1440` DIP).
	Breakpoint : [Compact, Medium, Expanded, Wide]

	## Threshold booleans corresponding to [Dashboard.breakpoint_queries].
	BreakpointFlags := {
		is_medium_or_up : Bool,
		is_expanded_or_up : Bool,
		is_wide_or_up : Bool ?? Bool.False,
	}.{
		is_eq : _
	}

	## Standard media queries to pass in `Signals.program_store({ media: Dashboard.breakpoint_queries }, ...)`.
	breakpoint_queries : List(Str)
	breakpoint_queries = [
		bp_query_medium,
		bp_query_expanded,
		bp_query_wide,
	]

	## Pure helper deriving a [Breakpoint] from the WinUI 3 width threshold flags.
	breakpoint_from_flags : BreakpointFlags -> Breakpoint
	breakpoint_from_flags = |flags|
		if flags.is_wide_or_up {
			Wide
		} else if flags.is_expanded_or_up {
			Expanded
		} else if flags.is_medium_or_up {
			Medium
		} else {
			Compact
		}

	## Read the initial [Breakpoint] synchronously from [App.Boot] at mount time.
	initial_breakpoint : App.Boot -> Breakpoint
	initial_breakpoint = |boot| Dashboard.breakpoint_from_flags({
		is_medium_or_up: App.boot_media(boot, bp_query_medium) ?? Bool.False,
		is_expanded_or_up: App.boot_media(boot, bp_query_expanded) ?? Bool.False,
		is_wide_or_up: App.boot_media(boot, bp_query_wide) ?? Bool.False,
	})

	## Configuration for [Dashboard.watch_breakpoint].
	WatchBreakpointProps(st) := {
		initial : Breakpoint ?? Expanded,
		on_change : Breakpoint -> List(Signals.Write(st)),
	}

	## Subscribe to discrete viewport breakpoint transitions via `Signals.media_changes`
	## without waking Roc between crossings. Mount once inside the root view; calls
	## `on_change` only when the derived [Breakpoint] changes.
	watch_breakpoint : WatchBreakpointProps(st) -> Elem(ctx)
		where [ctx.store : () -> Signals.Reach(ctx, st)]
	watch_breakpoint = |props| Signals.state(
		flags_for_breakpoint(props.initial),
		|flags| {
			watch_one = |query, update_flag| {
				on_store = Signals.react_by(
					flags.signal(),
					|prev, _, res| match res {
						Ok(matched) => {
							next = update_flag(prev, matched)
							prev_bp = Dashboard.breakpoint_from_flags(prev)
							next_bp = Dashboard.breakpoint_from_flags(next)
							on_change = props.on_change
							if (next_bp != prev_bp) on_change(next_bp) else []
						}
						Err(_) => []
					},
				)
				on_local = flags.on_result(
					|prev, _, res| match res {
						Ok(matched) => update_flag(prev, matched)
						Err(_) => prev
					},
				)
				Signals.watch(
					Signals.const(query),
					|q| [App.media_changes(q)],
					on_store.also(on_local),
				)
			}
			Primitive.static_box(
				{
					layout: Primitive.Layout.{ pos: Absolute, w: Px(0.0), h: Px(0.0), shrink: 0.0 },
					extra_attrs: [Signals.attr("spec-kind", "breakpoint-watcher")],
				},
				[
					watch_one(bp_query_medium, |f, v| BreakpointFlags.{ is_medium_or_up: v, is_expanded_or_up: f.is_expanded_or_up, is_wide_or_up: f.is_wide_or_up }),
					watch_one(bp_query_expanded, |f, v| BreakpointFlags.{ is_medium_or_up: f.is_medium_or_up, is_expanded_or_up: v, is_wide_or_up: f.is_wide_or_up }),
					watch_one(bp_query_wide, |f, v| BreakpointFlags.{ is_medium_or_up: f.is_medium_or_up, is_expanded_or_up: f.is_expanded_or_up, is_wide_or_up: v }),
				],
			)
		},
	)

	## Scope a subtree to a specific [SignalsUi.Density] without affecting the rest of the window.
	density_scope : SignalsUi.Density, Elem(ctx) -> Elem(ctx)
	density_scope = |density, content| Primitive.static_box(
		{
			layout: Primitive.Layout.{ dir: Column, align: Stretch, w: Pct(100.0) },
			extra_attrs: [
				Primitive.density_attr(density_attr_value(density)),
				Signals.attr("spec-kind", "density-scope"),
			],
		},
		[content],
	)

	# =========================================================================
	# App Shell Components
	# =========================================================================

	## Display mode of [Dashboard.navigation_view].
	NavDisplayMode : [Auto, Expanded, Compact, Minimal]

	## Optional status badge attached to a navigation item.
	NavBadge : [NoBadge, Count(U32), Dot(SignalsUi.SemanticTone), Label(Str)]

	## One selectable destination inside [Dashboard.navigation_view].
	NavItemProps(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		icon : IconInternal.Glyph,
		badge : Signal(ctx, NavBadge) ?? Signals.const(NoBadge),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
	}

	## A collapsible group of navigation destinations.
	NavGroupProps(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		icon : IconInternal.Glyph,
		children : List(NavItemProps(ctx)),
		expanded_by_default : Bool ?? Bool.True,
	}

	## One entry inside [Dashboard.navigation_view]'s pane.
	NavEntry(ctx) := [
		Item(NavItemProps(ctx)),
		Group(NavGroupProps(ctx)),
		Header(Signal(ctx, Str)),
		Separator,
	]

	## Configuration for [Dashboard.navigation_view].
	NavigationViewProps(ctx) := {
		selected : Signal(ctx, Str),
		on_select : HandlerOf(ctx, Str),
		breakpoint : Signal(ctx, Breakpoint) ?? Signals.const(Expanded),
		mode : NavDisplayMode ?? Auto,
		pane_width : U32 ?? 240,
		pane_title : Signal(ctx, Str) ?? Signals.const(""),
		header : Elem(ctx) ?? SignalsUi.empty(),
		footer_items : List(NavEntry(ctx)) ?? [],
		footer_slot : Elem(ctx) ?? SignalsUi.empty(),
		label : Signal(ctx, Str) ?? Signals.const("Navigation"),
	}

	## Pure helper resolving the effective navigation pane presentation from
	## `mode` and `breakpoint`.
	resolve_nav_mode : NavDisplayMode, Breakpoint -> [Expanded, Compact, Minimal]
	resolve_nav_mode = |mode, bp| match mode {
		Expanded => Expanded
		Compact => Compact
		Minimal => Minimal
		Auto => match bp {
			Wide | Expanded => Expanded
			Medium => Compact
			Compact => Minimal
		}
	}

	## Responsive Fluent 2 `NavigationView` shell supporting `Expanded` (`pane_width`,
	## clamped to `180..=400` DIP, default `240`), `Compact` (48 DIP icon rail with
	## tooltips and group flyouts), and `Minimal` (top hamburger bar opening a
	## left-anchored overlay drawer).
	navigation_view : NavigationViewProps(ctx), List(NavEntry(ctx)), Elem(ctx) -> Elem(ctx)
	navigation_view = |props, entries, content| {
		effective_mode = props.breakpoint.map(|bp| Dashboard.resolve_nav_mode(props.mode, bp))
		pane_w = props.pane_width.max(180).min(400).to_f32()
		is_minimal = effective_mode.map(|m| m == Minimal)
		is_expanded = effective_mode.map(|m| m == Expanded)
		is_compact = effective_mode.map(|m| m == Compact)

		nav_items_expanded = nav_items_state(entries, props.selected, props.on_select, Bool.False, Signals.const({}), NoOverlayClose)
		footer_items_expanded = if props.footer_items.is_empty() {
			SignalsUi.empty()
		} else {
			Primitive.static_box(
				{
					layout: Primitive.Layout.{ dir: Column, align: Stretch, gap: 2.0, shrink: 0.0 },
				},
				[
					nav_separator_view(),
					nav_items_state(props.footer_items, props.selected, props.on_select, Bool.False, Signals.const({}), NoOverlayClose),
				],
			)
		}

		nav_items_compact = nav_items_state(entries, props.selected, props.on_select, Bool.True, Signals.const({}), NoOverlayClose)
		footer_items_compact = if props.footer_items.is_empty() {
			SignalsUi.empty()
		} else {
			Primitive.static_box(
				{
					layout: Primitive.Layout.{ dir: Column, align: Center, gap: 2.0, shrink: 0.0 },
				},
				[
					nav_separator_view(),
					nav_items_state(props.footer_items, props.selected, props.on_select, Bool.True, Signals.const({}), NoOverlayClose),
				],
			)
		}

		expanded_pane = Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Column,
					align: Stretch,
					w: Px(pane_w),
					h: Pct(100.0),
					min_h: Px(0.0),
					shrink: 0.0,
					pad: Primitive.Edges.{ top: 8.0, right: 6.0, bottom: 8.0, left: 6.0 },
					gap: 6.0,
				},
				paint: Primitive.Paint.{
					fill_token: "@layer.default",
					border_token: "@stroke.divider",
					border_width: PerEdge(Primitive.Edges.{ top: 0.0, right: 1.0, bottom: 0.0, left: 0.0 }),
				},
				a11y: Primitive.A11y.{ role: Role(Navigation), landmark: Bool.True },
				extra_attrs: [
					Signals.attr("spec-kind", "navigation-pane"),
					Signals.attr("spec-nav-mode", "expanded"),
					Signals.attr_s("a11y-name", props.label),
				],
			},
			[
				Signals.when(
					props.pane_title.map(|t| !t.is_empty()),
					|| Primitive.static_text(
						props.pane_title,
						{
							layout: Primitive.Layout.{
								pad: Primitive.Edges.{ top: 4.0, right: 10.0, bottom: 4.0, left: 10.0 },
								shrink: 0.0,
							},
							style: Primitive.TextPaint.{
								text_style: "body-strong",
								text_tone: "primary",
								wrap: Ellipsis,
							},
						},
					),
					|| SignalsUi.empty(),
				),
				props.header,
				Primitive.static_scroll(
					{
						axis: Y,
						layout: Primitive.Layout.{ dir: Column, align: Stretch, grow: 1.0, min_h: Px(0.0) },
					},
					[nav_items_expanded],
				),
				footer_items_expanded,
				props.footer_slot,
			],
		)

		compact_pane = Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Column,
					align: Center,
					w: Px(48.0),
					h: Pct(100.0),
					min_h: Px(0.0),
					shrink: 0.0,
					pad: Primitive.Edges.{ top: 8.0, right: 4.0, bottom: 8.0, left: 4.0 },
					gap: 4.0,
				},
				paint: Primitive.Paint.{
					fill_token: "@layer.default",
					border_token: "@stroke.divider",
					border_width: PerEdge(Primitive.Edges.{ top: 0.0, right: 1.0, bottom: 0.0, left: 0.0 }),
				},
				a11y: Primitive.A11y.{ role: Role(Navigation), landmark: Bool.True },
				extra_attrs: [
					Signals.attr("spec-kind", "navigation-pane"),
					Signals.attr("spec-nav-mode", "compact"),
					Signals.attr_s("a11y-name", props.label),
				],
			},
			[
				Primitive.static_scroll(
					{
						axis: Y,
						layout: Primitive.Layout.{ dir: Column, align: Center, grow: 1.0, min_h: Px(0.0) },
						extra_attrs: [Signals.attr("scrollbar-mode", "hidden")],
					},
					[nav_items_compact],
				),
				footer_items_compact,
			],
		)

		minimal_chrome = Signals.state(
			Bool.False,
			|overlay_open| {
				open_sig = overlay_open.signal()
				toggle_open = overlay_open.set_value(|was, _| !was)
				close_overlay = overlay_open.set_value(|_, _| Bool.False)
				on_key_close = overlay_open.set_value(
					|was, ev| match ev {
						Ok(key_ev) if key_ev.key == "Escape" => Bool.False
						_ => was
					},
				)
				entries_l = lift_nav_entries(entries)
				footer_l = lift_nav_entries(props.footer_items)
				selected_l = props.selected.lift()
				on_select_l = props.on_select.lift()
				label_l = props.label.lift()
				title_l = props.pane_title.lift()

				hamburger_btn = Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							align: Center,
							justify: Center,
							w: Px(36.0),
							h: Px(36.0),
							shrink: 0.0,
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
						},
						a11y: Primitive.A11y.{ role: Role(Button), name: "Toggle navigation" },
						input: {
							focusable: Focusable,
							on_click: OnClick(toggle_open),
						},
						extra_attrs: [
							Signals.attr("spec-kind", "nav-toggle"),
							Signals.attr_s("a11y-expanded", open_sig.map(bool_word)),
						],
					},
					[glyph_elem(Menu, 16.0, "@text.primary")],
				)

				top_bar = Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							align: Center,
							gap: 8.0,
							h: Px(44.0),
							w: Pct(100.0),
							shrink: 0.0,
							pad: Primitive.Edges.{ top: 4.0, right: 8.0, bottom: 4.0, left: 8.0 },
						},
						paint: Primitive.Paint.{
							fill_token: "@layer.default",
							border_token: "@stroke.divider",
							border_width: PerEdge(Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 1.0, left: 0.0 }),
						},
						a11y: Primitive.A11y.{ role: Role(Navigation), landmark: Bool.True },
						extra_attrs: [
							Signals.attr("spec-kind", "navigation-pane"),
							Signals.attr("spec-nav-mode", "minimal"),
							Signals.attr_s("a11y-name", label_l),
						],
					},
					[
						hamburger_btn,
						Primitive.static_text(
							title_l,
							{
								style: Primitive.TextPaint.{
									text_style: "body-strong",
									text_tone: "primary",
									wrap: Ellipsis,
								},
							},
						),
					],
				)

				drawer_overlay = Signals.when(
					open_sig,
					|| {
						nav_list = nav_items_state(entries_l, selected_l, on_select_l, Bool.False, Signals.const({}), CloseOnSelect(close_overlay))
						footer_list = if footer_l.is_empty() {
							SignalsUi.empty()
						} else {
							Primitive.static_box(
								{ layout: Primitive.Layout.{ dir: Column, align: Stretch, gap: 2.0, shrink: 0.0 } },
								[
									nav_separator_view(),
									nav_items_state(footer_l, selected_l, on_select_l, Bool.False, Signals.const({}), CloseOnSelect(close_overlay)),
								],
							)
						}
						Primitive.static_box(
							{
								layout: Primitive.Layout.{
									dir: Row,
									align: Stretch,
									pos: Absolute,
									inset: Primitive.Insets.{ top: Px(0.0), right: Px(0.0), bottom: Px(0.0), left: Px(0.0) },
								},
								input: {
									on_key_down: Handle(on_key_close),
								},
								extra_attrs: [Signals.attr("spec-kind", "nav-minimal-overlay")],
							},
							[
								Primitive.static_box(
									{
										layout: Primitive.Layout.{
											dir: Column,
											align: Stretch,
											w: Px(pane_w),
											h: Pct(100.0),
											shrink: 0.0,
											pad: Primitive.Edges.{ top: 8.0, right: 6.0, bottom: 8.0, left: 6.0 },
											gap: 6.0,
										},
										paint: Primitive.Paint.{
											fill_token: "@dialog.fill",
											border_token: "@stroke.surface",
											border_width: PerEdge(Primitive.Edges.{ top: 0.0, right: 1.0, bottom: 0.0, left: 0.0 }),
										},
										a11y: Primitive.A11y.{ role: Role(Navigation), landmark: Bool.True },
										extra_attrs: [Signals.attr_s("a11y-name", label_l)],
									},
									[
										Primitive.static_box(
											{
												layout: Primitive.Layout.{ dir: Row, align: Center, justify: Between, gap: 8.0, shrink: 0.0 },
											},
											[
												Primitive.static_text(
													title_l,
													{
														layout: Primitive.Layout.{ pad: Primitive.Edges.{ top: 0.0, right: 8.0, bottom: 0.0, left: 8.0 } },
														style: Primitive.TextPaint.{ text_style: "body-strong", text_tone: "primary", wrap: Ellipsis },
													},
												),
												icon_close_button("Close navigation", close_overlay),
											],
										),
										Primitive.static_scroll(
											{
												axis: Y,
												layout: Primitive.Layout.{ dir: Column, align: Stretch, grow: 1.0, min_h: Px(0.0) },
											},
											[nav_list],
										),
										footer_list,
									],
								),
								Primitive.static_box(
									{
										layout: Primitive.Layout.{ grow: 1.0, h: Pct(100.0) },
										paint: Primitive.Paint.{ fill_token: "@smoke" },
										input: { on_click: OnClick(close_overlay) },
										extra_attrs: [Signals.attr("spec-kind", "nav-backdrop")],
									},
									[],
								),
							],
						)
					},
					|| SignalsUi.empty(),
				)

				Primitive.static_box(
					{
						layout: Primitive.Layout.{ dir: Column, align: Stretch, w: Pct(100.0), shrink: 0.0 },
					},
					[top_bar, drawer_overlay],
				)
			},
		)

		main_content = Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Column,
					align: Stretch,
					grow: 1.0,
					min_w: Px(0.0),
					min_h: Px(0.0),
					h: Pct(100.0),
				},
				a11y: Primitive.A11y.{ role: Role(Region), landmark: Bool.True, name: "Main content" },
				extra_attrs: [Signals.attr("spec-kind", "navigation-content")],
			},
			[content],
		)

		Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Column,
					align: Stretch,
					w: Pct(100.0),
					h: Pct(100.0),
					min_w: Px(0.0),
					min_h: Px(0.0),
				},
				extra_attrs: [Signals.attr("spec-kind", "navigation-view")],
			},
			[
				Signals.when(is_minimal, || minimal_chrome, || SignalsUi.empty()),
				Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							align: Stretch,
							w: Pct(100.0),
							grow: 1.0,
							min_w: Px(0.0),
							min_h: Px(0.0),
						},
					},
					[
						Signals.when(is_expanded, || expanded_pane, || SignalsUi.empty()),
						Signals.when(is_compact, || compact_pane, || SignalsUi.empty()),
						main_content,
					],
				),
			],
		)
	}

	# --- BreadcrumbBar ---

	## One ancestor or current destination segment inside [Dashboard.breadcrumb_bar].
	BreadcrumbItem := {
		key : Str,
		label : Str,
		icon : IconInternal.CommandIcon ?? NoIcon,
	}.{
		is_eq : BreadcrumbItem, BreadcrumbItem -> Bool
		is_eq = |a, b| a.key == b.key and a.label == b.label and IconInternal.command_icon_wire(a.icon) == IconInternal.command_icon_wire(b.icon)
	}

	## Configuration for [Dashboard.breadcrumb_bar].
	BreadcrumbBarProps(ctx) := {
		items : Signal(ctx, List(BreadcrumbItem)),
		on_navigate : HandlerOf(ctx, Str),
		max_visible : U32 ?? 4,
		keep_root : Bool ?? Bool.True,
		label : Signal(ctx, Str) ?? Signals.const("Breadcrumb"),
	}

	## Pure helper splitting breadcrumb segments into leading, collapsed overflow,
	## and visible trailing lists according to `max_visible` and `keep_root`.
	collapse_breadcrumbs : List(BreadcrumbItem), U32, Bool -> { leading : List(BreadcrumbItem), overflow : List(BreadcrumbItem), trailing : List(BreadcrumbItem) }
	collapse_breadcrumbs = |items, max_visible, keep_root| {
		limit = max_visible.max(1).to_u64()
		total = items.len()
		if total <= limit {
			{ leading: items, overflow: [], trailing: [] }
		} else if keep_root and limit >= 2 {
			tail_count = limit - 1
			overflow_end = total - tail_count
			{
				leading: items.take_first(1),
				overflow: slice_list(items, 1, overflow_end),
				trailing: slice_list(items, overflow_end, total),
			}
		} else {
			overflow_end = total - limit
			{
				leading: [],
				overflow: slice_list(items, 0, overflow_end),
				trailing: slice_list(items, overflow_end, total),
			}
		}
	}

	## Hierarchical Fluent 2 `BreadcrumbBar` with automatic intermediate segment
	## collapsing into an accessible `...` dropdown menu.
	breadcrumb_bar : BreadcrumbBarProps(ctx) -> Elem(ctx)
	breadcrumb_bar = |props| {
		parts_sig = props.items.map(|items| Dashboard.collapse_breadcrumbs(items, props.max_visible, props.keep_root))
		has_overflow = parts_sig.map(|p| !p.overflow.is_empty())
		leading_rows = parts_sig.map(|p| mark_breadcrumb_rows(p.leading, p.trailing.is_empty() and p.overflow.is_empty()))
		trailing_rows = parts_sig.map(|p| mark_breadcrumb_rows(p.trailing, Bool.True))

		render_crumb = |row| {
			entry = row.item()
			is_last = entry.map(|e| e.is_last)
			label_sig = entry.map(|e| e.item.label)
			on_click = props.on_navigate.lift_row().from_payload_by(entry, |e, _| e.item.key)
			Primitive.static_box(
				{ layout: Primitive.Layout.{ dir: Row, align: Center } },
				[
					Signals.when(
						is_last,
						|| Primitive.static_box(
							{
								layout: Primitive.Layout.{
									dir: Row,
									align: Center,
									gap_token: "@space.gap-sm",
									min_h_token: "@size.control-sm-h",
									pad: Primitive.Edges.{ top: 2.0, right: 6.0, bottom: 2.0, left: 6.0 },
								},
								a11y: Primitive.A11y.{ role: Role(Label), selected: Selected(Bool.True) },
								extra_attrs: [Signals.attr("spec-kind", "breadcrumb-current")],
							},
							[
								Primitive.static_text(
									label_sig,
									{
										style: Primitive.TextPaint.{
											text_style: "body-strong",
											text_tone: "primary",
											wrap: NoWrap,
										},
									},
								),
							],
						),
						|| Primitive.static_box(
							{
								layout: Primitive.Layout.{ dir: Row, align: Center, gap: 2.0 },
							},
							[
								Primitive.static_box(
									{
										layout: Primitive.Layout.{
											dir: Row,
											align: Center,
											gap_token: "@space.gap-sm",
											min_h_token: "@size.control-sm-h",
											pad: Primitive.Edges.{ top: 2.0, right: 6.0, bottom: 2.0, left: 6.0 },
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
										},
										a11y: Primitive.A11y.{ role: Role(Link) },
										input: {
											focusable: Focusable,
											on_click: OnClick(on_click),
										},
										extra_attrs: [
											Signals.attr("spec-kind", "breadcrumb-item"),
											Signals.attr_s("a11y-name", label_sig),
										],
									},
									[
										Primitive.static_text(
											label_sig,
											{
												style: Primitive.TextPaint.{
													text_style: "body",
													text_tone: "secondary",
													hover_color: "@text.primary",
													wrap: NoWrap,
												},
											},
										),
									],
								),
								glyph_elem(ChevronRight, 10.0, "@text.tertiary"),
							],
						),
					),
				],
			)
		}

		overflow_view = Signals.when(
			has_overflow,
			|| Signals.state(
				Bool.False,
				|open_st| {
					open_sig = open_st.signal()
					toggle_open = open_st.set_value(|w, _| !w)
					close_menu = open_st.set_value(|_, _| Bool.False)
					overflow_sig = parts_sig.lift().map(|p| p.overflow)
					nav_l = props.on_navigate.lift()
					Primitive.static_box(
						{
							layout: Primitive.Layout.{ dir: Row, align: Center, gap: 2.0 },
							extra_attrs: [Signals.attr("spec-kind", "breadcrumb-overflow")],
						},
						[
							Primitive.static_box(
								{
									layout: Primitive.Layout.{
										dir: Row,
										align: Center,
										justify: Center,
										min_w: Px(28.0),
										min_h_token: "@size.control-sm-h",
										pad: Primitive.Edges.{ top: 2.0, right: 6.0, bottom: 2.0, left: 6.0 },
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
									},
									a11y: Primitive.A11y.{ role: Role(Button), name: "More ancestors" },
									input: {
										focusable: Focusable,
										on_click: OnClick(toggle_open),
									},
									extra_attrs: [Signals.attr_s("a11y-expanded", open_sig.map(bool_word))],
								},
								[glyph_elem(More, 12.0, "@text.secondary")],
							),
							FluentOverlays.hosted_flyout(
								{
									open: open_sig,
									on_dismiss: close_menu,
									label: Signals.const("Collapsed path segments"),
									placement: BottomStart,
								},
								Primitive.static_box(
									{
										layout: Primitive.Layout.{ dir: Column, align: Stretch, gap: 2.0, min_w: Px(140.0) },
									},
									[
										Signals.each(
											overflow_sig.map(|items| Signals.Rows.distinct(items, |item| item.key)),
											|row| {
												it = row.item()
												on_pick = nav_l.lift_row()
													.from_payload_by(it, |i, _| i.key)
													.also(close_menu.lift_row().from_payload_by(Signals.const({}), |_, _| {}))
												Primitive.static_box(
													{
														layout: Primitive.Layout.{
															dir: Row,
															align: Center,
															min_h_token: "@size.control-sm-h",
															pad_token: "@space.pad-y,@space.pad-x",
														},
														paint: Primitive.Paint.{
															fill_token: "@subtle.transparent",
															hover_fill: "@menu.item.hover",
															pressed_fill: "@menu.item.pressed",
															border_token: "@subtle.transparent",
															focus_border: "@stroke.focus.outer",
															border_width: Uniform(1.0),
															radius: 4.0,
															cursor: Pointer,
														},
														a11y: Primitive.A11y.{ role: Role(MenuItem) },
														input: {
															focusable: Focusable,
															on_click: OnClick(on_pick),
														},
														extra_attrs: [Signals.attr_s("a11y-name", it.map(|i| i.label))],
													},
													[
														Primitive.static_text(
															it.map(|i| i.label),
															{ style: Primitive.TextPaint.{ text_style: "body", text_tone: "primary", wrap: NoWrap } },
														),
													],
												)
											},
										),
									],
								),
							),
							glyph_elem(ChevronRight, 10.0, "@text.tertiary"),
						],
					)
				},
			),
			|| SignalsUi.empty(),
		)

		Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Row,
					align: Center,
					gap: 2.0,
					wrap: Bool.True,
				},
				a11y: Primitive.A11y.{ role: Role(Navigation), landmark: Bool.True },
				extra_attrs: [
					Signals.attr("spec-kind", "breadcrumb-bar"),
					Signals.attr_s("a11y-name", props.label),
				],
			},
			[
				Signals.each(leading_rows.map(|items| Signals.Rows.distinct(items, |r| r.item.key)), render_crumb),
				overflow_view,
				Signals.each(trailing_rows.map(|items| Signals.Rows.distinct(items, |r| r.item.key)), render_crumb),
			],
		)
	}

	# --- SplitButton & ToggleButton ---

	## Configuration for [Dashboard.split_button].
	SplitButtonProps(ctx) := {
		on_press : HandlerOf(ctx, Signals.Click),
		items : List(FluentOverlays.MenuItem(ctx)),
		icon : Signal(ctx, IconInternal.CommandIcon) ?? Signals.const(NoIcon),
		emphasis : [Standard, Accent] ?? Standard,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
		menu_label : Signal(ctx, Str) ?? Signals.const("More options"),
	}

	## Fluent 2 `SplitButton`: primary action button paired with an attached
	## chevron button opening a `BottomStart` menu.
	split_button : Signal(ctx, Str), SplitButtonProps(ctx) -> Elem(ctx)
	split_button = |title, props| {
		body = Signals.state(
			Bool.False,
			|open_st| {
				open_sig = open_st.signal()
				enabled_l = props.enabled.lift()
				title_l = title.lift()
				icon_l = props.icon.lift()
				menu_label_l = props.menu_label.lift()
				on_press_l = props.on_press.lift()
				items_l = lift_menu_items(props.items)
				toggle_menu = open_st.set_value_by(enabled_l, |was, en, _| if (en) !was else Bool.False)
				close_menu = open_st.set_value(|_, _| Bool.False)
				on_key_open = open_st.set_value_by(
					enabled_l,
					|was, en, ev| match ev {
						Ok(key_ev) if en and FluentOverlays.is_menu_open_key(key_ev) => Bool.True
						_ => was
					},
				)
				(fill_tok, hover_tok, press_tok, border_tok, sep_tok, text_tok) = match props.emphasis {
					Standard => ("@control.default", "@control.secondary", "@control.tertiary", "@stroke.control.default", "@stroke.control.default", "@text.primary")
					Accent => ("@accent.default", "@accent.secondary", "@accent.tertiary", "@stroke.control.on-accent.default", "@stroke.control.on-accent.default", "@text.on-accent")
				}
				primary_seg = Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							align: Center,
							justify: Center,
							gap_token: "@space.gap-sm",
							min_h_token: "@size.control-h",
							pad_token: "@space.pad-y,@space.pad-x",
						},
						paint: Primitive.Paint.{
							fill_token: fill_tok,
							hover_fill: hover_tok,
							pressed_fill: press_tok,
							disabled_fill: "@control.disabled",
							border_token: "@subtle.transparent",
							focus_border: "@stroke.focus.outer",
							border_width: Uniform(1.0),
							cursor: Pointer,
						},
						a11y: Primitive.A11y.{ role: Role(Button) },
						input: {
							focusable: FocusableS(enabled_l),
							on_click: OnClick(on_press_l),
							on_key_down: Handle(on_key_open),
						},
						extra_attrs: [
							Signals.attr("spec-kind", "button"),
							Signals.attr_s("a11y-name", title_l),
							Signals.attr_s("a11y-disabled", enabled_l.map(|en| bool_word(!en))),
						],
					},
					[
						command_icon_elem(icon_l, 14.0, text_tok),
						Primitive.static_text(
							title_l,
							{
								style: Primitive.TextPaint.{
									text_style: "body",
									color_token: text_tok,
									disabled_color: "@text.disabled",
									wrap: NoWrap,
								},
							},
						),
					],
				)
				divider = Primitive.static_box(
					{
						layout: Primitive.Layout.{ w: Px(1.0), h: Pct(100.0), shrink: 0.0 },
						paint: Primitive.Paint.{ fill_token: sep_tok },
					},
					[],
				)
				chevron_seg = Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							align: Center,
							justify: Center,
							w: Px(30.0),
							min_h_token: "@size.control-h",
							shrink: 0.0,
						},
						paint: Primitive.Paint.{
							fill_token: fill_tok,
							hover_fill: hover_tok,
							pressed_fill: press_tok,
							disabled_fill: "@control.disabled",
							border_token: "@subtle.transparent",
							focus_border: "@stroke.focus.outer",
							border_width: Uniform(1.0),
							cursor: Pointer,
						},
						a11y: Primitive.A11y.{ role: Role(Button) },
						input: {
							focusable: FocusableS(enabled_l),
							on_click: OnClick(toggle_menu),
							on_key_down: Handle(on_key_open),
						},
						extra_attrs: [
							Signals.attr("spec-kind", "button"),
							Signals.attr_s("a11y-name", menu_label_l),
							Signals.attr_s("a11y-expanded", open_sig.map(bool_word)),
							Signals.attr_s("a11y-disabled", enabled_l.map(|en| bool_word(!en))),
						],
					},
					[glyph_elem(ChevronDown, 10.0, text_tok)],
				)
				menu = FluentOverlays.hosted_menu_surface(
					{
						reference: "",
						open: open_sig,
						on_dismiss: close_menu,
						label: menu_label_l,
						placement: BottomStart,
					},
					items_l,
				)
				Primitive.static_box(
					{
						layout: Primitive.Layout.{ dir: Row, align: Stretch },
						paint: Primitive.Paint.{
							border_token: border_tok,
							border_width: Uniform(1.0),
							radius: 4.0,
							clip: Bool.True,
						},
						a11y: Primitive.A11y.{ role: Role(Group) },
						extra_attrs: [Signals.attr("spec-kind", "split-button")],
					},
					[primary_seg, divider, chevron_seg, menu],
				)
			},
		)
		FluentOverlays.hosted_tooltip({ text: props.tooltip }, body)
	}

	## Configuration for [Dashboard.toggle_button].
	ToggleButtonProps(ctx) := {
		checked : Signal(ctx, Bool),
		on_toggle : HandlerOf(ctx, Bool),
		icon : Signal(ctx, IconInternal.CommandIcon) ?? Signals.const(NoIcon),
		emphasis : [Standard, Subtle] ?? Standard,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Stateful Fluent 2 `ToggleButton` exposing `a11y-checked` and Accent fill
	## while checked.
	toggle_button : Signal(ctx, Str), ToggleButtonProps(ctx) -> Elem(ctx)
	toggle_button = |title, props| {
		on_click = props.on_toggle.from_payload_by(
			{ checked: props.checked, enabled: props.enabled }.Signals.Signal,
			|{ checked, enabled }, _| if (enabled) !checked else checked,
		)
		unchecked_fill = match props.emphasis {
			Standard => "@control.default"
			Subtle => "@subtle.transparent"
		}
		unchecked_hover = match props.emphasis {
			Standard => "@control.secondary"
			Subtle => "@subtle.secondary"
		}
		unchecked_pressed = match props.emphasis {
			Standard => "@control.tertiary"
			Subtle => "@subtle.tertiary"
		}
		unchecked_border = match props.emphasis {
			Standard => "@stroke.control.default"
			Subtle => "@subtle.transparent"
		}
		fill_sig = props.checked.map(|c| if (c) "@accent.default" else unchecked_fill)
		hover_sig = props.checked.map(|c| if (c) "@accent.secondary" else unchecked_hover)
		press_sig = props.checked.map(|c| if (c) "@accent.tertiary" else unchecked_pressed)
		border_sig = props.checked.map(|c| if (c) "@stroke.control.on-accent.default" else unchecked_border)
		fg_sig = props.checked.map(|c| if (c) "@text.on-accent" else "@text.primary")

		btn = Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Row,
					align: Center,
					justify: Center,
					gap_token: "@space.gap-sm",
					min_h_token: "@size.control-h",
					pad_token: "@space.pad-y,@space.pad-x",
				},
				paint: Primitive.Paint.{
					focus_border: "@stroke.focus.outer",
					border_width: Uniform(1.0),
					radius: 4.0,
					cursor: Pointer,
				},
				a11y: Primitive.A11y.{ role: Role(Button) },
				input: {
					focusable: FocusableS(props.enabled),
					on_click: OnClick(on_click),
				},
				extra_attrs: [
					Signals.attr("spec-kind", "toggle-button"),
					Signals.attr_s("fill", fill_sig),
					Signals.attr_s("hover-fill", hover_sig),
					Signals.attr_s("pressed-fill", press_sig),
					Signals.attr_s("border-color", border_sig),
					Signals.attr_s("a11y-name", title),
					Signals.attr_s("a11y-checked", props.checked.map(bool_word)),
					Signals.attr_s("a11y-disabled", props.enabled.map(|en| bool_word(!en))),
				],
			},
			[
				command_icon_elem_s(props.icon, 14.0, fg_sig),
				Primitive.static_text(
					title,
					{
						style: Primitive.TextPaint.{
							text_style: "body",
							wrap: NoWrap,
						},
						extra_attrs: [Signals.attr_s("color", fg_sig)],
					},
				),
			],
		)
		FluentOverlays.hosted_tooltip({ text: props.tooltip }, btn)
	}

	# --- CommandBar ---

	## Props for a standard command button inside [Dashboard.command_bar].
	CommandBarCommandProps(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		icon : IconInternal.CommandIcon ?? NoIcon,
		on_press : HandlerOf(ctx, Signals.Click),
		emphasis : SignalsUi.ButtonEmphasis ?? Subtle,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		shortcut : Str ?? "",
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Props for a stateful toggle button inside [Dashboard.command_bar].
	CommandBarToggleProps(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		icon : IconInternal.CommandIcon ?? NoIcon,
		checked : Signal(ctx, Bool),
		on_toggle : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		shortcut : Str ?? "",
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Props for a split button inside [Dashboard.command_bar].
	CommandBarSplitProps(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		icon : IconInternal.CommandIcon ?? NoIcon,
		on_press : HandlerOf(ctx, Signals.Click),
		items : List(FluentOverlays.MenuItem(ctx)),
		emphasis : SignalsUi.ButtonEmphasis ?? Standard,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
	}

	## One item inside [Dashboard.command_bar].
	CommandBarItem(ctx) := [
		Command(CommandBarCommandProps(ctx)),
		Toggle(CommandBarToggleProps(ctx)),
		Split(CommandBarSplitProps(ctx)),
		Separator,
	]

	## Configuration for [Dashboard.command_bar].
	CommandBarProps(ctx) := {
		primary : List(CommandBarItem(ctx)),
		secondary : List(FluentOverlays.MenuItem(ctx)) ?? [],
		max_primary : Signal(ctx, U32) ?? Signals.const(8),
		trailing : Elem(ctx) ?? SignalsUi.empty(),
		label_position : [LabelRight, LabelCollapsed] ?? LabelRight,
		label : Signal(ctx, Str) ?? Signals.const("Commands"),
	}

	## Pure helper removing leading, trailing, and consecutive duplicate
	## `MenuSeparator` entries from a menu item list.
	trim_separators : List(FluentOverlays.MenuItem(ctx)) -> List(FluentOverlays.MenuItem(ctx))
	trim_separators = |items| {
		var $out = List.with_capacity(items.len())
		var $last_was_sep = Bool.True
		for item in items {
			match item {
				MenuSeparator => {
					if !$last_was_sep {
						$out = $out.append(MenuSeparator)
						$last_was_sep = Bool.True
					}
				}
				_ => {
					$out = $out.append(item)
					$last_was_sep = Bool.False
				}
			}
		}
		if $last_was_sep and !$out.is_empty() {
			$out.take_first($out.len() - 1)
		} else {
			$out
		}
	}

	## Fluent 2 `CommandBar` with breakpoint-driven primary command overflow into
	## an automatic `...` menu and a persistent trailing slot.
	command_bar : CommandBarProps(ctx) -> Elem(ctx)
	command_bar = |props| {
		max_case = count_non_separator_commands(props.primary)
		cases = u32_range(0, max_case)
		clamped_max = props.max_primary.map(|limit| if (limit > max_case) max_case else limit)

		primary_zone = Signals.switch(
			clamped_max,
			cases,
			|limit| {
				{ inline_items, overflow_items } = partition_command_bar(props.primary, limit)
				overflow_menu_items = Dashboard.trim_separators(
					if overflow_items.is_empty() {
						props.secondary
					} else if props.secondary.is_empty() {
						overflow_items
					} else {
						overflow_items.append(MenuSeparator).concat(props.secondary)
					},
				)
				inline_views = fresh_map(inline_items, |item| render_command_bar_item(item, props.label_position))
				overflow_btn = if overflow_menu_items.is_empty() {
					[]
				} else {
					[command_bar_overflow_button(overflow_menu_items)]
				}
				Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							align: Center,
							gap_token: "@space.gap-sm",
							wrap: Bool.False,
						},
						extra_attrs: [Signals.attr("spec-kind", "command-bar-primary")],
					},
					inline_views.concat(overflow_btn),
				)
			},
		)

		Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Row,
					align: Center,
					justify: Between,
					gap_token: "@space.gap",
					min_h_token: "@size.toolbar-h",
					w: Pct(100.0),
					pad: Primitive.Edges.{ top: 2.0, right: 6.0, bottom: 2.0, left: 6.0 },
				},
				a11y: Primitive.A11y.{ role: Role(Toolbar), landmark: Bool.True },
				extra_attrs: [
					Signals.attr("spec-kind", "command-bar"),
					Signals.attr_s("a11y-name", props.label),
				],
			},
			[
				primary_zone,
				props.trailing,
			],
		)
	}

	# --- MenuBar ---

	## One top-level dropdown menu inside [Dashboard.menu_bar].
	MenuBarMenu(ctx) := {
		key : Str,
		title : Str,
		mnemonic : [NoMnemonic, Mnemonic(U8)] ?? NoMnemonic,
		items : List(FluentOverlays.MenuItem(ctx)),
	}

	## Configuration for [Dashboard.menu_bar].
	MenuBarProps(ctx) := {
		menus : List(MenuBarMenu(ctx)),
		trailing : Elem(ctx) ?? SignalsUi.empty(),
		label : Signal(ctx, Str) ?? Signals.const("Application menu"),
	}

	## Classic Windows desktop `MenuBar` (`File / Edit / View / Help`) with
	## hot-tracking across top-level headers, keyboard arrow switching, and
	## `MenuBar` UIA landmark role.
	menu_bar : MenuBarProps(ctx) -> Elem(ctx)
	menu_bar = |props| {
		menu_count = props.menus.len()
		headers = Signals.state(
			Closed,
			|open_state| {
				open_sig = open_state.signal()
				close_all = open_state.set_value(|_, _| Closed)
				menu_elems = indexed_map(
					props.menus,
					|idx, menu| {
						is_open = open_sig.map(|st| st == OpenAt(idx))
						on_click = open_state.set_value(|st, _| if (st == OpenAt(idx)) Closed else OpenAt(idx))
						on_hover = open_state.set_value(
							|st, hovered| match st {
								OpenAt(_) if hovered => OpenAt(idx)
								_ => st
							},
						)
						on_key = open_state.set_value(
							|st, ev| match ev {
								Ok(key_ev) if key_ev.key == "ArrowRight" and menu_count > 0 => OpenAt((idx + 1) % menu_count)
								Ok(key_ev) if key_ev.key == "ArrowLeft" and menu_count > 0 => OpenAt(if (idx == 0) menu_count - 1 else idx - 1)
								Ok(key_ev) if key_ev.key == "ArrowDown" or key_ev.key == "Enter" or key_ev.key == " " => OpenAt(idx)
								Ok(key_ev) if key_ev.key == "Escape" => Closed
								_ => st
							},
						)
						Primitive.static_box(
							{
								layout: Primitive.Layout.{ dir: Column, align: Start },
							},
							[
								Primitive.static_box(
									{
										layout: Primitive.Layout.{
											dir: Row,
											align: Center,
											min_h_token: "@size.control-sm-h",
											pad: Primitive.Edges.{ top: 2.0, right: 10.0, bottom: 2.0, left: 10.0 },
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
										},
										a11y: Primitive.A11y.{ role: Role(MenuItem), name: menu.title },
										input: {
											focusable: Focusable,
											on_click: OnClick(on_click),
											on_hover_change: Handle(on_hover),
											on_key_down: Handle(on_key),
										},
										extra_attrs: [
											Signals.attr("spec-kind", "menu-bar-item"),
											Signals.attr_s("a11y-expanded", is_open.map(bool_word)),
										],
									},
									[
										Primitive.static_text_literal(
											menu.title,
											{ style: Primitive.TextPaint.{ text_style: "body", text_tone: "primary", wrap: NoWrap } },
										),
									],
								),
								FluentOverlays.hosted_menu_surface(
									{
										reference: "menubar-${menu.key}",
										open: is_open,
										on_dismiss: close_all,
										label: Signals.const(menu.title),
										placement: BottomStart,
									},
									lift_menu_items(menu.items),
								),
							],
						)
					},
				)
				Primitive.static_box(
					{
						layout: Primitive.Layout.{ dir: Row, align: Center, gap: 2.0 },
					},
					menu_elems,
				)
			},
		)

		Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Row,
					align: Center,
					justify: Between,
					min_h_token: "@size.control-sm-h",
					w: Pct(100.0),
					pad: Primitive.Edges.{ top: 0.0, right: 4.0, bottom: 0.0, left: 4.0 },
				},
				a11y: Primitive.A11y.{ role: Role(MenuBar), landmark: Bool.True },
				extra_attrs: [
					Signals.attr("spec-kind", "menu-bar"),
					Signals.attr_s("a11y-name", props.label),
				],
			},
			[headers, props.trailing],
		)
	}

	# --- CommandPalette ---

	## One executable action searchable inside [Dashboard.command_palette].
	PaletteCommand := {
		key : Str,
		title : Str,
		group : Str ?? "Commands",
		subtitle : Str ?? "",
		shortcut : Str ?? "",
		icon : IconInternal.CommandIcon ?? NoIcon,
		keywords : Str ?? "",
		enabled : Bool ?? Bool.True,
	}.{
		is_eq : PaletteCommand, PaletteCommand -> Bool
		is_eq = |a, b|
			a.key == b.key
				and a.title == b.title
				and a.group == b.group
				and a.subtitle == b.subtitle
				and a.shortcut == b.shortcut
				and IconInternal.command_icon_wire(a.icon) == IconInternal.command_icon_wire(b.icon)
				and a.keywords == b.keywords
				and a.enabled == b.enabled
	}

	## Configuration for [Dashboard.command_palette].
	CommandPaletteProps(ctx) := {
		open : Signal(ctx, Bool),
		on_open_change : HandlerOf(ctx, Bool),
		commands : Signal(ctx, List(PaletteCommand)),
		on_execute : HandlerOf(ctx, Str),
		recent_keys : Signal(ctx, List(Str)) ?? Signals.const([]),
		placeholder : Str ?? "Type a command or search...",
		empty_text : Str ?? "No matching commands",
		shortcut_key : Str ?? "k",
		shortcut_hint : Str ?? "Ctrl+K",
		register_shortcut : Bool ?? Bool.True,
	}

	## Case-insensitive ASCII subsequence fuzzy scorer for [Dashboard.command_palette].
	## Rewards exact prefix matches (`+100`), word-boundary starts (`+40`), and
	## consecutive character runs (`+25`), gently penalizing longer targets.
	fuzzy_score : Str, Str -> [NoMatch, Score(I32)]
	fuzzy_score = |query, target| {
		q_bytes = ascii_lower_bytes(query.trim())
		if q_bytes.is_empty() {
			return Score(0)
		}
		t_bytes = ascii_lower_bytes(target)
		q_len = q_bytes.len()
		t_len = t_bytes.len()
		if q_len > t_len {
			return NoMatch
		}
		var $qi = 0.U64
		var $ti = 0.U64
		var $score = 0.I32
		var $prev_matched = Bool.False
		var $all_prefix = Bool.True
		while $qi < q_len and $ti < t_len {
			qb = q_bytes.get($qi) ?? 0
			tb = t_bytes.get($ti) ?? 0
			if qb == tb {
				$score = $score + 10
				if $ti == 0 {
					$score = $score + 30
				} else {
					prev_b = t_bytes.get($ti - 1) ?? 0
					if is_word_sep(prev_b) {
						$score = $score + 40
					}
				}
				if $prev_matched {
					$score = $score + 25
				}
				if $ti != $qi {
					$all_prefix = Bool.False
				}
				$prev_matched = Bool.True
				$qi = $qi + 1
			} else {
				$prev_matched = Bool.False
				$all_prefix = Bool.False
			}
			$ti = $ti + 1
		}
		if $qi < q_len {
			NoMatch
		} else {
			prefix_bonus = if ($all_prefix) 100.I32 else 0.I32
			len_penalty = t_len.to_i32_wrap()
			Score($score + prefix_bonus - len_penalty)
		}
	}

	## Pure helper filtering and ranking [PaletteCommand] items against `query`
	## and `recent_keys`.
	filter_commands : Str, List(PaletteCommand), List(Str) -> List(PaletteCommand)
	filter_commands = |query, commands, recent_keys| {
		trimmed = query.trim()
		var $scored = List.with_capacity(commands.len())
		var $order = 0.U64
		for cmd in commands {
			if cmd.enabled {
				if trimmed.is_empty() {
					recent_bonus = recent_rank_bonus(cmd.key, recent_keys)
					$scored = $scored.append({ cmd, score: recent_bonus, order: $order })
				} else {
					title_score = Dashboard.fuzzy_score(trimmed, cmd.title)
					meta_text = "${cmd.group} ${cmd.subtitle} ${cmd.keywords}"
					meta_score = Dashboard.fuzzy_score(trimmed, meta_text)
					best = match (title_score, meta_score) {
						(Score(ts), Score(ms)) => Score((ts * 2).max(ms))
						(Score(ts), NoMatch) => Score(ts * 2)
						(NoMatch, Score(ms)) => Score(ms)
						(NoMatch, NoMatch) => NoMatch
					}
					match best {
						Score(s) => {
							$scored = $scored.append({ cmd, score: s + recent_rank_bonus(cmd.key, recent_keys), order: $order })
						}
						NoMatch => {}
					}
				}
			}
			$order = $order + 1
		}
		sorted = $scored.sort_with(
			|a, b|
				if a.score > b.score {
					Before
				} else if a.score < b.score {
					After
				} else if a.order < b.order {
					Before
				} else if a.order > b.order {
					After
				} else {
					Same
				},
		)
		fresh_map(sorted, |entry| entry.cmd)
	}

	## True when `key_ev` matches `Ctrl+<shortcut_key>` (case-insensitive ASCII,
	## without Alt or Meta).
	is_palette_shortcut_key : Str, Primitive.KeyEvent -> Bool
	is_palette_shortcut_key = |shortcut_key, key_ev|
		!shortcut_key.is_empty()
			and ascii_lower_bytes(key_ev.key) == ascii_lower_bytes(shortcut_key)
			and key_ev.mods.ctrl
			and !key_ev.mods.alt
			and !key_ev.mods.meta

	## Close on the configured shortcut, Enter with a result or Escape
	## with an empty query. An empty shortcut disables the chord.
	palette_key_closes : Primitive.KeyEvent, { shortcut : Str, query : Str, count : U64 } -> Bool
	palette_key_closes = |key_ev, { shortcut, query, count }|
		Dashboard.is_palette_shortcut_key(shortcut, key_ev)
			or (key_ev.key == "Enter" and count > 0)
			or (key_ev.key == "Escape" and query.is_empty())

	## Modal fuzzy-search command palette toggled by `Ctrl+<shortcut_key>`
	## (default `Ctrl+K`, when `register_shortcut` is `True`), with keyboard
	## result navigation and live screen-reader result-count announcements
	## (`a11y-announce`).
	command_palette : CommandPaletteProps(ctx) -> Elem(ctx)
		where [ctx.outside_rows : () -> Signals.OutsideRows(ctx)]
	command_palette = |props| {
		shortcut_hook = if props.register_shortcut {
			toggle_chord = Signals.Chord.plain(props.shortcut_key).with_ctrl()
			on_doc_key = props.on_open_change.from_payload_by(props.open, |is_open, _| !is_open)
			Primitive.static_box(
				{
					layout: Primitive.Layout.{ pos: Absolute, w: Px(0.0), h: Px(0.0), shrink: 0.0 },
					extra_attrs: [
						Signals.attr("spec-kind", "command-palette-shortcut"),
						Signals.on_document_key(
							{ keymap: Signals.const(Signals.Keymap.prevent([toggle_chord])) },
							on_doc_key,
						),
					],
				},
				[],
			)
		} else {
			SignalsUi.empty()
		}

		palette_body = Signals.state(
			{ query: "", active: 0.U64 },
			|local| {
				open_l = props.open.lift()
				commands_l = props.commands.lift()
				recents_l = props.recent_keys.lift()
				on_open_l = props.on_open_change.lift()
				on_exec_l = props.on_execute.lift()
				local_sig = local.signal()
				query_sig = local_sig.map(|s| s.query)
				active_sig = local_sig.map(|s| s.active)

				filtered_sig = { query: query_sig, commands: commands_l, recents: recents_l }.Signals.Signal.map(
					|{ query, commands, recents }| Dashboard.filter_commands(query, commands, recents),
				)
				count_sig = filtered_sig.map(|list| list.len())

				announcement_sig = { is_open: open_l, count: count_sig, query: query_sig }.Signals.Signal.map(
					|{ is_open, count, query }| {
						text = if !is_open {
							""
						} else if count == 0 {
							props.empty_text
						} else if count == 1 {
							"1 command available"
						} else if query.trim().is_empty() {
							"${count.to_str()} commands available"
						} else {
							"${count.to_str()} matching commands"
						}
						FluentLayout.AnnouncementInput.{
							text,
							politeness: Polite,
							kind: Other,
							activity: "command-palette",
						}
					},
				)

				on_input = local.set_value(|_, text| { query: text, active: 0 })
				on_close = local.set_value(|_, _| { query: "", active: 0 })
					.also(on_open_l.from_payload_by(Signals.const({}), |_, _| Bool.False))

				on_key_local = local.set_value_by(
					{ count: count_sig, is_open: open_l }.Signals.Signal,
					|s, { count, is_open }, ev| match ev {
						Ok(key_ev) if props.register_shortcut and Dashboard.is_palette_shortcut_key(props.shortcut_key, key_ev) => { query: "", active: 0 }
						Ok(key_ev) if key_ev.key == "ArrowDown" and count > 0 => { ..s, active: (s.active + 1) % count }
						Ok(key_ev) if key_ev.key == "ArrowUp" and count > 0 => { ..s, active: if (s.active == 0) count - 1 else s.active - 1 }
						Ok(key_ev) if key_ev.key == "Escape" and !s.query.is_empty() => { query: "", active: 0 }
						Ok(key_ev) if key_ev.key == "Enter" and (!is_open or count > 0) => { query: "", active: 0 }
						_ => s
					},
				)
				on_key_exec = on_exec_l.from_payload_by(
					{ filtered: filtered_sig, active: active_sig }.Signals.Signal,
					|{ filtered, active }, ev| match ev {
						Ok(key_ev) if key_ev.key == "Enter" =>
							match filtered.get(active) {
								Ok(cmd) => cmd.key
								Err(_) => ""
							}
						_ => ""
					},
				)
				on_key_close = on_open_l.from_payload_by(
					{ query: query_sig, count: count_sig }.Signals.Signal,
					|{ query, count }, ev| match ev {
						Ok(key_ev) if Dashboard.palette_key_closes(key_ev, { shortcut: if (props.register_shortcut) props.shortcut_key else "", query, count }) => Bool.False
						_ => Bool.True
					},
				)
				on_palette_key = local.set_value(
					|s, ev| match ev {
						Ok(key_ev) if props.register_shortcut and Dashboard.is_palette_shortcut_key(props.shortcut_key, key_ev) => { query: "", active: 0 }
						_ => s
					},
				).also(
					on_open_l.from_payload_by(
						Signals.const({}),
						|_, ev| match ev {
							Ok(key_ev) if props.register_shortcut and Dashboard.is_palette_shortcut_key(props.shortcut_key, key_ev) => Bool.False
							_ => Bool.True
						},
					),
				)

				search_row = Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							align: Center,
							gap_token: "@space.gap",
							pad: Primitive.Edges.{ top: 4.0, right: 8.0, bottom: 8.0, left: 8.0 },
							w: Pct(100.0),
						},
						paint: Primitive.Paint.{
							border_token: "@stroke.divider",
							border_width: PerEdge(Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 1.0, left: 0.0 }),
						},
					},
					[
						glyph_elem(Search, 16.0, "@text.secondary"),
						Primitive.static_text_edit({
							value: query_sig,
							placeholder: props.placeholder,
							reference: "dashboard-command-palette-input",
							layout: Primitive.Layout.{
								grow: 1.0,
								min_w: Px(0.0),
								min_h_token: "@size.control-h",
								pad: Primitive.Edges.{ top: 5.0, right: 6.0, bottom: 6.0, left: 2.0 },
							},
							style: {
								color_token: "@text.primary",
								placeholder_color_token: "@field.placeholder",
								selection_color_token: "@field.selection",
								caret_color_token: "@field.caret",
							},
							a11y: Primitive.A11y.{ role: Role(TextInput), name: "Command palette search" },
							on_input,
							on_key_down: Handle(on_key_close.also(on_key_exec).also(on_key_local)),
							extra_attrs: [Signals.attr("spec-kind", "text-field")],
						}),
						keycap_pill("Esc"),
					],
				)

				indexed_results = filtered_sig.map(
					|list| indexed_map(list, |idx, cmd| { idx, cmd }),
				)

				results_list = Signals.when(
					count_sig.map(|c| c == 0),
					|| Primitive.static_box(
						{
							layout: Primitive.Layout.{ dir: Column, align: Center, justify: Center, pad: Primitive.edges_all(24.0), w: Pct(100.0) },
						},
						[
							Primitive.static_text_literal(
								props.empty_text,
								{ style: Primitive.TextPaint.{ text_style: "body", text_tone: "secondary" } },
							),
						],
					),
					|| Primitive.static_scroll(
						{
							axis: Y,
							layout: Primitive.Layout.{ dir: Column, align: Stretch, max_h: Px(380.0), w: Pct(100.0), gap: 2.0 },
							a11y: Primitive.A11y.{ role: Role(ListBox), name: "Command results" },
						},
						[
							Signals.each(
								indexed_results.map(|items| Signals.Rows.distinct(items, |row| row.cmd.key)),
								|row| {
									it = row.item()
									is_active = { active: active_sig.lift_row(), it }.Signals.Signal.map(|{ active, it: r }| r.idx == active)
									on_pick = on_exec_l.lift_row()
										.from_payload_by(it, |r, _| r.cmd.key)
										.also(on_close.lift_row().from_payload_by(Signals.const({}), |_, _| {}))
									Primitive.static_box(
										{
											layout: Primitive.Layout.{
												dir: Row,
												align: Center,
												justify: Between,
												gap_token: "@space.gap",
												min_h_token: "@size.row-h",
												pad_token: "@space.pad-y,@space.pad-x",
												w: Pct(100.0),
											},
											paint: Primitive.Paint.{
												hover_fill: "@menu.item.hover",
												pressed_fill: "@menu.item.pressed",
												border_token: "@subtle.transparent",
												focus_border: "@stroke.focus.outer",
												border_width: Uniform(1.0),
												radius: 4.0,
												cursor: Pointer,
											},
											a11y: Primitive.A11y.{ role: Role(ListBoxOption) },
											input: {
												focusable: Focusable,
												on_click: OnClick(on_pick),
											},
											extra_attrs: [
												Signals.attr("spec-kind", "command-palette-item"),
												Signals.attr_s("fill", is_active.map(|a| if (a) "@menu.item.hover" else "@subtle.transparent")),
												Signals.attr_s("a11y-selected", is_active.map(bool_word)),
												Signals.attr_s("a11y-name", it.map(|r| r.cmd.title)),
											],
										},
										[
											Primitive.static_box(
												{
													layout: Primitive.Layout.{ dir: Column, align: Start, grow: 1.0, min_w: Px(0.0) },
												},
												[
													Primitive.static_text(
														it.map(|r| r.cmd.title),
														{
															style: Primitive.TextPaint.{ text_style: "body", text_tone: "primary", wrap: Ellipsis },
															extra_attrs: [Signals.attr("spec-kind", "text")],
														},
													),
													Signals.when(
														it.map(|r| !r.cmd.subtitle.is_empty()),
														|| Primitive.static_text(
															it.map(|r| r.cmd.subtitle),
															{ style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary", wrap: Ellipsis } },
														),
														|| SignalsUi.empty(),
													),
												],
											),
											Primitive.static_box(
												{ layout: Primitive.Layout.{ dir: Row, align: Center, gap: 6.0, shrink: 0.0 } },
												[
													Primitive.static_text(
														it.map(|r| r.cmd.group),
														{ style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary", wrap: NoWrap } },
													),
													Signals.when(
														it.map(|r| !r.cmd.shortcut.is_empty()),
														|| Primitive.static_box(
															{
																layout: Primitive.Layout.{
																	pad: Primitive.Edges.{ top: 1.0, right: 6.0, bottom: 1.0, left: 6.0 },
																},
																paint: Primitive.Paint.{
																	fill_token: "@control.alt.secondary",
																	border_token: "@stroke.control.default",
																	border_width: Uniform(1.0),
																	radius: 4.0,
																},
															},
															[
																Primitive.static_text(
																	it.map(|r| r.cmd.shortcut),
																	{ style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary", wrap: NoWrap } },
																),
															],
														),
														|| SignalsUi.empty(),
													),
												],
											),
										],
									)
								},
							),
						],
					),
				)

				footer_hint = Primitive.static_text_literal(
					"Up/Down Navigate · Enter Run · Esc Close",
					{ style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary" } },
				)

				FluentOverlays.hosted_dialog(
					{
						title: Signals.const("Command Palette"),
						open: open_l,
						on_close_request: on_close,
						footer: Footer(footer_hint),
						size: Custom(600),
						dismiss_on_outside: Bool.True,
						initial_focus: "dashboard-command-palette-input",
					},
					Primitive.static_box(
						{
							layout: Primitive.Layout.{ dir: Column, align: Stretch, gap: 6.0, w: Pct(100.0) },
							input: { on_key_down: Handle(on_palette_key) },
							extra_attrs: [Signals.attr("spec-kind", "command-palette")],
						},
						[
							search_row,
							results_list,
							FluentLayout.hosted_announce_tracked(announcement_sig),
						],
					),
				)
			},
		)

		Primitive.static_box(
			{ layout: Primitive.Layout.{ pos: Absolute, w: Px(0.0), h: Px(0.0), shrink: 0.0 } },
			[shortcut_hook, palette_body],
		)
	}

	# =========================================================================
	# Surfaces & Feedback
	# =========================================================================

	## Edge where a [Dashboard.drawer] docks.
	DrawerSide : [Start, End]

	## Whether [Dashboard.drawer] participates in flex layout (`Inline`) or
	## slides over content on a smoke backdrop (`Overlay`).
	DrawerMode : [Inline, Overlay]

	## Width preset for [Dashboard.drawer].
	DrawerSize : [Narrow, Standard, Wide, Custom(U32)]

	## Configuration for [Dashboard.drawer].
	DrawerProps(ctx) := {
		open : Signal(ctx, Bool),
		on_close : HandlerOf(ctx, {}),
		title : Signal(ctx, Str),
		subtitle : Signal(ctx, Str) ?? Signals.const(""),
		side : DrawerSide ?? End,
		mode : DrawerMode ?? Overlay,
		size : DrawerSize ?? Standard,
		dismiss_on_outside : Bool ?? Bool.True,
		header_actions : Elem(ctx) ?? SignalsUi.empty(),
		footer : [NoFooter, Footer(Elem(ctx))] ?? NoFooter,
	}

	## Resolve a [DrawerSize] to DIPs: `Narrow` (`320`), `Standard` (`420`),
	## `Wide` (`560`), or `Custom(w)` clamped to `260..=900`.
	drawer_width_dip : DrawerSize -> U32
	drawer_width_dip = |size| match size {
		Narrow => 320
		Standard => 420
		Wide => 560
		Custom(w) => w.max(260).min(900)
	}

	## Slide-over (`Overlay`) or flex (`Inline`) inspector/filter `Drawer` docked
	## to `Start` or `End`. Closes on `Escape` and, in `Overlay` mode when
	## `dismiss_on_outside` is `True`, on backdrop click.
	drawer : DrawerProps(ctx), Elem(ctx) -> Elem(ctx)
	drawer = |props, body| {
		width = Dashboard.drawer_width_dip(props.size).to_f32()
		on_key_close = props.on_close.from_payload_by(
			Signals.const({}),
			|_, ev| match ev {
				Ok(key_ev) if key_ev.key == "Escape" => {}
				_ => {}
			},
		)
		close_click = props.on_close.from_payload_by(Signals.const({}), |_, _| {})
		border_edges = match props.side {
			Start => Primitive.Edges.{ top: 0.0, right: 1.0, bottom: 0.0, left: 0.0 }
			End => Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 0.0, left: 1.0 }
		}
		header = Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Row,
					align: Start,
					justify: Between,
					gap: 8.0,
					pad_token: "@space.card-pad",
					shrink: 0.0,
				},
				paint: Primitive.Paint.{
					border_token: "@stroke.divider",
					border_width: PerEdge(Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 1.0, left: 0.0 }),
				},
			},
			[
				Primitive.static_box(
					{
						layout: Primitive.Layout.{ dir: Column, align: Start, gap: 2.0, grow: 1.0, min_w: Px(0.0) },
					},
					[
						Primitive.static_text(
							props.title,
							{ style: Primitive.TextPaint.{ text_style: "subtitle", text_tone: "primary", wrap: Wrap } },
						),
						Signals.when(
							props.subtitle.map(|s| !s.is_empty()),
							|| Primitive.static_text(
								props.subtitle,
								{ style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary", wrap: Wrap } },
							),
							|| SignalsUi.empty(),
						),
					],
				),
				Primitive.static_box(
					{ layout: Primitive.Layout.{ dir: Row, align: Center, gap: 4.0, shrink: 0.0 } },
					[
						props.header_actions,
						icon_close_button("Close drawer", close_click),
					],
				),
			],
		)
		footer_elem = match props.footer {
			NoFooter => SignalsUi.empty()
			Footer(foot) => Primitive.static_box(
				{
					layout: Primitive.Layout.{
						dir: Row,
						align: Center,
						justify: End,
						gap: 8.0,
						pad_token: "@space.card-pad",
						shrink: 0.0,
					},
					paint: Primitive.Paint.{
						fill_token: "@dialog.footer",
						border_token: "@dialog.separator",
						border_width: PerEdge(Primitive.Edges.{ top: 1.0, right: 0.0, bottom: 0.0, left: 0.0 }),
					},
				},
				[foot],
			)
		}
		panel_role = match props.mode {
			Overlay => Dialog
			Inline => Region
		}
		panel = Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Column,
					align: Stretch,
					w: Px(width),
					h: Pct(100.0),
					min_h: Px(0.0),
					shrink: 0.0,
				},
				paint: Primitive.Paint.{
					fill_token: if (props.mode == Overlay) "@dialog.fill" else "@card.default",
					border_token: "@stroke.surface",
					border_width: PerEdge(border_edges),
				},
				a11y: Primitive.A11y.{ role: Role(panel_role), landmark: Bool.True },
				input: {
					on_key_down: Handle(on_key_close),
				},
				extra_attrs: [
					Signals.attr("spec-kind", "drawer"),
					Signals.attr_s("a11y-name", props.title),
				],
			},
			[
				header,
				Primitive.static_scroll(
					{
						axis: Y,
						layout: Primitive.Layout.{
							dir: Column,
							align: Stretch,
							grow: 1.0,
							min_h: Px(0.0),
							pad_token: "@space.card-pad",
						},
					},
					[body],
				),
				footer_elem,
			],
		)
		Signals.when(
			props.open,
			|| match props.mode {
				Inline => panel
				Overlay => {
					backdrop_input = if props.dismiss_on_outside {
						Primitive.StaticInput.{ on_click: OnClick(close_click) }
					} else {
						Primitive.StaticInput.{}
					}
					backdrop = Primitive.static_box(
						{
							layout: Primitive.Layout.{ grow: 1.0, h: Pct(100.0) },
							paint: Primitive.Paint.{ fill_token: "@smoke" },
							input: backdrop_input,
							extra_attrs: [Signals.attr("spec-kind", "drawer-backdrop")],
						},
						[],
					)
					row_children = match props.side {
						Start => [panel, backdrop]
						End => [backdrop, panel]
					}
					Primitive.static_box(
						{
							layout: Primitive.Layout.{
								dir: Row,
								align: Stretch,
								pos: Absolute,
								inset: Primitive.Insets.{ top: Px(0.0), right: Px(0.0), bottom: Px(0.0), left: Px(0.0) },
							},
							extra_attrs: [Signals.attr("spec-kind", "drawer-overlay")],
						},
						row_children,
					)
				}
			},
			|| SignalsUi.empty(),
		)
	}

	# --- ToastStack & ToastQueue ---

	## Monotonic identifier assigned to each toast pushed into a [ToastQueue].
	ToastId : U64

	## Semantic severity of an in-app toast notification.
	ToastSeverity : [Info, Success, Warning, Critical]

	## Auto-dismiss policy of a toast notification.
	ToastDuration : [Auto, DurationMs(U32), Sticky]

	## Corner or edge anchor of [Dashboard.toast_stack].
	ToastAnchor : [BottomEnd, TopEnd, TopCenter, BottomCenter]

	## Optional inline action button displayed inside a toast card.
	ToastAction := {
		key : Str,
		label : Str,
	}.{
		is_eq : _
	}

	## Parameters for pushing a new toast onto a [ToastQueue].
	ToastInput := {
		title : Str,
		message : Str ?? "",
		severity : ToastSeverity ?? Info,
		duration : ToastDuration ?? Auto,
		action : [NoAction, Action(ToastAction)] ?? NoAction,
		assertive : Bool ?? Bool.False,
	}.{
		is_eq : _
	}

	## Immutable snapshot of one visible toast in a [ToastQueue].
	ToastItem := {
		id : ToastId,
		title : Str,
		message : Str,
		severity : ToastSeverity,
		action : [NoAction, Action(ToastAction)],
		duration_ms : [Sticky, Timed(U32)],
		paused : Bool,
		assertive : Bool,
	}.{
		is_eq : _
	}

	## Configuration for [ToastQueue.empty].
	ToastQueueConfig := {
		max_visible : U32 ?? 3,
		max_queued : U32 ?? 20,
	}

	## Limit the number of visible cards and promote queued cards in order.
	## Mount [Dashboard.auto_dismiss_toasts] to time visible cards.
	ToastQueue :: {
		next_id : ToastId,
		max_visible : U32,
		max_queued : U32,
		visible : List(ToastItem),
		backlog : List(ToastItem),
	}.{
		is_eq : ToastQueue, ToastQueue -> Bool
		is_eq = |a, b|
			a.next_id == b.next_id
				and a.max_visible == b.max_visible
				and a.max_queued == b.max_queued
				and a.visible == b.visible
				and a.backlog == b.backlog

		## Create an empty toast queue with configurable stacking caps.
		empty : ToastQueueConfig -> ToastQueue
		empty = |cfg| ToastQueue.{
			next_id: 1,
			max_visible: cfg.max_visible.max(1),
			max_queued: cfg.max_queued.max(1),
			visible: [],
			backlog: [],
		}

		## Push a toast onto the queue, returning the updated queue and assigned [ToastId].
		push : ToastQueue, ToastInput -> (ToastQueue, ToastId)
		push = |queue, input| {
			id = queue.next_id
			item = ToastItem.{
				id,
				title: input.title,
				message: input.message,
				severity: input.severity,
				action: input.action,
				duration_ms: toast_duration(input.severity, input.duration),
				paused: Bool.False,
				assertive: input.assertive or input.severity == Critical,
			}
			if queue.visible.len() < queue.max_visible.to_u64() {
				(
					ToastQueue.{
						next_id: id + 1,
						max_visible: queue.max_visible,
						max_queued: queue.max_queued,
						visible: queue.visible.append(item),
						backlog: queue.backlog,
					},
					id,
				)
			} else {
				appended = queue.backlog.append(item)
				trimmed = if appended.len() > queue.max_queued.to_u64() {
					evict_oldest_non_critical(appended)
				} else {
					appended
				}
				(
					ToastQueue.{
						next_id: id + 1,
						max_visible: queue.max_visible,
						max_queued: queue.max_queued,
						visible: queue.visible,
						backlog: trimmed,
					},
					id,
				)
			}
		}

		## Dismiss a toast by id and promote the next queued toast if a slot opens.
		dismiss : ToastQueue, ToastId -> ToastQueue
		dismiss = |queue, id| remove_toasts(queue, |item| item.id == id)

		## Retire every visible and pending card for an action, for example
		## when a new edit replaces the only available Undo operation.
		dismiss_action : ToastQueue, Str -> ToastQueue
		dismiss_action = |queue, key| remove_toasts(
			queue,
			|item| match item.action {
				Action(act) => act.key == key
				NoAction => Bool.False
			},
		)

		## Dismiss every visible and queued toast.
		dismiss_all : ToastQueue -> ToastQueue
		dismiss_all = |queue| ToastQueue.{
			next_id: queue.next_id,
			max_visible: queue.max_visible,
			max_queued: queue.max_queued,
			visible: [],
			backlog: [],
		}

		## Suspend or resume a card's timer when the pointer enters or leaves.
		set_paused : ToastQueue, { id : ToastId, paused : Bool } -> ToastQueue
		set_paused = |queue, { id, paused }| {
			items = fresh_map(queue.visible, |item| if (item.id == id) ToastItem.{ id, title: item.title, message: item.message, severity: item.severity, action: item.action, duration_ms: item.duration_ms, paused, assertive: item.assertive } else item)
			ToastQueue.{ next_id: queue.next_id, max_visible: queue.max_visible, max_queued: queue.max_queued, visible: items, backlog: queue.backlog }
		}

		## Currently visible toasts in display order.
		visible_items : ToastQueue -> List(ToastItem)
		visible_items = |queue| queue.visible

		## Total count of visible and queued toasts.
		len : ToastQueue -> U64
		len = |queue| queue.visible.len() + queue.backlog.len()
	}

	## Configuration for [Dashboard.toast_stack].
	ToastStackProps(ctx) := {
		queue : Signal(ctx, ToastQueue),
		on_queue_change : HandlerOf(ctx, ToastQueue),
		on_action : HandlerOf(ctx, { id : ToastId, action_key : Str }),
		anchor : ToastAnchor ?? BottomEnd,
	}

	## Passive click-through toast stack whose empty backdrop ignores pointer
	## hits while individual toast cards stay interactive. Supports hover
	## pause/resume and automatic screen-reader live announcements
	## (`a11y-announce`). Mount inside
	## `SignalsUi.window({ toast_layer: ToastLayer(Dashboard.toast_stack(...)) }, content)`.
	toast_stack : ToastStackProps(ctx) -> Elem(ctx)
	toast_stack = |props| {
		(align_x, justify_y) = match props.anchor {
			BottomEnd => (End, End)
			TopEnd => (End, Start)
			TopCenter => (Center, Start)
			BottomCenter => (Center, End)
		}
		visible_sig = props.queue.map(|q| q.visible_items())
		announcement_sig = visible_sig.map(latest_toast_announcement)

		toast_card = |row| {
			item_sig = row.item()
			on_dismiss = props.on_queue_change.lift_row().from_payload_by(
				{ q: props.queue.lift_row(), item: item_sig }.Signals.Signal,
				|{ q, item }, _| q.dismiss(item.id),
			)
			on_hover = props.on_queue_change.lift_row().from_payload_by(
				{ q: props.queue.lift_row(), item: item_sig }.Signals.Signal,
				|{ q, item }, hovered| q.set_paused({ id: item.id, paused: hovered }),
			)
			on_act = props.on_action.lift_row().from_payload_by(
				item_sig,
				|item, _| match item.action {
					Action(act) => { id: item.id, action_key: act.key }
					NoAction => { id: item.id, action_key: "" }
				},
			)
			sev_sig = item_sig.map(|i| i.severity)
			has_msg = item_sig.map(|i| !i.message.is_empty())
			has_act = item_sig.map(|i| i.action != NoAction)
			act_label = item_sig.map(
				|i| match i.action {
					Action(act) => act.label
					NoAction => ""
				},
			)

			Primitive.static_box(
				{
					layout: Primitive.Layout.{
						dir: Row,
						align: Start,
						gap: 10.0,
						min_w: Px(300.0),
						max_w: Px(380.0),
						pad: Primitive.Edges.{ top: 12.0, right: 12.0, bottom: 12.0, left: 10.0 },
					},
					paint: Primitive.Paint.{
						fill_token: "@card.elevated",
						border_token: "@stroke.surface.flyout",
						border_width: Uniform(1.0),
						radius: 8.0,
					},
					a11y: Primitive.A11y.{ role: Role(Region) },
					input: {
						pick: Pick(PickBounds),
						on_hover_change: Handle(on_hover),
					},
					extra_attrs: [
						Signals.attr("spec-kind", "toast-card"),
						Signals.attr_s("a11y-name", item_sig.map(|i| i.title)),
					],
				},
				[
					Primitive.static_box(
						{
							layout: Primitive.Layout.{
								dir: Row,
								align: Center,
								justify: Center,
								w: Px(20.0),
								h: Px(20.0),
								shrink: 0.0,
							},
							paint: Primitive.Paint.{ radius: 10.0 },
							extra_attrs: [Signals.attr_s("fill", sev_sig.map(toast_icon_bg_token))],
						},
						[
							Primitive.static_text(
								sev_sig.map(toast_glyph_text),
								{
									style: Primitive.TextPaint.{
										font_family: "Segoe Fluent Icons",
										font_size: 11.0,
										align: Center,
										wrap: NoWrap,
									},
									extra_attrs: [Signals.attr_s("color", sev_sig.map(toast_icon_fg_token))],
								},
							),
						],
					),
					Primitive.static_box(
						{
							layout: Primitive.Layout.{ dir: Column, align: Stretch, gap: 4.0, grow: 1.0, min_w: Px(0.0) },
						},
						[
							Primitive.static_text(
								item_sig.map(|i| i.title),
								{
									style: Primitive.TextPaint.{ text_style: "body-strong", text_tone: "primary", wrap: Wrap },
									extra_attrs: [Signals.attr("spec-kind", "text")],
								},
							),
							Signals.when(
								has_msg,
								|| Primitive.static_text(
									item_sig.map(|i| i.message),
									{ style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary", wrap: Wrap } },
								),
								|| SignalsUi.empty(),
							),
							Signals.when(
								has_act,
								|| Primitive.static_box(
									{ layout: Primitive.Layout.{ dir: Row, align: Center, pad: Primitive.Edges.{ top: 4.0, right: 0.0, bottom: 0.0, left: 0.0 } } },
									[
										SignalsUi.button(act_label, { on_press: on_act, emphasis: Subtle }),
									],
								),
								|| SignalsUi.empty(),
							),
						],
					),
					icon_close_button("Dismiss notification", on_dismiss),
				],
			)
		}

		Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Column,
					align: align_x,
					justify: justify_y,
					gap: 8.0,
					w: Pct(100.0),
					h: Pct(100.0),
					pad: Primitive.edges_all(16.0),
				},
				input: { pick: Pick(NotPickable) },
				a11y: Primitive.A11y.{ role: Role(Status), live: Polite, name: "Notifications", landmark: Bool.True },
				extra_attrs: [Signals.attr("spec-kind", "toast-stack")],
			},
			[
				FluentLayout.hosted_announce_tracked(announcement_sig),
				Signals.each(visible_sig.map(|items| Signals.Rows.distinct(items, |t| t.id.to_str())), toast_card),
			],
		)
	}

	## Mount once beside the stack. Each timed card starts when it becomes
	## visible. Hovering pauses its clock and leaving gives at least 1200 ms.
	## Dismissal cancels that card's timer. Sticky cards start no timer.
	auto_dismiss_toasts : Signals.Cell(st, ToastQueue) -> Elem(ctx)
		where [ctx.store : () -> Signals.Reach(ctx, st)]
	auto_dismiss_toasts = |queue| {
		timed = queue.signal().map(
			|q| Signals.Rows.distinct(
				q.visible_items().keep_oks(
					|item| match item.duration_ms {
						Sticky => Err(Sticky)
						Timed(ms) => Ok({ id: item.id, ms, paused: item.paused })
					},
				),
				|t| t.id.to_str(),
			),
		)
		Signals.each(
			timed,
			|row| Primitive.static_box(
				{ layout: Primitive.Layout.{ pos: Absolute, w: Px(0.0), h: Px(0.0) } },
				[
					Signals.state(
						fresh_clock,
						|clock| {
							card = row.item().lift()
							sample = Signals.watch_latest(
								card,
								|_| [System.monotonic({})],
								clock.on_result(
									|prior, item, sample_result| match sample_result {
										Ok(now) => sample_clock(prior, { now, paused: item.paused, ms: item.ms })
										Err(_) => prior
									},
								),
							)
							alarm = Signals.watch_latest(
								{ item: card, clock: clock.signal() }.Signals.Signal.map(
									|{ item, clock: state }|
										if item.paused {
											NoTimer
										} else {
											ms = match state {
												Fresh => item.ms
												Running(_, left) | Paused(left) => left
											}
											AfterMs({ id: item.id, ms })
										},
								),
								|delay| match delay {
									NoTimer => []
									AfterMs({ ms, .. }) => [Clock.timer(ms)]
								},
								Signals.react(
									|delay, result| match (delay, result) {
										(AfterMs({ id, .. }), Ok(_)) => [queue.update(|q| q.dismiss(id))]
										_ => []
									},
								),
							)
							Primitive.static_box({}, [sample, alarm])
						},
					),
				],
			),
		)
	}

	# --- Skeleton ---

	## Geometry-preserving placeholder shape for [Dashboard.skeleton].
	SkeletonShape : [
		TextLine({ width : SignalsUi.SizeSpec }),
		TextBlock({ lines : U32, last_line_pct : U32 }),
		Rect({ width : SignalsUi.SizeSpec, height : U32, radius : U32 }),
		Circle({ diameter : U32 }),
		KpiCardPlaceholder,
		TableRowsPlaceholder({ rows : U32 }),
	]

	## Configuration for [Dashboard.skeleton].
	SkeletonProps := {
		shape : SkeletonShape,
		animated : Bool ?? Bool.True,
		label : Str ?? "Loading content",
	}

	## Geometry-preserving Fluent 2 loading placeholder that honors system
	## Reduced Motion and exposes a single `Status` live-region wrapper.
	skeleton : SkeletonProps -> Elem(ctx)
	skeleton = |props| {
		transitions = if props.animated {
			[Primitive.Transition.{ prop: "opacity", duration_ms: 1200, ease: EaseInOut, repeat: Loop }]
		} else {
			[]
		}
		plate = |w, h, r| Primitive.static_box(
			{
				layout: Primitive.Layout.{ w, h, shrink: 0.0 },
				paint: Primitive.Paint.{
					fill_token: "@control.alt.tertiary",
					radius: r,
					opacity: if (props.animated) 0.55 else 0.75,
					transitions,
				},
				a11y: Primitive.A11y.{ hidden: Bool.True },
				extra_attrs: [Signals.attr("spec-kind", "skeleton-shape")],
			},
			[],
		)
		content = match props.shape {
			TextLine({ width }) => [plate(size_spec_dim(width), Px(14.0), 4.0)]
			TextBlock({ lines, last_line_pct }) => {
				n = lines.max(1).min(12)
				pct = last_line_pct.max(20).min(100).to_f32()
				var $rows = List.with_capacity(n.to_u64())
				var $i = 0.U32
				while $i < n {
					w = if ($i + 1 == n) Pct(pct) else Pct(100.0)
					$rows = $rows.append(plate(w, Px(14.0), 4.0))
					$i = $i + 1
				}
				$rows
			}
			Rect({ width, height, radius }) => [plate(size_spec_dim(width), Px(height.to_f32()), radius.to_f32())]
			Circle({ diameter }) => {
				d = diameter.max(8).to_f32()
				[plate(Px(d), Px(d), d / 2.0)]
			}
			KpiCardPlaceholder => [
				Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Column,
							align: Stretch,
							gap_token: "@space.gap",
							pad_token: "@space.card-pad",
							w: Pct(100.0),
						},
						paint: Primitive.Paint.{
							fill_token: "@card.default",
							border_token: "@stroke.card.default",
							border_width: Uniform(1.0),
							radius: 8.0,
						},
					},
					[
						plate(Pct(45.0), Px(12.0), 4.0),
						plate(Pct(65.0), Px(28.0), 6.0),
						plate(Pct(35.0), Px(14.0), 4.0),
					],
				),
			]
			TableRowsPlaceholder({ rows }) => {
				n = rows.max(1).min(20)
				var $items = List.with_capacity(n.to_u64())
				var $i = 0.U32
				while $i < n {
					$items = $items.append(
						Primitive.static_box(
							{
								layout: Primitive.Layout.{
									dir: Row,
									align: Center,
									gap_token: "@space.gap",
									min_h_token: "@size.row-h",
									w: Pct(100.0),
								},
							},
							[
								plate(Pct(28.0), Px(14.0), 4.0),
								plate(Pct(44.0), Px(14.0), 4.0),
								plate(Pct(20.0), Px(14.0), 4.0),
							],
						),
					)
					$i = $i + 1
				}
				$items
			}
		}
		Primitive.static_box(
			{
				layout: Primitive.Layout.{ dir: Column, align: Stretch, gap: 8.0, w: Pct(100.0) },
				a11y: Primitive.A11y.{ role: Role(Status), live: Polite, name: props.label },
				extra_attrs: [Signals.attr("spec-kind", "skeleton")],
			},
			content,
		)
	}

	# --- EmptyState ---

	## Configuration for [Dashboard.empty_state].
	EmptyStateProps(ctx) := {
		icon : IconInternal.Glyph ?? Search,
		title : Signal(ctx, Str),
		description : Signal(ctx, Str) ?? Signals.const(""),
		size : [Compact, Standard] ?? Standard,
		primary_action : Elem(ctx) ?? SignalsUi.empty(),
		secondary_action : Elem(ctx) ?? SignalsUi.empty(),
	}

	## Centered zero-data / empty-filter recovery surface.
	empty_state : EmptyStateProps(ctx) -> Elem(ctx)
	empty_state = |props| {
		(pad_dip, well_dip, glyph_dip, title_style) = match props.size {
			Compact => (16.0, 48.0, 22.0, "heading")
			Standard => (32.0, 72.0, 32.0, "subtitle")
		}
		Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Column,
					align: Center,
					justify: Center,
					gap: 10.0,
					pad: Primitive.edges_all(pad_dip),
					w: Pct(100.0),
				},
				a11y: Primitive.A11y.{ role: Role(Region) },
				extra_attrs: [
					Signals.attr("spec-kind", "empty-state"),
					Signals.attr_s("a11y-name", props.title),
				],
			},
			[
				Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							align: Center,
							justify: Center,
							w: Px(well_dip),
							h: Px(well_dip),
							shrink: 0.0,
						},
						paint: Primitive.Paint.{
							fill_token: "@control.alt.secondary",
							radius: well_dip / 2.0,
						},
						a11y: Primitive.A11y.{ hidden: Bool.True },
					},
					[glyph_elem(props.icon, glyph_dip, "@text.secondary")],
				),
				Primitive.static_text(
					props.title,
					{
						style: Primitive.TextPaint.{
							text_style: title_style,
							text_tone: "primary",
							align: Center,
							wrap: Wrap,
						},
						extra_attrs: [Signals.attr("spec-kind", "text")],
					},
				),
				Signals.when(
					props.description.map(|d| !d.is_empty()),
					|| Primitive.static_text(
						props.description,
						{
							layout: Primitive.Layout.{ max_w: Px(400.0) },
							style: Primitive.TextPaint.{
								text_style: "body",
								text_tone: "secondary",
								align: Center,
								wrap: Wrap,
							},
							extra_attrs: [Signals.attr("spec-kind", "text")],
						},
					),
					|| SignalsUi.empty(),
				),
				Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							align: Center,
							justify: Center,
							gap: 8.0,
							pad: Primitive.Edges.{ top: 4.0, right: 0.0, bottom: 0.0, left: 0.0 },
						},
					},
					[props.primary_action, props.secondary_action],
				),
			],
		)
	}

	# =========================================================================
	# Executive & Utility Widgets
	# =========================================================================

	## Direction arrow for a KPI trend pill.
	TrendDirection : [Up, Down, Flat]

	## Semantic sentiment of a KPI trend pill (decoupled from direction so
	## "-12% Latency" renders `Down` + `Positive`).
	TrendSentiment : [Positive, Negative, Neutral]

	## Formatted change indicator shown on [Dashboard.kpi_card] and [Dashboard.stat_strip].
	KpiDelta := {
		text : Str,
		direction : TrendDirection,
		sentiment : TrendSentiment,
	}.{
		is_eq : _
	}

	## Configuration for [Dashboard.kpi_card].
	KpiCardProps(ctx) := {
		label : Signal(ctx, Str),
		value : Signal(ctx, Str),
		delta : Signal(ctx, [NoDelta, Delta(KpiDelta)]) ?? Signals.const(NoDelta),
		comparison : Signal(ctx, Str) ?? Signals.const(""),
		icon : Signal(ctx, IconInternal.CommandIcon) ?? Signals.const(NoIcon),
		sparkline : Elem(ctx) ?? SignalsUi.empty(),
		on_press : [StaticCard, OnPress(HandlerOf(ctx, Signals.Click))] ?? StaticCard,
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Fluent 2 KPI metric card with tabular numerals, semantic trend pill,
	## optional sparkline slot, and optional click drill-down.
	kpi_card : KpiCardProps(ctx) -> Elem(ctx)
	kpi_card = |props| {
		a11y_summary = { label: props.label, value: props.value, delta: props.delta }.Signals.Signal.map(
			|{ label, value, delta }| match delta {
				NoDelta => "${label}: ${value}"
				Delta(d) => "${label}: ${value}, ${d.text}"
			},
		)
		(card_role, card_input, hover_fill, cursor) = match props.on_press {
			StaticCard => (Region, Primitive.StaticInput.{}, "", Default)
			OnPress(handler) => (Button, Primitive.StaticInput.{ focusable: Focusable, on_click: OnClick(handler) }, "@control.secondary", Pointer)
		}
		delta_view = Signals.when(
			props.delta.map(|d| d != NoDelta),
			|| {
				d_text = props.delta.map(
					|d| match d {
						NoDelta => ""
						Delta(info) => "${trend_arrow(info.direction)} ${info.text}"
					},
				)
				d_fill = props.delta.map(
					|d| match d {
						NoDelta => "@badge.neutral.fill"
						Delta(info) => sentiment_fill_token(info.sentiment)
					},
				)
				d_fg = props.delta.map(
					|d| match d {
						NoDelta => "@badge.neutral.text"
						Delta(info) => sentiment_text_token(info.sentiment)
					},
				)
				Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							align: Center,
							pad: Primitive.Edges.{ top: 2.0, right: 8.0, bottom: 2.0, left: 8.0 },
						},
						paint: Primitive.Paint.{ radius: 10.0 },
						extra_attrs: [Signals.attr_s("fill", d_fill)],
					},
					[
						Primitive.static_text(
							d_text,
							{
								style: Primitive.TextPaint.{
									text_style: "caption",
									numerals: Tabular,
									wrap: NoWrap,
								},
								extra_attrs: [Signals.attr_s("color", d_fg)],
							},
						),
					],
				)
			},
			|| SignalsUi.empty(),
		)

		card = Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Column,
					align: Stretch,
					gap_token: "@space.gap-sm",
					pad_token: "@space.card-pad",
					w: Pct(100.0),
				},
				paint: Primitive.Paint.{
					fill_token: "@card.default",
					hover_fill,
					border_token: "@stroke.card.default",
					focus_border: "@stroke.focus.outer",
					border_width: Uniform(1.0),
					radius: 8.0,
					cursor,
				},
				a11y: Primitive.A11y.{ role: Role(card_role) },
				input: card_input,
				extra_attrs: [
					Signals.attr("spec-kind", "kpi-card"),
					Signals.attr_s("a11y-name", a11y_summary),
				],
			},
			[
				Primitive.static_box(
					{ layout: Primitive.Layout.{ dir: Row, align: Center, justify: Between, gap: 6.0 } },
					[
						Primitive.static_text(
							props.label,
							{ style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary", wrap: Ellipsis } },
						),
						command_icon_elem(props.icon, 14.0, "@text.secondary"),
					],
				),
				Primitive.static_text(
					props.value,
					{
						style: Primitive.TextPaint.{
							text_style: "title",
							text_tone: "primary",
							numerals: Tabular,
							wrap: NoWrap,
						},
					},
				),
				Primitive.static_box(
					{ layout: Primitive.Layout.{ dir: Row, align: Center, gap: 8.0, wrap: Bool.True } },
					[
						delta_view,
						Signals.when(
							props.comparison.map(|c| !c.is_empty()),
							|| Primitive.static_text(
								props.comparison,
								{ style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary", wrap: NoWrap } },
							),
							|| SignalsUi.empty(),
						),
					],
				),
				props.sparkline,
			],
		)
		FluentOverlays.hosted_tooltip({ text: props.tooltip }, card)
	}

	## One KPI column inside [Dashboard.stat_strip].
	StatStripItem(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		value : Signal(ctx, Str),
		delta : Signal(ctx, [NoDelta, Delta(KpiDelta)]) ?? Signals.const(NoDelta),
		tone : Signal(ctx, SignalsUi.SemanticTone) ?? Signals.const(Primary),
	}

	## Configuration for [Dashboard.stat_strip].
	StatStripProps(ctx) := {
		items : List(StatStripItem(ctx)),
		breakpoint : Signal(ctx, Breakpoint) ?? Signals.const(Expanded),
	}

	## Single elevated horizontal KPI strip with hairline dividers that switches
	## to a 2-column grid on `Compact` viewports.
	stat_strip : StatStripProps(ctx) -> Elem(ctx)
	stat_strip = |props| {
		is_compact = props.breakpoint.map(|bp| bp == Compact)
		render_cell : StatStripItem(ctx) -> Elem(ctx)
		render_cell = |item| Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Column,
					align: Start,
					gap: 2.0,
					grow: 1.0,
					min_w: Px(0.0),
					pad_token: "@space.card-pad",
				},
				extra_attrs: [Signals.attr("spec-kind", "stat-strip-item")],
			},
			[
				Primitive.static_text(
					item.label,
					{ style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary", wrap: Ellipsis } },
				),
				Primitive.static_text(
					item.value,
					{
						style: Primitive.TextPaint.{
							text_style: "heading",
							numerals: Tabular,
							wrap: NoWrap,
						},
						extra_attrs: [Signals.attr_s("color", item.tone.map(semantic_text_token))],
					},
				),
				Signals.when(
					item.delta.map(|d| d != NoDelta),
					|| Primitive.static_text(
						item.delta.map(
							|d| match d {
								NoDelta => ""
								Delta(info) => "${trend_arrow(info.direction)} ${info.text}"
							},
						),
						{
							style: Primitive.TextPaint.{ text_style: "caption", numerals: Tabular, wrap: NoWrap },
							extra_attrs: [
								Signals.attr_s(
									"color",
									item.delta.map(
										|d| match d {
											NoDelta => "@text.secondary"
											Delta(info) => sentiment_text_token(info.sentiment)
										},
									),
								),
							],
						},
					),
					|| SignalsUi.empty(),
				),
			],
		)

		row_children = interleave_dividers(fresh_map(props.items, render_cell))
		grid_children = fresh_map(props.items, render_cell)

		Signals.when(
			is_compact,
			|| Primitive.static_box(
				{
					layout: Primitive.Layout.{
						grid_tracks: [RepeatFixed(2, SimpleMinMax(MinPx(0.0), MaxFr(1.0)))],
						col_gap: 8.0,
						row_gap: 8.0,
						w: Pct(100.0),
					},
					paint: Primitive.Paint.{
						fill_token: "@card.default",
						border_token: "@stroke.card.default",
						border_width: Uniform(1.0),
						radius: 8.0,
					},
					a11y: Primitive.A11y.{ role: Role(Region), name: "Key metrics" },
					extra_attrs: [Signals.attr("spec-kind", "stat-strip")],
				},
				grid_children,
			),
			|| Primitive.static_box(
				{
					layout: Primitive.Layout.{ dir: Row, align: Stretch, w: Pct(100.0) },
					paint: Primitive.Paint.{
						fill_token: "@card.default",
						border_token: "@stroke.card.default",
						border_width: Uniform(1.0),
						radius: 8.0,
					},
					a11y: Primitive.A11y.{ role: Role(Region), name: "Key metrics" },
					extra_attrs: [Signals.attr("spec-kind", "stat-strip")],
				},
				row_children,
			),
		)
	}

	## Configuration for [Dashboard.metric_tile].
	MetricTileProps(ctx) := {
		label : Signal(ctx, Str),
		value : Signal(ctx, Str),
		icon : Signal(ctx, IconInternal.CommandIcon) ?? Signals.const(NoIcon),
		status_dot : Signal(ctx, [NoDot, Dot(SignalsUi.SemanticTone)]) ?? Signals.const(NoDot),
		badge : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Compact 1-line metric row for sidebars, drawers, and alert summaries.
	metric_tile : MetricTileProps(ctx) -> Elem(ctx)
	metric_tile = |props| Primitive.static_box(
		{
			layout: Primitive.Layout.{
				dir: Row,
				align: Center,
				gap_token: "@space.gap-sm",
				min_h_token: "@size.row-h",
				w: Pct(100.0),
				pad: Primitive.Edges.{ top: 2.0, right: 6.0, bottom: 2.0, left: 6.0 },
			},
			a11y: Primitive.A11y.{ role: Role(Region) },
			extra_attrs: [
				Signals.attr("spec-kind", "metric-tile"),
				Signals.attr_s("a11y-name", { l: props.label, v: props.value }.Signals.Signal.map(|{ l, v }| "${l}: ${v}")),
			],
		},
		[
			status_dot_view(props.status_dot),
			command_icon_elem(props.icon, 14.0, "@text.secondary"),
			Primitive.static_text(
				props.label,
				{
					layout: Primitive.Layout.{ grow: 1.0, min_w: Px(0.0) },
					style: Primitive.TextPaint.{ text_style: "body", text_tone: "secondary", wrap: Ellipsis },
				},
			),
			Primitive.static_text(
				props.value,
				{
					style: Primitive.TextPaint.{
						text_style: "body-strong",
						text_tone: "primary",
						numerals: Tabular,
						wrap: NoWrap,
					},
				},
			),
			Signals.when(
				props.badge.map(|b| !b.is_empty()),
				|| SignalsUi.badge(props.badge, { tone: Signals.const(Secondary) }),
				|| SignalsUi.empty(),
			),
		],
	)

	# --- Gauge ---

	## Arc silhouette of [Dashboard.gauge].
	GaugeShape : [Ring, SemiCircle]

	## Ordered upper-bound threshold mapping a normalized gauge value (`0.0..=1.0`)
	## to a semantic tone.
	GaugeThreshold := {
		up_to : F32,
		tone : SignalsUi.SemanticTone,
	}.{
		is_eq : _
	}

	## Configuration for [Dashboard.gauge].
	GaugeProps(ctx) := {
		value : Signal(ctx, F32),
		label : Signal(ctx, Str),
		value_text : Signal(ctx, Str),
		caption : Signal(ctx, Str) ?? Signals.const(""),
		shape : GaugeShape ?? Ring,
		diameter : U32 ?? 104,
		stroke_width : F32 ?? 8.0,
		tone : Signal(ctx, SignalsUi.SemanticTone) ?? Signals.const(Accent),
		thresholds : List(GaugeThreshold) ?? [],
	}

	## Pure helper resolving a gauge's tone from ordered [GaugeThreshold] entries
	## (falling back to `fallback_tone` when `thresholds` is empty).
	select_gauge_tone : F32, SignalsUi.SemanticTone, List(GaugeThreshold) -> SignalsUi.SemanticTone
	select_gauge_tone = |value, fallback_tone, thresholds| {
		clamped = clamp_unit_f32(value)
		var $chosen = fallback_tone
		var $matched = Bool.False
		for threshold in thresholds {
			if !$matched and clamped <= threshold.up_to {
				$chosen = threshold.tone
				$matched = Bool.True
			}
		}
		if !$matched {
			match thresholds.last() {
				Ok(last) => last.tone
				Err(_) => fallback_tone
			}
		} else {
			$chosen
		}
	}

	## Vector circular (`Ring`) or 240-degree (`SemiCircle`) gauge built on
	## `Geometry.arc` with a centered tabular readout and `Progress` UIA role.
	gauge : GaugeProps(ctx) -> Elem(ctx)
	gauge = |props| {
		d = props.diameter.max(48).to_f32()
		sw = props.stroke_width.max(2.0).min(d / 4.0)
		cx = d / 2.0
		cy = d / 2.0
		r = (d - sw) / 2.0
		(start_turn, max_sweep) = match props.shape {
			Ring => (0.0.F32, 0.9999.F32)
			SemiCircle => (0.6667.F32, 0.6667.F32)
		}
		track_geom = Geometry.arc({ cx, cy, r, start: start_turn, sweep: max_sweep }) ?? Geometry.empty
		clamped_sig = props.value.map(clamp_unit_f32)
		value_geom_sig = clamped_sig.map(
			|v| {
				sweep = (v * max_sweep).max(0.0).min(max_sweep)
				geom = Geometry.arc({ cx, cy, r, start: start_turn, sweep }) ?? Geometry.empty
				InlineGeometry(geom)
			},
		)
		eff_tone = { v: clamped_sig, base: props.tone }.Signals.Signal.map(
			|{ v, base }| Dashboard.select_gauge_tone(v, base, props.thresholds),
		)
		stroke_color_sig = eff_tone.map(|t| Token(semantic_accent_token(t)))
		world = Signals.const(Geometry.WorldRect.{ x: 0.0, y: 0.0, w: d, h: d })

		arc_canvas = Primitive.canvas(
			{
				world,
				fit: Contain,
				y_axis: YDown,
				layout: Signals.const(Primitive.Layout.{ w: Px(d), h: Px(d), shrink: 0.0 }),
				a11y: Signals.const(Primitive.A11y.{ hidden: Bool.True }),
			},
			[
				Primitive.layer({
					key: "track",
					kind: Shapes(Signals.const(InlineGeometry(track_geom))),
					stroke: Same(Signals.const(Token("@progress.track"))),
					stroke_width: Same(Signals.const(sw)),
					cap: Round,
				}),
				Primitive.layer({
					key: "value",
					kind: Shapes(value_geom_sig),
					stroke: Same(stroke_color_sig),
					stroke_width: Same(Signals.const(sw)),
					cap: Round,
				}),
			],
		)

		center_readout = Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Column,
					align: Center,
					justify: Center,
					w: Pct(100.0),
					h: Pct(100.0),
				},
			},
			[
				Primitive.static_text(
					props.value_text,
					{
						style: Primitive.TextPaint.{
							text_style: "heading",
							text_tone: "primary",
							align: Center,
							numerals: Tabular,
							wrap: NoWrap,
						},
					},
				),
				Signals.when(
					props.caption.map(|c| !c.is_empty()),
					|| Primitive.static_text(
						props.caption,
						{
							style: Primitive.TextPaint.{
								text_style: "caption",
								text_tone: "secondary",
								align: Center,
								wrap: NoWrap,
							},
						},
					),
					|| SignalsUi.empty(),
				),
			],
		)

		Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Stack,
					align: Center,
					justify: Center,
					w: Px(d),
					h: Px(d),
					shrink: 0.0,
				},
				a11y: Primitive.A11y.{
					role: Role(Progress),
					value_min: Val(0.0),
					value_max: Val(100.0),
				},
				extra_attrs: [
					Signals.attr("spec-kind", "gauge"),
					Signals.attr_s("a11y-name", props.label),
					Signals.attr_s("a11y-value-now", clamped_sig.map(|v| (v.to_f64() * 100.0).to_str())),
					Signals.attr_s("a11y-value-text", props.value_text),
				],
			},
			[arc_canvas, center_readout],
		)
	}

	# --- SegmentedControl ---

	## One selectable option inside [Dashboard.segmented_control].
	SegmentItem(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		icon : Signal(ctx, IconInternal.CommandIcon) ?? Signals.const(NoIcon),
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
	}

	## Configuration for [Dashboard.segmented_control].
	SegmentedControlProps(ctx) := {
		label : Signal(ctx, Str),
		selected : Signal(ctx, Str),
		on_select : HandlerOf(ctx, Str),
		size : [Compact, Standard] ?? Standard,
		equal_width : Bool ?? Bool.False,
	}

	## Standalone pill switcher exposing `RadioGroup` / `Radio` semantics and
	## arrow-key navigation without an attached tab content pane.
	segmented_control : SegmentedControlProps(ctx), List(SegmentItem(ctx)) -> Elem(ctx)
	segmented_control = |props, items| {
		total = items.len()
		keys = fresh_map(items, |item| item.key)
		h_token = match props.size {
			Compact => "@size.control-sm-h"
			Standard => "@size.control-h"
		}
		segments = indexed_map(
			items,
			|idx, item| {
				is_sel = props.selected.map(|cur| cur == item.key)
				on_click = props.on_select.from_payload_by(item.enabled, |en, _| if (en) item.key else "")
				on_key = props.on_select.from_payload_by(
					{ sel: props.selected, en: item.enabled }.Signals.Signal,
					|{ sel, en }, ev|
						if !en or total == 0 {
							sel
						} else {
							match ev {
								Ok(key_ev) if key_ev.key == "ArrowRight" => keys.get((idx + 1) % total) ?? sel
								Ok(key_ev) if key_ev.key == "ArrowLeft" => keys.get(if (idx == 0) total - 1 else idx - 1) ?? sel
								Ok(key_ev) if key_ev.key == "Home" => keys.first() ?? sel
								Ok(key_ev) if key_ev.key == "End" => keys.last() ?? sel
								Ok(key_ev) if key_ev.key == "Enter" or key_ev.key == " " or key_ev.key == "Space" => item.key
								_ => sel
							}
						},
				)
				seg = Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							align: Center,
							justify: Center,
							gap_token: "@space.gap-sm",
							min_h_token: h_token,
							pad: Primitive.Edges.{ top: 2.0, right: 10.0, bottom: 2.0, left: 10.0 },
							grow: if (props.equal_width) 1.0 else 0.0,
						},
						paint: Primitive.Paint.{
							focus_border: "@stroke.focus.outer",
							border_width: Uniform(1.0),
							radius: 4.0,
							cursor: Pointer,
						},
						a11y: Primitive.A11y.{
							role: Role(Radio),
							pos_in_set: Pos(idx + 1),
							set_size: Size(total),
						},
						input: {
							focusable: FocusableS(item.enabled),
							on_click: OnClick(on_click),
							on_key_down: Handle(on_key),
						},
						extra_attrs: [
							Signals.attr("spec-kind", "segment-item"),
							Signals.attr_s("fill", is_sel.map(|s| if (s) "@control.solid" else "@subtle.transparent")),
							Signals.attr_s("hover-fill", is_sel.map(|s| if (s) "@control.secondary" else "@subtle.secondary")),
							Signals.attr_s("pressed-fill", is_sel.map(|s| if (s) "@control.tertiary" else "@subtle.tertiary")),
							Signals.attr_s("border-color", is_sel.map(|s| if (s) "@stroke.control.default" else "@subtle.transparent")),
							Signals.attr_s("a11y-name", item.label),
							Signals.attr_s("a11y-checked", is_sel.map(bool_word)),
							Signals.attr_s("a11y-disabled", item.enabled.map(|en| bool_word(!en))),
						],
					},
					[
						command_icon_elem(item.icon, 14.0, "@text.primary"),
						Primitive.static_text(
							item.label,
							{
								style: Primitive.TextPaint.{
									text_style: "body",
									wrap: NoWrap,
								},
								extra_attrs: [
									Signals.attr_s("color", is_sel.map(|s| if (s) "@text.primary" else "@text.secondary")),
								],
							},
						),
					],
				)
				FluentOverlays.hosted_tooltip({ text: item.tooltip }, seg)
			},
		)

		Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Row,
					align: Stretch,
					gap: 2.0,
					pad: Primitive.edges_all(2.0),
				},
				paint: Primitive.Paint.{
					fill_token: "@control.alt.secondary",
					border_token: "@stroke.control.default",
					border_width: Uniform(1.0),
					radius: 6.0,
				},
				a11y: Primitive.A11y.{ role: Role(Group) },
				extra_attrs: [
					Signals.attr("spec-kind", "segmented-control"),
					Signals.attr_s("a11y-name", props.label),
				],
			},
			segments,
		)
	}

	# --- Chip & ChipGroup ---

	## Behavioral mode of [Dashboard.chip].
	ChipVariant(ctx) := [
		Filter({ selected : Signal(ctx, Bool), on_toggle : HandlerOf(ctx, Bool) }),
		Dismissible({ on_dismiss : HandlerOf(ctx, {}) }),
		Static(SignalsUi.SemanticTone),
	]

	## Configuration for [Dashboard.chip].
	ChipProps(ctx) := {
		label : Signal(ctx, Str),
		variant : ChipVariant(ctx),
		icon : Signal(ctx, IconInternal.CommandIcon) ?? Signals.const(NoIcon),
		count : Signal(ctx, [NoCount, Count(U32)]) ?? Signals.const(NoCount),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
	}

	## Compact rounded filter, dismissible, or static semantic tag chip.
	chip : ChipProps(ctx) -> Elem(ctx)
	chip = |props| {
		count_elem = Signals.when(
			props.count.map(|c| c != NoCount),
			|| Primitive.static_text(
				props.count.map(
					|c| match c {
						NoCount => ""
						Count(n) => "(${n.to_str()})"
					},
				),
				{ style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary", numerals: Tabular, wrap: NoWrap } },
			),
			|| SignalsUi.empty(),
		)
		match props.variant {
			Filter({ selected, on_toggle }) => {
				on_click = on_toggle.from_payload_by(
					{ sel: selected, en: props.enabled }.Signals.Signal,
					|{ sel, en }, _| if (en) !sel else sel,
				)
				Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							align: Center,
							gap_token: "@space.gap-sm",
							min_h_token: "@size.control-sm-h",
							pad_token: "0,@space.pad-x",
						},
						paint: Primitive.Paint.{
							focus_border: "@stroke.focus.outer",
							border_width: Uniform(1.0),
							radius: 14.0,
							cursor: Pointer,
						},
						a11y: Primitive.A11y.{ role: Role(Button) },
						input: {
							focusable: FocusableS(props.enabled),
							on_click: OnClick(on_click),
						},
						extra_attrs: [
							Signals.attr("spec-kind", "chip-filter"),
							Signals.attr_s("fill", selected.map(|s| if (s) "@badge.accent.fill" else "@control.default")),
							Signals.attr_s("border-color", selected.map(|s| if (s) "@badge.accent.border" else "@stroke.control.default")),
							Signals.attr_s("a11y-name", props.label),
							Signals.attr_s("a11y-checked", selected.map(bool_word)),
						],
					},
					[
						Signals.when(selected, || glyph_elem(Check, 11.0, "@badge.accent.text"), || SignalsUi.empty()),
						command_icon_elem(props.icon, 12.0, "@text.primary"),
						Primitive.static_text(
							props.label,
							{
								style: Primitive.TextPaint.{ text_style: "caption", wrap: NoWrap },
								extra_attrs: [Signals.attr_s("color", selected.map(|s| if (s) "@badge.accent.text" else "@text.primary"))],
							},
						),
						count_elem,
					],
				)
			}
			Dismissible({ on_dismiss }) => {
				on_click = on_dismiss.from_payload_by(Signals.const({}), |_, _| {})
				on_key = on_dismiss.from_payload_by(
					Signals.const({}),
					|_, ev| match ev {
						Ok(key_ev) if key_ev.key == "Backspace" or key_ev.key == "Delete" => {}
						_ => {}
					},
				)
				Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							align: Center,
							gap_token: "@space.gap-sm",
							min_h_token: "@size.control-sm-h",
							pad: Primitive.Edges.{ top: 0.0, right: 6.0, bottom: 0.0, left: 10.0 },
						},
						paint: Primitive.Paint.{
							fill_token: "@control.default",
							border_token: "@stroke.control.default",
							focus_border: "@stroke.focus.outer",
							border_width: Uniform(1.0),
							radius: 14.0,
						},
						a11y: Primitive.A11y.{ role: Role(Group) },
						input: {
							focusable: FocusableS(props.enabled),
							on_key_down: Handle(on_key),
						},
						extra_attrs: [
							Signals.attr("spec-kind", "chip-dismissible"),
							Signals.attr_s("a11y-name", props.label),
						],
					},
					[
						command_icon_elem(props.icon, 12.0, "@text.secondary"),
						Primitive.static_text(
							props.label,
							{ style: Primitive.TextPaint.{ text_style: "caption", text_tone: "primary", wrap: NoWrap } },
						),
						count_elem,
						Primitive.static_box(
							{
								layout: Primitive.Layout.{ dir: Row, align: Center, justify: Center, w: Px(18.0), h: Px(18.0) },
								paint: Primitive.Paint.{
									fill_token: "@subtle.transparent",
									hover_fill: "@subtle.secondary",
									border_token: "@subtle.transparent",
									focus_border: "@stroke.focus.outer",
									border_width: Uniform(1.0),
									radius: 9.0,
									cursor: Pointer,
								},
								a11y: Primitive.A11y.{ role: Role(Button) },
								input: {
									focusable: FocusableS(props.enabled),
									on_click: OnClick(on_click),
								},
								extra_attrs: [
									Signals.attr("spec-kind", "chip-close"),
									Signals.attr_s("a11y-name", props.label.map(|l| "Remove ${l}")),
								],
							},
							[glyph_elem(Close, 9.0, "@text.secondary")],
						),
					],
				)
			}
			Static(tone) => {
				(fill_tok, border_tok, text_tok) = badge_tokens_for_tone(tone)
				Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							align: Center,
							gap_token: "@space.gap-sm",
							min_h_token: "@size.control-sm-h",
							pad_token: "0,@space.pad-x",
						},
						paint: Primitive.Paint.{
							fill_token: fill_tok,
							border_token: border_tok,
							border_width: Uniform(1.0),
							radius: 14.0,
						},
						extra_attrs: [Signals.attr("spec-kind", "chip-static")],
					},
					[
						command_icon_elem(props.icon, 12.0, text_tok),
						Primitive.static_text(
							props.label,
							{ style: Primitive.TextPaint.{ text_style: "caption", color_token: text_tok, wrap: NoWrap } },
						),
						count_elem,
					],
				)
			}
		}
	}

	## Configuration for [Dashboard.chip_group].
	ChipGroupProps(ctx) := {
		label : Signal(ctx, Str),
		on_clear_all : [NoClearAll, ClearAll(HandlerOf(ctx, {}))] ?? NoClearAll,
		clear_label : Str ?? "Clear all",
	}

	## Wrapping container for filter / tag chips with an optional `"Clear all"` action.
	chip_group : ChipGroupProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	chip_group = |props, chips| {
		clear_elem = match props.on_clear_all {
			NoClearAll => []
			ClearAll(handler) => [
				SignalsUi.button(
					Signals.const(props.clear_label),
					{
						on_press: handler.from_payload_by(Signals.const({}), |_, _| {}),
						emphasis: Subtle,
					},
				),
			]
		}
		Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Row,
					align: Center,
					col_gap: 6.0,
					row_gap: 6.0,
					wrap: Bool.True,
					fill_w: Bool.True,
				},
				a11y: Primitive.A11y.{ role: Role(List) },
				extra_attrs: [
					Signals.attr("spec-kind", "chip-group"),
					Signals.attr_s("a11y-name", props.label),
				],
			},
			chips.concat(clear_elem),
		)
	}

	# --- PaginationBar ---

	## One slot in a collapsed page-number sequence returned by [Dashboard.page_window].
	PageSlot : [Page(U32), Ellipsis]

	## Pure helper computing at most 7 visible page slots with ellipsis collapsing.
	page_window : { current : U32, total_pages : U32 } -> List(PageSlot)
	page_window = |{ current, total_pages }| {
		if total_pages == 0 {
			return []
		}
		cur = current.max(1).min(total_pages)
		if total_pages <= 7 {
			return fresh_map(u32_range(1, total_pages), |n| Page(n))
		}
		if cur <= 4 {
			[Page(1), Page(2), Page(3), Page(4), Page(5), Ellipsis, Page(total_pages)]
		} else if cur + 3 >= total_pages {
			[
				Page(1),
				Ellipsis,
				Page(total_pages - 4),
				Page(total_pages - 3),
				Page(total_pages - 2),
				Page(total_pages - 1),
				Page(total_pages),
			]
		} else {
			[Page(1), Ellipsis, Page(cur - 1), Page(cur), Page(cur + 1), Ellipsis, Page(total_pages)]
		}
	}

	## Pure helper computing total pages for `total_items` at `page_size`.
	total_pages_for : U64, U32 -> U32
	total_pages_for = |total_items, page_size| {
		size = page_size.max(1).to_u64()
		if total_items == 0 {
			1
		} else {
			((total_items + size - 1) // size).to_u32_wrap().max(1)
		}
	}

	## Pure helper formatting the tabular range summary (e.g. `"Showing 1-25 of 1420"`).
	page_range_summary : { page : U32, page_size : U32, total_items : U64 } -> Str
	page_range_summary = |{ page, page_size, total_items }| {
		if total_items == 0 {
			return "Showing 0 of 0"
		}
		size = page_size.max(1).to_u64()
		total_pages = Dashboard.total_pages_for(total_items, page_size)
		cur = page.max(1).min(total_pages).to_u64()
		start = (cur - 1) * size + 1
		end = (cur * size).min(total_items)
		"Showing ${start.to_str()}-${end.to_str()} of ${total_items.to_str()}"
	}

	## Configuration for [Dashboard.pagination_bar].
	PaginationBarProps(ctx) := {
		page : Signal(ctx, U32),
		page_size : Signal(ctx, U32),
		total_items : Signal(ctx, U64),
		on_page_change : HandlerOf(ctx, U32),
		page_sizes : List(U32) ?? [],
		on_page_size_change : [FixedSize, OnPageSizeChange(HandlerOf(ctx, U32))] ?? FixedSize,
	}

	## Pagination bar with tabular item-range summary, optional page-size picker,
	## and collapsed First / Previous / page pills / Next / Last navigation.
	pagination_bar : PaginationBarProps(ctx) -> Elem(ctx)
	pagination_bar = |props| {
		total_pages_sig = { total: props.total_items, size: props.page_size }.Signals.Signal.map(
			|{ total, size }| Dashboard.total_pages_for(total, size),
		)
		clamped_page = { page: props.page, total_pages: total_pages_sig }.Signals.Signal.map(
			|{ page, total_pages }| page.max(1).min(total_pages),
		)
		summary_sig = { page: clamped_page, page_size: props.page_size, total_items: props.total_items }.Signals.Signal.map(
			Dashboard.page_range_summary,
		)
		slots_sig = { current: clamped_page, total_pages: total_pages_sig }.Signals.Signal.map(
			|args| indexed_map(Dashboard.page_window(args), |idx, slot| { idx, slot }),
		)

		can_prev = clamped_page.map(|p| p > 1)
		can_next = { p: clamped_page, t: total_pages_sig }.Signals.Signal.map(|{ p, t }| p < t)

		on_first = props.on_page_change.from_payload_by(Signals.const({}), |_, _| 1)
		on_prev = props.on_page_change.from_payload_by(clamped_page, |p, _| if (p > 1) p - 1 else 1)
		on_next = props.on_page_change.from_payload_by(
			{ p: clamped_page, t: total_pages_sig }.Signals.Signal,
			|{ p, t }, _| if (p < t) p + 1 else t,
		)
		on_last = props.on_page_change.from_payload_by(total_pages_sig, |t, _| t)

		size_picker = match props.on_page_size_change {
			FixedSize => SignalsUi.empty()
			OnPageSizeChange(on_size) =>
				if props.page_sizes.is_empty() {
					SignalsUi.empty()
				} else {
					choices = fresh_map(props.page_sizes, |n| { key: n.to_str(), label: "${n.to_str()} / page" })
					SignalsUi.combo_box(
						{
							label: Signals.const("Rows per page"),
							selected: props.page_size.map(|n| Selected(n.to_str())),
							on_select: on_size.from_payload_by(
								props.page_size,
								|cur, sel| match sel {
									Selected(k) => U32.from_str(k) ?? cur
									NoSelection => cur
								},
							),
							width: Fixed(120),
						},
						SignalsUi.options(choices),
					)
				}
		}

		nav_pill = |label_str, enabled_sig, on_click| Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Row,
					align: Center,
					justify: Center,
					min_w: Px(28.0),
					min_h_token: "@size.control-sm-h",
					pad: Primitive.Edges.{ top: 2.0, right: 8.0, bottom: 2.0, left: 8.0 },
				},
				paint: Primitive.Paint.{
					fill_token: "@subtle.transparent",
					hover_fill: "@subtle.secondary",
					pressed_fill: "@subtle.tertiary",
					disabled_fill: "@subtle.disabled",
					border_token: "@subtle.transparent",
					focus_border: "@stroke.focus.outer",
					border_width: Uniform(1.0),
					radius: 4.0,
					cursor: Pointer,
				},
				a11y: Primitive.A11y.{ role: Role(Button), name: label_str },
				input: {
					focusable: FocusableS(enabled_sig),
					on_click: OnClick(on_click),
				},
				extra_attrs: [Signals.attr_s("a11y-disabled", enabled_sig.map(|en| bool_word(!en)))],
			},
			[
				Primitive.static_text_literal(
					label_str,
					{
						style: Primitive.TextPaint.{
							text_style: "caption",
							text_tone: "primary",
							disabled_color: "@text.disabled",
							numerals: Tabular,
							wrap: NoWrap,
						},
					},
				),
			],
		)

		Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Row,
					align: Center,
					justify: Between,
					gap_token: "@space.gap",
					wrap: Bool.True,
					w: Pct(100.0),
				},
				a11y: Primitive.A11y.{ role: Role(Navigation), name: "Pagination" },
				extra_attrs: [Signals.attr("spec-kind", "pagination-bar")],
			},
			[
				Primitive.static_box(
					{ layout: Primitive.Layout.{ dir: Row, align: Center, gap: 10.0 } },
					[
						Primitive.static_text(
							summary_sig,
							{ style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary", numerals: Tabular, wrap: NoWrap } },
						),
						size_picker,
					],
				),
				Primitive.static_box(
					{ layout: Primitive.Layout.{ dir: Row, align: Center, gap: 2.0 } },
					[
						nav_pill("First", can_prev, on_first),
						nav_pill("Prev", can_prev, on_prev),
						Signals.each(
							slots_sig.map(
								|items| Signals.Rows.distinct(
									items,
									|entry| match entry.slot {
										Page(n) => "p-${n.to_str()}"
										Ellipsis => "e-${entry.idx.to_str()}"
									},
								),
							),
							|row| {
								it = row.item()
								is_ellipsis = it.map(|e| e.slot == Ellipsis)
								page_num = it.map(
									|e| match e.slot {
										Page(n) => n
										Ellipsis => 1
									},
								)
								is_cur = { p: clamped_page.lift_row(), n: page_num }.Signals.Signal.map(|{ p, n }| p == n)
								on_pick = props.on_page_change.lift_row().from_payload_by(page_num, |n, _| n)
								Primitive.static_box(
									{ layout: Primitive.Layout.{ dir: Row, align: Center } },
									[
										Signals.when(
											is_ellipsis,
											|| Primitive.static_text_literal(
												"...",
												{
													layout: Primitive.Layout.{ pad: Primitive.Edges.{ top: 0.0, right: 6.0, bottom: 0.0, left: 6.0 } },
													style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary", wrap: NoWrap },
												},
											),
											|| Primitive.static_box(
												{
													layout: Primitive.Layout.{
														dir: Row,
														align: Center,
														justify: Center,
														min_w: Px(28.0),
														min_h_token: "@size.control-sm-h",
														pad: Primitive.Edges.{ top: 2.0, right: 6.0, bottom: 2.0, left: 6.0 },
													},
													paint: Primitive.Paint.{
														border_token: "@subtle.transparent",
														focus_border: "@stroke.focus.outer",
														border_width: Uniform(1.0),
														radius: 4.0,
														cursor: Pointer,
													},
													a11y: Primitive.A11y.{ role: Role(Button) },
													input: {
														focusable: Focusable,
														on_click: OnClick(on_pick),
													},
													extra_attrs: [
														Signals.attr("spec-kind", "pagination-page"),
														Signals.attr_s("fill", is_cur.map(|c| if (c) "@accent.default" else "@subtle.transparent")),
														Signals.attr_s("hover-fill", is_cur.map(|c| if (c) "@accent.secondary" else "@subtle.secondary")),
														Signals.attr_s("pressed-fill", is_cur.map(|c| if (c) "@accent.tertiary" else "@subtle.tertiary")),
														Signals.attr_s("a11y-name", page_num.map(|n| "Page ${n.to_str()}")),
														Signals.attr_s("a11y-selected", is_cur.map(bool_word)),
													],
												},
												[
													Primitive.static_text(
														page_num.map(|n| n.to_str()),
														{
															style: Primitive.TextPaint.{ text_style: "caption", numerals: Tabular, wrap: NoWrap },
															extra_attrs: [Signals.attr_s("color", is_cur.map(|c| if (c) "@text.on-accent" else "@text.primary"))],
														},
													),
												],
											),
										),
									],
								)
							},
						),
						nav_pill("Next", can_next, on_next),
						nav_pill("Last", can_next, on_last),
					],
				),
			],
		)
	}

	# --- PropertyGrid ---

	## One key-value row inside [Dashboard.property_grid].
	PropertyRow(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		value : Elem(ctx),
		copy_text : [NotCopyable, Copyable({ text : Signal(ctx, Str), on_result : HandlerOf(ctx, SignalsUi.CopyResult) })] ?? NotCopyable,
	}

	## Layout arrangement of [Dashboard.property_grid].
	DescriptionLayout : [Horizontal({ label_width : U32 }), Stacked, TwoColumn]

	## Configuration for [Dashboard.property_grid].
	PropertyGridProps(ctx) := {
		layout : DescriptionLayout ?? Horizontal({ label_width: 140 }),
		dividers : Bool ?? Bool.True,
		label : Signal(ctx, Str) ?? Signals.const("Properties"),
	}

	## Structured key-value inspector for detail drawers, selected grid rows,
	## and metadata overview cards.
	property_grid : PropertyGridProps(ctx), List(PropertyRow(ctx)) -> Elem(ctx)
	property_grid = |props, rows| {
		total = rows.len()
		render_row = |idx, row| {
			copy_elem = match row.copy_text {
				NotCopyable => SignalsUi.empty()
				Copyable({ text, on_result }) => SignalsUi.copy_button(
					Signals.const("Copy"),
					{
						text,
						on_result,
						emphasis: Subtle,
					},
				)
			}
			border_w = if (props.dividers and idx + 1 < total and props.layout != TwoColumn) 1.0 else 0.0
			match props.layout {
				Horizontal({ label_width }) => Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							align: Center,
							gap_token: "@space.gap",
							min_h_token: "@size.row-h",
							pad: Primitive.Edges.{ top: 4.0, right: 0.0, bottom: 4.0, left: 0.0 },
							w: Pct(100.0),
						},
						paint: Primitive.Paint.{
							border_token: "@stroke.divider",
							border_width: PerEdge(Primitive.Edges.{ top: 0.0, right: 0.0, bottom: border_w, left: 0.0 }),
						},
						a11y: Primitive.A11y.{ role: Role(ListItem) },
						extra_attrs: [Signals.attr("spec-kind", "property-row"), Signals.attr_s("a11y-name", row.label)],
					},
					[
						Primitive.static_text(
							row.label,
							{
								layout: Primitive.Layout.{ w: Px(label_width.max(60).to_f32()), shrink: 0.0 },
								style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary", wrap: Ellipsis },
							},
						),
						Primitive.static_box(
							{ layout: Primitive.Layout.{ dir: Row, align: Center, grow: 1.0, min_w: Px(0.0) } },
							[row.value],
						),
						copy_elem,
					],
				)
				Stacked | TwoColumn => Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Column,
							align: Stretch,
							gap: 2.0,
							pad: Primitive.Edges.{ top: 4.0, right: 0.0, bottom: 6.0, left: 0.0 },
							w: Pct(100.0),
						},
						paint: Primitive.Paint.{
							border_token: "@stroke.divider",
							border_width: PerEdge(Primitive.Edges.{ top: 0.0, right: 0.0, bottom: border_w, left: 0.0 }),
						},
						a11y: Primitive.A11y.{ role: Role(ListItem) },
						extra_attrs: [Signals.attr("spec-kind", "property-row"), Signals.attr_s("a11y-name", row.label)],
					},
					[
						Primitive.static_text(
							row.label,
							{ style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary", wrap: Ellipsis } },
						),
						Primitive.static_box(
							{ layout: Primitive.Layout.{ dir: Row, align: Center, justify: Between, gap: 6.0 } },
							[row.value, copy_elem],
						),
					],
				)
			}
		}
		row_elems = indexed_map(rows, render_row)
		container_layout = match props.layout {
			TwoColumn => Primitive.Layout.{
				grid_tracks: [RepeatFixed(2, SimpleMinMax(MinPx(0.0), MaxFr(1.0)))],
				col_gap: 16.0,
				row_gap: 8.0,
				w: Pct(100.0),
			}
			_ => Primitive.Layout.{ dir: Column, align: Stretch, gap: 2.0, w: Pct(100.0) }
		}
		Primitive.static_box(
			{
				layout: container_layout,
				a11y: Primitive.A11y.{ role: Role(List) },
				extra_attrs: [
					Signals.attr("spec-kind", "property-grid"),
					Signals.attr_s("a11y-name", props.label),
				],
			},
			row_elems,
		)
	}

	# --- Avatar, Persona, & PresenceBadge ---

	## Diameter preset of [Dashboard.avatar] and [Dashboard.persona].
	AvatarSize : [Xs, Sm, Md, Lg, Xl]

	## User availability state conveyed by both semantic color and distinct glyph.
	PresenceStatus : [Available, Busy, Away, DoNotDisturb, Offline, Unknown]

	## Immutable raster image backing used in [AvatarSource].
	Raster : RasterInternal.Raster

	## Use `NoImage` to clear an avatar photo or `RasterImage` to display pixel data.
	ImageSource : [NoImage, RasterImage(Raster)]

	## Visual source for [Dashboard.avatar].
	AvatarSource(ctx) := [
		Initials,
		Asset(Signal(ctx, Str)),
		Photo(Signal(ctx, ImageSource)),
	]

	## Configuration for [Dashboard.presence_badge].
	PresenceBadgeProps(ctx) := {
		status : Signal(ctx, PresenceStatus),
		size : AvatarSize ?? Md,
	}

	## Configuration for [Dashboard.avatar].
	AvatarProps(ctx) := {
		name : Signal(ctx, Str),
		source : AvatarSource(ctx) ?? Initials,
		size : AvatarSize ?? Md,
		presence : Signal(ctx, [NoPresence, Presence(PresenceStatus)]) ?? Signals.const(NoPresence),
	}

	## Configuration for [Dashboard.persona].
	PersonaProps(ctx) := {
		name : Signal(ctx, Str),
		secondary : Signal(ctx, Str) ?? Signals.const(""),
		tertiary : Signal(ctx, Str) ?? Signals.const(""),
		source : AvatarSource(ctx) ?? Initials,
		size : AvatarSize ?? Md,
		presence : Signal(ctx, [NoPresence, Presence(PresenceStatus)]) ?? Signals.const(NoPresence),
		text_position : [TextAfter, AvatarOnly] ?? TextAfter,
	}

	## Pure helper extracting 1-2 uppercase ASCII initials from a display name.
	initials : Str -> Str
	initials = |name| {
		parts = name.trim().split_on(" ").drop_if(|s| s.is_empty())
		match parts {
			[] => "?"
			[only] => first_ascii_upper(only)
			[first, .., last] => "${first_ascii_upper(first)}${first_ascii_upper(last)}"
		}
	}

	## Presence status dot carrying both semantic color and an inner symbol
	## (WCAG 1.4.1 non-color-only compliance) with a 2 DIP `@bg.solid` cutout ring.
	presence_badge : PresenceBadgeProps(ctx) -> Elem(ctx)
	presence_badge = |props| {
		d = match props.size {
			Xs | Sm => 10.0.F32
			Md => 12.0.F32
			Lg | Xl => 14.0.F32
		}
		Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Row,
					align: Center,
					justify: Center,
					w: Px(d),
					h: Px(d),
					shrink: 0.0,
				},
				paint: Primitive.Paint.{
					border_token: "@bg.solid",
					border_width: Uniform(2.0),
					radius: d / 2.0,
				},
				a11y: Primitive.A11y.{ role: Role(Status) },
				extra_attrs: [
					Signals.attr("spec-kind", "presence-badge"),
					Signals.attr_s("fill", props.status.map(presence_fill_token)),
					Signals.attr_s("a11y-name", props.status.map(presence_label)),
				],
			},
			[
				Primitive.static_text(
					props.status.map(presence_symbol),
					{
						style: Primitive.TextPaint.{
							font_size: 7.0,
							font_weight: 700,
							align: Center,
							wrap: NoWrap,
						},
						extra_attrs: [Signals.attr_s("color", props.status.map(presence_fg_token))],
					},
				),
			],
		)
	}

	## Circular avatar rendering initials, a packaged asset, or a decoded raster
	## image with an optional bottom-right [Dashboard.presence_badge].
	avatar : AvatarProps(ctx) -> Elem(ctx)
	avatar = |props| {
		d_u32 = avatar_diameter_u32(props.size)
		d = d_u32.to_f32()
		font_sz = match props.size {
			Xs => 10.0.F32
			Sm => 11.0.F32
			Md => 12.0.F32
			Lg => 15.0.F32
			Xl => 18.0.F32
		}
		a11y_label = { name: props.name, presence: props.presence }.Signals.Signal.map(
			|{ name, presence }| match presence {
				NoPresence => name
				Presence(st) => "${name}, ${presence_label(st)}"
			},
		)
		circle_content = match props.source {
			Initials => Primitive.static_text(
				props.name.map(Dashboard.initials),
				{
					style: Primitive.TextPaint.{
						font_size: font_sz,
						font_weight: 600,
						align: Center,
						wrap: NoWrap,
					},
					extra_attrs: [Signals.attr_s("color", props.name.map(avatar_text_token))],
				},
			)
			Asset(path) => FluentLayout.hosted_asset_image(path, { description: Decorative, width: d_u32, height: d_u32, fit: Contain })
			Photo(img) => raster_image(img, { width: d_u32, height: d_u32, fit: Contain })
		}
		circle = Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Row,
					align: Center,
					justify: Center,
					w: Px(d),
					h: Px(d),
					shrink: 0.0,
				},
				paint: Primitive.Paint.{
					radius: d / 2.0,
					clip: Bool.True,
				},
				extra_attrs: [Signals.attr_s("fill", props.name.map(avatar_fill_token))],
			},
			[circle_content],
		)
		presence_overlay = Signals.when(
			props.presence.map(|p| p != NoPresence),
			|| Primitive.static_box(
				{
					layout: Primitive.Layout.{
						pos: Absolute,
						inset: Primitive.Insets.{ top: Auto, right: Px(-1.0), bottom: Px(-1.0), left: Auto },
					},
				},
				[
					Dashboard.presence_badge({
						status: props.presence.map(
							|p| match p {
								NoPresence => Unknown
								Presence(st) => st
							},
						),
						size: props.size,
					}),
				],
			),
			|| SignalsUi.empty(),
		)
		Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Stack,
					w: Px(d),
					h: Px(d),
					shrink: 0.0,
				},
				a11y: Primitive.A11y.{ role: Role(Image) },
				extra_attrs: [
					Signals.attr("spec-kind", "avatar"),
					Signals.attr_s("a11y-name", a11y_label),
				],
			},
			[circle, presence_overlay],
		)
	}

	## Horizontal identity lockup pairing [Dashboard.avatar] with stacked name,
	## secondary role/email, and optional tertiary status line.
	persona : PersonaProps(ctx) -> Elem(ctx)
	persona = |props| {
		av = Dashboard.avatar({
			name: props.name,
			source: props.source,
			size: props.size,
			presence: props.presence,
		})
		match props.text_position {
			AvatarOnly => av
			TextAfter => Primitive.static_box(
				{
					layout: Primitive.Layout.{ dir: Row, align: Center, gap_token: "@space.gap" },
					extra_attrs: [Signals.attr("spec-kind", "persona")],
				},
				[
					av,
					Primitive.static_box(
						{ layout: Primitive.Layout.{ dir: Column, align: Start, gap: 1.0, min_w: Px(0.0) } },
						[
							Primitive.static_text(
								props.name,
								{ style: Primitive.TextPaint.{ text_style: "body-strong", text_tone: "primary", wrap: Ellipsis } },
							),
							Signals.when(
								props.secondary.map(|s| !s.is_empty()),
								|| Primitive.static_text(
									props.secondary,
									{ style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary", wrap: Ellipsis } },
								),
								|| SignalsUi.empty(),
							),
							Signals.when(
								props.tertiary.map(|t| !t.is_empty()),
								|| Primitive.static_text(
									props.tertiary,
									{ style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary", wrap: Ellipsis } },
								),
								|| SignalsUi.empty(),
							),
						],
					),
				],
			)
		}
	}

	# --- RichTooltip & TeachingTip ---

	## Configuration for [Dashboard.rich_tooltip].
	RichTooltipProps(ctx) := {
		title : Signal(ctx, Str),
		description : Signal(ctx, Str),
		shortcut : Str ?? "",
		footer : Elem(ctx) ?? SignalsUi.empty(),
		placement : FluentOverlays.Placement ?? Top,
	}

	## Structured non-modal hover/focus tooltip card with title, body, optional
	## keyboard shortcut badge, and optional footer element.
	rich_tooltip : RichTooltipProps(ctx), Elem(ctx) -> Elem(ctx)
	rich_tooltip = |props, owner| {
		shortcut_elem = if props.shortcut.is_empty() {
			SignalsUi.empty()
		} else {
			keycap_pill(props.shortcut)
		}
		surface = Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Column,
					align: Stretch,
					gap: 6.0,
					pos: Absolute,
					pad: Primitive.edges_all(12.0),
					max_w: Px(320.0),
				},
				paint: Primitive.Paint.{
					fill_token: "@tooltip.fill",
					border_token: "@tooltip.border",
					border_width: Uniform(1.0),
					radius: 6.0,
				},
				a11y: Primitive.A11y.{ role: Role(Tooltip) },
				extra_attrs: [
					Signals.attr("overlay-kind", "tooltip"),
					Signals.attr("overlay-open", "false"),
					Signals.attr("overlay-placement", FluentOverlays.encode_placement(props.placement)),
					Signals.attr("overlay-backdrop", "acrylic"),
					Signals.attr("spec-kind", "rich-tooltip"),
					Signals.attr("tooltip-trigger", "automatic"),
					Signals.attr("tooltip-delay-ms", "600"),
					Signals.attr("tooltip-reshow-ms", "300"),
					Signals.attr("tooltip-hide-ms", "150"),
					Signals.attr_s("a11y-name", props.title),
				],
			},
			[
				Primitive.static_box(
					{ layout: Primitive.Layout.{ dir: Row, align: Center, justify: Between, gap: 8.0 } },
					[
						Primitive.static_text(
							props.title,
							{ style: Primitive.TextPaint.{ text_style: "body-strong", color_token: "@tooltip.text", wrap: Wrap } },
						),
						shortcut_elem,
					],
				),
				Primitive.static_text(
					props.description,
					{ style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary", wrap: Wrap } },
				),
				props.footer,
			],
		)
		Primitive.static_box(
			{ extra_attrs: [Signals.attr("spec-kind", "tooltip-owner")] },
			[owner, surface],
		)
	}

	## Configuration for [Dashboard.teaching_tip].
	TeachingTipProps(ctx) := {
		open : Signal(ctx, Bool),
		on_close : HandlerOf(ctx, {}),
		title : Signal(ctx, Str),
		subtitle : Signal(ctx, Str),
		icon : Signal(ctx, IconInternal.CommandIcon) ?? Signals.const(NoIcon),
		hero : Elem(ctx) ?? SignalsUi.empty(),
		placement : FluentOverlays.Placement ?? BottomStart,
		light_dismiss : Bool ?? Bool.False,
		primary_action : [NoAction, Action({ label : Str, on_press : HandlerOf(ctx, Signals.Click) })] ?? NoAction,
		secondary_action : [NoAction, Action({ label : Str, on_press : HandlerOf(ctx, Signals.Click) })] ?? NoAction,
	}

	## Anchored Fluent 2 `TeachingTip` callout for onboarding and feature
	## discovery.
	teaching_tip : TeachingTipProps(ctx), Elem(ctx) -> Elem(ctx)
	teaching_tip = |props, anchor| {
		close_click = props.on_close.from_payload_by(Signals.const({}), |_, _| {})
		primary_btn = match props.primary_action {
			NoAction => SignalsUi.empty()
			Action({ label, on_press }) => FluentControls.hosted_button(Signals.const(label), { on_press, emphasis: Accent })
		}
		secondary_btn = match props.secondary_action {
			NoAction => SignalsUi.empty()
			Action({ label, on_press }) => FluentControls.hosted_button(Signals.const(label), { on_press, emphasis: Subtle })
		}
		has_primary = match props.primary_action {
			NoAction => Bool.False
			Action(_) => Bool.True
		}
		has_secondary = match props.secondary_action {
			NoAction => Bool.False
			Action(_) => Bool.True
		}
		has_actions = has_primary or has_secondary
		actions_row = if has_actions {
			Primitive.static_box(
				{ layout: Primitive.Layout.{ dir: Row, align: Center, justify: End, gap: 8.0, pad: Primitive.Edges.{ top: 6.0, right: 0.0, bottom: 0.0, left: 0.0 } } },
				[secondary_btn, primary_btn],
			)
		} else {
			SignalsUi.empty()
		}
		tip_body = Primitive.static_box(
			{
				layout: Primitive.Layout.{ dir: Column, align: Stretch, gap: 8.0, max_w: Px(336.0) },
				a11y: Primitive.A11y.{ role: Role(Dialog) },
				extra_attrs: [
					Signals.attr("spec-kind", "teaching-tip"),
					Signals.attr_s("a11y-name", props.title),
				],
			},
			[
				props.hero,
				Primitive.static_box(
					{ layout: Primitive.Layout.{ dir: Row, align: Start, justify: Between, gap: 8.0 } },
					[
						Primitive.static_box(
							{ layout: Primitive.Layout.{ dir: Row, align: Center, gap: 8.0, grow: 1.0, min_w: Px(0.0) } },
							[
								command_icon_elem(props.icon, 16.0, "@text.accent"),
								Primitive.static_text(
									props.title,
									{ style: Primitive.TextPaint.{ text_style: "body-strong", text_tone: "primary", wrap: Wrap } },
								),
							],
						),
						icon_close_button("Close tip", close_click),
					],
				),
				Primitive.static_text(
					props.subtitle,
					{ style: Primitive.TextPaint.{ text_style: "body", text_tone: "secondary", wrap: Wrap } },
				),
				actions_row,
			],
		)
		flyout_dismiss = if props.light_dismiss {
			props.on_close
		} else {
			props.on_close.from_payload_by(Signals.const({}), |_, _| {})
		}
		Primitive.static_box(
			{ extra_attrs: [Signals.attr("spec-kind", "teaching-tip-anchor")] },
			[
				anchor,
				FluentOverlays.hosted_flyout(
					{
						open: props.open,
						on_dismiss: flyout_dismiss,
						label: props.title,
						placement: props.placement,
					},
					tip_body,
				),
			],
		)
	}

	# =========================================================================
	# Interactive Fluent 2 Status Bar
	# =========================================================================

	## One leading or trailing segment inside [Dashboard.status_bar].
	StatusPart(ctx) := {
		text : Signal(ctx, Str),
		width : U32 ?? 128,
		tone : Signal(ctx, SignalsUi.SemanticTone) ?? Signals.const(Secondary),
		dot : Signal(ctx, [NoDot, Dot(SignalsUi.SemanticTone)]) ?? Signals.const(NoDot),
		progress : Signal(ctx, [NoInlineProgress, InlineProgress(SignalsUi.Progress)]) ?? Signals.const(NoInlineProgress),
		badge : Signal(ctx, Str) ?? Signals.const(""),
		on_press : [StaticPane, OnPress(HandlerOf(ctx, Signals.Click))] ?? StaticPane,
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Configuration for [Dashboard.status_bar].
	StatusBarProps(ctx) := {
		text : Signal(ctx, Str),
		leading : List(StatusPart(ctx)) ?? [],
		trailing : List(StatusPart(ctx)) ?? [],
	}

	## Single-surface interactive Fluent 2 status bar scaled by `@size.status-bar-h`,
	## supporting clickable segments, semantic status dots, inline progress bars,
	## and badge pills. Pass inside `SignalsUi.window({ status_bar: StatusBar(Dashboard.status_bar(...)) }, content)`.
	status_bar : StatusBarProps(ctx) -> Elem(ctx)
	status_bar = |props| {
		leading_views = fresh_map(props.leading, render_status_part)
		trailing_views = fresh_map(props.trailing, render_status_part)
		primary_pane = Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Row,
					align: Center,
					grow: 1.0,
					shrink: 1.0,
					min_w: Px(72.0),
					pad: Primitive.Edges.{ top: 0.0, right: 6.0, bottom: 0.0, left: 2.0 },
				},
				paint: Primitive.Paint.{ clip: Bool.True },
				extra_attrs: [
					Signals.attr("spec-kind", "status-part"),
					Signals.attr("spec-status-primary", "true"),
					Signals.attr_s("spec-text", props.text),
				],
			},
			[
				Primitive.static_text(
					props.text,
					{
						style: Primitive.TextPaint.{
							text_style: "caption",
							text_tone: "secondary",
							wrap: Ellipsis,
						},
					},
				),
			],
		)
		Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Row,
					align: Center,
					gap: 4.0,
					w: Pct(100.0),
					min_h_token: "@size.status-bar-h",
					shrink: 0.0,
					pad: Primitive.Edges.{ top: 0.0, right: 10.0, bottom: 0.0, left: 10.0 },
				},
				paint: Primitive.Paint.{
					fill_token: "@layer.default",
					border_token: "@stroke.divider",
					border_width: PerEdge(Primitive.Edges.{ top: 1.0, right: 0.0, bottom: 0.0, left: 0.0 }),
					clip: Bool.True,
				},
				a11y: Primitive.A11y.{ role: Role(Status), landmark: Bool.True, name: "Status bar" },
				extra_attrs: [Signals.attr("spec-kind", "status-bar")],
			},
			leading_views.append(primary_pane).concat(trailing_views),
		)
	}
}

# =============================================================================
# Private Helpers
# =============================================================================

bp_query_medium : Str
bp_query_medium = "(min-width: 640px)"

bp_query_expanded : Str
bp_query_expanded = "(min-width: 1008px)"

bp_query_wide : Str
bp_query_wide = "(min-width: 1440px)"

flags_for_breakpoint : Dashboard.Breakpoint -> Dashboard.BreakpointFlags
flags_for_breakpoint = |bp| match bp {
	Compact => Dashboard.BreakpointFlags.{ is_medium_or_up: Bool.False, is_expanded_or_up: Bool.False, is_wide_or_up: Bool.False }
	Medium => Dashboard.BreakpointFlags.{ is_medium_or_up: Bool.True, is_expanded_or_up: Bool.False, is_wide_or_up: Bool.False }
	Expanded => Dashboard.BreakpointFlags.{ is_medium_or_up: Bool.True, is_expanded_or_up: Bool.True, is_wide_or_up: Bool.False }
	Wide => Dashboard.BreakpointFlags.{ is_medium_or_up: Bool.True, is_expanded_or_up: Bool.True, is_wide_or_up: Bool.True }
}

density_attr_value : SignalsUi.Density -> [Compact, Standard, Comfortable, Inherit]
density_attr_value = |density| match density {
	Compact => Compact
	Standard => Standard
	Comfortable => Comfortable
}

bool_word : Bool -> Str
bool_word = |v| if (v) "true" else "false"

## Always allocate a fresh list (never reusing the input buffer in place) to
## stay immune to LLVM list-reuse aliasing on boxed closures / Elems.
fresh_map : List(a), (a -> b) -> List(b)
fresh_map = |items, f| {
	var $out = List.with_capacity(items.len())
	for item in items {
		$out = $out.append(f(item))
	}
	$out
}

indexed_map : List(a), (U64, a -> b) -> List(b)
indexed_map = |items, f| {
	var $out = List.with_capacity(items.len())
	var $idx = 0.U64
	for item in items {
		$out = $out.append(f($idx, item))
		$idx = $idx + 1
	}
	$out
}

slice_list : List(a), U64, U64 -> List(a)
slice_list = |items, start, end| {
	if end <= start {
		return []
	}
	var $out = List.with_capacity(end - start)
	var $i = start
	while $i < end and $i < items.len() {
		match items.get($i) {
			Ok(v) => {
				$out = $out.append(v)
			}
			Err(_) => {}
		}
		$i = $i + 1
	}
	$out
}

u32_range : U32, U32 -> List(U32)
u32_range = |lo, hi| {
	if hi < lo {
		return []
	}
	var $out = List.with_capacity((hi - lo + 1).to_u64())
	var $n = lo
	while $n <= hi {
		$out = $out.append($n)
		if $n == hi {
			return $out
		}
		$n = $n + 1
	}
	$out
}

glyph_text : IconInternal.Glyph -> Str
glyph_text = |glyph| match glyph {
	Add => "\u(E710)"
	Back => "\u(E72B)"
	Calendar => "\u(E787)"
	Check => "\u(E73E)"
	ChevronDown => "\u(E70D)"
	ChevronRight => "\u(E76C)"
	ChevronUp => "\u(E70E)"
	Close => "\u(E711)"
	Copy => "\u(E8C8)"
	Delete => "\u(E74D)"
	Download => "\u(E896)"
	Edit => "\u(E70F)"
	Error => "\u(E783)"
	Eye => "\u(E890)"
	File => "\u(E8A5)"
	Filter => "\u(E71C)"
	Folder => "\u(E8B7)"
	Forward => "\u(E72A)"
	Home => "\u(E80F)"
	Info => "\u(E946)"
	Link => "\u(E71B)"
	Lock => "\u(E72E)"
	Mail => "\u(E715)"
	Menu => "\u(E700)"
	More => "\u(E712)"
	Refresh => "\u(E72C)"
	Save => "\u(E74E)"
	Search => "\u(E721)"
	Settings => "\u(E713)"
	Star => "\u(E734)"
	Upload => "\u(E898)"
	Warning => "\u(E7BA)"
	Codepoint(_) => "\u(E734)"
}

glyph_elem : IconInternal.Glyph, F32, Str -> Elem(ctx)
glyph_elem = |glyph, size, color_token| Primitive.static_text_literal(
	glyph_text(glyph),
	{
		layout: Primitive.Layout.{ w: Px(size), h: Px(size), shrink: 0.0 },
		style: Primitive.TextPaint.{
			font_family: "Segoe Fluent Icons",
			font_size: size,
			color_token,
			align: Center,
			wrap: NoWrap,
		},
		a11y: Primitive.A11y.{ hidden: Bool.True },
	},
)

command_icon_elem : Signal(ctx, IconInternal.CommandIcon), F32, Str -> Elem(ctx)
command_icon_elem = |icon_sig, size, color_token| Signals.when(
	icon_sig.map(
		|ic| match ic {
			NoIcon => Bool.False
			_ => Bool.True
		},
	),
	|| Primitive.static_text(
		icon_sig.map(
			|ic| match ic {
				IconGlyph(g) => glyph_text(g)
				_ => ""
			},
		),
		{
			layout: Primitive.Layout.{ w: Px(size), h: Px(size), shrink: 0.0 },
			style: Primitive.TextPaint.{
				font_family: "Segoe Fluent Icons",
				font_size: size,
				color_token,
				align: Center,
				wrap: NoWrap,
			},
			a11y: Primitive.A11y.{ hidden: Bool.True },
		},
	),
	|| SignalsUi.empty(),
)

command_icon_elem_s : Signal(ctx, IconInternal.CommandIcon), F32, Signal(ctx, Str) -> Elem(ctx)
command_icon_elem_s = |icon_sig, size, color_sig| Signals.when(
	icon_sig.map(
		|ic| match ic {
			NoIcon => Bool.False
			_ => Bool.True
		},
	),
	|| Primitive.static_text(
		icon_sig.map(
			|ic| match ic {
				IconGlyph(g) => glyph_text(g)
				_ => ""
			},
		),
		{
			layout: Primitive.Layout.{ w: Px(size), h: Px(size), shrink: 0.0 },
			style: Primitive.TextPaint.{
				font_family: "Segoe Fluent Icons",
				font_size: size,
				align: Center,
				wrap: NoWrap,
			},
			a11y: Primitive.A11y.{ hidden: Bool.True },
			extra_attrs: [Signals.attr_s("color", color_sig)],
		},
	),
	|| SignalsUi.empty(),
)

icon_close_button : Str, HandlerOf(ctx, Signals.Click) -> Elem(ctx)
icon_close_button = |a11y_name, on_click| Primitive.static_box(
	{
		layout: Primitive.Layout.{
			dir: Row,
			align: Center,
			justify: Center,
			w: Px(28.0),
			h: Px(28.0),
			shrink: 0.0,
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
		},
		a11y: Primitive.A11y.{ role: Role(Button), name: a11y_name },
		input: {
			focusable: Focusable,
			on_click: OnClick(on_click),
		},
		extra_attrs: [Signals.attr("spec-kind", "icon-close-button")],
	},
	[glyph_elem(Close, 10.0, "@text.secondary")],
)

keycap_pill : Str -> Elem(ctx)
keycap_pill = |label| Primitive.static_box(
	{
		layout: Primitive.Layout.{
			pad: Primitive.Edges.{ top: 1.0, right: 6.0, bottom: 1.0, left: 6.0 },
			shrink: 0.0,
		},
		paint: Primitive.Paint.{
			fill_token: "@control.alt.secondary",
			border_token: "@stroke.control.default",
			border_width: Uniform(1.0),
			radius: 4.0,
		},
	},
	[
		Primitive.static_text_literal(
			label,
			{ style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary", wrap: NoWrap } },
		),
	],
)

# --- NavigationView internals ---

lift_nav_item : Dashboard.NavItemProps(ctx) -> Dashboard.NavItemProps(Signals.In(ctx, s))
lift_nav_item = |item| Dashboard.NavItemProps.{
	key: item.key,
	label: item.label.lift(),
	icon: item.icon,
	badge: item.badge.lift(),
	enabled: item.enabled.lift(),
	tooltip: item.tooltip.lift(),
}

lift_nav_entries : List(Dashboard.NavEntry(ctx)) -> List(Dashboard.NavEntry(Signals.In(ctx, s)))
lift_nav_entries = |entries| fresh_map(
	entries,
	|entry| match entry {
		Item(it) => Item(lift_nav_item(it))
		Group(g) => Group(
			Dashboard.NavGroupProps.{
				key: g.key,
				label: g.label.lift(),
				icon: g.icon,
				children: fresh_map(g.children, lift_nav_item),
				expanded_by_default: g.expanded_by_default,
			},
		)
		Header(h) => Header(h.lift())
		Separator => Separator
	},
)

nav_separator_view : () -> Elem(ctx)
nav_separator_view = || Primitive.static_box(
	{
		layout: Primitive.Layout.{
			w: Pct(100.0),
			h: Px(1.0),
			layout_margin: Primitive.Edges.{ top: 4.0, right: 6.0, bottom: 4.0, left: 6.0 },
			shrink: 0.0,
		},
		paint: Primitive.Paint.{ fill_token: "@stroke.divider" },
	},
	[],
)

nav_badge_view : Signal(ctx, Dashboard.NavBadge), Bool -> Elem(ctx)
nav_badge_view = |badge_sig, compact| Signals.when(
	badge_sig.map(|b| b != NoBadge),
	||
		if compact {
			Primitive.static_box(
				{
					layout: Primitive.Layout.{
						pos: Absolute,
						inset: Primitive.Insets.{ top: Px(4.0), right: Px(4.0), bottom: Auto, left: Auto },
						w: Px(6.0),
						h: Px(6.0),
					},
					paint: Primitive.Paint.{ radius: 3.0 },
					extra_attrs: [Signals.attr_s("fill", badge_sig.map(nav_badge_dot_token))],
				},
				[],
			)
		} else {
			Primitive.static_box(
				{
					layout: Primitive.Layout.{
						dir: Row,
						align: Center,
						pad: Primitive.Edges.{ top: 1.0, right: 6.0, bottom: 1.0, left: 6.0 },
						shrink: 0.0,
					},
					paint: Primitive.Paint.{ radius: 8.0 },
					extra_attrs: [Signals.attr_s("fill", badge_sig.map(nav_badge_fill_token))],
				},
				[
					Primitive.static_text(
						badge_sig.map(nav_badge_text),
						{
							style: Primitive.TextPaint.{ text_style: "caption", numerals: Tabular, wrap: NoWrap },
							extra_attrs: [Signals.attr_s("color", badge_sig.map(nav_badge_text_token))],
						},
					),
				],
			)
		},
	|| SignalsUi.empty(),
)

nav_badge_text : Dashboard.NavBadge -> Str
nav_badge_text = |badge| match badge {
	NoBadge => ""
	Count(n) => n.to_str()
	Dot(_) => " "
	Label(s) => s
}

nav_badge_dot_token : Dashboard.NavBadge -> Str
nav_badge_dot_token = |badge| match badge {
	Dot(tone) => semantic_accent_token(tone)
	_ => "@accent.default"
}

nav_badge_fill_token : Dashboard.NavBadge -> Str
nav_badge_fill_token = |badge| match badge {
	Dot(tone) => semantic_accent_token(tone)
	_ => "@badge.accent.fill"
}

nav_badge_text_token : Dashboard.NavBadge -> Str
nav_badge_text_token = |badge| match badge {
	Dot(_) => "@text.on-accent"
	_ => "@badge.accent.text"
}

nav_item_view : Dashboard.NavItemProps(ctx), Signal(ctx, Str), HandlerOf(ctx, Str), Bool, [NoOverlayClose, CloseOnSelect(HandlerOf(ctx, Signals.Click))] -> Elem(ctx)
nav_item_view = |item, selected, on_select, compact, overlay_close| {
	is_sel = selected.map(|s| s == item.key)
	base_click = on_select.from_payload_by(item.enabled, |en, _| if (en) item.key else "")
	on_click = match overlay_close {
		NoOverlayClose => base_click
		CloseOnSelect(close_h) => base_click.also(close_h)
	}
	pill = Signals.when(
		is_sel,
		|| Primitive.static_box(
			{
				layout: Primitive.Layout.{
					w: Px(3.0),
					h: Px(16.0),
					shrink: 0.0,
				},
				paint: Primitive.Paint.{
					fill_token: "@accent.default",
					radius: 1.5,
				},
				extra_attrs: [Signals.attr("spec-kind", "nav-active-pill")],
			},
			[],
		),
		|| Primitive.static_box({ layout: Primitive.Layout.{ w: Px(3.0), h: Px(16.0), shrink: 0.0 } }, []),
	)
	row_btn = if compact {
		Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Row,
					align: Center,
					justify: Center,
					w: Px(40.0),
					min_h_token: "@size.nav-item-h",
					gap: 2.0,
				},
				paint: Primitive.Paint.{
					hover_fill: "@subtle.secondary",
					pressed_fill: "@subtle.tertiary",
					border_token: "@subtle.transparent",
					focus_border: "@stroke.focus.outer",
					border_width: Uniform(1.0),
					radius: 4.0,
					cursor: Pointer,
				},
				a11y: Primitive.A11y.{ role: Role(Button) },
				input: {
					focusable: FocusableS(item.enabled),
					on_click: OnClick(on_click),
				},
				extra_attrs: [
					Signals.attr("spec-kind", "nav-item"),
					Signals.attr_s("fill", is_sel.map(|s| if (s) "@subtle.secondary" else "@subtle.transparent")),
					Signals.attr_s("a11y-name", item.label),
					Signals.attr_s("a11y-selected", is_sel.map(bool_word)),
					Signals.attr_s("a11y-disabled", item.enabled.map(|en| bool_word(!en))),
				],
			},
			[
				pill,
				glyph_elem(item.icon, 16.0, "@text.primary"),
				nav_badge_view(item.badge, Bool.True),
			],
		)
	} else {
		Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Row,
					align: Center,
					gap: 10.0,
					w: Pct(100.0),
					min_h_token: "@size.nav-item-h",
					pad: Primitive.Edges.{ top: 4.0, right: 10.0, bottom: 4.0, left: 4.0 },
				},
				paint: Primitive.Paint.{
					hover_fill: "@subtle.secondary",
					pressed_fill: "@subtle.tertiary",
					border_token: "@subtle.transparent",
					focus_border: "@stroke.focus.outer",
					border_width: Uniform(1.0),
					radius: 4.0,
					cursor: Pointer,
				},
				a11y: Primitive.A11y.{ role: Role(Button) },
				input: {
					focusable: FocusableS(item.enabled),
					on_click: OnClick(on_click),
				},
				extra_attrs: [
					Signals.attr("spec-kind", "nav-item"),
					Signals.attr_s("fill", is_sel.map(|s| if (s) "@subtle.secondary" else "@subtle.transparent")),
					Signals.attr_s("a11y-name", item.label),
					Signals.attr_s("a11y-selected", is_sel.map(bool_word)),
					Signals.attr_s("a11y-disabled", item.enabled.map(|en| bool_word(!en))),
				],
			},
			[
				pill,
				glyph_elem(item.icon, 16.0, "@text.primary"),
				Primitive.static_text(
					item.label,
					{
						layout: Primitive.Layout.{ grow: 1.0, min_w: Px(0.0) },
						style: Primitive.TextPaint.{ text_style: "body", text_tone: "primary", wrap: Ellipsis },
					},
				),
				nav_badge_view(item.badge, Bool.False),
			],
		)
	}
	tip_sig = if compact {
		{ tip: item.tooltip, label: item.label }.Signals.Signal.map(|{ tip, label }| if (tip.is_empty()) label else tip)
	} else {
		item.tooltip
	}
	FluentOverlays.hosted_tooltip({ text: tip_sig, placement: Right }, row_btn)
}

nav_items_state : List(Dashboard.NavEntry(ctx)), Signal(ctx, Str), HandlerOf(ctx, Str), Bool, Signal(ctx, {}), [NoOverlayClose, CloseOnSelect(HandlerOf(ctx, Signals.Click))] -> Elem(ctx)
nav_items_state = |entries, selected, on_select, compact, _unused, overlay_close| {
	elems = fresh_map(
		entries,
		|entry| match entry {
			Item(it) => nav_item_view(it, selected, on_select, compact, overlay_close)
			Header(title) =>
				if compact {
					SignalsUi.empty()
				} else {
					Primitive.static_text(
						title,
						{
							layout: Primitive.Layout.{
								pad: Primitive.Edges.{ top: 8.0, right: 10.0, bottom: 2.0, left: 12.0 },
							},
							style: Primitive.TextPaint.{ text_style: "caption", text_tone: "secondary", wrap: Ellipsis },
						},
					)
				}
			Separator => nav_separator_view()
			Group(group) => Signals.state(
				if (compact) Bool.False else group.expanded_by_default,
				|open_st| {
					open_sig = open_st.signal()
					toggle = open_st.set_value(|was, _| !was)
					close_fly_dismiss = open_st.set_value(|_, _| Bool.False)
					close_fly_click = open_st.set_value(|_, _| Bool.False)
					sel_l = selected.lift()
					on_sel_l = on_select.lift()
					label_l = group.label.lift()
					children_l = fresh_map(group.children, lift_nav_item)
					close_l = match overlay_close {
						NoOverlayClose => NoOverlayClose
						CloseOnSelect(h) => CloseOnSelect(h.lift())
					}
					if compact {
						trigger = Primitive.static_box(
							{
								layout: Primitive.Layout.{
									dir: Row,
									align: Center,
									justify: Center,
									w: Px(40.0),
									min_h_token: "@size.nav-item-h",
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
								},
								a11y: Primitive.A11y.{ role: Role(Button) },
								input: {
									focusable: Focusable,
									on_click: OnClick(toggle),
								},
								extra_attrs: [
									Signals.attr("spec-kind", "nav-group"),
									Signals.attr_s("a11y-name", label_l),
									Signals.attr_s("a11y-expanded", open_sig.map(bool_word)),
								],
							},
							[glyph_elem(group.icon, 16.0, "@text.primary")],
						)
						flyout_items = fresh_map(
							children_l,
							|child| nav_item_view(child, sel_l, on_sel_l, Bool.False, CloseOnSelect(close_fly_click)),
						)
						Primitive.static_box(
							{ layout: Primitive.Layout.{ dir: Column, align: Center } },
							[
								FluentOverlays.hosted_tooltip({ text: label_l, placement: Right }, trigger),
								FluentOverlays.hosted_flyout(
									{
										open: open_sig,
										on_dismiss: close_fly_dismiss,
										label: label_l,
										placement: RightStart,
									},
									Primitive.static_box(
										{ layout: Primitive.Layout.{ dir: Column, align: Stretch, gap: 2.0, min_w: Px(180.0) } },
										flyout_items,
									),
								),
							],
						)
					} else {
						header_btn = Primitive.static_box(
							{
								layout: Primitive.Layout.{
									dir: Row,
									align: Center,
									gap: 10.0,
									w: Pct(100.0),
									min_h_token: "@size.nav-item-h",
									pad: Primitive.Edges.{ top: 4.0, right: 10.0, bottom: 4.0, left: 10.0 },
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
								},
								a11y: Primitive.A11y.{ role: Role(Button) },
								input: {
									focusable: Focusable,
									on_click: OnClick(toggle),
								},
								extra_attrs: [
									Signals.attr("spec-kind", "nav-group"),
									Signals.attr_s("a11y-name", label_l),
									Signals.attr_s("a11y-expanded", open_sig.map(bool_word)),
								],
							},
							[
								glyph_elem(group.icon, 16.0, "@text.primary"),
								Primitive.static_text(
									label_l,
									{
										layout: Primitive.Layout.{ grow: 1.0, min_w: Px(0.0) },
										style: Primitive.TextPaint.{ text_style: "body", text_tone: "primary", wrap: Ellipsis },
									},
								),
								Primitive.static_text(
									open_sig.map(|o| if (o) glyph_text(ChevronUp) else glyph_text(ChevronDown)),
									{
										style: Primitive.TextPaint.{
											font_family: "Segoe Fluent Icons",
											font_size: 10.0,
											color_token: "@text.secondary",
											wrap: NoWrap,
										},
										a11y: Primitive.A11y.{ hidden: Bool.True },
									},
								),
							],
						)
						child_views = fresh_map(
							children_l,
							|child| nav_item_view(child, sel_l, on_sel_l, Bool.False, close_l),
						)
						Primitive.static_box(
							{ layout: Primitive.Layout.{ dir: Column, align: Stretch, gap: 2.0 } },
							[
								header_btn,
								Signals.when(
									open_sig,
									|| Primitive.static_box(
										{
											layout: Primitive.Layout.{
												dir: Column,
												align: Stretch,
												gap: 2.0,
												pad: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 0.0, left: 16.0 },
											},
										},
										child_views,
									),
									|| SignalsUi.empty(),
								),
							],
						)
					}
				},
			)
		},
	)
	Primitive.static_box(
		{
			layout: Primitive.Layout.{
				dir: Column,
				align: if (compact) Center else Stretch,
				gap: 2.0,
				w: Pct(100.0),
			},
		},
		elems,
	)
}

# --- Breadcrumb internals ---

mark_breadcrumb_rows : List(Dashboard.BreadcrumbItem), Bool -> List({ item : Dashboard.BreadcrumbItem, is_last : Bool })
mark_breadcrumb_rows = |items, last_is_terminal| {
	n = items.len()
	indexed_map(items, |idx, item| { item, is_last: last_is_terminal and idx + 1 == n })
}

# --- MenuItem lifting ---

lift_menu_items : List(FluentOverlays.MenuItem(ctx)) -> List(FluentOverlays.MenuItem(Signals.In(ctx, s)))
lift_menu_items = |items| fresh_map(items, lift_menu_item)

lift_menu_item : FluentOverlays.MenuItem(ctx) -> FluentOverlays.MenuItem(Signals.In(ctx, s))
lift_menu_item = |item| match item {
	MenuAction(act) => MenuAction({
		key: act.key,
		label: act.label.lift(),
		on_select: act.on_select.lift(),
		shortcut: act.shortcut,
		icon: act.icon,
		enabled: act.enabled.lift(),
	})
	MenuToggle(tog) => MenuToggle({
		key: tog.key,
		label: tog.label.lift(),
		checked: tog.checked.lift(),
		on_toggle: tog.on_toggle.lift(),
		shortcut: tog.shortcut,
		enabled: tog.enabled.lift(),
	})
	MenuSubmenu(sub) => MenuSubmenu({
		key: sub.key,
		label: sub.label.lift(),
		items: lift_menu_items(sub.items),
		icon: sub.icon,
		enabled: sub.enabled.lift(),
	})
	MenuSeparator => MenuSeparator
}

# --- CommandBar internals ---

count_non_separator_commands : List(Dashboard.CommandBarItem(ctx)) -> U32
count_non_separator_commands = |items| {
	var $count = 0.U32
	for item in items {
		match item {
			Separator => {}
			_ => {
				$count = $count + 1
			}
		}
	}
	$count
}

partition_command_bar : List(Dashboard.CommandBarItem(ctx)), U32 -> { inline_items : List(Dashboard.CommandBarItem(ctx)), overflow_items : List(FluentOverlays.MenuItem(ctx)) }
partition_command_bar = |items, limit| {
	var $inline = []
	var $overflow = []
	var $seen = 0.U32
	for item in items {
		match item {
			Separator => {
				if $seen < limit and !$inline.is_empty() {
					$inline = $inline.append(Separator)
				} else if $seen >= limit {
					$overflow = $overflow.append(MenuSeparator)
				}
			}
			_ => {
				if $seen < limit {
					$inline = $inline.append(item)
				} else {
					$overflow = $overflow.append(command_item_to_menu(item))
				}
				$seen = $seen + 1
			}
		}
	}
	# Trim any trailing separator from inline list.
	trimmed_inline = match $inline.last() {
		Ok(Separator) => $inline.take_first($inline.len() - 1)
		_ => $inline
	}
	{ inline_items: trimmed_inline, overflow_items: $overflow }
}

command_item_to_menu : Dashboard.CommandBarItem(ctx) -> FluentOverlays.MenuItem(ctx)
command_item_to_menu = |item| match item {
	Command(c) => MenuAction({
		key: c.key,
		label: c.label,
		on_select: c.on_press.from_payload_by(Signals.const({}), |_, _| { ctrl: Bool.False, alt: Bool.False, shift: Bool.False, meta: Bool.False, link: NoLink }),
		shortcut: c.shortcut,
		icon: c.icon,
		enabled: c.enabled,
	})
	Toggle(t) => MenuToggle({
		key: t.key,
		label: t.label,
		checked: t.checked,
		on_toggle: t.on_toggle,
		shortcut: t.shortcut,
		enabled: t.enabled,
	})
	Split(s) => MenuSubmenu({
		key: s.key,
		label: s.label,
		items: s.items,
		icon: s.icon,
		enabled: s.enabled,
	})
	Separator => MenuSeparator
}

command_bar_overflow_button : List(FluentOverlays.MenuItem(ctx)) -> Elem(ctx)
command_bar_overflow_button = |items| Signals.state(
	Bool.False,
	|local| {
		open_sig = local.signal()
		on_click = local.set_value(|open, _| !open)
		on_key = local.set_value(
			|open, ev| match ev {
				Ok(key_ev) if FluentOverlays.is_menu_open_key(key_ev) => Bool.True
				_ => open
			},
		)
		on_a11y = local.set_value(|open, ev| FluentOverlays.apply_menu_button_a11y_action(open, Bool.True, ev))
		on_dismiss = local.set_value(|_, _| Bool.False)
		menu = FluentOverlays.hosted_menu_surface(
			{
				reference: "",
				open: open_sig,
				on_dismiss,
				label: Signals.const("More options"),
				placement: BottomStart,
			},
			lift_menu_items(items),
		)
		Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Row,
					align: Center,
					justify: Center,
					min_w: Px(32.0),
					min_h_token: "@size.control-h",
					pad: Primitive.Edges.{ top: 4.0, right: 8.0, bottom: 4.0, left: 8.0 },
					shrink: 0.0,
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
					transitions: [{ prop: "fill", duration_ms: FluentTokens.brush_transition_ms, ease: EaseOut }],
				},
				a11y: Primitive.A11y.{
					role: Role(Button),
					name: "More options",
					description: "More options",
					actions: [Click, Focus],
				},
				input: {
					focusable: Focusable,
					capture_pointer: CaptureOnPress,
					on_click: OnClick(on_click),
					on_key_down: Handle(on_key),
					on_a11y_action: Handle(on_a11y),
				},
				extra_attrs: [
					Signals.attr("spec-kind", "menu-button"),
					Signals.attr("tooltip", "More options"),
					Signals.attr_s("a11y-expanded", open_sig.map(bool_word)),
				],
			},
			[
				glyph_elem(More, 14.0, "@text.primary"),
				menu,
			],
		)
	},
)

render_command_bar_item : Dashboard.CommandBarItem(ctx), [LabelRight, LabelCollapsed] -> Elem(ctx)
render_command_bar_item = |item, label_pos| match item {
	Separator => Primitive.static_box(
		{
			layout: Primitive.Layout.{
				w: Px(1.0),
				h: Px(20.0),
				layout_margin: Primitive.Edges.{ top: 0.0, right: 2.0, bottom: 0.0, left: 2.0 },
				shrink: 0.0,
			},
			paint: Primitive.Paint.{ fill_token: "@stroke.divider" },
		},
		[],
	)
	Command(c) => {
		btn_title = match label_pos {
			LabelRight => c.label
			LabelCollapsed => Signals.const("")
		}
		tip = match label_pos {
			LabelRight => c.tooltip
			LabelCollapsed => { t: c.tooltip, l: c.label }.Signals.Signal.map(|{ t, l }| if (t.is_empty()) l else t)
		}
		emp : FluentControls.ButtonEmphasis
		emp = match c.emphasis {
			Standard => Standard
			Accent => Accent
			Subtle => Subtle
			Critical => Critical
		}
		FluentControls.hosted_button(
			btn_title,
			{
				on_press: c.on_press,
				enabled: c.enabled,
				icon: Signals.const(c.icon),
				emphasis: emp,
				tooltip: tip,
			},
		)
	}
	Toggle(t) => {
		btn_title = match label_pos {
			LabelRight => t.label
			LabelCollapsed => Signals.const("")
		}
		tip = match label_pos {
			LabelRight => t.tooltip
			LabelCollapsed => { tt: t.tooltip, l: t.label }.Signals.Signal.map(|{ tt, l }| if (tt.is_empty()) l else tt)
		}
		Dashboard.toggle_button(
			btn_title,
			{
				checked: t.checked,
				on_toggle: t.on_toggle,
				icon: Signals.const(t.icon),
				emphasis: Subtle,
				enabled: t.enabled,
				tooltip: tip,
			},
		)
	}
	Split(s) => Dashboard.split_button(
		s.label,
		{
			on_press: s.on_press,
			items: s.items,
			icon: Signals.const(s.icon),
			emphasis: match s.emphasis {
				Accent => Accent
				_ => Standard
			},
			enabled: s.enabled,
		},
	)
}

# --- Fuzzy Matcher Internals ---

ascii_lower_bytes : Str -> List(U8)
ascii_lower_bytes = |s| fresh_map(
	s.to_utf8(),
	|b| if (b >= 65 and b <= 90) b + 32 else b,
)

is_word_sep : U8 -> Bool
is_word_sep = |b| b == 32 or b == 45 or b == 47 or b == 95 or b == 46 or b == 58

recent_rank_bonus : Str, List(Str) -> I32
recent_rank_bonus = |key, recents| {
	var $idx = 0.U64
	for r in recents {
		if r == key {
			return (50 - ($idx.min(10).to_i32_wrap() * 4))
		}
		$idx = $idx + 1
	}
	0
}

# A clock belongs to the keyed row. Its lifetime starts at promotion,
# so a queued card never loses time while waiting for a visible slot.
ToastClock : [Fresh, Running(System.Mark, U32), Paused(U32)]

fresh_clock : ToastClock
fresh_clock = Fresh

sample_clock : ToastClock, { now : System.Mark, paused : Bool, ms : U32 } -> ToastClock
sample_clock = |prior, { now, paused, ms }| match (prior, paused) {
	(Fresh, Bool.False) => Running(now, ms)
	(Fresh, Bool.True) => Paused(ms)
	(Running(start, remaining), Bool.True) => {
		elapsed = now.elapsed_ms_since(start) ?? 0
		Paused(resume_delay(remaining, elapsed))
	}
	(Paused(remaining), Bool.False) => Running(now, remaining.max(1200))
	_ => prior
}

resume_delay : U32, U64 -> U32
resume_delay = |remaining, elapsed| (remaining - elapsed.min(remaining.to_u64()).to_u32_wrap()).max(1200)

toast_duration : Dashboard.ToastSeverity, Dashboard.ToastDuration -> [Sticky, Timed(U32)]
toast_duration = |severity, duration| match duration {
	Sticky => Sticky
	DurationMs(ms) => Timed(ms.max(500))
	Auto => match severity {
		Info | Success => Timed(4000)
		Warning => Timed(6000)
		Critical => Sticky
	}
}

evict_oldest_non_critical : List(Dashboard.ToastItem) -> List(Dashboard.ToastItem)
evict_oldest_non_critical = |items| {
	var $evicted = Bool.False
	var $out = List.with_capacity(items.len())
	for item in items {
		if !$evicted and item.severity != Critical {
			$evicted = Bool.True
		} else {
			$out = $out.append(item)
		}
	}
	if $evicted {
		$out
	} else {
		items.drop_first(1)
	}
}

remove_toasts : Dashboard.ToastQueue, (Dashboard.ToastItem -> Bool) -> Dashboard.ToastQueue
remove_toasts = |queue, matches| promote_backlog(
	Dashboard.ToastQueue.{
		next_id: queue.next_id,
		max_visible: queue.max_visible,
		max_queued: queue.max_queued,
		visible: queue.visible.drop_if(matches),
		backlog: queue.backlog.drop_if(matches),
	},
)

promote_backlog : Dashboard.ToastQueue -> Dashboard.ToastQueue
promote_backlog = |queue| {
	cap = queue.max_visible.to_u64()
	if queue.visible.len() >= cap or queue.backlog.is_empty() {
		return queue
	}
	need = cap - queue.visible.len()
	to_promote = queue.backlog.take_first(need)
	rest_backlog = queue.backlog.drop_first(need)
	Dashboard.ToastQueue.{
		next_id: queue.next_id,
		max_visible: queue.max_visible,
		max_queued: queue.max_queued,
		visible: queue.visible.concat(to_promote),
		backlog: rest_backlog,
	}
}

latest_toast_announcement : List(Dashboard.ToastItem) -> FluentLayout.AnnouncementInput
latest_toast_announcement = |visible| match visible.last() {
	Err(_) => FluentLayout.AnnouncementInput.{ text: "" }
	Ok(toast) => {
		text = if toast.message.is_empty() {
			toast.title
		} else {
			"${toast.title}: ${toast.message}"
		}
		politeness = if (toast.assertive or toast.severity == Critical) Assertive else Polite
		kind = match toast.severity {
			Success => ActionCompleted
			Warning | Critical => ActionAborted
			Info => Other
		}
		FluentLayout.AnnouncementInput.{
			text,
			politeness,
			kind,
			activity: "toast-${toast.id.to_str()}",
		}
	}
}

toast_icon_bg_token : Dashboard.ToastSeverity -> Str
toast_icon_bg_token = |sev| match sev {
	Info => "@infobar.info.icon-bg"
	Success => "@infobar.success.icon-bg"
	Warning => "@infobar.warning.icon-bg"
	Critical => "@infobar.error.icon-bg"
}

toast_icon_fg_token : Dashboard.ToastSeverity -> Str
toast_icon_fg_token = |sev| match sev {
	Info => "@infobar.info.icon-fg"
	Success => "@infobar.success.icon-fg"
	Warning => "@infobar.warning.icon-fg"
	Critical => "@infobar.error.icon-fg"
}

toast_glyph_text : Dashboard.ToastSeverity -> Str
toast_glyph_text = |sev| match sev {
	Info => glyph_text(Info)
	Success => glyph_text(Check)
	Warning => glyph_text(Warning)
	Critical => glyph_text(Error)
}

# --- KPI, Gauge, Semantic Tokens & StatusBar Internals ---

size_spec_dim : SignalsUi.SizeSpec -> Primitive.Dim
size_spec_dim = |spec| match spec {
	Natural => Auto
	Fixed(dip) => Px(dip.to_f32())
	Fill => Pct(100.0)
}

trend_arrow : Dashboard.TrendDirection -> Str
trend_arrow = |dir| match dir {
	Up => "\u(2191)"
	Down => "\u(2193)"
	Flat => "\u(2192)"
}

sentiment_fill_token : Dashboard.TrendSentiment -> Str
sentiment_fill_token = |s| match s {
	Positive => "@badge.success.fill"
	Negative => "@badge.critical.fill"
	Neutral => "@badge.neutral.fill"
}

sentiment_text_token : Dashboard.TrendSentiment -> Str
sentiment_text_token = |s| match s {
	Positive => "@badge.success.text"
	Negative => "@badge.critical.text"
	Neutral => "@badge.neutral.text"
}

semantic_text_token : SignalsUi.SemanticTone -> Str
semantic_text_token = |tone| match tone {
	Primary => "@text.primary"
	Secondary => "@text.secondary"
	Accent => "@text.accent"
	Positive => "@text.success"
	Warning => "@text.warning"
	Critical => "@text.critical"
}

semantic_accent_token : SignalsUi.SemanticTone -> Str
semantic_accent_token = |tone| match tone {
	Primary => "@text.primary"
	Secondary => "@text.secondary"
	Accent => "@accent.default"
	Positive => "@text.success"
	Warning => "@text.warning"
	Critical => "@text.critical"
}

badge_tokens_for_tone : SignalsUi.SemanticTone -> (Str, Str, Str)
badge_tokens_for_tone = |tone| match tone {
	Primary => ("@badge.neutral.fill", "@badge.neutral.border", "@badge.neutral.text")
	Secondary => ("@badge.neutral.fill", "@badge.neutral.border", "@badge.secondary.text")
	Accent => ("@badge.accent.fill", "@badge.accent.border", "@badge.accent.text")
	Positive => ("@badge.success.fill", "@badge.success.border", "@badge.success.text")
	Warning => ("@badge.warning.fill", "@badge.warning.border", "@badge.warning.text")
	Critical => ("@badge.critical.fill", "@badge.critical.border", "@badge.critical.text")
}

interleave_dividers : List(Elem(ctx)) -> List(Elem(ctx))
interleave_dividers = |items| {
	n = items.len()
	var $out = List.with_capacity(if (n == 0) 0 else n * 2 - 1)
	var $i = 0.U64
	for item in items {
		if $i > 0 {
			$out = $out.append(
				Primitive.static_box(
					{
						layout: Primitive.Layout.{ w: Px(1.0), h: Pct(100.0), shrink: 0.0 },
						paint: Primitive.Paint.{ fill_token: "@stroke.divider" },
					},
					[],
				),
			)
		}
		$out = $out.append(item)
		$i = $i + 1
	}
	$out
}

status_dot_view : Signal(ctx, [NoDot, Dot(SignalsUi.SemanticTone)]) -> Elem(ctx)
status_dot_view = |dot_sig| Signals.when(
	dot_sig.map(|d| d != NoDot),
	|| Primitive.static_box(
		{
			layout: Primitive.Layout.{ w: Px(7.0), h: Px(7.0), shrink: 0.0 },
			paint: Primitive.Paint.{ radius: 3.5 },
			a11y: Primitive.A11y.{ hidden: Bool.True },
			extra_attrs: [
				Signals.attr("spec-kind", "status-dot"),
				Signals.attr_s(
					"fill",
					dot_sig.map(
						|d| match d {
							NoDot => "@text.secondary"
							Dot(tone) => semantic_accent_token(tone)
						},
					),
				),
			],
		},
		[],
	),
	|| SignalsUi.empty(),
)

clamp_unit_f32 : F32 -> F32
clamp_unit_f32 = |v|
	if !v.is_finite() or v < 0.0 {
		0.0
	} else if v > 1.0 {
		1.0
	} else {
		v
	}

# --- Avatar & Presence Internals ---

first_ascii_upper : Str -> Str
first_ascii_upper = |s| match s.to_utf8().first() {
	Ok(b) => {
		up = if (b >= 97 and b <= 122) b - 32 else b
		Str.from_utf8([up]) ?? "?"
	}
	Err(_) => "?"
}

avatar_diameter_u32 : Dashboard.AvatarSize -> U32
avatar_diameter_u32 = |size| match size {
	Xs => 24
	Sm => 28
	Md => 32
	Lg => 40
	Xl => 48
}

avatar_tone_index : Str -> U32
avatar_tone_index = |name| {
	var $h = 5381.U64
	for b in name.to_utf8() {
		$h = ($h * 33 + b.to_u64()) % 65521
	}
	($h % 6).to_u32_wrap()
}

avatar_fill_token : Str -> Str
avatar_fill_token = |name| match avatar_tone_index(name) {
	0 => "@badge.accent.fill"
	1 => "@badge.success.fill"
	2 => "@badge.warning.fill"
	3 => "@badge.neutral.fill"
	4 => "@badge.critical.fill"
	_ => "@accent.default"
}

avatar_text_token : Str -> Str
avatar_text_token = |name| match avatar_tone_index(name) {
	0 => "@badge.accent.text"
	1 => "@badge.success.text"
	2 => "@badge.warning.text"
	3 => "@badge.neutral.text"
	4 => "@badge.critical.text"
	_ => "@text.on-accent"
}

presence_fill_token : Dashboard.PresenceStatus -> Str
presence_fill_token = |st| match st {
	Available => "@infobar.success.icon-bg"
	Busy => "@infobar.error.icon-bg"
	Away => "@infobar.warning.icon-bg"
	DoNotDisturb => "@infobar.error.icon-bg"
	Offline => "@control.strong.default"
	Unknown => "@control.strong.default"
}

presence_fg_token : Dashboard.PresenceStatus -> Str
presence_fg_token = |st| match st {
	Available => "@infobar.success.icon-fg"
	Busy => "@infobar.error.icon-fg"
	Away => "@infobar.warning.icon-fg"
	DoNotDisturb => "@infobar.error.icon-fg"
	Offline => "@bg.solid"
	Unknown => "@bg.solid"
}

presence_symbol : Dashboard.PresenceStatus -> Str
presence_symbol = |st| match st {
	Available => "\u(2713)"
	Busy => "\u(2212)"
	Away => "\u(25F7)"
	DoNotDisturb => "\u(2298)"
	Offline => "\u(25CB)"
	Unknown => "?"
}

presence_label : Dashboard.PresenceStatus -> Str
presence_label = |st| match st {
	Available => "Available"
	Busy => "Busy"
	Away => "Away"
	DoNotDisturb => "Do not disturb"
	Offline => "Offline"
	Unknown => "Unknown"
}

# --- StatusBar Internals ---

render_status_part : Dashboard.StatusPart(ctx) -> Elem(ctx)
render_status_part = |part| {
	inline_prog = Signals.when(
		part.progress.map(
			|p| match p {
				NoInlineProgress | InlineProgress(Idle) => Bool.False
				_ => Bool.True
			},
		),
		|| Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Row,
					align: Stretch,
					w: Px(64.0),
					h: Px(4.0),
					shrink: 0.0,
				},
				paint: Primitive.Paint.{
					fill_token: "@progress.track",
					radius: 2.0,
					clip: Bool.True,
				},
			},
			[
				Primitive.static_box(
					{
						layout: Primitive.Layout.{ h: Pct(100.0) },
						paint: Primitive.Paint.{ fill_token: "@progress.fill", radius: 2.0 },
						extra_attrs: [Signals.attr_s("layout-w", part.progress.map(inline_progress_width_pct))],
					},
					[],
				),
			],
		),
		|| SignalsUi.empty(),
	)
	badge_elem = Signals.when(
		part.badge.map(|b| !b.is_empty()),
		|| SignalsUi.badge(part.badge, { tone: part.tone }),
		|| SignalsUi.empty(),
	)
	(pane_role, pane_input, hover_fill, press_fill, border_tok, border_w, focus_border, cursor) = match part.on_press {
		StaticPane => (NoRole, Primitive.StaticInput.{}, "", "", "@stroke.divider", PerEdge(Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 0.0, left: 1.0 }), "", Default)
		OnPress(handler) => (Role(Button), Primitive.StaticInput.{ focusable: Focusable, on_click: OnClick(handler) }, "@subtle.secondary", "@subtle.tertiary", "@subtle.transparent", Uniform(1.0), "@stroke.focus.outer", Pointer)
	}
	pane = Primitive.static_box(
		{
			layout: Primitive.Layout.{
				dir: Row,
				align: Center,
				gap_token: "@space.gap-sm",
				w: Px(part.width.max(24).to_f32()),
				shrink: 0.0,
				pad: Primitive.Edges.{ top: 2.0, right: 6.0, bottom: 2.0, left: 6.0 },
			},
			paint: Primitive.Paint.{
				fill_token: "@subtle.transparent",
				hover_fill,
				pressed_fill: press_fill,
				border_token: border_tok,
				focus_border,
				border_width: border_w,
				radius: 3.0,
				clip: Bool.True,
				cursor,
			},
			a11y: Primitive.A11y.{ role: pane_role },
			input: pane_input,
			extra_attrs: [
				Signals.attr("spec-kind", "status-part"),
				Signals.attr_s("spec-text", part.text),
				Signals.attr_s("a11y-name", part.text),
			],
		},
		[
			status_dot_view(part.dot),
			inline_prog,
			Primitive.static_text(
				part.text,
				{
					layout: Primitive.Layout.{ grow: 1.0, min_w: Px(0.0) },
					style: Primitive.TextPaint.{ text_style: "caption", wrap: Ellipsis },
					extra_attrs: [Signals.attr_s("color", part.tone.map(semantic_text_token))],
				},
			),
			badge_elem,
		],
	)
	FluentOverlays.hosted_tooltip({ text: part.tooltip }, pane)
}

inline_progress_width_pct : [NoInlineProgress, InlineProgress(SignalsUi.Progress)] -> Str
inline_progress_width_pct = |p| match p {
	NoInlineProgress | InlineProgress(Idle) => "0%"
	InlineProgress(Indeterminate) => "45%"
	InlineProgress(Determinate({ completed, total })) =>
		if total == 0 {
			"0%"
		} else {
			pct = (completed.min(total) * 100) // total
			"${pct.to_str()}%"
		}
}

# =============================================================================
# Unit Tests (`expect`)
# =============================================================================

## Breakpoints derive monotonically across all 4 WinUI 3 width classes.
expect [
	Dashboard.breakpoint_from_flags({ is_medium_or_up: Bool.False, is_expanded_or_up: Bool.False }),
	Dashboard.breakpoint_from_flags({ is_medium_or_up: Bool.True, is_expanded_or_up: Bool.False }),
	Dashboard.breakpoint_from_flags({ is_medium_or_up: Bool.True, is_expanded_or_up: Bool.True }),
	Dashboard.breakpoint_from_flags({ is_medium_or_up: Bool.True, is_expanded_or_up: Bool.True, is_wide_or_up: Bool.True }),
] == [Compact, Medium, Expanded, Wide]

## NavigationView Auto mode maps Wide/Expanded -> Expanded, Medium -> Compact, Compact -> Minimal.
expect [
	Dashboard.resolve_nav_mode(Auto, Wide),
	Dashboard.resolve_nav_mode(Auto, Expanded),
	Dashboard.resolve_nav_mode(Auto, Medium),
	Dashboard.resolve_nav_mode(Auto, Compact),
	Dashboard.resolve_nav_mode(Compact, Wide),
] == [Expanded, Expanded, Compact, Minimal, Compact]

## Breadcrumb collapsing keeps root + trailing tail when keep_root is True.
expect {
	items = [
		Dashboard.BreadcrumbItem.{ key: "root", label: "Workspace" },
		Dashboard.BreadcrumbItem.{ key: "org", label: "Production" },
		Dashboard.BreadcrumbItem.{ key: "reg", label: "US-East-1" },
		Dashboard.BreadcrumbItem.{ key: "cl", label: "Cluster-04" },
		Dashboard.BreadcrumbItem.{ key: "pod", label: "Pod-09" },
	]
	collapsed = Dashboard.collapse_breadcrumbs(items, 3, Bool.True)
	collapsed.leading.len() == 1
		and collapsed.overflow.len() == 2
		and collapsed.trailing.len() == 2
}

## Fuzzy matcher ranks exact prefix > word-boundary > scattered subsequence and rejects non-matches.
expect {
	prefix = Dashboard.fuzzy_score("dark", "Dark Mode")
	boundary = Dashboard.fuzzy_score("dm", "Dark Mode")
	scattered = Dashboard.fuzzy_score("dm", "Dashboard Metrics")
	miss = Dashboard.fuzzy_score("xyz", "Dark Mode")
	match (prefix, boundary, scattered, miss) {
		(Score(p), Score(b), Score(s), NoMatch) => p > b and b > s
		_ => Bool.False
	}
}

## CommandPalette filter_commands excludes disabled items and ranks exact matches first.
expect {
	cmds = [
		Dashboard.PaletteCommand.{ key: "a", title: "Toggle Dark Mode" },
		Dashboard.PaletteCommand.{ key: "b", title: "Dark Theme" },
		Dashboard.PaletteCommand.{ key: "c", title: "Dark Disabled", enabled: Bool.False },
	]
	filtered = Dashboard.filter_commands("dark", cmds, [])
	filtered.len() == 2 and (filtered.first().map_ok(|c| c.key) == Ok("b"))
}

## Dismissing a timed toast promotes the next ID even at identical durations.
expect {
	q0 = Dashboard.ToastQueue.empty({ max_visible: 2 })
	(q1, first) = q0.push({ title: "First" })
	(q2, second) = q1.push({ title: "Second" })
	(q3, third) = q2.push({ title: "Third" })
	q4 = q3.set_paused({ id: second, paused: Bool.True }).dismiss(first)
	q4.visible_items().map(|item| { id: item.id, paused: item.paused }) == [
		{ id: second, paused: Bool.True },
		{ id: third, paused: Bool.False },
	]
}

## Hover time is excluded and the user gets a grace period even after a late sample.
expect [resume_delay(4000, 100), resume_delay(4000, 3500), resume_delay(4000, 5000)] == [3900, 1200, 1200]

## Critical toasts default to Sticky (NoTimer) and are preserved over Info during backlog eviction.
expect {
	q0 = Dashboard.ToastQueue.empty({ max_visible: 1, max_queued: 1 })
	(q1, _) = q0.push({ title: "Critical", severity: Critical })
	(q2, id_info) = q1.push({ title: "Info", severity: Info })
	(q3, id_crit2) = q2.push({ title: "Critical 2", severity: Critical })
	q4 = q3.dismiss(1)
	q1.visible_items().first().map_ok(|item| item.duration_ms) == Ok(Sticky)
		and q4.visible_items().len() == 1
		and (q4.visible_items().first().map_ok(|t| t.id) == Ok(id_crit2))
		and !(q4.visible_items().any(|t| t.id == id_info))
}

## Pagination page_window produces at most 7 slots with clean ellipsis placement.
expect [
	Dashboard.page_window({ current: 1, total_pages: 5 }),
	Dashboard.page_window({ current: 2, total_pages: 20 }),
	Dashboard.page_window({ current: 10, total_pages: 20 }),
	Dashboard.page_window({ current: 19, total_pages: 20 }),
] == [
	[Page(1), Page(2), Page(3), Page(4), Page(5)],
	[Page(1), Page(2), Page(3), Page(4), Page(5), Ellipsis, Page(20)],
	[Page(1), Ellipsis, Page(9), Page(10), Page(11), Ellipsis, Page(20)],
	[Page(1), Ellipsis, Page(16), Page(17), Page(18), Page(19), Page(20)],
]

## Range summary formats inclusive 1-based ranges and empty counts cleanly.
expect [
	Dashboard.page_range_summary({ page: 1, page_size: 25, total_items: 1420 }),
	Dashboard.page_range_summary({ page: 3, page_size: 25, total_items: 60 }),
	Dashboard.page_range_summary({ page: 1, page_size: 25, total_items: 0 }),
] == [
	"Showing 1-25 of 1420",
	"Showing 51-60 of 60",
	"Showing 0 of 0",
]

## Avatar initials extract 1-2 uppercase ASCII initials cleanly.
expect [
	Dashboard.initials("Ada Lovelace"),
	Dashboard.initials("  grace   hopper  "),
	Dashboard.initials("Single"),
	Dashboard.initials(""),
] == ["AL", "GH", "S", "?"]

## Gauge threshold selection picks the first matching upper bound and falls back cleanly.
expect {
	thresholds = [
		Dashboard.GaugeThreshold.{ up_to: 0.7, tone: Positive },
		Dashboard.GaugeThreshold.{ up_to: 0.9, tone: Warning },
		Dashboard.GaugeThreshold.{ up_to: 1.0, tone: Critical },
	]
	[
		Dashboard.select_gauge_tone(0.5, Accent, thresholds),
		Dashboard.select_gauge_tone(0.85, Accent, thresholds),
		Dashboard.select_gauge_tone(0.95, Accent, thresholds),
		Dashboard.select_gauge_tone(0.5, Accent, []),
	] == [Positive, Warning, Critical, Accent]
}

## Drawer width clamping enforces 260..=900 DIP bounds for Custom sizes.
expect [
	Dashboard.drawer_width_dip(Narrow),
	Dashboard.drawer_width_dip(Standard),
	Dashboard.drawer_width_dip(Wide),
	Dashboard.drawer_width_dip(Custom(120)),
	Dashboard.drawer_width_dip(Custom(1400)),
] == [320, 420, 560, 260, 900]

## trim_separators strips leading, trailing, and consecutive duplicate MenuSeparators.
expect Dashboard.trim_separators([MenuSeparator, MenuSeparator]).is_empty()

## Mounting core Dashboard content widgets produces valid wire batches without errors.
expect {
	prog = Signals.program(
		|| Signals.state(
			{
				selected: "home",
				checked: Bool.False,
				palette_open: Bool.True,
				drawer_open: Bool.True,
				page: 1.U32,
				seg: "24h",
			},
			|st| {
				sig = st.signal()
				set_sel = st.set_value(|s, k| { ..s, selected: k })
				set_chk = st.set_value(|s, c| { ..s, checked: c })
				set_pal = st.set_value(|s, o| { ..s, palette_open: o })
				set_drw = st.set_value(|s, _| { ..s, drawer_open: Bool.False })
				set_page = st.set_value(|s, p| { ..s, page: p })
				set_seg = st.set_value(|s, v| { ..s, seg: v })
				noop_click = st.set_value(|s, _| s)
				noop_unit = st.set_value(|s, _| s)

				Dashboard.density_scope(
					Compact,
					SignalsUi.vstack(
						{ spacing: 8 },
						[
							Dashboard.menu_bar({
								menus: [{ key: "file", title: "File", items: [] }],
							}),
							Dashboard.breadcrumb_bar({
								items: Signals.const([
									{ key: "root", label: "Workspace" },
									{ key: "prod", label: "Production" },
								]),
								on_navigate: set_sel,
							}),
							Dashboard.command_bar({
								primary: [
									Command({ key: "new", label: Signals.const("New"), icon: IconGlyph(Add), on_press: noop_click }),
									Toggle({ key: "pin", label: Signals.const("Pin"), checked: sig.map(|s| s.checked), on_toggle: set_chk }),
									Separator,
									Split({ key: "export", label: Signals.const("Export"), on_press: noop_click, items: [] }),
								],
								max_primary: Signals.const(2),
							}),
							Dashboard.stat_strip({
								items: [
									{ key: "m1", label: Signals.const("Uptime"), value: Signals.const("99.98%") },
									{ key: "m2", label: Signals.const("Latency"), value: Signals.const("14 ms") },
								],
							}),
							Dashboard.kpi_card({
								label: Signals.const("ARR"),
								value: Signals.const("$4.2M"),
								delta: Signals.const(Delta({ text: "+12%", direction: Up, sentiment: Positive })),
								comparison: Signals.const("vs prior 30d"),
							}),
							Dashboard.metric_tile({
								label: Signals.const("Workers"),
								value: Signals.const("8 / 8"),
								status_dot: Signals.const(Dot(Positive)),
								badge: Signals.const("Healthy"),
							}),
							Dashboard.gauge({
								value: Signals.const(0.84),
								label: Signals.const("CPU"),
								value_text: Signals.const("84%"),
								caption: Signals.const("Load"),
								shape: SemiCircle,
							}),
							Dashboard.segmented_control(
								{
									label: Signals.const("Range"),
									selected: sig.map(|s| s.seg),
									on_select: set_seg,
								},
								[
									{ key: "1h", label: Signals.const("1H") },
									{ key: "24h", label: Signals.const("24H") },
								],
							),
							Dashboard.chip_group(
								{ label: Signals.const("Filters"), on_clear_all: ClearAll(noop_unit) },
								[
									Dashboard.chip({ label: Signals.const("Active"), variant: Filter({ selected: sig.map(|s| s.checked), on_toggle: set_chk }) }),
									Dashboard.chip({ label: Signals.const("Tag"), variant: Dismissible({ on_dismiss: noop_unit }) }),
									Dashboard.chip({ label: Signals.const("Beta"), variant: Static(Accent) }),
								],
							),
							Dashboard.pagination_bar({
								page: sig.map(|s| s.page),
								page_size: Signals.const(25),
								total_items: Signals.const(1420),
								on_page_change: set_page,
							}),
							Dashboard.property_grid(
								{},
								[
									{ key: "id", label: Signals.const("Cluster"), value: SignalsUi.text(Signals.const("us-east-1")) },
								],
							),
							Dashboard.persona({
								name: Signals.const("Ada Lovelace"),
								secondary: Signals.const("Principal Engineer"),
								presence: Signals.const(Presence(Available)),
							}),
							Dashboard.skeleton({ shape: KpiCardPlaceholder }),
							Dashboard.empty_state({ title: Signals.const("No alerts"), description: Signals.const("All systems nominal.") }),
							Dashboard.rich_tooltip(
								{ title: Signals.const("Metric"), description: Signals.const("Details"), shortcut: "Ctrl+I" },
								SignalsUi.text(Signals.const("Hover me")),
							),
							Dashboard.teaching_tip(
								{ open: Signals.const(Bool.False), on_close: noop_unit, title: Signals.const("Tip"), subtitle: Signals.const("Try Ctrl+K") },
								SignalsUi.text(Signals.const("Anchor")),
							),
							Dashboard.drawer(
								{ open: sig.map(|s| s.drawer_open), on_close: set_drw, title: Signals.const("Inspector") },
								SignalsUi.text(Signals.const("Details")),
							),
							Dashboard.command_palette({
								open: sig.map(|s| s.palette_open),
								on_open_change: set_pal,
								commands: Signals.const([{ key: "a", title: "Toggle Theme" }]),
								on_execute: set_sel,
							}),
						],
					),
				)
			},
		),
	)
	Program.mounts(prog) > 0
}

## Mounting Dashboard navigation shell, status bar, and toast stack in a window produces valid wire batches.
expect {
	prog = Signals.program(
		|| Signals.state(
			{
				selected: "home",
				toasts: Dashboard.ToastQueue.empty({}).push({ title: "Ready", message: "Connected", severity: Success, action: Action({ key: "undo", label: "Undo" }) }).0,
			},
			|st| {
				sig = st.signal()
				set_sel = st.set_value(|s, k| { ..s, selected: k })
				set_toasts = st.set_value(|s, q| { ..s, toasts: q })
				on_toast_act = st.set_value(|s, _| s)
				noop_click = st.set_value(|s, _| s)

				shell = Dashboard.navigation_view(
					{
						selected: sig.map(|s| s.selected),
						on_select: set_sel,
						pane_title: Signals.const("Monitor"),
					},
					[
						Item({ key: "home", label: Signals.const("Overview"), icon: Home }),
						Group({
							key: "ops",
							label: Signals.const("Operations"),
							icon: Settings,
							children: [{ key: "logs", label: Signals.const("Logs"), icon: File }],
						}),
					],
					SignalsUi.text(Signals.const("Body")),
				)

				status_bar = Dashboard.status_bar({
					text: Signals.const("Ready"),
					trailing: [
						{ text: Signals.const("Connected"), dot: Signals.const(Dot(Positive)), on_press: OnPress(noop_click) },
					],
				})
				toast_layer = Dashboard.toast_stack({
					queue: sig.map(|s| s.toasts),
					on_queue_change: set_toasts,
					on_action: on_toast_act,
				})
				SignalsUi.window(
					{},
					SignalsUi.vstack({}, [shell, status_bar, toast_layer]),
				)
			},
		),
	)
	Program.mounts(prog) > 0
}

## `Ctrl+K` closes an open `Dashboard.command_palette` when `register_shortcut` is enabled,
## and `toggle_button` / `split_button` / `pagination_bar` / `segmented_control` mount cleanly.
expect {
	ctrl_k_lower = Primitive.KeyEvent.{ key: "k", mods: Primitive.KeyMods.{ ctrl: Bool.True } }
	ctrl_k_upper = Primitive.KeyEvent.{ key: "K", mods: Primitive.KeyMods.{ ctrl: Bool.True } }
	plain_k = Primitive.KeyEvent.{ key: "k", mods: Primitive.KeyMods.{} }
	ctrl_alt_k = Primitive.KeyEvent.{ key: "k", mods: Primitive.KeyMods.{ ctrl: Bool.True, alt: Bool.True } }
	esc_key = Primitive.KeyEvent.{ key: "Escape", mods: Primitive.KeyMods.{} }
	enter_key = Primitive.KeyEvent.{ key: "Enter", mods: Primitive.KeyMods.{} }

	prog = Signals.program(
		|| Signals.state(
			{ checked: Bool.True, open: Bool.True, page: 2.U32 },
			|st| {
				sig = st.signal()
				set_checked = st.set_value(|s, c| { ..s, checked: c })
				set_open = st.set_value(|s, o| { ..s, open: o })
				set_page = st.set_value(|s, p| { ..s, page: p })
				noop_click = st.set_value(|s, _| s)
				noop_str = st.set_value(|s, _| s)
				Primitive.static_box(
					{ layout: Primitive.Layout.{ dir: Column } },
					[
						Dashboard.toggle_button(
							Signals.const("Pin"),
							{ checked: sig.map(|s| s.checked), on_toggle: set_checked, emphasis: Subtle },
						),
						Dashboard.split_button(
							Signals.const("Deploy"),
							{ on_press: noop_click, emphasis: Accent, items: [] },
						),
						Dashboard.pagination_bar({
							page: sig.map(|s| s.page),
							page_size: Signals.const(10),
							total_items: Signals.const(50),
							on_page_change: set_page,
						}),
						Dashboard.command_palette({
							open: sig.map(|s| s.open),
							on_open_change: set_open,
							commands: Signals.const([{ key: "run", title: "Run" }]),
							on_execute: noop_str,
						}),
					],
				)
			},
		),
	)

	Dashboard.palette_key_closes(ctrl_k_lower, { shortcut: "K", query: "text", count: 0 })
		and !Dashboard.palette_key_closes(ctrl_k_lower, { shortcut: "j", query: "", count: 0 })
		and Dashboard.is_palette_shortcut_key("k", ctrl_k_lower)
		and Dashboard.is_palette_shortcut_key("k", ctrl_k_upper)
		and !Dashboard.is_palette_shortcut_key("k", plain_k)
		and !Dashboard.is_palette_shortcut_key("k", ctrl_alt_k)
		and Dashboard.palette_key_closes(ctrl_k_lower, { shortcut: "k", query: "query", count: 0 })
		and !Dashboard.palette_key_closes(ctrl_k_lower, { shortcut: "", query: "query", count: 0 })
		and Dashboard.palette_key_closes(esc_key, { shortcut: "k", query: "", count: 0 })
		and !Dashboard.palette_key_closes(esc_key, { shortcut: "k", query: "abc", count: 1 })
		and Dashboard.palette_key_closes(enter_key, { shortcut: "k", query: "abc", count: 1 })
		and !Dashboard.palette_key_closes(enter_key, { shortcut: "k", query: "abc", count: 0 })
		and Program.mounts(prog) > 0
}

## The command palette search field follows the window theme on every overlay mount.
expect {
	driver = EngineHost.driver(
		EngineHost.program_raw(
			{ max_inflight: 0 },
			|_| Signals.state(
				Bool.True,
				|open| Dashboard.command_palette({
					open: open.signal(),
					on_open_change: open.set_value(|_, value| value),
					commands: Signals.const([{ key: "graphics", title: "Graphics" }]),
					on_execute: open.set_value(|_, _| Bool.False),
				}),
			),
		),
	)
	(_, commands, _) = (driver.init)([])
	wire = Str.from_utf8_lossy(commands)
	["@text.primary", "@field.placeholder", "@field.selection", "@field.caret"].all(|token| wire.contains(token))
		and !wire.contains("#1A1A1AFF")
}

## Replacing an action also retires queued copies and fills all free slots in order.
expect {
	q = Dashboard.ToastQueue.empty({ max_visible: 1 })
	old = Dashboard.ToastInput.{ title: "Old", action: Action({ key: "undo", label: "Undo" }) }
	queued = q.push(old).0.push(old).0.push({ title: "Notice" }).0
	kept = queued.dismiss_action("undo")
	kept.len() == 1 and kept.visible_items().map(|t| t.title) == ["Notice"] and kept.push(old).1 == 4
}

raster_image : Signals.Signal(ctx, Dashboard.ImageSource), { width : U32, height : U32, fit : [Stretch, Contain] } -> Signals.Elem(ctx)
raster_image = |source, props| {
	raster_input = Signals.state(
		0.U64,
		|local| {
			update = { binding: local.signal(), source: source.lift() }.Signals.Signal
			bind = Signals.on("roc-raster-bind", local.set_value(|_, token| U64.from_str(token) ?? 0))
			attachment = Signals.watch(
				update,
				|{ binding, source: current }| if (binding == 0) [] else [Effect.command(bind_raster_command(binding, current))],
				Signals.ignore({}),
			)
			Signals.element("ui-image-raster", [bind], [attachment])
		},
	)
	FluentLayout.hosted_image({
		description: Decorative,
		width: props.width,
		height: props.height,
		fit: props.fit,
		present: source.map(|current| current != NoImage),
		attachments: [raster_input],
	})
}

bind_raster_command : U64, Dashboard.ImageSource -> Effect.Command
bind_raster_command = |binding, source| match source {
	NoImage => Effect.service_command({
		kind: 120,
		payload: ServiceWire.put_u64([], binding).append(0),
		handles: [],
	})
	RasterImage(raster) => match RasterInternal.data(raster) {
		Raw({ width, height, rgba }) => Effect.service_command({
			kind: 120,
			payload: ServiceWire.put_u32(ServiceWire.put_u32(ServiceWire.put_u32(ServiceWire.put_u64([], binding).append(1), width), height), rgba.len().to_u32_wrap()).concat(rgba),
			handles: [],
		})
		Decoded(file) => {
			{ start, len, .. } = FileInternal.file_ref(file)
			Effect.service_command({
				kind: 120,
				payload: ServiceWire.put_u64(ServiceWire.put_u64(ServiceWire.put_u64([], binding).append(2), start), len),
				handles: [FileInternal.blob_handle(file)],
			})
		}
	}
}
