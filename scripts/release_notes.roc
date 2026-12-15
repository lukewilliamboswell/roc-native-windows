#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
}

import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Stderr
import cli.Stdout

import "../docs/releases/template.adoc" as template : Str

## Render reviewed Windows release notes against the staged public assets.
##
## With no `--output`, validate the notes for `--version` (or the newest
## versioned notes in `--directory`) and print the selected version.
usage : Str
usage =
	\\usage: release_notes [-h] [--directory DIRECTORY] [--version VERSION] [--assets ASSETS]
	\\                     [--base-url BASE_URL] [--renderer RENDERER] [--output OUTPUT]
	\\                     [--roc-version ROC_VERSION] [--roc-build-version ROC_BUILD_VERSION]

help : Str
help =
	\\${usage}
	\\
	\\Render reviewed Windows release notes against the staged public assets.
	\\
	\\options:
	\\  -h, --help            show this help message and exit
	\\  --directory DIRECTORY
	\\  --version VERSION
	\\  --assets ASSETS
	\\  --base-url BASE_URL
	\\  --renderer RENDERER
	\\  --output OUTPUT
	\\  --roc-version ROC_VERSION
	\\                        Tested user-facing Roc release version (e.g. 0.1.0). Defaults to `roc version`.
	\\  --roc-build-version ROC_BUILD_VERSION
	\\                        Internal Roc compiler version used to build/bundle the platform. Defaults to `roc version`.

Options : {
	directory : Str,
	version : Str,
	assets : Str,
	base_url : Str,
	renderer : Str,
	output : Str,
	roc_version : Str,
	roc_build_version : Str,
}

default_options : Options
default_options = {
	directory: "docs/releases",
	version: "",
	assets: "",
	base_url: "",
	renderer: "",
	output: "",
	roc_version: "",
	roc_build_version: "",
}

main! = |raw_args| {
	args = raw_args.map(OsStr.display)
	options = match parse_args(if (args.first() == Ok("--")) args.drop_first(1) else args) {
		Ok(parsed) => parsed
		Err(Help) => return Stdout.line!(help)
		Err(Usage(message)) => {
			Stderr.line!("${usage}\nrelease_notes: error: ${message}")?
			return Err(Exit(2))
		}
	}
	render = [options.assets, options.base_url, options.renderer, options.output]
	if render.any(|value| !value.is_empty()) and render.any(Str.is_empty) {
		Stderr.line!("${usage}\nrelease_notes: error: rendering requires --assets, --base-url, --renderer and --output")?
		return Err(Exit(2))
	}
	match run!(options) {
		Ok({}) => Ok({})
		Err(problem) => {
			Stderr.line!("Release notes: ${problem}")?
			Err(Exit(1))
		}
	}
}

# `--name value` and `--name=value`, as argparse reads them.
parse_args : List(Str) -> Try(Options, [Help, Usage(Str)])
parse_args = |args| {
	var $options = default_options
	var $rest = args
	while !$rest.is_empty() {
		arg = $rest.first() ?? ""
		if arg == "-h" or arg == "--help" {
			return Err(Help)
		}
		(name, value, used) = match arg.split_first("=") {
			Ok({ before, after }) if before.starts_with("--") => (before, Ok(after), 1)
			_ =>
				match $rest.get(1) {
					Ok(next) if !next.starts_with("-") or next == "-" => (arg, Ok(next), 2)
					_ => (arg, Err(Missing), 1)
				}
		}
		$rest = $rest.drop_first(used)
		value_str = match value {
			Ok(text) => text
			Err(Missing) =>
				if known_option(name) {
					return Err(Usage("argument ${name}: expected one argument"))
				} else {
					return Err(Usage("unrecognized arguments: ${arg}"))
				}
		}
		$options = match name {
			"--directory" => { ..$options, directory: value_str }
			"--version" => { ..$options, version: value_str }
			"--assets" => { ..$options, assets: value_str }
			"--base-url" => { ..$options, base_url: value_str }
			"--renderer" => { ..$options, renderer: value_str }
			"--output" => { ..$options, output: value_str }
			"--roc-version" => { ..$options, roc_version: value_str }
			"--roc-build-version" => { ..$options, roc_build_version: value_str }
			_ => return Err(Usage("unrecognized arguments: ${arg}"))
		}
	}
	Ok($options)
}

