app [grants, main] { pf: platform "../../../platform/main.roc" }

import AppearanceStyle
import Themes
import pf.Dashboard
import pf.Engine exposing [Elem, Signal]
import pf.Grants
import pf.Ui

main : Engine.Program(_)
main = Engine.program_store(
	{ media: Dashboard.breakpoint_queries },
	|boot| store.with_initial(cells.breakpoint, Dashboard.initial_breakpoint(boot)),
	|boot| view(Dashboard.initial_breakpoint(boot)),
)

grants = Grants.use([Grants.image_codecs, Grants.direct3d])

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
	density : Str,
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
	density: "standard",
}

initial_breakpoint_value : Dashboard.Breakpoint
initial_breakpoint_value = Expanded

BoundsPreset : [UnboundedPreset, Min640x480Preset, CompactRangePreset]

initial_bounds_preset : BoundsPreset
initial_bounds_preset = UnboundedPreset

store = Engine.store(
	Personalisation,
	{
		choices: Engine.cell(initial),
		saved: Engine.cell(initial),
		breakpoint: Engine.cell(initial_breakpoint_value),
		bounds_preset: Engine.cell(initial_bounds_preset),
		status: Engine.cell(""),
		previews: Engine.cell(Bool.True),
		notifications: Engine.cell(Bool.True),
		volume: Engine.cell(60.I32),
		page: Engine.cell("recent"),
		recent: Engine.cell(Ui.Selection.Selected("report")),
		search: Engine.cell(""),
		details_open: Engine.cell(Bool.False),
		banner_visible: Engine.cell(Bool.True),
		passcode: Engine.cell(""),
		syncing: Engine.cell(Bool.False),
		contrast_range: Engine.cell(Ui.RangeValue.{ low: 20, high: 75 }),
		scope_checked: Engine.cell(Bool.True),
	}.Engine.Cells,
)

cells = store.cells()

design = AppearanceStyle.{}

## Resolve the page's choices into the window appearance.
appearance_for : Choices -> Ui.AppearanceProps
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
		density: density_for(choices.density),
	}
}

density_for : Str -> Ui.Density
density_for = |key| match key {
	"compact" => Compact
	"comfortable" => Comfortable
	_ => Standard
}

density_label : Str -> Str
density_label = |key| match key {
	"compact" => "Compact"
	"comfortable" => "Comfortable"
	_ => "Standard"
}

breakpoint_label : Dashboard.Breakpoint -> Str
breakpoint_label = |bp| match bp {
	Compact => "Compact (< 640 DIP)"
	Medium => "Medium (640-1007 DIP)"
	Expanded => "Expanded (1008-1439 DIP)"
	Wide => "Wide (>= 1440 DIP)"
}

min_bounds_for : BoundsPreset -> Ui.WindowBounds
min_bounds_for = |preset| match preset {
	UnboundedPreset => Unbounded
	Min640x480Preset => Constrained({ width: Dip(640), height: Dip(480) })
	CompactRangePreset => Constrained({ width: Dip(480), height: Dip(360) })
}

max_bounds_for : BoundsPreset -> Ui.WindowBounds
max_bounds_for = |preset| match preset {
	UnboundedPreset => Unbounded
	Min640x480Preset => Unbounded
	CompactRangePreset => Constrained({ width: Dip(800), height: Dip(600) })
}

bounds_preset_label : BoundsPreset -> Str
bounds_preset_label = |preset| match preset {
	UnboundedPreset => "Unbounded"
	Min640x480Preset => "Min 640×480"
	CompactRangePreset => "Compact 480×360..800×600"
}

bounds_preset_summary : BoundsPreset -> Str
bounds_preset_summary = |preset| match preset {
	UnboundedPreset => "Active bounds: Unbounded (free resize)"
	Min640x480Preset => "Active bounds: Min 640×480 DIP (max unconstrained)"
	CompactRangePreset => "Active bounds: 480×360 .. 800×600 DIP (re-clamps live)"
}

