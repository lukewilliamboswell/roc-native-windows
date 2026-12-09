app [main, native] { pf: platform "../../../platform/main.roc" }

import AppearanceStyle
import Themes
import pf.Engine exposing [Elem, Signal]
import pf.Win

main : Engine.Program(_)
main = Engine.program_store({}, |_| store, |_| view())

native = Win.Features.use([Win.Features.image_codecs, Win.Features.direct3d])

## The choices on the page. One appearance signal is derived from them.
Choices : {
	mode : Str,
	theme : Str,
	accent_caption : Bool,
	custom_palette : Bool,
	custom_accent : Bool,
	hue : I32,
	backdrop : Str,
	border : Str,
	corners : Str,
}

initial : Choices
initial = {
	mode: "system",
	theme: "fluent",
	accent_caption: Bool.False,
	custom_palette: Bool.True,
	custom_accent: Bool.False,
	hue: 210,
	backdrop: "solid",
	border: "system",
	corners: "system",
}

store = Engine.store(
	Personalisation,
	{
		choices: Engine.cell(initial),
		saved: Engine.cell(initial),
		status: Engine.cell(""),
		previews: Engine.cell(Bool.True),
		notifications: Engine.cell(Bool.True),
		volume: Engine.cell(60.I32),
		page: Engine.cell("recent"),
		recent: Engine.cell(Win.Ui.Selection.Selected("report")),
		search: Engine.cell(""),
		details_open: Engine.cell(Bool.False),
		banner_visible: Engine.cell(Bool.True),
		passcode: Engine.cell(""),
		syncing: Engine.cell(Bool.False),
		contrast_range: Engine.cell(Win.Ui.RangeValue.{ low: 20, high: 75 }),
	}.Engine.Cells,
)

cells = store.cells()

design = AppearanceStyle.{}

## Resolve the page's choices into the window appearance.
appearance_for : Choices -> Win.Ui.AppearanceProps
appearance_for = |choices| {
	theme = Themes.find(choices.theme)
	{
		scheme: match choices.mode {
			"light" => Light
			"dark" => Dark
			_ => FollowSystem
		},
		accent: if (choices.custom_accent) CustomAccent(hue_accent(choices.hue)) else theme.accent,
		palette: if (choices.custom_palette) CustomPalette({ light: theme.light, dark: theme.dark }) else SystemPalette,
		caption: if (choices.accent_caption) AccentCaption else SystemCaption,
		border: border_for(choices),
		corners: corners_for(choices),
		backdrop: backdrop_for(choices),
	}
}

border_for : Choices -> [SystemBorder, AccentBorder, CustomBorder(Win.Ui.Rgb), NoBorder]
border_for = |choices| match choices.border {
	"accent" => AccentBorder
	"custom" => CustomBorder(hue_accent(choices.hue))
	"none" => NoBorder
	_ => SystemBorder
}

corners_for : Choices -> [SystemCorners, Rounded, SmallRounded, Square]
corners_for = |choices| match choices.corners {
	"rounded" => Rounded
	"small" => SmallRounded
	"square" => Square
	_ => SystemCorners
}

## A hero card with its own glow, baked once for the card's size and
## scheme, whatever the window backdrop.
hero_card : Win.Ui.PanelProps
hero_card = {
	surface: ShaderSurface({
		shader: Win.asset("glow"),
		parameters: [{ name: "hue", value: 0.58 }, { name: "strength", value: 1.6 }],
	}),
	border: Subtle,
	width: Fill,
	padding: 16,
	radius: 8,
}

## The window backdrop. The glow is a packaged pixel shader that bakes
## once per size, scheme or hue change; the others are Windows 11 materials.
backdrop_for : Choices -> Win.Ui.Backdrop
backdrop_for = |choices| match choices.backdrop {
	"mica" => Mica
	"mica-alt" => MicaAlt
	"acrylic" => Acrylic
	"glow" =>
		ShaderBackdrop({
			shader: Win.asset("glow"),
			parameters: [
				{ name: "hue", value: (((choices.hue % 360) + 360) % 360).to_f32() / 360.F32 },
				{ name: "strength", value: 1.F32 },
			],
		})
	_ => Solid
}

