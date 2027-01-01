## Single source of truth for Windows mechanical UI controls and `SignalsUi`/`TeaUi` parity.
UiCatalog := [].{

	AllowEntry : { name : Str, reason : Str }

	ParsedDecls : { values : List(Str), types : List(Str) }

	ParityReport : {
		shared_values : U64,
		shared_types : U64,
		signals_only_values : List(Str),
		signals_only_types : List(Str),
		tea_only_values : List(Str),
		tea_only_types : List(Str),
		missing_values : List(Str),
		missing_types : List(Str),
		stale_allowlist_values : List(Str),
		stale_allowlist_types : List(Str),
	}

	FieldKind : [
		BoolSig({ default : Bool }),
		StrSig({ default : Str }),
		I32Sig({ default : I32 }),
		ProgressSig,
		CheckStateSig,
		FeedbackSig,
		SemanticToneSig({ default : Str }),
		InfoBarSeveritySig,
		CommandIconSig,
		TapHandler,
		ClickHandler,
		BoolHandler,
		StrHandler,
		I32Handler,
		CopyResultHandler,
		StaticField({ type : Str, default : Str }),
	]

	FieldSpec : { name : Str, kind : FieldKind }

	ControlSpec : {
		name : Str,
		props_name : Str,
		doc : Str,
		primary : [NoPrimary, PrimarySig({ name : Str, sig_type : Str, tea_type : Str, attr_kind : [TextChild, SpecLabel, EditValue, ProgressAttr, CheckStateAttr] })],
		child : [NoChild, OneChild],
		wire_tag : Str,
		spec_kind : Str,
		overlay_kind : Str,
		extra_attrs : List((Str, Str)),
		a11y_role : Str,
		fields : List(FieldSpec),
	}

	begin_marker : Str
	begin_marker = "\t# --- BEGIN GENERATED CONTROLS ---"

	end_marker : Str
	end_marker = "\t# --- END GENERATED CONTROLS ---"

	signals_only_values : List(AllowEntry)
	signals_only_values = [
		{ name: "announce", reason: "Signals-only imperative UIA announcement anchor driven by Signal(ctx, AnnouncementEvent)." },
		{ name: "const", reason: "Signals helper re-exported for building constant UI props." },
		{ name: "options_s", reason: "Reactive signal-driven picker options helper; TeaUi uses plain `options`." },
		{ name: "rows_by", reason: "Signals.table_view reactive row helper; TEA renders keyed lists directly." },
	]

	signals_only_types : List(AllowEntry)
	signals_only_types = [
		{ name: "Elem", reason: "Signals UI node type (Signals.Elem(ctx)); TeaUi uses View(msg)." },
		{ name: "Handler", reason: "Signals unit handler type (Signals.Handler(ctx))." },
		{ name: "HandlerOf", reason: "Signals typed handler type (Signals.HandlerOf(ctx, a))." },
		{ name: "Signal", reason: "Signals reactive cell/derived value type (Signals.Signal(ctx, a))." },
		{ name: "TooltipVisibility", reason: "Signals-specific controlled signal visibility for tooltip; TeaUi uses Bool/Automatic." },
	]

	tea_only_values : List(AllowEntry)
	tea_only_values = [
		{ name: "fragment", reason: "TEA view splicing helper; SignalsUi uses Signals.fragment." },
		{ name: "keyed", reason: "TEA sibling diff key helper; SignalsUi uses Signals.keyed." },
		{ name: "lazy", reason: "TEA subtree memoization helper; SignalsUi uses Signals.lazy." },
		{ name: "map_view", reason: "TEA view message adapter; SignalsUi uses Signals.map_view." },
	]

	tea_only_types : List(AllowEntry)
	tea_only_types = [
		{ name: "View", reason: "TEA view type (Tea.View(msg)); SignalsUi uses Elem(ctx)." },
	]

	## Check `SignalsUi` vs `TeaUi` declaration parity from their module source strings.
	check_parity : Str, Str -> Try(ParityReport, [MissingModule(Str)])
	check_parity = |signals_source, tea_source| {
		signals_decls = parse_declarations("SignalsUi", signals_source)?
		tea_decls = parse_declarations("TeaUi", tea_source)?
		Ok(compare_decls(signals_decls, tea_decls, signals_only_values, signals_only_types))
	}

	## Verify that the `# --- BEGIN GENERATED CONTROLS ---` .. `# --- END GENERATED CONTROLS ---`
	## section in `source` matches `expected` verbatim.
	check_generated : Str, Str, Str -> Try({}, Str)
	check_generated = |module_name, source, expected| {
		lines = normalize_newlines(source).split_on("\n")
		begin_idx = find_line_idx(lines, |l| l == begin_marker) ? |_| "missing `${begin_marker}` in ${module_name}"
		end_idx = find_line_idx(lines, |l| l == end_marker) ? |_| "missing `${end_marker}` in ${module_name}"
		if end_idx <= begin_idx {
			return Err("invalid generated markers order in ${module_name}")
		}
		actual = lines.sublist({ start: begin_idx + 1, len: end_idx - begin_idx - 1 })
			|> Str.join_with("\n")
		trimmed_actual = actual.trim()
		trimmed_expected = normalize_newlines(expected).trim()
		if trimmed_actual == trimmed_expected {
			Ok({})
		} else {
			Err("generated controls in ${module_name} do not match `scripts/src/UiCatalog.roc`; re-run `--emit-${if (module_name == "TeaUi") "tea" else "signals"}`")
		}
	}

	## Parse top-level type (`Name ... :`) and value (`name :`) declarations inside `<ModuleName> := [].{ ... }`.
	parse_declarations : Str, Str -> Try(ParsedDecls, [MissingModule(Str)])
	parse_declarations = |module_name, source| {
		lines = normalize_newlines(source).split_on("\n")
		header = "${module_name} := ["
		start_idx = find_line_idx(lines, |line| line.starts_with(header)) ? |_| MissingModule(module_name)
		var $values = []
		var $types = []
		var $depth = 1.I64
		var $idx = start_idx + 1
		while $idx < lines.len() and $depth > 0 {
			line = lines.get($idx) ?? ""
			if $depth == 1 {
				match parse_decl_line(line) {
					Ok(ValueDecl(name)) => {
						if !$values.contains(name) {
							$values = $values.append(name)
						}
					}
					Ok(TypeDecl(name)) => {
						if !$types.contains(name) {
							$types = $types.append(name)
						}
					}
					Err(NotADecl) => {}
				}
			}
			$depth = $depth + brace_delta(line)
			$idx = $idx + 1
		}
		Ok({ values: $values, types: $types })
	}

	## Compare parsed `SignalsUi` and `TeaUi` declarations against allowlists.
	compare_decls : ParsedDecls, ParsedDecls, List(AllowEntry), List(AllowEntry) -> ParityReport
	compare_decls = |sig, tea, allow_vals, allow_types| {
		allow_val_names = allow_vals.map(|e| e.name)
		allow_type_names = allow_types.map(|e| e.name)
		shared_values = sig.values.keep_if(|n| tea.values.contains(n)).len()
		shared_types = sig.types.keep_if(|n| tea.types.contains(n)).len()
		signals_only_vals_found = sig.values.keep_if(|n| !tea.values.contains(n))
		signals_only_types_found = sig.types.keep_if(|n| !tea.types.contains(n))
		tea_only_vals_found = tea.values.keep_if(|n| !sig.values.contains(n))
		tea_only_types_found = tea.types.keep_if(|n| !sig.types.contains(n))
		missing_values = signals_only_vals_found.keep_if(|n| !allow_val_names.contains(n))
		missing_types = signals_only_types_found.keep_if(|n| !allow_type_names.contains(n))
		stale_allowlist_values = allow_val_names.keep_if(|n| !signals_only_vals_found.contains(n))
		stale_allowlist_types = allow_type_names.keep_if(|n| !signals_only_types_found.contains(n))
		{
			shared_values,
			shared_types,
			signals_only_values: signals_only_vals_found,
			signals_only_types: signals_only_types_found,
			tea_only_values: tea_only_vals_found,
			tea_only_types: tea_only_types_found,
			missing_values,
			missing_types,
			stale_allowlist_values,
			stale_allowlist_types,
		}
	}

	is_ok : ParityReport -> Bool
	is_ok = |report|
		report.missing_values.is_empty()
			and report.missing_types.is_empty()
			and report.stale_allowlist_values.is_empty()
			and report.stale_allowlist_types.is_empty()

	format_report : ParityReport -> Str
	format_report = |r|
		Str.join_with(
			[
				"Shared values: ${r.shared_values.to_str()}, Shared types: ${r.shared_types.to_str()}",
				"Missing values in TeaUi: ${Str.join_with(r.missing_values, ", ")}",
				"Missing types in TeaUi: ${Str.join_with(r.missing_types, ", ")}",
				"Stale allowlist values: ${Str.join_with(r.stale_allowlist_values, ", ")}",
				"Stale allowlist types: ${Str.join_with(r.stale_allowlist_types, ", ")}",
			],
			"\n",
		)

	## Mechanical single-surface Windows Fluent 2 controls matching `HEAD:platform/Ui.roc` props & SceneHost wire format.
	catalog : List(ControlSpec)
	catalog = [
		{
			name: "button",
			props_name: "ButtonProps",
			doc: "A Fluent 2 push button whose label, enter action, and emphasis follow Windows tokens.",
			primary: PrimarySig({ name: "title", sig_type: "Str", tea_type: "Str", attr_kind: TextChild }),
			child: NoChild,
			wire_tag: "prim-box",
			spec_kind: "button",
			overlay_kind: "",
			extra_attrs: [
				("layout-pad", "@space.pad-y,@space.pad-x,@space.pad-y,@space.pad-x"),
				("radius", "4"),
				("border-color", "@stroke.control.default"),
				("focus-border", "@stroke.focus.outer"),
				("focusable", "true"),
			],
			a11y_role: "button",
			fields: [
				{ name: "on_press", kind: ClickHandler },
				{ name: "enabled", kind: BoolSig({ default: Bool.True }) },
				{ name: "enter_action", kind: StaticField({ type: "[Standard, WindowDefault]", default: "Standard" }) },
				{ name: "icon", kind: CommandIconSig },
				{ name: "emphasis", kind: StaticField({ type: "ButtonEmphasis", default: "Standard" }) },
				{ name: "tooltip", kind: StrSig({ default: "\"\"" }) },
			],
		},
		{
			name: "link",
			props_name: "LinkProps",
			doc: "A keyboard-focusable accessible Fluent 2 hyperlink button.",
			primary: PrimarySig({ name: "label", sig_type: "Str", tea_type: "Str", attr_kind: TextChild }),
			child: NoChild,
			wire_tag: "prim-box",
			spec_kind: "link",
			overlay_kind: "",
			extra_attrs: [
				("color", "@text.accent"),
				("hover-fill", "@subtle.secondary"),
				("pressed-fill", "@subtle.tertiary"),
				("focus-border", "@stroke.focus.outer"),
				("focusable", "true"),
			],
			a11y_role: "link",
			fields: [
				{ name: "on_press", kind: ClickHandler },
				{ name: "enabled", kind: BoolSig({ default: Bool.True }) },
				{ name: "tooltip", kind: StrSig({ default: "\"\"" }) },
			],
		},
		{
			name: "badge",
			props_name: "BadgeProps",
			doc: "A compact rounded pill badge with semantic coloring.",
			primary: PrimarySig({ name: "label", sig_type: "Str", tea_type: "Str", attr_kind: TextChild }),
			child: NoChild,
			wire_tag: "prim-box",
			spec_kind: "badge",
			overlay_kind: "",
			extra_attrs: [("layout-pad", "2,7,2,7"), ("radius", "999")],
			a11y_role: "status",
			fields: [
				{ name: "tone", kind: SemanticToneSig({ default: "Accent" }) },
			],
		},
		{
			name: "copy_button",
			props_name: "CopyButtonProps",
			doc: "A native button that writes plain UTF-8 text to the clipboard (`Grants.clipboard`).",
			primary: PrimarySig({ name: "title", sig_type: "Str", tea_type: "Str", attr_kind: TextChild }),
			child: NoChild,
			wire_tag: "prim-box",
			spec_kind: "button",
			overlay_kind: "",
			extra_attrs: [
				("layout-pad", "@space.pad-y,@space.pad-x,@space.pad-y,@space.pad-x"),
				("radius", "4"),
				("border-color", "@stroke.control.default"),
				("focus-border", "@stroke.focus.outer"),
				("focusable", "true"),
			],
			a11y_role: "button",
			fields: [
				{ name: "text", kind: StrSig({ default: "\"\"" }) },
				{ name: "on_result", kind: CopyResultHandler },
				{ name: "shortcut", kind: StaticField({ type: "[NoShortcut, CtrlShiftC]", default: "NoShortcut" }) },
				{ name: "enabled", kind: BoolSig({ default: Bool.True }) },
				{ name: "icon", kind: CommandIconSig },
				{ name: "emphasis", kind: StaticField({ type: "ButtonEmphasis", default: "Standard" }) },
				{ name: "tooltip", kind: StrSig({ default: "\"\"" }) },
			],
		},
		{
			name: "copy_html_button",
			props_name: "CopyHtmlButtonProps",
			doc: "A native button that writes HTML and fallback plain text (`Grants.clipboard`).",
			primary: PrimarySig({ name: "title", sig_type: "Str", tea_type: "Str", attr_kind: TextChild }),
			child: NoChild,
			wire_tag: "prim-box",
			spec_kind: "button",
			overlay_kind: "",
			extra_attrs: [
				("layout-pad", "@space.pad-y,@space.pad-x,@space.pad-y,@space.pad-x"),
				("radius", "4"),
				("border-color", "@stroke.control.default"),
				("focus-border", "@stroke.focus.outer"),
				("focusable", "true"),
			],
			a11y_role: "button",
			fields: [
				{ name: "html", kind: StrSig({ default: "\"\"" }) },
				{ name: "text", kind: StrSig({ default: "\"\"" }) },
				{ name: "on_result", kind: CopyResultHandler },
				{ name: "enabled", kind: BoolSig({ default: Bool.True }) },
				{ name: "icon", kind: CommandIconSig },
				{ name: "emphasis", kind: StaticField({ type: "ButtonEmphasis", default: "Standard" }) },
				{ name: "tooltip", kind: StrSig({ default: "\"\"" }) },
			],
		},
	]

	emit_signals : List(ControlSpec) -> Str
	emit_signals = |controls| Str.join_with(controls.map(emit_signals_control), "\n\n")

	emit_tea : List(ControlSpec) -> Str
	emit_tea = |controls| Str.join_with(controls.map(emit_tea_control), "\n\n")
}

