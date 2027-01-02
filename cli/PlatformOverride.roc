## Parse the platform declared by a Roc app and plan its replacement.
PlatformOverride := [].{
	Choice : [DefaultPlatform, ReplacePlatform(Str)]
	PathStyle : [Posix, Windows]

	## The dependency source as written in the app header.
	source : Str -> Try(Str, [NoPlatformInHeader])
	source = |header| header_source(header.to_utf8())

	args : { header : Str, override : Choice } -> Try(List(Str), [NoPlatformInHeader])
	args = |{ header, override }|
		match override {
			DefaultPlatform => Ok([])
			ReplacePlatform(replacement) => PlatformOverride.source(header).map_ok(|declared| ["--replace-dep", declared, replacement])
		}

	## Roc dependency sources are plain string literals. Match the compiler's
	## restrictions on escapes, interpolation and nonprintable characters.
	can_declare : Str -> Bool
	can_declare = |value| !value.is_empty()
		and !["\\", "\"", "\u(0024){"].any(|token_text| value.contains(token_text))
		and printable(value.to_utf8())

	## Resolve a local header path lexically, as Roc does before checking the
	## filesystem. Both the argument's starting path and this result are absolute.
	lexical_path : Str, PathStyle -> Str
	lexical_path = |path, style| {
		{ volume, parts } = components(path, style)
		"${volume}/${Str.join_with(parts, "/")}"
	}

	## Express an absolute destination relative to an absolute source directory.
	relative_path : Str, Str, PathStyle -> Try(Str, [DifferentVolumes])
	relative_path = |from, to, style| {
		a = components(from, style)
		b = components(to, style)
		same_volume = if (style == Windows) a.volume.with_ascii_lowercased() == b.volume.with_ascii_lowercased() else a.volume == b.volume
		if same_volume {
			Ok(relative_parts(a.parts, b.parts))
		} else {
			Err(DifferentVolumes)
		}
	}

	is_url : Str -> Bool
	is_url = |value| value.starts_with("https://") or value.starts_with("http://")
}

## Match the tokenizer's literal restrictions on UTF-8 text. Tabs are allowed.
printable : List(U8) -> Bool
printable = |bytes|
	match bytes {
		[b, ..] if (b < 0x20 and b != '\t') or b == 0x7F => Bool.False
		[0xC2, b, ..] if b >= 0x80 and b <= 0x9F => Bool.False
		[0xEF, 0xBF, b, ..] if b == 0xBE or b == 0xBF => Bool.False
		# Roc rejects Unicode Bidi_Control anywhere in source.
		[0xD8, 0x9C, ..] => Bool.False # U+061C
		[0xE2, 0x80, b, ..] if b == 0x8E or b == 0x8F => Bool.False # U+200E–200F
		[0xE2, 0x80, b, ..] if b >= 0xAA and b <= 0xAE => Bool.False # U+202A–202E
		[0xE2, 0x81, b, ..] if b >= 0xA6 and b <= 0xA9 => Bool.False # U+2066–2069
		[_, .. as rest] => printable(rest)
		[] => Bool.True
	}

## Interpret Windows drive and UNC prefixes only on Windows.
components : Str, PlatformOverride.PathStyle -> { volume : Str, parts : List(Str) }
components = |path, style| {
	text = if (style == Windows) windows_path(path) else path
	(volume, parts) = match text.split_on("/") {
		["", "", server, share, .. as rest] if style == Windows => ("//${server}/${share}", rest)
		[root, .. as rest] => (root, rest)
		[] => ("", [])
	}
	normalized = parts.fold(
		[],
		|seen, part| match part {
			"" | "." => seen
			".." => seen.drop_last(1)
			_ => seen.append(part)
		},
	)
	{ volume, parts: normalized }
}

windows_path : Str -> Str
windows_path = |path| {
	text = path.replace_each("\\", "/")
	if text.starts_with("//?/UNC/") {
		"//${text.drop_prefix("//?/UNC/")}"
	} else {
		text.drop_prefix("//?/")
	}
}

relative_parts : List(Str), List(Str) -> Str
relative_parts = |from, to|
	match (from, to) {
		([a, .. as left], [b, .. as right]) if a == b => relative_parts(left, right)
		_ => Str.join_with(List.repeat("..", from.len()).concat(to), "/")
	}

## Read the header's tokens only. Comments can appear wherever whitespace can.
header_source : List(U8) -> Try(Str, [NoPlatformInHeader])
header_source = |bytes| {
	after_app = consume(bytes, Word("app"))?
	names = consume(after_app, Mark('['))?
	after_names = exposed_names(names)?
	entries = consume(after_names, Mark('{'))?
	dependencies(entries, Err(NoPlatformInHeader))
}

