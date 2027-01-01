import FluentControls
import FluentOverlays
import FluentPickers
import FormsValidation
import Primitive
import Program
import Signals exposing [Elem, HandlerOf, Signal]

## Platform-private date-range and date-time pickers: `DateRange`, 8 built-in
## `DateRangePreset`s (handling leap years and quarter boundaries), single- or
## dual-month range calendar with hover preview and `first_day_of_week`,
## `date_range_picker`, and combined `date_time_picker`.
FormsDateRange := [].{

	## Inclusive Gregorian date range guaranteed to satisfy `start <= end`.
	DateRange := { start : FluentPickers.CivilDate, end : FluentPickers.CivilDate }.{

		## Normalize endpoints so `start <= end` always holds.
		from_bounds : FluentPickers.CivilDate, FluentPickers.CivilDate -> DateRange
		from_bounds = |a, b|
			if FluentPickers.compare_dates(a, b) == Gt {
				DateRange.{ start: b, end: a }
			} else {
				DateRange.{ start: a, end: b }
			}

		## Inclusive number of calendar days in the range (`start == end` -> `1`).
		days : DateRange -> U64
		days = |r| (FluentPickers.date_to_days(r.end) - FluentPickers.date_to_days(r.start) + 1).to_u64_wrap()

		## True when `start <= date <= end`.
		contains : DateRange, FluentPickers.CivilDate -> Bool
		contains = |r, date|
			FluentPickers.compare_dates(date, r.start) != Lt and FluentPickers.compare_dates(date, r.end) != Gt

		## ISO range text (`"YYYY-MM-DD – YYYY-MM-DD"`).
		to_iso : DateRange -> Str
		to_iso = |r| "${r.start.to_iso()} – ${r.end.to_iso()}"

		is_eq : DateRange, DateRange -> Bool
		is_eq = |a, b| a.start == b.start and a.end == b.end
	}

	## Optional date range selection.
	DateRangeSelection : [NoRange, Range(DateRange)]

	## Built-in and custom date-range presets.
	DateRangePreset : [
		Today,
		Yesterday,
		Last7Days,
		Last30Days,
		ThisMonth,
		LastMonth,
		MonthToDate,
		PreviousMonth,
		QuarterToDate,
		YearToDate,
		CustomDays({ key : Str, label : Str, days : U32 }),
		CustomRange({ key : Str, label : Str, range : DateRange }),
	]

	## Single-month, dual-month, or responsive calendar layout.
	DateRangeCalendarLayout : [DualMonth, SingleMonth, AutoResponsive]

	## Combined Gregorian civil date and local clock time.
	CivilDateTime := { date : FluentPickers.CivilDate, time : FluentPickers.CivilTime }.{

		## ISO text (`"YYYY-MM-DD HH:MM"` or `"YYYY-MM-DD HH:MM:SS"`).
		to_iso : CivilDateTime -> Str
		to_iso = |dt| "${dt.date.to_iso()} ${dt.time.to_iso()}"

		## ISO text at explicit time precision (`Minutes` or `Seconds`).
		to_iso_with : CivilDateTime, FluentPickers.TimePrecision -> Str
		to_iso_with = |dt, precision| "${dt.date.to_iso()} ${dt.time.to_iso_with(precision)}"

		is_eq : CivilDateTime, CivilDateTime -> Bool
		is_eq = |a, b| a.date == b.date and a.time == b.time
	}

	## Optional combined date-time selection.
	DateTimeSelection : [NoDateTime, DateTime(CivilDateTime)]

	## Props for `FormsDateRange.date_range_picker`.
	DateRangePickerProps(ctx) := {
		label : Signal(ctx, Str),
		label_visibility : FluentControls.LabelVisibility ?? Visible,
		value : Signal(ctx, DateRangeSelection),
		today : Signal(ctx, FluentPickers.CivilDate),
		min : Signal(ctx, FluentPickers.DateLimit) ?? Signals.const(NoLimit),
		max : Signal(ctx, FluentPickers.DateLimit) ?? Signals.const(NoLimit),
		min_span_days : U32 ?? 1,
		max_span_days : [NoMaxSpan, MaxDays(U32)] ?? NoMaxSpan,
		is_date_disabled : (FluentPickers.CivilDate -> Bool) ?? |_| Bool.False,
		first_day_of_week : FluentPickers.Weekday ?? Sunday,
		presets : List(DateRangePreset) ?? [Today, Yesterday, Last7Days, Last30Days, ThisMonth, LastMonth, QuarterToDate, YearToDate],
		calendar_layout : DateRangeCalendarLayout ?? AutoResponsive,
		show_clear : Bool ?? Bool.True,
		placeholder : Str ?? "YYYY-MM-DD – YYYY-MM-DD",
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		required : Bool ?? Bool.False,
		feedback : Signal(ctx, FluentControls.Feedback) ?? Signals.const(Clear),
		width : FluentControls.SizeSpec ?? Fill,
		reference : Str ?? "",
		on_change : HandlerOf(ctx, DateRangeSelection),
	}

	## Props for `FormsDateRange.date_time_picker`.
	DateTimePickerProps(ctx) := {
		label : Signal(ctx, Str),
		label_visibility : FluentControls.LabelVisibility ?? Visible,
		value : Signal(ctx, DateTimeSelection),
		now : Signal(ctx, DateTimeSelection) ?? Signals.const(NoDateTime),
		min : Signal(ctx, FluentPickers.DateLimit) ?? Signals.const(NoLimit),
		max : Signal(ctx, FluentPickers.DateLimit) ?? Signals.const(NoLimit),
		is_date_disabled : (FluentPickers.CivilDate -> Bool) ?? |_| Bool.False,
		first_day_of_week : FluentPickers.Weekday ?? Sunday,
		minute_increment : U8 ?? 1,
		second_increment : U8 ?? 1,
		precision : FluentPickers.TimePrecision ?? Minutes,
		use_24_hour : Bool ?? Bool.True,
		show_clear : Bool ?? Bool.True,
		placeholder : Str ?? "YYYY-MM-DD HH:MM",
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		required : Bool ?? Bool.False,
		feedback : Signal(ctx, FluentControls.Feedback) ?? Signals.const(Clear),
		width : FluentControls.SizeSpec ?? Fill,
		reference : Str ?? "",
		on_change : HandlerOf(ctx, DateTimeSelection),
	}

	# --- Pure Preset, Parsing & Validation Helpers ---

	## Resolve a `DateRangePreset` relative to `today`.
	resolve_preset : DateRangePreset, FluentPickers.CivilDate -> DateRange
	resolve_preset = |preset, today| match preset {
		Today => DateRange.{ start: today, end: today }
		Yesterday => {
			y = FluentPickers.add_days(today, -1) ?? FluentPickers.earliest_date
			DateRange.{ start: y, end: y }
		}
		Last7Days => {
			s = FluentPickers.add_days(today, -6) ?? FluentPickers.earliest_date
			DateRange.from_bounds(s, today)
		}
		Last30Days => {
			s = FluentPickers.add_days(today, -29) ?? FluentPickers.earliest_date
			DateRange.from_bounds(s, today)
		}
		ThisMonth | MonthToDate => {
			s = FluentPickers.CivilDate.{ year: today.year, month: today.month, day: 1 }
			DateRange.from_bounds(s, today)
		}
		LastMonth | PreviousMonth => {
			prev = FluentPickers.step_month(FluentPickers.month_of(today), -1) ?? { year: 1753, month: 1 }
			last_day = FluentPickers.days_in_month(prev.year, prev.month)
			DateRange.{
				start: FluentPickers.CivilDate.{ year: prev.year, month: prev.month, day: 1 },
				end: FluentPickers.CivilDate.{ year: prev.year, month: prev.month, day: last_day },
			}
		}
		QuarterToDate => {
			q_month = (((today.month - 1) // 3) * 3 + 1)
			s = FluentPickers.CivilDate.{ year: today.year, month: q_month, day: 1 }
			DateRange.from_bounds(s, today)
		}
		YearToDate => {
			s = FluentPickers.CivilDate.{ year: today.year, month: 1, day: 1 }
			DateRange.from_bounds(s, today)
		}
		CustomDays({ days, .. }) => {
			span = days.max(1).to_i64() - 1
			s = FluentPickers.add_days(today, -span) ?? FluentPickers.earliest_date
			DateRange.from_bounds(s, today)
		}
		CustomRange({ range, .. }) => range
	}

	## Display label for a `DateRangePreset`.
	preset_label : DateRangePreset -> Str
	preset_label = |preset| match preset {
		Today => "Today"
		Yesterday => "Yesterday"
		Last7Days => "Last 7 days"
		Last30Days => "Last 30 days"
		ThisMonth => "This month"
		LastMonth => "Last month"
		MonthToDate => "Month to date"
		PreviousMonth => "Previous month"
		QuarterToDate => "Quarter to date"
		YearToDate => "Year to date"
		CustomDays({ label, .. }) => label
		CustomRange({ label, .. }) => label
	}

	## Intersect a candidate `DateRange` against `bounds` and validate `[min_span_days, max_span_days]`.
	clamp_range_to_bounds : DateRange, FluentPickers.DateBounds, U32, [NoMaxSpan, MaxDays(U32)] -> Try(DateRange, [OutOfBounds, SpanOutOfRange])
	clamp_range_to_bounds = |r, bounds, min_span_days, max_span_days| {
		if FluentPickers.compare_dates(r.end, bounds.min) == Lt or FluentPickers.compare_dates(r.start, bounds.max) == Gt {
			return Err(OutOfBounds)
		}
		clamped = DateRange.{
			start: FluentPickers.clamp_date(r.start, bounds),
			end: FluentPickers.clamp_date(r.end, bounds),
		}
		span = clamped.days()
		if span < min_span_days.max(1).to_u64() {
			return Err(SpanOutOfRange)
		}
		match max_span_days {
			NoMaxSpan => Ok(clamped)
			MaxDays(lim) => if (span > lim.to_u64()) Err(SpanOutOfRange) else Ok(clamped)
		}
	}

	## Parse `"YYYY-MM-DD – YYYY-MM-DD"` (accepting `–`, ` - `, `..`, or ` to ` separators).
	parse_date_range : Str -> Try(DateRange, [Empty, BadFormat, InvalidDate])
	parse_date_range = |raw| {
		trimmed = raw.trim()
		if trimmed.is_empty() {
			return Err(Empty)
		}
		pair = split_range_pair(trimmed) ? |_| BadFormat
		start = FluentPickers.parse_date(pair.0) ? |_| InvalidDate
		end = FluentPickers.parse_date(pair.1) ? |_| InvalidDate
		Ok(DateRange.from_bounds(start, end))
	}

	## Parse `"YYYY-MM-DD HH:MM"`, `"YYYY-MM-DD HH:MM:SS"`, or ISO `"YYYY-MM-DDTHH:MM(:SS)"`.
	parse_date_time : Str -> Try(CivilDateTime, [Empty, BadFormat, InvalidDate, InvalidTime])
	parse_date_time = |raw| {
		trimmed = raw.trim()
		if trimmed.is_empty() {
			return Err(Empty)
		}
		(date_part, time_part) = if trimmed.contains("T") {
			match trimmed.split_on("T") {
				[d, t] => (d, t)
				_ => return Err(BadFormat)
			}
		} else {
			match trimmed.split_on(" ") {
				[d, t] => (d, t)
				[d, t, ampm] => (d, "${t} ${ampm}")
				_ => return Err(BadFormat)
			}
		}
		date = FluentPickers.parse_date(date_part) ? |_| InvalidDate
		time = FluentPickers.parse_time(time_part) ? |_| InvalidTime
		Ok(CivilDateTime.{ date, time })
	}

	## Validation combinator requiring a `Range(DateRange)` inside `DateRangeSelection`.
	required_date_range : Str, Str, Str, DateRangeSelection -> FormsValidation.Check(DateRange)
	required_date_range = |field_key, reference, message, sel| match sel {
		NoRange => FormsValidation.Check.fail(FormsValidation.FieldError.{ field: field_key, reference, code: Required, message })
		Range(r) => FormsValidation.Check.ok(r)
	}

	# --- Interactive Controls ---

	## Fluent 2 `DateRangePicker` with a preset rail, single- or dual-month range
	## calendar, hover range preview, `first_day_of_week`, blackout dates, and
	## `Clear`/`Apply` actions.
	date_range_picker : DateRangePickerProps(ctx) -> Elem(ctx)
	date_range_picker = |props| Signals.state(
		{
			open: Bool.False,
			draft: Clean,
			draft_base: NoRange,
			left_view: { year: 2026.U16, month: 1.U8 },
			picking: Idle,
			pending: NoRange,
		},
		|local| {
			value_l = props.value.lift()
			today_l = props.today.lift()
			label_l = props.label.lift()
			enabled_l = props.enabled.lift()
			feedback_l = props.feedback.lift()
			on_change_l = props.on_change.lift()
			bounds = { min: props.min.lift(), max: props.max.lift() }.Signals.Signal.map(|{ min, max }| FluentPickers.date_bounds(min, max))
			state = local.signal()
			reading = { s: state, val: value_l, today: today_l, bounds, en: enabled_l }.Signals.Signal

			is_disabled = props.is_date_disabled
			first_wd = props.first_day_of_week
			open_sig = { s: state, en: enabled_l }.Signals.Signal.map(|{ s, en }| s.open and en)

			display = { s: state, val: value_l }.Signals.Signal.map(
				|{ s, val }| match s.draft {
					Dirty(text) if s.draft_base == val => text
					_ =>
						match val {
							NoRange => ""
							Range(r) => r.to_iso()
						}
				},
			)

			active_preview = { s: state, val: value_l }.Signals.Signal.map(
				|{ s, val }| match s.picking {
					PickingEnd({ anchor, hover }) =>
						match hover {
							Date(h) => Range(DateRange.from_bounds(anchor, h))
							NoDate => Range(DateRange.{ start: anchor, end: anchor })
						}
					Idle =>
						match s.pending {
							Range(r) => Range(r)
							NoRange => val
						}
				},
			)

			on_input = local.set_value_by(value_l, |s, cur, text| { ..s, draft: Dirty(text), draft_base: cur })
			on_key = {
				commit_sel = on_change_l.from_payload_by(
					reading,
					|r, ev| match ev {
						Ok(key_ev) if r.en and key_ev.key == "Enter" =>
							match r.s.draft {
								Dirty(text) if r.s.draft_base == r.val =>
									match FormsDateRange.parse_date_range(text) {
										Err(Empty) => NoRange
										Ok(rng) =>
											match FormsDateRange.clamp_range_to_bounds(rng, r.bounds, props.min_span_days, props.max_span_days) {
												Ok(valid) => Range(valid)
												Err(_) => r.val
											}
										Err(_) => r.val
									}
								_ => r.val
							}
						_ => r.val
					},
				)
				st_h = local.set_value(
					|s, ev| match ev {
						Ok(key_ev) if key_ev.key == "Enter" or key_ev.key == "Escape" => { ..s, draft: Clean, open: Bool.False, picking: Idle }
						_ => s
					},
				)
				commit_sel.also(st_h)
			}

			on_toggle = local.set_value_by(
				reading,
				|s, r, _|
					if !r.en {
						s
					} else if s.open {
						{ ..s, open: Bool.False, picking: Idle }
					} else {
						anchor_date = match r.val {
							Range(rng) => rng.start
							NoRange => r.today
						}
						{ ..s, open: Bool.True, left_view: FluentPickers.month_of(anchor_date), pending: r.val, picking: Idle }
					},
			)
			on_dismiss = local.update(|s| { ..s, open: Bool.False, picking: Idle })
			on_prev = local.set_value(|s, _| { ..s, left_view: FluentPickers.step_month(s.left_view, -1) ?? s.left_view })
			on_next = local.set_value(|s, _| { ..s, left_view: FluentPickers.step_month(s.left_view, 1) ?? s.left_view })

			on_day_click = |month_offset, cell_idx|
				local.set_value_by(
					reading,
					|s, r, _| {
						view = FluentPickers.step_month(s.left_view, month_offset) ?? s.left_view
						match FluentPickers.grid_cell_date_with(view, first_wd, cell_idx, r.bounds, is_disabled) {
							Err(_) => s
							Ok(date) =>
								match s.picking {
									Idle => { ..s, picking: PickingEnd({ anchor: date, hover: Date(date) }) }
									PickingEnd({ anchor, .. }) => {
										candidate = DateRange.from_bounds(anchor, date)
										match FormsDateRange.clamp_range_to_bounds(candidate, r.bounds, props.min_span_days, props.max_span_days) {
											Ok(valid) => { ..s, picking: Idle, pending: Range(valid) }
											Err(_) => { ..s, picking: PickingEnd({ anchor: date, hover: Date(date) }) }
										}
									}
								}
						}
					},
				)

			on_day_hover = |month_offset, cell_idx|
				local.set_value_by(
					reading,
					|s, r, hovered|
						if !hovered {
							s
						} else {
							match s.picking {
								Idle => s
								PickingEnd({ anchor, .. }) => {
									view = FluentPickers.step_month(s.left_view, month_offset) ?? s.left_view
									match FluentPickers.grid_cell_date_with(view, first_wd, cell_idx, r.bounds, is_disabled) {
										Ok(d) => { ..s, picking: PickingEnd({ anchor, hover: Date(d) }) }
										Err(_) => s
									}
								}
							}
						},
				)

			on_apply =
				on_change_l
					.from_payload_by(
						{ preview: active_preview, val: value_l }.Signals.Signal,
						|{ preview, .. }, _| preview,
					)
					.also(local.update(|s| { ..s, open: Bool.False, draft: Clean, picking: Idle }))

			on_clear =
				on_change_l
					.from_payload_by(Signals.const({}), |_, _| NoRange)
					.also(local.update(|s| { ..s, open: Bool.False, draft: Clean, pending: NoRange, picking: Idle }))

			preset_btn = |preset| {
				on_preset =
					on_change_l
						.from_payload_by(
							reading,
							|r, _| {
								resolved = FormsDateRange.resolve_preset(preset, r.today)
								match FormsDateRange.clamp_range_to_bounds(resolved, r.bounds, props.min_span_days, props.max_span_days) {
									Ok(valid) => Range(valid)
									Err(_) => r.val
								}
							},
						)
						.also(local.update(|s| { ..s, open: Bool.False, draft: Clean, picking: Idle }))
				Primitive.static_box(
					{
						layout: { dir: Row, align: Center, h: Px(32.0), pad: Primitive.Edges.{ top: 4.0, right: 10.0, bottom: 4.0, left: 10.0 } },
						paint: { fill_token: "@subtle.transparent", hover_fill: "@subtle.secondary", pressed_fill: "@subtle.tertiary", radius: 4.0, cursor: Pointer },
						a11y: { role: Role(ListBoxOption), name: FormsDateRange.preset_label(preset) },
						input: { focusable: Focusable, capture_pointer: CaptureOnPress, on_click: OnClick(on_preset) },
					},
					[
						Primitive.static_text_literal(
							FormsDateRange.preset_label(preset),
							{ style: { text_style: "body", text_tone: "primary", wrap: NoWrap } },
						),
					],
				)
			}

			is_invalid = feedback_l.map(|fb| FluentControls.is_feedback_invalid(fb))
			has_fb = feedback_l.map(|fb| FluentControls.has_feedback(fb))
			fb_msg = feedback_l.map(|fb| FluentControls.feedback_message(fb))
			label_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "drange-label"))
			fb_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "drange-feedback"))
			has_visible_label = match props.label_visibility {
				AccessibleOnly => Signals.const(Bool.False)
				Visible => label_l.map(|l| !l.is_empty())
			}

			Primitive.static_box(
				{
					layout: FluentControls.control_width_layout(props.width),
					a11y: { role: Role(Group) },
					extra_attrs: [Signals.attr("spec-kind", "date-range-picker")],
				},
				[
					Signals.when(
						has_visible_label,
						|| Primitive.static_text(
							label_l,
							{
								layout: { layout_margin: Primitive.Edges.{ bottom: 4.0 } },
								style: { text_style: "body", text_tone: "primary", disabled_color: "@text.disabled", wrap: Wrap },
								extra_attrs: [Signals.attr_s("a11y-id", label_id)],
							},
						),
						|| empty_box({}),
					),
					Primitive.static_box(
						{
							layout: { dir: Row, align: Center, w: Pct(100.0), h: Px(32.0), min_h: Px(32.0) },
							paint: {
								fill_token: "@field.rest.fill",
								hover_fill: "@field.hover.fill",
								disabled_fill: "@field.disabled.fill",
								border_token: "@field.rest.border",
								focus_border: "@field.focused.border",
								border_width: Uniform(1.0),
								radius: 4.0,
								clip: Bool.True,
							},
						},
						[
							Primitive.static_text_edit({
								value: display,
								placeholder: props.placeholder,
								enabled: EnabledS(enabled_l),
								layout: { pad: Primitive.Edges.{ top: 5.0, right: 6.0, bottom: 6.0, left: 10.0 }, grow: 1.0, shrink: 1.0, min_h: Px(30.0) },
								style: {
									color_token: "@text.primary",
									placeholder_color_token: "@field.placeholder",
									selection_color_token: "@field.selection",
									caret_color_token: "@field.caret",
									numerals: Tabular,
								},
								a11y: { role: Role(TextInput), required: props.required },
								on_input,
								on_key_down: Handle(on_key),
								reference: props.reference,
								extra_attrs: [
									Signals.attr_presence("a11y-name", label_l.map(|l| if (l.is_empty()) Absent else Present(l))),
									Signals.attr_presence("a11y-disabled", enabled_l.map(|en| if (en) Absent else Present("true"))),
									Signals.attr_presence("a11y-invalid", is_invalid.map(|bad| if (bad) Present("true") else Absent)),
								],
							}),
							Primitive.static_box(
								{
									layout: { dir: Stack, align: Center, justify: Center, w: Px(32.0), h: Pct(100.0), shrink: 0.0 },
									paint: { fill_token: "@subtle.transparent", hover_fill: "@subtle.secondary", pressed_fill: "@subtle.tertiary", radius: 4.0, cursor: Pointer },
									a11y: { role: Role(Button), name: "Choose date range" },
									input: { focusable: FocusableS(enabled_l), capture_pointer: CaptureOnPress, on_click: OnClick(on_toggle) },
									extra_attrs: [Signals.attr_s("a11y-expanded", open_sig.map(|o| if (o) "true" else "false"))],
								},
								[
									Primitive.static_text_literal(
										"\u(E787)",
										{ style: { font_family: "Segoe Fluent Icons", font_size: 12.0, color_token: "@text.primary", align: Center, wrap: NoWrap } },
									),
								],
							),
						],
					),
					# Inline the flyout-body lambda instead of a local `= ||` binding: Roc 0.1.0's Boxy
					# backend emits a use-before-init decref on let-bound 0-arg polymorphic closures.
					FluentOverlays.hosted_flyout(
						{
							open: open_sig,
							on_dismiss,
							label: Signals.const("Date range calendar"),
							placement: BottomStart,
							max_w: Px(760.0),
						},
						Signals.when(
							open_sig,
							|| {
								calendars_row = match props.calendar_layout {
									SingleMonth => Primitive.static_box(
										{ layout: { dir: Row, align: Start } },
										[
											range_month_pane_view({
												left_view: state.map(|s| s.left_view),
												month_offset: 0,
												first_wd,
												bounds,
												active_preview,
												today: today_l,
												is_disabled,
												on_day_click,
												on_day_hover,
											}),
										],
									)
									DualMonth | AutoResponsive => Primitive.static_box(
										{
											layout: {
												dir: Row,
												align: Start,
												gap: 8.0,
												stack_below: if (props.calendar_layout == AutoResponsive) 540.0 else 0.0,
											},
										},
										[
											range_month_pane_view({
												left_view: state.map(|s| s.left_view),
												month_offset: 0,
												first_wd,
												bounds,
												active_preview,
												today: today_l,
												is_disabled,
												on_day_click,
												on_day_hover,
											}),
											range_month_pane_view({
												left_view: state.map(|s| s.left_view),
												month_offset: 1,
												first_wd,
												bounds,
												active_preview,
												today: today_l,
												is_disabled,
												on_day_click,
												on_day_hover,
											}),
										],
									)
								}

								summary_text = active_preview.map(
									|p| match p {
										NoRange => "Select start and end dates"
										Range(r) => "Selected: ${r.to_iso()} (${r.days().to_str()} days)"
									},
								)

								preset_rail = if props.presets.is_empty() {
									empty_box({})
								} else {
									Primitive.static_box(
										{
											layout: { dir: Column, gap: 2.0, w: Px(148.0), pad: Primitive.edges_all(8.0), shrink: 0.0 },
											a11y: { role: Role(ListBox), name: "Date presets" },
										},
										fresh_map_elems(props.presets, preset_btn),
									)
								}

								Primitive.static_box(
									{ layout: { dir: Column } },
									[
										Primitive.static_box(
											{ layout: { dir: Row, align: Start } },
											[
												preset_rail,
												Primitive.static_box(
													{ layout: { dir: Column } },
													[
														Primitive.static_box(
															{ layout: { dir: Row, justify: Between, align: Center, pad: Primitive.Edges.{ top: 6.0, right: 8.0, left: 8.0 } } },
															[
																FluentControls.hosted_button(Signals.const("Prev"), { on_press: on_prev, emphasis: Subtle }),
																FluentControls.hosted_button(Signals.const("Next"), { on_press: on_next, emphasis: Subtle }),
															],
														),
														calendars_row,
													],
												),
											],
										),
										Primitive.static_box({ layout: { h: Px(1.0), w: Pct(100.0) }, paint: { fill_token: "@menu.separator" } }, []),
										Primitive.static_box(
											{ layout: { dir: Row, justify: Between, align: Center, gap: 12.0, pad: Primitive.edges_xy(10.0, 8.0) } },
											[
												Primitive.static_text(summary_text, { style: { text_style: "caption", text_tone: "secondary", wrap: NoWrap } }),
												Primitive.static_box(
													{ layout: { dir: Row, gap: 6.0 } },
													[
														if (props.show_clear) FluentControls.hosted_button(Signals.const("Clear"), { on_press: on_clear, emphasis: Subtle }) else empty_box({}),
														FluentControls.hosted_button(Signals.const("Apply"), { on_press: on_apply, emphasis: Accent }),
													],
												),
											],
										),
									],
								)
							},
							|| empty_box({}),
						),
					),
					Signals.when(
						has_fb,
						|| Primitive.static_text(
							fb_msg,
							{
								layout: { layout_margin: Primitive.Edges.{ top: 4.0 } },
								style: { text_style: "caption", align: Start, wrap: Wrap },
								extra_attrs: [
									Signals.attr_s("color", feedback_l.map(|fb| FluentControls.feedback_color_token(fb))),
									Signals.attr_s("a11y-role", feedback_l.map(|fb| Primitive.encode_role(FluentControls.feedback_a11y_role(fb)))),
									Signals.attr_s("a11y-live", feedback_l.map(|fb| Primitive.encode_live(FluentControls.feedback_a11y_live(fb)))),
									Signals.attr_s("a11y-id", fb_id),
								],
							},
						),
						|| empty_box({}),
					),
				],
			)
		},
	)

	## Combined Fluent 2 `DateTimePicker` (`YYYY-MM-DD HH:MM` / `HH:MM:SS`) with a
	## unified two-pane flyout (calendar + time columns) and atomic `Now`/`Clear`/`Apply`.
	date_time_picker : DateTimePickerProps(ctx) -> Elem(ctx)
	date_time_picker = |props| Signals.state(
		{
			open: Bool.False,
			draft: Clean,
			draft_base: NoDateTime,
			pending_date: FluentPickers.CivilDate.{ year: 2026, month: 1, day: 1 },
			pending_time: FluentPickers.CivilTime.{ hour: 12, minute: 0 },
			view: { year: 2026.U16, month: 1.U8 },
		},
		|local| {
			value_l = props.value.lift()
			now_l = props.now.lift()
			label_l = props.label.lift()
			enabled_l = props.enabled.lift()
			feedback_l = props.feedback.lift()
			on_change_l = props.on_change.lift()
			bounds = { min: props.min.lift(), max: props.max.lift() }.Signals.Signal.map(|{ min, max }| FluentPickers.date_bounds(min, max))
			state = local.signal()
			reading = { s: state, val: value_l, now: now_l, bounds, en: enabled_l }.Signals.Signal

			is_disabled = props.is_date_disabled
			first_wd = props.first_day_of_week
			open_sig = { s: state, en: enabled_l }.Signals.Signal.map(|{ s, en }| s.open and en)

			display = { s: state, val: value_l }.Signals.Signal.map(
				|{ s, val }| match s.draft {
					Dirty(text) if s.draft_base == val => text
					_ =>
						match val {
							NoDateTime => ""
							DateTime(dt) => dt.to_iso_with(props.precision)
						}
				},
			)

			on_input = local.set_value_by(value_l, |s, cur, text| { ..s, draft: Dirty(text), draft_base: cur })
			on_key = {
				commit_sel = on_change_l.from_payload_by(
					reading,
					|r, ev| match ev {
						Ok(key_ev) if r.en and key_ev.key == "Enter" =>
							match r.s.draft {
								Dirty(text) if r.s.draft_base == r.val =>
									match FormsDateRange.parse_date_time(text) {
										Err(Empty) => NoDateTime
										Ok(dt) if FluentPickers.check_bounds(dt.date, r.bounds).is_ok() and !is_disabled(dt.date) => DateTime(dt)
										_ => r.val
									}
								_ => r.val
							}
						_ => r.val
					},
				)
				st_h = local.set_value(
					|s, ev| match ev {
						Ok(key_ev) if key_ev.key == "Enter" or key_ev.key == "Escape" => { ..s, draft: Clean, open: Bool.False }
						_ => s
					},
				)
				commit_sel.also(st_h)
			}

			on_toggle = local.set_value_by(
				reading,
				|s, r, _|
					if !r.en {
						s
					} else if s.open {
						{ ..s, open: Bool.False }
					} else {
						seed = match r.val {
							DateTime(dt) => dt
							NoDateTime =>
								match r.now {
									DateTime(n) => n
									NoDateTime => CivilDateTime.{
										date: FluentPickers.CivilDate.{ year: 2026, month: 1, day: 1 },
										time: FluentPickers.CivilTime.{ hour: 12, minute: 0 },
									}
								}
						}
						{ ..s, open: Bool.True, pending_date: seed.date, pending_time: seed.time, view: FluentPickers.month_of(seed.date) }
					},
			)
			on_dismiss = local.update(|s| { ..s, open: Bool.False })
			on_prev = local.set_value(|s, _| { ..s, view: FluentPickers.step_month(s.view, -1) ?? s.view })
			on_next = local.set_value(|s, _| { ..s, view: FluentPickers.step_month(s.view, 1) ?? s.view })
			on_pick_day = |idx| local.set_value_by(
				bounds,
				|s, b, _| match FluentPickers.grid_cell_date_with(s.view, first_wd, idx, b, is_disabled) {
					Ok(d) => { ..s, pending_date: d }
					Err(_) => s
				},
			)
			on_step_time = |col, steps| local.set_value(
				|s, _| {
					next_t = FluentPickers.apply_column_action_with(s.pending_time, col, Step(steps), props.minute_increment, props.second_increment, props.use_24_hour)
					{ ..s, pending_time: next_t }
				},
			)
			on_apply =
				on_change_l
					.from_payload_by(state, |s, _| DateTime(CivilDateTime.{ date: s.pending_date, time: s.pending_time }))
					.also(local.update(|s| { ..s, open: Bool.False, draft: Clean }))
			on_now =
				on_change_l
					.from_payload_by(
						reading,
						|r, _| match r.now {
							DateTime(n) => DateTime(n)
							NoDateTime => r.val
						},
					)
					.also(local.update(|s| { ..s, open: Bool.False, draft: Clean }))
			on_clear =
				on_change_l
					.from_payload_by(Signals.const({}), |_, _| NoDateTime)
					.also(local.update(|s| { ..s, open: Bool.False, draft: Clean }))

			pane_view = state.map(|s| s.view)
			pane_title = pane_view.map(|v| "${FluentPickers.month_name(v.month)} ${v.year.to_str()}")
			day_cell = |idx| {
				cell_info = { s: state, b: bounds }.Signals.Signal.map(
					|{ s, b }| {
						cell = FluentPickers.grid_cell_with_start(s.view, first_wd, idx)
						match FluentPickers.CivilDate.from_parts({ year: cell.year, month: cell.month, day: cell.day }) {
							Err(_) => { label: cell.day.to_str(), ok: Bool.False, sel: Bool.False }
							Ok(d) => {
								ok = FluentPickers.check_bounds(d, b).is_ok() and !is_disabled(d)
								{ label: cell.day.to_str(), ok, sel: d == s.pending_date }
							}
						}
					},
				)
				Primitive.static_box(
					{
						layout: { dir: Stack, align: Center, justify: Center, w: Px(36.0), h: Px(36.0), shrink: 0.0 },
						paint: { radius: 18.0 },
						input: { capture_pointer: CaptureOnPress, on_click: OnClick(on_pick_day(idx)) },
						extra_attrs: [
							Signals.attr_s("fill", cell_info.map(|c| if (c.sel) "@accent.default" else "@subtle.transparent")),
							Signals.attr_presence("cursor", cell_info.map(|c| if (c.ok) Present("pointer") else Absent)),
						],
					},
					[
						Primitive.static_text(
							cell_info.map(|c| c.label),
							{
								style: { text_style: "body", align: Center, wrap: NoWrap, numerals: Tabular },
								extra_attrs: [Signals.attr_s("color", cell_info.map(|c| if (!c.ok) "@text.disabled" else if (c.sel) "@text.on-accent" else "@text.primary"))],
							},
						),
					],
				)
			}
			cal_rows = fresh_map_elems(
				[0.U64, 1, 2, 3, 4, 5],
				|r| Primitive.static_box(
					{ layout: { dir: Row } },
					fresh_map_elems([0.U64, 1, 2, 3, 4, 5, 6], |c| day_cell(r * 7 + c)),
				),
			)
			time_cols = match (props.precision, props.use_24_hour) {
				(Minutes, Bool.True) => [HourColumn, MinuteColumn]
				(Minutes, Bool.False) => [HourColumn, MinuteColumn, PeriodColumn]
				(Seconds, Bool.True) => [HourColumn, MinuteColumn, SecondColumn]
				(Seconds, Bool.False) => [HourColumn, MinuteColumn, SecondColumn, PeriodColumn]
			}
			time_col_elem = |col| {
				cur_text = state.map(|s| FluentPickers.column_items_with(s.pending_time, col, props.minute_increment, props.second_increment, props.use_24_hour).current)
				Primitive.static_box(
					{ layout: { dir: Column, align: Center, gap: 4.0, w: Px(52.0) } },
					[
						FluentControls.hosted_button(Signals.const("+"), { on_press: on_step_time(col, 1), emphasis: Subtle }),
						Primitive.static_text(cur_text, { style: { text_style: "body-strong", text_tone: "primary", align: Center, numerals: Tabular } }),
						FluentControls.hosted_button(Signals.const("-"), { on_press: on_step_time(col, -1), emphasis: Subtle }),
					],
				)
			}
			is_invalid = feedback_l.map(|fb| FluentControls.is_feedback_invalid(fb))
			has_fb = feedback_l.map(|fb| FluentControls.has_feedback(fb))
			fb_msg = feedback_l.map(|fb| FluentControls.feedback_message(fb))
			label_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "dt-label"))
			fb_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "dt-feedback"))
			has_visible_label = match props.label_visibility {
				AccessibleOnly => Signals.const(Bool.False)
				Visible => label_l.map(|l| !l.is_empty())
			}

			Primitive.static_box(
				{
					layout: FluentControls.control_width_layout(props.width),
					a11y: { role: Role(Group) },
					extra_attrs: [Signals.attr("spec-kind", "date-time-picker")],
				},
				[
					Signals.when(
						has_visible_label,
						|| Primitive.static_text(
							label_l,
							{
								layout: { layout_margin: Primitive.Edges.{ bottom: 4.0 } },
								style: { text_style: "body", text_tone: "primary", disabled_color: "@text.disabled", wrap: Wrap },
								extra_attrs: [Signals.attr_s("a11y-id", label_id)],
							},
						),
						|| empty_box({}),
					),
					Primitive.static_box(
						{
							layout: { dir: Row, align: Center, w: Pct(100.0), h: Px(32.0), min_h: Px(32.0) },
							paint: {
								fill_token: "@field.rest.fill",
								hover_fill: "@field.hover.fill",
								disabled_fill: "@field.disabled.fill",
								border_token: "@field.rest.border",
								focus_border: "@field.focused.border",
								border_width: Uniform(1.0),
								radius: 4.0,
								clip: Bool.True,
							},
						},
						[
							Primitive.static_text_edit({
								value: display,
								placeholder: props.placeholder,
								enabled: EnabledS(enabled_l),
								layout: { pad: Primitive.Edges.{ top: 5.0, right: 6.0, bottom: 6.0, left: 10.0 }, grow: 1.0, shrink: 1.0, min_h: Px(30.0) },
								style: {
									color_token: "@text.primary",
									placeholder_color_token: "@field.placeholder",
									selection_color_token: "@field.selection",
									caret_color_token: "@field.caret",
									numerals: Tabular,
								},
								a11y: { role: Role(TextInput), required: props.required },
								on_input,
								on_key_down: Handle(on_key),
								reference: props.reference,
								extra_attrs: [
									Signals.attr_presence("a11y-name", label_l.map(|l| if (l.is_empty()) Absent else Present(l))),
									Signals.attr_presence("a11y-disabled", enabled_l.map(|en| if (en) Absent else Present("true"))),
									Signals.attr_presence("a11y-invalid", is_invalid.map(|bad| if (bad) Present("true") else Absent)),
								],
							}),
							Primitive.static_box(
								{
									layout: { dir: Stack, align: Center, justify: Center, w: Px(32.0), h: Pct(100.0), shrink: 0.0 },
									paint: { fill_token: "@subtle.transparent", hover_fill: "@subtle.secondary", pressed_fill: "@subtle.tertiary", radius: 4.0, cursor: Pointer },
									a11y: { role: Role(Button), name: "Choose date and time" },
									input: { focusable: FocusableS(enabled_l), capture_pointer: CaptureOnPress, on_click: OnClick(on_toggle) },
									extra_attrs: [Signals.attr_s("a11y-expanded", open_sig.map(|o| if (o) "true" else "false"))],
								},
								[
									Primitive.static_text_literal(
										"\u(E787)",
										{ style: { font_family: "Segoe Fluent Icons", font_size: 12.0, color_token: "@text.primary", align: Center, wrap: NoWrap } },
									),
								],
							),
						],
					),
					# Inline the flyout-body lambda instead of a local `= ||` binding: Roc 0.1.0's Boxy
					# backend emits a use-before-init decref on let-bound 0-arg polymorphic closures.
					FluentOverlays.hosted_flyout(
						{
							open: open_sig,
							on_dismiss,
							label: Signals.const("Date and time picker"),
							placement: BottomStart,
							max_w: Px(560.0),
						},
						Signals.when(
							open_sig,
							|| Primitive.static_box(
								{ layout: { dir: Column } },
								[
									Primitive.static_box(
										{ layout: { dir: Row, align: Start, gap: 8.0, pad: Primitive.edges_all(8.0) } },
										[
											Primitive.static_box(
												{ layout: { dir: Column, gap: 4.0 } },
												[
													Primitive.static_box(
														{ layout: { dir: Row, justify: Between, align: Center } },
														[
															FluentControls.hosted_button(Signals.const("Prev"), { on_press: on_prev, emphasis: Subtle }),
															Primitive.static_text(pane_title, { style: { text_style: "body-strong", text_tone: "primary", wrap: NoWrap } }),
															FluentControls.hosted_button(Signals.const("Next"), { on_press: on_next, emphasis: Subtle }),
														],
													),
												].concat(cal_rows),
											),
											Primitive.static_box({ layout: { w: Px(1.0), h: Pct(100.0) }, paint: { fill_token: "@menu.separator" } }, []),
											Primitive.static_box(
												{ layout: { dir: Row, align: Center, gap: 4.0, pad: Primitive.edges_all(6.0) } },
												fresh_map_elems(time_cols, time_col_elem),
											),
										],
									),
									Primitive.static_box({ layout: { h: Px(1.0), w: Pct(100.0) }, paint: { fill_token: "@menu.separator" } }, []),
									Primitive.static_box(
										{ layout: { dir: Row, justify: Between, align: Center, gap: 8.0, pad: Primitive.edges_xy(10.0, 8.0) } },
										[
											FluentControls.hosted_button(Signals.const("Now"), { on_press: on_now, emphasis: Subtle }),
											Primitive.static_box(
												{ layout: { dir: Row, gap: 6.0 } },
												[
													if (props.show_clear) FluentControls.hosted_button(Signals.const("Clear"), { on_press: on_clear, emphasis: Subtle }) else empty_box({}),
													FluentControls.hosted_button(Signals.const("Apply"), { on_press: on_apply, emphasis: Accent }),
												],
											),
										],
									),
								],
							),
							|| empty_box({}),
						),
					),
					Signals.when(
						has_fb,
						|| Primitive.static_text(
							fb_msg,
							{
								layout: { layout_margin: Primitive.Edges.{ top: 4.0 } },
								style: { text_style: "caption", align: Start, wrap: Wrap },
								extra_attrs: [
									Signals.attr_s("color", feedback_l.map(|fb| FluentControls.feedback_color_token(fb))),
									Signals.attr_s("a11y-role", feedback_l.map(|fb| Primitive.encode_role(FluentControls.feedback_a11y_role(fb)))),
									Signals.attr_s("a11y-live", feedback_l.map(|fb| Primitive.encode_live(FluentControls.feedback_a11y_live(fb)))),
									Signals.attr_s("a11y-id", fb_id),
								],
							},
						),
						|| empty_box({}),
					),
				],
			)
		},
	)
}

