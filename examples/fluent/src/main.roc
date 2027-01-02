app [grants, main] { pf: platform "../../../platform/main.roc" }

import FluentStyle
import GalleryData
import pf.Canvas
import pf.Charts
import pf.Dashboard
import pf.Effect
import pf.Files
import pf.FluentDataGrid
import pf.Format
import pf.Forms
import pf.Grants
import pf.Program
import pf.Signals as Engine exposing [Elem, Signal]
import pf.SignalsUi as Ui
import pf.Tray

main : Program.Program(_)
main = Engine.program_store(
	{ media: Dashboard.breakpoint_queries },
	|boot| store.with_initial(cells.breakpoint, Dashboard.initial_breakpoint(boot)),
	|boot| view(Dashboard.initial_breakpoint(boot)),
)

grants = Grants.use([Grants.direct3d, Grants.clipboard, Grants.files, Grants.tray])

initial_appearance : GalleryData.AppearanceChoice
initial_appearance = GalleryData.default_appearance

initial_bounds : GalleryData.BoundsPreset
initial_bounds = GalleryPreset

Preview : { appearance : GalleryData.AppearanceChoice, bounds : GalleryData.BoundsPreset }

initial_preview : Preview
initial_preview = { appearance: initial_appearance, bounds: initial_bounds }

initial_breakpoint_value : Dashboard.Breakpoint
initial_breakpoint_value = Expanded

initial_placement : Ui.WindowPlacement
initial_placement = {
	x: 0,
	y: 0,
	width: 1120,
	height: 740,
	mode: Normal,
	dpi: 96,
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

initial_announcement : Ui.AnnouncementEvent
initial_announcement = {
	seq: 0,
	text: "",
	politeness: Polite,
	kind: Other,
	activity: "fluent.gallery",
}

initial_toasts : Dashboard.ToastQueue
initial_toasts = Dashboard.ToastQueue.empty({ max_visible: 3, max_queued: 6 })

initial_number_qty : Forms.NumberSelection
initial_number_qty = Number(IntVal(24))

initial_number_price : Forms.NumberSelection
initial_number_price = Number(DecVal(Forms.Decimal.{ unscaled: 14950, scale: 2 }))

initial_range_f64 : Forms.RangeF64
initial_range_f64 = Forms.RangeF64.{ low: 20.0, high: 80.0 }

initial_range_parsed : Forms.DateRange
initial_range_parsed = match Forms.parse_date_range("2026-12-01..2026-12-15") {
	Ok(r) => r
	Err(_) => crash "invalid static date range"
}

initial_date_range : Forms.DateRangeSelection
initial_date_range = Range(initial_range_parsed)

initial_tags : List(Forms.TagItem(Str))
initial_tags = [
	{ key: "fluent2", label: "Fluent 2" },
	{ key: "uia", label: "UI Automation" },
]

initial_wizard_undo : Forms.UndoStack(Str)
initial_wizard_undo = Forms.UndoStack.init("Fluent Studio")

initial_chips : List({ key : Str, label : Str, selected : Bool })
initial_chips = [
	{ key: "mica", label: "Mica", selected: Bool.True },
	{ key: "rounded", label: "Rounded", selected: Bool.True },
	{ key: "high-contrast", label: "High Contrast", selected: Bool.False },
]

store = Engine.store(
	FluentGallery,
	{
		# Shell, breakpoints, placement, tray, overlays & accessibility
		appearance: Engine.cell(initial_appearance),
		prev_theme: Engine.cell("default"),
		bounds: Engine.cell(initial_bounds),
		show_settings: Engine.cell(Bool.False),
		saved_preview: Engine.cell(initial_preview),
		appearance_status: Engine.cell("Save a snapshot for this session."),
		previews: Engine.cell(Bool.True),
		notifications: Engine.cell(Bool.True),
		volume: Engine.cell(60.I32),
		sample_page: Engine.cell("recent"),
		recent: Engine.cell(Selected("report")),
		syncing: Engine.cell(Bool.False),
		sample_banner: Engine.cell(Bool.True),
		contrast_range: Engine.cell(Ui.RangeValue.{ low: 20, high: 75 }),
		breakpoint: Engine.cell(initial_breakpoint_value),
		placement: Engine.cell(initial_placement),
		category: Engine.cell("tokens"),
		nav_search: Engine.cell(""),
		palette_open: Engine.cell(Bool.False),
		inspector_open: Engine.cell(Bool.False),
		tray_menu_open: Engine.cell(Bool.False),
		tray_status: Engine.cell("Tray icon ready"),
		quit_requested: Engine.cell(Bool.False),
		toasts: Engine.cell(initial_toasts),
		announcement: Engine.cell(initial_announcement),
		# Tokens page custom Advanced control
		adv_flyout_open: Engine.cell(Bool.False),
		adv_swatch_clicks: Engine.cell(0.U32),
		# Basic Input & Forms Wizard
		click_count: Engine.cell(0.U32),
		basic_note: Engine.cell("Press any button or link to test Fluent 2 state transitions."),
		feat_rounded: Engine.cell(Bool.True),
		feat_motion: Engine.cell(Bool.True),
		feat_focus: Engine.cell(Bool.False),
		toggle_backdrop: Engine.cell(Bool.True),
		toggle_compact: Engine.cell(Bool.False),
		accent_role: Engine.cell("cta"),
		corner_radius: Engine.cell(8.I32),
		luminance_range: Engine.cell(Ui.RangeValue.{ low: 20, high: 80 }),
		forms_qty: Engine.cell(initial_number_qty),
		forms_price: Engine.cell(initial_number_price),
		forms_price_range: Engine.cell(initial_range_f64),
		forms_range_committed: Engine.cell("20.0 - 80.0"),
		wizard_step: Engine.cell(0.U64),
		wizard_project: Engine.cell("Fluent Studio"),
		wizard_email: Engine.cell("design@fluent.example"),
		wizard_budget: Engine.cell(Number(IntVal(5000))),
		wizard_undo: Engine.cell(initial_wizard_undo),
		wizard_status: Engine.cell("Complete the 3 steps to provision a workspace."),
		# Text & Pickers + Forms suite
		display_name: Engine.cell("Fluent 2 Gallery"),
		passphrase: Engine.cell("fluent"),
		notes_draft: Engine.cell("Fluent 2 brings rounded geometry, layered Mica surfaces,\nand Segoe Fluent Icons across every control."),
		quick_search: Engine.cell(""),
		quick_submitted: Engine.cell("Press Enter to run a command."),
		release_date: Engine.cell(initial_date),
		deploy_time: Engine.cell(initial_time),
		copy_feedback: Engine.cell(""),
		forms_owner_email: Engine.cell("ada@fluent.example"),
		forms_phone: Engine.cell("5552345678"),
		forms_sku: Engine.cell("FL2040"),
		forms_suggest: Engine.cell(""),
		forms_suggest_chosen: Engine.cell("Type to filter controls..."),
		forms_region: Engine.cell(Selected("us-west")),
		forms_tags: Engine.cell(initial_tags),
		forms_date_range: Engine.cell(initial_date_range),
		# Collections & Data
		pinned_preset: Engine.cell(Selected("default")),
		catalog_selected: Engine.cell(Selected("button")),
		catalog_sort: Engine.cell(initial_sort),
		tree_selected: Engine.cell(Selected("file-colors")),
		tree_expanded: Engine.cell(Set.from_list(["root-design", "dir-tokens", "dir-controls"])),
		tree_grid_selected: Engine.cell(Selected("tg-viz")),
		tree_grid_expanded: Engine.cell(Set.from_list(["tg-root", "tg-tokens", "tg-controls"])),
		metrics: Engine.table(initial_metrics_table),
		metrics_grid: Engine.cell(
			FluentDataGrid.GridController.init({
				target: "metrics-grid",
				pins: Dict.empty().insert("component", PinLeft),
			}),
		),
		csv_export_seq: Engine.cell(0.U64),
		csv_export_payload: Engine.cell(""),
		csv_export_status: Engine.cell("Export table rows as CSV."),
		priority_queue: Engine.cell(GalleryData.initial_queue),
		queue_status: Engine.cell("Drag rows or use buttons to reorder palette priority."),
		anchored_open: Engine.cell(Bool.False),
		# Layout & Navigation + Dashboard widgets
		underline_tab: Engine.cell("overview"),
		segmented_tab: Engine.cell("desktop"),
		doc_tabs: Engine.cell(GalleryData.initial_doc_tabs),
		doc_selected: Engine.cell("doc-tokens"),
		doc_counter: Engine.cell(4.U32),
		toolbar_status: Engine.cell("Ready — choose a toolbar action."),
		toolbar_refreshes: Engine.cell(0.U32),
		expander_open: Engine.cell(Bool.True),
		dropped_summary: Engine.cell("Drop any files here to test Explorer drag-and-drop routing."),
		dash_timeframe: Engine.cell("24h"),
		dash_chips: Engine.cell(initial_chips),
		dash_page: Engine.cell(1.U32),
		# Status & Overlays
		info_banner_open: Engine.cell(Bool.True),
		overlay_status: Engine.cell("Inspect banners, menus, tooltips, or open the ContentDialog."),
		critical_alert_text: Engine.cell(""),
		progress_value: Engine.cell(68.U64),
		progress_spinning: Engine.cell(Bool.True),
		teaching_tip_open: Engine.cell(Bool.False),
		dialog_open: Engine.cell(Bool.False),
		dialog_apply_accent: Engine.cell(Bool.True),
		dialog_preset_note: Engine.cell("Apply the active Fluent 2 palette across all open windows."),
		# Graphics & Surfaces + Charts & Format
		canvas_view: Engine.cell(Canvas.viewport_rest),
		canvas_selected: Engine.cell(0.U32),
		chart_locale: Engine.cell("en-US"),
		chart_visibility: Engine.cell(Charts.Core.SeriesVisibility.all_visible),
	}.Engine.Cells,
)

cells = store.cells()

design = FluentStyle.{}

choice : Str, Str -> Ui.Choice
choice = |key, label| { key, label }

push_toast : Str, Str, Dashboard.ToastSeverity -> Engine.Write(_)
push_toast = |title, message, severity|
	cells.toasts.update(|q| q.push({ title, message, severity }).0)

## Every theme command replaces the one available Undo action.
apply_theme : Str, Str -> List(Engine.Write(_))
apply_theme = |previous, theme| {
	if (theme == previous) return []
	label = GalleryData.find_theme(theme).label
	[
		cells.prev_theme.set(previous),
		cells.appearance.update(|a| { ..a, theme }),
		cells.toasts.update(
			|q|
				q.dismiss_action("undo-theme").push({
					title: "Applied ${label} theme",
					message: "All Fluent 2 surface and @viz.* tokens updated.",
					severity: Success,
					action: Action({ key: "undo-theme", label: "Undo" }),
				}).0,
		),
	]
}

announce_polite : Str -> Engine.Write(_)
announce_polite = |text|
	cells.announcement.update(
		|prev| {
			seq: prev.seq + 1,
			text,
			politeness: Polite,
			kind: ActionCompleted,
			activity: "fluent.gallery.status",
		},
	)

announce_assertive : Str -> Engine.Write(_)
announce_assertive = |text|
	cells.announcement.update(
		|prev| {
			seq: prev.seq + 1,
			text,
			politeness: Assertive,
			kind: ActionAborted,
			activity: "fluent.gallery.alert",
		},
	)

shortcut_light : Engine.Chord
shortcut_light = Engine.Chord.plain("l").with_alt()

shortcut_dark : Engine.Chord
shortcut_dark = Engine.Chord.plain("d").with_alt()

shortcut_inspector : Engine.Chord
shortcut_inspector = Engine.Chord.plain("i").with_ctrl()

shortcut_iris : Engine.Chord
shortcut_iris = Engine.Chord.plain("1").with_ctrl()

shortcut_forest : Engine.Chord
shortcut_forest = Engine.Chord.plain("2").with_ctrl()

shell_keymap : Engine.Keymap
shell_keymap = Engine.Keymap.prevent([
	shortcut_light,
	shortcut_dark,
	shortcut_inspector,
	shortcut_iris,
	shortcut_forest,
])

apply_palette_command : GalleryData.AppearanceChoice, Str -> List(Engine.Write(_))
apply_palette_command = |cur, key| match key {
	"cat:tokens" => [cells.category.set("tokens"), announce_polite("Navigated to Tokens & Themes")]
	"cat:basic-input" => [cells.category.set("basic-input"), announce_polite("Navigated to Basic Input")]
	"cat:text-pickers" => [cells.category.set("text-pickers"), announce_polite("Navigated to Text & Pickers")]
	"cat:collections" => [cells.category.set("collections"), announce_polite("Navigated to Collections & Data")]
	"cat:layout" => [cells.category.set("layout"), announce_polite("Navigated to Layout & Navigation")]
	"cat:status-overlays" => [cells.category.set("status-overlays"), announce_polite("Navigated to Status & Overlays")]
	"cat:graphics" => [cells.category.set("graphics"), announce_polite("Navigated to Graphics & Surfaces")]
	"cat:appearance" => [cells.category.set("appearance"), announce_polite("Navigated to Appearance")]
	theme if theme.starts_with("theme:") => apply_theme(cur.theme, theme.drop_prefix("theme:"))
	"mode:light" => [cells.appearance.update(|a| { ..a, mode: "light" }), push_toast("Light mode active", "Switched color scheme to Light.", Info)]
	"mode:dark" => [cells.appearance.update(|a| { ..a, mode: "dark" }), push_toast("Dark mode active", "Switched color scheme to Dark.", Info)]
	"density:compact" => [cells.appearance.update(|a| { ..a, density: "compact" }), push_toast("Compact density", "28 DIP compact spacing active.", Info)]
	"density:standard" => [cells.appearance.update(|a| { ..a, density: "standard" }), push_toast("Standard density", "32 DIP standard spacing active.", Info)]
	"density:comfortable" => [cells.appearance.update(|a| { ..a, density: "comfortable" }), push_toast("Comfortable density", "40 DIP comfortable spacing active.", Info)]
	"action:inspector" => [cells.inspector_open.update(|open| !open)]
	"action:dialog" => [cells.dialog_open.set(Bool.True)]
	_ => []
}

view : Dashboard.Breakpoint -> Elem(Engine.StoreRoot(_))
view = |initial_bp| {
	appearance = cells.appearance.signal()
	category = cells.category.signal()
	breakpoint = cells.breakpoint.signal()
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
			min_size: cells.bounds.signal().map(GalleryData.min_bounds_for),
			max_size: cells.bounds.signal().map(GalleryData.max_bounds_for),
			on_placement_change: Handle(Engine.handle(|p| [cells.placement.set(p)])),
			tray: Tray({
				key: "fluent-tray",
				icon: Engine.const(AppIcon),
				tooltip: appearance.map(|a| "Fluent 2 Gallery — ${GalleryData.find_theme(a.theme).label}"),
				on_event: Engine.handle(
					|ev| match ev {
						ContextMenu => [cells.tray_menu_open.set(Bool.True), cells.tray_status.set("Tray menu opened")]
						Click | DoubleClick => [cells.inspector_open.update(|o| !o), cells.tray_status.set("Toggled inspector from tray")]
						MiddleClick => [cells.palette_open.set(Bool.True), cells.tray_status.set("Opened command palette from tray")]
					},
				),
				menu: Menu({
					open: cells.tray_menu_open.signal(),
					on_dismiss: Engine.handle(|_| [cells.tray_menu_open.set(Bool.False)]),
					label: Engine.const("Fluent 2 Gallery tray"),
					items: [
						MenuAction({
							key: "tray-inspector",
							label: Engine.const("Toggle Theme Inspector"),
							icon: IconGlyph(Settings),
							on_select: Engine.handle(|_| [cells.tray_menu_open.set(Bool.False), cells.inspector_open.update(|o| !o)]),
						}),
						MenuAction({
							key: "tray-iris",
							label: Engine.const("Switch to Iris Theme"),
							icon: IconGlyph(Star),
							on_select: Engine.handle_by(appearance, |cur, _| apply_theme(cur.theme, "iris").append(cells.tray_menu_open.set(Bool.False))),
						}),
						MenuSeparator,
						MenuAction({
							key: "tray-quit",
							label: Engine.const("Quit Fluent 2 Gallery"),
							on_select: Engine.handle(|_| [cells.tray_menu_open.set(Bool.False), cells.quit_requested.set(Bool.True)]),
						}),
					],
				}),
			}),
			status_bar: StatusBar(
				Engine.when(
					breakpoint.map(|bp| bp == Compact),
					|| Dashboard.status_bar({ text: status_category, trailing: [{ text: status_mode, width: 112 }] }),
					|| Dashboard.status_bar({
						text: status_category,
						trailing: [
							{
								text: status_theme,
								width: 196,
								dot: Engine.const(Dot(Accent)),
								tooltip: Engine.const("Click to toggle Theme Inspector drawer"),
								on_press: OnPress(Engine.handle(|_| [cells.inspector_open.update(|o| !o)])),
							},
							{
								text: status_mode,
								width: 112,
								tooltip: Engine.const("Click to cycle Light / Dark / System mode"),
								on_press: OnPress(Engine.handle(|_| [cells.appearance.update(|a| { ..a, mode: GalleryData.next_mode(a.mode) })])),
							},
							{
								text: status_backdrop,
								width: 152,
								tooltip: Engine.const("Click to cycle Mica / Mica Alt / Acrylic / Solid / Glow"),
								on_press: OnPress(Engine.handle(|_| [cells.appearance.update(|a| { ..a, backdrop: GalleryData.next_backdrop(a.backdrop) })])),
							},
						],
					}),
				),
			),
			toast_layer: ToastLayer(
				Dashboard.toast_stack({
					queue: cells.toasts.signal(),
					on_queue_change: Engine.handle(|q| [cells.toasts.set(q)]),
					on_action: Engine.handle_by(
						{ prev: cells.prev_theme.signal(), queue: cells.toasts.signal() }.Signal,
						|{ prev, queue }, ev|
							if ev.action_key == "undo-theme" and queue.visible_items().any(|t| t.id == ev.id) {
								[
									cells.appearance.update(|a| { ..a, theme: prev }),
									cells.toasts.update(|q| q.dismiss(ev.id)),
									cells.overlay_status.set("Restored previous theme from toast."),
									announce_polite("Restored previous theme"),
								]
							} else {
								[]
							},
					),
					anchor: BottomEnd,
				}),
			),
		},
		Engine.element(
			"prim-box",
			[
				Engine.attr("layout-dir", "column"),
				Engine.attr("layout-align", "stretch"),
				Engine.attr("layout-w", "100%"),
				Engine.attr("layout-h", "100%"),
				Engine.attr("layout-min-h", "0"),
				Engine.on_document_key(
					{ keymap: Engine.const(shell_keymap) },
					Engine.handle_by(
						appearance,
						|cur, ev|
							if ev.heard == shortcut_light {
								apply_palette_command(cur, "mode:light")
							} else if ev.heard == shortcut_dark {
								apply_palette_command(cur, "mode:dark")
							} else if ev.heard == shortcut_inspector {
								apply_palette_command(cur, "action:inspector")
							} else if ev.heard == shortcut_iris {
								apply_theme(cur.theme, "iris").concat([cells.overlay_status.set("Shortcut: Applied Iris theme."), announce_polite("Applied Iris theme")])
							} else if ev.heard == shortcut_forest {
								apply_theme(cur.theme, "forest").concat([cells.overlay_status.set("Shortcut: Applied Forest theme."), announce_polite("Applied Forest theme")])
							} else {
								[]
							},
					),
				),
			],
			[
				Dashboard.watch_breakpoint({
					initial: initial_bp,
					on_change: |bp| [cells.breakpoint.set(bp)],
				}),
				Engine.watch(
					cells.quit_requested.signal(),
					|requested| if (requested) [Effect.command(Tray.quit({}))] else [],
					Engine.ignore({}),
				),
				Engine.watch(
					cells.csv_export_seq.signal().map2(cells.csv_export_payload.signal(), |seq, csv| (seq, csv)),
					|(seq, csv)| if seq > 0 {
						[
							Files.save_file({
								suggested_name: "component-metrics.csv",
								filters: [{ label: "CSV Spreadsheet", extensions: ["csv"] }],
								default_extension: Extension("csv"),
								payload: Text(csv),
							}),
						]
					} else {
						[]
					},
					Engine.react(
						|_, res| match res {
							Ok(Saved({ name, bytes_written })) => {
								size_label = Format.bytes(bytes_written, { decimals: 1 })
								[cells.csv_export_status.set("Saved ${name} (${size_label})")]
							}
							Ok(Cancelled) => [cells.csv_export_status.set("Export cancelled")]
							Err(err) => [cells.csv_export_status.set("Export failed: ${Str.inspect(err)}")]
						},
					),
				),
				Dashboard.auto_dismiss_toasts(cells.toasts),
				Ui.announce(cells.announcement.signal()),
				top_bar(),
				Ui.divider({}),
				Engine.element(
					"prim-box",
					[
						Engine.attr("layout-dir", "column"),
						Engine.attr("layout-align", "stretch"),
						Engine.attr("layout-grow", "1"),
						Engine.attr("layout-w", "100%"),
						Engine.attr("layout-min-w", "0"),
						Engine.attr("layout-min-h", "0"),
					],
					[shell_navigation(breakpoint)],
				),
				inspector_drawer(),
				Dashboard.command_palette({
					open: cells.palette_open.signal(),
					on_open_change: Engine.handle(|open| [cells.palette_open.set(open)]),
					commands: Engine.const(GalleryData.palette_commands),
					on_execute: Engine.handle_by(appearance, apply_palette_command),
					placeholder: "Jump to a category, theme, density, or shell command...",
				}),
				content_dialog(),
			],
		),
	)
}

