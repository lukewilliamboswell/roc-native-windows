import Build
import BuildProfile
import Icon

## S-expression scenario parser, validator, size-expander, and `roc-windows-spec 1` encoder.
Spec := [].{

	SpecPos : { line : U64, column : U64 }

	SpecIssue : { pos : SpecPos, message : Str }

	SpecExpr := [Word(Str, SpecPos), Quoted(Str, SpecPos), Form(List(SpecExpr), SpecPos)]

	SpecMode : [TestMode, DemoMode]

	SpecStep : { pos : SpecPos, op : Str, fields : List(Str) }

	Sizes : [Once, Each({ key : Str, small : I64, medium : I64, large : I64 })]

	Limit : { place : Str, measure : Str, most : Str, fix : Str, pos : SpecPos }

	ExpectedJobs : { outcome : Str, count : Str }

	GrowthOrder : [Constant, Linear]

	GrowthLimit : { step : U64, counter : Str, most : Str }

	Scenario : {
		path : Str,
		mode : SpecMode,
		name : Str,
		sizes : Sizes,
		limits : List(Limit),
		jobs : List(ExpectedJobs),
		growth_limits : List(GrowthLimit),
		steps : List(SpecStep),
	}

	FailureShot : [NoFailureShot, SaveFailureShot]

	Bounds : [Unjudged, Judged]

	Held : { pos : SpecPos, name : Str, most : U64, count : U64 }

	bounds : BuildProfile.Profile -> Bounds
	bounds = |profile| if (profile == Speed) Judged else Unjudged

	limit_places : List(Str)
	limit_places = ["mount", "event", "handles", "effect-answer", "opportunity", "private"]

	limit_measures : List(Str)
	limit_measures = ["engine-and-roc", "whole-turn", "mount-or-window", "main-thread"]

	job_outcomes : List(Str)
	job_outcomes = ["lost-crash", "lost-memory", "failed", "timeout", "cancelled"]

	spec_parse : Str, Str -> Try(Scenario, SpecIssue)
	spec_parse = |path, source| {
		reader = { bytes: source.to_utf8(), at: 0, line: 1, column: 1 }
		if (reader.bytes.len() > 1_000_000) return Err(spec_error(spec_here(reader), "The spec is larger than 1 MB"))
		(expr, rest) = spec_expr(reader, 0)?
		after = spec_trivia(rest)
		if (after.at != after.bytes.len()) return Err(spec_error(spec_here(after), "A spec file holds exactly one form"))
		match expr {
			Form([Word(kind, at), Quoted(name, name_pos), .. as body], _) => {
				mode = match kind {
					"test" => Ok(TestMode)
					"demo" => Ok(DemoMode)
					_ => Err(spec_error(at, "Expected a test or demo form"))
				}?
				if (name.is_empty()) return Err(spec_error(name_pos, "Expected a nonempty scenario name"))
				{ setup, limits_forms, jobs_forms, steps } = parse_sections(body, at, mode == DemoMode)?
				if (steps.is_empty()) return Err(spec_error(at, "A scenario needs at least one step"))
				var $compiled = []
				var $sizes = Once
				for line in setup {
					match line {
						Form([Word("sizes", spos), .. as size_args], _) => {
							if $sizes != Once {
								return Err(spec_error(spos, "sizes may appear at most once in setup"))
							}
							$sizes = parse_sizes(size_args, spos)?
						}
						_ => {
							$compiled = $compiled.append(spec_setup(line)?)
						}
					}
				}
				spec_check_setup($compiled)?
				var $limits = []
				for form in limits_forms {
					for limit in parse_limit_form(form)? {
						if $limits.any(|known| known.place == limit.place and known.measure == limit.measure) {
							return Err(spec_error(limit.pos, "${limit.place} already has a limit for ${limit.measure}"))
						}
						$limits = $limits.append(limit)
					}
				}
				jobs = parse_expected_jobs(jobs_forms, at)?
				var $growth_count = 0.U64
				var $growth_limits = []
				for line in steps {
					step = spec_step(line)?
					if step.op == "expect-growth" {
						$growth_count = $growth_count + 1
						for clause in step.fields.drop_first(1) {
							match parse_most_for_each(clause) {
								Ok({ counter, most }) => {
									$growth_limits = $growth_limits.append({ step: $growth_count, counter, most })
								}
								Err(_) => {}
							}
						}
					}
					$compiled = $compiled.append(step)
				}
				match $compiled.find_first(|entry| entry.op == "expect-exit") {
					Ok(exit_step) if ($compiled.last().map_ok(|entry| entry.pos) != Ok(exit_step.pos)) =>
						return Err(spec_error(exit_step.pos, "expect-exit must be the final scenario step"))
					_ => {}
				}
				match $limits.find_first(|limit| limit.place.starts_with("growth ")) {
					Ok(limit) if $sizes == Once =>
						return Err(spec_error(limit.pos, "a limit on growth holds between three sizes, so the setup needs (sizes \"key\" SMALL MEDIUM LARGE)"))
					_ => {}
				}
				match $limits.find_first(|limit| $growth_limits.any(|gl| "growth ${gl.step.to_str()}" == limit.place and gl.counter == limit.measure)) {
					Ok(limit) =>
						return Err(spec_error(limit.pos, "${limit.measure} has a limit of its own in ${limit.place}, so its growth is not judged there and takes no limit"))
					_ => {}
				}
				grows = $compiled.find_first(|step| step.op == "expect-growth")
				match grows {
					Ok(step) if $sizes == Once =>
						return Err(spec_error(step.pos, "(expect-growth ...) compares three sizes, so the setup needs (sizes \"key\" SMALL MEDIUM LARGE)"))
					Err(_) if $sizes != Once =>
						return Err(spec_error(at, "(sizes ...) runs the spec at three sizes to compare them, so it needs an (expect-growth ...) step"))
					_ => {}
				}
				Ok({ path, mode, name, sizes: $sizes, limits: $limits, jobs, growth_limits: $growth_limits, steps: $compiled })
			}
			_ => Err(spec_error(spec_position(expr), "Expected (test \"name\" (steps ...)) or (demo \"name\" (steps ...))"))
		}
	}

	at_size : Scenario, I64 -> Scenario
	at_size = |scenario, size|
		match scenario.sizes {
			Once => scenario
			Each({ key, large, .. }) => {
				limits = if (size == large) scenario.limits else []
				growth_limits = if (size == large) scenario.growth_limits else []
				size_step = { pos: { line: 0, column: 0 }, op: "setup-local-storage", fields: [key, size.to_str()] }
				setup_steps = scenario.steps.keep_if(|s| s.op.starts_with("setup-")).append(size_step)
				body_steps = scenario.steps.drop_if(|s| s.op.starts_with("setup-"))
				{ ..scenario, limits, growth_limits, steps: setup_steps.concat(body_steps) }
			}
		}

	spec_encode : Scenario -> List(U8)
	spec_encode = |scenario| Spec.spec_encode_with(scenario, None)

	spec_encode_observed : Scenario, { file : Str, digest : Str } -> List(U8)
	spec_encode_observed = |scenario, info| Spec.spec_encode_with(scenario, Observed(info))

	spec_encode_with : Scenario, [None, Observed({ file : Str, digest : Str })] -> List(U8)
	spec_encode_with = |scenario, observed| {
		mode = if (scenario.mode == TestMode) "test" else "demo"
		setup_steps = scenario.steps.keep_if(|step| step.op.starts_with("setup-"))
		body_steps = scenario.steps.drop_if(|step| step.op.starts_with("setup-"))
		extra_setup = match observed {
			None => []
			Observed({ file, digest: spec_digest }) => {
				src = if (file.is_empty()) [] else [{ pos: { line: 1, column: 1 }, op: "setup-spec-source", fields: [file, scenario.name] }]
				dig = if (spec_digest.is_empty()) [] else [{ pos: { line: 1, column: 1 }, op: "setup-spec-digest", fields: [spec_digest] }]
				lims = scenario.limits.map(|l| { pos: l.pos, op: "setup-limit", fields: [l.place, l.measure, l.most, l.fix] })
				mfe = scenario.growth_limits.map(|gl| { pos: { line: 1, column: 1 }, op: "setup-most-for-each", fields: ["growth ${gl.step.to_str()}", gl.counter, gl.most] })
				jobs = scenario.jobs.map(|j| { pos: { line: 1, column: 1 }, op: "setup-expect-jobs", fields: [j.outcome, j.count] })
				src.concat(dig).concat(lims).concat(mfe).concat(jobs)
			}
		}
		all_steps = setup_steps.concat(extra_setup).concat(body_steps)
		fields = all_steps.fold(
			["roc-windows-spec 1", mode, scenario.name],
			|out, step| {
				line = if (step.pos.line == 0) "1" else step.pos.line.to_str()
				col = if (step.pos.column == 0) "1" else step.pos.column.to_str()
				out.concat([line, col, (step.fields.len() + 1).to_str(), step.op]).concat(step.fields)
			},
		)
		fields.fold([], |bytes, field| bytes.concat(field.to_utf8()).append(0))
	}

	## What a recording keeps to tell whether its spec changed since.
	digest : Scenario -> Str
	digest = |scenario| {
		growth = scenario.steps.keep_oks(
			|step| if (step.op == "expect-growth") Ok(Str.join_with(step.fields, "\t")) else Err(NotGrowth),
		)
		payload = Spec.spec_encode(scenario).concat(Str.join_with(growth, "\n").to_utf8())
		Crypto.SHA256.hash(payload).to_hex()
	}

	spec_error : SpecPos, Str -> SpecIssue
	spec_error = |pos, message| { pos, message }
}

