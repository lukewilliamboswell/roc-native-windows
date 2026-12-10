app [grants, main] { pf: platform "../../../platform/main.roc" }

import FluentStyle
import GalleryData
import pf.Canvas
import pf.Dashboard
import pf.Engine exposing [Elem, Signal]
import pf.Grants
import pf.Ui

main : Engine.Program(_)
main = Engine.program_store({}, |_| store, |_| view())

grants = Grants.use([Grants.direct3d, Grants.clipboard, Grants.files])

initial_appearance : GalleryData.AppearanceChoice
initial_appearance = {
	mode: "system",
	theme: "default",
	backdrop: "mica",
}

initial_date : Ui.DateSelection
initial_date = match Ui.CivilDate.from_parts({ year: 2026, month: 12, day: 9 }) {
	Ok(d) => Date(d)
	Err(_) => NoDate
}

initial_time : Ui.TimeSelection
initial_time = match Ui.CivilTime.from_parts({ hour: 14, minute: 30 }) {
	Ok(t) => Time(t)
	Err(_) => NoTime
}

initial_sort : Ui.ColumnSort
initial_sort = Unsorted

initial_metrics_table : Engine.Table(U64, GalleryData.MetricRow)
initial_metrics_table = GalleryData.initial_metrics.fold(
	Engine.Table.empty({}),
	|table, row| table.insert(row.id, row),
)

store = Engine.store(
	FluentGallery,
	{
		# Shell & appearance
		appearance: Engine.cell(initial_appearance),
		category: Engine.cell("tokens"),
		nav_search: Engine.cell(""),
		# Basic Input
		click_count: Engine.cell(0.U32),
		basic_note: Engine.cell("Press any button or link to test Fluent 2 state transitions."),
		feat_rounded: Engine.cell(Bool.True),
		feat_motion: Engine.cell(Bool.True),
		feat_focus: Engine.cell(Bool.False),
		toggle_backdrop: Engine.cell(Bool.True),
		toggle_compact: Engine.cell(Bool.False),
		density: Engine.cell("standard"),
		accent_role: Engine.cell("cta"),
		corner_radius: Engine.cell(8.I32),
		luminance_range: Engine.cell(Ui.RangeValue.{ low: 20, high: 80 }),
		# Text & Pickers
		display_name: Engine.cell("Fluent 2 Gallery"),
		passphrase: Engine.cell("fluent"),
		notes_draft: Engine.cell("Fluent 2 brings rounded geometry, layered Mica surfaces,\nand crisp Segoe Fluent Icons across every control."),
		quick_search: Engine.cell(""),
		quick_submitted: Engine.cell("Press Enter to run a command."),
		release_date: Engine.cell(initial_date),
		deploy_time: Engine.cell(initial_time),
		copy_feedback: Engine.cell(""),
		# Collections & Data
		pinned_preset: Engine.cell(Ui.Selection.Selected("default")),
		catalog_selected: Engine.cell(Ui.Selection.Selected("button")),
		catalog_sort: Engine.cell(initial_sort),
		tree_selected: Engine.cell(Ui.Selection.Selected("file-colors")),
		tree_expanded: Engine.cell(Set.from_list(["root-design", "dir-tokens", "dir-controls"])),
		metrics: Engine.table(initial_metrics_table),
		metrics_grid: Engine.cell(Ui.GridController.init({ target: "metrics-grid" })),
		# Layout & Navigation
		underline_tab: Engine.cell("overview"),
		segmented_tab: Engine.cell("desktop"),
		toolbar_status: Engine.cell("Ready — choose a toolbar action."),
		expander_open: Engine.cell(Bool.True),
		dropped_summary: Engine.cell("Drop any files here to test Explorer drag-and-drop routing."),
		# Status & Overlays
		info_banner_open: Engine.cell(Bool.True),
		overlay_status: Engine.cell("Inspect banners, menus, tooltips, or open the ContentDialog."),
		progress_value: Engine.cell(68.U64),
		progress_spinning: Engine.cell(Bool.True),
		dialog_open: Engine.cell(Bool.False),
		dialog_apply_accent: Engine.cell(Bool.True),
		dialog_preset_note: Engine.cell("Apply the active Fluent 2 palette across all open windows."),
		# Graphics & Surfaces
		canvas_view: Engine.cell(Canvas.viewport_rest),
		canvas_selected: Engine.cell(0.U32),
	}.Engine.Cells,
)

cells = store.cells()

design = FluentStyle.{}

choice : Str, Str -> Ui.Choice
choice = |key, label| Ui.Choice.{ key, label }

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	appearance = cells.appearance.signal()
	category = cells.category.signal()
	active_cat = category.map(GalleryData.find_category)
	status_category = active_cat.map(|c| "Category: ${c.label}")
	status_theme = appearance.map(|a| "Theme: ${GalleryData.find_theme(a.theme).label}")
	status_mode = appearance.map(|a| "Mode: ${GalleryData.mode_label(a.mode)}")
	status_backdrop = appearance.map(|a| "Backdrop: ${GalleryData.backdrop_label(a.backdrop)}")

	Ui.window(
		{
			appearance: appearance.map(GalleryData.appearance_for),
			title: Engine.const(Title("Fluent 2 Gallery")),
			startup: { size: Size({ width: 1120, height: 740 }) },
			status_bar: StatusBar(
				Dashboard.status_bar({
					text: status_category,
					trailing: [
						{ text: status_theme, width: 196 },
						{ text: status_mode, width: 112 },
						{ text: status_backdrop, width: 152 },
					],
				}),
			),
		},
		Ui.vstack(
			design.shell,
			[
				top_bar(),
				Ui.divider({}),
				Ui.split_pane(
					{
						orientation: Horizontal,
						initial_primary: 244,
						min_primary: 204,
						min_secondary: 520,
						height: Fill,
					},
					sidebar(),
					content_pane(),
				),
				content_dialog(),
			],
		),
	)
}

# --- Top Chrome & Sidebar ---

top_bar : () -> Elem(Engine.StoreRoot(_))
top_bar = || {
	appearance = cells.appearance.signal()
	Ui.panel(
		design.top_bar_panel,
		Ui.hstack(
			design.top_bar_row,
			[
				Ui.hstack(
					design.brand_row,
					[
						Ui.icon({ glyph: Engine.const(Home), size: 20, tone: Engine.const(Accent) }),
						Ui.text_with("Fluent 2 Gallery", design.brand_title),
						Ui.badge("WinUI 3 Reference", { tone: Engine.const(Accent) }),
					],
				),
				Ui.hstack(
					design.controls_row,
					[
						Ui.panel(
							design.picker_slot,
							Ui.combo_box(
								{
									label: "Mode",
									selected: appearance.map(|a| Selected(a.mode)),
									on_select: Engine.handle(
										|sel| match sel {
											Selected(mode) => [cells.appearance.update(|a| { ..a, mode })]
											NoSelection => []
										},
									),
								},
								Ui.options([
									choice("light", "Light"),
									choice("dark", "Dark"),
									choice("system", "System"),
								]),
							),
						),
						Ui.panel(
							design.theme_slot,
							Ui.combo_box(
								{
									label: "Theme",
									selected: appearance.map(|a| Selected(a.theme)),
									on_select: Engine.handle(
										|sel| match sel {
											Selected(theme) => [cells.appearance.update(|a| { ..a, theme })]
											NoSelection => []
										},
									),
								},
								Ui.options(GalleryData.themes.map(|t| choice(t.key, t.label))),
							),
						),
						Ui.panel(
							design.picker_slot,
							Ui.combo_box(
								{
									label: "Backdrop",
									selected: appearance.map(|a| Selected(a.backdrop)),
									on_select: Engine.handle(
										|sel| match sel {
											Selected(backdrop) => [cells.appearance.update(|a| { ..a, backdrop })]
											NoSelection => []
										},
									),
								},
								Ui.options([
									choice("mica", "Mica"),
									choice("mica-alt", "Mica Alt"),
									choice("acrylic", "Acrylic"),
									choice("solid", "Solid"),
									choice("glow", "Ambient Glow"),
								]),
							),
						),
					],
				),
			],
		),
	)
}