empty_box : {} -> Elem(ctx)
empty_box = |{}| Primitive.static_box({ layout: { w: Px(0.0), h: Px(0.0) } }, [])

range_day_cell_view : {
	pane_view : Signal(ctx, FluentPickers.MonthView),
	bounds : Signal(ctx, FluentPickers.DateBounds),
	active_preview : Signal(ctx, FormsDateRange.DateRangeSelection),
	today : Signal(ctx, FluentPickers.CivilDate),
	first_wd : FluentPickers.Weekday,
	is_disabled : FluentPickers.CivilDate -> Bool,
	idx : U64,
	on_click : HandlerOf(ctx, Signals.Click),
	on_hover : HandlerOf(ctx, Bool),
} -> Elem(ctx)
range_day_cell_view = |cfg| {
	check_dis = cfg.is_disabled
	cell_info = { v: cfg.pane_view, b: cfg.bounds, preview: cfg.active_preview, t: cfg.today }.Signals.Signal.map(
		|{ v, b, preview, t }| {
			cell = FluentPickers.grid_cell_with_start(v, cfg.first_wd, cfg.idx)
			match FluentPickers.CivilDate.from_parts({ year: cell.year, month: cell.month, day: cell.day }) {
				Err(_) => { label: cell.day.to_str(), enabled: Bool.False, is_end: Bool.False, in_band: Bool.False, is_today: Bool.False }
				Ok(d) => {
					ok = FluentPickers.check_bounds(d, b).is_ok() and !check_dis(d)
					(is_end, in_band) = match preview {
						NoRange => (Bool.False, Bool.False)
						Range(rng) => (d == rng.start or d == rng.end, rng.contains(d))
					}
					{ label: cell.day.to_str(), enabled: ok, is_end, in_band, is_today: d == t }
				}
			}
		},
	)
	Primitive.static_box(
		{
			layout: { dir: Stack, align: Center, justify: Center, w: Px(36.0), h: Px(36.0), shrink: 0.0 },
			paint: { radius: 4.0 },
			a11y: { role: Role(Cell) },
			input: {
				capture_pointer: CaptureOnPress,
				on_click: OnClick(cfg.on_click),
				on_hover_change: Handle(cfg.on_hover),
			},
			extra_attrs: [
				Signals.attr_s(
					"fill",
					cell_info.map(
						|c|
							if c.is_end {
								"@accent.default"
							} else if c.in_band {
								"@subtle.secondary"
							} else {
								"@subtle.transparent"
							},
					),
				),
				Signals.attr_presence("cursor", cell_info.map(|c| if (c.enabled) Present("pointer") else Absent)),
				Signals.attr_presence("a11y-disabled", cell_info.map(|c| if (c.enabled) Absent else Present("true"))),
			],
		},
		[
			Primitive.static_text(
				cell_info.map(|c| c.label),
				{
					style: { text_style: "body", align: Center, wrap: NoWrap, numerals: Tabular },
					extra_attrs: [
						Signals.attr_s(
							"color",
							cell_info.map(
								|c|
									if !c.enabled {
										"@text.disabled"
									} else if c.is_end {
										"@text.on-accent"
									} else if c.is_today {
										"@text.accent"
									} else {
										"@text.primary"
									},
							),
						),
					],
				},
			),
		],
	)
}