parse_sections : List(SpecExpr), SpecPos, Bool -> Try({ setup : List(SpecExpr), limits_forms : List(SpecExpr), jobs_forms : List(SpecExpr), steps : List(SpecExpr) }, Spec.SpecIssue)
parse_sections = |body, at, demo| {
	var $setup = []
	var $limits_forms = []
	var $jobs_forms = []
	var $steps = []
	var $saw_setup = Bool.False
	var $saw_limits = Bool.False
	var $saw_jobs = Bool.False
	var $saw_steps = Bool.False
	for section in body {
		match section {
			Form([Word("setup", spos), .. as settings], _) => {
				if $saw_setup or $saw_steps {
					return Err(Spec.spec_error(spos, "setup comes once, before steps"))
				}
				$saw_setup = Bool.True
				$setup = settings
			}
			Form([Word("limits", spos), .. as forms], _) => {
				if demo or $saw_steps or $saw_limits {
					return Err(Spec.spec_error(spos, "limits comes once in a test, before steps"))
				}
				if forms.is_empty() {
					return Err(Spec.spec_error(spos, "limits holds at least one limit, such as (event 1 :whole-turn 2 :fix \"doc.md\")"))
				}
				$saw_limits = Bool.True
				$limits_forms = forms
			}
			Form([Word("expect-jobs", spos), .. as forms], _) => {
				if demo or $saw_steps or $saw_jobs {
					return Err(Spec.spec_error(spos, "expect-jobs comes once in a test, before steps"))
				}
				if forms.is_empty() {
					return Err(Spec.spec_error(spos, "expect-jobs names at least one outcome, as in (expect-jobs :cancelled 8)"))
				}
				$saw_jobs = Bool.True
				$jobs_forms = forms
			}
			Form([Word("steps", spos), .. as forms], _) => {
				if $saw_steps {
					return Err(Spec.spec_error(spos, "steps comes once"))
				}
				$saw_steps = Bool.True
				$steps = forms
			}
			other => return Err(Spec.spec_error(spec_position(other), "Expected optional (setup ...), (limits ...), (expect-jobs ...) followed by (steps ...)"))
		}
	}
	if !$saw_steps {
		return Err(Spec.spec_error(at, "Expected (steps ...)"))
	}
	Ok({ setup: $setup, limits_forms: $limits_forms, jobs_forms: $jobs_forms, steps: $steps })
}

parse_sizes : List(SpecExpr), Spec.SpecPos -> Try(Spec.Sizes, Spec.SpecIssue)
parse_sizes = |args, at|
	match args {
		[Quoted(key, key_pos), s, m, l] => {
			if (key.is_empty()) return Err(Spec.spec_error(key_pos, "sizes storage key must not be empty"))
			small = spec_integer(s, "small size", 1, 9007199254740991)?
			medium = spec_integer(m, "medium size", 1, 9007199254740991)?
			large = spec_integer(l, "large size", 1, 9007199254740991)?
			if !(small < medium and medium < large) {
				return Err(Spec.spec_error(at, "sizes must satisfy SMALL < MEDIUM < LARGE"))
			}
			Ok(Each({ key, small, medium, large }))
		}
		_ => Err(Spec.spec_error(at, "Expected (sizes \"key\" SMALL MEDIUM LARGE)"))
	}

parse_limit_form : SpecExpr -> Try(List(Spec.Limit), Spec.SpecIssue)
parse_limit_form = |form| {
	at = spec_position(form)
	(place, fields, is_growth) = match form {
		Form([Word("growth", _), num, .. as rest], _) => {
			n = spec_integer(num, "growth step number", 1, 1000000)?
			Ok(("growth ${n.to_str()}", rest, Bool.True))
		}
		Form([Word(kind, _), num, .. as rest], _) if Spec.limit_places.contains(kind) => {
			n = spec_integer(num, "turn number", 1, 1000000)?
			Ok(("${kind} ${n.to_str()}", rest, Bool.False))
		}
		_ => Err(Spec.spec_error(at, "Expected a limit starting with a turn or growth step and its number"))
	}?
	var $fix = ""
	var $entries = []
	var $rest = fields
	while !$rest.is_empty() {
		match $rest {
			[Word(":fix", _), Quoted(fix, fix_pos), .. as after] => {
				if !$fix.is_empty() or fix.is_empty() {
					return Err(Spec.spec_error(fix_pos, ":fix names one fix doc or issue"))
				}
				$fix = fix
				$rest = after
			}
			[Word(key, key_pos), ceiling, .. as after] if key.starts_with(":") and key != ":fix" => {
				measure = key.drop_prefix(":")
				if !is_growth and !Spec.limit_measures.contains(measure) {
					return Err(Spec.spec_error(key_pos, "unknown measure ${key}"))
				}
				if is_growth and !valid_counter_name(measure) {
					return Err(Spec.spec_error(key_pos, "unknown growth measure ${key}"))
				}
				most = spec_positive_number(ceiling)?
				$entries = $entries.append({ measure, most })
				$rest = after
			}
			[other, ..] => return Err(Spec.spec_error(spec_position(other), "Expected :measure NUMBER and :fix \"...\" in limit"))
			[] => {}
		}
	}
	if $entries.is_empty() {
		return Err(Spec.spec_error(at, "limit needs at least one :measure NUMBER"))
	}
	Ok($entries.map(|{ measure, most }| { place, measure, most, fix: $fix, pos: at }))
}

parse_expected_jobs : List(SpecExpr), Spec.SpecPos -> Try(List(Spec.ExpectedJobs), Spec.SpecIssue)
parse_expected_jobs = |forms, _at| {
	var $jobs = []
	var $rest = forms
	while !$rest.is_empty() {
		match $rest {
			[Word(key, key_pos), count_expr, .. as after] if key.starts_with(":") => {
				outcome = key.drop_prefix(":")
				if !Spec.job_outcomes.contains(outcome) or $jobs.any(|known| known.outcome == outcome) {
					return Err(Spec.spec_error(key_pos, "expect-jobs takes each of :lost-crash, :lost-memory, :failed, :timeout, :cancelled at most once"))
				}
				count = spec_number(count_expr, "job count", 1, 4294967295)?
				$jobs = $jobs.append({ outcome, count })
				$rest = after
			}
			[other, ..] => return Err(Spec.spec_error(spec_position(other), "expect-jobs takes :outcome COUNT pairs with COUNT >= 1"))
			[] => {}
		}
	}
	Ok($jobs)
}

spec_positive_number : SpecExpr -> Try(Str, Spec.SpecIssue)
spec_positive_number = |expr| {
	bad = Spec.spec_error(spec_position(expr), "Expected a positive finite number")
	match expr {
		Word(word, _) => {
			value = F64.from_str(word) ? |_| bad
			if (value > 0.0 and !F64.is_nan(value)) Ok(word) else Err(bad)
		}
		_ => Err(bad)
	}
}

valid_counter_name : Str -> Bool
valid_counter_name = |name| {
	bytes = name.to_utf8()
	!bytes.is_empty() and bytes.all(|b| (b >= 'a' and b <= 'z') or (b >= '0' and b <= '9') or b == '-')
}

parse_most_for_each : Str -> Try({ counter : Str, most : Str }, [NoClause])
parse_most_for_each = |clause| {
	inner = clause.drop_prefix("(").drop_suffix(")")
	match inner.split_on(" ") {
		[counter, "<=", most] | [counter, "<=", most, ":times", "size"] if !counter.is_empty() => Ok({ counter, most })
		_ => Err(NoClause)
	}
}

SpecReader : { bytes : List(U8), at : U64, line : U64, column : U64 }

