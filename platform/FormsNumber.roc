import FixedPoint
import FluentControls
import FluentOverlays
import FormsValidation
import Primitive
import Program
import Signals exposing [Elem, HandlerOf, Signal]
import System

## Platform-private typed numeric input (`number_box`), exact fixed-point
## `Decimal` (`I128` mantissa + scale `0..=18`), locale-aware formatting and
## parsing (consuming `System.LocaleInfo`), and bounded recursive-descent
## arithmetic expression evaluation (`+`, `-`, `*`, `/`, parens).
FormsNumber := [].{

	RoundingMode : FixedPoint.RoundingMode
	Decimal : FixedPoint.Decimal

	## Static numeric domain of a `NumberBox`.
	NumberKind : [
		Int,
		Decimal({ scale : U8, rounding : RoundingMode }),
		Float({ max_fraction_digits : U8 }),
	]

	## Typed numeric payload carried by signals and handlers.
	NumberValue : [IntVal(I64), DecVal(Decimal), FloatVal(F64)]

	## Optional numeric selection (empty field = `NoNumber`).
	NumberSelection : [NoNumber, Number(NumberValue)]

	## Structured parse, arithmetic, or range rejection error.
	NumberParseError : [
		Empty,
		SyntaxError,
		DivisionByZero,
		Overflow,
		ExpressionTooComplex,
		NonFinite,
		BelowMin,
		AboveMax,
	]

	## Locale rules populated from `System.LocaleInfo` (or deterministic presets in pure tests).
	LocaleNumberSpec := {
		decimal_sep : Str ?? ".",
		group_sep : Str ?? ",",
		group_sizes : List(U8) ?? [3],
		minus_sign : Str ?? "-",
		currency_symbol : Str ?? "$",
		currency_pos_pattern : U8 ?? 0,
		currency_neg_pattern : U8 ?? 1,
		percent_symbol : Str ?? "%",
	}.{

		## Deterministic en-US preset (`1,234.50`, `$1,234.50`, `-$1,234.50`).
		en_us : LocaleNumberSpec
		en_us = LocaleNumberSpec.{}

		## Deterministic de-DE preset (`1.234,50`, `1.234,50 €`).
		de_de : LocaleNumberSpec
		de_de = LocaleNumberSpec.{
			decimal_sep: ",",
			group_sep: ".",
			group_sizes: [3],
			minus_sign: "-",
			currency_symbol: "€",
			currency_pos_pattern: 3,
			currency_neg_pattern: 8,
			percent_symbol: "%",
		}

		## Deterministic fr-FR preset using NBSP grouping (`1\u(00A0)234,50`).
		fr_fr : LocaleNumberSpec
		fr_fr = LocaleNumberSpec.{
			decimal_sep: ",",
			group_sep: "\u(00A0)",
			group_sizes: [3],
			minus_sign: "-",
			currency_symbol: "€",
			currency_pos_pattern: 3,
			currency_neg_pattern: 8,
			percent_symbol: "%",
		}

		## Deterministic en-IN preset (`12,34,567.50`).
		en_in : LocaleNumberSpec
		en_in = LocaleNumberSpec.{
			decimal_sep: ".",
			group_sep: ",",
			group_sizes: [3, 2],
			minus_sign: "-",
			currency_symbol: "₹",
			currency_pos_pattern: 2,
			currency_neg_pattern: 9,
			percent_symbol: "%",
		}

		## Build a `LocaleNumberSpec` directly from Windows `System.LocaleInfo`.
		from_locale_info : System.LocaleInfo -> LocaleNumberSpec
		from_locale_info = |info| LocaleNumberSpec.{
			decimal_sep: if (info.decimal_separator.is_empty()) "." else info.decimal_separator,
			group_sep: info.grouping_separator,
			group_sizes: parse_windows_grouping(info.grouping),
			minus_sign: if (info.negative_sign.is_empty()) "-" else info.negative_sign,
			currency_symbol: if (info.currency_symbol.is_empty()) "$" else info.currency_symbol,
			currency_pos_pattern: info.currency_positive_format,
			currency_neg_pattern: info.currency_negative_format,
			percent_symbol: if (info.percent_symbol.is_empty()) "%" else info.percent_symbol,
		}

		is_eq : _
	}

	## Currency display options.
	CurrencyDisplay := {
		symbol : [LocaleCurrency, CustomSymbol(Str)] ?? LocaleCurrency,
		accounting_negatives : Bool ?? Bool.False,
	}.{
		is_eq : _
	}

	## Whether a percentage is stored as whole percentage points (`15.5` -> `"15.5%"`)
	## or as a unit fraction (`0.155` -> `"15.5%"`).
	PercentBasis : [WholePercent, UnitFraction]

	## Custom prefix/suffix unit formatting options.
	UnitFormat := {
		prefix : Str ?? "",
		suffix : Str ?? "",
		grouped : Bool ?? Bool.True,
	}.{
		is_eq : _
	}

	## Display and parsing format for a `NumberBox`.
	NumberFormat : [
		Plain,
		Grouped,
		Currency(CurrencyDisplay),
		Percent(PercentBasis),
		Unit(UnitFormat),
	]

	## Placement of stepper buttons on a `NumberBox`.
	SpinButtonPlacement : [Compact, Inline, Hidden]

	## Out-of-bounds policy when stepping or committing a value.
	ClampPolicy : [Clamp, RejectOutOfRange, Wrap]

	## Props for `FormsNumber.number_box`.
	NumberBoxProps(ctx) := {
		label : Signal(ctx, Str),
		label_visibility : FluentControls.LabelVisibility ?? Visible,
		kind : NumberKind ?? Int,
		format : NumberFormat ?? Grouped,
		locale : Signal(ctx, LocaleNumberSpec) ?? Signals.const(LocaleNumberSpec.en_us),
		min : Signal(ctx, NumberSelection) ?? Signals.const(NoNumber),
		max : Signal(ctx, NumberSelection) ?? Signals.const(NoNumber),
		small_change : NumberValue ?? IntVal(1),
		large_change : NumberValue ?? IntVal(10),
		clamp_policy : ClampPolicy ?? Clamp,
		spin_buttons : SpinButtonPlacement ?? Inline,
		accepts_expression : Bool ?? Bool.False,
		allow_empty : Bool ?? Bool.True,
		select_on_focus : Bool ?? Bool.True,
		step_on_wheel : Bool ?? Bool.True,
		placeholder : Str ?? "",
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		read_only : Bool ?? Bool.False,
		required : Bool ?? Bool.False,
		feedback : Signal(ctx, FluentControls.Feedback) ?? Signals.const(Clear),
		width : FluentControls.SizeSpec ?? Fill,
		reference : Str ?? "",
		a11y_labelled_by : Str ?? "",
		a11y_described_by : Str ?? "",
		on_change : HandlerOf(ctx, NumberSelection),
		on_blur : [NoHandler, Handle(HandlerOf(ctx, {}))] ?? NoHandler,
	}

	# --- Pure formatting, parsing & arithmetic ---

	## Format a `NumberValue` according to `format` and `locale`.
	format_number : NumberValue, NumberFormat, LocaleNumberSpec -> Str
	format_number = |value, fmt, locale| {
		(neg, int_digits, frac_digits) = match fmt {
			Percent(UnitFraction) => {
				percent_parts(value)
			}
			_ => number_parts(value)
		}
		grouped_int = match fmt {
			Plain => int_digits
			Unit(u) if !u.grouped => int_digits
			_ => apply_grouping(int_digits, locale.group_sep, locale.group_sizes)
		}
		magnitude = if (frac_digits.is_empty()) grouped_int else "${grouped_int}${locale.decimal_sep}${frac_digits}"
		match fmt {
			Plain | Grouped => if (neg) "${locale.minus_sign}${magnitude}" else magnitude
			Percent(_) => if (neg) "${locale.minus_sign}${magnitude}${locale.percent_symbol}" else "${magnitude}${locale.percent_symbol}"
			Unit(u) => {
				signed = if (neg) "${locale.minus_sign}${magnitude}" else magnitude
				"${u.prefix}${signed}${u.suffix}"
			}
			Currency(disp) => {
				sym = match disp.symbol {
					LocaleCurrency => locale.currency_symbol
					CustomSymbol(s) => s
				}
				if !neg {
					format_pos_currency(magnitude, sym, locale.currency_pos_pattern)
				} else if disp.accounting_negatives {
					"(${format_pos_currency(magnitude, sym, locale.currency_pos_pattern)})"
				} else {
					format_neg_currency(magnitude, sym, locale.minus_sign, locale.currency_neg_pattern)
				}
			}
		}
	}

	## Format a `NumberSelection` (`""` for `NoNumber`).
	format_number_selection : NumberSelection, NumberFormat, LocaleNumberSpec -> Str
	format_number_selection = |sel, fmt, locale| match sel {
		NoNumber => ""
		Number(v) => FormsNumber.format_number(v, fmt, locale)
	}

	## Parse a single locale-formatted decimal literal (no arithmetic operators).
	parse_decimal_str : Str, LocaleNumberSpec -> Try(Decimal, NumberParseError)
	parse_decimal_str = |raw, locale| parse_literal(raw, locale, 0)

	## Bounded recursive-descent arithmetic expression evaluator (`+`, `-`, `*`, `/`, parens).
	## Enforces max token count (`128`) and max recursion depth (`32`) with exact `Decimal` math.
	eval_expression_decimal : Str, LocaleNumberSpec -> Try(Decimal, NumberParseError)
	eval_expression_decimal = |raw, locale| {
		tokens = tokenize_expr(raw, locale)?
		if tokens.is_empty() {
			return Err(Empty)
		}
		(val, next_pos) = parse_expr(tokens, 0, 0)?
		if next_pos != tokens.len() {
			return Err(SyntaxError)
		}
		Ok(val)
	}

	## Parse user text into a typed `NumberValue`, honoring `kind`, `format`, `locale`, and `accepts_expression`.
	parse_number : Str, NumberKind, NumberFormat, LocaleNumberSpec, Bool -> Try(NumberValue, NumberParseError)
	parse_number = |raw, kind, fmt, locale, accepts_expression| {
		trimmed = raw.trim()
		if trimmed.is_empty() {
			return Err(Empty)
		}
		stripped_raw = strip_format_affixes(trimmed, fmt, locale)?
		if stripped_raw.is_empty() {
			return Err(Empty)
		}
		shift : U8
		shift = match fmt {
			Percent(UnitFraction) => 2
			_ => 0
		}
		adjusted = match parse_literal(stripped_raw, locale, shift) {
			Ok(value) => value
			Err(SyntaxError) if accepts_expression => {
				value = FormsNumber.eval_expression_decimal(stripped_raw, locale)?
				shift_decimal(value, shift)?
			}
			Err(e) => return Err(e)
		}
		convert_decimal_to_kind(adjusted, kind)
	}

	## Apply inclusive `[min, max]` bounds according to `ClampPolicy`.
	apply_bounds : NumberValue, NumberSelection, NumberSelection, ClampPolicy -> Try(NumberValue, NumberParseError)
	apply_bounds = |val, min_sel, max_sel, policy| {
		below = match min_sel {
			NoNumber => Bool.False
			Number(lo) => compare_number_values(val, lo) == Lt
		}
		above = match max_sel {
			NoNumber => Bool.False
			Number(hi) => compare_number_values(val, hi) == Gt
		}
		match (below, above, policy) {
			(Bool.False, Bool.False, _) => Ok(val)
			(Bool.True, _, Clamp) =>
				match min_sel {
					Number(lo) => Ok(lo)
					NoNumber => Ok(val)
				}
			(_, Bool.True, Clamp) =>
				match max_sel {
					Number(hi) => Ok(hi)
					NoNumber => Ok(val)
				}
			(Bool.True, _, Wrap) =>
				match max_sel {
					Number(hi) => Ok(hi)
					NoNumber =>
						match min_sel {
							Number(lo) => Ok(lo)
							NoNumber => Ok(val)
						}
				}
			(_, Bool.True, Wrap) =>
				match min_sel {
					Number(lo) => Ok(lo)
					NoNumber =>
						match max_sel {
							Number(hi) => Ok(hi)
							NoNumber => Ok(val)
						}
				}
			(Bool.True, _, RejectOutOfRange) => Err(BelowMin)
			(_, Bool.True, RejectOutOfRange) => Err(AboveMax)
		}
	}

	## Step a `NumberSelection` by `direction * delta` (`direction` is `+1` or `-1`),
	## converting to `kind` and applying `[min, max]` bounds.
	step_number : NumberSelection, NumberValue, I64, NumberKind, NumberSelection, NumberSelection, ClampPolicy -> Try(NumberValue, NumberParseError)
	step_number = |current, delta, direction, kind, min_sel, max_sel, policy| {
		base_dec = match current {
			NoNumber =>
				match min_sel {
					Number(lo) => number_to_decimal(lo)?
					NoNumber => Decimal.from_i64(0, 0)
				}
			Number(v) => number_to_decimal(v)?
		}
		delta_dec = number_to_decimal(delta)?
		signed_delta = if direction < 0 {
			neg_u = checked_neg_i128(delta_dec.unscaled)?
			Decimal.{ unscaled: neg_u, scale: delta_dec.scale }
		} else {
			delta_dec
		}
		next_dec = base_dec.add(signed_delta) ? |_| Overflow
		converted = convert_decimal_to_kind(next_dec, kind)?
		FormsNumber.apply_bounds(converted, min_sel, max_sel, policy)
	}

	## Validation combinator: require a non-empty `NumberSelection`.
	required_number : Str, Str, Str, NumberSelection -> FormsValidation.Check(NumberValue)
	required_number = |field_key, reference, message, sel| match sel {
		NoNumber => FormsValidation.Check.fail(FormsValidation.FieldError.{ field: field_key, reference, code: Required, message })
		Number(v) => FormsValidation.Check.ok(v)
	}

	## Validation combinator: require a `DecVal(Decimal)` inside `NumberSelection`.
	required_decimal : Str, Str, Str, NumberSelection -> FormsValidation.Check(Decimal)
	required_decimal = |field_key, reference, message, sel| match sel {
		Number(DecVal(d)) => FormsValidation.Check.ok(d)
		Number(IntVal(i)) => FormsValidation.Check.ok(Decimal.from_i64(i, 0))
		_ => FormsValidation.Check.fail(FormsValidation.FieldError.{ field: field_key, reference, code: Required, message })
	}

	## Validation combinator: require `value >= min`.
	min_decimal : Str, Str, Decimal, Str, Decimal -> FormsValidation.Check(Decimal)
	min_decimal = |field_key, reference, min_val, message, value|
		if Decimal.compare(value, min_val) == Lt {
			FormsValidation.Check.fail(FormsValidation.FieldError.{ field: field_key, reference, code: BelowMin(min_val.to_canonical_str()), message })
		} else {
			FormsValidation.Check.ok(value)
		}

	## Validation combinator: require `value <= max`.
	max_decimal : Str, Str, Decimal, Str, Decimal -> FormsValidation.Check(Decimal)
	max_decimal = |field_key, reference, max_val, message, value|
		if Decimal.compare(value, max_val) == Gt {
			FormsValidation.Check.fail(FormsValidation.FieldError.{ field: field_key, reference, code: AboveMax(max_val.to_canonical_str()), message })
		} else {
			FormsValidation.Check.ok(value)
		}

	## Validation combinator: require inclusive `min <= value <= max`.
	in_range_dec : Str, Str, Decimal, Decimal, Decimal -> FormsValidation.Check(Decimal)
	in_range_dec = |field_key, reference, min_val, max_val, value|
		if Decimal.compare(value, min_val) == Lt {
			FormsValidation.Check.fail(
				FormsValidation.FieldError.{
					field: field_key,
					reference,
					code: BelowMin(min_val.to_canonical_str()),
					message: "Must be at least ${min_val.to_canonical_str()}",
				},
			)
		} else if Decimal.compare(value, max_val) == Gt {
			FormsValidation.Check.fail(
				FormsValidation.FieldError.{
					field: field_key,
					reference,
					code: AboveMax(max_val.to_canonical_str()),
					message: "Must be at most ${max_val.to_canonical_str()}",
				},
			)
		} else {
			FormsValidation.Check.ok(value)
		}

	## Human-readable validation message for a `NumberParseError`.
	number_error_message : NumberParseError -> Str
	number_error_message = |err| match err {
		Empty => "Enter a number."
		SyntaxError => "Enter a valid number."
		DivisionByZero => "Cannot divide by zero."
		Overflow => "Number is out of range."
		ExpressionTooComplex => "Expression is too complex."
		NonFinite => "Number must be finite."
		BelowMin => "Value is below the minimum."
		AboveMax => "Value is above the maximum."
	}

	## Fluent 2 `NumberBox` control: tabular numerals, end alignment, `SpinButton`
	## a11y role, `Up`/`Down`/`PageUp`/`PageDown` and focused wheel stepping,
	## optional `Inline`/`Compact` spin buttons, and arithmetic expression commit.
	number_box : Signal(ctx, NumberSelection), NumberBoxProps(ctx) -> Elem(ctx)
	number_box = |value, props| Signals.state(
		initial_number_local,
		|local| {
			value_l = value.lift()
			label_l = props.label.lift()
			locale_l = props.locale.lift()
			min_l = props.min.lift()
			max_l = props.max.lift()
			enabled_l = props.enabled.lift()
			feedback_l = props.feedback.lift()
			on_change_l = props.on_change.lift()
			state = local.signal()

			reading = {
				state,
				value: value_l,
				locale: locale_l,
				min: min_l,
				max: max_l,
				enabled: enabled_l,
			}.Signals.Signal

			display = { state, value: value_l, locale: locale_l }.Signals.Signal.map(
				|{ state: s, value: cur, locale }| match active_number_draft(s, cur) {
					Dirty(text) => text
					Clean => FormsNumber.format_number_selection(cur, props.format, locale)
				},
			)
			draft_err = { state, value: value_l }.Signals.Signal.map(|{ state: s, value: cur }| active_number_error(s, cur))
			effective_feedback = { draft_err, feedback: feedback_l }.Signals.Signal.map(
				|{ draft_err: derr, feedback }| match derr {
					Invalid(e) => Invalid(FormsNumber.number_error_message(e))
					Valid => feedback
				},
			)
			is_invalid = effective_feedback.map(|fb| FluentControls.is_feedback_invalid(fb))
			has_fb = effective_feedback.map(|fb| FluentControls.has_feedback(fb))
			fb_msg = effective_feedback.map(|fb| FluentControls.feedback_message(fb))

			commit_draft = |r| match active_number_draft(r.state, r.value) {
				Clean => Ok(r.value)
				Dirty(text) => {
					trimmed = text.trim()
					if trimmed.is_empty() {
						if (props.allow_empty) Ok(NoNumber) else Err(Empty)
					} else {
						parsed = FormsNumber.parse_number(trimmed, props.kind, props.format, r.locale, props.accepts_expression)?
						bounded = FormsNumber.apply_bounds(parsed, r.min, r.max, props.clamp_policy)?
						Ok(Number(bounded))
					}
				}
			}

			step_by = |r, delta, dir|
				if !r.enabled or props.read_only {
					r.value
				} else {
					match FormsNumber.step_number(r.value, delta, dir, props.kind, r.min, r.max, props.clamp_policy) {
						Ok(next) => Number(next)
						Err(_) => r.value
					}
				}

			on_input = local.set_value_by(value_l, |s, cur, text| { ..s, draft: Dirty(text), draft_base: cur, error: Valid })
			on_focus_change = {
				base_sel = on_change_l.from_payload_by(
					reading,
					|r, focused|
						if focused {
							r.value
						} else {
							match commit_draft(r) {
								Ok(sel) => sel
								Err(_) => r.value
							}
						},
				)
				base_st = local.set_value_by(
					reading,
					|s, r, focused|
						if focused {
							{ ..s, focused: Bool.True }
						} else {
							match commit_draft(r) {
								Ok(_) => { ..s, focused: Bool.False, draft: Clean, error: Valid }
								Err(e) => { ..s, focused: Bool.False, error: Invalid(e) }
							}
						},
				)
				base_sel.also(base_st)
			}
			on_key_down = {
				next_sel = on_change_l.from_payload_by(
					reading,
					|r, ev| match ev {
						Ok(key_ev) if r.enabled and !props.read_only =>
							if key_ev.key == "Enter" {
								match commit_draft(r) {
									Ok(sel) => sel
									Err(_) => r.value
								}
							} else if key_ev.key == "ArrowUp" {
								delta = if (key_ev.mods.shift) props.large_change else props.small_change
								step_by(r, delta, 1)
							} else if key_ev.key == "ArrowDown" {
								delta = if (key_ev.mods.shift) props.large_change else props.small_change
								step_by(r, delta, -1)
							} else if key_ev.key == "PageUp" {
								step_by(r, props.large_change, 1)
							} else if key_ev.key == "PageDown" {
								step_by(r, props.large_change, -1)
							} else {
								r.value
							}
						_ => r.value
					},
				)
				next_st = local.set_value_by(
					reading,
					|s, r, ev| match ev {
						Ok(key_ev) if key_ev.key == "Escape" => { ..s, draft: Clean, error: Valid }
						Ok(key_ev) if key_ev.key == "Enter" =>
							match commit_draft(r) {
								Ok(_) => { ..s, draft: Clean, error: Valid }
								Err(e) => { ..s, error: Invalid(e) }
							}
						Ok(key_ev) if key_ev.key == "ArrowUp" or key_ev.key == "ArrowDown" or key_ev.key == "PageUp" or key_ev.key == "PageDown" =>
							{ ..s, draft: Clean, error: Valid }
						_ => s
					},
				)
				next_sel.also(next_st)
			}
			on_wheel = if props.step_on_wheel {
				Handle(
					on_change_l
						.from_payload_by(
							reading,
							|r, ev| match ev {
								Ok(w) if r.enabled and !props.read_only and w.dy != 0.0 =>
									step_by(r, props.small_change, if (w.dy > 0.0) 1 else -1)
								_ => r.value
							},
						)
						.also(local.set_value(|s, _| { ..s, draft: Clean, error: Valid })),
				)
			} else {
				NoHandler
			}
			on_step_up =
				on_change_l
					.from_payload_by(reading, |r, _| step_by(r, props.small_change, 1))
					.also(local.set_value(|s, _| { ..s, draft: Clean, error: Valid }))
			on_step_down =
				on_change_l
					.from_payload_by(reading, |r, _| step_by(r, props.small_change, -1))
					.also(local.set_value(|s, _| { ..s, draft: Clean, error: Valid }))

			step_btn = |glyph, name, on_press| Primitive.static_box(
				{
					layout: {
						dir: Stack,
						align: Center,
						justify: Center,
						w: Px(28.0),
						h: Px(28.0),
						layout_margin: Primitive.Edges.{ top: 2.0, right: 2.0, bottom: 2.0 },
						shrink: 0.0,
					},
					paint: {
						fill_token: "@subtle.transparent",
						hover_fill: "@subtle.secondary",
						pressed_fill: "@subtle.tertiary",
						disabled_fill: "@subtle.disabled",
						radius: 4.0,
					},
					a11y: { role: Role(Button), name, hidden: Bool.True },
					input: {
						capture_pointer: CaptureOnPress,
						on_click: OnClick(on_press),
					},
					extra_attrs: [Signals.attr_presence("cursor", enabled_l.map(|en| if (en) Present("pointer") else Absent))],
				},
				[
					Primitive.static_text_literal(
						glyph,
						{
							style: {
								font_family: "Segoe Fluent Icons",
								font_size: 10.0,
								color_token: "@text.secondary",
								hover_color: "@text.primary",
								disabled_color: "@text.disabled",
								align: Center,
								wrap: NoWrap,
							},
						},
					),
				],
			)

			inline_steppers = match props.spin_buttons {
				Inline => Primitive.static_box(
					{ layout: { dir: Row, align: Center, shrink: 0.0 } },
					[
						step_btn("\u(E70E)", "Increment", on_step_up),
						step_btn("\u(E70D)", "Decrement", on_step_down),
					],
				)
				Compact | Hidden => Primitive.static_box({ layout: { w: Px(0.0), h: Px(0.0) } }, [])
			}

			compact_flyout = match props.spin_buttons {
				Compact => FluentOverlays.hosted_flyout(
					{
						open: { s: state, en: enabled_l }.Signals.Signal.map(|{ s, en }| s.focused and en and !props.read_only),
						on_dismiss: local.update(|s| { ..s, focused: Bool.False }),
						label: Signals.const("Step value"),
						placement: RightStart,
						pad: Primitive.edges_all(4.0),
						min_w: Px(36.0),
						min_h: Px(40.0),
						max_w: Px(44.0),
					},
					Primitive.static_box(
						{ layout: { dir: Column, align: Center, gap: 2.0 } },
						[
							step_btn("\u(E70E)", "Increment", on_step_up),
							step_btn("\u(E70D)", "Decrement", on_step_down),
						],
					),
				)
				Inline | Hidden => Primitive.static_box({ layout: { w: Px(0.0), h: Px(0.0) } }, [])
			}

			has_visible_label = match props.label_visibility {
				AccessibleOnly => Signals.const(Bool.False)
				Visible => label_l.map(|l| !l.is_empty())
			}
			label_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "num-label"))
			fb_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "num-feedback"))
			labelled_by = if !props.a11y_labelled_by.is_empty() {
				Signals.const(Present(props.a11y_labelled_by))
			} else {
				{ label: label_l, label_id }.Signals.Signal.map(|{ label: name, label_id: lid }| if (name.is_empty()) Absent else Present(lid))
			}
			described_by = { has_fb, fb_id }.Signals.Signal.map(
				|{ has_fb: active, fb_id: fid }|
					if !props.a11y_described_by.is_empty() and active {
						Present("${props.a11y_described_by} ${fid}")
					} else if !props.a11y_described_by.is_empty() {
						Present(props.a11y_described_by)
					} else if active {
						Present(fid)
					} else {
						Absent
					},
			)
			blur_attrs = match props.on_blur {
				NoHandler => []
				Handle(h) => [Signals.on("blur", h.lift().from_payload_by(Signals.const({}), |_, _| {}))]
			}

			field_ctx = { focused: state.map(|s| s.focused), enabled: enabled_l, feedback: effective_feedback }.Signals.Signal
			box_border = field_ctx.map(
				|{ focused: f, enabled, feedback }|
					if !enabled {
						"@field.disabled.border"
					} else {
						match FluentControls.feedback_border_token(feedback) {
							OverrideBorder(tok) => tok
							DefaultBorder => if (f) "@field.focused.border" else "@field.rest.border"
						}
					},
			)
			bottom_fill = field_ctx.map(
				|{ focused: f, enabled, feedback }|
					if !enabled {
						"@field.disabled.border"
					} else {
						match FluentControls.feedback_border_token(feedback) {
							OverrideBorder(tok) => tok
							DefaultBorder => if (f) "@field.focused.bottom" else "@field.rest.bottom"
						}
					},
			)
			bottom_h = field_ctx.map(
				|{ focused: f, feedback, .. }|
					if (f or FluentControls.feedback_border_token(feedback) != DefaultBorder) "2" else "1",
			)

			val_now_attr = value_l.map(
				|sel| match sel {
					NoNumber => Absent
					Number(v) => Present(number_value_to_f64(v).to_str())
				},
			)
			val_min_attr = min_l.map(
				|sel| match sel {
					NoNumber => Absent
					Number(v) => Present(number_value_to_f64(v).to_str())
				},
			)
			val_max_attr = max_l.map(
				|sel| match sel {
					NoNumber => Absent
					Number(v) => Present(number_value_to_f64(v).to_str())
				},
			)

			Primitive.static_box(
				{
					layout: FluentControls.control_width_layout(props.width),
					extra_attrs: [Signals.attr("spec-kind", "number-box")],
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
						|| Primitive.static_box({ layout: { w: Px(0.0), h: Px(0.0) } }, []),
					),
					Primitive.static_box(
						{
							layout: { dir: Stack, w: Pct(100.0), min_w: Px(0.0), h: Px(32.0), min_h: Px(32.0) },
							paint: {
								fill_token: "@field.rest.fill",
								hover_fill: "@field.hover.fill",
								disabled_fill: "@field.disabled.fill",
								border_width: Uniform(1.0),
								radius: 4.0,
								clip: Bool.True,
							},
							extra_attrs: [Signals.attr_s("border-color", box_border)],
						},
						[
							Primitive.static_box(
								{ layout: { dir: Row, align: Center, w: Pct(100.0), h: Pct(100.0) } },
								[
									Primitive.static_text_edit({
										value: display,
										placeholder: props.placeholder,
										read_only: props.read_only,
										wheel_policy: if (props.step_on_wheel) CaptureWhenFocused else Default,
										enabled: EnabledS(enabled_l),
										layout: {
											pad: Primitive.Edges.{ top: 5.0, right: 8.0, bottom: 6.0, left: 10.0 },
											grow: 1.0,
											shrink: 1.0,
											min_w: Px(0.0),
											min_h: Px(30.0),
										},
										style: {
											color_token: "@text.primary",
											placeholder_color_token: "@field.placeholder",
											selection_color_token: "@field.selection",
											caret_color_token: "@field.caret",
											text_align: End,
											numerals: Tabular,
										},
										a11y: {
											role: Role(SpinButton),
											required: props.required,
											value_step: Val(number_value_to_f64(props.small_change)),
										},
										on_input,
										on_focus_change: Handle(on_focus_change),
										on_key_down: Handle(on_key_down),
										on_wheel,
										reference: props.reference,
										extra_attrs: [
											Signals.attr_presence("a11y-name", label_l.map(|l| if (l.is_empty()) Absent else Present(l))),
											Signals.attr_presence("a11y-disabled", enabled_l.map(|en| if (en) Absent else Present("true"))),
											Signals.attr_presence("a11y-invalid", is_invalid.map(|bad| if (bad) Present("true") else Absent)),
											Signals.attr_presence("a11y-labelled-by", labelled_by),
											Signals.attr_presence("a11y-described-by", described_by),
											Signals.attr_presence("a11y-value-now", val_now_attr),
											Signals.attr_presence("a11y-value-min", val_min_attr),
											Signals.attr_presence("a11y-value-max", val_max_attr),
											Signals.attr_s("a11y-value-text", display),
										].concat(blur_attrs),
									}),
									inline_steppers,
								],
							),
							Primitive.static_box(
								{
									layout: { pos: Absolute, inset: Primitive.Insets.{ bottom: Px(0.0), left: Px(0.0), right: Px(0.0) } },
									extra_attrs: [
										Signals.attr_s("layout-h", bottom_h),
										Signals.attr_s("fill", bottom_fill),
									],
								},
								[],
							),
						],
					),
					compact_flyout,
					Signals.when(
						has_fb,
						|| Primitive.static_text(
							fb_msg,
							{
								layout: { layout_margin: Primitive.Edges.{ top: 4.0 } },
								style: { text_style: "caption", align: Start, wrap: Wrap },
								extra_attrs: [
									Signals.attr_s("color", effective_feedback.map(|fb| FluentControls.feedback_color_token(fb))),
									Signals.attr_s("a11y-role", effective_feedback.map(|fb| Primitive.encode_role(FluentControls.feedback_a11y_role(fb)))),
									Signals.attr_s("a11y-live", effective_feedback.map(|fb| Primitive.encode_live(FluentControls.feedback_a11y_live(fb)))),
									Signals.attr_s("a11y-id", fb_id),
								],
							},
						),
						|| Primitive.static_box({ layout: { w: Px(0.0), h: Px(0.0) } }, []),
					),
				],
			)
		},
	)
}

