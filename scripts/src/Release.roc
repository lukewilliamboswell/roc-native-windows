import Spec

## The pure decisions of the Windows release scripts: versions, release names
## and URLs, the archives' headers, generated `Bundle.roc` and `Queries.roc`,
## and the release notes.
Release := [].{

	repository : Str
	repository = "lukewilliamboswell/roc-native-windows"

	dry_run : Str
	dry_run = "0.0.1-dryrun"

	version_ok : Str -> Bool
	version_ok = |version| {
		(core, suffix) = match version.split_on("-") {
			[only] => (only, Ok(""))
			[first, .. as rest] => (first, Err(Str.join_with(rest, "-")))
			[] => ("", Ok(""))
		}
		suffix_ok = match suffix {
			Ok(_) => Bool.True
			Err(text) => !text.is_empty() and text.to_utf8().all(|byte| Release.is_alnum(byte) or byte == '.' or byte == '-')
		}
		match core.split_on(".") {
			[major, minor, patch] => Release.number_ok(major) and Release.number_ok(minor) and Release.number_ok(patch) and suffix_ok
			_ => Bool.False
		}
	}

	prerelease : Str -> Bool
	prerelease = |version| version.contains("-")

	number_ok : Str -> Bool
	number_ok = |text| {
		bytes = text.to_utf8()
		!bytes.is_empty() and bytes.all(|byte| byte >= '0' and byte <= '9') and (bytes.len() == 1 or !text.starts_with("0"))
	}

	is_alnum : U8 -> Bool
	is_alnum = |byte| (byte >= '0' and byte <= '9') or (byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z')

	examples_name : Str -> Str
	examples_name = |version| "roc-windows-examples-${version}"

	fixtures_name : Str -> Str
	fixtures_name = |version| "roc-windows-fixtures-${version}"

	is_fixtures_zip : Str -> Bool
	is_fixtures_zip = |name| name.starts_with("roc-windows-fixtures-") and name.ends_with(".zip")

	archive_main : Str, Str, Str -> Try(Str, [NoPlatformPath])
	archive_main = |source, checkout_platform, url| {
		local = "platform \"${checkout_platform}\""
		if (source.contains(local)) Ok(source.replace_each(local, "platform \"${url}\"")) else Err(NoPlatformPath)
	}

	SuiteCase : { name : Str, args : List(Str), stdin : Str, stdout : Str, stderr : Str, exit_code : I32 }

	SuiteApp : { path : Str, cases : List(SuiteCase) }

	Suite : { schema_version : U64, release : Str, dependencies : List(Str), apps : List(SuiteApp) }

	SuiteError : [NoApplications, EmptyCases(Str), DuplicateCaseName({ app_path : Str, name : Str }), NonPortableSpec({ app_path : Str, spec : Str }), TooManyApps(U64), TooManyCases({ app_path : Str, count : U64 }), NonAsciiPath(Str), InvalidAppPath(Str), DuplicateAppPath(Str), EmptyCaseName(Str)]

	suite : { release : Str, dependencies : List(Str), apps : List(SuiteApp) } -> Try(Str, SuiteError)
	suite = |{ release, dependencies, apps }| {
		if apps.is_empty() {
			return Err(NoApplications)
		}
		if apps.len() > 100 {
			return Err(TooManyApps(apps.len()))
		}
		var $paths = Set.empty()
		for { path, cases } in apps {
			if !path.to_utf8().all(|byte| byte < 128) {
				return Err(NonAsciiPath(path))
			}
			match path.split_on("/") {
				["examples", name, "src", "main.roc"] if !name.is_empty() and name != "." and name != ".." and name.to_utf8().all(|byte| Release.is_alnum(byte) or byte == '-' or byte == '_' or byte == '.') => {}
				_ => return Err(InvalidAppPath(path))
			}
			if $paths.contains(path) {
				return Err(DuplicateAppPath(path))
			}
			$paths = $paths.insert(path)
			if cases.is_empty() {
				return Err(EmptyCases(path))
			}
			if cases.len() > 100 {
				return Err(TooManyCases({ app_path: path, count: cases.len() }))
			}
			var $names = Set.empty()
			for { name, .. } in cases {
				if name.is_empty() {
					return Err(EmptyCaseName(path))
				}
				if $names.contains(name) {
					return Err(DuplicateCaseName({ app_path: path, name }))
				}
				$names = $names.insert(name)
			}
		}
		document : Suite
		document = { schema_version: 1, release, dependencies, apps }
		Ok("${Json.to_str(document)}\n")
	}

	describe_suite_error : SuiteError -> Str
	describe_suite_error = |error| match error {
		NoApplications => "the suite has no example apps"
		EmptyCases(app_path) => "${app_path} has no portable test specs"
		DuplicateCaseName({ app_path, name }) => "${app_path} has duplicate case ${name}"
		NonPortableSpec({ app_path, spec }) => "${app_path} has a non-portable spec ${spec}"
		TooManyApps(count) => "the suite has ${count.to_str()} apps (limit 100)"
		TooManyCases({ app_path, count }) => "${app_path} has ${count.to_str()} cases (limit 100)"
		NonAsciiPath(path) => "${path} must use an ASCII path"
		InvalidAppPath(path) => "${path} must be an app under examples/<name>/src/main.roc"
		DuplicateAppPath(path) => "${path} is already in the suite"
		EmptyCaseName(path) => "${path} has a case with an empty name"
	}

	declared_bundle : Str, Str -> Try(Str, [NoReleaseUrl])
	declared_bundle = |source, bundle|
		match source.split_on("platform \"") {
			[_, after] =>
				match after.split_on("\"") {
					[released, .. as rest] if !rest.is_empty() and released.starts_with("https://") and released.ends_with("/${bundle}") =>
						Ok(released)
					_ => Err(NoReleaseUrl)
				}
			_ => Err(NoReleaseUrl)
		}

	download_root : Str, Str -> Str
	download_root = |repo, version| "https://github.com/${repo}/releases/download/${version}"

	served_main : Str, Str, Str -> Try(Str, [NoReleaseUrl])
	served_main = |source, bundle, url|
		Release.declared_bundle(source, bundle).map_ok(|declared| source.replace_each("platform \"${declared}\"", "platform \"${url}\""))

	tool_prefix : Str -> Str
	tool_prefix = |version| "windows-${version.replace_each(".", "_")}-"

	tool_bundle : Str, Str -> Str
	tool_bundle = |version, hashed| "${Release.tool_prefix(version)}${hashed}"

	platform_bundle : List(Str) -> Try(Str, [NotOne(U64)])
	platform_bundle = |names|
		Release.one_bundle(
			names.keep_if(
				|name| {
					hash = name.drop_suffix(".tar.zst")
					bytes = hash.to_utf8()
					base58 = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz".to_utf8()
					name.ends_with(".tar.zst") and bytes.len() >= 32 and bytes.len() <= 44 and bytes.all(|byte| base58.contains(byte))
				},
			),
		)

	find_tool_bundle : List(Str) -> Try(Str, [NotOne(U64)])
	find_tool_bundle = |names| Release.one_bundle(names.keep_if(Release.is_tool_bundle))

	one_bundle : List(Str) -> Try(Str, [NotOne(U64)])
	one_bundle = |names|
		match names {
			[one] => Ok(one)
			_ => Err(NotOne(names.len()))
		}

	is_tool_bundle : Str -> Bool
	is_tool_bundle = |name| name.starts_with("windows-") and name.ends_with(".tar.zst")

	examples : List(Str) -> List({ name : Str, entry : Str })
	examples = |paths| {
		found = paths.keep_oks(
			|path|
				match path.split_on("/") {
					["examples", name, "src", "main.roc"] => Ok({ name, entry: "src/main.roc" })
					_ => Err(NotAnEntry)
				},
		)
		found.sort_with(|a, b| Release.compare_text(a.name, b.name))
	}

	templates : List({ name : Str, example : Str, about : List(Str) })
	templates = [
		{ name: "starter", example: "examples/media-player", about: ["The files `init` writes: the media-player example (`examples/media-player`),", "with its logic package, assets and tests."] },
		{ name: "simple", example: "examples/counter", about: ["The files `init --simple` writes: the counter example (`examples/counter`),", "with its specs."] },
	]

	template_dirs : List(Str)
	template_dirs = Release.templates.map(|template| template.example)

	names_own_app : Str, Str -> Try(U64, [NoLine])
	names_own_app = |example, spec| {
		name = example.split_on("/").last() ?? example
		found = spec.split_on("\n").map_with_index(|line, index| (line, index + 1)).find_first(
			|(line, _)| !line.trim().starts_with(";") and (line.contains("\"${name}\"") or line.contains(" ${name}\"")),
		)
		match found {
			Ok((_, number)) => Ok(number)
			Err(_) => Err(NoLine)
		}
	}

	scaffold : List(Str) -> List({ template : Str, path : Str, source : Str })
	scaffold = |tracked|
		Release.templates.fold(
			[],
			|found, { name, example, .. }| {
				prefix = "${example}/"
				files = tracked.keep_if(|source| source.starts_with(prefix)).map(|source| source.drop_prefix(prefix)).sort_with(Release.compare_text)
				found.concat(files.map(|path| { template: name, path, source: "${prefix}${path}" }))
			},
		)

	staged : { template : Str, path : Str, source : Str } -> Str
	staged = |file| "scaffold/${file.template}/${file.path}"

	binary : Str -> Bool
	binary = |path| [".ico", ".png", ".jpg", ".jpeg", ".pdf", ".mp3", ".mp4", ".wav", ".cso", ".ttf", ".bin", ".db", ".rgeo"].any(|ext| path.ends_with(ext))

	scaffold_contents : Str, Str, Bool -> Str
	scaffold_contents = |path, ident, is_binary|
		if is_binary {
			"Bytes(${ident})"
		} else if path.ends_with(".roc") {
			"Text(Scaffold.source(${ident}, \"#\"))"
		} else if path.ends_with(".scm") {
			"Text(Scaffold.source(${ident}, \";\"))"
		} else {
			"Text(${ident})"
		}

	development_bundle : List(Str) -> Str
	development_bundle = |tracked|
		Release.bundle_module(
			{ version: "development", platform_url: "platform/main.roc", roc_version: "development" },
			Release.scaffold(tracked).map(|file| { template: file.template, path: file.path, from: "../${file.source}" }),
		)

	release_bundle : { version : Str, platform_url : Str, roc_version : Str }, List(Str) -> Str
	release_bundle = |facts, tracked| Release.bundle_module(facts, Release.scaffold(tracked).map(|file| { template: file.template, path: file.path, from: Release.staged(file) }))

	bundle_module : { version : Str, platform_url : Str, roc_version : Str }, List({ template : Str, path : Str, from : Str }) -> Str
	bundle_module = |{ version, platform_url, roc_version }, files| {
		import_lines = files.map(|file| "import \"${file.from}\" as ${Release.alias(file.template, file.path)} : ${if (Release.binary(file.path)) "List(U8)" else "Str"}")
		lists = Release.templates.map(
			|{ name, about, .. }| {
				entries = files.keep_if(|file| file.template == name).map(|file| "\t\t{ path: \"${file.path}\", contents: ${Release.scaffold_contents(file.path, Release.alias(file.template, file.path), Release.binary(file.path))} },")
				Str.join_with([""].concat(about.map(|line| "\t## ${line}")).concat(["\t${name} : List(File)", "\t${name} = ["]).concat(entries).concat(["\t]"]), "\n")
			},
		)
		header = "# Generated from examples/media-player/scaffold.txt and examples/counter/scaffold.txt."
		body =
			\\## What this copy of the tool ships with: the release it belongs to, that
			\\## release's platform, the Roc it was tested with, and the templates `init` writes.
			\\Bundle := [].{
			\\
			\\	## A file `init` writes, by its path in the app: text, or bytes such
			\\	## as an image.
			\\	File : { path : Str, contents : [Text(Str), Bytes(List(U8))] }
			\\
			\\	## The roc-native-windows release this copy of the tool belongs to.
			\\	version : Str
			\\	version = "${version}"
			\\
			\\	## The release's platform bundle, which `init` names in the app's
			\\	## `src/main.roc`.
			\\	platform_url : Str
			\\	platform_url = "${platform_url}"
			\\
			\\	## The versioned filename prefix of the tool bundle.
			\\	tool_prefix : Str
			\\	tool_prefix = "${Release.tool_prefix(version)}"
			\\
			\\	## The Roc the release was built and tested with.
			\\	roc_version : Str
			\\	roc_version = "${roc_version}"
		Str.join_with([header, "import Scaffold"].concat(import_lines).concat(["", body]).concat(lists).concat(["}", ""]), "\n")
	}

	## SQL and schema embedded in `cli/Queries.roc`.
	query_module : Str, Str, List({ filename : Str, sql : Str }) -> Str
	query_module = |capture_schema, schema_sql, files| {
		sorted = files.sort_with(|a, b| Release.compare_text(a.filename, b.filename))
		escape_lines = |text|
			text.split_on("\n").map(
				|line| {
					escaped = line.drop_suffix("\r").replace_each("\\", "\\\\").replace_each("$", "\\u(0024)")
					"\t\\\\${escaped}"
				},
			)
		definitions = sorted.map(
			|{ filename, sql }| {
				name = filename.drop_suffix(".sql")
				"sql_${name} : Str\nsql_${name} =\n${Str.join_with(escape_lines(sql), "\n")}\n"
			},
		)
		entries = sorted.map(
			|{ filename, .. }| {
				name = filename.drop_suffix(".sql")
				"\t\t{ name: ${Str.inspect(name)}, filename: ${Str.inspect(filename)}, sql: sql_${name} },"
			},
		)
		head =
			\\# Generated from observatory/queries/ and host/src/observe/schema.sql.
			\\
			\\Queries := [].{
			\\
			\\	## The only version of a capture these queries read.
			\\	capture_schema : Str
			\\	capture_schema = ${Str.inspect(capture_schema)}
			\\
			\\	## The observatory SQLite capture schema (host/src/observe/schema.sql).
			\\	schema_sql : Str
			\\	schema_sql = schema_sql_text
			\\
			\\	Entry : { name : Str, filename : Str, sql : Str }
			\\
			\\	all : List(Entry)
			\\	all = [
		tail =
			\\	]
			\\
			\\	find : Str -> Try(Entry, [NotFound])
			\\	find = |name| Queries.all.find_first(|entry| entry.name == name).map_err(|_| NotFound)
			\\}
		schema_def = "schema_sql_text : Str\nschema_sql_text =\n${Str.join_with(escape_lines(schema_sql), "\n")}\n"
		tests =
			\\expect Queries.capture_schema == ${Str.inspect(capture_schema)}
			\\expect Queries.all.len() == ${sorted.len().to_str()}
			\\expect Queries.all.all(|entry| !entry.name.is_empty() and entry.filename == "\${entry.name}.sql" and !entry.sql.is_empty())
			\\expect Queries.find("checks").is_ok() and Queries.find("native").is_ok() and Queries.find("growth").is_ok()
			\\expect Queries.schema_sql.contains("CREATE TABLE metadata") and Queries.schema_sql.contains("CREATE TABLE transitions") and Queries.schema_sql.contains("CREATE TABLE spec_rules")
			\\
		"${head}\n${Str.join_with(entries, "\n")}\n${tail}\n\n${Str.join_with(definitions, "\n")}\n${schema_def}\n${tests}"
	}

	alias : Str, Str -> Str
	alias = |template, path| "${template}_${Str.from_utf8_lossy(path.to_utf8().map(|c| if ((c >= 'a' and c <= 'z') or (c >= '0' and c <= '9')) c else if (c >= 'A' and c <= 'Z') c + 32 else '_'))}"

	tool_files : List(Str), List(Str) -> List(Str)
	tool_files = |modules, tracked|
		["main.roc"]
			.concat(modules.drop_if(|name| name == "main.roc" or name == "Bundle.roc" or name == "test.roc" or name == "development.roc").sort_with(Release.compare_text))
			.concat(["Bundle.roc"])
			.concat(Release.scaffold(tracked).map(Release.staged))
			.concat(["LICENSE", "THIRD_PARTY_LICENSES.md"])

	platform_of : Str -> Try(Str, [NoPlatform])
	platform_of = |source|
		match source.split_on("platform \"") {
			[_, rest, ..] => rest.split_on("\"").first().map_err(|_| NoPlatform)
			_ => Err(NoPlatform)
		}

	highest : List(Str) -> Try(Str, [NoNotes])
	highest = |files| {
		versions = files.keep_if(|name| name.ends_with(".adoc")).map(|name| name.drop_suffix(".adoc")).keep_if(Release.version_ok)
		match versions.sort_with(Release.compare_versions).last() {
			Ok(found) => Ok(found)
			Err(_) => Err(NoNotes)
		}
	}

	compare_versions : Str, Str -> [Before, Same, After]
	compare_versions = |a, b| {
		key = |version| {
			(core, suffix) = match version.split_on("-") {
				[only] => (only, "")
				[first, .. as rest] => (first, Str.join_with(rest, "-"))
				[] => ("", "")
			}
			numbers = core.split_on(".").map(|part| U64.from_str(part) ?? 0)
			(numbers, suffix)
		}
		(an, asuf) = key(a)
		(bn, bsuf) = key(b)
		match Release.compare_numbers(an, bn) {
			Same =>
				if asuf == bsuf {
					Same
				} else if asuf.is_empty() {
					After
				} else if bsuf.is_empty() {
					Before
				} else {
					Release.compare_text(asuf, bsuf)
				}
			other => other
		}
	}

	compare_numbers : List(U64), List(U64) -> [Before, Same, After]
	compare_numbers = |a, b|
		match (a, b) {
			([], []) => Same
			([], _) => Before
			(_, []) => After
			([x, .. as xs], [y, .. as ys]) => if (x < y) Before else if (x > y) After else Release.compare_numbers(xs, ys)
		}

	compare_text : Str, Str -> [Before, Same, After]
	compare_text = |a, b| Release.compare_numbers(a.to_utf8().map(U8.to_u64), b.to_utf8().map(U8.to_u64))

	bump_plan : Str, Str -> Try([FirstRelease, NewBoundary, Compare], [NotAfter])
	bump_plan = |version, latest|
		if latest.is_empty() {
			Ok(FirstRelease)
		} else if Release.compare_versions(version, latest) != After {
			Err(NotAfter)
		} else if Release.compare_numbers(Release.boundary(version), Release.boundary(latest)) == After {
			Ok(NewBoundary)
		} else {
			Ok(Compare)
		}

	boundary : Str -> List(U64)
	boundary = |version| {
		numbers = Release.number_part(version).split_on(".").map(|part| U64.from_str(part) ?? 0)
		match numbers {
			[0, 0, patch, ..] => [0, 0, patch]
			[0, minor, ..] => [0, minor]
			[major, ..] => [major]
			[] => []
		}
	}

	number_part : Str -> Str
	number_part = |version| version.split_on("-").first() ?? version
}

expect Release.version_ok("0.1.0") and Release.version_ok("0.2.0-rc1") and !Release.version_ok("v0.1.0")
expect Release.bump_plan("0.1.0", "") == Ok(FirstRelease)
expect Release.bump_plan("0.2.0", "0.1.3") == Ok(NewBoundary)
expect Release.bump_plan("0.1.4", "0.1.3") == Ok(Compare)
expect Release.bump_plan("0.1.0", "0.2.0") == Err(NotAfter)
expect Release.tool_bundle("0.2.0-rc.1", "Abc.tar.zst") == "windows-0_2_0-rc_1-Abc.tar.zst" and Release.is_tool_bundle("windows-Abc.tar.zst")
