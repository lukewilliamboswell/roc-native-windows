## The manual's chapter map, includes and links. The gate passes repository
## text in so these rules and the index update can be checked without I/O.
Manual := [].{
	ChapterRow := {
		file : Str,
		title : Str,
		form : [Tutorial, HowTo, Reference, Explanation],
		audience : [Author, Contributor, Maintainer],
	}

	Source : { path : Str, text : Str }

	## What an evidence extractor found, so that the check and the
	## published manual read the chapters in one way.
	ManualInput : { files : List(Source), evidence : Str, stages : List(Str), tracked_specs : List(Str) }

	## The files outside docs/ that a chapter includes, from the checkout's root.
	included : Str -> List(Str)
	included = |text|
		text.split_on("\n").keep_oks(|line| line.drop_prefix("include::../").split_first("[").map_ok(|{ before, .. }| (line, before)))
			.keep_if(|(line, _)| line.starts_with("include::../"))
			.map(|(_, path)| path)

	## Every problem in the chapter map, present chapters, index and links.
	check : ManualInput -> List(Str)
	check = |{ files, evidence, stages, tracked_specs }| {
		chapter_files = files.keep_if(|file| Manual.is_chapter(file.path))
		present = chapter_files.map(|file| file.path)
		map = Manual.read_table(Manual.content(files, conventions))
		index = Manual.content(files, index_path)
		tests = read_evidence(evidence)
		var $problems = map.problems.concat(index_problems(map.rows, present, index)).concat(evidence_problems(tests, stages, tracked_specs))
		for file in chapter_files {
			chapter_row = map.rows.find_first(|row| row.file == file.path)
			match chapter_row {
				Err(_) => {
					$problems = $problems.append("${file.path} needs a row in ${conventions}'s Add to the manual table.")
				}
				Ok(want) => {
					$problems = $problems.concat(header_problems(file, want))
					if want.form == Tutorial or want.form == HowTo {
						$problems = $problems.concat(task_problems(file, files, tests))
					}
				}
			}
		}
		pages = chapter_files.append({ path: index_path, text: index }).map(|file| { path: file.path, headings: headings(file.text) })
		for file in chapter_files.append({ path: index_path, text: index }) {
			$problems = $problems.concat(xref_problems(file, pages))
		}
		for file in files {
			$problems = $problems.concat(link_problems(file, pages))
		}
		$problems
	}

	## Read the chapter table and keep diagnostics for every malformed row.
	read_table : Str -> { rows : List(ChapterRow), problems : List(Str) }
	read_table = |text| {
		lines = prose_lines(text)
		open = lines.find_first_index(|line| line == "== Add to the manual")
		section = match open {
			Ok(at) => {
				rest = lines.drop_first(at + 1)
				rest.take_first(rest.find_first_index(|line| line.starts_with("== ")) ?? rest.len())
			}
			Err(_) => []
		}
		start = section.find_first_index(|line| line == "|===")
		table = match start {
			Ok(at) => section.drop_first(at + 1)
			Err(_) => []
		}
		match table.find_first_index(|line| line == "|===") {
			Ok(close) => table_rows(table.take_first(close).map(Str.trim).drop_if(Str.is_empty))
			Err(_) => { rows: [], problems: ["${conventions} needs a delimited chapter table under Add to the manual."] }
		}
	}

	## Rewrite the region in table order, separating chapters with a blank
	## line so the renderer keeps their sections distinct.
	update_index : List(ChapterRow), { present : List(Str), index : Str } -> Try(Str, [MissingIncludesMarker])
	update_index = |rows, { present, index }| {
		region = index_region(index)?
		line_suffix = if ((region.before.last() ?? "").ends_with("\r")) "\r" else ""
		lines = include_lines(rows, present).fold(
			[],
			|written, include| {
				line = "${include}${line_suffix}"
				if (written.is_empty()) [line] else written.append(line_suffix).append(line)
			},
		)
		Ok(Str.join_with(region.before.concat(lines).concat(region.after), "\n"))
	}

	## A chapter lives directly under docs/. The index and release notes are separate.
	is_chapter : Str -> Bool
	is_chapter = |path| path != index_path and path.starts_with("docs/") and chapter_name(path.drop_prefix("docs/"))

	content : List(Source), Str -> Str
	content = |files, path| files.find_first(|file| file.path == path).map_ok(|file| file.text) ?? ""
}