# --- Private Decimal & Expression Implementation ---

i64_max_128 : I128
i64_max_128 = 9223372036854775807

i64_min_128 : I128
i64_min_128 = -9223372036854775808

i128_min : I128
i128_min = -170141183460469231731687303715884105728

checked_neg_i128 : I128 -> Try(I128, [Overflow])
checked_neg_i128 = |x| if (x == i128_min) Err(Overflow) else Ok(0 - x)

parse_windows_grouping : Str -> List(U8)
parse_windows_grouping = |raw| {
	trimmed = raw.trim()
	if trimmed.is_empty() or trimmed == "0" {
		return []
	}
	parts = trimmed.split_on(";")
	var $sizes = List.with_capacity(parts.len())
	for p in parts {
		match U8.from_str(p.trim()) {
			Ok(n) if n > 0 => {
				$sizes = $sizes.append(n)
			}
			_ => {}
		}
	}
	$sizes
}

# Shift the decimal point in the display text so even the I128 limits fit.
percent_parts : FormsNumber.NumberValue -> (Bool, Str, Str)
percent_parts = |value| {
	match value {
		FloatVal(f) => return number_parts(FloatVal(f * 100.0))
		_ => {}
	}
	(negative, whole, fraction) = number_parts(value)
	digits = fraction.to_utf8()
	shifted = Str.from_utf8(digits.concat(['0', '0']).take_first(2)) ?? crash "percent_parts: expected decimal digits"
	tail = Str.from_utf8(digits.drop_first(2)) ?? crash "percent_parts: expected decimal digits"
	prefix = if whole != "0" {
		"${whole}${shifted}"
	} else if shifted.starts_with("0") {
		shifted.drop_prefix("0")
	} else {
		shifted
	}
	(negative, prefix, tail)
}