## A saturated accent at this hue in degrees. Value and saturation stay
## fixed, and the host keeps accent text readable on either scheme.
hue_accent : I32 -> Win.Ui.Rgb
hue_accent = |degrees| {
	hue = ((degrees % 360) + 360) % 360
	high = 200
	low = 56
	step = (high - low) * (hue % 60) // 60
	rise = low + step
	fall = high - step
	channels = match hue // 60 {
		0 => [high, rise, low]
		1 => [fall, high, low]
		2 => [low, high, rise]
		3 => [low, fall, high]
		4 => [rise, low, high]
		_ => [high, low, fall]
	}
	channel = |index| (channels.get(index) ?? low).to_u8_wrap()
	{ red: channel(0), green: channel(1), blue: channel(2) }
}

mode_label : Str -> Str
mode_label = |mode| match mode {
	"light" => "Light"
	"dark" => "Dark"
	_ => "System"
}

backdrop_label : Str -> Str
backdrop_label = |backdrop| match backdrop {
	"mica" => "Mica"
	"mica-alt" => "Mica Alt"
	"acrylic" => "Acrylic"
	"glow" => "Accent glow"
	_ => "Solid"
}

saved_summary : Choices -> Str
saved_summary = |choices| {
	theme = Themes.find(choices.theme).label
	"Saved ${theme} (${mode_label(choices.mode)}, ${backdrop_label(choices.backdrop)})."
}

ascii_lower : Str -> Str
ascii_lower = |value|
	Str.from_utf8_lossy(value.to_utf8().map(|byte| if (byte >= 'A' and byte <= 'Z') byte + 32 else byte))

matches_filter : Str, Str -> Bool
matches_filter = |query, keywords| {
	needle = ascii_lower(query.trim())
	needle.is_empty() or ascii_lower(keywords).contains(needle)
}

all_section_keywords : List(Str)
all_section_keywords = [
	banner_keywords,
	badges_keywords,
	icons_keywords,
	range_keywords,
	progress_keywords,
	expander_keywords,
]

banner_keywords = "banner info bar notification fluent dismiss alert"

badges_keywords = "badge pill accent positive warning critical menu actions dropdown"

icons_keywords = "icon glyph vector fluent segoe tone star check warning error info settings"

range_keywords = "range slider histogram bins distribution contrast dual"

progress_keywords = "progress ring sync themes toggle indeterminate determinate"

expander_keywords = "expander accordion security credentials password passcode validation field"

any_section_matches : Str -> Bool
any_section_matches = |query| all_section_keywords.any(|keywords| matches_filter(query, keywords))

choice : Str, Str -> Win.Ui.Choice
choice = |key, label| Win.Ui.Choice.{ key, label }

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	choices = cells.choices.signal()
	Win.Ui.window(
		{
			appearance: choices.map(appearance_for),
			title: Engine.const(Title("Appearance")),
			status_bar: StatusBar({
				text: choices.map(|c| "Theme: ${Themes.find(c.theme).label}"),
				trailing: [
					{ text: choices.map(|c| "Mode: ${mode_label(c.mode)}"), width: 120 },
					{ text: choices.map(|c| "Backdrop: ${backdrop_label(c.backdrop)}"), width: 148 },
				],
			}),
		},
		Win.Ui.vstack(
			design.page,
			[
				Win.Ui.vstack(
					design.intro,
					[
						Win.Ui.hstack(
							design.header,
							[
								Win.Ui.asset_image(Engine.const(Win.asset("app-art")), { description: Decorative, width: design.art.width, height: design.art.height }),
								Win.Ui.text_with("Personalisation", design.title),
							],
						),
						Win.Ui.text_with("Choose a mode and a theme. The whole window restyles as you go.", design.subtitle),
					],
				),
				Win.Ui.hstack(design.columns, [controls(), preview()]),
				Win.Ui.grid(
					design.surfaces,
					[
						Win.Ui.panel(design.inset_sample, sample_surface("Inset surface", "Cards and grouped settings sit on the window surface.")),
						Win.Ui.panel(design.tint_sample, sample_surface("Accent tint", "A tinted surface marks the current or featured item.")),
						Win.Ui.panel(hero_card, sample_surface("Shader surface", "A hero card bakes its own pixel shader for its size.")),
					],
				),
			],
		),
	)
}