range_month_pane_view : {
	left_view : Signal(ctx, FluentPickers.MonthView),
	month_offset : I64,
	first_wd : FluentPickers.Weekday,
	bounds : Signal(ctx, FluentPickers.DateBounds),
	active_preview : Signal(ctx, FormsDateRange.DateRangeSelection),
	today : Signal(ctx, FluentPickers.CivilDate),
	is_disabled : FluentPickers.CivilDate -> Bool,
	on_day_click : I64, U64 -> HandlerOf(ctx, Signals.Click),
	on_day_hover : I64, U64 -> HandlerOf(ctx, Bool),
} -> Elem(ctx)
range_month_pane_view = |cfg| {
	pane_view = cfg.left_view.map(|lv| FluentPickers.step_month(lv, cfg.month_offset) ?? lv)
	pane_title = pane_view.map(|v| "${FluentPickers.month_name(v.month)} ${v.year.to_str()}")
	ordered_wds = FluentPickers.weekdays_from(cfg.first_wd)
	wd_row = Primitive.static_box(
		{ layout: { dir: Row } },
		fresh_map_elems(
			ordered_wds,
			|wd| Primitive.static_text_literal(
				FluentPickers.weekday_short(wd),
				{
					layout: { w: Px(36.0), h: Px(28.0), shrink: 0.0 },
					style: { text_style: "caption", text_tone: "secondary", font_weight: 600, align: Center, wrap: NoWrap },
				},
			),
		),
	)
	click_fn = cfg.on_day_click
	hover_fn = cfg.on_day_hover
	rows = fresh_map_elems(
		[0.U64, 1, 2, 3, 4, 5],
		|r| Primitive.static_box(
			{ layout: { dir: Row } },
			fresh_map_elems(
				[0.U64, 1, 2, 3, 4, 5, 6],
				|c| {
					idx = r * 7 + c
					range_day_cell_view({
						pane_view,
						bounds: cfg.bounds,
						active_preview: cfg.active_preview,
						today: cfg.today,
						first_wd: cfg.first_wd,
						is_disabled: cfg.is_disabled,
						idx,
						on_click: click_fn(cfg.month_offset, idx),
						on_hover: hover_fn(cfg.month_offset, idx),
					})
				},
			),
		),
	)
	Primitive.static_box(
		{ layout: { dir: Column, gap: 4.0, pad: Primitive.edges_all(8.0) } },
		[
			Primitive.static_text(pane_title, { style: { text_style: "body-strong", text_tone: "primary", align: Center, wrap: NoWrap } }),
			wd_row,
		].concat(rows),
	)
}