number_parts : FormsNumber.NumberValue -> (Bool, Str, Str)
number_parts = |val| match val {
	IntVal(i) =>
		if i < 0 {
			(Bool.True, i.to_i128().abs().to_str(), "")
		} else {
			(Bool.False, i.to_str(), "")
		}
	DecVal(d) => {
		neg = d.unscaled < 0
		clean = d.to_canonical_str().drop_prefix("-")
		match clean.split_on(".") {
			[i, f] => (neg, i, f)
			_ => (neg, clean, "")
		}
	}
	FloatVal(f) => {
		if f.is_nan() or (f - f) != 0.0 {
			return (Bool.False, "0", "")
		}
		neg = f < 0.0
		abs_f = if (neg) 0.0 - f else f
		raw = abs_f.to_str()
		match raw.split_on(".") {
			[i, frac] => (neg, i, trim_trailing_zeros(frac))
			_ => (neg, raw, "")
		}
	}
}

trim_trailing_zeros : Str -> Str
trim_trailing_zeros = |s| {
	bytes = s.to_utf8()
	var $end = bytes.len()
	while $end > 0 and (bytes.get($end - 1) ?? 0) == '0' {
		$end = $end - 1
	}
	if $end == 0 {
		""
	} else {
		Str.from_utf8(bytes.sublist({ start: 0, len: $end })) ?? s
	}
}

