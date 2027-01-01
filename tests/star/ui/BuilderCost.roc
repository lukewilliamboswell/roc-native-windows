import pf.Charts
import pf.Program
import pf.ProgramCore
import pf.Signals
import pf.SignalsUi as Ui
import pf.Viz
import star.Star
import "../../../platform/SignalsUi.roc" as ui_source : Str

## What one more view of each `SignalsUi` builder costs to mount, beside what it may cost.
##
## A page is mounted with some copies of a view, with 4 times and with 16 times
## as many. The difference over the copies added is the cost of one, so what a
## page costs once is left out. A later copy must cost what an earlier one does.
##
## Each builder of `SignalsUi.roc` is checked for mount cost and missing coverage,
## and reactive signal updates are checked via `changes`.
BuilderCost := [].{

	Cost : { allocs : U64, bytes : U64, commands : U64 }

	Builder(ctx) : { name : Str, most : Cost, view : (() -> Signals.Elem(ctx)) }

	builders : List(Builder(CostRoot))
	builders = [
		case("window", (22, 7200, 1130), || Ui.window({}, Ui.empty())),
		case("window title", (22, 7200, 1130), || Ui.window({ title: Signals.const(Title("Win")) }, Ui.empty())),
		case("window close", (29, 10570, 1160), || Ui.window({ close: Handle(Signals.handle(|_| [])) }, Ui.empty())),
		case("windows", (4, 700, 56), || Ui.windows(Ui.empty())),
		case("empty", (5, 1130, 53), || Ui.empty()),
		case("spacer", (4, 1140, 68), || Ui.spacer()),
		case("flex", (5, 1600, 188), || Ui.flex(2, Ui.empty())),
		case("divider", (6, 2590, 205), || Ui.divider({})),
		case("divider vertical", (6, 2590, 205), || Ui.divider({ orientation: Vertical })),
		case("vstack", (4, 1500, 142), || Ui.vstack({}, [])),
		case("vstack spacing", (4, 1500, 142), || Ui.vstack({ spacing: 12 }, [])),
		case("vstack test_id", (8, 1750, 185), || Ui.vstack({ test_id: "stack" }, [])),
		case("hstack", (4, 1410, 175), || Ui.hstack({}, [])),
		case("hstack spacing", (4, 1410, 175), || Ui.hstack({ spacing: 12 }, [])),
		case("hstack test_id", (8, 2150, 215), || Ui.hstack({ test_id: "row" }, [])),
		case("wrap", (4, 1700, 246), || Ui.wrap({}, [])),
		case("wrap spacing_x", (4, 1700, 246), || Ui.wrap({ spacing_x: 12 }, [])),
		case("grid", (10, 2150, 240), || Ui.grid({}, [])),
		case("grid column_gap", (10, 2150, 240), || Ui.grid({ column_gap: 12 }, [])),
		case("panel", (7, 2360, 168), || Ui.panel({}, Ui.empty())),
		case("panel radius", (7, 2760, 194), || Ui.panel({ radius: 4 }, Ui.empty())),
		case("panel test_id", (9, 2950, 215), || Ui.panel({ test_id: "card" }, Ui.empty())),
		case("test_id", (9, 1350, 95), || Ui.test_id("tag", Ui.empty())),
		case("test_id empty", (2, 500, 25), || Ui.test_id("", Ui.empty())),
		case("scroll_view", (7, 4970, 595), || Ui.scroll_view({}, Ui.empty())),
		case("scroll_view axis", (7, 5050, 630), || Ui.scroll_view({ axis: Both }, Ui.empty())),
		case("split_pane", (13, 8350, 785), || Ui.split_pane({}, Ui.empty(), Ui.empty())),
		case("split_pane orientation", (13, 8350, 750), || Ui.split_pane({ orientation: Vertical }, Ui.empty(), Ui.empty())),
		case("controlled_split_pane", (1220, 300500, 7600), || Ui.controlled_split_pane({ value: Signals.const(Ui.split_value(Primary(200))), on_change: Signals.handle(|_| []) }, Ui.empty(), Ui.empty())),
		case("controlled_split_pane min_primary", (1220, 300500, 7600), || Ui.controlled_split_pane({ value: Signals.const(Ui.split_value(Primary(200))), on_change: Signals.handle(|_| []), min_primary: 100 }, Ui.empty(), Ui.empty())),
		case("text", (7, 1730, 162), || Ui.text(Signals.const("Text"))),
		case("text_with", (7, 1730, 162), || Ui.text_with(Signals.const("Text"), {})),
		case("text_with style", (7, 1730, 162), || Ui.text_with(Signals.const("Text"), { style: Title })),
		case("status_text", (7, 2410, 275), || Ui.status_text(Signals.const("Saved"), {})),
		case("status_text announcement", (7, 2410, 282), || Ui.status_text(Signals.const("Saved"), { announcement: Assertive })),
		case("announce", (40, 6000, 300), || Ui.announce(Signals.const({ seq: 0, text: "" }))),
		case("icon", (15, 4170, 515), || Ui.icon({ glyph: Signals.const(Add) })),
		case("icon size", (15, 4170, 515), || Ui.icon({ glyph: Signals.const(Add), size: 20 })),
		case("option", (8, 1722, 114), || Ui.option(Signals.const("One"), { key: Signals.const("1") })),
		case("options", (65, 8480, 120), || Ui.options([{ key: "1", label: "One" }])),
		case("options_s", (65, 8480, 120), || Ui.options_s(Signals.const([{ key: "1", label: "One" }]))),
		case("combo_box", (122, 26000, 485), || Ui.combo_box({ label: Signals.const("Combo"), selected: Signals.const(NoSelection), on_select: Signals.handle(|_| []) }, Ui.empty())),
		case("combo_box placeholder", (122, 27510, 520), || Ui.combo_box({ label: Signals.const("Combo"), selected: Signals.const(NoSelection), on_select: Signals.handle(|_| []), placeholder: "Pick" }, Ui.empty())),
		case("list_box", (27, 7080, 340), || Ui.list_box({ label: Signals.const("List"), selected: Signals.const(NoSelection), on_select: Signals.handle(|_| []) }, Ui.empty())),
		case("list_box height", (27, 7080, 340), || Ui.list_box({ label: Signals.const("List"), selected: Signals.const(NoSelection), on_select: Signals.handle(|_| []), height: Fixed(200) }, Ui.empty())),
		case("radio", (116, 37250, 2180), || Ui.radio_group({ label: Signals.const("Choice"), selected: Signals.const(""), on_select: Signals.handle(|_| []) }, [Ui.radio("1", Signals.const("One"), {})])),
		case("radio_group", (37, 10700, 465), || Ui.radio_group({ label: Signals.const("Choice"), selected: Signals.const(""), on_select: Signals.handle(|_| []) }, [])),
		case("radio_group disabled", (37, 10700, 475), || Ui.radio_group({ label: Signals.const("Choice"), selected: Signals.const(""), on_select: Signals.handle(|_| []), enabled: Signals.const(Bool.False) }, [])),
		case("date_picker", (8410, 1315500, 4850), || Ui.date_picker(Signals.const(sample_date), { label: Signals.const("Date"), on_change: Signals.handle(|_| []) })),
		case("date_field", (8410, 1315500, 4850), || Ui.date_field(Signals.const(sample_date), { label: Signals.const("Date"), on_change: Signals.handle(|_| []) })),
		case("time_picker", (910, 180600, 4850), || Ui.time_picker(Signals.const(sample_time), { label: Signals.const("Time"), on_change: Signals.handle(|_| []) })),
		case("time_field", (910, 180600, 4850), || Ui.time_field(Signals.const(sample_time), { label: Signals.const("Time"), on_change: Signals.handle(|_| []) })),
		case("tab", (156, 51600, 3000), || Ui.tabs({ label: Signals.const("Tabs"), selected: Signals.const(""), on_select: Signals.handle(|_| []) }, [Ui.tab("1", Signals.const("One"))], Ui.empty())),
		case("tab_with", (156, 51400, 3600), || Ui.tabs({ label: Signals.const("Tabs"), selected: Signals.const(""), on_select: Signals.handle(|_| []) }, [Ui.tab_with("1", Signals.const("One"), { badge: Signals.const(Badge("1")) })], Ui.empty())),
		case("tabs", (43, 15120, 925), || Ui.tabs({ label: Signals.const("Tabs"), selected: Signals.const(""), on_select: Signals.handle(|_| []) }, [], Ui.empty())),
		case("tabs style", (43, 15600, 1105), || Ui.tabs({ label: Signals.const("Tabs"), selected: Signals.const(""), on_select: Signals.handle(|_| []), style: Segmented }, [], Ui.empty())),
		case("list_view", (430, 96000, 2020), || Ui.list_view({ label: Signals.const("List"), columns: [], on_select: Signals.handle(|_| []) }, Signals.const([]))),
		case("list_view height", (430, 96000, 2020), || Ui.list_view({ label: Signals.const("List"), columns: [], on_select: Signals.handle(|_| []), height: Fixed(200) }, Signals.const([]))),
		case("tree_view", (680, 134000, 3050), || Ui.tree_view({ label: Signals.const("Tree"), selected: Signals.const(NoSelection), on_select: Signals.handle(|_| []), on_expand: Signals.handle(|_| []) }, Signals.const([]))),
		case("tree_view height", (680, 134000, 3050), || Ui.tree_view({ label: Signals.const("Tree"), selected: Signals.const(NoSelection), on_select: Signals.handle(|_| []), on_expand: Signals.handle(|_| []), height: Fixed(200) }, Signals.const([]))),
		case("tree_grid", (665, 149100, 3820), || Ui.tree_grid({ label: Signals.const("Grid"), columns: [], selected: Signals.const(NoSelection), on_select: Signals.handle(|_| []), on_expand: Signals.handle(|_| []) }, Signals.const([]))),
		case("rows_by", (68, 10710, 160), || Ui.rows_by(cells.table, |k, _| k, |_, _| Ui.vstack({}, []))),
		case("menu_button", (155, 46030, 3080), || Ui.menu_button(Signals.const("Menu"), {}, [])),
		case("context_menu", (96, 19630, 1030), || Ui.context_menu([], Ui.empty())),
		case("toolbar", (11, 5160, 445), || Ui.toolbar({ label: Signals.const("Toolbar") }, [])),
		case("toolbar_button", (105, 32540, 2120), || Ui.toolbar({ label: Signals.const("Toolbar") }, [Ui.toolbar_button(Signals.const("Open"), { key: "open", on_press: Signals.handle(|_| []) })])),
		case("toolbar_separator", (16, 9100, 705), || Ui.toolbar({ label: Signals.const("Toolbar") }, [Ui.toolbar_separator()])),
		case("anchored_tooltip", (19, 10480, 990), || Ui.anchored_tooltip({ open: Signals.const(Bool.False), anchor: Signals.const({ x: 0, y: 0, w: 10, h: 10 }) }, Ui.empty())),
		case("anchored_flyout", (26, 11580, 1110), || Ui.anchored_flyout({ open: Signals.const(Bool.False), anchor: Signals.const({ x: 0, y: 0, w: 10, h: 10 }), on_dismiss: Signals.handle(|_| []) }, Ui.empty())),
		case("file_button", (98, 36360, 1860), || Ui.file_button(Signals.const("Open"), { on_files: Signals.handle(|_| []) })),
		case("folder_button", (100, 36150, 1840), || Ui.folder_button(Signals.const("Folder"), { on_folder: Signals.handle(|_| []) })),
		case("save_file_button", (101, 36910, 1900), || Ui.save_file_button(Signals.const("Save"), { on_save: Signals.handle(|_| []) })),
		case("file_drop_target", (17, 8230, 900), || Ui.file_drop_target({ label: Signals.const("Drop"), on_files: Signals.handle(|_| []) }, Ui.empty())),
		case("asset_image", (8, 5480, 430), || Ui.asset_image(Signals.const("a.png"), { description: Decorative, width: 32, height: 32 })),
		case("image", (49, 12520, 470), || Ui.image(Signals.const(NoImage), { description: Decorative, width: 32, height: 32 })),
		case("shader_view", (89, 19970, 660), || Ui.shader_view({ description: Decorative, shader: "fx.cso", width: Fill, height: 100 })),
		case("button", (93, 33860, 1830), || Ui.button(Signals.const("Button"), { on_press: Signals.handle(|_| []) })),
		case("button emphasis", (93, 33860, 1860), || Ui.button(Signals.const("Button"), { on_press: Signals.handle(|_| []), emphasis: Accent })),
		case("link", (45, 16690, 1310), || Ui.link(Signals.const("Link"), { on_press: Signals.handle(|_| []) })),
		case("text_field", (292, 76350, 2600), || Ui.text_field(Signals.const(""), { label: Signals.const("Field"), on_input: Signals.handle(|_| []) })),
		case("text_area", (216, 47750, 2120), || Ui.text_area(Signals.const(""), { label: Signals.const("Area"), mode: Editable(Signals.handle(|_| [])) })),
		case("code_area", (265, 102000, 2400), || Ui.code_area(Signals.const(""), { label: Signals.const("Code"), mode: Editable(Signals.handle(|_| [])) })),
		case("search_box", (180, 52570, 2950), || Ui.search_box(Signals.const(""), { label: Signals.const("Search"), on_input: Signals.handle(|_| []) })),
		case("checkbox", (67, 26690, 1780), || Ui.checkbox(Signals.const("Check"), { checked: Signals.const(Bool.False), on_change: Signals.handle(|_| []) })),
		case("toggle_switch", (68, 28070, 2000), || Ui.toggle_switch(Signals.const("Switch"), { checked: Signals.const(Bool.False), on_change: Signals.handle(|_| []) })),
		case("aggregate_checkbox", (65, 26900, 1960), || Ui.aggregate_checkbox(Signals.const("All"), { state: Signals.const(Mixed), on_change: Signals.handle(|_| []) })),
		case("slider", (169, 43950, 3500), || Ui.slider(Signals.const(0), { label: Signals.const("Slider"), on_change: Signals.handle(|_| []) })),
		case("range_slider", (324, 88350, 5300), || Ui.range_slider(Signals.const({ low: 0, high: 50 }), { label: Signals.const("Range"), on_change: Signals.handle(|_| []) })),
		case("range_slider_f64", (324, 88510, 5300), || Ui.range_slider_f64(Signals.const({ low: 0, high: 50 }), { label: Signals.const("Range"), on_change: Signals.handle(|_| []) })),
		case("progress_bar", (79, 21750, 1200), || Ui.progress_bar(Signals.const(Idle), { label: Signals.const("Bar") })),
		case("progress_ring", (80, 19940, 800), || Ui.progress_ring(Signals.const(Indeterminate), { label: Signals.const("Ring") })),
		case("badge", (17, 8160, 705), || Ui.badge(Signals.const("New"), {})),
		case("info_bar", (112, 27640, 1770), || Ui.info_bar({ title: Signals.const("Note"), message: Signals.const("Saved") })),
		case("copy_button", (97, 36270, 1870), || Ui.copy_button(Signals.const("Copy"), { text: Signals.const("hello"), on_result: Signals.handle(|_| []) })),
		case("copy_html_button", (97, 36580, 1920), || Ui.copy_html_button(Signals.const("Copy"), { html: Signals.const("<b>hi</b>"), text: Signals.const("hi"), on_result: Signals.handle(|_| []) })),
		case("expander", (110, 30850, 2360), || Ui.expander({ title: Signals.const("More"), expanded: Signals.const(Bool.False), on_toggle: Signals.handle(|_| []) }, Ui.empty())),
		case("dialog", (68, 20830, 1190), || Ui.dialog({ title: Signals.const("Dialog"), open: Signals.const(Bool.False), on_close_request: Signals.handle(|_| []) }, Ui.empty())),
		case("flyout", (34, 12150, 1070), || Ui.flyout({ trigger: Ui.empty(), content: Ui.empty(), open: Signals.const(Bool.False), on_open_change: Signals.handle(|_| []) })),
		case("tooltip", (29, 11930, 1075), || Ui.tooltip({ text: Signals.const("Help") }, Ui.empty())),
		case("charts view", (8015, 1602918, 15813), || Charts.signals_view({ plan: Signals.const(empty_chart) })),
	]

	## Reactive prop changes on a page with a shared state cell.
	Change(ctx) : { name : Str, most : Cost, view : (Signals.Signal(ctx, U64) -> Signals.Elem(ctx)) }

	changes : List(Change(Signals.In(CostRoot, U64)))
	changes = [
		change("text", (3, 847, 13), |n| Ui.text(n.map(|k| "n:${k.to_str()}"))),
		change("button enabled", (2, 5400, 142), |n| Ui.button(Signals.const("Go"), { enabled: n.map(|k| k % 2 == 0), on_press: Signals.handle(|_| []) })),
		change("checkbox checked", (11, 7520, 1040), |n| Ui.checkbox(Signals.const("Ok"), { checked: n.map(|k| k % 2 == 0), on_change: Signals.handle(|_| []) })),
		change("slider value", (4, 3120, 148), |n| Ui.slider(n.map(|k| k.to_i32_wrap()), { label: Signals.const("S"), on_change: Signals.handle(|_| []) })),
		change("text_field value", (7, 5110, 34), |n| Ui.text_field(n.map(|k| k.to_str()), { label: Signals.const("F"), on_input: Signals.handle(|_| []) })),
		change("progress_bar progress", (4, 5990, 110), |n| Ui.progress_bar(n.map(|k| Determinate({ completed: k % 10, total: 10 })), { label: Signals.const("P") })),
	]

	## Builders of `SignalsUi.roc` that no case mounts.
	missing : List(Builder(_)) -> List(Str)
	missing = |judged| {
		first_word = |name| name.split_on(" ").first() ?? name
		mounts = judged.map(|{ name, .. }| first_word(name))
		ui_source
			.split_on("\n")
			.keep_oks(builder_name)
			.drop_if(|name| mounts.contains(name))
	}

	over_changed! : List(Change(Signals.In(CostRoot, U64))) => List(Str)
	over_changed! = |judged| {
		var $over = []
		for { name, most, view } in judged {
			few = changed!("${name} few", 16, view)
			some = changed!("${name} some", 64, view)
			many = changed!("${name} many", 256, view)
			cost = each(many, some, 192)
			if cost.commands == 0 or cost.allocs > most.allocs or cost.bytes > most.bytes or cost.commands > most.commands {
				$over = $over.append("a change of ${name}: ${show(cost)}, of at most ${show(most)}")
			}
			if steeper(few, some, many) {
				$over = $over.append("a change of ${name}: a later copy costs ${show(cost)}, and an earlier one ${show(each(some, few, 48))}")
			}
		}
		$over
	}

	over! : List(Builder(CostRoot)) => List(Str)
	over! = |judged| {
		var $over = []
		for { name, view, most } in judged {
			few = mounted!("${name} few", 16, view)
			some = mounted!("${name} some", 64, view)
			many = mounted!("${name} many", 256, view)
			earlier = each(some, few, 48)
			cost = each(many, some, 192)
			if cost.allocs > most.allocs or cost.bytes > most.bytes or cost.commands > most.commands {
				$over = $over.append("${name}: ${show(cost)}, of at most ${show(most)}")
			}
			if steeper(few, some, many) {
				$over = $over.append("${name}: a later copy costs ${show(cost)}, and an earlier one ${show(earlier)}")
			}
		}
		$over
	}
}