## Update one choice from a control's new value.
set = |change| Engine.handle(|value| [cells.choices.update(|current| change(current, value))])

controls : () -> Elem(Engine.StoreRoot(_))
controls = || {
	choices = cells.choices.signal()
	card([
		Win.Ui.text_with("Colours", design.section),
		group([
			Win.Ui.radio_group(
				{
					label: "Mode",
					selected: choices.map(|current| current.mode),
					on_select: set(|current, mode| { ..current, mode }),
				},
				Win.Ui.radios([choice("light", "Light"), choice("dark", "Dark"), choice("system", "Use Windows setting")]),
			),
		]),
		group([
			Win.Ui.combo_box(
				{
					label: "Theme",
					selected: choices.map(|current| Selected(current.theme)),
					on_select: set(
						|current, selection| match selection {
							Selected(theme) => { ..current, theme }
							NoSelection => current
						},
					),
				},
				Win.Ui.options(Themes.all.map(|theme| choice(theme.key, theme.label))),
			),
			Win.Ui.text_with(choices.map(|current| Themes.find(current.theme).summary), design.hint),
		]),
		group([
			Win.Ui.combo_box(
				{
					label: "Backdrop",
					selected: choices.map(|current| Selected(current.backdrop)),
					on_select: set(
						|current, selection| match selection {
							Selected(backdrop) => { ..current, backdrop }
							NoSelection => current
						},
					),
				},
				Win.Ui.options([choice("solid", "Solid"), choice("mica", "Mica"), choice("mica-alt", "Mica Alt"), choice("acrylic", "Acrylic"), choice("glow", "Accent glow")]),
			),
			Win.Ui.text_with("Text and the window ground show the backdrop; cards stay opaque.", design.hint),
		]),
		group([
			Win.Ui.combo_box(
				{
					label: "Window border",
					selected: choices.map(|current| Selected(current.border)),
					on_select: set(
						|current, selection| match selection {
							Selected(border) => { ..current, border }
							NoSelection => current
						},
					),
				},
				Win.Ui.options([choice("system", "System"), choice("accent", "Accent"), choice("custom", "Custom hue"), choice("none", "None")]),
			),
			Win.Ui.combo_box(
				{
					label: "Window corners",
					selected: choices.map(|current| Selected(current.corners)),
					on_select: set(
						|current, selection| match selection {
							Selected(corners) => { ..current, corners }
							NoSelection => current
						},
					),
				},
				Win.Ui.options([choice("system", "System"), choice("rounded", "Rounded"), choice("small", "Small rounded"), choice("square", "Square")]),
			),
			Win.Ui.text_with("Window frame border and corner rounding apply on Windows 11.", design.hint),
		]),
		group([
			setting(
				Win.Ui.toggle_switch(
					"Accent title bar",
					{
						checked: choices.map(|current| current.accent_caption),
						on_change: set(|current, accent_caption| { ..current, accent_caption }),
					},
				),
				"Paint the title bar with the accent colour.",
			),
			setting(
				Win.Ui.toggle_switch(
					"Custom palette",
					{
						checked: choices.map(|current| current.custom_palette),
						on_change: set(|current, custom_palette| { ..current, custom_palette }),
					},
				),
				"Off keeps the Windows colours with the theme's accent.",
			),
			setting(
				Win.Ui.toggle_switch(
					"Custom accent",
					{
						checked: choices.map(|current| current.custom_accent),
						on_change: set(|current, custom_accent| { ..current, custom_accent }),
					},
				),
				"Pick an accent hue instead of the theme's.",
			),
			Win.Ui.slider(
				choices.map(|current| current.hue),
				{
					label: "Accent hue",
					range: { min: 0, max: 359 },
					step: 5,
					enabled: choices.map(|current| current.custom_accent),
					on_change: set(|current, hue| { ..current, hue }),
				},
			),
		]),
	])
}