spec_here : SpecReader -> Spec.SpecPos
spec_here = |reader| { line: reader.line, column: reader.column }

spec_position : Spec.SpecExpr -> Spec.SpecPos
spec_position = |expr| match expr {
	Word(_, pos) | Quoted(_, pos) | Form(_, pos) => pos
}

spec_peek : SpecReader -> Try(U8, [OutOfBounds])
spec_peek = |reader| reader.bytes.get(reader.at)

spec_advance : SpecReader -> SpecReader
spec_advance = |reader| match spec_peek(reader) {
	Ok('\n') => { ..reader, at: reader.at + 1, line: reader.line + 1, column: 1 }
	Ok(byte) if byte >= 0x80 and byte < 0xC0 => { ..reader, at: reader.at + 1 }
	_ => { ..reader, at: reader.at + 1, column: reader.column + 1 }
}

spec_space : U8 -> Bool
spec_space = |byte| [' ', '\t', '\r', '\n'].contains(byte)

spec_trivia : SpecReader -> SpecReader
spec_trivia = |start| {
	var $reader = start
	var $comment = Bool.False
	while $reader.at < $reader.bytes.len() {
		byte = spec_peek($reader) ?? 0
		if $comment {
			$comment = byte != '\n'
		} else if byte == ';' {
			$comment = Bool.True
		} else if !spec_space(byte) {
			return $reader
		}
		$reader = spec_advance($reader)
	}
	$reader
}

spec_expr : SpecReader, U64 -> Try((Spec.SpecExpr, SpecReader), Spec.SpecIssue)
spec_expr = |start, depth| {
	reader = spec_trivia(start)
	at = spec_here(reader)
	if (depth > 64) return Err(Spec.spec_error(at, "The spec contains too many nested forms"))
	match spec_peek(reader) {
		Err(_) => Err(Spec.spec_error(at, "Unexpected end of file"))
		Ok(')') => Err(Spec.spec_error(at, "Unexpected closing parenthesis"))
		Ok(0) => Err(Spec.spec_error(at, "NUL is not allowed in a spec"))
		Ok('"') => spec_quoted(reader)
		Ok('(') => {
			var $rest = spec_trivia(spec_advance(reader))
			var $items = []
			while spec_peek($rest) != Ok(')') {
				if ($rest.at >= $rest.bytes.len()) return Err(Spec.spec_error(at, "This form is never closed"))
				(item, next) = spec_expr($rest, depth + 1)?
				$items = $items.append(item)
				$rest = spec_trivia(next)
			}
			Ok((Form($items, at), spec_advance($rest)))
		}
		Ok(_) => {
			var $rest = reader
			while $rest.at < $rest.bytes.len() {
				byte = spec_peek($rest) ?? 0
				if spec_space(byte) or ['(', ')', '"', ';', 0].contains(byte) {
					break
				}
				$rest = spec_advance($rest)
			}
			word = Str.from_utf8_lossy(reader.bytes.sublist({ start: reader.at, len: $rest.at - reader.at }))
			Ok((Word(word, at), $rest))
		}
	}
}

spec_quoted : SpecReader -> Try((Spec.SpecExpr, SpecReader), Spec.SpecIssue)
spec_quoted = |start| {
	at = spec_here(start)
	var $reader = spec_advance(start)
	var $bytes = []
	while $reader.at < $reader.bytes.len() {
		match spec_peek($reader) ?? 0 {
			'"' => return Ok((Quoted(Str.from_utf8_lossy($bytes), at), spec_advance($reader)))
			'\r' | '\n' => return Err(Spec.spec_error(spec_here($reader), "Use an escape for a line break inside a string"))
			0 => return Err(Spec.spec_error(spec_here($reader), "NUL is not allowed in a spec"))
			'\\' => {
				escape_pos = spec_here($reader)
				$reader = spec_advance($reader)
				decoded = match spec_peek($reader) {
					Ok('n') => '\n'
					Ok('r') => '\r'
					Ok('t') => '\t'
					Ok('"') => '"'
					Ok('\\') => '\\'
					_ => return Err(Spec.spec_error(escape_pos, "Unknown string escape"))
				}
				$bytes = $bytes.append(decoded)
			}
			byte => {
				$bytes = $bytes.append(byte)
			}
		}
		$reader = spec_advance($reader)
	}
	Err(Spec.spec_error(at, "This string is never closed"))
}

spec_setup : Spec.SpecExpr -> Try(Spec.SpecStep, Spec.SpecIssue)
spec_setup = |expr| {
	at = spec_position(expr)
	(op, fields) = match expr {
		Form([Word("live-effects", _)], _) => Ok(("setup-live-effects", []))
		Form([Word("live-effects", _), Word(scope, _)], _) if ["http", "time", "entropy", "tcp", "cmd"].contains(scope) => Ok(("setup-live-effects", [scope]))
		Form([Word("tcp-fixture", _), Quoted(host, host_pos), port, Quoted(path, path_pos)], _) => {
			if (host.is_empty() or host.contains(" ")) return Err(Spec.spec_error(host_pos, "Expected a host name without spaces in quotes"))
			number = spec_number(port, "TCP port", 1, 65535)?
			fixture = spec_fixture_path(path, path_pos)?
			Ok(("setup-tcp-fixture", [host, number, fixture]))
		}
		Form([Word("process-fixture", _), program, Quoted(path, path_pos)], _) => {
			(kind, name) = match program {
				Quoted(text, _) if !text.is_empty() => Ok(("named", text))
				Form([Word("asset", _), Quoted(alias, _)], _) if !alias.is_empty() => Ok(("asset", alias))
				_ => Err(Spec.spec_error(spec_position(program), "Expected a program name in quotes or (asset \"alias\")"))
			}?
			fixture = spec_fixture_path(path, path_pos)?
			Ok(("setup-process-fixture", [kind, name, fixture]))
		}
		Form([Word("device-fixture", _), Quoted(path, path_pos)], _) => {
			fixture = spec_fixture_path(path, path_pos)?
			Ok(("setup-device-fixture", [fixture]))
		}
		Form([Word("job-inputs", _), Quoted(path, path_pos)], _) => {
			fixture = spec_fixture_path(path, path_pos)?
			Ok(("setup-job-inputs", [fixture]))
		}
		Form([Word("window-size", _), width, height], _) => {
			w = spec_number(width, "window width", 1, 3840)?
			h = spec_number(height, "window height", 1, 2160)?
			Ok(("setup-window-size", [w, h]))
		}
		Form([Word("initial-time", _), value], _) => {
			time = spec_number(value, "clock time", -9223372036854775808, 9223372036854775807)?
			Ok(("setup-initial-time", [time]))
		}
		Form([Word("regional-fixture", _), Quoted(path, _)], _) => Ok(("setup-regional-fixture", [path]))
		Form([Word("machine-id", _), Quoted(value, _)], _) if !value.is_empty() => Ok(("setup-machine-id", [value]))
		Form([Word("worker-pool", _), value], _) => {
			count = spec_number(value, "worker limit", 1, 32)?
			Ok(("setup-worker-pool", [count]))
		}
		Form([Word(verb, _), Quoted(key, _), Quoted(value, _)], _) if ["local-storage", "session-storage"].contains(verb) =>
			Ok(("setup-${verb}", [key, value]))
		Form([Word("env", _), Quoted(key, key_pos), Quoted(value, _)], _) => {
			if key.is_empty() or key.contains("=") or key.to_utf8().contains(0) {
				return Err(Spec.spec_error(key_pos, "Expected a nonempty environment variable name without '=' or NUL"))
			}
			Ok(("setup-env", [key, value]))
		}
		Form([Word("launch-url", _), Quoted(url, url_pos)], _) => {
			if url.is_empty() or url.to_utf8().contains(0) {
				return Err(Spec.spec_error(url_pos, "Expected a nonempty launch URL without NUL"))
			}
			Ok(("setup-launch-url", [url]))
		}
		Form([Word("launch-file", _), Quoted(path, path_pos)], _) => {
			if path.is_empty() or path.to_utf8().contains(0) or path.contains("..") {
				return Err(Spec.spec_error(path_pos, "Expected a relative fixture path for launch-file"))
			}
			Ok(("setup-launch-file", [path]))
		}
		_ => Err(Spec.spec_error(at, "Unknown setup form or invalid arguments"))
	}?
	Ok({ pos: at, op, fields })
}

