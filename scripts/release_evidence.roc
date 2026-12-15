#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	deflate: "https://github.com/lukewilliamboswell/roc-deflate/releases/download/0.6.0-rc1/2VEuxTntQvoRYzwwhGU22yHUiiC3cAgR1XyKajLw2Gpy.tar.zst",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	roc: "0.1.0",
	weaver: "https://github.com/lukewilliamboswell/weaver/releases/download/0.10.0/7CdYzjBAJmprmnK45oTpmH6BXt76ZASN2Ck5uZQEoWsK.tar.zst",
	zip: "https://github.com/lukewilliamboswell/roc-zip/releases/download/0.3.0-rc4/7KtXa6LGYfVGZK5kDMtkHeumUJywvSR15YdQoRvfzxg1.tar.zst",
}

import cli.Cmd
import cli.Env
import cli.Http
import cli.OsStr
import cli.Path
import cli.Stderr
import cli.Stdout
import cli.System
import cli.Utc
import http.Request
import http.Response
import weaver.Cli
import weaver.Opt
import weaver.Param
import zip.Zip
import deflate.Deflate

## Collect locked dependency notices and bind SPDX 2.3 to staged release assets.
##
## Run from the repository root. `--sources-only` resolves and checks every
## source component (the Cargo graphs, the Roc packages and their notices)
## without release assets, failing where a release would fail on them.
Options : { packager : Bool, sources_only : Bool, args : List(Str) }

parser : Cli.CliParser(Options)
parser =
	Cli.assert_valid(
		Cli.finish(
			{
				packager: Opt.flag({ short: "", long: "packager", help: "Stage evidence for an msi-VERSION packager release." }),
				sources_only: Opt.flag({ short: "", long: "sources-only", help: "Resolve and check every source component and notice without release assets." }),
				args: Param.str_list({ name: "release", help: "DIRECTORY VERSION BASE: the staged assets, their version and the public HTTPS location of the release assets." }),
			}.Cli,
			{
				name: "release-evidence",
				description: "Collect locked dependency notices and bind SPDX 2.3 to staged release assets.",
				version: "development",
				authors: [],
				text_style: Plain,
			},
		),
	)

repo = "https://github.com/lukewilliamboswell/roc-native-windows"

registry = "registry+https://github.com/rust-lang/crates.io-index"

pin_path = "packaging/msi-release.sha256"

release_targets : List({ system : Str, rust : Str })
release_targets = [
	{ system: "macos-arm64", rust: "aarch64-apple-darwin" },
	{ system: "macos-x64", rust: "x86_64-apple-darwin" },
	{ system: "windows-arm64", rust: "aarch64-pc-windows-gnullvm" },
	{ system: "windows-x64", rust: "x86_64-pc-windows-gnullvm" },
	{ system: "linux-arm64", rust: "aarch64-unknown-linux-musl" },
	{ system: "linux-x64", rust: "x86_64-unknown-linux-musl" },
]

target_triple = |system| release_targets.find_first(|target| target.system == system).map_ok(|target| target.rust) ?? ""

# Source revisions behind the content-addressed Roc dependency URLs. The
# notices come from the original revisions, independently of release tarballs.
RocDependency : { name : Str, owner : Str, release : Str, revision : Str, license : Str }

roc_dependencies : List(RocDependency)
roc_dependencies = [
	{ name: "basic-cli", owner: "roc-lang", release: "0.28.1", revision: "4bc39663b90e5117e3fd5e4fbb740e7138df5965", license: "UPL-1.0" },
	{ name: "http", owner: "roc-lang", release: "1.0.0", revision: "74f70267e74979be40f8396fcb54eaa1a7a77459", license: "UPL-1.0" },
	{ name: "weaver", owner: "lukewilliamboswell", release: "0.10.0", revision: "23a61441a1afd9f913bbc43b55bfc66041d8d522", license: "UPL-1.0" },
	{ name: "roc-zip", owner: "lukewilliamboswell", release: "0.3.0-rc4", revision: "302ff68787c69a0b5b2913436687fc77686e434c", license: "Apache-2.0" },
	{ name: "roc-crc32", owner: "niclas-ahden", release: "2.0.1", revision: "4c358f787ad3ba5fdb85f312a77f12ed26ed7076", license: "Apache-2.0" },
	{ name: "roc-deflate", owner: "lukewilliamboswell", release: "0.6.0-rc1", revision: "8a2d340925b81844e446088b4be83a75a0b7d554", license: "Apache-2.0" },
	{ name: "roc-signals", owner: "lukewilliamboswell", release: "0.10.0", revision: "7c3d662a84f5608df64a3dc34a526e0515595037", license: "UPL-1.0" },
	{ name: "roc-ansi", owner: "lukewilliamboswell", release: "0.13.3", revision: "31a6c97b1647c7785eb71d1f2bd6e6096c7b714e", license: "UPL-1.0" },
	{ name: "path", owner: "roc-lang", release: "4.0.0", revision: "87577de0197ccb1bcf52df79723010fa53021382", license: "UPL-1.0" },
	{ name: "roc-star", owner: "lukewilliamboswell", release: "0.10.0", revision: "7d2971f0758431ee97de7e5708a84e065d3fabe8", license: "MIT" },
	{ name: "rocsat", owner: "lukewilliamboswell", release: "0.0.2", revision: "136a723eb3336bc0ebecad4a1667c73bb8d17ea2", license: "Apache-2.0" },
	{ name: "roc-fuzz", owner: "lukewilliamboswell", release: "0.7.0", revision: "df47430d5bb06f6155019569d251fcea59d625d7", license: "UPL-1.0" },
	{ name: "roc-graph-layout", owner: "lukewilliamboswell", release: "0.4.0", revision: "3bc37fd6b9209090c5c5d28f4b816e5835e12f40", license: "UPL-1.0" },
	{ name: "roc-cbor", owner: "lukewilliamboswell", release: "0.6.3", revision: "9873532fdd188b587d7583365581c519fc65e28e", license: "UPL-1.0" },
	{ name: "roc-parser", owner: "lukewilliamboswell", release: "6.0.0-rc.5", revision: "5683b36cfd959e617855719b41db29fdb5f414a1", license: "UPL-1.0" },
	{ name: "unicode", owner: "roc-lang", release: "4.3.3", revision: "6a230bf2a9a8d327e2160e000e84651363a923ce", license: "UPL-1.0" },
]

# The files whose package URLs the Roc dependencies above must match.
roc_configuration = ["Blueprint.roc", "platform/main.roc", "cli/windows.roc", "examples/files/tests/fuzz/main.roc", "examples/media-player/tests/star/correctness.roc"]

main! = |raw_args| {
	args = if (raw_args.first() == Ok(OsStr.from_str("--"))) raw_args.drop_first(1) else raw_args
	options = match Cli.parse_or_display_message(parser, args, OsStr.to_raw) {
		Ok(parsed) => parsed
		Err(Help(message)) | Err(Version(message)) => return Stdout.line!(message)
		Err(InvalidUsage(message)) => {
			Stderr.line!(message)?
			return Err(Exit(2))
		}
	}
	result = match (options.sources_only, options.packager, options.args) {
		(Bool.True, Bool.False, []) => sources_only!()
		(Bool.False, packager, [directory, version, base]) => {
			trimmed = trim_trailing_slashes(base)
			if (packager) collect_packager!(directory, version, trimmed) else collect!(directory, version, trimmed)
		}
		_ => {
			Stderr.line!("Usage: release_evidence [--packager] DIRECTORY VERSION BASE\n       release_evidence --sources-only")?
			return Err(Exit(2))
		}
	}
	match result {
		Ok({}) => Ok({})
		Err(problem) => {
			Stderr.line!("release_evidence: ${problem}")?
			Err(Exit(1))
		}
	}
}

trim_trailing_slashes = |text| if (text.ends_with("/")) trim_trailing_slashes(text.drop_suffix("/")) else text

# --- SPDX packages and relationships ---------------------------------------

## A package as SPDX 2.3 records it. Empty `sha`, `purl` and `comment` are
## left out of the identifier and the document.
Package : { name : Str, version : Str, url : Str, license : Str, sha : Str, purl : Str, comment : Str }

component : Str, Str -> Package
component = |name, version| { name, version, url: "NOASSERTION", license: "NOASSERTION", sha: "", purl: "", comment: "" }

spdx_id : Package -> Str
spdx_id = |item| {
	key = Str.join_with([item.name, item.version, item.purl, item.comment], "-")
	"SPDXRef-${Str.from_utf8_lossy(Crypto.SHA256.hash(key.to_utf8()).to_hex().to_utf8().take_first(24))}"
}

## An end of a relationship: the document's subject or a package.
End : [Subject, Component(Package)]

Link : { source : End, kind : Str, target : End, comment : Str }

link : End, Str, End, Str -> Link
link = |source, kind, target, comment| { source, kind, target, comment }

hosted_windows : Package
hosted_windows = { ..component("Windows system DLLs", "Windows 10 and later"), url: "https://learn.microsoft.com/windows/win32/", comment: "Provided by the operating system." }

# --- JSON ------------------------------------------------------------------

JsonValue := [Null, Boolean(Bool), Number(Str), Text(Str), Array(List(JsonValue)), Object(List((Str, JsonValue)))].{
	is_eq : _
}

parse_json : List(U8) -> Try(JsonValue, Str)
parse_json = |bytes| {
	(value, next) = json_value(bytes, skip_space(bytes, 0))?
	if skip_space(bytes, next) != bytes.len() {
		return Err("Extra data in JSON at byte ${next.to_str()}")
	}
	Ok(value)
}

skip_space : List(U8), U64 -> U64
skip_space = |bytes, start| {
	var $at = start
	while [' ', '\t', '\n', '\r'].contains(bytes.get($at) ?? 0) {
		$at = $at + 1
	}
	$at
}

