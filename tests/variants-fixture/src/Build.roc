import "../config/selected/build.txt" as build_text : Str
import "../config/selected/local.txt" as local_text : Str

## The values this build was made with. Before Roc runs, the launcher copies
## one variant folder from config/ to config/selected/: config/release/
## unless you pass --config. Only this module reads those files; the rest of
## the app sees typed values.
Build := [].{
	Kind : [Release, Development]

	Config : {
		kind : Kind,
		label : Str,
		service : Str,
		debug_panel : Bool,
		test_account : Str,
	}

	## Parsed at compile time, so a bad file fails the build, never the app.
	config : Config
	config = checked(parse(build_text, local_text))

	parse : Str, Str -> Config
	parse = |build, local| {
		values = fields("build.txt", build, ["kind", "label", "service", "debug_panel"])
		personal = fields("local.txt", local, ["test_account"])
		{
			kind: match value(values, "kind") {
				"release" => Release
				"development" => Development
				_ => crash "build.txt: kind must be release or development"
			},
			label: value(values, "label"),
			service: value(values, "service"),
			debug_panel: match value(values, "debug_panel") {
				"on" => Bool.True
				"off" => Bool.False
				_ => crash "build.txt: debug_panel must be on or off"
			},
			test_account: value(personal, "test_account"),
		}
	}

	## A shipping build must not carry development values. The check runs at
	## compile time with the rest of `config`, so it fails the build.
	checked : Config -> Config
	checked = |candidate|
		if candidate.kind == Release and candidate.debug_panel {
			crash "build.txt: a release build must not show the debug panel"
		} else if candidate.kind == Release and !candidate.test_account.is_empty() {
			crash "local.txt: a release build must not name a test account"
		} else {
			candidate
		}

	## `key = value` lines. Blank lines and lines starting with `#` are
	## skipped. Each of `keys` must appear exactly once, and nothing else.
	fields : Str, Str, List(Str) -> List((Str, Str))
	fields = |file, text, keys| {
		var $found = []
		for line in text.split_on("\n") {
			trimmed = line.trim()
			if !trimmed.is_empty() and !trimmed.starts_with("#") {
				parts = trimmed.split_on("=")
				key = (parts.first() ?? "").trim()
				if parts.len() < 2 or !keys.contains(key) {
					crash "${file}: expected one of ${Str.join_with(keys, ", ")} as key = value, found ${trimmed}"
				}
				if $found.any(|(seen, _)| seen == key) {
					crash "${file}: ${key} is set twice"
				}
				$found = $found.append((key, Str.join_with(parts.drop_first(1), "=").trim()))
			}
		}
		for key in keys {
			if !$found.any(|(seen, _)| seen == key) {
				crash "${file}: ${key} is missing"
			}
		}
		$found
	}

	value : List((Str, Str)), Str -> Str
	value = |found, key| found.find_first(|(seen, _)| seen == key).map_ok(|(_, text)| text) ?? ""
}

expect Build.parse("kind = release\nlabel = A = B\nservice = s\ndebug_panel = off", "# none\ntest_account =\r\n").label == "A = B"
expect Build.parse("kind = development\nlabel = L\nservice = s\ndebug_panel = on", "test_account = t").debug_panel
