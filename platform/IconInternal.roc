## Shared internal command icon, vector glyph, and button emphasis definitions
## used by UI controls and `Files` to avoid circular imports.
IconInternal := [].{

	## A Windows 11 Segoe Fluent Icons glyph (with automatic Segoe MDL2 Assets
	## fallback on Windows 10), or an explicit Unicode codepoint.
	Glyph := [
		Add,
		Back,
		Calendar,
		Check,
		ChevronDown,
		ChevronRight,
		ChevronUp,
		Close,
		Copy,
		Delete,
		Download,
		Edit,
		Error,
		Eye,
		File,
		Filter,
		Folder,
		Forward,
		Home,
		Info,
		Link,
		Lock,
		Mail,
		Menu,
		More,
		Refresh,
		Save,
		Search,
		Settings,
		Star,
		Upload,
		Warning,
		Codepoint(U32),
	]

	## An optional ICO asset or Segoe Fluent vector glyph beside a command's text.
	CommandIcon := [NoIcon, IconAsset(Str), IconGlyph(Glyph)]

	## Visual emphasis for push buttons.
	ButtonEmphasis : [Standard, Accent, Subtle, Critical]

	## Encode a semantic glyph as an uppercase hexadecimal Unicode codepoint.
	glyph_code_hex : Glyph -> Str
	glyph_code_hex = |glyph| match glyph {
		Add => "E710"
		Back => "E72B"
		Calendar => "E787"
		Check => "E73E"
		ChevronDown => "E70D"
		ChevronRight => "E76C"
		ChevronUp => "E70E"
		Close => "E711"
		Copy => "E8C8"
		Delete => "E74D"
		Download => "E896"
		Edit => "E70F"
		Error => "E783"
		Eye => "E890"
		File => "E8A5"
		Filter => "E71C"
		Folder => "E8B7"
		Forward => "E72A"
		Home => "E80F"
		Info => "E946"
		Link => "E71B"
		Lock => "E72E"
		Mail => "E715"
		Menu => "E700"
		More => "E712"
		Refresh => "E72C"
		Save => "E74E"
		Search => "E721"
		Settings => "E713"
		Star => "E734"
		Upload => "E898"
		Warning => "E7BA"
		Codepoint(code) => u32_hex(code)
	}

	## Encode a command icon for the host wire attribute.
	command_icon_wire : CommandIcon -> Str
	command_icon_wire = |icon| match icon {
		NoIcon => ""
		IconAsset(path) => path
		IconGlyph(glyph) => "glyph:${glyph_code_hex(glyph)}"
	}

	## Encode button emphasis for the host wire attribute.
	button_emphasis_wire : ButtonEmphasis -> Str
	button_emphasis_wire = |emphasis| match emphasis {
		Standard => "standard"
		Accent => "accent"
		Subtle => "subtle"
		Critical => "critical"
	}
}

hex_digit : U32 -> Str
hex_digit = |n| match n {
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

u32_hex : U32 -> Str
u32_hex = |value| {
	if value == 0 {
		return "0"
	}
	var $n = value
	var $digits = []
	while $n > 0 {
		$digits = $digits.append(hex_digit($n % 16))
		$n = $n.shr_zf_wrap(4)
	}
	var $out = ""
	var $idx = $digits.len()
	while $idx > 0 {
		$idx = $idx - 1
		digit = $digits.get($idx) ?? ""
		$out = "${$out}${digit}"
	}
	$out
}

## Uppercase hex encoding handles zero, single digits, BMP PUA glyphs, and multi-digit codepoints.
expect [u32_hex(0), u32_hex(10), u32_hex(0xE710), u32_hex(0x1F600)] == ["0", "A", "E710", "1F600"]