json_value : List(U8), U64 -> Try((JsonValue, U64), Str)
json_value = |bytes, at| match bytes.get(at) {
	Ok('{') => {
		var $fields = []
		var $next = skip_space(bytes, at + 1)
		if bytes.get($next) == Ok('}') {
			return Ok((Object([]), $next + 1))
		}
		while Bool.True {
			if bytes.get($next) != Ok('"') {
				return Err("Expected a JSON object key at byte ${$next.to_str()}")
			}
			(key, after_key) = json_string(bytes, $next + 1)?
			colon = skip_space(bytes, after_key)
			if bytes.get(colon) != Ok(':') {
				return Err("Expected ':' at byte ${colon.to_str()}")
			}
			(value, after_value) = json_value(bytes, skip_space(bytes, colon + 1))?
			$fields = $fields.append((key, value))
			$next = skip_space(bytes, after_value)
			match bytes.get($next) {
				Ok(',') => {
					$next = skip_space(bytes, $next + 1)
				}
				Ok('}') => return Ok((Object($fields), $next + 1))
				_ => return Err("Expected ',' or '}' at byte ${$next.to_str()}")
			}
		}
	}
	Ok('[') => {
		var $items = []
		var $next = skip_space(bytes, at + 1)
		if bytes.get($next) == Ok(']') {
			return Ok((Array([]), $next + 1))
		}
		while Bool.True {
			(value, after_value) = json_value(bytes, $next)?
			$items = $items.append(value)
			$next = skip_space(bytes, after_value)
			match bytes.get($next) {
				Ok(',') => {
					$next = skip_space(bytes, $next + 1)
				}
				Ok(']') => return Ok((Array($items), $next + 1))
				_ => return Err("Expected ',' or ']' at byte ${$next.to_str()}")
			}
		}
	}
	Ok('"') => json_string(bytes, at + 1).map_ok(|(text, next)| (Text(text), next))
	Ok('t') if bytes.sublist({ start: at, len: 4 }) == "true".to_utf8() => Ok((Boolean(Bool.True), at + 4))
	Ok('f') if bytes.sublist({ start: at, len: 5 }) == "false".to_utf8() => Ok((Boolean(Bool.False), at + 5))
	Ok('n') if bytes.sublist({ start: at, len: 4 }) == "null".to_utf8() => Ok((Null, at + 4))
	Ok(byte) if byte == '-' or (byte >= '0' and byte <= '9') => {
		var $end = at + 1
		while ['-', '+', '.', 'e', 'E', '0', '1', '2', '3', '4', '5', '6', '7', '8', '9'].contains(bytes.get($end) ?? 0) {
			$end = $end + 1
		}
		Ok((Number(Str.from_utf8_lossy(bytes.sublist({ start: at, len: $end - at }))), $end))
	}
	_ => Err("Expecting a JSON value at byte ${at.to_str()}")
}

# A JSON string from just after its opening quote to just after its closing one.
json_string : List(U8), U64 -> Try((Str, U64), Str)
json_string = |bytes, start| {
	var $out = []
	var $at = start
	while Bool.True {
		run_start = $at
		while !['"', '\\'].contains(bytes.get($at) ?? '"') {
			$at = $at + 1
		}
		$out = $out.concat(bytes.sublist({ start: run_start, len: $at - run_start }))
		match bytes.get($at) {
			Ok('"') => {
				text = Str.from_utf8($out) ? |_| "Invalid UTF-8 in a JSON string at byte ${start.to_str()}"
				return Ok((text, $at + 1))
			}
			Ok('\\') => {
				escape = bytes.get($at + 1) ? |_| "Unterminated JSON string at byte ${start.to_str()}"
				$at = $at + 2
				match escape {
					'"' => {
						$out = $out.append('"')
					}
					'\\' => {
						$out = $out.append('\\')
					}
					'/' => {
						$out = $out.append('/')
					}
					'b' => {
						$out = $out.append(0x08)
					}
					'f' => {
						$out = $out.append(0x0C)
					}
					'n' => {
						$out = $out.append('\n')
					}
					'r' => {
						$out = $out.append('\r')
					}
					't' => {
						$out = $out.append('\t')
					}
					'u' => {
						high = hex4(bytes, $at)?
						$at = $at + 4
						if high >= 0xD800 and high <= 0xDBFF and bytes.get($at) == Ok('\\') and bytes.get($at + 1) == Ok('u') {
							low = hex4(bytes, $at + 2)?
							if low >= 0xDC00 and low <= 0xDFFF {
								$at = $at + 6
								$out = utf8_append($out, 0x10000 + ((high - 0xD800) * 0x400) + (low - 0xDC00))
							} else {
								$out = utf8_append($out, 0xFFFD)
							}
						} else if high >= 0xD800 and high <= 0xDFFF {
							$out = utf8_append($out, 0xFFFD)
						} else {
							$out = utf8_append($out, high)
						}
					}
					_ => return Err("Invalid JSON escape at byte ${$at.to_str()}")
				}
			}
			_ => return Err("Unterminated JSON string at byte ${start.to_str()}")
		}
	}
}

hex4 : List(U8), U64 -> Try(U32, Str)
hex4 = |bytes, at| {
	digits = bytes.sublist({ start: at, len: 4 })
	if digits.len() != 4 {
		return Err("Invalid \\u escape at byte ${at.to_str()}")
	}
	digits.fold_try(
		0,
		|value, byte| {
			digit = if byte >= '0' and byte <= '9' {
				byte - '0'
			} else if byte >= 'a' and byte <= 'f' {
				byte - 'a' + 10
			} else if byte >= 'A' and byte <= 'F' {
				byte - 'A' + 10
			} else {
				return Err("Invalid \\u escape at byte ${at.to_str()}")
			}
			Ok(value * 16 + digit.to_u32())
		},
	)
}