builder_name : Str -> Try(Str, [NotABuilder])
builder_name = |line| match line.split_first(" : ") {
	Ok({ before, after }) if before.starts_with("\t") and !before.starts_with("\t\t") and after.contains("-> ") and after.ends_with("(ctx)") => Ok(before.drop_prefix("\t"))
	_ => Err(NotABuilder)
}

expect builder_name("\tpanel : PanelProps, Elem(ctx) -> Elem(ctx)") == Ok("panel")
expect builder_name("\ttoolbar_separator : () -> ToolbarItem(ctx)") == Ok("toolbar_separator")
expect builder_name("\tdecode_window_placement : Str -> Try(WindowPlacement, [InvalidPlacementPayload])") == Err(NotABuilder)
expect builder_name("\t\tpage : Str -> Elem(ctx),") == Err(NotABuilder)

steeper : BuilderCost.Cost, BuilderCost.Cost, BuilderCost.Cost -> Bool
steeper = |few, some, many| {
	over = |of, tenths| (of(many) - of(some)) * 10 > (of(some) - of(few)) * 4 * tenths
	over(|cost| cost.allocs, 11) or over(|cost| cost.commands, 11) or over(|cost| cost.bytes, 15)
}

expect {
	page = |allocs, bytes| { allocs, bytes, commands: 0 }
	!steeper(page(32, 320), page(128, 1280), page(512, 6080))
		and steeper(page(32, 320), page(128, 1280), page(560, 5120))
		and steeper(page(32, 320), page(128, 1280), page(512, 7100))
}

