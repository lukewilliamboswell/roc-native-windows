import engine.EngineHost
import FileInternal

## Boot environment facts and declaration limits for Windows programs. Neither
## an entry route nor the reactive store is needed to encode or decode these values.
Boot := [].{

	## An offset table over an inclusive UTC-millisecond span, as boot
	## carries it: the first offset starts at `from_ms`; later offsets start
	## strictly later, and every one lies within the span (`check_zone`).
	ZoneTable : { name : Str, from_ms : I64, until_ms : I64, offsets : List({ from_ms : I64, minutes : I32 }) }

	## The user's UTC offsets over an inclusive millisecond span. Opaque:
	## only boot, which checks the table it reads (`check_zone`), and `utc`
	## make one, so reading it never meets a malformed table and needs no
	## check per call.
	Zone :: ZoneTable.{

		## The zone's name as the host reported it, or `""` when it did not
		## know one.
		name : Zone -> Str
		name = |Zone.(zone)| zone.name

		## Minutes east of UTC at `at_ms`, or `OutsideZone` beyond the span
		## the table covers, where the platform does not guess an offset. A
		## binary search over at most 128 offsets.
		offset_at : Zone, I64 -> Try(I32, [OutsideZone])
		offset_at = |Zone.(zone), at_ms| {
			if at_ms < zone.from_ms or at_ms > zone.until_ms {
				return Err(OutsideZone)
			}
			var $low = 0.U64
			var $high = zone.offsets.len()
			while $low + 1 < $high {
				middle = $low + ($high - $low) // 2
				offset = zone.offsets.get(middle) ?? crash "internal: Zone.offset_at: the middle of a nonempty range has an offset"
				if offset.from_ms <= at_ms {
					$low = middle
				} else {
					$high = middle
				}
			}
			Ok((zone.offsets.get($low) ?? crash "internal: Zone.offset_at: a checked zone has a first offset").minutes)
		}

		## Two zones are equal when they have the same name and the same
		## offsets over the same span: equal zones answer every
		## `offset_at` alike.
		is_eq : _
	}

	## Validation errors for a [ZoneTable].
	ZoneError : [
		NameTooLong,
		SpanInverted,
		OffsetCountOutOfRange,
		FirstOffsetMismatch,
		OffsetOutsideSpan,
		OffsetsNotAscending,
	]

	## Decoding errors within a single boot section body.
	SectionBodyError : [
		TruncatedLength,
		TruncatedText,
		InvalidUtf8,
		ExpectedFlag,
		TrailingBytes,
		PairsWhileUnavailable,
		MediaCountMismatch,
		LanguageCountOutOfRange,
		LanguageTooLong,
		ZoneOffsetCountOutOfRange,
		InvalidZone(ZoneError),
		LaunchFiles(FileInternal.WireError),
	]

	## Reason a specific boot section failed validation or decoding.
	SectionErrorReason : [
		MissingSection,
		MissingTag,
		UnexpectedTag({ expected : U8, got : U8 }),
		TruncatedLength,
		TruncatedBody,
		Body(SectionBodyError),
	]

	## Decoding errors for a boot environment payload.
	EnvironmentError : [
		SectionError({ tag : U8, name : Str, reason : SectionErrorReason }),
		TrailingBytes,
	]

	## Validation errors for declared media queries.
	MediaCatalogueError : [TooManyQueries(Str), InvalidQueryLength(Str), DuplicateQuery(Str)]

	## Validation errors for declared environment variable names.
	EnvCatalogueError : [TooManyVars(Str), InvalidVarName(Str), DuplicateVar(Str)]

	## Validation errors for declared custom URL schemes.
	UrlSchemeCatalogueError : [TooManySchemes(Str), InvalidScheme(Str), ForbiddenScheme(Str), DuplicateScheme(Str)]

	## Validation errors for boot storage and environment keys against declarations.
	KeyCheckError : [UndeclaredLocalKey(Str), UndeclaredSessionKey(Str), UndeclaredEnvVar(Str)]

	## Format a [ZoneError] for a contract diagnostic.
	format_zone_error : ZoneError -> Str
	format_zone_error = |err| match err {
		NameTooLong => "zone name exceeds 64 UTF-8 bytes"
		SpanInverted => "zone span starts after it ends"
		OffsetCountOutOfRange => "expected 1 to 128 zone offsets"
		FirstOffsetMismatch => "first zone offset must start at from_ms"
		OffsetOutsideSpan => "zone offset starts outside the span"
		OffsetsNotAscending => "zone offsets must start in strictly ascending order"
	}

	## Format an [EnvironmentError] for a contract diagnostic.
	format_environment_error : EnvironmentError -> Str
	format_environment_error = |err| match err {
		TrailingBytes => "contract: boot trailing bytes or unknown section"
		SectionError({ tag, name, reason }) => {
			context = "contract: boot section ${tag.to_str()} (${name})"
			detail = match reason {
				MissingSection => "missing section"
				MissingTag => "missing tag"
				UnexpectedTag({ expected, got }) => "expected tag ${expected.to_str()}, got ${got.to_str()} (unknown, repeated or out-of-order section)"
				TruncatedLength => "truncated length"
				TruncatedBody => "truncated body"
				Body(body_err) => format_section_body_error(body_err)
			}
			"${context} ${detail}"
		}
	}

	## Format a [MediaCatalogueError] for a contract diagnostic.
	format_media_catalogue_error : MediaCatalogueError -> Str
	format_media_catalogue_error = |err| match err {
		TooManyQueries(query) => "contract: more than 32 declared media queries (query \"${query}\" is over the bound)"
		InvalidQueryLength(query) => "contract: media query \"${query}\" must be 1 to 256 UTF-8 bytes"
		DuplicateQuery(query) => "contract: media query \"${query}\" is declared twice"
	}

	## Format an [EnvCatalogueError] for a contract diagnostic.
	format_env_catalogue_error : EnvCatalogueError -> Str
	format_env_catalogue_error = |err| match err {
		TooManyVars(name) => "contract: more than 64 declared environment variables (variable ${Str.inspect(name)} is over the bound)"
		InvalidVarName(name) => "contract: environment variable ${Str.inspect(name)} must be 1 to 256 UTF-8 bytes, contain no '=' or NUL, and not start with ROC_WINDOWS_SPEC"
		DuplicateVar(name) => "contract: environment variable ${Str.inspect(name)} is declared twice"
	}

	## Format a [UrlSchemeCatalogueError] for a contract diagnostic.
	format_url_scheme_catalogue_error : UrlSchemeCatalogueError -> Str
	format_url_scheme_catalogue_error = |err| match err {
		TooManySchemes(scheme) => "contract: more than 16 declared URL schemes (scheme ${Str.inspect(scheme)} is over the bound)"
		InvalidScheme(scheme) => "contract: URL scheme ${Str.inspect(scheme)} must be 2 to 32 ASCII bytes matching [a-z][a-z0-9+.-]*"
		ForbiddenScheme(scheme) => "contract: URL scheme ${Str.inspect(scheme)} is reserved and cannot be claimed as a custom app scheme"
		DuplicateScheme(scheme) => "contract: URL scheme ${Str.inspect(scheme)} is declared twice"
	}

	## Format a [KeyCheckError] for a contract diagnostic.
	format_key_check_error : KeyCheckError -> Str
	format_key_check_error = |err| match err {
		UndeclaredLocalKey(key) => "contract: boot section 2 (local-storage) pair for undeclared key \"${key}\""
		UndeclaredSessionKey(key) => "contract: boot section 11 (session-storage) pair for undeclared key ${Str.inspect(key)}"
		UndeclaredEnvVar(name) => "contract: boot section 12 (env) pair for undeclared variable ${Str.inspect(name)}"
	}

	## For boot and its harnesses: the zone a checked table describes, or
	## why the table is not one. The only way to make a zone from data.
	zone_from : ZoneTable -> Try(Zone, ZoneError)
	zone_from = |held| check_zone(held).map_ok(|_| Zone.(held))

	## For writers of boot bytes and their harnesses: the table a zone holds.
	zone_table : Zone -> ZoneTable
	zone_table = |Zone.(held)| held

	## For tests of boot's refusals only: a zone from a table that is not
	## checked, so a malformed one can be written and read back.
	zone_unchecked : ZoneTable -> Zone
	zone_unchecked = |held| Zone.(held)

	## UTC has no transitions and is valid for every I64 wall-clock timestamp.
	utc : Zone
	utc = Zone.({ name: "UTC", from_ms: -9223372036854775808, until_ms: 9223372036854775807, offsets: [{ from_ms: -9223372036854775808, minutes: 0 }] })

	## Facts decoded for a boot-based first render or an environment result:
	## the initial route, declared storage keys' values (missing keys are absent),
	## connectivity and visibility flags, declared media query values, wall time,
	## entropy seed, languages, time zone, declared session keys' values and
	## declared environment variables' values. All fields have defaults: a URL of
	## `/`, empty available storage, online and visible, with no media queries,
	## wall time and seed zero, en-US, full-range UTC and empty environment
	## variables. Each returned record is an immutable sample; another
	## environment request samples again, and timers supply time through Fired.
	Facts := {
		url : Str ?? "/",
		launch_files : List(FileInternal.File) ?? [],
		launch_files_refused : U64 ?? 0,
		storage : List((Str, Str)) ?? [],
		online : Bool ?? True,
		visible : Bool ?? True,
		storage_available : Bool ?? True,
		session : List((Str, Str)) ?? [],
		session_available : Bool ?? True,
		env : List((Str, Str)) ?? [],
		media : List((Str, Bool)) ?? [],
		now_ms : I64 ?? 0,
		seed : U128 ?? 0,
		languages : List(Str) ?? ["en-US"],
		zone : Zone ?? utc,
	}.{

		## Compare all boot facts, including initial storage and environment,
		## when a test needs to assert an exact starting context.
		is_eq : _
	}

	## Values read at boot are declared here; worker tasks are added with
	## `with_workers`. Defaults let a caller name only what differs. `zone_days`
	## declares the zone probe span on each side of mount (default 366, at most
	## 7305); zero requests only the offset at mount.
	ProgramProps := {
		storage_keys : List(Str) ?? [],
		max_inflight : U64 ?? 32,
		media : List(Str) ?? [],
		zone_days : U16 ?? 366,
		session_keys : List(Str) ?? [],
		env_vars : List(Str) ?? [],
		url_schemes : List(Str) ?? [],
		launch_files : [IgnoreLaunchFiles, AcceptLaunchFiles] ?? IgnoreLaunchFiles,
	}

	## Decode app-visible boot sections after the engine framing has been separated.
	read_environment : List(U8), List(Str) -> Try(Facts, EnvironmentError)
	read_environment = |bytes, queries| Boot.read_environment_with_handles(bytes, queries, [])

	## Decode app-visible boot sections alongside any staged cold-launch file handles
	## (section 16 `launch-files`).
	read_environment_with_handles : List(U8), List(Str), List(EngineHost.HostHandle) -> Try(Facts, EnvironmentError)
	read_environment_with_handles = |bytes, queries, launch_handles| {
		initial : Facts
		initial = { media: queries.map(|query| (query, False)) }
		var $boot = initial
		if bytes.is_empty() {
			if !launch_handles.is_empty() {
				return Err(SectionError({ tag: 16, name: "launch-files", reason: MissingSection }))
			}
			return Ok($boot)
		}
		var $at = 0.U64
		for section in boot_sections(queries) {
			if $at == bytes.len() {
				return Err(SectionError({ tag: section.tag, name: section.name, reason: MissingSection }))
			}
			tag = bytes.get($at) ? |_| SectionError({ tag: section.tag, name: section.name, reason: MissingTag })
			if tag != section.tag {
				return Err(SectionError({ tag: section.tag, name: section.name, reason: UnexpectedTag({ expected: section.tag, got: tag }) }))
			}
			length = boot_u32(bytes, $at + 1) ? |_| SectionError({ tag: section.tag, name: section.name, reason: TruncatedLength })
			start = $at + 5
			if length.to_u64() > bytes.len() - start {
				return Err(SectionError({ tag: section.tag, name: section.name, reason: TruncatedBody }))
			}
			$boot = (section.read)($boot, bytes.sublist({ start, len: length.to_u64() })) ? |reason| SectionError({ tag: section.tag, name: section.name, reason: Body(reason) })
			$at = start + length.to_u64()
		}
		if $at < bytes.len() and bytes.get($at) == Ok(16) {
			length = boot_u32(bytes, $at + 1) ? |_| SectionError({ tag: 16, name: "launch-files", reason: TruncatedLength })
			start = $at + 5
			if length.to_u64() > bytes.len() - start {
				return Err(SectionError({ tag: 16, name: "launch-files", reason: TruncatedBody }))
			}
			body = bytes.sublist({ start, len: length.to_u64() })
			received = FileInternal.decode_received(body, launch_handles) ? |err| SectionError({ tag: 16, name: "launch-files", reason: Body(LaunchFiles(err)) })
			$boot = { ..$boot, launch_files: received.files, launch_files_refused: received.refused }
			$at = start + length.to_u64()
		} else if !launch_handles.is_empty() {
			return Err(SectionError({ tag: 16, name: "launch-files", reason: MissingSection }))
		}
		if $at != bytes.len() {
			return Err(TrailingBytes)
		}
		Ok($boot)
	}

	## Encode only the declared app-visible facts, without mount or startup data.
	write_environment : Facts -> List(U8)
	write_environment = |boot| {
		location = put_section([], 1, put_str([], boot.url))
		var $storage = put_u32([if (boot.storage_available) 1 else 0], boot.storage.len().to_u32_wrap())
		for (key, value) in boot.storage {
			$storage = put_str(put_str($storage, key), value)
		}
		local = put_section(location, 2, $storage)
		online = put_section(local, 3, [if (boot.online) 1 else 0])
		visible = put_section(online, 4, [if (boot.visible) 1 else 0])
		media = put_section(visible, 6, boot.media.map(|(_, matches)| if (matches) 1 else 0))
		time = put_section(media, 7, put_u64([], boot.now_ms.to_u64_wrap()))
		seed = put_section(time, 8, put_u128([], boot.seed))
		languages = boot.languages.fold(put_u32([], boot.languages.len().to_u32_wrap()), put_str)
		zone = Boot.zone_table(boot.zone)
		var $offsets = put_u32(put_u64(put_u64(put_str([], zone.name), zone.from_ms.to_u64_wrap()), zone.until_ms.to_u64_wrap()), zone.offsets.len().to_u32_wrap())
		for offset in zone.offsets {
			$offsets = put_u32(put_u64($offsets, offset.from_ms.to_u64_wrap()), offset.minutes.to_u32_wrap())
		}
		zone_bytes = put_section(put_section(seed, 9, languages), 10, $offsets)
		body = boot.session.fold(put_u32([if (boot.session_available) 1 else 0], boot.session.len().to_u32_wrap()), |bytes, (key, value)| put_str(put_str(bytes, key), value))
		session_bytes = put_section(zone_bytes, 11, body)
		env_body = boot.env.fold(put_u32([], boot.env.len().to_u32_wrap()), |bytes, (key, value)| put_str(put_str(bytes, key), value))
		with_env = put_section(session_bytes, 12, env_body)
		launch_body = boot.launch_files.fold(
			put_u32(put_u32([], boot.launch_files.len().to_u32_wrap()), boot.launch_files_refused.to_u32_wrap()),
			|bytes, file| {
				parts = FileInternal.file_parts(file)
				put_str(put_str(put_u64(bytes, parts.size), parts.name), parts.mime)
			},
		)
		put_section(with_env, 16, launch_body)
	}

	## The boot value of a declared storage key, or `Missing` if it has none.
	boot_storage : Facts, Str -> Try(Str, [Missing])
	boot_storage = |boot, key| match boot.storage.find_first(|(k, _)| k == key) {
		Ok((_, v)) => Ok(v)
		Err(_) => Err(Missing)
	}

	## The session draft read before mount, or `Missing` when that key was absent.
	boot_session : Facts, Str -> Try(Str, [Missing])
	boot_session = |boot, key| match boot.session.find_first(|(name, _)| name == key) {
		Ok((_, value)) => Ok(value)
		Err(_) => Err(Missing)
	}

	## The boot value of a declared environment variable, or `Missing` if it was
	## unset (or undeclared). Distinguishes an empty string `Ok("")` from `Err(Missing)`.
	boot_env : Facts, Str -> Try(Str, [Missing])
	boot_env = |boot, name| match boot.env.find_first(|(k, _)| k == name) {
		Ok((_, value)) => Ok(value)
		Err(_) => Err(Missing)
	}

	## Read a declared media query's boot value. An undeclared query is an
	## explicit error, so a pure test can catch a misspelt declaration.
	boot_media : Facts, Str -> Try(Bool, [Undeclared])
	boot_media = |boot, query| match boot.media.find_first(|(name, _)| name == query) {
		Ok((_, matches)) => Ok(matches)
		Err(_) => Err(Undeclared)
	}

	## The allowlisted custom-scheme launch URL passed to the application at startup,
	## or `NoUrl` when launched normally (default location `"/"`).
	boot_url : Facts -> Try(Str, [NoUrl])
	boot_url = |boot| if (boot.url == "/" or boot.url.is_empty()) Err(NoUrl) else Ok(boot.url)

	## Validate program text before mounting: at most 32 distinct nonempty
	## media queries, each no longer than 256 UTF-8 bytes.
	media_catalogue : List(Str) -> Try(List(Str), MediaCatalogueError)
	media_catalogue = |queries| {
		var $seen = []
		for query in queries {
			if $seen.len() >= 32 {
				return Err(TooManyQueries(query))
			}
			if query.is_empty() or query.count_utf8_bytes() > 256 {
				return Err(InvalidQueryLength(query))
			}
			if $seen.contains(query) {
				return Err(DuplicateQuery(query))
			}
			$seen = $seen.append(query)
		}
		Ok(queries)
	}

	## Validate declared environment variable names before mounting: at most 64
	## distinct names (ASCII case-insensitively), each 1 to 256 UTF-8 bytes,
	## containing no '=' or NUL byte, and not starting with `ROC_WINDOWS_SPEC`.
	env_catalogue : List(Str) -> Try(List(Str), EnvCatalogueError)
	env_catalogue = |names| {
		var $seen = []
		for name in names {
			if $seen.len() >= 64 {
				return Err(TooManyVars(name))
			}
			if !valid_env_name(name) {
				return Err(InvalidVarName(name))
			}
			folded = ascii_upper(name)
			if $seen.contains(folded) {
				return Err(DuplicateVar(name))
			}
			$seen = $seen.append(folded)
		}
		Ok(names)
	}

	## Validate declared custom URL schemes before mounting: at most 16 distinct
	## lowercase ASCII schemes, 2 to 32 bytes matching `[a-z][a-z0-9+.-]*`,
	## excluding built-in and dangerous OS/web schemes.
	url_scheme_catalogue : List(Str) -> Try(List(Str), UrlSchemeCatalogueError)
	url_scheme_catalogue = |schemes| {
		var $seen = []
		var $out = []
		for scheme in schemes {
			if $seen.len() >= 16 {
				return Err(TooManySchemes(scheme))
			}
			lower = ascii_lower(scheme)
			if !valid_url_scheme(lower) {
				return Err(InvalidScheme(scheme))
			}
			if forbidden_url_schemes.contains(lower) {
				return Err(ForbiddenScheme(lower))
			}
			if $seen.contains(lower) {
				return Err(DuplicateScheme(lower))
			}
			$seen = $seen.append(lower)
			$out = $out.append(lower)
		}
		Ok($out)
	}

	## Check storage and environment variable membership after parsing, while the
	## declared key sets are available. The boot decoder never invents a key or value.
	check_keys : Facts, { local_keys : List(Str), session_keys : List(Str), env_vars : List(Str) } -> Try({}, KeyCheckError)
	check_keys = |boot, { local_keys, session_keys, env_vars }| {
		check_boot_keys(boot, local_keys) ? |UndeclaredLocalKey(key)| UndeclaredLocalKey(key)
		for (key, _) in boot.session {
			if !session_keys.contains(key) {
				return Err(UndeclaredSessionKey(key))
			}
		}
		for (name, _) in boot.env {
			if !env_vars.contains(name) {
				return Err(UndeclaredEnvVar(name))
			}
		}
		Ok({})
	}
}