fresh_map_elems : List(a), (a -> Elem(ctx)) -> List(Elem(ctx))
fresh_map_elems = |items, make| items.fold(List.with_capacity(items.len()), |built, item| built.append(make(item)))

split_range_pair : Str -> Try((Str, Str), [BadFormat])
split_range_pair = |text| {
	for sep in [" – ", "–", "..", " to ", " - "] {
		match text.split_on(sep) {
			[left, right] => return Ok((left.trim(), right.trim()))
			_ => {}
		}
	}
	Err(BadFormat)
}

# --- Unit tests ---

## All 8 built-in `DateRangePreset`s compute exact Gregorian boundaries across leap years,
## year transitions, and quarter starts.
expect {
	d = |y, m, day| FluentPickers.CivilDate.{ year: y, month: m, day }
	leap_today = d(2024, 3, 1)
	jan_today = d(2026, 1, 3)
	nov_today = d(2026, 11, 15)

	p_today = FormsDateRange.resolve_preset(Today, leap_today)
	p_yest = FormsDateRange.resolve_preset(Yesterday, leap_today)
	p_7 = FormsDateRange.resolve_preset(Last7Days, jan_today)
	p_30 = FormsDateRange.resolve_preset(Last30Days, leap_today)
	p_this_m = FormsDateRange.resolve_preset(ThisMonth, nov_today)
	p_last_m = FormsDateRange.resolve_preset(LastMonth, leap_today)
	p_qtd = FormsDateRange.resolve_preset(QuarterToDate, nov_today)
	p_ytd = FormsDateRange.resolve_preset(YearToDate, nov_today)

	p_today == FormsDateRange.DateRange.{ start: leap_today, end: leap_today }
		and p_today.days() == 1
		and p_yest == FormsDateRange.DateRange.{ start: d(2024, 2, 29), end: d(2024, 2, 29) }
		and p_7 == FormsDateRange.DateRange.{ start: d(2025, 12, 28), end: jan_today }
		and p_7.days() == 7
		and p_30.days() == 30
		and p_this_m == FormsDateRange.DateRange.{ start: d(2026, 11, 1), end: nov_today }
		and p_last_m == FormsDateRange.DateRange.{ start: d(2024, 2, 1), end: d(2024, 2, 29) }
		and p_last_m.days() == 29
		and p_qtd == FormsDateRange.DateRange.{ start: d(2026, 10, 1), end: nov_today }
		and p_ytd == FormsDateRange.DateRange.{ start: d(2026, 1, 1), end: nov_today }
}