preview : () -> Elem(Engine.StoreRoot(_))
preview = || {
	volume = cells.volume.signal()
	save_action = || Engine.handle_by(
		cells.choices.signal(),
		|current, _| [cells.saved.set(current), cells.status.set(saved_summary(current))],
	)
	cancel_action = Engine.handle_by(
		{ current: cells.choices.signal(), saved: cells.saved.signal() }.Engine.Signal,
		|{ current, saved }, _|
			if current == saved {
				[cells.status.set("No unsaved changes to revert.")]
			} else {
				[cells.choices.set(saved), cells.status.set("Reverted to saved ${Themes.find(saved.theme).label} settings.")]
			},
	)
	reset_action = || Engine.handle(|_| [cells.choices.set(initial), cells.status.set("Reset preview to Fluent defaults.")])

	Win.Ui.panel(
		design.card,
		Win.Ui.context_menu(
			[
				MenuAction({ key: "save", label: Engine.const("Save preferences"), shortcut: "Ctrl+S", on_select: save_action() }),
				MenuAction({
					key: "dark",
					label: Engine.const("Switch to Dark mode"),
					on_select: Engine.handle(|_| [cells.choices.update(|c| { ..c, mode: "dark" }), cells.status.set("Switched to Dark mode.")]),
				}),
				MenuAction({
					key: "light",
					label: Engine.const("Switch to Light mode"),
					on_select: Engine.handle(|_| [cells.choices.update(|c| { ..c, mode: "light" }), cells.status.set("Switched to Light mode.")]),
				}),
				MenuSeparator,
				MenuAction({ key: "reset", label: Engine.const("Reset to Fluent defaults"), shortcut: "Ctrl+R", on_select: reset_action() }),
			],
			Win.Ui.vstack(
				design.card_content,
				[
					Win.Ui.text_with("Preview", design.section),
					split(
						group([
							Win.Ui.text_with("Aa", { style: Display, tone: AccentText }),
							Win.Ui.text_with("Title text", { style: Title }),
							Win.Ui.text_with("Subtitle text", { style: Subtitle }),
							Win.Ui.text_with("Heading text", { style: Heading }),
							Win.Ui.text_with("Body strong text for labels", { style: BodyStrong }),
							Win.Ui.text_with("Body text sets the reading size for labels and paragraphs.", {}),
							Win.Ui.text_with("Caption text for hints and metadata", { style: Caption }),
							Win.Ui.text_with("Monospace 0123456789", { style: Monospace, numerals: Tabular }),
							Win.Ui.hstack(
								design.tones,
								[
									Win.Ui.text("Primary"),
									Win.Ui.text_with("Secondary", { tone: SecondaryText }),
									Win.Ui.text_with("Accent", { tone: AccentText }),
								],
							),
						]),
						group([
							Win.Ui.checkbox("Show file previews", { checked: cells.previews.signal(), on_change: Engine.handle(|on| [cells.previews.set(on)]) }),
							Win.Ui.toggle_switch("Notifications", { checked: cells.notifications.signal(), on_change: Engine.handle(|on| [cells.notifications.set(on)]) }),
							Win.Ui.slider(volume, { label: "Volume", on_change: Engine.handle(|level| [cells.volume.set(level)]) }),
							Win.Ui.progress_bar(volume.map(|level| Determinate({ completed: level.to_u64_wrap(), total: 100 })), { label: "Volume level", height: 4 }),
						]),
					),
					Win.Ui.vstack(
						design.setting,
						[
							Win.Ui.hstack(
								design.row,
								[
									Win.Ui.button(
										"Save",
										{
											on_press: save_action(),
											enter_action: WindowDefault,
											emphasis: Accent,
											icon: Engine.const(IconGlyph(Save)),
											tooltip: Engine.const("Save current appearance preferences"),
										},
									),
									Win.Ui.button(
										"Cancel",
										{
											on_press: cancel_action,
											emphasis: Subtle,
											tooltip: Engine.const("Revert unsaved appearance changes"),
										},
									),
									Win.Ui.button(
										"Reset",
										{
											on_press: reset_action(),
											emphasis: Critical,
											icon: Engine.const(IconGlyph(Refresh)),
											tooltip: Engine.const("Reset to Fluent defaults"),
										},
									),
									Win.Ui.button("Unavailable", { on_press: Engine.handle(|_| []), enabled: Engine.const(Bool.False) }),
								],
							),
							Win.Ui.status_text(cells.status.signal(), { text: design.hint }),
						],
					),
					Win.Ui.tabs(
						{
							label: "Sample pages",
							selected: cells.page.signal(),
							on_select: Engine.handle(|key| [cells.page.set(key)]),
						},
						[
							Win.Ui.tab_with("recent", "Recent", { icon: Engine.const(IconGlyph(File)) }),
							Win.Ui.tab_with("components", "Components", { icon: Engine.const(IconGlyph(Settings)), badge: Engine.const(Badge("New")) }),
							Win.Ui.tab_with("about", "About", { icon: Engine.const(IconGlyph(Info)) }),
						],
						Engine.switch(
							cells.page.signal(),
							["recent", "components", "about"],
							|key| match key {
								"recent" => Win.Ui.list_box(
									{
										label: "Recent files",
										selected: cells.recent.signal(),
										on_select: Engine.handle(|selection| [cells.recent.set(selection)]),
										visible_rows: 4,
									},
									Win.Ui.options([choice("report", "Quarterly report.docx"), choice("budget", "Budget.xlsx"), choice("photo", "Harbour at dusk.jpg"), choice("notes", "Meeting notes.txt")]),
								)
								"components" => components_tab()
								_ => Win.Ui.vstack(design.tab_page, [Win.Ui.text_with("Tabs and lists take the window colours in both schemes.", design.hint)])
							},
						),
					),
				],
			),
		),
	)
}

