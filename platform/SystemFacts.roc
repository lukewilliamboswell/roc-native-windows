## Pure types and wire codec for reactive host system facts (color scheme,
## Windows High Contrast palette, system accent, DPI scale, reduced motion,
## and UI font family).
SystemFacts := {
	scheme : [Light, Dark],
	high_contrast : [Off, HighContrast(ContrastPalette)],
	accent : Rgba,
	dpi_scale : F32,
	reduced_motion : Bool,
	ui_font : Str,
}.{

	## Straight-alpha sRGB color. Encodes on the wire as `#RRGGBBAA`.
	Rgba := { r : U8, g : U8, b : U8, a : U8 }.{
		is_eq : _
	}

	## Active OS color scheme before High Contrast overrides.
	Scheme : [Light, Dark]

	## Paired Windows system colors active under a High Contrast theme.
	ContrastPalette := {
		window : Rgba,
		surface : Rgba,
		text : Rgba,
		accent : Rgba,
		disabled : Rgba,
		border : Rgba,
	}.{
		is_eq : _
	}

	is_eq : _

	## Construct an opaque sRGB color (`a = 255`).
	rgb : U8, U8, U8 -> Rgba
	rgb = |r, g, b| Rgba.{ r, g, b, a: 255 }

	## Construct an sRGB color with explicit alpha (`0..=255`).
	rgba : U8, U8, U8, U8 -> Rgba
	rgba = |r, g, b, a| Rgba.{ r, g, b, a }

	## Hex byte decoding error.
	HexError : [TruncatedHex, InvalidHexDigit(U8)]

	## `#RRGGBBAA` color parsing error.
	RgbaError : [InvalidFormat(Str), InvalidHex(HexError)]

	## Percent-unescaping error for a wire text field.
	UnescapeError : [TruncatedEscape, InvalidEscapeHex(HexError), NulByte, InvalidUtf8]

	## Color slot within a Windows High Contrast palette.
	PaletteSlot : [Window, Surface, Text, Accent, Disabled, Border]

	## High Contrast wire field decoding error.
	HighContrastError : [InvalidFormat(Str), WrongColorCount(U64), InvalidColor(PaletteSlot, RgbaError)]

	## Wire decoding error for [SystemFacts].
	DecodeError : [
		WrongFieldCount(U64),
		UnknownScheme(Str),
		InvalidHighContrast(HighContrastError),
		InvalidAccent(RgbaError),
		InvalidDpiScale(Str),
		DpiScaleOutOfRange(Str),
		InvalidReducedMotion(Str),
		InvalidUiFont(UnescapeError),
		EmptyUiFont,
	]

	## Format an [Rgba] color as uppercase `#RRGGBBAA`.
	format_rgba : Rgba -> Str
	format_rgba = |color| "#${hex_byte(color.r)}${hex_byte(color.g)}${hex_byte(color.b)}${hex_byte(color.a)}"

	## Parse `#RRGGBBAA` (case-insensitive) into an [Rgba].
	parse_rgba : Str -> Try(Rgba, RgbaError)
	parse_rgba = |text| {
		bytes = text.to_utf8()
		if bytes.len() != 9 or (bytes.get(0) ?? 0) != '#' {
			return Err(InvalidFormat(text))
		}
		r = hex_pair(bytes, 1) ? |err| InvalidHex(err)
		g = hex_pair(bytes, 3) ? |err| InvalidHex(err)
		b = hex_pair(bytes, 5) ? |err| InvalidHex(err)
		a = hex_pair(bytes, 7) ? |err| InvalidHex(err)
		Ok(Rgba.{ r, g, b, a })
	}

	## Default Windows 11 Light system facts.
	default_light : SystemFacts
	default_light = SystemFacts.{
		scheme: Light,
		high_contrast: Off,
		accent: Rgba.{ r: 0x00, g: 0x67, b: 0xC0, a: 0xFF },
		dpi_scale: 1.0,
		reduced_motion: Bool.False,
		ui_font: "Segoe UI Variable Text",
	}

	## Default Windows 11 Dark system facts.
	default_dark : SystemFacts
	default_dark = SystemFacts.{
		scheme: Dark,
		high_contrast: Off,
		accent: Rgba.{ r: 0x60, g: 0xCD, b: 0xFF, a: 0xFF },
		dpi_scale: 1.0,
		reduced_motion: Bool.False,
		ui_font: "Segoe UI Variable Text",
	}

	## Encode system facts into the semicolon-delimited host wire format:
	## `scheme;high_contrast;accent;dpi_scale;reduced_motion;ui_font`
	encode : SystemFacts -> Str
	encode = |facts| {
		scheme_word = match facts.scheme {
			Light => "light"
			Dark => "dark"
		}
		hc_word = match facts.high_contrast {
			Off => "off"
			HighContrast(palette) =>
				"on:${format_rgba(palette.window)},${format_rgba(palette.surface)},${format_rgba(palette.text)},${format_rgba(palette.accent)},${format_rgba(palette.disabled)},${format_rgba(palette.border)}"
		}
		accent_word = format_rgba(facts.accent)
		dpi_word = facts.dpi_scale.to_str()
		motion_word = if (facts.reduced_motion) "true" else "false"
		font_word = escape_field(facts.ui_font)
		"${scheme_word};${hc_word};${accent_word};${dpi_word};${motion_word};${font_word}"
	}

	## Decode the host wire format back into [SystemFacts].
	decode : Str -> Try(SystemFacts, DecodeError)
	decode = |wire| {
		parts = wire.split_on(";")
		match parts {
			[scheme_part, hc_part, accent_part, dpi_part, motion_part, font_part] => {
				scheme = match scheme_part {
					"light" => Light
					"dark" => Dark
					_ => return Err(UnknownScheme(scheme_part))
				}
				high_contrast = decode_high_contrast(hc_part) ? |err| InvalidHighContrast(err)
				accent = parse_rgba(accent_part) ? |err| InvalidAccent(err)
				dpi_scale = F32.from_str(dpi_part) ? |_| InvalidDpiScale(dpi_part)
				if !(dpi_scale > 0.0 and dpi_scale <= 16.0) {
					return Err(DpiScaleOutOfRange(dpi_part))
				}
				reduced_motion = match motion_part {
					"true" => Bool.True
					"false" => Bool.False
					_ => return Err(InvalidReducedMotion(motion_part))
				}
				ui_font = unescape_field(font_part) ? |err| InvalidUiFont(err)
				if ui_font.is_empty() {
					return Err(EmptyUiFont)
				}
				Ok(SystemFacts.{ scheme, high_contrast, accent, dpi_scale, reduced_motion, ui_font })
			}
			_ => Err(WrongFieldCount(parts.len()))
		}
	}
}

