import Engine exposing [Elem, HandlerOf, Signal]
import FluentControls
import FluentOverlays
import FluentPickers
import Primitive

## Platform-private enterprise form validation pipeline: Roc record-builder
## applicative `Check(a)`, built-in field validators, per-field `FieldState` /
## `FormMeta` lifecycle tracking, `focus_first_invalid`, `dirty_guard`, and
## `unsaved_changes_dialog`.
FormsValidation := [].{

	## Unified 4-tone validation feedback shared with `Ui` and `Forms`.
	Feedback : FluentControls.Feedback

	## Closed tag union of standard validation failure causes (apps extend via `Custom(Str)`).
	ValidationCode : [
		Required,
		TooShort({ min : U64 }),
		TooLong({ max : U64 }),
		BelowMin(Str),
		AboveMax(Str),
		InvalidFormat,
		OutOfSet,
		DateDisabled,
		RangeInverted,
		CrossField(Str),
		Custom(Str),
	]

	## Structured validation failure attached to a field key and optional focus reference.
	FieldError := {
		field : Str,
		reference : Str,
		code : ValidationCode,
		message : Str,
	}.{
		is_eq : _
	}

	## Applicative validation result compatible with Roc Record Builders (`{ ... }.Forms.Check`).
	## Unlike `Try`, `map2` accumulates errors from BOTH operands in one pass.
	Check(a) := [Valid(a), Invalid(List(FieldError))].{

		## Construct a passing check holding `value`.
		ok : a -> Check(a)
		ok = |value| Valid(value)

		## Alias of `ok` for pipeline readability.
		succeed : a -> Check(a)
		succeed = |value| Valid(value)

		## Construct a failing check with one structured field error.
		fail : FieldError -> Check(a)
		fail = |err| Invalid([err])

		## Transform a valid value while preserving accumulated errors.
		map : Check(a), (a -> b) -> Check(b)
		map = |check, f| match check {
			Valid(a) => Valid(f(a))
			Invalid(errs) => Invalid(errs)
		}

		## Applicative combiner invoked by Roc Record Builders (`{ ... }.Check`).
		## Accumulates errors from BOTH operands instead of short-circuiting.
		map2 : Check(a), Check(b), (a, b -> c) -> Check(c)
		map2 = |left, right, combine| match (left, right) {
			(Valid(a), Valid(b)) => Valid(combine(a, b))
			(Invalid(es), Valid(_)) => Invalid(es)
			(Valid(_), Invalid(es)) => Invalid(es)
			(Invalid(es1), Invalid(es2)) => Invalid(es1.concat(es2))
		}

		## Dependent validation (runs only after field-level checks pass, e.g. cross-field rules).
		and_then : Check(a), (a -> Check(b)) -> Check(b)
		and_then = |check, next| match check {
			Valid(a) => next(a)
			Invalid(errs) => Invalid(errs)
		}

		## Extract all accumulated errors (empty list when `Valid`).
		errors : Check(a) -> List(FieldError)
		errors = |check| match check {
			Valid(_) => []
			Invalid(errs) => errs
		}

		## True when the check passed with zero errors.
		is_valid : Check(a) -> Bool
		is_valid = |check| match check {
			Valid(_) => Bool.True
			Invalid(_) => Bool.False
		}

		## Extract the first error for a given `field_key` as unified 4-tone [Feedback].
		field_feedback : Check(a), Str -> Feedback
		field_feedback = |check, field_key|
			match check.errors().find_first(|e| e.field == field_key) {
				Ok(err) => Invalid(err.message)
				Err(_) => Clear
			}

		## Convert to standard `Try` at the domain/command boundary.
		to_try : Check(a) -> Try(a, List(FieldError))
		to_try = |check| match check {
			Valid(a) => Ok(a)
			Invalid(errs) => Err(errs)
		}

		## Alias of `to_try` for running a completed `Check` pipeline.
		run : Check(a) -> Try(a, List(FieldError))
		run = |check| check.to_try()

		## Predicate check attached to a field key and focus reference.
		field : Str, Str, ValidationCode, Str, (a -> Bool), a -> Check(a)
		field = |field_key, reference, code, message, pred, value|
			if pred(value) {
				Valid(value)
			} else {
				Invalid([FieldError.{ field: field_key, reference, code, message }])
			}

		## Trim whitespace and reject empty strings.
		required : Str, Str, Str, Str -> Check(Str)
		required = |field_key, reference, message, raw| FormsValidation.trimmed_non_empty(field_key, reference, message, raw)

		## Require at least `min` Unicode scalar characters.
		min_len : Str, Str, U64, Str -> Check(Str)
		min_len = |field_key, reference, min, value| {
			len = FluentControls.count_unicode_scalars(value)
			if len < min {
				Check.fail(
					FieldError.{
						field: field_key,
						reference,
						code: TooShort({ min: min }),
						message: "Use at least ${min.to_str()} characters",
					},
				)
			} else {
				Check.ok(value)
			}
		}

		## Require at most `max` Unicode scalar characters.
		max_len : Str, Str, U64, Str -> Check(Str)
		max_len = |field_key, reference, max, value| {
			len = FluentControls.count_unicode_scalars(value)
			if len > max {
				Check.fail(
					FieldError.{
						field: field_key,
						reference,
						code: TooLong({ max: max }),
						message: "Use at most ${max.to_str()} characters",
					},
				)
			} else {
				Check.ok(value)
			}
		}

		## Require a string to satisfy a predicate.
		pattern : Str, Str, (Str -> Bool), Str, Str -> Check(Str)
		pattern = |field_key, reference, pred, message, value|
			if pred(value) {
				Check.ok(value)
			} else {
				Check.fail(FieldError.{ field: field_key, reference, code: InvalidFormat, message })
			}

		## Practical single-`@` non-whitespace email address check.
		email : Str, Str, Str, Str -> Check(Str)
		email = |field_key, reference, message, value| FormsValidation.email_basic(field_key, reference, message, value)

		## Validate a TCP/UDP port number (`1..=65535`).
		port : Str, Str, Str, Str -> Check(U16)
		port = |field_key, reference, message, raw| {
			trimmed = raw.trim()
			match U16.from_str(trimmed) {
				Ok(p) if p >= 1 => Check.ok(p)
				_ => Check.fail(FieldError.{ field: field_key, reference, code: InvalidFormat, message })
			}
		}

		## Validate a non-empty hostname or IPv4 address.
		host : Str, Str, Str, Str -> Check(Str)
		host = |field_key, reference, message, raw| {
			trimmed = raw.trim()
			if is_valid_host(trimmed) {
				Check.ok(trimmed)
			} else {
				Check.fail(FieldError.{ field: field_key, reference, code: InvalidFormat, message })
			}
		}

		## Require an `I64` to lie within inclusive `[min, max]`.
		range_i64 : Str, Str, I64, I64, I64 -> Check(I64)
		range_i64 = |field_key, reference, min, max, value| FormsValidation.in_range_i64(field_key, reference, min, max, value)

		## Require a finite `F64` to lie within inclusive `[min, max]`.
		range_f64 : Str, Str, F64, F64, F64 -> Check(F64)
		range_f64 = |field_key, reference, min, max, value| FormsValidation.in_range_f64(field_key, reference, min, max, value)

		## Custom predicate validation emitting `Custom(custom_code)`.
		custom : Str, Str, Str, Str, (a -> Bool), a -> Check(a)
		custom = |field_key, reference, custom_code, message, pred, value|
			if pred(value) {
				Check.ok(value)
			} else {
				Check.fail(FieldError.{ field: field_key, reference, code: Custom(custom_code), message })
			}

		is_eq : Check(a), Check(a) -> Bool
			where [a.is_eq : a, a -> Bool]
		is_eq = |left, right| match (left, right) {
			(Valid(a), Valid(b)) => a == b
			(Invalid(e1), Invalid(e2)) => e1 == e2
			_ => Bool.False
		}
	}

	## Trim whitespace and reject empty strings.
	trimmed_non_empty : Str, Str, Str, Str -> Check(Str)
	trimmed_non_empty = |field_key, reference, message, raw| {
		trimmed = raw.trim()
		if trimmed.is_empty() {
			Check.fail(FieldError.{ field: field_key, reference, code: Required, message })
		} else {
			Check.ok(trimmed)
		}
	}

	## Practical single-`@` non-whitespace email validation (`local@domain.tld`).
	email_basic : Str, Str, Str, Str -> Check(Str)
	email_basic = |field_key, reference, message, raw| {
		trimmed = raw.trim()
		if is_basic_email(trimmed) {
			Check.ok(trimmed)
		} else {
			Check.fail(FieldError.{ field: field_key, reference, code: InvalidFormat, message })
		}
	}

	## Unwrap a required `[NoSelection, Selected(k)]` selection.
	required_selection : Str, Str, Str, [NoSelection, Selected(k)] -> Check(k)
	required_selection = |field_key, reference, message, sel| match sel {
		NoSelection => Check.fail(FieldError.{ field: field_key, reference, code: Required, message })
		Selected(k) => Check.ok(k)
	}

	## Require an `I64` within inclusive `[min, max]`.
	in_range_i64 : Str, Str, I64, I64, I64 -> Check(I64)
	in_range_i64 = |field_key, reference, min, max, value|
		if value < min {
			Check.fail(FieldError.{ field: field_key, reference, code: BelowMin(min.to_str()), message: "Must be at least ${min.to_str()}" })
		} else if value > max {
			Check.fail(FieldError.{ field: field_key, reference, code: AboveMax(max.to_str()), message: "Must be at most ${max.to_str()}" })
		} else {
			Check.ok(value)
		}

	## Require a finite `F64` within inclusive `[min, max]`.
	in_range_f64 : Str, Str, F64, F64, F64 -> Check(F64)
	in_range_f64 = |field_key, reference, min, max, value|
		if value.is_nan() or (value - value) != 0.0 {
			Check.fail(FieldError.{ field: field_key, reference, code: InvalidFormat, message: "Enter a finite number" })
		} else if value < min {
			Check.fail(FieldError.{ field: field_key, reference, code: BelowMin(min.to_str()), message: "Must be at least ${min.to_str()}" })
		} else if value > max {
			Check.fail(FieldError.{ field: field_key, reference, code: AboveMax(max.to_str()), message: "Must be at most ${max.to_str()}" })
		} else {
			Check.ok(value)
		}

	## Unwrap a required `FluentPickers.DateSelection`.
	required_date : Str, Str, Str, FluentPickers.DateSelection -> Check(FluentPickers.CivilDate)
	required_date = |field_key, reference, message, sel| match sel {
		NoDate => Check.fail(FieldError.{ field: field_key, reference, code: Required, message })
		Date(d) => Check.ok(d)
	}

	## Require a date to be on or after `bound`.
	date_on_or_after : Str, Str, FluentPickers.CivilDate, Str, FluentPickers.CivilDate -> Check(FluentPickers.CivilDate)
	date_on_or_after = |field_key, reference, bound, message, date|
		if FluentPickers.compare_dates(date, bound) == Lt {
			Check.fail(FieldError.{ field: field_key, reference, code: BelowMin(bound.to_iso()), message })
		} else {
			Check.ok(date)
		}

	## Require a date to be on or before `bound`.
	date_on_or_before : Str, Str, FluentPickers.CivilDate, Str, FluentPickers.CivilDate -> Check(FluentPickers.CivilDate)
	date_on_or_before = |field_key, reference, bound, message, date|
		if FluentPickers.compare_dates(date, bound) == Gt {
			Check.fail(FieldError.{ field: field_key, reference, code: AboveMax(bound.to_iso()), message })
		} else {
			Check.ok(date)
		}

	## Require a list to have at most `max` items.
	max_items : Str, Str, U64, Str, List(a) -> Check(List(a))
	max_items = |field_key, reference, max, message, items|
		if items.len() > max {
			Check.fail(FieldError.{ field: field_key, reference, code: TooLong({ max: max }), message })
		} else {
			Check.ok(items)
		}

	## Require a list to have at least `min` items.
	min_items : Str, Str, U64, Str, List(a) -> Check(List(a))
	min_items = |field_key, reference, min, message, items|
		if items.len() < min {
			Check.fail(FieldError.{ field: field_key, reference, code: TooShort({ min: min }), message })
		} else {
			Check.ok(items)
		}

	## Validate an optional `[None, Some(a)]` value only when `Some`.
	optional : (a -> Check(b)), [None, Some(a)] -> Check([None, Some(b)])
	optional = |validator, value| match value {
		None => Check.ok(None)
		Some(inner) => validator(inner).map(|v| Some(v))
	}

	## Run multiple independent checks on one value and collect every failure.
	all_checks : List(Check({})) -> Check({})
	all_checks = |checks| checks.fold(Check.ok({}), |acc, next| acc.map2(next, |_, _| {}))

	# --- Field lifecycle & form tracking ---

	## Per-field interaction lifecycle.
	FieldState : [Pristine, Touched, Dirty]

	## When a field's validation feedback becomes visible.
	ValidationMode : [
		## Show errors after blur OR submit attempt; once visible, re-validate live.
		OnBlurThenLive,

		## Show errors only after a submit attempt (then live until resolved).
		OnSubmitThenLive,

		## Show errors as soon as the field becomes Dirty or Touched.
		OnDirty,

		## Show errors immediately, even while Pristine.
		Immediate,

		## Alias of `OnBlurThenLive` (show on blur or after submit).
		OnBlur,

		## Alias of `OnDirty` (show on change/edit).
		OnChange,

		## Alias of `OnSubmitThenLive` (show on submit).
		OnSubmit,

		## Show only once a field is `Touched` (or form submitted).
		Touched,
	]

	## One tracked field entry inside [FormMeta].
	FieldTrack := { key : Str, state : FieldState }.{
		is_eq : _
	}

	## Form-level interaction & submit-focus tracking bag stored in an `Engine.cell` or `Engine.state`.
	FormMeta := {
		fields : List(FieldTrack),
		submit_attempts : U64,
		submitted : Bool,
		last_focus_seq : U64,
		focus_target : Str,
	}.{

		## Initial clean form state.
		empty : {} -> FormMeta
		empty = |{}| FormMeta.{
			fields: [],
			submit_attempts: 0,
			submitted: Bool.False,
			last_focus_seq: 0,
			focus_target: "",
		}

		## Mark a field `Dirty` on input/change (preserves `Touched` if already blurred).
		mark_dirty : FormMeta, Str -> FormMeta
		mark_dirty = |meta, field_key| {
			next_state = match meta.state_of(field_key) {
				Touched => Touched
				Pristine | Dirty => Dirty
			}
			{ ..meta, fields: upsert_field_state(meta.fields, field_key, next_state) }
		}

		## Mark a field `Touched` on blur.
		mark_touched : FormMeta, Str -> FormMeta
		mark_touched = |meta, field_key|
			{ ..meta, fields: upsert_field_state(meta.fields, field_key, Touched) }

		## Record a failed submit attempt, picking the first error in `field_order`
		## (falling back to `errors.first()`) with a non-empty focus `reference`
		## and bumping `last_focus_seq` so repeated submits re-focus it.
		record_submit_failure : FormMeta, List(FieldError), List(Str) -> FormMeta
		record_submit_failure = |meta, errs, field_order| {
			target = pick_first_invalid_ref(errs, field_order)
			next_seq = if (target.is_empty()) meta.last_focus_seq else meta.last_focus_seq + 1
			{
				..meta,
				submit_attempts: meta.submit_attempts + 1,
				submitted: Bool.True,
				last_focus_seq: next_seq,
				focus_target: target,
			}
		}

		## Reset all tracked interaction & submit state back to pristine.
		reset : FormMeta -> FormMeta
		reset = |_| FormMeta.empty({})

		## Current lifecycle state of `field_key` (`Pristine` if untouched).
		state_of : FormMeta, Str -> FieldState
		state_of = |meta, field_key|
			match meta.fields.find_first(|entry| entry.key == field_key) {
				Ok(entry) => entry.state
				Err(_) => Pristine
			}

		## True when any tracked field has been edited or touched.
		is_dirty : FormMeta -> Bool
		is_dirty = |meta| meta.fields.any(|entry| entry.state != Pristine)

		## Project `{ seq, reference }` for `FormsValidation.focus_first_invalid`.
		focus_target_state : FormMeta -> { seq : U64, reference : Str }
		focus_target_state = |meta| { seq: meta.last_focus_seq, reference: meta.focus_target }

		is_eq : _
	}

	## Pure visibility projection: returns `check.field_feedback(field_key)` when
	## `mode` and `meta` allow errors for `field_key` to be shown, else `Clear`.
	visible_feedback : FormMeta, ValidationMode, Check(a), Str -> Feedback
	visible_feedback = |meta, mode, check, field_key| {
		state = meta.state_of(field_key)
		should_show = match mode {
			Immediate => Bool.True
			OnBlurThenLive | OnBlur | Touched => state == Touched or meta.submitted
			OnSubmitThenLive | OnSubmit => meta.submitted
			OnDirty | OnChange => state != Pristine or meta.submitted
		}
		if (should_show) check.field_feedback(field_key) else Clear
	}

	## Zero-visual effect site that scrolls to and focuses the first invalid field
	## whenever `target.seq` advances with a non-empty `reference`.
	focus_first_invalid : Signal(ctx, { seq : U64, reference : Str }) -> Elem(ctx)
	focus_first_invalid = |target| Engine.watch_changes(
		target,
		|{ seq, reference }|
			if seq == 0 or reference.is_empty() {
				[]
			} else {
				[
					Engine.command(Engine.scroll_into_view(reference, { block: Nearest, inline: Nearest, behavior: Smooth })),
					Engine.command(Focus(reference)),
				]
			},
		Engine.ignore({}),
	)

	## Keep the platform's native leave guard active while `is_dirty` is `True`.
	dirty_guard : Signal(ctx, Bool) -> Elem(ctx)
	dirty_guard = |is_dirty| Engine.guard_leave(is_dirty)

	## Props for `FormsValidation.unsaved_changes_dialog`.
	UnsavedChangesDialogProps(ctx) := {
		open : Signal(ctx, Bool),
		title : Signal(ctx, Str) ?? Engine.const("Unsaved changes"),
		message : Signal(ctx, Str) ?? Engine.const("You have unsaved changes. Save before closing?"),
		save_label : Signal(ctx, Str) ?? Engine.const("Save"),
		discard_label : Signal(ctx, Str) ?? Engine.const("Don't save"),
		cancel_label : Signal(ctx, Str) ?? Engine.const("Cancel"),
		on_save : [NoSave, Handle(HandlerOf(ctx, Engine.Click))] ?? NoSave,
		on_discard : HandlerOf(ctx, Engine.Click),
		on_cancel : HandlerOf(ctx, {}),
	}

	## Reusable Fluent 2 confirmation dialog (`FluentOverlays.hosted_dialog`) for
	## unsaved-changes window close / route navigation prompts.
	unsaved_changes_dialog : UnsavedChangesDialogProps(ctx) -> Elem(ctx)
	unsaved_changes_dialog = |props| {
		cancel_click = props.on_cancel.from_payload_by(Engine.const({}), |_, _| {})
		save_btn = match props.on_save {
			NoSave => []
			Handle(on_save) => [
				FluentControls.hosted_button(
					props.save_label,
					{ on_press: on_save, emphasis: Accent, enter_action: WindowDefault },
				),
			]
		}
		footer = Primitive.static_box(
			{
				layout: { dir: Row, gap: 8.0, justify: End, align: Center, w: Pct(100.0) },
			},
			save_btn.concat([
				FluentControls.hosted_button(
					props.discard_label,
					{ on_press: props.on_discard, emphasis: Critical },
				),
				FluentControls.hosted_button(
					props.cancel_label,
					{ on_press: cancel_click, emphasis: Standard },
				),
			]),
		)
		FluentOverlays.hosted_dialog(
			{
				title: props.title,
				open: props.open,
				on_close_request: props.on_cancel,
				footer: Footer(footer),
				size: Compact,
			},
			Primitive.static_text(
				props.message,
				{
					style: { text_style: "body", text_tone: "primary", wrap: Wrap },
				},
			),
		)
	}
}