emit_signals_control : UiCatalog.ControlSpec -> Str
emit_signals_control = |spec| {
	props_type = emit_signals_props(spec)
	sig_type = emit_signals_sig(spec)
	body = emit_signals_body(spec)
	"${props_type}\n\n\t## ${spec.doc}\n\t${spec.name} : ${sig_type}\n\t${spec.name} = ${body}"
}

emit_tea_control : UiCatalog.ControlSpec -> Str
emit_tea_control = |spec| {
	props_type = emit_tea_props(spec)
	sig_type = emit_tea_sig(spec)
	body = emit_tea_body(spec)
	"${props_type}\n\n\t## ${spec.doc}\n\t${spec.name} : ${sig_type}\n\t${spec.name} = ${body}"
}

emit_signals_props : UiCatalog.ControlSpec -> Str
emit_signals_props = |spec| {
	has_ctx = spec.fields.any(|f| field_uses_ctx(f.kind))
	header = if (has_ctx) "${spec.props_name}(ctx) := {" else "${spec.props_name} := {"
	lines = spec.fields.map(|f| "\t\t${f.name} : ${signals_field_decl(f.kind)},")
	"\t## Configuration options for `${spec.name}`.\n\t${header}\n${Str.join_with(lines, "\n")}\n\t}"
}

