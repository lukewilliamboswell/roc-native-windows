## Recording options shared by dev, run and test.
Observing := [].{
	Detail : [Summary, Standard, Full]
	Pressure : [Drop, Wait]
	Destination : [DefaultPath, At(Str), NoFile]
	DetailBuffer : [DefaultForDetail, MiB(U32)]

	Settings := {
		detail : Detail ?? Standard,
		pressure : Pressure ?? Drop,
		max_mib : U32 ?? 2048,
		sample_rate : U32 ?? 64,
		detail_buffer : DetailBuffer ?? DefaultForDetail,
		signposts : [NoSignposts, Signposts] ?? NoSignposts,
		sentry : [Unjudged, Judged] ?? Unjudged,
		to : Destination ?? DefaultPath,
	}.{
		is_eq : Settings, Settings -> Bool
		is_eq = |a, b| a.detail == b.detail and a.pressure == b.pressure and a.max_mib == b.max_mib and a.sample_rate == b.sample_rate and a.detail_buffer == b.detail_buffer and a.signposts == b.signposts and a.sentry == b.sentry and a.to == b.to
	}

	Observing : [Unrecorded, Recorded(Settings)]
	ParseError : [UnknownSetting(Str), ConflictingSetting(Str), InvalidLimit(Str), EmptyPath, EmptySettings, NothingToRecord, NothingToKeep]

	default : Settings
	default = {}

	## Read the text after --observe=, using the host's grammar.
	parse : Str -> Try(Settings, ParseError)
	parse = |text|
		match text {
			"" => Err(EmptySettings)
			"1" => Ok(Observing.default)
			_ => scan(text, Observing.default, { detail: Bool.False, limit: Bool.False, sample: Bool.False })
		}

	## The environment value for a launch, with the destination always last.
	host_variable : Observing.Observing -> [Set(Str), Cleared]
	host_variable = |observing|
		match observing {
			Unrecorded => Cleared
			Recorded({ detail, pressure, max_mib, sample_rate, detail_buffer, signposts, sentry, to }) => {
				detail_words = match detail {
					Summary => ["summary"]
					Standard => []
					Full => ["full"]
				}
				pressure_words = if (pressure == Wait) detail_words.append("lossless") else detail_words
				limit_words = if (max_mib != 2048) pressure_words.append("max=${max_mib.to_str()}") else pressure_words
				sampling = if (sample_rate != 64) limit_words.append("sample=${sample_rate.to_str()}") else limit_words
				sized = match detail_buffer {
					DefaultForDetail => sampling
					MiB(amount) => sampling.append("buffer=${amount.to_str()}")
				}
				trace = if (signposts == Signposts) sized.append("signposts") else sized
				sinks = if (sentry == Judged) trace.append("sentry") else trace
				words = match to {
					DefaultPath => sinks
					NoFile => sinks.append("to=none")
					At(path) => sinks.append("to=${path}")
				}
				Set(if (words.is_empty()) "1" else Str.join_with(words, ","))
			}
		}

	## What judging a spec's recording needs, whatever else the author chose.
	## A run that keeps no file is not judged.
	for_judging : Observing.Observing -> Observing.Observing
	for_judging = |observing|
		match observing {
			Recorded({ to: NoFile, .. }) | Unrecorded => observing
			Recorded(settings) => Recorded({ ..settings, pressure: Wait, sentry: Judged })
		}

	## Supply a destination only when the author left it to the tool.
	with_destination : Observing.Observing, Str -> Observing.Observing
	with_destination = |observing, path|
		match observing {
			Recorded({ to: DefaultPath, .. } as settings) => Recorded({ ..settings, to: At(path) })
			other => other
		}
}

## Track the settings whose explicitly supplied values can equal the defaults.
Seen : { detail : Bool, limit : Bool, sample : Bool }

number : Str, U32 -> Try(U32, Observing.ParseError)
number = |digits, bound| {
	if digits.is_empty() or !digits.to_utf8().all(|byte| byte >= 48 and byte <= 57) {
		return Err(InvalidLimit(digits))
	}
	value = U32.from_str(digits) ? |_| InvalidLimit(digits)
	if (value < 1 or value > bound) Err(InvalidLimit(digits)) else Ok(value)
}