each : BuilderCost.Cost, BuilderCost.Cost, U64 -> BuilderCost.Cost
each = |more, less, added| {
	one = |a, b| (a - b + added - 1) // added
	{ allocs: one(more.allocs, less.allocs), bytes: one(more.bytes, less.bytes), commands: one(more.commands, less.commands) }
}

show : BuilderCost.Cost -> Str
show = |cost| "${cost.allocs.to_str()} allocations, ${cost.bytes.to_str()} bytes and ${cost.commands.to_str()} bytes of commands"

CostTag := [Costs]

CostStored : Signals.Stored(CostTag, (U64, Signals.Table(U64, U64)))

CostRoot : Signals.StoreRoot(CostStored)

store = Signals.store(
	CostTag.Costs,
	{
		n: Signals.cell(0.U64),
		table: Signals.table(Signals.Table.from_list([{ key: 1.U64, row: 1.U64 }]) ?? Signals.Table.empty({})),
	}.Signals.Cells,
)

cells : { n : Signals.Cell(CostStored, U64), table : Signals.Cell(CostStored, Signals.Table(U64, U64)) }
cells = store.cells()

sample_date : Ui.DateSelection
sample_date = Date(Ui.CivilDate.{ year: 2026, month: 1, day: 1 })

sample_time : Ui.TimeSelection
sample_time = Time(Ui.CivilTime.{ hour: 9, minute: 0 })