sidebar : () -> Elem(Engine.StoreRoot(_))
sidebar = || {
	query = cells.nav_search.signal()
	filtered = query.map(GalleryData.filter_categories)
	appearance = cells.appearance.signal()
	active_theme = appearance.map(|a| GalleryData.find_theme(a.theme))
	Ui.panel(
		design.sidebar_panel,
		Ui.vstack(
			design.sidebar_stack,
			[
				Ui.search_box(
					query,
					{
						label: "Search gallery",
						placeholder: "Find controls...",
						on_input: Engine.handle(|text| [cells.nav_search.set(text)]),
					},
				),
				Engine.when(
					filtered.map(|cats| !cats.is_empty()),
					|| Ui.list_box(
						{
							label: "Categories",
							selected: cells.category.signal().map(|k| Selected(k)),
							on_select: Engine.handle(
								|sel| match sel {
									Selected(key) => [cells.category.set(key)]
									NoSelection => []
								},
							),
							visible_rows: 7,
						},
						Ui.options_s(filtered.map(|cats| cats.map(|c| choice(c.key, c.label)))),
					),
					|| Ui.vstack(
						design.group,
						[
							Ui.text_with("No matching controls.", design.caption),
							Ui.link("Clear search", { on_press: Engine.handle(|_| [cells.nav_search.set("")]) }),
						],
					),
				),
				Ui.panel(
					design.sidebar_meta_card,
					Ui.vstack(
						design.tight,
						[
							Ui.hstack(
								design.row_between,
								[
									Ui.text_with(active_theme.map(|t| t.label), design.label_strong),
									Ui.badge(active_theme.map(|t| t.accent_hex), { tone: Engine.const(Accent) }),
								],
							),
							Ui.text_with(active_theme.map(|t| t.summary), design.caption),
						],
					),
				),
			],
		),
	)
}

content_pane : () -> Elem(Engine.StoreRoot(_))
content_pane = || {
	category = cells.category.signal()
	active_cat = category.map(GalleryData.find_category)
	Ui.scroll_view(
		design.content_scroll,
		Ui.vstack(
			design.content_page,
			[
				Ui.vstack(
					design.page_header,
					[
						Ui.hstack(
							design.page_title_row,
							[
								Ui.text_with(active_cat.map(|c| c.label), design.page_title),
								Ui.badge(active_cat.map(|c| c.badge), { tone: Engine.const(Secondary) }),
							],
						),
						Ui.text_with(active_cat.map(|c| c.subtitle), design.subtitle),
					],
				),
				Ui.divider({}),
				Engine.switch(
					category,
					["tokens", "basic-input", "text-pickers", "collections", "layout", "status-overlays", "graphics"],
					|key| match key {
						"basic-input" => basic_input_page()
						"text-pickers" => text_pickers_page()
						"collections" => collections_page()
						"layout" => layout_page()
						"status-overlays" => status_overlays_page()
						"graphics" => graphics_page()
						_ => tokens_page()
					},
				),
			],
		),
	)
}

card : Str, Str, List(Elem(ctx)) -> Elem(ctx)
card = |title, caption, body| Ui.panel(
	design.card,
	Ui.vstack(
		design.card_stack,
		[
			Ui.vstack(
				design.card_header,
				[
					Ui.text_with(Engine.const(title), design.section_title),
					Ui.text_with(Engine.const(caption), design.caption),
				],
			),
		].concat(body),
	),
)

# --- 1. Tokens & Themes ---

tokens_page : () -> Elem(Engine.StoreRoot(_))
tokens_page = || {
	appearance = cells.appearance.signal()
	active_theme = appearance.map(|a| GalleryData.find_theme(a.theme))
	Ui.vstack(
		design.card_stack,
		[
			Ui.grid(
				design.section_grid,
				[
					card(
						"Typography Ramp",
						"Segoe UI Variable roles with tabular numeral support.",
						[
							Ui.vstack(
								design.tight,
								[
									Ui.text_with("Aa Display", { style: Display, tone: AccentText }),
									Ui.text_with("Title — Page header", { style: Title }),
									Ui.text_with("Subtitle — Section lead", { style: Subtitle }),
									Ui.text_with("Heading — Card heading", { style: Heading }),
									Ui.text_with("Body Strong — Emphasized control label", { style: BodyStrong }),
									Ui.text_with("Body — Standard reading copy for descriptions.", {}),
									Ui.text_with("Caption — Helper text and compact metadata", { style: Caption, tone: SecondaryText }),
									Ui.text_with("Monospace Tabular · 0123456789 · 16.67 ms", design.mono),
								],
							),
						],
					),
					card(
						"Accent & Semantic Palette",
						"Live palette summary, text tones, pills, and Segoe Fluent vector glyphs.",
						[
							Ui.panel(
								design.accent_swatch,
								Ui.vstack(
									design.tight,
									[
										Ui.hstack(
											design.row_between,
											[
												Ui.text_with(active_theme.map(|t| t.label), design.label_strong),
												Ui.text_with(
													appearance.map(|a| "${GalleryData.mode_label(a.mode)} · ${GalleryData.backdrop_label(a.backdrop)}"),
													design.mono_caption,
												),
											],
										),
										Ui.text_with(active_theme.map(|t| "Accent ${t.accent_hex} — ${t.summary}"), design.caption),
									],
								),
							),
							Ui.wrap(
								design.wrap_wide,
								[
									Ui.text_with("Primary", { tone: PrimaryText }),
									Ui.text_with("Secondary", { tone: SecondaryText }),
									Ui.text_with("Accent", { tone: AccentText }),
									Ui.text_with("Positive", { tone: PositiveText }),
									Ui.text_with("Warning", { tone: WarningText }),
									Ui.text_with("Critical", { tone: CriticalText }),
								],
							),
							Ui.wrap(
								design.badge_wrap,
								[
									Ui.badge("Primary", { tone: Engine.const(Primary) }),
									Ui.badge("Secondary", { tone: Engine.const(Secondary) }),
									Ui.badge("Accent", { tone: Engine.const(Accent) }),
									Ui.badge("Positive", { tone: Engine.const(Positive) }),
									Ui.badge("Warning", { tone: Engine.const(Warning) }),
									Ui.badge("Critical", { tone: Engine.const(Critical) }),
								],
							),
							Ui.hstack(
								design.row,
								[
									Ui.icon({ glyph: Engine.const(Home), size: 18, tone: Engine.const(Primary) }),
									Ui.icon({ glyph: Engine.const(Settings), size: 18, tone: Engine.const(Secondary) }),
									Ui.icon({ glyph: Engine.const(Star), size: 18, tone: Engine.const(Accent) }),
									Ui.icon({ glyph: Engine.const(Check), size: 18, tone: Engine.const(Positive) }),
									Ui.icon({ glyph: Engine.const(Warning), size: 18, tone: Engine.const(Warning) }),
									Ui.icon({ glyph: Engine.const(Error), size: 18, tone: Engine.const(Critical) }),
									Ui.icon({ glyph: Engine.const(Info), size: 18, tone: Engine.const(Accent) }),
									Ui.icon({ glyph: Engine.const(Lock), size: 18, tone: Engine.const(Secondary) }),
								],
							),
						],
					),
				],
			),
			card(
				"Surface & Elevation Swatches",
				"Fluent 2 layering, border hairlines, and corner radii on the active backdrop.",
				[
					Ui.grid(
						design.swatch_grid,
						[
							surface_swatch(design.elevated_swatch, "Elevated · r=8", "Card layer with subtle stroke."),
							surface_swatch(design.inset_swatch, "Inset · r=8", "Recessed group well."),
							surface_swatch(design.flat_swatch, "Flat / Outline", "Transparent with outline."),
							surface_swatch(design.accent_swatch, "Accent Tint", "Tinted featured callout."),
						],
					),
				],
			),
		],
	)
}