emit_tea_props : UiCatalog.ControlSpec -> Str
emit_tea_props = |spec| {
	has_msg = spec.fields.any(|f| field_uses_msg(f.kind))
	header = if (has_msg) "${spec.props_name}(msg) := {" else "${spec.props_name} := {"
	lines = spec.fields.map(|f| "\t\t${f.name} : ${tea_field_decl(f.kind)},")
	"\t## Configuration options for `${spec.name}`.\n\t${header}\n${Str.join_with(lines, "\n")}\n\t}"
}

field_uses_ctx : UiCatalog.FieldKind -> Bool
field_uses_ctx = |k| match k {
	StaticField(_) => Bool.False
	_ => Bool.True
}

field_uses_msg : UiCatalog.FieldKind -> Bool
field_uses_msg = |k| match k {
	TapHandler
	| ClickHandler
	| BoolHandler
	| StrHandler
	| I32Handler
	| CopyResultHandler => Bool.True
	_ => Bool.False
}

signals_field_decl : UiCatalog.FieldKind -> Str
signals_field_decl = |k| match k {
	BoolSig({ default }) => "Signal(ctx, Bool) ?? Signals.const(${if (default) "Bool.True" else "Bool.False"})"
	StrSig({ default }) => "Signal(ctx, Str) ?? Signals.const(${default})"
	I32Sig({ default }) => "Signal(ctx, I32) ?? Signals.const(${default.to_str()})"
	ProgressSig => "Signal(ctx, Progress) ?? Signals.const(Idle)"
	CheckStateSig => "Signal(ctx, CheckState) ?? Signals.const(Unchecked)"
	FeedbackSig => "Signal(ctx, Feedback) ?? Signals.const(Clear)"
	SemanticToneSig({ default }) => "Signal(ctx, SemanticTone) ?? Signals.const(${default})"
	InfoBarSeveritySig => "Signal(ctx, InfoBarSeverity) ?? Signals.const(Informational)"
	CommandIconSig => "Signal(ctx, CommandIcon) ?? Signals.const(NoIcon)"
	TapHandler => "[Ignored, Handled(Handler(ctx))] ?? Ignored"
	ClickHandler => "[Ignored, Handled(HandlerOf(ctx, Signals.Click))] ?? Ignored"
	BoolHandler => "[Ignored, Handled(HandlerOf(ctx, Bool))] ?? Ignored"
	StrHandler => "[Ignored, Handled(HandlerOf(ctx, Str))] ?? Ignored"
	I32Handler => "[Ignored, Handled(HandlerOf(ctx, I32))] ?? Ignored"
	CopyResultHandler => "[Ignored, Handled(HandlerOf(ctx, CopyResult))] ?? Ignored"
	StaticField({ type, default }) => "${type} ?? ${default}"
}

