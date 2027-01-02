import Icon

## Application metadata from `windows.json` and CLI flags.
Meta := [].{

	file : Str
	file = "windows.json"

	MsiMetadata : { id : Str, version : Str, publisher : Str }

	AppMetadata : { installer : MsiMetadata, icon : Try(Str, [Missing]), display_name : Try(Str, [Missing]), aumid : Try(Str, [Missing]) }

	Fields : { id : Str, version : Str, publisher : Str }

	none : Fields
	none = { id: "", version: "", publisher: "" }

	empty_metadata : MsiMetadata
	empty_metadata = { id: "", version: "", publisher: "" }

	empty_app_metadata : AppMetadata
	empty_app_metadata = { installer: empty_metadata, icon: Err(Missing), display_name: Err(Missing), aumid: Err(Missing) }

	ManifestJsonError : [
		TooLarge,
		ExpectedObject,
		ExpectedString,
		UnterminatedString,
		InvalidFieldName,
		DuplicateField(Str),
		ExpectedColon(Str),
		NestedTooDeeply,
		UnbalancedValue,
		UnterminatedValue,
		ExpectedObjectEnd,
	]

	MetadataError : [
		Json(ManifestJsonError),
		MovedCapabilities,
		UnknownField(Str),
		FieldNotString(Str),
		InvalidDisplayName,
		InvalidAumid,
	]

	moved_capabilities : Str
	moved_capabilities = "capabilities no longer belong here; grant HTTP origins in the app's grants export instead, as in grants = Grants.use([Grants.http({ origins: [\"https://api.example.com\"] })]) (see \"Select capability grants\" in docs/apps.adoc)"

	format_manifest_json_error : ManifestJsonError -> Str
	format_manifest_json_error = |err| match err {
		TooLarge => "manifest must be at most 64 KiB"
		ExpectedObject => "expected a JSON object"
		ExpectedString => "expected a JSON string"
		UnterminatedString => "unterminated JSON string"
		InvalidFieldName => "invalid JSON field name"
		DuplicateField(key) => "duplicate field ${key}"
		ExpectedColon(key) => "expected a colon after ${key}"
		NestedTooDeeply => "JSON value is nested too deeply"
		UnbalancedValue => "unbalanced JSON value"
		UnterminatedValue => "unterminated JSON value"
		ExpectedObjectEnd => "expected the end of a JSON object"
	}

	format_metadata_error : MetadataError -> Str
	format_metadata_error = |err| match err {
		Json(json_err) => Meta.format_manifest_json_error(json_err)
		MovedCapabilities => Meta.moved_capabilities
		UnknownField(name) => "unknown field ${name}"
		FieldNotString(key) => "${key} must be a string"
		InvalidDisplayName => "display_name must be a Windows-safe ASCII name of at most 64 bytes"
		InvalidAumid => "aumid must be 2 to 4 dot-separated ASCII segments (3..=128 bytes), such as Acme.TodoApp"
	}

	valid_aumid : Str -> Bool
	valid_aumid = |aumid| {
		bytes = aumid.to_utf8()
		if bytes.len() < 3 or bytes.len() > 128 {
			return Bool.False
		}
		segments = aumid.split_on(".")
		if segments.len() < 2 or segments.len() > 4 {
			return Bool.False
		}
		segments.all(
			|seg| {
				sb = seg.to_utf8()
				match sb.first() {
					Ok(first) if (first >= 'A' and first <= 'Z') or (first >= 'a' and first <= 'z') =>
						sb.drop_first(1).all(
							|b| (b >= 'A' and b <= 'Z') or (b >= 'a' and b <= 'z') or (b >= '0' and b <= '9') or b == '_' or b == '-',
						)
					_ => Bool.False
				}
			},
		)
	}

	valid_display_name : Str -> Bool
	valid_display_name = |name|
		name.count_utf8_bytes() <= 64
			and Icon.valid_asset_name(name)
			and name.to_utf8().all(|byte| byte >= 32 and byte <= 126 and byte != '[' and byte != ']')

	parse_metadata : Str -> Try(AppMetadata, MetadataError)
	parse_metadata = |source| {
		fields = manifest_fields(source) ? |err| Json(err)
		if fields.contains("capabilities") {
			return Err(MovedCapabilities)
		}
		known_fields(fields, ["id", "version", "publisher", "icon", "display_name", "aumid"]) ? |UnknownField(name)| UnknownField(name)
		display_name = optional_manifest_text(fields, "display_name") ? |FieldNotString(key)| FieldNotString(key)
		match display_name {
			Ok(title) if !Meta.valid_display_name(title) => return Err(InvalidDisplayName)
			_ => {}
		}
		aumid = optional_manifest_text(fields, "aumid") ? |FieldNotString(key)| FieldNotString(key)
		match aumid {
			Ok(aid) if !Meta.valid_aumid(aid) => return Err(InvalidAumid)
			_ => {}
		}
		id = optional_manifest_text(fields, "id") ? |FieldNotString(key)| FieldNotString(key)
		version = optional_manifest_text(fields, "version") ? |FieldNotString(key)| FieldNotString(key)
		publisher = optional_manifest_text(fields, "publisher") ? |FieldNotString(key)| FieldNotString(key)
		icon = optional_manifest_text(fields, "icon") ? |FieldNotString(key)| FieldNotString(key)
		Ok({ installer: { id: id ?? "", version: version ?? "", publisher: publisher ?? "" }, icon, display_name, aumid })
	}

	merge_metadata : MsiMetadata, MsiMetadata -> MsiMetadata
	merge_metadata = |flags, settings| {
		id: metadata_override(flags.id, settings.id, ""),
		version: metadata_override(flags.version, settings.version, "0.1.0"),
		publisher: metadata_override(flags.publisher, settings.publisher, "Local development"),
	}

	app_name : Str -> Str
	app_name = |root| {
		part = root.replace_each("\\", "/").split_on("/").last() ?? ""
		bytes = part.to_utf8().map(
			|byte|
				if byte >= 'A' and byte <= 'Z' {
					byte + 32
				} else if (byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9') {
					byte
				} else {
					'-'
				},
		)
		name = Str.from_utf8_lossy(bytes)
		if bytes.all(|byte| byte == '-') {
			"app"
		} else if Icon.reserved_name(name) {
			"${name}-app"
		} else {
			name
		}
	}

	starter : Str -> Str
	starter = |name|
		\\{
		\\  "id": "com.example.${name}",
		\\  "version": "0.1.0",
		\\  "publisher": "Local development",
		\\  "display_name": "${name}"
		\\}
		\\
}

