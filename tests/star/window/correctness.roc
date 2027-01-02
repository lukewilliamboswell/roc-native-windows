app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.Look
import pf.UiWords
import star.Fuzz
import star.Star

target = Star.suite([
	Fuzz.target_with({
		name: "alert-buttons",
		generator: Fuzz.list(Fuzz.u8, 6),
		test: |bytes| if (buttons_ok(bytes)) Fuzz.keep else crash "Alert buttons did not enforce the button and cancel limits",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "empty", revision: "1", make: || [] }),
			Fuzz.example({ name: "all-roles", revision: "1", make: || [0, 1, 2] }),
			Fuzz.example({ name: "two-cancels", revision: "1", make: || [1, 1] }),
			Fuzz.example({ name: "four", revision: "1", make: || [0, 0, 0, 0] }),
		],
	}),
	Fuzz.target_with({
		name: "alert-words",
		generator: Fuzz.str,
		test: |word| if (words_ok(word)) Fuzz.keep else crash "An alert style or button role changed in transit",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "cancel", revision: "1", make: || "cancel" }),
			Fuzz.example({ name: "warning", revision: "1", make: || "warning" }),
			Fuzz.example({ name: "unknown", revision: "1", make: || "Warning" }),
		],
	}),
	Fuzz.target_with({
		name: "dock-progress",
		generator: { kind: Fuzz.u8, completed: Fuzz.u64, total: Fuzz.u64 }.Fuzz,
		test: |input| if (dock_progress_ok(input)) Fuzz.keep else crash "Dock progress did not round-trip with the required range",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "idle", revision: "1", make: || { kind: 0, completed: 0, total: 0 } }),
			Fuzz.example({ name: "indeterminate", revision: "1", make: || { kind: 1, completed: 0, total: 0 } }),
			Fuzz.example({ name: "zero-total", revision: "1", make: || { kind: 2, completed: 50, total: 0 } }),
			Fuzz.example({ name: "past-total", revision: "1", make: || { kind: 2, completed: 18446744073709551615, total: 1 } }),
			Fuzz.example({ name: "full-width", revision: "1", make: || { kind: 2, completed: 18446744073709551614, total: 18446744073709551615 } }),
		],
	}),
	Fuzz.target_with({
		name: "dock-badge",
		generator: Fuzz.str,
		test: |text| if (dock_badge_ok(text)) Fuzz.keep else crash "The Dock badge changed its label or collided with an absent badge",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "empty", revision: "1", make: || "" }),
			Fuzz.example({ name: "none", revision: "1", make: || "none" }),
			Fuzz.example({ name: "prefix", revision: "1", make: || "text:none" }),
			Fuzz.example({ name: "newlines", revision: "1", make: || "\na\r\n" }),
			Fuzz.example({ name: "nul", revision: "1", make: || "a\u(0000)b" }),
			Fuzz.example({ name: "long", revision: "1", make: || Str.repeat("🍵", 1024) }),
		],
	}),
	Fuzz.target_with({
		name: "window-appearance",
		generator: Fuzz.str,
		test: |word| if (appearance_ok(word)) Fuzz.keep else crash "A window appearance word changed or a codec accepted an unknown spelling",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "system", revision: "1", make: || "system" }),
			Fuzz.example({ name: "light", revision: "1", make: || "light" }),
			Fuzz.example({ name: "dark", revision: "1", make: || "dark" }),
			Fuzz.example({ name: "opaque", revision: "1", make: || "opaque" }),
			Fuzz.example({ name: "under-window-background", revision: "1", make: || "under-window-background" }),
			Fuzz.example({ name: "window-background", revision: "1", make: || "window-background" }),
			Fuzz.example({ name: "content-background", revision: "1", make: || "content-background" }),
			Fuzz.example({ name: "under-page-background", revision: "1", make: || "under-page-background" }),
			Fuzz.example({ name: "sidebar", revision: "1", make: || "sidebar" }),
			Fuzz.example({ name: "header-view", revision: "1", make: || "header-view" }),
			Fuzz.example({ name: "titlebar", revision: "1", make: || "titlebar" }),
			Fuzz.example({ name: "menu", revision: "1", make: || "menu" }),
			Fuzz.example({ name: "popover", revision: "1", make: || "popover" }),
			Fuzz.example({ name: "sheet", revision: "1", make: || "sheet" }),
			Fuzz.example({ name: "hud-window", revision: "1", make: || "hud-window" }),
			Fuzz.example({ name: "full-screen-ui", revision: "1", make: || "full-screen-ui" }),
			Fuzz.example({ name: "tool-tip", revision: "1", make: || "tool-tip" }),
			Fuzz.example({ name: "selection", revision: "1", make: || "selection" }),
			Fuzz.example({ name: "standard", revision: "1", make: || "standard" }),
			Fuzz.example({ name: "transparent", revision: "1", make: || "transparent" }),
			Fuzz.example({ name: "over-content", revision: "1", make: || "over-content" }),
			Fuzz.example({ name: "empty", revision: "1", make: || "" }),
			Fuzz.example({ name: "wrong-case", revision: "1", make: || "Dark" }),
			Fuzz.example({ name: "space", revision: "1", make: || "tool-tip " }),
		],
	}),
	Fuzz.target_with({
		name: "window-frame",
		generator: Fuzz.str,
		test: |name| if (frame_name_ok(name)) Fuzz.keep else crash "A window frame name changed or an invalid name was accepted",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "empty", revision: "1", make: || "" }),
			Fuzz.example({ name: "ordinary", revision: "1", make: || "main" }),
			Fuzz.example({ name: "nul", revision: "1", make: || "\u(0000)" }),
			Fuzz.example({ name: "embedded", revision: "1", make: || "main\u(0000)2" }),
			Fuzz.example({ name: "unicode", revision: "1", make: || " 🪟 Résumé " }),
			Fuzz.example({ name: "long", revision: "1", make: || Str.repeat("a", 65536) }),
		],
	}),
	Fuzz.target_with({
		name: "window-state",
		generator: Fuzz.str,
		test: |word| if (presentation_ok(word)) Fuzz.keep else crash "A window state changed or an unknown word was accepted",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "normal", revision: "1", make: || "normal" }),
			Fuzz.example({ name: "minimized", revision: "1", make: || "minimized" }),
			Fuzz.example({ name: "zoomed", revision: "1", make: || "zoomed" }),
			Fuzz.example({ name: "full-screen", revision: "1", make: || "full-screen" }),
			Fuzz.example({ name: "empty", revision: "1", make: || "" }),
			Fuzz.example({ name: "wrong-case", revision: "1", make: || "Normal" }),
			Fuzz.example({ name: "wrong-separator", revision: "1", make: || "full screen" }),
			Fuzz.example({ name: "trailing-space", revision: "1", make: || "zoomed " }),
		],
	}),
	Fuzz.target_with({
		name: "window-title",
		generator: Fuzz.map2(Fuzz.u8, Fuzz.str, |choice, text| if (choice == 0) AppTitle else Title(text)),
		test: |title| {
			word = Look.encode_window_title(title)
			if Look.decode_window_title(word) != Ok(title) or (title == Title("app") and word == "app") {
				crash "A window title changed in transit"
			}
			Fuzz.keep
		},
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "app-title", revision: "1", make: || AppTitle }),
			Fuzz.example({ name: "literal-app", revision: "1", make: || Title("app") }),
			Fuzz.example({ name: "empty", revision: "1", make: || Title("") }),
			Fuzz.example({ name: "separator", revision: "1", make: || Title(":") }),
			Fuzz.example({ name: "line-break", revision: "1", make: || Title("one\ntwo") }),
			Fuzz.example({ name: "leading-combining-mark", revision: "1", make: || Title("\u(0301)東京") }),
		],
	}),
	Fuzz.target_with({
		name: "window-bounds-and-startup",
		generator: Fuzz.map2(Fuzz.u64, Fuzz.u64, |a, b| (a, b)),
		test: |(a, b)| if (frame_ok(a, b)) Fuzz.keep else crash "A startup or bounds attribute changed in transit",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "zero-points", revision: "1", make: || (2 * 4294967296, 4294967296) }),
			Fuzz.example({ name: "unsigned-extremes", revision: "1", make: || (2 * 4294967296 + 4294967295, 4294967296 + 4294967295) }),
			Fuzz.example({ name: "signed-extremes", revision: "1", make: || (2 * 4294967296 + 2147483648, 4294967296 + 2147483647) }),
		],
	}),
	Fuzz.target_with({
		name: "malformed-window-attributes",
		generator: Fuzz.str,
		test: |noise| {
			word = "bad:${noise}"
			if Look.decode_window_title(word) == Err(MalformedWindowTitle(word))
				and Look.decode_window_bounds(word) == Err(MalformedWindowBounds(word))
				and Look.decode_window_startup_pos(word) == Err(MalformedWindowPos(word))
				and Look.decode_window_startup_size(word) == Err(MalformedWindowSize(word)) {
				Fuzz.keep
			} else {
				crash "A malformed window attribute was accepted"
			}
		},
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "prefix-only", revision: "1", make: || "" }),
			Fuzz.example({ name: "a-pair-of-numbers", revision: "1", make: || "640 480" }),
			Fuzz.example({ name: "separators-and-unicode", revision: "1", make: || ":\t:\n開く" }),
		],
	}),
])

