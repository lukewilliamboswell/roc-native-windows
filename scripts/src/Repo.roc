import BuildProfile
import Facade
import Icon
import Meta
import Spec

## The pure decisions of the check script: which files are formatted, how
## stages are chosen, how package pins agree and how results print.
Repo := [].{

	## The check's stages, in the order a full run takes them.
	stages : List(Str)
	stages = ["pins", "engine", "fmt", "scripts", "specs", "manual", "glue", "build", "tool", "host-tests", "test", "star", "examples", "fixtures", "bench", "models", "matrix", "bundle"]

	Tier : [Full, Smoke, Bench]

	profile : BuildProfile.Profile
	profile = Dev

	## What a smoke run leaves out: a whole stage, or part of one it runs.
	smoke_omits : List({ stage : Str, part : [Whole, Part], what : Str })
	smoke_omits = [
		{ stage: "build", part: Part, what: "cross-target ARM64 builds and optimized PE import audits" },
		{ stage: "host-tests", part: Part, what: "release host benchmarks and loom checks" },
		{ stage: "star", part: Part, what: "the 10,000-run campaigns and the growth ceilings" },
		{ stage: "examples", part: Part, what: "native scenario execution and observatory checks" },
		{ stage: "bench", part: Whole, what: "the stress benches at each of their sizes" },
		{ stage: "models", part: Part, what: "20,000 samples a model (20 here) and the validation of recordings" },
		{ stage: "matrix", part: Whole, what: "every --opt, --specialize and Windows target" },
		{ stage: "bundle", part: Whole, what: "the platform bundle and an author's first steps" },
	]

	needs_build : Tier -> List(Str)
	needs_build = |tier| {
		runs = ["examples", "fixtures", "bench", "matrix", "bundle"]
		if (tier == Full) runs else runs.append("test")
	}

	smoke_stages : List(Str)
	smoke_stages = Repo.stages.drop_if(|stage| Repo.smoke_omits.any(|omit| omit.stage == stage and omit.part == Whole))

	bench_stages : List(Str)
	bench_stages = ["host-tests", "star", "bench", "models"]

	shares_programs : List(Str) -> Bool
	shares_programs = |chosen| chosen.any(|stage| ["build", "test", "examples", "fixtures", "bench", "models"].contains(stage))

	not_run : Tier, List(Str) -> List(Str)
	not_run = |tier, ran|
		Repo.stages.map(
			|stage| {
				omits = if (tier == Smoke) Repo.smoke_omits.keep_if(|omit| omit.stage == stage) else []
				part = tier == Bench and ran.contains(stage) and stage != "bench"
				if part {
					["${stage}: what a smoke run does"]
				} else if !ran.contains(stage) {
					["${stage}: all of it"]
				} else {
					omits.map(|omit| "${stage}: ${omit.what}")
				}
			},
		).join()

	Selection : { stages : List(Str), update : Bool, tier : Tier }

	selection : List(Str) -> Try(Selection, [Unknown(Str), NotInTier({ stage : Str, tier : Tier }), TwoTiers, TierUpdate])
	selection = |args| {
		update = args.contains("--update")
		tier = match (args.contains("--smoke"), args.contains("--bench")) {
			(True, True) => return Err(TwoTiers)
			(True, False) => Smoke
			(False, True) => Bench
			(False, False) => Full
		}
		named = args.drop_if(|arg| ["--", "--update", "--smoke", "--bench"].contains(arg))
		available = Repo.stages_of(tier)
		if tier != Full and update {
			return Err(TierUpdate)
		}
		match named.find_first(|arg| !Repo.stages.contains(arg)) {
			Ok(unknown) => return Err(Unknown(unknown))
			Err(_) => {}
		}
		match named.find_first(|arg| !available.contains(arg)) {
			Ok(stage) => Err(NotInTier({ stage, tier }))
			Err(_) => {
				wanted = if (named.is_empty()) available else named
				built = tier != Full and wanted.any(|stage| Repo.needs_build(tier).contains(stage))
				Ok({ stages: Repo.stages.keep_if(|stage| wanted.contains(stage) or (built and stage == "build")), update, tier })
			}
		}
	}

	stages_of : Tier -> List(Str)
	stages_of = |tier| match tier {
		Full => Repo.stages
		Smoke => Repo.smoke_stages
		Bench => Repo.bench_stages
	}

	times : List({ stage : Str, ms : U64 }) -> List(Str)
	times = |spent| {
		total = spent.fold(0, |sum, { ms, .. }| sum + ms)
		row = |name, ms| {
			share = if (total == 0) 0 else ms * 100 // total
			"  ${name}${Str.repeat(" ", 12 - name.count_utf8_bytes())}${Repo.left_pad(Repo.minutes(ms), 8)}${Repo.left_pad("${share.to_str()}%", 6)}"
		}
		spent.map(|{ stage, ms }| row(stage, ms)).append(row("total", total))
	}

	minutes : U64 -> Str
	minutes = |ms| {
		seconds = ms // 1000
		if seconds < 60 {
			"${seconds.to_str()}.${(ms % 1000 // 100).to_str()}s"
		} else {
			rest = seconds % 60
			pad = if (rest < 10) "0" else ""
			"${(seconds // 60).to_str()}m${pad}${rest.to_str()}s"
		}
	}

	PackagePin := { name : Str, url : Str }.{
		is_eq : PackagePin, PackagePin -> Bool
		is_eq = |left, right| left.name == right.name and left.url == right.url
	}

	HeaderError : [MalformedPackageHeader({ line : U64, reason : Str })]

	parse_package_pins : Str -> Try(List(PackagePin), HeaderError)
	parse_package_pins = |source|
		Repo.package_sources(source).map_ok(
			|entries| entries.keep_if(|entry| entry.source.contains("://")).map(|{ name, source: url }| PackagePin.{ name, url }),
		)

	PackageSource : { name : Str, source : Str }

	package_sources : Str -> Try(List(PackageSource), HeaderError)
	package_sources = |source| {
		start = Repo.skip_layout({ bytes: source.to_utf8(), index: 0, line: 1 })
		{ word, rest } = Repo.take_word(start)
		match word {
			"packages" => Repo.package_map(rest)
			"platform" => {
				label = Repo.quoted_header_text(rest)?
				required = Repo.expect_word(label.rest, "requires")?
				rigids = Repo.skip_header_group(required, '{', '}')?
				exposed = if Repo.header_byte(rigids) == '{' {
					Repo.skip_header_group(rigids, '{', '}')?
				} else {
					rigids
				}
				modules = Repo.expect_word(exposed, "exposes")?
				dependencies = Repo.skip_header_group(modules, '[', ']')?
				map = Repo.expect_word(dependencies, "packages")?
				Repo.package_map(map)
			}
			"app" | "package" => {
				map = Repo.skip_header_group(rest, '[', ']')?
				if word == "package" and Repo.header_byte(map) != '{' {
					Ok([])
				} else {
					Repo.package_map(map)
				}
			}
			_ => Ok([])
		}
	}

	HeaderCursor : { bytes : List(U8), index : U64, line : U64 }

	header_byte : HeaderCursor -> U8
	header_byte = |cursor| cursor.bytes.get(cursor.index) ?? 0

	advance : HeaderCursor -> HeaderCursor
	advance = |cursor| {
		byte = Repo.header_byte(cursor)
		newline = byte == '\n' or (byte == '\r' and (cursor.bytes.get(cursor.index + 1) ?? 0) != '\n')
		{ ..cursor, index: cursor.index + 1, line: cursor.line + (if (newline) 1 else 0) }
	}

	skip_layout : HeaderCursor -> HeaderCursor
	skip_layout = |cursor| {
		var $rest = cursor
		while $rest.index < $rest.bytes.len() {
			match Repo.header_byte($rest) {
				' ' | '\t' | '\n' | '\r' => {
					$rest = Repo.advance($rest)
				}
				'#' => {
					while $rest.index < $rest.bytes.len() and Repo.header_byte($rest) != '\n' and Repo.header_byte($rest) != '\r' {
						$rest = Repo.advance($rest)
					}
				}
				_ => return $rest
			}
		}
		$rest
	}

	malformed_header : HeaderCursor, Str -> HeaderError
	malformed_header = |cursor, reason| MalformedPackageHeader({ line: cursor.line, reason })

	header_text : HeaderCursor, U64 -> Str
	header_text = |cursor, end| Str.from_utf8_lossy(cursor.bytes.sublist({ start: cursor.index, len: end - cursor.index }))

	word_byte : U8 -> Bool
	word_byte = |byte| (byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z') or (byte >= '0' and byte <= '9') or byte == '_' or byte >= 128

	take_word : HeaderCursor -> { word : Str, rest : HeaderCursor }
	take_word = |cursor| {
		var $end = cursor.index
		while Repo.word_byte(cursor.bytes.get($end) ?? 0) {
			$end = $end + 1
		}
		{ word: Repo.header_text(cursor, $end), rest: Repo.skip_layout({ ..cursor, index: $end }) }
	}

	expect_word : HeaderCursor, Str -> Try(HeaderCursor, HeaderError)
	expect_word = |cursor, expected| {
		{ word, rest } = Repo.take_word(cursor)
		if (word == expected) Ok(rest) else Err(Repo.malformed_header(cursor, "expected ${expected}"))
	}

	quoted_header_text : HeaderCursor -> Try({ text : Str, rest : HeaderCursor }, HeaderError)
	quoted_header_text = |cursor| {
		if Repo.header_byte(cursor) != '"' {
			return Err(Repo.malformed_header(cursor, "expected a quoted package source"))
		}
		start = Repo.advance(cursor)
		var $end = start.index
		while $end < cursor.bytes.len() {
			match cursor.bytes.get($end) ?? 0 {
				'"' => return Ok({ text: Repo.header_text(start, $end), rest: Repo.skip_layout({ ..cursor, index: $end + 1 }) })
				'\n' | '\r' => return Err(Repo.malformed_header(cursor, "unclosed quoted package source"))
				'\\' => return Err(Repo.malformed_header(cursor, "a package source cannot contain an escape"))
				'$' if cursor.bytes.get($end + 1) == Ok('{') => return Err(Repo.malformed_header(cursor, "a package source cannot contain interpolation"))
				_ => {
					$end = $end + 1
				}
			}
		}
		Err(Repo.malformed_header(cursor, "unclosed quoted package source"))
	}

	skip_header_group : HeaderCursor, U8, U8 -> Try(HeaderCursor, HeaderError)
	skip_header_group = |cursor, open, close| {
		if Repo.header_byte(cursor) != open {
			return Err(Repo.malformed_header(cursor, "expected ${Str.from_utf8_lossy([open])}"))
		}
		var $rest = Repo.skip_layout(Repo.advance(cursor))
		var $depth = 1
		while $rest.index < $rest.bytes.len() {
			byte = Repo.header_byte($rest)
			if byte == '"' {
				quoted = Repo.quoted_header_text($rest)?
				$rest = quoted.rest
			} else {
				if byte == open {
					$depth = $depth + 1
				} else if byte == close {
					$depth = $depth - 1
				}
				$rest = Repo.skip_layout(Repo.advance($rest))
				if $depth == 0 {
					return Ok($rest)
				}
			}
		}
		Err(Repo.malformed_header($rest, "expected ${Str.from_utf8_lossy([close])}"))
	}

	package_map : HeaderCursor -> Try(List(PackageSource), HeaderError)
	package_map = |cursor| {
		if Repo.header_byte(cursor) != '{' {
			return Err(Repo.malformed_header(cursor, "expected { before package dependencies"))
		}
		var $rest = Repo.skip_layout(Repo.advance(cursor))
		var $entries = []
		var $names = Set.empty()
		var $has_platform = Bool.False
		while Repo.header_byte($rest) != '}' {
			byte = Repo.header_byte($rest)
			if $rest.index == $rest.bytes.len() {
				return Err(Repo.malformed_header($rest, "expected } to close package dependencies"))
			}
			if (byte < 'a' or byte > 'z') and byte < 128 {
				return Err(Repo.malformed_header($rest, "expected a package name"))
			}
			{ word: name, rest: colon } = Repo.take_word($rest)
			if $names.contains(name) {
				return Err(Repo.malformed_header($rest, "package ${name} already has a source"))
			}
			$names = $names.insert(name)
			if Repo.header_byte(colon) != ':' {
				return Err(Repo.malformed_header(colon, "expected : after package ${name}"))
			}
			value = Repo.skip_layout(Repo.advance(colon))
			{ word, rest } = Repo.take_word(value)
			if word == "platform" {
				if $has_platform {
					return Err(Repo.malformed_header(value, "a header can name only one platform"))
				}
				$has_platform = Bool.True
			}
			if word == "platform" and Repo.header_byte(rest) != '"' {
				$rest = Repo.expect_word(rest, "glue")?
			} else {
				source = if (word == "platform") rest else value
				{ text, rest: next } = Repo.quoted_header_text(source)?
				if text.is_empty() {
					return Err(Repo.malformed_header(source, "a package source cannot be empty"))
				}
				if name != "roc" {
					$entries = $entries.append({ name, source: text })
				}
				$rest = next
			}
			match Repo.header_byte($rest) {
				'}' => return Ok($entries)
				',' => {
					$rest = Repo.skip_layout(Repo.advance($rest))
				}
				_ => return Err(Repo.malformed_header($rest, "expected , or } after package ${name}"))
			}
		}
		Ok($entries)
	}

	package_pin_problems : { main_root : Str, deps : Str, test_root : Str, apps : List({ path : Str, source : Str }) } -> List(Str)
	package_pin_problems = |{ main_root, deps, test_root, apps }| {
		pins = match Repo.parse_package_pins(main_root) {
			Ok(values) if !values.is_empty() => values
			Ok(_) => return ["platform/main.roc declares no remote package pins."]
			Err(MalformedPackageHeader(problem)) => return [Repo.header_problem("platform/main.roc", problem)]
		}
		tree = Repo.dependency_urls(deps)
		var $problems = pins.keep_if(|pin| !tree.contains(pin.url)).map(|pin| "`roc deps platform/main.roc` does not print ${pin.url}, which its header names.")
		index = {
			urls: pins.fold(Dict.empty(), |urls, pin| urls.insert(pin.url, pin)),
			aliases: pins.fold(Dict.empty(), |aliases, pin| aliases.insert(pin.name, pin)),
			bundles: pins.fold(Dict.empty(), |bundles, pin| bundles.insert(Repo.bundle_key(pin.url), pin)),
		}
		$problems = $problems.concat(Repo.app_pin_problems(index, { path: "platform/test.roc", source: test_root }, pins))
		for entry in apps {
			for problem in Repo.app_pin_problems(index, entry, []) {
				$problems = $problems.append(problem)
			}
		}
		$problems
	}

	dependency_urls : Str -> List(Str)
	dependency_urls = |deps| deps.split_on("\n").map(
		|line| line.split_on(" ").keep_if(|word| word.starts_with("https://")),
	).join()

	header_problem : Str, { line : U64, reason : Str } -> Str
	header_problem = |path, { line, reason }| "${path}:${line.to_str()}: ${reason}."

	bundle_key : Str -> Str
	bundle_key = |url|
		match url.split_on("/") {
			[scheme, "", host, owner, repo, "releases", "download", _, file] if (scheme == "https:" or scheme == "http:") and host.with_ascii_lowercased() == "github.com" and file.ends_with(".tar.zst") => {
				stem = file.drop_suffix(".tar.zst").to_utf8()
				var $end = stem.len()
				while $end > 0 and Repo.base58(stem.get($end - 1) ?? 0) {
					$end = $end - 1
				}
				if $end == stem.len() {
					url
				} else {
					prefix = Str.from_utf8_lossy(stem.sublist({ start: 0, len: $end }))
					"${owner.with_ascii_lowercased()}/${repo.with_ascii_lowercased()}/${prefix}"
				}
			}
			_ => url
		}

	base58 : U8 -> Bool
	base58 = |byte|
		(byte >= '1' and byte <= '9') or (byte >= 'A' and byte <= 'H') or (byte >= 'J' and byte <= 'N')
			or (byte >= 'P' and byte <= 'Z') or (byte >= 'a' and byte <= 'k') or (byte >= 'm' and byte <= 'z')

	PinIndex : { urls : Dict(Str, PackagePin), aliases : Dict(Str, PackagePin), bundles : Dict(Str, PackagePin) }

	app_pin_problems : PinIndex, { path : Str, source : Str }, List(PackagePin) -> List(Str)
	app_pin_problems = |index, { path, source }, required| {
		entries = match Repo.package_sources(source) {
			Ok(values) => values
			Err(MalformedPackageHeader(problem)) => return [Repo.header_problem(path, problem)]
		}
		var $problems = []
		var $found = Set.empty()
		for declared in entries {
			released = match index.urls.get(declared.source) {
				Ok(pin) => Ok(pin)
				Err(_) => index.bundles.get(Repo.bundle_key(declared.source))
			}
			matched = match released {
				Ok(pin) => Ok(pin)
				Err(_) => {
					pin = index.aliases.get(declared.name)
					match pin {
						Ok(same_alias) if Repo.one_byte_differs(same_alias.url, declared.source) => pin
						_ => Err(KeyNotFound)
					}
				}
			}
			match matched {
				Ok(pin) => {
					$found = $found.insert(pin.name)
					if declared.source != pin.url {
						$problems = $problems.append("${path} pins ${declared.name} to ${declared.source}, but platform/main.roc pins ${pin.name} to ${pin.url}.")
					}
				}
				Err(_) => {}
			}
		}
		for pin in required {
			if !$found.contains(pin.name) {
				$problems = $problems.append("${path} is missing ${pin.name} at ${pin.url}.")
			}
		}
		$problems
	}

	one_byte_differs : Str, Str -> Bool
	one_byte_differs = |expected, actual| {
		len = actual.count_utf8_bytes()
		if expected.count_utf8_bytes() != len {
			return Bool.False
		}
		left = expected.to_utf8()
		right = actual.to_utf8()
		var $index = 0
		var $different = Bool.False
		while $index < len {
			if left.get($index) != right.get($index) {
				if $different {
					return Bool.False
				}
				$different = Bool.True
			}
			$index = $index + 1
		}
		$different
	}

	specs : Str
	specs = "tests/specs"

	fixture_apps : List(Str)
	fixture_apps = [
		"tests/cmd-app",
		"tests/cmd-ungranted",
		"tests/desktop-features",
		"tests/native-input",
		"tests/todos-fixture",
		"tests/variants-fixture",
		"tests/video-ungranted",
		"tests/workers-fixture",
		"tests/accessibility/progress",
		"tests/accessibility/virtual-grid",
	]

	app_binary : Str -> Str
	app_binary = |name| name

	program_tier : Tier, Bool -> Tier
	program_tier = |tier, built| if (built) tier else Smoke

	app_program : Tier, Str, Str -> { entry : Str, output : Str, flags : List(Str) }
	app_program = |tier, dir, entry| {
		binary = Repo.app_binary(dir.split_on("/").last() ?? "")
		folder = if (tier == Full) "${dir}/build/x64mingw" else "build/smoke/${dir}"
		{ entry: "${dir}/${entry}", output: "${folder}/${binary}.exe", flags: BuildProfile.flags(Repo.profile) }
	}

	matrix_targets : List(Str)
	matrix_targets = ["x64mingw", "arm64mingw"]

	# TODO(slow-lambda-sets)
	# TODO(specialized-crashes)
	# TODO(interpreter-dllimport)
	matrix_apps : List({ name : Str, dir : Str, specs : List(Str), every_target : Bool, broken : List({ opt : Str, specialize : Str, bug : Str }) })
	matrix_apps = [
		{
			name: "counter",
			dir: "examples/counter",
			specs: ["tests/specs/counter.scm"],
			every_target: Bool.True,
			broken: ["speed", "size", "dev", "interpreter"].map(|opt| { opt, specialize: "yes", bug: "specialized-crashes" }).append({ opt: "interpreter", specialize: "no", bug: "interpreter-dllimport" }),
		},
		{
			name: "workers-fixture",
			dir: "tests/workers-fixture",
			specs: ["tests/specs/crash.scm"],
			every_target: Bool.False,
			broken: ["speed", "size", "dev", "interpreter"].map(|opt| { opt, specialize: "yes", bug: "specialized-crashes" }).append({ opt: "interpreter", specialize: "no", bug: "interpreter-dllimport" }),
		},
	]

	MatrixBuild : { target : Str, opt : Str, specialize : Str, run : Bool }

	matrix : { native : Str, runs : List(Str) } -> List(MatrixBuild)
	matrix = |{ native, runs }| {
		var $builds = []
		for target in Repo.matrix_targets {
			opts = if (target == native) ["speed", "size", "dev", "interpreter"] else ["speed", "size", "dev"]
			for opt in opts {
				for specialize in ["yes", "no"] {
					$builds = $builds.append({ target, opt, specialize, run: runs.contains(target) })
				}
			}
		}
		$builds
	}

	matrix_flags : MatrixBuild -> List(Str)
	matrix_flags = |{ target, opt, specialize, .. }| ["--target=${target}", "--opt=${opt}", "--specialize=${specialize}"]

	speed_flags : List(Str)
	speed_flags = BuildProfile.flags(Speed)

	matrix_name : Str, MatrixBuild -> Str
	matrix_name = |example, { target, opt, specialize, .. }| "${example}-${target}-${opt}-specialize-${specialize}.exe"

	## The 11 tool modules shared with `scripts/src/` via byte-identical copies.
	shared_modules : List(Str)
	shared_modules = [
		"Build.roc",
		"BuildProfile.roc",
		"HostName.roc",
		"Icon.roc",
		"Meta.roc",
		"Spec.roc",
		"SpecFile.roc",
		"SpecRun.roc",
		"Variant.roc",
		"VariantFiles.roc",
		"Workflow.roc",
	]

	stray_pins : List(Str)
	stray_pins = [".roc-version", ".github/roc-nightly.json"]

	fmt_skips : List({ prefix : Str, reason : Str })
	fmt_skips = [{ prefix: "platform/main.roc", reason: "fmt-requires: roc fmt moves grants ahead of [State : st] for main" }]

	fmt_skip : Str -> Try(Str, [Checked])
	fmt_skip = |path|
		match Repo.fmt_skips.find_first(|skip| path.starts_with(skip.prefix)) {
			Ok(skip) => Ok(skip.reason)
			Err(_) => Err(Checked)
		}

	paint : Str, Bool -> Str
	paint = |word, colour| {
		code = match word {
			"PASS" | "LINK" | "passed" => "32"
			"FAIL" | "failed" | "Failed" => "31"
			_ => "33"
		}
		if (colour) "\u(001b)[${code}m${word}\u(001b)[0m" else word
	}

	millis : U64 -> Str
	millis = |ms| "${Repo.separated(ms)}ms"

	separated : U64 -> Str
	separated = |n|
		if n < 1000 {
			n.to_str()
		} else {
			rest = n % 1000
			pad = if (rest < 10) "00" else if (rest < 100) "0" else ""
			"${Repo.separated(n // 1000)}_${pad}${rest.to_str()}"
		}

	progress : { index : U64, total : U64, name : Str, outcome : Str, ms : U64 } -> Str
	progress = |{ index, total, name, outcome, ms }| {
		width = total.to_str().count_utf8_bytes()
		position = Repo.left_pad(index.to_str(), width)
		dots = Str.repeat(".", if (name.count_utf8_bytes() < 36) (38 - name.count_utf8_bytes()) else 2)
		" [${position}/${total.to_str()}] ${name} ${dots} ${outcome}${Repo.left_pad(Repo.millis(ms), 10)}"
	}

	left_pad : Str, U64 -> Str
	left_pad = |text, width| {
		len = text.count_utf8_bytes()
		if (len >= width) text else "${Str.repeat(" ", width - len)}${text}"
	}

	canonical_coverage_module : Str -> Str
	canonical_coverage_module = |name|
		if (["SignalsUi", "TeaUi", "Look"].contains(name)) "Ui" else name

	coverage_modules : List(Str)
	coverage_modules = ["SignalsUi", "TeaUi", "Audio", "Cmd", "Files", "Worker"]
}

expect Repo.shares_programs(["pins", "build"]) and Repo.shares_programs(["test"]) and !Repo.shares_programs(["pins", "manual", "star"])
expect Repo.selection([]) == Ok({ stages: Repo.stages, update: Bool.False, tier: Full })
expect Repo.selection(["--", "examples", "--update"]) == Ok({ stages: ["examples"], update: Bool.True, tier: Full })
expect Repo.selection(["test", "build"]) == Ok({ stages: ["build", "test"], update: Bool.False, tier: Full })
expect Repo.selection(["bogus"]) == Err(Unknown("bogus"))
expect Repo.selection(["--smoke"]) == Ok({ stages: Repo.smoke_stages, update: Bool.False, tier: Smoke })
expect Repo.selection(["--bench"]) == Ok({ stages: ["build", "host-tests", "star", "bench", "models"], update: Bool.False, tier: Bench })
expect Repo.selection(["--bench", "--smoke"]) == Err(TwoTiers)
expect Repo.selection(["--smoke", "tool", "--update"]) == Err(TierUpdate)
expect Repo.smoke_omits.all(|omit| Repo.stages.contains(omit.stage)) and Repo.not_run(Full, Repo.stages) == []
expect Repo.times([{ stage: "pins", ms: 4_200 }, { stage: "host-tests", ms: 125_800 }]) == ["  pins            4.2s    3%", "  host-tests     2m05s   96%", "  total          2m10s  100%"]
expect Repo.matrix({ native: "x64mingw", runs: ["x64mingw"] }).len() == 14
expect Repo.shared_modules.len() == 11
expect Repo.progress({ index: 3, total: 20, name: "counter/counter", outcome: "PASS", ms: 1204 }) == " [ 3/20] counter/counter ....................... PASS   1_204ms"