known_option = |name| ["--directory", "--version", "--assets", "--base-url", "--renderer", "--output", "--roc-version", "--roc-build-version"].contains(name)

## Text as read on any checkout: a Windows checkout may have CRLF line
## endings, which the notes' checks must not see.
lf_newlines : Str -> Str
lf_newlines = |text| text.replace_each("\r\n", "\n")

expect lf_newlines("= roc-native-windows 0.3.0\r\n\r\nBody\r\n") == "= roc-native-windows 0.3.0\n\nBody\n"

run! : Options => Try({}, Str)
run! = |options| {
	names = list_names!(options.directory)?
	version = select_version(names.keep_if(|(_, kind)| kind != Missing).map(|(name, _)| name), options.directory, options.version)?
	path = "${options.directory}/${version}.adoc"
	source = match Path.read_utf8!(Path.utf8(path)) {
		Ok(text) if Path.is_file!(Path.utf8(path)) ?? Bool.False => lf_newlines(text)
		_ => return Err("Missing release notes: ${path}")
	}
	_ = read_notes(source, path, version)?
	if options.output.is_empty() {
		return Stdout.line!(version).map_err(Str.inspect)
	}
	if !options.base_url.starts_with("https://") or last_segment(options.base_url) != version {
		return Err("Release base URL must be HTTPS and end with the selected version")
	}
	detected = if options.roc_version.is_empty() or options.roc_build_version.is_empty() {
		Cmd.new("roc").arg("version").capture!().map_ok(Str.trim).map_err(|error| "roc version: ${Str.inspect(error)}")?
	} else {
		""
	}
	compiler = if (options.roc_version.is_empty()) detected else options.roc_version
	build_compiler = if (options.roc_build_version.is_empty()) detected else options.roc_build_version
	asset_entries = list_names!(options.assets)?
	assets = asset_entries.keep_if(|(_, kind)| kind == File).map(|(name, _)| name)
	resolved = resolve(source, version, assets, options.base_url, compiler, Ok(build_compiler))?
	workspace = Env.create_temp_dir_with_prefix!("windows-release-notes-") ? |error| "Could not create a temporary directory: ${Str.inspect(error)}"
	result = render!(workspace, resolved, version, options)
	Path.delete_all!(workspace) ?? {}
	result
}

render! : Path.Path, Str, Str, Options => Try({}, Str)
render! = |workspace, resolved, version, options| {
	docs = workspace.join("docs")
	Path.create_dir!(docs) ? |error| Str.inspect(error)
	Path.write_utf8!(docs.join("notes.adoc"), resolved) ? |error| Str.inspect(error)
	arguments = ["prepare", "--workspace", workspace.display(), "--entrypoint", "notes.adoc", "--output-directory", "prepared", "--docs-version", version]
	ran = Cmd.new(OsStr.from_str(options.renderer)).args(arguments.map(OsStr.from_str)).inherit_stdio().run!() ? |error| "Could not run ${options.renderer}: ${Str.inspect(error)}"
	match ran.status {
		Exited(0) => {}
		Exited(code) => return Err("Command '${Str.inspect([options.renderer].concat(arguments))}' returned non-zero exit status ${code.to_str()}.")
		Signaled(signal) => return Err("Command '${Str.inspect([options.renderer].concat(arguments))}' died with signal ${signal.to_str()}.")
	}
	markdown = Path.read_utf8!(workspace.join("prepared").join("pages").join("notes.md")).map_ok(lf_newlines) ? |error| Str.inspect(error)
	body = github_body(markdown, version)?
	Path.write_utf8!(Path.utf8(options.output), body) ? |error| Str.inspect(error)
	Ok({})
}