## Check every mapping and compare the three independent parsers on arbitrary input.
appearance_ok : Str -> Bool
appearance_ok = |word| {
	scheme_words = ["system", "light", "dark"]
	scheme_values = [FollowSystem, Light, Dark]
	scheme = match word {
		"system" => Ok(FollowSystem)
		"light" => Ok(Light)
		"dark" => Ok(Dark)
		_ => Err(UnknownWindowScheme(word))
	}
	background_words = ["opaque", "under-window-background", "window-background", "content-background", "under-page-background", "sidebar", "header-view", "titlebar", "menu", "popover", "sheet", "hud-window", "full-screen-ui", "tool-tip", "selection", "solid:accent", "solid:adaptive:faf3e3:2a2118"]
	background_values = [Opaque, Material(UnderWindowBackground), Material(WindowBackground), Material(ContentBackground), Material(UnderPageBackground), Material(Sidebar), Material(HeaderView), Material(Titlebar), Material(Menu), Material(Popover), Material(Sheet), Material(HudWindow), Material(FullScreenUi), Material(ToolTip), Material(Selection), Solid(Accent), Solid(Adaptive({ light: 0xfaf3e3, dark: 0x2a2118 }))]
	background = match word {
		"opaque" => Ok(Opaque)
		"under-window-background" => Ok(Material(UnderWindowBackground))
		"window-background" => Ok(Material(WindowBackground))
		"content-background" => Ok(Material(ContentBackground))
		"under-page-background" => Ok(Material(UnderPageBackground))
		"sidebar" => Ok(Material(Sidebar))
		"header-view" => Ok(Material(HeaderView))
		"titlebar" => Ok(Material(Titlebar))
		"menu" => Ok(Material(Menu))
		"popover" => Ok(Material(Popover))
		"sheet" => Ok(Material(Sheet))
		"hud-window" => Ok(Material(HudWindow))
		"full-screen-ui" => Ok(Material(FullScreenUi))
		"tool-tip" => Ok(Material(ToolTip))
		"selection" => Ok(Material(Selection))
		"solid:accent" => Ok(Solid(Accent))
		"solid:adaptive:faf3e3:2a2118" => Ok(Solid(Adaptive({ light: 0xfaf3e3, dark: 0x2a2118 })))
		_ => Err(UnknownWindowBackground(word))
	}
	title_bar_words = ["standard", "transparent", "over-content"]
	title_bar_values = [Standard, Transparent, OverContent]
	title_bar = match word {
		"standard" => Ok(Standard)
		"transparent" => Ok(Transparent)
		"over-content" => Ok(OverContent)
		_ => Err(UnknownWindowTitleBar(word))
	}
	scheme_values.map(Look.encode_window_scheme) == scheme_words
		and scheme_values.all(|value| Look.decode_window_scheme(Look.encode_window_scheme(value)) == Ok(value))
		and Look.decode_window_scheme(word) == scheme
		and background_values.map(Look.encode_window_background) == background_words
		and background_values.all(|value| Look.decode_window_background(Look.encode_window_background(value)) == Ok(value))
		and Look.decode_window_background(word) == background
		and title_bar_values.map(Look.encode_window_title_bar) == title_bar_words
		and title_bar_values.all(|value| Look.decode_window_title_bar(Look.encode_window_title_bar(value)) == Ok(value))
		and Look.decode_window_title_bar(word) == title_bar
}