exposed_names : List(U8) -> Try(List(U8), [NoPlatformInHeader])
exposed_names = |bytes|
	match token(bytes) {
		(Mark(']'), rest) => Ok(rest)
		(Word(_), rest) | (Mark(','), rest) | (Mark('.'), rest) | (Mark('*'), rest) => exposed_names(rest)
		_ => Err(NoPlatformInHeader)
	}

dependencies : List(U8), Try(Str, [NoPlatformInHeader]) -> Try(Str, [NoPlatformInHeader])
dependencies = |bytes, found|
	match token(bytes) {
		(Mark('}'), _) => found
		(Word(_), after_name) => {
			declaration = consume(after_name, Mark(':'))?
			match token(declaration) {
				(Quoted(_), rest) => dependency_end(rest, found)
				(Word("platform"), source_bytes) if found.is_err() =>
					match token(source_bytes) {
						(Quoted(path), rest) if PlatformOverride.can_declare(path) => dependency_end(rest, Ok(path))
						_ => Err(NoPlatformInHeader)
					}
				_ => Err(NoPlatformInHeader)
			}
		}
		_ => Err(NoPlatformInHeader)
	}

dependency_end : List(U8), Try(Str, [NoPlatformInHeader]) -> Try(Str, [NoPlatformInHeader])
dependency_end = |bytes, found|
	match token(bytes) {
		(Mark('}'), _) => found
		(Mark(','), rest) => dependencies(rest, found)
		_ => Err(NoPlatformInHeader)
	}

Token : [Word(Str), Quoted(Str), Mark(U8), End]

consume : List(U8), Token -> Try(List(U8), [NoPlatformInHeader])
consume = |bytes, expected| {
	(found, rest) = token(bytes)
	if (found == expected) Ok(rest) else Err(NoPlatformInHeader)
}

token : List(U8) -> (Token, List(U8))
token = |bytes|
	match bytes {
		[b, .. as rest] if b == ' ' or b == '\t' or b == '\r' or b == '\n' => token(rest)
		['#', .. as rest] => token(rest.drop_first(rest.find_first_index(|b| b == '\n') ?? rest.len()))
		['"', .. as rest] =>
			match rest.find_first_index(|b| b == '"' or b == '\r' or b == '\n') {
				Ok(end) if rest.get(end) == Ok('"') =>
					(Quoted(Str.from_utf8_lossy(rest.take_first(end))), rest.drop_first(end + 1))
				_ => (End, [])
			}
		[b, .. as rest] if is_word(b) => {
			end = rest.find_first_index(|next| !is_word(next)) ?? rest.len()
			(Word(Str.from_utf8_lossy(bytes.take_first(end + 1))), rest.drop_first(end))
		}
		[b, .. as rest] => (Mark(b), rest)
		[] => (End, [])
	}

is_word : U8 -> Bool
is_word = |b| (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') or (b >= '0' and b <= '9') or b == '_' or b == '!'

expect PlatformOverride.lexical_path("//private/tmp/app/src/missing/../../platform/main.roc", Posix) == "/private/tmp/app/platform/main.roc"
	and PlatformOverride.lexical_path("C:\\app\\src\\missing\\..\\platform\\main.roc", Windows) == "C:/app/src/platform/main.roc"

expect PlatformOverride.relative_path("//private/tmp/new/src", "/private/tmp/platform/main.roc", Posix) == Ok("../../platform/main.roc")
	and PlatformOverride.relative_path("/apps/new/src", "/work/platform/main.roc", Posix) == Ok("../../../work/platform/main.roc")
	and PlatformOverride.relative_path("C:/apps/new/src", "c:/apps/platform/main.roc", Windows) == Ok("../../platform/main.roc")
	and PlatformOverride.relative_path("C:/apps/new/src", "D:/platform/main.roc", Windows) == Err(DifferentVolumes)
	and PlatformOverride.relative_path("//server/share/apps/src", "//server/other/platform/main.roc", Windows) == Err(DifferentVolumes)

expect ["\u(0000)", "\u(000B)", "\u(000C)", "\u(001F)", "\u(007F)", "\u(0085)", "\u(009F)"].all(|character| !PlatformOverride.can_declare("path${character}/main.roc"))
	and !PlatformOverride.can_declare(Str.from_utf8_lossy([0xEF, 0xBF, 0xBF]))
	and PlatformOverride.can_declare("path with \t and Ω/main.roc")

expect {
	controls = ["\u(061C)", "\u(200E)", "\u(200F)", "\u(202A)", "\u(202B)", "\u(202C)", "\u(202D)", "\u(202E)", "\u(2066)", "\u(2067)", "\u(2068)", "\u(2069)"]
	controls.all(|character| !PlatformOverride.can_declare("path${character}/main.roc"))
		and PlatformOverride.can_declare("עברית/العربية/main.roc")
		and PlatformOverride.can_declare("path\u(FEFF)/main.roc")
}