filter_section : Str, (() -> Elem(Engine.StoreRoot(_))) -> Elem(Engine.StoreRoot(_))
filter_section = |keywords, build|
	Engine.when(
		cells.search.signal().map(|query| matches_filter(query, keywords)),
		build,
		|| Engine.text_s(Engine.const("")),
	)

components_tab : () -> Elem(Engine.StoreRoot(_))
components_tab = || {
	Win.Ui.vstack(
		design.tab_page,
		[
			Win.Ui.search_box(
				cells.search.signal(),
				{
					label: "Filter controls",
					placeholder: "Filter badges, icons, range, progress, expander...",
					on_input: Engine.handle(|query| [cells.search.set(query)]),
				},
			),
			Engine.when(
				cells.search.signal().map(|query| !any_section_matches(query)),
				|| Win.Ui.hstack(
					design.row,
					[
						Win.Ui.text_with("No matching controls.", design.hint),
						Win.Ui.link("Clear filter", { on_press: Engine.handle(|_| [cells.search.set("")]) }),
					],
				),
				|| Engine.text_s(Engine.const("")),
			),
			filter_section(
				banner_keywords,
				|| Engine.when(
					cells.banner_visible.signal(),
					|| Win.Ui.info_bar({
						severity: Engine.const(Informational),
						title: Engine.const("Fluent 2 components"),
						message: Engine.const("Badges, banners, links, expanders, menus and vector glyphs adapt automatically to Light, Dark and High Contrast."),
						dismiss: Dismissible(Engine.handle(|_| [cells.banner_visible.set(Bool.False)])),
					}),
					|| Win.Ui.link("Restore info bar", { on_press: Engine.handle(|_| [cells.banner_visible.set(Bool.True)]) }),
				),
			),
			filter_section(
				badges_keywords,
				|| Win.Ui.wrap(
					design.wrap_row,
					[
						Win.Ui.badge("Accent", { tone: Engine.const(Accent) }),
						Win.Ui.badge("Positive", { tone: Engine.const(Positive) }),
						Win.Ui.badge("Warning", { tone: Engine.const(Warning) }),
						Win.Ui.badge("Critical", { tone: Engine.const(Critical) }),
						Win.Ui.menu_button(
							"Actions",
							{ tooltip: Engine.const("More theme actions") },
							[
								MenuAction({ key: "reset", label: Engine.const("Reset to Fluent"), shortcut: "Ctrl+R", on_select: Engine.handle(|_| [cells.choices.set(initial), cells.status.set("Reset preview to Fluent defaults.")]) }),
								MenuSeparator,
								MenuAction({ key: "dark", label: Engine.const("Switch to Dark"), on_select: Engine.handle(|_| [cells.choices.update(|c| { ..c, mode: "dark" }), cells.status.set("Switched to Dark mode.")]) }),
							],
						),
					],
				),
			),
			filter_section(
				icons_keywords,
				|| Win.Ui.vstack(
					design.setting,
					[
						Win.Ui.text_with("Fluent vector icons", design.hint),
						Win.Ui.hstack(
							design.icon_row,
							[
								Win.Ui.icon({ glyph: Engine.const(Settings), size: 18, tone: Engine.const(Primary) }),
								Win.Ui.icon({ glyph: Engine.const(Info), size: 18, tone: Engine.const(Secondary) }),
								Win.Ui.icon({ glyph: Engine.const(Star), size: 18, tone: Engine.const(Accent) }),
								Win.Ui.icon({ glyph: Engine.const(Check), size: 18, tone: Engine.const(Positive) }),
								Win.Ui.icon({ glyph: Engine.const(Warning), size: 18, tone: Engine.const(Warning) }),
								Win.Ui.icon({ glyph: Engine.const(Error), size: 18, tone: Engine.const(Critical) }),
							],
						),
					],
				),
			),
			filter_section(
				range_keywords,
				|| Win.Ui.vstack(
					design.setting,
					[
						Win.Ui.range_slider(
							cells.contrast_range.signal(),
							{
								label: Engine.const("Accent contrast range"),
								range: { min: 0, max: 100 },
								step: 5,
								bins: Engine.const([2, 5, 9, 14, 18, 22, 19, 15, 11, 8, 6, 4]),
								on_change: Engine.handle(|next| [cells.contrast_range.set(next)]),
							},
						),
						Win.Ui.text_with(
							cells.contrast_range.signal().map(|r| "Selected window: ${r.low.to_str()}% to ${r.high.to_str()}%"),
							design.hint,
						),
					],
				),
			),
			filter_section(
				progress_keywords,
				|| Win.Ui.hstack(
					design.row,
					[
						Win.Ui.toggle_switch("Sync themes", { checked: cells.syncing.signal(), on_change: Engine.handle(|on| [cells.syncing.set(on)]) }),
						Win.Ui.progress_ring(
							cells.syncing.signal().map(|on| if (on) Indeterminate else Determinate({ completed: 3, total: 4 })),
							{ label: "Theme sync" },
						),
					],
				),
			),
			filter_section(
				expander_keywords,
				|| Win.Ui.vstack(
					design.setting,
					[
						Win.Ui.divider({}),
						Win.Ui.expander(
							{
								title: Engine.const("Security credentials"),
								subtitle: Engine.const("Masked password input with inline validation"),
								expanded: cells.details_open.signal(),
								on_toggle: Engine.handle(|open| [cells.details_open.set(open)]),
							},
							Win.Ui.text_field(
								cells.passcode.signal(),
								{
									label: "Passcode",
									placeholder: "At least 6 characters",
									input_mode: Password,
									on_input: Engine.handle(|value| [cells.passcode.set(value)]),
									feedback: cells.passcode.signal().map(|text| if (!text.is_empty() and text.to_utf8().len() < 6) Invalid("Use at least 6 characters") else Clear),
								},
							),
						),
					],
				),
			),
		],
	)
}

