import Engine exposing [Elem, HandlerOf, Signal]
import FluentControls
import FormsValidation
import Primitive

## Platform-private pattern-masked text input (`masked_text_field`), mask
## pattern compiler (`compile_mask`), enterprise presets, and caret-preserving
## edit & paste reconciliation wired to Wave 1B-3's `selection-range` / `selection-change`.
FormsMask := [].{

	## One slot of a compiled input mask.
	MaskSlot : [
		## ASCII digit `'0'..'9'` (mask token `'#'`).
		Digit,

		## ASCII letter `'a'..'z' | 'A'..'Z'` (mask token `'A'`).
		Letter,

		## ASCII letter auto-uppercased (mask token `'U'`).
		UpperLetter,

		## ASCII letter auto-lowercased (mask token `'L'`).
		LowerLetter,

		## ASCII letter or digit (mask token `'*'`).
		AlphaNum,

		## Hexadecimal digit `'0'..'9' | 'a'..'f' | 'A'..'F'`, auto-uppercased (mask token `'H'`).
		HexDigit,

		## Any non-control printable ASCII character (mask token `'?'`).
		Any,

		## Fixed literal separator inserted automatically.
		Literal(Str),
	]

	## Compiled input mask pattern with placeholder prompt character.
	MaskPattern := {
		slots : List(MaskSlot),
		prompt_char : Str,
	}.{
		is_eq : _
	}

	## Error returned by `compile_mask`.
	MaskError : [EmptyPattern, NoInputSlots, DanglingEscape]

	## Pure-Roc edit reconciliation result.
	MaskResult : {
		## Raw unmasked slot characters (e.g. `"5551234567"`).
		raw : Str,

		## Formatted display text (e.g. `"(555) 123-4567"`).
		display : Str,

		## Next caret position in Unicode scalar indices within `display`.
		caret : U64,

		## True when every non-literal slot is filled.
		complete : Bool,
	}

	## Compile a mask string with custom prompt character:
	## `#` Digit, `A` Letter, `U` UpperLetter, `L` LowerLetter, `*` AlphaNum,
	## `H` HexDigit, `?` Any, `\` escapes the next character as `Literal`.
	compile_mask_with_prompt : Str, Str -> Try(MaskPattern, MaskError)
	compile_mask_with_prompt = |pattern, prompt_char| {
		bytes = pattern.to_utf8()
		len = bytes.len()
		if len == 0 {
			return Err(EmptyPattern)
		}
		var $slots = List.with_capacity(len)
		var $has_input = Bool.False
		var $i = 0.U64
		while $i < len {
			b = bytes.get($i) ?? 0
			if b == '\\' {
				if $i + 1 >= len {
					return Err(DanglingEscape)
				}
				next_b = bytes.get($i + 1) ?? 0
				lit = Str.from_utf8([next_b]) ?? ""
				$slots = $slots.append(Literal(lit))
				$i = $i + 2
			} else {
				slot = match b {
					'#' => {
						$has_input = Bool.True
						Digit
					}
					'A' => {
						$has_input = Bool.True
						Letter
					}
					'U' => {
						$has_input = Bool.True
						UpperLetter
					}
					'L' => {
						$has_input = Bool.True
						LowerLetter
					}
					'*' => {
						$has_input = Bool.True
						AlphaNum
					}
					'H' => {
						$has_input = Bool.True
						HexDigit
					}
					'?' => {
						$has_input = Bool.True
						Any
					}
					_ => Literal(Str.from_utf8([b]) ?? "")
				}
				$slots = $slots.append(slot)
				$i = $i + 1
			}
		}
		if !$has_input {
			Err(NoInputSlots)
		} else {
			Ok(MaskPattern.{ slots: $slots, prompt_char: if (prompt_char.is_empty()) "_" else prompt_char })
		}
	}

	## Compile a mask string using `"_"` as the default prompt character.
	compile_mask : Str -> Try(MaskPattern, MaskError)
	compile_mask = |pattern| FormsMask.compile_mask_with_prompt(pattern, "_")

	## Preset: US phone number `"(###) ###-####"`.
	mask_us_phone : MaskPattern
	mask_us_phone = must_compile("(###) ###-####")

	## Preset: Australian mobile `"#### ### ###"`.
	mask_au_mobile : MaskPattern
	mask_au_mobile = must_compile("#### ### ###")

	## Preset: US ZIP+4 postal code `"#####-####"`.
	mask_us_postal : MaskPattern
	mask_us_postal = must_compile("#####-####")

	## Preset: ISO 8601 calendar date `"####-##-##"`.
	mask_iso_date : MaskPattern
	mask_iso_date = must_compile("####-##-##")

	## Preset: Enterprise SKU `"UUU-####-**"`.
	mask_sku : MaskPattern
	mask_sku = must_compile("UUU-####-**")

	## Preset: UK IBAN `"UU## UUUU #### #### #### ##"`.
	mask_iban_gb : MaskPattern
	mask_iban_gb = must_compile("UU## UUUU #### #### #### ##")

	## Preset: 16-digit payment card `"#### #### #### ####"`.
	mask_card_number : MaskPattern
	mask_card_number = must_compile("#### #### #### ####")

	## Preset: IEEE MAC address `"HH:HH:HH:HH:HH:HH"`.
	mask_mac_address : MaskPattern
	mask_mac_address = must_compile("HH:HH:HH:HH:HH:HH")

	## Number of editable (non-literal) slots in `pattern`.
	slot_count : MaskPattern -> U64
	slot_count = |pattern| pattern.slots.count_if(|slot| !is_literal_slot(slot))

	## Human-readable mask template string (e.g. `"(###) ###-####"`).
	mask_hint : MaskPattern -> Str
	mask_hint = |pattern| {
		var $out = ""
		for slot in pattern.slots {
			piece = match slot {
				Digit => "#"
				Letter => "A"
				UpperLetter => "U"
				LowerLetter => "L"
				AlphaNum => "*"
				HexDigit => "H"
				Any => "?"
				Literal(s) => s
			}
			$out = "${$out}${piece}"
		}
		$out
	}

	## Apply `pattern` to raw or already-formatted input text (e.g. initial value or paste).
	apply_mask : MaskPattern, Str, Bool -> MaskResult
	apply_mask = |pattern, input, show_prompt| {
		raw_bytes = extract_raw_bytes(pattern, input)
		format_from_raw(pattern, raw_bytes, raw_bytes.len(), show_prompt)
	}

	## Pure caret-preserving edit reconciliation engine:
	## - Consumes typed literals cleanly without duplication.
	## - Detects Backspace immediately after a literal separator and deletes the preceding filled slot.
	## - Handles mid-string insertion and formatted/unformatted paste.
	## - Computes the next Unicode-scalar caret position advancing past intervening literals.
	reconcile_mask_edit : MaskPattern, Str, U64, Str, Bool -> MaskResult
	reconcile_mask_edit = |pattern, prev_display, prev_caret, next_text, show_prompt| {
		prev_raw = extract_raw_bytes(pattern, prev_display)
		next_raw_initial = extract_raw_bytes(pattern, next_text)
		prev_len = prev_display.count_utf8_bytes()
		next_len = next_text.count_utf8_bytes()

		# Backspace on a literal separator: display got shorter by 1, raw stayed identical,
		# and caret was right after a literal -> remove the raw slot immediately before prev_caret!
		raw_before_caret = count_raw_before_display_index(pattern, prev_display, prev_caret)
		is_literal_backspace = next_len + 1 == prev_len and next_raw_initial == prev_raw and raw_before_caret > 0
		(final_raw, target_raw_caret) = if is_literal_backspace {
			del_idx = raw_before_caret - 1
			trimmed = prev_raw.sublist({ start: 0, len: del_idx }).concat(prev_raw.sublist({ start: del_idx + 1, len: prev_raw.len() - del_idx - 1 }))
			(trimmed, del_idx)
		} else {
			# Estimate how many raw chars sit before the edit point in next_text.
			prefix_len = if (next_len >= prev_len) prev_caret + (next_len - prev_len) else prev_caret - (prev_len - next_len).min(prev_caret)
			raw_caret = count_raw_in_prefix(pattern, next_text, prefix_len).min(next_raw_initial.len())
			(next_raw_initial, raw_caret)
		}
		format_from_raw(pattern, final_raw, target_raw_caret, show_prompt)
	}

	## Validation combinator verifying that `raw_or_display` fills every slot of `pattern`.
	matches_mask : Str, Str, MaskPattern, Str, Str -> FormsValidation.Check(Str)
	matches_mask = |field_key, reference, pattern, message, value| {
		res = FormsMask.apply_mask(pattern, value, Bool.False)
		if res.complete {
			FormsValidation.Check.ok(res.raw)
		} else {
			FormsValidation.Check.fail(
				FormsValidation.FieldError.{
					field: field_key,
					reference,
					code: InvalidFormat,
					message,
				},
			)
		}
	}

	## Props for `FormsMask.masked_text_field`.
	MaskedTextFieldProps(ctx) := {
		label : Signal(ctx, Str),
		label_visibility : FluentControls.LabelVisibility ?? Visible,
		pattern : MaskPattern,
		placeholder : Str ?? "",
		show_prompt_when_focused : Bool ?? Bool.False,
		emit_formatted : Bool ?? Bool.False,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		read_only : Bool ?? Bool.False,
		required : Bool ?? Bool.False,
		feedback : Signal(ctx, FluentControls.Feedback) ?? Engine.const(Clear),
		width : FluentControls.SizeSpec ?? Fill,
		reference : Str ?? "",
		a11y_labelled_by : Str ?? "",
		a11y_described_by : Str ?? "",
		on_change : HandlerOf(ctx, Str),
		on_blur : [NoHandler, Handle(HandlerOf(ctx, {}))] ?? NoHandler,
		on_commit : [NoHandler, Handle(HandlerOf(ctx, MaskResult))] ?? NoHandler,
	}

	## Pure-Roc Fluent 2 pattern-masked text field wired to `selection-range` /
	## `selection-change` for smooth mid-string editing, literal-skipping Backspace,
	## and formatted/unformatted paste.
	masked_text_field : Signal(ctx, Str), MaskedTextFieldProps(ctx) -> Elem(ctx)
	masked_text_field = |value, props| Engine.state(
		{ focused: Bool.False, caret: 0.U64, requested_caret: Unset },
		|local| {
			value_l = value.lift()
			label_l = props.label.lift()
			enabled_l = props.enabled.lift()
			feedback_l = props.feedback.lift()
			on_change_l = props.on_change.lift()
			state = local.signal()

			current_result = { value: value_l, s: state }.Engine.Signal.map(
				|{ value: v, s }| FormsMask.apply_mask(props.pattern, v, props.show_prompt_when_focused and s.focused),
			)
			display = current_result.map(|r| r.display)
			reading = { current: current_result, s: state, enabled: enabled_l }.Engine.Signal

			reconcile = |r, next_text|
				FormsMask.reconcile_mask_edit(
					props.pattern,
					r.current.display,
					r.s.caret,
					next_text,
					props.show_prompt_when_focused and r.s.focused,
				)

			on_input =
				on_change_l
					.from_payload_by(
						reading,
						|r, next_text| {
							res = reconcile(r, next_text)
							if (props.emit_formatted) res.display else res.raw
						},
					)
					.also(
						local.set_value_by(
							reading,
							|s, r, next_text| {
								res = reconcile(r, next_text)
								{
									..s,
									caret: res.caret,
									requested_caret: Range(Primitive.SelectionRange.{ anchor: res.caret, focus: res.caret }),
								}
							},
						),
					)

			on_selection_change = local.set_value(
				|s, ev| match ev {
					Ok(sel) => { ..s, caret: sel.focus, requested_caret: Unset }
					Err(_) => s
				},
			)
			on_focus_change = local.set_value(|s, focused| { ..s, focused, requested_caret: Unset })
			on_key_down = match props.on_commit {
				NoHandler => NoHandler
				Handle(commit_h) => Handle(
					commit_h.lift().from_payload_by(
						{ current: current_result, enabled: enabled_l }.Engine.Signal,
						|{ current, enabled }, ev| match ev {
							Ok(key_ev) if enabled and !props.read_only and key_ev.key == "Enter" => current
							_ => current
						},
					),
				)
			}
			blur_attrs = match props.on_blur {
				NoHandler => []
				Handle(h) => [Engine.on("blur", h.lift().from_payload_by(Engine.const({}), |_, _| {}))]
			}

			is_invalid = feedback_l.map(|fb| FluentControls.is_feedback_invalid(fb))
			has_fb = feedback_l.map(|fb| FluentControls.has_feedback(fb))
			fb_msg = feedback_l.map(|fb| FluentControls.feedback_message(fb))
			has_visible_label = match props.label_visibility {
				AccessibleOnly => Engine.const(Bool.False)
				Visible => label_l.map(|l| !l.is_empty())
			}
			label_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "mask-label"))
			fb_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "mask-feedback"))
			labelled_by = if !props.a11y_labelled_by.is_empty() {
				Engine.const(Present(props.a11y_labelled_by))
			} else {
				{ label: label_l, label_id }.Engine.Signal.map(|{ label: name, label_id: lid }| if (name.is_empty()) Absent else Present(lid))
			}
			described_by = { has_fb, fb_id }.Engine.Signal.map(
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

			field_ctx = { focused: state.map(|s| s.focused), enabled: enabled_l, feedback: feedback_l }.Engine.Signal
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
			hint_placeholder = if (props.placeholder.is_empty()) FormsMask.mask_hint(props.pattern) else props.placeholder

			Primitive.static_box(
				{
					layout: FluentControls.control_width_layout(props.width),
					extra_attrs: [Engine.attr("spec-kind", "masked-text-field")],
				},
				[
					Engine.when(
						has_visible_label,
						|| Primitive.static_text(
							label_l,
							{
								layout: { layout_margin: Primitive.Edges.{ bottom: 4.0 } },
								style: { text_style: "body", text_tone: "primary", disabled_color: "@text.disabled", wrap: Wrap },
								extra_attrs: [Engine.attr_s("a11y-id", label_id)],
							},
						),
						|| Primitive.static_box({ layout: { w: Px(0.0), h: Px(0.0) } }, []),
					),
					Primitive.static_box(
						{
							layout: { dir: Stack, w: Pct(100.0), min_w: Px(64.0), h: Px(32.0), min_h: Px(32.0) },
							paint: {
								fill_token: "@field.rest.fill",
								hover_fill: "@field.hover.fill",
								disabled_fill: "@field.disabled.fill",
								border_width: Uniform(1.0),
								radius: 4.0,
								clip: Bool.True,
							},
							extra_attrs: [Engine.attr_s("border-color", box_border)],
						},
						[
							Primitive.static_text_edit({
								value: display,
								placeholder: hint_placeholder,
								read_only: props.read_only,
								selection_range: SelectionRangeS(state.map(|s| s.requested_caret)),
								enabled: EnabledS(enabled_l),
								layout: {
									pad: Primitive.Edges.{ top: 5.0, right: 8.0, bottom: 6.0, left: 10.0 },
									grow: 1.0,
									shrink: 1.0,
									min_h: Px(30.0),
								},
								style: {
									color_token: "@text.primary",
									placeholder_color_token: "@field.placeholder",
									selection_color_token: "@field.selection",
									caret_color_token: "@field.caret",
									numerals: Tabular,
								},
								a11y: {
									role: Role(TextInput),
									description: "Format: ${FormsMask.mask_hint(props.pattern)}",
									required: props.required,
								},
								on_input,
								on_focus_change: Handle(on_focus_change),
								on_key_down,
								on_selection_change: Handle(on_selection_change),
								reference: props.reference,
								extra_attrs: [
									Engine.attr_presence("a11y-name", label_l.map(|l| if (l.is_empty()) Absent else Present(l))),
									Engine.attr_presence("a11y-disabled", enabled_l.map(|en| if (en) Absent else Present("true"))),
									Engine.attr_presence("a11y-invalid", is_invalid.map(|bad| if (bad) Present("true") else Absent)),
									Engine.attr_presence("a11y-labelled-by", labelled_by),
									Engine.attr_presence("a11y-described-by", described_by),
								].concat(blur_attrs),
							}),
							Primitive.static_box(
								{
									layout: { pos: Absolute, inset: Primitive.Insets.{ bottom: Px(0.0), left: Px(0.0), right: Px(0.0) } },
									extra_attrs: [
										Engine.attr_s("layout-h", bottom_h),
										Engine.attr_s("fill", bottom_fill),
									],
								},
								[],
							),
						],
					),
					Engine.when(
						has_fb,
						|| Primitive.static_text(
							fb_msg,
							{
								layout: { layout_margin: Primitive.Edges.{ top: 4.0 } },
								style: { text_style: "caption", align: Start, wrap: Wrap },
								extra_attrs: [
									Engine.attr_s("color", feedback_l.map(|fb| FluentControls.feedback_color_token(fb))),
									Engine.attr_s("a11y-role", feedback_l.map(|fb| Primitive.encode_role(FluentControls.feedback_a11y_role(fb)))),
									Engine.attr_s("a11y-live", feedback_l.map(|fb| Primitive.encode_live(FluentControls.feedback_a11y_live(fb)))),
									Engine.attr_s("a11y-id", fb_id),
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

must_compile : Str -> FormsMask.MaskPattern
must_compile = |pat| FormsMask.compile_mask(pat) ?? FormsMask.MaskPattern.{ slots: [Digit], prompt_char: "_" }

is_literal_slot : FormsMask.MaskSlot -> Bool
is_literal_slot = |slot| match slot {
	Literal(_) => Bool.True
	_ => Bool.False
}

accept_slot_byte : FormsMask.MaskSlot, U8 -> Try(U8, [Reject])
accept_slot_byte = |slot, b| match slot {
	Digit => if (b >= '0' and b <= '9') Ok(b) else Err(Reject)
	Letter => if ((b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z')) Ok(b) else Err(Reject)
	UpperLetter =>
		if b >= 'a' and b <= 'z' {
			Ok(b - 32)
		} else if b >= 'A' and b <= 'Z' {
			Ok(b)
		} else {
			Err(Reject)
		}
	LowerLetter =>
		if b >= 'A' and b <= 'Z' {
			Ok(b + 32)
		} else if b >= 'a' and b <= 'z' {
			Ok(b)
		} else {
			Err(Reject)
		}
	AlphaNum =>
		if (b >= '0' and b <= '9') or (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') {
			Ok(b)
		} else {
			Err(Reject)
		}
	HexDigit =>
		if (b >= '0' and b <= '9') or (b >= 'A' and b <= 'F') {
			Ok(b)
		} else if b >= 'a' and b <= 'f' {
			Ok(b - 32)
		} else {
			Err(Reject)
		}
	Any => if (b >= 32 and b < 127) Ok(b) else Err(Reject)
	Literal(_) => Err(Reject)
}

extract_raw_bytes : FormsMask.MaskPattern, Str -> List(U8)
extract_raw_bytes = |pattern, input| {
	prompt_byte = pattern.prompt_char.to_utf8().first() ?? '_'
	in_bytes = input.to_utf8()
	slots = pattern.slots
	var $raw = List.with_capacity(slots.len())
	var $slot_idx = 0.U64
	var $in_idx = 0.U64

	while $in_idx < in_bytes.len() and $slot_idx < slots.len() {
		ch = in_bytes.get($in_idx) ?? 0
		if ch == prompt_byte {
			$in_idx = $in_idx + 1
		} else {
			match slots.get($slot_idx) {
				Ok(Literal(lit)) => {
					lit_byte = lit.to_utf8().first() ?? 0
					if ch == lit_byte {
						$in_idx = $in_idx + 1
					}
					$slot_idx = $slot_idx + 1
				}
				Ok(editable_slot) =>
					match accept_slot_byte(editable_slot, ch) {
						Ok(norm) => {
							$raw = $raw.append(norm)
							$slot_idx = $slot_idx + 1
							$in_idx = $in_idx + 1
						}
						Err(Reject) => {
							$in_idx = $in_idx + 1
						}
					}
				Err(_) => break
			}
		}
	}
	$raw
}

count_raw_before_display_index : FormsMask.MaskPattern, Str, U64 -> U64
count_raw_before_display_index = |pattern, display, caret| {
	bytes = display.to_utf8()
	prefix = Str.from_utf8(bytes.sublist({ start: 0, len: caret.min(bytes.len()) })) ?? ""
	extract_raw_bytes(pattern, prefix).len()
}

count_raw_in_prefix : FormsMask.MaskPattern, Str, U64 -> U64
count_raw_in_prefix = |pattern, text, prefix_len| {
	bytes = text.to_utf8()
	prefix = Str.from_utf8(bytes.sublist({ start: 0, len: prefix_len.min(bytes.len()) })) ?? ""
	extract_raw_bytes(pattern, prefix).len()
}

format_from_raw : FormsMask.MaskPattern, List(U8), U64, Bool -> FormsMask.MaskResult
format_from_raw = |pattern, raw_bytes, raw_caret, show_prompt| {
	total_slots = FormsMask.slot_count(pattern)
	raw_len = raw_bytes.len()
	var $display = ""
	var $raw_idx = 0.U64
	var $caret_pos = 0.U64
	var $caret_locked = Bool.False

	for slot in pattern.slots {
		match slot {
			Literal(lit) =>
				if show_prompt or $raw_idx < raw_len {
					$display = "${$display}${lit}"
					if !$caret_locked and $raw_idx <= raw_caret {
						$caret_pos = $display.count_utf8_bytes()
					}
				} else if $raw_idx == raw_len and raw_len > 0 {
					# Do not emit trailing literal separators past the last filled slot unless show_prompt.
					{}
				}
			_ =>
				if $raw_idx < raw_len {
					ch_str = Str.from_utf8([raw_bytes.get($raw_idx) ?? ' ']) ?? ""
					$display = "${$display}${ch_str}"
					$raw_idx = $raw_idx + 1
					if !$caret_locked and $raw_idx == raw_caret {
						$caret_pos = $display.count_utf8_bytes()
						$caret_locked = Bool.True
					} else if !$caret_locked and $raw_idx < raw_caret {
						$caret_pos = $display.count_utf8_bytes()
					}
				} else if show_prompt {
					if !$caret_locked and $raw_idx == raw_caret {
						$caret_pos = $display.count_utf8_bytes()
						$caret_locked = Bool.True
					}
					$display = "${$display}${pattern.prompt_char}"
				}
		}
	}
	# If raw_caret == 0 and show_prompt, advance past leading literals to the first editable slot.
	final_caret = if raw_caret == 0 {
		first_editable_display_pos(pattern, $display)
	} else {
		$caret_pos.min($display.count_utf8_bytes())
	}
	{
		raw: Str.from_utf8(raw_bytes) ?? "",
		display: $display,
		caret: final_caret,
		complete: raw_len == total_slots,
	}
}

first_editable_display_pos : FormsMask.MaskPattern, Str -> U64
first_editable_display_pos = |pattern, display| {
	max_pos = display.count_utf8_bytes()
	var $pos = 0.U64
	for slot in pattern.slots {
		match slot {
			Literal(lit) => {
				$pos = ($pos + lit.count_utf8_bytes()).min(max_pos)
			}
			_ => break
		}
	}
	$pos
}

# --- Unit tests ---

## `compile_mask` parses all slot tokens, backslash escapes, and rejects invalid patterns.
expect {
	ok_esc = FormsMask.compile_mask("\\#UU-##\\*H?")
	slot_n = ok_esc.map_ok(FormsMask.slot_count)
	FormsMask.compile_mask("") == Err(EmptyPattern)
		and FormsMask.compile_mask("---") == Err(NoInputSlots)
		and FormsMask.compile_mask("##\\") == Err(DanglingEscape)
		and slot_n == Ok(6)
}

## `apply_mask` formats raw digits, already-formatted paste, auto-cases `U`/`H`, and tracks completion.
expect {
	phone_raw = FormsMask.apply_mask(FormsMask.mask_us_phone, "5551234567", Bool.False)
	phone_fmt = FormsMask.apply_mask(FormsMask.mask_us_phone, "(555) 123-4567", Bool.False)
	phone_partial = FormsMask.apply_mask(FormsMask.mask_us_phone, "55512", Bool.True)
	sku = FormsMask.apply_mask(FormsMask.mask_sku, "abc-9876-xy", Bool.False)
	mac = FormsMask.apply_mask(FormsMask.mask_mac_address, "a1b2c3d4e5f6", Bool.False)

	phone_raw.raw == "5551234567"
		and phone_raw.display == "(555) 123-4567"
		and phone_raw.complete
		and phone_fmt == phone_raw
		and phone_partial.display == "(555) 12_-____"
		and !phone_partial.complete
		and sku.display == "ABC-9876-xy"
		and sku.raw == "ABC9876xy"
		and sku.complete
		and mac.display == "A1:B2:C3:D4:E5:F6"
		and mac.complete
}

## `reconcile_mask_edit` deletes the preceding filled slot on Backspace after a literal separator
## and preserves caret position across mid-string edits and `matches_mask` validation.
expect {
	# User has "(555) 123-4" and backspaces over "-" in "(555) 123-"
	prev = "(555) 123-"
	after_bs = FormsMask.reconcile_mask_edit(FormsMask.mask_us_phone, prev, 10, "(555) 123", Bool.False)
	# Mid-string edit: insert '9' after "55" in "(555) 123"
	mid = FormsMask.reconcile_mask_edit(FormsMask.mask_us_phone, "(555) 123", 3, "(5595) 123", Bool.False)
	valid_chk = FormsMask.matches_mask("phone", "ref-phone", FormsMask.mask_us_phone, "Enter full phone", "(555) 123-4567")
	invalid_chk = FormsMask.matches_mask("phone", "ref-phone", FormsMask.mask_us_phone, "Enter full phone", "55512")

	after_bs.raw == "55512"
		and after_bs.display == "(555) 12"
		and mid.raw == "5595123"
		and mid.display == "(559) 512-3"
		and valid_chk == Valid("5551234567")
		and !invalid_chk.is_valid()
}

## `masked_text_field` mounts cleanly with `selection-range` and `selection-change` wired.
expect {
	bytes = Engine.mounts(
		Engine.program(
			|| Engine.state(
				"5551234567",
				|local| FormsMask.masked_text_field(
					local.signal(),
					{
						label: Engine.const("Phone"),
						pattern: FormsMask.mask_us_phone,
						on_change: local.set_value(|_, v| v),
					},
				),
			),
		),
	)
	bytes > 0
}