tea_field_decl : UiCatalog.FieldKind -> Str
tea_field_decl = |k| match k {
	BoolSig({ default }) => "Bool ?? ${if (default) "Bool.True" else "Bool.False"}"
	StrSig({ default }) => "Str ?? ${default}"
	I32Sig({ default }) => "I32 ?? ${default.to_str()}"
	ProgressSig => "Progress ?? Idle"
	CheckStateSig => "CheckState ?? Unchecked"
	FeedbackSig => "Feedback ?? Clear"
	SemanticToneSig({ default }) => "SemanticTone ?? ${default}"
	InfoBarSeveritySig => "InfoBarSeverity ?? Informational"
	CommandIconSig => "CommandIcon ?? NoIcon"
	TapHandler => "[Ignored, Handled(msg)] ?? Ignored"
	ClickHandler => "[Ignored, Handled(Look.Click -> msg)] ?? Ignored"
	BoolHandler => "[Ignored, Handled(Bool -> msg)] ?? Ignored"
	StrHandler => "[Ignored, Handled(Str -> msg)] ?? Ignored"
	I32Handler => "[Ignored, Handled(I32 -> msg)] ?? Ignored"
	CopyResultHandler => "[Ignored, Handled(CopyResult -> msg)] ?? Ignored"
	StaticField({ type, default }) => "${type} ?? ${default}"
}