## `DateRange.from_bounds` normalizes inverted endpoints, `parse_date_range` accepts multiple
## separators, and `parse_date_time` parses minutes and seconds accurately.
expect {
	d = |y, m, day| FluentPickers.CivilDate.{ year: y, month: m, day }
	norm = FormsDateRange.DateRange.from_bounds(d(2026, 12, 18), d(2026, 12, 9))
	parsed1 = FormsDateRange.parse_date_range("2026-12-09 – 2026-12-18")
	parsed2 = FormsDateRange.parse_date_range("2026-12-09..2026-12-18")
	parsed_dt = FormsDateRange.parse_date_time("2026-12-09 14:30:45")
	bounds = FluentPickers.date_bounds(Limit(d(2026, 12, 1)), Limit(d(2026, 12, 31)))
	clamped_ok = FormsDateRange.clamp_range_to_bounds(norm, bounds, 2, MaxDays(15))
	clamped_too_long = FormsDateRange.clamp_range_to_bounds(norm, bounds, 1, MaxDays(5))

	norm.start == d(2026, 12, 9)
		and norm.end == d(2026, 12, 18)
		and norm.days() == 10
		and norm.contains(d(2026, 12, 12))
		and parsed1 == Ok(norm)
		and parsed2 == Ok(norm)
		and parsed_dt.map_ok(|dt| dt.to_iso()) == Ok("2026-12-09 14:30:45")
		and clamped_ok == Ok(norm)
		and clamped_too_long == Err(SpanOutOfRange)
}