upsert_field_state : List(FormsValidation.FieldTrack), Str, FormsValidation.FieldState -> List(FormsValidation.FieldTrack)
upsert_field_state = |entries, field_key, next_state| {
	var $found = Bool.False
	var $out = List.with_capacity(entries.len() + 1)
	for entry in entries {
		if entry.key == field_key {
			$out = $out.append(FormsValidation.FieldTrack.{ key: field_key, state: next_state })
			$found = Bool.True
		} else {
			$out = $out.append(entry)
		}
	}
	if !$found {
		$out = $out.append(FormsValidation.FieldTrack.{ key: field_key, state: next_state })
	}
	$out
}

pick_first_invalid_ref : List(FormsValidation.FieldError), List(Str) -> Str
pick_first_invalid_ref = |errs, field_order| {
	for ordered_field in field_order {
		match errs.find_first(|e| e.field == ordered_field and !e.reference.is_empty()) {
			Ok(err) => return err.reference
			Err(_) => {}
		}
	}
	match errs.find_first(|e| !e.reference.is_empty()) {
		Ok(err) => err.reference
		Err(_) => ""
	}
}

is_basic_email : Str -> Bool
is_basic_email = |text| {
	if text.is_empty() or text.to_utf8().any(|b| b <= 32 or b == 127) {
		return Bool.False
	}
	match text.split_on("@") {
		[local, domain] =>
			!local.is_empty()
				and !domain.is_empty()
				and !domain.starts_with(".")
				and !domain.ends_with(".")
				and domain.contains(".")
				and !domain.contains("..")
		_ => Bool.False
	}
}