decode_high_contrast : Str -> Try([Off, HighContrast(SystemFacts.ContrastPalette)], SystemFacts.HighContrastError)
decode_high_contrast = |part| {
	if part == "off" {
		return Ok(Off)
	}
	if !part.starts_with("on:") {
		return Err(InvalidFormat(part))
	}
	body = part.drop_prefix("on:")
	colors = body.split_on(",")
	match colors {
		[win_s, surf_s, text_s, acc_s, dis_s, bdr_s] => {
			window = SystemFacts.parse_rgba(win_s) ? |err| InvalidColor(Window, err)
			surface = SystemFacts.parse_rgba(surf_s) ? |err| InvalidColor(Surface, err)
			text = SystemFacts.parse_rgba(text_s) ? |err| InvalidColor(Text, err)
			accent = SystemFacts.parse_rgba(acc_s) ? |err| InvalidColor(Accent, err)
			disabled = SystemFacts.parse_rgba(dis_s) ? |err| InvalidColor(Disabled, err)
			border = SystemFacts.parse_rgba(bdr_s) ? |err| InvalidColor(Border, err)
			Ok(HighContrast(SystemFacts.ContrastPalette.{ window, surface, text, accent, disabled, border }))
		}
		_ => Err(WrongColorCount(colors.len()))
	}
}

hex_nibble_char : U8 -> Str
hex_nibble_char = |n| match n {
	0 => "0"
	1 => "1"
	2 => "2"
	3 => "3"
	4 => "4"
	5 => "5"
	6 => "6"
	7 => "7"
	8 => "8"
	9 => "9"
	10 => "A"
	11 => "B"
	12 => "C"
	13 => "D"
	14 => "E"
	_ => "F"
}

hex_byte : U8 -> Str
hex_byte = |value| "${hex_nibble_char(value.shr_zf_wrap(4))}${hex_nibble_char(value % 16)}"

parse_hex_nibble : U8 -> Try(U8, [InvalidHexDigit(U8)])
parse_hex_nibble = |byte|
	if byte >= '0' and byte <= '9' {
		Ok(byte - '0')
	} else if byte >= 'a' and byte <= 'f' {
		Ok(byte - 'a' + 10)
	} else if byte >= 'A' and byte <= 'F' {
		Ok(byte - 'A' + 10)
	} else {
		Err(InvalidHexDigit(byte))
	}

hex_pair : List(U8), U64 -> Try(U8, SystemFacts.HexError)
hex_pair = |bytes, offset| {
	hi_byte = bytes.get(offset) ? |_| TruncatedHex
	hi = parse_hex_nibble(hi_byte) ? |InvalidHexDigit(b)| InvalidHexDigit(b)
	lo_byte = bytes.get(offset + 1) ? |_| TruncatedHex
	lo = parse_hex_nibble(lo_byte) ? |InvalidHexDigit(b)| InvalidHexDigit(b)
	Ok(hi * 16 + lo)
}