card : List(Elem(ctx)) -> Elem(ctx)
card = |content| Win.Ui.panel(design.card, Win.Ui.vstack(design.card_content, content))

## Two equal columns inside a card. Each column is a borderless Inset panel,
## so it fills half the width and blends with the card.
split : Elem(ctx), Elem(ctx) -> Elem(ctx)
split = |start, end| Win.Ui.hstack(design.split, [Win.Ui.panel(design.half, start), Win.Ui.panel(design.half, end)])

group : List(Elem(ctx)) -> Elem(ctx)
group = |content| Win.Ui.vstack(design.group, content)

setting : Elem(ctx), Str -> Elem(ctx)
setting = |control, hint| Win.Ui.vstack(design.setting, [control, Win.Ui.text_with(Engine.const(hint), design.hint)])

sample_surface : Str, Str -> Elem(ctx)
sample_surface = |name, detail| Win.Ui.vstack(design.setting, [Win.Ui.text_with(Engine.const(name), design.section), Win.Ui.text_with(Engine.const(detail), design.hint)])

channels : Win.Ui.Rgb -> List(U8)
channels = |color| [color.red, color.green, color.blue]

expect {
	chosen = appearance_for(initial)
	scheme_ok = chosen.scheme == FollowSystem
	accent_ok = match chosen.accent {
		SystemAccent => Bool.True
		_ => Bool.False
	}
	palette_ok = match chosen.palette {
		CustomPalette(tokens) => channels(tokens.dark.window) == [32, 32, 32]
		SystemPalette => Bool.False
	}
	scheme_ok and accent_ok and palette_ok
}