conventions = "docs/conventions.adoc"

index_path = "docs/index.adoc"

begin_includes = "// tag::chapters[]"

end_includes = "// end::chapters[]"

chapter_name : Str -> Bool
chapter_name = |name| name.ends_with(".adoc") and !name.drop_suffix(".adoc").is_empty() and !name.contains("/")

visible_title : Str -> Str
visible_title = |text| text.replace_each("`", "")

table_rows : List(Str) -> { rows : List(Manual.ChapterRow), problems : List(Str) }
table_rows = |table| {
	header = (table.first() ?? "").split_on("|").map(Str.trim)
	if header != ["", "File", "Title", "Form", "Audience"] or table.len() < 2 {
		return { rows: [], problems: ["${conventions}'s chapter table needs the columns File, Title, Form and Audience and at least one chapter."] }
	}
	var $rows = []
	var $problems = []
	var $order = 0
	for cells in table.drop_first(1) {
		match table_row(cells) {
			Err(problem) => {
				$problems = $problems.append("${conventions}'s chapter row ${cells} ${problem}.")
			}
			Ok(row) => {
				order = row_order(row)
				if $rows.any(|seen| seen.file == row.file) {
					$problems = $problems.append("${conventions}'s chapter table declares ${row.file} twice.")
				} else {
					$rows = $rows.append(row)
					if order < $order {
						$problems = $problems.append("${conventions}'s chapter row for ${row.file} is out of audience and form order.")
					}
					$order = order
				}
			}
		}
	}
	{ rows: $rows, problems: $problems }
}

table_row : Str -> Try(Manual.ChapterRow, Str)
table_row = |line| {
	match line.split_on("|").map(Str.trim) {
		["", raw_file, title, form_text, audience_text] => {
			file = visible_title(raw_file)
			if !Manual.is_chapter(file) or title.is_empty() {
				return Err("needs a chapter path directly under docs/ and a title")
			}
			form = parse_form(form_text) ? |_| "has an unknown form"
			audience = parse_audience(audience_text) ? |_| "has an unknown audience"
			Ok({ file, title, form, audience })
		}
		_ => Err("needs four cells")
	}
}

parse_form : Str -> Try([Tutorial, HowTo, Reference, Explanation], [Unknown])
parse_form = |text| match text {
	"tutorial" => Ok(Tutorial)
	"how-to" => Ok(HowTo)
	"reference" => Ok(Reference)
	"explanation" => Ok(Explanation)
	_ => Err(Unknown)
}

parse_audience : Str -> Try([Author, Contributor, Maintainer], [Unknown])
parse_audience = |text| match text {
	"author" => Ok(Author)
	"contributor" => Ok(Contributor)
	"maintainer" => Ok(Maintainer)
	_ => Err(Unknown)
}

row_order : Manual.ChapterRow -> U8
row_order = |row| {
	audience = match row.audience {
		Author => 0
		Contributor => 4
		Maintainer => 8
	}
	form = match row.form {
		Tutorial => 0
		HowTo => 1
		Reference => 2
		Explanation => 3
	}
	audience + form
}

