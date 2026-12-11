import Engine exposing [Elem, HandlerOf, Signal]
import FluentControls
import FluentLayout
import FluentOverlays
import FluentPickers
import FormsChoice
import FormsDateRange
import FormsHistory
import FormsMask
import FormsNumber
import FormsValidation
import Primitive

## Fluent 2 form layout, validation, numeric/masked/searchable inputs,
## date-range and date-time pickers, undo/redo history, and multi-step wizards.
##
## **When to use:** Any data-entry workflow beyond basic `Ui.text_field` and
## `Ui.combo_box` inputs—horizontal or multi-column form grids, multi-field
## validation with `Forms.Check` and dirty-leave guards, locale-aware `Decimal`
## `number_box` controls, searchable combos and `tag_picker` chips,
## `date_range_picker` and `date_time_picker`, `masked_text_field`, bounded
## `UndoStack`, and `wizard` flows.
##
## **Where to start:** Wrap inputs in `Forms.field` and `Forms.section`, validate
## your model with `Forms.Check` (`{ ... }.Forms.Check` with `Check.required`,
## `Check.email`, `Check.range_i64`), track dirty and touched state with
## `Forms.FormMeta` and `Forms.dirty_guard`, or drop in specialized controls like
## `Forms.number_box`, `Forms.searchable_combo_box`, `Forms.tag_picker`,
## `Forms.date_range_picker`, `Forms.masked_text_field`, and `Forms.wizard`.
Forms := [].{

	# =========================================================================
	# 1. Form Chrome, Layout & Shared 4-Tone Feedback (Common-First)
	# =========================================================================

	## Shared 4-tone inline feedback state (identical to `Ui.Feedback`):
	## `Clear`, `Info(Str)`, `Warning(Str)`, `Invalid(Str)`, `Success(Str)`.
	Feedback : FluentControls.Feedback

	## Where a `Forms.field` label sits relative to its input control.
	LabelPlacement : [
		## Label stacked above the control (default).
		Top,

		## Horizontal two-column layout with a fixed label column width in DIPs.
		Left(U32),

		## Hidden visually while remaining available to UIA assistive tech.
		AccessibleOnly,
	]

	## Text alignment of a horizontal `Left(width)` field label.
	LabelAlign : [Start, End]

	## Vertical spacing preset for forms and sections.
	FormDensity : [Standard, Compact]

	## Props for `Forms.field`.
	FormFieldProps(ctx) := {
		label : Signal(ctx, Str),
		label_placement : LabelPlacement ?? Top,
		label_align : LabelAlign ?? Start,
		density : FormDensity ?? Standard,
		required : Bool ?? Bool.False,
		optional_hint : Str ?? "",
		description : Signal(ctx, Str) ?? Engine.const(""),
		help : Signal(ctx, Str) ?? Engine.const(""),
		feedback : Signal(ctx, Feedback) ?? Engine.const(Clear),
		label_for : Str ?? "",
		width : FluentControls.SizeSpec ?? Fill,
	}

	## Props for `Forms.section`.
	FormSectionProps(ctx) := {
		title : Signal(ctx, Str),
		subtitle : Signal(ctx, Str) ?? Engine.const(""),
		collapsible : Bool ?? Bool.False,
		expanded : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		on_toggle : [NoHandler, Handle(HandlerOf(ctx, Bool))] ?? NoHandler,
		density : FormDensity ?? Standard,
		width : FluentControls.SizeSpec ?? Fill,
	}

	## Props for `Forms.field_group`.
	FieldGroupProps(ctx) := {
		label : Signal(ctx, Str),
		gap : F32 ?? 12.0,
		width : FluentControls.SizeSpec ?? Fill,
	}

	## Props for `Forms.form_grid`.
	FormGridProps := {
		columns : U32 ?? 2,
		gap : F32 ?? 16.0,
		row_gap : F32 ?? 12.0,
		width : FluentControls.SizeSpec ?? Fill,
	}

	## Standard Fluent 2 labeled form field wrapper: top or horizontal left label,
	## required `*` indicator (`a11y-required`), optional contextual help tooltip,
	## description caption, and unified 4-tone `Feedback` with live UIA announcements.
	field : FormFieldProps(ctx), Elem(ctx) -> Elem(ctx)
	field = |props, control| {
		gap_y = match props.density {
			Standard => 4.0
			Compact => 2.0
		}
		label_id = props.label.map(|l| FluentControls.text_field_a11y_id(l, "field-label"))
		desc_id = props.label.map(|l| FluentControls.text_field_a11y_id(l, "field-desc"))
		fb_id = props.label.map(|l| FluentControls.text_field_a11y_id(l, "field-feedback"))

		has_desc = props.description.map(|d| !d.is_empty())
		has_help = props.help.map(|h| !h.is_empty())
		has_fb = props.feedback.map(|fb| FluentControls.has_feedback(fb))
		fb_msg = props.feedback.map(|fb| FluentControls.feedback_message(fb))
		is_invalid = props.feedback.map(|fb| FluentControls.is_feedback_invalid(fb))

		announce_input = { label: props.label, feedback: props.feedback }.Engine.Signal.map(
			|{ label, feedback }| FluentControls.validation_announcement_input(label, feedback),
		)

		help_badge = Engine.when(
			has_help,
			|| FluentOverlays.hosted_tooltip(
				{ text: props.help },
				Primitive.static_box(
					{
						layout: { dir: Stack, align: Center, justify: Center, w: Px(18.0), h: Px(18.0), shrink: 0.0 },
						paint: { fill_token: "@subtle.transparent", hover_fill: "@subtle.secondary", radius: 9.0, cursor: Pointer },
						a11y: { role: Role(Button), name: "Field help" },
					},
					[
						Primitive.static_text_literal(
							"\u(E946)",
							{ style: { font_family: "Segoe Fluent Icons", font_size: 12.0, color_token: "@text.secondary", align: Center, wrap: NoWrap } },
						),
					],
				),
			),
			|| empty_box({}),
		)

		label_row = Primitive.static_box(
			{
				layout: {
					dir: Row,
					align: Center,
					justify: match (props.label_placement, props.label_align) {
						(Left(_), End) => End
						_ => Start
					},
					gap: 4.0,
				},
			},
			[
				Primitive.static_text(
					props.label,
					{
						style: { text_style: "body", text_tone: "primary", wrap: Wrap },
						extra_attrs: [Engine.attr_s("a11y-id", label_id)],
					},
				),
				if props.required {
					Primitive.static_text_literal(
						"*",
						{
							style: { text_style: "body-strong", text_tone: "critical", wrap: NoWrap },
							a11y: { hidden: Bool.True },
						},
					)
				} else if !props.optional_hint.is_empty() {
					Primitive.static_text_literal(
						props.optional_hint,
						{ style: { text_style: "caption", text_tone: "secondary", wrap: NoWrap } },
					)
				} else {
					empty_box({})
				},
				help_badge,
			],
		)

		desc_elem = Engine.when(
			has_desc,
			|| Primitive.static_text(
				props.description,
				{
					layout: { layout_margin: Primitive.Edges.{ top: 2.0 } },
					style: { text_style: "caption", text_tone: "secondary", align: Start, wrap: Wrap },
					extra_attrs: [Engine.attr_s("a11y-id", desc_id)],
				},
			),
			|| empty_box({}),
		)

		fb_elem = Engine.when(
			has_fb,
			|| Primitive.static_box(
				{
					layout: { dir: Row, align: Center, gap: 6.0, layout_margin: Primitive.Edges.{ top: 4.0 } },
					extra_attrs: [
						Engine.attr_s("a11y-role", props.feedback.map(|fb| Primitive.encode_role(FluentControls.feedback_a11y_role(fb)))),
						Engine.attr_s("a11y-live", props.feedback.map(|fb| Primitive.encode_live(FluentControls.feedback_a11y_live(fb)))),
						Engine.attr_s("a11y-id", fb_id),
					],
				},
				[
					Primitive.static_text(
						props.feedback.map(|fb| FluentControls.feedback_glyph(fb)),
						{
							style: { font_family: "Segoe Fluent Icons", font_size: 12.0, wrap: NoWrap },
							a11y: { hidden: Bool.True },
							extra_attrs: [Engine.attr_s("color", props.feedback.map(|fb| FluentControls.feedback_color_token(fb)))],
						},
					),
					Primitive.static_text(
						fb_msg,
						{
							style: { text_style: "caption", align: Start, wrap: Wrap },
							extra_attrs: [
								Engine.attr("spec-kind", "text"),
								Engine.attr_s("color", props.feedback.map(|fb| FluentControls.feedback_color_token(fb))),
							],
						},
					),
				],
			),
			|| empty_box({}),
		)

		control_column = Primitive.static_box(
			{ layout: { dir: Column, gap: 0.0, grow: 1.0, shrink: 1.0, w: Pct(100.0) } },
			[control, desc_elem, fb_elem],
		)

		announce_anchor = Primitive.static_box(
			{ layout: { pos: Absolute, w: Px(0.0), h: Px(0.0) } },
			[FluentLayout.hosted_announce_tracked(announce_input)],
		)

		outer_layout = {
			base = FluentControls.control_width_layout(props.width)
			{
				..base,
				dir: match props.label_placement {
					Left(_) => Row
					Top | AccessibleOnly => Column
				},
				align: match props.label_placement {
					Left(_) => Start
					Top | AccessibleOnly => Stretch
				},
				gap: match props.label_placement {
					Left(_) => 12.0
					Top | AccessibleOnly => gap_y
				},
			}
		}

		body_children = match props.label_placement {
			Top => [label_row, control_column, announce_anchor]
			Left(lw) => [
				Primitive.static_box(
					{ layout: { dir: Column, w: Px(lw.to_f32()), min_w: Px(lw.to_f32()), pad: Primitive.Edges.{ top: 6.0 }, shrink: 0.0 } },
					[label_row],
				),
				control_column,
				announce_anchor,
			]
			AccessibleOnly => [control_column, announce_anchor]
		}

		Primitive.static_box(
			{
				layout: outer_layout,
				a11y: { role: Role(Group), required: props.required },
				extra_attrs: [
					Engine.attr("spec-kind", "form-field"),
					Engine.attr_presence("a11y-name", props.label.map(|l| if (l.is_empty()) Absent else Present(l))),
					Engine.attr_presence("a11y-invalid", is_invalid.map(|bad| if (bad) Present("true") else Absent)),
					if (props.label_for.is_empty()) Engine.attr("data-label-for", "") else Engine.attr("data-label-for", props.label_for),
				],
			},
			body_children,
		)
	}

	## Fluent 2 titled form section (`a11y-role="region"` + `a11y-labelled-by`), with
	## optional subtitle and collapsible header.
	section : FormSectionProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	section = |props, children| {
		title_id = props.title.map(|t| FluentControls.text_field_a11y_id(t, "section-title"))
		has_sub = props.subtitle.map(|s| !s.is_empty())
		pad_y = match props.density {
			Standard => 16.0
			Compact => 10.0
		}
		gap_y = match props.density {
			Standard => 12.0
			Compact => 6.0
		}
		on_hdr_click = match props.on_toggle {
			NoHandler => []
			Handle(h) => [
				Engine.on_click(
					h.from_payload_by(props.expanded, |exp, _| !exp),
				),
			]
		}
		header = Primitive.static_box(
			{
				layout: { dir: Row, align: Center, justify: Between, w: Pct(100.0), layout_margin: Primitive.Edges.{ bottom: 8.0 } },
				extra_attrs: if (props.collapsible) on_hdr_click else [],
			},
			[
				Primitive.static_box(
					{ layout: { dir: Column, gap: 2.0, grow: 1.0 } },
					[
						Primitive.static_text(
							props.title,
							{
								style: { text_style: "subtitle", text_tone: "primary", wrap: Wrap },
								a11y: { role: Role(Heading) },
								extra_attrs: [Engine.attr_s("a11y-id", title_id)],
							},
						),
						Engine.when(
							has_sub,
							|| Primitive.static_text(
								props.subtitle,
								{ style: { text_style: "caption", text_tone: "secondary", wrap: Wrap } },
							),
							|| empty_box({}),
						),
					],
				),
				if props.collapsible {
					Primitive.static_text(
						props.expanded.map(|exp| if (exp) "\u(E70E)" else "\u(E70D)"),
						{
							style: { font_family: "Segoe Fluent Icons", font_size: 12.0, color_token: "@text.secondary", align: Center, wrap: NoWrap },
							a11y: { hidden: Bool.True },
						},
					)
				} else {
					empty_box({})
				},
			],
		)

		body = Engine.when(
			props.expanded,
			|| Primitive.static_box({ layout: { dir: Column, gap: gap_y, w: Pct(100.0) } }, children),
			|| empty_box({}),
		)

		base_layout = FluentControls.control_width_layout(props.width)
		Primitive.static_box(
			{
				layout: { ..base_layout, dir: Column, pad: Primitive.edges_xy(0.0, pad_y) },
				a11y: { role: Role(Region) },
				extra_attrs: [
					Engine.attr("spec-kind", "form-section"),
					Engine.attr_s("a11y-labelled-by", title_id),
				],
			},
			[
				header,
				Primitive.static_box(
					{
						layout: { h: Px(1.0), w: Pct(100.0), layout_margin: Primitive.Edges.{ bottom: 12.0 } },
						paint: { fill_token: "@stroke.divider" },
						a11y: { hidden: Bool.True },
					},
					[],
				),
				body,
			],
		)
	}

	## Group related sibling fields horizontally (e.g. City + State + Postcode)
	## inside an accessible `group` container.
	field_group : FieldGroupProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	field_group = |props, children| {
		base_layout = FluentControls.control_width_layout(props.width)
		Primitive.static_box(
			{
				layout: { ..base_layout, dir: Row, align: Start, gap: props.gap },
				a11y: { role: Role(Group) },
				extra_attrs: [
					Engine.attr("spec-kind", "form-field-group"),
					Engine.attr_presence("a11y-name", props.label.map(|l| if (l.is_empty()) Absent else Present(l))),
				],
			},
			children,
		)
	}

	## Multi-column form grid that arranges children into equal-width rows of `columns`.
	form_grid : FormGridProps, List(Elem(ctx)) -> Elem(ctx)
	form_grid = |props, children| {
		cols = props.columns.max(1).to_u64()
		var $rows = []
		var $idx = 0.U64
		while $idx < children.len() {
			slice = children.sublist({ start: $idx, len: cols })
			var $cells = List.with_capacity(cols)
			for child in slice {
				$cells = $cells.append(
					Primitive.static_box({ layout: { dir: Column, grow: 1.0, shrink: 1.0 } }, [child]),
				)
			}
			# Pad trailing row with invisible spacer boxes so columns align vertically.
			while $cells.len() < cols {
				$cells = $cells.append(
					Primitive.static_box({ layout: { dir: Column, grow: 1.0, shrink: 1.0 }, a11y: { hidden: Bool.True } }, []),
				)
			}
			$rows = $rows.append(
				Primitive.static_box({ layout: { dir: Row, align: Start, gap: props.gap, w: Pct(100.0) } }, $cells),
			)
			$idx = $idx + cols
		}
		base_layout = FluentControls.control_width_layout(props.width)
		Primitive.static_box(
			{
				layout: { ..base_layout, dir: Column, gap: props.row_gap },
				extra_attrs: [Engine.attr("spec-kind", "form-grid")],
			},
			$rows,
		)
	}

	# =========================================================================
	# 2. Validation Pipeline, FormMeta & Dirty-Leave Guards
	# =========================================================================

	## Accumulating applicative validation result (`FormsValidation.Check`).
	Check(a) : FormsValidation.Check(a)

	## One field-keyed validation error with machine-readable code & focus reference.
	FieldError : FormsValidation.FieldError

	## Machine-readable validation error classification.
	ValidationCode : FormsValidation.ValidationCode

	## Per-field interaction tracking (`touched`, `dirty`).
	FieldState : FormsValidation.FieldState

	## When field errors become visible (`OnBlurThenLive`, `OnSubmitThenLive`,
	## `OnDirty`, `Immediate`, plus aliases `OnBlur`, `OnChange`, `OnSubmit`,
	## `Touched`).
	ValidationMode : FormsValidation.ValidationMode

	## Form-level interaction and submit-focus metadata (`fields`,
	## `submit_attempts`, `submitted`, `last_focus_seq`, `focus_target`).
	FormMeta : FormsValidation.FormMeta

	## Props for `Forms.unsaved_changes_dialog`.
	UnsavedChangesDialogProps(ctx) : FormsValidation.UnsavedChangesDialogProps(ctx)

	## Resolve field `Feedback` gated by `FormMeta` (`touched` / `dirty` / `submitted` / `mode`).
	visible_feedback : FormMeta, ValidationMode, Check(a), Str -> Feedback
	visible_feedback = FormsValidation.visible_feedback

	## Zero-visual effect site that scrolls to and focuses the first invalid field
	## whenever `target.seq` advances with a non-empty `reference`.
	focus_first_invalid : Signal(ctx, { seq : U64, reference : Str }) -> Elem(ctx)
	focus_first_invalid = FormsValidation.focus_first_invalid

	## Zero-visual leave guard wiring `Engine.guard_leave` whenever `is_dirty` is true.
	dirty_guard : Signal(ctx, Bool) -> Elem(ctx)
	dirty_guard = FormsValidation.dirty_guard

	## Fluent 2 "Unsaved changes" confirmation dialog for window close and
	## navigation prompts.
	unsaved_changes_dialog : UnsavedChangesDialogProps(ctx) -> Elem(ctx)
	unsaved_changes_dialog = FormsValidation.unsaved_changes_dialog

	## Trim whitespace and fail with `Required` when the result is empty.
	trimmed_non_empty : Str, Str, Str, Str -> Check(Str)
	trimmed_non_empty = FormsValidation.trimmed_non_empty

	## Single-`@` non-whitespace email address check (`local@domain.tld`).
	email_basic : Str, Str, Str, Str -> Check(Str)
	email_basic = FormsValidation.email_basic

	## Unwrap a required `[NoSelection, Selected(a)]` value, failing with `Required` when empty.
	required_selection : Str, Str, Str, [NoSelection, Selected(a)] -> Check(a)
	required_selection = FormsValidation.required_selection

	## Require an `I64` value within inclusive `[min, max]`.
	in_range_i64 : Str, Str, I64, I64, I64 -> Check(I64)
	in_range_i64 = FormsValidation.in_range_i64

	## Require a finite `F64` value within inclusive `[min, max]`.
	in_range_f64 : Str, Str, F64, F64, F64 -> Check(F64)
	in_range_f64 = FormsValidation.in_range_f64

	## Unwrap a required date selection, failing with `Required` when empty.
	required_date : Str, Str, Str, FluentPickers.DateSelection -> Check(FluentPickers.CivilDate)
	required_date = FormsValidation.required_date

	## Require a civil date to be on or after `bound`.
	date_on_or_after : Str, Str, FluentPickers.CivilDate, Str, FluentPickers.CivilDate -> Check(FluentPickers.CivilDate)
	date_on_or_after = FormsValidation.date_on_or_after

	## Require a civil date to be on or before `bound`.
	date_on_or_before : Str, Str, FluentPickers.CivilDate, Str, FluentPickers.CivilDate -> Check(FluentPickers.CivilDate)
	date_on_or_before = FormsValidation.date_on_or_before

	## Require a list to contain at most `max` items.
	max_items : Str, Str, U64, Str, List(a) -> Check(List(a))
	max_items = FormsValidation.max_items

	## Require a list to contain at least `min` items.
	min_items : Str, Str, U64, Str, List(a) -> Check(List(a))
	min_items = FormsValidation.min_items

	## Validate an optional `[None, Some(a)]` value only when `Some`.
	optional : (a -> Check(b)), [None, Some(a)] -> Check([None, Some(b)])
	optional = FormsValidation.optional

	## Run multiple independent checks and accumulate every failure.
	all_checks : List(Check({})) -> Check({})
	all_checks = FormsValidation.all_checks

	# =========================================================================
	# 3. Numeric Input (`number_box`) & Exact Fixed-Point `Decimal`
	# =========================================================================

	## Exact fixed-point decimal (`I128` mantissa + scale `0..=18`).
	Decimal : FormsNumber.Decimal

	## Rounding policy for `Decimal.rescale`.
	RoundingMode : FormsNumber.RoundingMode

	## Static numeric domain (`Int`, `Decimal`, `Float`).
	NumberKind : FormsNumber.NumberKind

	## Typed numeric payload (`IntVal`, `DecVal`, `FloatVal`).
	NumberValue : FormsNumber.NumberValue

	## Optional numeric selection (`NoNumber | Number(NumberValue)`).
	NumberSelection : FormsNumber.NumberSelection

	## Structured parse, arithmetic, or range rejection error.
	NumberParseError : FormsNumber.NumberParseError

	## Locale number formatting/parsing specification (separators, grouping, percent symbol).
	LocaleNumberSpec : FormsNumber.LocaleNumberSpec

	## Display & parsing mode for `Forms.number_box` (`Plain`, `Grouped`, `Currency`, `Percent`, `Unit`).
	NumberFormat : FormsNumber.NumberFormat

	## Stepper button chrome for `Forms.number_box` (`Compact`, `Inline`, `Hidden`).
	SpinButtonPlacement : FormsNumber.SpinButtonPlacement

	## Bounds clamping policy (`Clamp`, `RejectOutOfRange`, `Wrap`).
	ClampPolicy : FormsNumber.ClampPolicy

	## Props for `Forms.number_box`.
	NumberBoxProps(ctx) : FormsNumber.NumberBoxProps(ctx)

	## Fluent 2 `NumberBox` with exact `Decimal` math, locale parsing and
	## formatting, optional arithmetic expression evaluation (`+`, `-`, `*`, `/`,
	## parens), `SpinButton` a11y role, and keyboard (`Up`/`Down`/`PageUp`/`PageDown`)
	## plus focused mouse-wheel stepping.
	number_box : Signal(ctx, NumberSelection), NumberBoxProps(ctx) -> Elem(ctx)
	number_box = FormsNumber.number_box

	## Format a `NumberValue` according to `NumberFormat` and `LocaleNumberSpec`.
	format_number : NumberValue, NumberFormat, LocaleNumberSpec -> Str
	format_number = FormsNumber.format_number

	## Format an optional `NumberSelection` (`""` for `NoNumber`).
	format_number_selection : NumberSelection, NumberFormat, LocaleNumberSpec -> Str
	format_number_selection = FormsNumber.format_number_selection

	## Parse user text into an exact `Decimal` using `LocaleNumberSpec`.
	parse_decimal_str : Str, LocaleNumberSpec -> Try(Decimal, NumberParseError)
	parse_decimal_str = FormsNumber.parse_decimal_str

	## Evaluate a bounded arithmetic expression (`+`, `-`, `*`, `/`, parens) into a `Decimal`.
	eval_expression_decimal : Str, LocaleNumberSpec -> Try(Decimal, NumberParseError)
	eval_expression_decimal = FormsNumber.eval_expression_decimal

	## Parse user text according to `NumberKind`, `NumberFormat`, `LocaleNumberSpec`, and expression flag.
	parse_number : Str, NumberKind, NumberFormat, LocaleNumberSpec, Bool -> Try(NumberValue, NumberParseError)
	parse_number = FormsNumber.parse_number

	## Validation combinator requiring a `Decimal` value.
	required_decimal : Str, Str, Str, NumberSelection -> Check(Decimal)
	required_decimal = FormsNumber.required_decimal

	## Validation combinator checking an inclusive `Decimal` range.
	in_range_dec : Str, Str, Decimal, Decimal, Decimal -> Check(Decimal)
	in_range_dec = FormsNumber.in_range_dec

	# =========================================================================
	# 4. Searchable Choice, AutoSuggest & Multi-Select Tags
	# =========================================================================

	## One selectable option for `auto_suggest_box`, `searchable_combo_box`, and `tag_picker`.
	LookupOption(k) : FormsChoice.LookupOption(k)

	## Local filter strategy (`Contains`, `StartsWith`, `Fuzzy`, `Custom`).
	LocalFilter(k) : FormsChoice.LocalFilter(k)

	## Synchronous local suggestion source.
	LocalSource(ctx, k) : FormsChoice.LocalSource(ctx, k)

	## Debounced async suggestion source via `Engine.watch_latest`.
	AsyncSource(k) : FormsChoice.AsyncSource(k)

	## Local or async lookup source.
	SuggestionSource(ctx, k) : FormsChoice.SuggestionSource(ctx, k)

	## Submission payload for `auto_suggest_box`.
	QuerySubmission(k) : FormsChoice.QuerySubmission(k)

	## Selected key for `searchable_combo_box`.
	ComboSelection(k) : FormsChoice.ComboSelection(k)

	## Selected token chip for `tag_picker`.
	TagItem(k) : FormsChoice.TagItem(k)

	## Backspace chip deletion policy for `tag_picker`.
	BackspaceTagMode : FormsChoice.BackspaceTagMode

	## Props for `Forms.auto_suggest_box`.
	AutoSuggestBoxProps(ctx, k) : FormsChoice.AutoSuggestBoxProps(ctx, k)

	## Props for `Forms.searchable_combo_box`.
	SearchableComboBoxProps(ctx, k) : FormsChoice.SearchableComboBoxProps(ctx, k)

	## Props for `Forms.tag_picker`.
	TagPickerProps(ctx, k) : FormsChoice.TagPickerProps(ctx, k)

	## Fluent 2 `AutoSuggestBox` with local fuzzy/prefix/substring filtering or
	## debounced async lookup via `Engine.watch_latest`, plus `Up`/`Down`/`Enter`/`Escape`
	## keyboard navigation.
	auto_suggest_box : AutoSuggestBoxProps(ctx, k) -> Elem(ctx)
	auto_suggest_box = FormsChoice.auto_suggest_box

	## Fluent 2 searchable single-select `ComboBox` supporting local or async
	## lookup, option subtitles and group headers, `Alt+Down`/`F4` toggle, and
	## revert on `Escape` or blur.
	searchable_combo_box : SearchableComboBoxProps(ctx, k) -> Elem(ctx)
		where [k.is_eq : k, k -> Bool]
	searchable_combo_box = FormsChoice.searchable_combo_box

	## Fluent 2 multi-select `TagPicker` with inline dismissible chips, `Backspace`
	## chip removal, delimiter paste splitting, and optional freeform creation.
	tag_picker : TagPickerProps(ctx, k) -> Elem(ctx)
		where [k.is_eq : k, k -> Bool]
	tag_picker = FormsChoice.tag_picker

	## Case-insensitive ASCII fuzzy matcher returning `Score(U64)` ranked
	## exact (`1000`) > prefix (`800`) > word boundary (`600`) > substring (`400`)
	## > subsequence (`100+`), or `NoMatch`.
	fuzzy_score : Str, Str -> [NoMatch, Score(U64)]
	fuzzy_score = FormsChoice.fuzzy_score

	## Filter and rank a local list of `LookupOption(k)` using `filter`, capped
	## at `max_results`.
	filter_options : Str, List(LookupOption(k)), LocalFilter(k), U64 -> List(LookupOption(k))
	filter_options = FormsChoice.filter_options

	## Split a typed or pasted string on any configured delimiter plus `\r\n` and `\n`.
	split_tokens : Str, List(Str) -> List(Str)
	split_tokens = FormsChoice.split_tokens

	## Resolve delimited tokens against `options` (and optional freeform creator),
	## deduplicating against `current` and enforcing `max_tags`.
	resolve_pasted_tags : Str, List(Str), List(TagItem(k)), List(LookupOption(k)), [Restricted, AllowFreeform(Str -> Try(TagItem(k), Str))], [Unlimited, Max(U32)] -> { next : List(TagItem(k)), added : U64, skipped : U64 }
		where [k.is_eq : k, k -> Bool]
	resolve_pasted_tags = FormsChoice.resolve_pasted_tags

	# =========================================================================
	# 5. Date Range & Combined Date-Time Pickers
	# =========================================================================

	## Inclusive Gregorian date range (`start <= end`).
	DateRange : FormsDateRange.DateRange

	## Optional date range selection (`NoRange | Range(DateRange)`).
	DateRangeSelection : FormsDateRange.DateRangeSelection

	## Built-in and custom date-range presets.
	DateRangePreset : FormsDateRange.DateRangePreset

	## Single-month, dual-month, or responsive calendar layout.
	DateRangeCalendarLayout : FormsDateRange.DateRangeCalendarLayout

	## Combined Gregorian civil date and local clock time.
	CivilDateTime : FormsDateRange.CivilDateTime

	## Optional combined date-time selection (`NoDateTime | DateTime(CivilDateTime)`).
	DateTimeSelection : FormsDateRange.DateTimeSelection

	## Props for `Forms.date_range_picker`.
	DateRangePickerProps(ctx) : FormsDateRange.DateRangePickerProps(ctx)

	## Props for `Forms.date_time_picker`.
	DateTimePickerProps(ctx) : FormsDateRange.DateTimePickerProps(ctx)

	## Fluent 2 `DateRangePicker` with a preset rail, single- or dual-month
	## calendar, hover range preview, blackout dates, and `Clear`/`Apply` actions.
	date_range_picker : DateRangePickerProps(ctx) -> Elem(ctx)
	date_range_picker = FormsDateRange.date_range_picker

	## Combined Fluent 2 `DateTimePicker` (`YYYY-MM-DD HH:MM` or `HH:MM:SS`) with
	## a unified calendar and time flyout and `Now`/`Clear`/`Apply` actions.
	date_time_picker : DateTimePickerProps(ctx) -> Elem(ctx)
	date_time_picker = FormsDateRange.date_time_picker

	## Resolve a `DateRangePreset` relative to `today`.
	resolve_preset : DateRangePreset, FluentPickers.CivilDate -> DateRange
	resolve_preset = FormsDateRange.resolve_preset

	## Display label for a `DateRangePreset`.
	preset_label : DateRangePreset -> Str
	preset_label = FormsDateRange.preset_label

	## Parse `"YYYY-MM-DD – YYYY-MM-DD"` (accepting `–`, ` - `, `..`, or ` to `).
	parse_date_range : Str -> Try(DateRange, [Empty, BadFormat, InvalidDate])
	parse_date_range = FormsDateRange.parse_date_range

	## Parse `"YYYY-MM-DD HH:MM"`, `"YYYY-MM-DD HH:MM:SS"`, or ISO `"YYYY-MM-DDTHH:MM(:SS)"`.
	parse_date_time : Str -> Try(CivilDateTime, [Empty, BadFormat, InvalidDate, InvalidTime])
	parse_date_time = FormsDateRange.parse_date_time

	## Validation combinator requiring a `Range(DateRange)` inside `DateRangeSelection`.
	required_date_range : Str, Str, Str, DateRangeSelection -> Check(DateRange)
	required_date_range = FormsDateRange.required_date_range

	# =========================================================================
	# 6. Masked Input (`masked_text_field`)
	# =========================================================================

	## One slot in a compiled input mask (`Digit`, `Letter`, `UpperLetter`, `LowerLetter`, `AlphaNum`, `HexDigit`, `Any`, `Literal`).
	MaskSlot : FormsMask.MaskSlot

	## Compiled input mask pattern with placeholder prompt character.
	MaskPattern : FormsMask.MaskPattern

	## Error returned by `compile_mask`.
	MaskError : FormsMask.MaskError

	## Edit reconciliation result (`raw`, `display`, `caret`, `complete`).
	MaskResult : FormsMask.MaskResult

	## Props for `Forms.masked_text_field`.
	MaskedTextFieldProps(ctx) : FormsMask.MaskedTextFieldProps(ctx)

	## Fluent 2 pattern-masked text field with caret-preserving mid-string edits,
	## literal-skipping `Backspace`, and formatted or unformatted paste.
	masked_text_field : Signal(ctx, Str), MaskedTextFieldProps(ctx) -> Elem(ctx)
	masked_text_field = FormsMask.masked_text_field

	## Compile a mask pattern string using `"_"` as the prompt character (`#` digit,
	## `A` letter, `U` uppercase, `L` lowercase, `*` alphanumeric, `H` hex, `?` any,
	## `\` literal escape).
	compile_mask : Str -> Try(MaskPattern, MaskError)
	compile_mask = FormsMask.compile_mask

	## Compile a mask pattern string with a custom placeholder prompt character.
	compile_mask_with_prompt : Str, Str -> Try(MaskPattern, MaskError)
	compile_mask_with_prompt = FormsMask.compile_mask_with_prompt

	## Apply `pattern` to raw or already-formatted text (for initial values or paste).
	apply_mask : MaskPattern, Str, Bool -> MaskResult
	apply_mask = FormsMask.apply_mask

	## Reconcile a user edit against `pattern`, skipping typed literals, deleting
	## the preceding filled slot on `Backspace` after a literal, and returning the
	## next Unicode-scalar caret position.
	reconcile_mask_edit : MaskPattern, Str, U64, Str, Bool -> MaskResult
	reconcile_mask_edit = FormsMask.reconcile_mask_edit

	## Validation combinator requiring every editable slot of `pattern` to be filled.
	matches_mask : Str, Str, MaskPattern, Str, Str -> Check(Str)
	matches_mask = FormsMask.matches_mask

	## Mask preset for a US phone number: `"(###) ###-####"`.
	mask_us_phone : MaskPattern
	mask_us_phone = FormsMask.mask_us_phone

	## Mask preset for an Australian mobile number: `"#### ### ###"`.
	mask_au_mobile : MaskPattern
	mask_au_mobile = FormsMask.mask_au_mobile

	## Mask preset for a US ZIP+4 postal code: `"#####-####"`.
	mask_us_postal : MaskPattern
	mask_us_postal = FormsMask.mask_us_postal

	## Mask preset for an ISO 8601 calendar date: `"####-##-##"`.
	mask_iso_date : MaskPattern
	mask_iso_date = FormsMask.mask_iso_date

	## Mask preset for an alphanumeric SKU: `"UUU-####-**"`.
	mask_sku : MaskPattern
	mask_sku = FormsMask.mask_sku

	## Mask preset for a UK IBAN: `"UU## UUUU #### #### #### ##"`.
	mask_iban_gb : MaskPattern
	mask_iban_gb = FormsMask.mask_iban_gb

	## Mask preset for a 16-digit payment card: `"#### #### #### ####"`.
	mask_card_number : MaskPattern
	mask_card_number = FormsMask.mask_card_number

	## Mask preset for an IEEE MAC address: `"HH:HH:HH:HH:HH:HH"`.
	mask_mac_address : MaskPattern
	mask_mac_address = FormsMask.mask_mac_address

	# =========================================================================
	# 7. Enhanced Text Field & High-Precision Sliders
	# =========================================================================

	## Leading or trailing adornment inside `Forms.text_field`.
	TextAdornment(ctx) : FluentControls.TextAdornment(ctx)

	## Password reveal affordance (`Never`, `ToggleReveal`, `HoldToReveal`).
	PasswordRevealMode : FluentControls.PasswordRevealMode

	## Inclusive 64-bit integer range (`min`, `max`).
	RangeI64 : FluentControls.RangeI64

	## Inclusive floating-point range (`min`, `max`).
	RangeF64 : FluentControls.RangeF64

	## Tick mark placement along a slider track.
	TickPlacement : FluentControls.TickPlacement

	## Optional paired `number_box` min/max inputs attached to a range slider.
	PairedInputsMode : [NoPairedInputs, ShowPairedInputs(LocaleNumberSpec)]

	## Props for `Forms.text_field`.
	TextFieldProps(ctx) : FluentControls.TextFieldProps(ctx)

	## Props for `Forms.range_slider_i64`.
	RangeSliderI64Props(ctx) : FluentControls.HostedRangeSliderI64Props(ctx)

	## Props for `Forms.range_slider_f64`.
	RangeSliderF64Props(ctx) : FluentControls.HostedRangeSliderF64Props(ctx)

	## Props for `Forms.slider_i64`.
	SliderI64Props(ctx) : FluentControls.HostedSliderI64Props(ctx)

	## Props for `Forms.slider_f64`.
	SliderF64Props(ctx) : FluentControls.HostedSliderF64Props(ctx)

	## Props for `Forms.paired_range_slider_f64` (slider + synchronized min/max `number_box`es).
	PairedRangeSliderF64Props(ctx) := {
		label : Signal(ctx, Str),
		value : Signal(ctx, RangeF64),
		min : F64,
		max : F64,
		step : F64 ?? 1.0,
		precision : U8 ?? 2,
		format : NumberFormat ?? Plain,
		locale : LocaleNumberSpec ?? FormsNumber.LocaleNumberSpec.en_us,
		ticks : TickPlacement ?? NoTicks,
		tick_frequency : F64 ?? 0.0,
		show_value_tooltip : Bool ?? Bool.True,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		width : FluentControls.SizeSpec ?? Fill,
		on_change : HandlerOf(ctx, RangeF64),
		on_change_committed : [Ignore, Handle(HandlerOf(ctx, RangeF64))] ?? Ignore,
	}

	## Enhanced Fluent 2 text input with leading/trailing adornments, password reveal,
	## clear button, character counter (`max_length`), `on_blur`, `on_commit`, and 4-tone feedback.
	text_field : Signal(ctx, Str), TextFieldProps(ctx) -> Elem(ctx)
	text_field = FluentControls.hosted_text_field

	## Full-precision `I64` dual-thumb range slider with commit-on-release,
	## `Escape` cancel, thumb tooltips, and optional tick marks.
	range_slider_i64 : Signal(ctx, RangeI64), RangeSliderI64Props(ctx) -> Elem(ctx)
	range_slider_i64 = FluentControls.hosted_range_slider

	## Full-precision `F64` dual-thumb range slider with commit-on-release,
	## `Escape` cancel, thumb tooltips, and optional tick marks.
	range_slider_f64 : Signal(ctx, RangeF64), RangeSliderF64Props(ctx) -> Elem(ctx)
	range_slider_f64 = FluentControls.hosted_range_slider_f64

	## Full-precision `I64` single-thumb slider with commit-on-release, tooltips, and ticks.
	slider_i64 : Signal(ctx, I64), SliderI64Props(ctx) -> Elem(ctx)
	slider_i64 = FluentControls.hosted_slider_i64

	## Full-precision `F64` single-thumb slider with commit-on-release, tooltips, and ticks.
	slider_f64 : Signal(ctx, F64), SliderF64Props(ctx) -> Elem(ctx)
	slider_f64 = FluentControls.hosted_slider_f64

	## Dual-thumb `F64` range slider paired with synchronized `Min` / `Max` `number_box` inputs.
	paired_range_slider_f64 : PairedRangeSliderF64Props(ctx) -> Elem(ctx)
	paired_range_slider_f64 = |props| {
		min_val = props.value.map(|r| Number(FloatVal(r.low)))
		max_val = props.value.map(|r| Number(FloatVal(r.high)))
		on_min_change = props.on_change.from_payload_by(
			props.value,
			|cur, nv| match nv {
				Number(FloatVal(v)) => FluentControls.RangeF64.{ low: v.max(props.min).min(cur.high), high: cur.high }
				Number(DecVal(d)) => FluentControls.RangeF64.{ low: d.to_f64().max(props.min).min(cur.high), high: cur.high }
				Number(IntVal(i)) => FluentControls.RangeF64.{ low: i.to_f64().max(props.min).min(cur.high), high: cur.high }
				NoNumber => cur
			},
		)
		on_max_change = props.on_change.from_payload_by(
			props.value,
			|cur, nv| match nv {
				Number(FloatVal(v)) => FluentControls.RangeF64.{ low: cur.low, high: v.min(props.max).max(cur.low) }
				Number(DecVal(d)) => FluentControls.RangeF64.{ low: cur.low, high: d.to_f64().min(props.max).max(cur.low) }
				Number(IntVal(i)) => FluentControls.RangeF64.{ low: cur.low, high: i.to_f64().min(props.max).max(cur.low) }
				NoNumber => cur
			},
		)
		base_layout = FluentControls.control_width_layout(props.width)
		Primitive.static_box(
			{
				layout: { ..base_layout, dir: Column, gap: 8.0 },
				extra_attrs: [Engine.attr("spec-kind", "paired-range-slider")],
			},
			[
				FluentControls.hosted_range_slider_f64(
					props.value,
					{
						label: props.label,
						range: { min: props.min, max: props.max },
						step: props.step,
						precision: props.precision,
						ticks: props.ticks,
						tick_frequency: props.tick_frequency,
						show_value_tooltip: props.show_value_tooltip,
						enabled: props.enabled,
						on_change: props.on_change,
						on_change_committed: props.on_change_committed,
					},
				),
				Primitive.static_box(
					{ layout: { dir: Row, align: Start, gap: 8.0, w: Pct(100.0) } },
					[
						FormsNumber.number_box(
							min_val,
							{
								label: Engine.const("Min"),
								label_visibility: AccessibleOnly,
								kind: Float({ max_fraction_digits: props.precision }),
								min: Engine.const(Number(FloatVal(props.min))),
								max: Engine.const(Number(FloatVal(props.max))),
								small_change: FloatVal(props.step),
								format: props.format,
								locale: Engine.const(props.locale),
								spin_buttons: Hidden,
								enabled: props.enabled,
								width: Fill,
								on_change: on_min_change,
							},
						),
						FormsNumber.number_box(
							max_val,
							{
								label: Engine.const("Max"),
								label_visibility: AccessibleOnly,
								kind: Float({ max_fraction_digits: props.precision }),
								min: Engine.const(Number(FloatVal(props.min))),
								max: Engine.const(Number(FloatVal(props.max))),
								small_change: FloatVal(props.step),
								format: props.format,
								locale: Engine.const(props.locale),
								spin_buttons: Hidden,
								enabled: props.enabled,
								width: Fill,
								on_change: on_max_change,
							},
						),
					],
				),
			],
		)
	}

	# =========================================================================
	# 8. Undo/Redo History & Multi-Step Wizards
	# =========================================================================

	## Configuration for `UndoStack.with_config`.
	UndoConfig : FormsHistory.UndoConfig

	## Opaque bounded undo/redo stack with edit coalescing and `saved_revision` dirty tracking.
	UndoStack(s) : FormsHistory.UndoStack(s)

	## Shortcut action emitted by `Forms.undo_accelerators`.
	UndoAction : FormsHistory.UndoAction

	## Props for `Forms.undo_accelerators`.
	UndoAcceleratorsProps(ctx) : FormsHistory.UndoAcceleratorsProps(ctx)

	## Step status for `Forms.wizard` and `Forms.stepper`.
	StepStatus : FormsHistory.StepStatus

	## Step navigation policy (`Linear`, `FreeJumpVisited`, `FreeJumpAll`).
	WizardNavigation : FormsHistory.WizardNavigation

	## One step definition for `Forms.wizard`.
	WizardStep(ctx) : FormsHistory.WizardStep(ctx)

	## Header item for standalone `Forms.stepper`.
	StepperItem : FormsHistory.StepperItem

	## Props for `Forms.wizard`.
	WizardProps(ctx) : FormsHistory.WizardProps(ctx)

	## Props for `Forms.stepper`.
	StepperProps(ctx) : FormsHistory.StepperProps(ctx)

	## Document shortcut listener for `Ctrl+Z`, `Ctrl+Y`, and `Ctrl+Shift+Z`.
	undo_accelerators : UndoAcceleratorsProps(ctx) -> Elem(ctx)
		where [ctx.outside_rows : () -> Engine.OutsideRows(ctx)]
	undo_accelerators = FormsHistory.undo_accelerators

	## Fluent 2 multi-step `Wizard` with a numbered progress header,
	## `a11y-pos-in-set`/`a11y-set-size` semantics, and a validation-gated footer.
	wizard : WizardProps(ctx) -> Elem(ctx)
	wizard = FormsHistory.wizard

	## Standalone Fluent 2 horizontal `Stepper` progress indicator.
	stepper : StepperProps(ctx) -> Elem(ctx)
	stepper = FormsHistory.stepper

	## True when jumping from `active_idx` to `target_idx` is allowed by
	## `navigation` and `target_status`.
	can_jump_to_step : WizardNavigation, U64, U64, StepStatus -> Bool
	can_jump_to_step = FormsHistory.can_jump_to_step

	## Compute the next step transition (`Advance`, `Finish`, or `Blocked`) from
	## `active_idx`, `step_count`, and `can_advance`.
	wizard_next_step : U64, U64, Bool -> [Advance(U64), Finish, Blocked(U64)]
	wizard_next_step = FormsHistory.wizard_next_step

	## Compute the previous step index, clamped at `0`.
	wizard_prev_step : U64 -> U64
	wizard_prev_step = FormsHistory.wizard_prev_step
}