border_for : Choices -> [SystemBorder, AccentBorder, CustomBorder(Ui.Rgb), NoBorder]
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
hero_card : Ui.PanelProps
hero_card = {
	surface: ShaderSurface({
		shader: Ui.asset("glow"),
		parameters: [{ name: "hue", value: 0.58 }, { name: "strength", value: 1.6 }],
	}),
	border: Subtle,
	width: Fill,
	padding: 16,
	radius: 8,
}

## The window backdrop. The glow is a packaged pixel shader that bakes
## once per size, scheme or hue change; the others are Windows 11 materials.
backdrop_for : Choices -> Ui.Backdrop
backdrop_for = |choices| match choices.backdrop {
	"mica" => Mica
	"mica-alt" => MicaAlt
	"acrylic" => Acrylic
	"glow" =>
		ShaderBackdrop({
			shader: Ui.asset("glow"),
			parameters: [
				{ name: "hue", value: (((choices.hue % 360) + 360) % 360).to_f32() / 360.F32 },
				{ name: "strength", value: 1.F32 },
			],
		})
	_ => Solid
}

## A saturated accent at this hue in degrees. Value and saturation stay
## fixed, and the host keeps accent text readable on either scheme.
hue_accent : I32 -> Ui.Rgb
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

choice : Str, Str -> Ui.Choice
choice = |key, label| Ui.Choice.{ key, label }

view : Dashboard.Breakpoint -> Elem(Engine.StoreRoot(_))
view = |initial_bp| {
	choices = cells.choices.signal()
	breakpoint = cells.breakpoint.signal()
	bounds_preset = cells.bounds_preset.signal()
	density_sig = choices.map(|c| c.density)
	Ui.window(
		{
			appearance: choices.map(appearance_for),
			title: Engine.const(Title("Appearance")),
			min_size: bounds_preset.map(min_bounds_for),
			max_size: bounds_preset.map(max_bounds_for),
			status_bar: StatusBar(
				Dashboard.status_bar({
					text: choices.map(|c| "Theme: ${Themes.find(c.theme).label}"),
					trailing: [
						{ text: choices.map(|c| "Mode: ${mode_label(c.mode)}"), width: 120 },
						{ text: choices.map(|c| "Backdrop: ${backdrop_label(c.backdrop)}"), width: 148 },
					],
				}),
			),
		},
		Ui.scroll_view(
			{ axis: Vertical, height: Fill, width: Fill },
			Ui.vstack(
				design.page,
				[
					Dashboard.watch_breakpoint({
						initial: initial_bp,
						on_change: |bp| [cells.breakpoint.set(bp)],
					}),
					Ui.vstack(
						design.intro,
						[
							Ui.hstack(
								design.header_between,
								[
									Ui.hstack(
										design.header,
										[
											Ui.asset_image(Engine.const(Ui.asset("app-art")), { description: Decorative, width: design.art.width, height: design.art.height }),
											Ui.text_with("Personalisation", design.title),
										],
									),
									Ui.hstack(
										design.row,
										[
											Ui.badge(breakpoint.map(breakpoint_label), { tone: Engine.const(Accent) }),
											Ui.badge(density_sig.map(|d| "Density: ${density_label(d)}"), { tone: Engine.const(Secondary) }),
										],
									),
								],
							),
							Ui.text_with(
								{ bp: breakpoint, d: density_sig }.Engine.Signal.map(
									|s| "Choose a mode, theme, and density. Viewport: ${breakpoint_label(s.bp)} · Window density: ${density_label(s.d)}.",
								),
								design.subtitle,
							),
						],
					),
					Ui.hstack(design.columns, [controls(), preview()]),
					window_bounds_card(),
					density_comparison_card(),
					Ui.grid(
						design.surfaces,
						[
							Ui.panel(design.inset_sample, sample_surface("Inset surface", "Cards and grouped settings sit on the window surface.")),
							Ui.panel(design.tint_sample, sample_surface("Accent tint", "A tinted surface marks the current or featured item.")),
							Ui.panel(hero_card, sample_surface("Shader surface", "A hero card bakes its own pixel shader for its size.")),
						],
					),
				],
			),
		),
	)
}