header_problems : Manual.Source, Manual.ChapterRow -> List(Str)
header_problems = |file, row| {
	lines = file.text.split_on("\n").map(Str.trim)
	title_line = if (explicit_id(lines.first() ?? "") != "") 1 else 0
	title = lines.get(title_line) ?? ""
	rest = lines.drop_first(title_line + 1)
	body = rest.find_first_index(Str.is_empty) ?? rest.len()
	header = rest.take_first(body)
	forms = header.keep_if(|line| line.starts_with(":form:")).map(|line| parse_form(line.drop_prefix(":form:").trim()))
	audiences = header.keep_if(|line| line.starts_with(":audience:")).map(|line| parse_audience(line.drop_prefix(":audience:").trim()))
	var $problems = []
	if !title.starts_with("= ") or visible_title(title.drop_prefix("= ")) != visible_title(row.title) {
		$problems = $problems.append("${file.path} needs the chapter title ${row.title} from the chapter table.")
	}
	if forms != [Ok(row.form)] {
		$problems = $problems.append("${file.path} needs the :form: from the chapter table.")
	}
	if audiences != [Ok(row.audience)] {
		$problems = $problems.append("${file.path} needs the :audience: from the chapter table.")
	}
	if !rest.drop_first(body).any(|line| !line.is_empty() and !line.starts_with("//")) {
		$problems = $problems.append("${file.path} needs text after its header.")
	}
	$problems
}

include_lines : List(Manual.ChapterRow), List(Str) -> List(Str)
include_lines = |rows, present|
	rows.keep_if(|row| present.contains(row.file)).map(|row| "include::${row.file.drop_prefix("docs/")}[leveloffset=+1]")

index_region : Str -> Try({ before : List(Str), inside : List(Str), after : List(Str) }, [MissingIncludesMarker])
index_region = |text| {
	lines = text.split_on("\n")
	starts = lines.find_first_index(|line| line.drop_suffix("\r") == begin_includes) ? |_| MissingIncludesMarker
	ends = lines.find_first_index(|line| line.drop_suffix("\r") == end_includes) ? |_| MissingIncludesMarker
	if ends <= starts or lines.keep_if(|line| line.drop_suffix("\r") == begin_includes or line.drop_suffix("\r") == end_includes).len() != 2 {
		return Err(MissingIncludesMarker)
	}
	prose = prose_lines(text)
	if prose.get(starts) != Ok(begin_includes) or prose.get(ends) != Ok(end_includes) {
		return Err(MissingIncludesMarker)
	}
	inside = lines.drop_first(starts + 1).take_first(ends - starts - 1)
	if !inside.all(|line| line.trim().is_empty() or line.trim().starts_with("include::")) {
		return Err(MissingIncludesMarker)
	}
	Ok({ before: lines.take_first(starts + 1), inside, after: lines.drop_first(ends) })
}

index_problems : List(Manual.ChapterRow), List(Str), Str -> List(Str)
index_problems = |rows, present, text| {
	bad_includes = "${index_path} must include each present chapter once with leveloffset=+1 in chapter table order."
	match index_region(text) {
		Err(MissingIncludesMarker) => [missing_marker_problem]
		Ok({ before, inside, after }) => {
			outside_includes = prose_lines(Str.join_with(before.concat(after), "\n")).any(
				|line|
					chapter_name(include_path(line).drop_prefix("./").drop_prefix("../docs/")),
			)
			directives = inside.drop_if(|line| line.trim().is_empty())
			at_margin = directives.all(|line| line.starts_with("include::"))
			if (!at_margin or directives.map(Str.trim) != include_lines(rows, present) or outside_includes) [bad_includes] else []
		}
	}
}

missing_marker_problem : Str
missing_marker_problem = "${index_path} needs one include region between ${begin_includes} and ${end_includes}."

include_path : Str -> Str
include_path = |line| {
	if !line.starts_with("include::") {
		return ""
	}
	match line.drop_prefix("include::").split_on("[") {
		[path, _] => path
		_ => ""
	}
}

## Keep line positions for headings and evidence, excluding literal blocks
## where AsciiDoc syntax is plain text.
prose_lines : Str -> List(Str)
prose_lines = |text| {
	var $block = ""
	var $lines = []
	for raw in text.split_on("\n") {
		line = raw.drop_suffix("\r")
		if !$block.is_empty() {
			if line == $block {
				$block = ""
			}
			$lines = $lines.append("")
		} else if delimiters.contains(line) {
			$block = line
			$lines = $lines.append("")
		} else {
			$lines = $lines.append(line)
		}
	}
	$lines
}