format_section_body_error : Boot.SectionBodyError -> Str
format_section_body_error = |err| match err {
	TruncatedLength => "truncated length"
	TruncatedText => "truncated text"
	InvalidUtf8 => "text is not UTF-8"
	ExpectedFlag => "expected a flag (0 or 1)"
	TrailingBytes => "unexpected trailing bytes in body"
	PairsWhileUnavailable => "pairs while storage is unavailable"
	MediaCountMismatch => "media flag count differs from declared query count"
	LanguageCountOutOfRange => "expected 1 to 16 languages"
	LanguageTooLong => "language exceeds 64 UTF-8 bytes"
	ZoneOffsetCountOutOfRange => "expected 1 to 128 zone offsets"
	InvalidZone(zone_err) => Boot.format_zone_error(zone_err)
	LaunchFiles(wire_err) => FileInternal.format_wire_error(wire_err)
}

put_u32 : List(U8), U32 -> List(U8)
put_u32 = |buf, v| buf.append(v.to_u8_wrap()).append(v.shr_zf_wrap(8).to_u8_wrap()).append(v.shr_zf_wrap(16).to_u8_wrap()).append(v.shr_zf_wrap(24).to_u8_wrap())

put_u64 : List(U8), U64 -> List(U8)
put_u64 = |buf, v| put_u32(put_u32(buf, v.to_u32_wrap()), v.shr_zf_wrap(32).to_u32_wrap())