emit_signals_sig : UiCatalog.ControlSpec -> Str
emit_signals_sig = |spec| {
	has_ctx = spec.fields.any(|f| field_uses_ctx(f.kind))
	props_ref = if (has_ctx) "${spec.props_name}(ctx)" else spec.props_name
	match (spec.primary, spec.child) {
		(NoPrimary, NoChild) => "${props_ref} -> Elem(ctx)"
		(NoPrimary, OneChild) => "${props_ref}, Elem(ctx) -> Elem(ctx)"
		(PrimarySig({ sig_type, .. }), NoChild) => "Signal(ctx, ${sig_type}), ${props_ref} -> Elem(ctx)"
		(PrimarySig({ sig_type, .. }), OneChild) => "Signal(ctx, ${sig_type}), ${props_ref}, Elem(ctx) -> Elem(ctx)"
	}
}

emit_tea_sig : UiCatalog.ControlSpec -> Str
emit_tea_sig = |spec| {
	has_msg = spec.fields.any(|f| field_uses_msg(f.kind))
	props_ref = if (has_msg) "${spec.props_name}(msg)" else spec.props_name
	match (spec.primary, spec.child) {
		(NoPrimary, NoChild) => "${props_ref} -> View(msg)"
		(NoPrimary, OneChild) => "${props_ref}, View(msg) -> View(msg)"
		(PrimarySig({ tea_type, .. }), NoChild) => "${tea_type}, ${props_ref} -> View(msg)"
		(PrimarySig({ tea_type, .. }), OneChild) => "${tea_type}, ${props_ref}, View(msg) -> View(msg)"
	}
}

emit_signals_body : UiCatalog.ControlSpec -> Str
emit_signals_body = |spec| {
	args = match (spec.primary, spec.child) {
		(NoPrimary, NoChild) => "|props|"
		(NoPrimary, OneChild) => "|props, content|"
		(PrimarySig({ name, .. }), NoChild) => "|${name}, props|"
		(PrimarySig({ name, .. }), OneChild) => "|${name}, props, content|"
	}
	var $attr_exprs = []
	if !spec.spec_kind.is_empty() {
		$attr_exprs = $attr_exprs.append("Signals.attr(\"spec-kind\", \"${spec.spec_kind}\")")
	}
	if !spec.overlay_kind.is_empty() {
		$attr_exprs = $attr_exprs.append("Signals.attr(\"overlay-kind\", \"${spec.overlay_kind}\")")
	}
	if !spec.a11y_role.is_empty() {
		$attr_exprs = $attr_exprs.append("Signals.attr(\"a11y-role\", \"${spec.a11y_role}\")")
	}
	for (k, v) in spec.extra_attrs {
		$attr_exprs = $attr_exprs.append("Signals.attr(\"${k}\", \"${v}\")")
	}
	var $kids_expr = if (spec.child == OneChild) "[content]" else "[]"
	match spec.primary {
		NoPrimary => {}
		PrimarySig({ name, attr_kind, .. }) => match attr_kind {
			TextChild => {
				$attr_exprs = $attr_exprs.append("Signals.attr_s(\"spec-label\", ${name})")
				$attr_exprs = $attr_exprs.append("Signals.attr_s(\"a11y-name\", ${name})")
				$kids_expr = "[Signals.element(\"prim-text\", [], [Signals.text_s(${name})])]"
			}
			SpecLabel => {
				$attr_exprs = $attr_exprs.append("Signals.attr_s(\"spec-label\", ${name}.map(|v| v.to_str()))")
			}
			EditValue => {
				$attr_exprs = $attr_exprs.append("Signals.attr_s(\"edit-value\", ${name})")
			}
			ProgressAttr => {
				$attr_exprs = $attr_exprs.append("Signals.attr_s(\"spec-progress\", ${name}.map(Look.win_progress_word))")
			}
			CheckStateAttr => {
				$attr_exprs = $attr_exprs.append("Signals.attr_s(\"spec-selected\", ${name}.map(UiWords.check_state_word))")
			}
		}
	}
	for field in spec.fields {
		for expr in signals_field_attr(spec.name, field) {
			$attr_exprs = $attr_exprs.append(expr)
		}
	}
	joined_attrs = Str.join_with($attr_exprs, ",\n\t\t\t")
	"\t${args} Signals.element(\n\t\t\"${spec.wire_tag}\",\n\t\t[\n\t\t\t${joined_attrs},\n\t\t],\n\t\t${$kids_expr},\n\t)"
}