delimiters : List(Str)
delimiters = ["----", "....", "++++", "////"]

explicit_id : Str -> Str
explicit_id = |line|
	if line.starts_with("[#") and line.ends_with("]") {
		line.drop_prefix("[#").drop_suffix("]")
	} else {
		""
	}

Heading : { title : Str, id : Str, line : U64, level : U64 }

headings : Str -> List(Heading)
headings = |text| {
	lines = prose_lines(text)
	var $headings = []
	var $line = 0
	for line in lines {
		parts = line.split_on(" ")
		marks = parts.first() ?? ""
		level = marks.count_utf8_bytes()
		if level > 0 and level <= 6 and marks.to_utf8().all(|byte| byte == '=') and parts.len() > 1 {
			title = visible_title(line.drop_prefix("${marks} ").trim())
			id = if ($line == 0) "" else explicit_id(lines.get($line - 1) ?? "")
			$headings = $headings.append({ title, id, line: $line, level })
		}
		$line = $line + 1
	}
	$headings
}

task_problems : Manual.Source, List(Manual.Source), List(Evidence) -> List(Str)
task_problems = |file, files, tests| {
	lines = file.text.split_on("\n").map(Str.trim)
	var $problems = roc_listings(file.path, prose_lines(file.text), lines, files)
	for heading in headings(file.text).keep_if(|heading| heading.level == 2) {
		shown = "${file.path}'s ${heading.title} section"
		if heading.id.is_empty() {
			$problems = $problems.append("${shown} needs an explicit [#id].")
		}
		if !tests.any(|test| test.path == file.path and test.section == heading.line + 1 and test.kind != Mistake) {
			$problems = $problems.append("${shown} needs a [specs=\"PATH\"] or [stage=NAME] attribute.")
		}
	}
	$problems
}

## A test that a chapter names, or a mistake in how it does. `section` is the
## line of the heading that the test belongs to, or 0 before the first.
Evidence : { path : Str, line : U64, section : U64, kind : [Specs, Stage, Mistake, Unreadable], text : Str }

read_evidence : Str -> List(Evidence)
read_evidence = |printed|
	printed.split_on("\n").drop_if(Str.is_empty).map(
		|row| match row.split_on("\t") {
			[path, line, section, kind, text] => {
				known = match kind {
					"specs" => Specs
					"stage" => Stage
					"mistake" => Mistake
					_ => Unreadable
				}
				{ path, line: U64.from_str(line) ?? 0, section: U64.from_str(section) ?? 0, kind: known, text }
			}
			_ => { path: "", line: 0, section: 0, kind: Unreadable, text: row }
		},
	)

## Every chapter shows its tests, so each must exist, whatever its form.
evidence_problems : List(Evidence), List(Str), List(Str) -> List(Str)
evidence_problems = |tests, stages, tracked_specs|
	tests.map(
		|{ path, line, kind, text, .. }| {
			at = "${path}:${line.to_str()}"
			match kind {
				Specs if app_path(text) and text.contains("/tests/specs/") and text.ends_with(".scm") and tracked_specs.contains(text) => ""
				Specs => "${at} names ${text}, which is not a tracked app spec."
				Stage if stages.contains(text) => ""
				Stage => "${at} names the unknown gate stage ${text}."
				Mistake => "${at}: ${text}"
				Unreadable => "The check cannot read ${Str.inspect(text)} from scripts/docs.py --evidence."
			}
		},
	).drop_if(Str.is_empty)

app_path : Str -> Bool
app_path = |path| path.starts_with("examples/") or path.starts_with("tests/apps/")