put_str : List(U8), Str -> List(U8)
put_str = |buf, s| {
	var $b = put_u32(buf, s.count_utf8_bytes().to_u32_wrap())
	for byte in s.iter_utf8() {
		$b = $b.append(byte)
	}
	$b
}

## The boot section decoders consume bounded bodies, so a malformed field
## cannot shift the following section. Every nonempty payload must contain
## each row, in order.
boot_sections : List(Str) -> List({ tag : U8, name : Str, read : Boot.Facts, List(U8) -> Try(Boot.Facts, Boot.SectionBodyError) })
boot_sections = |queries| [
	{
		tag: 1,
		name: "location",
		read: |boot, body| {
			(url, at) = boot_str(body, 0) ? lift_str_err
			boot_end(body, at) ? |_| TrailingBytes
			Ok({ ..boot, url })
		},
	},
	{
		tag: 2,
		name: "local-storage",
		read: |boot, body| {
			available = boot_flag(body, 0) ? |_| ExpectedFlag
			count = (boot_u32(body, 1) ? |_| TruncatedLength).to_u64()
			var $at = 5.U64
			var $pairs = []
			var $index = 0.U64
			while $index < count {
				(key, next) = boot_str(body, $at) ? lift_str_err
				(value, end) = boot_str(body, next) ? lift_str_err
				$pairs = $pairs.append((key, value))
				$at = end
				$index = $index + 1
			}
			boot_end(body, $at) ? |_| TrailingBytes
			if !available and !$pairs.is_empty() {
				return Err(PairsWhileUnavailable)
			}
			Ok({ ..boot, storage: $pairs, storage_available: available })
		},
	},
	{
		tag: 3,
		name: "connectivity",
		read: |boot, body| {
			online = boot_flag(body, 0) ? |_| ExpectedFlag
			boot_end(body, 1) ? |_| TrailingBytes
			Ok({ ..boot, online })
		},
	},
	{
		tag: 4,
		name: "visibility",
		read: |boot, body| {
			visible = boot_flag(body, 0) ? |_| ExpectedFlag
			boot_end(body, 1) ? |_| TrailingBytes
			Ok({ ..boot, visible })
		},
	},
	{
		tag: 6,
		name: "media",
		read: |boot, body| {
			if body.len() != queries.len() {
				return Err(MediaCountMismatch)
			}
			var $pairs = []
			var $at = 0.U64
			for query in queries {
				matches = boot_flag(body, $at) ? |_| ExpectedFlag
				$pairs = $pairs.append((query, matches))
				$at = $at + 1
			}
			Ok({ ..boot, media: $pairs })
		},
	},
	{
		tag: 7,
		name: "time",
		read: |boot, body| {
			now_ms = (boot_u64(body, 0) ? |_| TruncatedLength).to_i64_wrap()
			boot_end(body, 8) ? |_| TrailingBytes
			Ok({ ..boot, now_ms })
		},
	},
	{
		tag: 8,
		name: "seed",
		read: |boot, body| {
			low = (boot_u64(body, 0) ? |_| TruncatedLength).to_u128()
			high = (boot_u64(body, 8) ? |_| TruncatedLength).to_u128()
			boot_end(body, 16) ? |_| TrailingBytes
			Ok({ ..boot, seed: low + high.shl_wrap(64) })
		},
	},
	{
		tag: 9,
		name: "languages",
		read: |boot, body| {
			count = (boot_u32(body, 0) ? |_| TruncatedLength).to_u64()
			if count == 0 or count > 16 {
				return Err(LanguageCountOutOfRange)
			}
			var $at = 4.U64
			var $languages = []
			while $languages.len() < count {
				(language, after) = boot_str(body, $at) ? lift_str_err
				if language.count_utf8_bytes() > 64 {
					return Err(LanguageTooLong)
				}
				$languages = $languages.append(language)
				$at = after
			}
			boot_end(body, $at) ? |_| TrailingBytes
			Ok({ ..boot, languages: $languages })
		},
	},
	{
		tag: 10,
		name: "time-zone",
		read: |boot, body| {
			(name, after_name) = boot_str(body, 0) ? lift_str_err
			from_ms = (boot_u64(body, after_name) ? |_| TruncatedLength).to_i64_wrap()
			until_ms = (boot_u64(body, after_name + 8) ? |_| TruncatedLength).to_i64_wrap()
			count = (boot_u32(body, after_name + 16) ? |_| TruncatedLength).to_u64()
			if count == 0 or count > 128 {
				return Err(ZoneOffsetCountOutOfRange)
			}
			var $at = after_name + 20
			var $offsets = []
			while $offsets.len() < count {
				start = (boot_u64(body, $at) ? |_| TruncatedLength).to_i64_wrap()
				minutes = (boot_u32(body, $at + 8) ? |_| TruncatedLength).to_i32_wrap()
				$offsets = $offsets.append({ from_ms: start, minutes })
				$at = $at + 12
			}
			boot_end(body, $at) ? |_| TrailingBytes
			zone = Boot.zone_from({ name, from_ms, until_ms, offsets: $offsets }) ? |err| InvalidZone(err)
			Ok({ ..boot, zone })
		},
	},
	{
		tag: 11,
		name: "session-storage",
		read: |boot, body| {
			available = boot_flag(body, 0) ? |_| ExpectedFlag
			count = (boot_u32(body, 1) ? |_| TruncatedLength).to_u64()
			var $at = 5.U64
			var $pairs = []
			var $index = 0.U64
			while $index < count {
				(key, next) = boot_str(body, $at) ? lift_str_err
				(value, end) = boot_str(body, next) ? lift_str_err
				$pairs = $pairs.append((key, value))
				$at = end
				$index = $index + 1
			}
			boot_end(body, $at) ? |_| TrailingBytes
			if !available and !$pairs.is_empty() {
				return Err(PairsWhileUnavailable)
			}
			Ok({ ..boot, session: $pairs, session_available: available })
		},
	},
	{
		tag: 12,
		name: "env",
		read: |boot, body| {
			count = (boot_u32(body, 0) ? |_| TruncatedLength).to_u64()
			var $at = 4.U64
			var $pairs = []
			var $index = 0.U64
			while $index < count {
				(key, next) = boot_str(body, $at) ? lift_str_err
				(value, end) = boot_str(body, next) ? lift_str_err
				$pairs = $pairs.append((key, value))
				$at = end
				$index = $index + 1
			}
			boot_end(body, $at) ? |_| TrailingBytes
			Ok({ ..boot, env: $pairs })
		},
	},
]