surface_swatch : Ui.PanelProps, Str, Str -> Elem(ctx)
surface_swatch = |panel_props, title, detail| Ui.panel(
	panel_props,
	Ui.vstack(
		design.tight,
		[
			Ui.text_with(Engine.const(title), design.label_strong),
			Ui.text_with(Engine.const(detail), design.caption),
		],
	),
)

# --- 2. Basic Input ---

basic_input_page : () -> Elem(Engine.StoreRoot(_))
basic_input_page = || {
	click_count = cells.click_count.signal()
	feat_a = cells.feat_rounded.signal()
	feat_b = cells.feat_motion.signal()
	feat_c = cells.feat_focus.signal()
	agg_state = { a: feat_a, b: feat_b, c: feat_c }.Signal.map(|s| GalleryData.aggregate_state(s.a, s.b, s.c))
	radius = cells.corner_radius.signal()
	lum = cells.luminance_range.signal()

	Ui.grid(
		design.section_grid,
		[
			card(
				"Buttons & Hyperlinks",
				"Four Fluent 2 button emphases with icons, disabled state, and hyperlink.",
				[
					Ui.wrap(
						design.wrap_row,
						[
							Ui.button(
								"Standard",
								{
									on_press: Engine.handle(|_| [cells.click_count.update(|n| n + 1), cells.basic_note.set("Pressed Standard button.")]),
									tooltip: Engine.const("Default Fluent push button"),
								},
							),
							Ui.button(
								"Accent",
								{
									emphasis: Accent,
									icon: Engine.const(IconGlyph(Check)),
									on_press: Engine.handle(|_| [cells.click_count.update(|n| n + 1), cells.basic_note.set("Pressed Accent button.")]),
									tooltip: Engine.const("Primary call-to-action button"),
								},
							),
							Ui.button(
								"Subtle",
								{
									emphasis: Subtle,
									icon: Engine.const(IconGlyph(Edit)),
									on_press: Engine.handle(|_| [cells.click_count.update(|n| n + 1), cells.basic_note.set("Pressed Subtle button.")]),
									tooltip: Engine.const("Quiet borderless action"),
								},
							),
							Ui.button(
								"Critical",
								{
									emphasis: Critical,
									icon: Engine.const(IconGlyph(Delete)),
									on_press: Engine.handle(|_| [cells.click_count.update(|n| n + 1), cells.basic_note.set("Pressed Critical button.")]),
									tooltip: Engine.const("Destructive action button"),
								},
							),
							Ui.button(
								"Disabled",
								{
									enabled: Engine.const(Bool.False),
									on_press: Engine.handle(|_| []),
								},
							),
							Ui.link(
								"Reset counter",
								{
									on_press: Engine.handle(|_| [cells.click_count.set(0), cells.basic_note.set("Counter reset to 0.")]),
									tooltip: Engine.const("Reset button press count"),
								},
							),
						],
					),
					Ui.combo_box(
						{
							label: "Accent role",
							selected: cells.accent_role.signal().map(|k| Selected(k)),
							on_select: Engine.handle(
								|sel| match sel {
									Selected(key) => [cells.accent_role.set(key)]
									NoSelection => []
								},
							),
						},
						Ui.options([
							choice("cta", "Primary call to action"),
							choice("nav", "Navigation selection pill"),
							choice("focus", "Keyboard focus stroke"),
						]),
					),
					Ui.hstack(
						design.row_between,
						[
							Ui.status_text(
								{ note: cells.basic_note.signal(), clicks: click_count }.Signal.map(|s| "${s.note} (${s.clicks.to_str()} clicks)"),
								{ text: design.caption },
							),
							Ui.badge(click_count.map(|n| "Clicks: ${n.to_str()}"), { tone: Engine.const(Accent) }),
						],
					),
				],
			),
			card(
				"Sliders & Histogram Range",
				"Single slider and dual-handle range slider with distribution bins.",
				[
					Ui.vstack(
						design.tight,
						[
							Ui.slider(
								radius,
								{
									label: "Corner radius (DIP)",
									range: { min: 0, max: 16 },
									step: 1,
									on_change: Engine.handle(|v| [cells.corner_radius.set(v)]),
								},
							),
							Ui.text_with(radius.map(|v| "Radius: ${v.to_str()} DIP"), design.mono_caption),
						],
					),
					Ui.vstack(
						design.tight,
						[
							Ui.range_slider(
								lum,
								{
									label: Engine.const("Luminance window"),
									range: { min: 0, max: 100 },
									step: 5,
									bins: Engine.const([3, 6, 11, 18, 24, 21, 16, 12, 9, 6, 4, 2]),
									on_change: Engine.handle(|next| [cells.luminance_range.set(next)]),
								},
							),
							Ui.text_with(
								lum.map(|r| "Range: ${r.low.to_str()}% to ${r.high.to_str()}%"),
								design.mono_caption,
							),
						],
					),
				],
			),
			card(
				"Checkboxes & Aggregate",
				"Tri-state aggregate checkbox synced with three child options.",
				[
					Ui.vstack(
						design.group,
						[
							Ui.aggregate_checkbox(
								"Enable all Fluent effects",
								{
									state: agg_state,
									on_change: Engine.handle(
										|checked| [
											cells.feat_rounded.set(checked),
											cells.feat_motion.set(checked),
											cells.feat_focus.set(checked),
										],
									),
								},
							),
							Ui.divider({}),
							Ui.checkbox("Rounded 8 DIP corners", { checked: feat_a, on_change: Engine.handle(|v| [cells.feat_rounded.set(v)]) }),
							Ui.checkbox("Smooth ease-out motion", { checked: feat_b, on_change: Engine.handle(|v| [cells.feat_motion.set(v)]) }),
							Ui.checkbox("High-visibility focus ring", { checked: feat_c, on_change: Engine.handle(|v| [cells.feat_focus.set(v)]) }),
						],
					),
				],
			),
			card(
				"Toggles & RadioGroup",
				"Binary switches and mutually exclusive radio options.",
				[
					Ui.vstack(
						design.group,
						[
							Ui.hstack(
								design.row,
								[
									Ui.toggle_switch("Adaptive Mica", { checked: cells.toggle_backdrop.signal(), on_change: Engine.handle(|v| [cells.toggle_backdrop.set(v)]) }),
									Ui.toggle_switch("Compact rows", { checked: cells.toggle_compact.signal(), on_change: Engine.handle(|v| [cells.toggle_compact.set(v)]) }),
								],
							),
							Ui.radio_group(
								{
									label: "Control density",
									selected: cells.density.signal(),
									on_select: Engine.handle(|key| [cells.density.set(key)]),
								},
								Ui.radios([
									choice("comfortable", "Comfortable"),
									choice("standard", "Standard"),
									choice("compact", "Compact"),
								]),
							),
						],
					),
				],
			),
		],
	)
}

