## `UPSTREAM_COMPILER_BUGS.md` holds everything about a workaround for a
## defect in another project. The code holds only `TODO(name)` marks.
Upstream := [].{

	## A file, and how many marks it has for one section.
	Place : { path : Str, count : U64 }

	## One section: its `##` heading, the three lines under it, and whether it
	## is about the compiler, which the sections after `other` are not.
	## `unread` holds the entries of "Marked in" that are not places.
	Section : { heading : Str, name : Str, seen : List(Str), marked : List(Place), unread : List(Str), compiler : Bool }

	## The word in lines that are not marks, as the exact text each file, or
	## each file in a directory, may hold.
	exempt : List({ path : Str, texts : List(Str) })
	exempt = [
		{ path: ".gitignore", texts: ["/tests/todos-fixture/build/"] },
		{ path: "AGENTS.md", texts: ["`TODO`", "`TODO(name)`"] },
		{ path: "cli/Init.roc", texts: ["\"# TODO(\""] },
		{ path: "cli/Meta.roc", texts: Upstream.meta_texts },
		{ path: "scripts/src/Meta.roc", texts: Upstream.meta_texts },
		{ path: "cli/Scaffold.roc", texts: ["`TODO(name)`", "TODO(\")", "\"# TODO(omitted-signals)\\n\\t# TODO(a-b)\\nbody\\n# TODO: mine\\n\"", "\"body\\n# TODO: mine\\n\""] },
		{ path: "docs/", texts: ["`TODO`", "`TODO(name)`", "todo", "Todo", "Todos"] },
		{ path: "platform/Boot.roc", texts: ["roc-todos"] },
		{ path: "platform/ChartCore.roc", texts: ["AutoDomain"] },
		{ path: "platform/Signals.roc", texts: ["todo", "Todo"] },
		{ path: "platform/Worker.roc", texts: ["# TODO: remove handwritten codecs"] },
		{ path: "platform/WorkerRuntime.roc", texts: ["## TODO(roc-lang/roc#12953): compiler workaround"] },
		{ path: "host/Cargo.toml", texts: ["todo = \"warn\""] },
		{ path: "host/crates/", texts: ["Todos", "todos", "todo", "Todo"] },
		{ path: "host/src/effects/http.rs", texts: ["// TODO return the dedicated HTTP denial"] },
		{ path: "host/src/observe/", texts: ["todos"] },
		{ path: "host/src/", texts: ["RtlNtStatusToDosError"] },
		{ path: "host/third_party/", texts: ["TODO"] },
		{ path: "packaging/", texts: ["todo = \"warn\"", "Todo", "todo"] },
		{ path: "tests/cmd-fixtures/Cargo.toml", texts: ["todo = \"warn\""] },
		{ path: "tests/todos-fixture/", texts: ["todo", "Todo", "Todos"] },
		{ path: "tests/accessibility/", texts: ["todos", "Todos"] },
		{ path: "tests/native-keyboard/", texts: ["todos", "Todos"] },
		{ path: "scripts/check_all.roc", texts: ["`TODO(name)`", "\"todo\""] },
		{ path: "scripts/bench.roc", texts: ["todos"] },
		{ path: "scripts/build.roc", texts: ["todos"] },
		{ path: "scripts/src/Repo.roc", texts: ["`TODO(name)`", "todos"] },
	]

	meta_texts : List(Str)
	meta_texts = ["\"Todo\"", "\"todo+2.v\"", "com.Example.todo", "Acme.TodoApp", "Todo App"]

	## Files whose every line may hold the word: the sections, and this check
	## with its tests.
	unread_files : List(Str)
	unread_files = ["UPSTREAM_COMPILER_BUGS.md", "scripts/src/Upstream.roc"]

	other : Str
	other = "# Other upstream defects"

	## A mark in a tracked file.
	Mark : { path : Str, line : Str, name : Str }

	## The value of one of the lines under a heading.
	field : List(Str), Str -> Str
	field = |lines, label|
		lines.find_first(|line| line.starts_with("- ${label}: ")).map_ok(|line| line.drop_prefix("- ${label}: ").trim()) ?? ""

	## The entries between commas.
	entries : Str -> List(Str)
	entries = |text| text.split_on(",").map(|entry| entry.trim()).drop_if(|entry| entry.is_empty())

	sections : Str -> List(Section)
	sections = |source| {
		var $sections = []
		var $fenced = Bool.False
		var $compiler = Bool.True
		var $heading = ""
		var $lines = []
		for raw in source.split_on("\n").append("## ") {
			line = raw.drop_suffix("\r")
			if line.starts_with("```") {
				$fenced = !$fenced
			} else if $fenced {
				{}
			} else if line.starts_with("## ") or line == Upstream.other {
				if !$heading.is_empty() {
					places = Upstream.entries(Upstream.field($lines, "Marked in"))
					$sections = $sections.append({
						heading: $heading,
						name: Upstream.field($lines, "Name").replace_each("`", ""),
						seen: Upstream.entries(Upstream.field($lines, "Seen with")),
						marked: places.keep_oks(Upstream.place),
						unread: if (places == ["nothing"]) [] else if (places.is_empty()) ["(none)"] else places.keep_if(|entry| Upstream.place(entry).is_err()),
						compiler: $compiler,
					})
				}
				$lines = []
				if line == Upstream.other {
					$compiler = Bool.False
					$heading = ""
				} else {
					$heading = line.drop_prefix("## ").trim()
				}
			} else if line.starts_with("  ") and !$lines.is_empty() {
				# A list item goes on in the next indented line.
				last = $lines.last() ?? ""
				$lines = $lines.drop_last(1).append("${last} ${line.trim()}")
			} else {
				$lines = $lines.append(line)
			}
		}
		$sections
	}

	## An entry of "Marked in": `path`, or `path` x3 for three marks.
	place : Str -> Try(Place, [BadPlace])
	place = |entry|
		match entry.split_on("`") {
			["", path, ""] if !path.is_empty() => Ok({ path, count: 1 })
			["", path, times] if !path.is_empty() and times.starts_with(" x") =>
				match U64.from_str(times.drop_prefix(" x")) {
					Ok(count) if count > 1 => Ok({ path, count })
					_ => Err(BadPlace)
				}
			_ => Err(BadPlace)
		}

	## The comment sign of a file's language, or none where a mark would show.
	sign : Str -> Try(Str, [NoComments])
	sign = |path| {
		ends = |endings| endings.any(|ending| path.ends_with(ending))
		if ends([".rs", ".hlsl", ".hlsli", ".qnt", ".h", ".c", ".cs", ".adoc"]) {
			Ok("//")
		} else if path.ends_with(".scm") {
			Ok(";")
		} else if path.ends_with(".sql") {
			Ok("--")
		} else if ends([".roc", ".py", ".sh", ".ps1", ".yml", ".yaml", ".toml"]) {
			Ok("#")
		} else {
			Err(NoComments)
		}
	}

	letter : [First, Last], Str -> Bool
	letter = |which, text| {
		bytes = text.to_utf8()
		byte = match which {
			First => bytes.first() ?? 0
			Last => bytes.last() ?? 0
		}
		(byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z')
	}

	## Whether a line has the word, in any spelling. `todos` is another word.
	has_word : Str -> Bool
	has_word = |text| {
		parts = text.with_ascii_lowercased().split_on("todo")
		List.map2(parts, parts.drop_first(1), |before, after| !Upstream.letter(Last, before) and !Upstream.letter(First, after)).any(|word| word)
	}

	## A line without the texts that its file may hold. A call-like spelling,
	## such as `todo(name)`, is never one of them.
	without_exempt : Str, Str -> Str
	without_exempt = |path, text| {
		var $text = text
		for entry in Upstream.exempt {
			if path == entry.path or (entry.path.ends_with("/") and path.starts_with(entry.path)) {
				for allowed in entry.texts {
					if ["todo", "TODO", "Todo"].contains(allowed) {
						$text = $text.replace_each("${allowed}(", "TODO(").replace_each(allowed, "")
					} else {
						$text = $text.replace_each(allowed, "")
					}
				}
			}
		}
		$text
	}

	## Every line of `git grep -n` output that holds the word is a mark, an
	## exempt text or a problem. A mark is a comment of its own that says
	## `TODO(name)` and nothing else.
	marks : Str -> { found : List(Mark), problems : List(Str) }
	marks = |listing| {
		var $found = []
		var $problems = []
		for raw_hit in listing.split_on("\n") {
			hit = raw_hit.drop_suffix("\r")
			if !hit.is_empty() {
				{ path, line, text } = Upstream.hit_parts(hit)
				if !Upstream.unread_files.contains(path) and Upstream.has_word(Upstream.without_exempt(path, text)) {
					comment = text.trim()
					name = match Upstream.sign(path) {
						Ok(start) if comment.starts_with("${start} TODO(") and comment.ends_with(")") => comment.drop_prefix("${start} TODO(").drop_suffix(")")
						_ => ""
					}
					if !name.is_empty() and name.to_utf8().all(|byte| (byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9') or byte == '-') {
						$found = $found.append({ path, line, name })
					} else {
						$problems = $problems.append("${path}:${line}: a mark is a comment line of its own that says only `TODO(name)`. Put the rest in that section of UPSTREAM_COMPILER_BUGS.md. If the word is not a mark, add the text to `Upstream.exempt`.")
					}
				}
			}
		}
		{ found: $found, problems: $problems }
	}

	hit_parts : Str -> { path : Str, line : Str, text : Str }
	hit_parts = |line|
		match line.split_on(":") {
			[path, number, .. as rest] => { path, line: number, text: Str.join_with(rest, ":") }
			_ => { path: line, line: "?", text: "TODO" }
		}

	## The Roc version that `Blueprint.roc` pins.
	pinned : Str -> Try(Str, [NoPin])
	pinned = |blueprint|
		match blueprint.split_on("\n").find_first(|line| line.starts_with("tooling = {")) {
			Ok(line) => line.split_on("\"").get(1).map_err(|_| NoPin)
			Err(_) => Err(NoPin)
		}

	## Compare the sections of `source` with the marks in `listing`, and each
	## compiler section with the pinned Roc version `roc`.
	problems : { source : Str, listing : Str, roc : Str } -> List(Str)
	problems = |{ source, listing, roc }| {
		all = Upstream.sections(source)
		{ found, problems: malformed } = Upstream.marks(listing)
		var $problems = malformed
		var $names = []
		for section in all {
			title = "UPSTREAM_COMPILER_BUGS.md, \"${section.heading}\""
			if section.name.is_empty() {
				$problems = $problems.append("${title}: add a `- Name:` line under the heading.")
			} else if $names.contains(section.name) {
				$problems = $problems.append("${title}: another section has the name `${section.name}`.")
			}
			$names = $names.append(section.name)
			if section.seen.is_empty() {
				$problems = $problems.append("${title}: add a `- Seen with:` line that names the versions.")
			} else if section.compiler and !section.seen.contains(roc) {
				$problems = $problems.append("${title}: it does not say whether Roc ${roc} still has the defect. Try the workaround again without it, then delete the section and its marks, or add ${roc} to \"Seen with\".")
			}
			for entry in section.unread {
				$problems = $problems.append("${title}: \"Marked in\" has ${entry}. Write each file as `path`, or `path` x2 for two marks, or write nothing.")
			}
			for { path, count } in section.marked {
				held = found.count_if(|mark| mark.name == section.name and mark.path == path)
				if held != count {
					$problems = $problems.append("${title}: \"Marked in\" counts ${count.to_str()} of `TODO(${section.name})` in ${path}, which has ${held.to_str()}. Mark each place, or correct the count.")
				}
			}
			for mark in found {
				if mark.name == section.name and !section.marked.any(|{ path, count: _ }| path == mark.path) {
					$problems = $problems.append("${title}: add ${mark.path} to \"Marked in\", because line ${mark.line} has `TODO(${section.name})`.")
				}
			}
		}
		for mark in found {
			if !$names.contains(mark.name) {
				$problems = $problems.append("${mark.path}:${mark.line}: UPSTREAM_COMPILER_BUGS.md has no section named `${mark.name}`.")
			}
		}
		$problems
	}
}

example_source : Str
example_source =
	\\# Title
	\\
	\\## A crash
	\\
	\\- Name: `a-crash`
	\\- Seen with: 0.1.0, nightly-1
	\\- Marked in: `a.roc` x2,
	\\  `b.rs`
	\\
	\\```sh
	\\## not a heading
	\\```
	\\
	\\## A cost
	\\
	\\- Name: `a-cost`
	\\- Seen with: 0.1.0
	\\- Marked in: nothing
	\\
	\\# Other upstream defects
	\\
	\\## A gap
	\\
	\\- Name: `a-gap`
	\\- Seen with: Windows 11
	\\- Marked in: `c.py`

example_listing : Str
example_listing = "a.roc:3:\t# TODO(a-crash)\na.roc:7:# TODO(a-crash)\nb.rs:9:    // TODO(a-crash)\nc.py:1:# TODO(a-gap)\ntests/todos-fixture/x.roc:2:row(key, todo) == todos\n"

expect Upstream.problems({ source: example_source, listing: example_listing, roc: "0.1.0" }) == []

expect
	Upstream.sections(example_source).map(|section| (section.name, section.marked.map(|place| (place.path, place.count)), section.compiler)) == [
		("a-crash", [("a.roc", 2), ("b.rs", 1)], Bool.True),
		("a-cost", [], Bool.True),
		("a-gap", [("c.py", 1)], Bool.False),
	]

expect {
	found = Upstream.problems({ source: example_source, listing: example_listing, roc: "0.2.0" })
	found.len() == 2 and found.all(|problem| problem.contains("Roc 0.2.0"))
}

expect Upstream.problems({ source: example_source, listing: example_listing, roc: "0.1" }).len() == 2

expect
	[
		("${example_listing}d.roc:7:# TODO(gone)\n", "d.roc:7: UPSTREAM_COMPILER_BUGS.md has no section named `gone`."),
		(example_listing.replace_each("b.rs:9:    // TODO(a-crash)\n", ""), "in b.rs, which has 0"),
		(example_listing.replace_each("a.roc:7:# TODO(a-crash)\n", ""), "counts 2 of `TODO(a-crash)` in a.roc, which has 1"),
		("${example_listing}d.roc:7:# TODO(a-cost)\n", "add d.roc to \"Marked in\""),
	].all(
		|(listing, part)|
			match Upstream.problems({ source: example_source, listing, roc: "0.1.0" }) {
				[problem] => problem.contains(part)
				_ => Bool.False
			},
	)

expect
	[
		"d.roc:7:# TODO: later",
		"d.roc:7:# TODO(a-cost): later",
		"d.roc:7:x = 1 # TODO(a-cost)",
		"d.roc:7:#TODO(a-cost)",
		"d.roc:7:## TODO(a-cost)",
		"d.roc:7:# todo(a-cost)",
		"d.roc:7:# TODO()",
		"d.roc:7:# TODO(a-cost) TODO(a-crash)",
		"d.rs:7://! TODO(a-cost)",
		"d.rs:7:/* TODO(a-cost) */",
		"d.rs:7:# TODO(a-cost)",
		"d.adoc:7:# TODO(a-cost)",
		"d.md:7:<!-- TODO(a-cost) -->",
		"d.json:7:\"TODO\"",
	].all(|line| Upstream.marks(line).found.is_empty() and Upstream.marks(line).problems.len() == 1)

expect ["# Todos", "examples/todos/src", "methodology"].all(|text| !Upstream.has_word(text))

expect
	["", "- Marked in: a.roc\n", "- Marked in: `a.roc` x1\n", "- Marked in: `a.roc` twice\n"].all(
		|line|
			match Upstream.problems({ source: "## S\n\n- Name: `s`\n- Seen with: 0.1.0\n${line}", listing: "", roc: "0.1.0" }) {
				[problem] => problem.contains("Write each file as")
				_ => Bool.False
			},
	)

expect Upstream.pinned("# x\ntooling = { compiler: \"0.1.0\" }\n") == Ok("0.1.0") and Upstream.pinned("") == Err(NoPin)