lift_str_err : [TruncatedLength, TruncatedText, InvalidUtf8] -> Boot.SectionBodyError
lift_str_err = |err| match err {
	TruncatedLength => TruncatedLength
	TruncatedText => TruncatedText
	InvalidUtf8 => InvalidUtf8
}

check_zone : Boot.ZoneTable -> Try({}, Boot.ZoneError)
check_zone = |zone| {
	if zone.name.count_utf8_bytes() > 64 {
		return Err(NameTooLong)
	}
	if zone.from_ms > zone.until_ms {
		return Err(SpanInverted)
	}
	if zone.offsets.is_empty() or zone.offsets.len() > 128 {
		return Err(OffsetCountOutOfRange)
	}
	first = zone.offsets.first() ?? crash "internal: zone has no first offset"
	if first.from_ms != zone.from_ms {
		return Err(FirstOffsetMismatch)
	}
	var $previous = zone.from_ms
	var $first = True
	for offset in zone.offsets {
		if offset.from_ms < zone.from_ms or offset.from_ms > zone.until_ms {
			return Err(OffsetOutsideSpan)
		}
		if !$first and offset.from_ms <= $previous {
			return Err(OffsetsNotAscending)
		}
		$first = False
		$previous = offset.from_ms
	}
	Ok({})
}