# --- 3. Text & Pickers ---

text_pickers_page : () -> Elem(Engine.StoreRoot(_))
text_pickers_page = || {
	passphrase = cells.passphrase.signal()
	appearance = cells.appearance.signal()
	release_date = cells.release_date.signal()
	deploy_time = cells.deploy_time.signal()
	token_summary = appearance.map(
		|a| {
			theme = GalleryData.find_theme(a.theme)
			"theme=${theme.key} accent=${theme.accent_hex} mode=${a.mode} backdrop=${a.backdrop}"
		},
	)
	schedule_summary = { date: release_date, time: deploy_time }.Signal.map(
		|{ date, time }| {
			d = match date {
				Date(v) => v.to_iso()
				NoDate => "No date"
			}
			t = match time {
				Time(v) => v.to_iso()
				NoTime => "No time"
			}
			"Scheduled: ${d} at ${t}"
		},
	)

	Ui.vstack(
		design.card_stack,
		[
			Ui.grid(
				design.section_grid,
				[
					card(
						"Text Fields & Validation",
						"Standard input, masked password with inline error feedback, and disabled field.",
						[
							Ui.vstack(
								design.field_stack,
								[
									Ui.text_field(
										cells.display_name.signal(),
										{
											label: "Display name",
											placeholder: "Enter gallery title...",
											on_input: Engine.handle(|v| [cells.display_name.set(v)]),
										},
									),
									Ui.text_field(
										passphrase,
										{
											label: "Passphrase",
											placeholder: "At least 8 characters",
											input_mode: Password,
											on_input: Engine.handle(|v| [cells.passphrase.set(v)]),
											feedback: passphrase.map(|text| if (!text.is_empty() and text.to_utf8().len() < 8) Invalid("Use at least 8 characters") else Clear),
										},
									),
									Ui.text_field(
										Engine.const("ws-fluent-2026"),
										{
											label: "Workspace ID (disabled)",
											enabled: Engine.const(Bool.False),
											on_input: Engine.handle(|_| []),
										},
									),
								],
							),
						],
					),
					card(
						"Multiline Area & SearchBox",
						"Editable wrapped text area and search field with Enter-to-submit and clear button.",
						[
							Ui.vstack(
								design.group,
								[
									Ui.text_area(
										cells.notes_draft.signal(),
										{
											label: "Release notes",
											rows: 3,
											mode: Editable(Engine.handle(|v| [cells.notes_draft.set(v)])),
										},
									),
									Ui.search_box(
										cells.quick_search.signal(),
										{
											label: "Quick command",
											placeholder: "Type a command and press Enter...",
											on_input: Engine.handle(|v| [cells.quick_search.set(v)]),
											on_submit: Handle(
												Engine.handle(
													|q| [
														cells.quick_submitted.set(
															if (q.trim().is_empty()) "Cleared command query." else "Submitted command: ${q.trim()}",
														),
													],
												),
											),
										},
									),
									Ui.status_text(cells.quick_submitted.signal(), { text: design.caption }),
								],
							),
						],
					),
				],
			),
			Ui.grid(
				design.section_grid,
				[
					card(
						"Date & Time Pickers",
						"ISO civil date and 24h/12h clock pickers with keyboard-navigable popups.",
						[
							Ui.vstack(
								design.group,
								[
									Ui.date_field(
										release_date,
										{
											label: "Release date",
											on_change: Engine.handle(|next| [cells.release_date.set(next)]),
										},
									),
									Ui.time_field(
										deploy_time,
										{
											label: "Deploy window",
											on_change: Engine.handle(|next| [cells.deploy_time.set(next)]),
										},
									),
									Ui.text_with(schedule_summary, design.mono_caption),
								],
							),
						],
					),
					card(
						"Clipboard Copy Button",
						"Native clipboard command with live confirmation status.",
						[
							Ui.vstack(
								design.group,
								[
									Ui.panel(
										design.inset_box,
										Ui.text_with(token_summary, design.mono),
									),
									Ui.hstack(
										design.row,
										[
											Ui.copy_button(
												"Copy token string",
												{
													text: token_summary,
													emphasis: Accent,
													icon: Engine.const(IconGlyph(Copy)),
													tooltip: Engine.const("Copy active theme tokens to the clipboard"),
													on_result: Engine.handle(
														|res| [
															cells.copy_feedback.set(
																match res {
																	Copied => "Copied token string to clipboard."
																	_ => "Clipboard unavailable."
																},
															),
														],
													),
												},
											),
											Ui.status_text(cells.copy_feedback.signal(), { text: design.caption }),
										],
									),
								],
							),
						],
					),
				],
			),
		],
	)
}

# --- 4. Collections & Data ---