apply_grouping : Str, Str, List(U8) -> Str
apply_grouping = |digits, sep, sizes| {
	if sep.is_empty() or sizes.is_empty() {
		return digits
	}
	bytes = digits.to_utf8()
	len = bytes.len()
	first_size = (sizes.get(0) ?? 3).to_u64()
	if first_size == 0 or len <= first_size {
		return digits
	}
	var $chunks = []
	var $end = len
	var $size_idx = 0.U64
	while $end > 0 {
		width = (sizes.get($size_idx) ?? (sizes.last() ?? 3)).to_u64().max(1)
		start = if ($end > width) $end - width else 0
		chunk = Str.from_utf8(bytes.sublist({ start, len: $end - start })) ?? ""
		$chunks = $chunks.append(chunk)
		$end = start
		if $size_idx + 1 < sizes.len() {
			$size_idx = $size_idx + 1
		}
	}
	var $ordered = List.with_capacity($chunks.len())
	var $i = $chunks.len()
	while $i > 0 {
		$i = $i - 1
		$ordered = $ordered.append($chunks.get($i) ?? "")
	}
	Str.join_with($ordered, sep)
}

format_pos_currency : Str, Str, U8 -> Str
format_pos_currency = |mag, sym, pattern| match pattern {
	0 => "${sym}${mag}"
	1 => "${mag}${sym}"
	2 => "${sym} ${mag}"
	3 => "${mag} ${sym}"
	_ => "${sym}${mag}"
}