metadata_override : Str, Str, Str -> Str
metadata_override = |flag, setting, fallback|
	[flag, setting].find_first(|value| !value.is_empty()) ?? fallback

optional_manifest_text : Dict(Str, Str), Str -> Try(Try(Str, [Missing]), [FieldNotString(Str)])
optional_manifest_text = |fields, key| match fields.get(key) {
	Ok(raw) => {
		value : Str
		value = Json.parse(raw) ? |_| FieldNotString(key)
		Ok(Ok(value))
	}
	Err(_) => Ok(Err(Missing))
}

known_fields : Dict(Str, Str), List(Str) -> Try({}, [UnknownField(Str)])
known_fields = |fields, allowed| match fields.keys().find_first(|name| !allowed.contains(name)) {
	Ok(name) => Err(UnknownField(name))
	Err(_) => Ok({})
}

manifest_fields : Str -> Try(Dict(Str, Str), Meta.ManifestJsonError)
manifest_fields = |source| {
	bytes = source.to_utf8()
	if (bytes.len() > 65_536) return Err(TooLarge)
	first = manifest_gap(bytes, 0)
	if (bytes.get(first) != Ok('{')) return Err(ExpectedObject)
	var $at = manifest_gap(bytes, first + 1)
	var $fields = Dict.empty()
	if bytes.get($at) != Ok('}') {
		while $at < bytes.len() {
			end = manifest_quote_end(bytes, $at) ? lift_quote_err
			key_source = Str.from_utf8_lossy(bytes.sublist({ start: $at, len: end - $at }))
			key : Str
			key = Json.parse(key_source) ? |_| InvalidFieldName
			if ($fields.get(key).is_ok()) return Err(DuplicateField(key))
			colon = manifest_gap(bytes, end)
			if (bytes.get(colon) != Ok(':')) return Err(ExpectedColon(key))
			start = manifest_gap(bytes, colon + 1)
			stop = manifest_value_end(bytes, start) ? lift_value_err
			$fields = $fields.insert(key, Str.from_utf8_lossy(bytes.sublist({ start, len: stop - start })).trim())
			$at = stop
			if (bytes.get($at) != Ok(',')) break
			$at = manifest_gap(bytes, $at + 1)
		}
	}
	if bytes.get($at) != Ok('}') or manifest_gap(bytes, $at + 1) != bytes.len() {
		return Err(ExpectedObjectEnd)
	}
	Ok($fields)
}

lift_quote_err : [ExpectedString, UnterminatedString] -> Meta.ManifestJsonError
lift_quote_err = |err| match err {
	ExpectedString => ExpectedString
	UnterminatedString => UnterminatedString
}