collections_page : () -> Elem(Engine.StoreRoot(_))
collections_page = || {
	sort = cells.catalog_sort.signal()
	sorted_catalog = sort.map(|s| GalleryData.sort_catalog(GalleryData.catalog_rows, s))

	Ui.vstack(
		design.card_stack,
		[
			Ui.grid(
				design.section_grid,
				[
					card(
						"ListBox & TreeView",
						"Single-select preset list and hierarchical icon tree.",
						[
							Ui.grid(
								design.section_grid,
								[
									Ui.list_box(
										{
											label: "Pinned palettes",
											selected: cells.pinned_preset.signal(),
											on_select: Engine.handle(|sel| [cells.pinned_preset.set(sel)]),
											visible_rows: 4,
										},
										Ui.options([
											choice("default", "Windows 11 Default"),
											choice("iris", "Iris Indigo"),
											choice("forest", "Forest Green"),
											choice("amber", "Amber Warm"),
											choice("rose", "Rose Orchid"),
										]),
									),
									Ui.tree_view(
										{
											label: "Project explorer",
											selected: cells.tree_selected.signal(),
											on_select: Engine.handle(|sel| [cells.tree_selected.set(sel)]),
											on_expand: Engine.handle(
												|ev| [
													cells.tree_expanded.update(
														|open| match ev.expansion {
															Expanded => open.insert(ev.key)
															Collapsed => open.remove(ev.key)
														},
													),
												],
											),
											visible_rows: 4,
										},
										Ui.tree_nodes(Engine.const(GalleryData.project_tree), cells.tree_expanded.signal()),
									),
								],
							),
						],
					),
					card(
						"Sortable ListView",
						"Click any column header to sort; status cells render semantic Fluent pills.",
						[
							Ui.list_view(
								{
									label: "Control catalog",
									visible_rows: 4,
									density: Compact,
									columns: [
										{ key: "name", heading: "Control", width: Fill },
										{ key: "category", heading: "Group", width: Fixed(76) },
										{ key: "status", heading: "Status", width: Fixed(94) },
										{ key: "version", heading: "Ver", width: Fixed(48), align: End, numerals: Tabular },
									],
									selected: cells.catalog_selected.signal(),
									on_select: Engine.handle(|sel| [cells.catalog_selected.set(sel)]),
									on_column_press: Handle(Engine.handle(|col| [cells.catalog_sort.update(|cur| GalleryData.next_sort(cur, col))])),
									sort,
								},
								sorted_catalog.map(
									|entries| {
										var $rows = List.with_capacity(entries.len())
										for r in entries {
											$rows = $rows.append(
												Ui.list_row(
													{ key: r.key },
													[
														Ui.list_cell(r.name, {}),
														Ui.list_cell(r.category, { tone: Secondary }),
														Ui.list_cell(r.status, { tone: r.tone, presentation: Pill }),
														Ui.list_cell(r.version, { tone: Secondary }),
													],
												),
											)
										}
										$rows
									},
								),
							),
						],
					),
				],
			),
			card(
				"Editable DataGrid",
				"Press Enter or F2 on a Score cell (0–100) to edit inline; scores colorize with Heat1..Heat6 and Pill health.",
				[
					Ui.data_grid({
						label: "Component quality metrics",
						controller: cells.metrics_grid,
						source: TableSource({
							table: cells.metrics,
							query: Engine.const({}),
							plan: |_| Engine.sort_by({ keep: |_, _| Bool.True, sort: |key, _| key }),
							row_key: U64.to_str,
						}),
						visible_rows: 4,
						density: Compact,
						columns: [
							{
								key: "component",
								heading: "Component",
								width: Fill,
								cell: TextCell({ value: |_, row| row.signal().map(|m| m.component) }),
							},
							{
								key: "group",
								heading: "Category",
								width: Fixed(124),
								cell: TextCell({
									value: |_, row| row.signal().map(|m| m.group),
									tone: Tone(|_, _| Engine.const(Secondary)),
								}),
							},
							{
								key: "score",
								heading: "Score",
								width: Fixed(92),
								align: End,
								numerals: Tabular,
								cell: TextCell({
									value: |_, row| row.signal().map(|m| m.score.to_str()),
									presentation: Presentation(|_, row| row.signal().map(|m| GalleryData.heat_presentation(m.score))),
									feedback: Feedback(|_, row| row.signal().map(|m| m.feedback)),
								}),
								editor: TextEditor({
									on_commit: |_, row| row.set_value(|m, draft| GalleryData.apply_metric_edit(m, { draft: draft })),
								}),
							},
							{
								key: "coverage",
								heading: "Coverage",
								width: Fixed(96),
								align: End,
								numerals: Tabular,
								cell: TextCell({
									value: |_, row| row.signal().map(|m| m.coverage),
									tone: Tone(|_, _| Engine.const(Secondary)),
								}),
							},
							{
								key: "health",
								heading: "Health",
								width: Fixed(116),
								cell: TextCell({
									value: |_, row| row.signal().map(|m| GalleryData.health_label(m.score)),
									tone: Tone(|_, row| row.signal().map(|m| GalleryData.health_tone(m.score))),
									presentation: Presentation(|_, _| Engine.const(Pill)),
								}),
							},
						],
					}),
				],
			),
		],
	)
}

# --- 5. Layout & Navigation ---