format_neg_currency : Str, Str, Str, U8 -> Str
format_neg_currency = |mag, sym, minus, pattern| match pattern {
	0 => "(${sym}${mag})"
	1 => "${minus}${sym}${mag}"
	2 => "${sym}${minus}${mag}"
	3 => "${sym}${mag}${minus}"
	4 => "(${mag}${sym})"
	5 => "${minus}${mag}${sym}"
	6 => "${mag}${minus}${sym}"
	7 => "${mag}${sym}${minus}"
	8 => "${minus}${mag} ${sym}"
	9 => "${minus}${sym} ${mag}"
	10 => "${mag} ${sym}${minus}"
	11 => "${sym} ${mag}${minus}"
	12 => "${sym} ${minus}${mag}"
	13 => "${mag}${minus} ${sym}"
	14 => "(${sym} ${mag})"
	15 => "(${mag} ${sym})"
	_ => "${minus}${sym}${mag}"
}

strip_sign : Str, Str -> (Bool, Str)
strip_sign = |text, minus_sign|
	if !minus_sign.is_empty() and text.starts_with(minus_sign) {
		(Bool.True, text.drop_prefix(minus_sign).trim())
	} else if text.starts_with("-") {
		(Bool.True, text.drop_prefix("-").trim())
	} else if text.starts_with("+") {
		(Bool.False, text.drop_prefix("+").trim())
	} else {
		(Bool.False, text)
	}

strip_grouping : Str, Str -> Str
strip_grouping = |text, group_sep| {
	s1 = if (group_sep.is_empty()) text else text.replace_each(group_sep, "")
	# Also accept ASCII space, NBSP (U+00A0), and narrow NBSP (U+202F) as grouping whitespace.
	s1.replace_each("\u(00A0)", "").replace_each("\u(202F)", "").replace_each(" ", "")
}

all_ascii_digits : Str -> Bool
all_ascii_digits = |s| s.to_utf8().all(|b| b >= '0' and b <= '9')