scan : Str, Observing.Settings, Seen -> Try(Observing.Settings, Observing.ParseError)
scan = |tail, settings, seen| {
	if tail.starts_with("to=") {
		path = tail.drop_prefix("to=")
		if path.is_empty() {
			return Err(EmptyPath)
		}
		if path == "none" {
			if settings.pressure == Wait or seen.limit {
				return Err(NothingToKeep)
			}
			if settings.signposts == NoSignposts and settings.sentry == Unjudged {
				return Err(NothingToRecord)
			}
			return Ok({ ..settings, to: NoFile })
		}
		return Ok({ ..settings, to: At(path) })
	}
	split = tail.split_first(",")
	word = match split {
		Ok({ before, .. }) => before
		Err(_) => tail
	}
	detail = match word {
		"summary" => Ok(Summary)
		"standard" => Ok(Standard)
		"full" => Ok(Full)
		_ => Err(Other)
	}
	(next, supplied) = if detail.is_ok() {
		if seen.detail {
			return Err(ConflictingSetting(word))
		}
		({ ..settings, detail: detail ?? Standard }, { ..seen, detail: Bool.True })
	} else if word == "sentry" {
		if settings.sentry == Judged {
			return Err(ConflictingSetting(word))
		}
		({ ..settings, sentry: Judged }, seen)
	} else if word == "signposts" {
		if settings.signposts == Signposts {
			return Err(ConflictingSetting(word))
		}
		({ ..settings, signposts: Signposts }, seen)
	} else if word == "lossless" {
		if settings.pressure == Wait {
			return Err(ConflictingSetting(word))
		}
		({ ..settings, pressure: Wait }, seen)
	} else if word.starts_with("max=") {
		if seen.limit {
			return Err(ConflictingSetting("max"))
		}
		({ ..settings, max_mib: number(word.drop_prefix("max="), 1_048_576)? }, { ..seen, limit: Bool.True })
	} else if word.starts_with("sample=") {
		if seen.sample {
			return Err(ConflictingSetting("sample"))
		}
		({ ..settings, sample_rate: number(word.drop_prefix("sample="), 1_000_000)? }, { ..seen, sample: Bool.True })
	} else if word.starts_with("buffer=") {
		if settings.detail_buffer != DefaultForDetail {
			return Err(ConflictingSetting("buffer"))
		}
		({ ..settings, detail_buffer: MiB(number(word.drop_prefix("buffer="), 4096)?) }, seen)
	} else {
		return Err(UnknownSetting(word))
	}
	match split {
		Ok({ after, .. }) => scan(after, next, supplied)
		Err(_) => Ok(next)
	}
}

expect Observing.parse("1") == Ok(Observing.default)
expect Observing.parse("full,lossless,max=512,to=--a, b,") == Ok({ detail: Full, pressure: Wait, max_mib: 512, to: At("--a, b,") })
expect Observing.parse("summary,full") == Err(ConflictingSetting("full"))
expect Observing.parse("max=1,max=2") == Err(ConflictingSetting("max"))
expect ["0", "-1", "+1", "x", "1048577", "4294967296", ""].all(|digits| Observing.parse("max=${digits}") == Err(InvalidLimit(digits)))
expect Observing.parse("to=") == Err(EmptyPath)
expect Observing.parse("") == Err(EmptySettings)
expect Observing.parse("loseless") == Err(UnknownSetting("loseless"))
expect Observing.host_variable(Unrecorded) == Cleared
expect Observing.host_variable(Recorded(Observing.default)) == Set("1")
expect Observing.host_variable(Observing.for_judging(Recorded(Observing.default))) == Set("lossless,sentry")
expect Observing.parse("signposts,to=none").map_ok(|settings| Observing.for_judging(Recorded(settings))) == Observing.parse("signposts,to=none").map_ok(|settings| Recorded(settings))
expect Observing.host_variable(Recorded({ detail: Full, pressure: Wait, max_mib: 512, to: At("--a, b,") })) == Set("full,lossless,max=512,to=--a, b,")
expect Observing.parse("full,sample=1,buffer=1") == Ok({ detail: Full, sample_rate: 1, detail_buffer: MiB(1) })
expect Observing.parse("buffer=4096,sample=1000000,full,to=x,buffer=0") == Ok({ detail: Full, sample_rate: 1_000_000, detail_buffer: MiB(4096), to: At("x,buffer=0") })
expect Observing.parse("sample=64,sample=1") == Err(ConflictingSetting("sample"))
expect Observing.parse("buffer=16,buffer=16") == Err(ConflictingSetting("buffer"))
expect Observing.host_variable(Recorded({ detail: Full, pressure: Wait, sample_rate: 1, detail_buffer: MiB(1), to: At("run.db") })) == Set("full,lossless,sample=1,buffer=1,to=run.db")
expect ["", "0", "+1", "-1", " 1", "1 ", "1a", "4294967296"].all(|digits| Observing.parse("sample=${digits}") == Err(InvalidLimit(digits)) and Observing.parse("buffer=${digits}") == Err(InvalidLimit(digits)))

expect Observing.parse("signposts") == Ok({ signposts: Signposts })
expect Observing.parse("sentry") == Ok({ sentry: Judged })
expect Observing.parse("sentry,to=none") == Ok({ sentry: Judged, to: NoFile })
expect Observing.parse("sentry,signposts,to=none") == Ok({ sentry: Judged, signposts: Signposts, to: NoFile })
expect Observing.parse("sentry,sentry") == Err(ConflictingSetting("sentry"))
expect Observing.parse("lossless,sentry,to=none") == Err(NothingToKeep)
expect Observing.parse("sentry,max=2048,to=none") == Err(NothingToKeep)
expect Observing.parse("signposts,to=none") == Ok({ signposts: Signposts, to: NoFile })
expect Observing.parse("signposts,to=none,more") == Ok({ signposts: Signposts, to: At("none,more") })
expect Observing.parse("to=./none") == Ok({ to: At("./none") })
expect Observing.parse("lossless,to=none") == Err(NothingToKeep)
expect Observing.parse("max=1,to=none") == Err(NothingToKeep)
expect Observing.parse("to=none") == Err(NothingToRecord)
expect Observing.parse("signposts,signposts") == Err(ConflictingSetting("signposts"))
expect Observing.parse("signposts,lossless,to=none") == Err(NothingToKeep)
expect Observing.parse("max=2048,signposts,to=none") == Err(NothingToKeep)
expect Observing.host_variable(Observing.with_destination(Recorded({ signposts: Signposts, to: NoFile }), "test.db")) == Set("signposts,to=none")