# --- Adaptive Shell Chrome ---

top_bar : () -> Elem(Engine.StoreRoot(_))
top_bar = || {
	appearance = cells.appearance.signal()
	category = cells.category.signal()
	breakpoint = cells.breakpoint.signal()
	active_cat = category.map(GalleryData.find_category)
	breadcrumbs = active_cat.map(
		|cat| [
			{ key: "root", label: "Fluent 2 Gallery" },
			{ key: cat.key, label: cat.label },
		],
	)

	mode_picker = || Ui.combo_box(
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
	)
	theme_picker = || Ui.combo_box(
		{
			label: "Theme",
			selected: appearance.map(|a| Selected(a.theme)),
			on_select: Engine.handle(
				|sel| match sel {
					Selected(theme) => [
						cells.toasts.update(|q| q.dismiss_action("undo-theme")),
						cells.appearance.update(|a| { ..a, theme }),
					]
					NoSelection => []
				},
			),
		},
		Ui.options(GalleryData.themes.map(|t| choice(t.key, t.label))),
	)
	backdrop_picker = || Ui.combo_box(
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
	)
	density_picker = || Ui.combo_box(
		{
			label: "Density",
			selected: appearance.map(|a| Selected(a.density)),
			on_select: Engine.handle(
				|sel| match sel {
					Selected(density) => [cells.appearance.update(|a| { ..a, density })]
					NoSelection => []
				},
			),
		},
		Ui.options([
			choice("compact", "Compact"),
			choice("standard", "Standard"),
			choice("comfortable", "Comfortable"),
		]),
	)

	Ui.panel(
		design.top_bar_panel,
		Ui.vstack(
			design.top_bar_stack,
			[
				Engine.when(
					breakpoint.map(|bp| bp == Compact),
					|| Ui.expander(
						{
							title: Engine.const("Theme settings"),
							expanded: cells.show_settings.signal(),
							on_toggle: Engine.handle(|expanded| [cells.show_settings.set(expanded)]),
						},
						Ui.grid(
							{ columns: FixedColumns(2), column_gap: 8, row_gap: 6 },
							[mode_picker(), theme_picker(), backdrop_picker(), density_picker()],
						),
					),
					|| Ui.hstack(
						design.top_bar_row,
						[
							Engine.when(
								breakpoint.map(|bp| bp == Medium),
								|| Ui.empty(),
								|| Ui.hstack(
									design.brand_row,
									[
										Ui.icon({ glyph: Engine.const(Home), size: 18, tone: Engine.const(Accent) }),
										Dashboard.breadcrumb_bar({
											items: breadcrumbs,
											on_navigate: Engine.handle(|key| [cells.category.set(if (key == "root") "tokens" else key)]),
											label: Engine.const("Gallery location"),
										}),
									],
								),
							),
							Ui.hstack(
								design.controls_row,
								[
									Ui.panel(design.picker_slot, mode_picker()),
									Ui.panel(design.theme_slot, theme_picker()),
									Ui.panel(design.backdrop_slot, backdrop_picker()),
									Ui.panel(design.density_slot, density_picker()),
								],
							),
						],
					),
				),
				Dashboard.command_bar({
					label: Engine.const("Gallery actions"),
					max_primary: breakpoint.map(
						|bp| match bp {
							Compact => 1
							Medium => 2
							_ => 5
						},
					),
					primary: [
						Command({
							key: "cmd-palette",
							label: Engine.const("Command Palette"),
							icon: IconGlyph(Search),
							shortcut: "Ctrl+K",
							on_press: Engine.handle(|_| [cells.palette_open.set(Bool.True)]),
						}),
						Command({
							key: "cmd-inspector",
							label: Engine.const("Inspector"),
							icon: IconGlyph(Settings),
							shortcut: "Ctrl+I",
							on_press: Engine.handle(|_| [cells.inspector_open.update(|o| !o)]),
						}),
						Toggle({
							key: "cmd-compact",
							label: Engine.const("Compact"),
							icon: IconGlyph(Filter),
							checked: appearance.map(|a| a.density == "compact"),
							on_toggle: Engine.handle(|on| [cells.appearance.update(|a| { ..a, density: if (on) "compact" else "standard" })]),
						}),
						Separator,
						Split({
							key: "cmd-theme-split",
							label: Engine.const("Apply Iris"),
							icon: IconGlyph(Star),
							on_press: Engine.handle_by(
								appearance,
								|cur, _| apply_theme(cur.theme, "iris"),
							),
							items: [
								MenuAction({
									key: "split-forest",
									label: Engine.const("Forest Theme"),
									on_select: Engine.handle_by(appearance, |cur, _| apply_theme(cur.theme, "forest")),
								}),
								MenuAction({
									key: "split-amber",
									label: Engine.const("Amber Theme"),
									on_select: Engine.handle_by(appearance, |cur, _| apply_theme(cur.theme, "amber")),
								}),
								MenuAction({
									key: "split-default",
									label: Engine.const("Windows 11 Default"),
									on_select: Engine.handle_by(appearance, |cur, _| apply_theme(cur.theme, "default")),
								}),
							],
						}),
					],
					secondary: [
						MenuAction({
							key: "sec-toast",
							label: Engine.const("Show sample toast"),
							on_select: Engine.handle(|_| [push_toast("Gallery ready", "All 0.4.0 Fluent 2 controls are active.", Info)]),
						}),
					],
					trailing: Ui.text_with(
						{ bp: breakpoint, d: appearance.map(|a| a.density) }.Signal.map(
							|s| "Shell: ${GalleryData.breakpoint_label(s.bp)} · Density: ${GalleryData.density_label(s.d)}",
						),
						design.mono_caption,
					),
				}),
			],
		),
	)
}