# The entries of a directory with whether each is a regular file.
list_names! : Str => Try(List((Str, [File, Other, Missing])), Str)
list_names! = |directory| {
	entries = Path.list!(Path.utf8(directory)) ? |error| "Could not list ${directory}: ${Str.inspect(error)}"
	var $names = []
	for path in entries {
		name = Path.filename(path).map_ok(Path.display) ?? ""
		kind = match Path.type!(path) {
			Ok(IsFile) => File
			Ok(_) => Other
			Err(_) => Missing
		}
		$names = $names.append((name, kind))
	}
	Ok($names)
}

last_segment = |text| match text.split_last("/") {
	Ok({ after, .. }) => after
	Err(NotFound) => text
}

## Release versions: MAJOR.MINOR.PATCH with an optional dotted prerelease.
VersionKey : { core : List(Str), release : Bool, prerelease : List([Numeric(Str), Alpha(Str)]) }

version_key : Str -> Try(VersionKey, Str)
version_key = |version| {
	invalid = Err("Invalid release version: ${version}")
	(core_text, suffix) = match version.split_first("-") {
		Ok({ before, after }) => (before, Ok(after))
		Err(NotFound) => (version, Err(NoSuffix))
	}
	core = core_text.split_on(".")
	if core.len() != 3 or !core.all(is_number) {
		return invalid
	}
	match suffix {
		Err(NoSuffix) => Ok({ core, release: Bool.True, prerelease: [] })
		Ok(text) => {
			parts = text.split_on(".")
			if !parts.all(|part| !part.is_empty() and part.to_utf8().all(|byte| is_alphanumeric(byte) or byte == '-')) {
				return invalid
			}
			var $prerelease = []
			for part in parts {
				if part.to_utf8().all(is_digit) {
					if part.count_utf8_bytes() > 1 and part.starts_with("0") {
						return Err("Invalid numeric prerelease identifier: ${part}")
					}
					$prerelease = $prerelease.append(Numeric(part))
				} else {
					$prerelease = $prerelease.append(Alpha(part))
				}
			}
			Ok({ core, release: Bool.False, prerelease: $prerelease })
		}
	}
}

is_version = |text| version_key(text).is_ok() or version_shape(text)

# Whether the text has the shape of a version, even one whose numeric
# prerelease identifier `version_key` rejects.
version_shape = |text| {
	(core, suffix) = match text.split_first("-") {
		Ok({ before, after }) => (before, Ok(after))
		Err(NotFound) => (text, Err(NoSuffix))
	}
	parts = core.split_on(".")
	parts.len() == 3 and parts.all(is_number) and match suffix {
		Err(NoSuffix) => Bool.True
		Ok(rest) => rest.split_on(".").all(|part| !part.is_empty() and part.to_utf8().all(|byte| is_alphanumeric(byte) or byte == '-'))
	}
}

# `0|[1-9][0-9]*`
is_number = |text| {
	bytes = text.to_utf8()
	!bytes.is_empty() and bytes.all(is_digit) and (bytes.len() == 1 or bytes.first() != Ok('0'))
}

is_digit = |byte| byte >= '0' and byte <= '9'

is_lower = |byte| byte >= 'a' and byte <= 'z'

is_alphanumeric = |byte| is_digit(byte) or is_lower(byte) or (byte >= 'A' and byte <= 'Z')

# Numbers without leading zeros order by length, then digit by digit.
compare_numbers : Str, Str -> [Before, Same, After]
compare_numbers = |a, b| {
	(la, lb) = (a.count_utf8_bytes(), b.count_utf8_bytes())
	if la < lb {
		Before
	} else if la > lb {
		After
	} else {
		compare_text(a, b)
	}
}

compare_text : Str, Str -> [Before, Same, After]
compare_text = |a, b| compare_bytes(a.to_utf8(), b.to_utf8())