parse_literal : Str, FormsNumber.LocaleNumberSpec, U8 -> Try(FormsNumber.Decimal, FormsNumber.NumberParseError)
parse_literal = |raw, locale, shift| {
	trimmed = raw.trim()
	if trimmed.is_empty() {
		return Err(Empty)
	}
	(is_neg, body) = strip_sign(trimmed, locale.minus_sign)
	cleaned = strip_grouping(body, locale.group_sep)
	if cleaned.is_empty() {
		return Err(SyntaxError)
	}
	parts = if locale.decimal_sep.is_empty() {
		[cleaned]
	} else {
		cleaned.split_on(locale.decimal_sep)
	}
	(int_part, frac_part) = match parts {
		[i] => (i, "")
		[i, f] => (i, f)
		_ => return Err(SyntaxError)
	}
	if (int_part.is_empty() and frac_part.is_empty()) or !all_ascii_digits(int_part) or !all_ascii_digits(frac_part) {
		return Err(SyntaxError)
	}
	frac_len = frac_part.count_utf8_bytes()
	if frac_len > 18 {
		return Err(Overflow)
	}
	combined = "${int_part}${frac_part}"
	# Displaying a percentage can append two zeros beyond the I128
	# limit. Cancel them against the scale before reading the digits.
	var $digits = combined
	var $places = shift
	while $places > 0 and $digits.count_utf8_bytes() > 1 and $digits.ends_with("0") {
		$digits = $digits.drop_suffix("0")
		$places = $places - 1
	}
	signed = if (is_neg) "-${$digits}" else $digits
	unscaled = I128.from_str(signed) ? |_| Overflow
	shift_decimal(FormsNumber.Decimal.{ unscaled, scale: frac_len.to_u8_wrap() }, $places)
}

shift_decimal : FormsNumber.Decimal, U8 -> Try(FormsNumber.Decimal, [Overflow])
shift_decimal = |value, places| {
	limit = 18 - places
	short = if value.scale > limit {
		value.rescale(limit, HalfEven) ? |_| Overflow
	} else {
		value
	}
	Ok(FormsNumber.Decimal.{ unscaled: short.unscaled, scale: short.scale + places })
}

strip_format_affixes : Str, FormsNumber.NumberFormat, FormsNumber.LocaleNumberSpec -> Try(Str, [SyntaxError])
strip_format_affixes = |trimmed, fmt, locale| {
	var $neg = Bool.False
	var $s = trimmed
	match fmt {
		Currency(disp) => {
			if $s.starts_with("(") and $s.ends_with(")") and $s.count_utf8_bytes() >= 2 {
				$neg = Bool.True
				$s = $s.drop_prefix("(").drop_suffix(")").trim()
			}
			sym = match disp.symbol {
				LocaleCurrency => locale.currency_symbol
				CustomSymbol(custom_s) => custom_s
			}
			# A sign can sit inside or outside the currency symbol.
			minus = locale.minus_sign
			trailing = [3, 6, 7, 10, 11, 13].contains(locale.currency_neg_pattern)
			if !minus.is_empty() and $s.starts_with(minus) {
				if $neg {
					return Err(SyntaxError)
				}
				$neg = Bool.True
				$s = $s.drop_prefix(minus).trim()
			} else if trailing and !minus.is_empty() and $s.ends_with(minus) {
				if $neg {
					return Err(SyntaxError)
				}
				$neg = Bool.True
				$s = $s.drop_suffix(minus).trim()
			}
			if !sym.is_empty() {
				$s = if ($s.starts_with(sym)) $s.drop_prefix(sym).trim() else $s.drop_suffix(sym).trim()
			}
			if trailing and !minus.is_empty() and $s.ends_with(minus) {
				if $neg {
					return Err(SyntaxError)
				}
				$neg = Bool.True
				$s = $s.drop_suffix(minus).trim()
			}
		}
		Percent(_) => {
			if !locale.percent_symbol.is_empty() and $s.ends_with(locale.percent_symbol) {
				$s = $s.drop_suffix(locale.percent_symbol).trim()
			} else if $s.ends_with("%") {
				$s = $s.drop_suffix("%").trim()
			}
		}
		Unit(u) => {
			if !u.prefix.is_empty() and $s.starts_with(u.prefix) {
				$s = $s.drop_prefix(u.prefix).trim()
			}
			if !u.suffix.is_empty() and $s.ends_with(u.suffix) {
				$s = $s.drop_suffix(u.suffix).trim()
			}
		}
		Plain | Grouped => {}
	}
	if $neg {
		if $s.starts_with("-") or $s.starts_with("+") or (!locale.minus_sign.is_empty() and $s.starts_with(locale.minus_sign)) {
			return Err(SyntaxError)
		}
		Ok("-${$s}")
	} else {
		Ok($s)
	}
}

ExprToken : [Num(FormsNumber.Decimal), Plus, Minus, Star, Slash, LParen, RParen]

tokenize_expr : Str, FormsNumber.LocaleNumberSpec -> Try(List(ExprToken), FormsNumber.NumberParseError)
tokenize_expr = |raw, locale| {
	# Normalize Unicode minus sign and locale grouping whitespace safely.
	normalized = if !locale.minus_sign.is_empty() and locale.minus_sign != "-" {
		raw.replace_each(locale.minus_sign, "-")
	} else {
		raw
	}
	dec_byte = locale.decimal_sep.to_utf8().first() ?? '.'
	grp_byte = locale.group_sep.to_utf8().first() ?? 0
	bytes = normalized.to_utf8()
	len = bytes.len()
	var $tokens = List.with_capacity(16)
	var $i = 0.U64
	while $i < len {
		if $tokens.len() >= 128 {
			return Err(ExpressionTooComplex)
		}
		b = bytes.get($i) ?? 0
		if b == ' ' or b == '\t' or b == '\r' or b == '\n' {
			$i = $i + 1
		} else if b == '+' {
			$tokens = $tokens.append(Plus)
			$i = $i + 1
		} else if b == '-' {
			$tokens = $tokens.append(Minus)
			$i = $i + 1
		} else if b == '*' {
			$tokens = $tokens.append(Star)
			$i = $i + 1
		} else if b == '/' {
			$tokens = $tokens.append(Slash)
			$i = $i + 1
		} else if b == '(' {
			$tokens = $tokens.append(LParen)
			$i = $i + 1
		} else if b == ')' {
			$tokens = $tokens.append(RParen)
			$i = $i + 1
		} else if (b >= '0' and b <= '9') or b == dec_byte {
			start = $i
			while $i < len {
				c = bytes.get($i) ?? 0
				is_num_char = (c >= '0' and c <= '9') or c == dec_byte or (grp_byte != 0 and c == grp_byte and grp_byte != ' ')
				if is_num_char {
					$i = $i + 1
				} else {
					break
				}
			}
			slice = Str.from_utf8(bytes.sublist({ start, len: $i - start })) ?? ""
			d = FormsNumber.parse_decimal_str(slice, locale)?
			$tokens = $tokens.append(Num(d))
		} else {
			return Err(SyntaxError)
		}
	}
	Ok($tokens)
}

max_expr_depth : U64
max_expr_depth = 32

parse_expr : List(ExprToken), U64, U64 -> Try((FormsNumber.Decimal, U64), FormsNumber.NumberParseError)
parse_expr = |tokens, pos, depth| {
	if depth > max_expr_depth {
		return Err(ExpressionTooComplex)
	}
	(first, p1) = parse_term(tokens, pos, depth + 1)?
	var $acc = first
	var $at = p1
	while $at < tokens.len() {
		match tokens.get($at) {
			Ok(Plus) => {
				(rhs, next_p) = parse_term(tokens, $at + 1, depth + 1)?
				$acc = $acc.add(rhs) ? |_| Overflow
				$at = next_p
			}
			Ok(Minus) => {
				(rhs, next_p) = parse_term(tokens, $at + 1, depth + 1)?
				$acc = $acc.sub(rhs) ? |_| Overflow
				$at = next_p
			}
			_ => break
		}
	}
	Ok(($acc, $at))
}

