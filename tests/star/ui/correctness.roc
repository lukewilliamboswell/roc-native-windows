app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.Look
import pf.Program
import pf.ProgramCore
import pf.ServiceWire
import pf.Signals
import star.Fuzz
import star.Star

target = Star.suite([
	Fuzz.target_with({
		name: "region-text",
		generator: Fuzz.list(
			Fuzz.map2(
				Fuzz.map2(Fuzz.str, Fuzz.str, |key, label| { key, label }),
				Fuzz.map2(Fuzz.u8, Fuzz.str, |n, text| { n, text }),
				|names, sample| (names.key, names.label, sample.text, sample.n),
			),
			64,
		),
		test: |samples| if (regions_ok(samples.map(|(key, label, text, n)| region(key, label, text, n)))) Fuzz.keep else crash "A drawing region failed to round-trip or shared its encoding with another region.",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "empty", revision: "1", make: || [] }),
			Fuzz.example({ name: "absent-and-empty", revision: "1", make: || [("a", "A", "", 0), ("b", "B", "", 1)] }),
			Fuzz.example({ name: "escaped", revision: "1", make: || [("北\t南", "é\\t\\\n", "\r\n🎵\\", 1), ("a\r", "\n", "=", 3)] }),
			Fuzz.example({ name: "full", revision: "1", make: || List.repeat({}, 64).map_with_index(|_, i| (i.to_str(), "\r", "\n", 7)) }),
		],
	}),
	Fuzz.target_with({
		name: "shortcut-wire",
		generator: Fuzz.list(Fuzz.u8, 24),
		test: |sample| if (shortcut_ok(sample)) Fuzz.keep else crash "A shortcut lost a chord, changed its order or mounted duplicate attributes.",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "plain", revision: "1", make: || [0] }),
			Fuzz.example({ name: "all-modifiers", revision: "1", make: || [15, 16, 9, 3, 4, 8, 1, 2, 4] }),
			Fuzz.example({ name: "multibyte", revision: "1", make: || [63, 32, 47, 32] }),
		],
	}),
	Fuzz.target_with({
		name: "accessible-label",
		generator: Fuzz.map2(
			Fuzz.u8,
			Fuzz.str,
			|kind, text| match kind % 6 {
				0 => ""
				1 => Str.repeat(" \t\n\r", kind.to_u64())
				2 => " ${text} \t"
				3 => Str.repeat("\u(200E)\u(200F)", kind.to_u64())
				4 => " \u(200B) "
				_ => text
			},
		),
		test: |raw| {
			if raw.trim().is_empty() {
				if Look.accessible_label(raw) != Unnamed or Look.label_attr_word(raw) != "" {
					crash "A blank label was named."
				}
			} else if Look.accessible_label(raw) != Named(raw) or Look.label_attr_word(raw).to_utf8() != raw.to_utf8() {
				crash "A nonblank label changed."
			}
			Fuzz.keep
		},
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "empty", revision: "1", make: || "" }),
			Fuzz.example({ name: "whitespace", revision: "1", make: || " \t\r\n" }),
			Fuzz.example({ name: "direction-marks", revision: "1", make: || "\u(200E)\u(200F)" }),
			Fuzz.example({ name: "zero-width-space", revision: "1", make: || "\u(200B)" }),
			Fuzz.example({ name: "verbatim", revision: "1", make: || "  音量 🎵  " }),
		],
	}),
])

shortcut_ok : List(U8) -> Bool
shortcut_ok = |sample| {
	look_chords = sample.map(chord)
	sig_chords = look_chords.map(|c| c.to_signals())
	program = ProgramCore.program(
		|| Signals.element(
			"ui-shortcut",
			[Signals.on_document_key({ keymap: Signals.const(Signals.Keymap.prevent(sig_chords)), on: Down }, Signals.handle(|_| []))],
			[],
		),
	)
	(_, commands, _) = (Program.driver(program).init)([], [])
	word = Str.join_with(sample.map(chord_word), "")
	name = ServiceWire.put_str([0, 8, 1, 0, 0, 0].concat(List.repeat(0, 13)), "ui-shortcut").append(0)
	keymap = ServiceWire.put_str([21, 1, 0, 0, 0, 4], word)
	listener = ServiceWire.put_str([11, 1, 0, 0, 0, 0, 0, 0, 0], "keydown").concat([4, 16, 0, 0, 0])
	Look.Chord.keymap_word(look_chords) == word and commands == name.concat(keymap).concat(listener)
}