compare_bytes : List(U8), List(U8) -> [Before, Same, After]
compare_bytes = |a, b| {
	var $index = 0
	while $index < a.len() and $index < b.len() {
		x = a.get($index) ?? 0
		y = b.get($index) ?? 0
		if x < y {
			return Before
		} else if x > y {
			return After
		}
		$index = $index + 1
	}
	if a.len() < b.len() {
		Before
	} else if a.len() > b.len() {
		After
	} else {
		Same
	}
}

compare_keys : VersionKey, VersionKey -> [Before, Same, After]
compare_keys = |a, b| {
	for (x, y) in a.core.map2(b.core, |x, y| (x, y)) {
		order = compare_numbers(x, y)
		if order != Same {
			return order
		}
	}
	if a.release != b.release {
		return if (a.release) After else Before
	}
	var $index = 0
	while $index < a.prerelease.len() and $index < b.prerelease.len() {
		order = match (a.prerelease.get($index) ?? Alpha(""), b.prerelease.get($index) ?? Alpha("")) {
			(Numeric(x), Numeric(y)) => compare_numbers(x, y)
			(Numeric(_), Alpha(_)) => Before
			(Alpha(_), Numeric(_)) => After
			(Alpha(x), Alpha(y)) => compare_text(x, y)
		}
		if order != Same {
			return order
		}
		$index = $index + 1
	}
	compare_numbers(a.prerelease.len().to_str(), b.prerelease.len().to_str())
}

## The requested version, or the newest `VERSION.adoc` among the names.
select_version : List(Str), Str, Str -> Try(Str, Str)
select_version = |names, directory, requested| {
	if !requested.is_empty() {
		_ = version_key(requested)?
		return Ok(requested)
	}
	var $best = Err(NoneYet)
	for name in names {
		stem = name.drop_suffix(".adoc")
		if name.ends_with(".adoc") and !name.starts_with(".") and is_version(stem) {
			key = version_key(stem)?
			$best = match $best {
				Ok((_, best_key)) if compare_keys(key, best_key) != After => $best
				_ => Ok((stem, key))
			}
		}
	}
	match $best {
		Ok((version, _)) => Ok(version)
		Err(NoneYet) => Err("No versioned notes found in ${directory}")
	}
}

required_markers = ["{platform-url}", "{cli-url}", "{roc-version}"]

optional_markers = ["{examples-url}", "{checksums-url}", "{roc-release-url}", "{roc-build-version}"]

metadata_markers = ["{roc-version}", "{roc-release-url}", "{roc-build-version}"]

## Check reviewed notes: their title, no author prompts or directives that
## need other files, closed source blocks and only known bindings.
read_notes : Str, Str, Str -> Try(Str, Str)
read_notes = |source, path, version| {
	title = match source.split_first("\n") {
		Ok({ before, .. }) => before
		Err(NotFound) => source
	}
	expected = "= roc-native-windows ${version}"
	if title != expected {
		return Err("${path} must open with ${py_repr(expected)}")
	}
	var $fenced = Bool.False
	for line in split_lines(source) {
		if line == "----" {
			$fenced = !$fenced
		} else if !$fenced and (is_directive(line) or has_word(line, "include::") or has_word(line, "xref:")) {
			return Err("${path} contains an author prompt or a non-standalone directive")
		}
	}
	if $fenced {
		return Err("${path} has an unclosed source block")
	}
	found = unique(markers(source))
	unknown = sort_text(found.drop_if(|marker| required_markers.contains(marker) or optional_markers.contains(marker)))
	missing = sort_text(required_markers.drop_if(|marker| found.contains(marker)))
	if !unknown.is_empty() or !missing.is_empty() {
		return Err("${path} has unknown bindings ${py_list(unknown)} or missing bindings ${py_list(missing)}")
	}
	Ok(source)
}