boot_u64 : List(U8), U64 -> Try(U64, [TruncatedLength])
boot_u64 = |bytes, at| {
	low = boot_u32(bytes, at)?.to_u64()
	high = boot_u32(bytes, at + 4)?.to_u64()
	Ok(low + high.shl_wrap(32))
}

put_u128 : List(U8), U128 -> List(U8)
put_u128 = |bytes, seed| {
	var $bytes = bytes
	var $seed = seed
	var $index = 0.U64
	while $index < 16 {
		$bytes = $bytes.append($seed.to_u8_wrap())
		$seed = $seed.shr_zf_wrap(8)
		$index = $index + 1
	}
	$bytes
}

boot_u32 : List(U8), U64 -> Try(U32, [TruncatedLength])
boot_u32 = |bytes, at| match bytes.sublist({ start: at, len: 4 }) {
	[a, b, c, d] => Ok(a.to_u32() + b.to_u32().shl_wrap(8) + c.to_u32().shl_wrap(16) + d.to_u32().shl_wrap(24))
	_ => Err(TruncatedLength)
}

boot_str : List(U8), U64 -> Try((Str, U64), [TruncatedLength, TruncatedText, InvalidUtf8])
boot_str = |bytes, at| {
	count = (boot_u32(bytes, at) ? |_| TruncatedLength).to_u64()
	start = at + 4
	if count > bytes.len() - start {
		return Err(TruncatedText)
	}
	text = Str.from_utf8(bytes.sublist({ start, len: count })) ? |_| InvalidUtf8
	Ok((text, start + count))
}

