import pf.Win

## The example themes as reusable presets. Each preset carries the accent,
## the light and dark tokens and the title bar its example uses, so another
## app can adopt one with `Themes.appearance(Themes.library)`.
Themes := [].{
	Theme : {
		key : Str,
		label : Str,
		summary : Str,
		accent : [SystemAccent, CustomAccent(Win.Ui.Rgb)],
		light : Win.Ui.Tokens,
		dark : Win.Ui.Tokens,
		caption : [SystemCaption, AccentCaption, CustomCaption(Win.Ui.Rgb)],
	}

	## Every preset in menu order. Fluent comes first as the Windows default.
	all : List(Theme)
	all = [Themes.fluent, Themes.library, Themes.planner, Themes.terminal, Themes.ledger, Themes.darkroom]

	## The preset with this key, or Fluent.
	find : Str -> Theme
	find = |key| Themes.all.find_first(|theme| theme.key == key) ?? Themes.fluent

	## The appearance an example uses with this preset. Its scheme follows Windows.
	appearance : Theme -> Win.Ui.AppearanceProps
	appearance = |theme| {
		accent: theme.accent,
		palette: CustomPalette({ light: theme.light, dark: theme.dark }),
		caption: theme.caption,
	}

	## Windows 11 colors: Mica-like grey ground, lighter cards and the system accent.
	fluent : Theme
	fluent = {
		key: "fluent",
		label: "Fluent",
		summary: "Windows 11 greys with your system accent.",
		accent: SystemAccent,
		light: { window: rgb(243, 243, 243), surface: rgb(251, 251, 251), text: rgb(27, 27, 27) },
		dark: { window: rgb(32, 32, 32), surface: rgb(43, 43, 43), text: rgb(255, 255, 255) },
		caption: SystemCaption,
	}

	## Reading List: warm paper, ink and oxblood.
	library : Theme
	library = {
		key: "library",
		label: "Library",
		summary: "Warm paper, ink and an oxblood accent, from Reading List.",
		accent: CustomAccent(rgb(122, 31, 43)),
		light: { window: rgb(251, 246, 236), surface: rgb(243, 234, 217), text: rgb(43, 33, 24) },
		dark: { window: rgb(34, 29, 25), surface: rgb(46, 39, 33), text: rgb(237, 227, 207) },
		caption: AccentCaption,
	}

	## Todos: cool blue-grey with indigo.
	planner : Theme
	planner = {
		key: "planner",
		label: "Planner",
		summary: "Cool blue-grey with an indigo accent, from Todos.",
		accent: CustomAccent(rgb(63, 81, 181)),
		light: { window: rgb(244, 246, 251), surface: rgb(232, 236, 245), text: rgb(30, 36, 51) },
		dark: { window: rgb(26, 29, 41), surface: rgb(36, 40, 56), text: rgb(227, 231, 242) },
		caption: AccentCaption,
	}

	## HTTP: a near-black developer tool with a cyan prompt.
	terminal : Theme
	terminal = {
		key: "terminal",
		label: "Terminal",
		summary: "Near-black panes and a cyan prompt, from HTTP.",
		accent: CustomAccent(rgb(38, 208, 224)),
		light: { window: rgb(243, 241, 234), surface: rgb(232, 229, 219), text: rgb(30, 35, 38) },
		dark: { window: rgb(12, 15, 18), surface: rgb(21, 26, 31), text: rgb(214, 226, 231) },
		caption: CustomCaption(rgb(12, 15, 18)),
	}

	## Workers: slate with amber.
	ledger : Theme
	ledger = {
		key: "ledger",
		label: "Ledger",
		summary: "Slate surfaces with an amber accent, from Workers.",
		accent: CustomAccent(rgb(214, 138, 18)),
		light: { window: rgb(243, 245, 248), surface: rgb(230, 234, 240), text: rgb(24, 32, 43) },
		dark: { window: rgb(19, 24, 31), surface: rgb(29, 36, 46), text: rgb(226, 232, 240) },
		caption: SystemCaption,
	}

	## Files: graphite with a safelight orange.
	darkroom : Theme
	darkroom = {
		key: "darkroom",
		label: "Darkroom",
		summary: "Graphite and a safelight orange, from Files.",
		accent: CustomAccent(rgb(230, 126, 44)),
		light: { window: rgb(242, 241, 239), surface: rgb(230, 228, 225), text: rgb(31, 30, 29) },
		dark: { window: rgb(24, 24, 26), surface: rgb(35, 35, 38), text: rgb(232, 229, 224) },
		caption: CustomCaption(rgb(24, 24, 26)),
	}
}

rgb : U8, U8, U8 -> Win.Ui.Rgb
rgb = |red, green, blue| { red, green, blue }

expect Themes.find("ledger").label == "Ledger"
expect Themes.find("missing").key == "fluent"
expect Themes.all.map(|theme| theme.key) == ["fluent", "library", "planner", "terminal", "ledger", "darkroom"]