is_directive = |line| {
	trimmed = line.trim_start()
	["//", ":", "ifdef::", "ifndef::", "endif::", "ifeval::"].any(|prefix| trimmed.starts_with(prefix))
}

# Whether `word` occurs in the line after a non-word character or at its start,
# as `\bword` matches. Bytes outside ASCII count as non-word characters.
has_word : Str, Str -> Bool
has_word = |line, word| {
	var $before = []
	var $rest = line
	while $rest.contains(word) {
		match $rest.split_first(word) {
			Ok({ before, after }) => {
				$before = $before.concat(before.to_utf8())
				previous = $before.last()
				boundary = match previous {
					Ok(byte) => !(is_alphanumeric(byte) or byte == '_')
					Err(ListWasEmpty) => Bool.True
				}
				if boundary {
					return Bool.True
				}
				$before = $before.concat(word.to_utf8())
				$rest = after
			}
			Err(NotFound) => return Bool.False
		}
	}
	Bool.False
}

## Lines as Python's `str.splitlines` gives them for LF and CRLF text.
split_lines : Str -> List(Str)
split_lines = |text| {
	lines = text.split_on("\n").map(|line| line.drop_suffix("\r"))
	if (text.ends_with("\n")) lines.drop_last(1) else lines
}

## Every `{name-url}` and `{name-version}` binding, in order.
markers : Str -> List(Str)
markers = |text| {
	bytes = text.to_utf8()
	var $found = []
	var $index = 0
	while $index < bytes.len() {
		if bytes.get($index) == Ok('{') and is_lower(bytes.get($index + 1) ?? 0) {
			var $end = $index + 2
			while is_name_byte(bytes.get($end) ?? 0) {
				$end = $end + 1
			}
			name = bytes.sublist({ start: $index + 1, len: $end - $index - 1 })
			if bytes.get($end) == Ok('}') and (name.ends_with("-url".to_utf8()) or name.ends_with("-version".to_utf8())) {
				$found = $found.append(Str.from_utf8_lossy(bytes.sublist({ start: $index, len: $end - $index + 1 })))
				$index = $end + 1
			} else {
				$index = $index + 1
			}
		} else {
			$index = $index + 1
		}
	}
	$found
}

is_name_byte = |byte| is_lower(byte) or is_digit(byte) or byte == '-'

unique : List(Str) -> List(Str)
unique = |items| items.fold([], |kept, item| if (kept.contains(item)) kept else kept.append(item))

sort_text : List(Str) -> List(Str)
sort_text = |items| items.sort_with(compare_text)

# Python's `repr` of a string.
py_repr : Str -> Str
py_repr = |text| {
	quote = if (text.contains("'") and !text.contains("\"")) "\"" else "'"
	escaped = text
		.replace_each("\\", "\\\\")
		.replace_each("\n", "\\n")
		.replace_each("\r", "\\r")
		.replace_each("\t", "\\t")
	"${quote}${if (quote == "'") escaped.replace_each("'", "\\'") else escaped}${quote}"
}

py_list : List(Str) -> Str
py_list = |items| "[${Str.join_with(items.map(py_repr), ", ")}]"

## The one staged bundle named PREFIX, then a 43 or 44 character content hash.
unique_bundle : List(Str), Str -> Try(Str, Str)
unique_bundle = |names, prefix| {
	matches = names.keep_if(
		|name| {
			hash = name.drop_suffix(".tar.zst").drop_prefix(prefix)
			name.starts_with(prefix) and name.ends_with(".tar.zst") and [43, 44].contains(hash.count_utf8_bytes()) and
				hash.to_utf8().all(is_alphanumeric) and
					name.count_utf8_bytes() == prefix.count_utf8_bytes() + hash.count_utf8_bytes() + 8
		},
	)
	match matches {
		[name] => Ok(name)
		_ => Err("Expected exactly one staged bundle with prefix ${py_repr(prefix)}")
	}
}