nav_category_entries : List(Dashboard.NavEntry(Engine.StoreRoot(_)))
nav_category_entries = GalleryData.categories.map(
	|cat| Dashboard.NavEntry.Item({
		key: cat.key,
		label: Engine.const(cat.label),
		icon: cat.icon,
		tooltip: Engine.const(cat.label),
	}),
)

nav_footer_entries : List(Dashboard.NavEntry(Engine.StoreRoot(_)))
nav_footer_entries = [
	Dashboard.NavEntry.Item({
		key: "__inspector",
		label: Engine.const("Theme Inspector"),
		icon: Settings,
		tooltip: Engine.const("Open Theme Inspector drawer"),
	}),
	Dashboard.NavEntry.Item({
		key: "__palette",
		label: Engine.const("Command Palette"),
		icon: Search,
		tooltip: Engine.const("Open Ctrl+K Command Palette"),
	}),
]

handle_nav_select : Engine.HandlerOf(Engine.StoreRoot(_), Str)
handle_nav_select = Engine.handle(
	|key| match key {
		"__inspector" => [cells.inspector_open.update(|o| !o)]
		"__palette" => [cells.palette_open.set(Bool.True)]
		"" => []
		cat => [cells.category.set(cat)]
	},
)

sidebar_header_controls : () -> Elem(Engine.StoreRoot(_))
sidebar_header_controls = || {
	query = cells.nav_search.signal()
	filtered = query.map(GalleryData.filter_categories)
	Ui.vstack(
		design.sidebar_header,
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
						visible_rows: 6,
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
		],
	)
}

sidebar_footer_card : () -> Elem(Engine.StoreRoot(_))
sidebar_footer_card = || {
	appearance = cells.appearance.signal()
	active_theme = appearance.map(GalleryData.resolved_theme)
	Ui.panel(
		design.sidebar_meta_card,
		Ui.vstack(
			design.group,
			[
				Ui.hstack(
					design.sidebar_footer_row,
					[
						Ui.text_with(active_theme.map(|t| t.label), design.label_strong),
						Ui.badge(active_theme.map(|t| t.accent_hex), { tone: Engine.const(Accent) }),
					],
				),
				Ui.text_with(active_theme.map(|t| t.summary), design.caption),
			],
		),
	)
}

shell_navigation : Signal(Engine.StoreRoot(_), Dashboard.Breakpoint) -> Elem(Engine.StoreRoot(_))
shell_navigation = |breakpoint| {
	is_expanded_bp = breakpoint.map(|bp| bp == Expanded or bp == Wide)
	Engine.when(
		is_expanded_bp,
		|| Dashboard.navigation_view(
			{
				selected: cells.category.signal(),
				on_select: handle_nav_select,
				breakpoint,
				mode: Expanded,
				pane_width: 248,
				label: Engine.const("Gallery navigation"),
				header: sidebar_header_controls(),
				footer_items: nav_footer_entries,
				footer_slot: sidebar_footer_card(),
			},
			[],
			content_pane(),
		),
		|| Dashboard.navigation_view(
			{
				selected: cells.category.signal(),
				on_select: handle_nav_select,
				breakpoint,
				mode: Auto,
				pane_width: 248,
				pane_title: Engine.const("Fluent 2 Gallery"),
				label: Engine.const("Gallery navigation"),
				footer_items: nav_footer_entries,
			},
			nav_category_entries,
			content_pane(),
		),
	)
}

inspector_drawer : () -> Elem(Engine.StoreRoot(_))
inspector_drawer = || {
	appearance = cells.appearance.signal()
	active_theme = appearance.map(GalleryData.resolved_theme)
	breakpoint = cells.breakpoint.signal()
	placement = cells.placement.signal()

	Dashboard.drawer(
		{
			open: cells.inspector_open.signal(),
			on_close: Engine.handle(|_| [cells.inspector_open.set(Bool.False)]),
			title: Engine.const("Theme Inspector"),
			subtitle: active_theme.map(|t| "${t.label} (${t.accent_hex})"),
			side: End,
			mode: Overlay,
			size: Standard,
		},
		Ui.vstack(
			design.card_stack,
			[
				Dashboard.persona({
					name: Engine.const("Ada Lovelace"),
					secondary: Engine.const("Principal Design Engineer"),
					tertiary: Engine.const("Fluent 2 Systems"),
					size: Md,
					presence: Engine.const(Presence(Available)),
				}),
				Ui.divider({}),
				Dashboard.property_grid(
					{ layout: Horizontal({ label_width: 108 }), dividers: Bool.True },
					[
						{ key: "theme", label: Engine.const("Active theme"), value: Ui.text_with(active_theme.map(|t| t.label), design.label_strong) },
						{ key: "accent", label: Engine.const("Accent token"), value: Ui.text_with(active_theme.map(|t| t.accent_hex), design.mono) },
						{ key: "mode", label: Engine.const("Color scheme"), value: Ui.text_with(appearance.map(|a| GalleryData.mode_label(a.mode)), {}) },
						{ key: "backdrop", label: Engine.const("Backdrop"), value: Ui.text_with(appearance.map(|a| GalleryData.backdrop_label(a.backdrop)), {}) },
						{ key: "density", label: Engine.const("Density"), value: Ui.text_with(appearance.map(|a| GalleryData.density_label(a.density)), {}) },
						{ key: "breakpoint", label: Engine.const("Breakpoint"), value: Ui.text_with(breakpoint.map(GalleryData.breakpoint_label), {}) },
						{
							key: "placement",
							label: Engine.const("Placement"),
							value: Ui.text_with(
								placement.map(|p| "${p.width.to_str()}x${p.height.to_str()} @ ${p.dpi.to_str()} DPI"),
								design.mono_caption,
							),
						},
						{ key: "tray", label: Engine.const("System tray"), value: Ui.text_with(cells.tray_status.signal(), design.caption) },
					],
				),
				Ui.divider({}),
				Ui.hstack(
					design.row,
					[
						Ui.button(
							"Close inspector",
							{
								emphasis: Standard,
								on_press: Engine.handle(|_| [cells.inspector_open.set(Bool.False)]),
							},
						),
						Ui.button(
							"Push status toast",
							{
								emphasis: Accent,
								on_press: Engine.handle(|_| [push_toast("Inspector snapshot", "Active Fluent 2 tokens verified.", Success)]),
							},
						),
					],
				),
			],
		),
	)
}