chord : U8 -> Look.Chord
chord = |bits| {
	key = chord_key(bits)
	base = if (bits % 2 == 1) Look.control(key) else Look.plain_key(key)
	alt = if (bits // 2 % 2 == 1) Look.with_alt(base) else base
	shift = if (bits // 4 % 2 == 1) Look.with_shift(alt) else alt
	if (bits // 8 % 2 == 1) shift.primary() else shift
}

chord_word : U8 -> Str
chord_word = |bits| {
	key = chord_key(bits)
	ctrl = if (bits % 2 == 1) "C" else "-"
	alt = if (bits // 2 % 2 == 1) "A" else "-"
	shift = if (bits // 4 % 2 == 1) "S" else "-"
	primary = if (bits // 8 % 2 == 1) "P" else "-"
	"pa${ctrl}${alt}${shift}-${primary}${key.count_utf8_bytes().to_str()}:${key}"
}

chord_key : U8 -> Str
chord_key = |bits| match bits // 16 % 5 {
	0 => "a"
	1 => "ArrowRight"
	2 => " "
	3 => "é"
	_ => "⇥"
}

region : Str, Str, Str, U8 -> Look.Region
region = |key, label, text, n| {
	x = n.to_f64()
	{
		key,
		label,
		value: if (n % 2 == 0) NoValue else Value(text),
		area: { x: x - 128, y: x / 4, width: x / 2, height: 255 - x },
	}
}

regions_ok : List(Look.Region) -> Bool
regions_ok = |regions| {
	wire = Look.regions_text(regions)
	if regions.is_empty() {
		return wire.is_empty()
	}
	lines = wire.split_on("\n")
	if lines.len() != regions.len() or wire.contains("\r") {
		return Bool.False
	}
	for (line, i) in lines.map_with_index(|line, i| (line, i)) {
		match (decode_region(line), regions.get(i)) {
			(Ok(decoded), Ok(original)) if decoded == original => {}
			_ => return Bool.False
		}
	}
	# Changing even one label, without changing the row count, needs a different wire value.
	other = regions.map_with_index(|r, i| if (i == 0) { ..r, label: "${r.label}\n" } else r)
	Look.regions_text(other) != wire
}

decode_region : Str -> Try(Look.Region, [InvalidRegion])
decode_region = |line| match line.split_on("\t") {
	[key, label, value, bounds] => {
		area = match bounds.split_on(" ") {
			[x, y, w, h] => {
				x: F64.from_str(x) ? |_| InvalidRegion,
				y: F64.from_str(y) ? |_| InvalidRegion,
				width: F64.from_str(w) ? |_| InvalidRegion,
				height: F64.from_str(h) ? |_| InvalidRegion,
			}
			_ => return Err(InvalidRegion)
		}
		reading = if value.is_empty() {
			NoValue
		} else if value.starts_with("=") {
			Value(decode_field(value.drop_prefix("="))?)
		} else {
			return Err(InvalidRegion)
		}
		Ok({ key: decode_field(key)?, label: decode_field(label)?, value: reading, area })
	}
	_ => Err(InvalidRegion)
}

## Read one escaped field without using the encoder's substitutions.
decode_field : Str -> Try(Str, [InvalidRegion])
decode_field = |encoded| {
	var $bytes = []
	var $escaping = Bool.False
	for byte in encoded.to_utf8() {
		if $escaping {
			$bytes = $bytes.append(
				match byte {
					'n' => '\n'
					'r' => '\r'
					't' => '\t'
					'\\' => '\\'
					_ => return Err(InvalidRegion)
				},
			)
			$escaping = Bool.False
		} else if byte == '\\' {
			$escaping = Bool.True
		} else {
			$bytes = $bytes.append(byte)
		}
	}
	if $escaping {
		Err(InvalidRegion)
	} else {
		Str.from_utf8($bytes).map_err(|_| InvalidRegion)
	}
}