utf8_append : List(U8), U32 -> List(U8)
utf8_append = |out, code| {
	if code < 0x80 {
		out.append(code.to_u8_wrap())
	} else if code < 0x800 {
		out.concat([(0xC0 + (code // 0x40)).to_u8_wrap(), (0x80 + (code % 0x40)).to_u8_wrap()])
	} else if code < 0x10000 {
		out.concat([(0xE0 + (code // 0x1000)).to_u8_wrap(), (0x80 + ((code // 0x40) % 0x40)).to_u8_wrap(), (0x80 + (code % 0x40)).to_u8_wrap()])
	} else {
		out.concat([(0xF0 + (code // 0x40000)).to_u8_wrap(), (0x80 + ((code // 0x1000) % 0x40)).to_u8_wrap(), (0x80 + ((code // 0x40) % 0x40)).to_u8_wrap(), (0x80 + (code % 0x40)).to_u8_wrap()])
	}
}

field : JsonValue, Str -> Try(JsonValue, Str)
field = |value, key| match value {
	Object(fields) => fields.find_first(|(name, _)| name == key).map_ok(|(_, item)| item).map_err(|_| "Missing JSON field ${key}")
	_ => Err("Expected a JSON object with ${key}")
}

text_field : JsonValue, Str -> Try(Str, Str)
text_field = |value, key| match field(value, key)? {
	Text(text) => Ok(text)
	_ => Err("Expected text in JSON field ${key}")
}

# Text, or `Err(Null)` for a JSON null or a missing field, as Python's `dict.get` reads it.
optional_text : JsonValue, Str -> Try(Str, [Null])
optional_text = |value, key| match field(value, key) {
	Ok(Text(text)) => Ok(text)
	_ => Err(Null)
}

list_field : JsonValue, Str -> Try(List(JsonValue), Str)
list_field = |value, key| match field(value, key)? {
	Array(items) => Ok(items)
	_ => Err("Expected a list in JSON field ${key}")
}

## JSON text as Python's `json.dumps(value, indent=2)` writes it.
render_json : JsonValue, U64 -> Str
render_json = |value, level| {
	indent = |depth| Str.repeat("  ", depth)
	match value {
		Null => "null"
		Boolean(flag) => if (flag) "true" else "false"
		Number(text) => text
		Text(text) => json_quote(text)
		Array([]) => "[]"
		Array(items) => {
			inner = items.map(|item| "${indent(level + 1)}${render_json(item, level + 1)}")
			"[\n${Str.join_with(inner, ",\n")}\n${indent(level)}]"
		}
		Object([]) => "{}"
		Object(fields) => {
			inner = fields.map(|(key, item)| "${indent(level + 1)}${json_quote(key)}: ${render_json(item, level + 1)}")
			"{\n${Str.join_with(inner, ",\n")}\n${indent(level)}}"
		}
	}
}

## A JSON string with every character outside printable ASCII escaped, as
## Python's `ensure_ascii` does.
json_quote : Str -> Str
json_quote = |text| {
	bytes = text.to_utf8()
	if bytes.all(|byte| byte >= 0x20 and byte < 0x7F and byte != '"' and byte != '\\') {
		return "\"${text}\""
	}
	var $out = ['"']
	var $at = 0
	while $at < bytes.len() {
		byte = bytes.get($at) ?? 0
		(code, width) = decode_utf8(bytes, $at)
		$at = $at + width
		$out = match byte {
			'"' => $out.concat(['\\', '"'])
			'\\' => $out.concat(['\\', '\\'])
			'\n' => $out.concat(['\\', 'n'])
			'\r' => $out.concat(['\\', 'r'])
			'\t' => $out.concat(['\\', 't'])
			0x08 => $out.concat(['\\', 'b'])
			0x0C => $out.concat(['\\', 'f'])
			_ if byte >= 0x20 and byte < 0x7F => $out.append(byte)
			_ if code >= 0x10000 => {
				offset = code - 0x10000
				$out.concat(unicode_escape(0xD800 + (offset // 0x400))).concat(unicode_escape(0xDC00 + (offset % 0x400)))
			}
			_ => $out.concat(unicode_escape(code))
		}
	}
	Str.from_utf8_lossy($out.append('"'))
}

unicode_escape : U32 -> List(U8)
unicode_escape = |code| {
	hex = "0123456789abcdef".to_utf8()
	nibble = |shift| hex.get(((code // shift) % 16).to_u64()) ?? '0'
	['\\', 'u', nibble(0x1000), nibble(0x100), nibble(0x10), nibble(1)]
}

# The code point at a byte offset and its width in bytes.
decode_utf8 : List(U8), U64 -> (U32, U64)
decode_utf8 = |bytes, at| {
	byte = (bytes.get(at) ?? 0).to_u32()
	cont = |offset| ((bytes.get(at + offset) ?? 0x80).to_u32()) % 0x40
	if byte < 0x80 {
		(byte, 1)
	} else if byte < 0xE0 {
		((byte % 0x20) * 0x40 + cont(1), 2)
	} else if byte < 0xF0 {
		((byte % 0x10) * 0x1000 + cont(1) * 0x40 + cont(2), 3)
	} else {
		((byte % 0x08) * 0x40000 + cont(1) * 0x1000 + cont(2) * 0x40 + cont(3), 4)
	}
}

# --- Text helpers -------------------------------------------------------------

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

sort_text : List(Str) -> List(Str)
sort_text = |items| items.sort_with(compare_text)

ascii_lower : Str -> Str
ascii_lower = |text| Str.from_utf8_lossy(text.to_utf8().map(|byte| if (byte >= 'A' and byte <= 'Z') byte + 32 else byte))

is_space = |byte| [' ', '\t', '\n', '\r', 0x0B, 0x0C].contains(byte)

# --- Commands, files and downloads -----------------------------------------

command = |program, args| Cmd.new(OsStr.from_str(program)).args(args.map(OsStr.from_str)).stderr(Inherit).output_limit(NoLimit)

run_bytes! : Str, List(Str) => Try(List(U8), Str)
run_bytes! = |program, args| {
	label = Str.join_with([program].concat(args), " ")
	output = command(program, args).run!() ? |error| "Could not run ${label}: ${Str.inspect(error)}"
	match output.status {
		Exited(0) => Ok(output.stdout_bytes)
		status => Err("${label} failed: ${Str.inspect(status)}")
	}
}

run! : Str, List(Str) => Try(Str, Str)
run! = |program, args| {
	bytes = run_bytes!(program, args)?
	text = Str.from_utf8(bytes) ? |_| "${program} printed invalid UTF-8"
	Ok(text.trim())
}

read_bytes! : Str => Try(List(U8), Str)
read_bytes! = |path| Path.read_bytes!(Path.utf8(path)).map_err(|error| "Could not read ${path}: ${Str.inspect(error)}")

read_text! : Str => Try(Str, Str)
read_text! = |path| Path.read_utf8!(Path.utf8(path)).map_ok(|text| text.replace_each("\r\n", "\n")).map_err(|error| "Could not read ${path}: ${Str.inspect(error)}")

is_file! : Str => Bool
is_file! = |path| Path.is_file!(Path.utf8(path)) ?? Bool.False

digest! : Str => Try(Str, Str)
digest! = |path| read_bytes!(path).map_ok(|bytes| Crypto.SHA256.hash(bytes).to_hex())

max_download : U64
max_download = 64 * 1024 * 1024

download! : Str => Try(List(U8), Str)
download! = |url| {
	request = Request.from_method(GET).with_uri(url).with_timeout(TimeoutMilliseconds(60_000))
	response = Http.send_streaming!(request, { idle_timeout: NoTimeout, max_redirects: 10 }) ? |error| "Could not download ${url}: ${Str.inspect(error)}"
	if response.status() < 200 or response.status() >= 300 {
		return Err("HTTP Error ${response.status().to_str()} from ${url}")
	}
	data = match response.read_to_end!(MaxBytes(max_download)) {
		Ok(bytes) => bytes
		Err(ReadLimitExceeded(_)) => return Err("unexpected download size from ${url}")
		Err(error) => return Err("Could not download ${url}: ${Str.inspect(error)}")
	}
	if data.is_empty() or data.len() > max_download {
		return Err("unexpected download size from ${url}")
	}
	Ok(data)
}

## A local path with `/` separators, compared ignoring case on Windows as
## Windows paths are.
path_key : Str, Bool -> Str
path_key = |path, windows| {
	slashes = path.replace_each("\\", "/")
	if (windows) ascii_lower(slashes) else slashes
}

## The path below `root`, or `Err(Outside)`.
relative_to : Str, Str, Bool -> Try(Str, [Outside])
relative_to = |path, root, windows| {
	prefix = "${trim_trailing_slashes(path_key(root, windows))}/"
	if path_key(path, windows).starts_with(prefix) {
		Ok(Str.from_utf8_lossy(path.replace_each("\\", "/").to_utf8().drop_first(prefix.count_utf8_bytes())))
	} else {
		Err(Outside)
	}
}

parent_dir : Str -> Str
parent_dir = |path| match path.replace_each("\\", "/").split_last("/") {
	Ok({ before, .. }) => before
	Err(NotFound) => "."
}

base_name : Str -> Str
base_name = |path| match path.replace_each("\\", "/").split_last("/") {
	Ok({ after, .. }) => after
	Err(NotFound) => path
}

# --- Environment ---------------------------------------------------------------

## Where the checkout is, and whether its paths compare as Windows paths do.
Root : { dir : Str, windows : Bool }

root! : () => Try(Root, Str)
root! = || {
	cwd = Env.cwd!() ? |_| "Could not read the current directory"
	windows = match System.target!().os() {
		Windows(_) => Bool.True
		_ => Bool.False
	}
	Ok({ dir: cwd.display(), windows })
}

Notices : Dict(Str, List(U8))

# --- Cargo -------------------------------------------------------------------

CargoPackage : {
	id : Str,
	name : Str,
	version : Str,
	source : Try(Str, [Null]),
	license : Try(Str, [Null]),
	license_file : Try(Str, [Null]),
	manifest_path : Str,
	proc_macro : Bool,
}

cargo_package : JsonValue -> Try(CargoPackage, Str)
cargo_package = |value| {
	kinds = list_field(value, "targets")?.map_try(|target| list_field(target, "kind"))?
	Ok({
		id: text_field(value, "id")?,
		name: text_field(value, "name")?,
		version: text_field(value, "version")?,
		source: optional_text(value, "source"),
		license: optional_text(value, "license"),
		license_file: optional_text(value, "license_file"),
		manifest_path: text_field(value, "manifest_path")?,
		proc_macro: kinds.any(|kind| kind.contains(Text("proc-macro"))),
	})
}

## A resolved dependency: the package and its kinds, `normal` standing for
## Cargo's null kind.
CargoDep : { pkg : Str, kinds : List(Str) }

cargo_node : JsonValue -> Try((Str, List(CargoDep)), Str)
cargo_node = |value| {
	deps = list_field(value, "deps")?.map_try(
		|dep| {
			kinds = list_field(dep, "dep_kinds")?.map(
				|kind| match field(kind, "kind") {
					Ok(Text(text)) => text
					_ => "normal"
				},
			)
			Ok({ pkg: text_field(dep, "pkg")?, kinds })
		},
	)?
	Ok((text_field(value, "id")?, deps))
}

## Checksums of the crates.io packages in a Cargo.lock, by `NAME VERSION`.
locked_checksums : Str -> Dict(Str, Str)
locked_checksums = |text| {
	finish = |found, entry|
		if entry.source == registry and !entry.name.is_empty() {
			match entry.checksum {
				Ok(checksum) => found.insert("${entry.name} ${entry.version}", checksum)
				Err(Missing) => found
			}
		} else {
			found
		}
	empty = { name: "", version: "", source: "", checksum: Err(Missing) }
	var $found = Dict.empty()
	var $entry = empty
	for raw in text.split_on("\n") {
		line = raw.trim()
		if line.starts_with("[") {
			$found = finish($found, $entry)
			$entry = empty
		} else {
			match line.split_first(" = \"") {
				Ok({ before: "name", after }) => {
					$entry = { ..$entry, name: after.drop_suffix("\"") }
				}
				Ok({ before: "version", after }) => {
					$entry = { ..$entry, version: after.drop_suffix("\"") }
				}
				Ok({ before: "source", after }) => {
					$entry = { ..$entry, source: after.drop_suffix("\"") }
				}
				Ok({ before: "checksum", after }) => {
					$entry = { ..$entry, checksum: Ok(after.drop_suffix("\"")) }
				}
				_ => {}
			}
		}
	}
	finish($found, $entry)
}

Graph : { root : Package, components : List(Package), edges : List(Link), notices : Notices }

## The packages a Cargo manifest builds into one target, with their notices.
rust_graph! : Root, Str, Str, Notices => Try(Graph, Str)
rust_graph! = |root, manifest, target, notices| {
	locked = locked_checksums(read_text!("${parent_dir(manifest)}/Cargo.lock")?)
	output = run_bytes!("cargo", ["metadata", "--locked", "--format-version=1", "--manifest-path", "${root.dir}/${manifest}", "--filter-platform", target])?
	metadata = parse_json(output)?
	resolve = field(metadata, "resolve")?
	nodes = Dict.from_list(list_field(resolve, "nodes")?.map_try(cargo_node)?)
	records = Dict.from_list(list_field(metadata, "packages")?.map_try(cargo_package)?.map(|pkg| (pkg.id, pkg)))
	members = list_field(metadata, "workspace_members")?.keep_oks(
		|member| match member {
			Text(text) => Ok(text)
			_ => Err(NotText)
		},
	)
	root_id = text_field(resolve, "root")?
	visited = visit(nodes, records, { used: Set.empty(), edges: [] }, root_id)?
	var $notices = notices
	var $components = Dict.empty()
	for ident in sort_text(visited.used.to_list()) {
		pkg = records.get(ident) ? |_| "Unknown Cargo package ${ident}"
		{ name, version, .. } = pkg
		vendored = match pkg.source {
			Err(Null) => relative_to(pkg.manifest_path, "${root.dir}/host/third_party", root.windows).is_ok()
			Ok(_) => Bool.False
		}
		item = if pkg.source == Err(Null) and members.contains(ident) {
			{ ..component(name, version), url: repo, license: "UPL-1.0", comment: "Workspace crate for ${target}." }
		} else if vendored {
			(vendored_item, updated) = vendored_component!(root, pkg, $notices)?
			$notices = updated
			vendored_item
		} else if pkg.source != Ok(registry) {
			return Err("unsupported Cargo source for ${name}")
		} else {
			checksum = locked.get("${name} ${version}") ? |_| "${name} ${version} is not in Cargo.lock"
			if !$notices.contains("crates/${name}-${version}/Cargo.toml") {
				$notices = archive_notices!(pkg, checksum, $notices)?
			}
			{
				..component(name, version),
				url: "https://static.crates.io/crates/${name}/${name}-${version}.crate",
				license: pkg.license ?? "NOASSERTION",
				sha: checksum,
				purl: "pkg:cargo/${name}@${version}",
				comment: "SHA-256 identifies the published crate source archive, as selected by Cargo.lock.",
			}
		}
		$components = $components.insert(ident, item)
	}
	lookup = |ident| $components.get(ident) ?? component(ident, "")
	Ok({
		root: lookup(root_id),
		components: sort_text(visited.used.to_list()).map(lookup),
		edges: visited.edges.map(|(from, kind, to)| link(Component(lookup(from)), kind, Component(lookup(to)), "")),
		notices: $notices,
	})
}

Visited : { used : Set(Str), edges : List((Str, Str, Str)) }

# Depth first from the root, keeping the order Cargo lists dependencies in.
# Dev-only dependencies are left out. Proc macros and build-only
# dependencies are build inputs.
visit : Dict(Str, List(CargoDep)), Dict(Str, CargoPackage), Visited, Str -> Try(Visited, Str)
visit = |nodes, records, visited, current| {
	if visited.used.contains(current) {
		return Ok(visited)
	}
	var $state = { ..visited, used: visited.used.insert(current) }
	deps = nodes.get(current) ? |_| "Unknown Cargo node ${current}"
	for dep in deps {
		kinds = dep.kinds.drop_if(|kind| kind == "dev")
		if !kinds.is_empty() {
			record = records.get(dep.pkg) ? |_| "Unknown Cargo package ${dep.pkg}"
			edge = if (record.proc_macro or kinds.all(|kind| kind == "build")) "BUILD_DEPENDENCY_OF" else "DEPENDENCY_OF"
			$state = { ..$state, edges: $state.edges.append((dep.pkg, edge, current)) }
			$state = visit(nodes, records, $state, dep.pkg)?
		}
	}
	Ok($state)
}

## The crates.io checksum of a published crate, from the sparse index.
registry_checksum! : Str, Str => Try(Str, Str)
registry_checksum! = |name, version| {
	lower = ascii_lower(name)
	index = download!("https://index.crates.io/${index_shard(lower)}/${lower}")?
	for line in Str.from_utf8_lossy(index).split_on("\n").drop_if(|line| line.trim().is_empty()) {
		entry = parse_json(line.to_utf8())?
		if text_field(entry, "vers")? == version {
			return text_field(entry, "cksum")
		}
	}
	Err("${name} ${version} is not in the crates.io index")
}

index_shard : Str -> Str
index_shard = |lower| {
	bytes = lower.to_utf8()
	match bytes.len() {
		1 => "1"
		2 => "2"
		3 => "3/${Str.from_utf8_lossy(bytes.take_first(1))}"
		_ => "${Str.from_utf8_lossy(bytes.take_first(2))}/${Str.from_utf8_lossy(bytes.sublist({ start: 2, len: 2 }))}"
	}
}

## Record a `[patch.crates-io]` crate vendored under host/third_party.
##
## Its notices come from the matching crates.io release, which the vendored
## copy patches; PATCHES.md describes the local changes.
vendored_component! : Root, CargoPackage, Notices => Try((Package, Notices), Str)
vendored_component! = |root, pkg, notices| {
	{ name, version, .. } = pkg
	directory = parent_dir(pkg.manifest_path)
	relative = relative_to(directory, root.dir, root.windows) ?? directory
	checksum = registry_checksum!(name, version)?
	var $notices = notices
	if !$notices.contains("crates/${name}-${version}/Cargo.toml") {
		$notices = archive_notices!(pkg, checksum, $notices)?
	}
	patches = "${directory}/PATCHES.md"
	if !is_file!(patches) {
		return Err("describe the local changes to ${name} in ${relative}/PATCHES.md")
	}
	$notices = $notices.insert("crates/${name}-${version}/PATCHES.md", read_bytes!(patches)?)
	vendored = {
		..component(name, version),
		url: "${repo}/tree/main/${relative}",
		license: pkg.license ?? "NOASSERTION",
		purl: "pkg:cargo/${name}@${version}",
		comment: "Patched copy of the crates.io release (SHA-256 ${checksum}) vendored in ${relative}; PATCHES.md lists the changes.",
	}
	Ok((vendored, $notices))
}

## The notices of a published crate: its licence, notice and author files
## and its manifests, or the whole archive when it has no notice files.
archive_notices! : CargoPackage, Str, Notices => Try(Notices, Str)
archive_notices! = |pkg, checksum, notices| {
	{ name, version, .. } = pkg
	stem = "${name}-${version}"
	cached = cached_crate!(stem)
	data = match cached {
		Ok(path) => read_bytes!(path)?
		Err(NotCached) => download!("https://static.crates.io/crates/${name}/${stem}.crate")?
	}
	if Crypto.SHA256.hash(data).to_hex() != checksum {
		return Err("${stem} does not match Cargo.lock")
	}
	license_file = match pkg.license_file {
		Ok(file) => Ok(relative_to(file, parent_dir(pkg.manifest_path), Bool.False) ? |_| "${file} is not in the subpath of ${parent_dir(pkg.manifest_path)}")
		Err(Null) => Err(Null)
	}
	archive = gunzip(data) ? |problem| "${stem}: ${problem}"
	members = tar_members(archive) ? |problem| "${stem}: ${problem}"
	selected = crate_notices(stem, license_file, members)?
	Ok(
		if selected.found {
			notices.insert_all(selected.notices)
		} else {
			notices.insert_all(selected.notices).insert("sources/${stem}.crate", data)
		},
	)
}

# A crate archive in Cargo's download cache, as `$CARGO_HOME/registry/cache/*/NAME-VERSION.crate`.
cached_crate! : Str => Try(Str, [NotCached])
cached_crate! = |stem| {
	home = match Env.var_str!("CARGO_HOME") {
		Ok(dir) if !dir.is_empty() => dir
		_ => "${Env.var_str!("HOME") ?? (Env.var_str!("USERPROFILE") ?? "")}/.cargo"
	}
	cache = "${home}/registry/cache"
	entries = Path.list!(Path.utf8(cache)) ?? []
	names = sort_text(entries.keep_oks(|path| Path.filename(path).map_ok(Path.display)))
	for dir in names {
		candidate = "${cache}/${dir}/${stem}.crate"
		if Path.exists!(Path.utf8(candidate)) ?? Bool.False {
			return Ok(candidate)
		}
	}
	Err(NotCached)
}

## Whether a file name is a licence, copying, copyright, notice or authors file.
is_notice : Str -> Bool
is_notice = |name| {
	lower = ascii_lower(name)
	["license", "licence", "copying", "copyright", "notice", "authors"].any(
		|word|
			lower.starts_with(word) and match lower.to_utf8().get(word.count_utf8_bytes()) {
				Ok(byte) => ['.', '_', '-'].contains(byte)
				Err(_) => Bool.True
			},
	)
}

TarMember : { name : Str, regular : Bool, data : List(U8) }

## The notices in a crate's members, checking every member is a file in the
## crate's own directory.
crate_notices : Str, Try(Str, [Null]), List(TarMember) -> Try({ notices : Notices, found : Bool }, Str)
crate_notices = |stem, license_file, members| {
	manifests = ["Cargo.toml", "Cargo.toml.orig"]
	var $notices = Dict.empty()
	var $found = Bool.False
	for entry in members {
		parts = entry.name.split_on("/").drop_if(|part| part == "" or part == ".")
		if !entry.regular or entry.name.starts_with("/") or parts.len() < 2 or parts.first() != Ok(stem) or parts.contains("..") or entry.name.contains("\\") {
			return Err("unexpected member in ${stem}: ${entry.name}")
		}
		relative = Str.join_with(parts.drop_first(1), "/")
		file_name = parts.last() ?? ""
		if is_notice(file_name) or license_file == Ok(relative) or manifests.contains(relative) {
			$notices = $notices.insert("crates/${stem}/${relative}", entry.data)
			$found = $found or !manifests.contains(relative)
		}
	}
	Ok({ notices: $notices, found: $found })
}

## The DEFLATE payload of a single-member gzip file, inflated.
gunzip : List(U8) -> Try(List(U8), Str)
gunzip = |data| {
	if data.take_first(3) != [0x1F, 0x8B, 8] {
		return Err("not a gzip file")
	}
	flags = data.get(3) ?? 0
	var $at = 10
	if flags.bitwise_and(0x04) != 0 {
		extra = (data.get($at) ?? 0).to_u64() + (data.get($at + 1) ?? 0).to_u64() * 256
		$at = $at + 2 + extra
	}
	for flag in [0x08, 0x10] {
		if flags.bitwise_and(flag) != 0 {
			while (data.get($at) ?? 0) != 0 {
				$at = $at + 1
			}
			$at = $at + 1
		}
	}
	if flags.bitwise_and(0x02) != 0 {
		$at = $at + 2
	}
	if $at + 8 > data.len() {
		return Err("truncated gzip file")
	}
	Deflate.decompress(data.sublist({ start: $at, len: data.len() - $at - 8 }), { max_output: 4_294_967_296 }).map_err(|error| "invalid gzip data: ${Str.inspect(error)}")
}

## The members of a tar archive as Python's `tarfile` reads them: GNU long
## names and pax paths applied, ustar prefixes joined, and reading stopped at
## the first zero block or at a damaged header after the first.
tar_members : List(U8) -> Try(List(TarMember), Str)
tar_members = |archive| {
	var $members = []
	var $at = 0
	var $long_name = Err(None)
	var $pax_path = Err(None)
	var $global_path = Err(None)
	while $at + 512 <= archive.len() {
		header = archive.sublist({ start: $at, len: 512 })
		if header.all(|byte| byte == 0) {
			return Ok($members)
		}
		if !tar_checksum_ok(header) {
			if $at == 0 {
				return Err("bad checksum")
			}
			if Try.is_ok($long_name) or Try.is_ok($pax_path) {
				return Err("bad checksum")
			}
			return Ok($members)
		}
		size = tar_number(header.sublist({ start: 124, len: 12 })) ? |_| "invalid header"
		kind = header.get(156) ?? 0
		data_start = $at + 512
		data = archive.sublist({ start: data_start, len: size })
		next = data_start + ((size + 511) // 512) * 512
		if kind == 'L' {
			$long_name = Ok(nul_terminated(data))
			$at = next
		} else if kind == 'K' {
			$at = next
		} else if kind == 'x' or kind == 'X' {
			$pax_path = pax_path(data)
			$at = next
		} else if kind == 'g' {
			$global_path = pax_path(data)
			$at = next
		} else {
			raw_name = nul_terminated(header.take_first(100))
			prefix = nul_terminated(header.sublist({ start: 345, len: 155 }))
			directory = kind == 0 and raw_name.ends_with("/")
			gnu = ['L', 'K', 'S'].contains(kind)
			trimmed = if (directory or kind == '5') trim_trailing_slashes(raw_name) else raw_name
			joined = if (!prefix.is_empty() and !gnu) "${prefix}/${trimmed}" else trimmed
			name = match ($long_name, $pax_path, $global_path) {
				(_, Ok(path), _) => path
				(Ok(path), _, _) => path
				(_, _, Ok(path)) => path
				_ => joined
			}
			regular = !directory and ['0', 0, '7', 'S'].contains(kind)
			$members = $members.append({ name, regular, data: if (regular) data else [] })
			$long_name = Err(None)
			$pax_path = Err(None)
			$at = if (regular or !['0', 0, '1', '2', '3', '4', '5', '6', '7', 'S'].contains(kind)) next else data_start
		}
	}
	Ok($members)
}

tar_checksum_ok : List(U8) -> Bool
tar_checksum_ok = |header| {
	stored = (tar_number(header.sublist({ start: 148, len: 8 })) ?? 0).to_i64_wrap()
	counted = header.take_first(148).concat(header.drop_first(156))
	unsigned = 256 + counted.fold(0, |sum, byte| sum + byte.to_i64())
	signed = 256 + counted.fold(0, |sum, byte| if (byte >= 128) sum + byte.to_i64() - 256 else sum + byte.to_i64())
	stored == unsigned or stored == signed
}

nul_terminated : List(U8) -> Str
nul_terminated = |bytes| Str.from_utf8_lossy(bytes.keep_until(|byte| byte == 0))

tar_number : List(U8) -> Try(U64, [Invalid])
tar_number = |bytes| {
	first = bytes.first() ?? 0
	if first == 0x80 or first == 0xFF {
		return Ok(bytes.drop_first(1).fold(0, |value, byte| value * 256 + byte.to_u64()))
	}
	digits = bytes.keep_until(|byte| byte == 0).drop_if(is_space)
	if !digits.all(|byte| byte >= '0' and byte <= '7') {
		return Err(Invalid)
	}
	Ok(digits.fold(0, |value, byte| value * 8 + (byte - '0').to_u64()))
}

pax_path : List(U8) -> Try(Str, [None])
pax_path = |data| {
	var $found = Err(None)
	for record in Str.from_utf8_lossy(data).split_on("\n") {
		match record.split_first(" ") {
			Ok({ after, .. }) if after.starts_with("path=") => {
				$found = Ok(after.drop_prefix("path="))
			}
			_ => {}
		}
	}
	$found
}

# --- Roc and toolchain components --------------------------------------------

## The first `https://github.com/OWNER/NAME/releases/download/RELEASE/...tar.zst`
## URL in the configuration.
roc_package_url : Str, RocDependency -> Try(Str, [NotFound])
roc_package_url = |configured, dependency| {
	prefix = "https://github.com/${dependency.owner}/${dependency.name}/releases/download/${dependency.release}/"
	var $rest = configured
	while $rest.contains(prefix) {
		after = match $rest.split_first(prefix) {
			Ok(parts) => parts.after
			Err(NotFound) => ""
		}
		run = after.to_utf8().keep_until(|byte| byte == '"' or is_space(byte))
		suffix = ".tar.zst".to_utf8()
		var $end = run.len()
		while $end >= 9 {
			if run.sublist({ start: $end - 8, len: 8 }) == suffix {
				return Ok("${prefix}${Str.from_utf8_lossy(run.take_first($end))}")
			}
			$end = $end - 1
		}
		$rest = after
	}
	Err(NotFound)
}

## The Roc compiler release in `compiler: "..."`.
configured_compiler : Str -> Try(Str, [NotFound])
configured_compiler = |configured| {
	var $rest = configured
	while $rest.contains("compiler: \"") {
		after = match $rest.split_first("compiler: \"") {
			Ok(parts) => parts.after
			Err(NotFound) => ""
		}
		match after.split_first("\"") {
			Ok({ before, .. }) if !before.is_empty() => return Ok(before)
			_ => {
				$rest = after
			}
		}
	}
	Err(NotFound)
}

RocComponents : { deps : Dict(Str, Package), compiler : Package, notices : Notices }

roc_components! : Notices => Try(RocComponents, Str)
roc_components! = |notices| {
	configured = Str.join_with(roc_configuration.map_try!(read_text!)?, "\n")
	var $notices = notices
	var $deps = Dict.empty()
	for dependency in roc_dependencies {
		{ name, owner, release, revision, license } = dependency
		url = roc_package_url(configured, dependency) ? |_| "review the source revision and license for ${owner}/${name} in roc_dependencies"
		$notices = $notices.insert("roc/${name}-${release}/LICENSE", download!("https://raw.githubusercontent.com/${owner}/${name}/${revision}/LICENSE")?)
		if $deps.contains(name) {
			return Err("duplicate component ${name} in the platform and CLI inventory")
		}
		$deps = $deps.insert(name, { ..component(name, release), url, license, comment: "Reviewed source revision ${revision}. The Roc URL embeds the archive content hash." })
	}
	compiler = configured_compiler(configured) ? |_| "no compiler: \"...\" in ${Str.join_with(roc_configuration, ", ")}"
	(revision, release_url) = if compiler.starts_with("nightly-") {
		(compiler.split_last("-").map_ok(|parts| parts.after) ?? compiler, "https://github.com/roc-lang/nightlies/releases/tag/${compiler}")
	} else {
		(compiler, "https://github.com/roc-lang/roc/releases/tag/${compiler}")
	}
	$notices = $notices.insert("roc/${compiler}/LICENSE", download!("https://raw.githubusercontent.com/roc-lang/roc/${revision}/LICENSE")?)
	Ok({ deps: $deps, compiler: { ..component("Roc", compiler), url: release_url, license: "UPL-1.0" }, notices: $notices })
}

## Fail if a dependency in the SBOM has no reviewed package.
roc_package : RocComponents, Str -> Try(Package, Str)
roc_package = |roc, name| roc.deps.get(name).map_err(|_| "Review ${name} in roc_dependencies before including it in the SBOM")

## The channel in rust-toolchain.toml.
toolchain_channel : Str -> Try(Str, [NotFound])
toolchain_channel = |text| {
	var $in_toolchain = Bool.False
	for raw in text.split_on("\n") {
		line = raw.trim()
		if line.starts_with("[") {
			$in_toolchain = line == "[toolchain]"
		} else if $in_toolchain and line.starts_with("channel") {
			match line.split_first("\"") {
				Ok({ after, .. }) => return Ok(after.split_first("\"").map_ok(|parts| parts.before) ?? after)
				Err(NotFound) => {}
			}
		}
	}
	Err(NotFound)
}

## Zig's library directory from the `.lib_dir = "..."` line of `zig env`.
zig_lib_dir : Str -> Try(Str, Str)
zig_lib_dir = |env| {
	for raw in env.split_on("\n") {
		line = raw.trim_start()
		if line.starts_with(".lib_dir = \"") and line.ends_with("\",") {
			quoted = line.drop_prefix(".lib_dir = ").drop_suffix(",")
			return match parse_json(quoted.to_utf8())? {
				Text(dir) => Ok(dir)
				_ => Err("Unexpected .lib_dir in zig env")
			}
		}
	}
	Err("zig env has no .lib_dir")
}

Toolchain : { rust : Package, zig : Package, notices : Notices }

toolchain_notices! : Notices => Try(Toolchain, Str)
toolchain_notices! = |notices| {
	rust_version = toolchain_channel(read_text!("rust-toolchain.toml")?) ? |_| "rust-toolchain.toml has no toolchain channel"
	rust_docs = "${run!("rustc", ["--print", "sysroot"])?}/share/doc/rust"
	var $notices = notices
	licenses = Path.list!(Path.utf8("${rust_docs}/licenses")) ? |error| "Could not list ${rust_docs}/licenses: ${Str.inspect(error)}"
	license_names = sort_text(licenses.keep_oks(|path| Path.filename(path).map_ok(Path.display)).keep_if(|name| name.ends_with(".txt")))
	for relative in ["COPYRIGHT-library.html"].concat(license_names.map(|name| "licenses/${name}")) {
		$notices = $notices.insert("rust-${rust_version}/${relative}", read_bytes!("${rust_docs}/${relative}")?)
	}
	zig_version = run!("zig", ["version"])?
	zig_lib = zig_lib_dir(run!("zig", ["env"])?)?
	for path in ["../LICENSE", "libc/mingw/COPYING", "libunwind/LICENSE.TXT", "libc/musl/COPYRIGHT"] {
		source = "${zig_lib}/${path}"
		if is_file!(source) {
			$notices = $notices.insert("zig-${zig_version}/${path.drop_prefix("../")}", read_bytes!(source)?)
		} else if !path.contains("musl") {
			return Err("Zig distribution is missing ${path}")
		}
	}
	rust = { ..component("Rust standard library", rust_version), url: "https://github.com/rust-lang/rust/tree/${rust_version}/library", license: "MIT OR Apache-2.0" }
	zig = {
		..component("Zig MinGW-w64 and compiler runtime inputs", zig_version),
		url: "https://ziglang.org/download/${zig_version}/zig-${zig_version}.tar.xz",
		comment: "The Zig distribution supplies link inputs. See the dependency notice archive for Zig, MinGW-w64 and libunwind notices.",
	}
	Ok({ rust, zig, notices: $notices })
}

# --- SPDX documents ----------------------------------------------------------

package_json : Package -> JsonValue
package_json = |item| {
	fields = [
		("name", Text(item.name)),
		("SPDXID", Text(spdx_id(item))),
		("versionInfo", Text(item.version)),
		("supplier", Text("NOASSERTION")),
		("downloadLocation", Text(item.url)),
		("filesAnalyzed", Boolean(Bool.False)),
		("licenseDeclared", Text(if (item.license.is_empty()) "NOASSERTION" else item.license)),
		("licenseConcluded", Text("NOASSERTION")),
		("copyrightText", Text("NOASSERTION")),
		("comment", Text(item.comment)),
	]
	checksums = if (item.sha.is_empty()) [] else [("checksums", Array([Object([("algorithm", Text("SHA256")), ("checksumValue", Text(item.sha))])]))]
	refs = if (item.purl.is_empty()) [] else [("externalRefs", Array([Object([("referenceCategory", Text("PACKAGE-MANAGER")), ("referenceType", Text("purl")), ("referenceLocator", Text(item.purl))])]))]
	Object(fields.concat(checksums).concat(refs))
}

Relationship : { source : Str, kind : Str, target : Str, comment : Str }

## The SPDX 2.3 document for one release file, given its SHA-256: the file,
## its components by identifier, and the relationships in first-seen order.
spdx_document : { name : Str, sha256 : Str, version : Str, base : Str, commit : Str, created : Str, components : List(Package), links : List(Link), gap : Str } -> Try(Str, Str)
spdx_document = |{ name, sha256, version, base, commit, created, components, links, gap }| {
	subject = { ..component(name, version), url: "${base}/${name}", sha: sha256, comment: gap }
	end_id = |end| match end {
		Subject => spdx_id(subject)
		Component(item) => spdx_id(item)
	}
	by_id = components.fold(Dict.empty(), |found, item| found.insert(spdx_id(item), item))
	ids = sort_text(by_id.keys())
	listed = [subject].concat(ids.keep_oks(|id| by_id.get(id)))
	var $relationships = []
	for item in links {
		relationship = { source: end_id(item.source), kind: item.kind, target: end_id(item.target), comment: item.comment }
		if !$relationships.contains(relationship) {
			$relationships = $relationships.append(relationship)
		}
	}
	known = [spdx_id(subject)].concat(ids)
	if $relationships.any(|edge| !known.contains(edge.source) or !known.contains(edge.target)) {
		return Err("${name}: unresolved SBOM relationship")
	}
	doc = Object([
		("spdxVersion", Text("SPDX-2.3")),
		("dataLicense", Text("CC0-1.0")),
		("SPDXID", Text("SPDXRef-DOCUMENT")),
		("name", Text(name)),
		("documentNamespace", Text("${repo}/sbom/${commit}/${name}/${sha256}")),
		("creationInfo", Object([("created", Text(created)), ("creators", Array([Text("Organization: roc-native-windows contributors"), Text("Tool: roc-native-windows-release-evidence")]))])),
		("documentDescribes", Array([Text(spdx_id(subject))])),
		("packages", Array(listed.map(package_json))),
		(
			"relationships",
			Array(
				$relationships.map(
					|edge| Object([("spdxElementId", Text(edge.source)), ("relationshipType", Text(edge.kind)), ("relatedSpdxElement", Text(edge.target)), ("comment", Text(edge.comment))]),
				),
			),
		),
	])
	Ok("${render_json(doc, 0)}\n")
}

## Where the evidence for one release goes and what it is bound to.
Release : { directory : Str, version : Str, base : Str, commit : Str, created : Str }

spdx! : Release, Str, List(Package), List(Link), Str => Try({}, Str)
spdx! = |release, name, components, links, gap| {
	path = "${release.directory}/${name}"
	sha256 = digest!(path)?
	text = spdx_document({ name, sha256, version: release.version, base: release.base, commit: release.commit, created: release.created, components, links, gap })?
	Path.write_utf8!(Path.utf8("${path}.spdx.json"), text) ? |error| "Could not write ${path}.spdx.json: ${Str.inspect(error)}"
	Ok({})
}

packager_names : Str -> List({ name : Str, target : Str })
packager_names = |version| release_targets.map(|target| { name: "roc-windows-msi-${version}-${target.system}${if (target.system.starts_with("windows-")) ".exe" else ""}", target: target.rust })

## The directory's entries, which must be exactly the expected regular files.
staged! : Str, List(Str) => Try({}, Str)
staged! = |directory, expected| {
	entries = Path.list!(Path.utf8(directory)) ? |error| "Could not list ${directory}: ${Str.inspect(error)}"
	var $names = []
	for path in entries {
		name = Path.filename(path).map_ok(Path.display) ?? ""
		regular = Path.type!(path) == Ok(IsFile)
		if !regular {
			return Err("release directory must contain exactly the original staged assets")
		}
		$names = $names.append(name)
	}
	if sort_text($names) != sort_text(expected) {
		return Err("release directory must contain exactly the original staged assets")
	}
	Ok({})
}

provenance! : () => Try({ commit : Str, created : Str }, Str)
provenance! = || {
	match run!("git", ["show", "-s", "--format=%H%n%ct", "HEAD"])?.split_on("\n") {
		[commit, seconds] => {
			epoch = I128.from_str(seconds.trim()) ? |_| "Unexpected commit time ${seconds}"
			Ok({ commit: commit.trim(), created: Utc.to_iso_8601(Utc.from_millis_since_epoch(epoch * 1000)) })
		}
		_ => Err("Unexpected git show output")
	}
}

notice_gap = "License and attribution material distributed alongside the software release."

finish! : Release, Notices, List(Str), U64 => Try({}, Str)
finish! = |release, notices, notice_files, documents| {
	archive_name = "DEPENDENCY-LICENSES-${release.version}.zip"
	archive_path = "${release.directory}/${archive_name}"
	if Path.exists!(Path.utf8(archive_path)) ?? Bool.False {
		return Err("${archive_path} already exists")
	}
	entries = sort_text(notices.keys()).map(|name| { path: name, content: notices.get(name) ?? [] })
	archive = Zip.create(entries, Balanced) ? |error| "Could not create ${archive_name}: ${Str.inspect(error)}"
	Path.write_bytes!(Path.utf8(archive_path), archive) ? |error| "Could not write ${archive_path}: ${Str.inspect(error)}"
	for name in [archive_name].concat(notice_files) {
		spdx!(release, name, [], [], notice_gap)?
	}
	listed = Path.list!(Path.utf8(release.directory)) ? |error| "Could not list ${release.directory}: ${Str.inspect(error)}"
	files = sort_text(listed.keep_oks(|path| Path.filename(path).map_ok(Path.display)))
	var $sums = ""
	for name in files {
		$sums = "${$sums}${digest!("${release.directory}/${name}")?}  ${name}\n"
	}
	Path.write_utf8!(Path.utf8("${release.directory}/SHA256SUMS"), $sums) ? |error| "Could not write SHA256SUMS: ${Str.inspect(error)}"
	Stdout.line!("Bound ${(documents + 1).to_str()} SPDX documents and recorded SHA-256 for ${files.len().to_str()} release files.").map_err(Str.inspect)
}

packager_gap = |target| "Native MSI compiler for ${target}. Cargo's resolved graph identifies component inputs. Native system libraries and post-optimization symbol coverage are incomplete. Contact ${repo}/issues."

## Evidence for an msi-VERSION release: the six packagers and their notices.
collect_packager! : Str, Str, Str => Try({}, Str)
collect_packager! = |directory, version, base| {
	root = root!()?
	notice_names = ["LICENSE-${version}.txt", "THIRD_PARTY_LICENSES-${version}.md"]
	expected = packager_names(version).map(|entry| entry.name).concat(notice_names)
	staged!(directory, expected)?
	{ commit, created } = provenance!()?
	release = { directory, version, base, commit, created }
	toolchain = toolchain_notices!(Dict.empty())?
	var $notices = toolchain.notices
	for { name, target } in packager_names(version) {
		graph = rust_graph!(root, "packaging/Cargo.toml", target, $notices)?
		$notices = graph.notices
		(extra, extra_links) = packager_runtime(graph.root, target, toolchain)
		components = graph.components.append(toolchain.rust).concat(extra)
		links = [link(Subject, "CONTAINS", Component(graph.root), target), link(Component(graph.root), "STATIC_LINK", Component(toolchain.rust), "Rust standard library for ${target}")]
		spdx!(release, name, components, links.concat(extra_links).concat(graph.edges), packager_gap(target))?
	}
	finish!(release, $notices, sort_text(notice_names), expected.len())
}

# Windows packagers link Zig's GNU runtime and use the system DLLs.
packager_runtime : Package, Str, Toolchain -> (List(Package), List(Link))
packager_runtime = |root, target, toolchain|
	if target.contains("windows") {
		(
			[toolchain.zig, hosted_windows],
			[link(Component(root), "STATIC_LINK", Component(toolchain.zig), "Windows GNU runtime inputs"), link(Component(root), "DEPENDS_ON", Component(hosted_windows), "Windows runtime dependencies")],
		)
	} else {
		([], [])
	}

## The msi-VERSION packager release a platform release links to.
read_pin! : () => Try({ version : Str, files : List((Str, Str)) }, Str)
read_pin! = || parse_pin(read_text!(pin_path)?)

parse_pin : Str -> Try({ version : Str, files : List((Str, Str)) }, Str)
parse_pin = |text| {
	var $files = []
	for line in text.split_on("\n").map(|raw| raw.drop_suffix("\r")).drop_if(|line| line.trim().is_empty()) {
		match line.split_on("  ") {
			[sha256, name] => {
				$files = $files.drop_if(|(existing, _)| existing == name).append((name, sha256))
			}
			_ => return Err("${pin_path}: expected SHA256  NAME in ${line}")
		}
	}
	versions = $files
		.map(|(name, _)| name)
		.keep_if(|name| name.ends_with("-macos-arm64"))
		.map(|name| name.drop_prefix("roc-windows-msi-").drop_suffix("-macos-arm64"))
		.fold([], |found, version| if (found.contains(version)) found else found.append(version))
	version = match versions {
		[one] => one
		_ => return Err("${pin_path} must pin one packager release")
	}
	if sort_text($files.map(|(name, _)| name)) != sort_text(packager_names(version).map(|entry| entry.name)) {
		return Err("${pin_path} must list exactly the six roc-windows-msi-${version} packagers")
	}
	Ok({ version, files: $files.sort_with(|(a, _), (b, _)| compare_text(a, b)) })
}

host_targets = [target_triple("windows-x64"), target_triple("windows-arm64")]

## The single `PREFIX*.tar.zst` file among the names.
glob_one : List(Str), Str -> Try(Str, Str)
glob_one = |names, prefix| match names.keep_if(|name| name.starts_with(prefix) and name.ends_with(".tar.zst") and name.count_utf8_bytes() >= prefix.count_utf8_bytes() + 8) {
	[name] => Ok(name)
	[] => Err("not enough values to unpack (expected 1, got 0): no ${prefix}*.tar.zst")
	more => Err("too many values to unpack (expected 1, got ${more.len().to_str()}): ${prefix}*.tar.zst")
}

## Evidence for a platform release: the platform bundle, the CLI bundle,
## its project templates, examples and notices.
collect! : Str, Str, Str => Try({}, Str)
collect! = |directory, version, base| {
	root = root!()?
	bundle_version = version.replace_each(".", "_")
	listed = Path.list!(Path.utf8(directory)) ? |error| "Could not list ${directory}: ${Str.inspect(error)}"
	names = listed.keep_oks(|path| Path.filename(path).map_ok(Path.display))
	platform_name = glob_one(names, "roc-native-windows-${bundle_version}-")?
	tool = glob_one(names, "windows-${bundle_version}-")?
	examples = "roc-windows-examples-${version}.zip"
	notice_names = ["LICENSE-${version}.txt", "THIRD_PARTY_LICENSES-${version}.md"]
	scaffolds = ["media-player", "counter"]
	expected = [platform_name, tool, examples].concat(scaffolds.map(|name| "${name}-${version}.bin")).concat(notice_names)
	staged!(directory, expected)?
	if !base.ends_with("/${version}") {
		return Err("the base URL must end with /${version}")
	}
	pin = read_pin!()?
	packager_base = "${base.drop_suffix(version)}msi-${pin.version}"
	packagers = pin.files.map(
		|(name, sha256)| {
			..component(name, pin.version),
			url: "${packager_base}/${name}",
			license: "UPL-1.0",
			sha: sha256,
			comment: "Downloaded and checked by roc run windows package on the matching build machine.",
		},
	)
	{ commit, created } = provenance!()?
	release = { directory, version, base, commit, created }
	sources = platform_sources!(root)?
	{ roc, toolchain, .. } = sources
	var $components = sources.components
	var $links = sources.links
	platform_path = "${directory}/${platform_name}"
	for member in run!("tar", ["-tf", platform_path])?.split_on("\n").map(|line| line.drop_suffix("\r")).drop_if(Str.is_empty) {
		data = run_bytes!("tar", ["-xOf", platform_path, member])?
		artifact = { ..component(member, version), sha: Crypto.SHA256.hash(data).to_hex(), comment: "Exact member of the shipped platform bundle." }
		$components = $components.append(artifact)
		$links = $links.append(link(Subject, "CONTAINS", Component(artifact), "Platform bundle member"))
		if member.ends_with("/crt2.obj") or member.ends_with("/runtime.lib") {
			$links = $links.append(link(Component(artifact), "GENERATED_FROM", Component(toolchain.zig), "Zig distribution"))
		}
	}
	spdx!(release, platform_name, $components, $links, "The Windows x64 and ARM64 host archive inventories use the resolved Cargo graph. Toolchain runtime symbol composition is incomplete. Contact ${repo}/issues.")?

	tool_deps = ["basic-cli", "http", "weaver", "roc-zip", "roc-crc32", "roc-deflate", "roc-ansi", "path", "roc-fuzz", "roc-star", "rocsat"].map_try(|name| roc_package(roc, name))?
	var $templates = []
	for example in scaffolds {
		name = "${example}-${version}.bin"
		manifest = read_text!("examples/${example}/scaffold.txt")?
		var $members = []
		var $contents = []
		for path in manifest.split_on("\n").map(Str.trim).drop_if(Str.is_empty) {
			file = "examples/${example}/${path}"
			bytes = Path.read_bytes!(Path.utf8(file)) ? |error| "Could not read ${file}: ${Str.inspect(error)}"
			$contents = $contents.concat(bytes)
			license = if (path == "assets/tracks/polymorphic-defunctionalization.mp3") "CC-BY-4.0" else "UPL-1.0"
			$members = $members.append({ ..component(path, version), license, sha: Crypto.SHA256.hash(bytes).to_hex() })
		}
		sha = digest!("${directory}/${name}")?
		if sha != Crypto.SHA256.hash($contents).to_hex() {
			return Err("Staged ${name} differs from the manifest")
		}
		$templates = $templates.append({ ..component(name, version), url: "${base}/${name}", sha })
		spdx!(release, name, $members, $members.map(|member| link(Subject, "CONTAINS", Component(member), "Scaffold file")), "Files in examples/${example}/scaffold.txt order.")?
	}
	platform_dep = { ..component(platform_name, version), url: "${base}/${platform_name}", sha: digest!(platform_path)? }
	tool_links = $templates.map(|template| link(Subject, "DEPENDS_ON", Component(template), "Downloaded by init for the selected example")).append(link(Subject, "DEPENDS_ON", Component(platform_dep), "Downloaded when building apps"))
		.concat(tool_deps.map(|dep| link(Subject, "DEPENDS_ON", Component(dep), "Roc package dependency or dependency of a scaffold")))
		.append(link(Component(roc.compiler), "BUILD_DEPENDENCY_OF", Subject, "Validates the source and bundles the release tool"))
		.concat(packagers.map(|packager| link(Subject, "DEPENDS_ON", Component(packager), "MSI packager from the pinned msi release")))
	spdx!(release, tool, $templates.concat([platform_dep, roc.compiler]).concat(tool_deps).concat(packagers), tool_links, "Roc source and scaffold dependency inventory. Supplier native runtime and further transitive Roc package coverage are incomplete. Contact ${repo}/issues.")?
	spdx!(release, examples, [platform_dep], [link(Subject, "DEPENDS_ON", Component(platform_dep), "Each example imports the published platform bundle")], "Source examples and test assets. See the included attribution files. Per-example package and media inventories are incomplete.")?
	finish!(release, sources.notices, sort_text(notice_names), expected.len())
}

PlatformSources : { roc : RocComponents, toolchain : Toolchain, components : List(Package), links : List(Link), notices : Notices }

## The platform's source components: its Roc packages and compiler, the
## toolchain and the Windows host's Cargo graph for x64 and ARM64.
platform_sources! : Root => Try(PlatformSources, Str)
platform_sources! = |root| {
	glue = read_bytes!("host/glue/LICENSE")?
	roc = roc_components!(Dict.single("roc/roc-glue/LICENSE", glue))?
	toolchain = toolchain_notices!(roc.notices)?
	signals = roc_package(roc, "roc-signals")?
	layout = roc_package(roc, "roc-graph-layout")?
	cbor = roc_package(roc, "roc-cbor")?
	parser_package = roc_package(roc, "roc-parser")?
	unicode = roc_package(roc, "unicode")?
	var $components = [signals, layout, cbor, parser_package, unicode, toolchain.rust, toolchain.zig, roc.compiler, hosted_windows]
	var $links = [
		link(Subject, "DEPENDS_ON", Component(layout), "Pure Roc diagram layout"),
		link(Subject, "DEPENDS_ON", Component(signals), "Resolved when compiling an app"),
		link(Component(signals), "DEPENDS_ON", Component(cbor), "Roc package dependency"),
		link(Component(signals), "DEPENDS_ON", Component(parser_package), "Roc package dependency"),
		link(Component(parser_package), "DEPENDS_ON", Component(unicode), "Roc package dependency"),
		link(Component(roc.compiler), "BUILD_DEPENDENCY_OF", Subject, "Bundles the platform"),
	]
	var $notices = toolchain.notices
	for target in host_targets {
		graph = rust_graph!(root, "host/Cargo.toml", target, $notices)?
		$notices = graph.notices
		$components = $components.concat(graph.components)
		$links = $links
			.concat([link(Subject, "CONTAINS", Component(graph.root), "Win32 host for ${target}"), link(Component(graph.root), "STATIC_LINK", Component(toolchain.rust), target), link(Component(graph.root), "DEPENDS_ON", Component(hosted_windows), target)])
			.concat(graph.edges)
	}
	Ok({ roc, toolchain, components: $components, links: $links, notices: $notices })
}

## Resolve and check every source component a platform or packager release
## records, with their notices, without release assets.
sources_only! : () => Try({}, Str)
sources_only! = || {
	root = root!()?
	_ = read_pin!()?
	sources = platform_sources!(root)?
	var $notices = sources.notices
	var $count = sources.components.len()
	for packager in packager_names("0.0.0") {
		graph = rust_graph!(root, "packaging/Cargo.toml", packager.target, $notices)?
		$notices = graph.notices
		$count = $count + graph.components.len()
	}
	entries = sort_text($notices.keys()).map(|name| { path: name, content: $notices.get(name) ?? [] })
	_ = Zip.create(entries, None) ? |error| "Could not archive the notices: ${Str.inspect(error)}"
	Stdout.line!("Resolved ${$count.to_str()} source components across ${(host_targets.len() + release_targets.len()).to_str()} Cargo graphs and ${roc_dependencies.len().to_str()} Roc packages, with ${$notices.len().to_str()} notice files.").map_err(Str.inspect)
}

# --- Tests ---------------------------------------------------------------------

expect parse_json("{\"a\": [1, -2.5e3, true, false, null], \"b\": \"x\\u00e9\\ud83d\\ude00\\n\"}".to_utf8()) == Ok(Object([("a", Array([Number("1"), Number("-2.5e3"), Boolean(Bool.True), Boolean(Bool.False), Null])), ("b", Text("xé😀\n"))]))
expect parse_json("[1, 2".to_utf8()).is_err() and parse_json("{} x".to_utf8()).is_err()
expect render_json(Object([("a", Array([])), ("b", Object([])), ("c", Array([Text("é😀\"\\\u(7f)"), Boolean(Bool.False)]))]), 0) == "{\n  \"a\": [],\n  \"b\": {},\n  \"c\": [\n    \"\\u00e9\\ud83d\\ude00\\\"\\\\\\u007f\",\n    false\n  ]\n}"
expect json_quote("plain") == "\"plain\""

expect index_shard("a") == "1" and index_shard("ab") == "2" and index_shard("abc") == "3/a" and index_shard("accesskit_windows") == "ac/ce"
expect ["LICENSE", "LICENSE-MIT", "licence.txt", "COPYING", "Copyright", "NOTICE.md", "AUTHORS_x"].all(is_notice)
expect !(["LICENSES", "README.md", "notices", "copyrights", "license~"].any(is_notice))
expect relative_to("C:\\Repo\\host\\third_party\\a\\Cargo.toml", "c:/repo/host/third_party", Bool.True) == Ok("a/Cargo.toml")
expect relative_to("/repo/host/third_party/a/Cargo.toml", "/repo/host/third_party", Bool.False) == Ok("a/Cargo.toml")
expect relative_to("/repo/host/third_party_other/a", "/repo/host/third_party", Bool.False) == Err(Outside)

expect locked_checksums("version = 4\n\n[[package]]\nname = \"a\"\nversion = \"1.0.0\"\nsource = \"${registry}\"\nchecksum = \"abc\"\n\n[[package]]\nname = \"b\"\nversion = \"0.1.0\"\n") == Dict.single("a 1.0.0", "abc")
expect toolchain_channel("[toolchain]\nchannel = \"1.98.1\"\nprofile = \"minimal\"\n") == Ok("1.98.1")
expect zig_lib_dir(".{\n    .zig_exe = \"C:\\\\zig\\\\zig.exe\",\n    .lib_dir = \"C:\\\\zig\\\\lib\",\n}") == Ok("C:\\zig\\lib")

configured_fixture = "x \"https://github.com/roc-lang/path/releases/download/4.0.0/HASH.tar.zst\"\ntooling = { compiler: \"0.1.0\" }"

expect roc_package_url(configured_fixture, { name: "path", owner: "roc-lang", release: "4.0.0", revision: "", license: "" }) == Ok("https://github.com/roc-lang/path/releases/download/4.0.0/HASH.tar.zst")
expect roc_package_url(configured_fixture, { name: "path", owner: "roc-lang", release: "4.0.1", revision: "", license: "" }) == Err(NotFound)
expect configured_compiler(configured_fixture) == Ok("0.1.0")

## The CLI uses ZIP. Only apps that export documents import writers.
expect {
	names = roc_dependencies.map(|dependency| dependency.name)
	names.keep_if(|name| name == "roc-zip") == ["roc-zip"] and !(["roc-xlsx", "roc-pdf", "roc-docx"].any(|name| names.contains(name)))
}

## Missing reviews must stop release generation.
expect roc_package({ deps: Dict.empty(), compiler: component("Roc", "0.1.0"), notices: Dict.empty() }, "roc-signals").is_err()

expect spdx_id(component("Roc", "0.1.0")) == "SPDXRef-${Str.from_utf8_lossy(Crypto.SHA256.hash("Roc-0.1.0--".to_utf8()).to_hex().to_utf8().take_first(24))}"

# A ustar header for one member, with its checksum.
tar_header : Str, U8, U64 -> List(U8)
tar_header = |name, kind, size| {
	name_bytes = name.to_utf8().concat(List.repeat(0, 100 - name.count_utf8_bytes()))
	size_field = octal_field(size, 11).append(0)
	blank = name_bytes.concat(List.repeat(0, 24)).concat(size_field).concat(List.repeat(0, 12)).concat(List.repeat(' ', 8)).append(kind).concat(List.repeat(0, 355))
	sum = blank.fold(0, |total, byte| total + byte.to_u64())
	blank.take_first(148).concat(octal_field(sum, 6)).concat([0, ' ']).concat(blank.drop_first(156))
}

octal_field : U64, U64 -> List(U8)
octal_field = |value, width| {
	var $digits = []
	var $rest = value
	for _ in List.repeat(0, width) {
		$digits = $digits.prepend('0' + ($rest % 8).to_u8_wrap())
		$rest = $rest // 8
	}
	$digits
}

tar_fixture : List(TarMember) -> List(U8)
tar_fixture = |members| members.fold([], |out, member| out.concat(tar_header(member.name, if (member.regular) '0' else '5', member.data.len())).concat(member.data).concat(List.repeat(0, (512 - member.data.len() % 512) % 512))).concat(List.repeat(0, 1024))

expect {
	members = [{ name: "a-1.0.0/Cargo.toml", regular: Bool.True, data: "[package]".to_utf8() }, { name: "a-1.0.0/LICENSE-MIT", regular: Bool.True, data: "MIT".to_utf8() }]
	tar_members(tar_fixture(members)) == Ok(members)
}
expect {
	members = [{ name: "a-1.0.0/Cargo.toml", regular: Bool.True, data: [] }, { name: "a-1.0.0/src/lib.rs", regular: Bool.True, data: [] }]
	crate_notices("a-1.0.0", Err(Null), members) == Ok({ notices: Dict.single("crates/a-1.0.0/Cargo.toml", []), found: Bool.False })
}
expect crate_notices("a-1.0.0", Ok("legal/TERMS"), [{ name: "a-1.0.0/legal/TERMS", regular: Bool.True, data: [1] }]) == Ok({ notices: Dict.single("crates/a-1.0.0/legal/TERMS", [1]), found: Bool.True })
expect ["b-1.0.0/LICENSE", "a-1.0.0/../LICENSE", "/a-1.0.0/LICENSE", "a-1.0.0", "a-1.0.0/dir\\LICENSE"].all(|name| crate_notices("a-1.0.0", Err(Null), [{ name, regular: Bool.True, data: [] }]).is_err())
expect crate_notices("a-1.0.0", Err(Null), [{ name: "a-1.0.0/src", regular: Bool.False, data: [] }]).is_err()

pin_fixture = Str.join_with(packager_names("0.1.0").map(|entry| "${Str.repeat("a", 64)}  ${entry.name}"), "\n")

expect parse_pin(pin_fixture).map_ok(|pin| pin.version) == Ok("0.1.0")
expect parse_pin(pin_fixture.replace_each("linux-x64", "linux-riscv")).is_err()
expect parse_pin("").is_err()

expect {
	doc = spdx_document({
		name: "a.zip",
		sha256: "00",
		version: "1.0.0",
		base: "https://example.test/1.0.0",
		commit: "c",
		created: "2026-01-01T00:00:00Z",
		components: [component("b", "1"), component("b", "1")],
		links: [link(Subject, "CONTAINS", Component(component("b", "1")), ""), link(Subject, "CONTAINS", Component(component("b", "1")), "")],
		gap: "gap",
	})
	match doc {
		Ok(text) => text.split_on("\"name\": \"b\"").len() == 2 and text.split_on("\"relationshipType\": \"CONTAINS\"").len() == 2
		Err(_) => Bool.False
	}
}
expect spdx_document({ name: "a", sha256: "00", version: "1", base: "b", commit: "c", created: "d", components: [], links: [link(Subject, "CONTAINS", Component(component("b", "1")), "")], gap: "" }) == Err("a: unresolved SBOM relationship")
