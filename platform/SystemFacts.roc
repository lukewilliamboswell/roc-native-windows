## Windows display and accessibility preferences for one window.
##
## **When to use:** Adapt an app's colors, typography or motion to the user's settings.
## **Where to start:** Set `on_system_facts` on `Ui.window`. The handler receives
## the initial settings and changes such as a move to a different DPI.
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

	## Paired Windows system colors (`GetSysColor` slots) active under a High Contrast theme.
	ContrastPalette := {
		window : Rgba,
		window_text : Rgba,
		highlight : Rgba,
		highlight_text : Rgba,
		button : Rgba,
		button_text : Rgba,
		hotlight : Rgba,
		gray_text : Rgba,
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

	## Color slot within a Windows High Contrast palette (`GetSysColor` order).
	PaletteSlot : [Window, WindowText, Highlight, HighlightText, Button, ButtonText, Hotlight, GrayText]

	## High Contrast wire field decoding error.
	HighContrastError : [InvalidFormat(Str), WrongColorCount(U64), InvalidColor(PaletteSlot, RgbaError)]

	## Why the current Windows appearance settings could not be decoded.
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

	## Default Windows 11 Light system facts (base system accent `#0078D4FF`).
	default_light : SystemFacts
	default_light = SystemFacts.{
		scheme: Light,
		high_contrast: Off,
		accent: Rgba.{ r: 0x00, g: 0x78, b: 0xD4, a: 0xFF },
		dpi_scale: 1.0,
		reduced_motion: Bool.False,
		ui_font: "Segoe UI Variable Text",
	}

	## Default Windows 11 Dark system facts (base system accent `#0078D4FF`).
	default_dark : SystemFacts
	default_dark = SystemFacts.{
		scheme: Dark,
		high_contrast: Off,
		accent: Rgba.{ r: 0x00, g: 0x78, b: 0xD4, a: 0xFF },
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
				"on:${format_rgba(palette.window)},${format_rgba(palette.window_text)},${format_rgba(palette.highlight)},${format_rgba(palette.highlight_text)},${format_rgba(palette.button)},${format_rgba(palette.button_text)},${format_rgba(palette.hotlight)},${format_rgba(palette.gray_text)}"
		}
		accent_word = format_rgba(facts.accent)
		dpi_word = facts.dpi_scale.to_str()
		motion_word = if (facts.reduced_motion) "true" else "false"
		font_word = escape_field(facts.ui_font)
		"${scheme_word};${hc_word};${accent_word};${dpi_word};${motion_word};${font_word}"
	}

	## Read `SystemFacts` from the appearance event. Invalid fields return a typed error.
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
		[win_s, win_text_s, hi_s, hi_text_s, btn_s, btn_text_s, hot_s, gray_s] => {
			window = SystemFacts.parse_rgba(win_s) ? |err| InvalidColor(Window, err)
			window_text = SystemFacts.parse_rgba(win_text_s) ? |err| InvalidColor(WindowText, err)
			highlight = SystemFacts.parse_rgba(hi_s) ? |err| InvalidColor(Highlight, err)
			highlight_text = SystemFacts.parse_rgba(hi_text_s) ? |err| InvalidColor(HighlightText, err)
			button = SystemFacts.parse_rgba(btn_s) ? |err| InvalidColor(Button, err)
			button_text = SystemFacts.parse_rgba(btn_text_s) ? |err| InvalidColor(ButtonText, err)
			hotlight = SystemFacts.parse_rgba(hot_s) ? |err| InvalidColor(Hotlight, err)
			gray_text = SystemFacts.parse_rgba(gray_s) ? |err| InvalidColor(GrayText, err)
			Ok(
				HighContrast(
					SystemFacts.ContrastPalette.{
						window,
						window_text,
						highlight,
						highlight_text,
						button,
						button_text,
						hotlight,
						gray_text,
					},
				),
			)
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

## Default light and dark system facts round-trip cleanly through encode and decode with base accent #0078D4FF.
expect {
	light_encoded = SystemFacts.encode(SystemFacts.default_light)
	dark_encoded = SystemFacts.encode(SystemFacts.default_dark)
	SystemFacts.decode(light_encoded) == Ok(SystemFacts.default_light)
		and SystemFacts.decode(dark_encoded) == Ok(SystemFacts.default_dark)
		and light_encoded == "light;off;#0078D4FF;1;false;Segoe UI Variable Text"
		and dark_encoded == "dark;off;#0078D4FF;1;false;Segoe UI Variable Text"
}

## All four built-in Windows 11 High Contrast themes (Aquatic, Desert, Dusk, Night Sky) round-trip cleanly.
expect {
	aquatic = SystemFacts.ContrastPalette.{
		window: SystemFacts.rgb(0x20, 0x20, 0x20),
		window_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
		highlight: SystemFacts.rgb(0x8E, 0xE3, 0xF0),
		highlight_text: SystemFacts.rgb(0x26, 0x3B, 0x50),
		button: SystemFacts.rgb(0x20, 0x20, 0x20),
		button_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
		hotlight: SystemFacts.rgb(0x75, 0xE9, 0xFC),
		gray_text: SystemFacts.rgb(0xA6, 0xA6, 0xA6),
	}
	desert = SystemFacts.ContrastPalette.{
		window: SystemFacts.rgb(0xFF, 0xFA, 0xEF),
		window_text: SystemFacts.rgb(0x3D, 0x3D, 0x3D),
		highlight: SystemFacts.rgb(0x90, 0x39, 0x09),
		highlight_text: SystemFacts.rgb(0xFF, 0xF5, 0xE3),
		button: SystemFacts.rgb(0xFF, 0xFA, 0xEF),
		button_text: SystemFacts.rgb(0x20, 0x20, 0x20),
		hotlight: SystemFacts.rgb(0x1C, 0x5E, 0x75),
		gray_text: SystemFacts.rgb(0x67, 0x67, 0x67),
	}
	dusk = SystemFacts.ContrastPalette.{
		window: SystemFacts.rgb(0x2D, 0x32, 0x36),
		window_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
		highlight: SystemFacts.rgb(0xAB, 0xCF, 0xF2),
		highlight_text: SystemFacts.rgb(0x21, 0x2D, 0x3B),
		button: SystemFacts.rgb(0x2D, 0x32, 0x36),
		button_text: SystemFacts.rgb(0xB6, 0xF6, 0xF0),
		hotlight: SystemFacts.rgb(0x70, 0xEB, 0xDE),
		gray_text: SystemFacts.rgb(0xA6, 0xA6, 0xA6),
	}
	night_sky = SystemFacts.ContrastPalette.{
		window: SystemFacts.rgb(0x00, 0x00, 0x00),
		window_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
		highlight: SystemFacts.rgb(0xD6, 0xB4, 0xFD),
		highlight_text: SystemFacts.rgb(0x2B, 0x2B, 0x2B),
		button: SystemFacts.rgb(0x00, 0x00, 0x00),
		button_text: SystemFacts.rgb(0xFF, 0xEE, 0x32),
		hotlight: SystemFacts.rgb(0x80, 0x80, 0xFF),
		gray_text: SystemFacts.rgb(0xA6, 0xA6, 0xA6),
	}
	round_trip = |scheme, palette, dpi_scale, reduced_motion, ui_font| {
		facts = SystemFacts.{
			scheme,
			high_contrast: HighContrast(palette),
			accent: SystemFacts.rgba(0x00, 0x78, 0xD4, 0xFF),
			dpi_scale,
			reduced_motion,
			ui_font,
		}
		SystemFacts.decode(SystemFacts.encode(facts)) == Ok(facts)
	}
	aquatic_wire = SystemFacts.encode({ ..SystemFacts.default_dark, high_contrast: HighContrast(aquatic) })
	round_trip(Dark, aquatic, 1.0, Bool.False, "Segoe UI Variable Text")
		and round_trip(Light, desert, 1.25, Bool.False, "Segoe UI Variable Text")
		and round_trip(Dark, dusk, 1.5, Bool.True, "Custom;100% Font")
		and round_trip(Dark, night_sky, 2.0, Bool.True, "Segoe UI")
		and aquatic_wire == "dark;on:#202020FF,#FFFFFFFF,#8EE3F0FF,#263B50FF,#202020FF,#FFFFFFFF,#75E9FCFF,#A6A6A6FF;#0078D4FF;1;false;Segoe UI Variable Text"
}

## Lowercase hex colors decode identically to uppercase.
expect {
	wire = "light;off;#0078d4ff;1.25;false;Segoe UI Variable Text"
	decoded = SystemFacts.decode(wire)
	decoded == Ok(
		SystemFacts.{
			scheme: Light,
			high_contrast: Off,
			accent: SystemFacts.rgb(0x00, 0x78, 0xD4),
			dpi_scale: 1.25,
			reduced_motion: Bool.False,
			ui_font: "Segoe UI Variable Text",
		},
	)
}

## Malformed wire payloads (including legacy 6-color HC payloads) are rejected cleanly without panicking.
expect {
	bad = [
		"",
		"light;off;#0078D4FF;1;false",
		"dusk;off;#0078D4FF;1;false;Segoe UI Variable Text",
		"light;maybe;#0078D4FF;1;false;Segoe UI Variable Text",
		"light;on:#000000FF,#111111FF;#0078D4FF;1;false;Segoe UI Variable Text",
		"light;on:#000000FF,#111111FF,#222222FF,#333333FF,#444444FF,#555555FF;#0078D4FF;1;false;Segoe UI Variable Text",
		"light;off;#0078D4;1;false;Segoe UI Variable Text",
		"light;off;#ZZZZZZZZ;1;false;Segoe UI Variable Text",
		"light;off;#0078D4FF;0;false;Segoe UI Variable Text",
		"light;off;#0078D4FF;-1;false;Segoe UI Variable Text",
		"light;off;#0078D4FF;nan;false;Segoe UI Variable Text",
		"light;off;#0078D4FF;inf;false;Segoe UI Variable Text",
		"light;off;#0078D4FF;abc;false;Segoe UI Variable Text",
		"light;off;#0078D4FF;1;yes;Segoe UI Variable Text",
		"light;off;#0078D4FF;1;false;",
		"light;off;#0078D4FF;1;false;Bad%2",
		"light;off;#0078D4FF;1;false;Bad%00Font",
	]
	bad.all(|wire| SystemFacts.decode(wire).is_err())
}
