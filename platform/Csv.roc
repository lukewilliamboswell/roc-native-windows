## Shared by locale-aware Format and the host-independent report exporter.
Csv :: [].{
	field : Str, { delimiter : Str, guard : [Guard, Literal] } -> Str
	field = |raw, { delimiter, guard }| {
		guarded = guard == Guard and has_formula_trigger(raw)
		value = if (guarded) "'${raw}" else raw
		needs_quote =
			guarded
				or (!delimiter.is_empty() and value.contains(delimiter))
				or value.contains("\"")
				or value.contains("\n")
				or value.contains("\r")
		if needs_quote {
			escaped = value.replace_each("\"", "\"\"")
			"\"${escaped}\""
		} else {
			value
		}
	}
}

has_formula_trigger : Str -> Bool
has_formula_trigger = |s| match s.to_utf8().first() {
	Ok(b) => b == '=' or b == '+' or b == '-' or b == '@' or b == '\t' or b == '\r'
	Err(_) => Bool.False
}