layout_page : () -> Elem(Engine.StoreRoot(_))
layout_page = || {
	u_tab = cells.underline_tab.signal()
	s_tab = cells.segmented_tab.signal()

	Ui.vstack(
		design.card_stack,
		[
			Ui.grid(
				design.section_grid,
				[
					card(
						"Tabs — Underline & Segmented",
						"Underline and segmented Fluent tabs with icons and badges.",
						[
							Ui.tabs(
								{
									label: "Underline navigation",
									selected: u_tab,
									on_select: Engine.handle(|k| [cells.underline_tab.set(k)]),
									style: Underline,
									label_visibility: AccessibleOnly,
								},
								[
									Ui.tab_with("overview", "Overview", { icon: Engine.const(IconGlyph(Home)) }),
									Ui.tab_with("specs", "Specs", { icon: Engine.const(IconGlyph(File)), badge: Engine.const(Badge("4")) }),
									Ui.tab_with("tokens", "Tokens", { icon: Engine.const(IconGlyph(Settings)) }),
								],
								Engine.switch(
									u_tab,
									["overview", "specs", "tokens"],
									|key| Ui.panel(
										design.inset_box,
										Ui.text_with(
											Engine.const(
												match key {
													"specs" => "Underline tabs highlight the active section with a 3 DIP accent pill."
													"tokens" => "Every tab strip honors Light, Dark, and High Contrast tokens."
													_ => "Overview content inside an Underline Fluent tab strip."
												},
											),
											design.caption,
										),
									),
								),
							),
							Ui.tabs(
								{
									label: "Segmented view switcher",
									selected: s_tab,
									on_select: Engine.handle(|k| [cells.segmented_tab.set(k)]),
									style: Segmented,
									label_visibility: AccessibleOnly,
								},
								[
									Ui.tab_with("desktop", "Desktop", { icon: Engine.const(IconGlyph(Eye)) }),
									Ui.tab_with("compact", "Compact", { icon: Engine.const(IconGlyph(Filter)), badge: Engine.const(Badge("2x")) }),
								],
								Engine.switch(
									s_tab,
									["desktop", "compact"],
									|key| Ui.panel(
										design.inset_box,
										Ui.text_with(
											Engine.const(
												if key == "compact" {
													"Compact layout tightens stack gaps to 4/8 DIP."
												} else {
													"Desktop layout uses 16/20 DIP card spacing on the 4 DIP grid."
												},
											),
											design.caption,
										),
									),
								),
							),
						],
					),
					card(
						"Toolbar & Expander",
						"Command toolbar with separator and collapsible settings accordion.",
						[
							Ui.toolbar(
								{ label: "Document commands" },
								[
									Ui.toolbar_button("New", { key: "new", icon: Engine.const(IconGlyph(Add)), tooltip: Engine.const("Create a new token set"), on_press: Engine.handle(|_| [cells.toolbar_status.set("Toolbar: New token set created.")]) }),
									Ui.toolbar_button("Save", { key: "save", icon: Engine.const(IconGlyph(Save)), tooltip: Engine.const("Save layout changes"), on_press: Engine.handle(|_| [cells.toolbar_status.set("Toolbar: Saved layout changes.")]) }),
									Ui.toolbar_separator(),
									Ui.toolbar_button("Refresh", { key: "refresh", icon: Engine.const(IconGlyph(Refresh)), tooltip: Engine.const("Reload preview"), on_press: Engine.handle(|_| [cells.toolbar_status.set("Toolbar: Preview refreshed.")]) }),
								],
							),
							Ui.status_text(cells.toolbar_status.signal(), { text: design.caption }),
							Ui.divider({}),
							Ui.expander(
								{
									title: Engine.const("Layout spacing guidelines"),
									subtitle: Engine.const("4 / 8 / 12 / 16 / 24 DIP Fluent 2 scale"),
									expanded: cells.expander_open.signal(),
									on_toggle: Engine.handle(|open| [cells.expander_open.set(open)]),
								},
								Ui.vstack(
									design.tight,
									[
										Ui.text_with("Card corner radius: 8 DIP · Control corner radius: 4 DIP", design.mono_caption),
										Ui.text_with("Use Elevated panels over Mica ground and Inset panels for grouped wells.", design.caption),
									],
								),
							),
						],
					),
				],
			),
			Ui.grid(
				design.section_grid,
				[
					card(
						"Nested SplitPane & FileDropTarget",
						"Resizable two-pane container with a native Explorer drop zone.",
						[
							Ui.split_pane(
								{
									orientation: Horizontal,
									initial_primary: 148,
									min_primary: 100,
									min_secondary: 130,
									height: Fixed(52),
								},
								Ui.panel(
									design.split_pane_card,
									Ui.vstack(
										design.tight,
										[
											Ui.text_with("Primary pane", design.label_strong),
											Ui.text_with("Drag splitter", design.caption),
										],
									),
								),
								Ui.panel(
									design.split_pane_card,
									Ui.vstack(
										design.tight,
										[
											Ui.text_with("Secondary pane", design.label_strong),
											Ui.text_with("Fills remaining width", design.caption),
										],
									),
								),
							),
							Ui.file_drop_target(
								{
									label: "Drop design assets",
									label_visibility: AccessibleOnly,
									on_files: Engine.handle(
										|batch| [
											cells.dropped_summary.set(
												if batch.files.is_empty() {
													"No files dropped."
												} else {
													names = Str.join_with(batch.files.map(|f| f.name()), ", ")
													"Received ${batch.files.len().to_str()} file(s): ${names}"
												},
											),
										],
									),
								},
								Ui.hstack(
									design.drop_inner,
									[
										Ui.icon({ glyph: Engine.const(Upload), size: 16, tone: Engine.const(Accent) }),
										Ui.text_with(cells.dropped_summary.signal(), design.caption),
									],
								),
							),
						],
					),
					card(
						"AutoFill Grid & Wrap Flow",
						"Responsive equal-width tracks and wrapping capability chips.",
						[
							Ui.grid(
								design.autofill_grid,
								[
									metric_tile("4 DIP", "Base unit"),
									metric_tile("8 DIP", "Card radius"),
									metric_tile("60 FPS", "DComp frame"),
								],
							),
							Ui.divider({}),
							Ui.wrap(
								design.wrap_row,
								[
									Ui.badge("Mica Backdrop", { tone: Engine.const(Accent) }),
									Ui.badge("Rounded Frame", { tone: Engine.const(Primary) }),
									Ui.badge("Direct2D", { tone: Engine.const(Positive) }),
									Ui.badge("UI Automation", { tone: Engine.const(Secondary) }),
									Ui.badge("High Contrast", { tone: Engine.const(Warning) }),
									Ui.badge("Per-Monitor DPI", { tone: Engine.const(Accent) }),
								],
							),
						],
					),
				],
			),
		],
	)
}

metric_tile : Str, Str -> Elem(ctx)
metric_tile = |figure, label| Ui.panel(
	design.inset_box,
	Ui.vstack(
		design.tight,
		[
			Ui.text_with(Engine.const(figure), { style: Heading, tone: AccentText, numerals: Tabular }),
			Ui.text_with(Engine.const(label), design.caption),
		],
	),
)

# --- 6. Status & Overlays ---