boot_flag : List(U8), U64 -> Try(Bool, [ExpectedFlag])
boot_flag = |bytes, at| match bytes.get(at) {
	Ok(0) => Ok(False)
	Ok(1) => Ok(True)
	_ => Err(ExpectedFlag)
}

boot_end : List(U8), U64 -> Try({}, [TrailingBytes])
boot_end = |bytes, at| if (at == bytes.len()) Ok({}) else Err(TrailingBytes)

put_section : List(U8), U8, List(U8) -> List(U8)
put_section = |bytes, tag, body| put_u32(bytes.append(tag), body.len().to_u32_wrap()).concat(body)

check_boot_keys : Boot.Facts, List(Str) -> Try({}, [UndeclaredLocalKey(Str)])
check_boot_keys = |boot, keys| {
	for (key, _) in boot.storage {
		if !keys.contains(key) {
			return Err(UndeclaredLocalKey(key))
		}
	}
	Ok({})
}

ascii_upper : Str -> Str
ascii_upper = |text| Str.from_utf8(text.to_utf8().map(|byte| if (byte >= 'a' and byte <= 'z') byte - 32 else byte)) ?? crash "internal: Boot.ascii_upper: ASCII case conversion preserves UTF-8"

ascii_lower : Str -> Str
ascii_lower = |text| Str.from_utf8(text.to_utf8().map(|byte| if (byte >= 'A' and byte <= 'Z') byte + 32 else byte)) ?? crash "internal: Boot.ascii_lower: ASCII case conversion preserves UTF-8"

forbidden_url_schemes : List(Str)
forbidden_url_schemes = [
	"http",
	"https",
	"file",
	"ftp",
	"ws",
	"wss",
	"data",
	"javascript",
	"vbscript",
	"mailto",
	"tel",
	"ms-settings",
	"ms-windows-store",
	"shell",
	"cmd",
	"powershell",
]

valid_url_scheme : Str -> Bool
valid_url_scheme = |scheme| {
	bytes = scheme.to_utf8()
	if bytes.len() < 2 or bytes.len() > 32 {
		return False
	}
	first = bytes.get(0) ?? 0
	if !(first >= 'a' and first <= 'z') {
		return False
	}
	bytes.drop_first(1).all(|b| (b >= 'a' and b <= 'z') or (b >= '0' and b <= '9') or b == '+' or b == '.' or b == '-')
}

valid_env_name : Str -> Bool
valid_env_name = |name| {
	bytes = name.to_utf8()
	!bytes.is_empty()
		and bytes.len() <= 256
		and !bytes.any(|byte| byte == 0 or byte == '=')
		and !ascii_upper(name).starts_with("ROC_WINDOWS_SPEC")
}

## Empty boot bytes and a partial Facts record share the public defaults.
expect {
	boot = read_default([])?
	partial : Boot.Facts
	partial = { url: "/a" }
	{ boot, partial } == { boot: Boot.Facts.{}, partial: Boot.Facts.{ url: "/a", online: True, visible: True, storage_available: True, storage: [] } }
}

## Every accepted nonempty payload is the exact encoding of its boot value.
expect {
	boot : Boot.Facts
	boot = { url: "/a?q#b", storage: [("theme", "")], online: False, visible: False }
	encoded = Boot.write_environment(boot)
	decoded = read_default(encoded)?
	{ boot: decoded, bytes: Boot.write_environment(decoded) } == { boot, bytes: encoded }
}

## Sections reject unknown, repeated, out-of-order and missing tags.
expect {
	location = put_section([], 1, put_str([], "/"))
	local = put_section([], 2, put_u32([1], 0))
	actual = [Boot.read_environment([9], []), Boot.read_environment(location.concat(location), []), Boot.read_environment(local, []), Boot.read_environment(location, [])].map(|res| res.map_err(Boot.format_environment_error))
	actual == [
		Err("contract: boot section 1 (location) expected tag 1, got 9 (unknown, repeated or out-of-order section)"),
		Err("contract: boot section 2 (local-storage) expected tag 2, got 1 (unknown, repeated or out-of-order section)"),
		Err("contract: boot section 1 (location) expected tag 1, got 2 (unknown, repeated or out-of-order section)"),
		Err("contract: boot section 2 (local-storage) missing section"),
	]
}

## Lengths, UTF-8 and trailing bytes are checked inside their owning section.
expect {
	actual = [Boot.read_environment([1], []), Boot.read_environment([1, 9, 0, 0, 0], []), Boot.read_environment(put_section([], 1, put_str([], "/").append(0)), []), Boot.read_environment(put_section([], 1, [1, 0, 0, 0, 255]), [])].map(|res| res.map_err(Boot.format_environment_error))
	actual == [
		Err("contract: boot section 1 (location) truncated length"),
		Err("contract: boot section 1 (location) truncated body"),
		Err("contract: boot section 1 (location) unexpected trailing bytes in body"),
		Err("contract: boot section 1 (location) text is not UTF-8"),
	]
}

