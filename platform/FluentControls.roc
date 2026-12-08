import Engine exposing [Elem, HandlerOf, Signal]
import FluentTokens
import Primitive
import SystemFacts
import Ui

## Pure-Roc Fluent 2 controls composed from `Primitive` and `FluentTokens`,
## matching the exact props types of `Ui` for drop-in Phase 2 cutover.
FluentControls := [].{

	## Active handle of a dual-thumb range slider.
	SliderThumb : [LowThumb, HighThumb]

	## Normalized slider domain guaranteed to satisfy `min <= max` and `step >= 1`.
	SliderDomain : { min : I32, max : I32, step : I32 }

	## Resolved visual state for interactive controls.
	ControlVisualState : [Rest, Hover, Pressed, Disabled]

	## Pure-Roc Fluent 2 push button (`Standard`, `Accent`, `Subtle`, `Critical`)
	## with hover/pressed/focus states, 120 ms fill transition, and `Role::Button`.
	button : Signal(ctx, Str), Ui.ButtonProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	button = |title, props, tokens| Engine.state(
		{ hovered: Bool.False, pressed: Bool.False, focused: Bool.False },
		|local| {
			title_l = title.lift()
			enabled_l = props.enabled.lift()
			tooltip_l = props.tooltip.lift()
			tokens_l = tokens.lift()

			on_hover = local.set_value(|s, hovered| { ..s, hovered })
			on_focus = local.set_value(|s, focused| { ..s, focused })
			on_down = local.set_value(|s, ev| if (ev.is_ok()) { ..s, pressed: Bool.True } else s)
			on_up = local.set_value(|s, _| { ..s, pressed: Bool.False })

			visual = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Engine.Signal
			paint = visual.map(
				|{ local: s, enabled, tokens: t }| {
					state = button_state_tokens(t, props.emphasis, control_visual_state(enabled, s.hovered, s.pressed))
					is_default_std = props.emphasis == Standard and props.enter_action == WindowDefault and enabled
					border_color = if s.focused {
						Color(t.focus_outer)
					} else if is_default_std {
						Color(t.accent_fill)
					} else if state.border.a > 0 {
						Color(state.border)
					} else {
						NoBorder
					}
					border_width = if s.focused {
						Uniform(2.0)
					} else if is_default_std or state.border.a > 0 {
						Uniform(1.0)
					} else {
						Uniform(0.0)
					}
					Primitive.Paint.{
						fill: if (state.fill.a > 0) Color(state.fill) else NoFill,
						border_color,
						border_width,
						radius: 4.0,
						cursor: if (enabled) Pointer else Default,
						transitions: motion_transitions(t.reduced_motion, [{ prop: "fill", duration_ms: 120, ease: EaseOut }]),
					}
				},
			)
			text_style = visual.map(
				|{ local: s, enabled, tokens: t }| {
					state = button_state_tokens(t, props.emphasis, control_visual_state(enabled, s.hovered, s.pressed))
					text_paint_from_preset(t.typography.body, state.text, Center, NoWrap)
				},
			)
			a11y = { title: title_l, enabled: enabled_l, tooltip: tooltip_l }.Engine.Signal.map(
				|{ title: name, enabled, tooltip }| Primitive.A11y.{
					role: Role(Button),
					name,
					description: tooltip,
					disabled: !enabled,
					actions: if (enabled) [Click, Focus] else [],
				},
			)
			Primitive.box(
				{
					layout: Engine.const(
						Primitive.Layout.{
							dir: Row,
							gap: 6.0,
							pad: Primitive.edges_xy(12.0, 6.0),
							align: Center,
							justify: Center,
							min_h: Px(32.0),
						},
					),
					paint,
					a11y,
					input: {
						focusable: enabled_l,
						on_click: OnClick(props.on_press.lift()),
						on_hover_change: Handle(on_hover),
						on_focus_change: Handle(on_focus),
						on_pointer_down: Handle(on_down),
						on_pointer_up: Handle(on_up),
					},
				},
				[
					Primitive.text(title_l, { style: text_style }),
				],
			)
		},
	)

	## Pure-Roc Fluent 2 accessible hyperlink button (`Role::Link`).
	link : Signal(ctx, Str), Ui.LinkProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	link = |label, props, tokens| Engine.state(
		{ hovered: Bool.False, pressed: Bool.False, focused: Bool.False },
		|local| {
			label_l = label.lift()
			enabled_l = props.enabled.lift()
			tooltip_l = props.tooltip.lift()
			tokens_l = tokens.lift()

			on_hover = local.set_value(|s, hovered| { ..s, hovered })
			on_focus = local.set_value(|s, focused| { ..s, focused })
			on_down = local.set_value(|s, ev| if (ev.is_ok()) { ..s, pressed: Bool.True } else s)
			on_up = local.set_value(|s, _| { ..s, pressed: Bool.False })

			visual = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Engine.Signal
			paint = visual.map(
				|{ local: s, enabled, tokens: t }| {
					fill = match control_visual_state(enabled, s.hovered, s.pressed) {
						Hover => Color(t.link.hover_fill)
						Pressed => Color(t.link.pressed_fill)
						_ => NoFill
					}
					Primitive.Paint.{
						fill,
						border_color: if (s.focused) Color(t.focus_outer) else NoBorder,
						border_width: if (s.focused) Uniform(1.0) else Uniform(0.0),
						radius: 4.0,
						cursor: if (enabled) Pointer else Default,
						transitions: motion_transitions(t.reduced_motion, [{ prop: "fill", duration_ms: 120, ease: EaseOut }]),
					}
				},
			)
			text_style = visual.map(
				|{ local: s, enabled, tokens: t }| {
					color = match control_visual_state(enabled, s.hovered, s.pressed) {
						Rest => t.link.text
						Hover => t.link.hover
						Pressed => t.link.pressed
						Disabled => t.link.disabled
					}
					text_paint_from_preset(t.typography.body, color, Start, NoWrap)
				},
			)
			a11y = { label: label_l, enabled: enabled_l, tooltip: tooltip_l }.Engine.Signal.map(
				|{ label: name, enabled, tooltip }| Primitive.A11y.{
					role: Role(Link),
					name,
					description: tooltip,
					disabled: !enabled,
					actions: if (enabled) [Click, Focus] else [],
				},
			)
			Primitive.box(
				{
					layout: Engine.const(
						Primitive.Layout.{
							dir: Row,
							pad: Primitive.edges_xy(4.0, 2.0),
							align: Center,
						},
					),
					paint,
					a11y,
					input: {
						focusable: enabled_l,
						on_click: OnClick(props.on_press.lift()),
						on_hover_change: Handle(on_hover),
						on_focus_change: Handle(on_focus),
						on_pointer_down: Handle(on_down),
						on_pointer_up: Handle(on_up),
					},
				},
				[
					Primitive.text(label_l, { style: text_style }),
				],
			)
		},
	)

	## Pure-Roc Fluent 2 inline notification banner with severity badge (`prim-shape`),
	## title + message (`prim-text`), optional action button & dismiss button,
	## `Role::Status` + `Polite`/`Assertive` live region, and 120 ms fill transition.
	info_bar : Ui.InfoBarProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	info_bar = |props, tokens| {
		sev_tokens = { severity: props.severity, tokens }.Engine.Signal.map(
			|{ severity, tokens: t }| info_bar_tokens_for(t, severity),
		)
		outer_paint = { sev: sev_tokens, tokens }.Engine.Signal.map(
			|{ sev, tokens: t }| Primitive.Paint.{
				fill: Color(sev.fill),
				border_color: Color(sev.border),
				border_width: Uniform(1.0),
				radius: 6.0,
				transitions: motion_transitions(t.reduced_motion, [{ prop: "fill", duration_ms: 120, ease: EaseOut }]),
			},
		)
		outer_a11y = { severity: props.severity, title: props.title, message: props.message }.Engine.Signal.map(
			|{ severity, title, message }| Primitive.A11y.{
				role: Role(Status),
				name: title,
				description: message,
				live: info_bar_live(severity),
			},
		)

		badge = Primitive.box(
			{
				layout: Engine.const(
					Primitive.Layout.{
						dir: Stack,
						align: Center,
						justify: Center,
						w: Px(18.0),
						h: Px(18.0),
						shrink: 0.0,
					},
				),
				paint: sev_tokens.map(|sev| Primitive.Paint.{ fill: Color(sev.icon_bg), radius: 9.0 }),
			},
			[
				Primitive.shape({
					layout: Engine.const(Primitive.Layout.{ w: Px(12.0), h: Px(12.0) }),
					shape: { severity: props.severity, sev: sev_tokens }.Engine.Signal.map(
						|{ severity, sev }| Primitive.ShapePaint.{
							kind: Path(info_bar_glyph_path(severity)),
							stroke_color: Color(sev.icon_fg),
							stroke_width: 1.5,
						},
					),
				}),
			],
		)

		title_style = { sev: sev_tokens, tokens }.Engine.Signal.map(
			|{ sev, tokens: t }| text_paint_from_preset(t.typography.body_strong, sev.title, Start, Wrap),
		)
		message_style = { sev: sev_tokens, tokens }.Engine.Signal.map(
			|{ sev, tokens: t }| text_paint_from_preset(t.typography.body, sev.message, Start, Wrap),
		)
		has_message = props.message.map(|m| !m.is_empty())
		copy_block = Primitive.box(
			{
				layout: Engine.const(
					Primitive.Layout.{
						dir: Column,
						gap: 2.0,
						grow: 1.0,
						shrink: 1.0,
					},
				),
			},
			[
				Primitive.text(props.title, { style: title_style }),
				Engine.when(
					has_message,
					|| Primitive.text(props.message, { style: message_style }),
					|| Primitive.box({ layout: Engine.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
				),
			],
		)

		action_nodes = match props.action {
			NoAction => []
			Action(act) => [
				FluentControls.button(act.label, { on_press: act.on_press, emphasis: Standard }, tokens),
			]
		}
		dismiss_nodes = match props.dismiss {
			NonDismissible => []
			Dismissible(on_dismiss) => [
				info_bar_dismiss_button(on_dismiss, tokens),
			]
		}

		Primitive.box(
			{
				layout: Engine.const(
					Primitive.Layout.{
						dir: Row,
						gap: 12.0,
						pad: Primitive.edges_xy(14.0, 10.0),
						align: Center,
						w: Pct(100.0),
					},
				),
				paint: outer_paint,
				a11y: outer_a11y,
			},
			[badge, copy_block].concat(action_nodes).concat(dismiss_nodes),
		)
	}

	## Pure-Roc Fluent 2 settings accordion card with clickable header row,
	## chevron `prim-shape`, `Role::Disclosure` + `a11y-expanded`, and collapsible body.
	expander : Ui.ExpanderProps(ctx), Elem(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	expander = |props, body, tokens| {
		header = Engine.state(
			{ hovered: Bool.False, pressed: Bool.False, focused: Bool.False },
			|local| {
				title_l = props.title.lift()
				subtitle_l = props.subtitle.lift()
				expanded_l = props.expanded.lift()
				enabled_l = props.enabled.lift()
				tokens_l = tokens.lift()

				on_hover = local.set_value(|s, hovered| { ..s, hovered })
				on_focus = local.set_value(|s, focused| { ..s, focused })
				on_down = local.set_value(|s, ev| if (ev.is_ok()) { ..s, pressed: Bool.True } else s)
				on_up = local.set_value(|s, _| { ..s, pressed: Bool.False })

				toggle_ctx = { expanded: expanded_l, enabled: enabled_l }.Engine.Signal
				on_toggle_l = props.on_toggle.lift()
				on_click_raw = on_toggle_l.from_payload_by(toggle_ctx, |{ expanded, enabled }, _| if (enabled) !expanded else expanded)
				on_key = on_toggle_l.from_payload_by(
					toggle_ctx,
					|{ expanded, enabled }, ev|
						match ev {
							Ok(key_ev) if enabled and is_activation_key(key_ev.key) => !expanded
							_ => expanded
						},
				)
				on_a11y = on_toggle_l.from_payload_by(
					toggle_ctx,
					|{ expanded, enabled }, ev|
						match ev {
							Ok(Click) if enabled => !expanded
							_ => expanded
						},
				)

				visual = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Engine.Signal
				header_paint = visual.map(
					|{ local: s, enabled, tokens: t }| {
						fill = match control_visual_state(enabled, s.hovered, s.pressed) {
							Hover => t.expander.hover
							Pressed => t.expander.pressed
							_ => t.expander.fill
						}
						Primitive.Paint.{
							fill: Color(fill),
							border_color: if (s.focused) Color(t.focus_outer) else NoBorder,
							border_width: if (s.focused) Uniform(1.0) else Uniform(0.0),
							cursor: if (enabled) Pointer else Default,
							transitions: motion_transitions(t.reduced_motion, [{ prop: "fill", duration_ms: 120, ease: EaseOut }]),
						}
					},
				)
				title_style = { enabled: enabled_l, tokens: tokens_l }.Engine.Signal.map(
					|{ enabled, tokens: t }|
						text_paint_from_preset(
							t.typography.body_strong,
							if (enabled) t.expander.title else t.expander.disabled_text,
							Start,
							Wrap,
						),
				)
				subtitle_style = { enabled: enabled_l, tokens: tokens_l }.Engine.Signal.map(
					|{ enabled, tokens: t }|
						text_paint_from_preset(
							t.typography.caption,
							if (enabled) t.expander.subtitle else t.expander.disabled_text,
							Start,
							Wrap,
						),
				)
				chevron_shape = { expanded: expanded_l, enabled: enabled_l, tokens: tokens_l }.Engine.Signal.map(
					|{ expanded, enabled, tokens: t }| Primitive.ShapePaint.{
						kind: Path(expander_chevron_path(expanded)),
						stroke_color: Color(if (enabled) t.expander.chevron else t.expander.disabled_text),
						stroke_width: 1.5,
					},
				)
				header_a11y = { title: title_l, subtitle: subtitle_l, expanded: expanded_l, enabled: enabled_l }.Engine.Signal.map(
					|{ title, subtitle, expanded, enabled }| Primitive.A11y.{
						role: Role(Disclosure),
						name: title,
						description: subtitle,
						expanded: Expanded(expanded),
						disabled: !enabled,
						actions: if (enabled) [Click, Focus] else [],
					},
				)
				has_subtitle = subtitle_l.map(|s| !s.is_empty())
				Primitive.box(
					{
						layout: Engine.const(
							Primitive.Layout.{
								dir: Row,
								gap: 12.0,
								pad: Primitive.edges_xy(16.0, 12.0),
								align: Center,
								justify: Between,
								w: Pct(100.0),
							},
						),
						paint: header_paint,
						a11y: header_a11y,
						input: {
							focusable: enabled_l,
							on_click: OnClickRaw(on_click_raw),
							on_hover_change: Handle(on_hover),
							on_focus_change: Handle(on_focus),
							on_pointer_down: Handle(on_down),
							on_pointer_up: Handle(on_up),
							on_key_down: Handle(on_key),
							on_a11y_action: Handle(on_a11y),
						},
					},
					[
						Primitive.box(
							{
								layout: Engine.const(Primitive.Layout.{ dir: Column, gap: 2.0, grow: 1.0, shrink: 1.0 }),
							},
							[
								Primitive.text(title_l, { style: title_style }),
								Engine.when(
									has_subtitle,
									|| Primitive.text(subtitle_l, { style: subtitle_style }),
									|| Primitive.box({ layout: Engine.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
								),
							],
						),
						Primitive.shape({
							layout: Engine.const(Primitive.Layout.{ w: Px(12.0), h: Px(12.0), shrink: 0.0 }),
							shape: chevron_shape,
						}),
					],
				)
			},
		)

		collapsible = Engine.when(
			props.expanded,
			|| Primitive.box(
				{
					layout: Engine.const(Primitive.Layout.{ dir: Column, w: Pct(100.0) }),
				},
				[
					Primitive.box(
						{
							layout: Engine.const(Primitive.Layout.{ w: Pct(100.0), h: Px(1.0) }),
							paint: tokens.map(|t| Primitive.Paint.{ fill: Color(t.expander.divider) }),
						},
						[],
					),
					Primitive.box(
						{
							layout: Engine.const(
								Primitive.Layout.{
									dir: Column,
									pad: Primitive.edges_all(16.0),
									w: Pct(100.0),
								},
							),
						},
						[body],
					),
				],
			),
			|| Primitive.box({ layout: Engine.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
		)

		Primitive.box(
			{
				layout: Engine.const(Primitive.Layout.{ dir: Column, w: Pct(100.0) }),
				paint: tokens.map(
					|t| Primitive.Paint.{
						fill: Color(t.expander.fill),
						border_color: Color(t.expander.border),
						border_width: Uniform(1.0),
						radius: 6.0,
						clip: Bool.True,
					},
				),
				a11y: Engine.const(Primitive.A11y.{ role: Role(Group) }),
			},
			[header, collapsible],
		)
	}

	## Pure-Roc Fluent 2 determinate & indeterminate progress bar (`prim-box` +
	## `prim-shape`, `Role::Progress`, `a11y-value-now`/`min`/`max`).
	progress : Signal(ctx, Ui.Progress), Ui.ProgressBarProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	progress = |state, props, tokens| {
		bar_h = props.height.max(4).to_f32()
		bar_r = bar_h / 2.0
		is_indeterminate = state.map(
			|p| match p {
				Indeterminate => Bool.True
				_ => Bool.False
			},
		)
		a11y = { state, label: props.label }.Engine.Signal.map(
			|{ state: p, label }| match progress_fraction(p) {
				Hidden => Primitive.A11y.{
					role: Role(Progress),
					name: label,
					value_min: Val(0.0),
					value_max: Val(100.0),
				}
				Indeterminate => Primitive.A11y.{
					role: Role(Progress),
					name: label,
					value_text: "In progress",
				}
				Fraction(frac) => {
					pct = frac.to_f64() * 100.0
					whole = pct.round_to_u32_try() ?? 0
					Primitive.A11y.{
						role: Role(Progress),
						name: label,
						value_now: Val(pct),
						value_min: Val(0.0),
						value_max: Val(100.0),
						value_text: "${whole.to_str()}%",
					}
				}
			},
		)
		track_paint = { state, tokens }.Engine.Signal.map(
			|{ state: p, tokens: t }| Primitive.Paint.{
				fill: Color(t.progress.track),
				radius: bar_r,
				opacity: if (progress_fraction(p) == Hidden) 0.0 else 1.0,
				clip: Bool.True,
			},
		)
		fill_color = { tone: props.tone, tokens }.Engine.Signal.map(
			|{ tone, tokens: t }| progress_tone_color(t, tone),
		)
		determinate_bar = Primitive.box(
			{
				layout: state.map(
					|p| {
						pct = match progress_fraction(p) {
							Fraction(f) => f * 100.0
							_ => 0.0
						}
						Primitive.Layout.{
							w: Pct(pct),
							h: Pct(100.0),
						}
					},
				),
				paint: { color: fill_color, tokens }.Engine.Signal.map(
					|{ color, tokens: t }| Primitive.Paint.{
						fill: Color(color),
						radius: bar_r,
						transitions: motion_transitions(t.reduced_motion, [{ prop: "width", duration_ms: 120, ease: EaseOut }]),
					},
				),
			},
			[],
		)
		indeterminate_shape = Primitive.shape({
			layout: Engine.const(Primitive.Layout.{ w: Pct(100.0), h: Pct(100.0) }),
			shape: fill_color.map(
				|color| Primitive.ShapePaint.{
					kind: Bars(indeterminate_progress_bars(color, bar_r)),
				},
			),
		})
		Primitive.box(
			{
				layout: Engine.const(
					Primitive.Layout.{
						dir: Row,
						w: Pct(100.0),
						h: Px(bar_h),
					},
				),
				paint: track_paint,
				a11y,
			},
			[
				Engine.when(
					is_indeterminate,
					|| indeterminate_shape,
					|| determinate_bar,
				),
			],
		)
	}

	## Pure-Roc Fluent 2 dual-handle range slider with optional inline normalized
	## histogram (`shape-bars`), pointer dragging with clamping & step snapping,
	## keyboard stepping, `scale:100:ease-out` thumb transition, and `Role::Slider`.
	range_slider : Signal(ctx, Ui.RangeValue), Ui.RangeSliderProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	range_slider = |value, props, tokens| {
		domain = normalize_range(props.range, props.step)
		Engine.state(
			{
				dragging: NotDragging,
				hovered_low: Bool.False,
				hovered_high: Bool.False,
				focused_low: Bool.False,
				focused_high: Bool.False,
			},
			|local| {
				value_l = value.lift()
				label_l = props.label.lift()
				bins_l = props.bins.lift()
				enabled_l = props.enabled.lift()
				tokens_l = tokens.lift()
				on_change_l = props.on_change.lift()

				clamped = value_l.map(|v| clamp_range_value(v, domain))
				drag_ctx = { value: clamped, local: local.signal(), enabled: enabled_l }.Engine.Signal

				on_track_down =
					local.set_value_by(
						{ value: clamped, enabled: enabled_l }.Engine.Signal,
						|state, { value: current, enabled }, ev|
							match ev {
								Ok(ptr) if enabled =>
									match choose_drag_thumb(ptr.x_frac, current, domain) {
										LowThumb => { ..state, dragging: DragLow }
										HighThumb => { ..state, dragging: DragHigh }
									}
								_ => state
							},
					)
						.also(
							on_change_l.from_payload_by(
								drag_ctx,
								|{ value: current, local: s, enabled }, ev|
									match (ev, s.dragging) {
										(Ok(ptr), DragLow) if enabled =>
											apply_thumb_value(current, LowThumb, value_from_frac(ptr.x_frac, domain), domain)
										(Ok(ptr), DragHigh) if enabled =>
											apply_thumb_value(current, HighThumb, value_from_frac(ptr.x_frac, domain), domain)
										_ => current
									},
							),
						)
				on_track_move = on_change_l.from_payload_by(
					drag_ctx,
					|{ value: current, local: s, enabled }, ev|
						match (ev, s.dragging) {
							(Ok(ptr), DragLow) if enabled =>
								apply_thumb_value(current, LowThumb, value_from_frac(ptr.x_frac, domain), domain)
							(Ok(ptr), DragHigh) if enabled =>
								apply_thumb_value(current, HighThumb, value_from_frac(ptr.x_frac, domain), domain)
							_ => current
						},
				)
				on_track_up = local.set_value(|s, _| { ..s, dragging: NotDragging })

				thumb_key_handler = |thumb| on_change_l.from_payload_by(
					{ value: clamped, enabled: enabled_l }.Engine.Signal,
					|{ value: current, enabled }, ev|
						match ev {
							Ok(key_ev) if enabled => step_range_key(current, thumb, key_ev, domain) ?? current
							_ => current
						},
				)
				thumb_a11y_handler = |thumb| on_change_l.from_payload_by(
					{ value: clamped, enabled: enabled_l }.Engine.Signal,
					|{ value: current, enabled }, ev|
						match ev {
							Ok(act) if enabled => apply_a11y_slider_action(current, thumb, act, domain) ?? current
							_ => current
						},
				)

				has_label = label_l.map(|s| !s.is_empty())
				has_bins = bins_l.map(|b| !b.is_empty())

				label_elem = Engine.when(
					has_label,
					|| Primitive.text(
						label_l,
						{
							style: { enabled: enabled_l, tokens: tokens_l }.Engine.Signal.map(
								|{ enabled, tokens: t }|
									text_paint_from_preset(
										t.typography.body,
										if (enabled) t.text_primary else t.text_disabled,
										Start,
										Wrap,
									),
							),
						},
					),
					|| Primitive.box({ layout: Engine.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
				)

				histogram_elem = Engine.when(
					has_bins,
					|| Primitive.shape({
						layout: Engine.const(Primitive.Layout.{ w: Pct(100.0), h: Px(36.0) }),
						shape: { bins: bins_l, value: clamped, enabled: enabled_l, tokens: tokens_l }.Engine.Signal.map(
							|{ bins, value: current, enabled, tokens: t }| {
								active_color = if (enabled) t.slider.histogram_active else t.slider.disabled_active
								muted_color = if (enabled) t.slider.histogram_muted else t.slider.disabled_track
								Primitive.ShapePaint.{
									kind: Bars(histogram_bars(bins, current, domain, active_color, muted_color)),
								}
							},
						),
					}),
					|| Primitive.box({ layout: Engine.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
				)

				active_rail_layout = clamped.map(
					|current| {
						low_pct = frac_from_value(current.low, domain) * 100.0
						high_pct = frac_from_value(current.high, domain) * 100.0
						Primitive.Layout.{
							pos: Absolute,
							inset: Primitive.Insets.{ top: Px(10.0), left: Pct(low_pct) },
							w: Pct((high_pct - low_pct).max(0.0)),
							h: Px(4.0),
						}
					},
				)

				make_thumb = |thumb| {
					thumb_layout = clamped.map(
						|current| {
							v = match thumb {
								LowThumb => current.low
								HighThumb => current.high
							}
							pct = frac_from_value(v, domain) * 100.0
							Primitive.Layout.{
								dir: Stack,
								align: Center,
								justify: Center,
								pos: Absolute,
								inset: Primitive.Insets.{ top: Px(2.0), left: Pct(pct) },
								w: Px(20.0),
								h: Px(20.0),
							}
						},
					)
					thumb_paint = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Engine.Signal.map(
						|{ local: s, enabled, tokens: t }| {
							is_dragging = match (thumb, s.dragging) {
								(LowThumb, DragLow) => Bool.True
								(HighThumb, DragHigh) => Bool.True
								_ => Bool.False
							}
							is_hovered = match thumb {
								LowThumb => s.hovered_low
								HighThumb => s.hovered_high
							}
							is_focused = match thumb {
								LowThumb => s.focused_low
								HighThumb => s.focused_high
							}
							scale = if !enabled {
								1.0
							} else if is_dragging {
								0.9
							} else if is_hovered {
								1.15
							} else {
								1.0
							}
							Primitive.Paint.{
								fill: Color(if (enabled) t.slider.thumb_outer else t.slider.disabled_thumb),
								border_color: Color(if (is_focused) t.focus_outer else t.slider.thumb_border),
								border_width: Uniform(if (is_focused) 2.0 else 1.0),
								radius: 10.0,
								scale,
								cursor: if (enabled) EwResize else Default,
								transitions: motion_transitions(t.reduced_motion, [{ prop: "scale", duration_ms: 100, ease: EaseOut }]),
							}
						},
					)
					thumb_a11y = { value: clamped, label: label_l, enabled: enabled_l }.Engine.Signal.map(
						|{ value: current, label, enabled }| {
							(v, suffix, min_v, max_v) = match thumb {
								LowThumb => (current.low, "minimum", domain.min, current.high)
								HighThumb => (current.high, "maximum", current.low, domain.max)
							}
							name = if (label.is_empty()) suffix else "${label} ${suffix}"
							Primitive.A11y.{
								role: Role(Slider),
								name,
								disabled: !enabled,
								value_now: Val(v.to_f64()),
								value_min: Val(min_v.to_f64()),
								value_max: Val(max_v.to_f64()),
								value_step: Val(domain.step.to_f64()),
								value_text: v.to_str(),
								actions: if (enabled) [Focus, SetValue, Increment, Decrement] else [],
							}
						},
					)
					hover_h = match thumb {
						LowThumb => local.set_value(|s, hovered_low| { ..s, hovered_low })
						HighThumb => local.set_value(|s, hovered_high| { ..s, hovered_high })
					}
					focus_h = match thumb {
						LowThumb => local.set_value(|s, focused_low| { ..s, focused_low })
						HighThumb => local.set_value(|s, focused_high| { ..s, focused_high })
					}
					inner_dot = Primitive.shape({
						layout: Engine.const(Primitive.Layout.{ w: Px(10.0), h: Px(10.0) }),
						shape: { enabled: enabled_l, tokens: tokens_l }.Engine.Signal.map(
							|{ enabled, tokens: t }| Primitive.ShapePaint.{
								kind: Circle,
								fill: Color(if (enabled) t.slider.thumb_inner else t.slider.disabled_active),
							},
						),
					})
					Primitive.box(
						{
							layout: thumb_layout,
							paint: thumb_paint,
							a11y: thumb_a11y,
							input: {
								focusable: enabled_l,
								on_hover_change: Handle(hover_h),
								on_focus_change: Handle(focus_h),
								on_key_down: Handle(thumb_key_handler(thumb)),
								on_a11y_action: Handle(thumb_a11y_handler(thumb)),
							},
						},
						[inner_dot],
					)
				}

				track = Primitive.box(
					{
						layout: Engine.const(
							Primitive.Layout.{
								dir: Stack,
								w: Pct(100.0),
								h: Px(24.0),
							},
						),
						paint: enabled_l.map(|enabled| Primitive.Paint.{ cursor: if (enabled) Pointer else Default }),
						input: {
							capture_pointer: CaptureOnPress,
							on_pointer_down: Handle(on_track_down),
							on_pointer_move: Handle(on_track_move),
							on_pointer_up: Handle(on_track_up),
						},
					},
					[
						Primitive.box(
							{
								layout: Engine.const(
									Primitive.Layout.{
										pos: Absolute,
										inset: Primitive.Insets.{ top: Px(10.0), left: Px(0.0), right: Px(0.0) },
										h: Px(4.0),
									},
								),
								paint: { enabled: enabled_l, tokens: tokens_l }.Engine.Signal.map(
									|{ enabled, tokens: t }| Primitive.Paint.{
										fill: Color(if (enabled) t.slider.track else t.slider.disabled_track),
										radius: 2.0,
									},
								),
							},
							[],
						),
						Primitive.box(
							{
								layout: active_rail_layout,
								paint: { enabled: enabled_l, tokens: tokens_l }.Engine.Signal.map(
									|{ enabled, tokens: t }| Primitive.Paint.{
										fill: Color(if (enabled) t.slider.active else t.slider.disabled_active),
										radius: 2.0,
									},
								),
							},
							[],
						),
						make_thumb(LowThumb),
						make_thumb(HighThumb),
					],
				)

				Primitive.box(
					{
						reference: props.reference,
						layout: Engine.const(Primitive.Layout.{ dir: Column, gap: 4.0, w: Pct(100.0) }),
						a11y: label_l.map(|name| Primitive.A11y.{ role: Role(Group), name }),
					},
					[label_elem, histogram_elem, track],
				)
			},
		)
	}

	## Pure-Roc Fluent 2 single-line text field with label `prim-text` (`a11y-id`),
	## Fluent field `prim-box` with 2 px bottom focus/error accent bar,
	## `Primitive.text_edit` (`labelled-by`/`described-by`), and validation feedback `prim-text`.
	text_field : Signal(ctx, Str), Ui.TextFieldProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	text_field = |value, props, tokens| Engine.state(
		{ hovered: Bool.False, focused: Bool.False },
		|local| {
			value_l = value.lift()
			label_l = props.label.lift()
			enabled_l = props.enabled.lift()
			feedback_l = props.feedback.lift()
			tooltip_l = props.tooltip.lift()
			tokens_l = tokens.lift()

			on_hover = local.set_value(|s, hovered| { ..s, hovered })
			on_focus = local.set_value(|s, focused| { ..s, focused })

			label_id = label_l.map(|l| text_field_a11y_id(l, "label"))
			feedback_id = label_l.map(|l| text_field_a11y_id(l, "feedback"))
			is_invalid = feedback_l.map(
				|f| match f {
					Clear => Bool.False
					Invalid(_) => Bool.True
				},
			)
			feedback_msg = feedback_l.map(
				|f| match f {
					Clear => ""
					Invalid(msg) => msg
				},
			)

			field_state = { local: local.signal(), enabled: enabled_l, invalid: is_invalid, tokens: tokens_l }.Engine.Signal.map(
				|{ local: s, enabled, invalid, tokens: t }| field_state_tokens(t, enabled, s.hovered, s.focused, invalid),
			)
			field_box_paint = { state: field_state, tokens: tokens_l }.Engine.Signal.map(
				|{ state, tokens: t }| Primitive.Paint.{
					fill: Color(state.fill),
					border_color: Color(state.border),
					border_width: Uniform(1.0),
					radius: 4.0,
					clip: Bool.True,
					transitions: motion_transitions(t.reduced_motion, [{ prop: "fill", duration_ms: 120, ease: EaseOut }]),
				},
			)
			bottom_bar_layout = { local: local.signal(), invalid: is_invalid }.Engine.Signal.map(
				|{ local: s, invalid }| Primitive.Layout.{
					pos: Absolute,
					inset: Primitive.Insets.{ bottom: Px(0.0), left: Px(0.0), right: Px(0.0) },
					h: Px(if (s.focused or invalid) 2.0 else 1.0),
				},
			)
			bottom_bar_paint = field_state.map(|state| Primitive.Paint.{ fill: Color(state.bottom_border) })
			edit_style = { state: field_state, tokens: tokens_l }.Engine.Signal.map(
				|{ state, tokens: t }| Primitive.TextEditStyle.{
					font_family: t.typography.body.font_family,
					font_size: t.typography.body.font_size,
					color: state.text,
					placeholder_color: state.placeholder,
					selection_color: state.selection,
					caret_color: state.caret,
				},
			)
			edit_a11y = { label_id, feedback_id, invalid: is_invalid, enabled: enabled_l, tooltip: tooltip_l }.Engine.Signal.map(
				|{ label_id: lid, feedback_id: fid, invalid, enabled, tooltip }| Primitive.A11y.{
					role: Role(TextInput),
					description: tooltip,
					disabled: !enabled,
					invalid,
					labelled_by: lid,
					described_by: if (invalid) fid else "",
				},
			)

			label_elem = Primitive.text(
				label_l,
				{
					style: { enabled: enabled_l, tokens: tokens_l }.Engine.Signal.map(
						|{ enabled, tokens: t }|
							text_paint_from_preset(
								t.typography.body,
								if (enabled) t.field.label_text else t.text_disabled,
								Start,
								Wrap,
							),
					),
					a11y: label_id.map(|id| Primitive.A11y.{ id }),
				},
			)
			edit_mode : Primitive.TextEditMode
			edit_mode = match props.input_mode {
				PlainText => Plain
				Password => Password
			}
			field_box = Primitive.box(
				{
					layout: Engine.const(
						Primitive.Layout.{
							dir: Stack,
							w: Pct(100.0),
							min_h: Px(32.0),
						},
					),
					paint: field_box_paint,
					input: {
						on_hover_change: Handle(on_hover),
					},
				},
				[
					Primitive.text_edit({
						value: value_l,
						placeholder: props.placeholder,
						input_mode: edit_mode,
						multiline: Bool.False,
						enabled: enabled_l,
						layout: Engine.const(
							Primitive.Layout.{
								pad: Primitive.edges_xy(10.0, 6.0),
								w: Pct(100.0),
								min_h: Px(32.0),
							},
						),
						style: edit_style,
						a11y: edit_a11y,
						on_input: props.on_input.lift(),
						on_focus_change: Handle(on_focus),
					}),
					Primitive.box(
						{
							layout: bottom_bar_layout,
							paint: bottom_bar_paint,
						},
						[],
					),
				],
			)
			feedback_elem = Engine.when(
				is_invalid,
				|| Primitive.text(
					feedback_msg,
					{
						style: tokens_l.map(|t| text_paint_from_preset(t.typography.caption, t.field.error_text, Start, Wrap)),
						a11y: feedback_id.map(
							|id| Primitive.A11y.{
								id,
								role: Role(Status),
								live: Polite,
							},
						),
					},
				),
				|| Primitive.box({ layout: Engine.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
			)

			Primitive.box(
				{
					layout: Engine.const(Primitive.Layout.{ dir: Column, gap: 4.0, w: Pct(100.0) }),
				},
				[label_elem, field_box, feedback_elem],
			)
		},
	)

	# --- Pure helpers (exported for unit testing) ---

	## Resolve visual interaction state with precedence Disabled > Pressed > Hover > Rest.
	control_visual_state : Bool, Bool, Bool -> ControlVisualState
	control_visual_state = |enabled, hovered, pressed|
		if !enabled {
			Disabled
		} else if pressed {
			Pressed
		} else if hovered {
			Hover
		} else {
			Rest
		}

	## Normalize a range slider's `{ min, max }` and `step` so `min <= max` and `step >= 1`.
	normalize_range : { min : I32, max : I32 }, I32 -> SliderDomain
	normalize_range = |range, step| {
		min_v = range.min.min(range.max)
		max_v = range.min.max(range.max)
		{ min: min_v, max: max_v, step: step.max(1) }
	}

	## Snap an integer value to the nearest `min + k * step` grid point and clamp to `[min, max]`.
	clamp_and_snap : I32, SliderDomain -> I32
	clamp_and_snap = |raw, domain| {
		if domain.max <= domain.min {
			return domain.min
		}
		clamped = raw.max(domain.min).min(domain.max)
		offset = clamped.to_i64() - domain.min.to_i64()
		step = domain.step.to_i64()
		snapped_steps = (offset + step // 2) // step
		snapped = domain.min.to_i64() + snapped_steps * step
		snapped.max(domain.min.to_i64()).min(domain.max.to_i64()).to_i32_wrap()
	}

	## Map a normalized track fraction (`0.0..=1.0`) to a snapped integer value in `domain`.
	value_from_frac : F64, SliderDomain -> I32
	value_from_frac = |x_frac, domain| {
		if domain.max <= domain.min {
			return domain.min
		}
		f = x_frac.max(0.0).min(1.0)
		span = (domain.max.to_i64() - domain.min.to_i64()).to_f64()
		raw = (domain.min.to_f64() + f * span).round_to_i64_try() ?? domain.min.to_i64()
		clamped = raw.max(domain.min.to_i64()).min(domain.max.to_i64()).to_i32_wrap()
		clamp_and_snap(clamped, domain)
	}

	## Map an integer value in `domain` to a normalized `0.0..=1.0` track fraction.
	frac_from_value : I32, SliderDomain -> F32
	frac_from_value = |v, domain| {
		span = domain.max.to_i64() - domain.min.to_i64()
		if span <= 0 {
			return 0.0
		}
		clamped = v.max(domain.min).min(domain.max)
		(clamped.to_i64() - domain.min.to_i64()).to_f32() / span.to_f32()
	}

	## Clamp and snap a `Ui.RangeValue` so `min <= low <= high <= max`.
	clamp_range_value : Ui.RangeValue, SliderDomain -> Ui.RangeValue
	clamp_range_value = |value, domain| {
		low = clamp_and_snap(value.low, domain)
		high = clamp_and_snap(value.high, domain).max(low)
		Ui.RangeValue.{ low, high }
	}

	## Choose which thumb a pointer press at `x_frac` should grab (nearest thumb; ties break toward direction of travel).
	choose_drag_thumb : F64, Ui.RangeValue, SliderDomain -> SliderThumb
	choose_drag_thumb = |x_frac, value, domain| {
		f = x_frac.max(0.0).min(1.0)
		low_f = frac_from_value(value.low, domain).to_f64()
		high_f = frac_from_value(value.high, domain).to_f64()
		dist_low = (f - low_f).abs()
		dist_high = (f - high_f).abs()
		if dist_low < dist_high {
			LowThumb
		} else if dist_high < dist_low {
			HighThumb
		} else if f >= high_f {
			HighThumb
		} else {
			LowThumb
		}
	}

	## Move one thumb to `target`, preserving `low <= high` and snapping to `domain`.
	apply_thumb_value : Ui.RangeValue, SliderThumb, I32, SliderDomain -> Ui.RangeValue
	apply_thumb_value = |current, thumb, target, domain| {
		base = clamp_range_value(current, domain)
		snapped = clamp_and_snap(target, domain)
		match thumb {
			LowThumb => Ui.RangeValue.{ low: snapped.min(base.high), high: base.high }
			HighThumb => Ui.RangeValue.{ low: base.low, high: snapped.max(base.low) }
		}
	}

	## Apply keyboard stepping (`ArrowLeft`/`Right`/`Up`/`Down`, `PageUp`/`PageDown`, `Home`/`End`) to one thumb.
	step_range_key : Ui.RangeValue, SliderThumb, Primitive.KeyEvent, SliderDomain -> Try(Ui.RangeValue, [Ignored])
	step_range_key = |current, thumb, key_ev, domain| {
		base = clamp_range_value(current, domain)
		span = (domain.max.to_i64() - domain.min.to_i64()).max(0)
		raw_page = (span // 10).max(domain.step.to_i64())
		page_steps = ((raw_page + domain.step.to_i64() - 1) // domain.step.to_i64()) * domain.step.to_i64()
		cur = match thumb {
			LowThumb => base.low.to_i64()
			HighThumb => base.high.to_i64()
		}
		target = match key_ev.key {
			"ArrowLeft" | "ArrowDown" => cur - domain.step.to_i64()
			"ArrowRight" | "ArrowUp" => cur + domain.step.to_i64()
			"PageDown" => cur - page_steps
			"PageUp" => cur + page_steps
			"Home" =>
				match thumb {
					LowThumb => domain.min.to_i64()
					HighThumb => base.low.to_i64()
				}
			"End" =>
				match thumb {
					LowThumb => base.high.to_i64()
					HighThumb => domain.max.to_i64()
				}
			_ => return Err(Ignored)
		}
		clamped = target.max(domain.min.to_i64()).min(domain.max.to_i64()).to_i32_wrap()
		Ok(apply_thumb_value(base, thumb, clamped, domain))
	}

	## Apply a UIA `a11y-action` (`Increment`, `Decrement`, `SetValue`) to one slider thumb.
	apply_a11y_slider_action : Ui.RangeValue, SliderThumb, Primitive.A11yActionEvent, SliderDomain -> Try(Ui.RangeValue, [Ignored])
	apply_a11y_slider_action = |current, thumb, action, domain| {
		base = clamp_range_value(current, domain)
		cur = match thumb {
			LowThumb => base.low.to_i64()
			HighThumb => base.high.to_i64()
		}
		match action {
			Increment => {
				next = (cur + domain.step.to_i64()).max(domain.min.to_i64()).min(domain.max.to_i64()).to_i32_wrap()
				Ok(apply_thumb_value(base, thumb, next, domain))
			}
			Decrement => {
				next = (cur - domain.step.to_i64()).max(domain.min.to_i64()).min(domain.max.to_i64()).to_i32_wrap()
				Ok(apply_thumb_value(base, thumb, next, domain))
			}
			SetValue(val) => {
				rounded = val.round_to_i64_try() ?? cur
				clamped = rounded.max(domain.min.to_i64()).min(domain.max.to_i64()).to_i32_wrap()
				Ok(apply_thumb_value(base, thumb, clamped, domain))
			}
			Click => Err(Ignored)
		}
	}

	## Generate normalized `0..1` histogram `ShapeBar` geometry from `bins`, coloring
	## bins inside `[low, high]` with `active_color` and outside bins with `muted_color`.
	histogram_bars : List(U32), Ui.RangeValue, SliderDomain, FluentTokens.Rgba, FluentTokens.Rgba -> List(Primitive.ShapeBar)
	histogram_bars = |bins, value, domain, active_color, muted_color| {
		count = bins.len()
		if count == 0 {
			return []
		}
		max_bin = bins.fold(0.U32, U32.max)
		if max_bin == 0 {
			return []
		}
		low_f = frac_from_value(value.low, domain)
		high_f = frac_from_value(value.high, domain)
		slot : F32
		slot = 1.0 / count.to_f32()
		bar_w : F32
		bar_w = slot * 0.78
		inset_x : F32
		inset_x = slot * 0.11
		var $bars = List.with_capacity(count)
		var $idx = 0.U64
		for bin in bins {
			center : F32
			center = ($idx.to_f32() + 0.5) * slot
			in_range = center >= low_f and center <= high_f
			h : F32
			h = if bin == 0 {
				0.0
			} else {
				(bin.to_f32() / max_bin.to_f32()).max(0.08)
			}
			$bars = $bars.append(
				Primitive.ShapeBar.{
					x: $idx.to_f32() * slot + inset_x,
					y: 1.0 - h,
					w: bar_w,
					h,
					r: 2.0,
					color: if (in_range) active_color else muted_color,
				},
			)
			$idx = $idx + 1
		}
		$bars
	}

	## Convert `Ui.Progress` into `Hidden`, `Indeterminate`, or clamped `Fraction(0.0..=1.0)`.
	progress_fraction : Ui.Progress -> [Hidden, Indeterminate, Fraction(F32)]
	progress_fraction = |p| match p {
		Idle => Hidden
		Indeterminate => Indeterminate
		Determinate({ total: 0, .. }) => Hidden
		Determinate({ completed, total }) => {
			clamped = completed.min(total)
			Fraction(clamped.to_f32() / total.to_f32())
		}
	}

	## Map `Ui.InfoBarSeverity` to its UIA live-region politeness (`Assertive` for `Critical`, `Polite` otherwise).
	info_bar_live : Ui.InfoBarSeverity -> Primitive.Live
	info_bar_live = |severity| match severity {
		Critical => Assertive
		_ => Polite
	}

	## SVG glyph path for each `Ui.InfoBarSeverity` badge (12×12 viewBox coordinates).
	info_bar_glyph_path : Ui.InfoBarSeverity -> Str
	info_bar_glyph_path = |severity| match severity {
		Informational => "M6 2.5 L6 3.5 M6 5.5 L6 9.5"
		Positive => "M2.5 6.2 L5.0 8.8 L9.5 3.5"
		Warning => "M6 2.5 L6 6.8 M6 8.8 L6 9.6"
		Critical => "M3.2 3.2 L8.8 8.8 M8.8 3.2 L3.2 8.8"
	}

	## SVG chevron path for `expander` (`expanded == True` points up; `False` points down).
	expander_chevron_path : Bool -> Str
	expander_chevron_path = |expanded|
		if (expanded) "M2.5 7.5 L6 4 L9.5 7.5" else "M2.5 4.5 L6 8 L9.5 4.5"

	## Derive deterministic `a11y-id` values for text field label and feedback linkage.
	text_field_a11y_id : Str, Str -> Str
	text_field_a11y_id = |label, suffix| {
		slug = slugify_id(label)
		if (slug.is_empty()) "field-${suffix}" else "field-${slug}-${suffix}"
	}
}

motion_transitions : Bool, List(Primitive.Transition) -> List(Primitive.Transition)
motion_transitions = |reduced_motion, items| if (reduced_motion) [] else items

text_paint_from_preset : FluentTokens.TextStyle, FluentTokens.Rgba, Primitive.TextAlign, Primitive.TextWrap -> Primitive.TextPaint
text_paint_from_preset = |preset, color, align, wrap| Primitive.TextPaint.{
	font_family: preset.font_family,
	font_size: preset.font_size,
	font_weight: preset.font_weight,
	color,
	align,
	wrap,
}

button_state_tokens : FluentTokens.Tokens, Ui.ButtonEmphasis, FluentControls.ControlVisualState -> FluentTokens.ButtonStateTokens
button_state_tokens = |tokens, emphasis, state| {
	variant = match emphasis {
		Standard => tokens.button.standard
		Accent => tokens.button.accent
		Subtle => tokens.button.subtle
		Critical => tokens.button.critical
	}
	match state {
		Rest => variant.rest
		Hover => variant.hover
		Pressed => variant.pressed
		Disabled => variant.disabled
	}
}

info_bar_tokens_for : FluentTokens.Tokens, Ui.InfoBarSeverity -> FluentTokens.InfoBarSeverityTokens
info_bar_tokens_for = |tokens, severity| match severity {
	Informational => tokens.info_bar.informational
	Positive => tokens.info_bar.success
	Warning => tokens.info_bar.warning
	Critical => tokens.info_bar.error
}

progress_tone_color : FluentTokens.Tokens, Ui.SemanticTone -> FluentTokens.Rgba
progress_tone_color = |tokens, tone| match tone {
	Accent => tokens.progress.accent
	Primary => tokens.progress.primary
	Secondary => tokens.progress.secondary
	Positive => tokens.progress.positive
	Warning => tokens.progress.warning
	Critical => tokens.progress.critical
}

field_state_tokens : FluentTokens.Tokens, Bool, Bool, Bool, Bool -> FluentTokens.FieldStateTokens
field_state_tokens = |tokens, enabled, hovered, focused, invalid|
	if !enabled {
		tokens.field.disabled
	} else if invalid {
		tokens.field.error
	} else if focused {
		tokens.field.focused
	} else if hovered {
		tokens.field.hover
	} else {
		tokens.field.rest
	}

indeterminate_progress_bars : FluentTokens.Rgba, F32 -> List(Primitive.ShapeBar)
indeterminate_progress_bars = |color, radius| [
	Primitive.ShapeBar.{ x: 0.1, y: 0.0, w: 0.35, h: 1.0, r: radius, color },
	Primitive.ShapeBar.{ x: 0.62, y: 0.0, w: 0.22, h: 1.0, r: radius, color },
]

is_activation_key : Str -> Bool
is_activation_key = |key| key == "Enter" or key == " " or key == "Space"

info_bar_dismiss_button : HandlerOf(ctx, {}), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
info_bar_dismiss_button = |on_dismiss, tokens| Engine.state(
	{ hovered: Bool.False, pressed: Bool.False, focused: Bool.False },
	|local| {
		tokens_l = tokens.lift()
		on_dismiss_l = on_dismiss.lift()
		on_hover = local.set_value(|s, hovered| { ..s, hovered })
		on_focus = local.set_value(|s, focused| { ..s, focused })
		on_down = local.set_value(|s, ev| if (ev.is_ok()) { ..s, pressed: Bool.True } else s)
		on_up = local.set_value(|s, _| { ..s, pressed: Bool.False })
		on_click_raw = on_dismiss_l.from_payload_by(Engine.const({}), |_, _| {})

		paint = { local: local.signal(), tokens: tokens_l }.Engine.Signal.map(
			|{ local: s, tokens: t }| {
				state = button_state_tokens(t, Subtle, FluentControls.control_visual_state(Bool.True, s.hovered, s.pressed))
				Primitive.Paint.{
					fill: if (state.fill.a > 0) Color(state.fill) else NoFill,
					border_color: if (s.focused) Color(t.focus_outer) else NoBorder,
					border_width: if (s.focused) Uniform(1.0) else Uniform(0.0),
					radius: 4.0,
					cursor: Pointer,
					transitions: motion_transitions(t.reduced_motion, [{ prop: "fill", duration_ms: 120, ease: EaseOut }]),
				}
			},
		)
		Primitive.box(
			{
				layout: Engine.const(
					Primitive.Layout.{
						dir: Stack,
						align: Center,
						justify: Center,
						w: Px(28.0),
						h: Px(28.0),
						shrink: 0.0,
					},
				),
				paint,
				a11y: Engine.const(
					Primitive.A11y.{
						role: Role(Button),
						name: "Dismiss",
						actions: [Click, Focus],
					},
				),
				input: {
					focusable: Engine.const(Bool.True),
					on_click: OnClickRaw(on_click_raw),
					on_hover_change: Handle(on_hover),
					on_focus_change: Handle(on_focus),
					on_pointer_down: Handle(on_down),
					on_pointer_up: Handle(on_up),
				},
			},
			[
				Primitive.shape({
					layout: Engine.const(Primitive.Layout.{ w: Px(10.0), h: Px(10.0) }),
					shape: tokens_l.map(
						|t| Primitive.ShapePaint.{
							kind: Path("M2 2 L8 8 M8 2 L2 8"),
							stroke_color: Color(t.text_primary),
							stroke_width: 1.5,
						},
					),
				}),
			],
		)
	},
)

slugify_id : Str -> Str
slugify_id = |text| {
	var $out = List.with_capacity(text.count_utf8_bytes())
	var $last_dash = Bool.True
	for byte in text.to_utf8() {
		if (byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9') {
			$out = $out.append(byte)
			$last_dash = Bool.False
		} else if byte >= 'A' and byte <= 'Z' {
			$out = $out.append(byte + 32)
			$last_dash = Bool.False
		} else if !$last_dash {
			$out = $out.append('-')
			$last_dash = Bool.True
		}
	}
	raw = Str.from_utf8($out) ?? ""
	raw.drop_suffix("-")
}

## Range slider domain normalization, step snapping, and fraction mapping clamp cleanly.
expect {
	d = FluentControls.normalize_range({ min: 0, max: 100 }, 5)
	rev = FluentControls.normalize_range({ min: 50, max: 10 }, 0)
	neg = FluentControls.normalize_range({ min: -50, max: 50 }, 5)
	d == { min: 0, max: 100, step: 5 }
		and rev == { min: 10, max: 50, step: 1 }
		and FluentControls.clamp_and_snap(13, d) == 15
		and FluentControls.clamp_and_snap(12, d) == 10
		and FluentControls.clamp_and_snap(-20, d) == 0
		and FluentControls.clamp_and_snap(250, d) == 100
		and FluentControls.clamp_and_snap(-23, neg) == -25
		and FluentControls.value_from_frac(0.5, neg) == 0
		and FluentControls.value_from_frac(0.0, neg) == -50
		and FluentControls.value_from_frac(0.0, d) == 0
		and FluentControls.value_from_frac(0.5, d) == 50
		and FluentControls.value_from_frac(1.0, d) == 100
		and FluentControls.value_from_frac(-0.5, d) == 0
		and FluentControls.value_from_frac(1.5, d) == 100
}

## Dual-thumb dragging, low/high clamping, keyboard stepping, and UIA a11y-actions keep low <= high.
expect {
	d = FluentControls.normalize_range({ min: 0, max: 100 }, 5)
	start = Ui.RangeValue.{ low: 20, high: 80 }
	# Nearest thumb selection and tie-breaking when overlapping.
	pick_low = FluentControls.choose_drag_thumb(0.15, start, d)
	pick_high = FluentControls.choose_drag_thumb(0.85, start, d)
	overlap = Ui.RangeValue.{ low: 50, high: 50 }
	tie_right = FluentControls.choose_drag_thumb(0.55, overlap, d)
	tie_left = FluentControls.choose_drag_thumb(0.45, overlap, d)

	# Crossing prevention: dragging low past high clamps at high, and vice versa.
	low_clamped = FluentControls.apply_thumb_value(start, LowThumb, 95, d)
	high_clamped = FluentControls.apply_thumb_value(start, HighThumb, 5, d)

	# Keyboard stepping: arrows, page up/down, home/end, and unknown key ignored.
	key = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{} }
	k_right = FluentControls.step_range_key(start, LowThumb, key("ArrowRight"), d)
	k_left = FluentControls.step_range_key(start, HighThumb, key("ArrowLeft"), d)
	k_page_up = FluentControls.step_range_key(start, LowThumb, key("PageUp"), d)
	k_home = FluentControls.step_range_key(start, LowThumb, key("Home"), d)
	k_end = FluentControls.step_range_key(start, LowThumb, key("End"), d)
	k_high_home = FluentControls.step_range_key(start, HighThumb, key("Home"), d)
	k_ignored = FluentControls.step_range_key(start, LowThumb, key("Tab"), d)

	# A11y actions: increment, decrement, set-value, and click ignored.
	a_inc = FluentControls.apply_a11y_slider_action(start, LowThumb, Increment, d)
	a_dec = FluentControls.apply_a11y_slider_action(start, HighThumb, Decrement, d)
	a_set = FluentControls.apply_a11y_slider_action(start, LowThumb, SetValue(37.0), d)
	a_click = FluentControls.apply_a11y_slider_action(start, LowThumb, Click, d)

	pick_low == LowThumb
		and pick_high == HighThumb
		and tie_right == HighThumb
		and tie_left == LowThumb
		and low_clamped == Ui.RangeValue.{ low: 80, high: 80 }
		and high_clamped == Ui.RangeValue.{ low: 20, high: 20 }
		and k_right == Ok(Ui.RangeValue.{ low: 25, high: 80 })
		and k_left == Ok(Ui.RangeValue.{ low: 20, high: 75 })
		and k_page_up == Ok(Ui.RangeValue.{ low: 30, high: 80 })
		and k_home == Ok(Ui.RangeValue.{ low: 0, high: 80 })
		and k_end == Ok(Ui.RangeValue.{ low: 80, high: 80 })
		and k_high_home == Ok(Ui.RangeValue.{ low: 20, high: 20 })
		and k_ignored == Err(Ignored)
		and a_inc == Ok(Ui.RangeValue.{ low: 25, high: 80 })
		and a_dec == Ok(Ui.RangeValue.{ low: 20, high: 75 })
		and a_set == Ok(Ui.RangeValue.{ low: 35, high: 80 })
		and a_click == Err(Ignored)
}

## Pure-Roc histogram bar generation normalizes heights to 0..1 and colors active vs muted bins.
expect {
	d = FluentControls.normalize_range({ min: 0, max: 100 }, 1)
	active = SystemFacts.rgb(0, 103, 192)
	muted = SystemFacts.rgb(180, 180, 180)
	bars = FluentControls.histogram_bars([10, 40, 20, 0], Ui.RangeValue.{ low: 25, high: 75 }, d, active, muted)
	empty = FluentControls.histogram_bars([], Ui.RangeValue.{ low: 0, high: 100 }, d, active, muted)
	zeros = FluentControls.histogram_bars([0, 0, 0], Ui.RangeValue.{ low: 0, high: 100 }, d, active, muted)
	colors = bars.map(|b| b.color)
	heights = bars.map(|b| b.h)
	empty == []
		and zeros == []
		and bars.len() == 4
		and colors == [muted, active, active, muted]
		and heights == [0.25, 1.0, 0.5, 0.0]
}

## Control helper functions map Progress, InfoBar severity, Expander chevron, visual state, and field a11y IDs.
expect {
	prog = [
		FluentControls.progress_fraction(Idle),
		FluentControls.progress_fraction(Indeterminate),
		FluentControls.progress_fraction(Determinate({ completed: 0, total: 0 })),
		FluentControls.progress_fraction(Determinate({ completed: 3, total: 4 })),
		FluentControls.progress_fraction(Determinate({ completed: 9, total: 4 })),
	]
	lives = [Informational, Positive, Warning, Critical].map(FluentControls.info_bar_live)
	states = [
		FluentControls.control_visual_state(Bool.False, Bool.True, Bool.True),
		FluentControls.control_visual_state(Bool.True, Bool.True, Bool.True),
		FluentControls.control_visual_state(Bool.True, Bool.True, Bool.False),
		FluentControls.control_visual_state(Bool.True, Bool.False, Bool.False),
	]
	prog == [Hidden, Indeterminate, Hidden, Fraction(0.75), Fraction(1.0)]
		and lives == [Polite, Polite, Polite, Assertive]
		and states == [Disabled, Pressed, Hover, Rest]
		and FluentControls.expander_chevron_path(Bool.True) != FluentControls.expander_chevron_path(Bool.False)
		and FluentControls.text_field_a11y_id("Email Address", "label") == "field-email-address-label"
		and FluentControls.text_field_a11y_id("  ", "feedback") == "field-feedback"
}

## Every first-wave Fluent control composes, type-checks against Ui props, and mounts cleanly via Engine.mounts.
expect {
	bytes = Engine.mounts(
		Engine.program(
			|| Engine.state(
				{ text: "hello", open: Bool.True, range: Ui.RangeValue.{ low: 20, high: 80 } },
				|local| {
					tokens = Engine.const(FluentTokens.default_light)
					on_press = local.set_value(|s, _| s)
					on_unit = local.set_value(|s, _| s)
					on_toggle = local.set_value(|s, open| { ..s, open })
					on_input = local.set_value(|s, text| { ..s, text })
					on_range = local.set_value(|s, range| { ..s, range })
					Primitive.box(
						{ layout: Engine.const(Primitive.Layout.{ dir: Column, gap: 12.0 }) },
						[
							FluentControls.info_bar(
								{
									severity: Engine.const(Warning),
									title: Engine.const("Update ready"),
									message: Engine.const("Restart to apply."),
									dismiss: Dismissible(on_unit),
									action: Action({ label: Engine.const("Restart"), on_press }),
								},
								tokens,
							),
							FluentControls.expander(
								{
									title: Engine.const("Advanced"),
									subtitle: Engine.const("Proxy settings"),
									expanded: local.signal().map(|s| s.open),
									on_toggle,
								},
								Primitive.text(Engine.const("Body content"), {}),
								tokens,
							),
							FluentControls.progress(
								Engine.const(Determinate({ completed: 3, total: 4 })),
								{ label: Engine.const("Upload"), tone: Engine.const(Positive) },
								tokens,
							),
							FluentControls.progress(
								Engine.const(Indeterminate),
								{ label: Engine.const("Syncing") },
								tokens,
							),
							FluentControls.range_slider(
								local.signal().map(|s| s.range),
								{
									reference: "price-slider",
									label: Engine.const("Price"),
									range: { min: 0, max: 100 },
									step: 5,
									bins: Engine.const([4, 18, 42, 31, 9]),
									on_change: on_range,
								},
								tokens,
							),
							FluentControls.text_field(
								local.signal().map(|s| s.text),
								{
									label: Engine.const("Display Name"),
									placeholder: "Enter name",
									on_input,
									feedback: Engine.const(Invalid("Too short")),
								},
								tokens,
							),
							FluentControls.button(Engine.const("Save"), { on_press, emphasis: Accent }, tokens),
							FluentControls.button(Engine.const("Cancel"), { on_press, emphasis: Subtle }, tokens),
							FluentControls.link(Engine.const("Learn more"), { on_press: on_press }, tokens),
						],
					)
				},
			),
		),
	)
	bytes > 0
}