parse_term : List(ExprToken), U64, U64 -> Try((FormsNumber.Decimal, U64), FormsNumber.NumberParseError)
parse_term = |tokens, pos, depth| {
	if depth > max_expr_depth {
		return Err(ExpressionTooComplex)
	}
	(first, p1) = parse_unary(tokens, pos, depth + 1)?
	var $acc = first
	var $at = p1
	while $at < tokens.len() {
		match tokens.get($at) {
			Ok(Star) => {
				(rhs, next_p) = parse_unary(tokens, $at + 1, depth + 1)?
				$acc = $acc.mul(rhs, HalfEven) ? |_| Overflow
				$at = next_p
			}
			Ok(Slash) => {
				(rhs, next_p) = parse_unary(tokens, $at + 1, depth + 1)?
				div_scale = $acc.scale.max(rhs.scale).max(6).min(18)
				$acc = $acc.div(rhs, div_scale, HalfEven) ? |e| match e {
					DivisionByZero => DivisionByZero
					Overflow | ScaleOutOfRange => Overflow
				}
				$at = next_p
			}
			_ => break
		}
	}
	Ok(($acc, $at))
}

parse_unary : List(ExprToken), U64, U64 -> Try((FormsNumber.Decimal, U64), FormsNumber.NumberParseError)
parse_unary = |tokens, pos, depth| {
	if depth > max_expr_depth {
		return Err(ExpressionTooComplex)
	}
	match tokens.get(pos) {
		Ok(Plus) => parse_unary(tokens, pos + 1, depth + 1)
		Ok(Minus) => {
			(inner, next_p) = parse_unary(tokens, pos + 1, depth + 1)?
			neg_u = checked_neg_i128(inner.unscaled) ? |_| Overflow
			Ok((FormsNumber.Decimal.{ unscaled: neg_u, scale: inner.scale }, next_p))
		}
		_ => parse_primary(tokens, pos, depth + 1)
	}
}

parse_primary : List(ExprToken), U64, U64 -> Try((FormsNumber.Decimal, U64), FormsNumber.NumberParseError)
parse_primary = |tokens, pos, depth| {
	if depth > max_expr_depth {
		return Err(ExpressionTooComplex)
	}
	match tokens.get(pos) {
		Ok(Num(d)) => Ok((d, pos + 1))
		Ok(LParen) => {
			(inner, after_inner) = parse_expr(tokens, pos + 1, depth + 1)?
			match tokens.get(after_inner) {
				Ok(RParen) => Ok((inner, after_inner + 1))
				_ => Err(SyntaxError)
			}
		}
		_ => Err(SyntaxError)
	}
}

convert_decimal_to_kind : FormsNumber.Decimal, FormsNumber.NumberKind -> Try(FormsNumber.NumberValue, FormsNumber.NumberParseError)
convert_decimal_to_kind = |d, kind| match kind {
	Int => {
		rescaled = d.rescale(0, HalfEven) ? |_| Overflow
		if rescaled.unscaled < i64_min_128 or rescaled.unscaled > i64_max_128 {
			Err(Overflow)
		} else {
			Ok(IntVal(rescaled.unscaled.to_i64_wrap()))
		}
	}
	Decimal({ scale, rounding }) => {
		rescaled = d.rescale(scale, rounding) ? |_| Overflow
		Ok(DecVal(rescaled))
	}
	Float({ max_fraction_digits }) => {
		f = d.to_f64()
		if f.is_nan() or (f - f) != 0.0 {
			Err(NonFinite)
		} else {
			Ok(FloatVal(FluentControls.quantize_f64(f, max_fraction_digits)))
		}
	}
}

number_to_decimal : FormsNumber.NumberValue -> Try(FormsNumber.Decimal, FormsNumber.NumberParseError)
number_to_decimal = |val| match val {
	IntVal(i) => Ok(FormsNumber.Decimal.from_i64(i, 0))
	DecVal(d) => Ok(d)
	FloatVal(f) => {
		if f.is_nan() or (f - f) != 0.0 {
			return Err(NonFinite)
		}
		FormsNumber.parse_decimal_str(f.to_str(), FormsNumber.LocaleNumberSpec.en_us)
	}
}

number_value_to_f64 : FormsNumber.NumberValue -> F64
number_value_to_f64 = |val| match val {
	IntVal(i) => i.to_f64()
	DecVal(d) => d.to_f64()
	FloatVal(f) => f
}

compare_number_values : FormsNumber.NumberValue, FormsNumber.NumberValue -> [Lt, Eq, Gt]
compare_number_values = |a, b| match (a, b) {
	(IntVal(x), IntVal(y)) => if (x < y) Lt else if (x > y) Gt else Eq
	(DecVal(x), DecVal(y)) => x.compare(y)
	(IntVal(x), DecVal(y)) => FormsNumber.Decimal.from_i64(x, 0).compare(y)
	(DecVal(x), IntVal(y)) => x.compare(FormsNumber.Decimal.from_i64(y, 0))
	(FloatVal(x), FloatVal(y)) => if (x < y) Lt else if (x > y) Gt else Eq
	_ => {
		fa = number_value_to_f64(a)
		fb = number_value_to_f64(b)
		if (fa < fb) Lt else if (fa > fb) Gt else Eq
	}
}

NumberLocal : {
	draft : [Clean, Dirty(Str)],
	draft_base : FormsNumber.NumberSelection,
	error : [Valid, Invalid(FormsNumber.NumberParseError)],
	focused : Bool,
}

initial_number_local : NumberLocal
initial_number_local = {
	draft: Clean,
	draft_base: NoNumber,
	error: Valid,
	focused: Bool.False,
}

active_number_draft : NumberLocal, FormsNumber.NumberSelection -> [Clean, Dirty(Str)]
active_number_draft = |s, current| match s.draft {
	Clean => Clean
	Dirty(text) => if (s.draft_base == current) Dirty(text) else Clean
}

active_number_error : NumberLocal, FormsNumber.NumberSelection -> [Valid, Invalid(FormsNumber.NumberParseError)]
active_number_error = |s, current| match active_number_draft(s, current) {
	Clean => Valid
	Dirty(_) => s.error
}

# --- Unit tests ---

## Exact `Decimal` arithmetic avoids IEEE-754 money drift (`0.1 + 0.2 == 0.3`),
## supports `HalfEven` vs `HalfUp` vs `Truncate`, and rejects division by zero and overflow.
expect {
	d01 = FormsNumber.Decimal.from_parts({ unscaled: 1, scale: 1 })
	d02 = FormsNumber.Decimal.from_parts({ unscaled: 2, scale: 1 })
	d03 = FormsNumber.Decimal.{ unscaled: 3, scale: 1 }
	sum = match (d01, d02) {
		(Ok(a), Ok(b)) => a.add(b)
		_ => Err(Overflow)
	}
	half_even = FormsNumber.Decimal.{ unscaled: 25, scale: 1 }.rescale(0, HalfEven)
	half_up = FormsNumber.Decimal.{ unscaled: 25, scale: 1 }.rescale(0, HalfUp)
	trunc = FormsNumber.Decimal.{ unscaled: 29, scale: 1 }.rescale(0, Truncate)
	div_zero = FormsNumber.Decimal.from_i64(10, 2).div(FormsNumber.Decimal.from_i64(0, 0), 2, HalfEven)
	bad_scale = FormsNumber.Decimal.from_parts({ unscaled: 1, scale: 19 })

	sum == Ok(d03)
		and d03.to_canonical_str() == "0.3"
		and half_even == Ok(FormsNumber.Decimal.{ unscaled: 2, scale: 0 })
		and half_up == Ok(FormsNumber.Decimal.{ unscaled: 3, scale: 0 })
		and trunc == Ok(FormsNumber.Decimal.{ unscaled: 2, scale: 0 })
		and div_zero == Err(DivisionByZero)
		and bad_scale == Err(ScaleOutOfRange)
}