is_valid_host : Str -> Bool
is_valid_host = |text| {
	if text.is_empty() or text.count_utf8_bytes() > 253 {
		return Bool.False
	}
	labels = text.split_on(".")
	labels.all(
		|label| {
			bytes = label.to_utf8()
			len = bytes.len()
			if len == 0 or len > 63 {
				return Bool.False
			}
			first = bytes.first() ?? 0
			last = bytes.last() ?? 0
			if first == '-' or last == '-' {
				return Bool.False
			}
			bytes.all(|b| (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') or (b >= '0' and b <= '9') or b == '-')
		},
	)
}

# --- Unit tests ---

## Record-builder `Check` accumulates errors from EVERY failing field in order without short-circuiting.
expect {
	result = {
		name: FormsValidation.trimmed_non_empty("name", "ref-name", "Name required", "   "),
		email: FormsValidation.email_basic("email", "ref-email", "Invalid email", "not-an-email"),
		port: FormsValidation.Check.port("port", "ref-port", "Bad port", "70000"),
		host: FormsValidation.Check.host("host", "ref-host", "Bad host", "-bad..host"),
		count: FormsValidation.in_range_i64("count", "ref-count", 1, 100, 0),
		rate: FormsValidation.in_range_f64("rate", "ref-rate", 0.0, 1.0, 1.5),
	}.FormsValidation.Check

	errs = result.errors()
	!result.is_valid()
		and errs.len() == 6
		and errs.map(|e| e.field) == ["name", "email", "port", "host", "count", "rate"]
		and result.field_feedback("email") == Invalid("Invalid email")
		and result.field_feedback("missing") == Clear
}

## Passing record-builder `Check` constructs the typed record and supports dependent `and_then` cross-field rules.
expect {
	d1 = FluentPickers.CivilDate.{ year: 2026, month: 6, day: 15 }
	d2 = FluentPickers.CivilDate.{ year: 2026, month: 6, day: 10 }
	valid_pass = {
		customer: FormsValidation.required_selection("customer", "ref-cust", "Pick customer", Selected("acme")),
		email: FormsValidation.Check.email("email", "ref-email", "Bad email", "ops@acme.io"),
		port: FormsValidation.Check.port("port", "ref-port", "Bad port", "443"),
		host: FormsValidation.Check.host("host", "ref-host", "Bad host", "api.acme.io"),
		issue: FormsValidation.required_date("issue", "ref-issue", "Required", Date(d1)),
		due: FormsValidation.required_date("due", "ref-due", "Required", Date(d2)),
	}.FormsValidation.Check
		.and_then(
			|inv|
				if FluentPickers.compare_dates(inv.due, inv.issue) == Lt {
					FormsValidation.Check.fail(
						FormsValidation.FieldError.{
							field: "due",
							reference: "ref-due",
							code: RangeInverted,
							message: "Due date cannot be earlier than issue date",
						},
					)
				} else {
					FormsValidation.Check.ok(inv)
				},
		)

	valid_pass.errors().len() == 1
		and valid_pass.field_feedback("due") == Invalid("Due date cannot be earlier than issue date")
		and valid_pass.run().is_err()
}

## `min_len`, `max_len`, `optional`, `all_checks`, `min_items`, and `max_items` enforce bounds accurately.
expect {
	short_err = FormsValidation.Check.min_len("pw", "ref-pw", 8, "abc")
	long_err = FormsValidation.Check.max_len("code", "ref-code", 3, "ABCD")
	opt_none = FormsValidation.optional(|s| FormsValidation.email_basic("alt", "ref-alt", "Bad", s), None)
	opt_bad = FormsValidation.optional(|s| FormsValidation.email_basic("alt", "ref-alt", "Bad", s), Some("oops"))
	combined = FormsValidation.all_checks([
		FormsValidation.Check.min_len("a", "r1", 5, "ab").map(|_| {}),
		FormsValidation.max_items("b", "r2", 1, "Too many", [1, 2]).map(|_| {}),
	])
	!short_err.is_valid()
		and !long_err.is_valid()
		and opt_none == Valid(None)
		and !opt_bad.is_valid()
		and combined.errors().len() == 2
}

## `FormMeta` lifecycle transitions and `visible_feedback` respect every `ValidationMode` and bump focus sequence on repeated submits.
expect {
	check = FormsValidation.trimmed_non_empty("title", "ref-title", "Title required", "")
		.map2(FormsValidation.trimmed_non_empty("code", "ref-code", "Code required", ""), |a, b| (a, b))

	m0 = FormsValidation.FormMeta.empty({})
	m_dirty = m0.mark_dirty("title")
	m_touched = m_dirty.mark_touched("title")
	m_still_touched = m_touched.mark_dirty("title")
	m_sub1 = m0.record_submit_failure(check.errors(), ["code", "title"])
	m_sub2 = m_sub1.record_submit_failure(check.errors(), ["code", "title"])

	!m0.is_dirty()
		and m_dirty.is_dirty()
		and m_dirty.state_of("title") == Dirty
		and m_still_touched.state_of("title") == Touched
		and FormsValidation.visible_feedback(m0, OnBlurThenLive, check, "title") == Clear
		and FormsValidation.visible_feedback(m_dirty, OnBlurThenLive, check, "title") == Clear
		and FormsValidation.visible_feedback(m_dirty, OnChange, check, "title") == Invalid("Title required")
		and FormsValidation.visible_feedback(m_touched, OnBlurThenLive, check, "title") == Invalid("Title required")
		and FormsValidation.visible_feedback(m_touched, OnSubmitThenLive, check, "title") == Clear
		and FormsValidation.visible_feedback(m0, Immediate, check, "title") == Invalid("Title required")
		and FormsValidation.visible_feedback(m_sub1, OnSubmitThenLive, check, "title") == Invalid("Title required")
		and m_sub1.focus_target == "ref-code"
		and m_sub1.last_focus_seq == 1
		and m_sub2.last_focus_seq == 2
		and m_sub2.submit_attempts == 2
		and !m_sub2.reset().is_dirty()
}

## `focus_first_invalid`, `dirty_guard`, and `unsaved_changes_dialog` mount cleanly via `Engine.mounts`.
expect {
	bytes = Engine.mounts(
		Engine.program(
			|| Engine.state(
				{ dirty: Bool.True, open: Bool.True, focus: { seq: 0.U64, reference: "" } },
				|local| Primitive.static_box(
					{},
					[
						FormsValidation.focus_first_invalid(local.signal().map(|s| s.focus)),
						FormsValidation.dirty_guard(local.signal().map(|s| s.dirty)),
						FormsValidation.unsaved_changes_dialog({
							open: local.signal().map(|s| s.open),
							on_save: Handle(local.set_value(|s, _| { ..s, dirty: Bool.False, open: Bool.False })),
							on_discard: local.set_value(|s, _| { ..s, dirty: Bool.False, open: Bool.False }),
							on_cancel: local.set_value(|s, _| { ..s, open: Bool.False }),
						}),
					],
				),
			),
		),
	)
	bytes > 0
}