status_overlays_page : () -> Elem(Engine.StoreRoot(_))
status_overlays_page = || {
	progress = cells.progress_value.signal()
	spinning = cells.progress_spinning.signal()

	Ui.vstack(
		design.card_stack,
		[
			card(
				"InfoBar Severities",
				"All four Fluent 2 notification severities with inline action and dismiss support.",
				[
					Ui.grid(
						design.section_grid,
						[
							Engine.when(
								cells.info_banner_open.signal(),
								|| Ui.info_bar({
									severity: Engine.const(Informational),
									title: Engine.const("Informational"),
									message: Engine.const("Tokens adapt to Light, Dark, and High Contrast."),
									action: Action({
										label: Engine.const("Tokens"),
										on_press: Engine.handle(|_| [cells.category.set("tokens")]),
									}),
									dismiss: Dismissible(Engine.handle(|_| [cells.info_banner_open.set(Bool.False)])),
								}),
								|| Ui.link("Restore informational banner", { on_press: Engine.handle(|_| [cells.info_banner_open.set(Bool.True)]) }),
							),
							Ui.info_bar({
								severity: Engine.const(Positive),
								title: Engine.const("Success"),
								message: Engine.const("All Fluent 2 Gallery specs passed cleanly."),
							}),
							Ui.info_bar({
								severity: Engine.const(Warning),
								title: Engine.const("Warning"),
								message: Engine.const("Remote sessions fall back from Mica to solid."),
							}),
							Ui.info_bar({
								severity: Engine.const(Critical),
								title: Engine.const("Critical"),
								message: Engine.const("Contrast fell below 4.5:1 on an override."),
							}),
						],
					),
				],
			),
			Ui.grid(
				design.section_grid,
				[
					card(
						"Badges & Progress Indicators",
						"All 6 semantic badge tones alongside determinate and indeterminate bars and rings.",
						[
							Ui.wrap(
								design.badge_wrap,
								[
									Ui.badge("Primary", { tone: Engine.const(Primary) }),
									Ui.badge("Secondary", { tone: Engine.const(Secondary) }),
									Ui.badge("Accent", { tone: Engine.const(Accent) }),
									Ui.badge("Positive", { tone: Engine.const(Positive) }),
									Ui.badge("Warning", { tone: Engine.const(Warning) }),
									Ui.badge("Critical", { tone: Engine.const(Critical) }),
								],
							),
							Ui.divider({}),
							Ui.vstack(
								design.tight,
								[
									Ui.text_with(progress.map(|p| "Determinate progress (${p.to_str()}%)"), design.caption),
									Ui.progress_bar(progress.map(|p| Determinate({ completed: p, total: 100 })), { label: "Determinate bar", height: 6 }),
								],
							),
							Ui.vstack(
								design.tight,
								[
									Ui.text_with("Indeterminate activity", design.caption),
									Ui.progress_bar(spinning.map(|on| if (on) Indeterminate else Determinate({ completed: 100, total: 100 })), { label: "Indeterminate bar", height: 6 }),
								],
							),
							Ui.hstack(
								design.ring_row,
								[
									Ui.hstack(
										design.ring_item,
										[
											Ui.progress_ring(progress.map(|p| Determinate({ completed: p, total: 100 })), { label: "Determinate ring", size: 28 }),
											Ui.text_with(progress.map(|p| "Determinate (${p.to_str()}%)"), design.caption),
										],
									),
									Ui.hstack(
										design.ring_item,
										[
											Ui.progress_ring(spinning.map(|on| if (on) Indeterminate else Determinate({ completed: 100, total: 100 })), { label: "Indeterminate ring", size: 28 }),
											Ui.text_with("Indeterminate", design.caption),
										],
									),
								],
							),
							Ui.toggle_switch("Animate", { checked: spinning, on_change: Engine.handle(|v| [cells.progress_spinning.set(v)]) }),
						],
					),
					card(
						"Menus, Tooltips & ContentDialog",
						"Dropdown menu button, right-click context menu, tooltips, and modal Fluent ContentDialog.",
						[
							Ui.wrap(
								design.wrap_row,
								[
									Ui.button(
										"Open ContentDialog",
										{
											emphasis: Accent,
											icon: Engine.const(IconGlyph(Info)),
											tooltip: Engine.const("Open an owned Fluent 2 ContentDialog"),
											on_press: Engine.handle(|_| [cells.dialog_open.set(Bool.True)]),
										},
									),
									Ui.menu_button(
										"Theme actions",
										{ tooltip: Engine.const("Open dropdown action menu") },
										[
											MenuAction({ key: "iris", label: Engine.const("Switch to Iris"), shortcut: "Ctrl+1", on_select: Engine.handle(|_| [cells.appearance.update(|a| { ..a, theme: "iris" }), cells.overlay_status.set("Menu: Applied Iris theme.")]) }),
											MenuAction({ key: "forest", label: Engine.const("Switch to Forest"), shortcut: "Ctrl+2", on_select: Engine.handle(|_| [cells.appearance.update(|a| { ..a, theme: "forest" }), cells.overlay_status.set("Menu: Applied Forest theme.")]) }),
											MenuSeparator,
											MenuAction({ key: "reset", label: Engine.const("Reset to Windows 11 Default"), on_select: Engine.handle(|_| [cells.appearance.set(initial_appearance), cells.overlay_status.set("Menu: Restored Windows 11 Default.")]) }),
										],
									),
								],
							),
							Ui.context_menu(
								[
									MenuAction({ key: "ctx-light", label: Engine.const("Light mode"), on_select: Engine.handle(|_| [cells.appearance.update(|a| { ..a, mode: "light" }), cells.overlay_status.set("Context menu: Light mode.")]) }),
									MenuAction({ key: "ctx-dark", label: Engine.const("Dark mode"), on_select: Engine.handle(|_| [cells.appearance.update(|a| { ..a, mode: "dark" }), cells.overlay_status.set("Context menu: Dark mode.")]) }),
									MenuSeparator,
									MenuAction({ key: "ctx-dialog", label: Engine.const("Open ContentDialog…"), on_select: Engine.handle(|_| [cells.dialog_open.set(Bool.True)]) }),
								],
								Ui.panel(
									design.inset_box,
									Ui.vstack(
										design.tight,
										[
											Ui.text_with("Context menu target", design.label_strong),
											Ui.text_with("Right-click or press Shift+F10 on this surface to open a Fluent context menu.", design.caption),
										],
									),
								),
							),
							Ui.status_text(cells.overlay_status.signal(), { text: design.caption }),
						],
					),
				],
			),
		],
	)
}

content_dialog : () -> Elem(Engine.StoreRoot(_))
content_dialog = || {
	appearance = cells.appearance.signal()
	theme_label = appearance.map(|a| GalleryData.find_theme(a.theme).label)
	Ui.dialog(
		{
			title: Engine.const("Apply Fluent 2 preset"),
			subtitle: theme_label.map(|name| "Confirm active ${name} surface, border, and accent tokens."),
			open: cells.dialog_open.signal(),
			on_close_request: Engine.handle(|_| [cells.dialog_open.set(Bool.False), cells.overlay_status.set("ContentDialog dismissed.")]),
			footer: Footer(
				Ui.hstack(
					design.row,
					[
						Ui.spacer(),
						Ui.button(
							"Apply preset",
							{
								emphasis: Accent,
								enter_action: WindowDefault,
								icon: Engine.const(IconGlyph(Check)),
								on_press: Engine.handle(|_| [cells.dialog_open.set(Bool.False), cells.overlay_status.set("Applied Fluent 2 preset from ContentDialog.")]),
							},
						),
						Ui.button(
							"Cancel",
							{
								emphasis: Standard,
								on_press: Engine.handle(|_| [cells.dialog_open.set(Bool.False), cells.overlay_status.set("ContentDialog cancelled.")]),
							},
						),
					],
				),
			),
		},
		Ui.vstack(
			design.group,
			[
				Ui.text_with(cells.dialog_preset_note.signal(), {}),
				Ui.checkbox(
					"Keep rounded 8 DIP card surfaces",
					{
						checked: cells.dialog_apply_accent.signal(),
						on_change: Engine.handle(|v| [cells.dialog_apply_accent.set(v)]),
					},
				),
			],
		),
	)
}

# --- 7. Graphics & Surfaces ---

commit_viewport : Try(Canvas.ViewportChange, Canvas.ViewportDecodeError), Canvas.Viewport -> Canvas.Viewport
commit_viewport = |change, current| match change {
	Ok(preview) => preview.viewport
	Err(_) => current
}