empty_chart : Viz.Plan
empty_chart = Charts.bar_plan({ title: "Chart", categories: ["A"], series: [{ key: "s", label: "S", values: [1] }] }) ?? crash "A chart can be valid."

change = |name, (allocs, bytes, commands), view| { name, view, most: { allocs, bytes, commands } }

case = |name, (allocs, bytes, commands), view| { name, view, most: { allocs, bytes, commands } }

changed! = |region, count, view| {
	page = || Signals.state(
		10.U64,
		|look| {
			var $views = List.with_capacity(count)
			while $views.len() < count {
				$views = $views.append(view(look.signal()))
			}
			Signals.element("main", [Signals.on("next", look.update(|n| n + 1))], $views)
		},
	)
	driver = Program.driver(ProgramCore.program_store({}, |_| store, |_| page()))
	(mounted, _, _) = (driver.init)([], [])
	(before, _, _) = (driver.event)(mounted, [], [], 1, 0, [])
	measurement = Star.start_measure!(region)
	(_, commands, _) = (driver.event)(before, [], [], 1, 0, [])
	stats = measurement.finish!()
	{ allocs: stats.allocs, bytes: stats.requested_bytes, commands: commands.len() }
}

mounted! = |region, count, view| {
	page = || {
		var $views = List.with_capacity(count)
		while $views.len() < count {
			$views = $views.append(view())
		}
		Signals.element("main", [], $views)
	}
	driver = Program.driver(ProgramCore.program_store({}, |_| store, |_| page()))
	measurement = Star.start_measure!(region)
	(_, commands, _) = (driver.init)([], [])
	stats = measurement.finish!()
	{ allocs: stats.allocs, bytes: stats.requested_bytes, commands: commands.len() }
}