signals_field_attr : Str, UiCatalog.FieldSpec -> List(Str)
signals_field_attr = |ctrl, { name, kind }| match kind {
	BoolSig(_) => {
		attr_name = match name {
			"checked" | "on" => "spec-selected"
			"enabled" => if (ctrl == "search_box") "edit-enabled" else "enabled"
			"expanded" => "a11y-expanded"
			_ => name
		}
		["Signals.attr_s(\"${attr_name}\", props.${name}.map(Look.bool_word))"]
	}
	StrSig(_) => {
		attr_name = match name {
			"text" => if (ctrl == "copy_button") "host-copy" else if (ctrl == "copy_html_button") "host-copy-html-text" else "spec-text"
			"html" => "host-copy-html"
			"title" => "spec-label"
			"label" => "a11y-name"
			"tooltip" => "tooltip"
			_ => name
		}
		["Signals.attr_s(\"${attr_name}\", props.${name})"]
	}
	I32Sig(_) => ["Signals.attr_s(\"${name}\", props.${name}.map(|v| v.to_str()))"]
	ProgressSig => ["Signals.attr_s(\"spec-progress\", props.${name}.map(Look.win_progress_word))"]
	CheckStateSig => ["Signals.attr_s(\"spec-selected\", props.${name}.map(UiWords.check_state_word))"]
	SemanticToneSig(_) => ["Signals.attr_s(\"tone\", props.${name}.map(Look.semantic_tone_word))"]
	InfoBarSeveritySig => ["Signals.attr_s(\"severity\", props.${name}.map(Look.info_bar_severity_word))"]
	CommandIconSig => ["Signals.attr_s(\"icon\", props.${name}.map(Look.command_icon_word))"]
	FeedbackSig | TapHandler | ClickHandler | BoolHandler | StrHandler | I32Handler | CopyResultHandler => []
	StaticField(_) => match name {
		"emphasis" => ["Signals.attr(\"emphasis\", Look.button_emphasis_word(props.emphasis))"]
		"enter_action" => ["Signals.attr(\"window-default\", if (props.enter_action == WindowDefault) \"true\" else \"false\")"]
		"label_visibility" => ["Signals.attr(\"label-visibility\", label_visibility_word(props.label_visibility))"]
		"height" | "size" | "step" => ["Signals.attr(\"${name}\", props.${name}.to_str())"]
		"range" => ["Signals.attr(\"min\", props.range.min.to_str())", "Signals.attr(\"max\", props.range.max.to_str())"]
		"shortcut" => ["Signals.attr(\"shortcut\", if (props.shortcut == CtrlShiftC) \"ctrl-shift-c\" else \"\")"]
		"placeholder" | "reference" => ["Signals.attr(\"${name}\", props.${name})"]
		_ => []
	}
}

emit_tea_body : UiCatalog.ControlSpec -> Str
emit_tea_body = |spec| match spec.name {
	"button" => "|title, props| tea_button_view(title, Press(props.on_press), props.enabled, props.enter_action, props.icon, props.emphasis, props.tooltip, \"button\", [])"
	"copy_button" => "|title, props| tea_button_view(\n\t\ttitle,\n\t\tHostCopy({ text: props.text, on_result: props.on_result }),\n\t\tprops.enabled,\n\t\tStandard,\n\t\tprops.icon,\n\t\tprops.emphasis,\n\t\tprops.tooltip,\n\t\t\"button\",\n\t\tif (props.shortcut == CtrlShiftC) [attr(\"host-copy-shortcut\", \"ctrl-shift-c\")] else [],\n\t)"
	"copy_html_button" => "|title, props| tea_button_view(\n\t\ttitle,\n\t\tHostCopyHtml({ html: props.html, text: props.text, on_result: props.on_result }),\n\t\tprops.enabled,\n\t\tStandard,\n\t\tprops.icon,\n\t\tprops.emphasis,\n\t\tprops.tooltip,\n\t\t\"button\",\n\t\t[],\n\t)"
	"link" => "|label, props| tea_link_view(label, props.on_press, props.enabled, props.tooltip)"
	"badge" => "|label, props| tea_badge_view(label, props.tone)"
	_ => emit_tea_generic_body(spec)
}