lift_value_err : [ExpectedString, UnterminatedString, NestedTooDeeply, UnbalancedValue, UnterminatedValue] -> Meta.ManifestJsonError
lift_value_err = |err| match err {
	ExpectedString => ExpectedString
	UnterminatedString => UnterminatedString
	NestedTooDeeply => NestedTooDeeply
	UnbalancedValue => UnbalancedValue
	UnterminatedValue => UnterminatedValue
}

manifest_gap : List(U8), U64 -> U64
manifest_gap = |bytes, start| {
	var $at = start
	while [' ', '\t', '\r', '\n'].contains(bytes.get($at) ?? 0) {
		$at = $at + 1
	}
	$at
}

manifest_quote_end : List(U8), U64 -> Try(U64, [ExpectedString, UnterminatedString])
manifest_quote_end = |bytes, start| {
	if (bytes.get(start) != Ok('"')) return Err(ExpectedString)
	var $at = start + 1
	while $at < bytes.len() {
		byte = bytes.get($at) ?? 0
		if (byte == '"') return Ok($at + 1)
		$at = $at + (if (byte == '\\') 2 else 1)
	}
	Err(UnterminatedString)
}

manifest_value_end : List(U8), U64 -> Try(U64, [ExpectedString, UnterminatedString, NestedTooDeeply, UnbalancedValue, UnterminatedValue])
manifest_value_end = |bytes, start| {
	var $at = start
	var $closing = []
	while $at < bytes.len() {
		byte = bytes.get($at) ?? 0
		if byte == '"' {
			$at = manifest_quote_end(bytes, $at) ? |err| match err {
				ExpectedString => ExpectedString
				UnterminatedString => UnterminatedString
			}
		} else {
			if byte == '{' or byte == '[' {
				if ($closing.len() >= 16) return Err(NestedTooDeeply)
				$closing = $closing.append(if (byte == '{') '}' else ']')
			} else if byte == '}' or byte == ']' {
				if ($closing.is_empty()) return Ok($at)
				if ($closing.last() != Ok(byte)) return Err(UnbalancedValue)
				$closing = $closing.drop_last(1)
			} else if byte == ',' and $closing.is_empty() {
				return Ok($at)
			}
			$at = $at + 1
		}
	}
	Err(UnterminatedValue)
}

expect Meta.parse_metadata("{\"id\":\"com.example.app\",\"version\":\"1.2.3\"}") == Ok({ installer: { id: "com.example.app", version: "1.2.3", publisher: "" }, icon: Err(Missing), display_name: Err(Missing), aumid: Err(Missing) })
expect Meta.parse_metadata("{\"capabilities\":{\"version\":1,\"http\":{\"origins\":[\"https://example.com\"]}}}") == Err(MovedCapabilities)
expect Meta.parse_metadata("{\"id\":\"com.example.app\",\"capabilities\":{}}") == Err(MovedCapabilities)
expect Meta.format_metadata_error(MovedCapabilities) == Meta.moved_capabilities
expect [
	"{\"id\":\"a\",\"id\":\"b\"}",
	"{\"id\":\"a\",}",
].all(|source| Meta.parse_metadata(source).is_err())
expect Meta.parse_metadata("{\"icon\":\"app.ico\"}").map_ok(|settings| settings.icon) == Ok(Ok("app.ico"))
expect Meta.parse_metadata("{\"id\": 1}").is_err()
expect Meta.parse_metadata("{\"product\":\"App\"}").is_err()
expect Meta.merge_metadata({ ..Meta.empty_metadata, version: "2.0.0" }, { id: "com.example.app", version: "1.2.3", publisher: "" }) == { id: "com.example.app", version: "2.0.0", publisher: "Local development" }
expect Meta.parse_metadata("{\"display_name\":\"Media Player\"}").map_ok(|settings| settings.display_name) == Ok(Ok("Media Player"))
expect Meta.parse_metadata("{\"display_name\":\"bad/name\"}").is_err()
expect Meta.parse_metadata("{\"aumid\":\"Acme.TodoApp\"}").map_ok(|settings| settings.aumid) == Ok(Ok("Acme.TodoApp"))
expect Meta.parse_metadata("{\"aumid\":\"Single\"}").is_err()
expect Meta.parse_metadata("{\"aumid\":\"1Bad.App\"}").is_err()
expect ["", "Árbol", "A|B", "Reserved [X]", "CON", "Ends in space "].all(|name| !Meta.valid_display_name(name))
expect Meta.app_name("/Users/luke/My App") == "my-app"
expect Meta.app_name("C:\\apps\\CON") == "con-app"
