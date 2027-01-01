import engine.EngineHost
import FluentLayout
import FluentTokens
import Geometry
import IconInternal
import Look
import Primitive
import Program
import Signals exposing [Attr, Elem, Handler, HandlerOf, Signal]
import SystemFacts

## Pure-Roc Fluent 2 controls composed from `Primitive` and `FluentTokens`,
## decoupled from `Ui` to avoid circular imports.
FluentControls := [].{

	## Visual emphasis for push buttons.
	ButtonEmphasis : IconInternal.ButtonEmphasis

	## Semantic tone for badges and progress indicators.
	SemanticTone : [Primary, Secondary, Accent, Positive, Warning, Critical]

	## Severity level of an inline notification banner.
	InfoBarSeverity : [Informational, Positive, Warning, Critical]

	## Presentation progress for work with optional measurable counts.
	Progress : [Idle, Indeterminate, Determinate({ completed : U64, total : U64 })]

	## Inclusive 32-bit integer bounds for legacy `FluentControls.range_slider`.
	RangeValue : { low : I32, high : I32 }

	## Inclusive 64-bit integer bounds for full-precision range sliders.
	RangeI64 := { low : I64, high : I64 }.{
		is_eq : _
	}

	## Inclusive 64-bit floating-point bounds for full-precision range sliders.
	RangeF64 := { low : F64, high : F64 }.{
		is_eq : _
	}

	## Tick mark placement along a slider or range slider track.
	TickPlacement : [NoTicks, TopLeft, BottomRight, Outside, Inline]

	## Normalized 64-bit integer range-slider domain (`min <= max`, `step >= 1`).
	RangeDomainI64 : { min : I64, max : I64, step : I64, large_step : I64 }

	## Normalized floating-point range-slider domain (`min <= max`, `step > 0.0`).
	RangeDomainF64 : { min : F64, max : F64, step : F64, large_step : F64, precision : U8 }

	## Leading or trailing adornment inside a single-line text field.
	TextAdornment(ctx) : [
		NoAdornment,
		TextAffix(Str),
		GlyphAffix(IconInternal.Glyph),
		ActionButton(
			{
				glyph : IconInternal.Glyph,
				label : Str,
				on_press : HandlerOf(ctx, Signals.Click),
			},
		),
		Custom(Elem(ctx)),
	]

	## How a password field reveals its characters.
	PasswordRevealMode : [Never, ToggleReveal, HoldToReveal]

	## Four semantic validation feedback tones plus the neutral cleared state.
	Feedback : [Clear, Info(Str), Warning(Str), Invalid(Str), Success(Str)]

	## Active handle of a dual-thumb range slider.
	SliderThumb : [LowThumb, HighThumb]

	## Normalized slider domain guaranteed to satisfy `min <= max` and `step >= 1`.
	SliderDomain : { min : I32, max : I32, step : I32 }

	## Tri-state check value for `FluentControls.aggregate_checkbox`.
	CheckState : [Unchecked, Checked, Mixed]

	## Orientation of a hairline divider.
	DividerOrientation : [Horizontal, Vertical]

	## Row-counted, fixed-DIP, or available-height-filling sizing for multiline editors.
	ControlHeight : [AutoRows, Fixed(U32), Fill]

	## Natural, fixed-DIP, or available-space-filling horizontal sizing for controls.
	SizeSpec : [Natural, Fixed(U32), Fill]

	## Editability mode for `FluentControls.text_area`.
	TextAreaMode(ctx) : [ReadOnly, Editable(HandlerOf(ctx, Str))]

	## Semantic syntax-highlighting token categories for `code_area`.
	CodeToken : Look.CodeToken

	## UTF-8 byte range inside editor text assigned a semantic [CodeToken].
	CodeSpan : Look.CodeSpan

	## Accessibility description for `FluentControls.icon`.
	IconDescription(ctx) : [Decorative, Described({ label : Signal(ctx, Str), details : Signal(ctx, Str) })]

	## One radio option for `FluentControls.radio_group`.
	RadioItem(ctx) : {
		key : Str,
		label : Signal(ctx, Str),
		enabled : Signal(ctx, Bool),
	}

	## Visibility of a control's header label (`Visible` or `AccessibleOnly`).
	LabelVisibility : [Visible, AccessibleOnly]

	## Visual style for a Fluent tab strip (`Underline`, `Segmented`, or `Document`).
	TabStyle : [Underline, Segmented, Document]

	## Optional pill badge shown beside a tab's label.
	TabBadge : [NoBadge, Badge(Str)]

	## One tab item for `FluentControls.tab_strip` and `FluentControls.hosted_tabs_strip`.
	TabItem(ctx) := {
		key : Str,
		label : Signal(ctx, Str),
		badge : Signal(ctx, TabBadge) ?? Signals.const(NoBadge),
		icon : Signal(ctx, IconInternal.CommandIcon) ?? Signals.const(NoIcon),
		closable : Bool ?? Bool.False,
		on_close : [NotClosable, OnClose(HandlerOf(ctx, {}))] ?? NotClosable,
		dirty : Signal(ctx, Bool) ?? Signals.const(Bool.False),
	}

	## One command button inside `FluentControls.toolbar`.
	ToolbarButtonItem(ctx) : {
		key : Str,
		title : Signal(ctx, Str),
		on_press : HandlerOf(ctx, Signals.Click),
		enabled : Signal(ctx, Bool),
		icon : Signal(ctx, IconInternal.CommandIcon),
		tooltip : Signal(ctx, Str),
	}

	## One item inside `FluentControls.toolbar`.
	ToolbarItem(ctx) : [ToolbarCommand(ToolbarButtonItem(ctx)), ToolbarSeparator]

	## Selected option key for `list_box` and `combo_box`.
	Selection : [NoSelection, Selected(Str)]

	## Resolved visual state for interactive controls.
	ControlVisualState : [Rest, Hover, Pressed, Disabled]

	## Optional action button inside an InfoBar.
	InfoBarAction(ctx) : [NoAction, Action({ label : Signal(ctx, Str), on_press : HandlerOf(ctx, Signals.Click) })]

	## Props for `FluentControls.button`.
	ButtonProps(ctx) := {
		on_press : HandlerOf(ctx, Signals.Click),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		enter_action : [Standard, WindowDefault] ?? Standard,
		icon : Signal(ctx, IconInternal.CommandIcon) ?? Signals.const(NoIcon),
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
		on_system_facts : [NoHandler, Handle(Handler(ctx))] ?? NoHandler,
	}

	## Props for `FluentControls.copy_button`.
	CopyButtonProps(ctx) := {
		text : Signal(ctx, Str),
		shortcut : [NoShortcut, CtrlShiftC] ?? NoShortcut,
		on_result : Handler(ctx),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		icon : Signal(ctx, IconInternal.CommandIcon) ?? Signals.const(NoIcon),
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
		on_system_facts : [NoHandler, Handle(Handler(ctx))] ?? NoHandler,
	}

	## Props for `FluentControls.hosted_copy_html_button`.
	CopyHtmlButtonProps(ctx) := {
		html : Signal(ctx, Str),
		text : Signal(ctx, Str),
		on_result : Handler(ctx),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		icon : Signal(ctx, IconInternal.CommandIcon) ?? Signals.const(NoIcon),
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
	}

	## Props for `FluentControls.hosted_host_button` (host-handled action buttons
	## such as native file and folder pickers).
	HostButtonProps(ctx) := {
		spec_kind : Str,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		icon : Signal(ctx, IconInternal.CommandIcon) ?? Signals.const(NoIcon),
		emphasis : ButtonEmphasis ?? Standard,
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Props for `FluentControls.link`.
	LinkProps(ctx) := {
		on_press : HandlerOf(ctx, Signals.Click),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
		on_system_facts : [NoHandler, Handle(Handler(ctx))] ?? NoHandler,
	}

	## Props for `FluentControls.badge`.
	BadgeProps(ctx) := {
		tone : Signal(ctx, SemanticTone) ?? Signals.const(Accent),
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Props for `FluentControls.info_bar`.
	InfoBarProps(ctx) := {
		severity : Signal(ctx, InfoBarSeverity) ?? Signals.const(Informational),
		title : Signal(ctx, Str),
		message : Signal(ctx, Str) ?? Signals.const(""),
		dismiss : [NonDismissible, Dismissible(HandlerOf(ctx, {}))] ?? NonDismissible,
		action : InfoBarAction(ctx) ?? NoAction,
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Props for `FluentControls.expander_header` and `FluentControls.expander`.
	ExpanderProps(ctx) := {
		title : Signal(ctx, Str),
		subtitle : Signal(ctx, Str) ?? Signals.const(""),
		expanded : Signal(ctx, Bool),
		on_toggle : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		on_system_facts : [NoHandler, Handle(Handler(ctx))] ?? NoHandler,
	}

	## Props for `FluentControls.progress`.
	ProgressBarProps(ctx) := {
		label : Signal(ctx, Str),
		height : U32 ?? 16,
		tone : Signal(ctx, SemanticTone) ?? Signals.const(Accent),
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Props for `FluentControls.progress_ring`.
	ProgressRingProps(ctx) := {
		label : Signal(ctx, Str),
		size : U32 ?? 32,
		tone : Signal(ctx, SemanticTone) ?? Signals.const(Accent),
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Props for `FluentControls.range_slider` (legacy tokens-based view).
	RangeSliderProps(ctx) := {
		reference : Str ?? "",
		label : Signal(ctx, Str) ?? Signals.const(""),
		range : { min : I32, max : I32 } ?? { min: 0, max: 100 },
		step : I32 ?? 1,
		bins : Signal(ctx, List(U32)) ?? Signals.const([]),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		on_change : HandlerOf(ctx, RangeValue),
		on_system_facts : [NoHandler, Handle(Handler(ctx))] ?? NoHandler,
	}

	## Props for `FluentControls.hosted_range_slider` (`I64` full-precision domain).
	HostedRangeSliderI64Props(ctx) := {
		reference : Str ?? "",
		label : Signal(ctx, Str) ?? Signals.const(""),
		range : { min : I64, max : I64 } ?? { min: 0, max: 100 },
		step : I64 ?? 1,
		large_step : [AutoTenPercent, LargeStep(I64)] ?? AutoTenPercent,
		bins : Signal(ctx, List(U32)) ?? Signals.const([]),
		ticks : TickPlacement ?? NoTicks,
		tick_frequency : I64 ?? 0,
		show_value_tooltip : Bool ?? Bool.False,
		format_value : (I64 -> Str) ?? |v| v.to_str(),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		on_change : HandlerOf(ctx, RangeI64),
		on_change_committed : [Ignore, Handle(HandlerOf(ctx, RangeI64))] ?? Ignore,
	}

	## Props for `FluentControls.hosted_range_slider_f64` (`F64` full-precision domain).
	HostedRangeSliderF64Props(ctx) := {
		reference : Str ?? "",
		label : Signal(ctx, Str) ?? Signals.const(""),
		range : { min : F64, max : F64 } ?? { min: 0.0, max: 100.0 },
		step : F64 ?? 1.0,
		precision : U8 ?? 2,
		large_step : [AutoTenPercent, LargeStep(F64)] ?? AutoTenPercent,
		bins : Signal(ctx, List(U32)) ?? Signals.const([]),
		ticks : TickPlacement ?? NoTicks,
		tick_frequency : F64 ?? 0.0,
		show_value_tooltip : Bool ?? Bool.False,
		format_value : (F64 -> Str) ?? |v| FluentControls.format_fixed_f64(v, 2),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		on_change : HandlerOf(ctx, RangeF64),
		on_change_committed : [Ignore, Handle(HandlerOf(ctx, RangeF64))] ?? Ignore,
	}

	## Props for `FluentControls.hosted_slider_i64`.
	HostedSliderI64Props(ctx) := {
		label : Signal(ctx, Str),
		on_change : HandlerOf(ctx, I64),
		on_change_committed : [Ignore, Handle(HandlerOf(ctx, I64))] ?? Ignore,
		range : { min : I64, max : I64 } ?? { min: 0, max: 100 },
		step : I64 ?? 1,
		large_step : [AutoTenPercent, LargeStep(I64)] ?? AutoTenPercent,
		ticks : TickPlacement ?? NoTicks,
		tick_frequency : I64 ?? 0,
		show_value_tooltip : Bool ?? Bool.True,
		format_value : (I64 -> Str) ?? |v| v.to_str(),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		reference : Str ?? "",
	}

	## Props for `FluentControls.hosted_slider_f64`.
	HostedSliderF64Props(ctx) := {
		label : Signal(ctx, Str),
		on_change : HandlerOf(ctx, F64),
		on_change_committed : [Ignore, Handle(HandlerOf(ctx, F64))] ?? Ignore,
		range : { min : F64, max : F64 } ?? { min: 0.0, max: 100.0 },
		step : F64 ?? 1.0,
		precision : U8 ?? 2,
		large_step : [AutoTenPercent, LargeStep(F64)] ?? AutoTenPercent,
		ticks : TickPlacement ?? NoTicks,
		tick_frequency : F64 ?? 0.0,
		show_value_tooltip : Bool ?? Bool.True,
		format_value : (F64 -> Str) ?? |v| FluentControls.format_fixed_f64(v, 2),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		reference : Str ?? "",
	}

	## Props for `FluentControls.text_field` and `FluentControls.hosted_text_field`.
	TextFieldProps(ctx) := {
		on_input : Handler(ctx),
		placeholder : Str ?? "",
		label : Signal(ctx, Str),
		label_visibility : LabelVisibility ?? Visible,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		read_only : Bool ?? Bool.False,
		input_mode : [PlainText, Password] ?? PlainText,
		password_reveal : PasswordRevealMode ?? Never,
		leading : TextAdornment(ctx) ?? NoAdornment,
		trailing : TextAdornment(ctx) ?? NoAdornment,
		clearable : Bool ?? Bool.True,
		max_length : Primitive.MaxLength ?? Unlimited,
		show_counter : Bool ?? Bool.False,
		text_align : Primitive.TextAlign ?? Start,
		numerals : Primitive.Numerals ?? Proportional,
		required : Bool ?? Bool.False,
		a11y_labelled_by : Str ?? "",
		a11y_described_by : Str ?? "",
		feedback : Signal(ctx, Feedback) ?? Signals.const(Clear),
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
		width : SizeSpec ?? Fill,
		reference : Str ?? "",
		on_blur : [Ignore, Handle(HandlerOf(ctx, {}))] ?? Ignore,
		on_focus : [Ignore, Handle(HandlerOf(ctx, {}))] ?? Ignore,
		on_focus_change : [Ignore, Handle(HandlerOf(ctx, Bool))] ?? Ignore,
		on_submit : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		on_system_facts : [NoHandler, Handle(Handler(ctx))] ?? NoHandler,
	}

	## Props for `FluentControls.text_area`.
	TextAreaProps(ctx) := {
		label : Signal(ctx, Str),
		rows : U32 ?? 5,
		height : ControlHeight ?? AutoRows,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		mode : TextAreaMode(ctx) ?? ReadOnly,
		reference : Str ?? "",
		feedback : Signal(ctx, Feedback) ?? Signals.const(Clear),
		on_system_facts : [NoHandler, Handle(Handler(ctx))] ?? NoHandler,
	}

	## Props for `FluentControls.hosted_code_area`.
	CodeAreaProps(ctx) := {
		label : Signal(ctx, Str),
		rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		mode : TextAreaMode(ctx) ?? ReadOnly,
		reference : Str ?? "",
		feedback : Signal(ctx, Feedback) ?? Signals.const(Clear),
		highlight : Str -> List(CodeSpan) ?? |_| [],
		line_numbers : Bool ?? Bool.True,
	}

	## Props for `FluentControls.icon`.
	IconProps(ctx) := {
		glyph : Signal(ctx, IconInternal.Glyph),
		size : U32 ?? 16,
		tone : Signal(ctx, SemanticTone) ?? Signals.const(Primary),
		description : IconDescription(ctx) ?? Decorative,
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Props for `FluentControls.checkbox`.
	CheckBoxProps(ctx) := {
		checked : Signal(ctx, Bool),
		on_change : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		on_system_facts : [NoHandler, Handle(Handler(ctx))] ?? NoHandler,
	}

	## Props for `FluentControls.aggregate_checkbox`.
	AggregateCheckBoxProps(ctx) := {
		state : Signal(ctx, CheckState),
		on_change : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		on_system_facts : [NoHandler, Handle(Handler(ctx))] ?? NoHandler,
	}

	## Props for `FluentControls.toggle_switch`.
	ToggleSwitchProps(ctx) := {
		checked : Signal(ctx, Bool),
		on_change : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		on_system_facts : [NoHandler, Handle(Handler(ctx))] ?? NoHandler,
	}

	## Props for `FluentControls.radio_group`.
	RadioGroupProps(ctx) := {
		label : Signal(ctx, Str),
		selected : Signal(ctx, Str),
		on_select : HandlerOf(ctx, Str),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Props for `FluentControls.slider`.
	SliderProps(ctx) := {
		label : Signal(ctx, Str),
		label_visibility : LabelVisibility ?? Visible,
		on_change : HandlerOf(ctx, I32),
		range : { min : I32, max : I32 } ?? { min: 0, max: 100 },
		step : I32 ?? 1,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		reference : Str ?? "",
		on_system_facts : [NoHandler, Handle(Handler(ctx))] ?? NoHandler,
	}

	## Props for `FluentControls.search_box`.
	SearchBoxProps(ctx) := {
		label : Signal(ctx, Str),
		placeholder : Str ?? "Search...",
		on_input : HandlerOf(ctx, Str),
		on_submit : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		on_system_facts : [NoHandler, Handle(Handler(ctx))] ?? NoHandler,
	}

	## Props for `FluentControls.divider`.
	DividerProps(ctx) := {
		orientation : DividerOrientation ?? Horizontal,
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Props for `FluentControls.tab_strip` and `FluentControls.hosted_tabs_strip`.
	TabStripProps(ctx) := {
		label : Signal(ctx, Str),
		selected : Signal(ctx, Str),
		on_select : HandlerOf(ctx, Str),
		style : TabStyle ?? Underline,
		label_visibility : LabelVisibility ?? Visible,
		on_add : [NoAdd, OnAdd(HandlerOf(ctx, {}))] ?? NoAdd,
		add_tooltip : Str ?? "New tab",
		overflow_button : Elem(ctx) ?? Signals.text(""),
		trailing : Elem(ctx) ?? Signals.text(""),
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Props for `FluentControls.toolbar`.
	ToolbarProps(ctx) := {
		label : Signal(ctx, Str),
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Props for `FluentControls.list_box` and `FluentControls.hosted_list_box`.
	ListBoxProps(ctx) := {
		label : Signal(ctx, Str),
		selected : Signal(ctx, Selection),
		on_select : HandlerOf(ctx, Selection),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		visible_rows : U32 ?? 6,
		height : ControlHeight ?? AutoRows,
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Props for `FluentControls.combo_box` and `FluentControls.hosted_combo_box`.
	ComboBoxProps(ctx) := {
		label : Signal(ctx, Str),
		selected : Signal(ctx, Selection),
		on_select : HandlerOf(ctx, Selection),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		width : SizeSpec ?? Fill,
		placeholder : Str ?? "",
		feedback : Signal(ctx, Feedback) ?? Signals.const(Clear),
		tooltip : Signal(ctx, Str) ?? Signals.const(""),
		label_visibility : LabelVisibility ?? Visible,
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Subscribe a `prim-*` root to live `roc-system-facts` updates from the host.
	## Unchanged payloads short-circuit so downstream signals do not re-derive tokens.
	with_system_facts : (Signal(Signals.In(ctx, SystemFacts), SystemFacts), Attr(Signals.In(ctx, SystemFacts)) -> Elem(Signals.In(ctx, SystemFacts))) -> Elem(ctx)
	with_system_facts = |build| Signals.state(
		SystemFacts.default_light,
		|local| {
			facts_attr = Signals.on(
				"roc-system-facts",
				local.set_value(
					|current, payload| match SystemFacts.decode(payload) {
						Ok(next) if next != current => next
						_ => current
					},
				),
			)
			build(local.signal(), facts_attr)
		},
	)

	## Subscribe a stateful `prim-*` control to live `roc-system-facts` updates via a liftable handler.
	## Unchanged payloads short-circuit so downstream signals do not re-derive tokens.
	with_system_facts_handler : (Signal(Signals.In(ctx, SystemFacts), SystemFacts), Handler(Signals.In(ctx, SystemFacts)) -> Elem(Signals.In(ctx, SystemFacts))) -> Elem(ctx)
	with_system_facts_handler = |build| Signals.state(
		SystemFacts.default_light,
		|local| {
			on_facts = local.set_value(
				|current, payload| match SystemFacts.decode(payload) {
					Ok(next) if next != current => next
					_ => current
				},
			)
			build(local.signal(), on_facts)
		},
	)

	## Subscribe a `prim-*` root to live `roc-system-facts` updates and memoize
	## `FluentTokens.derive` so tokens are only recomputed when facts actually change.
	with_tokens : (Signal(Signals.In(ctx, { facts : SystemFacts, tokens : FluentTokens.Tokens }), FluentTokens.Tokens), Attr(Signals.In(ctx, { facts : SystemFacts, tokens : FluentTokens.Tokens })) -> Elem(Signals.In(ctx, { facts : SystemFacts, tokens : FluentTokens.Tokens }))) -> Elem(ctx)
	with_tokens = |build| Signals.state(
		{ facts: SystemFacts.default_light, tokens: FluentTokens.default_light },
		|local| {
			facts_attr = Signals.on(
				"roc-system-facts",
				local.set_value(
					|current, payload| match SystemFacts.decode(payload) {
						Ok(next) if next != current.facts => { facts: next, tokens: FluentTokens.derive(next) }
						_ => current
					},
				),
			)
			build(local.signal().map(|entry| entry.tokens), facts_attr)
		},
	)

	## Subscribe a stateful `prim-*` control to live `roc-system-facts` updates with
	## memoized `FluentTokens.derive` via a liftable handler.
	with_tokens_handler : (Signal(Signals.In(ctx, { facts : SystemFacts, tokens : FluentTokens.Tokens }), FluentTokens.Tokens), Handler(Signals.In(ctx, { facts : SystemFacts, tokens : FluentTokens.Tokens })) -> Elem(Signals.In(ctx, { facts : SystemFacts, tokens : FluentTokens.Tokens }))) -> Elem(ctx)
	with_tokens_handler = |build| Signals.state(
		{ facts: SystemFacts.default_light, tokens: FluentTokens.default_light },
		|local| {
			on_facts = local.set_value(
				|current, payload| match SystemFacts.decode(payload) {
					Ok(next) if next != current.facts => { facts: next, tokens: FluentTokens.derive(next) }
					_ => current
				},
			)
			build(local.signal().map(|entry| entry.tokens), on_facts)
		},
	)

	## Pure-Roc Fluent 2 push button (`Standard`, `Accent`, `Subtle`, `Critical`)
	## with hover/pressed/focus states, 16 DIP Segoe Fluent glyph support, elevation
	## border, 83 ms fill transition, and `Role::Button`.
	button : Signal(ctx, Str), ButtonProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	button = |title, props, tokens| button_view(
		title,
		Press(props.on_press),
		props.enabled,
		props.enter_action,
		props.icon,
		props.emphasis,
		props.tooltip,
		props.on_system_facts,
		Bool.True,
		tokens,
	)

	## Self-hosted Fluent 2 push button as a single `prim-box` driven by host
	## `@token` resolution and native state paint (0 `with_system_facts`, 0 `Signals.state`).
	hosted_button : Signal(ctx, Str), ButtonProps(ctx) -> Elem(ctx)
	hosted_button = |title, props| hosted_button_view(
		title,
		Press(props.on_press),
		props.enabled,
		props.enter_action,
		props.icon,
		props.emphasis,
		props.tooltip,
		"button",
		[],
	)

	## Pure-Roc Fluent 2 clipboard copy button using standard button visuals and states
	## with `host-copy` and `host-copy-result` wire bindings.
	copy_button : Signal(ctx, Str), CopyButtonProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	copy_button = |title, props, tokens| button_view(
		title,
		HostCopy({ text: props.text, on_result: props.on_result }),
		props.enabled,
		Standard,
		props.icon,
		props.emphasis,
		props.tooltip,
		props.on_system_facts,
		Bool.True,
		tokens,
	)

	## Self-hosted Fluent 2 copy button as a single `prim-box` driven by host
	## `@token` resolution and native state paint (0 `with_system_facts`, 0 `Signals.state`).
	hosted_copy_button : Signal(ctx, Str), CopyButtonProps(ctx) -> Elem(ctx)
	hosted_copy_button = |title, props| hosted_button_view(
		title,
		HostCopy({ text: props.text, on_result: props.on_result }),
		props.enabled,
		Standard,
		props.icon,
		props.emphasis,
		props.tooltip,
		"button",
		match props.shortcut {
			NoShortcut => []
			CtrlShiftC => [Signals.attr("host-copy-shortcut", "ctrl-shift-c")]
		},
	)

	## Self-hosted Fluent 2 rich HTML + plain-text copy button as a single `prim-box`.
	hosted_copy_html_button : Signal(ctx, Str), CopyHtmlButtonProps(ctx) -> Elem(ctx)
	hosted_copy_html_button = |title, props| hosted_button_view(
		title,
		HostCopyHtml({ html: props.html, text: props.text, on_result: props.on_result }),
		props.enabled,
		Standard,
		props.icon,
		props.emphasis,
		props.tooltip,
		"button",
		[],
	)

	## Self-hosted Fluent 2 button whose activation is intercepted by the host
	## (file and folder pickers) via `spec-kind` and caller-supplied `extra_attrs`
	## (0 `with_system_facts`, 0 `Signals.state`).
	hosted_host_button : Signal(ctx, Str), HostButtonProps(ctx) -> Elem(ctx)
	hosted_host_button = |title, props| hosted_button_view(
		title,
		HostAction,
		props.enabled,
		Standard,
		props.icon,
		props.emphasis,
		props.tooltip,
		props.spec_kind,
		props.extra_attrs,
	)

	## Pure-Roc Fluent 2 accessible HyperlinkButton (`Role::Link`, 83 ms fill transition).
	link : Signal(ctx, Str), LinkProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	link = |label, props, tokens| Signals.state(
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

			visual = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Signals.Signal
			paint = visual.map(
				|{ local: s, enabled, tokens: t }| {
					fill = match control_visual_state(enabled, s.hovered, s.pressed) {
						Hover => if (t.link.hover_fill.a > 0) Color(t.link.hover_fill) else NoFill
						Pressed => if (t.link.pressed_fill.a > 0) Color(t.link.pressed_fill) else NoFill
						_ => NoFill
					}
					Primitive.Paint.{
						fill,
						border_color: if (s.focused) Color(t.focus_outer) else NoBorder,
						border_width: if (s.focused) Uniform(2.0) else Uniform(0.0),
						radius: 4.0,
						cursor: if (enabled) Pointer else Default,
						transitions: motion_transitions(t.reduced_motion, [{ prop: "fill", duration_ms: FluentTokens.brush_transition_ms, ease: EaseOut }]),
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
					text_paint_from_preset(t.typography.body, color, Start, Ellipsis)
				},
			)
			a11y = { label: label_l, enabled: enabled_l, tooltip: tooltip_l }.Signals.Signal.map(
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
					layout: Signals.const(
						Primitive.Layout.{
							dir: Row,
							pad: Primitive.Edges.{ top: 6.0, right: 12.0, bottom: 7.0, left: 12.0 },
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
					extra_attrs: [Signals.attr("spec-kind", "link")].concat(system_facts_attrs(props.on_system_facts)),
				},
				[
					Primitive.text(label_l, { style: text_style }),
				],
			)
		},
	)

	## Self-hosted Fluent 2 accessible HyperlinkButton (`Role::Link`)
	## driven by host `@token` resolution and native state paint (0 `with_system_facts`, 0 `Signals.state`).
	hosted_link : Signal(ctx, Str), LinkProps(ctx) -> Elem(ctx)
	hosted_link = |label, props| Primitive.static_box(
		{
			layout: {
				dir: Row,
				pad: Primitive.Edges.{ top: 6.0, right: 12.0, bottom: 7.0, left: 12.0 },
				align: Center,
				justify: Center,
				shrink: 0.0,
				min_h: Px(32.0),
			},
			paint: {
				fill_token: "@subtle.transparent",
				hover_fill: "@subtle.secondary",
				pressed_fill: "@subtle.tertiary",
				disabled_fill: "@subtle.disabled",
				border_token: "@subtle.transparent",
				focus_border: "@stroke.focus.outer",
				border_width: Uniform(1.0),
				radius: 4.0,
				transitions: brush_fill_transitions,
			},
			a11y: { role: Role(Link) },
			input: {
				focusable: FocusableS(props.enabled),
				capture_pointer: CaptureOnPress,
				on_click: OnClick(props.on_press),
			},
			extra_attrs: [
				Signals.attr("spec-kind", "link"),
				Signals.attr_presence("a11y-name", optional_str_sig(label)),
				Signals.attr_presence("a11y-description", optional_str_sig(props.tooltip)),
				Signals.attr_presence("tooltip", optional_str_sig(props.tooltip)),
				Signals.attr_presence("a11y-disabled", disabled_presence(props.enabled)),
				Signals.attr_presence("a11y-actions", click_focus_actions(props.enabled)),
				Signals.attr_s("cursor", pointer_cursor_sig(props.enabled)),
			],
		},
		[
			Primitive.static_text(
				label,
				{
					layout: { shrink: 0.0 },
					style: {
						text_style: "body",
						color_token: "@text.accent",
						hover_color: "@text.accent.secondary",
						pressed_color: "@text.accent.tertiary",
						disabled_color: "@text.disabled",
						align: Start,
						wrap: Ellipsis,
					},
				},
			),
		],
	)

	## Pure-Roc Fluent 2 pill InfoBadge with soft semantic tint fill and 11 DIP text.
	badge : Signal(ctx, Str), BadgeProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	badge = |label, props, tokens| {
		tone_tokens = { tone: props.tone, tokens }.Signals.Signal.map(
			|{ tone, tokens: t }| badge_tone_tokens(t, tone),
		)
		paint = { bt: tone_tokens, tokens }.Signals.Signal.map(
			|{ bt, tokens: t }| Primitive.Paint.{
				fill: Color(bt.fill),
				border_color: if (t.high_contrast) Color(t.stroke_strong) else NoBorder,
				border_width: Uniform(if (t.high_contrast) 1.0 else 0.0),
				radius: 999.0,
			},
		)
		text_style = { bt: tone_tokens, tokens }.Signals.Signal.map(
			|{ bt, tokens: t }| text_paint_from_preset(t.typography.badge, bt.text, Center, NoWrap),
		)
		Primitive.box(
			{
				layout: Signals.const(
					Primitive.Layout.{
						dir: Row,
						pad: Primitive.Edges.{ top: 2.0, right: 8.0, bottom: 2.0, left: 8.0 },
						align: Center,
						justify: Center,
						min_w: Px(18.0),
						min_h: Px(20.0),
					},
				),
				paint,
				a11y: label.map(|name| Primitive.A11y.{ name }),
				extra_attrs: [Signals.attr("spec-kind", "badge")].concat(props.extra_attrs),
			},
			[
				Primitive.text(label, { style: text_style }),
			],
		)
	}

	## Self-hosted Fluent 2 pill InfoBadge driven by host `@badge.*` tokens
	## (0 `with_system_facts`, 0 `Signals.state`).
	hosted_badge : Signal(ctx, Str), BadgeProps(ctx) -> Elem(ctx)
	hosted_badge = |label, props| Primitive.static_box(
		{
			layout: {
				dir: Row,
				pad: Primitive.Edges.{ top: 2.0, right: 7.0, bottom: 2.0, left: 7.0 },
				align: Center,
				justify: Center,
				shrink: 0.0,
				min_w: Px(18.0),
				min_h: Px(20.0),
			},
			paint: {
				border_width: Uniform(1.0),
				radius: 999.0,
			},
			extra_attrs: [
				Signals.attr("spec-kind", "badge"),
				Signals.attr_s("fill", props.tone.map(badge_fill_token)),
				Signals.attr_s("border-color", props.tone.map(badge_border_token)),
				Signals.attr_presence("a11y-name", optional_str_sig(label)),
			].concat(props.extra_attrs),
		},
		[
			Primitive.static_text(
				label,
				{
					style: {
						text_style: "badge",
						color: host_default_text_color_rgba,
						align: Center,
						wrap: NoWrap,
					},
					extra_attrs: [Signals.attr_s("color", props.tone.map(badge_text_token))],
				},
			),
		],
	)

	## Pure-Roc Fluent 2 inline notification banner with severity badge,
	## title + message, optional action button & close button, `Role::Status` + `Polite`.
	info_bar : InfoBarProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	info_bar = |props, tokens| {
		sev_tokens = { severity: props.severity, tokens }.Signals.Signal.map(
			|{ severity, tokens: t }| info_bar_tokens_for(t, severity),
		)
		outer_paint = { sev: sev_tokens, tokens }.Signals.Signal.map(
			|{ sev, tokens: t }| Primitive.Paint.{
				fill: Color(sev.fill),
				border_color: Color(sev.border),
				border_width: Uniform(if (t.high_contrast) 2.0 else 1.0),
				radius: 4.0,
			},
		)
		outer_a11y = { severity: props.severity, title: props.title, message: props.message }.Signals.Signal.map(
			|{ severity, title, message }| Primitive.A11y.{
				role: Role(Status),
				name: info_bar_a11y_name(title, message),
				live: if (severity == Critical) Assertive else Polite,
			},
		)
		announce_input = { severity: props.severity, title: props.title, message: props.message }.Signals.Signal.map(
			|{ severity, title, message }| FluentControls.info_bar_announcement_input(severity, title, message),
		)
		announce_node = FluentLayout.hosted_announce_tracked(announce_input)

		icon_badge = Primitive.box(
			{
				layout: Signals.const(
					Primitive.Layout.{
						dir: Stack,
						align: Center,
						justify: Center,
						w: Px(16.0),
						h: Px(16.0),
						shrink: 0.0,
					},
				),
				paint: sev_tokens.map(|sev| Primitive.Paint.{ fill: Color(sev.icon_bg), radius: 8.0 }),
			},
			[
				Primitive.shape({
					layout: Signals.const(Primitive.Layout.{ w: Px(12.0), h: Px(12.0) }),
					shape: { severity: props.severity, sev: sev_tokens }.Signals.Signal.map(
						|{ severity, sev }| Primitive.ShapePaint.{
							kind: Path(info_bar_glyph_path(severity)),
							stroke_color: Color(sev.icon_fg),
							stroke_width: 1.5,
						},
					),
				}),
			],
		)

		title_style = { sev: sev_tokens, tokens }.Signals.Signal.map(
			|{ sev, tokens: t }| text_paint_from_preset(t.typography.body_strong, sev.title, Start, Wrap),
		)
		message_style = { sev: sev_tokens, tokens }.Signals.Signal.map(
			|{ sev, tokens: t }| text_paint_from_preset(t.typography.body, sev.message, Start, Wrap),
		)
		has_title = props.title.map(|s| !s.is_empty())
		has_message = props.message.map(|m| !m.is_empty())
		copy_block = Primitive.box(
			{
				layout: Signals.const(
					Primitive.Layout.{
						dir: Column,
						gap: 2.0,
						grow: 1.0,
						shrink: 1.0,
					},
				),
			},
			[
				Signals.when(
					has_title,
					|| Primitive.text(props.title, { style: title_style }),
					|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
				),
				Signals.when(
					has_message,
					|| Primitive.text(props.message, { style: message_style }),
					|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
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
				layout: Signals.const(
					Primitive.Layout.{
						dir: Row,
						gap: 10.0,
						pad: Primitive.Edges.{ top: 10.0, right: 12.0, bottom: 10.0, left: 12.0 },
						align: Center,
						w: Pct(100.0),
						min_h: Px(44.0),
					},
				),
				paint: outer_paint,
				a11y: outer_a11y,
				extra_attrs: [Signals.attr("spec-kind", "info-bar")].concat(props.extra_attrs),
			},
			[icon_badge, copy_block].concat(action_nodes).concat(dismiss_nodes).append(announce_node),
		)
	}

	## Self-hosted Fluent 2 inline notification banner driven by host
	## `@infobar.{info,success,warning,error}.*` tokens (0 `with_system_facts`, 0 `Signals.state`).
	hosted_info_bar : InfoBarProps(ctx) -> Elem(ctx)
	hosted_info_bar = |props| {
		icon_badge = Primitive.static_box(
			{
				layout: {
					dir: Stack,
					align: Center,
					justify: Center,
					w: Px(16.0),
					h: Px(16.0),
					shrink: 0.0,
				},
				paint: { radius: 8.0 },
				extra_attrs: [Signals.attr_s("fill", props.severity.map(infobar_icon_bg_token))],
			},
			[
				Primitive.static_shape({
					layout: { w: Px(12.0), h: Px(12.0) },
					shape: {
						kind: Path(""),
						stroke_width: 1.5,
					},
					extra_attrs: [
						Signals.attr_s("shape-path", props.severity.map(FluentControls.info_bar_glyph_path)),
						Signals.attr_s("stroke-color", props.severity.map(infobar_icon_fg_token)),
					],
				}),
			],
		)

		has_title = props.title.map(|s| !s.is_empty())
		has_message = props.message.map(|m| !m.is_empty())
		copy_block = Primitive.static_box(
			{
				layout: {
					dir: Column,
					gap: 2.0,
					grow: 1.0,
					shrink: 1.0,
				},
			},
			[
				Signals.when(
					has_title,
					|| Primitive.static_text(
						props.title,
						{
							style: {
								text_style: "body-strong",
								color: host_default_text_color_rgba,
								align: Start,
								wrap: Wrap,
							},
							extra_attrs: [Signals.attr_s("color", props.severity.map(infobar_title_token))],
						},
					),
					|| empty_static_box(),
				),
				Signals.when(
					has_message,
					|| Primitive.static_text(
						props.message,
						{
							style: {
								text_style: "body",
								color: host_default_text_color_rgba,
								align: Start,
								wrap: Wrap,
							},
							extra_attrs: [Signals.attr_s("color", props.severity.map(infobar_message_token))],
						},
					),
					|| empty_static_box(),
				),
			],
		)

		action_nodes = match props.action {
			NoAction => []
			Action(act) => [
				FluentControls.hosted_button(act.label, { on_press: act.on_press, emphasis: Standard }),
			]
		}
		dismiss_nodes = match props.dismiss {
			NonDismissible => []
			Dismissible(on_dismiss) => [
				hosted_info_bar_dismiss_button(on_dismiss),
			]
		}
		a11y_name = { title: props.title, message: props.message }.Signals.Signal.map(
			|{ title, message }| optional_str(FluentControls.info_bar_a11y_name(title, message)),
		)
		announce_input = { severity: props.severity, title: props.title, message: props.message }.Signals.Signal.map(
			|{ severity, title, message }| FluentControls.info_bar_announcement_input(severity, title, message),
		)
		announce_node = FluentLayout.hosted_announce_tracked(announce_input)

		Primitive.static_box(
			{
				layout: {
					dir: Row,
					gap: 10.0,
					pad: Primitive.Edges.{ top: 10.0, right: 12.0, bottom: 10.0, left: 12.0 },
					align: Center,
					w: Pct(100.0),
					min_h: Px(44.0),
				},
				paint: {
					border_width: Uniform(1.0),
					radius: 4.0,
				},
				a11y: {
					role: Role(Status),
				},
				extra_attrs: [
					Signals.attr("spec-kind", "info-bar"),
					Signals.attr_s("a11y-live", props.severity.map(infobar_live_word)),
					Signals.attr_s("fill", props.severity.map(infobar_fill_token)),
					Signals.attr_s("border-color", props.severity.map(infobar_border_token)),
					Signals.attr_presence("a11y-name", a11y_name),
				].concat(props.extra_attrs),
			},
			[icon_badge, copy_block].concat(action_nodes).concat(dismiss_nodes).append(announce_node),
		)
	}

	## Pure-Roc Fluent 2 expander header, suitable for hosting
	## arbitrary `Elem(ctx)` bodies (including legacy Win32 controls) in `Ui.expander`.
	expander_header : ExpanderProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	expander_header = |props, tokens| Signals.state(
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

			toggle_ctx = { expanded: expanded_l, enabled: enabled_l }.Signals.Signal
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
						Ok(Expand) if enabled => Bool.True
						Ok(Collapse) if enabled => Bool.False
						_ => expanded
					},
			)

			visual = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Signals.Signal
			header_paint = visual.map(
				|{ local: s, enabled, tokens: t }| {
					vs = control_visual_state(enabled, s.hovered, s.pressed)
					border_color = if s.focused {
						Color(t.focus_outer)
					} else {
						match vs {
							Disabled => Color(t.expander.disabled_border)
							Hover => Color(t.expander.hover_border)
							Pressed => Color(t.expander.pressed_border)
							Rest => Color(t.expander.border)
						}
					}
					border_width = Uniform(if (s.focused or t.high_contrast) 2.0 else 1.0)
					Primitive.Paint.{
						fill: Color(t.expander.fill),
						border_color,
						border_width,
						radius: 4.0,
						cursor: if (enabled) Pointer else Default,
					}
				},
			)
			title_style = visual.map(
				|{ local: s, enabled, tokens: t }| {
					color = match control_visual_state(enabled, s.hovered, s.pressed) {
						Disabled => t.expander.disabled_text
						Hover | Pressed => t.expander.hover_title
						Rest => t.expander.title
					}
					text_paint_from_preset(t.typography.body, color, Start, Wrap)
				},
			)
			subtitle_style = { enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
				|{ enabled, tokens: t }|
					text_paint_from_preset(
						t.typography.caption,
						if (enabled) t.expander.subtitle else t.expander.disabled_text,
						Start,
						Wrap,
					),
			)
			chevron_box_paint = visual.map(
				|{ local: s, enabled, tokens: t }| {
					vs = control_visual_state(enabled, s.hovered, s.pressed)
					fill_rgba = match vs {
						Hover => t.expander.chevron_hover_fill
						Pressed => t.expander.chevron_pressed_fill
						_ => t.expander.chevron_fill
					}
					border_color = if !t.high_contrast {
						NoBorder
					} else {
						match vs {
							Disabled => Color(t.expander.disabled_border)
							Hover | Pressed => Color(t.expander.chevron_hover_border)
							Rest => Color(t.expander.chevron_border)
						}
					}
					Primitive.Paint.{
						fill: if (fill_rgba.a > 0) Color(fill_rgba) else NoFill,
						border_color,
						border_width: Uniform(if (t.high_contrast) 2.0 else 0.0),
						radius: 4.0,
						transitions: motion_transitions(t.reduced_motion, [{ prop: "fill", duration_ms: FluentTokens.brush_transition_ms, ease: EaseOut }]),
					}
				},
			)
			chevron_shape = { local: local.signal(), expanded: expanded_l, enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
				|{ local: s, expanded, enabled, tokens: t }| {
					color = match control_visual_state(enabled, s.hovered, s.pressed) {
						Disabled => t.expander.disabled_text
						Hover | Pressed => t.expander.hover_chevron
						Rest => t.expander.chevron
					}
					Primitive.ShapePaint.{
						kind: Path(expander_chevron_path(expanded)),
						stroke_color: Color(color),
						stroke_width: 1.5,
					}
				},
			)
			header_a11y = { title: title_l, subtitle: subtitle_l, expanded: expanded_l, enabled: enabled_l }.Signals.Signal.map(
				|{ title, subtitle, expanded, enabled }| Primitive.A11y.{
					role: Role(Button),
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
					layout: Signals.const(
						Primitive.Layout.{
							dir: Row,
							gap: 20.0,
							pad: Primitive.Edges.{ top: 5.0, right: 8.0, bottom: 5.0, left: 16.0 },
							align: Center,
							justify: Between,
							w: Pct(100.0),
							min_h: Px(42.0),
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
					extra_attrs: [Signals.attr("spec-kind", "expander")].concat(system_facts_attrs(props.on_system_facts)),
				},
				[
					Primitive.box(
						{
							layout: Signals.const(Primitive.Layout.{ dir: Column, gap: 2.0, grow: 1.0, shrink: 1.0 }),
						},
						[
							Primitive.text(title_l, { style: title_style }),
							Signals.when(
								has_subtitle,
								|| Primitive.text(subtitle_l, { style: subtitle_style }),
								|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
							),
						],
					),
					Primitive.box(
						{
							layout: Signals.const(
								Primitive.Layout.{
									dir: Stack,
									align: Center,
									justify: Center,
									w: Px(32.0),
									h: Px(32.0),
									shrink: 0.0,
								},
							),
							paint: chevron_box_paint,
						},
						[
							Primitive.shape({
								layout: Signals.const(Primitive.Layout.{ w: Px(12.0), h: Px(12.0), shrink: 0.0 }),
								shape: chevron_shape,
							}),
						],
					),
				],
			)
		},
	)

	## Self-hosted Fluent 2 expander header driven by host `@card.*`,
	## `@stroke.*`, and `@subtle.*` tokens (0 `with_system_facts`, 0 `Signals.state`).
	hosted_expander_header : ExpanderProps(ctx) -> Elem(ctx)
	hosted_expander_header = |props| {
		toggle_ctx = { expanded: props.expanded, enabled: props.enabled }.Signals.Signal
		on_click_raw = props.on_toggle.from_payload_by(toggle_ctx, |{ expanded, enabled }, _| if (enabled) !expanded else expanded)
		on_key = props.on_toggle.from_payload_by(
			toggle_ctx,
			|{ expanded, enabled }, ev|
				match ev {
					Ok(key_ev) if enabled and is_activation_key(key_ev.key) => !expanded
					_ => expanded
				},
		)
		on_a11y = props.on_toggle.from_payload_by(
			toggle_ctx,
			|{ expanded, enabled }, ev|
				match ev {
					Ok(Click) if enabled => !expanded
					Ok(Expand) if enabled => Bool.True
					Ok(Collapse) if enabled => Bool.False
					_ => expanded
				},
		)
		has_subtitle = props.subtitle.map(|s| !s.is_empty())
		Primitive.static_box(
			{
				layout: {
					dir: Row,
					gap: 20.0,
					pad: Primitive.Edges.{ top: 5.0, right: 8.0, bottom: 5.0, left: 16.0 },
					align: Center,
					justify: Between,
					w: Pct(100.0),
					min_h: Px(42.0),
				},
				paint: {
					fill_token: "@card.default",
					border_token: "@stroke.card.default",
					hover_border: "@stroke.card.default",
					pressed_border: "@stroke.card.default",
					disabled_border: "@stroke.card.default",
					focus_border: "@stroke.focus.outer",
					border_width: Uniform(1.0),
					radius: 4.0,
				},
				a11y: { role: Role(Button) },
				input: {
					focusable: FocusableS(props.enabled),
					capture_pointer: CaptureOnPress,
					on_click: OnClickRaw(on_click_raw),
					on_key_down: Handle(on_key),
					on_a11y_action: Handle(on_a11y),
				},
				extra_attrs: [
					Signals.attr("spec-kind", "expander"),
					Signals.attr_presence("a11y-name", optional_str_sig(props.title)),
					Signals.attr_presence("a11y-description", optional_str_sig(props.subtitle)),
					Signals.attr_s("a11y-expanded", props.expanded.map(bool_word)),
					Signals.attr_presence("a11y-disabled", disabled_presence(props.enabled)),
					Signals.attr_presence("a11y-actions", click_focus_actions(props.enabled)),
					Signals.attr_s("cursor", pointer_cursor_sig(props.enabled)),
				],
			},
			[
				Primitive.static_box(
					{
						layout: { dir: Column, gap: 2.0, grow: 1.0, shrink: 1.0 },
						extra_attrs: [Signals.attr("state-inherit", "parent")],
					},
					[
						Primitive.static_text(
							props.title,
							{
								style: {
									text_style: "body",
									color_token: "@text.primary",
									disabled_color: "@text.disabled",
									align: Start,
									wrap: Wrap,
								},
							},
						),
						Signals.when(
							has_subtitle,
							|| Primitive.static_text(
								props.subtitle,
								{
									style: {
										text_style: "caption",
										color_token: "@text.secondary",
										disabled_color: "@text.disabled",
										align: Start,
										wrap: Wrap,
									},
								},
							),
							|| empty_static_box(),
						),
					],
				),
				Primitive.static_box(
					{
						layout: {
							dir: Stack,
							align: Center,
							justify: Center,
							w: Px(32.0),
							h: Px(32.0),
							shrink: 0.0,
						},
						paint: {
							fill_token: "@subtle.transparent",
							hover_fill: "@subtle.secondary",
							pressed_fill: "@subtle.tertiary",
							disabled_fill: "@subtle.disabled",
							radius: 4.0,
							transitions: brush_fill_transitions,
						},
						extra_attrs: [Signals.attr("state-inherit", "parent")],
					},
					[
						Primitive.static_shape({
							layout: { w: Px(12.0), h: Px(12.0), shrink: 0.0 },
							shape: {
								kind: Path(""),
								stroke_width: 1.5,
							},
							extra_attrs: [
								Signals.attr_s("shape-path", props.expanded.map(FluentControls.expander_chevron_path)),
								Signals.attr_s("stroke-color", props.enabled.map(|en| if (en) "@text.primary" else "@text.disabled")),
							],
						}),
					],
				),
			],
		)
	}

	## Pure-Roc Fluent 2 settings accordion card for pure `prim-*` body trees.
	expander : ExpanderProps(ctx), Elem(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	expander = |props, body, tokens| {
		header = FluentControls.expander_header(props, tokens)
		collapsible = Signals.when(
			props.expanded,
			|| Primitive.box(
				{
					layout: Signals.const(
						Primitive.Layout.{
							dir: Column,
							pad: Primitive.Edges.{ top: 12.0, right: 16.0, bottom: 12.0, left: 16.0 },
							w: Pct(100.0),
							min_h: Px(42.0),
						},
					),
					paint: tokens.map(
						|t| {
							bw = if (t.high_contrast) 2.0 else 1.0
							Primitive.Paint.{
								fill: Color(t.expander.content_fill),
								border_color: Color(t.expander.content_border),
								border_width: PerEdge(Primitive.Edges.{ top: 0.0, right: bw, bottom: bw, left: bw }),
								radius: 4.0,
							}
						},
					),
				},
				[body],
			),
			|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
		)
		Primitive.box(
			{
				layout: Signals.const(Primitive.Layout.{ dir: Column, w: Pct(100.0) }),
			},
			[header, collapsible],
		)
	}

	## Pure-Roc Fluent 2 determinate and indeterminate progress bar,
	## preserving slot height when Idle and exposing steady `(busy)` caption in reduced motion.
	progress : Signal(ctx, Progress), ProgressBarProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	progress = |state, props, tokens| {
		slot_h = props.height.max(3).to_f32()
		is_indeterminate = state.map(
			|p| match p {
				Indeterminate => Bool.True
				_ => Bool.False
			},
		)
		is_reduced_busy = { state, tokens }.Signals.Signal.map(
			|{ state: p, tokens: t }| match p {
				Indeterminate => t.reduced_motion
				_ => Bool.False
			},
		)
		busy_caption = props.label.map(|label| if (label.is_empty()) "(busy)" else "${label} (busy)")

		a11y = { state, label: props.label, tokens }.Signals.Signal.map(
			|{ state: p, label, tokens: t }| progress_a11y(p, label, t.reduced_motion),
		)

		bar_container_paint = { state, tokens }.Signals.Signal.map(
			|{ state: p, tokens: t }| {
				visible = progress_fraction(p) != Hidden
				if t.high_contrast and visible {
					Primitive.Paint.{
						fill: Color(t.progress.track),
						border_color: Color(t.progress.border),
						border_width: Uniform(1.0),
						radius: 1.5,
						opacity: 1.0,
						clip: Bool.True,
					}
				} else {
					Primitive.Paint.{
						radius: 1.5,
						opacity: if (visible) 1.0 else 0.0,
						clip: Bool.True,
					}
				}
			},
		)
		track_line_paint = { state, tokens }.Signals.Signal.map(
			|{ state: p, tokens: t }| {
				show_track = match progress_fraction(p) {
					Fraction(_) => !t.high_contrast
					_ => Bool.False
				}
				Primitive.Paint.{
					fill: Color(t.progress.track),
					radius: 0.5,
					opacity: if (show_track) 1.0 else 0.0,
				}
			},
		)
		fill_color = { tone: props.tone, tokens }.Signals.Signal.map(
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
							pos: Absolute,
							inset: Primitive.Insets.{ top: Px(0.0), left: Px(0.0) },
							w: Pct(pct),
							h: Pct(100.0),
						}
					},
				),
				paint: { color: fill_color, tokens }.Signals.Signal.map(
					|{ color, tokens: t }| Primitive.Paint.{
						fill: Color(color),
						radius: 1.5,
						transitions: motion_transitions(t.reduced_motion, [{ prop: "width", duration_ms: FluentTokens.control_fast_ms, ease: EaseOut }]),
					},
				),
			},
			[],
		)
		indeterminate_bar = Primitive.box(
			{
				layout: Signals.const(
					Primitive.Layout.{
						pos: Absolute,
						inset: Primitive.Insets.{ top: Px(0.0), right: Px(0.0), bottom: Px(0.0), left: Px(0.0) },
						w: Pct(100.0),
						h: Pct(100.0),
					},
				),
				paint: fill_color.map(
					|color| Primitive.Paint.{
						fill: Color(color),
						radius: 1.5,
					},
				),
				extra_attrs: [Signals.attr("progress-sweep", "indeterminate")],
			},
			[],
		)
		bar_box = Primitive.box(
			{
				layout: Signals.const(
					Primitive.Layout.{
						dir: Stack,
						align: Center,
						w: Pct(100.0),
						h: Px(3.0),
					},
				),
				paint: bar_container_paint,
			},
			[
				Primitive.box(
					{
						layout: Signals.const(
							Primitive.Layout.{
								pos: Absolute,
								inset: Primitive.Insets.{ top: Px(1.0), right: Px(0.0), left: Px(0.0) },
								h: Px(1.0),
							},
						),
						paint: track_line_paint,
					},
					[],
				),
				Signals.when(
					is_indeterminate,
					|| indeterminate_bar,
					|| determinate_bar,
				),
			],
		)
		caption_style = tokens.map(|t| text_paint_from_preset(t.typography.caption, t.text_secondary, Start, NoWrap))
		busy_label = Primitive.text(
			busy_caption,
			{
				style: caption_style,
				a11y: busy_caption.map(|name| Primitive.A11y.{ name }),
			},
		)

		Primitive.box(
			{
				layout: Signals.const(
					Primitive.Layout.{
						dir: Row,
						align: Center,
						w: Pct(100.0),
						min_h: Px(slot_h),
					},
				),
				a11y,
				extra_attrs: [
					Signals.attr("spec-kind", "progress-bar"),
					Signals.attr_s("spec-progress", state.map(progress_word)),
				].concat(props.extra_attrs),
			},
			[
				Signals.when(
					is_reduced_busy,
					|| busy_label,
					|| bar_box,
				),
			],
		)
	}

	## Self-hosted Fluent 2 progress bar driven by host `@progress.*`
	## and semantic `@text.*` tokens (0 `with_system_facts`, 0 `Signals.state`).
	hosted_progress_bar : Signal(ctx, Progress), ProgressBarProps(ctx) -> Elem(ctx)
	hosted_progress_bar = |state, props| {
		slot_h = props.height.max(3).to_f32()
		is_indeterminate = state.map(
			|p| match p {
				Indeterminate => Bool.True
				_ => Bool.False
			},
		)
		fill_token = props.tone.map(progress_tone_token)
		bar_visible_opacity = state.map(|p| if (FluentControls.progress_fraction(p) != Hidden) "1" else "0")
		track_visible_opacity = state.map(
			|p| match FluentControls.progress_fraction(p) {
				Fraction(_) => "1"
				_ => "0"
			},
		)
		determinate_width = state.map(
			|p| {
				pct = match FluentControls.progress_fraction(p) {
					Fraction(f) => f * 100.0
					_ => 0.0
				}
				"${pct.to_str()}%"
			},
		)
		determinate_bar = Primitive.static_box(
			{
				layout: {
					pos: Absolute,
					inset: Primitive.Insets.{ top: Px(0.0), left: Px(0.0) },
					h: Pct(100.0),
				},
				paint: {
					radius: 1.5,
					transitions: [{ prop: "width", duration_ms: FluentTokens.control_fast_ms, ease: EaseOut }],
				},
				extra_attrs: [
					Signals.attr_s("layout-w", determinate_width),
					Signals.attr_s("fill", fill_token),
				],
			},
			[],
		)
		indeterminate_bar = Primitive.static_box(
			{
				layout: {
					pos: Absolute,
					inset: Primitive.Insets.{ top: Px(0.0), right: Px(0.0), bottom: Px(0.0), left: Px(0.0) },
					w: Pct(100.0),
					h: Pct(100.0),
				},
				paint: { radius: 1.5 },
				extra_attrs: [
					Signals.attr("progress-sweep", "indeterminate"),
					Signals.attr_s("fill", fill_token),
				],
			},
			[],
		)
		bar_box = Primitive.static_box(
			{
				layout: {
					dir: Stack,
					align: Center,
					w: Pct(100.0),
					h: Px(3.0),
				},
				paint: {
					radius: 1.5,
					clip: Bool.True,
				},
				extra_attrs: [Signals.attr_s("opacity", bar_visible_opacity)],
			},
			[
				Primitive.static_box(
					{
						layout: {
							pos: Absolute,
							inset: Primitive.Insets.{ top: Px(1.0), right: Px(0.0), left: Px(0.0) },
							h: Px(1.0),
						},
						paint: {
							fill_token: "@progress.track",
							radius: 0.5,
						},
						extra_attrs: [Signals.attr_s("opacity", track_visible_opacity)],
					},
					[],
				),
				Signals.when(
					is_indeterminate,
					|| indeterminate_bar,
					|| determinate_bar,
				),
			],
		)

		Primitive.static_box(
			{
				layout: {
					dir: Row,
					align: Center,
					w: Pct(100.0),
					min_h: Px(slot_h),
				},
				extra_attrs: [
					Signals.attr("spec-kind", "progress-bar"),
					Signals.attr_s("spec-progress", state.map(FluentControls.progress_word)),
				]
					.concat(hosted_progress_a11y_attrs(state, props.label))
					.concat(props.extra_attrs),
			},
			[bar_box],
		)
	}

	## Pure-Roc Fluent 2 progress ring: a round-capped arc that
	## sweeps clockwise from 12 o'clock for determinate progress, and a quarter
	## arc spun by a host-side looping `transform` transition when
	## indeterminate, so no frame re-sends geometry. Reduced motion holds the
	## arc still and names it `(busy)`; Idle keeps the box and hides the ring.
	progress_ring : Signal(ctx, Progress), ProgressRingProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	progress_ring = |state, props, tokens| {
		size = props.size.max(16).to_f32()
		a11y = { state, label: props.label, tokens }.Signals.Signal.map(
			|{ state: p, label, tokens: t }| progress_a11y(p, label, t.reduced_motion),
		)
		ring = { state, tone: props.tone, tokens }.Signals.Signal.map(
			|{ state: p, tone, tokens: t }| progress_ring_paint(p, size, progress_tone_color(t, tone), t.reduced_motion),
		)
		Primitive.box(
			{
				layout: Signals.const(Primitive.Layout.{ w: Px(size), h: Px(size) }),
				a11y,
				extra_attrs: [
					Signals.attr("spec-kind", "progress-ring"),
					Signals.attr_s("spec-progress", state.map(progress_word)),
				].concat(props.extra_attrs),
			},
			[
				Primitive.shape({
					layout: Signals.const(Primitive.Layout.{ w: Pct(100.0), h: Pct(100.0) }),
					shape: ring,
					input: { pick: Pick(NotPickable) },
				}),
			],
		)
	}

	## Self-hosted Fluent 2 progress ring driven by host `@progress.*`
	## tokens and looping host-side transform animation (0 `with_system_facts`, 0 `Signals.state`).
	hosted_progress_ring : Signal(ctx, Progress), ProgressRingProps(ctx) -> Elem(ctx)
	hosted_progress_ring = |state, props| {
		size = props.size.max(16).to_f32()
		stroke_w = (size * 0.09375).max(3.0)
		ring_radius = (size - stroke_w) / 2.0
		ring_path = state.map(
			|p| match FluentControls.progress_fraction(p) {
				Hidden => Absent
				Fraction(fraction) => optional_str(progress_ring_path(size, ring_radius, fraction))
				Indeterminate => Present(progress_ring_path(size, ring_radius, 0.25))
			},
		)
		ring_stroke_width = state.map(
			|p| match FluentControls.progress_fraction(p) {
				Hidden => Absent
				Fraction(_) => Present(stroke_w.to_str())
				Indeterminate => Present(stroke_w.to_str())
			},
		)
		ring_opacity = state.map(|p| if (FluentControls.progress_fraction(p) == Hidden) Present("0") else Absent)
		spin_transform = Primitive.encode_transform(Primitive.Transform2D.{ rotate_deg: 720.0 })
		spin_transition = Primitive.encode_transitions([{ prop: "transform", duration_ms: ring_spin_ms, ease: Linear, repeat: Loop }])
		ring_transform = state.map(|p| if (p == Indeterminate) Present(spin_transform) else Absent)
		ring_transition = state.map(|p| if (p == Indeterminate) Present(spin_transition) else Absent)

		Primitive.static_box(
			{
				layout: { w: Px(size), h: Px(size) },
				extra_attrs: [
					Signals.attr("spec-kind", "progress-ring"),
					Signals.attr_s("spec-progress", state.map(FluentControls.progress_word)),
				]
					.concat(hosted_progress_a11y_attrs(state, props.label))
					.concat(props.extra_attrs),
			},
			[
				Primitive.static_shape({
					layout: { w: Pct(100.0), h: Pct(100.0) },
					shape: {
						kind: Path(""),
						stroke_cap: Round,
					},
					input: { pick: Pick(NotPickable) },
					extra_attrs: [
						Signals.attr_presence("shape-path", ring_path),
						Signals.attr_s("stroke-color", props.tone.map(progress_tone_token)),
						Signals.attr_presence("stroke-width", ring_stroke_width),
						Signals.attr_presence("opacity", ring_opacity),
						Signals.attr_presence("transform", ring_transform),
						Signals.attr_presence("transition", ring_transition),
					],
				}),
			],
		)
	}

	## Pure-Roc Fluent 2 dual-handle range slider with optional
	## inline normalized histogram (`shape-bars`), centered 22 DIP thumbs over a
	## `9..(W-9)` travel span, WinUI inner-thumb scale transitions (167/250 ms),
	## keyboard stepping, and UIA `Role::Group` + dual `Role::Slider` thumbs.
	range_slider : Signal(ctx, RangeValue), RangeSliderProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	range_slider = |value, props, tokens| {
		domain = normalize_range(props.range, props.step)
		Signals.state(
			{
				dragging: NotDragging,
				hovered_track: Bool.False,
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
				drag_ctx = { value: clamped, local: local.signal(), enabled: enabled_l }.Signals.Signal

				on_track_hover = local.set_value(|s, hovered_track| { ..s, hovered_track })
				on_track_down =
					local.set_value_by(
						{ value: clamped, enabled: enabled_l }.Signals.Signal,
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
					{ value: clamped, enabled: enabled_l }.Signals.Signal,
					|{ value: current, enabled }, ev|
						match ev {
							Ok(key_ev) if enabled => step_range_key(current, thumb, key_ev, domain) ?? current
							_ => current
						},
				)
				thumb_a11y_handler = |thumb| on_change_l.from_payload_by(
					{ value: clamped, enabled: enabled_l }.Signals.Signal,
					|{ value: current, enabled }, ev|
						match ev {
							Ok(act) if enabled => apply_a11y_slider_action(current, thumb, act, domain) ?? current
							_ => current
						},
				)

				has_label = label_l.map(|s| !s.is_empty())
				has_bins = bins_l.map(|b| !b.is_empty())

				label_elem = Signals.when(
					has_label,
					|| Primitive.text(
						label_l,
						{
							layout: Signals.const(Primitive.Layout.{ layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 4.0, left: 0.0 } }),
							style: { enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
								|{ enabled, tokens: t }|
									text_paint_from_preset(
										t.typography.body,
										if (enabled) t.slider.label else t.slider.disabled_label,
										Start,
										Wrap,
									),
							),
						},
					),
					|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
				)

				histogram_elem = Signals.when(
					has_bins,
					|| Primitive.canvas(
						{
							layout: Signals.const(
								Primitive.Layout.{
									layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 4.0, left: 0.0 },
									w: Pct(100.0),
									h: Px(44.0),
								},
							),
							paint: Signals.const(Primitive.Paint.{ fill: NoFill }),
							a11y: Signals.const(Primitive.A11y.{ hidden: Bool.True }),
							world: bins_l.map(histogram_world),
							fit: Fill,
							y_axis: YUp,
						},
						[
							Primitive.layer({
								key: "histogram",
								kind: Rects({
									x: bins_l.map(|bins| histogram_x(bins.len())),
									y: Same(Signals.const(0.0)),
									w: Same(Signals.const(histogram_bar_width)),
									h: PerMark(bins_l.map(histogram_heights)),
								}),
								fill: PerMark(
									{ count: bins_l.map(|bins| bins.len()), value: clamped, enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
										|{ count, value: current, enabled, tokens: t }| {
											active_color = if (enabled) t.slider.histogram_active else t.slider.disabled_active
											muted_color = if (enabled) t.slider.histogram_muted else t.slider.disabled_track
											histogram_fills(count, current, domain, active_color, muted_color)
										},
									),
								),
								rect_radius: histogram_bar_radius,
							}),
						],
					),
					|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
				)

				rail_layout = tokens_l.map(
					|t| Primitive.Layout.{
						pos: Absolute,
						inset: Primitive.Insets.{ top: Px(if (t.high_contrast) 15.0 else 14.0), right: Px(0.0), left: Px(0.0) },
						h: Px(if (t.high_contrast) 2.0 else 4.0),
					},
				)
				rail_paint = { enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
					|{ enabled, tokens: t }| Primitive.Paint.{
						fill: Color(if (enabled) t.slider.track else t.slider.disabled_track),
						radius: if (t.high_contrast) 1.0 else 2.0,
					},
				)

				active_rail_layout = clamped.map(
					|current| {
						low_pct = frac_from_value(current.low, domain) * 100.0
						high_pct = frac_from_value(current.high, domain) * 100.0
						Primitive.Layout.{
							pos: Absolute,
							inset: Primitive.Insets.{ top: Px(14.0), left: Pct(low_pct) },
							w: Pct((high_pct - low_pct).max(0.0)),
							h: Px(4.0),
						}
					},
				)
				active_rail_paint = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
					|{ local: s, enabled, tokens: t }| {
						is_pressed = s.dragging != NotDragging
						is_hovered = s.hovered_track or s.hovered_low or s.hovered_high
						color = if !enabled {
							t.slider.disabled_active
						} else if is_pressed {
							t.slider.active_pressed
						} else if is_hovered {
							t.slider.active_hover
						} else {
							t.slider.active
						}
						Primitive.Paint.{ fill: Color(color) }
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
								inset: Primitive.Insets.{ top: Px(0.0), left: Pct(pct) },
								layout_margin: Primitive.Edges.{ top: 5.0, right: 0.0, bottom: 0.0, left: -11.0 },
								w: Px(22.0),
								h: Px(22.0),
							}
						},
					)
					thumb_paint = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
						|{ local: s, enabled, tokens: t }| {
							is_focused = match thumb {
								LowThumb => s.focused_low
								HighThumb => s.focused_high
							}
							Primitive.Paint.{
								fill: Color(if (enabled) t.slider.thumb_outer else t.slider.disabled_thumb),
								border_color: Color(if (is_focused) t.focus_outer else if (enabled) t.slider.thumb_border else t.slider.disabled_thumb),
								border_width: Uniform(if (is_focused) 2.0 else 1.0),
								radius: 11.0,
								cursor: if (enabled) EwResize else Default,
							}
						},
					)
					thumb_a11y = { value: clamped, label: label_l, enabled: enabled_l }.Signals.Signal.map(
						|{ value: current, label, enabled }| {
							(v, prefix, min_v, max_v) = match thumb {
								LowThumb => (current.low, "Minimum", domain.min, current.high)
								HighThumb => (current.high, "Maximum", current.low, domain.max)
							}
							name = if (label.is_empty()) prefix else "${prefix} ${label}"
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
					# WinUI 12 DIP inner ellipse scaled: 0.86 (10.32) rest, 1.167 (14) hover/focused/disabled, 0.71 (8.52) pressed.
					inner_dot = Primitive.shape({
						layout: Signals.const(Primitive.Layout.{ w: Px(12.0), h: Px(12.0) }),
						shape: { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
							|{ local: s, enabled, tokens: t }| {
								is_dragging = match (thumb, s.dragging) {
									(LowThumb, DragLow) => Bool.True
									(HighThumb, DragHigh) => Bool.True
									_ => Bool.False
								}
								is_hovered = match thumb {
									LowThumb => s.hovered_low or s.focused_low
									HighThumb => s.hovered_high or s.focused_high
								}
								(scale, duration_ms, color) = if !enabled {
									(1.167, FluentTokens.control_fast_ms, t.slider.disabled_active)
								} else if is_dragging {
									(0.71, FluentTokens.control_normal_ms, t.slider.thumb_inner_pressed)
								} else if is_hovered {
									(1.167, FluentTokens.control_normal_ms, t.slider.thumb_inner_hover)
								} else {
									(0.86, FluentTokens.control_fast_ms, t.slider.thumb_inner)
								}
								Primitive.ShapePaint.{
									kind: Circle,
									fill: Color(color),
									scale,
									transitions: motion_transitions(t.reduced_motion, [{ prop: "scale", duration_ms, ease: EaseOut }]),
								}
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

				# Overlay box inset 9 DIP on left/right so `left: pct%` + `margin-left: -11`
				# centers each 22 DIP thumb at `9 + ratio * (W - 18)` even when `low == high`.
				travel_overlay = Primitive.box(
					{
						layout: Signals.const(
							Primitive.Layout.{
								dir: Stack,
								pos: Absolute,
								inset: Primitive.Insets.{ top: Px(0.0), right: Px(9.0), bottom: Px(0.0), left: Px(9.0) },
							},
						),
					},
					[
						Primitive.box(
							{
								layout: active_rail_layout,
								paint: active_rail_paint,
							},
							[],
						),
						make_thumb(LowThumb),
						make_thumb(HighThumb),
					],
				)

				track = Primitive.box(
					{
						layout: Signals.const(
							Primitive.Layout.{
								dir: Stack,
								w: Pct(100.0),
								h: Px(32.0),
							},
						),
						paint: enabled_l.map(|enabled| Primitive.Paint.{ cursor: if (enabled) Pointer else Default }),
						input: {
							capture_pointer: CaptureOnPress,
							on_hover_change: Handle(on_track_hover),
							on_pointer_down: Handle(on_track_down),
							on_pointer_move: Handle(on_track_move),
							on_pointer_up: Handle(on_track_up),
						},
					},
					[
						Primitive.box({ layout: rail_layout, paint: rail_paint }, []),
						travel_overlay,
					],
				)

				Primitive.box(
					{
						reference: props.reference,
						layout: Signals.const(Primitive.Layout.{ dir: Column, gap: 0.0, w: Pct(100.0) }),
						a11y: { label: label_l, enabled: enabled_l }.Signals.Signal.map(
							|{ label: name, enabled }| Primitive.A11y.{
								role: Role(Group),
								name,
								disabled: !enabled,
							},
						),
						extra_attrs: [Signals.attr("spec-kind", "range-slider")].concat(system_facts_attrs(props.on_system_facts)),
					},
					[label_elem, histogram_elem, track],
				)
			},
		)
	}

	## Self-hosted Fluent 2 dual-handle `I64` range slider with
	## token-colored histogram preview, `on_change_committed` (commit-on-release),
	## Escape drag cancel, live thumb value tooltips, and `prim-shape` tick marks.
	hosted_range_slider : Signal(ctx, RangeI64), HostedRangeSliderI64Props(ctx) -> Elem(ctx)
	hosted_range_slider = |value, props| {
		domain = FluentControls.normalize_range_i64(props.range, props.step, props.large_step)
		initial_state : RangeDragStateI64
		initial_state = {
			dragging: NotDragging,
			drag_start: RangeI64.{ low: domain.min, high: domain.max },
			active_thumb: NoActiveThumb,
		}
		Signals.state(
			initial_state,
			|drag_state| {
				value_l = value.lift()
				label_l = props.label.lift()
				bins_l = props.bins.lift()
				enabled_l = props.enabled.lift()
				on_change_l = props.on_change.lift()
				on_committed_l = match props.on_change_committed {
					Ignore => Ignore
					Handle(h) => Handle(h.lift())
				}

				clamped = value_l.map(|v| FluentControls.clamp_range_i64(v, domain))
				drag_ctx = { value: clamped, state: drag_state.signal(), enabled: enabled_l }.Signals.Signal

				on_track_down =
					drag_state.set_value_by(
						{ value: clamped, enabled: enabled_l }.Signals.Signal,
						|s, { value: current, enabled }, ev|
							match ev {
								Ok(ptr) if enabled =>
									match FluentControls.choose_drag_thumb_i64(ptr.x_frac, current, domain) {
										LowThumb => { dragging: DragLow, drag_start: current, active_thumb: ActiveLow }
										HighThumb => { dragging: DragHigh, drag_start: current, active_thumb: ActiveHigh }
									}
								_ => s
							},
					)
						.also(
							on_change_l.from_payload_by(
								drag_ctx,
								|{ value: current, state: s, enabled }, ev|
									match (ev, s.dragging) {
										(Ok(ptr), DragLow) if enabled =>
											FluentControls.apply_thumb_value_i64(current, LowThumb, FluentControls.value_from_frac_i64(ptr.x_frac, domain), domain)
										(Ok(ptr), DragHigh) if enabled =>
											FluentControls.apply_thumb_value_i64(current, HighThumb, FluentControls.value_from_frac_i64(ptr.x_frac, domain), domain)
										_ => current
									},
							),
						)
				on_track_move = on_change_l.from_payload_by(
					drag_ctx,
					|{ value: current, state: s, enabled }, ev|
						match (ev, s.dragging) {
							(Ok(ptr), DragLow) if enabled =>
								FluentControls.apply_thumb_value_i64(current, LowThumb, FluentControls.value_from_frac_i64(ptr.x_frac, domain), domain)
							(Ok(ptr), DragHigh) if enabled =>
								FluentControls.apply_thumb_value_i64(current, HighThumb, FluentControls.value_from_frac_i64(ptr.x_frac, domain), domain)
							_ => current
						},
				)
				on_track_up_state = drag_state.set_value(|s, _| { ..s, dragging: NotDragging, active_thumb: NoActiveThumb })
				on_track_up = match on_committed_l {
					Ignore => on_track_up_state
					Handle(commit_h) =>
						commit_h
							.from_payload_by(
								drag_ctx,
								|{ value: current, state: s, enabled }, _|
									if enabled and s.dragging != NotDragging and current != s.drag_start {
										current
									} else {
										current
									},
							)
							.also(on_track_up_state)
				}

				thumb_key_handler = |thumb| {
					change_h = on_change_l.from_payload_by(
						drag_ctx,
						|{ value: current, state: s, enabled }, ev|
							match ev {
								Ok(key_ev) if enabled and key_ev.key == "Escape" and s.dragging != NotDragging => s.drag_start
								Ok(key_ev) if enabled => FluentControls.step_range_key_i64(current, thumb, key_ev, domain) ?? current
								_ => current
							},
					)
					cancel_h = drag_state.set_value(
						|s, ev| match ev {
							Ok(key_ev) if key_ev.key == "Escape" and s.dragging != NotDragging => { ..s, dragging: NotDragging, active_thumb: NoActiveThumb }
							_ => s
						},
					)
					match on_committed_l {
						Ignore => change_h.also(cancel_h)
						Handle(commit_h) =>
							change_h
								.also(
									commit_h.from_payload_by(
										drag_ctx,
										|{ value: current, state: s, enabled }, ev|
											match ev {
												Ok(key_ev) if enabled and key_ev.key != "Escape" =>
													FluentControls.step_range_key_i64(current, thumb, key_ev, domain) ?? current
												_ => if (s.dragging != NotDragging) s.drag_start else current
											},
									),
								)
								.also(cancel_h)
					}
				}
				thumb_a11y_handler = |thumb| {
					change_h = on_change_l.from_payload_by(
						{ value: clamped, enabled: enabled_l }.Signals.Signal,
						|{ value: current, enabled }, ev|
							match ev {
								Ok(act) if enabled => FluentControls.apply_a11y_slider_action_i64(current, thumb, act, domain) ?? current
								_ => current
							},
					)
					match on_committed_l {
						Ignore => change_h
						Handle(commit_h) =>
							change_h.also(
								commit_h.from_payload_by(
									{ value: clamped, enabled: enabled_l }.Signals.Signal,
									|{ value: current, enabled }, ev|
										match ev {
											Ok(act) if enabled => FluentControls.apply_a11y_slider_action_i64(current, thumb, act, domain) ?? current
											_ => current
										},
								),
							)
					}
				}
				thumb_focus_handler = |thumb| drag_state.set_value(
					|s, focused|
						if focused {
							{ ..s, active_thumb: if (thumb == LowThumb) ActiveLow else ActiveHigh }
						} else if s.dragging == NotDragging {
							{ ..s, active_thumb: NoActiveThumb }
						} else {
							s
						},
				)

				has_label = label_l.map(|s| !s.is_empty())
				has_bins = bins_l.map(|b| !b.is_empty())

				label_elem = Signals.when(
					has_label,
					|| Primitive.static_text(
						label_l,
						{
							layout: { layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 4.0, left: 0.0 } },
							style: {
								text_style: "body",
								color_token: "@text.primary",
								disabled_color: "@text.disabled",
								align: Start,
								wrap: Wrap,
							},
						},
					),
					|| empty_static_box(),
				)

				bar_items = { bins: bins_l, value: clamped, enabled: enabled_l }.Signals.Signal.map(
					|{ bins, value: current, enabled }| hosted_histogram_bars_frac(
						bins,
						FluentControls.frac_from_value_i64(current.low, domain),
						FluentControls.frac_from_value_i64(current.high, domain),
						enabled,
					),
				)
				histogram_elem = Signals.when(
					has_bins,
					|| Primitive.static_box(
						{
							layout: {
								dir: Row,
								gap: 2.0,
								align: End,
								layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 4.0, left: 0.0 },
								w: Pct(100.0),
								h: Px(44.0),
							},
							a11y: { hidden: Bool.True },
						},
						[
							Signals.each(
								bar_items.map(|items| Signals.Rows.distinct(items, |bar| bar.key)),
								|row| {
									bar = row.item()
									Primitive.static_box(
										{
											layout: { grow: 1.0, shrink: 1.0 },
											paint: { radius: 2.0 },
											extra_attrs: [
												Signals.attr_s("layout-h", bar.map(|b| b.height_pct)),
												Signals.attr_s("fill", bar.map(|b| b.fill_token)),
											],
										},
										[],
									)
								},
							),
						],
					),
					|| empty_static_box(),
				)

				tick_path = FluentControls.build_tick_path(domain.min.to_f64(), domain.max.to_f64(), props.tick_frequency.to_f64())
				ticks_elem = hosted_ticks_view(props.ticks, tick_path)

				active_rail_inset = clamped.map(
					|current| {
						low_pct = FluentControls.frac_from_value_i64(current.low, domain) * 100.0
						"14,,,${low_pct.to_str()}%"
					},
				)
				active_rail_width = clamped.map(
					|current| {
						low_pct = FluentControls.frac_from_value_i64(current.low, domain) * 100.0
						high_pct = FluentControls.frac_from_value_i64(current.high, domain) * 100.0
						"${(high_pct - low_pct).max(0.0).to_str()}%"
					},
				)

				format_v = props.format_value
				make_thumb = |thumb| {
					thumb_inset = clamped.map(
						|current| {
							v = match thumb {
								LowThumb => current.low
								HighThumb => current.high
							}
							pct = FluentControls.frac_from_value_i64(v, domain) * 100.0
							"0,,,${pct.to_str()}%"
						},
					)
					thumb_name = label_l.map(
						|label| {
							prefix = match thumb {
								LowThumb => "Minimum"
								HighThumb => "Maximum"
							}
							if (label.is_empty()) prefix else "${prefix} ${label}"
						},
					)
					thumb_val = clamped.map(
						|current| match thumb {
							LowThumb => current.low
							HighThumb => current.high
						},
					)
					thumb_text = thumb_val.map(format_v)
					thumb_min = clamped.map(
						|current| match thumb {
							LowThumb => domain.min.to_str()
							HighThumb => current.low.to_str()
						},
					)
					thumb_max = clamped.map(
						|current| match thumb {
							LowThumb => current.high.to_str()
							HighThumb => domain.max.to_str()
						},
					)
					dot_scale = { state: drag_state.signal(), enabled: enabled_l }.Signals.Signal.map(
						|{ state: s, enabled }|
							if !enabled {
								"1.167"
							} else {
								is_dragging = match (thumb, s.dragging) {
									(LowThumb, DragLow) => Bool.True
									(HighThumb, DragHigh) => Bool.True
									_ => Bool.False
								}
								if (is_dragging) "0.71" else "0.86"
							},
					)
					tooltip_visible = drag_state.signal().map(
						|s|
							if !props.show_value_tooltip {
								Bool.False
							} else {
								match (thumb, s.active_thumb) {
									(LowThumb, ActiveLow) => Bool.True
									(HighThumb, ActiveHigh) => Bool.True
									_ => Bool.False
								}
							},
					)
					thumb_tooltip = Signals.when(
						tooltip_visible,
						|| hosted_slider_tooltip(thumb_text),
						|| empty_static_box(),
					)
					inner_dot = Primitive.static_shape({
						layout: { w: Px(12.0), h: Px(12.0) },
						shape: {
							kind: Circle,
							fill_token: "@slider.thumb.inner",
							hover_fill: "@slider.thumb.inner.hover",
							pressed_fill: "@slider.thumb.inner.pressed",
							disabled_fill: "@slider.disabled.fill",
							transitions: [{ prop: "scale", duration_ms: FluentTokens.control_fast_ms, ease: EaseOut }],
						},
						extra_attrs: [
							Signals.attr("state-inherit", "parent"),
							Signals.attr_s("scale", dot_scale),
						],
					})
					Primitive.static_box(
						{
							layout: {
								dir: Stack,
								align: Center,
								justify: Center,
								pos: Absolute,
								layout_margin: Primitive.Edges.{ top: 5.0, right: 0.0, bottom: 0.0, left: -11.0 },
								w: Px(22.0),
								h: Px(22.0),
							},
							paint: {
								fill_token: "@slider.thumb.fill",
								disabled_fill: "@slider.thumb.fill",
								border_token: "@slider.thumb.border",
								disabled_border: "@slider.thumb.fill",
								focus_border: "@stroke.focus.outer",
								border_width: Uniform(1.0),
								radius: 11.0,
							},
							a11y: {
								role: Role(Slider),
								value_step: Val(domain.step.to_f64()),
							},
							input: {
								focusable: FocusableS(enabled_l),
								on_key_down: Handle(thumb_key_handler(thumb)),
								on_focus_change: Handle(thumb_focus_handler(thumb)),
								on_a11y_action: Handle(thumb_a11y_handler(thumb)),
							},
							extra_attrs: [
								Signals.attr_s("layout-inset", thumb_inset),
								Signals.attr_s("cursor", enabled_l.map(|en| if (en) "ew-resize" else "default")),
								Signals.attr_s("a11y-name", thumb_name),
								Signals.attr_presence("a11y-disabled", disabled_presence(enabled_l)),
								Signals.attr_s("a11y-value-now", thumb_val.map(|v| v.to_str())),
								Signals.attr_s("a11y-value-min", thumb_min),
								Signals.attr_s("a11y-value-max", thumb_max),
								Signals.attr_s("a11y-value-text", thumb_text),
								Signals.attr_presence("a11y-actions", slider_a11y_actions(enabled_l)),
							],
						},
						[inner_dot, thumb_tooltip],
					)
				}

				travel_overlay = Primitive.static_box(
					{
						layout: {
							dir: Stack,
							pos: Absolute,
							inset: Primitive.Insets.{ top: Px(0.0), right: Px(9.0), bottom: Px(0.0), left: Px(9.0) },
						},
						extra_attrs: [Signals.attr("state-inherit", "parent")],
					},
					[
						Primitive.static_box(
							{
								layout: {
									pos: Absolute,
									h: Px(4.0),
								},
								paint: {
									fill_token: "@slider.fill",
									hover_fill: "@slider.fill.hover",
									pressed_fill: "@slider.fill.pressed",
									disabled_fill: "@slider.disabled.fill",
								},
								extra_attrs: [
									Signals.attr("state-inherit", "parent"),
									Signals.attr_s("layout-inset", active_rail_inset),
									Signals.attr_s("layout-w", active_rail_width),
								],
							},
							[],
						),
						make_thumb(LowThumb),
						make_thumb(HighThumb),
					],
				)

				track = Primitive.static_box(
					{
						layout: {
							dir: Stack,
							w: Pct(100.0),
							h: Px(32.0),
						},
						input: {
							capture_pointer: CaptureOnPress,
							on_pointer_down: Handle(on_track_down),
							on_pointer_move: Handle(on_track_move),
							on_pointer_up: Handle(on_track_up),
						},
						extra_attrs: [
							Signals.attr("state-inherit", "parent"),
							Signals.attr_s("cursor", pointer_cursor_sig(enabled_l)),
						],
					},
					[
						Primitive.static_box(
							{
								layout: {
									pos: Absolute,
									inset: Primitive.Insets.{ top: Px(14.0), right: Px(0.0), left: Px(0.0) },
									h: Px(4.0),
								},
								paint: {
									fill_token: "@slider.track",
									hover_fill: "@slider.track.hover",
									disabled_fill: "@slider.disabled.track",
									radius: 2.0,
								},
								extra_attrs: [Signals.attr("state-inherit", "parent")],
							},
							[],
						),
						ticks_elem,
						travel_overlay,
					],
				)

				Primitive.static_box(
					{
						reference: props.reference,
						layout: { dir: Column, w: Pct(100.0) },
						a11y: { role: Role(Group) },
						extra_attrs: [
							Signals.attr("spec-kind", "range-slider"),
							Signals.attr_presence("a11y-name", optional_str_sig(label_l)),
							Signals.attr_presence("a11y-disabled", disabled_presence(enabled_l)),
						],
					},
					[label_elem, histogram_elem, track],
				)
			},
		)
	}

	## Self-hosted Fluent 2 dual-handle `F64` range slider with step quantization,
	## `on_change_committed`, Escape drag cancel, thumb value tooltips, and tick marks.
	hosted_range_slider_f64 : Signal(ctx, RangeF64), HostedRangeSliderF64Props(ctx) -> Elem(ctx)
	hosted_range_slider_f64 = |value, props| {
		domain = FluentControls.normalize_range_f64(props.range, props.step, props.large_step, props.precision)
		initial_state : RangeDragStateF64
		initial_state = {
			dragging: NotDragging,
			drag_start: RangeF64.{ low: domain.min, high: domain.max },
			active_thumb: NoActiveThumb,
		}
		Signals.state(
			initial_state,
			|drag_state| {
				value_l = value.lift()
				label_l = props.label.lift()
				bins_l = props.bins.lift()
				enabled_l = props.enabled.lift()
				on_change_l = props.on_change.lift()
				on_committed_l = match props.on_change_committed {
					Ignore => Ignore
					Handle(h) => Handle(h.lift())
				}

				clamped = value_l.map(|v| FluentControls.clamp_range_f64(v, domain))
				drag_ctx = { value: clamped, state: drag_state.signal(), enabled: enabled_l }.Signals.Signal

				on_track_down =
					drag_state.set_value_by(
						{ value: clamped, enabled: enabled_l }.Signals.Signal,
						|s, { value: current, enabled }, ev|
							match ev {
								Ok(ptr) if enabled =>
									match FluentControls.choose_drag_thumb_f64(ptr.x_frac, current, domain) {
										LowThumb => { dragging: DragLow, drag_start: current, active_thumb: ActiveLow }
										HighThumb => { dragging: DragHigh, drag_start: current, active_thumb: ActiveHigh }
									}
								_ => s
							},
					)
						.also(
							on_change_l.from_payload_by(
								drag_ctx,
								|{ value: current, state: s, enabled }, ev|
									match (ev, s.dragging) {
										(Ok(ptr), DragLow) if enabled =>
											FluentControls.apply_thumb_value_f64(current, LowThumb, FluentControls.value_from_frac_f64(ptr.x_frac, domain), domain)
										(Ok(ptr), DragHigh) if enabled =>
											FluentControls.apply_thumb_value_f64(current, HighThumb, FluentControls.value_from_frac_f64(ptr.x_frac, domain), domain)
										_ => current
									},
							),
						)
				on_track_move = on_change_l.from_payload_by(
					drag_ctx,
					|{ value: current, state: s, enabled }, ev|
						match (ev, s.dragging) {
							(Ok(ptr), DragLow) if enabled =>
								FluentControls.apply_thumb_value_f64(current, LowThumb, FluentControls.value_from_frac_f64(ptr.x_frac, domain), domain)
							(Ok(ptr), DragHigh) if enabled =>
								FluentControls.apply_thumb_value_f64(current, HighThumb, FluentControls.value_from_frac_f64(ptr.x_frac, domain), domain)
							_ => current
						},
				)
				on_track_up_state = drag_state.set_value(|s, _| { ..s, dragging: NotDragging, active_thumb: NoActiveThumb })
				on_track_up = match on_committed_l {
					Ignore => on_track_up_state
					Handle(commit_h) =>
						commit_h
							.from_payload_by(
								drag_ctx,
								|{ value: current, state: s, enabled }, _|
									if enabled and s.dragging != NotDragging and current != s.drag_start {
										current
									} else {
										current
									},
							)
							.also(on_track_up_state)
				}

				thumb_key_handler = |thumb| {
					change_h = on_change_l.from_payload_by(
						drag_ctx,
						|{ value: current, state: s, enabled }, ev|
							match ev {
								Ok(key_ev) if enabled and key_ev.key == "Escape" and s.dragging != NotDragging => s.drag_start
								Ok(key_ev) if enabled => FluentControls.step_range_key_f64(current, thumb, key_ev, domain) ?? current
								_ => current
							},
					)
					cancel_h = drag_state.set_value(
						|s, ev| match ev {
							Ok(key_ev) if key_ev.key == "Escape" and s.dragging != NotDragging => { ..s, dragging: NotDragging, active_thumb: NoActiveThumb }
							_ => s
						},
					)
					match on_committed_l {
						Ignore => change_h.also(cancel_h)
						Handle(commit_h) =>
							change_h
								.also(
									commit_h.from_payload_by(
										drag_ctx,
										|{ value: current, state: s, enabled }, ev|
											match ev {
												Ok(key_ev) if enabled and key_ev.key != "Escape" =>
													FluentControls.step_range_key_f64(current, thumb, key_ev, domain) ?? current
												_ => if (s.dragging != NotDragging) s.drag_start else current
											},
									),
								)
								.also(cancel_h)
					}
				}
				thumb_a11y_handler = |thumb| {
					change_h = on_change_l.from_payload_by(
						{ value: clamped, enabled: enabled_l }.Signals.Signal,
						|{ value: current, enabled }, ev|
							match ev {
								Ok(act) if enabled => FluentControls.apply_a11y_slider_action_f64(current, thumb, act, domain) ?? current
								_ => current
							},
					)
					match on_committed_l {
						Ignore => change_h
						Handle(commit_h) =>
							change_h.also(
								commit_h.from_payload_by(
									{ value: clamped, enabled: enabled_l }.Signals.Signal,
									|{ value: current, enabled }, ev|
										match ev {
											Ok(act) if enabled => FluentControls.apply_a11y_slider_action_f64(current, thumb, act, domain) ?? current
											_ => current
										},
								),
							)
					}
				}
				thumb_focus_handler = |thumb| drag_state.set_value(
					|s, focused|
						if focused {
							{ ..s, active_thumb: if (thumb == LowThumb) ActiveLow else ActiveHigh }
						} else if s.dragging == NotDragging {
							{ ..s, active_thumb: NoActiveThumb }
						} else {
							s
						},
				)

				has_label = label_l.map(|s| !s.is_empty())
				has_bins = bins_l.map(|b| !b.is_empty())

				label_elem = Signals.when(
					has_label,
					|| Primitive.static_text(
						label_l,
						{
							layout: { layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 4.0, left: 0.0 } },
							style: {
								text_style: "body",
								color_token: "@text.primary",
								disabled_color: "@text.disabled",
								align: Start,
								wrap: Wrap,
							},
						},
					),
					|| empty_static_box(),
				)

				bar_items = { bins: bins_l, value: clamped, enabled: enabled_l }.Signals.Signal.map(
					|{ bins, value: current, enabled }| hosted_histogram_bars_frac(
						bins,
						FluentControls.frac_from_value_f64(current.low, domain),
						FluentControls.frac_from_value_f64(current.high, domain),
						enabled,
					),
				)
				histogram_elem = Signals.when(
					has_bins,
					|| Primitive.static_box(
						{
							layout: {
								dir: Row,
								gap: 2.0,
								align: End,
								layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 4.0, left: 0.0 },
								w: Pct(100.0),
								h: Px(44.0),
							},
							a11y: { hidden: Bool.True },
						},
						[
							Signals.each(
								bar_items.map(|items| Signals.Rows.distinct(items, |bar| bar.key)),
								|row| {
									bar = row.item()
									Primitive.static_box(
										{
											layout: { grow: 1.0, shrink: 1.0 },
											paint: { radius: 2.0 },
											extra_attrs: [
												Signals.attr_s("layout-h", bar.map(|b| b.height_pct)),
												Signals.attr_s("fill", bar.map(|b| b.fill_token)),
											],
										},
										[],
									)
								},
							),
						],
					),
					|| empty_static_box(),
				)

				tick_path = FluentControls.build_tick_path(domain.min, domain.max, props.tick_frequency)
				ticks_elem = hosted_ticks_view(props.ticks, tick_path)

				active_rail_inset = clamped.map(
					|current| {
						low_pct = FluentControls.frac_from_value_f64(current.low, domain) * 100.0
						"14,,,${low_pct.to_str()}%"
					},
				)
				active_rail_width = clamped.map(
					|current| {
						low_pct = FluentControls.frac_from_value_f64(current.low, domain) * 100.0
						high_pct = FluentControls.frac_from_value_f64(current.high, domain) * 100.0
						"${(high_pct - low_pct).max(0.0).to_str()}%"
					},
				)

				format_v = props.format_value
				make_thumb = |thumb| {
					thumb_inset = clamped.map(
						|current| {
							v = match thumb {
								LowThumb => current.low
								HighThumb => current.high
							}
							pct = FluentControls.frac_from_value_f64(v, domain) * 100.0
							"0,,,${pct.to_str()}%"
						},
					)
					thumb_name = label_l.map(
						|label| {
							prefix = match thumb {
								LowThumb => "Minimum"
								HighThumb => "Maximum"
							}
							if (label.is_empty()) prefix else "${prefix} ${label}"
						},
					)
					thumb_val = clamped.map(
						|current| match thumb {
							LowThumb => current.low
							HighThumb => current.high
						},
					)
					thumb_text = thumb_val.map(format_v)
					thumb_min = clamped.map(
						|current| match thumb {
							LowThumb => domain.min.to_str()
							HighThumb => current.low.to_str()
						},
					)
					thumb_max = clamped.map(
						|current| match thumb {
							LowThumb => current.high.to_str()
							HighThumb => domain.max.to_str()
						},
					)
					dot_scale = { state: drag_state.signal(), enabled: enabled_l }.Signals.Signal.map(
						|{ state: s, enabled }|
							if !enabled {
								"1.167"
							} else {
								is_dragging = match (thumb, s.dragging) {
									(LowThumb, DragLow) => Bool.True
									(HighThumb, DragHigh) => Bool.True
									_ => Bool.False
								}
								if (is_dragging) "0.71" else "0.86"
							},
					)
					tooltip_visible = drag_state.signal().map(
						|s|
							if !props.show_value_tooltip {
								Bool.False
							} else {
								match (thumb, s.active_thumb) {
									(LowThumb, ActiveLow) => Bool.True
									(HighThumb, ActiveHigh) => Bool.True
									_ => Bool.False
								}
							},
					)
					thumb_tooltip = Signals.when(
						tooltip_visible,
						|| hosted_slider_tooltip(thumb_text),
						|| empty_static_box(),
					)
					inner_dot = Primitive.static_shape({
						layout: { w: Px(12.0), h: Px(12.0) },
						shape: {
							kind: Circle,
							fill_token: "@slider.thumb.inner",
							hover_fill: "@slider.thumb.inner.hover",
							pressed_fill: "@slider.thumb.inner.pressed",
							disabled_fill: "@slider.disabled.fill",
							transitions: [{ prop: "scale", duration_ms: FluentTokens.control_fast_ms, ease: EaseOut }],
						},
						extra_attrs: [
							Signals.attr("state-inherit", "parent"),
							Signals.attr_s("scale", dot_scale),
						],
					})
					Primitive.static_box(
						{
							layout: {
								dir: Stack,
								align: Center,
								justify: Center,
								pos: Absolute,
								layout_margin: Primitive.Edges.{ top: 5.0, right: 0.0, bottom: 0.0, left: -11.0 },
								w: Px(22.0),
								h: Px(22.0),
							},
							paint: {
								fill_token: "@slider.thumb.fill",
								disabled_fill: "@slider.thumb.fill",
								border_token: "@slider.thumb.border",
								disabled_border: "@slider.thumb.fill",
								focus_border: "@stroke.focus.outer",
								border_width: Uniform(1.0),
								radius: 11.0,
							},
							a11y: {
								role: Role(Slider),
								value_step: Val(domain.step),
							},
							input: {
								focusable: FocusableS(enabled_l),
								on_key_down: Handle(thumb_key_handler(thumb)),
								on_focus_change: Handle(thumb_focus_handler(thumb)),
								on_a11y_action: Handle(thumb_a11y_handler(thumb)),
							},
							extra_attrs: [
								Signals.attr_s("layout-inset", thumb_inset),
								Signals.attr_s("cursor", enabled_l.map(|en| if (en) "ew-resize" else "default")),
								Signals.attr_s("a11y-name", thumb_name),
								Signals.attr_presence("a11y-disabled", disabled_presence(enabled_l)),
								Signals.attr_s("a11y-value-now", thumb_val.map(|v| v.to_str())),
								Signals.attr_s("a11y-value-min", thumb_min),
								Signals.attr_s("a11y-value-max", thumb_max),
								Signals.attr_s("a11y-value-text", thumb_text),
								Signals.attr_presence("a11y-actions", slider_a11y_actions(enabled_l)),
							],
						},
						[inner_dot, thumb_tooltip],
					)
				}

				travel_overlay = Primitive.static_box(
					{
						layout: {
							dir: Stack,
							pos: Absolute,
							inset: Primitive.Insets.{ top: Px(0.0), right: Px(9.0), bottom: Px(0.0), left: Px(9.0) },
						},
						extra_attrs: [Signals.attr("state-inherit", "parent")],
					},
					[
						Primitive.static_box(
							{
								layout: {
									pos: Absolute,
									h: Px(4.0),
								},
								paint: {
									fill_token: "@slider.fill",
									hover_fill: "@slider.fill.hover",
									pressed_fill: "@slider.fill.pressed",
									disabled_fill: "@slider.disabled.fill",
								},
								extra_attrs: [
									Signals.attr("state-inherit", "parent"),
									Signals.attr_s("layout-inset", active_rail_inset),
									Signals.attr_s("layout-w", active_rail_width),
								],
							},
							[],
						),
						make_thumb(LowThumb),
						make_thumb(HighThumb),
					],
				)

				track = Primitive.static_box(
					{
						layout: {
							dir: Stack,
							w: Pct(100.0),
							h: Px(32.0),
						},
						input: {
							capture_pointer: CaptureOnPress,
							on_pointer_down: Handle(on_track_down),
							on_pointer_move: Handle(on_track_move),
							on_pointer_up: Handle(on_track_up),
						},
						extra_attrs: [
							Signals.attr("state-inherit", "parent"),
							Signals.attr_s("cursor", pointer_cursor_sig(enabled_l)),
						],
					},
					[
						Primitive.static_box(
							{
								layout: {
									pos: Absolute,
									inset: Primitive.Insets.{ top: Px(14.0), right: Px(0.0), left: Px(0.0) },
									h: Px(4.0),
								},
								paint: {
									fill_token: "@slider.track",
									hover_fill: "@slider.track.hover",
									disabled_fill: "@slider.disabled.track",
									radius: 2.0,
								},
								extra_attrs: [Signals.attr("state-inherit", "parent")],
							},
							[],
						),
						ticks_elem,
						travel_overlay,
					],
				)

				Primitive.static_box(
					{
						reference: props.reference,
						layout: { dir: Column, w: Pct(100.0) },
						a11y: { role: Role(Group) },
						extra_attrs: [
							Signals.attr("spec-kind", "range-slider"),
							Signals.attr_presence("a11y-name", optional_str_sig(label_l)),
							Signals.attr_presence("a11y-disabled", disabled_presence(enabled_l)),
						],
					},
					[label_elem, histogram_elem, track],
				)
			},
		)
	}

	## Self-hosted Fluent 2 single-thumb `I64` slider with `on_change_committed`,
	## Escape drag cancel, thumb value tooltip, and tick marks.
	hosted_slider_i64 : Signal(ctx, I64), HostedSliderI64Props(ctx) -> Elem(ctx)
	hosted_slider_i64 = |value, props| {
		domain = FluentControls.normalize_range_i64(props.range, props.step, props.large_step)
		initial_state : SingleDragStateI64
		initial_state = { dragging: Bool.False, drag_start: domain.min, focused: Bool.False }
		Signals.state(
			initial_state,
			|drag_state| {
				value_l = value.lift()
				label_l = props.label.lift()
				enabled_l = props.enabled.lift()
				on_change_l = props.on_change.lift()
				on_committed_l = match props.on_change_committed {
					Ignore => Ignore
					Handle(h) => Handle(h.lift())
				}
				clamped = value_l.map(|v| FluentControls.clamp_and_snap_i64(v, domain))
				drag_ctx = { value: clamped, state: drag_state.signal(), enabled: enabled_l }.Signals.Signal

				on_track_down =
					drag_state.set_value_by(
						{ value: clamped, enabled: enabled_l }.Signals.Signal,
						|s, { value: cur, enabled }, ev| match ev {
							Ok(ptr) if enabled and ptr.button == 0 => { ..s, dragging: Bool.True, drag_start: cur }
							_ => s
						},
					)
						.also(
							on_change_l.from_payload_by(
								{ value: clamped, enabled: enabled_l }.Signals.Signal,
								|{ value: cur, enabled }, ev| match ev {
									Ok(ptr) if enabled and ptr.button == 0 => FluentControls.value_from_frac_i64(ptr.x_frac, domain)
									_ => cur
								},
							),
						)
				on_track_move = on_change_l.from_payload_by(
					drag_ctx,
					|{ value: cur, state: s, enabled }, ev| match ev {
						Ok(ptr) if enabled and s.dragging => FluentControls.value_from_frac_i64(ptr.x_frac, domain)
						_ => cur
					},
				)
				on_track_up_state = drag_state.set_value(|s, _| { ..s, dragging: Bool.False })
				on_track_up = match on_committed_l {
					Ignore => on_track_up_state
					Handle(commit_h) =>
						commit_h.from_payload_by(drag_ctx, |{ value: cur, .. }, _| cur).also(on_track_up_state)
				}
				on_key = {
					step_fn = |cur, s, ev| match ev {
						Ok(key_ev) if key_ev.key == "Escape" and s.dragging => s.drag_start
						Ok(key_ev) =>
							match FluentControls.step_range_key_i64(RangeI64.{ low: domain.min, high: cur }, HighThumb, key_ev, domain) {
								Ok(r) => r.high
								Err(_) => cur
							}
						Err(_) => cur
					}
					ch = on_change_l.from_payload_by(drag_ctx, |{ value: cur, state: s, enabled }, ev| if (enabled) step_fn(cur, s, ev) else cur)
					cancel_h = drag_state.set_value(
						|s, ev| match ev {
							Ok(key_ev) if key_ev.key == "Escape" and s.dragging => { ..s, dragging: Bool.False }
							_ => s
						},
					)
					match on_committed_l {
						Ignore => ch.also(cancel_h)
						Handle(commit_h) => ch.also(commit_h.from_payload_by(drag_ctx, |{ value: cur, state: s, enabled }, ev| if (enabled) step_fn(cur, s, ev) else cur)).also(cancel_h)
					}
				}
				on_a11y = {
					act_fn = |cur, ev| match ev {
						Ok(act) =>
							match FluentControls.apply_a11y_slider_action_i64(RangeI64.{ low: domain.min, high: cur }, HighThumb, act, domain) {
								Ok(r) => r.high
								Err(_) => cur
							}
						Err(_) => cur
					}
					ch = on_change_l.from_payload_by({ value: clamped, enabled: enabled_l }.Signals.Signal, |{ value: cur, enabled }, ev| if (enabled) act_fn(cur, ev) else cur)
					match on_committed_l {
						Ignore => ch
						Handle(commit_h) => ch.also(commit_h.from_payload_by({ value: clamped, enabled: enabled_l }.Signals.Signal, |{ value: cur, enabled }, ev| if (enabled) act_fn(cur, ev) else cur))
					}
				}
				on_focus = drag_state.set_value(|s, focused| { ..s, focused })

				format_v = props.format_value
				val_text = clamped.map(format_v)
				pct_str = clamped.map(|c| "${(FluentControls.frac_from_value_i64(c, domain) * 100.0).to_str()}%")
				thumb_inset = clamped.map(|c| "0,,,${(FluentControls.frac_from_value_i64(c, domain) * 100.0).to_str()}%")
				tooltip_vis = drag_state.signal().map(|s| props.show_value_tooltip and (s.dragging or s.focused))
				tick_path = FluentControls.build_tick_path(domain.min.to_f64(), domain.max.to_f64(), props.tick_frequency.to_f64())

				Primitive.static_box(
					{
						reference: props.reference,
						layout: { dir: Column, w: Pct(100.0) },
						extra_attrs: [Signals.attr("spec-kind", "slider")],
					},
					[
						Signals.when(
							label_l.map(|l| !l.is_empty()),
							|| Primitive.static_text(
								label_l,
								{
									layout: { layout_margin: Primitive.Edges.{ bottom: 4.0 } },
									style: { text_style: "body", color_token: "@text.primary", disabled_color: "@text.disabled", wrap: Wrap },
								},
							),
							|| empty_static_box(),
						),
						Primitive.static_box(
							{
								layout: { dir: Stack, w: Pct(100.0), h: Px(32.0) },
								input: {
									capture_pointer: CaptureOnPress,
									on_pointer_down: Handle(on_track_down),
									on_pointer_move: Handle(on_track_move),
									on_pointer_up: Handle(on_track_up),
								},
								extra_attrs: [Signals.attr_s("cursor", pointer_cursor_sig(enabled_l))],
							},
							[
								Primitive.static_box(
									{
										layout: { pos: Absolute, inset: Primitive.Insets.{ top: Px(14.0), right: Px(0.0), left: Px(0.0) }, h: Px(4.0) },
										paint: { fill_token: "@slider.track", hover_fill: "@slider.track.hover", disabled_fill: "@slider.disabled.track", radius: 2.0 },
									},
									[],
								),
								hosted_ticks_view(props.ticks, tick_path),
								Primitive.static_box(
									{
										layout: { dir: Stack, pos: Absolute, inset: Primitive.Insets.{ top: Px(0.0), right: Px(9.0), bottom: Px(0.0), left: Px(9.0) } },
									},
									[
										Primitive.static_box(
											{
												layout: { pos: Absolute, inset: Primitive.Insets.{ top: Px(14.0), left: Px(0.0) }, h: Px(4.0) },
												paint: { fill_token: "@slider.fill", disabled_fill: "@slider.disabled.fill", radius: 2.0 },
												extra_attrs: [Signals.attr_s("layout-w", pct_str)],
											},
											[],
										),
										Primitive.static_box(
											{
												layout: {
													dir: Stack,
													align: Center,
													justify: Center,
													pos: Absolute,
													layout_margin: Primitive.Edges.{ top: 5.0, left: -11.0 },
													w: Px(22.0),
													h: Px(22.0),
												},
												paint: {
													fill_token: "@slider.thumb.fill",
													border_token: "@slider.thumb.border",
													focus_border: "@stroke.focus.outer",
													border_width: Uniform(1.0),
													radius: 11.0,
												},
												a11y: { role: Role(Slider), value_step: Val(domain.step.to_f64()) },
												input: {
													focusable: FocusableS(enabled_l),
													on_key_down: Handle(on_key),
													on_focus_change: Handle(on_focus),
													on_a11y_action: Handle(on_a11y),
												},
												extra_attrs: [
													Signals.attr_s("layout-inset", thumb_inset),
													Signals.attr_s("a11y-name", label_l),
													Signals.attr_presence("a11y-disabled", disabled_presence(enabled_l)),
													Signals.attr_s("a11y-value-now", clamped.map(|v| v.to_str())),
													Signals.attr("a11y-value-min", domain.min.to_str()),
													Signals.attr("a11y-value-max", domain.max.to_str()),
													Signals.attr_s("a11y-value-text", val_text),
													Signals.attr_presence("a11y-actions", slider_a11y_actions(enabled_l)),
												],
											},
											[
												Primitive.static_shape({
													layout: { w: Px(12.0), h: Px(12.0) },
													shape: { kind: Circle, fill_token: "@slider.thumb.inner", disabled_fill: "@slider.disabled.fill" },
												}),
												Signals.when(tooltip_vis, || hosted_slider_tooltip(val_text), || empty_static_box()),
											],
										),
									],
								),
							],
						),
					],
				)
			},
		)
	}

	## Self-hosted Fluent 2 single-thumb `F64` slider with step quantization,
	## `on_change_committed`, Escape drag cancel, thumb value tooltip, and tick marks.
	hosted_slider_f64 : Signal(ctx, F64), HostedSliderF64Props(ctx) -> Elem(ctx)
	hosted_slider_f64 = |value, props| {
		domain = FluentControls.normalize_range_f64(props.range, props.step, props.large_step, props.precision)
		initial_state : SingleDragStateF64
		initial_state = { dragging: Bool.False, drag_start: domain.min, focused: Bool.False }
		Signals.state(
			initial_state,
			|drag_state| {
				value_l = value.lift()
				label_l = props.label.lift()
				enabled_l = props.enabled.lift()
				on_change_l = props.on_change.lift()
				on_committed_l = match props.on_change_committed {
					Ignore => Ignore
					Handle(h) => Handle(h.lift())
				}
				clamped = value_l.map(|v| FluentControls.clamp_and_snap_f64(v, domain))
				drag_ctx = { value: clamped, state: drag_state.signal(), enabled: enabled_l }.Signals.Signal

				on_track_down =
					drag_state.set_value_by(
						{ value: clamped, enabled: enabled_l }.Signals.Signal,
						|s, { value: cur, enabled }, ev| match ev {
							Ok(ptr) if enabled and ptr.button == 0 => { ..s, dragging: Bool.True, drag_start: cur }
							_ => s
						},
					)
						.also(
							on_change_l.from_payload_by(
								{ value: clamped, enabled: enabled_l }.Signals.Signal,
								|{ value: cur, enabled }, ev| match ev {
									Ok(ptr) if enabled and ptr.button == 0 => FluentControls.value_from_frac_f64(ptr.x_frac, domain)
									_ => cur
								},
							),
						)
				on_track_move = on_change_l.from_payload_by(
					drag_ctx,
					|{ value: cur, state: s, enabled }, ev| match ev {
						Ok(ptr) if enabled and s.dragging => FluentControls.value_from_frac_f64(ptr.x_frac, domain)
						_ => cur
					},
				)
				on_track_up_state = drag_state.set_value(|s, _| { ..s, dragging: Bool.False })
				on_track_up = match on_committed_l {
					Ignore => on_track_up_state
					Handle(commit_h) =>
						commit_h.from_payload_by(drag_ctx, |{ value: cur, .. }, _| cur).also(on_track_up_state)
				}
				on_key = {
					step_fn = |cur, s, ev| match ev {
						Ok(key_ev) if key_ev.key == "Escape" and s.dragging => s.drag_start
						Ok(key_ev) =>
							match FluentControls.step_range_key_f64(RangeF64.{ low: domain.min, high: cur }, HighThumb, key_ev, domain) {
								Ok(r) => r.high
								Err(_) => cur
							}
						Err(_) => cur
					}
					ch = on_change_l.from_payload_by(drag_ctx, |{ value: cur, state: s, enabled }, ev| if (enabled) step_fn(cur, s, ev) else cur)
					cancel_h = drag_state.set_value(
						|s, ev| match ev {
							Ok(key_ev) if key_ev.key == "Escape" and s.dragging => { ..s, dragging: Bool.False }
							_ => s
						},
					)
					match on_committed_l {
						Ignore => ch.also(cancel_h)
						Handle(commit_h) => ch.also(commit_h.from_payload_by(drag_ctx, |{ value: cur, state: s, enabled }, ev| if (enabled) step_fn(cur, s, ev) else cur)).also(cancel_h)
					}
				}
				on_a11y = {
					act_fn = |cur, ev| match ev {
						Ok(act) =>
							match FluentControls.apply_a11y_slider_action_f64(RangeF64.{ low: domain.min, high: cur }, HighThumb, act, domain) {
								Ok(r) => r.high
								Err(_) => cur
							}
						Err(_) => cur
					}
					ch = on_change_l.from_payload_by({ value: clamped, enabled: enabled_l }.Signals.Signal, |{ value: cur, enabled }, ev| if (enabled) act_fn(cur, ev) else cur)
					match on_committed_l {
						Ignore => ch
						Handle(commit_h) => ch.also(commit_h.from_payload_by({ value: clamped, enabled: enabled_l }.Signals.Signal, |{ value: cur, enabled }, ev| if (enabled) act_fn(cur, ev) else cur))
					}
				}
				on_focus = drag_state.set_value(|s, focused| { ..s, focused })

				format_v = props.format_value
				val_text = clamped.map(format_v)
				pct_str = clamped.map(|c| "${(FluentControls.frac_from_value_f64(c, domain) * 100.0).to_str()}%")
				thumb_inset = clamped.map(|c| "0,,,${(FluentControls.frac_from_value_f64(c, domain) * 100.0).to_str()}%")
				tooltip_vis = drag_state.signal().map(|s| props.show_value_tooltip and (s.dragging or s.focused))
				tick_path = FluentControls.build_tick_path(domain.min, domain.max, props.tick_frequency)

				Primitive.static_box(
					{
						reference: props.reference,
						layout: { dir: Column, w: Pct(100.0) },
						extra_attrs: [Signals.attr("spec-kind", "slider")],
					},
					[
						Signals.when(
							label_l.map(|l| !l.is_empty()),
							|| Primitive.static_text(
								label_l,
								{
									layout: { layout_margin: Primitive.Edges.{ bottom: 4.0 } },
									style: { text_style: "body", color_token: "@text.primary", disabled_color: "@text.disabled", wrap: Wrap },
								},
							),
							|| empty_static_box(),
						),
						Primitive.static_box(
							{
								layout: { dir: Stack, w: Pct(100.0), h: Px(32.0) },
								input: {
									capture_pointer: CaptureOnPress,
									on_pointer_down: Handle(on_track_down),
									on_pointer_move: Handle(on_track_move),
									on_pointer_up: Handle(on_track_up),
								},
								extra_attrs: [Signals.attr_s("cursor", pointer_cursor_sig(enabled_l))],
							},
							[
								Primitive.static_box(
									{
										layout: { pos: Absolute, inset: Primitive.Insets.{ top: Px(14.0), right: Px(0.0), left: Px(0.0) }, h: Px(4.0) },
										paint: { fill_token: "@slider.track", hover_fill: "@slider.track.hover", disabled_fill: "@slider.disabled.track", radius: 2.0 },
									},
									[],
								),
								hosted_ticks_view(props.ticks, tick_path),
								Primitive.static_box(
									{
										layout: { dir: Stack, pos: Absolute, inset: Primitive.Insets.{ top: Px(0.0), right: Px(9.0), bottom: Px(0.0), left: Px(9.0) } },
									},
									[
										Primitive.static_box(
											{
												layout: { pos: Absolute, inset: Primitive.Insets.{ top: Px(14.0), left: Px(0.0) }, h: Px(4.0) },
												paint: { fill_token: "@slider.fill", disabled_fill: "@slider.disabled.fill", radius: 2.0 },
												extra_attrs: [Signals.attr_s("layout-w", pct_str)],
											},
											[],
										),
										Primitive.static_box(
											{
												layout: {
													dir: Stack,
													align: Center,
													justify: Center,
													pos: Absolute,
													layout_margin: Primitive.Edges.{ top: 5.0, left: -11.0 },
													w: Px(22.0),
													h: Px(22.0),
												},
												paint: {
													fill_token: "@slider.thumb.fill",
													border_token: "@slider.thumb.border",
													focus_border: "@stroke.focus.outer",
													border_width: Uniform(1.0),
													radius: 11.0,
												},
												a11y: { role: Role(Slider), value_step: Val(domain.step) },
												input: {
													focusable: FocusableS(enabled_l),
													on_key_down: Handle(on_key),
													on_focus_change: Handle(on_focus),
													on_a11y_action: Handle(on_a11y),
												},
												extra_attrs: [
													Signals.attr_s("layout-inset", thumb_inset),
													Signals.attr_s("a11y-name", label_l),
													Signals.attr_presence("a11y-disabled", disabled_presence(enabled_l)),
													Signals.attr_s("a11y-value-now", clamped.map(|v| v.to_str())),
													Signals.attr("a11y-value-min", domain.min.to_str()),
													Signals.attr("a11y-value-max", domain.max.to_str()),
													Signals.attr_s("a11y-value-text", val_text),
													Signals.attr_presence("a11y-actions", slider_a11y_actions(enabled_l)),
												],
											},
											[
												Primitive.static_shape({
													layout: { w: Px(12.0), h: Px(12.0) },
													shape: { kind: Circle, fill_token: "@slider.thumb.inner", disabled_fill: "@slider.disabled.fill" },
												}),
												Signals.when(tooltip_vis, || hosted_slider_tooltip(val_text), || empty_static_box()),
											],
										),
									],
								),
							],
						),
					],
				)
			},
		)
	}

	## Pure-Roc Fluent 2 single-line text field with optional header
	## (4 DIP gap), 32 DIP box, 2 DIP focus/error bottom underline (2 DIP all sides in HC),
	## snapped transitions, focused clear button (`U+E894`), and validation feedback.
	text_field : Signal(ctx, Str), TextFieldProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	text_field = |value, props, tokens| text_field_view(value, props, Bool.True, tokens)

	## Self-hosted Fluent 2 single-line text field wrapped in a single outer `prim-box`
	## element, driven by host `@field.*` and `@text.*` tokens with optional leading/trailing
	## adornments, `PasswordRevealMode`, clear button, `max_length` character counter,
	## 4-tone feedback chrome, `on_blur`, and `on_submit`.
	hosted_text_field : Signal(ctx, Str), TextFieldProps(ctx) -> Elem(ctx)
	hosted_text_field = |value, props| {
		is_invalid = props.feedback.map(|fb| FluentControls.is_feedback_invalid(fb))
		has_custom_adornment = match (props.leading, props.trailing) {
			(Custom(_), _) | (_, Custom(_)) => Bool.True
			_ => Bool.False
		}
		inner_body = hosted_text_field_body(value, props)
		content = if has_custom_adornment {
			var $row = List.with_capacity(3)
			match props.leading {
				Custom(el) => {
					$row = $row.append(el)
				}
				_ => {}
			}
			$row = $row.append(inner_body)
			match props.trailing {
				Custom(el) => {
					$row = $row.append(el)
				}
				_ => {}
			}
			Primitive.static_box(
				{ layout: { dir: Row, align: Center, gap: 6.0, w: Pct(100.0) } },
				$row,
			)
		} else {
			inner_body
		}
		Primitive.static_box(
			{
				reference: props.reference,
				layout: FluentControls.control_width_layout(props.width),
				a11y: { read_only: props.read_only, required: props.required },
				extra_attrs: [
					Signals.attr("spec-kind", "text-field"),
					Signals.attr_presence("a11y-name", optional_str_sig(props.label)),
					Signals.attr_presence("a11y-disabled", disabled_presence(props.enabled)),
					Signals.attr_presence("a11y-invalid", true_presence(is_invalid)),
				],
			},
			[content],
		)
	}

	## Pure-Roc Fluent 2 multiline text area supporting `ReadOnly`
	## and `Editable` modes, `AutoRows` / `Fixed` / `Fill` height sizing, optional
	## header label, validation feedback, and `reference` forwarding.
	text_area : Signal(ctx, Str), TextAreaProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	text_area = |value, props, tokens| text_area_view(value, props, Bool.True, tokens)

	## Self-hosted Fluent 2 multiline text area wrapped in a single outer `prim-box`
	## element, driven by host `@field.*` and `@text.*` tokens (0 `with_system_facts`, focus-only `Signals.state`).
	hosted_text_area : Signal(ctx, Str), TextAreaProps(ctx) -> Elem(ctx)
	hosted_text_area = |value, props| {
		editable = match props.mode {
			ReadOnly => Bool.False
			Editable(_) => Bool.True
		}
		outer_layout = match props.height {
			Fill => Primitive.Layout.{ dir: Column, w: Pct(100.0), h: Pct(100.0), grow: 1.0, min_h: Px(60.0) }
			AutoRows | Fixed(_) => Primitive.Layout.{ dir: Column, w: Pct(100.0) }
		}
		is_invalid = props.feedback.map(|fb| FluentControls.is_feedback_invalid(fb))
		Primitive.static_box(
			{
				reference: props.reference,
				layout: outer_layout,
				a11y: { read_only: !editable },
				extra_attrs: [
					Signals.attr("spec-kind", "text-area"),
					Signals.attr("editable", bool_word(editable)),
					Signals.attr("height", FluentControls.control_height_word(props.height)),
					Signals.attr("rows", props.rows.to_str()),
					Signals.attr_presence("a11y-name", optional_str_sig(props.label)),
					Signals.attr_presence("a11y-disabled", disabled_presence(props.enabled)),
					Signals.attr_presence("a11y-invalid", true_presence(is_invalid)),
				],
			},
			[hosted_text_area_body(value, props, PlainTextArea)],
		)
	}

	## Self-hosted Fluent 2 monospace code editor with reactive theme-aware syntax
	## highlighting via `edit-spans` (resolved against live `FluentTokens.Tokens`).
	hosted_code_area : Signal(ctx, Str), CodeAreaProps(ctx) -> Elem(ctx)
	hosted_code_area = |value, props| with_tokens(
		|tokens, facts_attr| {
			value_l = value.lift()
			lifted_props : TextAreaProps(_)
			lifted_props = {
				label: props.label.lift(),
				rows: props.rows,
				height: props.height,
				enabled: props.enabled.lift(),
				mode: match props.mode {
					ReadOnly => ReadOnly
					Editable(h) => Editable(h.lift())
				},
				reference: props.reference,
				feedback: props.feedback.lift(),
			}
			editable = match lifted_props.mode {
				ReadOnly => Bool.False
				Editable(_) => Bool.True
			}
			outer_layout = match lifted_props.height {
				Fill => Primitive.Layout.{ dir: Column, w: Pct(100.0), h: Pct(100.0), grow: 1.0, min_h: Px(60.0) }
				AutoRows | Fixed(_) => Primitive.Layout.{ dir: Column, w: Pct(100.0) }
			}
			is_invalid = lifted_props.feedback.map(|fb| FluentControls.is_feedback_invalid(fb))
			Primitive.static_box(
				{
					reference: lifted_props.reference,
					layout: outer_layout,
					a11y: { read_only: !editable },
					extra_attrs: [
						facts_attr,
						Signals.attr("spec-kind", "code-area"),
						Signals.attr("editable", bool_word(editable)),
						Signals.attr("height", FluentControls.control_height_word(lifted_props.height)),
						Signals.attr("rows", lifted_props.rows.to_str()),
						Signals.attr_presence("a11y-name", optional_str_sig(lifted_props.label)),
						Signals.attr_presence("a11y-disabled", disabled_presence(lifted_props.enabled)),
						Signals.attr_presence("a11y-invalid", true_presence(is_invalid)),
					],
				},
				[hosted_text_area_body(value_l, lifted_props, CodeAreaEditor({ highlight: props.highlight, tokens, line_numbers: props.line_numbers }))],
			)
		},
	)

	## Pure-Roc Fluent 2 standalone Segoe Fluent Icons vector glyph colored by semantic tone.
	icon : IconProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	icon = |props, tokens| {
		clamped_size = props.size.max(8).min(256).to_f32()
		a11y = match props.description {
			Decorative => Signals.const(Primitive.A11y.{})
			Described({ label, details }) => { label, details }.Signals.Signal.map(
				|{ label: name, details: description }| Primitive.A11y.{
					role: Role(Image),
					name,
					description,
				},
			)
		}
		glyph_style = { tone: props.tone, tokens }.Signals.Signal.map(
			|{ tone, tokens: t }| Primitive.TextPaint.{
				font_family: "Segoe Fluent Icons",
				font_size: clamped_size,
				font_weight: 400,
				color: icon_tone_color(t, tone),
				align: Center,
				wrap: NoWrap,
			},
		)
		Primitive.box(
			{
				layout: Signals.const(
					Primitive.Layout.{
						dir: Stack,
						align: Center,
						justify: Center,
						w: Px(clamped_size),
						h: Px(clamped_size),
						shrink: 0.0,
					},
				),
				a11y,
				extra_attrs: [Signals.attr("spec-kind", "icon")].concat(props.extra_attrs),
			},
			[
				Primitive.text(props.glyph.map(glyph_to_str), { style: glyph_style }),
			],
		)
	}

	## Self-hosted Fluent 2 standalone icon as a single `prim-box` driven by host
	## `@text.*` semantic tokens (0 `with_system_facts`, 0 `Signals.state`).
	hosted_icon : IconProps(ctx) -> Elem(ctx)
	hosted_icon = |props| {
		clamped_size = props.size.max(8).min(256).to_f32()
		a11y_attrs = match props.description {
			Decorative => []
			Described({ label, details }) => [
				Signals.attr("a11y-role", "image"),
				Signals.attr_presence("a11y-name", optional_str_sig(label)),
				Signals.attr_presence("a11y-description", optional_str_sig(details)),
			]
		}
		Primitive.static_box(
			{
				layout: {
					dir: Stack,
					align: Center,
					justify: Center,
					w: Px(clamped_size),
					h: Px(clamped_size),
					shrink: 0.0,
				},
				extra_attrs: [Signals.attr("spec-kind", "icon")]
					.concat(a11y_attrs)
					.concat(props.extra_attrs),
			},
			[
				Primitive.static_text(
					props.glyph.map(FluentControls.glyph_to_str),
					{
						style: {
							font_family: "Segoe Fluent Icons",
							font_size: clamped_size,
							color: host_default_text_color_rgba,
							align: Center,
							wrap: NoWrap,
						},
						extra_attrs: [Signals.attr_s("color", props.tone.map(semantic_text_token))],
					},
				),
			],
		)
	}

	## Pure-Roc Fluent 2 two-state checkbox with 20x20 box, radius 4,
	## 1 DIP stroke, accent check SVG path, 8 DIP gap, 32 DIP min-height, and `Role::CheckBox`.
	checkbox : Signal(ctx, Str), CheckBoxProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	checkbox = |title, props, tokens| checkbox_view(
		title,
		props.checked.map(|c| if (c) Checked else Unchecked),
		props.on_change,
		props.enabled,
		props.on_system_facts,
		tokens,
	)

	## Self-hosted Fluent 2 two-state checkbox driven by host `@checkbox.*`
	## and `@accent.*` tokens with native state inheritance (0 `with_system_facts`, 0 `Signals.state`).
	hosted_checkbox : Signal(ctx, Str), CheckBoxProps(ctx) -> Elem(ctx)
	hosted_checkbox = |title, props| hosted_checkbox_view(
		title,
		props.checked.map(|c| if (c) Checked else Unchecked),
		props.on_change,
		props.enabled,
	)

	## Pure-Roc Fluent 2 tri-state aggregate checkbox sending `False`
	## from `Checked` and `True` from `Unchecked` or `Mixed`.
	aggregate_checkbox : Signal(ctx, Str), AggregateCheckBoxProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	aggregate_checkbox = |title, props, tokens| checkbox_view(
		title,
		props.state,
		props.on_change,
		props.enabled,
		props.on_system_facts,
		tokens,
	)

	## Self-hosted Fluent 2 tri-state aggregate checkbox driven by host
	## `@checkbox.*` and `@accent.*` tokens (0 `with_system_facts`, 0 `Signals.state`).
	hosted_aggregate_checkbox : Signal(ctx, Str), AggregateCheckBoxProps(ctx) -> Elem(ctx)
	hosted_aggregate_checkbox = |title, props| hosted_checkbox_view(
		title,
		props.state,
		props.on_change,
		props.enabled,
	)

	## Pure-Roc Fluent 2 toggle switch with 40x20 pill track,
	## 12/14/17x14 animated knob, 12 DIP gap, 32 DIP min-height, and `Role::CheckBox`.
	toggle_switch : Signal(ctx, Str), ToggleSwitchProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	toggle_switch = |title, props, tokens| Signals.state(
		{ hovered: Bool.False, pressed: Bool.False, focused: Bool.False },
		|local| {
			title_l = title.lift()
			checked_l = props.checked.lift()
			enabled_l = props.enabled.lift()
			tokens_l = tokens.lift()
			on_change_l = props.on_change.lift()

			on_hover = local.set_value(|s, hovered| { ..s, hovered })
			on_focus = local.set_value(|s, focused| { ..s, focused })
			on_down = local.set_value(|s, ev| if (ev.is_ok()) { ..s, pressed: Bool.True } else s)
			on_up = local.set_value(|s, _| { ..s, pressed: Bool.False })

			on_click_raw = on_change_l.from_payload_by(
				{ checked: checked_l, enabled: enabled_l }.Signals.Signal,
				|{ checked, enabled }, _| if (enabled) !checked else checked,
			)

			visual = { local: local.signal(), checked: checked_l, enabled: enabled_l, tokens: tokens_l }.Signals.Signal
			root_paint = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
				|{ local: s, enabled, tokens: t }| Primitive.Paint.{
					border_color: if (s.focused) Color(t.focus_outer) else NoBorder,
					border_width: if (s.focused) Uniform(2.0) else Uniform(0.0),
					radius: 7.0,
					cursor: if (enabled) Pointer else Default,
				},
			)
			track_layout = visual.map(
				|{ local: s, checked, enabled, tokens: t }| {
					vs = control_visual_state(enabled, s.hovered, s.pressed)
					has_border = !checked or t.high_contrast
					base_pad = match vs {
						Pressed => 2.0
						Hover => 2.0
						Rest | Disabled => 3.0
					}
					pad_x = if (has_border) base_pad else base_pad + 1.0
					Primitive.Layout.{
						dir: Row,
						align: Center,
						justify: if (checked) End else Start,
						pad: Primitive.Edges.{ top: 0.0, right: pad_x, bottom: 0.0, left: pad_x },
						w: Px(40.0),
						h: Px(20.0),
						shrink: 0.0,
					}
				},
			)
			track_paint = visual.map(
				|{ local: s, checked, enabled, tokens: t }| {
					vs = control_visual_state(enabled, s.hovered, s.pressed)
					st = toggle_switch_state_tokens(t, checked, vs)
					has_border = !checked or t.high_contrast
					Primitive.Paint.{
						fill: if (st.track_fill.a > 0) Color(st.track_fill) else NoFill,
						border_color: if (has_border and st.track_border.a > 0) Color(st.track_border) else NoBorder,
						border_width: Uniform(if (has_border) 1.0 else 0.0),
						radius: 10.0,
						transitions: motion_transitions(t.reduced_motion, [{ prop: "fill", duration_ms: FluentTokens.control_faster_ms, ease: Linear }]),
					}
				},
			)
			knob_layout = { local: local.signal(), enabled: enabled_l }.Signals.Signal.map(
				|{ local: s, enabled }| {
					(kw, kh) = match control_visual_state(enabled, s.hovered, s.pressed) {
						Pressed => (17.0, 14.0)
						Hover => (14.0, 14.0)
						Rest | Disabled => (12.0, 12.0)
					}
					Primitive.Layout.{
						w: Px(kw),
						h: Px(kh),
						shrink: 0.0,
					}
				},
			)
			knob_paint = visual.map(
				|{ local: s, checked, enabled, tokens: t }| {
					vs = control_visual_state(enabled, s.hovered, s.pressed)
					st = toggle_switch_state_tokens(t, checked, vs)
					Primitive.Paint.{
						fill: Color(st.knob),
						radius: 7.0,
						transitions: motion_transitions(
							t.reduced_motion,
							[
								{ prop: "width", duration_ms: FluentTokens.control_faster_ms, ease: EaseOut },
								{ prop: "height", duration_ms: FluentTokens.control_faster_ms, ease: EaseOut },
							],
						),
					}
				},
			)
			label_style = visual.map(
				|{ local: s, checked, enabled, tokens: t }| {
					vs = control_visual_state(enabled, s.hovered, s.pressed)
					st = toggle_switch_state_tokens(t, checked, vs)
					text_paint_from_preset(t.typography.body, st.label, Start, Wrap)
				},
			)
			a11y = { title: title_l, checked: checked_l, enabled: enabled_l }.Signals.Signal.map(
				|{ title: name, checked, enabled }| Primitive.A11y.{
					role: Role(CheckBox),
					name,
					checked: Checked(if (checked) Checked else Unchecked),
					disabled: !enabled,
					actions: if (enabled) [Click, Focus] else [],
				},
			)
			Primitive.box(
				{
					layout: Signals.const(
						Primitive.Layout.{
							dir: Row,
							gap: 12.0,
							align: Center,
							min_h: Px(32.0),
						},
					),
					paint: root_paint,
					a11y,
					input: {
						focusable: enabled_l,
						on_click: OnClickRaw(on_click_raw),
						on_hover_change: Handle(on_hover),
						on_focus_change: Handle(on_focus),
						on_pointer_down: Handle(on_down),
						on_pointer_up: Handle(on_up),
					},
					extra_attrs: [Signals.attr("spec-kind", "toggle-switch")].concat(system_facts_attrs(props.on_system_facts)),
				},
				[
					Primitive.box(
						{ layout: track_layout, paint: track_paint },
						[Primitive.box({ layout: knob_layout, paint: knob_paint }, [])],
					),
					Primitive.text(title_l, { layout: Signals.const(Primitive.Layout.{ shrink: 1.0 }), style: label_style }),
				],
			)
		},
	)

	## Self-hosted Fluent 2 toggle switch driven by host `@toggle.*`
	## and `@accent.*` tokens with native state inheritance (0 `with_system_facts`, 0 `Signals.state`).
	hosted_toggle_switch : Signal(ctx, Str), ToggleSwitchProps(ctx) -> Elem(ctx)
	hosted_toggle_switch = |title, props| {
		on_click_raw = props.on_change.from_payload_by(
			{ checked: props.checked, enabled: props.enabled }.Signals.Signal,
			|{ checked, enabled }, _| if (enabled) !checked else checked,
		)
		off_track = Primitive.static_box(
			{
				layout: {
					dir: Row,
					align: Center,
					justify: Start,
					pad: Primitive.Edges.{ top: 0.0, right: 3.0, bottom: 0.0, left: 3.0 },
					w: Px(40.0),
					h: Px(20.0),
					shrink: 0.0,
				},
				paint: {
					fill_token: "@toggle.off.fill",
					hover_fill: "@control.alt.tertiary",
					pressed_fill: "@control.alt.quaternary",
					disabled_fill: "@subtle.disabled",
					border_token: "@toggle.off.border",
					hover_border: "@toggle.off.border",
					pressed_border: "@toggle.off.border",
					disabled_border: "@stroke.control.strong.disabled",
					border_width: Uniform(1.0),
					radius: 10.0,
				},
				extra_attrs: [Signals.attr("state-inherit", "parent")],
			},
			[
				Primitive.static_box(
					{
						layout: { w: Px(12.0), h: Px(12.0), shrink: 0.0 },
						paint: {
							fill_token: "@toggle.off.knob",
							disabled_fill: "@text.disabled",
							radius: 6.0,
						},
						extra_attrs: [Signals.attr("state-inherit", "parent")],
					},
					[],
				),
			],
		)
		on_track = Primitive.static_box(
			{
				layout: {
					dir: Row,
					align: Center,
					justify: End,
					pad: Primitive.Edges.{ top: 0.0, right: 4.0, bottom: 0.0, left: 4.0 },
					w: Px(40.0),
					h: Px(20.0),
					shrink: 0.0,
				},
				paint: {
					fill_token: "@toggle.on.fill",
					hover_fill: "@accent.secondary",
					pressed_fill: "@accent.tertiary",
					disabled_fill: "@accent.disabled",
					border_token: "@toggle.on.fill",
					hover_border: "@accent.secondary",
					pressed_border: "@accent.tertiary",
					disabled_border: "@accent.disabled",
					border_width: Uniform(1.0),
					radius: 10.0,
				},
				extra_attrs: [Signals.attr("state-inherit", "parent")],
			},
			[
				Primitive.static_box(
					{
						layout: { w: Px(12.0), h: Px(12.0), shrink: 0.0 },
						paint: {
							fill_token: "@toggle.on.knob",
							disabled_fill: "@text.on-accent.disabled",
							radius: 6.0,
						},
						extra_attrs: [Signals.attr("state-inherit", "parent")],
					},
					[],
				),
			],
		)
		Primitive.static_box(
			{
				layout: {
					dir: Row,
					gap: 12.0,
					pad: Primitive.Edges.{ top: 0.0, right: 6.0, bottom: 0.0, left: 6.0 },
					align: Center,
					shrink: 0.0,
					min_h: Px(32.0),
				},
				paint: {
					border_token: "@subtle.transparent",
					focus_border: "@stroke.focus.outer",
					border_width: Uniform(1.0),
					radius: 7.0,
				},
				a11y: { role: Role(CheckBox) },
				input: {
					focusable: FocusableS(props.enabled),
					capture_pointer: CaptureOnPress,
					on_click: OnClickRaw(on_click_raw),
				},
				extra_attrs: [
					Signals.attr("spec-kind", "toggle-switch"),
					Signals.attr_presence("a11y-name", optional_str_sig(title)),
					Signals.attr_s("a11y-checked", props.checked.map(bool_word)),
					Signals.attr_presence("a11y-disabled", disabled_presence(props.enabled)),
					Signals.attr_presence("a11y-actions", click_focus_actions(props.enabled)),
					Signals.attr_s("cursor", pointer_cursor_sig(props.enabled)),
				],
			},
			[
				Signals.when(props.checked, || on_track, || off_track),
				Primitive.static_text(
					title,
					{
						layout: { shrink: 1.0 },
						style: {
							text_style: "body",
							color_token: "@text.primary",
							disabled_color: "@text.disabled",
							align: Start,
							wrap: Wrap,
						},
					},
				),
			],
		)
	}

	## Pure-Roc Fluent 2 radio button group with optional header,
	## 20x20 circles, 8 DIP label gap, wrapping arrow-key navigation, and `Role::Group` + `Role::Radio`.
	radio_group : RadioGroupProps(ctx), List(RadioItem(ctx)), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	radio_group = |props, items, tokens| {
		items_enabled = items.fold(
			Signals.const([]),
			|acc, item| { list: acc, enabled: item.enabled }.Signals.Signal.map(
				|{ list, enabled }| list.append({ key: item.key, enabled }),
			),
		)
		has_label = props.label.map(|s| !s.is_empty())
		header_elem = Signals.when(
			has_label,
			|| Primitive.text(
				props.label,
				{
					style: { enabled: props.enabled, tokens }.Signals.Signal.map(
						|{ enabled, tokens: t }|
							text_paint_from_preset(
								t.typography.body,
								if (enabled) t.radio.header else t.radio.header_disabled,
								Start,
								Wrap,
							),
					),
				},
			),
			|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
		)
		radio_nodes = fresh_map(
			items,
			|item| radio_item_view(
				item,
				props.selected,
				props.enabled,
				items_enabled,
				props.on_select,
				tokens,
			),
		)
		Primitive.box(
			{
				layout: Signals.const(Primitive.Layout.{ dir: Column, gap: 8.0 }),
				a11y: { label: props.label, enabled: props.enabled }.Signals.Signal.map(
					|{ label: name, enabled }| Primitive.A11y.{
						role: Role(Group),
						name,
						disabled: !enabled,
					},
				),
				extra_attrs: [
					Signals.attr("spec-kind", "radio-group"),
					Signals.attr_s("spec-selected", props.selected),
				].concat(props.extra_attrs),
			},
			[header_elem].concat(radio_nodes),
		)
	}

	## Self-hosted Fluent 2 radio button group driven by host `@accent.*`
	## and `@control.alt.*` tokens (0 `with_system_facts`, 0 `Signals.state`).
	hosted_radio_group : RadioGroupProps(ctx), List(RadioItem(ctx)) -> Elem(ctx)
	hosted_radio_group = |props, items| {
		items_enabled = items.fold(
			Signals.const([]),
			|acc, item| { list: acc, enabled: item.enabled }.Signals.Signal.map(
				|{ list, enabled }| list.append({ key: item.key, enabled }),
			),
		)
		has_label = props.label.map(|s| !s.is_empty())
		header_elem = Signals.when(
			has_label,
			|| Primitive.static_text(
				props.label,
				{
					style: {
						text_style: "body",
						color_token: "@text.primary",
						disabled_color: "@text.disabled",
						align: Start,
						wrap: Wrap,
					},
				},
			),
			|| empty_static_box(),
		)
		radio_nodes = fresh_map(
			items,
			|item| hosted_radio_item_view(
				item,
				props.selected,
				props.enabled,
				items_enabled,
				props.on_select,
			),
		)
		Primitive.static_box(
			{
				layout: { dir: Column, gap: 8.0, fill_w: Bool.True },
				a11y: { role: Role(Group) },
				extra_attrs: [
					Signals.attr("spec-kind", "radio-group"),
					Signals.attr_s("spec-selected", props.selected),
					Signals.attr_presence("a11y-name", optional_str_sig(props.label)),
					Signals.attr_presence("a11y-disabled", disabled_presence(props.enabled)),
				].concat(props.extra_attrs),
			},
			[header_elem].concat(radio_nodes),
		)
	}

	## Pure-Roc Fluent 2 single-thumb slider with optional header,
	## 4 DIP rail (2 DIP HC), active track, centered 22 DIP thumb over `9..(W-9)`,
	## pointer drag, keyboard stepping, and UIA `Role::Slider` actions.
	slider : Signal(ctx, I32), SliderProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	slider = |value, props, tokens| {
		domain = normalize_range(props.range, props.step)
		Signals.state(
			{
				dragging: Bool.False,
				hovered_track: Bool.False,
				hovered_thumb: Bool.False,
				focused: Bool.False,
			},
			|local| {
				value_l = value.lift()
				label_l = props.label.lift()
				enabled_l = props.enabled.lift()
				tokens_l = tokens.lift()
				on_change_l = props.on_change.lift()

				clamped = value_l.map(|v| v.max(domain.min).min(domain.max))
				drag_ctx = { value: clamped, local: local.signal(), enabled: enabled_l }.Signals.Signal

				on_focus = local.set_value(|s, focused| { ..s, focused })
				on_track_hover = local.set_value(|s, hovered_track| { ..s, hovered_track })
				on_thumb_hover = local.set_value(|s, hovered_thumb| { ..s, hovered_thumb })
				on_track_down =
					local.set_value_by(
						enabled_l,
						|s, enabled, ev| match ev {
							Ok(ptr) if enabled and ptr.button == 0 => { ..s, dragging: Bool.True }
							_ => s
						},
					)
						.also(
							on_change_l.from_payload_by(
								{ value: clamped, enabled: enabled_l }.Signals.Signal,
								|{ value: current, enabled }, ev| match ev {
									Ok(ptr) if enabled and ptr.button == 0 => value_from_frac(ptr.x_frac, domain)
									_ => current
								},
							),
						)
				on_track_move = on_change_l.from_payload_by(
					drag_ctx,
					|{ value: current, local: s, enabled }, ev| match ev {
						Ok(ptr) if enabled and s.dragging => value_from_frac(ptr.x_frac, domain)
						_ => current
					},
				)
				on_track_up = local.set_value(|s, _| { ..s, dragging: Bool.False })

				on_key = on_change_l.from_payload_by(
					{ value: clamped, enabled: enabled_l }.Signals.Signal,
					|{ value: current, enabled }, ev| match ev {
						Ok(key_ev) if enabled => step_slider_key(current, key_ev, domain) ?? current
						_ => current
					},
				)
				on_a11y = on_change_l.from_payload_by(
					{ value: clamped, enabled: enabled_l }.Signals.Signal,
					|{ value: current, enabled }, ev| match ev {
						Ok(act) if enabled => apply_a11y_single_slider_action(current, act, domain) ?? current
						_ => current
					},
				)

				has_label = label_l.map(|s| !s.is_empty())
				label_elem = Signals.when(
					has_label,
					|| Primitive.text(
						label_l,
						{
							style: { enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
								|{ enabled, tokens: t }|
									text_paint_from_preset(
										t.typography.body,
										if (enabled) t.slider.label else t.slider.disabled_label,
										Start,
										Wrap,
									),
							),
						},
					),
					|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
				)

				rail_layout = tokens_l.map(
					|t| Primitive.Layout.{
						pos: Absolute,
						inset: Primitive.Insets.{ top: Px(if (t.high_contrast) 15.0 else 14.0), right: Px(0.0), left: Px(0.0) },
						h: Px(if (t.high_contrast) 2.0 else 4.0),
					},
				)
				rail_paint = { enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
					|{ enabled, tokens: t }| Primitive.Paint.{
						fill: Color(if (enabled) t.slider.track else t.slider.disabled_track),
						radius: if (t.high_contrast) 1.0 else 2.0,
					},
				)

				active_rail_layout = clamped.map(
					|current| {
						pct = frac_from_value(current, domain) * 100.0
						Primitive.Layout.{
							pos: Absolute,
							inset: Primitive.Insets.{ top: Px(14.0), left: Px(0.0) },
							layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 0.0, left: -9.0 },
							w: Pct(pct),
							h: Px(4.0),
						}
					},
				)
				active_rail_paint = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
					|{ local: s, enabled, tokens: t }| {
						color = if !enabled {
							t.slider.disabled_active
						} else if s.dragging {
							t.slider.active_pressed
						} else if s.hovered_track or s.hovered_thumb {
							t.slider.active_hover
						} else {
							t.slider.active
						}
						Primitive.Paint.{ fill: Color(color), radius: 2.0 }
					},
				)

				thumb_layout = clamped.map(
					|current| {
						pct = frac_from_value(current, domain) * 100.0
						Primitive.Layout.{
							dir: Stack,
							align: Center,
							justify: Center,
							pos: Absolute,
							inset: Primitive.Insets.{ top: Px(0.0), left: Pct(pct) },
							layout_margin: Primitive.Edges.{ top: 5.0, right: 0.0, bottom: 0.0, left: -11.0 },
							w: Px(22.0),
							h: Px(22.0),
						}
					},
				)
				thumb_paint = { enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
					|{ enabled, tokens: t }| Primitive.Paint.{
						fill: Color(if (enabled) t.slider.thumb_outer else t.slider.disabled_thumb),
						border_color: Color(if (enabled) t.slider.thumb_border else t.slider.disabled_thumb),
						border_width: Uniform(1.0),
						radius: 11.0,
						cursor: if (enabled) EwResize else Default,
					},
				)
				inner_dot = Primitive.shape({
					layout: Signals.const(Primitive.Layout.{ w: Px(12.0), h: Px(12.0) }),
					shape: { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
						|{ local: s, enabled, tokens: t }| {
							(scale, duration_ms, color) = if !enabled {
								(1.167, FluentTokens.control_fast_ms, t.slider.disabled_active)
							} else if s.dragging {
								(0.71, FluentTokens.control_normal_ms, t.slider.thumb_inner_pressed)
							} else if s.hovered_thumb or s.focused {
								(1.167, FluentTokens.control_normal_ms, t.slider.thumb_inner_hover)
							} else {
								(0.86, FluentTokens.control_fast_ms, t.slider.thumb_inner)
							}
							Primitive.ShapePaint.{
								kind: Circle,
								fill: Color(color),
								scale,
								transitions: motion_transitions(t.reduced_motion, [{ prop: "scale", duration_ms, ease: EaseOut }]),
							}
						},
					),
				})
				thumb = Primitive.box(
					{
						layout: thumb_layout,
						paint: thumb_paint,
						input: {
							on_hover_change: Handle(on_thumb_hover),
						},
					},
					[inner_dot],
				)

				travel_overlay = Primitive.box(
					{
						layout: Signals.const(
							Primitive.Layout.{
								dir: Stack,
								pos: Absolute,
								inset: Primitive.Insets.{ top: Px(0.0), right: Px(9.0), bottom: Px(0.0), left: Px(9.0) },
							},
						),
						input: {
							capture_pointer: CaptureOnPress,
							on_pointer_down: Handle(on_track_down),
							on_pointer_move: Handle(on_track_move),
							on_pointer_up: Handle(on_track_up),
						},
					},
					[
						Primitive.box({ layout: active_rail_layout, paint: active_rail_paint }, []),
						thumb,
					],
				)

				track_paint = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
					|{ local: s, enabled, tokens: t }| Primitive.Paint.{
						border_color: if (s.focused) Color(t.focus_outer) else NoBorder,
						border_width: if (s.focused) Uniform(2.0) else Uniform(0.0),
						radius: 4.0,
						cursor: if (enabled) Pointer else Default,
					},
				)
				track = Primitive.box(
					{
						layout: Signals.const(
							Primitive.Layout.{
								dir: Stack,
								w: Pct(100.0),
								h: Px(32.0),
							},
						),
						paint: track_paint,
						input: {
							capture_pointer: CaptureOnPress,
							on_hover_change: Handle(on_track_hover),
							on_pointer_down: Handle(on_track_down),
							on_pointer_move: Handle(on_track_move),
							on_pointer_up: Handle(on_track_up),
						},
					},
					[
						Primitive.box({ layout: rail_layout, paint: rail_paint }, []),
						travel_overlay,
					],
				)

				root_a11y = { value: clamped, label: label_l, enabled: enabled_l }.Signals.Signal.map(
					|{ value: current, label: name, enabled }| Primitive.A11y.{
						role: Role(Slider),
						name,
						disabled: !enabled,
						value_now: Val(current.to_f64()),
						value_min: Val(domain.min.to_f64()),
						value_max: Val(domain.max.to_f64()),
						value_step: Val(domain.step.to_f64()),
						value_text: current.to_str(),
						actions: if (enabled) [Focus, SetValue, Increment, Decrement] else [],
					},
				)

				Primitive.box(
					{
						reference: props.reference,
						layout: Signals.const(Primitive.Layout.{ dir: Column, gap: 4.0, w: Pct(100.0) }),
						a11y: root_a11y,
						input: {
							focusable: enabled_l,
							on_focus_change: Handle(on_focus),
							on_key_down: Handle(on_key),
							on_a11y_action: Handle(on_a11y),
						},
						extra_attrs: [Signals.attr("spec-kind", "slider")].concat(system_facts_attrs(props.on_system_facts)),
					},
					match props.label_visibility {
						Visible => [label_elem, track]
						AccessibleOnly => [track]
					},
				)
			},
		)
	}

	## Self-hosted Fluent 2 single-thumb slider driven by host `@slider.*`
	## tokens and native state paint (0 `with_system_facts`, drag-only `Signals.state`).
	hosted_slider : Signal(ctx, I32), SliderProps(ctx) -> Elem(ctx)
	hosted_slider = |value, props| {
		domain = normalize_range(props.range, props.step)
		Signals.state(
			Bool.False,
			|dragging| {
				value_l = value.lift()
				label_l = props.label.lift()
				enabled_l = props.enabled.lift()
				on_change_l = props.on_change.lift()

				clamped = value_l.map(|v| v.max(domain.min).min(domain.max))
				drag_ctx = { value: clamped, dragging: dragging.signal(), enabled: enabled_l }.Signals.Signal

				on_track_down =
					dragging.set_value_by(
						enabled_l,
						|is_drag, enabled, ev| match ev {
							Ok(ptr) if enabled and ptr.button == 0 => Bool.True
							_ => is_drag
						},
					)
						.also(
							on_change_l.from_payload_by(
								{ value: clamped, enabled: enabled_l }.Signals.Signal,
								|{ value: current, enabled }, ev| match ev {
									Ok(ptr) if enabled and ptr.button == 0 => value_from_frac(ptr.x_frac, domain)
									_ => current
								},
							),
						)
				on_track_move = on_change_l.from_payload_by(
					drag_ctx,
					|{ value: current, dragging: is_drag, enabled }, ev| match ev {
						Ok(ptr) if enabled and is_drag => value_from_frac(ptr.x_frac, domain)
						_ => current
					},
				)
				on_track_up = dragging.set_value(|_, _| Bool.False)

				on_key = on_change_l.from_payload_by(
					{ value: clamped, enabled: enabled_l }.Signals.Signal,
					|{ value: current, enabled }, ev| match ev {
						Ok(key_ev) if enabled => step_slider_key(current, key_ev, domain) ?? current
						_ => current
					},
				)
				on_a11y = on_change_l.from_payload_by(
					{ value: clamped, enabled: enabled_l }.Signals.Signal,
					|{ value: current, enabled }, ev| match ev {
						Ok(act) if enabled => apply_a11y_single_slider_action(current, act, domain) ?? current
						_ => current
					},
				)

				has_label = label_l.map(|s| !s.is_empty())
				label_elem = Signals.when(
					has_label,
					|| Primitive.static_text(
						label_l,
						{
							style: {
								text_style: "body",
								color_token: "@text.primary",
								disabled_color: "@text.disabled",
								align: Start,
								wrap: Wrap,
							},
						},
					),
					|| empty_static_box(),
				)

				pct_str = clamped.map(|current| "${(frac_from_value(current, domain) * 100.0).to_str()}%")
				thumb_inset = clamped.map(|current| "0,,,${(frac_from_value(current, domain) * 100.0).to_str()}%")
				dot_scale = { dragging: dragging.signal(), enabled: enabled_l }.Signals.Signal.map(
					|{ dragging: is_drag, enabled }| if (!enabled) "1.167" else if (is_drag) "0.71" else "0.86",
				)

				inner_dot = Primitive.static_shape({
					layout: { w: Px(12.0), h: Px(12.0) },
					shape: {
						kind: Circle,
						fill_token: "@slider.thumb.inner",
						hover_fill: "@slider.thumb.inner.hover",
						pressed_fill: "@slider.thumb.inner.pressed",
						disabled_fill: "@slider.disabled.fill",
						transitions: [{ prop: "scale", duration_ms: FluentTokens.control_fast_ms, ease: EaseOut }],
					},
					extra_attrs: [
						Signals.attr("state-inherit", "parent"),
						Signals.attr_s("scale", dot_scale),
					],
				})
				thumb = Primitive.static_box(
					{
						layout: {
							dir: Stack,
							align: Center,
							justify: Center,
							pos: Absolute,
							layout_margin: Primitive.Edges.{ top: 5.0, right: 0.0, bottom: 0.0, left: -11.0 },
							w: Px(22.0),
							h: Px(22.0),
						},
						paint: {
							fill_token: "@slider.thumb.fill",
							disabled_fill: "@slider.thumb.fill",
							border_token: "@slider.thumb.border",
							disabled_border: "@slider.thumb.fill",
							border_width: Uniform(1.0),
							radius: 11.0,
						},
						extra_attrs: [
							Signals.attr("state-inherit", "parent"),
							Signals.attr_s("layout-inset", thumb_inset),
							Signals.attr_s("cursor", enabled_l.map(|en| if (en) "ew-resize" else "default")),
						],
					},
					[inner_dot],
				)

				travel_overlay = Primitive.static_box(
					{
						layout: {
							dir: Stack,
							pos: Absolute,
							inset: Primitive.Insets.{ top: Px(0.0), right: Px(9.0), bottom: Px(0.0), left: Px(9.0) },
						},
						input: {
							capture_pointer: CaptureOnPress,
							on_pointer_down: Handle(on_track_down),
							on_pointer_move: Handle(on_track_move),
							on_pointer_up: Handle(on_track_up),
						},
						extra_attrs: [Signals.attr("state-inherit", "parent")],
					},
					[
						Primitive.static_box(
							{
								layout: {
									pos: Absolute,
									inset: Primitive.Insets.{ top: Px(14.0), left: Px(0.0) },
									layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 0.0, left: -9.0 },
									h: Px(4.0),
								},
								paint: {
									fill_token: "@slider.fill",
									hover_fill: "@slider.fill.hover",
									pressed_fill: "@slider.fill.pressed",
									disabled_fill: "@slider.disabled.fill",
									radius: 2.0,
								},
								extra_attrs: [
									Signals.attr("state-inherit", "parent"),
									Signals.attr_s("layout-w", pct_str),
								],
							},
							[],
						),
						thumb,
					],
				)

				track = Primitive.static_box(
					{
						layout: {
							dir: Stack,
							w: Pct(100.0),
							h: Px(32.0),
						},
						paint: {
							border_token: "@subtle.transparent",
							focus_border: "@stroke.focus.outer",
							border_width: Uniform(1.0),
							radius: 4.0,
						},
						input: {
							capture_pointer: CaptureOnPress,
							on_pointer_down: Handle(on_track_down),
							on_pointer_move: Handle(on_track_move),
							on_pointer_up: Handle(on_track_up),
						},
						extra_attrs: [
							Signals.attr("state-inherit", "parent"),
							Signals.attr_s("cursor", pointer_cursor_sig(enabled_l)),
						],
					},
					[
						Primitive.static_box(
							{
								layout: {
									pos: Absolute,
									inset: Primitive.Insets.{ top: Px(14.0), right: Px(0.0), left: Px(0.0) },
									h: Px(4.0),
								},
								paint: {
									fill_token: "@slider.track",
									hover_fill: "@slider.track.hover",
									disabled_fill: "@slider.disabled.track",
									radius: 2.0,
								},
								extra_attrs: [Signals.attr("state-inherit", "parent")],
							},
							[],
						),
						travel_overlay,
					],
				)

				Primitive.static_box(
					{
						reference: props.reference,
						layout: { dir: Column, gap: 4.0, w: Pct(100.0) },
						a11y: {
							role: Role(Slider),
							value_min: Val(domain.min.to_f64()),
							value_max: Val(domain.max.to_f64()),
							value_step: Val(domain.step.to_f64()),
						},
						input: {
							focusable: FocusableS(enabled_l),
							on_key_down: Handle(on_key),
							on_a11y_action: Handle(on_a11y),
						},
						extra_attrs: [
							Signals.attr("spec-kind", "slider"),
							Signals.attr_presence("a11y-name", optional_str_sig(label_l)),
							Signals.attr_presence("a11y-disabled", disabled_presence(enabled_l)),
							Signals.attr_s("a11y-value-now", clamped.map(|v| v.to_str())),
							Signals.attr_s("a11y-value-text", clamped.map(|v| v.to_str())),
							Signals.attr_presence("a11y-actions", slider_a11y_actions(enabled_l)),
						],
					},
					match props.label_visibility {
						Visible => [label_elem, track]
						AccessibleOnly => [track]
					},
				)
			},
		)
	}

	## Pure-Roc Fluent 2 search box with 32 DIP frame, 2 DIP accent
	## focus underline (2 DIP all sides in HC), Escape-to-clear, Enter-to-submit,
	## focused non-empty clear button (`U+E894`), and search button (`U+E721`).
	search_box : Signal(ctx, Str), SearchBoxProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	search_box = |value, props, tokens| Signals.state(
		{
			hovered: Bool.False,
			focused: Bool.False,
			clear_hovered: Bool.False,
			clear_pressed: Bool.False,
			query_hovered: Bool.False,
			query_pressed: Bool.False,
		},
		|local| {
			value_l = value.lift()
			label_l = props.label.lift()
			enabled_l = props.enabled.lift()
			tokens_l = tokens.lift()
			on_input_l = props.on_input.lift()

			on_hover = local.set_value(|s, hovered| { ..s, hovered })
			on_focus = local.set_value(|s, focused| { ..s, focused })
			on_clear_hover = local.set_value(|s, clear_hovered| { ..s, clear_hovered })
			on_clear_down = local.set_value(|s, ev| if (ev.is_ok()) { ..s, clear_pressed: Bool.True } else s)
			on_clear_up = local.set_value(|s, _| { ..s, clear_pressed: Bool.False })
			on_query_hover = local.set_value(|s, query_hovered| { ..s, query_hovered })
			on_query_down = local.set_value(|s, ev| if (ev.is_ok()) { ..s, query_pressed: Bool.True } else s)
			on_query_up = local.set_value(|s, _| { ..s, query_pressed: Bool.False })

			label_id = label_l.map(|l| text_field_a11y_id(l, "search-label"))
			has_label = label_l.map(|l| !l.is_empty())

			key_attrs = search_keys(value_l, on_input_l, props.on_submit)
			on_clear_raw = on_input_l.from_payload_by(
				{ value: value_l, enabled: enabled_l }.Signals.Signal,
				|{ value: current, enabled }, _| if (enabled) "" else current,
			)
			query_click = match props.on_submit {
				Ignore => NoHandler
				Handle(submit_h) => OnClickRaw(
					submit_h.lift().from_payload_by(
						value_l,
						|current, _| current,
					),
				)
			}

			field_state = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
				|{ local: s, enabled, tokens: t }| field_state_tokens(t, enabled, s.hovered, s.focused, Bool.False),
			)
			box_paint = { local: local.signal(), state: field_state, tokens: tokens_l }.Signals.Signal.map(
				|{ local: s, state, tokens: t }| Primitive.Paint.{
					fill: Color(state.fill),
					border_color: Color(state.border),
					border_width: Uniform(if (t.high_contrast and s.focused) 2.0 else 1.0),
					radius: 4.0,
					clip: Bool.True,
				},
			)
			bottom_bar_layout = { local: local.signal(), tokens: tokens_l }.Signals.Signal.map(
				|{ local: s, tokens: t }| Primitive.Layout.{
					pos: Absolute,
					inset: Primitive.Insets.{ bottom: Px(0.0), left: Px(0.0), right: Px(0.0) },
					h: Px(if (t.high_contrast) 0.0 else if (s.focused) 2.0 else 1.0),
				},
			)
			bottom_bar_paint = field_state.map(|state| Primitive.Paint.{ fill: Color(state.bottom_border) })
			edit_style = { state: field_state, tokens: tokens_l }.Signals.Signal.map(
				|{ state, tokens: t }| Primitive.TextEditStyle.{
					font_family: t.typography.body.font_family,
					font_size: t.typography.body.font_size,
					color: state.text,
					placeholder_color: state.placeholder,
					selection_color: state.selection,
					caret_color: state.caret,
				},
			)
			edit_a11y = { label: label_l, label_id, enabled: enabled_l }.Signals.Signal.map(
				|{ label: name, label_id: lid, enabled }| Primitive.A11y.{
					role: Role(TextInput),
					name,
					disabled: !enabled,
					labelled_by: if (name.is_empty()) "" else lid,
				},
			)

			show_clear = { value: value_l, enabled: enabled_l }.Signals.Signal.map(
				|{ value: v, enabled }| enabled and !v.is_empty(),
			)
			clear_paint = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
				|{ local: s, enabled, tokens: t }| {
					st = variant_state_tokens(t.inline_button, control_visual_state(enabled, s.clear_hovered, s.clear_pressed))
					Primitive.Paint.{
						fill: if (st.fill.a > 0) Color(st.fill) else NoFill,
						radius: 4.0,
						cursor: if (enabled) Pointer else Default,
						transitions: motion_transitions(t.reduced_motion, [{ prop: "fill", duration_ms: FluentTokens.control_faster_ms, ease: EaseOut }]),
					}
				},
			)
			clear_icon_style = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
				|{ local: s, enabled, tokens: t }| {
					st = variant_state_tokens(t.inline_button, control_visual_state(enabled, s.clear_hovered, s.clear_pressed))
					Primitive.TextPaint.{
						font_family: "Segoe Fluent Icons",
						font_size: 12.0,
						font_weight: 400,
						color: st.text,
						align: Center,
						wrap: NoWrap,
					}
				},
			)
			clear_btn = Signals.when(
				show_clear,
				|| Primitive.box(
					{
						layout: Signals.const(
							Primitive.Layout.{
								dir: Stack,
								align: Center,
								justify: Center,
								w: Px(28.0),
								h: Px(24.0),
								shrink: 0.0,
							},
						),
						paint: clear_paint,
						input: {
							focusable: Signals.const(Bool.False),
							on_click: OnClickRaw(on_clear_raw),
							on_hover_change: Handle(on_clear_hover),
							on_pointer_down: Handle(on_clear_down),
							on_pointer_up: Handle(on_clear_up),
						},
					},
					[Primitive.text(Signals.const("\u(E894)"), { style: clear_icon_style })],
				),
				|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
			)

			can_submit = match props.on_submit {
				Ignore => Bool.False
				Handle(_) => Bool.True
			}
			query_paint = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
				|{ local: s, enabled, tokens: t }| {
					interactive = enabled and can_submit
					st = variant_state_tokens(t.inline_button, control_visual_state(interactive, s.query_hovered, s.query_pressed))
					Primitive.Paint.{
						fill: if (interactive and st.fill.a > 0) Color(st.fill) else NoFill,
						radius: 4.0,
						cursor: if (interactive) Pointer else Default,
						transitions: motion_transitions(t.reduced_motion, [{ prop: "fill", duration_ms: FluentTokens.control_faster_ms, ease: EaseOut }]),
					}
				},
			)
			query_icon_style = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
				|{ local: s, enabled, tokens: t }| {
					vs = if (can_submit) control_visual_state(enabled, s.query_hovered, s.query_pressed) else if (enabled) Rest else Disabled
					st = variant_state_tokens(t.inline_button, vs)
					Primitive.TextPaint.{
						font_family: "Segoe Fluent Icons",
						font_size: 12.0,
						font_weight: 400,
						color: st.text,
						align: Center,
						wrap: NoWrap,
					}
				},
			)
			query_btn = Primitive.box(
				{
					layout: Signals.const(
						Primitive.Layout.{
							dir: Stack,
							align: Center,
							justify: Center,
							w: Px(28.0),
							h: Px(24.0),
							shrink: 0.0,
						},
					),
					paint: query_paint,
					input: {
						focusable: Signals.const(Bool.False),
						on_click: query_click,
						on_hover_change: Handle(on_query_hover),
						on_pointer_down: Handle(on_query_down),
						on_pointer_up: Handle(on_query_up),
					},
				},
				[Primitive.text(Signals.const("\u(E721)"), { style: query_icon_style })],
			)

			label_elem = Signals.when(
				has_label,
				|| Primitive.text(
					label_l,
					{
						layout: Signals.const(Primitive.Layout.{ layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 4.0, left: 0.0 } }),
						style: { enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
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
				),
				|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
			)

			field_box = Primitive.box(
				{
					layout: Signals.const(
						Primitive.Layout.{
							dir: Stack,
							w: Pct(100.0),
							min_w: Px(64.0),
							h: Px(32.0),
							min_h: Px(32.0),
						},
					),
					paint: box_paint,
					input: {
						on_hover_change: Handle(on_hover),
					},
				},
				[
					Primitive.box(
						{
							layout: Signals.const(
								Primitive.Layout.{
									dir: Row,
									align: Center,
									pad: Primitive.Edges.{ top: 0.0, right: 4.0, bottom: 0.0, left: 4.0 },
									w: Pct(100.0),
									h: Pct(100.0),
								},
							),
						},
						[
							query_btn,
							Primitive.text_edit({
								value: value_l,
								placeholder: props.placeholder,
								input_mode: Plain,
								multiline: Bool.False,
								enabled: enabled_l,
								layout: Signals.const(
									Primitive.Layout.{
										pad: Primitive.Edges.{ top: 5.0, right: 6.0, bottom: 6.0, left: 4.0 },
										grow: 1.0,
										shrink: 1.0,
										min_h: Px(30.0),
									},
								),
								style: edit_style,
								a11y: edit_a11y,
								on_input: on_input_l,
								on_focus_change: Handle(on_focus),
								extra_attrs: key_attrs,
							}),
							clear_btn,
						],
					),
					Primitive.box(
						{
							layout: bottom_bar_layout,
							paint: bottom_bar_paint,
						},
						[],
					),
				],
			)

			Primitive.box(
				{
					layout: Signals.const(Primitive.Layout.{ dir: Column, gap: 0.0, w: Pct(100.0) }),
					a11y: { label: label_l, enabled: enabled_l }.Signals.Signal.map(
						|{ label: name, enabled }| Primitive.A11y.{
							name,
							disabled: !enabled,
						},
					),
					extra_attrs: [Signals.attr("spec-kind", "search-box")].concat(system_facts_attrs(props.on_system_facts)),
				},
				[label_elem, field_box],
			)
		},
	)

	## Self-hosted Fluent 2 search box with leading-left magnifying glass
	## (`U+E721`), trailing clear button (`U+E894`), Escape-to-clear, Enter-to-submit,
	## and host `@field.*` / `@subtle.*` tokens (0 `with_system_facts`, focus-only `Signals.state`).
	hosted_search_box : Signal(ctx, Str), SearchBoxProps(ctx) -> Elem(ctx)
	hosted_search_box = |value, props| Primitive.static_box(
		{
			layout: { dir: Column, w: Pct(100.0) },
			extra_attrs: [
				Signals.attr("spec-kind", "search-box"),
				Signals.attr_presence("a11y-name", optional_str_sig(props.label)),
				Signals.attr_presence("a11y-disabled", disabled_presence(props.enabled)),
			],
		},
		[hosted_search_box_body(value, props)],
	)

	## Pure-Roc Fluent 2 1 DIP hairline divider (`Horizontal` or `Vertical`).
	divider : DividerProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	divider = |props, tokens| {
		layout = match props.orientation {
			Horizontal => Primitive.Layout.{
				w: Pct(100.0),
				h: Px(1.0),
				min_h: Px(1.0),
			}
			Vertical => Primitive.Layout.{
				w: Px(1.0),
				min_w: Px(1.0),
				h: Pct(100.0),
			}
		}
		Primitive.box(
			{
				layout: Signals.const(layout),
				paint: tokens.map(|t| Primitive.Paint.{ fill: Color(t.divider) }),
				extra_attrs: [Signals.attr("spec-kind", "divider")].concat(props.extra_attrs),
			},
			[],
		)
	}

	## Self-hosted Fluent 2 1 DIP hairline divider (`Horizontal` or `Vertical`) using
	## host `@stroke.divider` (0 `with_system_facts`, 0 `Signals.state`, 0 signal holes).
	hosted_divider : DividerProps(ctx) -> Elem(ctx)
	hosted_divider = |props| {
		layout = match props.orientation {
			Horizontal => Primitive.Layout.{
				w: Pct(100.0),
				h: Px(1.0),
				min_h: Px(1.0),
			}
			Vertical => Primitive.Layout.{
				w: Px(1.0),
				min_w: Px(1.0),
				h: Pct(100.0),
			}
		}
		Primitive.static_box(
			{
				layout,
				paint: { fill_token: "@stroke.divider" },
				extra_attrs: [Signals.attr("spec-kind", "divider")].concat(props.extra_attrs),
			},
			[],
		)
	}

	## Pure-Roc Fluent 2 tab strip supporting `Underline` (SelectorBar
	## accent indicator) and `Segmented` (raised pill in `controlAlt.secondary` track),
	## optional 16 DIP Fluent glyph icon, optional count badge pill, wrapping arrow +
	## Home/End keyboard navigation, and `Role::TabList` + `Role::Tab`.
	tab_strip : TabStripProps(ctx), List(TabItem(ctx)), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	tab_strip = |props, items, tokens| {
		tab_keys = fresh_map(items, |item| item.key)
		header_nodes = match props.label_visibility {
			AccessibleOnly => []
			Visible => {
				has_label = props.label.map(|s| !s.is_empty())
				[
					Signals.when(
						has_label,
						|| Primitive.text(
							props.label,
							{
								layout: Signals.const(
									Primitive.Layout.{
										layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 4.0, left: 0.0 },
									},
								),
								style: tokens.map(|t| text_paint_from_preset(t.typography.body, t.tab.header, Start, Wrap)),
							},
						),
						|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
					),
				]
			}
		}
		tab_nodes = fresh_map(
			items,
			|item| tab_item_view(
				item,
				props.selected,
				props.on_select,
				props.style,
				tab_keys,
				tokens,
			),
		)
		(row_layout, row_paint) = match props.style {
			Underline | Document => (
				Signals.const(tab_strip_row_layout(props.style)),
				Signals.const(Primitive.Paint.{}),
			)
			Segmented => (
				Signals.const(tab_strip_row_layout(Segmented)),
				tokens.map(
					|t| Primitive.Paint.{
						fill: Color(t.tab.track_fill),
						border_color: Color(t.tab.track_border),
						border_width: Uniform(1.0),
						radius: 6.0,
					},
				),
			)
		}
		tab_row = Primitive.box(
			{
				layout: row_layout,
				paint: row_paint,
			},
			tab_nodes,
		)
		Primitive.box(
			{
				layout: Signals.const(tab_strip_root_layout),
				a11y: props.label.map(|name| Primitive.A11y.{ role: Role(TabList), name }),
				extra_attrs: [Signals.attr("spec-kind", "tabs-strip")].concat(props.extra_attrs),
			},
			header_nodes.append(tab_row),
		)
	}

	## Self-hosted Fluent 2 tab strip supporting `Underline` and `Segmented`
	## styles, `tab_with` icons & badges, and Dark Mode `text_secondary` inactive tabs via
	## host `@tab.*` / `@badge.*` tokens (0 `with_system_facts`, 0 `Signals.state`).
	hosted_tabs_strip : TabStripProps(ctx), List(TabItem(ctx)) -> Elem(ctx)
	hosted_tabs_strip = |props, items| {
		tab_keys = fresh_map(items, |item| item.key)
		header_nodes = match props.label_visibility {
			AccessibleOnly => []
			Visible => {
				has_label = props.label.map(|s| !s.is_empty())
				[
					Signals.when(
						has_label,
						|| Primitive.static_text(
							props.label,
							{
								layout: {
									layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 4.0, left: 0.0 },
								},
								style: {
									text_style: "body",
									text_tone: "primary",
									align: Start,
									wrap: Wrap,
								},
							},
						),
						|| empty_static_box(),
					),
				]
			}
		}
		tab_nodes = fresh_map(
			items,
			|item| hosted_tab_item_view(
				item,
				props.selected,
				props.on_select,
				props.style,
				tab_keys,
			),
		)
		row_paint = match props.style {
			Underline => Primitive.Paint.{}
			Segmented => Primitive.Paint.{
				fill_token: "@tab.track.fill",
				border_token: "@tab.track.border",
				border_width: Uniform(1.0),
				radius: 6.0,
			}
			Document => Primitive.Paint.{
				border_token: "@stroke.divider",
				border_width: PerEdge(Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 1.0, left: 0.0 }),
			}
		}
		add_btn = match props.on_add {
			NoAdd => empty_static_box()
			OnAdd(on_add) => Primitive.static_box(
				{
					layout: {
						dir: Row,
						align: Center,
						justify: Center,
						w: Px(32.0),
						h: Px(28.0),
						shrink: 0.0,
						layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 0.0, left: 4.0 },
					},
					paint: {
						fill_token: "@subtle.transparent",
						hover_fill: "@subtle.secondary",
						pressed_fill: "@subtle.tertiary",
						focus_border: "@stroke.focus.outer",
						border_width: Uniform(1.0),
						radius: 4.0,
						cursor: Pointer,
						transitions: faster_fill_transitions,
					},
					a11y: { role: Role(Button), name: props.add_tooltip, actions: [Click, Focus] },
					input: {
						focusable: Focusable,
						capture_pointer: CaptureOnPress,
						on_click: OnClickRaw(on_add.from_payload_by(Signals.const({}), |_, _| {})),
					},
					extra_attrs: [
						Signals.attr("spec-kind", "tab-add"),
						Signals.attr("tooltip", props.add_tooltip),
					],
				},
				[
					Primitive.static_text_literal(
						"\u(E710)",
						{
							style: {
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
		}
		tab_row = match props.style {
			Document => Primitive.static_box(
				{
					layout: {
						dir: Row,
						gap: 2.0,
						align: End,
						w: Pct(100.0),
						min_w: Px(0.0),
						min_h_token: "@size.tab-h",
					},
					paint: row_paint,
				},
				[
					Primitive.static_scroll(
						{
							axis: X,
							layout: {
								dir: Row,
								gap: 2.0,
								align: End,
								grow: 1.0,
								shrink: 1.0,
								min_w: Px(0.0),
							},
						},
						tab_nodes.append(add_btn),
					),
					props.overflow_button,
					props.trailing,
				],
			)
			_ => Primitive.static_box(
				{
					layout: tab_strip_row_layout(props.style),
					paint: row_paint,
				},
				tab_nodes,
			)
		}
		root_layout = match props.style {
			Document => Primitive.Layout.{
				dir: Column,
				gap: 0.0,
				align: Stretch,
				justify: Start,
				w: Pct(100.0),
				min_w: Px(0.0),
			}
			_ => tab_strip_root_layout
		}
		Primitive.static_box(
			{
				layout: root_layout,
				a11y: { role: Role(TabList) },
				extra_attrs: [
					Signals.attr("spec-kind", "tabs-strip"),
					Signals.attr_presence("a11y-name", optional_str_sig(props.label)),
				].concat(props.extra_attrs),
			},
			header_nodes.append(tab_row),
		)
	}

	## Pure-Roc Fluent 2 horizontal command toolbar with subtle
	## buttons (`Role::Button`), 16 DIP Fluent glyphs, 1x20 hairline dividers,
	## and `Role::Toolbar`.
	toolbar : ToolbarProps(ctx), List(ToolbarItem(ctx)), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	toolbar = |props, items, tokens| {
		children = fresh_map(
			items,
			|item| match item {
				ToolbarCommand(btn) => toolbar_button_view(btn, tokens)
				ToolbarSeparator => Primitive.box(
					{
						layout: Signals.const(
							Primitive.Layout.{
								layout_margin: Primitive.Edges.{ top: 0.0, right: 4.0, bottom: 0.0, left: 4.0 },
								w: Px(1.0),
								min_w: Px(1.0),
								h: Px(20.0),
								shrink: 0.0,
							},
						),
						paint: tokens.map(|t| Primitive.Paint.{ fill: Color(t.divider), radius: 0.5 }),
					},
					[],
				)
			},
		)
		Primitive.box(
			{
				layout: Signals.const(
					Primitive.Layout.{
						dir: Row,
						gap: 4.0,
						pad: Primitive.edges_all(4.0),
						align: Center,
						min_h: Px(40.0),
					},
				),
				a11y: props.label.map(|name| Primitive.A11y.{ role: Role(Toolbar), name }),
				extra_attrs: [Signals.attr("spec-kind", "toolbar")].concat(props.extra_attrs),
			},
			children,
		)
	}

	## Self-hosted Fluent 2 horizontal command toolbar driven by host
	## `@subtle.*`, `@stroke.divider`, and `@text.*` tokens (0 `with_system_facts`, 0 `Signals.state`).
	hosted_toolbar : ToolbarProps(ctx), List(ToolbarItem(ctx)) -> Elem(ctx)
	hosted_toolbar = |props, items| {
		children = fresh_map(
			items,
			|item| match item {
				ToolbarCommand(btn) => hosted_toolbar_button_view(btn)
				ToolbarSeparator => Primitive.static_box(
					{
						layout: {
							layout_margin: Primitive.Edges.{ top: 0.0, right: 4.0, bottom: 0.0, left: 4.0 },
							w: Px(1.0),
							min_w: Px(1.0),
							h: Px(20.0),
							shrink: 0.0,
						},
						paint: {
							fill_token: "@stroke.divider",
							radius: 0.5,
						},
					},
					[],
				)
			},
		)
		Primitive.static_box(
			{
				layout: {
					dir: Row,
					gap_token: "@space.gap-sm",
					pad: Primitive.edges_all(4.0),
					align: Center,
					fill_w: Bool.True,
					min_w: Px(0.0),
					min_h_token: "@size.toolbar-h",
					wrap: Bool.True,
				},
				a11y: { role: Role(Toolbar) },
				extra_attrs: [
					Signals.attr("spec-kind", "toolbar"),
					Signals.attr_presence("a11y-name", optional_str_sig(props.label)),
				].concat(props.extra_attrs),
			},
			children,
		)
	}

	## Pure-Roc Fluent 2 ListBox hosting O(1) incremental
	## `"ui-choice"` child nodes and passing resolved [FluentTokens] wire colors.
	list_box : ListBoxProps(ctx), Elem(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	list_box = |props, choices, tokens| {
		a11y = { label: props.label, enabled: props.enabled }.Signals.Signal.map(
			|{ label: name, enabled }| Primitive.A11y.{
				role: Role(ListBox),
				name,
				disabled: !enabled,
			},
		)
		Primitive.box(
			{
				layout: Signals.const(Primitive.Layout.{ dir: Column, w: Pct(100.0) }),
				a11y,
				extra_attrs: [
					Signals.attr("spec-kind", "list-box"),
					Signals.attr_s("spec-selected", props.selected.map(FluentControls.selection_word)),
					Signals.attr("visible-rows", props.visible_rows.to_str()),
					Signals.attr("height", FluentControls.control_height_word(props.height)),
					Signals.on("select", props.on_select.from_payload_by(Signals.const({}), |_, key| FluentControls.selection_from_key(key))),
				]
					.concat(list_box_theme_attrs(tokens))
					.concat(props.extra_attrs),
			},
			[choices],
		)
	}

	## Self-hosted Fluent 2 ListBox for `Ui.list_box`. `ChoiceWidget` resolves its
	## full Light / Dark / custom-accent / High Contrast palette directly from host
	## `SceneTokens` (0 `with_system_facts`, 0 `Signals.state`, no `choice-theme` carrier).
	hosted_list_box : ListBoxProps(ctx), Elem(ctx) -> Elem(ctx)
	hosted_list_box = |props, choices| Primitive.static_box(
		{
			layout: { dir: Column, w: Pct(100.0) },
			a11y: { role: Role(ListBox) },
			extra_attrs: [
				Signals.attr("spec-kind", "list-box"),
				Signals.attr_s("spec-selected", props.selected.map(FluentControls.selection_word)),
				Signals.attr("visible-rows", props.visible_rows.to_str()),
				Signals.attr("height", FluentControls.control_height_word(props.height)),
				Signals.attr_presence("a11y-name", optional_str_sig(props.label)),
				Signals.attr_presence("a11y-disabled", disabled_presence(props.enabled)),
				Signals.on("select", props.on_select.from_payload_by(Signals.const({}), |_, key| FluentControls.selection_from_key(key))),
			].concat(props.extra_attrs),
		},
		[choices],
	)

	## Pure-Roc Fluent 2 ComboBox hosting O(1) incremental
	## `"ui-choice"` child nodes and passing resolved [FluentTokens] wire colors.
	combo_box : ComboBoxProps(ctx), Elem(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	combo_box = |props, choices, tokens| {
		is_invalid = props.feedback.map(|fb| FluentControls.is_feedback_invalid(fb))
		feedback_msg = props.feedback.map(|fb| FluentControls.feedback_message(fb))
		placeholder_attrs = if (props.placeholder.is_empty()) [] else [Signals.attr("placeholder", props.placeholder)]
		label_vis_attrs = match props.label_visibility {
			Visible => []
			AccessibleOnly => [Signals.attr("label-visibility", "accessible-only")]
		}
		a11y = { label: props.label, enabled: props.enabled, invalid: is_invalid, tooltip: props.tooltip }.Signals.Signal.map(
			|{ label: name, enabled, invalid, tooltip }| Primitive.A11y.{
				role: Role(ComboBox),
				name,
				description: tooltip,
				disabled: !enabled,
				invalid,
			},
		)
		Primitive.box(
			{
				layout: Signals.const(FluentControls.control_width_layout(props.width)),
				a11y,
				extra_attrs: [
					Signals.attr("spec-kind", "combo-box"),
					Signals.attr_s("spec-selected", props.selected.map(FluentControls.selection_word)),
					Signals.attr_presence("tooltip", optional_str_sig(props.tooltip)),
					Signals.attr_presence("feedback", optional_str_sig(feedback_msg)),
					Signals.on("select", props.on_select.from_payload_by(Signals.const({}), |_, key| FluentControls.selection_from_key(key))),
				]
					.concat(placeholder_attrs)
					.concat(label_vis_attrs)
					.concat(combo_box_theme_attrs(tokens))
					.concat(props.extra_attrs),
			},
			[choices],
		)
	}

	## Self-hosted Fluent 2 ComboBox for `Ui.combo_box`. `ChoiceWidget` resolves its
	## full Light / Dark / custom-accent / High Contrast palette directly from host
	## `SceneTokens` (0 `with_system_facts`, 0 `Signals.state`, no `choice-theme` carrier).
	hosted_combo_box : ComboBoxProps(ctx), Elem(ctx) -> Elem(ctx)
	hosted_combo_box = |props, choices| {
		has_fb = props.feedback.map(|fb| FluentControls.has_feedback(fb))
		is_invalid = props.feedback.map(|fb| FluentControls.is_feedback_invalid(fb))
		feedback_msg = props.feedback.map(|fb| FluentControls.feedback_message(fb))
		feedback_id = props.label.map(|l| FluentControls.text_field_a11y_id(l, "combo-feedback"))
		described_by = { has_fb, feedback_id }.Signals.Signal.map(
			|{ has_fb: active, feedback_id: fid }| if (active) Present(fid) else Absent,
		)
		placeholder_attrs = if (props.placeholder.is_empty()) [] else [Signals.attr("placeholder", props.placeholder)]
		label_vis_attrs = match props.label_visibility {
			Visible => []
			AccessibleOnly => [Signals.attr("label-visibility", "accessible-only")]
		}
		combo_node = Primitive.static_box(
			{
				a11y: { role: Role(ComboBox) },
				extra_attrs: [
					Signals.attr("spec-kind", "combo-box"),
					Signals.attr_s("spec-selected", props.selected.map(FluentControls.selection_word)),
					Signals.attr_presence("a11y-name", optional_str_sig(props.label)),
					Signals.attr_presence("a11y-disabled", disabled_presence(props.enabled)),
					Signals.attr_presence("a11y-invalid", true_presence(is_invalid)),
					Signals.attr_presence("a11y-description", optional_str_sig(props.tooltip)),
					Signals.attr_presence("a11y-described-by", described_by),
					Signals.attr_presence("tooltip", optional_str_sig(props.tooltip)),
					Signals.attr_presence("feedback", optional_str_sig(feedback_msg)),
					Signals.on("select", props.on_select.from_payload_by(Signals.const({}), |_, key| FluentControls.selection_from_key(key))),
				]
					.concat(placeholder_attrs)
					.concat(label_vis_attrs)
					.concat(props.extra_attrs),
			},
			[choices],
		)
		announce_input = { label: props.label, feedback: props.feedback }.Signals.Signal.map(
			|{ label, feedback }| FluentControls.validation_announcement_input(label, feedback),
		)
		feedback_elem = FluentLayout.with_tracked_announcement(
			announce_input,
			|announce_sig| {
				has_fb_l = has_fb.lift()
				feedback_l = props.feedback.lift()
				feedback_msg_l = feedback_msg.lift()
				feedback_id_l = feedback_id.lift()
				Signals.when(
					has_fb_l,
					|| Primitive.static_text(
						feedback_msg_l,
						{
							layout: { layout_margin: Primitive.Edges.{ top: 4.0, right: 0.0, bottom: 0.0, left: 0.0 } },
							style: {
								text_style: "caption",
								align: Start,
								wrap: Wrap,
							},
							extra_attrs: [
								Signals.attr_s("color", feedback_l.map(|fb| FluentControls.feedback_color_token(fb))),
								Signals.attr_s("a11y-role", feedback_l.map(|fb| Primitive.encode_role(FluentControls.feedback_a11y_role(fb)))),
								Signals.attr_s("a11y-live", feedback_l.map(|fb| Primitive.encode_live(FluentControls.feedback_a11y_live(fb)))),
								Signals.attr_s("a11y-id", feedback_id_l),
								FluentLayout.announce_attr(announce_sig),
							],
						},
					),
					|| Signals.text(""),
				)
			},
		)
		Primitive.static_box(
			{ layout: FluentControls.control_width_layout(props.width) },
			[combo_node, feedback_elem],
		)
	}

	# --- Pure helpers (exported for unit testing) ---

	## Map a horizontal `SizeSpec` onto an outer control `prim-box` column layout.
	control_width_layout : SizeSpec -> Primitive.Layout
	control_width_layout = |width| match width {
		Natural => Primitive.Layout.{ dir: Column, w: Auto }
		Fixed(px) => Primitive.Layout.{ dir: Column, w: Px(px.to_f32()), shrink: 0.0 }
		Fill => Primitive.Layout.{ dir: Column, w: Pct(100.0) }
	}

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

	## Normalize a 64-bit integer range slider's `{ min, max }`, `step`, and `large_step`.
	normalize_range_i64 : { min : I64, max : I64 }, I64, [AutoTenPercent, LargeStep(I64)] -> RangeDomainI64
	normalize_range_i64 = |range, step, large_spec| {
		min_v = range.min.min(range.max)
		max_v = range.min.max(range.max)
		s = step.max(1)
		span = (max_v - min_v).max(0)
		large = match large_spec {
			LargeStep(n) => n.max(s)
			AutoTenPercent => {
				raw = (span // 10).max(s)
				((raw + s - 1) // s) * s
			}
		}
		{ min: min_v, max: max_v, step: s, large_step: large }
	}

	## Snap an `I64` value to `min + k * step` and clamp to `[min, max]`.
	clamp_and_snap_i64 : I64, RangeDomainI64 -> I64
	clamp_and_snap_i64 = |raw, domain| {
		if domain.max <= domain.min {
			return domain.min
		}
		clamped = raw.max(domain.min).min(domain.max)
		offset = clamped - domain.min
		step = domain.step
		snapped_steps = (offset + step // 2) // step
		snapped = domain.min + snapped_steps * step
		snapped.max(domain.min).min(domain.max)
	}

	## Map a normalized track fraction (`0.0..=1.0`) to a snapped `I64` value in `domain`.
	value_from_frac_i64 : F64, RangeDomainI64 -> I64
	value_from_frac_i64 = |x_frac, domain| {
		if domain.max <= domain.min {
			return domain.min
		}
		f = x_frac.max(0.0).min(1.0)
		span = (domain.max - domain.min).to_f64()
		raw = (domain.min.to_f64() + f * span).round_to_i64_try() ?? domain.min
		clamp_and_snap_i64(raw, domain)
	}

	## Map an `I64` value in `domain` to a normalized `0.0..=1.0` track fraction.
	frac_from_value_i64 : I64, RangeDomainI64 -> F64
	frac_from_value_i64 = |v, domain| {
		span = domain.max - domain.min
		if span <= 0 {
			return 0.0
		}
		clamped = v.max(domain.min).min(domain.max)
		(clamped - domain.min).to_f64() / span.to_f64()
	}

	## Clamp and snap a `RangeI64` so `min <= low <= high <= max`.
	clamp_range_i64 : RangeI64, RangeDomainI64 -> RangeI64
	clamp_range_i64 = |value, domain| {
		low = FluentControls.clamp_and_snap_i64(value.low, domain)
		high = FluentControls.clamp_and_snap_i64(value.high, domain).max(low)
		RangeI64.{ low, high }
	}

	## Choose which thumb a pointer press at `x_frac` should grab (`I64` domain).
	choose_drag_thumb_i64 : F64, RangeI64, RangeDomainI64 -> SliderThumb
	choose_drag_thumb_i64 = |x_frac, value, domain| {
		f = x_frac.max(0.0).min(1.0)
		low_f = FluentControls.frac_from_value_i64(value.low, domain)
		high_f = FluentControls.frac_from_value_i64(value.high, domain)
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

	## Move one thumb of a `RangeI64` to `target`, preserving `low <= high`.
	apply_thumb_value_i64 : RangeI64, SliderThumb, I64, RangeDomainI64 -> RangeI64
	apply_thumb_value_i64 = |current, thumb, target, domain| {
		base = FluentControls.clamp_range_i64(current, domain)
		snapped = FluentControls.clamp_and_snap_i64(target, domain)
		match thumb {
			LowThumb => RangeI64.{ low: snapped.min(base.high), high: base.high }
			HighThumb => RangeI64.{ low: base.low, high: snapped.max(base.low) }
		}
	}

	## Apply keyboard stepping to one thumb of a `RangeI64`.
	step_range_key_i64 : RangeI64, SliderThumb, Primitive.KeyEvent, RangeDomainI64 -> Try(RangeI64, [Ignored])
	step_range_key_i64 = |current, thumb, key_ev, domain| {
		base = FluentControls.clamp_range_i64(current, domain)
		cur = match thumb {
			LowThumb => base.low
			HighThumb => base.high
		}
		target = match key_ev.key {
			"ArrowLeft" | "ArrowDown" => cur - domain.step
			"ArrowRight" | "ArrowUp" => cur + domain.step
			"PageDown" => cur - domain.large_step
			"PageUp" => cur + domain.large_step
			"Home" =>
				match thumb {
					LowThumb => domain.min
					HighThumb => base.low
				}
			"End" =>
				match thumb {
					LowThumb => base.high
					HighThumb => domain.max
				}
			_ => return Err(Ignored)
		}
		Ok(FluentControls.apply_thumb_value_i64(base, thumb, target, domain))
	}

	## Apply a UIA `a11y-action` to one thumb of a `RangeI64`.
	apply_a11y_slider_action_i64 : RangeI64, SliderThumb, Primitive.A11yActionEvent, RangeDomainI64 -> Try(RangeI64, [Ignored])
	apply_a11y_slider_action_i64 = |current, thumb, action, domain| {
		base = FluentControls.clamp_range_i64(current, domain)
		cur = match thumb {
			LowThumb => base.low
			HighThumb => base.high
		}
		match action {
			Increment => Ok(FluentControls.apply_thumb_value_i64(base, thumb, cur + domain.step, domain))
			Decrement => Ok(FluentControls.apply_thumb_value_i64(base, thumb, cur - domain.step, domain))
			SetValue(val) => {
				rounded = val.round_to_i64_try() ?? cur
				Ok(FluentControls.apply_thumb_value_i64(base, thumb, rounded, domain))
			}
			Click | Expand | Collapse | Select | AddToSelection | RemoveFromSelection | MarkClick(_) | MarkFocus(_) => Err(Ignored)
		}
	}

	## Quantize an `F64` to `precision` decimal places (preventing IEEE-754 step drift).
	quantize_f64 : F64, U8 -> F64
	quantize_f64 = |value, precision| {
		if !is_finite_f64(value) {
			return 0.0
		}
		p = precision.min(9)
		scale = pow10_f64(p)
		rounded = (value * scale).round_to_i64_try()
		match rounded {
			Ok(n) => n.to_f64() / scale
			Err(_) => value
		}
	}

	## Format an `F64` with fixed decimal places (e.g. `format_fixed_f64(12.5, 2) == "12.50"`).
	format_fixed_f64 : F64, U8 -> Str
	format_fixed_f64 = |value, precision| {
		if !is_finite_f64(value) {
			return "0"
		}
		p = precision.min(9)
		scale = pow10_f64(p)
		scaled = (value * scale).round_to_i64_try() ?? 0
		if p == 0 {
			return scaled.to_str()
		}
		neg = scaled < 0
		abs_scaled = if (neg) 0 - scaled else scaled
		divisor = pow10_i64(p)
		whole = abs_scaled // divisor
		frac = abs_scaled % divisor
		frac_raw = frac.to_str()
		pad_count = p.to_u64() - frac_raw.count_utf8_bytes().min(p.to_u64())
		sign = if (neg) "-" else ""
		"${sign}${whole.to_str()}.${Str.repeat("0", pad_count)}${frac_raw}"
	}

	## Normalize an `F64` range slider's `{ min, max }`, `step`, `large_step`, and `precision`.
	normalize_range_f64 : { min : F64, max : F64 }, F64, [AutoTenPercent, LargeStep(F64)], U8 -> RangeDomainF64
	normalize_range_f64 = |range, step, large_spec, precision| {
		a = if (is_finite_f64(range.min)) range.min else 0.0
		b = if (is_finite_f64(range.max)) range.max else 100.0
		min_v = a.min(b)
		max_v = a.max(b)
		s = if (is_finite_f64(step) and step > 0.0) step else 1.0
		span = (max_v - min_v).max(0.0)
		large = match large_spec {
			LargeStep(n) if is_finite_f64(n) and n > 0.0 => n.max(s)
			_ => (span / 10.0).max(s)
		}
		{ min: min_v, max: max_v, step: s, large_step: large, precision: precision.min(9) }
	}

	## Snap an `F64` value to `min + k * step`, quantize to `precision`, and clamp to `[min, max]`.
	clamp_and_snap_f64 : F64, RangeDomainF64 -> F64
	clamp_and_snap_f64 = |raw, domain| {
		if domain.max <= domain.min or !is_finite_f64(raw) {
			return domain.min
		}
		clamped = raw.max(domain.min).min(domain.max)
		steps = ((clamped - domain.min) / domain.step).round_to_i64_try() ?? 0
		snapped = FluentControls.quantize_f64(domain.min + steps.to_f64() * domain.step, domain.precision)
		snapped.max(domain.min).min(domain.max)
	}

	## Map a normalized track fraction (`0.0..=1.0`) to a snapped `F64` value in `domain`.
	value_from_frac_f64 : F64, RangeDomainF64 -> F64
	value_from_frac_f64 = |x_frac, domain| {
		if domain.max <= domain.min {
			return domain.min
		}
		f = x_frac.max(0.0).min(1.0)
		FluentControls.clamp_and_snap_f64(domain.min + f * (domain.max - domain.min), domain)
	}

	## Map an `F64` value in `domain` to a normalized `0.0..=1.0` track fraction.
	frac_from_value_f64 : F64, RangeDomainF64 -> F64
	frac_from_value_f64 = |v, domain| {
		span = domain.max - domain.min
		if span <= 0.0 or !is_finite_f64(v) {
			return 0.0
		}
		clamped = v.max(domain.min).min(domain.max)
		(clamped - domain.min) / span
	}

	## Clamp and snap a `RangeF64` so `min <= low <= high <= max`.
	clamp_range_f64 : RangeF64, RangeDomainF64 -> RangeF64
	clamp_range_f64 = |value, domain| {
		low = FluentControls.clamp_and_snap_f64(value.low, domain)
		high = FluentControls.clamp_and_snap_f64(value.high, domain).max(low)
		RangeF64.{ low, high }
	}

	## Choose which thumb a pointer press at `x_frac` should grab (`F64` domain).
	choose_drag_thumb_f64 : F64, RangeF64, RangeDomainF64 -> SliderThumb
	choose_drag_thumb_f64 = |x_frac, value, domain| {
		f = x_frac.max(0.0).min(1.0)
		low_f = FluentControls.frac_from_value_f64(value.low, domain)
		high_f = FluentControls.frac_from_value_f64(value.high, domain)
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

	## Move one thumb of a `RangeF64` to `target`, preserving `low <= high`.
	apply_thumb_value_f64 : RangeF64, SliderThumb, F64, RangeDomainF64 -> RangeF64
	apply_thumb_value_f64 = |current, thumb, target, domain| {
		base = FluentControls.clamp_range_f64(current, domain)
		snapped = FluentControls.clamp_and_snap_f64(target, domain)
		match thumb {
			LowThumb => RangeF64.{ low: snapped.min(base.high), high: base.high }
			HighThumb => RangeF64.{ low: base.low, high: snapped.max(base.low) }
		}
	}

	## Apply keyboard stepping to one thumb of a `RangeF64`.
	step_range_key_f64 : RangeF64, SliderThumb, Primitive.KeyEvent, RangeDomainF64 -> Try(RangeF64, [Ignored])
	step_range_key_f64 = |current, thumb, key_ev, domain| {
		base = FluentControls.clamp_range_f64(current, domain)
		cur = match thumb {
			LowThumb => base.low
			HighThumb => base.high
		}
		target = match key_ev.key {
			"ArrowLeft" | "ArrowDown" => cur - domain.step
			"ArrowRight" | "ArrowUp" => cur + domain.step
			"PageDown" => cur - domain.large_step
			"PageUp" => cur + domain.large_step
			"Home" =>
				match thumb {
					LowThumb => domain.min
					HighThumb => base.low
				}
			"End" =>
				match thumb {
					LowThumb => base.high
					HighThumb => domain.max
				}
			_ => return Err(Ignored)
		}
		Ok(FluentControls.apply_thumb_value_f64(base, thumb, target, domain))
	}

	## Apply a UIA `a11y-action` to one thumb of a `RangeF64`.
	apply_a11y_slider_action_f64 : RangeF64, SliderThumb, Primitive.A11yActionEvent, RangeDomainF64 -> Try(RangeF64, [Ignored])
	apply_a11y_slider_action_f64 = |current, thumb, action, domain| {
		base = FluentControls.clamp_range_f64(current, domain)
		cur = match thumb {
			LowThumb => base.low
			HighThumb => base.high
		}
		match action {
			Increment => Ok(FluentControls.apply_thumb_value_f64(base, thumb, cur + domain.step, domain))
			Decrement => Ok(FluentControls.apply_thumb_value_f64(base, thumb, cur - domain.step, domain))
			SetValue(val) => Ok(FluentControls.apply_thumb_value_f64(base, thumb, val, domain))
			Click | Expand | Collapse | Select | AddToSelection | RemoveFromSelection | MarkClick(_) | MarkFocus(_) => Err(Ignored)
		}
	}

	## Generate a single SVG path string (`M x0 0 V 4 ...`, capped at 200 ticks) for `prim-shape` tick marks.
	build_tick_path : F64, F64, F64 -> Str
	build_tick_path = |min_v, max_v, frequency| {
		span = max_v - min_v
		if frequency <= 0.0 or span <= 0.0 or min_v.is_nan() or max_v.is_nan() or frequency.is_nan() {
			return ""
		}
		raw_steps = (span / frequency).floor_to_i64_try() ?? 0
		if raw_steps <= 0 {
			return "M 0 0 V 4 M 100 0 V 4"
		}
		count = (raw_steps + 1).min(200)
		var $parts = List.with_capacity(count.to_u64_wrap())
		var $i = 0.I64
		while $i < count {
			frac = if (count <= 1) 0.0 else ($i.to_f64() / (count - 1).to_f64())
			x = FluentControls.format_fixed_f64(frac * 100.0, 2)
			$parts = $parts.append("M ${x} 0 V 4")
			$i = $i + 1
		}
		Str.join_with($parts, " ")
	}

	## Count Unicode scalar characters in a UTF-8 string (for `max_length` character counters).
	count_unicode_scalars : Str -> U64
	count_unicode_scalars = |text| {
		var $count = 0.U64
		for b in text.to_utf8() {
			if (b < 0x80) or (b >= 0xC0) {
				$count = $count + 1
			}
		}
		$count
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

	## Clamp and snap a `RangeValue` so `min <= low <= high <= max`.
	clamp_range_value : RangeValue, SliderDomain -> RangeValue
	clamp_range_value = |value, domain| {
		low = clamp_and_snap(value.low, domain)
		high = clamp_and_snap(value.high, domain).max(low)
		{ low, high }
	}

	## Choose which thumb a pointer press at `x_frac` should grab (nearest thumb; ties break toward direction of travel).
	choose_drag_thumb : F64, RangeValue, SliderDomain -> SliderThumb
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
	apply_thumb_value : RangeValue, SliderThumb, I32, SliderDomain -> RangeValue
	apply_thumb_value = |current, thumb, target, domain| {
		base = clamp_range_value(current, domain)
		snapped = clamp_and_snap(target, domain)
		match thumb {
			LowThumb => { low: snapped.min(base.high), high: base.high }
			HighThumb => { low: base.low, high: snapped.max(base.low) }
		}
	}

	## Apply keyboard stepping (`ArrowLeft`/`Right`/`Up`/`Down`, `PageUp`/`PageDown`, `Home`/`End`) to one thumb.
	step_range_key : RangeValue, SliderThumb, Primitive.KeyEvent, SliderDomain -> Try(RangeValue, [Ignored])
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
	apply_a11y_slider_action : RangeValue, SliderThumb, Primitive.A11yActionEvent, SliderDomain -> Try(RangeValue, [Ignored])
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
			Click | Expand | Collapse | Select | AddToSelection | RemoveFromSelection | MarkClick(_) | MarkFocus(_) => Err(Ignored)
		}
	}

	## World rectangle of a range-slider histogram: one unit per bin across
	## and bin counts up (at least `1 x 1`).
	histogram_world : List(U32) -> Geometry.WorldRect
	histogram_world = |bins| Geometry.WorldRect.{
		x: 0.0,
		y: 0.0,
		w: bins.len().max(1).to_f32(),
		h: bins.fold(1.U32, U32.max).to_f32(),
	}

	## Left edge of each histogram bar: bars span the middle 78% of their bin.
	histogram_x : U64 -> List(F32)
	histogram_x = |count| {
		var $xs = List.with_capacity(count)
		var $idx = 0.U64
		while $idx < count {
			$xs = $xs.append($idx.to_f32() + histogram_bar_inset)
			$idx = $idx + 1
		}
		$xs
	}

	## Bar heights in bin counts; a non-empty bin stays at least 8% of the
	## tallest so it remains visible.
	histogram_heights : List(U32) -> List(F32)
	histogram_heights = |bins| {
		max_bin = bins.fold(0.U32, U32.max).to_f32()
		bins.map(|bin| if (bin == 0) 0.0 else bin.to_f32().max(max_bin * 0.08))
	}

	## Per-bin fill: bins whose centre lies inside `[low, high]` use
	## `active_color`, the rest `muted_color`. Depends on the bin count only,
	## so dragging a thumb recolours without touching bar geometry.
	histogram_fills : U64, RangeValue, SliderDomain, FluentTokens.Rgba, FluentTokens.Rgba -> List(Primitive.MarkColor)
	histogram_fills = |count, value, domain, active_color, muted_color| {
		low_f = frac_from_value(value.low, domain)
		high_f = frac_from_value(value.high, domain)
		var $fills = List.with_capacity(count)
		var $idx = 0.U64
		while $idx < count {
			center : F32
			center = ($idx.to_f32() + 0.5) / count.to_f32()
			in_range = center >= low_f and center <= high_f
			$fills = $fills.append(Color(if (in_range) active_color else muted_color))
			$idx = $idx + 1
		}
		$fills
	}

	## Convert `Progress` into `Hidden`, `Indeterminate`, or clamped `Fraction(0.0..=1.0)`.
	progress_fraction : Progress -> [Hidden, Indeterminate, Fraction(F32)]
	progress_fraction = |p| match p {
		Idle => Hidden
		Indeterminate => Indeterminate
		Determinate({ total: 0, .. }) => Hidden
		Determinate({ completed, total }) => {
			clamped = completed.min(total)
			Fraction(clamped.to_f32() / total.to_f32())
		}
	}

	## Encode `Progress` to the spec introspection word (`idle`, `indeterminate`, or `<completed>/<total>`).
	progress_word : Progress -> Str
	progress_word = |state| match state {
		Idle => "idle"
		Indeterminate => "indeterminate"
		Determinate({ total: 0, .. }) => "idle"
		Determinate({ completed, total }) => "${completed.min(total).to_str()}/${total.to_str()}"
	}

	## Combine InfoBar `title` and `message` into the `a11y-name` contract string.
	info_bar_a11y_name : Str, Str -> Str
	info_bar_a11y_name = |title, message|
		if !title.is_empty() and !message.is_empty() {
			"${title}: ${message}"
		} else if !title.is_empty() {
			title
		} else {
			message
		}

	## Build the imperative announcement input for an InfoBar from its severity, title, and message.
	info_bar_announcement_input : InfoBarSeverity, Str, Str -> FluentLayout.AnnouncementInput
	info_bar_announcement_input = |severity, title, message| {
		text = FluentControls.info_bar_a11y_name(title, message)
		match severity {
			Critical => FluentLayout.AnnouncementInput.{ text, politeness: Assertive, kind: ActionAborted, activity: "roc.infobar.error" }
			Positive => FluentLayout.AnnouncementInput.{ text, politeness: Polite, kind: ActionCompleted, activity: "roc.infobar.success" }
			Warning => FluentLayout.AnnouncementInput.{ text, politeness: Polite, kind: Other, activity: "roc.infobar.warning" }
			Informational => FluentLayout.AnnouncementInput.{ text, politeness: Polite, kind: Other, activity: "roc.infobar.info" }
		}
	}

	## Derive a stable reverse-DNS validation activity identifier (`roc.validation.<slug>`).
	validation_activity_id : Str -> Str
	validation_activity_id = |label| {
		slug = slugify_id(label)
		if (slug.is_empty()) "roc.validation.field" else "roc.validation.${slug}"
	}

	## Whether a validation [Feedback] carries a visible message (any tone other than `Clear`).
	has_feedback : Feedback -> Bool
	has_feedback = |fb| match fb {
		Clear => Bool.False
		Info(_) | Warning(_) | Invalid(_) | Success(_) => Bool.True
	}

	## Whether a validation [Feedback] represents an invalid state (`Invalid(_)`).
	is_feedback_invalid : Feedback -> Bool
	is_feedback_invalid = |fb| match fb {
		Invalid(_) => Bool.True
		Clear | Info(_) | Warning(_) | Success(_) => Bool.False
	}

	## Extract the message text from a [Feedback] (`""` when `Clear`).
	feedback_message : Feedback -> Str
	feedback_message = |fb| match fb {
		Clear => ""
		Info(msg) | Warning(msg) | Invalid(msg) | Success(msg) => msg
	}

	## Semantic foreground `@token` for a [Feedback] tone.
	feedback_color_token : Feedback -> Str
	feedback_color_token = |fb| match fb {
		Invalid(_) => "@text.critical"
		Warning(_) => "@text.warning"
		Success(_) => "@text.success"
		Info(_) | Clear => "@text.secondary"
	}

	## Optional control border `@token` override for a [Feedback] tone.
	feedback_border_token : Feedback -> [DefaultBorder, OverrideBorder(Str)]
	feedback_border_token = |fb| match fb {
		Invalid(_) => OverrideBorder("@field.error.border")
		Warning(_) => OverrideBorder("@text.warning")
		Success(_) => OverrideBorder("@text.success")
		Info(_) | Clear => DefaultBorder
	}

	## Segoe Fluent Icons glyph paired with a [Feedback] tone (`""` for `Clear`).
	feedback_glyph : Feedback -> Str
	feedback_glyph = |fb| match fb {
		Clear => ""
		Info(_) => "\u(E946)"
		Warning(_) => "\u(E7BA)"
		Invalid(_) => "\u(E783)"
		Success(_) => "\u(E73E)"
	}

	## UIA accessibility role for a [Feedback] row (`Alert` for `Invalid`, `Status` otherwise).
	feedback_a11y_role : Feedback -> Primitive.Role
	feedback_a11y_role = |fb| match fb {
		Invalid(_) => Alert
		Clear | Info(_) | Warning(_) | Success(_) => Status
	}

	## Live-region politeness for a [Feedback] row.
	feedback_a11y_live : Feedback -> Primitive.Live
	feedback_a11y_live = |fb| match fb {
		Clear => Off
		Invalid(_) => Assertive
		Info(_) | Warning(_) | Success(_) => Polite
	}

	## Build the imperative announcement input for a control's validation [Feedback].
	validation_announcement_input : Str, Feedback -> FluentLayout.AnnouncementInput
	validation_announcement_input = |label, feedback| {
		activity = FluentControls.validation_activity_id(label)
		match feedback {
			Clear => FluentLayout.AnnouncementInput.{ text: "", politeness: Assertive, kind: ActionAborted, activity }
			Invalid(msg) => FluentLayout.AnnouncementInput.{ text: msg, politeness: Assertive, kind: ActionAborted, activity }
			Warning(msg) => FluentLayout.AnnouncementInput.{ text: msg, politeness: Polite, kind: Other, activity }
			Info(msg) => FluentLayout.AnnouncementInput.{ text: msg, politeness: Polite, kind: Other, activity }
			Success(msg) => FluentLayout.AnnouncementInput.{ text: msg, politeness: Polite, kind: ActionCompleted, activity }
		}
	}

	## SVG glyph path for each `InfoBarSeverity` badge (12x12 viewBox coordinates).
	info_bar_glyph_path : InfoBarSeverity -> Str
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

	## Next requested Boolean when toggling a checkbox or aggregate checkbox.
	next_check_value : CheckState -> Bool
	next_check_value = |state| match state {
		Checked => Bool.False
		Unchecked | Mixed => Bool.True
	}

	## SVG glyph path for checkbox checked/mixed states (12x12 viewBox coordinates).
	checkbox_glyph_path : CheckState -> Str
	checkbox_glyph_path = |state| match state {
		Checked => "M1.8 6.4 L4.8 9.4 L10.2 3.2"
		Mixed => "M2.2 6.0 L9.8 6.0"
		Unchecked => ""
	}

	## Step radio group selection with wrapping across enabled items (Up/Left previous, Down/Right next).
	step_radio_selection : List({ key : Str, enabled : Bool }), Str, Primitive.KeyEvent -> Try(Str, [Ignored])
	step_radio_selection = |items, selected, key_ev| {
		dir = match key_ev.key {
			"ArrowUp" | "ArrowLeft" => Prev
			"ArrowDown" | "ArrowRight" => Next
			_ => return Err(Ignored)
		}
		var $enabled_keys = List.with_capacity(items.len())
		var $current_idx = Missing
		for item in items {
			if item.enabled {
				if item.key == selected {
					$current_idx = At($enabled_keys.len())
				}
				$enabled_keys = $enabled_keys.append(item.key)
			}
		}
		count = $enabled_keys.len()
		if count == 0 {
			return Err(Ignored)
		}
		next_idx = match ($current_idx, dir) {
			(At(idx), Next) => (idx + 1) % count
			(At(idx), Prev) => if (idx == 0) count - 1 else idx - 1
			(Missing, Next) => 0
			(Missing, Prev) => count - 1
		}
		match $enabled_keys.get(next_idx) {
			Ok(key) => Ok(key)
			Err(_) => Err(Ignored)
		}
	}

	## Apply keyboard stepping (`ArrowLeft`/`Right`/`Up`/`Down`, `PageUp`/`PageDown`, `Home`/`End`)
	## to a single-thumb slider.
	step_slider_key : I32, Primitive.KeyEvent, SliderDomain -> Try(I32, [Ignored])
	step_slider_key = |current, key_ev, domain| {
		base = current.max(domain.min).min(domain.max).to_i64()
		span = (domain.max.to_i64() - domain.min.to_i64()).max(0)
		raw_page = (span // 10).max(domain.step.to_i64())
		page_steps = ((raw_page + domain.step.to_i64() - 1) // domain.step.to_i64()) * domain.step.to_i64()
		target = match key_ev.key {
			"ArrowLeft" | "ArrowDown" => base - domain.step.to_i64()
			"ArrowRight" | "ArrowUp" => base + domain.step.to_i64()
			"PageDown" => base - page_steps
			"PageUp" => base + page_steps
			"Home" => domain.min.to_i64()
			"End" => domain.max.to_i64()
			_ => return Err(Ignored)
		}
		Ok(target.max(domain.min.to_i64()).min(domain.max.to_i64()).to_i32_wrap())
	}

	## Apply a UIA `a11y-action` (`Increment`, `Decrement`, `SetValue`) to a single-thumb slider.
	apply_a11y_single_slider_action : I32, Primitive.A11yActionEvent, SliderDomain -> Try(I32, [Ignored])
	apply_a11y_single_slider_action = |current, action, domain| {
		base = current.max(domain.min).min(domain.max).to_i64()
		match action {
			Increment => Ok((base + domain.step.to_i64()).max(domain.min.to_i64()).min(domain.max.to_i64()).to_i32_wrap())
			Decrement => Ok((base - domain.step.to_i64()).max(domain.min.to_i64()).min(domain.max.to_i64()).to_i32_wrap())
			SetValue(val) => {
				rounded = val.round_to_i64_try() ?? base
				Ok(rounded.max(domain.min.to_i64()).min(domain.max.to_i64()).to_i32_wrap())
			}
			Click | Expand | Collapse | Select | AddToSelection | RemoveFromSelection | MarkClick(_) | MarkFocus(_) => Err(Ignored)
		}
	}

	## Listen for unmodified Enter on an enabled, editable field.
	submit_attrs : Signal(Signals.In(ctx, local), a), [Ignore, Handle(HandlerOf(ctx, a))] -> List(Attr(Signals.In(ctx, local)))
	submit_attrs = |value, callback| match callback {
		Ignore => []
		Handle(handler) => [Signals.on("edit-submit", handler.lift().from_payload_by(value, |current, _| current))]
	}

	## Convert a Segoe Fluent Icons `Glyph` into its single-character UTF-8 string.
	glyph_to_str : IconInternal.Glyph -> Str
	glyph_to_str = |glyph|
		hex_to_u32(IconInternal.glyph_code_hex(glyph))
			.map_ok(codepoint_to_utf8)
			?? ""

	## Encode a Unicode scalar value (`0..=0x10FFFF`, excluding UTF-16 surrogates) as UTF-8.
	codepoint_to_utf8 : U32 -> Str
	codepoint_to_utf8 = |cp|
		if cp == 0 or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) {
			""
		} else if cp <= 0x7F {
			Str.from_utf8([cp.to_u8_wrap()]) ?? ""
		} else if cp <= 0x7FF {
			b0 = (0xC0 + (cp // 64)).to_u8_wrap()
			b1 = (0x80 + (cp % 64)).to_u8_wrap()
			Str.from_utf8([b0, b1]) ?? ""
		} else if cp <= 0xFFFF {
			b0 = (0xE0 + (cp // 4096)).to_u8_wrap()
			b1 = (0x80 + ((cp // 64) % 64)).to_u8_wrap()
			b2 = (0x80 + (cp % 64)).to_u8_wrap()
			Str.from_utf8([b0, b1, b2]) ?? ""
		} else {
			b0 = (0xF0 + (cp // 262144)).to_u8_wrap()
			b1 = (0x80 + ((cp // 4096) % 64)).to_u8_wrap()
			b2 = (0x80 + ((cp // 64) % 64)).to_u8_wrap()
			b3 = (0x80 + (cp % 64)).to_u8_wrap()
			Str.from_utf8([b0, b1, b2, b3]) ?? ""
		}

	## Encode `ControlHeight` to the wire word expected by the Win32 layout bridge (`auto`, `<dip>`, or `fill`).
	control_height_word : ControlHeight -> Str
	control_height_word = |height| match height {
		AutoRows => "auto"
		Fixed(dip) => dip.to_str()
		Fill => "fill"
	}

	## Resolve the HC-aware foreground color for a standalone `icon` semantic tone.
	icon_tone_color : FluentTokens.Tokens, SemanticTone -> FluentTokens.Rgba
	icon_tone_color = |tokens, tone|
		if tokens.high_contrast {
			match tone {
				Accent => tokens.accent_text
				_ => tokens.text_primary
			}
		} else {
			match tone {
				Primary => tokens.text_primary
				Secondary => tokens.text_secondary
				Accent => tokens.accent_text
				Positive => tokens.progress.positive
				Warning => tokens.progress.warning
				Critical => tokens.progress.critical
			}
		}

	## Encode a `Selection` to its wire string (`""` for `NoSelection`, key for `Selected(key)`).
	selection_word : Selection -> Str
	selection_word = |selection| match selection {
		NoSelection => ""
		Selected(key) => key
	}

	## Decode a wire key string into a `Selection` (`""` -> `NoSelection`, else `Selected(key)`).
	selection_from_key : Str -> Selection
	selection_from_key = |key| if (key.is_empty()) NoSelection else Selected(key)

	## Step tab strip selection with wrapping (`ArrowLeft`/`ArrowRight`) and `Home`/`End` jumps.
	step_tab_selection : List(Str), Str, Primitive.KeyEvent -> Try(Str, [Ignored])
	step_tab_selection = |keys, selected, key_ev| {
		if key_ev.mods.alt or key_ev.mods.meta {
			return Err(Ignored)
		}
		count = keys.len()
		if count == 0 {
			return Err(Ignored)
		}
		var $current_idx = Missing
		var $i = 0.U64
		for key in keys {
			if key == selected {
				$current_idx = At($i)
			}
			$i = $i + 1
		}
		next_idx = match key_ev.key {
			"Tab" if key_ev.mods.ctrl =>
				if key_ev.mods.shift {
					match $current_idx {
						At(idx) => if (idx == 0) count - 1 else idx - 1
						Missing => count - 1
					}
				} else {
					match $current_idx {
						At(idx) => (idx + 1) % count
						Missing => 0
					}
				}
			"ArrowRight" =>
				match $current_idx {
					At(idx) => (idx + 1) % count
					Missing => 0
				}
			"ArrowLeft" =>
				match $current_idx {
					At(idx) => if (idx == 0) count - 1 else idx - 1
					Missing => count - 1
				}
			"Home" => 0
			"End" => count - 1
			_ => return Err(Ignored)
		}
		match keys.get(next_idx) {
			Ok(key) => Ok(key)
			Err(_) => Err(Ignored)
		}
	}
}

hex_to_u32 : Str -> Try(U32, [InvalidHex])
hex_to_u32 = |raw| {
	bytes = raw.to_utf8()
	if bytes.is_empty() or bytes.len() > 8 {
		return Err(InvalidHex)
	}
	var $acc = 0.U32
	for byte in bytes {
		digit =
			if byte >= '0' and byte <= '9' {
				(byte - '0').to_u32()
			} else if byte >= 'A' and byte <= 'F' {
				(byte - 'A' + 10).to_u32()
			} else if byte >= 'a' and byte <= 'f' {
				(byte - 'a' + 10).to_u32()
			} else {
				return Err(InvalidHex)
			}
		$acc = ($acc * 16) + digit
	}
	Ok($acc)
}

button_view : Signal(ctx, Str), [Press(HandlerOf(ctx, Signals.Click)), HostCopy({ text : Signal(ctx, Str), on_result : Handler(ctx) }), HostAction], Signal(ctx, Bool), [Standard, WindowDefault], Signal(ctx, IconInternal.CommandIcon), FluentControls.ButtonEmphasis, Signal(ctx, Str), [NoHandler, Handle(Handler(ctx))], Bool, Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
button_view = |title, action, enabled, enter_action, icon, emphasis, tooltip, on_system_facts, emit_spec_root, tokens| Signals.state(
	{ hovered: Bool.False, pressed: Bool.False, focused: Bool.False },
	|local| {
		title_l = title.lift()
		enabled_l = enabled.lift()
		icon_l = icon.lift()
		tooltip_l = tooltip.lift()
		tokens_l = tokens.lift()

		on_hover = local.set_value(|s, hovered| { ..s, hovered, pressed: if (hovered) s.pressed else Bool.False })
		on_focus = local.set_value(|s, focused| { ..s, focused, pressed: if (focused) s.pressed else Bool.False })
		on_down = local.set_value(
			|s, ev| match ev {
				Ok(ptr) if ptr.button == 0 => { ..s, pressed: Bool.True }
				_ => s
			},
		)
		on_up = local.set_value(|s, _| { ..s, pressed: Bool.False })

		glyph_text = icon_l.map(
			|ic| match ic {
				IconGlyph(glyph) => FluentControls.glyph_to_str(glyph)
				_ => ""
			},
		)
		has_glyph = glyph_text.map(|s| !s.is_empty())
		has_title = title_l.map(|s| !s.is_empty())

		visual = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Signals.Signal
		paint = visual.map(
			|{ local: s, enabled: en, tokens: t }| {
				visual_state = FluentControls.control_visual_state(en, s.hovered, s.pressed)
				surface = button_surface_paint(t, emphasis, enter_action, visual_state, s.focused)
				border_width = Uniform(if (s.focused) 2.0 else 1.0)
				Primitive.Paint.{
					fill: surface.fill,
					border_color: surface.border_color,
					border_width,
					radius: 4.0,
					clip: Bool.True,
					cursor: if (en) Pointer else Default,
					transitions: motion_transitions(t.reduced_motion, [{ prop: "fill", duration_ms: FluentTokens.brush_transition_ms, ease: EaseOut }]),
				}
			},
		)
		elev_layout = visual.map(
			|{ local: s, enabled: en, tokens: t }| {
				state = button_state_tokens(t, emphasis, FluentControls.control_visual_state(en, s.hovered, s.pressed))
				show_elev = !t.high_contrast and !s.focused and state.bottom_border != state.border and state.bottom_border.a > 0
				if !show_elev {
					Primitive.Layout.{ pos: Absolute, h: Px(0.0) }
				} else if t.dark and emphasis == Standard {
					Primitive.Layout.{
						pos: Absolute,
						inset: Primitive.Insets.{ top: Px(0.0), right: Px(0.0), left: Px(0.0) },
						h: Px(1.0),
					}
				} else {
					Primitive.Layout.{
						pos: Absolute,
						inset: Primitive.Insets.{ right: Px(0.0), bottom: Px(0.0), left: Px(0.0) },
						h: Px(1.0),
					}
				}
			},
		)
		elev_paint = visual.map(
			|{ local: s, enabled: en, tokens: t }| {
				state = button_state_tokens(t, emphasis, FluentControls.control_visual_state(en, s.hovered, s.pressed))
				show_elev = !t.high_contrast and !s.focused and state.bottom_border != state.border and state.bottom_border.a > 0
				Primitive.Paint.{
					fill: if (show_elev) Color(state.bottom_border) else NoFill,
				}
			},
		)
		layout = { has_glyph, has_title }.Signals.Signal.map(
			|{ has_glyph: g, has_title: t }|
				if g and !t {
					Primitive.Layout.{
						dir: Row,
						gap: 0.0,
						pad: Primitive.Edges.{ top: 7.0, right: 7.0, bottom: 7.0, left: 7.0 },
						align: Center,
						justify: Center,
						min_w: Px(32.0),
						min_h: Px(32.0),
					}
				} else {
					Primitive.Layout.{
						dir: Row,
						gap: if (g and t) 8.0 else 0.0,
						pad: Primitive.Edges.{ top: 5.0, right: 11.0, bottom: 6.0, left: 11.0 },
						align: Center,
						justify: Center,
						min_h: Px(32.0),
					}
				},
		)
		text_style = visual.map(
			|{ local: s, enabled: en, tokens: t }| {
				state = button_state_tokens(t, emphasis, FluentControls.control_visual_state(en, s.hovered, s.pressed))
				text_paint_from_preset(t.typography.body, state.text, Center, Ellipsis)
			},
		)
		icon_style = visual.map(
			|{ local: s, enabled: en, tokens: t }| {
				state = button_state_tokens(t, emphasis, FluentControls.control_visual_state(en, s.hovered, s.pressed))
				Primitive.TextPaint.{
					font_family: "Segoe Fluent Icons",
					font_size: 16.0,
					font_weight: 400,
					color: state.text,
					align: Center,
					wrap: NoWrap,
				}
			},
		)
		a11y = { title: title_l, enabled: enabled_l, tooltip: tooltip_l }.Signals.Signal.map(
			|{ title: name, enabled: en, tooltip: desc }| Primitive.A11y.{
				role: Role(Button),
				name: if (name.is_empty()) desc else name,
				description: desc,
				disabled: !en,
				actions: if (en) [Click, Focus] else [],
			},
		)
		(click_binding, action_attrs) = match action {
			Press(on_press) => (OnClick(on_press.lift()), [])
			HostCopy({ text, on_result }) => (
				OnClickRaw(local.set_value(|s, _| s)),
				[
					Signals.attr_s("host-copy", text.lift()),
					Signals.on("host-copy-result", on_result.lift()),
				],
			)
			HostAction => (OnClickRaw(local.set_value(|s, _| s)), [])
		}
		spec_root_attrs = if emit_spec_root {
			default_attrs = if (enter_action == WindowDefault) [Signals.attr("window-default", "true")] else []
			[Signals.attr("spec-kind", "button")].concat(default_attrs)
		} else {
			[]
		}
		asset_icon_attr = Signals.attr_presence(
			"command-icon",
			icon_l.map(
				|ic| match ic {
					IconAsset(path) if !path.is_empty() => Present(path)
					_ => Absent
				},
			),
		)
		icon_elem = Signals.when(
			has_glyph,
			|| Primitive.text(glyph_text, { layout: Signals.const(Primitive.Layout.{ shrink: 0.0 }), style: icon_style }),
			|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
		)
		label_elem = Signals.when(
			has_title,
			|| Primitive.text(title_l, { style: text_style }),
			|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
		)
		elev_elem = Primitive.box({ layout: elev_layout, paint: elev_paint }, [])

		Primitive.box(
			{
				layout,
				paint,
				a11y,
				input: {
					focusable: enabled_l,
					capture_pointer: CaptureOnPress,
					on_click: click_binding,
					on_hover_change: Handle(on_hover),
					on_focus_change: Handle(on_focus),
					on_pointer_down: Handle(on_down),
					on_pointer_up: Handle(on_up),
				},
				extra_attrs: spec_root_attrs
					.append(asset_icon_attr)
					.concat(action_attrs)
					.concat(system_facts_attrs(on_system_facts)),
			},
			[icon_elem, label_elem, elev_elem],
		)
	},
)

text_field_view : Signal(ctx, Str), FluentControls.TextFieldProps(ctx), Bool, Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
text_field_view = |value, props, emit_spec_root, tokens| Signals.state(
	{ hovered: Bool.False, focused: Bool.False, clear_hovered: Bool.False, clear_pressed: Bool.False },
	|local| {
		value_l = value.lift()
		label_l = props.label.lift()
		enabled_l = props.enabled.lift()
		feedback_l = props.feedback.lift()
		tooltip_l = props.tooltip.lift()
		tokens_l = tokens.lift()
		on_input_l = props.on_input.lift()

		on_hover = local.set_value(|s, hovered| { ..s, hovered })
		on_focus_local = local.set_value(|s, focused| { ..s, focused })
		on_focus = match props.on_focus_change {
			Ignore => on_focus_local
			Handle(handler) => on_focus_local.also(handler.lift())
		}
		focus_event_attrs = (
			match props.on_focus {
				Ignore => []
				Handle(handler) => [Signals.on("focus", handler.lift().from_payload_by(Signals.const({}), |_, _| {}))]
			}
		).concat(
			match props.on_blur {
				Ignore => []
				Handle(handler) => [Signals.on("blur", handler.lift().from_payload_by(Signals.const({}), |_, _| {}))]
			},
		)
		on_clear_hover = local.set_value(|s, clear_hovered| { ..s, clear_hovered, clear_pressed: if (clear_hovered) s.clear_pressed else Bool.False })
		on_clear_down = local.set_value(
			|s, ev| match ev {
				Ok(ptr) if ptr.button == 0 => { ..s, clear_pressed: Bool.True }
				_ => s
			},
		)
		on_clear_up = local.set_value(|s, _| { ..s, clear_pressed: Bool.False })
		on_clear_raw = on_input_l.from_payload_by(
			{ value: value_l, enabled: enabled_l }.Signals.Signal,
			|{ value: current, enabled }, _| if (enabled) "" else current,
		)

		has_label = label_l.map(|l| !l.is_empty())
		label_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "label"))
		feedback_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "feedback"))
		has_fb = feedback_l.map(|fb| FluentControls.has_feedback(fb))
		is_invalid = feedback_l.map(|fb| FluentControls.is_feedback_invalid(fb))
		feedback_msg = feedback_l.map(|fb| FluentControls.feedback_message(fb))

		field_state = { local: local.signal(), enabled: enabled_l, invalid: is_invalid, tokens: tokens_l }.Signals.Signal.map(
			|{ local: s, enabled, invalid, tokens: t }| field_state_tokens(t, enabled, s.hovered, s.focused, invalid),
		)
		field_box_paint = { local: local.signal(), invalid: is_invalid, state: field_state, tokens: tokens_l }.Signals.Signal.map(
			|{ local: s, invalid, state, tokens: t }| {
				bw = if (t.high_contrast and (s.focused or invalid)) 2.0 else 1.0
				Primitive.Paint.{
					fill: Color(state.fill),
					border_color: Color(state.border),
					border_width: Uniform(bw),
					radius: 4.0,
					clip: Bool.True,
				}
			},
		)
		bottom_bar_layout = { local: local.signal(), invalid: is_invalid, tokens: tokens_l }.Signals.Signal.map(
			|{ local: s, invalid, tokens: t }| Primitive.Layout.{
				pos: Absolute,
				inset: Primitive.Insets.{ bottom: Px(0.0), left: Px(0.0), right: Px(0.0) },
				h: Px(if (t.high_contrast) 0.0 else if (s.focused or invalid) 2.0 else 1.0),
			},
		)
		bottom_bar_paint = field_state.map(|state| Primitive.Paint.{ fill: Color(state.bottom_border) })
		edit_style = { state: field_state, tokens: tokens_l }.Signals.Signal.map(
			|{ state, tokens: t }| Primitive.TextEditStyle.{
				font_family: t.typography.body.font_family,
				font_size: t.typography.body.font_size,
				color: state.text,
				placeholder_color: state.placeholder,
				selection_color: state.selection,
				caret_color: state.caret,
			},
		)
		edit_a11y = { label: label_l, label_id, feedback_id, invalid: is_invalid, enabled: enabled_l, tooltip: tooltip_l }.Signals.Signal.map(
			|{ label: name, label_id: lid, feedback_id: fid, invalid, enabled, tooltip }| Primitive.A11y.{
				role: Role(TextInput),
				name,
				description: tooltip,
				disabled: !enabled,
				invalid,
				labelled_by: if (name.is_empty()) "" else lid,
				described_by: if (invalid) fid else "",
			},
		)
		root_a11y = if emit_spec_root {
			{ label: label_l, enabled: enabled_l, invalid: is_invalid }.Signals.Signal.map(
				|{ label: name, enabled, invalid }| Primitive.A11y.{
					name,
					disabled: !enabled,
					invalid,
				},
			)
		} else {
			Signals.const(Primitive.A11y.{})
		}

		show_clear = { value: value_l, local: local.signal(), enabled: enabled_l }.Signals.Signal.map(
			|{ value: v, local: s, enabled }| props.input_mode == PlainText and !props.read_only and enabled and s.focused and !v.is_empty(),
		)
		clear_visual_paint = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
			|{ local: s, enabled, tokens: t }| {
				st = variant_state_tokens(t.inline_button, FluentControls.control_visual_state(enabled, s.clear_hovered, s.clear_pressed))
				Primitive.Paint.{
					fill: if (st.fill.a > 0) Color(st.fill) else NoFill,
					radius: 4.0,
				}
			},
		)
		clear_icon_style = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
			|{ local: s, enabled, tokens: t }| {
				st = variant_state_tokens(t.inline_button, FluentControls.control_visual_state(enabled, s.clear_hovered, s.clear_pressed))
				Primitive.TextPaint.{
					font_family: "Segoe Fluent Icons",
					font_size: 12.0,
					font_weight: 400,
					color: st.text,
					align: Center,
					wrap: NoWrap,
				}
			},
		)
		clear_btn = Signals.when(
			show_clear,
			|| Primitive.box(
				{
					layout: Signals.const(
						Primitive.Layout.{
							dir: Stack,
							align: Center,
							justify: Center,
							pad: Primitive.Edges.{ top: 3.0, right: 3.0, bottom: 3.0, left: 0.0 },
							w: Px(31.0),
							h: Px(30.0),
							shrink: 0.0,
						},
					),
					paint: Signals.const(Primitive.Paint.{ cursor: Default }),
					input: {
						focusable: Signals.const(Bool.False),
						capture_pointer: CaptureOnPress,
						on_click: OnClickRaw(on_clear_raw),
						on_hover_change: Handle(on_clear_hover),
						on_pointer_down: Handle(on_clear_down),
						on_pointer_up: Handle(on_clear_up),
					},
				},
				[
					Primitive.box(
						{
							layout: Signals.const(
								Primitive.Layout.{
									dir: Stack,
									align: Center,
									justify: Center,
									w: Px(28.0),
									h: Px(24.0),
									shrink: 0.0,
								},
							),
							paint: clear_visual_paint,
						},
						[Primitive.text(Signals.const("\u(E894)"), { style: clear_icon_style })],
					),
				],
			),
			|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
		)

		label_elem = Signals.when(
			has_label,
			|| Primitive.text(
				label_l,
				{
					layout: Signals.const(Primitive.Layout.{ layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 4.0, left: 0.0 } }),
					style: { enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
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
			),
			|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
		)
		edit_mode : Primitive.TextEditMode
		edit_mode = match props.input_mode {
			PlainText => Plain
			Password => Password
		}
		field_box = Primitive.box(
			{
				layout: Signals.const(
					Primitive.Layout.{
						dir: Stack,
						w: Pct(100.0),
						min_w: Px(64.0),
						h: Px(32.0),
						min_h: Px(32.0),
					},
				),
				paint: field_box_paint,
				input: {
					on_hover_change: Handle(on_hover),
				},
			},
			[
				Primitive.box(
					{
						layout: Signals.const(
							Primitive.Layout.{
								dir: Row,
								align: Center,
								w: Pct(100.0),
								h: Pct(100.0),
							},
						),
					},
					[
						Primitive.text_edit({
							value: value_l,
							placeholder: props.placeholder,
							input_mode: edit_mode,
							multiline: Bool.False,
							read_only: props.read_only,
							enabled: enabled_l,
							layout: Signals.const(
								Primitive.Layout.{
									pad: Primitive.Edges.{ top: 5.0, right: 6.0, bottom: 6.0, left: 10.0 },
									grow: 1.0,
									shrink: 1.0,
									min_h: Px(30.0),
								},
							),
							style: edit_style,
							a11y: edit_a11y,
							on_input: on_input_l,
							on_focus_change: Handle(on_focus),
							extra_attrs: focus_event_attrs.concat(FluentControls.submit_attrs(value_l, props.on_submit)),
						}),
						clear_btn,
					],
				),
				Primitive.box(
					{
						layout: bottom_bar_layout,
						paint: bottom_bar_paint,
					},
					[],
				),
			],
		)
		announce_input = { label: label_l, feedback: feedback_l }.Signals.Signal.map(
			|{ label, feedback }| FluentControls.validation_announcement_input(label, feedback),
		)
		feedback_elem = FluentLayout.with_tracked_announcement(
			announce_input,
			|announce_sig| {
				has_fb_l = has_fb.lift()
				feedback_ll = feedback_l.lift()
				feedback_msg_l = feedback_msg.lift()
				feedback_id_l = feedback_id.lift()
				tokens_ll = tokens_l.lift()
				Signals.when(
					has_fb_l,
					|| Primitive.text(
						feedback_msg_l,
						{
							layout: Signals.const(Primitive.Layout.{ layout_margin: Primitive.Edges.{ top: 4.0, right: 0.0, bottom: 0.0, left: 0.0 } }),
							style: { tokens: tokens_ll, fb: feedback_ll }.Signals.Signal.map(
								|{ tokens: t, fb }| text_paint_from_preset(t.typography.caption, feedback_tone_rgba(t, fb), Start, Wrap),
							),
							a11y: { id: feedback_id_l, fb: feedback_ll }.Signals.Signal.map(
								|{ id, fb }| Primitive.A11y.{
									id,
									role: Role(FluentControls.feedback_a11y_role(fb)),
									live: FluentControls.feedback_a11y_live(fb),
								},
							),
							extra_attrs: [FluentLayout.announce_attr(announce_sig)],
						},
					),
					|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
				)
			},
		)

		spec_attrs = if (emit_spec_root) [Signals.attr("spec-kind", "text-field")] else []
		Primitive.box(
			{
				reference: if (emit_spec_root) props.reference else "",
				layout: Signals.const(FluentControls.control_width_layout(props.width)),
				a11y: root_a11y,
				extra_attrs: spec_attrs.concat(system_facts_attrs(props.on_system_facts)),
			},
			[label_elem, field_box, feedback_elem],
		)
	},
)

text_area_view : Signal(ctx, Str), FluentControls.TextAreaProps(ctx), Bool, Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
text_area_view = |value, props, emit_spec_root, tokens| Signals.state(
	{ hovered: Bool.False, focused: Bool.False },
	|local| {
		value_l = value.lift()
		label_l = props.label.lift()
		enabled_l = props.enabled.lift()
		feedback_l = props.feedback.lift()
		tokens_l = tokens.lift()

		editable = match props.mode {
			ReadOnly => Bool.False
			Editable(_) => Bool.True
		}
		on_input_l = match props.mode {
			ReadOnly => local.set_value(|s, _| s)
			Editable(handler) => handler.lift()
		}

		on_hover = local.set_value(|s, hovered| { ..s, hovered })
		on_focus = local.set_value(|s, focused| { ..s, focused })

		has_label = label_l.map(|l| !l.is_empty())
		label_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "area-label"))
		feedback_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "area-feedback"))
		has_fb = feedback_l.map(|fb| FluentControls.has_feedback(fb))
		is_invalid = feedback_l.map(|fb| FluentControls.is_feedback_invalid(fb))
		feedback_msg = feedback_l.map(|fb| FluentControls.feedback_message(fb))

		field_state = { local: local.signal(), enabled: enabled_l, invalid: is_invalid, tokens: tokens_l }.Signals.Signal.map(
			|{ local: s, enabled, invalid, tokens: t }| field_state_tokens(t, enabled, s.hovered, s.focused, invalid),
		)
		field_box_paint = { local: local.signal(), invalid: is_invalid, state: field_state, tokens: tokens_l }.Signals.Signal.map(
			|{ local: s, invalid, state, tokens: t }| {
				bw = if (t.high_contrast and (s.focused or invalid)) 2.0 else 1.0
				Primitive.Paint.{
					fill: Color(state.fill),
					border_color: Color(state.border),
					border_width: Uniform(bw),
					radius: 4.0,
					clip: Bool.True,
				}
			},
		)
		bottom_bar_layout = { local: local.signal(), invalid: is_invalid, tokens: tokens_l }.Signals.Signal.map(
			|{ local: s, invalid, tokens: t }| Primitive.Layout.{
				pos: Absolute,
				inset: Primitive.Insets.{ bottom: Px(0.0), left: Px(0.0), right: Px(0.0) },
				h: Px(if (t.high_contrast) 0.0 else if (s.focused or invalid) 2.0 else 1.0),
			},
		)
		bottom_bar_paint = field_state.map(|state| Primitive.Paint.{ fill: Color(state.bottom_border) })
		edit_style = { state: field_state, tokens: tokens_l }.Signals.Signal.map(
			|{ state, tokens: t }| Primitive.TextEditStyle.{
				font_family: t.typography.body.font_family,
				font_size: t.typography.body.font_size,
				color: state.text,
				placeholder_color: state.placeholder,
				selection_color: state.selection,
				caret_color: state.caret,
			},
		)
		edit_a11y = { label: label_l, label_id, feedback_id, invalid: is_invalid, enabled: enabled_l }.Signals.Signal.map(
			|{ label: name, label_id: lid, feedback_id: fid, invalid, enabled }| Primitive.A11y.{
				role: Role(TextInput),
				name,
				disabled: !enabled,
				invalid,
				read_only: !editable,
				labelled_by: if (name.is_empty()) "" else lid,
				described_by: if (invalid) fid else "",
			},
		)
		root_a11y = if emit_spec_root {
			{ label: label_l, enabled: enabled_l, invalid: is_invalid }.Signals.Signal.map(
				|{ label: name, enabled, invalid }| Primitive.A11y.{
					name,
					disabled: !enabled,
					invalid,
					read_only: !editable,
				},
			)
		} else {
			Signals.const(Primitive.A11y.{})
		}

		auto_min_h = (props.rows.max(1).to_f32() * 20.0) + 14.0
		(outer_layout, box_layout, edit_layout) = match props.height {
			AutoRows => (
				Primitive.Layout.{ dir: Column, w: Pct(100.0) },
				Primitive.Layout.{ dir: Stack, w: Pct(100.0), min_w: Px(64.0), min_h: Px(auto_min_h) },
				Primitive.Layout.{ pad: Primitive.Edges.{ top: 6.0, right: 10.0, bottom: 6.0, left: 10.0 }, w: Pct(100.0), min_h: Px(auto_min_h) },
			)
			Fixed(h) => {
				fixed_h = h.max(1).to_f32()
				(
					Primitive.Layout.{ dir: Column, w: Pct(100.0) },
					Primitive.Layout.{ dir: Stack, w: Pct(100.0), min_w: Px(64.0), h: Px(fixed_h) },
					Primitive.Layout.{ pad: Primitive.Edges.{ top: 6.0, right: 10.0, bottom: 6.0, left: 10.0 }, w: Pct(100.0), h: Pct(100.0) },
				)
			}
			Fill => (
				Primitive.Layout.{ dir: Column, w: Pct(100.0), h: Pct(100.0), grow: 1.0, min_h: Px(60.0) },
				Primitive.Layout.{ dir: Stack, w: Pct(100.0), min_w: Px(64.0), grow: 1.0, min_h: Px(60.0) },
				Primitive.Layout.{ pad: Primitive.Edges.{ top: 6.0, right: 10.0, bottom: 6.0, left: 10.0 }, w: Pct(100.0), h: Pct(100.0), min_h: Px(60.0) },
			)
		}

		label_elem = Signals.when(
			has_label,
			|| Primitive.text(
				label_l,
				{
					layout: Signals.const(Primitive.Layout.{ layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 4.0, left: 0.0 } }),
					style: { enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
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
			),
			|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
		)
		field_box = Primitive.box(
			{
				layout: Signals.const(box_layout),
				paint: field_box_paint,
				input: {
					on_hover_change: Handle(on_hover),
				},
			},
			[
				Primitive.text_edit({
					value: value_l,
					input_mode: Plain,
					multiline: Bool.True,
					read_only: !editable,
					enabled: enabled_l,
					layout: Signals.const(edit_layout),
					style: edit_style,
					a11y: edit_a11y,
					on_input: on_input_l,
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
		announce_input = { label: label_l, feedback: feedback_l }.Signals.Signal.map(
			|{ label, feedback }| FluentControls.validation_announcement_input(label, feedback),
		)
		feedback_elem = FluentLayout.with_tracked_announcement(
			announce_input,
			|announce_sig| {
				has_fb_l = has_fb.lift()
				feedback_ll = feedback_l.lift()
				feedback_msg_l = feedback_msg.lift()
				feedback_id_l = feedback_id.lift()
				tokens_ll = tokens_l.lift()
				Signals.when(
					has_fb_l,
					|| Primitive.text(
						feedback_msg_l,
						{
							layout: Signals.const(Primitive.Layout.{ layout_margin: Primitive.Edges.{ top: 4.0, right: 0.0, bottom: 0.0, left: 0.0 } }),
							style: { tokens: tokens_ll, fb: feedback_ll }.Signals.Signal.map(
								|{ tokens: t, fb }| text_paint_from_preset(t.typography.caption, feedback_tone_rgba(t, fb), Start, Wrap),
							),
							a11y: { id: feedback_id_l, fb: feedback_ll }.Signals.Signal.map(
								|{ id, fb }| Primitive.A11y.{
									id,
									role: Role(FluentControls.feedback_a11y_role(fb)),
									live: FluentControls.feedback_a11y_live(fb),
								},
							),
							extra_attrs: [FluentLayout.announce_attr(announce_sig)],
						},
					),
					|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
				)
			},
		)

		spec_attrs = if emit_spec_root {
			[
				Signals.attr("spec-kind", "text-area"),
				Signals.attr("editable", if (editable) "true" else "false"),
				Signals.attr("height", FluentControls.control_height_word(props.height)),
				Signals.attr("rows", props.rows.to_str()),
			]
		} else {
			[]
		}
		Primitive.box(
			{
				reference: if (emit_spec_root) props.reference else "",
				layout: Signals.const(outer_layout),
				a11y: root_a11y,
				extra_attrs: spec_attrs.concat(system_facts_attrs(props.on_system_facts)),
			},
			[label_elem, field_box, feedback_elem],
		)
	},
)

system_facts_attrs : [NoHandler, Handle(Handler(ctx))] -> List(Attr(Signals.In(ctx, local)))
system_facts_attrs = |binding| match binding {
	NoHandler => []
	Handle(handler) => [Signals.on("roc-system-facts", handler.lift())]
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

button_state_tokens : FluentTokens.Tokens, FluentControls.ButtonEmphasis, FluentControls.ControlVisualState -> FluentTokens.ButtonStateTokens
button_state_tokens = |tokens, emphasis, state| {
	variant = match emphasis {
		Standard => tokens.button.standard
		Accent => tokens.button.accent
		Subtle => tokens.button.subtle
		Critical => tokens.button.critical
	}
	variant_state_tokens(variant, state)
}

disabled_standard_button_border : FluentTokens.Tokens -> SystemFacts.Rgba
disabled_standard_button_border = |t|
	if t.dark {
		SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x24)
	} else {
		SystemFacts.rgba(0x00, 0x00, 0x00, 0x24)
	}

disabled_standard_button_fill : FluentTokens.Tokens -> SystemFacts.Rgba
disabled_standard_button_fill = |t|
	if t.dark {
		t.button.standard.disabled.fill
	} else {
		SystemFacts.rgba(0x00, 0x00, 0x00, 0x08)
	}

button_surface_paint : FluentTokens.Tokens, FluentControls.ButtonEmphasis, [Standard, WindowDefault], FluentControls.ControlVisualState, Bool -> { fill : [NoFill, Color(SystemFacts.Rgba)], border_color : [NoBorder, Color(SystemFacts.Rgba)] }
button_surface_paint = |t, emphasis, enter_action, visual_state, focused| {
	state = button_state_tokens(t, emphasis, visual_state)
	enabled = visual_state != Disabled
	is_default_std = emphasis == Standard and enter_action == WindowDefault and enabled
	is_disabled_std = emphasis == Standard and !enabled and !t.high_contrast
	border_color = if focused {
		Color(t.focus_outer)
	} else if t.high_contrast {
		Color(state.border)
	} else if is_default_std {
		Color(t.accent_fill)
	} else if is_disabled_std {
		Color(disabled_standard_button_border(t))
	} else if state.border.a > 0 {
		Color(state.border)
	} else {
		NoBorder
	}
	fill = if is_disabled_std {
		Color(disabled_standard_button_fill(t))
	} else if state.fill.a > 0 {
		Color(state.fill)
	} else {
		NoFill
	}
	{ fill, border_color }
}

variant_state_tokens : FluentTokens.ButtonVariantTokens, FluentControls.ControlVisualState -> FluentTokens.ButtonStateTokens
variant_state_tokens = |variant, state| match state {
	Rest => variant.rest
	Hover => variant.hover
	Pressed => variant.pressed
	Disabled => variant.disabled
}

info_bar_tokens_for : FluentTokens.Tokens, FluentControls.InfoBarSeverity -> FluentTokens.InfoBarSeverityTokens
info_bar_tokens_for = |tokens, severity| match severity {
	Informational => tokens.info_bar.informational
	Positive => tokens.info_bar.success
	Warning => tokens.info_bar.warning
	Critical => tokens.info_bar.error
}

## Progress semantics shared by the bar and the ring: hidden when Idle, a
## read-only range when determinate, and `(busy)` text under reduced motion.
progress_a11y : FluentControls.Progress, Str, Bool -> Primitive.A11y
progress_a11y = |progress, label, reduced_motion| match progress {
	Idle | Determinate({ total: 0, .. }) => Primitive.A11y.{
		role: NoRole,
		name: label,
	}
	Determinate({ completed, total }) => {
		clamped = completed.min(total)
		Primitive.A11y.{
			role: Role(Progress),
			name: label,
			value_now: Val(clamped.to_f64()),
			value_min: Val(0.0),
			value_max: Val(total.to_f64()),
			read_only: Bool.True,
		}
	}
	Indeterminate =>
		if reduced_motion {
			Primitive.A11y.{
				role: Role(Label),
				name: if (label.is_empty()) "(busy)" else "${label} (busy)",
			}
		} else {
			Primitive.A11y.{
				role: Role(Progress),
				name: label,
			}
		}
}

## One loop of the indeterminate ring, in ms: two turns per 1.6 s, the
## Lottie's average 450 degrees per second.
ring_spin_ms : U32
ring_spin_ms = 1600

## Ring paint geometry for `size` DIPs: determinate radius
## 0.4425 S and stroke 0.083125 S; indeterminate radius 0.4375 S and stroke
## 0.09375 S, a quarter arc spinning unless motion is reduced.
progress_ring_paint : FluentControls.Progress, F32, FluentTokens.Rgba, Bool -> Primitive.ShapePaint
progress_ring_paint = |progress, size, color, reduced_motion| {
	stroke_w = (size * 0.09375).max(3.0)
	ring_radius = (size - stroke_w) / 2.0
	match FluentControls.progress_fraction(progress) {
		Hidden => Primitive.ShapePaint.{ kind: Path(""), opacity: 0.0 }
		Fraction(fraction) => Primitive.ShapePaint.{
			kind: Path(progress_ring_path(size, ring_radius, fraction)),
			stroke_color: Color(color),
			stroke_width: stroke_w,
			stroke_cap: Round,
		}
		Indeterminate => Primitive.ShapePaint.{
			kind: Path(progress_ring_path(size, ring_radius, 0.25)),
			stroke_color: Color(color),
			stroke_width: stroke_w,
			stroke_cap: Round,
			transform: Primitive.Transform2D.{ rotate_deg: if (reduced_motion) 0.0 else 720.0 },
			transitions: motion_transitions(reduced_motion, [{ prop: "transform", duration_ms: ring_spin_ms, ease: Linear, repeat: Loop }]),
		}
	}
}

## SVG path of a ring arc in a `size` box: radius `radius`, starting at 12
## o'clock and sweeping `fraction` of a turn clockwise. A full turn is two
## half arcs (an SVG arc cannot end where it starts); zero draws nothing.
progress_ring_path : F32, F32, F32 -> Str
progress_ring_path = |size, radius, fraction| {
	c = size.to_f64() / 2.0
	r = radius.to_f64()
	start = "M ${c.to_str()} ${(c - r).to_str()}"
	arc = |large, x, y| "A ${r.to_str()} ${r.to_str()} 0 ${large} 1 ${x.to_str()} ${y.to_str()}"
	if fraction <= 0.0 {
		""
	} else if fraction >= 1.0 {
		"${start} ${arc("1", c, c + r)} ${arc("1", c, c - r)}"
	} else {
		radians = fraction.to_f64() * F64.tau
		"${start} ${arc(if (fraction > 0.5) "1" else "0", c + r * radians.sin(), c - r * radians.cos())}"
	}
}

progress_tone_color : FluentTokens.Tokens, FluentControls.SemanticTone -> FluentTokens.Rgba
progress_tone_color = |tokens, tone| match tone {
	Accent => tokens.progress.accent
	Primary => tokens.progress.primary
	Secondary => tokens.progress.secondary
	Positive => tokens.progress.positive
	Warning => tokens.progress.warning
	Critical => tokens.progress.critical
}

badge_tone_tokens : FluentTokens.Tokens, FluentControls.SemanticTone -> FluentTokens.BadgeToneTokens
badge_tone_tokens = |tokens, tone| match tone {
	Accent => tokens.badge.accent
	Primary => tokens.badge.primary
	Secondary => tokens.badge.secondary
	Positive => tokens.badge.positive
	Warning => tokens.badge.warning
	Critical => tokens.badge.critical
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

checkbox_state_tokens : FluentTokens.Tokens, FluentControls.CheckState, FluentControls.ControlVisualState -> FluentTokens.CheckBoxStateTokens
checkbox_state_tokens = |tokens, check_state, visual| {
	variant = match check_state {
		Unchecked => tokens.checkbox.unchecked
		Checked => tokens.checkbox.checked
		Mixed => tokens.checkbox.indeterminate
	}
	match visual {
		Rest => variant.rest
		Hover => variant.hover
		Pressed => variant.pressed
		Disabled => variant.disabled
	}
}

toggle_switch_state_tokens : FluentTokens.Tokens, Bool, FluentControls.ControlVisualState -> FluentTokens.ToggleSwitchStateTokens
toggle_switch_state_tokens = |tokens, on, visual| {
	variant = if (on) tokens.toggle_switch.on else tokens.toggle_switch.off
	match visual {
		Rest => variant.rest
		Hover => variant.hover
		Pressed => variant.pressed
		Disabled => variant.disabled
	}
}

radio_state_tokens : FluentTokens.Tokens, Bool, FluentControls.ControlVisualState -> FluentTokens.RadioStateTokens
radio_state_tokens = |tokens, selected, visual| {
	variant = if (selected) tokens.radio.checked else tokens.radio.unchecked
	match visual {
		Rest => variant.rest
		Hover => variant.hover
		Pressed => variant.pressed
		Disabled => variant.disabled
	}
}

fresh_map : List(item), (item -> out) -> List(out)
fresh_map = |items, make| items.fold(List.with_capacity(items.len()), |built, item| built.append(make(item)))

checkbox_view : Signal(ctx, Str), Signal(ctx, FluentControls.CheckState), HandlerOf(ctx, Bool), Signal(ctx, Bool), [NoHandler, Handle(Handler(ctx))], Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
checkbox_view = |title, state, on_change, enabled, on_system_facts, tokens| Signals.state(
	{ hovered: Bool.False, pressed: Bool.False, focused: Bool.False },
	|local| {
		title_l = title.lift()
		state_l = state.lift()
		enabled_l = enabled.lift()
		tokens_l = tokens.lift()
		on_change_l = on_change.lift()

		on_hover = local.set_value(|s, hovered| { ..s, hovered })
		on_focus = local.set_value(|s, focused| { ..s, focused })
		on_down = local.set_value(|s, ev| if (ev.is_ok()) { ..s, pressed: Bool.True } else s)
		on_up = local.set_value(|s, _| { ..s, pressed: Bool.False })

		on_click_raw = on_change_l.from_payload_by(
			{ state: state_l, enabled: enabled_l }.Signals.Signal,
			|{ state: st, enabled: en }, _| if (en) FluentControls.next_check_value(st) else (st == Checked),
		)

		visual = { local: local.signal(), state: state_l, enabled: enabled_l, tokens: tokens_l }.Signals.Signal
		root_paint = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Signals.Signal.map(
			|{ local: s, enabled: en, tokens: t }| Primitive.Paint.{
				border_color: if (s.focused) Color(t.focus_outer) else NoBorder,
				border_width: if (s.focused) Uniform(2.0) else Uniform(0.0),
				radius: 7.0,
				cursor: if (en) Pointer else Default,
			},
		)
		box_paint = visual.map(
			|{ local: s, state: st, enabled: en, tokens: t }| {
				cb = checkbox_state_tokens(t, st, FluentControls.control_visual_state(en, s.hovered, s.pressed))
				Primitive.Paint.{
					fill: if (cb.fill.a > 0) Color(cb.fill) else NoFill,
					border_color: if (cb.border.a > 0) Color(cb.border) else NoBorder,
					border_width: Uniform(1.0),
					radius: 4.0,
				}
			},
		)
		glyph_shape = visual.map(
			|{ local: s, state: st, enabled: en, tokens: t }| {
				cb = checkbox_state_tokens(t, st, FluentControls.control_visual_state(en, s.hovered, s.pressed))
				Primitive.ShapePaint.{
					kind: Path(FluentControls.checkbox_glyph_path(st)),
					stroke_color: Color(cb.glyph),
					stroke_width: 1.6,
				}
			},
		)
		label_style = visual.map(
			|{ local: s, state: st, enabled: en, tokens: t }| {
				cb = checkbox_state_tokens(t, st, FluentControls.control_visual_state(en, s.hovered, s.pressed))
				text_paint_from_preset(t.typography.body, cb.label, Start, Wrap)
			},
		)
		a11y = { title: title_l, state: state_l, enabled: enabled_l }.Signals.Signal.map(
			|{ title: name, state: st, enabled: en }| {
				a11y_checked : Primitive.CheckedState
				a11y_checked = match st {
					Unchecked => Unchecked
					Checked => Checked
					Mixed => Mixed
				}
				Primitive.A11y.{
					role: Role(CheckBox),
					name,
					checked: Checked(a11y_checked),
					disabled: !en,
					actions: if (en) [Click, Focus] else [],
				}
			},
		)
		has_glyph = state_l.map(|st| st != Unchecked)
		Primitive.box(
			{
				layout: Signals.const(
					Primitive.Layout.{
						dir: Row,
						gap: 8.0,
						align: Center,
						min_h: Px(32.0),
					},
				),
				paint: root_paint,
				a11y,
				input: {
					focusable: enabled_l,
					on_click: OnClickRaw(on_click_raw),
					on_hover_change: Handle(on_hover),
					on_focus_change: Handle(on_focus),
					on_pointer_down: Handle(on_down),
					on_pointer_up: Handle(on_up),
				},
				extra_attrs: [Signals.attr("spec-kind", "checkbox")].concat(system_facts_attrs(on_system_facts)),
			},
			[
				Primitive.box(
					{
						layout: Signals.const(
							Primitive.Layout.{
								dir: Stack,
								align: Center,
								justify: Center,
								w: Px(20.0),
								h: Px(20.0),
								shrink: 0.0,
							},
						),
						paint: box_paint,
					},
					[
						Signals.when(
							has_glyph,
							|| Primitive.shape({
								layout: Signals.const(Primitive.Layout.{ w: Px(12.0), h: Px(12.0) }),
								shape: glyph_shape,
							}),
							|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
						),
					],
				),
				Primitive.text(title_l, { layout: Signals.const(Primitive.Layout.{ shrink: 1.0 }), style: label_style }),
			],
		)
	},
)

radio_item_view : FluentControls.RadioItem(ctx), Signal(ctx, Str), Signal(ctx, Bool), Signal(ctx, List({ key : Str, enabled : Bool })), HandlerOf(ctx, Str), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
radio_item_view = |item, selected, group_enabled, items_enabled, on_select, tokens| Signals.state(
	{ hovered: Bool.False, pressed: Bool.False, focused: Bool.False },
	|local| {
		label_l = item.label.lift()
		item_enabled_l = { group: group_enabled.lift(), own: item.enabled.lift() }.Signals.Signal.map(|{ group, own }| group and own)
		group_enabled_l = group_enabled.lift()
		selected_l = selected.lift()
		items_enabled_l = items_enabled.lift()
		tokens_l = tokens.lift()
		on_select_l = on_select.lift()

		on_hover = local.set_value(|s, hovered| { ..s, hovered })
		on_focus = local.set_value(|s, focused| { ..s, focused })
		on_down = local.set_value(|s, ev| if (ev.is_ok()) { ..s, pressed: Bool.True } else s)
		on_up = local.set_value(|s, _| { ..s, pressed: Bool.False })

		is_selected = selected_l.map(|sel| sel == item.key)
		on_click_raw = on_select_l.from_payload_by(
			{ selected: selected_l, enabled: item_enabled_l }.Signals.Signal,
			|{ selected: cur, enabled }, _| if (enabled) item.key else cur,
		)
		on_key = on_select_l.from_payload_by(
			{ items: items_enabled_l, selected: selected_l, enabled: group_enabled_l }.Signals.Signal,
			|{ items, selected: cur, enabled }, ev| match ev {
				Ok(key_ev) if enabled => FluentControls.step_radio_selection(items, cur, key_ev) ?? cur
				_ => cur
			},
		)

		visual = { local: local.signal(), selected: is_selected, enabled: item_enabled_l, tokens: tokens_l }.Signals.Signal
		row_paint = { local: local.signal(), enabled: item_enabled_l, tokens: tokens_l }.Signals.Signal.map(
			|{ local: s, enabled, tokens: t }| Primitive.Paint.{
				border_color: if (s.focused) Color(t.focus_outer) else NoBorder,
				border_width: if (s.focused) Uniform(2.0) else Uniform(0.0),
				radius: 7.0,
				cursor: if (enabled) Pointer else Default,
			},
		)
		outer_paint = visual.map(
			|{ local: s, selected: sel, enabled, tokens: t }| {
				rs = radio_state_tokens(t, sel, FluentControls.control_visual_state(enabled, s.hovered, s.pressed))
				Primitive.Paint.{
					fill: if (rs.outer_fill.a > 0) Color(rs.outer_fill) else NoFill,
					border_color: if (rs.outer_border.a > 0) Color(rs.outer_border) else NoBorder,
					border_width: Uniform(1.0),
					radius: 10.0,
				}
			},
		)
		show_dot = { local: local.signal(), selected: is_selected, enabled: item_enabled_l }.Signals.Signal.map(
			|{ local: s, selected: sel, enabled }| sel or (enabled and s.pressed),
		)
		dot_layout = { local: local.signal(), selected: is_selected, enabled: item_enabled_l }.Signals.Signal.map(
			|{ local: s, selected: sel, enabled }| {
				sz = if !sel {
					8.0
				} else {
					match FluentControls.control_visual_state(enabled, s.hovered, s.pressed) {
						Hover => 12.0
						Pressed => 8.0
						Rest | Disabled => 10.0
					}
				}
				Primitive.Layout.{
					w: Px(sz),
					h: Px(sz),
					shrink: 0.0,
				}
			},
		)
		dot_paint = visual.map(
			|{ local: s, selected: sel, enabled, tokens: t }| {
				rs = radio_state_tokens(t, sel, FluentControls.control_visual_state(enabled, s.hovered, s.pressed))
				Primitive.Paint.{
					fill: if (rs.dot_fill.a > 0) Color(rs.dot_fill) else NoFill,
					border_color: if (rs.dot_border.a > 0) Color(rs.dot_border) else NoBorder,
					border_width: Uniform(if (rs.dot_border.a > 0) 1.0 else 0.0),
					radius: 7.0,
				}
			},
		)
		label_style = visual.map(
			|{ local: s, selected: sel, enabled, tokens: t }| {
				rs = radio_state_tokens(t, sel, FluentControls.control_visual_state(enabled, s.hovered, s.pressed))
				text_paint_from_preset(t.typography.body, rs.label, Start, Wrap)
			},
		)
		a11y = { label: label_l, selected: is_selected, enabled: item_enabled_l }.Signals.Signal.map(
			|{ label: name, selected: sel, enabled }| Primitive.A11y.{
				role: Role(Radio),
				name,
				checked: Checked(if (sel) Checked else Unchecked),
				disabled: !enabled,
				actions: if (enabled) [Click, Focus] else [],
			},
		)
		Primitive.box(
			{
				layout: Signals.const(
					Primitive.Layout.{
						dir: Row,
						gap: 8.0,
						align: Center,
						min_h: Px(32.0),
					},
				),
				paint: row_paint,
				a11y,
				input: {
					focusable: item_enabled_l,
					on_click: OnClickRaw(on_click_raw),
					on_hover_change: Handle(on_hover),
					on_focus_change: Handle(on_focus),
					on_pointer_down: Handle(on_down),
					on_pointer_up: Handle(on_up),
					on_key_down: Handle(on_key),
				},
				extra_attrs: [Signals.attr("spec-choice-key", item.key)],
			},
			[
				Primitive.box(
					{
						layout: Signals.const(
							Primitive.Layout.{
								dir: Stack,
								align: Center,
								justify: Center,
								w: Px(20.0),
								h: Px(20.0),
								shrink: 0.0,
							},
						),
						paint: outer_paint,
					},
					[
						Signals.when(
							show_dot,
							|| Primitive.box({ layout: dot_layout, paint: dot_paint }, []),
							|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
						),
					],
				),
				Primitive.text(label_l, { layout: Signals.const(Primitive.Layout.{ shrink: 1.0 }), style: label_style }),
			],
		)
	},
)

## Gap before each histogram bar, in bins (5% each side of a 90% bar for crisp ~1-2px spacing).
histogram_bar_inset : F32
histogram_bar_inset = 0.05

## Width of each histogram bar, in bins.
histogram_bar_width : F32
histogram_bar_width = 0.90

## Histogram bar corner radius (`layer-rect-radius`). The host applies it in
## world units, where it is clamped to half the bar width.
histogram_bar_radius : F32
histogram_bar_radius = 2.0

is_activation_key : Str -> Bool
is_activation_key = |key| key == "Enter" or key == " " or key == "Space"

info_bar_dismiss_button : HandlerOf(ctx, {}), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
info_bar_dismiss_button = |on_dismiss, tokens| Signals.state(
	{ hovered: Bool.False, pressed: Bool.False, focused: Bool.False },
	|local| {
		tokens_l = tokens.lift()
		on_dismiss_l = on_dismiss.lift()
		on_hover = local.set_value(|s, hovered| { ..s, hovered })
		on_focus = local.set_value(|s, focused| { ..s, focused })
		on_down = local.set_value(|s, ev| if (ev.is_ok()) { ..s, pressed: Bool.True } else s)
		on_up = local.set_value(|s, _| { ..s, pressed: Bool.False })
		on_click_raw = on_dismiss_l.from_payload_by(Signals.const({}), |_, _| {})

		visual = { local: local.signal(), tokens: tokens_l }.Signals.Signal
		paint = visual.map(
			|{ local: s, tokens: t }| {
				state = variant_state_tokens(t.info_bar.close, FluentControls.control_visual_state(Bool.True, s.hovered, s.pressed))
				Primitive.Paint.{
					fill: if (state.fill.a > 0) Color(state.fill) else NoFill,
					border_color: if (s.focused) Color(t.focus_outer) else NoBorder,
					border_width: if (s.focused) Uniform(2.0) else Uniform(0.0),
					radius: 4.0,
					cursor: Pointer,
					transitions: motion_transitions(t.reduced_motion, [{ prop: "fill", duration_ms: FluentTokens.brush_transition_ms, ease: EaseOut }]),
				}
			},
		)
		glyph_shape = visual.map(
			|{ local: s, tokens: t }| {
				state = variant_state_tokens(t.info_bar.close, FluentControls.control_visual_state(Bool.True, s.hovered, s.pressed))
				Primitive.ShapePaint.{
					kind: Path("M2 2 L14 14 M14 2 L2 14"),
					stroke_color: Color(state.text),
					stroke_width: 1.5,
				}
			},
		)
		Primitive.box(
			{
				layout: Signals.const(
					Primitive.Layout.{
						dir: Stack,
						align: Center,
						justify: Center,
						w: Px(38.0),
						h: Px(38.0),
						shrink: 0.0,
					},
				),
				paint,
				a11y: Signals.const(
					Primitive.A11y.{
						role: Role(Button),
						name: "Close",
						actions: [Click, Focus],
					},
				),
				input: {
					focusable: Signals.const(Bool.True),
					on_click: OnClickRaw(on_click_raw),
					on_hover_change: Handle(on_hover),
					on_focus_change: Handle(on_focus),
					on_pointer_down: Handle(on_down),
					on_pointer_up: Handle(on_up),
				},
			},
			[
				Primitive.shape({
					layout: Signals.const(Primitive.Layout.{ w: Px(16.0), h: Px(16.0) }),
					shape: glyph_shape,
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

bool_word : Bool -> Str
bool_word = |value| if (value) "true" else "false"

tab_strip_root_layout : Primitive.Layout
tab_strip_root_layout = Primitive.Layout.{
	dir: Column,
	gap: 0.0,
	align: Start,
	justify: Start,
	w: Auto,
}

tab_strip_row_layout : FluentControls.TabStyle -> Primitive.Layout
tab_strip_row_layout = |style| match style {
	Underline => Primitive.Layout.{
		dir: Row,
		gap: 0.0,
		pad: Primitive.Edges.{ top: 4.0, right: 0.0, bottom: 4.0, left: 0.0 },
		align: Center,
		justify: Start,
		w: Auto,
	}
	Segmented => Primitive.Layout.{
		dir: Row,
		gap: 2.0,
		pad: Primitive.edges_all(3.0),
		align: Center,
		justify: Start,
		w: Auto,
	}
	Document => Primitive.Layout.{
		dir: Row,
		gap: 2.0,
		pad: Primitive.Edges.{ top: 4.0, right: 0.0, bottom: 0.0, left: 0.0 },
		align: End,
		justify: Start,
		w: Pct(100.0),
	}
}

list_box_theme_specs : List((Signals.AttrName, (FluentTokens.Tokens -> Str)))
list_box_theme_specs = [
	("choice-bg", |t| FluentTokens.format_rgba(t.choice_list.list_bg)),
	("choice-border", |t| FluentTokens.format_rgba(t.choice_list.list_border)),
	("choice-focus-border", |t| FluentTokens.format_rgba(t.choice_list.combo_focus_border)),
	("choice-hover-fill", |t| FluentTokens.format_rgba(t.choice_list.hover_fill)),
	("choice-item-hover-fill", |t| FluentTokens.format_rgba(t.choice_list.hover_fill)),
	("choice-pressed-fill", |t| FluentTokens.format_rgba(t.choice_list.pressed_fill)),
	("choice-selected-fill", |t| FluentTokens.format_rgba(t.choice_list.selected_fill)),
	("choice-selected-hover-fill", |t| FluentTokens.format_rgba(t.choice_list.selected_hover_fill)),
	("choice-pill", |t| FluentTokens.format_rgba(t.choice_list.pill)),
	("choice-text", |t| FluentTokens.format_rgba(t.choice_list.text)),
	("choice-selected-text", |t| FluentTokens.format_rgba(t.choice_list.selected_text)),
	("choice-disabled-text", |t| FluentTokens.format_rgba(t.choice_list.disabled_text)),
	("choice-hc", |t| bool_word(t.high_contrast)),
	("choice-font-family", |t| t.typography.body.font_family),
	("choice-label-color", |t| FluentTokens.format_rgba(t.choice_list.label)),
]

combo_box_theme_specs : List((Signals.AttrName, (FluentTokens.Tokens -> Str)))
combo_box_theme_specs = [
	("choice-bg", |t| FluentTokens.format_rgba(t.choice_list.combo_bg)),
	("choice-hover-bg", |t| FluentTokens.format_rgba(t.choice_list.combo_hover_bg)),
	("choice-pressed-bg", |t| FluentTokens.format_rgba(t.choice_list.combo_pressed_bg)),
	("choice-disabled-bg", |t| FluentTokens.format_rgba(t.choice_list.combo_disabled_bg)),
	("choice-border", |t| FluentTokens.format_rgba(t.choice_list.combo_border)),
	("choice-hover-border", |t| FluentTokens.format_rgba(t.choice_list.combo_hover_border)),
	("choice-focus-border", |t| FluentTokens.format_rgba(t.choice_list.combo_focus_border)),
	("choice-text", |t| FluentTokens.format_rgba(t.choice_list.text)),
	("choice-disabled-text", |t| FluentTokens.format_rgba(t.choice_list.disabled_text)),
	("choice-chevron", |t| FluentTokens.format_rgba(t.choice_list.chevron)),
	("choice-popup-bg", |t| FluentTokens.format_rgba(t.choice_list.popup_bg)),
	("choice-popup-border", |t| FluentTokens.format_rgba(t.choice_list.popup_border)),
	("choice-item-hover-fill", |t| FluentTokens.format_rgba(t.choice_list.hover_fill)),
	("choice-selected-fill", |t| FluentTokens.format_rgba(t.choice_list.selected_fill)),
	("choice-selected-hover-fill", |t| FluentTokens.format_rgba(t.choice_list.selected_hover_fill)),
	("choice-pill", |t| FluentTokens.format_rgba(t.choice_list.pill)),
	("choice-selected-text", |t| FluentTokens.format_rgba(t.choice_list.selected_text)),
	("choice-hc", |t| bool_word(t.high_contrast)),
	("choice-font-family", |t| t.typography.body.font_family),
	("choice-label-color", |t| FluentTokens.format_rgba(t.choice_list.label)),
]

list_box_theme_pairs : FluentTokens.Tokens -> List((Signals.AttrName, Str))
list_box_theme_pairs = |t| fresh_map(list_box_theme_specs, |(name, read)| (name, read(t)))

combo_box_theme_pairs : FluentTokens.Tokens -> List((Signals.AttrName, Str))
combo_box_theme_pairs = |t| fresh_map(combo_box_theme_specs, |(name, read)| (name, read(t)))

list_box_theme_attrs : Signal(ctx, FluentTokens.Tokens) -> List(Attr(ctx))
list_box_theme_attrs = |tokens| fresh_map(list_box_theme_specs, |(name, read)| Signals.attr_s(name, tokens.map(read)))

combo_box_theme_attrs : Signal(ctx, FluentTokens.Tokens) -> List(Attr(ctx))
combo_box_theme_attrs = |tokens| fresh_map(combo_box_theme_specs, |(name, read)| Signals.attr_s(name, tokens.map(read)))

tab_item_view : FluentControls.TabItem(ctx), Signal(ctx, Str), HandlerOf(ctx, Str), FluentControls.TabStyle, List(Str), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
tab_item_view = |item, selected, on_select, style, tab_keys, tokens| Signals.state(
	{ hovered: Bool.False, pressed: Bool.False, focused: Bool.False },
	|local| {
		label_l = item.label.lift()
		badge_l = item.badge.lift()
		icon_l = item.icon.lift()
		selected_l = selected.lift()
		tokens_l = tokens.lift()
		on_select_l = on_select.lift()

		on_hover = local.set_value(|s, hovered| { ..s, hovered, pressed: if (hovered) s.pressed else Bool.False })
		on_focus = local.set_value(|s, focused| { ..s, focused, pressed: if (focused) s.pressed else Bool.False })
		on_down = local.set_value(
			|s, ev| match ev {
				Ok(ptr) if ptr.button == 0 => { ..s, pressed: Bool.True }
				_ => s
			},
		)
		on_up = local.set_value(|s, _| { ..s, pressed: Bool.False })

		is_selected = selected_l.map(|sel| sel == item.key)
		on_click_raw = on_select_l.from_payload_by(Signals.const({}), |_, _| item.key)
		on_key = on_select_l.from_payload_by(
			selected_l,
			|cur, ev| match ev {
				Ok(key_ev) =>
					if is_activation_key(key_ev.key) {
						item.key
					} else {
						FluentControls.step_tab_selection(tab_keys, cur, key_ev) ?? cur
					}
				_ => cur
			},
		)
		on_a11y = on_select_l.from_payload_by(
			selected_l,
			|cur, ev| match ev {
				Ok(Click) => item.key
				_ => cur
			},
		)

		glyph_text = icon_l.map(
			|ic| match ic {
				IconGlyph(glyph) => FluentControls.glyph_to_str(glyph)
				_ => ""
			},
		)
		has_glyph = glyph_text.map(|s| !s.is_empty())
		badge_text = badge_l.map(
			|b| match b {
				NoBadge => ""
				Badge(text) => text
			},
		)
		has_badge = badge_text.map(|s| !s.is_empty())

		visual = { local: local.signal(), selected: is_selected, tokens: tokens_l }.Signals.Signal
		tab_text_color = |s, sel, t| match style {
			Segmented =>
				if sel {
					t.tab.pill_text
				} else if s.pressed {
					t.tab.pressed_text
				} else if s.hovered {
					t.tab.hover_text
				} else {
					t.tab.text
				}
			Underline | Document =>
				if sel {
					if s.pressed {
						t.tab.selected_pressed_text
					} else if s.hovered {
						t.tab.selected_hover_text
					} else {
						t.tab.selected_text
					}
				} else if s.pressed {
					t.tab.pressed_text
				} else if s.hovered {
					t.tab.hover_text
				} else {
					t.tab.text
				}
		}
		item_paint = visual.map(
			|{ local: s, selected: sel, tokens: t }| match style {
				Segmented => {
					fill = if sel {
						Color(t.tab.pill_fill)
					} else if s.pressed {
						if (t.tab.pressed_fill.a > 0) Color(t.tab.pressed_fill) else NoFill
					} else if s.hovered {
						if (t.tab.hover_fill.a > 0) Color(t.tab.hover_fill) else NoFill
					} else {
						NoFill
					}
					border_color = if s.focused {
						Color(t.focus_outer)
					} else if sel {
						Color(t.tab.pill_border)
					} else {
						NoBorder
					}
					Primitive.Paint.{
						fill,
						border_color,
						border_width: Uniform(if (s.focused) 2.0 else if (sel) 1.0 else 0.0),
						radius: 4.0,
						cursor: Pointer,
						transitions: motion_transitions(t.reduced_motion, [{ prop: "fill", duration_ms: FluentTokens.brush_transition_ms, ease: EaseOut }]),
					}
				}
				Underline | Document => {
					fill = if s.pressed {
						if (t.tab.pressed_fill.a > 0) Color(t.tab.pressed_fill) else NoFill
					} else if s.hovered {
						if (t.tab.hover_fill.a > 0) Color(t.tab.hover_fill) else NoFill
					} else {
						NoFill
					}
					Primitive.Paint.{
						fill,
						border_color: if (s.focused) Color(t.focus_outer) else NoBorder,
						border_width: Uniform(if (s.focused) 2.0 else 0.0),
						radius: 4.0,
						cursor: Pointer,
						transitions: motion_transitions(t.reduced_motion, [{ prop: "fill", duration_ms: FluentTokens.brush_transition_ms, ease: EaseOut }]),
					}
				}
			},
		)
		label_style = visual.map(
			|{ local: s, selected: sel, tokens: t }|
				text_paint_from_preset(t.typography.body, tab_text_color(s, sel, t), Center, NoWrap),
		)
		icon_style = visual.map(
			|{ local: s, selected: sel, tokens: t }| Primitive.TextPaint.{
				font_family: "Segoe Fluent Icons",
				font_size: 16.0,
				font_weight: 400,
				color: tab_text_color(s, sel, t),
				align: Center,
				wrap: NoWrap,
			},
		)
		badge_paint = { selected: is_selected, tokens: tokens_l }.Signals.Signal.map(
			|{ selected: sel, tokens: t }| {
				bt = if (sel) t.badge.accent else t.badge.secondary
				Primitive.Paint.{
					fill: Color(bt.fill),
					border_color: if (t.high_contrast) Color(t.stroke_strong) else NoBorder,
					border_width: Uniform(if (t.high_contrast) 1.0 else 0.0),
					radius: 999.0,
				}
			},
		)
		badge_text_style = { selected: is_selected, tokens: tokens_l }.Signals.Signal.map(
			|{ selected: sel, tokens: t }| {
				bt = if (sel) t.badge.accent else t.badge.secondary
				text_paint_from_preset(t.typography.badge, bt.text, Center, NoWrap)
			},
		)
		icon_elem = Signals.when(
			has_glyph,
			|| Primitive.text(
				glyph_text,
				{
					layout: Signals.const(
						Primitive.Layout.{
							layout_margin: Primitive.Edges.{ top: 0.0, right: 8.0, bottom: 0.0, left: 0.0 },
							shrink: 0.0,
						},
					),
					style: icon_style,
				},
			),
			|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
		)
		badge_elem = Signals.when(
			has_badge,
			|| Primitive.box(
				{
					layout: Signals.const(
						Primitive.Layout.{
							dir: Row,
							pad: Primitive.Edges.{ top: 1.0, right: 6.0, bottom: 1.0, left: 6.0 },
							layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 0.0, left: 6.0 },
							align: Center,
							justify: Center,
							min_w: Px(18.0),
							min_h: Px(18.0),
							shrink: 0.0,
						},
					),
					paint: badge_paint,
				},
				[Primitive.text(badge_text, { style: badge_text_style })],
			),
			|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
		)
		content_pad = match style {
			Underline | Document => Primitive.Edges.{ top: 10.0, right: 12.0, bottom: 10.0, left: 12.0 }
			Segmented => Primitive.Edges.{ top: 5.0, right: 10.0, bottom: 5.0, left: 10.0 }
		}
		content_row = Primitive.box(
			{
				layout: Signals.const(
					Primitive.Layout.{
						dir: Row,
						gap: 0.0,
						pad: content_pad,
						align: Center,
						justify: Center,
					},
				),
			},
			[
				icon_elem,
				Primitive.text(label_l, { style: label_style }),
				badge_elem,
			],
		)
		indicator_nodes = match style {
			Segmented | Document => []
			Underline => [
				Primitive.box(
					{
						layout: Signals.const(
							Primitive.Layout.{
								pos: Absolute,
								inset: Primitive.Insets.{ bottom: Px(0.0), right: Px(12.0), left: Px(12.0) },
								h: Px(3.0),
							},
						),
						paint: { selected: is_selected, tokens: tokens_l }.Signals.Signal.map(
							|{ selected: sel, tokens: t }| Primitive.Paint.{
								fill: if (sel) Color(t.tab.indicator) else NoFill,
								radius: 1.5,
								opacity: if (sel) 1.0 else 0.0,
								transitions: motion_transitions(t.reduced_motion, [{ prop: "opacity", duration_ms: FluentTokens.control_fast_ms, ease: EaseOut }]),
							},
						),
					},
					[],
				),
			]
		}
		asset_icon_attr = Signals.attr_presence(
			"command-icon",
			icon_l.map(
				|ic| match ic {
					IconAsset(path) if !path.is_empty() => Present(path)
					_ => Absent
				},
			),
		)
		a11y = { label: label_l, selected: is_selected }.Signals.Signal.map(
			|{ label: name, selected: sel }| Primitive.A11y.{
				role: Role(Tab),
				name,
				selected: Selected(sel),
				actions: [Click, Focus],
			},
		)
		Primitive.box(
			{
				layout: Signals.const(
					Primitive.Layout.{
						dir: Stack,
						align: Stretch,
						justify: Center,
						shrink: 0.0,
						min_h: Px(if (style == Underline) 40.0 else 28.0),
					},
				),
				paint: item_paint,
				a11y,
				input: {
					focusable: Signals.const(Bool.True),
					capture_pointer: CaptureOnPress,
					on_click: OnClickRaw(on_click_raw),
					on_hover_change: Handle(on_hover),
					on_focus_change: Handle(on_focus),
					on_pointer_down: Handle(on_down),
					on_pointer_up: Handle(on_up),
					on_key_down: Handle(on_key),
					on_a11y_action: Handle(on_a11y),
				},
				extra_attrs: [
					Signals.attr("spec-choice-key", item.key),
					asset_icon_attr,
				],
			},
			[content_row].concat(indicator_nodes),
		)
	},
)

toolbar_button_view : FluentControls.ToolbarButtonItem(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
toolbar_button_view = |btn, tokens| Signals.state(
	{ hovered: Bool.False, pressed: Bool.False, focused: Bool.False },
	|local| {
		title_l = btn.title.lift()
		enabled_l = btn.enabled.lift()
		icon_l = btn.icon.lift()
		tooltip_l = btn.tooltip.lift()
		tokens_l = tokens.lift()

		on_hover = local.set_value(|s, hovered| { ..s, hovered, pressed: if (hovered) s.pressed else Bool.False })
		on_focus = local.set_value(|s, focused| { ..s, focused, pressed: if (focused) s.pressed else Bool.False })
		on_down = local.set_value(
			|s, ev| match ev {
				Ok(ptr) if ptr.button == 0 => { ..s, pressed: Bool.True }
				_ => s
			},
		)
		on_up = local.set_value(|s, _| { ..s, pressed: Bool.False })

		glyph_text = icon_l.map(
			|ic| match ic {
				IconGlyph(glyph) => FluentControls.glyph_to_str(glyph)
				_ => ""
			},
		)
		has_glyph = glyph_text.map(|s| !s.is_empty())
		has_title = title_l.map(|s| !s.is_empty())

		visual = { local: local.signal(), enabled: enabled_l, tokens: tokens_l }.Signals.Signal
		paint = visual.map(
			|{ local: s, enabled: en, tokens: t }| {
				st = variant_state_tokens(t.toolbar_button, FluentControls.control_visual_state(en, s.hovered, s.pressed))
				Primitive.Paint.{
					fill: if (st.fill.a > 0) Color(st.fill) else NoFill,
					border_color: if (s.focused) Color(t.focus_outer) else NoBorder,
					border_width: Uniform(if (s.focused) 2.0 else 0.0),
					radius: 4.0,
					clip: Bool.True,
					cursor: if (en) Pointer else Default,
					transitions: motion_transitions(t.reduced_motion, [{ prop: "fill", duration_ms: FluentTokens.brush_transition_ms, ease: EaseOut }]),
				}
			},
		)
		layout = { has_glyph, has_title }.Signals.Signal.map(
			|{ has_glyph: g, has_title: t }|
				if g and !t {
					Primitive.Layout.{
						dir: Row,
						gap: 0.0,
						pad: Primitive.edges_all(7.0),
						align: Center,
						justify: Center,
						min_w: Px(32.0),
						min_h: Px(32.0),
					}
				} else {
					Primitive.Layout.{
						dir: Row,
						gap: if (g and t) 8.0 else 0.0,
						pad: Primitive.Edges.{ top: 5.0, right: 10.0, bottom: 6.0, left: 10.0 },
						align: Center,
						justify: Center,
						min_h: Px(32.0),
					}
				},
		)
		text_style = visual.map(
			|{ local: s, enabled: en, tokens: t }| {
				st = variant_state_tokens(t.toolbar_button, FluentControls.control_visual_state(en, s.hovered, s.pressed))
				text_paint_from_preset(t.typography.body, st.text, Center, Ellipsis)
			},
		)
		icon_style = visual.map(
			|{ local: s, enabled: en, tokens: t }| {
				st = variant_state_tokens(t.toolbar_button, FluentControls.control_visual_state(en, s.hovered, s.pressed))
				Primitive.TextPaint.{
					font_family: "Segoe Fluent Icons",
					font_size: 16.0,
					font_weight: 400,
					color: st.text,
					align: Center,
					wrap: NoWrap,
				}
			},
		)
		a11y = { title: title_l, enabled: enabled_l, tooltip: tooltip_l }.Signals.Signal.map(
			|{ title: name, enabled: en, tooltip: desc }| Primitive.A11y.{
				role: Role(Button),
				name: if (name.is_empty()) desc else name,
				description: desc,
				disabled: !en,
				actions: if (en) [Click, Focus] else [],
			},
		)
		asset_icon_attr = Signals.attr_presence(
			"command-icon",
			icon_l.map(
				|ic| match ic {
					IconAsset(path) if !path.is_empty() => Present(path)
					_ => Absent
				},
			),
		)
		icon_elem = Signals.when(
			has_glyph,
			|| Primitive.text(glyph_text, { layout: Signals.const(Primitive.Layout.{ shrink: 0.0 }), style: icon_style }),
			|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
		)
		label_elem = Signals.when(
			has_title,
			|| Primitive.text(title_l, { style: text_style }),
			|| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }) }, []),
		)
		Primitive.box(
			{
				layout,
				paint,
				a11y,
				input: {
					focusable: enabled_l,
					capture_pointer: CaptureOnPress,
					on_click: OnClick(btn.on_press.lift()),
					on_hover_change: Handle(on_hover),
					on_focus_change: Handle(on_focus),
					on_pointer_down: Handle(on_down),
					on_pointer_up: Handle(on_up),
				},
				extra_attrs: [
					Signals.attr("spec-kind", "toolbar-button"),
					Signals.attr("command-key", btn.key),
					asset_icon_attr,
				],
			},
			[icon_elem, label_elem],
		)
	},
)

# --- Zero-facts host-tokenized helpers (`@token` + native state paint) ---

host_default_text_color_rgba : SystemFacts.Rgba
host_default_text_color_rgba = SystemFacts.rgb(0xFF, 0xFF, 0xFF)

host_default_placeholder_color_rgba : SystemFacts.Rgba
host_default_placeholder_color_rgba = SystemFacts.rgba(0xFF, 0xFF, 0xFF, 138)

empty_static_box : () -> Elem(ctx)
empty_static_box = || Primitive.static_box({ layout: { w: Px(0.0), h: Px(0.0) } }, [])

# Hosted `@token` controls re-resolve fills directly on Light/Dark/accent theme
# changes; skipping `fill` transitions prevents stale cross-theme fill/text mismatches.
brush_fill_transitions : List(Primitive.Transition)
brush_fill_transitions = []

faster_fill_transitions : List(Primitive.Transition)
faster_fill_transitions = []

optional_str : Str -> [Absent, Present(Str)]
optional_str = |s| if (s.is_empty()) Absent else Present(s)

optional_str_sig : Signal(ctx, Str) -> Signal(ctx, [Absent, Present(Str)])
optional_str_sig = |sig| sig.map(optional_str)

disabled_presence : Signal(ctx, Bool) -> Signal(ctx, [Absent, Present(Str)])
disabled_presence = |enabled| enabled.map(|en| if (en) Absent else Present("true"))

true_presence : Signal(ctx, Bool) -> Signal(ctx, [Absent, Present(Str)])
true_presence = |flag| flag.map(|v| if (v) Present("true") else Absent)

click_focus_actions : Signal(ctx, Bool) -> Signal(ctx, [Absent, Present(Str)])
click_focus_actions = |enabled| enabled.map(|en| if (en) Present("click,focus") else Absent)

slider_a11y_actions : Signal(ctx, Bool) -> Signal(ctx, [Absent, Present(Str)])
slider_a11y_actions = |enabled| enabled.map(|en| if (en) Present("focus,set-value,increment,decrement") else Absent)

pointer_cursor_sig : Signal(ctx, Bool) -> Signal(ctx, Str)
pointer_cursor_sig = |enabled| enabled.map(|en| if (en) "pointer" else "default")

feedback_tone_rgba : FluentTokens.Tokens, FluentControls.Feedback -> FluentTokens.Rgba
feedback_tone_rgba = |t, fb| match fb {
	Invalid(_) => t.field.error_text
	Warning(_) => t.progress.warning
	Success(_) => t.progress.positive
	Info(_) | Clear => t.text_secondary
}

semantic_text_token : FluentControls.SemanticTone -> Str
semantic_text_token = |tone| match tone {
	Primary => "@text.primary"
	Secondary => "@text.secondary"
	Accent => "@text.accent"
	Positive => "@text.success"
	Warning => "@text.warning"
	Critical => "@text.critical"
}

progress_tone_token : FluentControls.SemanticTone -> Str
progress_tone_token = |tone| match tone {
	Accent => "@progress.fill"
	Primary => "@text.primary"
	Secondary => "@text.secondary"
	Positive => "@text.success"
	Warning => "@text.warning"
	Critical => "@text.critical"
}

badge_fill_token : FluentControls.SemanticTone -> Str
badge_fill_token = |tone| match tone {
	Accent => "@badge.accent.fill"
	Primary => "@badge.primary.fill"
	Secondary => "@badge.secondary.fill"
	Positive => "@badge.success.fill"
	Warning => "@badge.warning.fill"
	Critical => "@badge.critical.fill"
}

badge_border_token : FluentControls.SemanticTone -> Str
badge_border_token = |tone| match tone {
	Accent => "@badge.accent.border"
	Primary => "@badge.primary.border"
	Secondary => "@badge.secondary.border"
	Positive => "@badge.success.border"
	Warning => "@badge.warning.border"
	Critical => "@badge.critical.border"
}

badge_text_token : FluentControls.SemanticTone -> Str
badge_text_token = |tone| match tone {
	Accent => "@badge.accent.text"
	Primary => "@badge.primary.text"
	Secondary => "@badge.secondary.text"
	Positive => "@badge.success.text"
	Warning => "@badge.warning.text"
	Critical => "@badge.critical.text"
}

infobar_fill_token : FluentControls.InfoBarSeverity -> Str
infobar_fill_token = |severity| match severity {
	Informational => "@infobar.info.fill"
	Positive => "@infobar.success.fill"
	Warning => "@infobar.warning.fill"
	Critical => "@infobar.error.fill"
}

infobar_border_token : FluentControls.InfoBarSeverity -> Str
infobar_border_token = |severity| match severity {
	Informational => "@infobar.info.border"
	Positive => "@infobar.success.border"
	Warning => "@infobar.warning.border"
	Critical => "@infobar.error.border"
}

infobar_icon_bg_token : FluentControls.InfoBarSeverity -> Str
infobar_icon_bg_token = |severity| match severity {
	Informational => "@infobar.info.icon-bg"
	Positive => "@infobar.success.icon-bg"
	Warning => "@infobar.warning.icon-bg"
	Critical => "@infobar.error.icon-bg"
}

infobar_icon_fg_token : FluentControls.InfoBarSeverity -> Str
infobar_icon_fg_token = |severity| match severity {
	Informational => "@infobar.info.icon-fg"
	Positive => "@infobar.success.icon-fg"
	Warning => "@infobar.warning.icon-fg"
	Critical => "@infobar.error.icon-fg"
}

infobar_title_token : FluentControls.InfoBarSeverity -> Str
infobar_title_token = |severity| match severity {
	Informational => "@infobar.info.title"
	Positive => "@infobar.success.title"
	Warning => "@infobar.warning.title"
	Critical => "@infobar.error.title"
}

infobar_message_token : FluentControls.InfoBarSeverity -> Str
infobar_message_token = |severity| match severity {
	Informational => "@infobar.info.message"
	Positive => "@infobar.success.message"
	Warning => "@infobar.warning.message"
	Critical => "@infobar.error.message"
}

hosted_button_view : Signal(ctx, Str), [Press(HandlerOf(ctx, Signals.Click)), HostCopy({ text : Signal(ctx, Str), on_result : Handler(ctx) }), HostCopyHtml({ html : Signal(ctx, Str), text : Signal(ctx, Str), on_result : Handler(ctx) }), HostAction], Signal(ctx, Bool), [Standard, WindowDefault], Signal(ctx, IconInternal.CommandIcon), FluentControls.ButtonEmphasis, Signal(ctx, Str), Str, List(Attr(ctx)) -> Elem(ctx)
hosted_button_view = |title, action, enabled, enter_action, icon, emphasis, tooltip, spec_kind, extra_attrs| {
	glyph_text = icon.map(
		|ic| match ic {
			IconGlyph(glyph) => FluentControls.glyph_to_str(glyph)
			_ => ""
		},
	)
	has_glyph = glyph_text.map(|s| !s.is_empty())
	has_title = title.map(|s| !s.is_empty())

	(box_paint, fg_rest, fg_hover, fg_pressed, fg_disabled) = match emphasis {
		Standard => {
			rest_border = if (enter_action == WindowDefault) "@accent.default" else "@stroke.control.default"
			(
				Primitive.Paint.{
					fill_token: "@control.default",
					hover_fill: "@control.secondary",
					pressed_fill: "@control.tertiary",
					disabled_fill: "@control.disabled",
					border_token: rest_border,
					hover_border: rest_border,
					pressed_border: "@stroke.control.default",
					disabled_border: "@stroke.control.disabled",
					focus_border: "@stroke.focus.outer",
					border_width: Uniform(1.0),
					radius: 4.0,
					clip: Bool.True,
					transitions: brush_fill_transitions,
				},
				"@text.primary",
				"@text.primary",
				"@text.secondary",
				"@text.disabled",
			)
		}
		Accent => (
			Primitive.Paint.{
				fill_token: "@accent.default",
				hover_fill: "@accent.secondary",
				pressed_fill: "@accent.tertiary",
				disabled_fill: "@accent.disabled",
				border_token: "@stroke.control.on-accent.default",
				hover_border: "@stroke.control.on-accent.default",
				pressed_border: "@subtle.transparent",
				disabled_border: "@subtle.transparent",
				focus_border: "@stroke.focus.outer",
				border_width: Uniform(1.0),
				radius: 4.0,
				clip: Bool.True,
				transitions: brush_fill_transitions,
			},
			"@text.on-accent",
			"@text.on-accent",
			"@text.on-accent.secondary",
			"@text.on-accent.disabled",
		)
		Subtle => (
			Primitive.Paint.{
				fill_token: "@subtle.transparent",
				hover_fill: "@subtle.secondary",
				pressed_fill: "@subtle.tertiary",
				disabled_fill: "@subtle.disabled",
				border_token: "@subtle.transparent",
				hover_border: "@subtle.secondary",
				pressed_border: "@subtle.tertiary",
				disabled_border: "@subtle.disabled",
				focus_border: "@stroke.focus.outer",
				border_width: Uniform(1.0),
				radius: 4.0,
				clip: Bool.True,
				transitions: brush_fill_transitions,
			},
			"@text.primary",
			"@text.primary",
			"@text.secondary",
			"@text.disabled",
		)
		Critical => (
			Primitive.Paint.{
				fill_token: "@critical.default",
				hover_fill: "@critical.secondary",
				pressed_fill: "@critical.tertiary",
				disabled_fill: "@critical.disabled",
				border_token: "@stroke.control.on-accent.default",
				hover_border: "@stroke.control.on-accent.default",
				pressed_border: "@subtle.transparent",
				disabled_border: "@subtle.transparent",
				focus_border: "@stroke.focus.outer",
				border_width: Uniform(1.0),
				radius: 4.0,
				clip: Bool.True,
				transitions: brush_fill_transitions,
			},
			"@critical.text",
			"@critical.text",
			"@critical.text.secondary",
			"@text.on-accent.disabled",
		)
	}

	shape_pair = { has_glyph, has_title }.Signals.Signal
	pad_str = shape_pair.map(|{ has_glyph: g, has_title: t }| if (g and !t) "@space.pad-y,@space.pad-y,@space.pad-y,@space.pad-y" else "@space.pad-y,@space.pad-x,@space.pad-y,@space.pad-x")
	gap_presence = shape_pair.map(|{ has_glyph: g, has_title: t }| if (g and t) Present("@space.gap") else Absent)
	min_w_presence = shape_pair.map(|{ has_glyph: g, has_title: t }| if (g and !t) Present("@size.control-h") else Absent)

	a11y_name = { title, tooltip }.Signals.Signal.map(
		|{ title: name, tooltip: desc }| optional_str(if (name.is_empty()) desc else name),
	)
	(click_binding, action_attrs) = match action {
		Press(on_press) => (OnClick(on_press), [])
		HostCopy({ text, on_result }) => (
			NoHandler,
			[
				Signals.attr_s("host-copy", text),
				Signals.on("host-copy-result", on_result),
			],
		)
		HostCopyHtml({ html, text, on_result }) => (
			NoHandler,
			[
				Signals.attr_s("host-copy-html", html),
				Signals.attr_s("host-copy-html-text", text),
				Signals.on("host-copy-result", on_result),
			],
		)
		HostAction => (NoHandler, [])
	}
	default_attrs = if (enter_action == WindowDefault) [Signals.attr("window-default", "true")] else []
	asset_icon_attr = Signals.attr_presence(
		"command-icon",
		icon.map(
			|ic| match ic {
				IconAsset(path) if !path.is_empty() => Present(path)
				_ => Absent
			},
		),
	)

	icon_elem = Signals.when(
		has_glyph,
		|| Primitive.static_text(
			glyph_text,
			{
				layout: { shrink: 0.0 },
				style: {
					font_family: "Segoe Fluent Icons",
					font_size: 16.0,
					color_token: fg_rest,
					hover_color: fg_hover,
					pressed_color: fg_pressed,
					disabled_color: fg_disabled,
					align: Center,
					wrap: NoWrap,
				},
			},
		),
		|| empty_static_box(),
	)
	label_elem = Signals.when(
		has_title,
		|| Primitive.static_text(
			title,
			{
				layout: { shrink: 0.0 },
				style: {
					text_style: "body",
					color_token: fg_rest,
					hover_color: fg_hover,
					pressed_color: fg_pressed,
					disabled_color: fg_disabled,
					align: Center,
					wrap: Ellipsis,
				},
			},
		),
		|| empty_static_box(),
	)

	Primitive.static_box(
		{
			layout: {
				dir: Row,
				align: Center,
				justify: Center,
				shrink: 0.0,
				min_h_token: "@size.control-h",
			},
			paint: box_paint,
			a11y: { role: Role(Button) },
			input: {
				focusable: FocusableS(enabled),
				capture_pointer: CaptureOnPress,
				on_click: click_binding,
			},
			extra_attrs: [
				Signals.attr("spec-kind", spec_kind),
				Signals.attr_s("layout-pad", pad_str),
				Signals.attr_presence("layout-gap", gap_presence),
				Signals.attr_presence("layout-min-w", min_w_presence),
				Signals.attr_s("cursor", pointer_cursor_sig(enabled)),
				Signals.attr_presence("a11y-name", a11y_name),
				Signals.attr_presence("a11y-description", optional_str_sig(tooltip)),
				Signals.attr_presence("tooltip", optional_str_sig(tooltip)),
				Signals.attr_presence("a11y-disabled", disabled_presence(enabled)),
				Signals.attr_presence("a11y-actions", click_focus_actions(enabled)),
				asset_icon_attr,
			]
				.concat(default_attrs)
				.concat(action_attrs)
				.concat(extra_attrs),
		},
		[icon_elem, label_elem],
	)
}

infobar_live_word : FluentControls.InfoBarSeverity -> Str
infobar_live_word = |severity| match severity {
	Critical => "assertive"
	Informational | Positive | Warning => "polite"
}

hosted_info_bar_dismiss_button : HandlerOf(ctx, {}) -> Elem(ctx)
hosted_info_bar_dismiss_button = |on_dismiss| Primitive.static_box(
	{
		layout: {
			dir: Stack,
			align: Center,
			justify: Center,
			w: Px(38.0),
			h: Px(38.0),
			shrink: 0.0,
		},
		paint: {
			fill_token: "@subtle.transparent",
			hover_fill: "@subtle.secondary",
			pressed_fill: "@subtle.tertiary",
			border_token: "@subtle.transparent",
			focus_border: "@stroke.focus.outer",
			border_width: Uniform(1.0),
			radius: 4.0,
			cursor: Pointer,
			transitions: brush_fill_transitions,
		},
		a11y: {
			role: Role(Button),
			name: "Close",
			actions: [Click, Focus],
		},
		input: {
			focusable: Focusable,
			capture_pointer: CaptureOnPress,
			on_click: OnClickRaw(on_dismiss.from_payload_by(Signals.const({}), |_, _| {})),
		},
	},
	[
		Primitive.static_shape({
			layout: { w: Px(16.0), h: Px(16.0) },
			shape: {
				kind: Path("M2 2 L14 14 M14 2 L2 14"),
				stroke_token: "@text.primary",
				stroke_width: 1.5,
			},
		}),
	],
)

hosted_progress_a11y_attrs : Signal(ctx, FluentControls.Progress), Signal(ctx, Str) -> List(Attr(ctx))
hosted_progress_a11y_attrs = |state, label| {
	role = state.map(
		|p| match p {
			Idle | Determinate({ total: 0, .. }) => Absent
			Determinate(_) | Indeterminate => Present("progress")
		},
	)
	val_now = state.map(
		|p| match p {
			Determinate({ completed, total }) if total > 0 => Present(completed.min(total).to_str())
			_ => Absent
		},
	)
	val_min = state.map(
		|p| match p {
			Determinate({ total, .. }) if total > 0 => Present("0")
			_ => Absent
		},
	)
	val_max = state.map(
		|p| match p {
			Determinate({ total, .. }) if total > 0 => Present(total.to_str())
			_ => Absent
		},
	)
	read_only = state.map(
		|p| match p {
			Determinate({ total, .. }) if total > 0 => Present("true")
			_ => Absent
		},
	)
	[
		Signals.attr_presence("a11y-role", role),
		Signals.attr_presence("a11y-name", optional_str_sig(label)),
		Signals.attr_presence("a11y-value-now", val_now),
		Signals.attr_presence("a11y-value-min", val_min),
		Signals.attr_presence("a11y-value-max", val_max),
		Signals.attr_presence("a11y-read-only", read_only),
	]
}

ActiveRangeThumb : [NoActiveThumb, ActiveLow, ActiveHigh]

RangeDragStateI64 : {
	dragging : [NotDragging, DragLow, DragHigh],
	drag_start : FluentControls.RangeI64,
	active_thumb : ActiveRangeThumb,
}

RangeDragStateF64 : {
	dragging : [NotDragging, DragLow, DragHigh],
	drag_start : FluentControls.RangeF64,
	active_thumb : ActiveRangeThumb,
}

SingleDragStateI64 : {
	dragging : Bool,
	drag_start : I64,
	focused : Bool,
}

SingleDragStateF64 : {
	dragging : Bool,
	drag_start : F64,
	focused : Bool,
}

is_finite_f64 : F64 -> Bool
is_finite_f64 = |v| !v.is_nan() and (v - v) == 0.0

pow10_f64 : U8 -> F64
pow10_f64 = |exp| {
	var $acc = 1.0
	var $i = 0.U8
	while $i < exp {
		$acc = $acc * 10.0
		$i = $i + 1
	}
	$acc
}

pow10_i64 : U8 -> I64
pow10_i64 = |exp| {
	var $acc = 1.I64
	var $i = 0.U8
	while $i < exp {
		$acc = $acc * 10
		$i = $i + 1
	}
	$acc
}

hosted_slider_tooltip : Signal(ctx, Str) -> Elem(ctx)
hosted_slider_tooltip = |label| Primitive.static_box(
	{
		layout: {
			dir: Stack,
			align: Center,
			justify: Center,
			pos: Absolute,
			inset: Primitive.Insets.{ top: Px(-34.0) },
			pad: Primitive.Edges.{ top: 3.0, right: 8.0, bottom: 5.0, left: 8.0 },
			min_h: Px(28.0),
		},
		paint: {
			fill_token: "@tooltip.fill",
			border_token: "@tooltip.border",
			border_width: Uniform(1.0),
			radius: 4.0,
		},
		a11y: { hidden: Bool.True },
	},
	[
		Primitive.static_text(
			label,
			{
				style: {
					text_style: "caption",
					color_token: "@tooltip.text",
					align: Center,
					wrap: NoWrap,
					numerals: Tabular,
				},
			},
		),
	],
)

hosted_ticks_view : FluentControls.TickPlacement, Str -> Elem(ctx)
hosted_ticks_view = |placement, tick_path|
	if placement == NoTicks or tick_path.is_empty() {
		empty_static_box()
	} else {
		tick_row = |top_dip, token| Primitive.static_shape({
			layout: {
				pos: Absolute,
				inset: Primitive.Insets.{ top: Px(top_dip), right: Px(9.0), left: Px(9.0) },
				h: Px(4.0),
			},
			shape: {
				kind: Path(tick_path),
				stroke_token: token,
				stroke_width: 1.0,
			},
			a11y: { hidden: Bool.True },
			input: { pick: Pick(NotPickable) },
		})
		match placement {
			NoTicks => empty_static_box()
			TopLeft => tick_row(6.0, "@control.strong.default")
			BottomRight => tick_row(22.0, "@control.strong.default")
			Inline => tick_row(14.0, "@field.focused.fill")
			Outside => Primitive.static_box(
				{
					layout: { pos: Absolute, inset: Primitive.Insets.{ top: Px(0.0), right: Px(0.0), bottom: Px(0.0), left: Px(0.0) } },
					a11y: { hidden: Bool.True },
				},
				[
					tick_row(6.0, "@control.strong.default"),
					tick_row(22.0, "@control.strong.default"),
				],
			)
		}
	}

hosted_histogram_bars_frac : List(U32), F64, F64, Bool -> List({ key : Str, height_pct : Str, fill_token : Str })
hosted_histogram_bars_frac = |bins, low_f, high_f, enabled| {
	count = bins.len()
	if count == 0 {
		return []
	}
	max_bin = bins.fold(0.U32, U32.max).to_f32()
	active_tok = if (enabled) "@slider.fill" else "@slider.disabled.fill"
	muted_tok = "@slider.disabled.track"
	var $out = List.with_capacity(count)
	var $idx = 0.U64
	for bin in bins {
		pct = if (bin == 0 or max_bin <= 0.0) 0.0 else (bin.to_f32() / max_bin * 100.0).max(8.0)
		center : F64
		center = ($idx.to_f64() + 0.5) / count.to_f64()
		in_range = center >= low_f and center <= high_f
		$out = $out.append({
			key: $idx.to_str(),
			height_pct: "${pct.to_str()}%",
			fill_token: if (in_range) active_tok else muted_tok,
		})
		$idx = $idx + 1
	}
	$out
}

hosted_histogram_bars : List(U32), FluentControls.RangeValue, FluentControls.SliderDomain, Bool -> List({ key : Str, height_pct : Str, fill_token : Str })
hosted_histogram_bars = |bins, value, domain, enabled| hosted_histogram_bars_frac(
	bins,
	FluentControls.frac_from_value(value.low, domain).to_f64(),
	FluentControls.frac_from_value(value.high, domain).to_f64(),
	enabled,
)

TextFieldLocal : { focused : Bool, revealed : Bool }

hosted_adornment_elem : FluentControls.TextAdornment(ctx), Bool, Signal(Signals.In(ctx, TextFieldLocal), Bool) -> Elem(Signals.In(ctx, TextFieldLocal))
hosted_adornment_elem = |adornment, is_leading, enabled_l| match adornment {
	NoAdornment | Custom(_) => empty_static_box()
	TextAffix(text) => Primitive.static_text_literal(
		text,
		{
			layout: {
				pad: if (is_leading) Primitive.Edges.{ left: 10.0, right: 2.0 } else Primitive.Edges.{ left: 2.0, right: 10.0 },
				shrink: 0.0,
			},
			style: {
				text_style: "body",
				color_token: "@text.secondary",
				disabled_color: "@text.disabled",
				wrap: NoWrap,
			},
			a11y: { hidden: Bool.True },
		},
	)
	GlyphAffix(glyph) => Primitive.static_text_literal(
		FluentControls.glyph_to_str(glyph),
		{
			layout: {
				pad: if (is_leading) Primitive.Edges.{ left: 10.0, right: 2.0 } else Primitive.Edges.{ left: 2.0, right: 10.0 },
				shrink: 0.0,
			},
			style: {
				font_family: "Segoe Fluent Icons",
				font_size: 12.0,
				color_token: "@text.secondary",
				disabled_color: "@text.disabled",
				align: Center,
				wrap: NoWrap,
			},
			a11y: { hidden: Bool.True },
		},
	)
	ActionButton({ glyph, label, on_press }) => Primitive.static_box(
		{
			layout: {
				dir: Stack,
				align: Center,
				justify: Center,
				w: Px(28.0),
				h: Px(24.0),
				layout_margin: if (is_leading) Primitive.Edges.{ left: 3.0 } else Primitive.Edges.{ right: 3.0 },
				shrink: 0.0,
			},
			paint: {
				fill_token: "@subtle.transparent",
				hover_fill: "@subtle.secondary",
				pressed_fill: "@subtle.tertiary",
				radius: 4.0,
				cursor: Pointer,
				transitions: faster_fill_transitions,
			},
			a11y: { role: Role(Button), name: label },
			input: {
				focusable: FocusableS(enabled_l),
				capture_pointer: CaptureOnPress,
				on_click: OnClick(on_press.lift()),
			},
		},
		[
			Primitive.static_text_literal(
				FluentControls.glyph_to_str(glyph),
				{
					style: {
						font_family: "Segoe Fluent Icons",
						font_size: 12.0,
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
}

hosted_text_field_body : Signal(ctx, Str), FluentControls.TextFieldProps(ctx) -> Elem(ctx)
hosted_text_field_body = |value, props| Signals.state(
	{ focused: Bool.False, revealed: Bool.False },
	|local| {
		value_l = value.lift()
		label_l = props.label.lift()
		enabled_l = props.enabled.lift()
		feedback_l = props.feedback.lift()
		tooltip_l = props.tooltip.lift()
		on_input_l = props.on_input.lift()

		focused_sig = local.signal().map(|s| s.focused)
		revealed_sig = local.signal().map(|s| s.revealed)

		on_focus_local = local.set_value(|s, f| { focused: f, revealed: if (f) s.revealed else Bool.False })
		on_focus = match props.on_focus_change {
			Ignore => on_focus_local
			Handle(handler) => on_focus_local.also(handler.lift())
		}
		focus_event_attrs = (
			match props.on_focus {
				Ignore => []
				Handle(handler) => [Signals.on("focus", handler.lift().from_payload_by(Signals.const({}), |_, _| {}))]
			}
		).concat(
			match props.on_blur {
				Ignore => []
				Handle(handler) => [Signals.on("blur", handler.lift().from_payload_by(Signals.const({}), |_, _| {}))]
			},
		)
		on_clear_raw = on_input_l.from_payload_by(
			{ value: value_l, enabled: enabled_l }.Signals.Signal,
			|{ value: current, enabled }, _| if (enabled) "" else current,
		)

		has_visible_label = match props.label_visibility {
			AccessibleOnly => Signals.const(Bool.False)
			Visible => label_l.map(|l| !l.is_empty())
		}
		label_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "label"))
		feedback_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "feedback"))
		has_fb = feedback_l.map(|fb| FluentControls.has_feedback(fb))
		is_invalid = feedback_l.map(|fb| FluentControls.is_feedback_invalid(fb))
		feedback_msg = feedback_l.map(|fb| FluentControls.feedback_message(fb))

		field_ctx = { focused: focused_sig, enabled: enabled_l, feedback: feedback_l }.Signals.Signal
		box_fill = field_ctx.map(
			|{ focused: f, enabled, feedback }|
				if !enabled {
					"@field.disabled.fill"
				} else if FluentControls.is_feedback_invalid(feedback) {
					"@field.rest.fill"
				} else if f {
					"@field.focused.fill"
				} else {
					"@field.rest.fill"
				},
		)
		box_hover_fill = field_ctx.map(
			|{ focused: f, enabled, .. }|
				if !enabled {
					"@field.disabled.fill"
				} else if f {
					"@field.focused.fill"
				} else {
					"@field.hover.fill"
				},
		)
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
		bottom_h = field_ctx.map(
			|{ focused: f, feedback, .. }|
				if f or FluentControls.feedback_border_token(feedback) != DefaultBorder {
					"2"
				} else {
					"1"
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

		dynamic_input_mode_attrs = match props.input_mode {
			PlainText => []
			Password =>
				match props.password_reveal {
					Never => []
					ToggleReveal | HoldToReveal => [
						Signals.attr_s("input-mode", revealed_sig.map(|rev| if (rev) "plain" else "password")),
					]
				}
		}
		edit_mode : Primitive.TextEditMode
		edit_mode = match (props.input_mode, props.password_reveal) {
			(Password, Never) => Password
			_ => Plain
		}
		labelled_by = if !props.a11y_labelled_by.is_empty() {
			Signals.const(Present(props.a11y_labelled_by))
		} else {
			{ label: label_l, label_id }.Signals.Signal.map(
				|{ label: name, label_id: lid }| if (name.is_empty()) Absent else Present(lid),
			)
		}
		described_by = { has_fb, feedback_id }.Signals.Signal.map(
			|{ has_fb: active, feedback_id: fid }|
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

		show_clear = { value: value_l, focused: focused_sig, enabled: enabled_l }.Signals.Signal.map(
			|{ value: v, focused: f, enabled }| props.clearable and props.input_mode == PlainText and !props.read_only and enabled and f and !v.is_empty(),
		)
		clear_btn = Signals.when(
			show_clear,
			|| Primitive.static_box(
				{
					layout: {
						dir: Stack,
						align: Center,
						justify: Center,
						pad: Primitive.Edges.{ top: 3.0, right: 3.0, bottom: 3.0, left: 0.0 },
						w: Px(31.0),
						h: Px(30.0),
						shrink: 0.0,
					},
					paint: { cursor: Default },
					input: {
						capture_pointer: CaptureOnPress,
						on_click: OnClickRaw(on_clear_raw),
					},
				},
				[
					Primitive.static_box(
						{
							layout: {
								dir: Stack,
								align: Center,
								justify: Center,
								w: Px(28.0),
								h: Px(24.0),
								shrink: 0.0,
							},
							paint: {
								fill_token: "@subtle.transparent",
								hover_fill: "@subtle.secondary",
								pressed_fill: "@subtle.tertiary",
								radius: 4.0,
								cursor: Pointer,
								transitions: faster_fill_transitions,
							},
							extra_attrs: [Signals.attr("state-inherit", "parent")],
						},
						[
							Primitive.static_text_literal(
								"\u(E894)",
								{
									style: {
										font_family: "Segoe Fluent Icons",
										font_size: 12.0,
										color_token: "@text.secondary",
										hover_color: "@text.secondary",
										pressed_color: "@text.tertiary",
										disabled_color: "@text.disabled",
										align: Center,
										wrap: NoWrap,
									},
								},
							),
						],
					),
				],
			),
			|| empty_static_box(),
		)

		show_reveal = { value: value_l, enabled: enabled_l }.Signals.Signal.map(
			|{ value: v, enabled }| props.input_mode == Password and props.password_reveal != Never and enabled and !v.is_empty(),
		)
		reveal_btn = Signals.when(
			show_reveal,
			|| {
				reveal_input : Primitive.StaticInput(_)
				reveal_input = match props.password_reveal {
					ToggleReveal => Primitive.StaticInput.{
						capture_pointer: CaptureOnPress,
						on_click: OnClickRaw(local.set_value(|s, _| { ..s, revealed: !s.revealed })),
					}
					HoldToReveal => Primitive.StaticInput.{
						capture_pointer: CaptureOnPress,
						on_pointer_down: Handle(local.set_value(|s, _| { ..s, revealed: Bool.True })),
						on_pointer_up: Handle(local.set_value(|s, _| { ..s, revealed: Bool.False })),
					}
					Never => Primitive.StaticInput.{}
				}
				Primitive.static_box(
					{
						layout: {
							dir: Stack,
							align: Center,
							justify: Center,
							w: Px(28.0),
							h: Px(24.0),
							layout_margin: Primitive.Edges.{ right: 3.0 },
							shrink: 0.0,
						},
						paint: {
							fill_token: "@subtle.transparent",
							hover_fill: "@subtle.secondary",
							pressed_fill: "@subtle.tertiary",
							radius: 4.0,
							cursor: Pointer,
							transitions: faster_fill_transitions,
						},
						a11y: { role: Role(Button), name: "Reveal password" },
						input: reveal_input,
					},
					[
						Primitive.static_text(
							revealed_sig.map(|rev| if (rev) "\u(ED1A)" else "\u(E890)"),
							{
								style: {
									font_family: "Segoe Fluent Icons",
									font_size: 12.0,
									color_token: "@text.secondary",
									hover_color: "@text.primary",
									align: Center,
									wrap: NoWrap,
								},
							},
						),
					],
				)
			},
			|| empty_static_box(),
		)

		label_elem = Signals.when(
			has_visible_label,
			|| Primitive.static_text(
				label_l,
				{
					layout: { layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 4.0, left: 0.0 } },
					style: {
						text_style: "body",
						color: host_default_text_color_rgba,
						align: Start,
						wrap: Wrap,
					},
					extra_attrs: [
						Signals.attr_s("color", enabled_l.map(|en| if (en) "@text.primary" else "@text.disabled")),
						Signals.attr_s("a11y-id", label_id),
					],
				},
			),
			|| empty_static_box(),
		)

		leading_elem = hosted_adornment_elem(props.leading, Bool.True, enabled_l)
		trailing_elem = hosted_adornment_elem(props.trailing, Bool.False, enabled_l)

		field_box = Primitive.static_box(
			{
				layout: {
					dir: Stack,
					w: Pct(100.0),
					min_w: Px(64.0),
					h: Px(32.0),
					min_h: Px(32.0),
				},
				paint: {
					disabled_fill: "@field.disabled.fill",
					hover_border: "@field.hover.border",
					disabled_border: "@field.disabled.border",
					border_width: Uniform(1.0),
					radius: 4.0,
					clip: Bool.True,
				},
				extra_attrs: [
					Signals.attr_s("fill", box_fill),
					Signals.attr_s("hover-fill", box_hover_fill),
					Signals.attr_s("border-color", box_border),
				],
			},
			[
				Primitive.static_box(
					{
						layout: {
							dir: Row,
							align: Center,
							w: Pct(100.0),
							h: Pct(100.0),
						},
					},
					[
						leading_elem,
						Primitive.static_text_edit({
							value: value_l,
							placeholder: props.placeholder,
							input_mode: edit_mode,
							multiline: Bool.False,
							read_only: props.read_only,
							max_length: props.max_length,
							enabled: EnabledS(enabled_l),
							layout: {
								pad: Primitive.Edges.{ top: 5.0, right: 6.0, bottom: 6.0, left: 10.0 },
								grow: 1.0,
								shrink: 1.0,
								min_h: Px(30.0),
							},
							style: {
								color: host_default_text_color_rgba,
								placeholder_color: host_default_placeholder_color_rgba,
								selection_color_token: "@field.selection",
								caret_color: host_default_text_color_rgba,
								text_align: props.text_align,
								numerals: props.numerals,
							},
							a11y: { role: Role(TextInput), required: props.required },
							on_input: on_input_l,
							on_focus_change: Handle(on_focus),
							extra_attrs: [
								Signals.attr_s("color", enabled_l.map(|en| if (en) "@text.primary" else "@text.disabled")),
								Signals.attr_s("placeholder-color", enabled_l.map(|en| if (en) "@field.placeholder" else "@text.disabled")),
								Signals.attr_s("caret-color", enabled_l.map(|en| if (en) "@field.caret" else "@text.disabled")),
								Signals.attr_presence("a11y-name", optional_str_sig(label_l)),
								Signals.attr_presence("a11y-description", optional_str_sig(tooltip_l)),
								Signals.attr_presence("a11y-disabled", disabled_presence(enabled_l)),
								Signals.attr_presence("a11y-invalid", true_presence(is_invalid)),
								Signals.attr_presence("a11y-labelled-by", labelled_by),
								Signals.attr_presence("a11y-described-by", described_by),
							]
								.concat(dynamic_input_mode_attrs)
								.concat(focus_event_attrs).concat(FluentControls.submit_attrs(value_l, props.on_submit)),
						}),
						clear_btn,
						reveal_btn,
						trailing_elem,
					],
				),
				Primitive.static_box(
					{
						layout: {
							pos: Absolute,
							inset: Primitive.Insets.{ bottom: Px(0.0), left: Px(0.0), right: Px(0.0) },
						},
						extra_attrs: [
							Signals.attr_s("layout-h", bottom_h),
							Signals.attr_s("fill", bottom_fill),
						],
					},
					[],
				),
			],
		)

		announce_input = { label: label_l, feedback: feedback_l }.Signals.Signal.map(
			|{ label, feedback }| FluentControls.validation_announcement_input(label, feedback),
		)
		feedback_elem = FluentLayout.with_tracked_announcement(
			announce_input,
			|announce_sig| {
				has_fb_l = has_fb.lift()
				feedback_ll = feedback_l.lift()
				feedback_msg_l = feedback_msg.lift()
				feedback_id_l = feedback_id.lift()
				Signals.when(
					has_fb_l,
					|| Primitive.static_text(
						feedback_msg_l,
						{
							layout: { layout_margin: Primitive.Edges.{ top: 4.0, right: 0.0, bottom: 0.0, left: 0.0 }, grow: 1.0 },
							style: {
								text_style: "caption",
								align: Start,
								wrap: Wrap,
							},
							extra_attrs: [
								Signals.attr_s("color", feedback_ll.map(|fb| FluentControls.feedback_color_token(fb))),
								Signals.attr_s("a11y-role", feedback_ll.map(|fb| Primitive.encode_role(FluentControls.feedback_a11y_role(fb)))),
								Signals.attr_s("a11y-live", feedback_ll.map(|fb| Primitive.encode_live(FluentControls.feedback_a11y_live(fb)))),
								Signals.attr_s("a11y-id", feedback_id_l),
								FluentLayout.announce_attr(announce_sig),
							],
						},
					),
					|| empty_static_box(),
				)
			},
		)

		counter_elem = if props.show_counter {
			match props.max_length {
				MaxChars(limit) if limit > 0 => {
					lim_u64 = limit.to_u64()
					counter_text = value_l.map(|v| "${FluentControls.count_unicode_scalars(v).to_str()} / ${lim_u64.to_str()}")
					counter_color = value_l.map(
						|v| {
							n = FluentControls.count_unicode_scalars(v)
							if n >= lim_u64 {
								"@text.critical"
							} else if n * 10 >= lim_u64 * 9 {
								"@text.warning"
							} else {
								"@text.secondary"
							}
						},
					)
					Primitive.static_text(
						counter_text,
						{
							layout: { layout_margin: Primitive.Edges.{ top: 4.0, left: 8.0 }, shrink: 0.0 },
							style: {
								text_style: "caption",
								align: End,
								wrap: NoWrap,
								numerals: Tabular,
							},
							extra_attrs: [Signals.attr_s("color", counter_color)],
						},
					)
				}
				_ => Primitive.static_text(
					value_l.map(|v| FluentControls.count_unicode_scalars(v).to_str()),
					{
						layout: { layout_margin: Primitive.Edges.{ top: 4.0, left: 8.0 }, shrink: 0.0 },
						style: {
							text_style: "caption",
							color_token: "@text.secondary",
							align: End,
							wrap: NoWrap,
							numerals: Tabular,
						},
					},
				)
			}
		} else {
			empty_static_box()
		}

		footer_row = if props.show_counter {
			Primitive.static_box(
				{ layout: { dir: Row, justify: Between, align: Start, w: Pct(100.0) } },
				[feedback_elem, counter_elem],
			)
		} else {
			feedback_elem
		}

		body_width : Primitive.Dim
		body_width = match props.width {
			Natural => Auto
			Fixed(_) | Fill => Pct(100.0)
		}
		Primitive.static_box(
			{ layout: { dir: Column, w: body_width } },
			[label_elem, field_box, footer_row],
		)
	},
)

hosted_text_area_body : Signal(ctx, Str), FluentControls.TextAreaProps(ctx), [PlainTextArea, CodeAreaEditor({ highlight : Str -> List(Look.CodeSpan), tokens : Signal(ctx, FluentTokens.Tokens), line_numbers : Bool })] -> Elem(ctx)
hosted_text_area_body = |value, props, style_kind| Signals.state(
	Bool.False,
	|focused| {
		value_l = value.lift()
		label_l = props.label.lift()
		enabled_l = props.enabled.lift()
		feedback_l = props.feedback.lift()

		editable = match props.mode {
			ReadOnly => Bool.False
			Editable(_) => Bool.True
		}
		on_input_l = match props.mode {
			ReadOnly => focused.set_value(|f, _| f)
			Editable(handler) => handler.lift()
		}
		on_focus = focused.set_value(|_, f| f)

		has_label = label_l.map(|l| !l.is_empty())
		label_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "area-label"))
		feedback_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "area-feedback"))
		has_fb = feedback_l.map(|fb| FluentControls.has_feedback(fb))
		is_invalid = feedback_l.map(|fb| FluentControls.is_feedback_invalid(fb))
		feedback_msg = feedback_l.map(|fb| FluentControls.feedback_message(fb))

		field_ctx = { focused: focused.signal(), enabled: enabled_l, invalid: is_invalid }.Signals.Signal
		box_fill = field_ctx.map(
			|{ focused: f, enabled, invalid }|
				if !enabled {
					"@field.disabled.fill"
				} else if invalid {
					"@field.rest.fill"
				} else if f {
					"@field.focused.fill"
				} else {
					"@field.rest.fill"
				},
		)
		box_hover_fill = field_ctx.map(
			|{ focused: f, enabled, .. }|
				if !enabled {
					"@field.disabled.fill"
				} else if f {
					"@field.focused.fill"
				} else {
					"@field.hover.fill"
				},
		)
		box_border = field_ctx.map(
			|{ focused: f, enabled, invalid }|
				if !enabled {
					"@field.disabled.border"
				} else if invalid {
					"@field.error.border"
				} else if f {
					"@field.focused.border"
				} else {
					"@field.rest.border"
				},
		)
		bottom_h = field_ctx.map(|{ focused: f, invalid, .. }| if (f or invalid) "2" else "1")
		bottom_fill = field_ctx.map(
			|{ focused: f, enabled, invalid }|
				if !enabled {
					"@field.disabled.border"
				} else if invalid {
					"@field.error.border"
				} else if f {
					"@field.focused.bottom"
				} else {
					"@field.rest.bottom"
				},
		)

		labelled_by = { label: label_l, label_id }.Signals.Signal.map(
			|{ label: name, label_id: lid }| if (name.is_empty()) Absent else Present(lid),
		)
		described_by = { has_fb, feedback_id }.Signals.Signal.map(
			|{ has_fb: active, feedback_id: fid }| if (active) Present(fid) else Absent,
		)

		auto_min_h = (props.rows.max(1).to_f32() * 20.0) + 14.0
		(outer_layout, box_layout, edit_layout) = match props.height {
			AutoRows => (
				Primitive.Layout.{ dir: Column, w: Pct(100.0) },
				Primitive.Layout.{ dir: Stack, w: Pct(100.0), min_w: Px(64.0), min_h: Px(auto_min_h) },
				Primitive.Layout.{ pad: Primitive.Edges.{ top: 6.0, right: 10.0, bottom: 6.0, left: 10.0 }, w: Pct(100.0), min_h: Px(auto_min_h) },
			)
			Fixed(h) => {
				fixed_h = h.max(1).to_f32()
				(
					Primitive.Layout.{ dir: Column, w: Pct(100.0) },
					Primitive.Layout.{ dir: Stack, w: Pct(100.0), min_w: Px(64.0), h: Px(fixed_h) },
					Primitive.Layout.{ pad: Primitive.Edges.{ top: 6.0, right: 10.0, bottom: 6.0, left: 10.0 }, w: Pct(100.0), h: Pct(100.0) },
				)
			}
			Fill => (
				Primitive.Layout.{ dir: Column, w: Pct(100.0), h: Pct(100.0), grow: 1.0, min_h: Px(60.0) },
				Primitive.Layout.{ dir: Stack, w: Pct(100.0), min_w: Px(64.0), grow: 1.0, min_h: Px(60.0) },
				Primitive.Layout.{ pad: Primitive.Edges.{ top: 6.0, right: 10.0, bottom: 6.0, left: 10.0 }, w: Pct(100.0), h: Pct(100.0), min_h: Px(60.0) },
			)
		}

		label_elem = Signals.when(
			has_label,
			|| Primitive.static_text(
				label_l,
				{
					layout: { layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 4.0, left: 0.0 } },
					style: {
						text_style: "body",
						color: host_default_text_color_rgba,
						align: Start,
						wrap: Wrap,
					},
					extra_attrs: [
						Signals.attr_s("color", enabled_l.map(|en| if (en) "@text.primary" else "@text.disabled")),
						Signals.attr_s("a11y-id", label_id),
					],
				},
			),
			|| empty_static_box(),
		)

		field_box = Primitive.static_box(
			{
				layout: box_layout,
				paint: {
					disabled_fill: "@field.disabled.fill",
					hover_border: "@field.hover.border",
					disabled_border: "@field.disabled.border",
					border_width: Uniform(1.0),
					radius: 4.0,
					clip: Bool.True,
				},
				extra_attrs: [
					Signals.attr_s("fill", box_fill),
					Signals.attr_s("hover-fill", box_hover_fill),
					Signals.attr_s("border-color", box_border),
				],
			},
			[
				Primitive.static_text_edit({
					value: value_l,
					input_mode: Plain,
					multiline: Bool.True,
					read_only: !editable,
					enabled: EnabledS(enabled_l),
					layout: edit_layout,
					style: {
						color: host_default_text_color_rgba,
						placeholder_color: host_default_placeholder_color_rgba,
						selection_color_token: "@field.selection",
						caret_color: host_default_text_color_rgba,
					},
					a11y: { role: Role(TextInput) },
					on_input: on_input_l,
					on_focus_change: Handle(on_focus),
					extra_attrs: [
						Signals.attr_s("color", enabled_l.map(|en| if (en) "@text.primary" else "@text.disabled")),
						Signals.attr_s("placeholder-color", enabled_l.map(|en| if (en) "@field.placeholder" else "@text.disabled")),
						Signals.attr_s("caret-color", enabled_l.map(|en| if (en) "@field.caret" else "@text.disabled")),
						Signals.attr_presence("a11y-name", optional_str_sig(label_l)),
						Signals.attr_presence("a11y-disabled", disabled_presence(enabled_l)),
						Signals.attr_presence("a11y-invalid", true_presence(is_invalid)),
						Signals.attr_presence("a11y-labelled-by", labelled_by),
						Signals.attr_presence("a11y-described-by", described_by),
					].concat(
						match style_kind {
							PlainTextArea => []
							CodeAreaEditor({ highlight, tokens, line_numbers }) => {
								tokens_l = tokens.lift()
								base_attrs = [
									Signals.attr("font-family", Look.code_font_family),
									Signals.attr_presence(
										"edit-spans",
										{ text: value_l, tok: tokens_l }.Signals.Signal.map(
											|{ text, tok }| {
												encoded = Look.encode_code_spans(text, highlight(text), tok)
												if (encoded.is_empty()) Absent else Present(encoded)
											},
										),
									),
								]
								if line_numbers {
									base_attrs
										.append(Signals.attr("line-numbers", "true"))
										.append(Signals.attr("line-number-color", "@text.secondary"))
								} else {
									base_attrs
								}
							}
						},
					),
				}),
				Primitive.static_box(
					{
						layout: {
							pos: Absolute,
							inset: Primitive.Insets.{ bottom: Px(0.0), left: Px(0.0), right: Px(0.0) },
						},
						extra_attrs: [
							Signals.attr_s("layout-h", bottom_h),
							Signals.attr_s("fill", bottom_fill),
						],
					},
					[],
				),
			],
		)

		announce_input = { label: label_l, feedback: feedback_l }.Signals.Signal.map(
			|{ label, feedback }| FluentControls.validation_announcement_input(label, feedback),
		)
		feedback_elem = FluentLayout.with_tracked_announcement(
			announce_input,
			|announce_sig| {
				has_fb_l = has_fb.lift()
				feedback_ll = feedback_l.lift()
				feedback_msg_l = feedback_msg.lift()
				feedback_id_l = feedback_id.lift()
				Signals.when(
					has_fb_l,
					|| Primitive.static_text(
						feedback_msg_l,
						{
							layout: { layout_margin: Primitive.Edges.{ top: 4.0, right: 0.0, bottom: 0.0, left: 0.0 } },
							style: {
								text_style: "caption",
								align: Start,
								wrap: Wrap,
							},
							extra_attrs: [
								Signals.attr_s("color", feedback_ll.map(|fb| FluentControls.feedback_color_token(fb))),
								Signals.attr_s("a11y-role", feedback_ll.map(|fb| Primitive.encode_role(FluentControls.feedback_a11y_role(fb)))),
								Signals.attr_s("a11y-live", feedback_ll.map(|fb| Primitive.encode_live(FluentControls.feedback_a11y_live(fb)))),
								Signals.attr_s("a11y-id", feedback_id_l),
								FluentLayout.announce_attr(announce_sig),
							],
						},
					),
					|| empty_static_box(),
				)
			},
		)

		Primitive.static_box(
			{ layout: outer_layout },
			[label_elem, field_box, feedback_elem],
		)
	},
)

hosted_checkbox_view : Signal(ctx, Str), Signal(ctx, FluentControls.CheckState), HandlerOf(ctx, Bool), Signal(ctx, Bool) -> Elem(ctx)
hosted_checkbox_view = |title, state, on_change, enabled| {
	on_click_raw = on_change.from_payload_by(
		{ state, enabled }.Signals.Signal,
		|{ state: st, enabled: en }, _| if (en) FluentControls.next_check_value(st) else (st == Checked),
	)
	has_glyph = state.map(|st| st != Unchecked)
	a11y_checked = state.map(
		|st| match st {
			Unchecked => "false"
			Checked => "true"
			Mixed => "mixed"
		},
	)
	unchecked_box = Primitive.static_box(
		{
			layout: {
				dir: Stack,
				align: Center,
				justify: Center,
				w: Px(20.0),
				h: Px(20.0),
				shrink: 0.0,
			},
			paint: {
				fill_token: "@checkbox.unchecked.fill",
				hover_fill: "@control.alt.tertiary",
				pressed_fill: "@control.alt.quaternary",
				disabled_fill: "@subtle.disabled",
				border_token: "@checkbox.unchecked.border",
				hover_border: "@stroke.control.strong",
				pressed_border: "@stroke.control.strong.disabled",
				disabled_border: "@stroke.control.strong.disabled",
				border_width: Uniform(1.0),
				radius: 4.0,
			},
			extra_attrs: [Signals.attr("state-inherit", "parent")],
		},
		[],
	)
	checked_box = Primitive.static_box(
		{
			layout: {
				dir: Stack,
				align: Center,
				justify: Center,
				w: Px(20.0),
				h: Px(20.0),
				shrink: 0.0,
			},
			paint: {
				fill_token: "@checkbox.checked.fill",
				hover_fill: "@accent.secondary",
				pressed_fill: "@accent.tertiary",
				disabled_fill: "@accent.disabled",
				border_token: "@checkbox.checked.fill",
				hover_border: "@accent.secondary",
				pressed_border: "@accent.tertiary",
				disabled_border: "@stroke.control.strong.disabled",
				border_width: Uniform(1.0),
				radius: 4.0,
			},
			extra_attrs: [Signals.attr("state-inherit", "parent")],
		},
		[
			Primitive.static_shape({
				layout: { w: Px(12.0), h: Px(12.0) },
				shape: {
					kind: Path(""),
					stroke_width: 1.6,
				},
				extra_attrs: [
					Signals.attr_s("shape-path", state.map(FluentControls.checkbox_glyph_path)),
					Signals.attr_s("stroke-color", enabled.map(|en| if (en) "@checkbox.checked.fg" else "@text.on-accent.disabled")),
				],
			}),
		],
	)
	Primitive.static_box(
		{
			layout: {
				dir: Row,
				gap: 8.0,
				pad: Primitive.Edges.{ top: 0.0, right: 6.0, bottom: 0.0, left: 6.0 },
				align: Center,
				shrink: 1.0,
				min_w: Px(0.0),
				min_h: Px(32.0),
			},
			paint: {
				border_token: "@subtle.transparent",
				focus_border: "@stroke.focus.outer",
				border_width: Uniform(1.0),
				radius: 7.0,
			},
			a11y: { role: Role(CheckBox) },
			input: {
				focusable: FocusableS(enabled),
				capture_pointer: CaptureOnPress,
				on_click: OnClickRaw(on_click_raw),
			},
			extra_attrs: [
				Signals.attr("spec-kind", "checkbox"),
				Signals.attr_presence("a11y-name", optional_str_sig(title)),
				Signals.attr_s("a11y-checked", a11y_checked),
				Signals.attr_presence("a11y-disabled", disabled_presence(enabled)),
				Signals.attr_presence("a11y-actions", click_focus_actions(enabled)),
				Signals.attr_s("cursor", pointer_cursor_sig(enabled)),
			],
		},
		[
			Signals.when(has_glyph, || checked_box, || unchecked_box),
			Primitive.static_text(
				title,
				{
					layout: { shrink: 1.0, min_w: Px(0.0) },
					style: {
						text_style: "body",
						color_token: "@text.primary",
						disabled_color: "@text.disabled",
						align: Start,
						wrap: Wrap,
					},
				},
			),
		],
	)
}

hosted_radio_item_view : FluentControls.RadioItem(ctx), Signal(ctx, Str), Signal(ctx, Bool), Signal(ctx, List({ key : Str, enabled : Bool })), HandlerOf(ctx, Str) -> Elem(ctx)
hosted_radio_item_view = |item, selected, group_enabled, items_enabled, on_select| {
	item_enabled = { group: group_enabled, own: item.enabled }.Signals.Signal.map(|{ group, own }| group and own)
	is_selected = selected.map(|sel| sel == item.key)
	on_click_raw = on_select.from_payload_by(
		{ selected, enabled: item_enabled }.Signals.Signal,
		|{ selected: cur, enabled }, _| if (enabled) item.key else cur,
	)
	on_key = on_select.from_payload_by(
		{ items: items_enabled, selected, enabled: group_enabled }.Signals.Signal,
		|{ items, selected: cur, enabled }, ev| match ev {
			Ok(key_ev) if enabled => FluentControls.step_radio_selection(items, cur, key_ev) ?? cur
			_ => cur
		},
	)
	unselected_circle = Primitive.static_box(
		{
			layout: {
				dir: Stack,
				align: Center,
				justify: Center,
				w: Px(20.0),
				h: Px(20.0),
				shrink: 0.0,
			},
			paint: {
				fill_token: "@control.alt.secondary",
				hover_fill: "@control.alt.tertiary",
				pressed_fill: "@control.alt.quaternary",
				disabled_fill: "@subtle.disabled",
				border_token: "@stroke.control.strong",
				hover_border: "@stroke.control.strong",
				pressed_border: "@stroke.control.strong.disabled",
				disabled_border: "@stroke.control.strong.disabled",
				border_width: Uniform(1.0),
				radius: 10.0,
			},
			extra_attrs: [Signals.attr("state-inherit", "parent")],
		},
		[],
	)
	selected_circle = Primitive.static_box(
		{
			layout: {
				dir: Stack,
				align: Center,
				justify: Center,
				w: Px(20.0),
				h: Px(20.0),
				shrink: 0.0,
			},
			paint: {
				fill_token: "@accent.default",
				hover_fill: "@accent.secondary",
				pressed_fill: "@accent.tertiary",
				disabled_fill: "@accent.disabled",
				border_token: "@accent.default",
				hover_border: "@accent.secondary",
				pressed_border: "@accent.tertiary",
				disabled_border: "@accent.disabled",
				border_width: Uniform(1.0),
				radius: 10.0,
			},
			extra_attrs: [Signals.attr("state-inherit", "parent")],
		},
		[
			Primitive.static_box(
				{
					layout: { w: Px(10.0), h: Px(10.0), shrink: 0.0 },
					paint: {
						fill_token: "@text.on-accent",
						border_token: "@stroke.control.secondary",
						disabled_border: "@stroke.control.default",
						border_width: Uniform(1.0),
						radius: 5.0,
					},
					extra_attrs: [Signals.attr("state-inherit", "parent")],
				},
				[],
			),
		],
	)
	Primitive.static_box(
		{
			layout: {
				dir: Row,
				gap: 8.0,
				pad: Primitive.Edges.{ top: 0.0, right: 6.0, bottom: 0.0, left: 6.0 },
				align: Center,
				min_h: Px(32.0),
			},
			paint: {
				border_token: "@subtle.transparent",
				focus_border: "@stroke.focus.outer",
				border_width: Uniform(1.0),
				radius: 7.0,
			},
			a11y: { role: Role(Radio) },
			input: {
				focusable: FocusableS(item_enabled),
				capture_pointer: CaptureOnPress,
				on_click: OnClickRaw(on_click_raw),
				on_key_down: Handle(on_key),
			},
			extra_attrs: [
				Signals.attr("spec-choice-key", item.key),
				Signals.attr_presence("a11y-name", optional_str_sig(item.label)),
				Signals.attr_s("a11y-checked", is_selected.map(bool_word)),
				Signals.attr_presence("a11y-disabled", disabled_presence(item_enabled)),
				Signals.attr_presence("a11y-actions", click_focus_actions(item_enabled)),
				Signals.attr_s("cursor", pointer_cursor_sig(item_enabled)),
			],
		},
		[
			Signals.when(is_selected, || selected_circle, || unselected_circle),
			Primitive.static_text(
				item.label,
				{
					layout: { shrink: 1.0 },
					style: {
						text_style: "body",
						color_token: "@text.primary",
						disabled_color: "@text.disabled",
						align: Start,
						wrap: Wrap,
					},
				},
			),
		],
	)
}

search_keys : Signal(Signals.In(ctx, local), Str), HandlerOf(Signals.In(ctx, local), Str), [Ignore, Handle(HandlerOf(ctx, Str))] -> List(Attr(Signals.In(ctx, local)))
search_keys = |value, on_input, callback|
	FluentControls.submit_attrs(value, callback).append(Signals.on("edit-clear", on_input.from_payload_by(Signals.const({}), |_, _| "")))

hosted_search_box_body : Signal(ctx, Str), FluentControls.SearchBoxProps(ctx) -> Elem(ctx)
hosted_search_box_body = |value, props| Signals.state(
	Bool.False,
	|focused| {
		value_l = value.lift()
		label_l = props.label.lift()
		enabled_l = props.enabled.lift()
		on_input_l = props.on_input.lift()

		on_focus = focused.set_value(|_, f| f)
		label_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "search-label"))
		has_label = label_l.map(|l| !l.is_empty())

		key_attrs = search_keys(value_l, on_input_l, props.on_submit)
		on_clear_raw = on_input_l.from_payload_by(
			{ value: value_l, enabled: enabled_l }.Signals.Signal,
			|{ value: current, enabled }, _| if (enabled) "" else current,
		)
		(can_submit, query_click) = match props.on_submit {
			Ignore => (Bool.False, NoHandler)
			Handle(submit_h) => (
				Bool.True,
				OnClickRaw(submit_h.lift().from_payload_by(value_l, |current, _| current)),
			)
		}

		field_ctx = { focused: focused.signal(), enabled: enabled_l }.Signals.Signal
		box_fill = field_ctx.map(
			|{ focused: f, enabled }|
				if !enabled {
					"@field.disabled.fill"
				} else if f {
					"@field.focused.fill"
				} else {
					"@field.rest.fill"
				},
		)
		box_hover_fill = field_ctx.map(
			|{ focused: f, enabled }|
				if !enabled {
					"@field.disabled.fill"
				} else if f {
					"@field.focused.fill"
				} else {
					"@field.hover.fill"
				},
		)
		box_border = field_ctx.map(
			|{ focused: f, enabled }|
				if !enabled {
					"@field.disabled.border"
				} else if f {
					"@field.focused.border"
				} else {
					"@field.rest.border"
				},
		)
		bottom_h = focused.signal().map(|f| if (f) "2" else "1")
		bottom_fill = field_ctx.map(
			|{ focused: f, enabled }|
				if !enabled {
					"@field.disabled.border"
				} else if f {
					"@field.focused.bottom"
				} else {
					"@field.rest.bottom"
				},
		)

		labelled_by = { label: label_l, label_id }.Signals.Signal.map(
			|{ label: name, label_id: lid }| if (name.is_empty()) Absent else Present(lid),
		)

		query_paint = if can_submit {
			Primitive.Paint.{
				fill_token: "@subtle.transparent",
				hover_fill: "@subtle.secondary",
				pressed_fill: "@subtle.tertiary",
				disabled_fill: "@subtle.disabled",
				radius: 4.0,
				transitions: faster_fill_transitions,
			}
		} else {
			Primitive.Paint.{ radius: 4.0 }
		}
		query_btn = Primitive.static_box(
			{
				layout: {
					dir: Stack,
					align: Center,
					justify: Center,
					w: Px(28.0),
					h: Px(24.0),
					shrink: 0.0,
				},
				paint: query_paint,
				input: {
					on_click: query_click,
				},
				extra_attrs: [
					Signals.attr_presence("a11y-disabled", disabled_presence(enabled_l)),
					Signals.attr_s("cursor", enabled_l.map(|en| if (en and can_submit) "pointer" else "default")),
				],
			},
			[
				Primitive.static_text_literal(
					"\u(E721)",
					{
						style: {
							font_family: "Segoe Fluent Icons",
							font_size: 12.0,
							color_token: "@text.secondary",
							hover_color: "@text.secondary",
							pressed_color: if (can_submit) "@text.tertiary" else "@text.secondary",
							disabled_color: "@text.disabled",
							align: Center,
							wrap: NoWrap,
						},
					},
				),
			],
		)

		show_clear = { value: value_l, enabled: enabled_l }.Signals.Signal.map(
			|{ value: v, enabled }| enabled and !v.is_empty(),
		)
		clear_btn = Signals.when(
			show_clear,
			|| Primitive.static_box(
				{
					layout: {
						dir: Stack,
						align: Center,
						justify: Center,
						w: Px(28.0),
						h: Px(24.0),
						shrink: 0.0,
					},
					paint: {
						fill_token: "@subtle.transparent",
						hover_fill: "@subtle.secondary",
						pressed_fill: "@subtle.tertiary",
						disabled_fill: "@subtle.disabled",
						radius: 4.0,
						cursor: Pointer,
						transitions: faster_fill_transitions,
					},
					input: {
						capture_pointer: CaptureOnPress,
						on_click: OnClickRaw(on_clear_raw),
					},
				},
				[
					Primitive.static_text_literal(
						"\u(E894)",
						{
							style: {
								font_family: "Segoe Fluent Icons",
								font_size: 12.0,
								color_token: "@text.secondary",
								hover_color: "@text.secondary",
								pressed_color: "@text.tertiary",
								disabled_color: "@text.disabled",
								align: Center,
								wrap: NoWrap,
							},
						},
					),
				],
			),
			|| empty_static_box(),
		)

		label_elem = Signals.when(
			has_label,
			|| Primitive.static_text(
				label_l,
				{
					layout: { layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 4.0, left: 0.0 } },
					style: {
						text_style: "body",
						color: host_default_text_color_rgba,
						align: Start,
						wrap: Wrap,
					},
					extra_attrs: [
						Signals.attr_s("color", enabled_l.map(|en| if (en) "@text.primary" else "@text.disabled")),
						Signals.attr_s("a11y-id", label_id),
					],
				},
			),
			|| empty_static_box(),
		)

		field_box = Primitive.static_box(
			{
				layout: {
					dir: Stack,
					w: Pct(100.0),
					min_w: Px(64.0),
					h_token: "@size.control-h",
					min_h_token: "@size.control-h",
				},
				paint: {
					disabled_fill: "@field.disabled.fill",
					hover_border: "@field.hover.border",
					disabled_border: "@field.disabled.border",
					border_width: Uniform(1.0),
					radius: 4.0,
					clip: Bool.True,
				},
				extra_attrs: [
					Signals.attr_s("fill", box_fill),
					Signals.attr_s("hover-fill", box_hover_fill),
					Signals.attr_s("border-color", box_border),
				],
			},
			[
				Primitive.static_box(
					{
						layout: {
							dir: Row,
							align: Center,
							pad: Primitive.Edges.{ top: 0.0, right: 4.0, bottom: 0.0, left: 4.0 },
							w: Pct(100.0),
							h: Pct(100.0),
						},
					},
					[
						query_btn,
						Primitive.static_text_edit({
							value: value_l,
							placeholder: props.placeholder,
							input_mode: Plain,
							multiline: Bool.False,
							enabled: EnabledS(enabled_l),
							layout: {
								pad: Primitive.Edges.{ top: 5.0, right: 6.0, bottom: 6.0, left: 4.0 },
								grow: 1.0,
								shrink: 1.0,
								min_h: Px(30.0),
							},
							style: {
								color: host_default_text_color_rgba,
								placeholder_color: host_default_placeholder_color_rgba,
								selection_color_token: "@field.selection",
								caret_color: host_default_text_color_rgba,
							},
							a11y: { role: Role(TextInput) },
							on_input: on_input_l,
							on_focus_change: Handle(on_focus),
							extra_attrs: key_attrs.concat([
								Signals.attr_s("color", enabled_l.map(|en| if (en) "@text.primary" else "@text.disabled")),
								Signals.attr_s("placeholder-color", enabled_l.map(|en| if (en) "@field.placeholder" else "@text.disabled")),
								Signals.attr_s("caret-color", enabled_l.map(|en| if (en) "@field.caret" else "@text.disabled")),
								Signals.attr_presence("a11y-name", optional_str_sig(label_l)),
								Signals.attr_presence("a11y-disabled", disabled_presence(enabled_l)),
								Signals.attr_presence("a11y-labelled-by", labelled_by),
							]),
						}),
						clear_btn,
					],
				),
				Primitive.static_box(
					{
						layout: {
							pos: Absolute,
							inset: Primitive.Insets.{ bottom: Px(0.0), left: Px(0.0), right: Px(0.0) },
						},
						extra_attrs: [
							Signals.attr_s("layout-h", bottom_h),
							Signals.attr_s("fill", bottom_fill),
						],
					},
					[],
				),
			],
		)

		Primitive.static_box(
			{ layout: { dir: Column, w: Pct(100.0) } },
			[label_elem, field_box],
		)
	},
)

hosted_tab_item_view : FluentControls.TabItem(ctx), Signal(ctx, Str), HandlerOf(ctx, Str), FluentControls.TabStyle, List(Str) -> Elem(ctx)
hosted_tab_item_view = |item, selected, on_select, style, tab_keys| {
	is_selected = selected.map(|sel| sel == item.key)
	on_click_raw = on_select.from_payload_by(Signals.const({}), |_, _| item.key)
	on_key = on_select.from_payload_by(
		selected,
		|cur, ev| match ev {
			Ok(key_ev) => FluentControls.step_tab_selection(tab_keys, cur, key_ev) ?? cur
			_ => cur
		},
	)
	on_a11y = on_select.from_payload_by(
		selected,
		|cur, ev| match ev {
			Ok(Click) => item.key
			_ => cur
		},
	)

	glyph_text = item.icon.map(
		|ic| match ic {
			IconGlyph(glyph) => FluentControls.glyph_to_str(glyph)
			_ => ""
		},
	)
	has_glyph = glyph_text.map(|s| !s.is_empty())
	badge_text = item.badge.map(
		|b| match b {
			NoBadge => ""
			Badge(text) => text
		},
	)
	has_badge = badge_text.map(|s| !s.is_empty())

	fg_rest = is_selected.map(|sel| if (sel) "@tab.selected.text" else "@tab.text")
	fg_hover = is_selected.map(|sel| if (sel) "@tab.selected.text" else "@text.primary")
	fg_pressed = is_selected.map(
		|sel| match style {
			Segmented | Document => if (sel) "@tab.selected.text" else "@text.tertiary"
			Underline => if (sel) "@text.secondary" else "@text.tertiary"
		},
	)

	icon_elem = Signals.when(
		has_glyph,
		|| Primitive.static_text(
			glyph_text,
			{
				layout: {
					layout_margin: Primitive.Edges.{ top: 0.0, right: 8.0, bottom: 0.0, left: 0.0 },
					shrink: 0.0,
				},
				style: {
					font_family: "Segoe Fluent Icons",
					font_size: 16.0,
					color: host_default_text_color_rgba,
					align: Center,
					wrap: NoWrap,
				},
				extra_attrs: [
					Signals.attr_s("color", fg_rest),
					Signals.attr_s("hover-color", fg_hover),
					Signals.attr_s("pressed-color", fg_pressed),
				],
			},
		),
		|| empty_static_box(),
	)
	badge_elem = Signals.when(
		has_badge,
		|| Primitive.static_box(
			{
				layout: {
					dir: Row,
					pad: Primitive.Edges.{ top: 1.0, right: 6.0, bottom: 1.0, left: 6.0 },
					layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 0.0, left: 6.0 },
					align: Center,
					justify: Center,
					min_w: Px(18.0),
					min_h: Px(18.0),
					shrink: 0.0,
				},
				paint: {
					border_width: Uniform(1.0),
					radius: 999.0,
				},
				extra_attrs: [
					Signals.attr_s("fill", is_selected.map(|sel| if (sel) "@badge.accent.fill" else "@badge.secondary.fill")),
					Signals.attr_s("border-color", is_selected.map(|sel| if (sel) "@badge.accent.border" else "@badge.secondary.border")),
				],
			},
			[
				Primitive.static_text(
					badge_text,
					{
						style: {
							text_style: "badge",
							color: host_default_text_color_rgba,
							align: Center,
							wrap: NoWrap,
						},
						extra_attrs: [
							Signals.attr_s("color", is_selected.map(|sel| if (sel) "@badge.accent.text" else "@badge.secondary.text")),
						],
					},
				),
			],
		),
		|| empty_static_box(),
	)

	content_pad_token = match style {
		Underline | Segmented => "@space.pad-y,@space.pad-x"
		Document => "4,@space.pad-x,4,@space.pad-x"
	}
	dirty_dot = if style == Document {
		Signals.when(
			item.dirty,
			|| Primitive.static_box(
				{
					layout: {
						w: Px(6.0),
						h: Px(6.0),
						shrink: 0.0,
						layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 0.0, left: 6.0 },
					},
					paint: {
						fill_token: "@accent.default",
						radius: 3.0,
					},
					extra_attrs: [Signals.attr("spec-kind", "tab-dirty")],
				},
				[],
			),
			|| empty_static_box(),
		)
	} else {
		empty_static_box()
	}
	close_btn = match (style, item.closable, item.on_close) {
		(Document, Bool.True, OnClose(close_h)) => Signals.state(
			{},
			|noop_st| Primitive.static_box(
				{
					layout: {
						dir: Row,
						w: Px(22.0),
						h: Px(22.0),
						align: Center,
						justify: Center,
						shrink: 0.0,
						layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 0.0, left: 4.0 },
					},
					paint: {
						fill_token: "@subtle.transparent",
						hover_fill: "@subtle.secondary",
						pressed_fill: "@subtle.tertiary",
						border_token: "@subtle.transparent",
						focus_border: "@stroke.focus.outer",
						border_width: Uniform(1.0),
						radius: 4.0,
						cursor: Pointer,
						transitions: faster_fill_transitions,
					},
					a11y: { role: Role(Button), actions: [Click, Focus] },
					input: {
						focusable: Focusable,
						capture_pointer: CaptureOnPress,
						on_click: OnClickRaw(close_h.lift().from_payload_by(Signals.const({}), |_, _| {})),
						on_key_down: Handle(noop_st.set_value(|_, _| {})),
					},
					extra_attrs: [
						Signals.attr("spec-kind", "tab-close"),
						Signals.attr_s("a11y-name", item.label.lift().map(|l| "Close ${l}")),
						Signals.attr_s("tooltip", item.label.lift().map(|l| "Close ${l}")),
					],
				},
				[
					Primitive.static_text_literal(
						"\u(E711)",
						{
							style: {
								font_family: "Segoe Fluent Icons",
								font_size: 10.0,
								color_token: "@text.secondary",
								hover_color: "@text.primary",
								align: Center,
								wrap: NoWrap,
							},
						},
					),
				],
			),
		)
		_ => empty_static_box()
	}
	label_layout = if (style == Document) Primitive.Layout.{ grow: 1.0, shrink: 1.0, min_w: Px(0.0) } else Primitive.Layout.{}
	label_style_name = if (style == Document) "caption" else "body"
	content_row = Primitive.static_box(
		{
			layout: {
				dir: Row,
				pad_token: content_pad_token,
				align: Center,
				justify: if (style == Document) Start else Center,
				w: if (style == Document) Pct(100.0) else Auto,
			},
			extra_attrs: [Signals.attr("state-inherit", "parent")],
		},
		[
			icon_elem,
			Primitive.static_text(
				item.label,
				{
					layout: label_layout,
					style: {
						text_style: label_style_name,
						color: host_default_text_color_rgba,
						align: if (style == Document) Start else Center,
						wrap: if (style == Document) Ellipsis else NoWrap,
					},
					extra_attrs: [
						Signals.attr_s("color", fg_rest),
						Signals.attr_s("hover-color", fg_hover),
						Signals.attr_s("pressed-color", fg_pressed),
					],
				},
			),
			badge_elem,
			dirty_dot,
			close_btn,
		],
	)

	indicator_nodes = match style {
		Segmented | Document => []
		Underline => [
			Primitive.static_box(
				{
					layout: {
						pos: Absolute,
						inset: Primitive.Insets.{ bottom: Px(0.0), right: Px(12.0), left: Px(12.0) },
						h: Px(3.0),
					},
					paint: {
						fill_token: "@tab.selected.indicator",
						radius: 1.5,
						transitions: [{ prop: "opacity", duration_ms: FluentTokens.control_fast_ms, ease: EaseOut }],
					},
					extra_attrs: [
						Signals.attr_s("opacity", is_selected.map(|sel| if (sel) "1" else "0")),
					],
				},
				[],
			),
		]
	}

	(item_paint, style_attrs) = match style {
		Underline => (
			Primitive.Paint.{
				fill_token: "@subtle.transparent",
				hover_fill: "@tab.hover.fill",
				pressed_fill: "@tab.pressed.fill",
				border_token: "@subtle.transparent",
				focus_border: "@stroke.focus.outer",
				border_width: Uniform(1.0),
				radius: 4.0,
				cursor: Pointer,
				transitions: brush_fill_transitions,
			},
			[],
		)
		Segmented => (
			Primitive.Paint.{
				focus_border: "@stroke.focus.outer",
				border_width: Uniform(1.0),
				radius: 4.0,
				cursor: Pointer,
				transitions: brush_fill_transitions,
			},
			[
				Signals.attr_s("fill", is_selected.map(|sel| if (sel) "@tab.selected.fill" else "@subtle.transparent")),
				Signals.attr_s("hover-fill", is_selected.map(|sel| if (sel) "@tab.selected.fill" else "@tab.hover.fill")),
				Signals.attr_s("pressed-fill", is_selected.map(|sel| if (sel) "@tab.selected.fill" else "@tab.pressed.fill")),
				Signals.attr_s("border-color", is_selected.map(|sel| if (sel) "@stroke.control.default" else "@subtle.transparent")),
			],
		)
		Document => (
			Primitive.Paint.{
				focus_border: "@stroke.focus.outer",
				border_width: PerEdge(Primitive.Edges.{ top: 1.0, right: 1.0, bottom: 0.0, left: 1.0 }),
				radius: 6.0,
				cursor: Pointer,
				transitions: brush_fill_transitions,
			},
			[
				Signals.attr_s("fill", is_selected.map(|sel| if (sel) "@card.default" else "@subtle.transparent")),
				Signals.attr_s("hover-fill", is_selected.map(|sel| if (sel) "@card.default" else "@tab.hover.fill")),
				Signals.attr_s("pressed-fill", is_selected.map(|sel| if (sel) "@card.default" else "@tab.pressed.fill")),
				Signals.attr_s("border-color", is_selected.map(|sel| if (sel) "@stroke.card.default" else "@subtle.transparent")),
			],
		)
	}

	item_layout = match style {
		Document => Primitive.Layout.{
			dir: Stack,
			align: Stretch,
			justify: Center,
			shrink: 0.0,
			min_w: Px(100.0),
			max_w: Px(240.0),
			min_h_token: "@size.tab-h",
		}
		Segmented => Primitive.Layout.{
			dir: Stack,
			align: Stretch,
			justify: Center,
			shrink: 0.0,
			min_h_token: "@size.control-sm-h",
		}
		Underline => Primitive.Layout.{
			dir: Stack,
			align: Stretch,
			justify: Center,
			shrink: 0.0,
			min_h_token: "@size.tab-h",
		}
	}

	asset_icon_attr = Signals.attr_presence(
		"command-icon",
		item.icon.map(
			|ic| match ic {
				IconAsset(path) if !path.is_empty() => Present(path)
				_ => Absent
			},
		),
	)

	close_attrs = match (item.closable, item.on_close) {
		(Bool.True, OnClose(close_h)) => {
			on_close_raw = close_h.from_payload_by(Signals.const({}), |_, _| {})
			[
				Signals.on("middle-click", on_close_raw),
				Signals.on_key(
					{ keymap: Signals.const(Signals.Keymap.prevent([Signals.Chord.plain("F4").with_ctrl()])) },
					close_h.from_payload_by(Signals.const({}), |_, _| {}),
				),
			]
		}
		_ => []
	}

	Primitive.static_box(
		{
			layout: item_layout,
			paint: item_paint,
			a11y: {
				role: Role(Tab),
				actions: [Click, Focus],
			},
			input: {
				focusable: Focusable,
				capture_pointer: CaptureOnPress,
				on_click: OnClickRaw(on_click_raw),
				on_key_down: Handle(on_key),
				on_a11y_action: Handle(on_a11y),
			},
			extra_attrs: [
				Signals.attr("spec-choice-key", item.key),
				Signals.attr_presence("a11y-name", optional_str_sig(item.label)),
				Signals.attr_s("a11y-selected", is_selected.map(bool_word)),
				asset_icon_attr,
			]
				.concat(style_attrs)
				.concat(close_attrs),
		},
		[content_row].concat(indicator_nodes),
	)
}

hosted_toolbar_button_view : FluentControls.ToolbarButtonItem(ctx) -> Elem(ctx)
hosted_toolbar_button_view = |btn| {
	glyph_text = btn.icon.map(
		|ic| match ic {
			IconGlyph(glyph) => FluentControls.glyph_to_str(glyph)
			_ => ""
		},
	)
	has_glyph = glyph_text.map(|s| !s.is_empty())
	has_title = btn.title.map(|s| !s.is_empty())
	shape_pair = { has_glyph, has_title }.Signals.Signal
	pad_str = shape_pair.map(|{ has_glyph: g, has_title: t }| if (g and !t) "@space.pad-y,@space.pad-y,@space.pad-y,@space.pad-y" else "@space.pad-y,@space.pad-x,@space.pad-y,@space.pad-x")
	gap_presence = shape_pair.map(|{ has_glyph: g, has_title: t }| if (g and t) Present("@space.gap") else Absent)
	min_w_presence = shape_pair.map(|{ has_glyph: g, has_title: t }| if (g and !t) Present("@size.control-h") else Absent)
	a11y_name = { title: btn.title, tooltip: btn.tooltip }.Signals.Signal.map(
		|{ title: name, tooltip: desc }| optional_str(if (name.is_empty()) desc else name),
	)
	asset_icon_attr = Signals.attr_presence(
		"command-icon",
		btn.icon.map(
			|ic| match ic {
				IconAsset(path) if !path.is_empty() => Present(path)
				_ => Absent
			},
		),
	)
	icon_elem = Signals.when(
		has_glyph,
		|| Primitive.static_text(
			glyph_text,
			{
				layout: { shrink: 0.0 },
				style: {
					font_family: "Segoe Fluent Icons",
					font_size: 16.0,
					color_token: "@text.primary",
					hover_color: "@text.primary",
					pressed_color: "@text.secondary",
					disabled_color: "@text.disabled",
					align: Center,
					wrap: NoWrap,
				},
			},
		),
		|| empty_static_box(),
	)
	label_elem = Signals.when(
		has_title,
		|| Primitive.static_text(
			btn.title,
			{
				layout: { shrink: 0.0 },
				style: {
					text_style: "body",
					color_token: "@text.primary",
					hover_color: "@text.primary",
					pressed_color: "@text.secondary",
					disabled_color: "@text.disabled",
					align: Center,
					wrap: Ellipsis,
				},
			},
		),
		|| empty_static_box(),
	)
	Primitive.static_box(
		{
			layout: {
				dir: Row,
				align: Center,
				justify: Center,
				shrink: 0.0,
				min_h_token: "@size.control-h",
			},
			paint: {
				fill_token: "@subtle.transparent",
				hover_fill: "@subtle.secondary",
				pressed_fill: "@subtle.tertiary",
				disabled_fill: "@subtle.disabled",
				border_token: "@subtle.transparent",
				focus_border: "@stroke.focus.outer",
				border_width: Uniform(1.0),
				radius: 4.0,
				clip: Bool.True,
				transitions: brush_fill_transitions,
			},
			a11y: { role: Role(Button) },
			input: {
				focusable: FocusableS(btn.enabled),
				capture_pointer: CaptureOnPress,
				on_click: OnClick(btn.on_press),
			},
			extra_attrs: [
				Signals.attr("spec-kind", "toolbar-button"),
				Signals.attr("command-key", btn.key),
				Signals.attr_s("layout-pad", pad_str),
				Signals.attr_presence("layout-gap", gap_presence),
				Signals.attr_presence("layout-min-w", min_w_presence),
				Signals.attr_s("cursor", pointer_cursor_sig(btn.enabled)),
				Signals.attr_presence("a11y-name", a11y_name),
				Signals.attr_presence("a11y-description", optional_str_sig(btn.tooltip)),
				Signals.attr_presence("tooltip", optional_str_sig(btn.tooltip)),
				Signals.attr_presence("a11y-disabled", disabled_presence(btn.enabled)),
				Signals.attr_presence("a11y-actions", click_focus_actions(btn.enabled)),
				asset_icon_attr,
			],
		},
		[icon_elem, label_elem],
	)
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
	start = { low: 20, high: 80 }
	pick_low = FluentControls.choose_drag_thumb(0.15, start, d)
	pick_high = FluentControls.choose_drag_thumb(0.85, start, d)
	overlap = { low: 50, high: 50 }
	tie_right = FluentControls.choose_drag_thumb(0.55, overlap, d)
	tie_left = FluentControls.choose_drag_thumb(0.45, overlap, d)

	low_clamped = FluentControls.apply_thumb_value(start, LowThumb, 95, d)
	high_clamped = FluentControls.apply_thumb_value(start, HighThumb, 5, d)

	key = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{} }
	k_right = FluentControls.step_range_key(start, LowThumb, key("ArrowRight"), d)
	k_left = FluentControls.step_range_key(start, HighThumb, key("ArrowLeft"), d)
	k_page_up = FluentControls.step_range_key(start, LowThumb, key("PageUp"), d)
	k_home = FluentControls.step_range_key(start, LowThumb, key("Home"), d)
	k_end = FluentControls.step_range_key(start, LowThumb, key("End"), d)
	k_high_home = FluentControls.step_range_key(start, HighThumb, key("Home"), d)
	k_ignored = FluentControls.step_range_key(start, LowThumb, key("Tab"), d)

	a_inc = FluentControls.apply_a11y_slider_action(start, LowThumb, Increment, d)
	a_dec = FluentControls.apply_a11y_slider_action(start, HighThumb, Decrement, d)
	a_set = FluentControls.apply_a11y_slider_action(start, LowThumb, SetValue(37.0), d)
	a_click = FluentControls.apply_a11y_slider_action(start, LowThumb, Click, d)

	pick_low == LowThumb
		and pick_high == HighThumb
		and tie_right == HighThumb
		and tie_left == LowThumb
		and low_clamped == { low: 80, high: 80 }
		and high_clamped == { low: 20, high: 20 }
		and k_right == Ok({ low: 25, high: 80 })
		and k_left == Ok({ low: 20, high: 75 })
		and k_page_up == Ok({ low: 30, high: 80 })
		and k_home == Ok({ low: 0, high: 80 })
		and k_end == Ok({ low: 80, high: 80 })
		and k_high_home == Ok({ low: 20, high: 20 })
		and k_ignored == Err(Ignored)
		and a_inc == Ok({ low: 25, high: 80 })
		and a_dec == Ok({ low: 20, high: 75 })
		and a_set == Ok({ low: 35, high: 80 })
		and a_click == Err(Ignored)
}

## Histogram columns: bins become unit-wide bars from the baseline, heights in bin counts with an 8% floor, colours by range.
expect {
	d = FluentControls.normalize_range({ min: 0, max: 100 }, 1)
	active = SystemFacts.rgb(0, 95, 184)
	muted = SystemFacts.rgb(180, 180, 180)
	world = FluentControls.histogram_world([10, 40, 20, 0])
	fills = FluentControls.histogram_fills(4, { low: 25, high: 75 }, d, active, muted)
	world == Geometry.WorldRect.{ x: 0.0, y: 0.0, w: 4.0, h: 40.0 }
		and FluentControls.histogram_world([]) == Geometry.WorldRect.{ x: 0.0, y: 0.0, w: 1.0, h: 1.0 }
		and FluentControls.histogram_world([0, 0]) == Geometry.WorldRect.{ x: 0.0, y: 0.0, w: 2.0, h: 1.0 }
		and FluentControls.histogram_x(3) == [0.05, 1.05, 2.05]
		and FluentControls.histogram_x(0) == []
		and FluentControls.histogram_heights([10, 40, 20, 0]) == [10.0, 40.0, 20.0, 0.0]
		and FluentControls.histogram_heights([1, 100]) == [8.0, 100.0]
		and FluentControls.histogram_heights([0, 0, 0]) == [0.0, 0.0, 0.0]
		and fills == [Color(muted), Color(active), Color(active), Color(muted)]
		and FluentControls.histogram_fills(0, { low: 0, high: 100 }, d, active, muted) == []
		and Primitive.encode_f32_list(FluentControls.histogram_x(3)) == "0.05,1.05,2.05"
}

## Control helper functions map Progress, InfoBar a11y names, Expander chevron, visual state, and field a11y IDs.
expect {
	prog = [
		FluentControls.progress_fraction(Idle),
		FluentControls.progress_fraction(Indeterminate),
		FluentControls.progress_fraction(Determinate({ completed: 0, total: 0 })),
		FluentControls.progress_fraction(Determinate({ completed: 3, total: 4 })),
		FluentControls.progress_fraction(Determinate({ completed: 9, total: 4 })),
	]
	words = [
		FluentControls.progress_word(Idle),
		FluentControls.progress_word(Indeterminate),
		FluentControls.progress_word(Determinate({ completed: 0, total: 0 })),
		FluentControls.progress_word(Determinate({ completed: 3, total: 4 })),
		FluentControls.progress_word(Determinate({ completed: 9, total: 4 })),
	]
	names = [
		FluentControls.info_bar_a11y_name("Title", "Body"),
		FluentControls.info_bar_a11y_name("Title", ""),
		FluentControls.info_bar_a11y_name("", "Body"),
		FluentControls.info_bar_a11y_name("", ""),
	]
	states = [
		FluentControls.control_visual_state(Bool.False, Bool.True, Bool.True),
		FluentControls.control_visual_state(Bool.True, Bool.True, Bool.True),
		FluentControls.control_visual_state(Bool.True, Bool.True, Bool.False),
		FluentControls.control_visual_state(Bool.True, Bool.False, Bool.False),
	]
	prog == [Hidden, Indeterminate, Hidden, Fraction(0.75), Fraction(1.0)]
		and words == ["idle", "indeterminate", "idle", "3/4", "4/4"]
		and names == ["Title: Body", "Title", "Body", ""]
		and states == [Disabled, Pressed, Hover, Rest]
		and FluentControls.expander_chevron_path(Bool.True) != FluentControls.expander_chevron_path(Bool.False)
		and FluentControls.text_field_a11y_id("Email Address", "label") == "field-email-address-label"
		and FluentControls.text_field_a11y_id("  ", "feedback") == "field-feedback"
}

## Checkboxes toggle, radio keys wrap and slider keys respect the bounds.
expect {
	checks = [
		FluentControls.next_check_value(Unchecked),
		FluentControls.next_check_value(Mixed),
		FluentControls.next_check_value(Checked),
	]
	glyphs_ok = !FluentControls.checkbox_glyph_path(Checked).is_empty()
		and !FluentControls.checkbox_glyph_path(Mixed).is_empty()
		and FluentControls.checkbox_glyph_path(Unchecked).is_empty()

	radios = [
		{ key: "light", enabled: Bool.True },
		{ key: "dark", enabled: Bool.False },
		{ key: "system", enabled: Bool.True },
	]
	key = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{} }
	r_next = FluentControls.step_radio_selection(radios, "light", key("ArrowDown"))
	r_wrap_next = FluentControls.step_radio_selection(radios, "system", key("ArrowRight"))
	r_wrap_prev = FluentControls.step_radio_selection(radios, "light", key("ArrowUp"))
	r_skip_prev = FluentControls.step_radio_selection(radios, "system", key("ArrowLeft"))
	r_none = FluentControls.step_radio_selection([{ key: "only", enabled: Bool.False }], "only", key("ArrowDown"))
	r_ignored = FluentControls.step_radio_selection(radios, "light", key("Enter"))

	d = FluentControls.normalize_range({ min: 0, max: 100 }, 5)
	s_right = FluentControls.step_slider_key(20, key("ArrowRight"), d)
	s_left = FluentControls.step_slider_key(20, key("ArrowLeft"), d)
	s_pgup = FluentControls.step_slider_key(20, key("PageUp"), d)
	s_pgdn = FluentControls.step_slider_key(20, key("PageDown"), d)
	s_home = FluentControls.step_slider_key(20, key("Home"), d)
	s_end = FluentControls.step_slider_key(20, key("End"), d)
	s_ign = FluentControls.step_slider_key(20, key("Tab"), d)
	sa_inc = FluentControls.apply_a11y_single_slider_action(20, Increment, d)
	sa_dec = FluentControls.apply_a11y_single_slider_action(20, Decrement, d)
	sa_set = FluentControls.apply_a11y_single_slider_action(20, SetValue(37.0), d)
	sa_clk = FluentControls.apply_a11y_single_slider_action(20, Click, d)

	checks == [Bool.True, Bool.True, Bool.False]
		and glyphs_ok
		and r_next == Ok("system")
		and r_wrap_next == Ok("light")
		and r_wrap_prev == Ok("system")
		and r_skip_prev == Ok("light")
		and r_none == Err(Ignored)
		and r_ignored == Err(Ignored)
		and s_right == Ok(25)
		and s_left == Ok(15)
		and s_pgup == Ok(30)
		and s_pgdn == Ok(10)
		and s_home == Ok(0)
		and s_end == Ok(100)
		and s_ign == Err(Ignored)
		and sa_inc == Ok(25)
		and sa_dec == Ok(15)
		and sa_set == Ok(37)
		and sa_clk == Err(Ignored)
}

## Every Fluent control (including form inputs and `with_system_facts`) composes and mounts cleanly via Signals.mounts.
expect {
	bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				{ text: "hello", open: Bool.True, checked: Bool.True, choice: "a", level: 50.I32, range: { low: 20, high: 80 } },
				|local| {
					tokens = Signals.const(FluentTokens.default_light)
					on_press = local.set_value(|s, _| s)
					on_unit = local.set_value(|s, _| s)
					on_toggle = local.set_value(|s, open| { ..s, open })
					on_checked = local.set_value(|s, checked| { ..s, checked })
					on_choice = local.set_value(|s, choice| { ..s, choice })
					on_level = local.set_value(|s, level| { ..s, level })
					on_input = local.set_value(|s, text| { ..s, text })
					on_range = local.set_value(|s, range| { ..s, range })
					Primitive.box(
						{ layout: Signals.const(Primitive.Layout.{ dir: Column, gap: 12.0 }) },
						[
							FluentControls.with_system_facts(
								|facts, facts_attr| FluentControls.badge(
									Signals.const("Beta"),
									{ tone: Signals.const(Positive), extra_attrs: [facts_attr] },
									facts.map(FluentTokens.derive),
								),
							),
							FluentControls.info_bar(
								{
									severity: Signals.const(Warning),
									title: Signals.const("Update ready"),
									message: Signals.const("Restart to apply."),
									dismiss: Dismissible(on_unit),
									action: Action({ label: Signals.const("Restart"), on_press }),
								},
								tokens,
							),
							FluentControls.expander(
								{
									title: Signals.const("Advanced"),
									subtitle: Signals.const("Proxy settings"),
									expanded: local.signal().map(|s| s.open),
									on_toggle,
								},
								Primitive.text(Signals.const("Body content"), {}),
								tokens,
							),
							FluentControls.expander_header(
								{
									title: Signals.const("Header only"),
									expanded: local.signal().map(|s| s.open),
									on_toggle,
								},
								tokens,
							),
							FluentControls.progress(
								Signals.const(Determinate({ completed: 3, total: 4 })),
								{ label: Signals.const("Upload"), tone: Signals.const(Positive) },
								tokens,
							),
							FluentControls.progress(
								Signals.const(Indeterminate),
								{ label: Signals.const("Syncing") },
								Signals.const(FluentTokens.derive({ ..SystemFacts.default_light, reduced_motion: Bool.True })),
							),
							FluentControls.range_slider(
								local.signal().map(|s| s.range),
								{
									reference: "price-slider",
									label: Signals.const("Price"),
									range: { min: 0, max: 100 },
									step: 5,
									bins: Signals.const([4, 18, 42, 31, 9]),
									on_change: on_range,
								},
								tokens,
							),
							FluentControls.text_field(
								local.signal().map(|s| s.text),
								{
									label: Signals.const("Display Name"),
									placeholder: "Enter name",
									on_input,
									feedback: Signals.const(Invalid("Too short")),
								},
								tokens,
							),
							FluentControls.checkbox(
								Signals.const("Show previews"),
								{ checked: local.signal().map(|s| s.checked), on_change: on_checked },
								tokens,
							),
							FluentControls.aggregate_checkbox(
								Signals.const("Select all"),
								{ state: Signals.const(Mixed), on_change: on_checked },
								tokens,
							),
							FluentControls.toggle_switch(
								Signals.const("Notifications"),
								{ checked: local.signal().map(|s| s.checked), on_change: on_checked },
								tokens,
							),
							FluentControls.radio_group(
								{
									label: Signals.const("Theme mode"),
									selected: local.signal().map(|s| s.choice),
									on_select: on_choice,
								},
								[
									{ key: "a", label: Signals.const("Light"), enabled: Signals.const(Bool.True) },
									{ key: "b", label: Signals.const("Dark"), enabled: Signals.const(Bool.True) },
								],
								tokens,
							),
							FluentControls.slider(
								local.signal().map(|s| s.level),
								{
									reference: "volume-slider",
									label: Signals.const("Volume"),
									range: { min: 0, max: 100 },
									step: 5,
									on_change: on_level,
								},
								tokens,
							),
							FluentControls.search_box(
								local.signal().map(|s| s.text),
								{
									label: Signals.const("Filter"),
									placeholder: "Search...",
									on_input,
									on_submit: Handle(on_input),
								},
								tokens,
							),
							FluentControls.divider({}, tokens),
							FluentControls.divider({ orientation: Vertical }, tokens),
							FluentControls.button(Signals.const("Save"), { on_press, emphasis: Accent, enter_action: WindowDefault, icon: Signals.const(IconGlyph(Save)) }, tokens),
							FluentControls.button(Signals.const("Cancel"), { on_press, emphasis: Subtle }, tokens),
							FluentControls.copy_button(
								Signals.const("Copy"),
								{ text: local.signal().map(|s| s.text), on_result: on_input, icon: Signals.const(IconGlyph(Copy)) },
								tokens,
							),
							FluentControls.text_area(
								local.signal().map(|s| s.text),
								{
									label: Signals.const("Notes"),
									rows: 4,
									height: AutoRows,
									mode: Editable(on_input),
									reference: "notes-area",
								},
								tokens,
							),
							FluentControls.text_area(
								local.signal().map(|s| s.text),
								{
									label: Signals.const("Preview"),
									height: Fill,
									mode: ReadOnly,
									feedback: Signals.const(Invalid("Check text")),
								},
								tokens,
							),
							FluentControls.icon({ glyph: Signals.const(Settings) }, tokens),
							FluentControls.icon(
								{
									glyph: Signals.const(Warning),
									size: 24,
									tone: Signals.const(Warning),
									description: Described({ label: Signals.const("Warning"), details: Signals.const("Disk low") }),
								},
								tokens,
							),
							FluentControls.link(Signals.const("Learn more"), { on_press: on_press }, tokens),
							FluentControls.tab_strip(
								{
									label: Signals.const("Views"),
									selected: local.signal().map(|s| s.choice),
									on_select: on_choice,
									style: Underline,
								},
								[
									{ key: "a", label: Signals.const("Overview"), badge: Signals.const(Badge("3")), icon: Signals.const(IconGlyph(Home)) },
									{ key: "b", label: Signals.const("Details"), badge: Signals.const(NoBadge), icon: Signals.const(NoIcon) },
								],
								tokens,
							),
							FluentControls.tab_strip(
								{
									label: Signals.const("Mode"),
									selected: local.signal().map(|s| s.choice),
									on_select: on_choice,
									style: Segmented,
									label_visibility: AccessibleOnly,
								},
								[
									{ key: "a", label: Signals.const("List"), badge: Signals.const(NoBadge), icon: Signals.const(NoIcon) },
									{ key: "b", label: Signals.const("Grid"), badge: Signals.const(NoBadge), icon: Signals.const(NoIcon) },
								],
								tokens,
							),
							FluentControls.toolbar(
								{ label: Signals.const("Actions") },
								[
									ToolbarCommand({
										key: "add",
										title: Signals.const("Add"),
										on_press,
										enabled: Signals.const(Bool.True),
										icon: Signals.const(IconGlyph(Add)),
										tooltip: Signals.const("Add item"),
									}),
									ToolbarSeparator,
									ToolbarCommand({
										key: "del",
										title: Signals.const("Delete"),
										on_press,
										enabled: Signals.const(Bool.False),
										icon: Signals.const(IconGlyph(Delete)),
										tooltip: Signals.const("Delete item"),
									}),
								],
								tokens,
							),
							FluentControls.list_box(
								{
									label: Signals.const("Files"),
									selected: Signals.const(Selected("a")),
									on_select: local.set_value(|s, _| s),
									visible_rows: 5,
									height: AutoRows,
								},
								Signals.element("ui-choice", [Signals.attr("key", "a"), Signals.attr("label", "Alpha")], []),
								tokens,
							),
							FluentControls.combo_box(
								{
									label: Signals.const("Filter"),
									selected: Signals.const(NoSelection),
									on_select: local.set_value(|s, _| s),
								},
								Signals.element("ui-choice", [Signals.attr("key", "all"), Signals.attr("label", "All")], []),
								tokens,
							),
						],
					)
				},
			),
		),
	)
	bytes > 0
}

## Icon helpers convert Segoe Fluent glyphs to UTF-8, encode `ControlHeight`, and resolve HC-aware icon tones.
expect {
	aquatic = SystemFacts.ContrastPalette.{
		window: SystemFacts.rgb(0x20, 0x20, 0x20),
		window_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
		highlight: SystemFacts.rgb(0x8E, 0xE3, 0xF0),
		highlight_text: SystemFacts.rgb(0x26, 0x3B, 0x50),
		button: SystemFacts.rgb(0x20, 0x20, 0x20),
		button_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
		hotlight: SystemFacts.rgb(0x75, 0xE9, 0xFC),
		gray_text: SystemFacts.rgb(0xA6, 0xA6, 0xA6),
	}
	light = FluentTokens.default_light
	hc = FluentTokens.derive({ ..SystemFacts.default_dark, high_contrast: HighContrast(aquatic) })
	FluentControls.glyph_to_str(Add) == "\u(E710)"
		and FluentControls.glyph_to_str(Close) == "\u(E711)"
		and FluentControls.glyph_to_str(Refresh) == "\u(E72C)"
		and FluentControls.glyph_to_str(Codepoint(0xE894)) == "\u(E894)"
		and FluentControls.codepoint_to_utf8(0x41) == "A"
		and FluentControls.codepoint_to_utf8(0x00E9) == "\u(00E9)"
		and FluentControls.codepoint_to_utf8(0x1F600) == "\u(1F600)"
		and FluentControls.codepoint_to_utf8(0xD800) == ""
		and FluentControls.codepoint_to_utf8(0x110000) == ""
		and [AutoRows, Fixed(120), Fill].map(FluentControls.control_height_word) == ["auto", "120", "fill"]
		and FluentControls.icon_tone_color(light, Primary) == light.text_primary
		and FluentControls.icon_tone_color(light, Secondary) == light.text_secondary
		and FluentControls.icon_tone_color(light, Accent) == light.accent_text
		and FluentControls.icon_tone_color(light, Critical) == light.progress.critical
		and FluentControls.icon_tone_color(hc, Primary) == aquatic.window_text
		and FluentControls.icon_tone_color(hc, Critical) == aquatic.window_text
		and FluentControls.icon_tone_color(hc, Accent) == aquatic.hotlight
}

## Tab and selection helpers handle tab wrapping/Home/End keyboard stepping and selection wire encoding.
expect {
	key = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{} }
	alt_right = Primitive.KeyEvent.{ key: "ArrowRight", mods: Primitive.KeyMods.{ alt: Bool.True } }
	tabs = ["recent", "shared", "favorites"]
	FluentControls.step_tab_selection(tabs, "recent", key("ArrowRight")) == Ok("shared")
		and FluentControls.step_tab_selection(tabs, "favorites", key("ArrowRight")) == Ok("recent")
		and FluentControls.step_tab_selection(tabs, "recent", key("ArrowLeft")) == Ok("favorites")
		and FluentControls.step_tab_selection(tabs, "shared", key("Home")) == Ok("recent")
		and FluentControls.step_tab_selection(tabs, "recent", key("End")) == Ok("favorites")
		and FluentControls.step_tab_selection(tabs, "missing", key("ArrowRight")) == Ok("recent")
		and FluentControls.step_tab_selection(tabs, "missing", key("ArrowLeft")) == Ok("favorites")
		and FluentControls.step_tab_selection(tabs, "recent", alt_right) == Err(Ignored)
		and FluentControls.step_tab_selection([], "recent", key("ArrowRight")) == Err(Ignored)
		and FluentControls.step_tab_selection(tabs, "recent", key("Tab")) == Err(Ignored)
		and FluentControls.selection_word(NoSelection) == ""
		and FluentControls.selection_word(Selected("alpha")) == "alpha"
		and FluentControls.selection_from_key("") == NoSelection
		and FluentControls.selection_from_key("alpha") == Selected("alpha")
}

## Progress rings draw nothing at zero, split a full turn into two arcs and
## pick the large-arc flag past half a turn.
expect {
	empty = progress_ring_path(32.0, 14.0, 0.0)
	full = progress_ring_path(32.0, 14.0, 1.0)
	half = progress_ring_path(32.0, 14.0, 0.5)
	most = progress_ring_path(32.0, 14.0, 0.75)
	empty == ""
		and full == "M 16 2 A 14 14 0 1 1 16 30 A 14 14 0 1 1 16 2"
		and half.starts_with("M 16 2 A 14 14 0 0 1 ")
		and most.starts_with("M 16 2 A 14 14 0 1 1 ")
}

## The indeterminate ring spins via a looping transform unless motion is
## reduced; Idle hides the ring and its semantics.
expect {
	color = SystemFacts.rgb(0, 103, 192)
	spinning = progress_ring_paint(Indeterminate, 32.0, color, Bool.False)
	still = progress_ring_paint(Indeterminate, 32.0, color, Bool.True)
	idle = progress_ring_paint(Idle, 32.0, color, Bool.False)
	spinning.transform.rotate_deg == 720.0
		and spinning.transitions == [{ prop: "transform", duration_ms: ring_spin_ms, ease: Linear, repeat: Loop }]
		and spinning.stroke_width == 3.0
		and still.transform.rotate_deg == 0.0
		and still.transitions.is_empty()
		and idle.opacity == 0.0
		and progress_a11y(Indeterminate, "Sync", Bool.True).name == "Sync (busy)"
		and progress_a11y(Idle, "Sync", Bool.False).role == NoRole
}

## Segmented tab strip hugs its content (w: Auto, align: Start, justify: Start) and choice-pill wire attrs follow custom app accents.
expect {
	iris_accent = SystemFacts.rgb(0x5B, 0x4A, 0xE0)
	dark_iris = FluentTokens.derive({ ..SystemFacts.default_dark, accent: iris_accent })
	light_iris = FluentTokens.derive({ ..SystemFacts.default_light, accent: iris_accent })
	dark_pill_hex = FluentTokens.format_rgba(dark_iris.choice_list.pill)
	light_pill_hex = FluentTokens.format_rgba(light_iris.choice_list.pill)

	find_attr = |pairs, wanted| pairs.fold(
		"",
		|found, (k, v)| if (k == wanted) v else found,
	)

	seg_row = tab_strip_row_layout(Segmented)
	und_row = tab_strip_row_layout(Underline)

	lb_dark_pairs = list_box_theme_pairs(dark_iris)
	cb_dark_pairs = combo_box_theme_pairs(dark_iris)
	lb_light_pairs = list_box_theme_pairs(light_iris)

	tab_strip_root_layout.w == Auto
		and tab_strip_root_layout.align == Start
		and tab_strip_root_layout.justify == Start
		and seg_row.w == Auto
		and seg_row.justify == Start
		and seg_row.gap == 2.0
		and und_row.w == Auto
		and und_row.justify == Start
		and find_attr(lb_dark_pairs, "choice-pill") == dark_pill_hex
		and find_attr(cb_dark_pairs, "choice-pill") == dark_pill_hex
		and dark_pill_hex != "#005FB8FF"
		and dark_pill_hex != "#60CDFFFF"
		and find_attr(lb_light_pairs, "choice-pill") == light_pill_hex
		and light_pill_hex != "#005FB8FF"
		and find_attr(cb_dark_pairs, "choice-hover-fill") == ""
		and find_attr(cb_dark_pairs, "choice-item-hover-fill") == FluentTokens.format_rgba(dark_iris.choice_list.hover_fill)
}

## Disabled Standard buttons retain a visible subtle border and fill (light & dark), while disabled Subtle buttons stay borderless and HC uses system palette.
expect {
	aquatic = SystemFacts.ContrastPalette.{
		window: SystemFacts.rgb(0x20, 0x20, 0x20),
		window_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
		highlight: SystemFacts.rgb(0x8E, 0xE3, 0xF0),
		highlight_text: SystemFacts.rgb(0x26, 0x3B, 0x50),
		button: SystemFacts.rgb(0x20, 0x20, 0x20),
		button_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
		hotlight: SystemFacts.rgb(0x75, 0xE9, 0xFC),
		gray_text: SystemFacts.rgb(0xA6, 0xA6, 0xA6),
	}
	light = FluentTokens.default_light
	dark = FluentTokens.default_dark
	hc = FluentTokens.derive({ ..SystemFacts.default_dark, high_contrast: HighContrast(aquatic) })

	std_light = button_surface_paint(light, Standard, Standard, Disabled, Bool.False)
	std_dark = button_surface_paint(dark, Standard, Standard, Disabled, Bool.False)
	subtle_light = button_surface_paint(light, Subtle, Standard, Disabled, Bool.False)
	subtle_dark = button_surface_paint(dark, Subtle, Standard, Disabled, Bool.False)
	std_hc = button_surface_paint(hc, Standard, Standard, Disabled, Bool.False)

	std_light.border_color == Color(SystemFacts.rgba(0x00, 0x00, 0x00, 0x24))
		and std_light.fill == Color(SystemFacts.rgba(0x00, 0x00, 0x00, 0x08))
		and std_dark.border_color == Color(SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x24))
		and std_dark.fill == Color(dark.button.standard.disabled.fill)
		and subtle_light.border_color == NoBorder
		and subtle_light.fill == NoFill
		and subtle_dark.border_color == NoBorder
		and subtle_dark.fill == NoFill
		and std_hc.border_color == Color(aquatic.gray_text)
}

mount_wire_bytes : (() -> Elem(Signals.Root)) -> List(U8)
mount_wire_bytes = |view| {
	(_, commands, _) = (EngineHost.driver(EngineHost.program_raw({ max_inflight: 0 }, |_| view())).init)([])
	commands
}

wire_contains : List(U8), Str -> Bool
wire_contains = |haystack, needle_str| {
	needle = needle_str.to_utf8()
	n_len = needle.len()
	h_len = haystack.len()
	if n_len == 0 {
		return Bool.True
	}
	if n_len > h_len {
		return Bool.False
	}
	limit = h_len - n_len
	var $i = 0.U64
	while $i <= limit {
		var $j = 0.U64
		var $matched = Bool.True
		while $j < n_len and $matched {
			if (haystack.get($i + $j) ?? 0) != (needle.get($j) ?? 1) {
				$matched = Bool.False
			}
			$j = $j + 1
		}
		if $matched {
			return Bool.True
		}
		$i = $i + 1
	}
	Bool.False
}

## Zero-facts `hosted_button`, `hosted_copy_button`, and `hosted_host_button` emit `@token` + native state paint with 0 `roc-system-facts`.
expect {
	btn_bytes = mount_wire_bytes(
		|| Signals.state(
			{},
			|local| {
				on_press = local.set_value(|s, _| s)
				on_res = local.set_value(|s, _| s)
				Primitive.static_box(
					{},
					[
						FluentControls.hosted_button(Signals.const("Save"), { on_press, emphasis: Accent, enter_action: WindowDefault, icon: Signals.const(IconGlyph(Save)) }),
						FluentControls.hosted_button(Signals.const("Normal"), { on_press, emphasis: Standard }),
						FluentControls.hosted_button(Signals.const("Quiet"), { on_press, emphasis: Subtle }),
						FluentControls.hosted_button(Signals.const("Remove"), { on_press, emphasis: Critical }),
						FluentControls.hosted_copy_button(Signals.const("Copy"), { text: Signals.const("abc"), on_result: on_res }),
						FluentControls.hosted_host_button(Signals.const("Open"), { spec_kind: "file-button", tooltip: Signals.const("Pick file") }),
					],
				)
			},
		),
	)
	wire_contains(btn_bytes, "@accent.default")
		and wire_contains(btn_bytes, "@accent.secondary")
		and wire_contains(btn_bytes, "@accent.tertiary")
		and wire_contains(btn_bytes, "@accent.disabled")
		and wire_contains(btn_bytes, "@control.default")
		and wire_contains(btn_bytes, "@control.secondary")
		and wire_contains(btn_bytes, "@subtle.secondary")
		and wire_contains(btn_bytes, "@critical.default")
		and wire_contains(btn_bytes, "@stroke.focus.outer")
		and wire_contains(btn_bytes, "hover-fill")
		and wire_contains(btn_bytes, "pressed-fill")
		and wire_contains(btn_bytes, "disabled-fill")
		and wire_contains(btn_bytes, "focus-border-color")
		and wire_contains(btn_bytes, "window-default")
		and wire_contains(btn_bytes, "host-copy")
		and wire_contains(btn_bytes, "file-button")
		and !wire_contains(btn_bytes, "roc-system-facts")
}

## Zero-facts `hosted_badge`, `hosted_info_bar`, and `hosted_divider` emit `@badge.*`, `@infobar.*`, and `@stroke.divider` with 0 `roc-system-facts`.
expect {
	badge_bytes = mount_wire_bytes(|| FluentControls.hosted_badge(Signals.const("Ready"), { tone: Signals.const(Positive) }))
	bar_bytes = mount_wire_bytes(
		|| Signals.state(
			{},
			|local| FluentControls.hosted_info_bar({
				severity: Signals.const(Warning),
				title: Signals.const("Notice"),
				message: Signals.const("Check settings."),
				dismiss: Dismissible(local.set_value(|s, _| s)),
				action: Action({ label: Signals.const("Fix"), on_press: local.set_value(|s, _| s) }),
			}),
		),
	)
	div_h_bytes = mount_wire_bytes(|| FluentControls.hosted_divider({}))
	div_v_bytes = mount_wire_bytes(|| FluentControls.hosted_divider({ orientation: Vertical }))
	expected_div_h = mount_wire_bytes(
		|| Signals.element(
			"prim-box",
			[
				Signals.attr("layout-w", "100%"),
				Signals.attr("layout-h", "1"),
				Signals.attr("layout-min-h", "1"),
				Signals.attr("fill", "@stroke.divider"),
				Signals.attr("spec-kind", "divider"),
			],
			[],
		),
	)
	wire_contains(badge_bytes, "@badge.success.fill")
		and wire_contains(badge_bytes, "@badge.success.border")
		and wire_contains(badge_bytes, "@badge.success.text")
		and !wire_contains(badge_bytes, "roc-system-facts")
		and wire_contains(bar_bytes, "@infobar.warning.fill")
		and wire_contains(bar_bytes, "@infobar.warning.border")
		and wire_contains(bar_bytes, "@infobar.warning.icon-bg")
		and wire_contains(bar_bytes, "@infobar.warning.icon-fg")
		and wire_contains(bar_bytes, "@infobar.warning.title")
		and wire_contains(bar_bytes, "@infobar.warning.message")
		and !wire_contains(bar_bytes, "roc-system-facts")
		and div_h_bytes == expected_div_h
		and wire_contains(div_v_bytes, "@stroke.divider")
		and !wire_contains(div_h_bytes, "roc-system-facts")
}

## Zero-facts `hosted_checkbox`, `hosted_aggregate_checkbox`, `hosted_toggle_switch`, and `hosted_tabs_strip` emit semantic `@token` attrs and 0 `roc-system-facts`.
expect {
	controls_bytes = mount_wire_bytes(
		|| Signals.state(
			{ checked: Bool.False, on: Bool.True, tab: "overview" },
			|local| {
				on_bool = local.set_value(|s, checked| { ..s, checked })
				on_tab = local.set_value(|s, tab| { ..s, tab })
				Primitive.static_box(
					{},
					[
						FluentControls.hosted_checkbox(Signals.const("Auto-save"), { checked: local.signal().map(|s| s.checked), on_change: on_bool }),
						FluentControls.hosted_aggregate_checkbox(Signals.const("Select all"), { state: Signals.const(Mixed), on_change: on_bool }),
						FluentControls.hosted_toggle_switch(Signals.const("Dark mode"), { checked: local.signal().map(|s| s.on), on_change: on_bool }),
						FluentControls.hosted_tabs_strip(
							{ label: Signals.const("Sections"), selected: local.signal().map(|s| s.tab), on_select: on_tab, style: Underline },
							[
								{ key: "overview", label: Signals.const("Overview"), badge: Signals.const(Badge("3")), icon: Signals.const(IconGlyph(Home)) },
								{ key: "details", label: Signals.const("Details"), badge: Signals.const(NoBadge), icon: Signals.const(NoIcon) },
							],
						),
						FluentControls.hosted_tabs_strip(
							{ label: Signals.const("Mode"), selected: local.signal().map(|s| s.tab), on_select: on_tab, style: Segmented, label_visibility: AccessibleOnly },
							[
								{ key: "overview", label: Signals.const("List"), badge: Signals.const(NoBadge), icon: Signals.const(NoIcon) },
								{ key: "details", label: Signals.const("Grid"), badge: Signals.const(NoBadge), icon: Signals.const(NoIcon) },
							],
						),
					],
				)
			},
		),
	)
	wire_contains(controls_bytes, "@checkbox.unchecked.fill")
		and wire_contains(controls_bytes, "@checkbox.checked.fill")
		and wire_contains(controls_bytes, "@toggle.on.fill")
		and wire_contains(controls_bytes, "@toggle.on.knob")
		and wire_contains(controls_bytes, "@tab.text")
		and wire_contains(controls_bytes, "@tab.selected.text")
		and wire_contains(controls_bytes, "@tab.selected.indicator")
		and wire_contains(controls_bytes, "@tab.track.fill")
		and wire_contains(controls_bytes, "@tab.selected.fill")
		and wire_contains(controls_bytes, "@badge.accent.fill")
		and wire_contains(controls_bytes, "state-inherit")
		and !wire_contains(controls_bytes, "roc-system-facts")
}

## Zero-facts `hosted_search_box`, `hosted_range_slider`, `hosted_list_box`, and `hosted_combo_box` emit `@token` attrs, preserve histogram bars, and drop `choice-theme` / `roc-system-facts`.
expect {
	sb_bytes = mount_wire_bytes(
		|| Signals.state(
			"query",
			|local| FluentControls.hosted_search_box(
				local.signal(),
				{
					label: Signals.const("Filter"),
					on_input: local.set_value(|_, v| v),
					on_submit: Handle(local.set_value(|_, v| v)),
				},
			),
		),
	)
	rs_bytes = mount_wire_bytes(
		|| Signals.state(
			FluentControls.RangeI64.{ low: 20, high: 80 },
			|local| FluentControls.hosted_range_slider(
				local.signal(),
				{
					reference: "price-range",
					label: Signals.const("Price"),
					range: { min: 0, max: 100 },
					step: 5,
					bins: Signals.const([4, 20, 40, 12]),
					on_change: local.set_value(|_, v| v),
				},
			),
		),
	)
	lb_bytes = mount_wire_bytes(
		|| Signals.state(
			Selected("a"),
			|local| FluentControls.hosted_list_box(
				{
					label: Signals.const("Files"),
					selected: local.signal(),
					on_select: local.set_value(|_, v| v),
				},
				Signals.element("ui-choice", [Signals.attr("key", "a"), Signals.attr("label", "Alpha")], []),
			),
		),
	)
	cb_bytes = mount_wire_bytes(
		|| Signals.state(
			NoSelection,
			|local| FluentControls.hosted_combo_box(
				{
					label: Signals.const("Status"),
					selected: local.signal(),
					on_select: local.set_value(|_, v| v),
				},
				Signals.element("ui-choice", [Signals.attr("key", "open"), Signals.attr("label", "Open")], []),
			),
		),
	)
	bars = hosted_histogram_bars([1, 100, 0, 50], { low: 25, high: 75 }, FluentControls.normalize_range({ min: 0, max: 100 }, 1), Bool.True)
	wire_contains(sb_bytes, "@field.rest.fill")
		and wire_contains(sb_bytes, "edit-submit")
		and wire_contains(sb_bytes, "edit-clear")
		and wire_contains(sb_bytes, "@field.selection")
		and wire_contains(sb_bytes, "\u(E721)")
		and wire_contains(sb_bytes, "\u(E894)")
		and !wire_contains(sb_bytes, "roc-system-facts")
		and wire_contains(rs_bytes, "@slider.track")
		and wire_contains(rs_bytes, "@slider.fill")
		and wire_contains(rs_bytes, "@slider.thumb.fill")
		and wire_contains(rs_bytes, "@slider.thumb.inner")
		and wire_contains(rs_bytes, "@slider.disabled.track")
		and !wire_contains(rs_bytes, "roc-system-facts")
		and bars.len() == 4
		and (bars.get(0).map_ok(|b| (b.height_pct, b.fill_token)) == Ok(("8%", "@slider.disabled.track")))
		and (bars.get(1).map_ok(|b| (b.height_pct, b.fill_token)) == Ok(("100%", "@slider.fill")))
		and (bars.get(2).map_ok(|b| (b.height_pct, b.fill_token)) == Ok(("0%", "@slider.fill")))
		and (bars.get(3).map_ok(|b| (b.height_pct, b.fill_token)) == Ok(("50%", "@slider.disabled.track")))
		and wire_contains(lb_bytes, "list-box")
		and !wire_contains(lb_bytes, "choice-theme")
		and !wire_contains(lb_bytes, "choice-pill")
		and !wire_contains(lb_bytes, "roc-system-facts")
		and wire_contains(cb_bytes, "combo-box")
		and !wire_contains(cb_bytes, "choice-theme")
		and !wire_contains(cb_bytes, "choice-pill")
		and !wire_contains(cb_bytes, "roc-system-facts")
}

## Remaining zero-facts hosted controls (`hosted_text_field`, `hosted_text_area`, `hosted_icon`, `hosted_slider`, `hosted_radio_group`, `hosted_toolbar`, `hosted_link`, `hosted_expander_header`, `hosted_progress_bar`, `hosted_progress_ring`) emit `@token` attrs and 0 `roc-system-facts`.
expect {
	rest_bytes = mount_wire_bytes(
		|| Signals.state(
			{ text: "hello", open: Bool.True, choice: "a", level: 40.I32 },
			|local| {
				on_press = local.set_value(|s, _| s)
				on_input = local.set_value(|s, text| { ..s, text })
				on_toggle = local.set_value(|s, open| { ..s, open })
				on_choice = local.set_value(|s, choice| { ..s, choice })
				on_level = local.set_value(|s, level| { ..s, level })
				Primitive.static_box(
					{},
					[
						FluentControls.hosted_text_field(local.signal().map(|s| s.text), { label: Signals.const("Name"), on_input, feedback: Signals.const(Invalid("Required")) }),
						FluentControls.hosted_text_area(local.signal().map(|s| s.text), { label: Signals.const("Notes"), mode: Editable(on_input) }),
						FluentControls.hosted_icon({ glyph: Signals.const(Settings), tone: Signals.const(Accent) }),
						FluentControls.hosted_slider(local.signal().map(|s| s.level), { label: Signals.const("Volume"), on_change: on_level }),
						FluentControls.hosted_radio_group(
							{ label: Signals.const("Theme"), selected: local.signal().map(|s| s.choice), on_select: on_choice },
							[
								{ key: "a", label: Signals.const("Light"), enabled: Signals.const(Bool.True) },
								{ key: "b", label: Signals.const("Dark"), enabled: Signals.const(Bool.True) },
							],
						),
						FluentControls.hosted_toolbar(
							{ label: Signals.const("Actions") },
							[
								ToolbarCommand({ key: "add", title: Signals.const("Add"), on_press, enabled: Signals.const(Bool.True), icon: Signals.const(IconGlyph(Add)), tooltip: Signals.const("Add") }),
								ToolbarSeparator,
							],
						),
						FluentControls.hosted_link(Signals.const("Docs"), { on_press: on_press }),
						FluentControls.hosted_expander_header({ title: Signals.const("Advanced"), subtitle: Signals.const("Proxy"), expanded: local.signal().map(|s| s.open), on_toggle }),
						FluentControls.hosted_progress_bar(Signals.const(Determinate({ completed: 3, total: 4 })), { label: Signals.const("Upload") }),
						FluentControls.hosted_progress_ring(Signals.const(Indeterminate), { label: Signals.const("Sync") }),
					],
				)
			},
		),
	)
	wire_contains(rest_bytes, "@field.error.border")
		and wire_contains(rest_bytes, "@text.accent")
		and wire_contains(rest_bytes, "@slider.track")
		and wire_contains(rest_bytes, "@control.alt.secondary")
		and wire_contains(rest_bytes, "@card.default")
		and wire_contains(rest_bytes, "@progress.track")
		and wire_contains(rest_bytes, "@progress.fill")
		and wire_contains(rest_bytes, "@stroke.divider")
		and !wire_contains(rest_bytes, "roc-system-facts")
}

## Indeterminate `progress_bar` and `progress` emit the host-side `progress-sweep` attribute.
expect {
	hosted_bytes = mount_wire_bytes(
		|| FluentControls.hosted_progress_bar(Signals.const(Indeterminate), { label: Signals.const("Loading") }),
	)
	pure_bytes = mount_wire_bytes(
		|| FluentControls.progress(
			Signals.const(Indeterminate),
			{ label: Signals.const("Loading") },
			Signals.const(FluentTokens.default_light),
		),
	)
	wire_contains(hosted_bytes, "progress-sweep")
		and wire_contains(hosted_bytes, "indeterminate")
		and wire_contains(hosted_bytes, "@progress.fill")
		and wire_contains(pure_bytes, "progress-sweep")
		and wire_contains(pure_bytes, "indeterminate")
}

## Memoized `with_tokens` and `with_tokens_handler` compose cleanly for backwards-compatible callers.
expect {
	tok_bytes = mount_wire_bytes(
		|| Primitive.static_box(
			{},
			[
				FluentControls.with_tokens(|tokens, facts_attr| FluentControls.divider({ extra_attrs: [facts_attr] }, tokens)),
				FluentControls.with_tokens_handler(|tokens, on_facts| FluentControls.button(Signals.const("Ok"), { on_press: on_facts.from_payload_by(Signals.const({}), |_, _| ""), on_system_facts: Handle(on_facts) }, tokens)),
			],
		),
	)
	wire_contains(tok_bytes, "roc-system-facts")
}

## Horizontal `SizeSpec` maps cleanly onto outer control layouts (`Fixed` pins shrink to 0, `Natural` uses `Auto`, `Fill` uses `100%`).
expect {
	fixed = FluentControls.control_width_layout(Fixed(240))
	natural = FluentControls.control_width_layout(Natural)
	fill = FluentControls.control_width_layout(Fill)
	fixed.w == Px(240.0)
		and fixed.shrink == 0.0
		and natural.w == Auto
		and natural.shrink == 1.0
		and fill.w == Pct(100.0)
		and fill.shrink == 1.0
}

## `hosted_info_bar`, `hosted_text_field`, `hosted_text_area`, and `hosted_combo_box` emit
## imperative `a11y-announce` payloads with severity-appropriate politeness and kinds.
expect {
	crit_in = FluentControls.info_bar_announcement_input(Critical, "Sync failed", "Network unreachable")
	pos_in = FluentControls.info_bar_announcement_input(Positive, "Saved", "All rows synced")
	warn_in = FluentControls.info_bar_announcement_input(Warning, "Quota", "90% used")
	info_in = FluentControls.info_bar_announcement_input(Informational, "Tip", "")
	val_clear = FluentControls.validation_announcement_input("Email Address", Clear)
	val_err = FluentControls.validation_announcement_input("Email Address", Invalid("Enter a valid email."))

	crit_bar_bytes = mount_wire_bytes(
		|| FluentControls.hosted_info_bar({
			severity: Signals.const(Critical),
			title: Signals.const("Save failed"),
			message: Signals.const("Disk full"),
		}),
	)
	pos_bar_bytes = mount_wire_bytes(
		|| FluentControls.hosted_info_bar({
			severity: Signals.const(Positive),
			title: Signals.const("Export complete"),
			message: Signals.const("3 files written"),
		}),
	)
	field_err_bytes = mount_wire_bytes(
		|| Signals.state(
			"",
			|local| {
				on_input = local.set_value(|_, v| v)
				Primitive.static_box(
					{},
					[
						FluentControls.hosted_text_field(
							local.signal(),
							{ label: Signals.const("Due Date"), on_input, feedback: Signals.const(Invalid("Required")) },
						),
						FluentControls.hosted_text_area(
							local.signal(),
							{ label: Signals.const("Notes"), mode: Editable(on_input), feedback: Signals.const(Invalid("Too long")) },
						),
					],
				)
			},
		),
	)

	crit_in == FluentLayout.AnnouncementInput.{ text: "Sync failed: Network unreachable", politeness: Assertive, kind: ActionAborted, activity: "roc.infobar.error" }
		and pos_in == FluentLayout.AnnouncementInput.{ text: "Saved: All rows synced", politeness: Polite, kind: ActionCompleted, activity: "roc.infobar.success" }
		and warn_in == FluentLayout.AnnouncementInput.{ text: "Quota: 90% used", politeness: Polite, kind: Other, activity: "roc.infobar.warning" }
		and info_in == FluentLayout.AnnouncementInput.{ text: "Tip", politeness: Polite, kind: Other, activity: "roc.infobar.info" }
		and FluentControls.validation_activity_id("Due Date") == "roc.validation.due-date"
		and FluentControls.validation_activity_id("   ") == "roc.validation.field"
		and val_clear.text == ""
		and val_err == FluentLayout.AnnouncementInput.{ text: "Enter a valid email.", politeness: Assertive, kind: ActionAborted, activity: "roc.validation.email-address" }
		and wire_contains(crit_bar_bytes, "a11y-announce")
		and wire_contains(crit_bar_bytes, "1|assertive|action-aborted|roc.infobar.error|Save failed: Disk full")
		and wire_contains(crit_bar_bytes, "assertive")
		and wire_contains(pos_bar_bytes, "1|polite|action-completed|roc.infobar.success|Export complete: 3 files written")
		and wire_contains(field_err_bytes, "1|assertive|action-aborted|roc.validation.due-date|Required")
		and wire_contains(field_err_bytes, "1|assertive|action-aborted|roc.validation.notes|Too long")
		and !wire_contains(crit_bar_bytes, "roc-system-facts")
		and !wire_contains(field_err_bytes, "roc-system-facts")
}

## Unified 4-tone `Feedback` maps color tokens, borders, glyphs, UIA roles, and live announcements cleanly.
expect {
	all_fb : List(FluentControls.Feedback)
	all_fb = [Clear, Info("Tip"), Warning("Low disk"), Invalid("Required"), Success("Saved")]
	roles = all_fb.map(|fb| FluentControls.feedback_a11y_role(fb))
	lives = all_fb.map(|fb| FluentControls.feedback_a11y_live(fb))
	colors = all_fb.map(|fb| FluentControls.feedback_color_token(fb))
	has_flags = all_fb.map(|fb| FluentControls.has_feedback(fb))
	inv_flags = all_fb.map(|fb| FluentControls.is_feedback_invalid(fb))
	warn_ann = FluentControls.validation_announcement_input("Quota", Warning("90% full"))
	ok_ann = FluentControls.validation_announcement_input("Email", Success("Verified"))

	roles == [Status, Status, Status, Alert, Status]
		and lives == [Off, Polite, Polite, Assertive, Polite]
		and has_flags == [Bool.False, Bool.True, Bool.True, Bool.True, Bool.True]
		and inv_flags == [Bool.False, Bool.False, Bool.False, Bool.True, Bool.False]
		and colors.get(1) == Ok("@text.secondary")
		and colors.get(2) == Ok("@text.warning")
		and colors.get(3) == Ok("@text.critical")
		and colors.get(4) == Ok("@text.success")
		and warn_ann.politeness == Polite
		and ok_ann.kind == ActionCompleted
}

## Upgraded `hosted_text_field` (adornments, password reveal, counter) and `I64`/`F64` sliders
## (`build_tick_path`, `quantize_f64`, `on_change_committed`) mount and calculate cleanly.
expect {
	dom_i64 = FluentControls.normalize_range_i64({ min: 0, max: 10000000000 }, 1000000, AutoTenPercent)
	dom_f64 = FluentControls.normalize_range_f64({ min: 0.0, max: 1.0 }, 0.05, AutoTenPercent, 2)
	snapped_f64 = FluentControls.clamp_and_snap_f64(0.37, dom_f64)
	tick_svg = FluentControls.build_tick_path(0.0, 100.0, 25.0)
	bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				{
					secret: "hunter2",
					ri: FluentControls.RangeI64.{ low: 10, high: 80 },
					rf: FluentControls.RangeF64.{ low: 0.2, high: 0.8 },
					si: 42.I64,
					sf: 0.5.F64,
				},
				|local| Primitive.static_box(
					{ layout: { dir: Column, gap: 8.0 } },
					[
						FluentControls.hosted_text_field(
							local.signal().map(|s| s.secret),
							{
								label: Signals.const("API Secret"),
								input_mode: Password,
								password_reveal: ToggleReveal,
								leading: TextAffix("KEY"),
								max_length: MaxChars(32),
								show_counter: Bool.True,
								clearable: Bool.True,
								feedback: Signals.const(Info("Stored locally")),
								on_input: local.set_value(|s, secret| { ..s, secret }),
							},
						),
						FluentControls.hosted_range_slider(
							local.signal().map(|s| s.ri),
							{
								label: Signals.const("Budget"),
								range: { min: 0, max: 100 },
								step: 5,
								ticks: BottomRight,
								tick_frequency: 25,
								show_value_tooltip: Bool.True,
								on_change: local.set_value(|s, ri| { ..s, ri }),
								on_change_committed: Handle(local.set_value(|s, ri| { ..s, ri })),
							},
						),
						FluentControls.hosted_range_slider_f64(
							local.signal().map(|s| s.rf),
							{
								label: Signals.const("Threshold"),
								range: { min: 0.0, max: 1.0 },
								step: 0.05,
								precision: 2,
								ticks: TopLeft,
								tick_frequency: 0.25,
								show_value_tooltip: Bool.True,
								on_change: local.set_value(|s, rf| { ..s, rf }),
								on_change_committed: Handle(local.set_value(|s, rf| { ..s, rf })),
							},
						),
						FluentControls.hosted_slider_i64(
							local.signal().map(|s| s.si),
							{
								label: Signals.const("Retries"),
								range: { min: 0, max: 100 },
								step: 1,
								on_change: local.set_value(|s, si| { ..s, si }),
							},
						),
						FluentControls.hosted_slider_f64(
							local.signal().map(|s| s.sf),
							{
								label: Signals.const("Opacity"),
								range: { min: 0.0, max: 1.0 },
								step: 0.05,
								on_change: local.set_value(|s, sf| { ..s, sf }),
							},
						),
					],
				),
			),
		),
	)

	dom_i64.max == 10000000000
		and snapped_f64 == 0.35
		and FluentControls.format_fixed_f64(snapped_f64, 2) == "0.35"
		and tick_svg.contains("M ")
		and bytes > 0
}

## Hosted Checkbox (wrapping inside flex row), ToggleSwitch, RadioGroup, and closable Document Tabs emit symmetric horizontal padding and guarded close-button key handling.
expect {
	chk_bytes = mount_wire_bytes(
		|| Signals.state(
			Bool.False,
			|local| FluentControls.hosted_checkbox(
				Signals.const("A long checkbox label that wraps cleanly inside a narrow flex row"),
				{
					checked: local.signal(),
					on_change: local.set_value(|_, checked| checked),
				},
			),
		),
	)
	tog_bytes = mount_wire_bytes(
		|| Signals.state(
			Bool.True,
			|local| FluentControls.hosted_toggle_switch(
				Signals.const("Enable sync"),
				{
					checked: local.signal(),
					on_change: local.set_value(|_, on| on),
				},
			),
		),
	)
	rad_bytes = mount_wire_bytes(
		|| Signals.state(
			"a",
			|local| FluentControls.hosted_radio_group(
				{
					label: Signals.const("Mode"),
					selected: local.signal(),
					on_select: local.set_value(|_, choice| choice),
				},
				[
					{ key: "a", label: Signals.const("Alpha"), enabled: Signals.const(Bool.True) },
					{ key: "b", label: Signals.const("Beta"), enabled: Signals.const(Bool.True) },
				],
			),
		),
	)
	tabs_bytes = mount_wire_bytes(
		|| Signals.state(
			"doc1",
			|local| FluentControls.hosted_tabs_strip(
				{
					label: Signals.const("Documents"),
					selected: local.signal(),
					on_select: local.set_value(|_, tab| tab),
					style: Document,
				},
				[
					{
						key: "doc1",
						label: Signals.const("First.roc"),
						closable: Bool.True,
						on_close: OnClose(local.set_value(|s, _| s)),
					},
					{
						key: "doc2",
						label: Signals.const("Second.roc"),
						closable: Bool.True,
						on_close: OnClose(local.set_value(|s, _| s)),
					},
				],
			),
		),
	)
	wire_contains(chk_bytes, "0,6,0,6")
		and wire_contains(chk_bytes, "layout-min-w")
		and wire_contains(tog_bytes, "0,6,0,6")
		and wire_contains(rad_bytes, "0,6,0,6")
		and wire_contains(tabs_bytes, "tab-close")
		and wire_contains(tabs_bytes, "key-down")
}