## Locale formatting and parsing handle `en-US`, `de-DE`, `fr-FR` NBSP, `en-IN` `3;2` grouping,
## currency accounting negatives `(123.45)`, percentages, and `System.LocaleInfo`.
expect {
	amount = DecVal(FormsNumber.Decimal.{ unscaled: 123456750, scale: 2 })
	neg_amount = DecVal(FormsNumber.Decimal.{ unscaled: -4525, scale: 2 })
	frac_pct = DecVal(FormsNumber.Decimal.{ unscaled: 155, scale: 3 })
	us = FormsNumber.LocaleNumberSpec.en_us
	de = FormsNumber.LocaleNumberSpec.de_de
	fr = FormsNumber.LocaleNumberSpec.fr_fr
	in_spec = FormsNumber.LocaleNumberSpec.en_in

	info = System.LocaleInfo.{
		locale_tag: "de-DE",
		decimal_separator: ",",
		grouping_separator: ".",
		grouping: "3;0",
		currency_symbol: "€",
		currency_decimals: 2,
		currency_positive_format: 3,
		currency_negative_format: 8,
		negative_sign: "-",
		list_separator: ";",
		short_date_pattern: "dd.MM.yyyy",
		short_time_pattern: "HH:mm",
		percent_symbol: "%",
		first_day_of_week: 0,
	}
	from_sys = FormsNumber.LocaleNumberSpec.from_locale_info(info)

	parsed_de = FormsNumber.parse_number("1.234,50 €", Decimal({ scale: 2, rounding: HalfEven }), Currency({}), de, Bool.False)
	parsed_acct = FormsNumber.parse_number("($45.25)", Decimal({ scale: 2, rounding: HalfEven }), Currency({ accounting_negatives: Bool.True }), us, Bool.False)
	parsed_pct = FormsNumber.parse_number("15.5%", Decimal({ scale: 3, rounding: HalfEven }), Percent(UnitFraction), us, Bool.False)

	FormsNumber.format_number(amount, Grouped, us) == "1,234,567.50"
		and FormsNumber.format_number(amount, Grouped, de) == "1.234.567,50"
		and FormsNumber.format_number(amount, Grouped, fr) == "1\u(00A0)234\u(00A0)567,50"
		and FormsNumber.format_number(amount, Grouped, in_spec) == "12,34,567.50"
		and FormsNumber.format_number(neg_amount, Currency({ accounting_negatives: Bool.True }), us) == "($45.25)"
		and FormsNumber.format_number(frac_pct, Percent(UnitFraction), us) == "15.5%"
		and from_sys == de
		and parsed_de == Ok(DecVal(FormsNumber.Decimal.{ unscaled: 123450, scale: 2 }))
		and parsed_acct == Ok(neg_amount)
		and parsed_pct == Ok(frac_pct)
}

## Safe recursive-descent arithmetic expression evaluator handles precedence, parens, unary minus,
## division by zero, excessive depth (> 32), and excessive tokens (> 128).
expect {
	us = FormsNumber.LocaleNumberSpec.en_us
	kind = Decimal({ scale: 2, rounding: HalfEven })
	e1 = FormsNumber.parse_number("100 * 1.15", kind, Plain, us, Bool.True)
	e2 = FormsNumber.parse_number("(1200 + 350) / 2", kind, Plain, us, Bool.True)
	e3 = FormsNumber.parse_number("-50 + 12.5 * 2", kind, Plain, us, Bool.True)
	e_div0 = FormsNumber.parse_number("10 / (5 - 5)", kind, Plain, us, Bool.True)
	deep = "${Str.repeat("(", 40)}1${Str.repeat(")", 40)}"
	e_deep = FormsNumber.parse_number(deep, kind, Plain, us, Bool.True)
	many = "${Str.repeat("1+", 70)}1"
	e_many = FormsNumber.parse_number(many, kind, Plain, us, Bool.True)

	e1 == Ok(DecVal(FormsNumber.Decimal.{ unscaled: 11500, scale: 2 }))
		and e2 == Ok(DecVal(FormsNumber.Decimal.{ unscaled: 77500, scale: 2 }))
		and e3 == Ok(DecVal(FormsNumber.Decimal.{ unscaled: -2500, scale: 2 }))
		and e_div0 == Err(DivisionByZero)
		and e_deep == Err(ExpressionTooComplex)
		and e_many == Err(ExpressionTooComplex)
}

## `step_number` and `apply_bounds` enforce `Clamp`, `Wrap`, and `RejectOutOfRange`, and `number_box` mounts cleanly.
expect {
	lo = Number(IntVal(0))
	hi = Number(IntVal(10))
	clamped = FormsNumber.step_number(Number(IntVal(10)), IntVal(1), 1, Int, lo, hi, Clamp)
	wrapped = FormsNumber.step_number(Number(IntVal(10)), IntVal(1), 1, Int, lo, hi, Wrap)
	rejected = FormsNumber.step_number(Number(IntVal(0)), IntVal(1), -1, Int, lo, hi, RejectOutOfRange)
	bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				Number(DecVal(FormsNumber.Decimal.{ unscaled: 12500, scale: 2 })),
				|local| FormsNumber.number_box(
					local.signal(),
					{
						label: Signals.const("Unit Price"),
						kind: Decimal({ scale: 2, rounding: HalfEven }),
						format: Currency({}),
						accepts_expression: Bool.True,
						on_change: local.set_value(|_, v| v),
					},
				),
			),
		),
	)
	clamped == Ok(IntVal(10))
		and wrapped == Ok(IntVal(0))
		and rejected == Err(BelowMin)
		and bytes > 0
}

## Narrow `number_box` with `Inline`, `Compact`, and `Hidden` spin buttons mounts cleanly.
expect {
	bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				Number(IntVal(42)),
				|local| Primitive.static_box(
					{ layout: { dir: Row, gap: 8.0, w: Px(240.0) } },
					[
						FormsNumber.number_box(
							local.signal(),
							{
								label: Signals.const("Inline narrow"),
								spin_buttons: Inline,
								width: Fixed(80),
								on_change: local.set_value(|_, v| v),
							},
						),
						FormsNumber.number_box(
							local.signal(),
							{
								label: Signals.const("Compact stepper"),
								spin_buttons: Compact,
								width: Fixed(72),
								on_change: local.set_value(|_, v| v),
							},
						),
					],
				),
			),
		),
	)
	bytes > 0
}

## Each Windows negative currency layout parses back to the original amount.
expect {
	patterns : List(U8)
	patterns = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
	patterns.all(
		|pattern| {
			locale = FormsNumber.LocaleNumberSpec.{ currency_neg_pattern: pattern }
			text = FormsNumber.format_number(IntVal(-12), Currency({}), locale)
			FormsNumber.parse_number(text, Int, Currency({}), locale, Bool.False) == Ok(IntVal(-12))
		},
	)
}

## Currency symbols between digits and repeated negative signs are invalid.
expect {
	locale = FormsNumber.LocaleNumberSpec.en_us
	["1$2", "(-$12)"].all(|text| FormsNumber.parse_number(text, Int, Currency({}), locale, Bool.False) == Err(SyntaxError))
}

## The minimum signed decimal can be read and displayed as a percentage.
expect {
	value = FormsNumber.parse_decimal_str(i128_min.to_str(), FormsNumber.LocaleNumberSpec.en_us)?
	locale = FormsNumber.LocaleNumberSpec.en_us
	text = FormsNumber.format_number(DecVal(value), Percent(UnitFraction), locale)
	reparsed = FormsNumber.parse_number(text, Decimal({ scale: 0, rounding: HalfEven }), Percent(UnitFraction), locale, Bool.False)?
	value.unscaled == i128_min and percent_parts(DecVal(value)) == (Bool.True, "17014118346046923173168730371588410572800", "") and reparsed == DecVal(value)
}