## Update one choice from a control's new value.
set = |change| Engine.handle(|value| [cells.choices.update(|current| change(current, value))])

controls : () -> Elem(Engine.StoreRoot(_))
controls = || {
	choices = cells.choices.signal()
	card([
		Ui.text_with("Colours", design.section),
		group([
			Ui.radio_group(
				{
					label: "Mode",
					selected: choices.map(|current| current.mode),
					on_select: set(|current, mode| { ..current, mode }),
				},
				Ui.radios([choice("light", "Light"), choice("dark", "Dark"), choice("system", "Use Windows setting")]),
			),
		]),
		group([
			Ui.combo_box(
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
				Ui.options(Themes.all.map(|theme| choice(theme.key, theme.label))),
			),
			Ui.text_with(choices.map(|current| Themes.find(current.theme).summary), design.hint),
		]),
		group([
			Ui.combo_box(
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
				Ui.options([choice("solid", "Solid"), choice("mica", "Mica"), choice("mica-alt", "Mica Alt"), choice("acrylic", "Acrylic"), choice("glow", "Accent glow")]),
			),
			Ui.text_with("Text and the window ground show the backdrop; cards stay opaque.", design.hint),
		]),
		group([
			Ui.combo_box(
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
				Ui.options([choice("system", "System"), choice("accent", "Accent"), choice("custom", "Custom hue"), choice("none", "None")]),
			),
			Ui.combo_box(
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
				Ui.options([choice("system", "System"), choice("rounded", "Rounded"), choice("small", "Small rounded"), choice("square", "Square")]),
			),
			Ui.text_with("Window frame border and corner rounding apply on Windows 11.", design.hint),
		]),
		group([
			Ui.radio_group(
				{
					label: "Density",
					selected: choices.map(|current| current.density),
					on_select: set(|current, density| { ..current, density }),
				},
				Ui.radios([choice("compact", "Compact"), choice("standard", "Standard"), choice("comfortable", "Comfortable")]),
			),
			Ui.text_with("Scales Fluent 2 control heights, padding, and gaps with 0 extra Roc turns.", design.hint),
		]),
		group([
			setting(
				Ui.toggle_switch(
					"Accent title bar",
					{
						checked: choices.map(|current| current.accent_caption),
						on_change: set(|current, accent_caption| { ..current, accent_caption }),
					},
				),
				"Paint the title bar with the accent colour.",
			),
			setting(
				Ui.toggle_switch(
					"Custom palette",
					{
						checked: choices.map(|current| current.custom_palette),
						on_change: set(|current, custom_palette| { ..current, custom_palette }),
					},
				),
				"Off keeps the Windows colours with the theme's accent.",
			),
			setting(
				Ui.toggle_switch(
					"Custom accent",
					{
						checked: choices.map(|current| current.custom_accent),
						on_change: set(|current, custom_accent| { ..current, custom_accent }),
					},
				),
				"Pick an accent hue instead of the theme's.",
			),
			Ui.slider(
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

	Ui.panel(
		design.card,
		Ui.context_menu(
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
			Ui.vstack(
				design.card_content,
				[
					Ui.text_with("Preview", design.section),
					split(
						group([
							Ui.text_with("Aa", { style: Display, tone: AccentText }),
							Ui.text_with("Title text", { style: Title }),
							Ui.text_with("Subtitle text", { style: Subtitle }),
							Ui.text_with("Heading text", { style: Heading }),
							Ui.text_with("Body strong text for labels", { style: BodyStrong }),
							Ui.text_with("Body text sets the reading size for labels and paragraphs.", {}),
							Ui.text_with("Caption text for hints and metadata", { style: Caption }),
							Ui.text_with("Monospace 0123456789", { style: Monospace, numerals: Tabular }),
							Ui.hstack(
								design.tones,
								[
									Ui.text("Primary"),
									Ui.text_with("Secondary", { tone: SecondaryText }),
									Ui.text_with("Accent", { tone: AccentText }),
								],
							),
						]),
						group([
							Ui.checkbox("Show file previews", { checked: cells.previews.signal(), on_change: Engine.handle(|on| [cells.previews.set(on)]) }),
							Ui.toggle_switch("Notifications", { checked: cells.notifications.signal(), on_change: Engine.handle(|on| [cells.notifications.set(on)]) }),
							Ui.slider(volume, { label: "Volume", on_change: Engine.handle(|level| [cells.volume.set(level)]) }),
							Ui.progress_bar(volume.map(|level| Determinate({ completed: level.to_u64_wrap(), total: 100 })), { label: "Volume level", height: 4 }),
						]),
					),
					Ui.vstack(
						design.setting,
						[
							Ui.hstack(
								design.row,
								[
									Ui.button(
										"Save",
										{
											on_press: save_action(),
											enter_action: WindowDefault,
											emphasis: Accent,
											icon: Engine.const(IconGlyph(Save)),
											tooltip: Engine.const("Save current appearance preferences"),
										},
									),
									Ui.button(
										"Cancel",
										{
											on_press: cancel_action,
											emphasis: Subtle,
											tooltip: Engine.const("Revert unsaved appearance changes"),
										},
									),
									Ui.button(
										"Reset",
										{
											on_press: reset_action(),
											emphasis: Critical,
											icon: Engine.const(IconGlyph(Refresh)),
											tooltip: Engine.const("Reset to Fluent defaults"),
										},
									),
									Ui.button("Unavailable", { on_press: Engine.handle(|_| []), enabled: Engine.const(Bool.False) }),
								],
							),
							Ui.status_text(cells.status.signal(), { text: design.hint }),
						],
					),
					Ui.tabs(
						{
							label: "Sample pages",
							selected: cells.page.signal(),
							on_select: Engine.handle(|key| [cells.page.set(key)]),
						},
						[
							Ui.tab_with("recent", "Recent", { icon: Engine.const(IconGlyph(File)) }),
							Ui.tab_with("components", "Components", { icon: Engine.const(IconGlyph(Settings)), badge: Engine.const(Badge("New")) }),
							Ui.tab_with("about", "About", { icon: Engine.const(IconGlyph(Info)) }),
						],
						Engine.switch(
							cells.page.signal(),
							["recent", "components", "about"],
							|key| match key {
								"recent" => Ui.list_box(
									{
										label: "Recent files",
										selected: cells.recent.signal(),
										on_select: Engine.handle(|selection| [cells.recent.set(selection)]),
										visible_rows: 4,
									},
									Ui.options([choice("report", "Quarterly report.docx"), choice("budget", "Budget.xlsx"), choice("photo", "Harbour at dusk.jpg"), choice("notes", "Meeting notes.txt")]),
								)
								"components" => components_tab()
								_ => Ui.vstack(design.tab_page, [Ui.text_with("Tabs and lists take the window colours in both schemes.", design.hint)])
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
	Ui.vstack(
		design.tab_page,
		[
			Ui.search_box(
				cells.search.signal(),
				{
					label: "Filter controls",
					placeholder: "Filter badges, icons, range, progress, expander...",
					on_input: Engine.handle(|query| [cells.search.set(query)]),
				},
			),
			Engine.when(
				cells.search.signal().map(|query| !any_section_matches(query)),
				|| Ui.hstack(
					design.row,
					[
						Ui.text_with("No matching controls.", design.hint),
						Ui.link("Clear filter", { on_press: Engine.handle(|_| [cells.search.set("")]) }),
					],
				),
				|| Engine.text_s(Engine.const("")),
			),
			filter_section(
				banner_keywords,
				|| Engine.when(
					cells.banner_visible.signal(),
					|| Ui.info_bar({
						severity: Engine.const(Informational),
						title: Engine.const("Fluent 2 components"),
						message: Engine.const("Badges, banners, links, expanders, menus and vector glyphs adapt automatically to Light, Dark and High Contrast."),
						dismiss: Dismissible(Engine.handle(|_| [cells.banner_visible.set(Bool.False)])),
					}),
					|| Ui.link("Restore info bar", { on_press: Engine.handle(|_| [cells.banner_visible.set(Bool.True)]) }),
				),
			),
			filter_section(
				badges_keywords,
				|| Ui.wrap(
					design.wrap_row,
					[
						Ui.badge("Accent", { tone: Engine.const(Accent) }),
						Ui.badge("Positive", { tone: Engine.const(Positive) }),
						Ui.badge("Warning", { tone: Engine.const(Warning) }),
						Ui.badge("Critical", { tone: Engine.const(Critical) }),
						Ui.menu_button(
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
				|| Ui.vstack(
					design.setting,
					[
						Ui.text_with("Fluent vector icons", design.hint),
						Ui.hstack(
							design.icon_row,
							[
								Ui.icon({ glyph: Engine.const(Settings), size: 18, tone: Engine.const(Primary) }),
								Ui.icon({ glyph: Engine.const(Info), size: 18, tone: Engine.const(Secondary) }),
								Ui.icon({ glyph: Engine.const(Star), size: 18, tone: Engine.const(Accent) }),
								Ui.icon({ glyph: Engine.const(Check), size: 18, tone: Engine.const(Positive) }),
								Ui.icon({ glyph: Engine.const(Warning), size: 18, tone: Engine.const(Warning) }),
								Ui.icon({ glyph: Engine.const(Error), size: 18, tone: Engine.const(Critical) }),
							],
						),
					],
				),
			),
			filter_section(
				range_keywords,
				|| Ui.vstack(
					design.setting,
					[
						Ui.range_slider(
							cells.contrast_range.signal(),
							{
								label: Engine.const("Accent contrast range"),
								range: { min: 0, max: 100 },
								step: 5,
								bins: Engine.const([2, 5, 9, 14, 18, 22, 19, 15, 11, 8, 6, 4]),
								on_change: Engine.handle(|next| [cells.contrast_range.set(next)]),
							},
						),
						Ui.text_with(
							cells.contrast_range.signal().map(|r| "Selected window: ${r.low.to_str()}% to ${r.high.to_str()}%"),
							design.hint,
						),
					],
				),
			),
			filter_section(
				progress_keywords,
				|| Ui.hstack(
					design.row,
					[
						Ui.toggle_switch("Sync themes", { checked: cells.syncing.signal(), on_change: Engine.handle(|on| [cells.syncing.set(on)]) }),
						Ui.progress_ring(
							cells.syncing.signal().map(|on| if (on) Indeterminate else Determinate({ completed: 3, total: 4 })),
							{ label: "Theme sync" },
						),
					],
				),
			),
			filter_section(
				expander_keywords,
				|| Ui.vstack(
					design.setting,
					[
						Ui.divider({}),
						Ui.expander(
							{
								title: Engine.const("Security credentials"),
								subtitle: Engine.const("Masked password input with inline validation"),
								expanded: cells.details_open.signal(),
								on_toggle: Engine.handle(|open| [cells.details_open.set(open)]),
							},
							Ui.text_field(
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
card = |content| Ui.panel(design.card, Ui.vstack(design.card_content, content))

## Two equal columns inside a card. Each column is a borderless Inset panel,
## so it fills half the width and blends with the card.
split : Elem(ctx), Elem(ctx) -> Elem(ctx)
split = |start, end| Ui.hstack(design.split, [Ui.panel(design.half, start), Ui.panel(design.half, end)])

group : List(Elem(ctx)) -> Elem(ctx)
group = |content| Ui.vstack(design.group, content)

setting : Elem(ctx), Str -> Elem(ctx)
setting = |control, hint| Ui.vstack(design.setting, [control, Ui.text_with(Engine.const(hint), design.hint)])

sample_surface : Str, Str -> Elem(ctx)
sample_surface = |name, detail| Ui.vstack(design.setting, [Ui.text_with(Engine.const(name), design.section), Ui.text_with(Engine.const(detail), design.hint)])

window_bounds_card : () -> Elem(Engine.StoreRoot(_))
window_bounds_card = || {
	preset = cells.bounds_preset.signal()
	preset_button = |label, value, emphasis|
		Ui.button(
			Engine.const(label),
			{
				emphasis,
				on_press: Engine.handle(|_| [cells.bounds_preset.set(value), cells.status.set("Window size bounds: ${label}.")]),
			},
		)
	card([
		Ui.hstack(
			design.header_between,
			[
				Ui.text_with("Window Size Bounds", design.section),
				Ui.badge(preset.map(bounds_preset_label), { tone: Engine.const(Accent) }),
			],
		),
		Ui.text_with(
			"Switch reactive min_size and max_size constraints on this window to exercise WM_GETMINMAXINFO and live re-clamping.",
			design.hint,
		),
		Ui.text_with(preset.map(bounds_preset_summary), design.hint),
		Ui.wrap(
			design.wrap_row,
			[
				preset_button("Unbounded", UnboundedPreset, Subtle),
				preset_button("Min 640×480", Min640x480Preset, Standard),
				preset_button("Compact 480×360..800×600", CompactRangePreset, Accent),
			],
		),
	])
}

density_comparison_card : () -> Elem(Engine.StoreRoot(_))
density_comparison_card = || {
	scope_on = cells.scope_checked.signal()
	card([
		Ui.text_with("Subtree Density Scope Comparison", design.section),
		Ui.text_with(
			"Each column below pins a local Dashboard.density_scope override independent of the window-wide density.",
			design.hint,
		),
		Ui.grid(
			design.density_columns,
			[
				density_scope_tile(Compact, "Compact scope", "Dense 28 DIP controls for high-density data panes.", scope_on),
				density_scope_tile(Standard, "Standard scope", "Balanced 32 DIP WinUI 3 desktop defaults.", scope_on),
				density_scope_tile(Comfortable, "Comfortable scope", "Relaxed 40 DIP touch-friendly rhythm.", scope_on),
			],
		),
	])
}

density_scope_tile : Ui.Density, Str, Str, Signal(Engine.StoreRoot(_), Bool) -> Elem(Engine.StoreRoot(_))
density_scope_tile = |density, heading, caption, checked|
	Dashboard.density_scope(
		density,
		Ui.panel(
			design.density_sample,
			Ui.vstack(
				design.group,
				[
					Ui.text_with(Engine.const(heading), design.section),
					Ui.text_with(Engine.const(caption), design.hint),
					Ui.wrap(
						design.wrap_row,
						[
							Ui.button(
								Engine.const("${heading} button"),
								{
									emphasis: Accent,
									on_press: Engine.handle(|_| [cells.status.set("Activated ${heading} button.")]),
								},
							),
							Ui.checkbox(
								Engine.const("${heading} toggle"),
								{
									checked,
									on_change: Engine.handle(|v| [cells.scope_checked.set(v)]),
								},
							),
						],
					),
				],
			),
		),
	)

channels : Ui.Rgb -> List(U8)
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
expect appearance_for({ ..initial, density: "compact" }).density == Compact
expect appearance_for({ ..initial, density: "comfortable" }).density == Comfortable
expect breakpoint_label(Medium) == "Medium (640-1007 DIP)"

expect matches_filter("", icons_keywords)
expect matches_filter("  ICON ", icons_keywords)
expect !matches_filter("histogram", icons_keywords)
expect matches_filter("histogram", range_keywords)
expect !any_section_matches("nonexistent-widget")
expect saved_summary({ ..initial, mode: "dark", theme: "library", backdrop: "mica" }) == "Saved Library (Dark, Mica)."
expect match min_bounds_for(UnboundedPreset) {
	Unbounded => Bool.True
	_ => Bool.False
}
expect match min_bounds_for(Min640x480Preset) {
	Constrained({ width: Dip(640), height: Dip(480) }) => Bool.True
	_ => Bool.False
}
expect match max_bounds_for(CompactRangePreset) {
	Constrained({ width: Dip(800), height: Dip(600) }) => Bool.True
	_ => Bool.False
}
expect bounds_preset_label(CompactRangePreset) == "Compact 480×360..800×600"