roc_listings : Str, List(Str), List(Str), List(Manual.Source) -> List(Str)
roc_listings = |path, prose, lines, files| {
	var $problems = []
	var $line = 0
	for raw in prose {
		attribute = raw.trim()
		if attribute.starts_with("[source,") and attribute.ends_with("]") {
			language = attribute.drop_prefix("[source,").drop_suffix("]").split_on(",").first() ?? ""
			if language.trim() == "roc" {
				tail = lines.drop_first($line + 1)
				start = tail.find_first_index(|line| !line.is_empty()) ?? tail.len()
				target = include_path(tail.get(start + 1) ?? "")
				repo_path = target.drop_prefix("../")
				if (tail.get(start) ?? "") != "----" or (tail.get(start + 2) ?? "") != "----" or target == repo_path or !app_path(repo_path) or !files.any(|source| source.path == repo_path) {
					number = ($line + 1).to_str()
					$problems = $problems.append("${path}:${number} needs an include:: from examples/ or tests/apps/ as its Roc listing.")
				}
			}
		}
		$line = $line + 1
	}
	$problems
}

Page : { path : Str, headings : List(Heading) }

xref_problems : Manual.Source, List(Page) -> List(Str)
xref_problems = |file, pages| {
	var $problems = []
	for text in file.text.split_on("xref:").drop_first(1) {
		target = link_token(text)
		match target.split_on("#") {
			[chapter, id] if chapter_name(chapter) and !id.is_empty() => {
				if !pages.any(|page| page.path == "docs/${chapter}") {
					$problems = $problems.append("${file.path} cross-references ${chapter}, which is missing from the manual.")
				}
			}
			_ => {}
		}
	}
	$problems
}

site = "https://lukewilliamboswell.github.io/roc-native-windows/"

link_token : Str -> Str
link_token = |text| {
	bytes = text.to_utf8()
	end = bytes.find_first_index(|byte| byte <= ' ' or ['[', ']', '(', ')', '"', '\'', '`', '<', '>', '\\', ',', ';'].contains(byte)) ?? bytes.len()
	Str.from_utf8_lossy(bytes.take_first(end)).drop_suffix(".")
}

link_problems : Manual.Source, List(Page) -> List(Str)
link_problems = |file, pages| {
	var $problems = []
	lines = file.text.split_on("\n").drop_if(|line| file.path == "docs/search-config.tsv" and line.starts_with("document\t"))
	for line in lines {
		for text in line.split_on(site).drop_first(1) {
			token = link_token(text)
			parts = token.split_on("#")
			chapter = (parts.first() ?? "").split_on("?").first() ?? ""
			if chapter.ends_with(".html") and !chapter.contains("/") {
				path = "docs/${chapter.drop_suffix(".html")}.adoc"
				match pages.find_first(|page| page.path == path) {
					Err(_) => {
						$problems = $problems.append("${file.path} links to ${chapter}, which is missing from the manual.")
					}
					Ok(page) => {
						match parts.get(1) {
							Ok(id) => {
								if !page.headings.any(|heading| !heading.id.is_empty() and heading.id == id) {
									$problems = $problems.append("${file.path} links to ${chapter}#${id}, which needs an explicit [#id] on a heading.")
								}
							}
							Err(_) => {}
						}
					}
				}
			}
		}
		for text in line.split_on("docs/").drop_first(1) {
			match text.split_on(".adoc, \"") {
				[name, cited] if chapter_name("${name}.adoc") and name == link_token(name) => {
					title = visible_title(cited.split_on("\"").first() ?? "")
					if cited.contains("\"") and !pages.any(|page| page.path == "docs/${name}.adoc" and page.headings.any(|heading| heading.title == title)) {
						$problems = $problems.append("${file.path} cites docs/${name}.adoc, \"${title}\", which is missing from the manual.")
					}
				}
				_ => {}
			}
		}
	}
	$problems
}

test_table = "== Add to the manual\n\n|===\n|File |Title |Form |Audience\n|docs/start.adoc |Start |tutorial |author\n|docs/task.adoc |Do a task |how-to |author\n|docs/later.adoc |Do another task |how-to |author\n|docs/conventions.adoc |Conventions |reference |contributor\n|===\n"

test_start = "= Start\n:form: tutorial\n:audience: author\n\nAn introduction."

test_task = "= Do a task\n:form: how-to\n:audience: author\n\nA task to try.\n\n[specs=\"examples/sample/tests/specs/basic.scm\"]\n[#try-it]\n== Try it\n\n[source,roc]\n----\ninclude::../examples/sample/src/main.roc[tag=run]\n----\n\n[stage=scripts]\n[#check-it]\n== Check it\n\nSee xref:start.adoc#opening[the start]."