## Unavailable storage cannot carry pairs, and undeclared keys are refused.
expect {
	boot : Boot.Facts
	boot = { storage: [("secret", "value")] }
	unavailable = Boot.write_environment({ ..boot, storage_available: False })
	{
		unavailable: read_default(unavailable).map_err(Boot.format_environment_error),
		undeclared: check_boot_keys(boot, []).map_err(|UndeclaredLocalKey(k)| Boot.format_key_check_error(UndeclaredLocalKey(k))),
		declared: check_boot_keys(boot, ["secret", "secret"]),
	} == {
		unavailable: Err("contract: boot section 2 (local-storage) pairs while storage is unavailable"),
		undeclared: Err("contract: boot section 2 (local-storage) pair for undeclared key \"secret\""),
		declared: Ok({}),
	}
}

## Media boot flags retain the declared order, and empty bytes default to False.
expect {
	queries = ["(prefers-color-scheme: dark)", "(prefers-reduced-motion: reduce)"]
	boot : Boot.Facts
	boot = { media: [(queries.get(0)?, True), (queries.get(1)?, False)] }
	decoded = Boot.read_environment(Boot.write_environment(boot), queries)?
	defaults = Boot.read_environment([], queries)?
	{ values: decoded.media, defaults: defaults.media, undeclared: Boot.boot_media(decoded, "absent") } == {
		values: boot.media,
		defaults: [(queries.get(0)?, False), (queries.get(1)?, False)],
		undeclared: Err(Undeclared),
	}
}

## A media body has one strict flag per declared query, with no ignored tail.
expect {
	bytes = Boot.write_environment({ media: [("a", True)] })
	[Boot.read_environment(bytes, []).is_err(), Boot.read_environment(bytes, ["a", "b"]).is_err(), Boot.read_environment(bytes.take_first(37).append(2).concat(bytes.drop_first(38)), ["a"]).is_err(), Boot.read_environment(bytes.append(0), ["a"]).is_err()] == [True, True, True, True]
}

## The media catalogue rejects duplicates and oversize declarations.
expect {
	var $queries = []
	for index in 0.U64..<32 {
		$queries = $queries.append("q${index.to_str()}")
	}
	queries = $queries
	{ full: Boot.media_catalogue(queries).is_ok(), excess: Boot.media_catalogue(queries.append("last")).is_err(), empty: Boot.media_catalogue([""]).is_err(), long: Boot.media_catalogue([Str.repeat("x", 257)]).is_err(), duplicate: Boot.media_catalogue(["a", "a"]).is_err() } == {
		full: True,
		excess: True,
		empty: True,
		long: True,
		duplicate: True,
	}
}

## Signed wall time, all seed bits and bounded author data survive the wire.
expect {
	boot : Boot.Facts
	boot = { now_ms: -9223372036854775808, seed: 340282366920938463463374607431768211455, languages: ["", "en-AU"], zone: Boot.zone_unchecked({ name: "test", from_ms: -100, until_ms: 100, offsets: [{ from_ms: -100, minutes: -60 }, { from_ms: 0, minutes: 90 }] }) }
	read_default(Boot.write_environment(boot)) == Ok(boot)
}

## Zone lookup includes both endpoints and rejects malformed tables.
expect {
	zone = Boot.zone_from({ name: "test", from_ms: -100.I64, until_ms: 100.I64, offsets: [{ from_ms: -100.I64, minutes: -60.I32 }, { from_ms: 0.I64, minutes: 90.I32 }] })?
	[-101.I64, -100, -1, 0, 100, 101].map(|at| zone.offset_at(at)) == [Err(OutsideZone), Ok(-60), Ok(-60), Ok(90), Ok(90), Err(OutsideZone)]
		and Boot.utc.offset_at(-9223372036854775808) == Ok(0)
		and Boot.utc.offset_at(9223372036854775807) == Ok(0)
		and Boot.zone_from({ name: "x", from_ms: 0, until_ms: 1, offsets: [{ from_ms: 1, minutes: 0 }] }).is_err()
}

## Boot rejects malformed language and zone facts instead of repairing them.
expect {
	base : Boot.Facts
	base = {}
	utc_table = Boot.zone_table(Boot.utc)
	bad = [
		{ ..base, languages: [] },
		{ ..base, languages: List.repeat("x", 17) },
		{ ..base, languages: [Str.repeat("λ", 33)] },
		{ ..base, zone: Boot.zone_unchecked({ ..utc_table, name: Str.repeat("x", 65) }) },
		{ ..base, zone: Boot.zone_unchecked({ ..utc_table, from_ms: 1, until_ms: 0 }) },
		{ ..base, zone: Boot.zone_unchecked({ ..utc_table, offsets: [] }) },
		{ ..base, zone: Boot.zone_unchecked({ ..utc_table, offsets: [{ from_ms: 0, minutes: 0 }] }) },
		{ ..base, zone: Boot.zone_unchecked({ name: "x", from_ms: 0, until_ms: 1, offsets: [{ from_ms: 0, minutes: 0 }, { from_ms: 0, minutes: 1 }] }) },
		{ ..base, zone: Boot.zone_unchecked({ name: "x", from_ms: 0, until_ms: 1, offsets: [{ from_ms: 0, minutes: 0 }, { from_ms: 2, minutes: 1 }] }) },
	]
	bad.all(|boot| read_default(Boot.write_environment(boot)).is_err()) and read_default(Boot.write_environment({ zone: Boot.zone_unchecked({ name: "", from_ms: 0, until_ms: 0, offsets: [{ from_ms: 0, minutes: -2147483648 }] }) })).is_ok()
}

## Session values retain their own availability, independent of local storage.
expect {
	boot = read_default(Boot.write_environment({ storage: [("saved", "old")], session: [("draft", "new λ")] }))?
	{ session: Boot.boot_session(boot, "draft"), local: Boot.boot_storage(boot, "saved"), missing: Boot.boot_session(boot, "absent"), unavailable: read_default(Boot.write_environment({ session_available: False, session: [("draft", "x")] })).is_err() } == { session: Ok("new λ"), local: Ok("old"), missing: Err(Missing), unavailable: True }
}