spec_step : Spec.SpecExpr -> Try(Spec.SpecStep, Spec.SpecIssue)
spec_step = |expr| {
	at = spec_position(expr)
	(op, args) = match expr {
		Form([Word(name, _), .. as arguments], _) => Ok((name, arguments))
		_ => Err(Spec.spec_error(at, "Expected a scenario step"))
	}?
	match (op, args) {
		("files", [Form(items, form_pos), .. as rest]) => {
			parts = spec_locator(Form(items, form_pos))?
			fixtures = spec_texts(rest, "Expected a fixture path in quotes")?
			return Ok({ pos: at, op: "files-at", fields: parts.concat(fixtures) })
		}
		("folder", [Form(items, form_pos)]) => {
			parts = spec_locator(Form(items, form_pos))?
			return Ok({ pos: at, op: "folder-at", fields: parts })
		}
		("folder", [Form(items, form_pos), Quoted(dir, dir_pos)]) => {
			parts = spec_locator(Form(items, form_pos))?
			fixture = spec_texts([Quoted(dir, dir_pos)], "Expected a fixture directory in quotes")?
			return Ok({ pos: at, op: "folder-at", fields: parts.concat(fixture) })
		}
		_ => {}
	}
	fields = match (op, args) {
		("click", [locator])
		| ("toggle", [locator])
		| ("press-enter", [locator])
		| ("press-escape", [locator])
		| ("expect-visible", [locator])
		| ("expect-absent", [locator])
		| ("commit-cell", [locator])
		| ("cancel-cell", [locator]) =>
			spec_locator(locator)
		("fill", [locator, Quoted(value, _)])
		| ("fill-cell", [locator, Quoted(value, _)])
		| ("paste-grid", [locator, Quoted(value, _)])
		| ("expect-text", [locator, Quoted(value, _)])
		| ("select", [locator, Quoted(value, _)])
		| ("expand", [locator, Quoted(value, _)])
		| ("collapse", [locator, Quoted(value, _)])
		| ("expect-selection", [locator, Quoted(value, _)])
		| ("select-row", [locator, Quoted(value, _)])
		| ("activate-row", [locator, Quoted(value, _)])
		| ("press-column", [locator, Quoted(value, _)])
		| ("expect-row-selected", [locator, Quoted(value, _)]) =>
			spec_locator(locator).map_ok(|parts| parts.append(value))
		("select-cell-range", [locator, start, Quoted(first, _), finish, Quoted(last, _)]) => {
			parts = spec_locator(locator)?
			low = spec_number(start, "first mounted row number", 1, 1024)?
			high = spec_number(finish, "last mounted row number", 1, 1024)?
			Ok(parts.concat([low, first, high, last]))
		}
		("focus-cell", [locator, row, Quoted(column, _)])
		| ("begin-cell", [locator, row, Quoted(column, _)])
		| ("expect-cell-focused", [locator, row, Quoted(column, _)]) => {
			parts = spec_locator(locator)?
			index = spec_number(row, "mounted row number", 1, 1024)?
			Ok(parts.concat([index, column]))
		}
		("expect-cell-text", [locator, row, Quoted(column, _), Quoted(value, _)])
		| ("expect-cell-feedback", [locator, row, Quoted(column, _), Quoted(value, _)]) => {
			parts = spec_locator(locator)?
			index = spec_number(row, "mounted row number", 1, 1024)?
			Ok(parts.concat([index, column, value]))
		}
		("expect-shader", [locator, Quoted(status, _)]) if ["rendered", "fallback", "error", "pending"].contains(status) =>
			spec_locator(locator).map_ok(|parts| parts.append(status))
		("expect-shader-pixel", [locator, x, y, Quoted(hex, _), tolerance]) => {
			parts = spec_locator(locator)?
			left = spec_number(x, "pixel column", 0, 4095)?
			top = spec_number(y, "pixel row", 0, 4095)?
			delta = spec_number(tolerance, "channel tolerance", 0, 255)?
			Ok(parts.concat([left, top, hex, delta]))
		}
		("expect-canvas-pixel", [locator, x, y, Quoted(hex, _), tolerance]) => {
			parts = spec_locator(locator)?
			left = spec_number(x, "pixel column", 0, 4095)?
			top = spec_number(y, "pixel row", 0, 4095)?
			delta = spec_number(tolerance, "channel tolerance", 0, 255)?
			Ok(parts.concat([left, top, hex, delta]))
		}
		("wheel", [locator, x, y, dx, dy]) => {
			parts = spec_locator(locator)?
			position = spec_permille_pair(x, y)?
			across = spec_number(dx, "horizontal scroll in DIPs", -10000, 10000)?
			down = spec_number(dy, "vertical scroll in DIPs", -10000, 10000)?
			Ok(parts.concat(position).concat([across, down]))
		}
		("ctrl-wheel", [locator, x, y, notches]) => {
			parts = spec_locator(locator)?
			position = spec_permille_pair(x, y)?
			count = spec_number(notches, "wheel notches", -100, 100)?
			Ok(parts.concat(position).append(count))
		}
		("pinch", [locator, x, y, factor]) => {
			parts = spec_locator(locator)?
			position = spec_permille_pair(x, y)?
			scale = spec_scale(factor)?
			Ok(parts.concat(position).append(scale))
		}
		("drag", [locator, x0, y0, x1, y1, steps]) => {
			parts = spec_locator(locator)?
			start = spec_permille_pair(x0, y0)?
			finish = spec_permille_pair(x1, y1)?
			count = spec_number(steps, "drag steps", 1, 1000)?
			Ok(parts.concat(start).concat(finish).append(count))
		}
		("scroll-to-index", [locator, index]) => {
			parts = spec_locator(locator)?
			idx = spec_number(index, "virtual row index", 0, 9007199254740991)?
			Ok(parts.append(idx))
		}
		("expect-window", [locator, start, count, total]) => {
			parts = spec_locator(locator)?
			s = spec_number(start, "window start", 0, 9007199254740991)?
			c = spec_number(count, "window count", 0, 9007199254740991)?
			t = spec_number(total, "window total", 0, 9007199254740991)?
			Ok(parts.concat([s, c, t]))
		}
		("drag-drop", [src_locator, dst_locator, placement]) => {
			src = spec_locator(src_locator)?
			dst = spec_locator(dst_locator)?
			place = match placement {
				Word("before", _) => Ok("before")
				Word("after", _) => Ok("after")
				Word("inside", _) => Ok("inside")
				_ => Err(Spec.spec_error(spec_position(placement), "Expected before, after, or inside"))
			}?
			Ok(src.concat(dst).append(place))
		}
		("shift-drag", [locator, x0, y0, x1, y1, steps]) => {
			parts = spec_locator(locator)?
			start = spec_permille_pair(x0, y0)?
			finish = spec_permille_pair(x1, y1)?
			count = spec_number(steps, "shift-drag steps", 1, 1000)?
			Ok(parts.concat(start).concat(finish).append(count))
		}
		("alt-lasso", [locator, .. as coords]) => {
			parts = spec_locator(locator)?
			if coords.len() < 6 or coords.len() % 2 != 0 {
				return Err(Spec.spec_error(spec_position(locator), "alt-lasso requires at least 3 permille (x, y) vertex pairs"))
			}
			var $out = parts
			var $i = 0.U64
			while $i < coords.len() {
				x = coords.get($i) ?? locator
				y = coords.get($i + 1) ?? locator
				pair = spec_permille_pair(x, y)?
				$out = $out.concat(pair)
				$i = $i + 2
			}
			Ok($out)
		}
		("click-mark", [locator, Quoted(layer_key, _), mark_id]) => {
			parts = spec_locator(locator)?
			id = spec_number(mark_id, "mark id", 0, 4294967295)?
			Ok(parts.concat([layer_key, id]))
		}
		("expect-mark-count", [locator, Quoted(layer_key, _), count]) => {
			parts = spec_locator(locator)?
			n = spec_number(count, "mark count", 0, 1000000)?
			Ok(parts.concat([layer_key, n]))
		}
		("expect-a11y-label", [locator, Quoted(layer_key, _), mark_id, Quoted(expected, _)]) => {
			parts = spec_locator(locator)?
			id = spec_number(mark_id, "mark id", 0, 4294967295)?
			Ok(parts.concat([layer_key, id, expected]))
		}
		("expect-list-rows", [locator, .. as keys]) => {
			parts = spec_locator(locator)?
			rows = spec_texts(keys, "Expected nonempty row keys in quotes")?
			Ok(parts.concat(rows))
		}
		("set-date", [locator, value]) | ("expect-date", [locator, value]) | ("set-time", [locator, value]) | ("expect-time", [locator, value]) => {
			parts = spec_locator(locator)?
			encoded = spec_civil_value(op.ends_with("date"), value)?
			Ok(parts.append(encoded))
		}
		("expect-status", panes) => {
			var $texts = []
			for pane in panes {
				match pane {
					Quoted(value, _) => {
						$texts = $texts.append(value)
					}
					_ => return Err(Spec.spec_error(spec_position(pane), "Expected a status pane's text in quotes"))
				}
			}
			Ok($texts)
		}
		("expect-taskbar-progress", [value]) => spec_progress(value).map_ok(|mode| [mode])
		("expect-progress", [locator, value]) => {
			parts = spec_locator(locator)?
			encoded = spec_progress(value)?
			Ok(parts.append(encoded))
		}
		("expect-sort", [locator, Quoted("", _)]) => spec_locator(locator).map_ok(|parts| parts.append(""))
		("expect-sort", [locator, Quoted(column, _), value]) => {
			parts = spec_locator(locator)?
			sign = match value {
				Word("ascending", _) => Ok("+")
				Word("descending", _) => Ok("-")
				_ => Err(Spec.spec_error(spec_position(value), "Expected ascending or descending"))
			}?
			Ok(parts.append("${sign}${column}"))
		}
		("expect-expanded", [locator, Quoted(key, _), value]) => {
			parts = spec_locator(locator)?
			word = match value {
				Word("true", _) | Word("#t", _) => Ok("true")
				Word("false", _) | Word("#f", _) => Ok("false")
				_ => Err(Spec.spec_error(spec_position(value), "Expected true or false"))
			}?
			Ok(parts.concat([key, word]))
		}
		("expect-checked", [locator, value]) | ("expect-disabled", [locator, value]) | ("expect-invalid", [locator, value]) => {
			parts = spec_locator(locator)?
			word = match value {
				Word("true", _) | Word("#t", _) => Ok("true")
				Word("false", _) | Word("#f", _) => Ok("false")
				Word("mixed", _) if op == "expect-checked" => Ok("mixed")
				_ => Err(Spec.spec_error(spec_position(value), if (op == "expect-checked") "Expected true, false or mixed" else "Expected true or false"))
			}?
			Ok(parts.append(word))
		}
		("drop-files", [locator, .. as files]) => {
			parts = spec_locator(locator)?
			fixtures = spec_texts(files, "Expected a fixture path in quotes")?
			Ok(parts.concat(fixtures))
		}
		("files", _) | ("drop-files-outside", _) => spec_texts(args, "Expected a fixture path in quotes")
		("folder", []) | ("folder", [Quoted(_, _)]) => spec_texts(args, "Expected a fixture directory in quotes")
		("save-file-at", [Quoted(path, path_pos)]) => {
			if path.is_empty() or path.to_utf8().contains(0) {
				return Err(Spec.spec_error(path_pos, "Expected a nonempty save destination path without NUL"))
			}
			Ok([path])
		}
		("cancel-save-file", []) => Ok([])
		("await-work", []) | ("clipboard-busy", []) | ("expect-exit", []) => Ok([])
		("pointer-down", [locator, x, y]) => {
			parts = spec_locator(locator)?
			position = spec_pointer_pair(x, y)?
			Ok(parts.concat(position))
		}
		("pointer-move", [locator, ..]) | ("pointer-up", [locator, ..]) => {
			parts = spec_locator(locator)?
			moves = args.drop_first(1)
			if (moves.is_empty()) return Err(Spec.spec_error(at, "Expected one or more pointer positions"))
			samples = spec_pointer_points(moves, [])?
			is_one = match samples {
				["outside"] => Bool.True
				[x, y] => x != "outside" and y != "outside"
				_ => Bool.False
			}
			if op == "pointer-up" and !is_one {
				return Err(Spec.spec_error(at, "pointer-up takes one position or outside"))
			}
			Ok(parts.concat(samples))
		}
		("pointer-cancel", [locator]) => spec_locator(locator)
		("key-press", [locator, Quoted(key, key_at)]) => {
			if (!spec_key_name(key)) return Err(Spec.spec_error(key_at, "Expected a named key such as \"ArrowLeft\", \"Enter\" or \"Ctrl+ArrowUp\""))
			spec_locator(locator).map_ok(|parts| parts.append(key))
		}
		("set-slider", [locator, value]) | ("expect-slider", [locator, value]) => {
			parts = spec_locator(locator)?
			position = spec_number(value, "slider position", -2147483648, 2147483647)?
			Ok(parts.append(position))
		}
		("set-range", [locator, low, high]) | ("expect-range", [locator, low, high]) => {
			parts = spec_locator(locator)?
			low_val = spec_number(low, "range low", -2147483648, 2147483647)?
			high_val = spec_number(high, "range high", -2147483648, 2147483647)?
			Ok(parts.append(low_val).append(high_val))
		}
		("close-window", [locator]) => spec_native_surface(locator, "window")
		("resize-window", [width, height]) => {
			w = spec_number(width, "window width in DIPs", 1, 16384)?
			h = spec_number(height, "window height in DIPs", 1, 16384)?
			Ok([w, h])
		}
		("move-window", [x, y]) => {
			px = spec_number(x, "window x in pixels", -32768, 32767)?
			py = spec_number(y, "window y in pixels", -32768, 32767)?
			Ok([px, py])
		}
		("set-window-mode", [Word(mode, _)]) if ["normal", "maximized", "minimized", "fullscreen"].contains(mode) =>
			Ok([mode])
		("tray-click", []) | ("tray-double-click", []) | ("tray-middle-click", []) | ("tray-context-menu", []) | ("tray-restart-explorer", []) | ("expect-window-hidden", []) | ("expect-window-visible", []) =>
			Ok([])
		("expect-tray-tooltip", [Quoted(text, _)]) => Ok([text])
		("expect-toast", [Quoted(title_sub, _)]) => Ok(["", title_sub])
		("expect-toast", [Quoted(tag, _), Quoted(title_sub, _)]) => Ok([tag, title_sub])
		("expect-toast-count", [count]) =>
			spec_number(count, "expected toast count", 0, 4294967295).map_ok(|n| [n])
		("activate-toast", [Quoted(tag, _)]) if !tag.is_empty() => Ok([tag, ""])
		("activate-toast", [Quoted(tag, _), Quoted(action_id, _)]) if !tag.is_empty() => Ok([tag, action_id])
		("dismiss-toast", [Quoted(tag, _)]) if !tag.is_empty() => Ok([tag, "user-canceled"])
		("dismiss-toast", [Quoted(tag, _), Word(reason, _)]) if !tag.is_empty() and ["user-canceled", "application-hidden", "timed-out"].contains(reason) =>
			Ok([tag, reason])
		("set-notification-status", [Word(status, _)]) if ["enabled", "disabled-for-app", "disabled-for-user", "disabled-by-policy", "unavailable"].contains(status) =>
			Ok([status])
		("stub-print", [Word("ok", _)]) => Ok(["ok", "1", ""])
		("stub-print", [Word("ok", _), copies]) => {
			c = spec_number(copies, "print copies", 1, 999)?
			Ok(["ok", c, ""])
		}
		("stub-print", [Word("ok", _), copies, Quoted(range, _)]) => {
			c = spec_number(copies, "print copies", 1, 999)?
			Ok(["ok", c, range])
		}
		("stub-print", [Word(kind, _)]) if ["cancelled", "unavailable"].contains(kind) => Ok([kind])
		("stub-print", [Word("spool-failed", _), code]) => {
			n = spec_number(code, "spool error code", 0, 4294967295)?
			Ok(["spool-failed", n])
		}
		("expect-printed", [Quoted(doc_name, _), pages]) => {
			p = spec_number(pages, "expected printed pages", 0, 4294967295)?
			Ok([doc_name, p, ""])
		}
		("expect-printed", [Quoted(doc_name, _), pages, copies]) => {
			p = spec_number(pages, "expected printed pages", 0, 4294967295)?
			c = spec_number(copies, "expected printed copies", 1, 4294967295)?
			Ok([doc_name, p, c])
		}
		("expect-print-pixel", [page, x, y, Quoted(hex, hex_pos)]) => {
			p = spec_number(page, "1-based page number", 1, 256)?
			px = spec_number(x, "pixel x", 0, 65535)?
			py = spec_number(y, "pixel y", 0, 65535)?
			if !hex.starts_with("#") or (hex.to_utf8().len() != 7 and hex.to_utf8().len() != 9) {
				return Err(Spec.spec_error(hex_pos, "Expected #RRGGBB or #RRGGBBAA color hex"))
			}
			Ok([p, px, py, hex])
		}
		("second-instance", []) => Ok([])
		("second-instance", [.. as si_args]) => {
			var $out = []
			for item in si_args {
				match item {
					Quoted(text, item_pos) => {
						if text.is_empty() or text.to_utf8().contains(0) {
							return Err(Spec.spec_error(item_pos, "Expected a nonempty launch argument without NUL"))
						}
						$out = $out.append(text)
					}
					_ => return Err(Spec.spec_error(at, "Expected quoted launch arguments for second-instance"))
				}
			}
			Ok($out)
		}
		("dismiss", [locator]) => spec_native_surface(locator, "dialog")
		("device-change", [Word(kind, _), Quoted(path, _), Word(action, _)]) if ["hid", "serial"].contains(kind) and ["arrived", "removed"].contains(action) => Ok([kind, path, action])
		("set-clipboard-text", [Quoted(value, _)]) => Ok([value])
		("set-clipboard-image", [Quoted(path, pos)]) =>
			spec_texts([Quoted(path, pos)], "Expected an image fixture path in quotes")
		("expect-clipboard", [count, Quoted(value, _)]) =>
			spec_number(count, "clipboard writes", 0, 4294967295).map_ok(|number| [number, value])
		("expect-clipboard-html", [count, Quoted(html, _), Quoted(text, _)]) =>
			spec_number(count, "html clipboard writes", 0, 4294967295).map_ok(|number| [number, html, text])
		("file-changed", [Quoted(path, pos)]) =>
			spec_texts([Quoted(path, pos)], "Expected a watched path in quotes")
		("file-removed", [Quoted(path, pos)]) =>
			spec_texts([Quoted(path, pos)], "Expected a watched path in quotes")
		("screenshot", [Quoted(name, pos)]) => spec_screenshot_name(name, pos).map_ok(|stem| [stem])
		("screenshot", [locator, Quoted(name, pos)]) => {
			surface = spec_native_surface(locator, "")?
			stem = spec_screenshot_name(name, pos)?
			Ok(surface.append(stem))
		}
		("wait", [value]) => spec_number(value, "wait in milliseconds", 0, 30000).map_ok(|number| [number])
		("run-effect", [value]) | ("expect-cancelled", [value]) =>
			spec_number(value, "effect number", 1, 4294967295).map_ok(|number| [number])
		("tick-interval", [value]) | ("fire-timer", [value]) =>
			spec_number(value, "period in milliseconds", 1, 4294967295).map_ok(|number| [number])
		("tick-interval", [value, Word("coalesced", _)]) =>
			spec_number(value, "period in milliseconds", 1, 4294967295).map_ok(|number| [number, "coalesced"])
		("set-wall-time", [value]) =>
			spec_number(value, "wall clock time", -9223372036854775808, 9223372036854775807).map_ok(|number| [number])
		("random-bytes", [value, Quoted(path, _)]) =>
			spec_number(value, "random request number", 1, 4294967295).map_ok(|number| [number, path])
		("fail-random", [value, Word(reason, _)]) if ["unavailable", "refused", "failed"].contains(reason) =>
			spec_number(value, "random request number", 1, 4294967295).map_ok(|number| [number, reason])
		("expect-random-cancelled", [value]) =>
			spec_number(value, "random request number", 1, 4294967295).map_ok(|number| [number])
		("step-shader-clock", [value]) =>
			spec_number(value, "shader step in milliseconds", 0, 4294967295).map_ok(|number| [number])
		("advance-time", [value]) =>
			spec_number(value, "milliseconds to advance", 0, 9223372036854775807).map_ok(|number| [number])
		("expect-pending-effects", [value]) =>
			spec_number(value, "expected count", 0, 4294967295).map_ok(|number| [number])
		("expect-interval", [period, count]) => {
			ms = spec_number(period, "interval in milliseconds", 1, 4294967295)?
			n = spec_number(count, "expected count", 0, 4294967295)?
			Ok([ms, n])
		}
		("stub-http", [Quoted(_, _), .. as options]) =>
			spec_stub(options, { url: "", status: "200", body: "", headers: [] })
		("fail-http", [Quoted(_, _), .. as options]) => spec_failure(options, { kind: "network", detail: "" })
		("expect-request", [number, _, ..]) => {
			index = spec_number(number, "effect number", 1, 4294967295)?
			pairs = spec_request_fields(args.drop_first(1), [])?
			Ok([index, (pairs.len() // 2).to_str()].concat(pairs))
		}
		("expect-work", [_, ..]) => spec_work(args, [])
		("expect-growth", [Word("constant", _), .. as clauses]) => spec_growth("constant", clauses)
		("expect-growth", [Word("linear", _), .. as clauses]) => spec_growth("linear", clauses)
		("expect-growth", _) => Err(Spec.spec_error(at, "Expected (expect-growth constant ...) or (expect-growth linear ...)"))
		_ => Err(Spec.spec_error(at, "Unknown or malformed step ${op}"))
	}?
	Ok({ pos: at, op, fields })
}

spec_growth : Str, List(Spec.SpecExpr) -> Try(List(Str), Spec.SpecIssue)
spec_growth = |order, clauses| {
	var $out = [order]
	for clause in clauses {
		formatted = match (order, clause) {
			(_, Form([Word(counter, _), Word("<=", _), limit], _cpos)) if valid_counter_name(counter) => {
				n = spec_number(limit, "growth limit", 0, 4294967295)?
				Ok("(${counter} <= ${n})")
			}
			("linear", Form([Word(counter, _), Word("<=", _), limit, Word(":times", _), Word("size", _)], _cpos)) if valid_counter_name(counter) => {
				n = spec_number(limit, "growth limit", 0, 4294967295)?
				Ok("(${counter} <= ${n} :times size)")
			}
			("constant", Form([Word(_, _), Word("<=", _), _, Word(":times", _), Word("size", _)], cpos)) =>
				Err(Spec.spec_error(cpos, ":times size is only valid with (expect-growth linear ...)"))
			_ => Err(Spec.spec_error(spec_position(clause), "Expected (counter <= N) or (counter <= N :times size)"))
		}?
		$out = $out.append(formatted)
	}
	Ok($out)
}

spec_number : Spec.SpecExpr, Str, I64, I64 -> Try(Str, Spec.SpecIssue)
spec_number = |expr, what, lo, hi| spec_integer(expr, what, lo, hi).map_ok(I64.to_str)

spec_integer : Spec.SpecExpr, Str, I64, I64 -> Try(I64, Spec.SpecIssue)
spec_integer = |expr, what, lo, hi| {
	bad = Spec.spec_error(spec_position(expr), "Expected ${what} from ${lo.to_str()} through ${hi.to_str()}")
	match expr {
		Word(word, _) => {
			number = I64.from_str(word) ? |_| bad
			if (number >= lo and number <= hi) Ok(number) else Err(bad)
		}
		_ => Err(bad)
	}
}

spec_civil_value : Bool, Spec.SpecExpr -> Try(Str, Spec.SpecIssue)
spec_civil_value = |date, expr| {
	at = spec_position(expr)
	match (date, expr) {
		(Bool.True, Word("no-date", _)) | (Bool.False, Word("no-time", _)) => Ok("")
		(Bool.True, Form([Word("date", _), y, m, d], _)) => {
			year = spec_integer(y, "date year", 1753, 9999)?
			month = spec_integer(m, "date month", 1, 12)?
			day = spec_integer(d, "date day", 1, 31)?
			leap = year % 4 == 0 and (year % 100 != 0 or year % 400 == 0)
			limit = match month {
				2 => if (leap) 29 else 28
				4 | 6 | 9 | 11 => 30
				_ => 31
			}
			if day > limit {
				Err(Spec.spec_error(spec_position(d), "Invalid Gregorian calendar date"))
			} else {
				Ok("${year.to_str()}-${spec_two_digits(month)}-${spec_two_digits(day)}")
			}
		}
		(Bool.False, Form([Word("time", _), h, m], _)) => {
			hour = spec_integer(h, "clock hour", 0, 23)?
			minute = spec_integer(m, "clock minute", 0, 59)?
			Ok("${spec_two_digits(hour)}:${spec_two_digits(minute)}")
		}
		(Bool.True, _) => Err(Spec.spec_error(at, "Expected (date YEAR MONTH DAY) or no-date"))
		(Bool.False, _) => Err(Spec.spec_error(at, "Expected (time HOUR MINUTE) or no-time"))
	}
}

spec_two_digits : I64 -> Str
spec_two_digits = |value| if (value < 10) "0${value.to_str()}" else value.to_str()

spec_pointer_pair : Spec.SpecExpr, Spec.SpecExpr -> Try(List(Str), Spec.SpecIssue)
spec_pointer_pair = |x, y| {
	sample_x = spec_number(x, "pointer x", 0, 10000)?
	sample_y = spec_number(y, "pointer y", 0, 10000)?
	Ok([sample_x, sample_y])
}

spec_permille_pair : Spec.SpecExpr, Spec.SpecExpr -> Try(List(Str), Spec.SpecIssue)
spec_permille_pair = |x, y| {
	across = spec_number(x, "x in permille", 0, 1000)?
	down = spec_number(y, "y in permille", 0, 1000)?
	Ok([across, down])
}

spec_scale : Spec.SpecExpr -> Try(Str, Spec.SpecIssue)
spec_scale = |expr| {
	bad = Spec.spec_error(spec_position(expr), "Expected a pinch scale factor from 0.05 through 20")
	match expr {
		Word(word, _) => {
			scale = F64.from_str(word) ? |_| bad
			if (scale >= 0.05 and scale <= 20.0) Ok(word) else Err(bad)
		}
		_ => Err(bad)
	}
}

spec_pointer_points : List(Spec.SpecExpr), List(Str) -> Try(List(Str), Spec.SpecIssue)
spec_pointer_points = |parts, collected| match parts {
	[] => Ok(collected)
	[Word("outside", _), .. as rest] => spec_pointer_points(rest, collected.append("outside"))
	[x, y, .. as rest] => {
		position = spec_pointer_pair(x, y)?
		spec_pointer_points(rest, collected.concat(position))
	}
	[part] => Err(Spec.spec_error(spec_position(part), "Expected x and y coordinates, or outside"))
}

spec_progress : Spec.SpecExpr -> Try(Str, Spec.SpecIssue)
spec_progress = |expr|
	match expr {
		Word(mode, _) if mode == "idle" or mode == "indeterminate" => Ok(mode)
		Form([Word("determinate", _), Word(done_count, _), Word(total_count, _)], at) => {
			bad = Spec.spec_error(at, "Expected unsigned 64-bit progress counts")
			completed = U64.from_str(done_count) ? |_| bad
			total = U64.from_str(total_count) ? |_| bad
			Ok("${completed.to_str()}/${total.to_str()}")
		}
		_ => Err(Spec.spec_error(spec_position(expr), "Expected idle, indeterminate, or (determinate COMPLETED TOTAL)"))
	}

spec_texts : List(Spec.SpecExpr), Str -> Try(List(Str), Spec.SpecIssue)
spec_texts = |nodes, problem| {
	var $fields = []
	for node in nodes {
		match node {
			Quoted(value, _) if !value.is_empty() => {
				$fields = $fields.append(value)
			}
			_ => return Err(Spec.spec_error(spec_position(node), problem))
		}
	}
	Ok($fields)
}

spec_key_name : Str -> Bool
spec_key_name = |key| {
	keys = ["ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown", "Home", "End", "PageUp", "PageDown", "Enter", "Space", "Escape", "F6", "+", "-", "0"]
	if keys.contains(key) {
		Bool.True
	} else {
		match ["Ctrl+", "Shift+", "Alt+"].find_first(|prefix| key.starts_with(prefix) and key != prefix) {
			Ok(prefix) => spec_key_name(key.drop_prefix(prefix))
			Err(_) => Bool.False
		}
	}
}

spec_locator : Spec.SpecExpr -> Try(List(Str), Spec.SpecIssue)
spec_locator = |expr| {
	parts = spec_locator_parts(expr)?
	remaining = spec_control_parts(parts)
	var $at = 0
	for piece in remaining {
		if $at % 2 == 0 and spec_is_surface(piece) {
			return Err(Spec.spec_error(spec_position(expr), "A window or dialog scope must precede control locators"))
		}
		$at = $at + 1
	}
	Ok([(parts.len() // 2).to_str()].concat(parts))
}

spec_control_parts : List(Str) -> List(Str)
spec_control_parts = |parts| {
	after_window = match parts {
		["window", _, .. as rest] => rest
		_ => parts
	}
	match after_window {
		["dialog", _, .. as rest] => rest
		_ => after_window
	}
}

spec_is_surface : Str -> Bool
spec_is_surface = |kind| kind == "window" or kind == "dialog"

spec_native_surface : Spec.SpecExpr, Str -> Try(List(Str), Spec.SpecIssue)
spec_native_surface = |expr, expected| {
	parts = spec_locator(expr)?
	kinds = parts.drop_first(1)
	last_kind = kinds.get(kinds.len() - 2) ?? ""
	if spec_is_surface(last_kind) and (expected.is_empty() or last_kind == expected) and spec_control_parts(kinds).is_empty() {
		Ok(parts)
	} else {
		Err(Spec.spec_error(spec_position(expr), if (expected.is_empty()) "Expected a window or dialog locator" else "Expected a ${expected} locator"))
	}
}

spec_fixture_path : Str, Spec.SpecPos -> Try(Str, Spec.SpecIssue)
spec_fixture_path = |path, pos| {
	parts = path.replace_each("\\", "/").split_on("/")
	absolute = path.starts_with("/") or path.starts_with("\\") or path.contains(":")
	if path.is_empty() or absolute or parts.any(|part| part == "..") {
		Err(Spec.spec_error(pos, "Expected a fixture path relative to the app, in quotes"))
	} else {
		Ok(path)
	}
}

normalized_fixture_path : Str -> Str
normalized_fixture_path = |path| Str.join_with(Build.components(path).map(Build.ascii_lower), "/")

spec_check_setup : List(Spec.SpecStep) -> Try({}, Spec.SpecIssue)
spec_check_setup = |setup| {
	live = setup.keep_if(|step| step.op == "setup-live-effects").fold([], |scopes, step| scopes.concat(step.fields))
	var $seen = []
	var $paths = []
	var $env_names = []
	for step in setup {
		if step.op == "setup-env" {
			name = Build.ascii_lower(step.fields.first() ?? "")
			if $env_names.contains(name) {
				return Err(Spec.spec_error(step.pos, "This environment variable is already set in this setup"))
			}
			$env_names = $env_names.append(name)
		}
		(effect, target, path) = match step.op {
			"setup-tcp-fixture" => ("tcp", step.fields.take_first(2), step.fields.last() ?? "")
			"setup-process-fixture" => ("cmd", step.fields.take_first(2), step.fields.last() ?? "")
			"setup-job-inputs" => ("job-inputs", [], step.fields.last() ?? "")
			_ => ("", [], "")
		}
		key = [effect].concat(target)
		if !effect.is_empty() {
			if ($seen.contains(key)) return Err(Spec.spec_error(step.pos, "This target already has a fixture in this setup"))
			normalized = normalized_fixture_path(path)
			if ($paths.contains(normalized)) return Err(Spec.spec_error(step.pos, "Another fixture in this setup already uses this path"))
			if (live.contains(effect)) return Err(Spec.spec_error(step.pos, "A spec with (live-effects ${effect}) uses the real effect, so it cannot also script a fixture for it"))
			$seen = $seen.append(key)
			$paths = $paths.append(normalized)
		}
	}
	Ok({})
}

spec_screenshot_name : Str, Spec.SpecPos -> Try(Str, Spec.SpecIssue)
spec_screenshot_name = |name, pos|
	if (Icon.valid_asset_name(name)) Ok(name) else Err(Spec.spec_error(pos, "Expected a Windows-safe screenshot name"))

spec_locator_parts : Spec.SpecExpr -> Try(List(Str), Spec.SpecIssue)
spec_locator_parts = |expr| {
	kinds = ["button", "checkbox", "toggle-switch", "text-field", "text-area", "search-box", "text", "file-button", "folder-button", "save-file-button", "file-drop-target", "image", "test-id", "combo-box", "list-box", "radio-group", "list-view", "date-picker", "time-picker", "date-field", "time-field", "data-grid", "tabs", "progress-bar", "progress-ring", "toolbar", "toolbar-button", "tree-view", "slider", "range-slider", "shader-view"]
	match expr {
		Form([Word("within", _), outer, inner], _) => {
			left = spec_locator_parts(outer)?
			right = spec_locator_parts(inner)?
			Ok(left.concat(right))
		}
		Form([Word(kind, _), Quoted(title, _)], _) if spec_is_surface(kind) and !title.is_empty() => Ok([kind, title])
		Form([Word(kind, _), Quoted(label, _)], _) if kinds.contains(kind) and (kind != "test-id" or !label.is_empty()) => Ok([kind, label])
		Form([Word(kind, _)], _) if kinds.contains(kind) and kind != "test-id" => Ok([kind, ""])
		_ => Err(Spec.spec_error(spec_position(expr), "Expected a control locator, optionally scoped with within"))
	}
}

spec_stub : List(Spec.SpecExpr), { url : Str, status : Str, body : Str, headers : List(Str) } -> Try(List(Str), Spec.SpecIssue)
spec_stub = |options, state| match options {
	[] => Ok([state.url, state.status, state.body, (state.headers.len() // 2).to_str()].concat(state.headers))
	[Word(":url", _), Quoted(url, _), .. as rest] => spec_stub(rest, { ..state, url })
	[Word(":status", _), status, .. as rest] => {
		code = spec_number(status, "HTTP status", 100, 999)?
		spec_stub(rest, { ..state, status: code })
	}
	[Word(":body", _), Quoted(body, _), .. as rest] => spec_stub(rest, { ..state, body })
	[Word(":headers", _), Form(values, _), .. as rest] => {
		var $headers = []
		for value in values {
			match value {
				Form([Quoted(name, _), Quoted(text, _)], _) if !name.is_empty() => {
					$headers = $headers.concat([name, text])
				}
				_ => return Err(Spec.spec_error(spec_position(value), "Expected a (name value) header pair in quotes"))
			}
		}
		spec_stub(rest, { ..state, headers: $headers })
	}
	[first, ..] => Err(Spec.spec_error(spec_position(first), "Use :url, :status, :body or :headers with a value"))
}

spec_failure : List(Spec.SpecExpr), { kind : Str, detail : Str } -> Try(List(Str), Spec.SpecIssue)
spec_failure = |options, state| match options {
	[] => Ok([state.kind, state.detail])
	[Word(":kind", _), Word(kind, _), .. as rest] if ["network", "timeout"].contains(kind) =>
		spec_failure(rest, { ..state, kind })
	[Word(":detail", _), Quoted(detail, _), .. as rest] => spec_failure(rest, { ..state, detail })
	[first, ..] => Err(Spec.spec_error(spec_position(first), "Use :kind network or :kind timeout and optionally :detail"))
}

spec_request_fields : List(Spec.SpecExpr), List(Str) -> Try(List(Str), Spec.SpecIssue)
spec_request_fields = |options, fields| match options {
	[] => Ok(fields)
	[Word(":timeout", _), value, .. as rest] => {
		timeout = spec_number(value, "request timeout", 0, 4294967295)?
		spec_request_fields(rest, fields.concat(["timeout", timeout]))
	}
	[Word(key, _), Quoted(value, _), .. as rest] if [":method", ":url", ":body"].contains(key) =>
		spec_request_fields(rest, fields.concat([key.drop_prefix(":"), value]))
	[first, ..] => Err(Spec.spec_error(spec_position(first), "Use :method, :url, :body or :timeout with a value"))
}

spec_work : List(Spec.SpecExpr), List(Str) -> Try(List(Str), Spec.SpecIssue)
spec_work = |budgets, fields| match budgets {
	[] => Ok(fields)
	[Form([Word(counter, _), Word(bound, _), limit], _), .. as rest] if ["<=", "=", ">="].contains(bound) => {
		count = spec_number(limit, "work count", 0, 4294967295)?
		spec_work(rest, fields.concat([counter, bound, count]))
	}
	[first, ..] => Err(Spec.spec_error(spec_position(first), "Expected (counter <= N), (counter = N) or (counter >= N)"))
}

expect {
	source = "; utf-8 labels and Windows line endings\r\n(test \"Café\"\r\n  (steps (fill (text-field \"Title\") \"quoted \\\"text\\\"\\n\\tab\")))"
	scenario = Spec.spec_parse("tests/specs/reading.scm", source)
	fields = ["roc-windows-spec 1", "test", "Café", "3", "10", "5", "fill", "1", "text-field", "Title", "quoted \"text\"\n\tab"]
	expected = fields.fold([], |bytes, field| bytes.concat(field.to_utf8()).append(0))
	scenario.map_ok(Spec.spec_encode) == Ok(expected)
}

expect {
	plan = Spec.spec_parse("search.scm", "(test \"filter\" (steps (fill (search-box \"Find\") \"roc\")))")?
	plan.steps.map(|step| step.fields) == [["1", "search-box", "Find", "roc"]]
}

expect Spec.spec_parse("ticks.scm", "(test \"a\" (steps (tick-interval 1000 coalesced) (tick-interval 5)))").map_ok(|scenario| scenario.steps.map(|step| (step.op, step.fields))) ==
	Ok([("tick-interval", ["1000", "coalesced"]), ("tick-interval", ["5"])])

expect Spec.spec_parse("ticks.scm", "(test \"a\" (steps (tick-interval 1000 batched)))").is_err()

expect Spec.spec_parse("broken.scm", "(test \"a\"\n  (steps\n    (clik (button \"Add\"))))") ==
	Err({ pos: { line: 3, column: 5 }, message: "Unknown or malformed step clik" })

expect {
	source =
		\\(demo "run"
		\\  (setup (window-size 640 480) (live-effects http) (machine-id "machine-a"))
		\\  (steps
		\\    (expect-checked (within (test-id "row") (checkbox "Read")) #t)
		\\    (stub-http "OK" :url "http://localhost/" :status 201 :headers (("content-type" "text/plain")))
		\\    (expect-request 1 :method "GET" :timeout 25)
		\\    (expect-work (set-window-pos = 0) (invalidate <= 4) (redraw-material = 0))
		\\    (fail-http "refused" :kind network :detail "Connection refused")))
		\\
	Spec.spec_parse("demo.scm", source).map_ok(
		|scenario| {
			mode: scenario.mode,
			steps: scenario.steps.map(|step| (step.op, step.fields)),
		},
	) == Ok({
		mode: DemoMode,
		steps: [
			("setup-window-size", ["640", "480"]),
			("setup-live-effects", ["http"]),
			("setup-machine-id", ["machine-a"]),
			("expect-checked", ["2", "test-id", "row", "checkbox", "Read", "true"]),
			("stub-http", ["http://localhost/", "201", "", "1", "content-type", "text/plain"]),
			("expect-request", ["1", "2", "method", "GET", "timeout", "25"]),
			("expect-work", ["set-window-pos", "=", "0", "invalidate", "<=", "4", "redraw-material", "=", "0"]),
			("fail-http", ["network", "Connection refused"]),
		],
	})
}

expect {
	source =
		\\(test "growth"
		\\  (setup (sizes "items" 16 64 256))
		\\  (limits (event 1 :whole-turn 2.0 :fix "doc.md") (growth 1 :allocations 1.3 :fix "doc.md"))
		\\  (expect-jobs :cancelled 2)
		\\  (steps
		\\    (click (button "Go"))
		\\    (expect-growth linear (view-create <= 2 :times size))))
	parsed = Spec.spec_parse("tests/specs/growth.scm", source)?
	small = Spec.at_size(parsed, 16)
	large = Spec.at_size(parsed, 256)
	encoded = Str.from_utf8_lossy(Spec.spec_encode_observed(large, { file: "tests/specs/growth@256.scm", digest: "abc" }))
	parsed.sizes == Each({ key: "items", small: 16, medium: 64, large: 256 })
		and small.limits.is_empty()
		and large.limits.len() == 2
		and parsed.jobs == [{ outcome: "cancelled", count: "2" }]
		and parsed.growth_limits == [{ step: 1, counter: "view-create", most: "2" }]
		and encoded.contains("setup-spec-source\u(0000)tests/specs/growth@256.scm\u(0000)growth")
		and encoded.contains("setup-limit\u(0000)growth 1\u(0000)allocations\u(0000)1.3\u(0000)doc.md")
		and encoded.contains("setup-most-for-each\u(0000)growth 1\u(0000)view-create\u(0000)2")
		and encoded.contains("setup-expect-jobs\u(0000)cancelled\u(0000)2")
		and encoded.contains("expect-growth\u(0000)linear\u(0000)(view-create <= 2 :times size)")
}

expect {
	bad = [
		"(test \"a\" (setup (sizes \"k\" 16 16 64)) (steps (click (button \"x\")) (expect-growth constant)))",
		"(test \"a\" (setup (sizes \"k\" 16 64 256)) (steps (click (button \"x\"))))",
		"(test \"a\" (steps (click (button \"x\")) (expect-growth constant)))",
		"(test \"a\" (limits (growth 1 :allocations 1.3 :fix \"a.md\")) (steps (click (button \"x\"))))",
		"(test \"a\" (setup (sizes \"k\" 16 64 256)) (limits (growth 1 :view-create 1.3 :fix \"a.md\")) (steps (click (button \"x\")) (expect-growth linear (view-create <= 2 :times size))))",
		"(test \"a\" (setup (sizes \"k\" 16 64 256)) (steps (click (button \"x\")) (expect-growth constant (view-create <= 2 :times size))))",
	]
	bad.all(|src| Spec.spec_parse("bad.scm", src).is_err())
}
