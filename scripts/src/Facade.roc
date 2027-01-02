## Inspect and verify the Signals and Layout facades against the pinned engine
## and Windows service modules.
Facade := [].{

	## The package modules the platform re-exposes.
	modules : List(Str)
	modules = ["Signals", "Layout"]

	## The engine package as the `engine:` entry of the platform root's
	## `packages` names it: a release's URL, or the path of a checkout's
	## `main.roc`, from `platform/`.
	package_url : Str -> Try(Str, [NoPackage])
	package_url = |root|
		match root.split_on("engine: \"") {
			[_, rest, ..] =>
				match rest.split_on("\"") {
					[url, ..] if (url.starts_with("https://") and url.ends_with(".tar.zst")) or (url.starts_with("../") and url.ends_with("/main.roc")) => Ok(url)
					_ => Err(NoPackage)
				}
			_ => Err(NoPackage)
		}

	## The commit of roc-signals that an engine named by a path is built from.
	engine_commit : Str
	engine_commit = "64a1255bbd9d47dbfd6dfbae19918b6324d5cba4"

	## Whether the checkout in `dir` is what `engine_commit` says.
	checkout : { dir : Str, head : Try(Str, _), changes : Str } -> Try({}, Str)
	checkout = |{ dir, head, changes }| {
		move = "`git -C ${dir} checkout --detach ${Facade.engine_commit}`"
		match head {
			Err(_) => Err("${dir} is no checkout of roc-signals, which holds the engine: run `git clone https://github.com/lukewilliamboswell/roc-signals ${dir}`, then ${move}")
			Ok(found) if found != Facade.engine_commit => Err("the engine in ${dir} is at ${found}, not at the commit this checkout is tested with: run ${move}")
			Ok(_) if !changes.is_empty() => Err("the engine in ${dir} has changes that no commit names: put them aside with `git -C ${dir} stash -u -- engine`")
			Ok(_) => Ok({})
		}
	}

	## Check that `Signals.roc` and `Layout.roc` align with `platform/main.roc`'s
	## pinned `engine` URL and re-export the Windows platform adapters.
	check_windows_facades : { main_roc : Str, signals_roc : Str, layout_roc : Str } -> List(Str)
	check_windows_facades = |{ main_roc, signals_roc, layout_roc }| {
		var $problems = []
		url = match Facade.package_url(main_roc) {
			Ok(u) => u
			Err(NoPackage) => return ["platform/main.roc names no `engine:` package"]
		}
		if !signals_roc.contains("import engine.Engine as Upstream") {
			$problems = $problems.append("platform/Signals.roc must import engine.Engine as Upstream")
		}
		if !signals_roc.contains(url) {
			$problems = $problems.append("platform/Signals.roc does not match platform/main.roc engine pin ${url}")
		}
		for required in ["program = ProgramCore.program", "program_boot = ProgramCore.program_boot", "program_store = ProgramCore.program_store", "on_files = FileInternal.on_files", "Registration : WorkerRuntime.Registration"] {
			if !signals_roc.contains(required) {
				$problems = $problems.append("platform/Signals.roc is missing `${required}`")
			}
		}
		if !layout_roc.contains("import engine.Layout as Upstream") or !layout_roc.contains("Size : Upstream.Size") {
			$problems = $problems.append("platform/Layout.roc must expose `Size : Upstream.Size` from `engine.Layout`")
		}
		$problems
	}

	## What a line one tab into the block declares: a type with its
	## parameters (`Cell(st, a)`), or a value's name (`cell`, `work!`).
	member : Str -> Try([Type(Str), Value(Str)], [NotAMember])
	member = |line| {
		if !line.starts_with("\t") or line.starts_with("\t\t") or line.starts_with("\t ") {
			return Err(NotAMember)
		}
		text = line.drop_prefix("\t")
		by_colon = text.split_on(" :").first() ?? text
		by_equals = text.split_on(" =").first() ?? text
		declared = if (by_colon.count_utf8_bytes() < by_equals.count_utf8_bytes()) by_colon else by_equals
		if declared == text {
			Err(NotAMember)
		} else if Facade.type_head(declared) {
			Ok(Type(declared))
		} else if Facade.value_name(declared) {
			Ok(Value(declared))
		} else {
			Err(NotAMember)
		}
	}

	type_head : Str -> Bool
	type_head = |text|
		match text.to_utf8() {
			[first, ..] if first >= 'A' and first <= 'Z' =>
				!text.contains("(") or (text.ends_with(")") and !text.contains("{") and !text.contains("["))
			_ => Bool.False
		}

	value_name : Str -> Bool
	value_name = |text|
		match text.to_utf8() {
			[first, ..] if first >= 'a' and first <= 'z' => text.to_utf8().all(|c| (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_' or c == '!')
			_ => Bool.False
		}
}

expect Facade.package_url("\tpackages { engine: \"https://x.invalid/engine-A.tar.zst\" }\n") == Ok("https://x.invalid/engine-A.tar.zst")
expect Facade.package_url("\tpackages { engine: \"../../signals/engine/main.roc\" }\n") == Ok("../../signals/engine/main.roc")
expect Facade.package_url("\tpackages { cbor: \"https://x.invalid/c.tar.zst\" }\n") == Err(NoPackage)
expect Facade.checkout({ dir: "../signals", head: Ok(Facade.engine_commit), changes: "" }) == Ok({})
expect Facade.member("\tCell(st, a) : EngineCell(st, a)") == Ok(Type("Cell(st, a)"))
expect Facade.member("\twork! : Program(st) => List(U8)") == Ok(Value("work!"))
expect Facade.member("\t\tnested = 1") == Err(NotAMember)