## The Roc version from `roc version` output, or a version given as is.
parse_compiler_version : Str -> Try(Str, Str)
parse_compiler_version = |compiler| {
	value = compiler.trim().drop_prefix("Roc compiler version ")
	if value.is_empty() or !value.to_utf8().all(|byte| is_alphanumeric(byte) or ['.', '_', '-'].contains(byte)) {
		return Err("Unexpected roc version output: ${py_repr(compiler)}")
	}
	Ok(value)
}

roc_release_url : Str -> Str
roc_release_url = |roc_version|
	if roc_version.starts_with("nightly-") {
		"https://github.com/roc-lang/nightlies/releases/tag/${roc_version}"
	} else {
		"https://github.com/roc-lang/roc/releases/tag/${roc_version}"
	}

## Bind the notes to the staged asset URLs and the Roc versions. Without a
## build compiler, the platform was built with the tested one.
resolve : Str, Str, List(Str), Str, Str, Try(Str, [SameCompiler]) -> Try(Str, Str)
resolve = |source, version, assets, base_url, compiler, build_compiler| {
	roc_version = parse_compiler_version(compiler)?
	build_version = match build_compiler {
		Ok(text) => parse_compiler_version(text)?
		Err(SameCompiler) => roc_version
	}
	bundle_version = version.replace_each(".", "_")
	var $text = source
	for marker in unique(markers(source)).drop_if(|marker| metadata_markers.contains(marker)) {
		name = match marker {
			"{platform-url}" => unique_bundle(assets, "roc-native-windows-${bundle_version}-")?
			"{cli-url}" => unique_bundle(assets, "windows-${bundle_version}-")?
			"{examples-url}" => "roc-windows-examples-${version}.zip"
			"{checksums-url}" => "SHA256SUMS"
			_ => return Err("Unknown release binding: ${marker}")
		}
		if !assets.contains(name) {
			return Err("Missing staged release asset: ${name}")
		}
		$text = $text.replace_each(marker, "${base_url}/${name}")
	}
	Ok(
		$text
			.replace_each("{roc-version}", roc_version)
			.replace_each("{roc-release-url}", roc_release_url(roc_version))
			.replace_each("{roc-build-version}", build_version),
	)
}

# A trailing ` {#id}` heading anchor removed, as the renderer writes them.
drop_heading_id : Str -> Str
drop_heading_id = |line| {
	if !line.ends_with("}") {
		return line
	}
	match line.split_last(" {#") {
		Ok({ before, after }) => {
			id = after.drop_suffix("}").to_utf8()
			if !id.is_empty() and id.all(|byte| !['{', '}', ' ', '\t', '\n', '\r', 0x0B, 0x0C].contains(byte)) {
				before
			} else {
				line
			}
		}
		Err(NotFound) => line
	}
}

leading = |line, byte| line.to_utf8().keep_while(|b| b == byte).len()

## The GitHub release body from the renderer's Markdown: the title is
## checked and dropped, and heading anchors outside code fences removed.
github_body : Str, Str -> Try(Str, Str)
github_body = |markdown, version| {
	(title, body) = match markdown.split_first("\n") {
		Ok({ before, after }) => (before, after)
		Err(NotFound) => (markdown, "")
	}
	if drop_heading_id(title) != "# roc-native-windows ${version}" {
		return Err("Prepared release notes have an unexpected title")
	}
	var $lines = []
	var $fence = 0
	for line in split_lines(body) {
		ticks = leading(line, '`')
		rest = Str.from_utf8_lossy(line.to_utf8().drop_first(ticks))
		hashes = leading(line, '#')
		$lines = $lines.append(
			if ticks >= 3 and $fence == 0 {
				$fence = ticks
				line
			} else if ticks >= 3 and ticks >= $fence and rest.trim().is_empty() {
				$fence = 0
				line
			} else if $fence == 0 and hashes >= 1 and hashes <= 6 and line.to_utf8().get(hashes) == Ok(' ') {
				drop_heading_id(line)
			} else {
				line
			},
		)
	}
	result = Str.join_with($lines, "\n").trim()
	if $fence != 0 or result.is_empty() or !markers(result).is_empty() {
		return Err("Prepared release notes are empty, have an unclosed fence, or retain a release placeholder")
	}
	Ok("${result}\n")
}