escape_field : Str -> Str
escape_field = |text|
	text
		.replace_each("%", "%25")
		.replace_each(";", "%3B")
		.replace_each("\r", "%0D")
		.replace_each("\n", "%0A")

unescape_field : Str -> Try(Str, SystemFacts.UnescapeError)
unescape_field = |text| {
	bytes = text.to_utf8()
	var $out = List.with_capacity(bytes.len())
	var $idx = 0.U64
	while $idx < bytes.len() {
		byte = bytes.get($idx) ?? 0
		if byte == '%' {
			if $idx + 2 >= bytes.len() {
				return Err(TruncatedEscape)
			}
			decoded = hex_pair(bytes, $idx + 1) ? |err| InvalidEscapeHex(err)
			if decoded == 0 {
				return Err(NulByte)
			}
			$out = $out.append(decoded)
			$idx = $idx + 3
		} else {
			$out = $out.append(byte)
			$idx = $idx + 1
		}
	}
	Str.from_utf8($out).map_err(|_| InvalidUtf8)
}

## Default light and dark system facts round-trip cleanly through encode and decode.
expect {
	light_encoded = SystemFacts.encode(SystemFacts.default_light)
	dark_encoded = SystemFacts.encode(SystemFacts.default_dark)
	SystemFacts.decode(light_encoded) == Ok(SystemFacts.default_light)
		and SystemFacts.decode(dark_encoded) == Ok(SystemFacts.default_dark)
		and light_encoded == "light;off;#0067C0FF;1;false;Segoe UI Variable Text"
		and dark_encoded == "dark;off;#60CDFFFF;1;false;Segoe UI Variable Text"
}

## High Contrast palettes, fractional DPI scales, reduced motion, and escaped font names round-trip cleanly.
expect {
	hc_palette = SystemFacts.ContrastPalette.{
		window: SystemFacts.rgb(0, 0, 0),
		surface: SystemFacts.rgb(0x1E, 0x1E, 0x1E),
		text: SystemFacts.rgb(255, 255, 255),
		accent: SystemFacts.rgb(0x1A, 0xEB, 0xFF),
		disabled: SystemFacts.rgb(0x3F, 0xF2, 0x3F),
		border: SystemFacts.rgb(255, 255, 255),
	}
	facts = SystemFacts.{
		scheme: Dark,
		high_contrast: HighContrast(hc_palette),
		accent: SystemFacts.rgba(0x12, 0x34, 0x56, 0xEE),
		dpi_scale: 1.5,
		reduced_motion: Bool.True,
		ui_font: "Custom;100% Font",
	}
	encoded = SystemFacts.encode(facts)
	SystemFacts.decode(encoded) == Ok(facts)
}

## Lowercase hex colors decode identically to uppercase.
expect {
	wire = "light;off;#0067c0ff;1.25;false;Segoe UI Variable Text"
	decoded = SystemFacts.decode(wire)
	decoded == Ok(
		SystemFacts.{
			scheme: Light,
			high_contrast: Off,
			accent: SystemFacts.rgb(0x00, 0x67, 0xC0),
			dpi_scale: 1.25,
			reduced_motion: Bool.False,
			ui_font: "Segoe UI Variable Text",
		},
	)
}

## Malformed wire payloads are rejected cleanly without panicking.
expect {
	bad = [
		"",
		"light;off;#0067C0FF;1;false",
		"dusk;off;#0067C0FF;1;false;Segoe UI Variable Text",
		"light;maybe;#0067C0FF;1;false;Segoe UI Variable Text",
		"light;on:#000000FF,#111111FF;#0067C0FF;1;false;Segoe UI Variable Text",
		"light;off;#0067C0;1;false;Segoe UI Variable Text",
		"light;off;#ZZZZZZZZ;1;false;Segoe UI Variable Text",
		"light;off;#0067C0FF;0;false;Segoe UI Variable Text",
		"light;off;#0067C0FF;-1;false;Segoe UI Variable Text",
		"light;off;#0067C0FF;nan;false;Segoe UI Variable Text",
		"light;off;#0067C0FF;inf;false;Segoe UI Variable Text",
		"light;off;#0067C0FF;abc;false;Segoe UI Variable Text",
		"light;off;#0067C0FF;1;yes;Segoe UI Variable Text",
		"light;off;#0067C0FF;1;false;",
		"light;off;#0067C0FF;1;false;Bad%2",
		"light;off;#0067C0FF;1;false;Bad%00Font",
	]
	bad.all(|wire| SystemFacts.decode(wire).is_err())
}