emit_tea_generic_body : UiCatalog.ControlSpec -> Str
emit_tea_generic_body = |spec| {
	args = when_args(spec)
	var $attr_exprs = []
	if !spec.spec_kind.is_empty() {
		$attr_exprs = $attr_exprs.append("attr(\"spec-kind\", \"${spec.spec_kind}\")")
	}
	if !spec.overlay_kind.is_empty() {
		$attr_exprs = $attr_exprs.append("attr(\"overlay-kind\", \"${spec.overlay_kind}\")")
	}
	if !spec.a11y_role.is_empty() {
		$attr_exprs = $attr_exprs.append("attr(\"a11y-role\", \"${spec.a11y_role}\")")
	}
	for (k, v) in spec.extra_attrs {
		$attr_exprs = $attr_exprs.append("attr(\"${k}\", \"${v}\")")
	}
	if spec.name == "button" or spec.name == "copy_button" or spec.name == "copy_html_button" {
		$attr_exprs = $attr_exprs.append("attr(\"fill\", button_fill_token(props.emphasis))")
		$attr_exprs = $attr_exprs.append("attr(\"hover-fill\", button_hover_token(props.emphasis))")
		$attr_exprs = $attr_exprs.append("attr(\"pressed-fill\", button_pressed_token(props.emphasis))")
	}
	var $kids_expr = if (spec.child == OneChild) "[content]" else "[]"
	match spec.primary {
		NoPrimary => {}
		PrimarySig({ name, attr_kind, .. }) => match attr_kind {
			TextChild => {
				$attr_exprs = $attr_exprs.append("attr(\"spec-label\", ${name})")
				$attr_exprs = $attr_exprs.append("attr(\"a11y-name\", ${name})")
				$kids_expr = "[TeaRuntime.elem({ tag: \"prim-text\", key: NoKey, attrs: [], props: [], listeners: [], focus_name: Unnamed, children: [TeaRuntime.text(${name})] })]"
			}
			SpecLabel => {
				$attr_exprs = $attr_exprs.append("attr(\"spec-label\", ${name}.to_str())")
				$attr_exprs = $attr_exprs.append("attr(\"a11y-value-now\", ${name}.to_str())")
			}
			EditValue => {
				$attr_exprs = $attr_exprs.append("attr(\"edit-value\", ${name})")
			}
			ProgressAttr => {
				$attr_exprs = $attr_exprs.append("attr(\"spec-progress\", Look.win_progress_word(${name}))")
			}
			CheckStateAttr => {
				$attr_exprs = $attr_exprs.append("attr(\"spec-selected\", UiWords.check_state_word(${name}))")
			}
		}
	}
	var $listener_exprs = []
	for field in spec.fields {
		for expr in tea_field_attr(spec.name, field) {
			$attr_exprs = $attr_exprs.append(expr)
		}
		for l_expr in tea_field_listener(spec.name, field) {
			$listener_exprs = $listener_exprs.append(l_expr)
		}
	}
	joined_attrs = Str.join_with($attr_exprs, ",\n\t\t\t")
	joined_listeners = Str.join_with($listener_exprs, "\n\t\t\t|> ")
	listeners_block = if ($listener_exprs.is_empty()) "[]" else "[]\n\t\t\t|> ${joined_listeners}"
	"${args} TeaRuntime.elem({\n\t\ttag: \"${spec.wire_tag}\",\n\t\tkey: NoKey,\n\t\tattrs: [\n\t\t\t${joined_attrs},\n\t\t],\n\t\tprops: [],\n\t\tlisteners: ${listeners_block},\n\t\tfocus_name: Unnamed,\n\t\tchildren: ${$kids_expr},\n\t})"
}

when_args : UiCatalog.ControlSpec -> Str
when_args = |spec| match (spec.primary, spec.child) {
	(NoPrimary, NoChild) => "|props|"
	(NoPrimary, OneChild) => "|props, content|"
	(PrimarySig({ name, .. }), NoChild) => "|${name}, props|"
	(PrimarySig({ name, .. }), OneChild) => "|${name}, props, content|"
}

tea_field_attr : Str, UiCatalog.FieldSpec -> List(Str)
tea_field_attr = |ctrl, { name, kind }| match kind {
	BoolSig(_) => {
		attr_name = match name {
			"checked" | "on" => "spec-selected"
			"enabled" => if (ctrl == "search_box") "edit-enabled" else "enabled"
			"expanded" => "a11y-expanded"
			_ => name
		}
		if name == "checked" {
			[
				"attr(\"${attr_name}\", Look.bool_word(props.${name}))",
				"attr(\"a11y-checked\", Look.bool_word(props.${name}))",
			]
		} else {
			["attr(\"${attr_name}\", Look.bool_word(props.${name}))"]
		}
	}
	StrSig(_) => {
		attr_name = match name {
			"text" => if (ctrl == "copy_button") "host-copy" else if (ctrl == "copy_html_button") "host-copy-html-text" else "spec-text"
			"html" => "host-copy-html"
			"title" => "spec-label"
			"label" => "a11y-name"
			"tooltip" => "tooltip"
			_ => name
		}
		["attr(\"${attr_name}\", props.${name})"]
	}
	I32Sig(_) => ["attr(\"${name}\", props.${name}.to_str())"]
	ProgressSig => ["attr(\"spec-progress\", Look.win_progress_word(props.${name}))"]
	CheckStateSig => ["attr(\"spec-selected\", UiWords.check_state_word(props.${name}))"]
	SemanticToneSig(_) => ["attr(\"tone\", Look.semantic_tone_word(props.${name}))"]
	InfoBarSeveritySig => ["attr(\"severity\", Look.info_bar_severity_word(props.${name}))"]
	CommandIconSig => ["attr(\"icon\", Look.command_icon_word(props.${name}))"]
	StaticField(_) => match name {
		"emphasis" => ["attr(\"emphasis\", Look.button_emphasis_word(props.emphasis))"]
		"enter_action" => ["attr(\"window-default\", Look.bool_word(props.enter_action == WindowDefault))"]
		"label_visibility" => ["attr(\"label-visibility\", label_visibility_word(props.label_visibility))"]
		"height" | "size" | "step" => ["attr(\"${name}\", props.${name}.to_str())"]
		"range" => [
			"attr(\"min\", props.range.min.to_str())",
			"attr(\"max\", props.range.max.to_str())",
			"attr(\"a11y-value-min\", props.range.min.to_str())",
			"attr(\"a11y-value-max\", props.range.max.to_str())",
		]
		"shortcut" => ["attr(\"host-copy-shortcut\", if (props.shortcut == CtrlShiftC) \"ctrl-shift-c\" else \"\")"]
		"placeholder" | "reference" => ["attr(\"${name}\", props.${name})"]
		_ => []
	}
	_ => []
}