## Declared environment variables round-trip section 12, distinguishing empty from unset.
expect {
	boot : Boot.Facts
	boot = { env: [("APP_EXPERIMENTAL_FEATURES", "1"), ("APP_EMPTY", ""), ("APP_UTF8", "βeta")] }
	encoded = Boot.write_environment(boot)
	decoded = read_default(encoded)?
	{
		round_trip: decoded == boot,
		bytes_match: Boot.write_environment(decoded) == encoded,
		flag: Boot.boot_env(decoded, "APP_EXPERIMENTAL_FEATURES"),
		empty: Boot.boot_env(decoded, "APP_EMPTY"),
		utf8: Boot.boot_env(decoded, "APP_UTF8"),
		missing: Boot.boot_env(decoded, "APP_ABSENT"),
	} == {
		round_trip: True,
		bytes_match: True,
		flag: Ok("1"),
		empty: Ok(""),
		utf8: Ok("βeta"),
		missing: Err(Missing),
	}
}

## Boot key checks reject undeclared environment variables alongside storage keys.
expect {
	boot : Boot.Facts
	boot = { env: [("APP_FLAG", "1")] }
	{
		declared: Boot.check_keys(boot, { local_keys: [], session_keys: [], env_vars: ["APP_FLAG"] }),
		undeclared: Boot.check_keys(boot, { local_keys: [], session_keys: [], env_vars: [] }).map_err(Boot.format_key_check_error),
	} == {
		declared: Ok({}),
		undeclared: Err("contract: boot section 12 (env) pair for undeclared variable \"APP_FLAG\""),
	}
}

## The env catalogue enforces bounds, forbidden bytes, reserved prefixes and case-insensitive uniqueness.
expect {
	var $vars = []
	for index in 0.U64..<64 {
		$vars = $vars.append("APP_VAR_${index.to_str()}")
	}
	vars = $vars
	with_nul = Str.from_utf8([65, 0, 66]) ?? ""
	{
		full: Boot.env_catalogue(vars).is_ok(),
		excess: match Boot.env_catalogue(vars.append("APP_OVER")) {
			Err(TooManyVars("APP_OVER")) => True
			_ => False
		},
		empty: Boot.env_catalogue([""]) == Err(InvalidVarName("")),
		max_len: Boot.env_catalogue([Str.repeat("A", 256)]).is_ok(),
		too_long: Boot.env_catalogue([Str.repeat("A", 257)]).is_err(),
		equals: Boot.env_catalogue(["A=B"]) == Err(InvalidVarName("A=B")),
		hidden_drive: Boot.env_catalogue(["=C:"]) == Err(InvalidVarName("=C:")),
		nul: Boot.env_catalogue([with_nul]) == Err(InvalidVarName(with_nul)),
		reserved_upper: Boot.env_catalogue(["ROC_WINDOWS_SPEC"]) == Err(InvalidVarName("ROC_WINDOWS_SPEC")),
		reserved_prefix: Boot.env_catalogue(["roc_windows_spec_verify"]) == Err(InvalidVarName("roc_windows_spec_verify")),
		reserved_mixed: Boot.env_catalogue(["Roc_Windows_Spec_Foo"]) == Err(InvalidVarName("Roc_Windows_Spec_Foo")),
		dup_exact: Boot.env_catalogue(["APP_FLAG", "APP_FLAG"]) == Err(DuplicateVar("APP_FLAG")),
		dup_case: Boot.env_catalogue(["APP_FLAG", "app_flag"]) == Err(DuplicateVar("app_flag")),
	} == {
		full: True,
		excess: True,
		empty: True,
		max_len: True,
		too_long: True,
		equals: True,
		hidden_drive: True,
		nul: True,
		reserved_upper: True,
		reserved_prefix: True,
		reserved_mixed: True,
		dup_exact: True,
		dup_case: True,
	}
}

read_default : List(U8) -> Try(Boot.Facts, Boot.EnvironmentError)
read_default = |bytes| Boot.read_environment(bytes, [])

## URL scheme catalogue normalizes case, caps count, and blocks forbidden OS/web schemes.
expect {
	var $full = []
	for index in 0.U64..<16 {
		$full = $full.append("s${index.to_str()}")
	}
	[
		Boot.url_scheme_catalogue(["MyApp", "roc-todos+v2.1"]) == Ok(["myapp", "roc-todos+v2.1"]),
		Boot.url_scheme_catalogue($full).is_ok(),
		Boot.url_scheme_catalogue($full.append("s16")) == Err(TooManySchemes("s16")),
		Boot.url_scheme_catalogue(["c"]) == Err(InvalidScheme("c")),
		Boot.url_scheme_catalogue(["1bad"]) == Err(InvalidScheme("1bad")),
		Boot.url_scheme_catalogue(["my_app"]) == Err(InvalidScheme("my_app")),
		Boot.url_scheme_catalogue(["HTTPS"]) == Err(ForbiddenScheme("https")),
		Boot.url_scheme_catalogue(["file"]) == Err(ForbiddenScheme("file")),
		Boot.url_scheme_catalogue(["powershell"]) == Err(ForbiddenScheme("powershell")),
		Boot.url_scheme_catalogue(["myapp", "MYAPP"]) == Err(DuplicateScheme("myapp")),
	]
		== List.repeat(True, 10)
}

## Boot section 16 decodes cold-launch file handles and refused count alongside handles.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	file = FileInternal.blob_snapshot(blob, { name: "notes.txt", mime: "text/plain", size: 99 })
	boot : Boot.Facts
	boot = { url: "myapp://open", launch_files: [file], launch_files_refused: 2 }
	encoded = Boot.write_environment(boot)
	decoded = Boot.read_environment_with_handles(encoded, [], [blob])?
	decoded == boot
		and Boot.read_environment_with_handles(encoded, [], []).is_err()
}
