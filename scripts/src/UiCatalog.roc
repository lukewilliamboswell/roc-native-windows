## Declaration-parity checker for `SignalsUi` (`platform/SignalsUi.roc`) and
## `TeaUi` (`platform/TeaUi.roc`).
##
## Both frontends share `Look`, `UiWords`, `ListWords`, `UiAttrs`, and the
## Fluent 2 control modules, and speak the exact same Protocol 28 wire grammar.
## This checker verifies that every exported builder and type in `SignalsUi` is
## accounted for in `TeaUi`. Protocol 28 mount parity is verified by
## `tests/star/tea/UiParity.roc`.
UiCatalog := [].{

	## An explicit frontend-specific declaration that intentionally has no twin.
	AllowEntry : { name : Str, reason : Str }

	## Top-level value and type declarations parsed from a module block.
	ParsedDecls : { values : List(Str), types : List(Str) }

	## Result of checking declaration parity between `SignalsUi` and `TeaUi`.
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

	## Signals-only value builders (reactive helpers and cell-table views).
	signals_only_values : List(AllowEntry)
	signals_only_values = [
		{ name: "announce", reason: "Signals-only imperative UIA announcement anchor driven by Signal(ctx, AnnouncementEvent)." },
		{ name: "const", reason: "Signals helper re-exported for building constant UI props." },
		{ name: "options_s", reason: "Reactive signal-driven picker options helper; TeaUi uses plain `options`." },
		{ name: "rows_by", reason: "Signals.table_view reactive row helper; TEA renders keyed lists directly." },
	]

	## Signals-only types (reactive handles and Signal-controlled props).
	signals_only_types : List(AllowEntry)
	signals_only_types = [
		{ name: "Elem", reason: "Signals UI node type (Signals.Elem(ctx)); TeaUi uses View(msg)." },
		{ name: "Handler", reason: "Signals unit handler type (Signals.Handler(ctx))." },
		{ name: "HandlerOf", reason: "Signals typed handler type (Signals.HandlerOf(ctx, a))." },
		{ name: "Signal", reason: "Signals reactive cell/derived value type (Signals.Signal(ctx, a))." },
		{ name: "TooltipVisibility", reason: "Signals-specific controlled signal visibility for tooltip; TeaUi uses Bool/Automatic." },
	]

	## TEA-only value builders re-exported from `Tea`.
	tea_only_values : List(AllowEntry)
	tea_only_values = [
		{ name: "fragment", reason: "TEA view splicing helper; SignalsUi uses Signals.fragment." },
		{ name: "keyed", reason: "TEA sibling diff key helper; SignalsUi uses Signals.keyed." },
		{ name: "lazy", reason: "TEA subtree memoization helper; SignalsUi uses Signals.lazy." },
		{ name: "map_view", reason: "TEA view message adapter; SignalsUi uses Signals.map_view." },
	]

	## TEA-only types re-exported from `Tea`.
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

	## Parse top-level type (`Name ... :` / `:=` / `::`) and value (`name :` / `=`)
	## declarations inside `<ModuleName> := [].{ ... }`.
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

	## True when every `SignalsUi` declaration is either present in `TeaUi` or
	## explicitly allowlisted, and no allowlist entry is stale.
	is_ok : ParityReport -> Bool
	is_ok = |report|
		report.missing_values.is_empty()
			and report.missing_types.is_empty()
			and report.stale_allowlist_values.is_empty()
			and report.stale_allowlist_types.is_empty()

	## Human-readable summary of a `ParityReport`.
	format_report : ParityReport -> Str
	format_report = |r| {
		var $lines = [
			"Ui parity: ${r.shared_values.to_str()} shared values, ${r.shared_types.to_str()} shared types.",
		]
		if !r.missing_values.is_empty() {
			$lines = $lines.append("Missing values in TeaUi (${r.missing_values.len().to_str()}): ${Str.join_with(r.missing_values, ", ")}")
		}
		if !r.missing_types.is_empty() {
			$lines = $lines.append("Missing types in TeaUi (${r.missing_types.len().to_str()}): ${Str.join_with(r.missing_types, ", ")}")
		}
		if !r.stale_allowlist_values.is_empty() {
			$lines = $lines.append("Stale allowlist values (${r.stale_allowlist_values.len().to_str()}): ${Str.join_with(r.stale_allowlist_values, ", ")}")
		}
		if !r.stale_allowlist_types.is_empty() {
			$lines = $lines.append("Stale allowlist types (${r.stale_allowlist_types.len().to_str()}): ${Str.join_with(r.stale_allowlist_types, ", ")}")
		}
		if !r.tea_only_values.is_empty() {
			$lines = $lines.append("TEA-only values (${r.tea_only_values.len().to_str()}): ${Str.join_with(r.tea_only_values, ", ")}")
		}
		if !r.tea_only_types.is_empty() {
			$lines = $lines.append("TEA-only types (${r.tea_only_types.len().to_str()}): ${Str.join_with(r.tea_only_types, ", ")}")
		}
		Str.join_with($lines, "\n")
	}
}

# --- Parity checker helpers ---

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
		if rest.starts_with(":") or rest.starts_with(":=") or rest.starts_with("::") or rest.starts_with("(") {
			Ok(TypeDecl(name))
		} else {
			Err(NotADecl)
		}
	} else if rest.starts_with(":") or (rest.starts_with("=") and !rest.starts_with("==")) {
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

# --- Tests ---

## Declaration parser handles types, opaque types, nominal records, signatures,
## unannotated bindings, deduplication, doc comments, and nested lines.
expect {
	sample =
		\\SignalsUi := [].{
		\\	## A doc comment.
		\\	Color : Look.Color
		\\	WindowProps(ctx) := {
		\\		title : Str,
		\\	}
		\\	PageMenu :: { meant : Str }
		\\	button : Str, ButtonProps(ctx) -> Elem(ctx)
		\\	button = |title, props| title
		\\	# ignored comment
		\\	reexport = Tea.lazy
		\\}
	UiCatalog.parse_declarations("SignalsUi", sample)
		== Ok({ values: ["button", "reexport"], types: ["Color", "WindowProps", "PageMenu"] })
}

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
		\\	lazy = Tea.lazy
		\\}
	decls_s = UiCatalog.parse_declarations("SignalsUi", sig)?
	decls_t = UiCatalog.parse_declarations("TeaUi", tea)?
	bad = UiCatalog.compare_decls(decls_s, decls_t, [{ name: "stale_entry", reason: "stale" }], [])
	!UiCatalog.is_ok(bad)
		and bad.shared_values == 1
		and bad.shared_types == 1
		and bad.missing_values == ["orphan"]
		and bad.missing_types == ["Elem"]
		and bad.stale_allowlist_values == ["stale_entry"]
		and bad.tea_only_values == ["lazy"]
		and bad.tea_only_types == ["View"]
}