graphics_page : () -> Elem(Engine.StoreRoot(_))
graphics_page = || {
	viewport = cells.canvas_view.signal()
	selected_id = cells.canvas_selected.signal()
	appearance = cells.appearance.signal()
	is_dark = appearance.map(|a| a.mode == "dark")
	accent_rgb = appearance.map(
		|a| match GalleryData.find_theme(a.theme).accent {
			CustomAccent(c) => c
			SystemAccent => { red: 0, green: 120, blue: 212 }
		},
	)
	paper_color = is_dark.map(|dark| Color(if (dark) Canvas.rgb(29, 31, 36) else Canvas.rgb(252, 253, 255)))
	grid_color = is_dark.map(|dark| Color(if (dark) Canvas.rgba(255, 255, 255, 26) else Canvas.rgba(20, 30, 48, 22)))
	ink_color = is_dark.map(|dark| Color(if (dark) Canvas.rgb(240, 244, 250) else Canvas.rgb(27, 31, 38)))
	edge_color = is_dark.map(|dark| Color(if (dark) Canvas.rgba(180, 196, 220, 140) else Canvas.rgba(96, 112, 136, 150)))
	band_gradient = { dark: is_dark, c: accent_rgb }.Signal.map(
		|{ dark, c }| Gradient(
			Linear({
				angle_deg: 135.0,
				stops: [
					Canvas.color_stop(Canvas.rgba(c.red, c.green, c.blue, if (dark) 92 else 56), 0.0),
					Canvas.color_stop(Canvas.rgba(c.red, c.green, c.blue, if (dark) 42 else 24), 0.55),
					Canvas.color_stop(Canvas.rgba(c.red, c.green, c.blue, 8), 1.0),
				],
			}),
		),
	)
	bars_gradient = { dark: is_dark, c: accent_rgb }.Signal.map(
		|{ dark, c }| Gradient(
			Linear({
				angle_deg: 90.0,
				stops: [
					Canvas.color_stop(Canvas.rgba(c.red, c.green, c.blue, if (dark) 220 else 210), 0.0),
					Canvas.color_stop(Canvas.rgba(c.red, c.green, c.blue, if (dark) 64 else 48), 1.0),
				],
			}),
		),
	)
	accent_rgba = accent_rgb.map(|c| Color(Canvas.rgb(c.red, c.green, c.blue)))
	selected_node = selected_id.map(GalleryData.find_canvas_node)
	nodes = GalleryData.canvas_nodes

	on_mark = Engine.handle(
		|event| match event {
			Ok(mark) if mark.layer == "nodes" => match mark.kind {
				Click | Focus => [cells.canvas_selected.set(mark.id)]
				_ => []
			}
			_ => []
		},
	)

	Ui.vstack(
		design.card_stack,
		[
			card(
				"Retained Vector Canvas",
				"Drag to pan, Ctrl+wheel or pinch to zoom, click any pipeline node, or animate back with Reset view.",
				[
					Canvas.view(
						{
							description: Described({ label: Engine.const("Fluent 2 rendering pipeline"), details: Engine.const(Details("Four interactive architecture nodes over gradient elevation bars")) }),
							width: Fill,
							height: Fixed(300),
							world: Engine.const(Canvas.world_rect(0.0, 0.0, 780.0, 260.0)),
							fit: Fill,
							test_id: "fluent-canvas",
							interaction: Interactive({
								viewport,
								motion: Animate({ duration_ms: 250, ease: EaseOut }),
								on_viewport: Handle(Engine.handle(|change| [cells.canvas_view.update(|cur| commit_viewport(change, cur))])),
								zoom: Zoom({ min: 0.75, max: 6.0 }),
								pan: Pan(ClampToWorld),
								wheel: CtrlWheelZooms,
								inertia: Bool.False,
								on_mark: Handle(on_mark),
							}),
						},
						[
							{
								key: "paper",
								kind: Rects({ x: Engine.const([-10000.0]), y: Same(Engine.const(-10000.0)), w: Same(Engine.const(20000.0)), h: Same(Engine.const(20000.0)) }),
								fill: Same(paper_color),
							},
							{
								key: "hero-gradient",
								kind: Rects({ x: Engine.const([16.0]), y: Same(Engine.const(16.0)), w: Same(Engine.const(748.0)), h: Same(Engine.const(228.0)) }),
								fill_gradient: band_gradient,
							},
							{
								key: "grid-h",
								kind: Lines({
									x: Engine.const([24.0, 756.0, 24.0, 756.0, 24.0, 756.0]),
									y: Engine.const([70.0, 70.0, 140.0, 140.0, 210.0, 210.0]),
									runs: Engine.const([2, 2, 2]),
								}),
								stroke: Same(grid_color),
								stroke_width: Same(Engine.const(1.0)),
							},
							{
								key: "elevation-bars",
								kind: Rects({
									x: Engine.const([72.0, 257.0, 447.0, 632.0]),
									y: PerMark(Engine.const([162.0, 134.0, 174.0, 144.0])),
									w: Same(Engine.const(76.0)),
									h: PerMark(Engine.const([74.0, 102.0, 62.0, 92.0])),
								}),
								fill_gradient: bars_gradient,
							},
							{
								key: "edges",
								kind: Lines({
									x: Engine.const([110.0, 295.0, 485.0, 670.0]),
									y: Engine.const([120.0, 80.0, 140.0, 95.0]),
									runs: Engine.const([4]),
								}),
								stroke: Same(edge_color),
								stroke_width: Same(Engine.const(2.5)),
								join: Round,
								cap: Round,
							},
							{
								key: "selection-ring",
								kind: Symbols({
									symbol: Engine.const(InlineGeometry(Canvas.Geometry.unit_circle)),
									x: selected_node.map(|n| [n.x]),
									y: selected_node.map(|n| [n.y]),
									size: Same(Engine.const(42.0)),
								}),
								stroke: Same(accent_rgba),
								stroke_width: Same(Engine.const(3.0)),
							},
							{
								key: "nodes",
								kind: Symbols({
									symbol: Engine.const(InlineGeometry(Canvas.Geometry.unit_circle)),
									x: Engine.const(nodes.map(|n| n.x)),
									y: Engine.const(nodes.map(|n| n.y)),
									size: Same(Engine.const(28.0)),
								}),
								fill: Same(accent_rgba),
								stroke: Same(paper_color),
								stroke_width: Same(Engine.const(2.5)),
								pick: PickFill,
								a11y: Labelled({ name: "Pipeline stages", role_description: "stage", labels: Engine.const(nodes.map(|n| n.label)) }),
							},
							{
								key: "node-labels",
								kind: Labels({
									x: Engine.const(nodes.map(|n| n.x)),
									y: Engine.const(nodes.map(|n| n.y)),
									text: Engine.const(nodes.map(|n| n.label)),
									font_size: Same(Engine.const(12.0)),
									anchor: Bottom,
									offset_y: -20.0,
								}),
								fill: Same(ink_color),
							},
							{
								key: "hud-title",
								kind: Labels({
									x: Engine.const([26.0]),
									y: Engine.const([28.0]),
									text: Engine.const(["Direct2D Retained Scene · Linear Gradient + Interactive Viewport"]),
									font_size: Same(Engine.const(11.0)),
									anchor: Left,
								}),
								fill: Same(ink_color),
								space: ScreenSpace,
							},
						],
					),
					Ui.hstack(
						design.row_between,
						[
							Ui.vstack(
								design.tight,
								[
									Ui.status_text(
										selected_node.map(|n| "Selected: ${n.label} — ${n.role} (${n.value})"),
										{ text: design.label_strong },
									),
									Ui.text_with(
										viewport.map(|v| "Viewport: ${GalleryData.format_zoom(v.scale_x)} · Pan (${GalleryData.format_pan(v.tx)}, ${GalleryData.format_pan(v.ty)})"),
										design.mono_caption,
									),
								],
							),
							Ui.hstack(
								design.row,
								[
									Ui.button(
										"Zoom 1.5x",
										{
											emphasis: Standard,
											icon: Engine.const(IconGlyph(Search)),
											tooltip: Engine.const("Animate smoothly to 1.5x zoom"),
											on_press: Engine.handle(|_| [cells.canvas_view.set({ tx: -90.0, ty: -36.0, scale_x: 1.5, scale_y: 1.5 })]),
										},
									),
									Ui.button(
										"Reset view",
										{
											emphasis: Subtle,
											icon: Engine.const(IconGlyph(Refresh)),
											enabled: viewport.map(|v| v != Canvas.viewport_rest),
											tooltip: Engine.const("Animate smoothly back to the default viewport"),
											on_press: Engine.handle(|_| [cells.canvas_view.set(Canvas.viewport_rest)]),
										},
									),
								],
							),
						],
					),
				],
			),
		],
	)
}

# --- Main module expects ---

expect initial_appearance.backdrop == "mica"
expect initial_appearance.theme == "default"
expect initial_date != NoDate
expect initial_time != NoTime
expect initial_metrics_table.len() == 5