test_index = "= Manual\n\n${begin_includes}\ninclude::start.adoc[leveloffset=+1]\n\ninclude::task.adoc[leveloffset=+1]\n\ninclude::conventions.adoc[leveloffset=+1]\n${end_includes}\n\nEnd.\n"

test_links = "[Try](${site}task.html#try-it) and [Start](${site}start.html). See docs/task.adoc, \"Check it\"."

test_files : List(Manual.Source)
test_files = [
	{ path: index_path, text: test_index },
	{ path: conventions, text: "= Conventions\n:form: reference\n:audience: contributor\n\n${test_table}" },
	{ path: "docs/start.adoc", text: test_start },
	{ path: "docs/task.adoc", text: test_task },
	{ path: "examples/sample/tests/specs/basic.scm", text: "" },
	{ path: "examples/sample/src/main.roc", text: "" },
	{ path: "tests/apps/fixture/tests/specs/basic.scm", text: "" },
	{ path: "tests/apps/fixture/src/main.roc", text: "" },
	{ path: "README.md", text: test_links },
	{ path: "docs/releases/0.0.3.adoc", text: "Release notes have no chapter row." },
]

test_evidence = "docs/task.adoc\t9\t9\tspecs\texamples/sample/tests/specs/basic.scm\ndocs/task.adoc\t18\t18\tstage\tscripts\n"

test_check : List(Manual.Source) -> List(Str)
test_check = |files| test_tests(files, test_evidence)

test_tests : List(Manual.Source), Str -> List(Str)
test_tests = |files, evidence| Manual.check({ files, evidence, stages: ["scripts"], tracked_specs: ["examples/sample/tests/specs/basic.scm", "tests/apps/fixture/tests/specs/basic.scm"] })

test_edit : Str, Str, Str -> List(Manual.Source)
test_edit = |path, old, new|
	test_files.map(|file| if (file.path == path) { ..file, text: file.text.replace_each(old, new) } else file)

## The chapter map in order, absent future chapters, tracked examples and a named gate stage pass.
expect test_check(test_files) == []

## The check compares include directives independently of blank lines.
expect Manual.included(test_task) == ["examples/sample/src/main.roc"] and Manual.included(test_index) == []
expect test_check(test_edit(index_path, "[leveloffset=+1]\n\ninclude::", "[leveloffset=+1]\ninclude::")) == []

## A heading with another table cannot stand in for the chapter table.
expect Manual.read_table(test_table.replace_each("Add to the manual", "Another heading")).problems == [
	"docs/conventions.adoc needs a delimited chapter table under Add to the manual.",
]

## Unknown forms and audiences name the affected row.
expect Manual.read_table(test_table.replace_each("|tutorial |author", "|guide |author").replace_each("|reference |contributor", "|reference |reader")).problems == [
	"docs/conventions.adoc's chapter row |docs/start.adoc |Start |guide |author has an unknown form.",
	"docs/conventions.adoc's chapter row |docs/conventions.adoc |Conventions |reference |reader has an unknown audience.",
]

## A malformed row and a duplicate row are both rejected.
expect Manual.read_table(test_table.replace_each("|docs/later.adoc |Do another task |how-to |author", "|docs/bad.adoc\n|docs/start.adoc |Start |tutorial |author")).problems == [
	"docs/conventions.adoc's chapter row |docs/bad.adoc needs four cells.",
	"docs/conventions.adoc's chapter table declares docs/start.adoc twice.",
]

## Audience order and form order are checked independently.
expect {
	form_order = test_table.replace_each("|tutorial |author", "|reference |author")
	audience_order = test_table.replace_each("|tutorial |author", "|tutorial |contributor")
	problem = "docs/conventions.adoc's chapter row for docs/task.adoc is out of audience and form order."
	Manual.read_table(form_order).problems == [problem] and Manual.read_table(audience_order).problems == [problem]
}

