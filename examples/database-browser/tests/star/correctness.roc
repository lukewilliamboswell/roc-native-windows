app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.Browser
import star.Fuzz

## Decode a delimited identifier independently. An unmatched quote would
## let the selected database append a clause to the generated statement.
read_identifier : Str -> Try(Str, [BadIdentifier])
read_identifier = |sql| {
	prefix = "SELECT * FROM \"".to_utf8()
	bytes = sql.to_utf8()
	if !sql.ends_with("\"") or !sql.starts_with("SELECT * FROM \"") or bytes.len() <= prefix.len() {
		return Err(BadIdentifier)
	}
	var $out = []
	var $pending = Bool.False
	for byte in bytes.drop_first(prefix.len()).drop_last(1) {
		if $pending and byte != 34 {
			return Err(BadIdentifier)
		}
		if byte == 34 and !$pending {
			$pending = Bool.True
		} else {
			$pending = Bool.False
			$out = $out.append(byte)
		}
	}
	if $pending {
		return Err(BadIdentifier)
	}
	Str.from_utf8($out).map_err(|_| BadIdentifier)
}

verify : Str -> Fuzz.Outcome
verify = |input| {
	if read_identifier(Browser.select_table(input).sql) != Ok(input) {
		crash "table name changed or escaped the SQLite identifier"
	}
	if Browser.parameters(":${input}") != [Text(input)] {
		crash "a text parameter changed its storage class or contents"
	}
	hex = Browser.display(Blob(input.to_utf8()))
	if hex.count_utf8_bytes() != 3 + 2 * input.count_utf8_bytes() {
		crash "a byte failed to produce exactly two hex digits"
	}
	Fuzz.keep
}

target = Fuzz.target_with({
	name: "database-browser",
	generator: Fuzz.str,
	test: verify,
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "empty", revision: "1", make: || "" }),
		Fuzz.example({ name: "quoted", revision: "1", make: || "log\"; DROP TABLE events; --" }),
		Fuzz.example({ name: "unicode", revision: "1", make: || "Étude" }),
	],
})

## A quoted identifier cannot consume a trailing SQL clause.
expect read_identifier("SELECT * FROM \"t\" WHERE 1=\"x\"") == Err(BadIdentifier)