# Regression checks for the release notes staging contract.

note_source =
	\\= roc-native-windows 0.0.1
	\\
	\\Built with {roc-version}.
	\\
	\\[source,roc]
	\\----
	\\app [main, native] { pf: platform "{platform-url}" }
	\\----
	\\
	\\[source,powershell]
	\\----
	\\$tool = '{cli-url}'
	\\----
	\\

# Selects the version numerically and ignores the template.
expect select_version(["0.0.1.adoc", "template.adoc", "0.0.9.adoc", "0.0.10-rc.2.adoc", "0.0.10-rc.10.adoc"], "notes", "") == Ok("0.0.10-rc.10")
expect select_version(["0.0.1.adoc", "template.adoc", "0.0.9.adoc", "0.0.10-rc.2.adoc", "0.0.10-rc.10.adoc", "0.0.10.adoc"], "notes", "") == Ok("0.0.10")
expect select_version(["0.0.1.adoc", "0.0.10.adoc"], "notes", "0.0.1") == Ok("0.0.1")
expect select_version(["template.adoc"], "notes", "") == Err("No versioned notes found in notes")
expect select_version([], "notes", "latest") == Err("Invalid release version: latest")
expect select_version(["0.0.1-01.adoc"], "notes", "") == Err("Invalid numeric prerelease identifier: 01")
expect select_version(["1.0.0-alpha.adoc", "1.0.0-alpha.1.adoc", "1.0.0-alpha.beta.adoc", "1.0.0-beta.11.adoc", "1.0.0-beta.2.adoc"], "n", "") == Ok("1.0.0-beta.11")
expect select_version(["1.0.0-alpha.adoc", "1.0.0-alpha.1.adoc"], "n", "") == Ok("1.0.0-alpha.1")
expect select_version(["1.0.0-alpha.1.adoc", "1.0.0-alpha.beta.adoc"], "n", "") == Ok("1.0.0-alpha.beta")
expect select_version(["9.9.9.adoc", "10.0.0.adoc"], "n", "") == Ok("10.0.0")

# Requires reviewed source and known bindings.
expect read_notes(note_source, "notes/0.0.1.adoc", "0.0.1") == Ok(note_source)
expect read_notes(note_source.replace_each("0.0.1", "0.0.2"), "n", "0.0.1") == Err("n must open with '= roc-native-windows 0.0.1'")
expect read_notes(note_source.replace_each("{cli-url}", "{other-url}"), "n", "0.0.1") == Err("n has unknown bindings ['{other-url}'] or missing bindings ['{cli-url}']")
expect read_notes("${note_source}\n// author prompt\n", "n", "0.0.1") == Err("n contains an author prompt or a non-standalone directive")
expect read_notes("${note_source}\nSee xref:other.adoc[].\n", "n", "0.0.1") == Err("n contains an author prompt or a non-standalone directive")
expect read_notes("${note_source}\n----\n// in a block\n----\n", "n", "0.0.1").is_ok()
expect read_notes(note_source.drop_suffix("----\n"), "n", "0.0.1") == Err("n has an unclosed source block")

expect markers("{a-url}{b-version}{-url}{c-url {d_url} {e-url}x") == ["{a-url}", "{b-version}", "{e-url}"]
expect has_word("see include::x[]", "include::") and !has_word("seeinclude::x[]", "include::") and has_word("include::x", "include::")

platform_fixture = "roc-native-windows-0_0_1-${Str.repeat("P", 43)}.tar.zst"

cli_fixture = "windows-0_0_1-${Str.repeat("C", 43)}.tar.zst"

base_fixture = "https://example.test/releases/download/0.0.1"