# --- Private Helpers ---

empty_box : {} -> Elem(ctx)
empty_box = |{}| Primitive.static_box({ layout: { w: Px(0.0), h: Px(0.0) } }, [])

# --- Unit tests ---

## `Forms.Check` record-builder pipeline accumulates all field errors cleanly through the public facade.
expect {
	check = {
		name: Forms.Check.required("name", "ref-name", "Name is required", ""),
		email: Forms.Check.email("email", "ref-email", "Enter a valid email", "bad-email"),
		port: Forms.Check.port("port", "ref-port", "Invalid port", "70000"),
	}.Forms.Check
	errs = check.errors()
	meta = Forms.FormMeta.empty({}).record_submit_failure(errs, ["name", "email", "port"])
	fb = Forms.visible_feedback(meta, OnBlurThenLive, check, "email")
	target = meta.focus_target_state()

	!check.is_valid()
		and errs.len() == 3
		and fb == Invalid("Enter a valid email")
		and target.reference == "ref-name"
		and target.seq == 1
}

## `Forms.field`, `Forms.section`, `Forms.field_group`, `Forms.form_grid`, `Forms.text_field`,
## and `Forms.paired_range_slider_f64` mount cleanly with unified 4-tone `Feedback`.
expect {
	bytes = Engine.mounts(
		Engine.program(
			|| Engine.state(
				{
					name: "Ada",
					price: FluentControls.RangeF64.{ low: 10.0, high: 50.0 },
					expanded: Bool.True,
				},
				|local| Forms.section(
					{
						title: Engine.const("Customer profile"),
						subtitle: Engine.const("Primary billing contact"),
						collapsible: Bool.True,
						expanded: local.signal().map(|s| s.expanded),
						on_toggle: Handle(local.set_value(|s, expanded| { ..s, expanded })),
					},
					[
						Forms.form_grid(
							{ columns: 2 },
							[
								Forms.field(
									{
										label: Engine.const("Full name"),
										label_placement: Left(120),
										label_align: End,
										required: Bool.True,
										description: Engine.const("Appears on invoices"),
										help: Engine.const("Legal name as registered"),
										feedback: Engine.const(Success("Verified")),
									},
									Forms.text_field(
										local.signal().map(|s| s.name),
										{
											label: Engine.const("Full name"),
											label_visibility: AccessibleOnly,
											clearable: Bool.True,
											max_length: MaxChars(80),
											show_counter: Bool.True,
											on_input: local.set_value(|s, name| { ..s, name }),
										},
									),
								),
								Forms.field_group(
									{ label: Engine.const("Budget range") },
									[
										Forms.paired_range_slider_f64({
											label: Engine.const("Price"),
											value: local.signal().map(|s| s.price),
											min: 0.0,
											max: 100.0,
											step: 2.5,
											ticks: BottomRight,
											tick_frequency: 25.0,
											on_change: local.set_value(|s, price| { ..s, price }),
										}),
									],
								),
							],
						),
					],
				),
			),
		),
	)
	bytes > 0
}

## Standalone `Forms.field` mounts cleanly across `Top`, `Left`, and `AccessibleOnly` placements and densities.
expect {
	bytes = Engine.mounts(
		Engine.program(
			|| Primitive.static_box(
				{ layout: { dir: Column, gap: 8.0 } },
				[
					Forms.field(
						{ label: Engine.const("Top field"), label_placement: Top, density: Standard },
						Primitive.static_text_literal("Control", {}),
					),
					Forms.field(
						{ label: Engine.const("Left field"), label_placement: Left(100), density: Compact },
						Primitive.static_text_literal("Control", {}),
					),
					Forms.field(
						{ label: Engine.const("Hidden label"), label_placement: AccessibleOnly, density: Standard },
						Primitive.static_text_literal("Control", {}),
					),
				],
			),
		),
	)
	bytes > 0
}