## A valid name survives byte for byte. Forget sends no name.
frame_name_ok : Str -> Bool
frame_name_ok = |name| {
	expected = if name.is_empty() {
		Err(EmptyFrameName)
	} else if name.to_utf8().contains(0) {
		Err(InvalidFrameNameCharacter)
	} else {
		Ok(Name(name))
	}
	Look.encode_frame_name(Forget) == Ok(Absent) and Look.encode_frame_name(Remember(name)) == expected
}

## A valid word has one state. Any other string comes back intact as an error.
presentation_ok : Str -> Bool
presentation_ok = |word| {
	decoded = Look.decode_window_state(word)
	expected = match word {
		"normal" => Ok(Normal)
		"minimized" => Ok(Minimized)
		"zoomed" => Ok(Zoomed)
		"full-screen" => Ok(FullScreen)
		_ => Err(UnknownWindowState(word))
	}
	decoded == expected and [Normal, Minimized, Zoomed, FullScreen].all(|state| Look.decode_window_state(Look.encode_window_state(state)) == Ok(state))
}

buttons_ok : List(U8) -> Bool
buttons_ok = |bytes| {
	buttons : List({ role : Look.AlertButtonRole, title : Str })
	buttons = bytes.map(
		|byte| {
			role = match byte % 3 {
				0 => Normal
				1 => Cancel
				_ => Destructive
			}
			{ title: byte.to_str(), role }
		},
	)
	cancels = bytes.keep_if(|byte| byte % 3 == 1).len()
	n = bytes.len()
	match Look.validate_alert_buttons(buttons) {
		Ok(valid) => n >= 1 and n <= 3 and cancels <= 1 and valid.len() == n
		Err(EmptyButtons) => n == 0
		Err(TooManyButtons(actual)) => actual == n and n > 3
		Err(MultipleCancelButtons) => n <= 3 and cancels > 1
	}
}