## A present chapter requires a map row.
expect test_check(test_files.append({ path: "docs/orphan.adoc", text: "= Orphan\n" })) == [
	"docs/orphan.adoc needs a row in docs/conventions.adoc's Add to the manual table.",
]

## The heading and both labels must match the chapter table.
expect test_check(test_edit("docs/start.adoc", test_start, "= Begin\n:form: how-to\n\nAn introduction.")) == [
	"docs/start.adoc needs the chapter title Start from the chapter table.",
	"docs/start.adoc needs the :form: from the chapter table.",
	"docs/start.adoc needs the :audience: from the chapter table.",
]

## The space after a chapter header is not chapter content.
expect test_check(test_edit("docs/start.adoc", "An introduction.", "  \n\t")) == [
	"docs/start.adoc needs text after its header.",
]

## Missing, duplicate, out-of-order and misconfigured chapter includes fail.
expect {
	problem = ["docs/index.adoc must include each present chapter once with leveloffset=+1 in chapter table order."]
	start = "include::start.adoc[leveloffset=+1]"
	task = "include::task.adoc[leveloffset=+1]"
	test_check(test_edit(index_path, start, "")) == problem and
		test_check(test_edit(index_path, start, "${start}\n${start}")) == problem and
			test_check(test_edit(index_path, "${start}\n\n${task}", "${task}\n\n${start}")) == problem and
				test_check(test_edit(index_path, start, "include::start.adoc[]")) == problem and
					test_check(test_edit(index_path, "\nEnd.", "\ninclude::./start.adoc[leveloffset=+1]\nEnd.")) == problem
}

## Indented include directives fail the check and can be regenerated.
expect {
	directive = "include::start.adoc[leveloffset=+1]"
	indented = test_index.replace_each(directive, "  ${directive}")
	problems = test_check(test_edit(index_path, test_index, indented))
	rows = Manual.read_table(test_table).rows
	present = ["docs/conventions.adoc", "docs/start.adoc", "docs/task.adoc"]
	problems == ["docs/index.adoc must include each present chapter once with leveloffset=+1 in chapter table order."] and
		Manual.update_index(rows, { present, index: indented }) == Ok(test_index)
}

## Every top-level task section needs its own explicit id and evidence. A
## mistake is not evidence, and another section's does not count.
expect {
	id_problem = "docs/task.adoc's Try it section needs an explicit [#id]."
	problem = "docs/task.adoc's Try it section needs a [specs=\"PATH\"] or [stage=NAME] attribute."
	elsewhere = "docs/start.adoc\t7\t9\tstage\tscripts\n"
	mistake = "docs/task.adoc\t7\t9\tmistake\tWrite it well.\n"
	test_check(test_edit("docs/task.adoc", "[#try-it]", "[role=lead]")).contains(id_problem) and
		test_tests(test_files, test_evidence.replace_each("\t9\t9\t", "\t9\t18\t")) == [problem] and
			test_tests(test_files, test_evidence.split_on("\n").drop_first(1).append(elsewhere).fold("", |all, row| "${all}${row}\n")) == [problem] and
				test_tests(test_files, "${mistake}docs/task.adoc\t18\t18\tstage\tscripts\n") == ["docs/task.adoc:7: Write it well.", problem]
}

## A spec must be a tracked file of an app, and a named stage must exist, in
## a chapter of any form and before its first section.
expect {
	names = |kind, text| test_tests(test_files, "${test_evidence}docs/conventions.adoc\t5\t0\t${kind}\t${text}\n")
	names("specs", "tests/apps/fixture/tests/specs/basic.scm") == [] and
		names("specs", "examples/sample/tests/specs/missing.scm") == ["docs/conventions.adoc:5 names examples/sample/tests/specs/missing.scm, which is not a tracked app spec."] and
			names("specs", "examples/sample/src/main.roc") == ["docs/conventions.adoc:5 names examples/sample/src/main.roc, which is not a tracked app spec."] and
				names("stage", "imaginary") == ["docs/conventions.adoc:5 names the unknown gate stage imaginary."] and
					names("mistake", "Write it well.") == ["docs/conventions.adoc:5: Write it well."] and
						names("spec", "x") == ["The check cannot read \"x\" from scripts/docs.py --evidence."]
}