content_pane : () -> Elem(Engine.StoreRoot(_))
content_pane = || {
	category = cells.category.signal()
	active_cat = category.map(GalleryData.find_category)
	Engine.element(
		"prim-box",
		[
			Engine.test_id("gallery-content"),
			Engine.attr("layout-dir", "column"),
			Engine.attr("layout-align", "stretch"),
			Engine.attr("layout-grow", "1"),
			Engine.attr("layout-w", "100%"),
			Engine.attr("layout-min-w", "0"),
			Engine.attr("layout-min-h", "0"),
		],
		[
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
							GalleryData.categories.map(|item| item.key),
							|key| match key {
								"appearance" => appearance_page()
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
			),
		],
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

## Restore the complete gallery snapshot, including live window bounds.
restore_preview : Preview, Str -> List(Engine.Write(_))
restore_preview = |snapshot, message| [
	cells.appearance.set(snapshot.appearance),
	cells.bounds.set(snapshot.bounds),
	cells.toasts.update(|q| q.dismiss_action("undo-theme")),
	cells.appearance_status.set(message),
	announce_polite(message),
]

appearance_page : () -> Elem(Engine.StoreRoot(_))
appearance_page = || {
	appearance = cells.appearance.signal()
	preview = { appearance, bounds: cells.bounds.signal() }.Signal
	active = appearance.map(GalleryData.resolved_theme)
	Ui.vstack(
		design.card_stack,
		[
			Engine.element(
				"prim-box",
				[
					Engine.attr("layout-dir", "column"),
					Engine.attr("layout-align", "stretch"),
					Engine.attr("layout-w", "100%"),
					Engine.attr("layout-pad", "10,16,10,16"),
					Engine.attr("fill", "@card.default"),
					Engine.attr("border-color", "@stroke.card.default"),
					Engine.attr("border-width", "1"),
					Engine.attr("radius", "8"),
					Engine.attr("spec-kind", "panel"),
					Engine.attr_s(
						"backdrop",
						active.map(|theme| "shader\n${Ui.asset("glow")}\nhue=${theme.hue_turn.to_str()}\nstrength=0.85"),
					),
				],
				[
					Ui.hstack(
						{ align: Center, justify: SpaceBetween, spacing: 10, stack_below: 615 },
						[
							Ui.vstack(
								design.tight,
								[
									Ui.hstack(
										design.row,
										[
											Ui.text_with(active.map(|theme| theme.label), design.section_title),
											Ui.badge(active.map(|theme| theme.accent_hex), { tone: Engine.const(Accent) }),
										],
									),
									Ui.status_text(cells.appearance_status.signal(), { text: design.caption }),
								],
							),
							Ui.wrap(
								design.wrap_row,
								[
									Ui.button(
										"Save",
										{
											icon: Engine.const(IconGlyph(Save)),
											emphasis: Accent,
											on_press: Engine.handle_by(
												preview,
												|snapshot, _| {
													theme = GalleryData.find_theme(snapshot.appearance.theme)
													message = "Saved ${theme.label} for this session."
													[cells.saved_preview.set(snapshot), cells.appearance_status.set(message), announce_polite(message)]
												},
											),
										},
									),
									Ui.button("Revert", { on_press: Engine.handle_by(cells.saved_preview.signal(), |saved, _| restore_preview(saved, "Restored the saved preview.")) }),
									Ui.button("Reset", { emphasis: Subtle, on_press: Engine.handle(|_| restore_preview(initial_preview, "Restored gallery defaults.")) }),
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
						"Accent and palette",
						"Turn off Custom palette to use Windows surface colors.",
						[
							Ui.toggle_switch(
								"Custom palette",
								{
									checked: appearance.map(|a| a.custom_palette),
									on_change: Engine.handle(|custom_palette| [cells.appearance.update(|a| { ..a, custom_palette })]),
								},
							),
							Ui.toggle_switch(
								"Custom accent",
								{
									checked: appearance.map(|a| a.custom_accent),
									on_change: Engine.handle(|custom_accent| [cells.appearance.update(|a| { ..a, custom_accent })]),
								},
							),
							Ui.slider(
								appearance.map(|a| a.hue),
								{
									label: "Accent hue",
									range: { min: 0, max: 359 },
									step: 5,
									enabled: appearance.map(|a| a.custom_accent or a.border == "custom"),
									on_change: Engine.handle(|hue| [cells.appearance.update(|a| { ..a, hue })]),
								},
							),
						],
					),
					card(
						"Window frame",
						"Windows 11 supports border colors and rounded corners.",
						[
							Ui.toggle_switch(
								"Accent title bar",
								{
									checked: appearance.map(|a| a.accent_caption),
									on_change: Engine.handle(|accent_caption| [cells.appearance.update(|a| { ..a, accent_caption })]),
								},
							),
							Ui.grid(
								design.field_grid,
								[
									Ui.combo_box(
										{
											label: "Window border",
											selected: appearance.map(|a| Selected(a.border)),
											on_select: Engine.handle(
												|value| match value {
													Selected(border) => [cells.appearance.update(|a| { ..a, border })]
													NoSelection => []
												},
											),
										},
										Ui.options([choice("system", "System"), choice("accent", "Accent"), choice("custom", "Custom hue"), choice("none", "None")]),
									),
									Ui.combo_box(
										{
											label: "Window corners",
											selected: appearance.map(|a| Selected(a.corners)),
											on_select: Engine.handle(
												|value| match value {
													Selected(corners) => [cells.appearance.update(|a| { ..a, corners })]
													NoSelection => []
												},
											),
										},
										Ui.options([choice("system", "System"), choice("rounded", "Rounded"), choice("small", "Small rounded"), choice("square", "Square")]),
									),
								],
							),
						],
					),
				],
			),
			window_bounds_card(),
			sample_controls(),
		],
	)
}

window_bounds_card : () -> Elem(Engine.StoreRoot(_))
window_bounds_card = || {
	preset_button = |label, value| Ui.button(
		Engine.const(label),
		{ on_press: Engine.handle(|_| [cells.bounds.set(value)]) },
	)
	card(
		"Window size",
		"Drag an edge to test the limits. Maximize fills the work area. Restore brings the limits back.",
		[
			Ui.wrap(
				design.wrap_row,
				[
					preset_button("Unbounded", UnboundedPreset),
					preset_button("Min 640×480", Min640x480Preset),
					preset_button("Compact 480×360..800×600", CompactRangePreset),
				],
			),
			Ui.hstack(
				design.row_between,
				[
					Ui.text_with(
						cells.bounds.signal().map(
							|bounds| match bounds {
								GalleryPreset => "Gallery minimum 480×480 DIP"
								UnboundedPreset => "Unbounded"
								Min640x480Preset => "Minimum 640×480 DIP"
								CompactRangePreset => "Active bounds: 480×360 .. 800×600 DIP (re-clamps live)"
							},
						),
						design.caption,
					),
					Ui.text_with(cells.placement.signal().map(|p| "${p.width.to_str()} × ${p.height.to_str()} DIP"), design.mono_caption),
				],
			),
		],
	)
}

## The platform also respects the Windows animation setting.
loading_sample : Dashboard.SkeletonShape -> Elem(Engine.StoreRoot(_))
loading_sample = |shape| Engine.switch(
	cells.feat_motion.signal(),
	[Bool.True, Bool.False],
	|animated| Dashboard.skeleton({ shape, animated }),
)

sample_controls : () -> Elem(Engine.StoreRoot(_))
sample_controls = || {
	volume = cells.volume.signal()
	Ui.grid(
		design.section_grid,
		[
			card(
				"Live preview",
				"Change themes above to compare the same controls.",
				[
					Ui.checkbox("Show file previews", { checked: cells.previews.signal(), on_change: Engine.handle(|on| [cells.previews.set(on)]) }),
					Ui.toggle_switch("Notifications", { checked: cells.notifications.signal(), on_change: Engine.handle(|on| [cells.notifications.set(on)]) }),
					Ui.slider(volume, { label: "Volume", on_change: Engine.handle(|level| [cells.volume.set(level)]) }),
					Ui.progress_bar(volume.map(|level| Determinate({ completed: level.to_u64_wrap(), total: 100 })), { label: "Volume level", height: 4 }),
					Ui.hstack(
						design.row,
						[
							Ui.toggle_switch("Sync themes", { checked: cells.syncing.signal(), on_change: Engine.handle(|on| [cells.syncing.set(on)]) }),
							Ui.progress_ring(
								cells.syncing.signal().map(|on| if (on) Indeterminate else Determinate({ completed: 3, total: 4 })),
								{ label: "Theme sync" },
							),
						],
					),
					Ui.toggle_switch(
						"Animate placeholders",
						{
							checked: cells.feat_motion.signal(),
							on_change: Engine.handle(|on| [cells.feat_motion.set(on)]),
						},
					),
					loading_sample(TextLine({ width: Fill })),
				],
			),
			Ui.panel(
				design.card,
				Ui.tabs(
					{
						label: "Sample pages",
						selected: cells.sample_page.signal(),
						on_select: Engine.handle(|key| [cells.sample_page.set(key)]),
					},
					[
						Ui.tab_with("recent", "Recent", { icon: Engine.const(IconGlyph(File)) }),
						Ui.tab_with("components", "Components", { badge: Engine.const(Badge("New")) }),
						Ui.tab("about", "About"),
					],
					Engine.switch(
						cells.sample_page.signal(),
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
							"components" => Ui.vstack(
								design.group,
								[
									Engine.when(
										cells.sample_banner.signal(),
										|| Ui.info_bar({
											severity: Engine.const(Informational),
											title: Engine.const("Sample controls"),
											message: Engine.const("Try a different accent while the range is selected."),
											dismiss: Dismissible(Engine.handle(|_| [cells.sample_banner.set(Bool.False)])),
										}),
										|| Ui.link("Restore info bar", { on_press: Engine.handle(|_| [cells.sample_banner.set(Bool.True)]) }),
									),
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
									Ui.text_with(cells.contrast_range.signal().map(|r| "Selected window: ${r.low.to_str()}% to ${r.high.to_str()}%"), design.caption),
								],
							)
							_ => Ui.text_with("The preview keeps its state as you change the window. Save and Revert apply only to appearance and size limits.", design.subtitle)
						},
					),
				),
			),
		],
	)
}

# --- 1. Tokens & Themes ---

density_tile : Ui.Density, Str, Str -> Elem(Engine.StoreRoot(_))
density_tile = |density, label, size| Dashboard.density_scope(
	density,
	Ui.panel(
		design.inset_box,
		Ui.hstack(
			design.row_between,
			[
				Ui.text_with(Engine.const("${label} scope (${size})"), design.label_strong),
				Ui.button(
					Engine.const("${label} action"),
					{ on_press: Engine.handle(|_| [push_toast("${label} density", "This control is ${size} tall.", Info)]) },
				),
			],
		),
	),
)

tokens_page : () -> Elem(Engine.StoreRoot(_))
tokens_page = || {
	appearance = cells.appearance.signal()
	active_theme = appearance.map(GalleryData.resolved_theme)
	adv_open = cells.adv_flyout_open.signal()
	adv_clicks = cells.adv_swatch_clicks.signal()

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
			Ui.grid(
				design.section_grid,
				[
					card(
						"Subtree Density Scope",
						"These controls keep their local density when the window density changes.",
						[
							Ui.grid(
								design.section_grid,
								[
									density_tile(Compact, "Compact", "28 DIP"),
									density_tile(Standard, "Standard", "32 DIP"),
									density_tile(Comfortable, "Comfortable", "40 DIP"),
								],
							),
						],
					),
					card(
						"Advanced Custom Control",
						"Custom Fluent 2 control authored directly on Advanced.{Primitives, Tokens, Overlay}.",
						[
							Ui.hstack(
								design.row_between,
								[
									Ui.tooltip(
										{ text: Engine.const("Built with prim-box + @accent.default") },
										Engine.element(
											"prim-box",
											[
												Engine.attr("a11y-role", "button"),
												Engine.attr("a11y-name", "Inspect Advanced token swatch"),
												Engine.attr("layout-dir", "row"),
												Engine.attr("layout-align", "center"),
												Engine.attr("layout-gap", "8"),
												Engine.attr("layout-pad", "6,12,6,12"),
												Engine.attr("fill", "@control.default"),
												Engine.attr("border-color", "@stroke.control.default"),
												Engine.attr("border-width", "1"),
												Engine.attr("radius", "6"),
												Engine.attr("cursor", "pointer"),
												Engine.attr("hover-fill", "@control.secondary"),
												Engine.attr("pressed-fill", "@control.tertiary"),
												Engine.attr("focusable", "true"),
												Engine.test_id("advanced-token-btn"),
												Engine.on_click(
													Engine.handle(|_| [cells.adv_flyout_open.update(|o| !o), cells.adv_swatch_clicks.update(|n| n + 1)]),
												),
											],
											[
												Engine.element(
													"prim-box",
													[
														Engine.attr("a11y-hidden", "true"),
														Engine.attr("shape-kind", "circle"),
														Engine.attr("fill", "@accent.default"),
														Engine.attr("border-color", "@stroke.control.default"),
														Engine.attr("border-width", "1"),
														Engine.attr("layout-w", "14"),
														Engine.attr("layout-h", "14"),
													],
													[],
												),
												Ui.text_with(
													active_theme.map(|t| "Advanced Swatch · ${t.accent_hex}"),
													{ style: BodyStrong, tone: PrimaryText },
												),
											],
										),
									),
									Ui.text_with(adv_clicks.map(|n| "Opened: ${n.to_str()}x"), design.mono_caption),
								],
							),
							Ui.flyout({
								trigger: Ui.empty(),
								open: adv_open,
								on_open_change: Engine.handle(|open| [cells.adv_flyout_open.set(open)]),
								label: Engine.const("Advanced token inspector"),
								placement: BottomStart,
								content: Ui.vstack(
									design.tight,
									[
										Ui.text_with("Advanced.Overlay.flyout", design.label_strong),
										Ui.text_with(
											active_theme.map(|t| "Host-resolved @accent.default (${t.accent_hex}) with zero Roc turns on hover."),
											design.caption,
										),
									],
								),
							}),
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

# --- 2. Basic Input & Forms Wizard ---

basic_input_page : () -> Elem(Engine.StoreRoot(_))
basic_input_page = || {
	click_count = cells.click_count.signal()
	feat_a = cells.feat_rounded.signal()
	feat_b = cells.feat_motion.signal()
	feat_c = cells.feat_focus.signal()
	agg_state = { a: feat_a, b: feat_b, c: feat_c }.Signal.map(|s| GalleryData.aggregate_state(s.a, s.b, s.c))
	radius = cells.corner_radius.signal()
	lum = cells.luminance_range.signal()
	density_sig = cells.appearance.signal().map(|a| a.density)
	qty_sig = cells.forms_qty.signal()
	price_sig = cells.forms_price.signal()
	price_range_sig = cells.forms_price_range.signal()

	Ui.vstack(
		design.card_stack,
		[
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
									Ui.checkbox("Animate placeholders", { checked: feat_b, on_change: Engine.handle(|v| [cells.feat_motion.set(v)]) }),
									Ui.checkbox("High-visibility focus ring", { checked: feat_c, on_change: Engine.handle(|v| [cells.feat_focus.set(v)]) }),
								],
							),
						],
					),
					card(
						"Toggles & RadioGroup",
						"Binary switches and live window-wide density radio options.",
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
											selected: density_sig,
											on_select: Engine.handle(|density| [cells.appearance.update(|a| { ..a, density })]),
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
			),
			Ui.grid(
				design.section_grid,
				[
					card(
						"Forms NumberBox & Precision Range",
						"Locale-aware integer/currency NumberBox with expression evaluation and paired F64 range slider.",
						[
							Ui.grid(
								design.field_grid,
								[
									Forms.number_box(
										qty_sig,
										{
											label: Engine.const("Seat count"),
											kind: Int,
											min: Engine.const(Number(IntVal(1))),
											max: Engine.const(Number(IntVal(500))),
											accepts_expression: Bool.True,
											spin_buttons: Inline,
											on_change: Engine.handle(|v| [cells.forms_qty.set(v)]),
										},
									),
									Forms.number_box(
										price_sig,
										{
											label: Engine.const("Unit price"),
											kind: Decimal({ scale: 2, rounding: HalfEven }),
											format: Currency({}),
											accepts_expression: Bool.True,
											spin_buttons: Compact,
											on_change: Engine.handle(|v| [cells.forms_price.set(v)]),
										},
									),
								],
							),
							Ui.text_with(
								{ qty: qty_sig, price: price_sig }.Signal.map(
									|s| "NumberBox: ${Forms.format_number_selection(s.qty, Grouped, Forms.LocaleNumberSpec.en_us)} seats · ${Forms.format_number_selection(s.price, Currency({}), Forms.LocaleNumberSpec.en_us)}",
								),
								design.mono_caption,
							),
							Forms.paired_range_slider_f64({
								label: Engine.const("Budget band ($)"),
								value: price_range_sig,
								min: 0.0,
								max: 100.0,
								step: 5.0,
								ticks: BottomRight,
								tick_frequency: 25.0,
								on_change: Engine.handle(
									|next| [
										cells.forms_price_range.set(next),
										cells.forms_range_committed.set("${next.low.to_str()} - ${next.high.to_str()}"),
									],
								),
							}),
						],
					),
					forms_wizard_card(),
				],
			),
		],
	)
}

forms_wizard_card : () -> Elem(Engine.StoreRoot(_))
forms_wizard_card = || {
	step_sig = cells.wizard_step.signal()
	project_sig = cells.wizard_project.signal()
	email_sig = cells.wizard_email.signal()
	budget_sig = cells.wizard_budget.signal()
	undo_sig = cells.wizard_undo.signal()

	step1_check = { project: project_sig, email: email_sig }.Signal.map(
		|s| {
			project: Forms.Check.required("project", "wiz-project", "Project name is required", s.project),
			email: Forms.Check.email("email", "wiz-email", "Enter a valid contact email", s.email),
		}.Forms.Check,
	)
	step1_valid = step1_check.map(|c| c.is_valid())
	step2_valid = budget_sig.map(
		|b| match b {
			Number(_) => Bool.True
			NoNumber => Bool.False
		},
	)
	can_advance_sig = { step: step_sig, ok1: step1_valid, ok2: step2_valid }.Signal.map(
		|s|
			if s.step == 0 {
				s.ok1
			} else if s.step == 1 {
				s.ok2
			} else {
				Bool.True
			},
	)

	card(
		"Forms 3-Step Wizard & UndoStack",
		"Step-gated Forms.wizard + Forms.stepper with Check validation and Undo/Redo history.",
		[
			Forms.stepper({
				items: { step: step_sig, ok1: step1_valid, ok2: step2_valid }.Signal.map(
					|s| [
						Forms.StepperItem.{ key: "id", title: "Identity", status: if (s.step > 0) Completed else if (s.ok1) Active else Error },
						Forms.StepperItem.{ key: "budget", title: "Budget", status: if (s.step > 1) Completed else if (s.step == 1) (if (s.ok2) Active else Error) else Upcoming },
						Forms.StepperItem.{ key: "review", title: "Review", status: if (s.step == 2) Active else Upcoming },
					],
				),
				active_step: step_sig,
			}),
			Forms.wizard({
				can_advance: can_advance_sig,
				steps: [
					Forms.WizardStep.{
						key: "step-identity",
						title: "Identity",
						status: step1_valid.map(|ok| if (ok) Completed else Error),
						body: || Ui.vstack(
							design.group,
							[
								Forms.field(
									{
										label: Engine.const("Project name"),
										required: Bool.True,
										feedback: step1_check.map(
											|c| match c.errors().find_first(|e| e.field == "project") {
												Ok(err) => Invalid(err.message)
												Err(_) => Success("Valid project name")
											},
										),
									},
									Ui.text_field(
										project_sig,
										{
											label: "Wizard project name",
											label_visibility: AccessibleOnly,
											on_input: Engine.handle(
												|v| [
													cells.wizard_project.set(v),
													cells.wizard_undo.update(|u| u.push("Edit project name", v)),
												],
											),
										},
									),
								),
								Ui.hstack(
									design.row,
									[
										Ui.button(
											"Undo name",
											{
												emphasis: Subtle,
												enabled: undo_sig.map(|u| u.can_undo()),
												on_press: Engine.handle_by(
													undo_sig,
													|u, _| {
														next = u.undo()
														[cells.wizard_undo.set(next), cells.wizard_project.set(next.current())]
													},
												),
											},
										),
										Ui.button(
											"Redo name",
											{
												emphasis: Subtle,
												enabled: undo_sig.map(|u| u.can_redo()),
												on_press: Engine.handle_by(
													undo_sig,
													|u, _| {
														next = u.redo()
														[cells.wizard_undo.set(next), cells.wizard_project.set(next.current())]
													},
												),
											},
										),
									],
								),
							],
						),
					},
					Forms.WizardStep.{
						key: "step-budget",
						title: "Budget",
						status: step2_valid.map(|ok| if (ok) Completed else Error),
						body: || Forms.number_box(
							budget_sig,
							{
								label: Engine.const("Monthly allocation"),
								kind: Int,
								min: Engine.const(Number(IntVal(100))),
								max: Engine.const(Number(IntVal(100000))),
								on_change: Engine.handle(|v| [cells.wizard_budget.set(v)]),
							},
						),
					},
					Forms.WizardStep.{
						key: "step-review",
						title: "Review",
						status: Engine.const(Active),
						body: || Ui.vstack(
							design.tight,
							[
								Ui.text_with(project_sig.map(|p| "Workspace: ${p}"), design.label_strong),
								Ui.text_with(
									budget_sig.map(|b| "Allocation: ${Forms.format_number_selection(b, Grouped, Forms.LocaleNumberSpec.en_us)} credits"),
									design.caption,
								),
							],
						),
					},
				],
				active_step: step_sig,
				on_step_change: Engine.handle(|idx| [cells.wizard_step.set(idx)]),
				on_finish: Engine.handle_by(
					project_sig,
					|proj, _| [
						cells.wizard_status.set("Provisioned workspace: ${proj}."),
						push_toast("Workspace provisioned", "Created ${proj} via Forms.wizard.", Success),
						announce_polite("Provisioned workspace ${proj}"),
					],
				),
			}),
			Ui.status_text(cells.wizard_status.signal(), { text: design.caption }),
		],
	)
}

# --- 3. Text & Pickers + Forms Suite ---

text_pickers_page : () -> Elem(Engine.StoreRoot(_))
text_pickers_page = || {
	passphrase = cells.passphrase.signal()
	appearance = cells.appearance.signal()
	release_date = cells.release_date.signal()
	deploy_time = cells.deploy_time.signal()
	owner_email = cells.forms_owner_email.signal()
	phone_sig = cells.forms_phone.signal()
	sku_sig = cells.forms_sku.signal()
	date_range_sig = cells.forms_date_range.signal()

	token_summary = appearance.map(
		|a| {
			theme = GalleryData.resolved_theme(a)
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
	email_feedback = owner_email.map(
		|em|
			if em.trim().is_empty() {
				Invalid("Owner email is required")
			} else if em.contains("@") and em.contains(".") {
				Success("Verified domain email")
			} else {
				Warning("Include a domain like @fluent.example")
			},
	)
	range_summary = date_range_sig.map(
		|sel| match sel {
			Range(r) => "Selected window: ${r.start.to_iso()} to ${r.end.to_iso()} (${r.days().to_str()} days)"
			NoRange => "No date range selected"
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
			Ui.grid(
				design.section_grid,
				[
					card(
						"Forms Field & Masked Input",
						"Forms.field with horizontal labels, required markers, 4-tone Check feedback, and Forms.masked_text_field.",
						[
							Forms.field(
								{
									label: Engine.const("Owner email"),
									label_placement: Left(108),
									required: Bool.True,
									help: Engine.const("Used for release notifications"),
									feedback: email_feedback,
								},
								Forms.text_field(
									owner_email,
									{
										label: Engine.const("Owner email"),
										label_visibility: AccessibleOnly,
										clearable: Bool.True,
										max_length: MaxChars(64),
										show_counter: Bool.True,
										on_input: Engine.handle(|v| [cells.forms_owner_email.set(v)]),
									},
								),
							),
							Ui.grid(
								design.section_grid,
								[
									Forms.masked_text_field(
										phone_sig,
										{
											label: Engine.const("Support phone"),
											pattern: Forms.mask_us_phone,
											on_change: Engine.handle(|v| [cells.forms_phone.set(v)]),
										},
									),
									Forms.masked_text_field(
										sku_sig,
										{
											label: Engine.const("Release SKU"),
											pattern: Forms.mask_sku,
											on_change: Engine.handle(|v| [cells.forms_sku.set(v)]),
										},
									),
								],
							),
							Ui.text_with(
								{ p: phone_sig, s: sku_sig }.Signal.map(|v| "Masked raw: phone=${v.p} · sku=${v.s}"),
								design.mono_caption,
							),
						],
					),
					card(
						"Searchable Choice, Tags & Date Range",
						"Forms.auto_suggest_box, searchable_combo_box, tag_picker, and date_range_picker.",
						[
							Forms.auto_suggest_box({
								label: Engine.const("Control lookup"),
								value: cells.forms_suggest.signal(),
								source: Local({ options: Engine.const(GalleryData.control_lookup_options) }),
								on_input: Engine.handle(|q| [cells.forms_suggest.set(q)]),
								on_submit: Engine.handle(
									|ev| match ev {
										SubmittedText(q) => [cells.forms_suggest_chosen.set("Query: ${q}")]
										ChosenOption(opt) => [cells.forms_suggest.set(opt.label), cells.forms_suggest_chosen.set("Selected control: ${opt.label}")]
									},
								),
							}),
							Ui.grid(
								design.section_grid,
								[
									Forms.searchable_combo_box({
										label: Engine.const("Studio region"),
										selected: cells.forms_region.signal(),
										source: Local({ options: Engine.const(GalleryData.region_lookup_options) }),
										on_select: Engine.handle(|sel| [cells.forms_region.set(sel)]),
									}),
									Forms.date_range_picker({
										label: Engine.const("Sprint window"),
										value: date_range_sig,
										today: Engine.const(initial_range_parsed.end),
										on_change: Engine.handle(|rng| [cells.forms_date_range.set(rng)]),
									}),
								],
							),
							Forms.tag_picker({
								label: Engine.const("Capability tags"),
								selected: cells.forms_tags.signal(),
								source: Local({ options: Engine.const(GalleryData.tag_lookup_options) }),
								on_change: Engine.handle(|tags| [cells.forms_tags.set(tags)]),
							}),
							Ui.text_with(range_summary, design.mono_caption),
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
	metrics_sort = cells.metrics_grid.signal().map(|ctrl| ctrl.sort_spec())
	tree_grid_nodes = cells.tree_grid_expanded.signal().map(GalleryData.project_tree_grid)
	queue_sig = cells.priority_queue.signal()
	anchored_open = cells.anchored_open.signal()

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
						"Virtualized ListView; click any column header to sort.",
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
				"Virtualized DataGrid with PinLeft Component column, multi-sort, CustomCell coverage bars, inline Score editing, and sticky totals.",
				[
					Ui.hstack(
						{ spacing: 10, align: Center, justify: SpaceBetween },
						[
							Engine.element(
								"prim-text",
								[
									Engine.test_id("csv-export-status"),
									Engine.attr("text-style", "caption"),
									Engine.attr("color", "@text.secondary"),
								],
								[Engine.text_s(cells.csv_export_status.signal())],
							),
							Ui.button(
								"Export CSV...",
								{
									on_press: Engine.handle_by(
										cells.metrics.signal(),
										|tbl, _| {
											rows = tbl.to_list().map(|entry| entry.row)
											[
												cells.csv_export_payload.set(GalleryData.metrics_to_csv(rows)),
												cells.csv_export_seq.update(|n| n + 1),
											]
										},
									),
									emphasis: Subtle,
									icon: Engine.const(IconGlyph(Download)),
								},
							),
						],
					),
					FluentDataGrid.data_grid({
						id: "gallery",
						label: "Component quality metrics",
						controller: cells.metrics_grid,
						source: TableSource({
							table: cells.metrics,
							query: metrics_sort,
							plan: |terms| { keep: |_, _| Bool.True, sort: |_, row| GalleryData.metric_sort_key(row, terms) },
							row_key: U64.to_str,
						}),
						visible_rows: 5,
						density: Compact,
						resizable_columns: Bool.True,
						reorderable_columns: Bool.True,
						columns: [
							{
								key: "component",
								heading: "Component",
								width: Fill,
								sortable: Bool.True,
								reorderable: Bool.True,
								pin: PinLeft,
								cell: TextCell({ value: |_, row| row.signal().map(|m| m.component) }),
								summary: Summary(Engine.const("5 controls (pinned)")),
							},
							{
								key: "group",
								heading: "Category",
								width: Fixed(116),
								sortable: Bool.True,
								reorderable: Bool.True,
								cell: TextCell({
									value: |_, row| row.signal().map(|m| m.group),
									tone: Tone(|_, _| Engine.const(Secondary)),
								}),
								summary: Summary(Engine.const("All groups")),
							},
							{
								key: "score",
								heading: "Score",
								width: Fixed(88),
								align: End,
								numerals: Tabular,
								sortable: Bool.True,
								reorderable: Bool.True,
								cell: TextCell({
									value: |_, row| row.signal().map(|m| m.score.to_str()),
									presentation: Presentation(|_, row| row.signal().map(|m| GalleryData.heat_presentation(m.score))),
									feedback: Feedback(|_, row| row.signal().map(|m| m.feedback)),
								}),
								editor: TextEditor({
									on_commit: |_, row| row.set_value(|m, draft| GalleryData.apply_metric_edit(m, { draft: draft })),
								}),
								summary: Summary(Engine.const("0-100")),
							},
							{
								key: "coverage",
								heading: "Coverage",
								width: Fixed(136),
								align: End,
								numerals: Tabular,
								cell: CustomCell(
									|_, row| Ui.hstack(
										design.row,
										[
											Ui.progress_bar(
												row.signal().map(|m| Determinate({ completed: m.coverage_pct, total: 100 })),
												{ label: row.signal().map(|m| "${m.component} coverage"), height: 4 },
											),
											Ui.text_with(row.signal().map(|m| m.coverage), design.mono_caption),
										],
									),
								),
								summary: Summary(Engine.const("Avg 90.2%")),
							},
							{
								key: "health",
								heading: "Health",
								width: Fixed(114),
								cell: TextCell({
									value: |_, row| row.signal().map(|m| GalleryData.health_label(m.score)),
									tone: Tone(|_, row| row.signal().map(|m| GalleryData.health_tone(m.score))),
									presentation: Presentation(|_, _| Engine.const(Pill)),
								}),
								summary: Summary(Engine.const("Healthy")),
							},
						],
					}),
				],
			),
			Ui.grid(
				design.section_grid,
				[
					card(
						"Multi-Column TreeGrid",
						"Virtualized Ui.tree_grid with sticky columns and expandable branches.",
						[
							Ui.tree_grid(
								{
									label: "Design system hierarchy",
									visible_rows: 5,
									density: Compact,
									columns: [
										{ key: "name", heading: "Module", width: Fill },
										{ key: "kind", heading: "Kind", width: Fixed(82) },
										{ key: "status", heading: "Metric", width: Fixed(96) },
									],
									selected: cells.tree_grid_selected.signal(),
									on_select: Engine.handle(|sel| [cells.tree_grid_selected.set(sel)]),
									on_expand: Engine.handle(
										|ev| [
											cells.tree_grid_expanded.update(
												|open| match ev.expansion {
													Expanded => open.insert(ev.key)
													Collapsed => open.remove(ev.key)
												},
											),
										],
									),
								},
								tree_grid_nodes,
							),
						],
					),
					card(
						"In-Scene Drag-Reorder & Anchored Flyout",
						"Drag rows to reorder palette priority via Advanced.Primitives.draggable/drop_zone, or open a coordinate-anchored flyout.",
						[
							Ui.vstack(
								design.tight,
								[
									Engine.each(
										queue_sig.map(|items| Engine.Rows.distinct(items, |item| item.key)),
										|row| {
											it = row.item()
											src_id = it.map(|i| "queue-src-${i.key}")
											dst_id = it.map(|i| "queue-dst-${i.key}")
											Engine.element(
												"prim-box",
												[
													Engine.attr("layout-dir", "column"),
													Engine.attr("layout-w", "100%"),
													Engine.test_id_s(src_id),
													Engine.attr_s("drag-source", it.map(|i| i.key)),
													Engine.attr("drag-channel", "palette-queue"),
													Engine.attr("drag-axis", "y"),
													Engine.attr("drag-ghost", "pill:Palette item"),
												],
												[
													Engine.element(
														"prim-box",
														[
															Engine.attr("layout-dir", "column"),
															Engine.attr("layout-w", "100%"),
															Engine.test_id_s(dst_id),
															Engine.attr_s("drop-zone", it.map(|i| i.key)),
															Engine.attr("drop-accepts", "palette-queue"),
															Engine.attr("drop-axis", "y"),
															Engine.on(
																"drop",
																Engine.handle(
																	|payload| match payload.split_on("\u(0000)") {
																		[source_key, target_key, _, place_s] => {
																			placement = if (place_s == "before") Before else if (place_s == "inside") Inside else After
																			[
																				cells.priority_queue.update(
																					|items| GalleryData.reorder_queue(items, source_key, target_key, placement),
																				),
																				cells.queue_status.set(
																					"Moved ${source_key} ${
																						match placement {
																							Before => "before"
																							_ => "after"
																						}
																					} ${target_key}.",
																				),
																			]
																		}
																		_ => []
																	},
																),
															),
														],
														[
															Ui.panel(
																design.inset_box,
																Ui.hstack(
																	design.row_between,
																	[
																		Ui.hstack(
																			design.row,
																			[
																				Ui.icon({ glyph: Engine.const(Menu), size: 12, tone: Engine.const(Secondary) }),
																				Ui.text_with(it.map(|i| i.label), design.label_strong),
																			],
																		),
																		Ui.badge(it.map(|i| i.hex), { tone: Engine.const(Accent) }),
																	],
																),
															),
														],
													),
												],
											)
										},
									),
								],
							),
							Ui.text_with(
								queue_sig.map(|items| "Queue order: ${Str.join_with(items.map(|i| i.key), " > ")}"),
								design.mono_caption,
							),
							Ui.hstack(
								design.row_between,
								[
									Ui.status_text(cells.queue_status.signal(), { text: design.caption }),
									Ui.hstack(
										design.row,
										[
											Ui.text_with(
												anchored_open.map(|o| if (o) "Flyout: Open" else "Flyout: Closed"),
												design.mono_caption,
											),
											Ui.button(
												"Open anchored flyout",
												{
													emphasis: Subtle,
													on_press: Engine.handle(|_| [cells.anchored_open.update(|o| !o)]),
												},
											),
										],
									),
								],
							),
							Ui.anchored_flyout(
								{
									open: anchored_open,
									anchor: Engine.const(Ui.AnchorRect.{ x: 760.0, y: 420.0, w: 120.0, h: 32.0 }),
									on_dismiss: Engine.handle(|_| [cells.anchored_open.set(Bool.False)]),
									space: WindowSpace,
									placement: TopEnd,
									label: Engine.const("Palette queue details"),
								},
								Ui.vstack(
									design.tight,
									[
										Ui.text_with("Ui.anchored_flyout", design.label_strong),
										Ui.text_with("Positioned directly at window coordinates via overlay-anchor-rect.", design.caption),
									],
								),
							),
						],
					),
				],
			),
		],
	)
}

# --- 5. Layout & Navigation + Dashboard Executive Widgets ---

layout_page : () -> Elem(Engine.StoreRoot(_))
layout_page = || {
	u_tab = cells.underline_tab.signal()
	s_tab = cells.segmented_tab.signal()
	doc_tabs = cells.doc_tabs.signal()
	doc_sel = cells.doc_selected.signal()
	timeframe = cells.dash_timeframe.signal()
	chips = cells.dash_chips.signal()
	page_num = cells.dash_page.signal()

	Ui.vstack(
		design.card_stack,
		[
			card(
				"Dashboard KPI Cards, Stat Strip & Gauges",
				"Executive Dashboard.{kpi_card, stat_strip, gauge, segmented_control, chip_group, pagination_bar} widgets.",
				[
					Dashboard.stat_strip({
						items: [
							{ key: "s1", label: Engine.const("Base grid"), value: Engine.const("4 DIP") },
							{ key: "s2", label: Engine.const("Card radius"), value: Engine.const("8 DIP") },
							{ key: "s3", label: Engine.const("Frame rate"), value: Engine.const("60 FPS") },
							{ key: "s4", label: Engine.const("Theme contrast"), value: Engine.const("7.4:1 AA") },
						],
					}),
					Ui.grid(
						design.kpi_grid,
						[
							Dashboard.kpi_card({
								label: Engine.const("Fluent 2 Controls"),
								value: Engine.const("42 ready"),
								delta: Engine.const(Delta({ text: "+14 in 0.4.0", direction: Up, sentiment: Positive })),
								comparison: Engine.const("Roc UI + DComp"),
							}),
							Dashboard.kpi_card({
								label: Engine.const("Frame Budget"),
								value: Engine.const("4.1 ms"),
								delta: Engine.const(Delta({ text: "-18% vs 0.3", direction: Down, sentiment: Positive })),
								comparison: Engine.const("p95 render time"),
							}),
							Dashboard.gauge({
								value: Engine.const(0.94),
								label: Engine.const("UIA Parity"),
								value_text: Engine.const("94%"),
								caption: Engine.const("Ring gauge"),
								shape: Ring,
							}),
							Dashboard.gauge({
								value: Engine.const(0.86),
								label: Engine.const("Coverage"),
								value_text: Engine.const("86%"),
								caption: Engine.const("Semi-circle"),
								shape: SemiCircle,
							}),
						],
					),
					Ui.hstack(
						design.row_between,
						[
							Dashboard.segmented_control(
								{
									label: Engine.const("Telemetry window"),
									selected: timeframe,
									on_select: Engine.handle(|k| [cells.dash_timeframe.set(k)]),
								},
								[
									{ key: "1h", label: Engine.const("1H") },
									{ key: "24h", label: Engine.const("24H") },
									{ key: "7d", label: Engine.const("7D") },
								],
							),
							Dashboard.chip_group(
								{
									label: Engine.const("Active capabilities"),
									on_clear_all: ClearAll(
										Engine.handle(|_| [cells.dash_chips.update(|cs| cs.map(|c| { ..c, selected: Bool.False }))]),
									),
								},
								[
									Dashboard.chip({
										label: Engine.const("Mica"),
										variant: Filter({
											selected: chips.map(|cs| cs.any(|c| c.key == "mica" and c.selected)),
											on_toggle: Engine.handle(|on| [cells.dash_chips.update(|cs| cs.map(|c| if (c.key == "mica") { ..c, selected: on } else c))]),
										}),
									}),
									Dashboard.chip({
										label: Engine.const("Rounded"),
										variant: Filter({
											selected: chips.map(|cs| cs.any(|c| c.key == "rounded" and c.selected)),
											on_toggle: Engine.handle(|on| [cells.dash_chips.update(|cs| cs.map(|c| if (c.key == "rounded") { ..c, selected: on } else c))]),
										}),
									}),
									Dashboard.chip({ label: Engine.const("Per-Monitor DPI"), variant: Static(Accent) }),
								],
							),
						],
					),
					Dashboard.pagination_bar({
						page: page_num,
						page_size: Engine.const(6),
						total_items: Engine.const(42),
						on_page_change: Engine.handle(|p| [cells.dash_page.set(p)]),
					}),
				],
			),
			Ui.grid(
				design.section_grid,
				[
					card(
						"Tabs — Underline & Segmented",
						"Underline, segmented, and closable Document Fluent tabs with icons, badges, and dirty dot.",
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
							doc_workspace_tabs(doc_tabs, doc_sel),
						],
					),
					card(
						"Toolbar & Expander",
						"Command toolbar with separator and collapsible settings accordion.",
						[
							Ui.toolbar(
								{ label: "Document commands" },
								[
									Ui.toolbar_button(
										"New",
										{
											key: "new",
											icon: Engine.const(IconGlyph(Add)),
											tooltip: Engine.const("Create a new document tab"),
											on_press: Engine.handle_by(
												cells.doc_counter.signal(),
												|n, _| {
													key = "doc-${n.to_str()}"
													title = "Scratch-${n.to_str()}.roc"
													[
														cells.doc_counter.set(n + 1),
														cells.doc_tabs.update(
															|ts| ts.append({
																key,
																title,
																dirty: Bool.True,
																summary: "Newly created Fluent document tab #${n.to_str()}.",
															}),
														),
														cells.doc_selected.set(key),
														cells.toolbar_status.set("Created ${title}."),
													]
												},
											),
										},
									),
									Ui.toolbar_button(
										"Save",
										{
											key: "save",
											icon: Engine.const(IconGlyph(Save)),
											tooltip: Engine.const("Save active document tab and clear unsaved indicator"),
											on_press: Engine.handle_by(
												{ tabs: doc_tabs, sel: doc_sel }.Signal,
												|s, _| {
													(next_tabs, saved) = save_doc_tab(s.tabs, s.sel)
													status = match saved {
														Ok(title) => "Saved ${title}."
														Err(NoActiveTab) => "No active document tab to save."
													}
													[cells.doc_tabs.set(next_tabs), cells.toolbar_status.set(status)]
												},
											),
										},
									),
									Ui.toolbar_separator(),
									Ui.toolbar_button(
										"Refresh",
										{
											key: "refresh",
											icon: Engine.const(IconGlyph(Refresh)),
											tooltip: Engine.const("Refresh preview counter and clear transient status"),
											on_press: Engine.handle_by(
												cells.toolbar_refreshes.signal(),
												|count, _| {
													next = count + 1
													[
														cells.toolbar_refreshes.set(next),
														cells.copy_feedback.set(""),
														cells.toolbar_status.set("Refreshed preview (#${next.to_str()})."),
													]
												},
											),
										},
									),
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
			card(
				"Nested SplitPane & FileDropTarget",
				"Resizable two-pane container with a native Explorer drop zone.",
				[
					Ui.grid(
						design.section_grid,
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
				],
			),
		],
	)
}

# --- 6. Status & Overlays ---

status_overlays_page : () -> Elem(Engine.StoreRoot(_))
status_overlays_page = || {
	progress = cells.progress_value.signal()
	spinning = cells.progress_spinning.signal()
	tip_open = cells.teaching_tip_open.signal()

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
								|| Ui.link(
									"Restore informational banner",
									{
										on_press: Engine.handle(
											|_| [
												cells.info_banner_open.set(Bool.True),
												announce_polite("Restored informational banner"),
											],
										),
									},
								),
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
						"Dropdown menu button, right-click context menu, rich tooltip, teaching tip, passive toasts, and modal ContentDialog.",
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
											MenuAction({ key: "iris", label: Engine.const("Switch to Iris"), shortcut: "Ctrl+1", on_select: Engine.handle_by(cells.appearance.signal(), |cur, _| apply_theme(cur.theme, "iris").concat([cells.overlay_status.set("Menu: Applied Iris theme."), announce_polite("Applied Iris theme")])) }),
											MenuAction({ key: "forest", label: Engine.const("Switch to Forest"), shortcut: "Ctrl+2", on_select: Engine.handle_by(cells.appearance.signal(), |cur, _| apply_theme(cur.theme, "forest").concat([cells.overlay_status.set("Menu: Applied Forest theme."), announce_polite("Applied Forest theme")])) }),
											MenuSeparator,
											MenuAction({ key: "reset", label: Engine.const("Reset to Windows 11 Default"), on_select: Engine.handle(|_| [cells.appearance.set(initial_appearance), cells.toasts.update(|q| q.dismiss_action("undo-theme")), cells.overlay_status.set("Menu: Restored Windows 11 Default."), announce_polite("Restored Windows 11 Default theme")]) }),
										],
									),
									Ui.button(
										"Push Success Toast",
										{
											emphasis: Standard,
											on_press: Engine.handle(
												|_| [
													push_toast("Tokens synchronized", "Applied Fluent 2 tokens across surfaces.", Success),
													cells.overlay_status.set("Pushed passive Success toast."),
													announce_polite("Tokens synchronized"),
												],
											),
										},
									),
									Ui.button(
										"Trigger Critical Alert",
										{
											emphasis: Critical,
											on_press: Engine.handle(
												|_| [
													cells.critical_alert_text.set("Alert: Contrast check failed on custom override."),
													push_toast("Contrast violation", "Override contrast dropped below 4.5:1.", Critical),
													announce_assertive("Contrast violation: override dropped below 4.5 to 1"),
												],
											),
										},
									),
								],
							),
							Ui.hstack(
								design.row,
								[
									Dashboard.rich_tooltip(
										{
											title: Engine.const("Fluent 2 Rich Tooltip"),
											description: Engine.const("Structured title, body copy, and keyboard shortcut hint."),
											shortcut: "Ctrl+K",
										},
										Ui.badge("Hover for RichTooltip", { tone: Engine.const(Accent) }),
									),
									Dashboard.teaching_tip(
										{
											open: tip_open,
											on_close: Engine.handle(|_| [cells.teaching_tip_open.set(Bool.False)]),
											title: Engine.const("Try Ctrl+K Command Palette"),
											subtitle: Engine.const("Jump to any category, theme, or density preset without leaving the keyboard."),
											primary_action: Action({
												label: "Open Palette",
												on_press: Engine.handle(|_| [cells.teaching_tip_open.set(Bool.False), cells.palette_open.set(Bool.True)]),
											}),
										},
										Ui.button(
											"Toggle TeachingTip",
											{
												emphasis: Subtle,
												on_press: Engine.handle_by(
													tip_open,
													|was_open, _| [
														cells.teaching_tip_open.set(!was_open),
														cells.overlay_status.set(if (was_open) "Closed TeachingTip." else "Opened TeachingTip."),
													],
												),
											},
										),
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
							Ui.status_text(cells.critical_alert_text.signal(), { announcement: Assertive, text: { style: Caption, tone: CriticalText } }),
						],
					),
				],
			),
			Ui.grid(
				design.section_grid,
				[
					card(
						"Skeleton Loading States",
						"Dashboard.skeleton shimmer placeholders aligned with Fluent 2 card geometry.",
						[
							loading_sample(TextBlock({ lines: 3, last_line_pct: 65 })),
							loading_sample(KpiCardPlaceholder),
						],
					),
					card(
						"Empty State Surface",
						"Dashboard.empty_state with icon, clear copy, and primary recovery action.",
						[
							Dashboard.empty_state({
								title: Engine.const("No pending overrides"),
								description: Engine.const("Every control is inheriting the active Fluent 2 theme cleanly."),
								icon: Check,
								primary_action: Ui.button(
									"Open Inspector",
									{
										emphasis: Accent,
										on_press: Engine.handle(|_| [cells.inspector_open.set(Bool.True)]),
									},
								),
							}),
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
			size: Standard,
			dismiss_on_outside: Bool.True,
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
								on_press: Engine.handle(
									|_| [
										cells.dialog_open.set(Bool.False),
										cells.overlay_status.set("Applied Fluent 2 preset from ContentDialog."),
										push_toast("Preset applied", "Updated active Fluent 2 preset.", Success),
										announce_polite("Applied Fluent 2 preset"),
									],
								),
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

# --- 7. Graphics & Surfaces + Charts & Format ---

commit_viewport : Try(Canvas.ViewportChange, Canvas.ViewportDecodeError), Canvas.Viewport -> Canvas.Viewport
commit_viewport = |change, current| match change {
	Ok(preview) => preview.viewport
	Err(_) => current
}

graphics_page : () -> Elem(Engine.StoreRoot(_))
graphics_page = || {
	viewport = cells.canvas_view.signal()
	selected_id = cells.canvas_selected.signal()
	selected_node = selected_id.map(GalleryData.find_canvas_node)
	nodes = GalleryData.canvas_nodes
	locale_key = cells.chart_locale.signal()
	fmt_readouts = locale_key.map(GalleryData.format_demo_readouts)
	vis = cells.chart_visibility.signal()

	band_gradient = Engine.const(
		Gradient(
			Linear({
				angle_deg: 135.0,
				stops: [
					Canvas.token_stop("@viz.1*0.30", 0.0),
					Canvas.token_stop("@viz.2*0.16", 0.55),
					Canvas.token_stop("@viz.1*0.03", 1.0),
				],
			}),
		),
	)
	bars_gradient = Engine.const(
		Gradient(
			Linear({
				angle_deg: 90.0,
				stops: [
					Canvas.token_stop("@viz.1*0.85", 0.0),
					Canvas.token_stop("@viz.1*0.24", 1.0),
				],
			}),
		),
	)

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
				"Host-resolved @viz.* token canvas — zero Roc turns on Light/Dark theme flip. Drag to pan, Ctrl+wheel to zoom, click any node.",
				[
					Canvas.view(
						{
							description: Described({ label: Engine.const("Fluent 2 rendering pipeline"), details: Engine.const(Details("Four interactive architecture nodes over @viz.* gradient elevation bars")) }),
							width: Fill,
							height: Fixed(260),
							world: Engine.const(Canvas.world_rect(0.0, 0.0, 780.0, 260.0)),
							fit: Fill,
							test_id: "fluent-canvas",
							interaction: Interactive({
								viewport,
								motion: Animate({ duration_ms: 250, ease: EaseOut }),
								on_viewport: Handle(Engine.handle(|change| [cells.canvas_view.update(|cur| commit_viewport(change, cur))])),
								zoom: Zoom({ min: 0.75, max: 6.0 }),
								pan: Pan(Unbounded),
								wheel: CtrlWheelZooms,
								inertia: Bool.False,
								on_mark: Handle(on_mark),
							}),
						},
						[
							{
								key: "paper",
								kind: Rects({ x: Engine.const([-10000.0]), y: Same(Engine.const(-10000.0)), w: Same(Engine.const(20000.0)), h: Same(Engine.const(20000.0)) }),
								fill: Same(Engine.const(Token("@viz.paper"))),
							},
							{
								key: "hero-gradient",
								kind: Rects({ x: Engine.const([16.0]), y: Same(Engine.const(16.0)), w: Same(Engine.const(748.0)), h: Same(Engine.const(228.0)) }),
								fill_gradient: FillGradient(band_gradient),
							},
							{
								key: "grid-h",
								kind: Lines({
									x: Engine.const([24.0, 756.0, 24.0, 756.0, 24.0, 756.0]),
									y: Engine.const([70.0, 70.0, 140.0, 140.0, 210.0, 210.0]),
									runs: Engine.const([2, 2, 2]),
								}),
								stroke: Same(Engine.const(Token("@viz.gridline"))),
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
								fill_gradient: FillGradient(bars_gradient),
							},
							{
								key: "edges",
								kind: Lines({
									x: Engine.const([110.0, 295.0, 485.0, 670.0]),
									y: Engine.const([120.0, 80.0, 140.0, 95.0]),
									runs: Engine.const([4]),
								}),
								stroke: Same(Engine.const(Token("@viz.axis"))),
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
								stroke: Same(Engine.const(Token("@viz.1"))),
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
								fill: Same(Engine.const(Token("@viz.1"))),
								stroke: Same(Engine.const(Token("@viz.paper"))),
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
								fill: Same(Engine.const(Token("@viz.label"))),
							},
							{
								key: "hud-title",
								kind: Labels({
									x: Engine.const([26.0]),
									y: Engine.const([28.0]),
									text: Engine.const(["Direct2D Retained Scene · @viz.* Host Tokens + Interactive Viewport"]),
									font_size: Same(Engine.const(11.0)),
									anchor: Left,
								}),
								fill: Same(Engine.const(Token("@viz.label"))),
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
			card(
				"Micro-Charts & Format Readouts",
				"Charts.{sparkline, spark_bar, bullet_chart} paired with synchronous Format locale formatting.",
				[
					Ui.grid(
						design.section_grid,
						[
							Ui.vstack(
								design.group,
								[
									Ui.hstack(
										design.row_between,
										[
											Ui.text_with("Frame Rate Sparkline", design.label_strong),
											Charts.sparkline({
												values: Engine.const(GalleryData.spark_fps_values),
												curve: MonotoneX,
												reference_value: Ref(60.0),
											}),
										],
									),
									Ui.hstack(
										design.row_between,
										[
											Ui.text_with("Frame Time Bars (ms)", design.label_strong),
											Charts.spark_bar({
												values: Engine.const(GalleryData.spark_frame_ms),
												highlight_max: Bool.True,
											}),
										],
									),
									Ui.vstack(
										design.tight,
										[
											Ui.text_with("Quality Target Bullet Chart", design.label_strong),
											Charts.bullet_chart({
												value: Engine.const(92.0),
												target: Engine.const(95.0),
												ranges: [60.0, 85.0, 100.0],
												label: Engine.const("Quality score vs 95 target"),
											}),
										],
									),
								],
							),
							Ui.vstack(
								design.group,
								[
									Ui.combo_box(
										{
											label: "Format locale",
											selected: locale_key.map(|k| Selected(k)),
											on_select: Engine.handle(
												|sel| match sel {
													Selected(key) => [cells.chart_locale.set(key)]
													NoSelection => []
												},
											),
										},
										Ui.options([
											choice("en-US", "English (US)"),
											choice("de-DE", "Deutsch (DE)"),
											choice("ja-JP", "Japanese (JP)"),
										]),
									),
									Ui.text_with(
										fmt_readouts.map(|r| "Compact: ${r.compact_val} · Currency: ${r.currency_val}"),
										design.mono,
									),
									Ui.text_with(
										fmt_readouts.map(|r| "Delta: ${r.delta_val} · Size: ${r.bytes_val} · Build: ${r.duration_val}"),
										design.mono_caption,
									),
								],
							),
						],
					),
				],
			),
			card(
				"Core Analytical Charts",
				"Charts.{line_chart, bar_chart, donut_chart} adapting across Light, Dark, and all gallery themes.",
				[
					Charts.legend({
						items: Engine.const([
							{ key: "dcomp", label: "DirectComposition", token: "@viz.1" },
							{ key: "legacy", label: "Legacy GDI", token: "@viz.2" },
						]),
						visibility: vis,
						on_toggle: Engine.handle(|key| [cells.chart_visibility.update(|v| v.toggle(key))]),
					}),
					Ui.grid(
						design.chart_grid,
						[
							Ui.panel(
								design.inset_box,
								Ui.vstack(
									design.tight,
									[
										Ui.text_with("Render Throughput (LineChart)", design.label_strong),
										Charts.line_chart({
											series: Engine.const(GalleryData.throughput_line_series),
											description: Described({ label: Engine.const("Render throughput trend") }),
											curve: MonotoneX,
											visibility: vis,
											height: Fixed(180),
										}),
									],
								),
							),
							Ui.panel(
								design.inset_box,
								Ui.vstack(
									design.tight,
									[
										Ui.text_with("Controls vs Specs (BarChart)", design.label_strong),
										Charts.bar_chart({
											categories: Engine.const(GalleryData.bar_categories),
											series: Engine.const(GalleryData.bar_series),
											description: Described({ label: Engine.const("Controls and specs by category") }),
											show_value_labels: Bool.True,
											height: Fixed(180),
										}),
									],
								),
							),
							Ui.panel(
								design.inset_box,
								Ui.vstack(
									design.tight,
									[
										Ui.text_with("Platform Mix (DonutChart)", design.label_strong),
										Charts.donut_chart({
											slices: Engine.const(GalleryData.donut_slices),
											description: Described({ label: Engine.const("Platform architecture mix") }),
											center_kpi: CenterKpi({ value: Engine.const("68%"), caption: Engine.const("Roc UI") }),
											height: Fixed(180),
										}),
									],
								),
							),
						],
					),
				],
			),
		],
	)
}

doc_tab_glyph : Str -> Ui.Glyph
doc_tab_glyph = |key| match key {
	"doc-shell" => Settings
	"doc-charts" => Star
	_ => File
}

close_doc_tab : List(GalleryData.DocTab), Str, Str -> (List(GalleryData.DocTab), Str)
close_doc_tab = |tabs, selected, target| {
	var $kept = List.with_capacity(tabs.len())
	var $removed_idx = tabs.len()
	var $i = 0.U64
	for tab in tabs {
		if tab.key == target {
			$removed_idx = $i
		} else {
			$kept = $kept.append(tab)
		}
		$i = $i + 1
	}
	next_selected =
		if selected != target {
			selected
		} else if $kept.is_empty() {
			""
		} else {
			fallback_idx = $removed_idx.min($kept.len() - 1)
			match $kept.get(fallback_idx) {
				Ok(tab) => tab.key
				Err(_) => ""
			}
		}
	($kept, next_selected)
}

## Clear the dirty flag on the active document tab and return its title.
save_doc_tab : List(GalleryData.DocTab), Str -> (List(GalleryData.DocTab), Try(Str, [NoActiveTab]))
save_doc_tab = |tabs, selected| {
	initial_saved : Try(Str, [NoActiveTab])
	initial_saved = Err(NoActiveTab)
	var $saved = initial_saved
	var $updated = List.with_capacity(tabs.len())
	for tab in tabs {
		if tab.key == selected {
			$saved = Ok(tab.title)
			$updated = $updated.append({ ..tab, dirty: Bool.False })
		} else {
			$updated = $updated.append(tab)
		}
	}
	($updated, $saved)
}

doc_workspace_tabs : Signal(Engine.StoreRoot(_), List(GalleryData.DocTab)), Signal(Engine.StoreRoot(_), Str) -> Elem(Engine.StoreRoot(_))
doc_workspace_tabs = |doc_tabs, doc_sel| {
	has_tabs = doc_tabs.map(|ts| !ts.is_empty())
	add_tab_writes = |n, _| {
		key = "doc-${n.to_str()}"
		[
			cells.doc_counter.set(n + 1),
			cells.doc_tabs.update(
				|ts| ts.append({
					key,
					title: "Scratch-${n.to_str()}.roc",
					dirty: Bool.True,
					summary: "Newly created Fluent document tab #${n.to_str()}.",
				}),
			),
			cells.doc_selected.set(key),
		]
	}
	add_tab_click = Engine.handle_by(cells.doc_counter.signal(), add_tab_writes)
	add_tab_a11y = Engine.handle_by(cells.doc_counter.signal(), add_tab_writes)
	tab_strip = Engine.element(
		"prim-box",
		[
			Engine.attr("layout-dir", "row"),
			Engine.attr("layout-wrap", "wrap"),
			Engine.attr("layout-align", "center"),
			Engine.attr("layout-gap", "2"),
			Engine.attr("layout-w", "100%"),
			Engine.attr("border-color", "@stroke.divider"),
			Engine.attr("border-width", "0,0,1,0"),
			Engine.attr("spec-kind", "tabs"),
			Engine.attr("a11y-role", "tablist"),
			Engine.attr("a11y-name", "Document workspace"),
		],
		[
			Engine.each(
				doc_tabs.map(|ts| Engine.Rows.distinct(ts, |t| t.key)),
				|row| {
					tab = row.item()
					key_sig = tab.map(|t| t.key)
					title_sig = tab.map(|t| t.title)
					dirty_sig = tab.map(|t| t.dirty)
					is_sel = { k: key_sig, sel: doc_sel.lift_row() }.Signal.map(|s| s.k == s.sel)
					fg_rest = is_sel.map(|sel| if (sel) "@tab.selected.text" else "@tab.text")
					select_tab_click = Engine.handle_by(key_sig, |k, _| [cells.doc_selected.set(k)])
					select_tab_a11y = Engine.handle_by(key_sig, |k, _| [cells.doc_selected.set(k)])
					close_ctx = { key: key_sig, tabs: doc_tabs.lift_row(), sel: doc_sel.lift_row() }.Signal
					close_tab_writes = |s, _| {
						(next_tabs, next_sel) = close_doc_tab(s.tabs, s.sel, s.key)
						[cells.doc_tabs.set(next_tabs), cells.doc_selected.set(next_sel)]
					}
					close_tab_click = Engine.handle_by(close_ctx, close_tab_writes)
					close_tab_a11y = Engine.handle_by(close_ctx, close_tab_writes)
					Engine.element(
						"prim-box",
						[
							Engine.attr("layout-dir", "row"),
							Engine.attr("layout-align", "center"),
							Engine.attr("layout-min-h", "@size.tab-h"),
							Engine.attr("layout-pad", "2,4,2,8"),
							Engine.attr("layout-gap", "4"),
							Engine.attr("radius", "6"),
							Engine.attr("border-width", "1,1,0,1"),
							Engine.attr_s("fill", is_sel.map(|sel| if (sel) "@card.default" else "@subtle.transparent")),
							Engine.attr_s("hover-fill", is_sel.map(|sel| if (sel) "@card.default" else "@tab.hover.fill")),
							Engine.attr_s("border-color", is_sel.map(|sel| if (sel) "@stroke.card.default" else "@subtle.transparent")),
						],
						[
							Engine.element(
								"prim-box",
								[
									Engine.attr("layout-dir", "row"),
									Engine.attr("layout-align", "center"),
									Engine.attr("layout-gap", "6"),
									Engine.attr("cursor", "pointer"),
									Engine.attr("focusable", "true"),
									Engine.attr_s("spec-choice-key", key_sig),
									Engine.attr("a11y-role", "tab"),
									Engine.attr_s("a11y-name", title_sig),
									Engine.attr_s("a11y-selected", is_sel.map(|sel| if (sel) "true" else "false")),
									Engine.attr("a11y-actions", "click,focus"),
									Engine.on_click(select_tab_click),
									Engine.on("a11y-click", select_tab_a11y),
								],
								[
									Ui.icon({ glyph: key_sig.map(doc_tab_glyph), size: 14, tone: is_sel.map(|sel| if (sel) Primary else Secondary) }),
									Engine.element(
										"prim-text",
										[
											Engine.attr("text-style", "caption"),
											Engine.attr_s("color", fg_rest),
										],
										[Engine.text_s(title_sig)],
									),
									Engine.when(
										dirty_sig,
										|| Engine.element(
											"prim-box",
											[
												Engine.attr("layout-w", "6"),
												Engine.attr("layout-h", "6"),
												Engine.attr("radius", "3"),
												Engine.attr("fill", "@accent.default"),
											],
											[],
										),
										|| Ui.empty(),
									),
								],
							),
							Engine.element(
								"prim-box",
								[
									Engine.attr("layout-dir", "row"),
									Engine.attr("layout-align", "center"),
									Engine.attr("layout-justify", "center"),
									Engine.attr("layout-w", "22"),
									Engine.attr("layout-h", "22"),
									Engine.attr("radius", "4"),
									Engine.attr("fill", "@subtle.transparent"),
									Engine.attr("hover-fill", "@subtle.secondary"),
									Engine.attr("pressed-fill", "@subtle.tertiary"),
									Engine.attr("cursor", "pointer"),
									Engine.attr("focusable", "true"),
									Engine.attr("capture-pointer", "true"),
									Engine.attr("a11y-role", "button"),
									Engine.attr_s("a11y-name", title_sig.map(|t| "Close ${t}")),
									Engine.attr_s("tooltip", title_sig.map(|t| "Close ${t}")),
									Engine.attr("a11y-actions", "click,focus"),
									Engine.on_click(close_tab_click),
									Engine.on("a11y-click", close_tab_a11y),
								],
								[
									Engine.element(
										"prim-text",
										[
											Engine.attr("font-family", "Segoe Fluent Icons"),
											Engine.attr("font-size", "10"),
											Engine.attr("color", "@text.secondary"),
											Engine.attr("hover-color", "@text.primary"),
										],
										[Engine.text("\u(E711)")],
									),
								],
							),
						],
					)
				},
			),
			Engine.element(
				"prim-box",
				[
					Engine.attr("layout-dir", "row"),
					Engine.attr("layout-align", "center"),
					Engine.attr("layout-justify", "center"),
					Engine.attr("layout-w", "28"),
					Engine.attr("layout-h", "28"),
					Engine.attr("layout-margin", "0,0,0,4"),
					Engine.attr("radius", "4"),
					Engine.attr("fill", "@subtle.transparent"),
					Engine.attr("hover-fill", "@subtle.secondary"),
					Engine.attr("pressed-fill", "@subtle.tertiary"),
					Engine.attr("cursor", "pointer"),
					Engine.attr("focusable", "true"),
					Engine.attr("capture-pointer", "true"),
					Engine.attr("a11y-role", "button"),
					Engine.attr("a11y-name", "New tab"),
					Engine.attr("tooltip", "New tab"),
					Engine.attr("a11y-actions", "click,focus"),
					Engine.on_click(add_tab_click),
					Engine.on("a11y-click", add_tab_a11y),
				],
				[
					Engine.element(
						"prim-text",
						[
							Engine.attr("font-family", "Segoe Fluent Icons"),
							Engine.attr("font-size", "12"),
							Engine.attr("color", "@text.secondary"),
							Engine.attr("hover-color", "@text.primary"),
						],
						[Engine.text("\u(E710)")],
					),
				],
			),
		],
	)
	tab_body = Engine.element(
		"prim-box",
		[
			Engine.attr("layout-dir", "column"),
			Engine.attr("layout-align", "stretch"),
			Engine.attr("layout-w", "100%"),
			Engine.attr("a11y-role", "tabpanel"),
		],
		[
			Ui.panel(
				design.inset_box,
				Engine.when(
					has_tabs,
					|| Ui.text_with(
						{ sel: doc_sel, tabs: doc_tabs }.Signal.map(
							|s| match s.tabs.find_first(|t| t.key == s.sel) {
								Ok(tab) => "${tab.title}: ${tab.summary}"
								Err(_) => "Select a document tab (${s.tabs.len().to_str()} open)."
							},
						),
						design.caption,
					),
					|| Ui.hstack(
						design.row_between,
						[
							Ui.text_with("All document tabs closed.", design.caption),
							Ui.button(
								"Restore tabs",
								{
									emphasis: Subtle,
									icon: Engine.const(IconGlyph(Refresh)),
									on_press: Engine.handle(|_| [cells.doc_tabs.set(GalleryData.initial_doc_tabs), cells.doc_selected.set("doc-tokens")]),
								},
							),
						],
					),
				),
			),
		],
	)
	Ui.vstack(
		design.tight,
		[
			Ui.text_with("Document workspace", design.label_strong),
			tab_strip,
			tab_body,
		],
	)
}

# --- Main module expects ---

expect {
	(after_shell, sel_after_shell) = close_doc_tab(GalleryData.initial_doc_tabs, "doc-shell", "doc-shell")
	(after_all, sel_after_all) = close_doc_tab([{ key: "only", title: "Only.roc", dirty: Bool.False, summary: "" }], "only", "only")
	after_shell.len() == 2
		and sel_after_shell == "doc-charts"
		and after_all.is_empty()
		and sel_after_all == ""
}

expect initial_appearance.backdrop == "mica"
expect initial_appearance.theme == "default"
expect initial_appearance.density == "standard"
expect initial_date != NoDate
expect initial_time != NoTime
expect initial_metrics_table.len() == 5
expect Forms.format_number_selection(initial_number_qty, Grouped, Forms.LocaleNumberSpec.en_us) == "24"
expect Forms.format_number_selection(initial_number_price, Currency({}), Forms.LocaleNumberSpec.en_us) == "$149.50"
expect initial_range_parsed.start.to_iso() == "2026-12-01"
expect initial_range_parsed.end.to_iso() == "2026-12-15"
expect initial_range_parsed.days() == 15
expect {
	(after_save, saved_title) = save_doc_tab(GalleryData.initial_doc_tabs, "doc-tokens")
	first_dirty = after_save.first().map_ok(|t| t.dirty) ?? Bool.True
	(_, missing_save) = save_doc_tab([], "doc-tokens")
	saved_title == Ok("Tokens.roc")
		and !first_dirty
		and missing_save == Err(NoActiveTab)
}

expect GalleryData.format_demo_readouts("de-DE").compact_val == "1,5M"