words_ok : Str -> Bool
words_ok = |word| {
	style = match word {
		"informational" => Ok(Informational)
		"warning" => Ok(Warning)
		"critical" => Ok(Critical)
		_ => Err(UnknownAlertStyle(word))
	}
	role = match word {
		"normal" => Ok(Normal)
		"cancel" => Ok(Cancel)
		"destructive" => Ok(Destructive)
		_ => Err(UnknownAlertRole(word))
	}
	UiWords.alert_style(word) == style and UiWords.alert_role(word) == role
		and [Informational, Warning, Critical].all(|s| UiWords.alert_style(UiWords.alert_style_word(s)) == Ok(s))
		and [Normal, Cancel, Destructive].all(|r| UiWords.alert_role(UiWords.alert_role_word(r)) == Ok(r))
}

## Every valid value is distinct from the busy and idle states after encoding.
dock_progress_ok : { kind : U8, completed : U64, total : U64 } -> Bool
dock_progress_ok = |{ kind, completed, total }| {
	input = match kind % 3 {
		0 => Idle
		1 => Indeterminate
		_ => Determinate({ completed, total })
	}
	expected = match input {
		Idle => Idle
		Indeterminate => Indeterminate
		Determinate(_) => {
			if total == 0 {
				Determinate({ completed: 0, total: 1 })
			} else {
				Determinate({ completed: if (completed > total) total else completed, total })
			}
		}
	}
	UiWords.parse_dock_progress_word(UiWords.dock_progress_word(input)) == Ok(expected)
}

## Check whether the cleaned badge is empty using its bytes.
dock_badge_ok : Str -> Bool
dock_badge_ok = |text| {
	bytes = text.to_utf8().drop_if(|byte| byte == 0)
	UiWords.dock_badge_word(NoBadge) == Absent and match UiWords.dock_badge_word(Badge(text)) {
		Absent => bytes.is_empty()
		Word(word) => !bytes.is_empty() and word.to_utf8() == "text:".to_utf8().concat(bytes)
	}
}

frame_ok : U64, U64 -> Bool
frame_ok = |a, b| {
	width = a.to_u32_wrap()
	height = b.to_u32_wrap()
	width_kind = a // 4294967296
	height_kind = b // 4294967296
	width_bound = if (width_kind % 2 == 1) Unconstrained else Points(width)
	height_bound = if (height_kind % 2 == 0) Unconstrained else Points(height)
	bounds = if (width_kind % 5 == 0) Unbounded else Constrained(UiWords.WindowBoundAxes.{ width: width_bound, height: height_bound })
	position = match width_kind % 3 {
		0 => SystemPosition
		1 => Centered
		_ => At({ x: width.to_i32_wrap(), y: height.to_i32_wrap() })
	}
	size = if (height_kind % 3 == 0) FitContent else Size({ width, height })
	Look.decode_window_bounds(Look.encode_window_bounds(bounds)) == Ok(bounds)
		and Look.decode_window_startup_pos(Look.encode_window_startup_pos(position)) == Ok(position)
		and Look.decode_window_startup_size(Look.encode_window_startup_size(size)) == Ok(size)
}