## `date_range_picker` mounts cleanly across `AutoResponsive`, `DualMonth`, and `SingleMonth` layouts.
expect {
	d = |y, m, day| FluentPickers.CivilDate.{ year: y, month: m, day }
	bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				NoRange,
				|local| Primitive.static_box(
					{ layout: { dir: Column, gap: 8.0 } },
					[
						FormsDateRange.date_range_picker({
							label: Signals.const("Report period"),
							value: local.signal(),
							today: Signals.const(d(2026, 12, 9)),
							first_day_of_week: Monday,
							calendar_layout: AutoResponsive,
							on_change: local.set_value(|_, rng| rng),
						}),
						FormsDateRange.date_range_picker({
							label: Signals.const("Dual period"),
							value: local.signal(),
							today: Signals.const(d(2026, 12, 9)),
							calendar_layout: DualMonth,
							on_change: local.set_value(|_, rng| rng),
						}),
						FormsDateRange.date_range_picker({
							label: Signals.const("Single period"),
							value: local.signal(),
							today: Signals.const(d(2026, 12, 9)),
							calendar_layout: SingleMonth,
							on_change: local.set_value(|_, rng| rng),
						}),
					],
				),
			),
		),
	)
	bytes > 0
}

## `date_time_picker` mounts cleanly via `Signals.mounts`.
expect {
	bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				NoDateTime,
				|local| FormsDateRange.date_time_picker({
					label: Signals.const("Scheduled at"),
					value: local.signal(),
					precision: Seconds,
					on_change: local.set_value(|_, dt| dt),
				}),
			),
		),
	)
	bytes > 0
}