# Binds exact staged assets.
expect resolve("${note_source}{examples-url}", "0.0.1", [platform_fixture, cli_fixture], base_fixture, "Roc compiler version 0.1.0", Err(SameCompiler)) == Err("Missing staged release asset: roc-windows-examples-0.0.1.zip")
expect {
	rendered = resolve(note_source, "0.0.1", [platform_fixture, cli_fixture], base_fixture, "Roc compiler version nightly-2026-11-26-890d6c8", Err(SameCompiler)) ?? ""
	rendered.contains("${base_fixture}/${platform_fixture}") and rendered.contains("${base_fixture}/${cli_fixture}") and rendered.contains("Built with nightly-2026-11-26-890d6c8.")
}
expect resolve("${note_source}{checksums-url}", "0.0.1", [platform_fixture, cli_fixture], base_fixture, "Roc compiler version 0.1.0", Err(SameCompiler)) == Err("Missing staged release asset: SHA256SUMS")
expect resolve(note_source, "0.0.1", [platform_fixture, cli_fixture, cli_fixture.replace_each("C", "D")], base_fixture, "Roc compiler version 0.1.0", Err(SameCompiler)) == Err("Expected exactly one staged bundle with prefix 'windows-0_0_1-'")

# Removes renderer headings without touching code.
prepared_fixture =
	\\# roc-native-windows 0.0.1 {#title}
	\\
	\\## Getting started {#getting-started}
	\\
	\\```powershell
	\\# Keep this {#example}
	\\roc run windows init my-player
	\\```
	\\

expect {
	body = github_body(prepared_fixture, "0.0.1") ?? ""
	body.starts_with("## Getting started\n") and body.contains("# Keep this {#example}") and body.contains("roc run windows init my-player")
}
expect github_body(prepared_fixture, "0.0.2") == Err("Prepared release notes have an unexpected title")
expect github_body("${prepared_fixture}```\n", "0.0.1").is_err()

# Resolves a versioned Roc release and the nightly that built the platform.
expect {
	authored = "${Str.join_with(split_lines(template).drop_if(|line| line.trim_start().starts_with("//")), "\n").replace_each("<version>", "0.4.0")}\n"
	platform_name = "roc-native-windows-0_4_0-${Str.repeat("P", 43)}.tar.zst"
	cli = "windows-0_4_0-${Str.repeat("C", 43)}.tar.zst"
	base = "https://example.test/releases/download/0.4.0"
	source = read_notes(authored, "n", "0.4.0") ?? ""
	rendered = resolve(source, "0.4.0", [platform_name, cli, "roc-windows-examples-0.4.0.zip"], base, "0.1.0", Ok("Roc compiler version nightly-2026-11-26-890d6c8")) ?? ""
	rendered.contains("roc install windows '${base}/${cli}'") and
		rendered.contains("${base}/roc-windows-examples-0.4.0.zip") and
			rendered.contains("Tested with Roc `0.1.0`") and
				rendered.contains("https://github.com/roc-lang/roc/releases/tag/0.1.0[Download Roc 0.1.0]") and
					rendered.contains("built with Roc `nightly-2026-11-26-890d6c8`") and
						resolve(source, "0.4.0", [platform_name, cli, "roc-windows-examples-0.4.0.zip"], base, "unexpected version output", Err(SameCompiler)) == Err("Unexpected roc version output: 'unexpected version output'")
}
expect roc_release_url("nightly-2026-11-26-890d6c8") == "https://github.com/roc-lang/nightlies/releases/tag/nightly-2026-11-26-890d6c8"
expect parse_args(["--version", "0.1.0", "--directory=notes"]).map_ok(|options| (options.version, options.directory)) == Ok(("0.1.0", "notes"))
expect parse_args(["--version"]) == Err(Usage("argument --version: expected one argument"))
expect parse_args(["--bogus", "x"]) == Err(Usage("unrecognized arguments: --bogus"))