expect {
	chosen = appearance_for({ ..initial, mode: "dark", theme: "ledger", custom_palette: Bool.False, accent_caption: Bool.True })
	accent_ok = match chosen.accent {
		CustomAccent(color) => channels(color) == [214, 138, 18]
		SystemAccent => Bool.False
	}
	palette_ok = match chosen.palette {
		SystemPalette => Bool.True
		_ => Bool.False
	}
	caption_ok = match chosen.caption {
		AccentCaption => Bool.True
		_ => Bool.False
	}
	chosen.scheme == Dark and accent_ok and palette_ok and caption_ok
}

expect match appearance_for({ ..initial, custom_accent: Bool.True, hue: 0 }).accent {
	CustomAccent(color) => channels(color) == [200, 56, 56]
	SystemAccent => Bool.False
}

expect channels(hue_accent(120)) == [56, 200, 56]
expect channels(hue_accent(-120)) == channels(hue_accent(240))

expect match backdrop_for({ ..initial, backdrop: "glow", hue: 90 }) {
	ShaderBackdrop(props) => props.parameters.map(|parameter| parameter.name) == ["hue", "strength"]
	_ => Bool.False
}

expect match backdrop_for(initial) {
	Solid => Bool.True
	_ => Bool.False
}

expect match border_for({ ..initial, border: "accent" }) {
	AccentBorder => Bool.True
	_ => Bool.False
}

expect match border_for({ ..initial, border: "custom", hue: 0 }) {
	CustomBorder(color) => channels(color) == [200, 56, 56]
	_ => Bool.False
}

expect match border_for({ ..initial, border: "none" }) {
	NoBorder => Bool.True
	_ => Bool.False
}

expect corners_for({ ..initial, corners: "rounded" }) == Rounded
expect corners_for({ ..initial, corners: "small" }) == SmallRounded
expect corners_for({ ..initial, corners: "square" }) == Square

expect matches_filter("", icons_keywords)
expect matches_filter("  ICON ", icons_keywords)
expect !matches_filter("histogram", icons_keywords)
expect matches_filter("histogram", range_keywords)
expect !any_section_matches("nonexistent-widget")
expect saved_summary({ ..initial, mode: "dark", theme: "library", backdrop: "mica" }) == "Saved Library (Dark, Mica)."