tea_field_listener : Str, UiCatalog.FieldSpec -> List(Str)
tea_field_listener = |ctrl, { name, kind }| match kind {
	TapHandler => {
		ev = match name {
			"on_submit" => "submit"
			"on_close" => "close"
			"on_dismiss" => "dismiss"
			_ => "click"
		}
		["add_tap_listener(\"${ev}\", props.${name})"]
	}
	ClickHandler => ["add_click_listener(\"click\", props.${name})"]
	BoolHandler => ["add_bool_listener(\"change\", props.${name})"]
	StrHandler => {
		ev = if (name == "on_submit") "submit" else "input"
		["add_text_listener(\"${ev}\", props.${name})"]
	}
	I32Handler => ["add_i32_listener(\"change\", props.${name})"]
	CopyResultHandler => {
		_ = ctrl
		["add_copy_result_listener(props.${name})"]
	}
	_ => []
}

Decl : [ValueDecl(Str), TypeDecl(Str)]

find_line_idx : List(Str), (Str -> Bool) -> Try(U64, [NotFound])
find_line_idx = |lines, pred| {
	var $i = 0.U64
	while $i < lines.len() {
		line = lines.get($i) ?? ""
		if pred(line) {
			return Ok($i)
		}
		$i = $i + 1
	}
	Err(NotFound)
}

parse_decl_line : Str -> Try(Decl, [NotADecl])
parse_decl_line = |line| {
	if !line.starts_with("\t") or line.starts_with("\t\t") {
		return Err(NotADecl)
	}
	bytes = line.to_utf8().drop_first(1)
	trimmed = Str.from_utf8(bytes) ?? return Err(NotADecl)
	if trimmed.is_empty() or trimmed.starts_with("#") or trimmed.starts_with(" ") {
		return Err(NotADecl)
	}
	name_end = find_ident_end(bytes)
	if name_end == 0 {
		return Err(NotADecl)
	}
	name = Str.from_utf8(bytes.take_first(name_end)) ?? return Err(NotADecl)
	rest = (Str.from_utf8(bytes.drop_first(name_end)) ?? "").trim_start()
	if is_upper_ident(name) {
		if rest.starts_with(":") or rest.starts_with(":=") or rest.starts_with("(") {
			Ok(TypeDecl(name))
		} else {
			Err(NotADecl)
		}
	} else if rest.starts_with(":") {
		Ok(ValueDecl(name))
	} else {
		Err(NotADecl)
	}
}

find_ident_end : List(U8) -> U64
find_ident_end = |bytes| {
	var $i = 0.U64
	while $i < bytes.len() {
		b = bytes.get($i) ?? 0
		is_ident = (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') or (b >= '0' and b <= '9') or b == '_'
		if !is_ident {
			return $i
		}
		$i = $i + 1
	}
	$i
}

is_upper_ident : Str -> Bool
is_upper_ident = |s| match s.to_utf8().first() {
	Ok(b) => b >= 'A' and b <= 'Z'
	Err(_) => Bool.False
}

brace_delta : Str -> I64
brace_delta = |line| {
	var $delta = 0.I64
	for b in line.to_utf8() {
		if b == '{' {
			$delta = $delta + 1
		} else if b == '}' {
			$delta = $delta - 1
		}
	}
	$delta
}

normalize_newlines : Str -> Str
normalize_newlines = |s| s.replace_each("\r\n", "\n")

## Parser and parity comparator catch missing declarations and stale allowlists.
expect {
	sig =
		\\SignalsUi := [].{
		\\	Elem(ctx) : Str
		\\	Color : Look.Color
		\\	button : Str -> Elem(ctx)
		\\	orphan : Str -> Elem(ctx)
		\\}
	tea =
		\\TeaUi := [].{
		\\	View(msg) : Str
		\\	Color : Look.Color
		\\	button : Str -> View(msg)
		\\	lazy : Str -> View(msg)
		\\}
	decls_s = UiCatalog.parse_declarations("SignalsUi", sig)?
	decls_t = UiCatalog.parse_declarations("TeaUi", tea)?
	bad = UiCatalog.compare_decls(decls_s, decls_t, [{ name: "stale_entry", reason: "stale" }], [])
	!UiCatalog.is_ok(bad)
		and bad.shared_values == 1
		and bad.shared_types == 1
		and bad.missing_values == ["orphan"]
		and bad.stale_allowlist_values == ["stale_entry"]
		and bad.tea_only_values == ["lazy"]
		and bad.tea_only_types == ["View"]
}

## Catalog emits both Signals and TEA control definitions without leaking Signal into TEA.
expect {
	sig = UiCatalog.emit_signals(UiCatalog.catalog)
	tea = UiCatalog.emit_tea(UiCatalog.catalog)
	controls = ["button", "link", "badge", "copy_button", "copy_html_button"]
	controls.all(|name| sig.contains("\t${name} :") and tea.contains("\t${name} :"))
		and tea.contains("tea_button_view")
		and tea.contains("host-copy-shortcut")
		and tea.contains("tea_badge_view")
		and !tea.contains("Signal(")
		and !tea.contains("Signals.const")
}