## An inline listing or a listing from another directory does not support a task.
expect {
	inline = test_check(test_edit("docs/task.adoc", "include::../examples/sample/src/main.roc[tag=run]", "view = {}"))
	outside = test_check(test_edit("docs/task.adoc", "include::../examples/sample/src/main.roc[tag=run]", "include::../platform/Ui.roc[]"))
	inline == outside and inline == ["docs/task.adoc:11 needs an include:: from examples/ or tests/apps/ as its Roc listing."]
}

## The xref rule reports a missing chapter and leaves heading ids to roc-docs.
expect test_check(test_edit("docs/task.adoc", "xref:start.adoc#opening", "xref:apps.adoc#opening")) == [
	"docs/task.adoc cross-references apps.adoc, which is missing from the manual.",
]

## Published links name real chapter pages, even when they give no anchor.
expect test_check(test_edit("README.md", "task.html#try-it", "apps.html#try-it")) == [
	"README.md links to apps.html, which is missing from the manual.",
]

## Published anchors must be attached explicitly to a heading.
expect {
	implicit = test_check(test_edit("README.md", "#try-it", "#_check_it"))
	paragraph = test_check(test_edit("docs/task.adoc", "[the start].", "[the start].\n\n[#paragraph]\nMore.").map(|file| if (file.path == "README.md") { ..file, text: file.text.replace_each("#try-it", "#paragraph") } else file))
	implicit == ["README.md links to task.html#_check_it, which needs an explicit [#id] on a heading."] and
		paragraph == ["README.md links to task.html#paragraph, which needs an explicit [#id] on a heading."]
}

## A source comment names the chapter heading it cites.
expect test_check(test_edit("README.md", "\"Check it\"", "\"Missing heading\"")) == [
	"README.md cites docs/task.adoc, \"Missing heading\", which is missing from the manual.",
]

## Search document rows are outside link checking, but other rows are checked.
expect {
	missing = "${site}apps.html#old"
	test_check(test_files.append({ path: "docs/search-config.tsv", text: "document\t${missing}\nother\t${missing}" })) == [
		"docs/search-config.tsv links to apps.html, which is missing from the manual.",
	]
}

## The index updater adds includes to an empty region in map order and preserves surrounding text.
expect {
	rows = Manual.read_table(test_table).rows
	present = ["docs/conventions.adoc", "docs/start.adoc", "docs/task.adoc"]
	empty = "= Manual\n\n${begin_includes}\n${end_includes}\n\nEnd.\n"
	result = Manual.update_index(rows, { present, index: empty })
	crlf_index = empty.replace_each("\n", "\r\n")
	result == Ok(test_index) and
		Manual.update_index(rows, { present, index: test_index }) == result and
			Manual.update_index(rows, { present, index: crlf_index }) == Ok(test_index.replace_each("\n", "\r\n")) and
				test_check(test_edit(index_path, test_index, result ?? "")) == []
}

## Regenerating with no present chapters leaves the markers and surrounding content.
expect {
	rows = Manual.read_table(test_table).rows
	Manual.update_index(rows, { present: [], index: test_index }) == Ok("= Manual\n\n${begin_includes}\n${end_includes}\n\nEnd.\n")
}

## Missing, repeated, reversed and prose-filled include regions are refused.
expect {
	rows = Manual.read_table(test_table).rows
	update = |index| Manual.update_index(rows, { present: [], index })
	update("= Manual\n") == Err(MissingIncludesMarker) and
		update("${begin_includes}\n${begin_includes}\n${end_includes}") == Err(MissingIncludesMarker) and
			update("${end_includes}\n${begin_includes}") == Err(MissingIncludesMarker) and
				update("${begin_includes}\nAuthor's text.\n${end_includes}") == Err(MissingIncludesMarker)
}
