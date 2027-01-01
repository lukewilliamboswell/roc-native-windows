import pf.Charts
import pf.Program
import pf.Tea
import pf.TeaUi as Ui
import pf.Viz
import star.Star
import "../../../platform/TeaUi.roc" as ui_source : Str

## What one more view of each `TeaUi` builder costs to mount and to diff, beside what it may cost.
##
## A page is mounted with some copies of a view, with 4 times and with 16 times
## as many. The difference over the copies added is the cost of one, so what a
## page costs once is left out. A later copy must cost what an earlier one does.
##
## Each builder is here with every default, and then with one prop set. The name
## of a case starts with that of its builder, and `missing` finds a builder of
## `TeaUi.roc` that has none. `diffs` checks unchanged diffing (must emit 0
## command bytes) and single-prop diffing (must emit only the changed attribute
## or text bytes).
TeaBuilderCost := [].{

	Msg : [Noop, Next]

	Cost : { allocs : U64, bytes : U64, commands : U64 }

	Builder : { name : Str, most : Cost, view : (() -> Ui.View(Msg)) }

	builders : List(Builder)
	builders = [
		case("window", (82, 10600, 1370), || Ui.window({}, Ui.empty())),
		case("window title", (82, 10600, 1375), || Ui.window({ title: Title("Win") }, Ui.empty())),
		case("window close", (87, 11100, 1400), || Ui.window({ close: Handle(Noop) }, Ui.empty())),
		case("windows", (12, 1742, 52), || Ui.windows(Ui.empty())),
		case("empty", (7, 1289, 53), || Ui.empty()),
		case("spacer", (5, 1077, 65), || Ui.spacer()),
		case("flex", (8, 1450, 85), || Ui.flex(2, Ui.empty())),
		case("divider", (9, 1380, 144), || Ui.divider({})),
		case("divider vertical", (9, 1380, 144), || Ui.divider({ orientation: Vertical })),
		case("vstack", (17, 2350, 240), || Ui.vstack({}, [])),
		case("vstack spacing", (17, 2350, 240), || Ui.vstack({ spacing: 12 }, [])),
		case("vstack test_id", (19, 3000, 285), || Ui.vstack({ test_id: "stack" }, [])),
		case("hstack", (17, 2350, 240), || Ui.hstack({}, [])),
		case("hstack spacing", (17, 2350, 240), || Ui.hstack({ spacing: 12 }, [])),
		case("hstack test_id", (19, 3000, 280), || Ui.hstack({ test_id: "row" }, [])),
		case("wrap", (16, 2000, 236), || Ui.wrap({}, [])),
		case("wrap spacing_x", (16, 2000, 236), || Ui.wrap({ spacing_x: 12 }, [])),
		case("grid", (16, 2050, 266), || Ui.grid({}, [])),
		case("grid column_gap", (16, 2050, 266), || Ui.grid({ column_gap: 12 }, [])),
		case("panel", (23, 3600, 335), || Ui.panel({}, Ui.empty())),
		case("panel radius", (23, 3600, 335), || Ui.panel({ radius: 4 }, Ui.empty())),
		case("panel test_id", (25, 4350, 375), || Ui.panel({ test_id: "card" }, Ui.empty())),
		case("test_id", (12, 1950, 170), || Ui.test_id("tag", Ui.empty())),
		case("test_id empty", (2, 750, 25), || Ui.test_id("", Ui.empty())),
		case("scroll_view", (15, 2360, 184), || Ui.scroll_view({}, Ui.empty())),
		case("scroll_view axis", (15, 2360, 186), || Ui.scroll_view({ axis: Both }, Ui.empty())),
		case("split_pane", (24, 3600, 390), || Ui.split_pane({}, Ui.empty(), Ui.empty())),
		case("split_pane orientation", (24, 3600, 390), || Ui.split_pane({ orientation: Vertical }, Ui.empty(), Ui.empty())),
		case("controlled_split_pane", (102, 13340, 1650), || Ui.controlled_split_pane({ value: Ui.split_value(Primary(200)) }, Ui.empty(), Ui.empty())),
		case("controlled_split_pane min_primary", (102, 13340, 1650), || Ui.controlled_split_pane({ value: Ui.split_value(Primary(200)), min_primary: 100 }, Ui.empty(), Ui.empty())),
		case("text", (22, 4120, 300), || Ui.text("Text")),
		case("text_with", (22, 4120, 300), || Ui.text_with("Text", {})),
		case("text_with style", (22, 4120, 300), || Ui.text_with("Text", { style: Title })),
		case("status_text", (27, 4050, 380), || Ui.status_text("Saved", {})),
		case("status_text announcement", (27, 4050, 380), || Ui.status_text("Saved", { announcement: Assertive })),
		case("icon", (23, 3910, 315), || Ui.icon({ glyph: Add })),
		case("icon size", (23, 3910, 315), || Ui.icon({ glyph: Add, size: 20 })),
		case("option", (19, 2667, 114), || Ui.option("One", { key: "1" })),
		case("options", (30, 4000, 180), || Ui.options([{ key: "1", label: "One" }])),
		case("combo_box", (25, 5260, 455), || Ui.combo_box({ label: "Combo", selected: NoSelection }, Ui.empty())),
		case("combo_box placeholder", (29, 5260, 455), || Ui.combo_box({ label: "Combo", selected: NoSelection, placeholder: "Pick" }, Ui.empty())),
		case("list_box", (21, 3940, 325), || Ui.list_box({ label: "List", selected: NoSelection }, Ui.empty())),
		case("list_box height", (21, 3940, 325), || Ui.list_box({ label: "List", selected: NoSelection, height: Fixed(200) }, Ui.empty())),
		case("radio_group", (29, 4390, 405), || Ui.radio_group({ label: "Choice", selected: "" }, [])),
		case("radio", (115, 14550, 1950), || Ui.radio_group({ label: "Choice", selected: "" }, [Ui.radio("1", "One", {})])),
		case("radio_group on_select", (29, 4390, 405), || Ui.radio_group({ label: "Choice", selected: "", on_select: Handled(|_| Noop) }, [])),
		case("date_picker", (8750, 1440000, 5200), || Ui.date_picker(sample_date, { label: "Date" })),
		case("date_picker on_change", (8750, 1440000, 5200), || Ui.date_picker(sample_date, { label: "Date", on_change: Handled(|_| Noop) })),
		case("date_field", (8750, 1440000, 5200), || Ui.date_field(sample_date, { label: "Date" })),
		case("time_picker", (1150, 269550, 5200), || Ui.time_picker(sample_time, { label: "Time" })),
		case("time_picker precision", (1400, 312530, 5200), || Ui.time_picker(sample_time, { label: "Time", precision: Seconds })),
		case("time_field", (1150, 269550, 5200), || Ui.time_field(sample_time, { label: "Time" })),
		case("tabs", (73, 10200, 1180), || Ui.tabs({ label: "Tabs", selected: "" }, [], Ui.empty())),
		case("tab", (160, 23000, 2580), || Ui.tabs({ label: "Tabs", selected: "" }, [Ui.tab("1", "One")], Ui.empty())),
		case("tab_with", (200, 27500, 3260), || Ui.tabs({ label: "Tabs", selected: "" }, [Ui.tab_with("1", "One", { badge: Badge("1") })], Ui.empty())),
		case("tabs style", (83, 13500, 1360), || Ui.tabs({ label: "Tabs", selected: "", style: Segmented }, [], Ui.empty())),
		case("list_view", (60, 7990, 895), || Ui.list_view({ label: "List", columns: [] }, [])),
		case("list_view height", (60, 7990, 895), || Ui.list_view({ label: "List", columns: [], height: Fixed(200) }, [])),
		case("tree_view", (62, 8400, 920), || Ui.tree_view({ label: "Tree", selected: NoSelection }, [])),
		case("tree_view height", (62, 8400, 920), || Ui.tree_view({ label: "Tree", selected: NoSelection, height: Fixed(200) }, [])),
		case("tree_grid", (64, 8655, 925), || Ui.tree_grid({ label: "Grid", columns: [], selected: NoSelection }, [])),
		case("menu_button", (315, 78310, 1410), || Ui.menu_button("Menu", {}, [])),
		case("menu_button emphasis", (315, 78320, 1525), || Ui.menu_button("Menu", { emphasis: Accent }, [])),
		case("context_menu", (270, 60155, 925), || Ui.context_menu([], Ui.empty())),
		case("toolbar", (16, 2040, 245), || Ui.toolbar({ label: "Toolbar" }, [])),
		case("toolbar_button", (90, 14085, 1580), || Ui.toolbar({ label: "Toolbar" }, [Ui.toolbar_button("Open", { key: "open" })])),
		case("toolbar_separator", (26, 3185, 375), || Ui.toolbar({ label: "Toolbar" }, [Ui.toolbar_separator()])),
		case("anchored_tooltip", (19, 2640, 344), || Ui.anchored_tooltip({ open: Bool.False, anchor: { x: 0, y: 0, w: 10, h: 10 } }, Ui.empty())),
		case("anchored_flyout", (25, 3810, 455), || Ui.anchored_flyout({ open: Bool.False, anchor: { x: 0, y: 0, w: 10, h: 10 } }, Ui.empty())),
		case("file_button", (77, 13145, 1395), || Ui.file_button("Open", {})),
		case("file_button selection", (77, 13145, 1395), || Ui.file_button("Open", { selection: MultipleFiles })),
		case("folder_button", (73, 12925, 1370), || Ui.folder_button("Folder", {})),
		case("save_file_button", (77, 13220, 1435), || Ui.save_file_button("Save", {})),
		case("file_drop_target", (36, 5150, 595), || Ui.file_drop_target({ label: "Drop" }, Ui.empty())),
		case("asset_image", (16, 2500, 235), || Ui.asset_image("a.png", { description: Decorative, width: 32, height: 32 })),
		case("asset_image fit", (16, 2500, 238), || Ui.asset_image("a.png", { description: Decorative, width: 32, height: 32, fit: Contain })),
		case("image", (31, 4710, 390), || Ui.image(NoImage, { description: Decorative, width: 32, height: 32 })),
		case("shader_view", (19, 3640, 330), || Ui.shader_view({ description: Decorative, shader: "fx.cso", width: Fill, height: 100 })),
		case("button", (78, 13410, 1385), || Ui.button("Button", { on_press: Handled(|_| Noop) })),
		case("button emphasis", (75, 13315, 1415), || Ui.button("Button", { on_press: Handled(|_| Noop), emphasis: Accent })),
		case("link", (65, 9230, 1050), || Ui.link("Link", { on_press: Handled(|_| Noop) })),
		case("link tooltip", (67, 9260, 1080), || Ui.link("Link", { on_press: Handled(|_| Noop), tooltip: "Visit" })),
		case("text_field", (142, 18080, 2360), || Ui.text_field("", { label: "Field", on_input: Handled(|_| Noop) })),
		case("text_field placeholder", (142, 18090, 2365), || Ui.text_field("", { label: "Field", on_input: Handled(|_| Noop), placeholder: "Name" })),
		case("text_area", (121, 16200, 2000), || Ui.text_area("", { label: "Area", mode: Editable(|_| Noop) })),
		case("text_area rows", (116, 15705, 1980), || Ui.text_area("", { label: "Area", rows: 8 })),
		case("code_area", (140, 20000, 2400), || Ui.code_area("", { label: "Code", mode: Editable(|_| Noop) })),
		case("code_area line_numbers", (140, 20000, 2400), || Ui.code_area("", { label: "Code", line_numbers: Bool.False })),
		case("search_box", (164, 24465, 2685), || Ui.search_box("", { label: "Search", on_input: Handled(|_| Noop) })),
		case("search_box placeholder", (164, 24460, 2680), || Ui.search_box("", { label: "Search", on_input: Handled(|_| Noop), placeholder: "Find" })),
		case("checkbox", (85, 14615, 1375), || Ui.checkbox("Check", { checked: Bool.False, on_change: Handled(|_| Noop) })),
		case("checkbox enabled", (77, 12930, 1285), || Ui.checkbox("Check", { checked: Bool.False, on_change: Handled(|_| Noop), enabled: Bool.False })),
		case("toggle_switch", (111, 13195, 1895), || Ui.toggle_switch("Switch", { checked: Bool.False, on_change: Handled(|_| Noop) })),
		case("aggregate_checkbox", (104, 15725, 1625), || Ui.aggregate_checkbox("All", { state: Mixed, on_change: Handled(|_| Noop) })),
		case("slider", (181, 25390, 2945), || Ui.slider(0, { label: "Slider", on_change: Handled(|_| Noop) })),
		case("slider step", (181, 25390, 2945), || Ui.slider(0, { label: "Slider", step: 2, on_change: Handled(|_| Noop) })),
		case("range_slider", (218, 31500, 3360), || Ui.range_slider({ low: 0, high: 50 }, { label: "Range", on_change: Handled(|_| Noop) })),
		case("range_slider_f64", (218, 31500, 3360), || Ui.range_slider_f64({ low: 0, high: 50 }, { label: "Range", on_change: Handled(|_| Noop) })),
		case("progress_bar", (33, 4595, 510), || Ui.progress_bar(Idle, { label: "Bar" })),
		case("progress_bar determinate", (59, 7685, 935), || Ui.progress_bar(Determinate({ completed: 5, total: 10 }), { label: "Bar" })),
		case("progress_ring", (56, 8730, 730), || Ui.progress_ring(Indeterminate, { label: "Ring" })),
		case("badge", (43, 7990, 675), || Ui.badge("New", {})),
		case("info_bar", (106, 12975, 1690), || Ui.info_bar({ title: "Note", message: "Saved" })),
		case("copy_button", (76, 13015, 1390), || Ui.copy_button("Copy", { text: "hello" })),
		case("copy_html_button", (78, 13120, 1440), || Ui.copy_html_button("Copy", { html: "<b>hi</b>", text: "hi" })),
		case("expander", (128, 15120, 2075), || Ui.expander({ title: "More" }, Ui.empty())),
		case("dialog", (47, 7255, 765), || Ui.dialog({ title: "Dialog", open: Bool.False }, Ui.empty())),
		case("flyout", (24, 3560, 408), || Ui.flyout({ trigger: Ui.empty(), content: Ui.empty(), open: Bool.False })),
		case("tooltip", (56, 7560, 915), || Ui.tooltip({ text: "Help" }, Ui.empty())),
		case("charts view", (27584, 6738931, 16800), || Charts.tea_view(empty_chart, {})),
		case("lazy", (9, 1537, 53), || Ui.lazy("k", || Ui.empty())),
	]

	## What a view costs to diff when nothing changed, and when one prop changed.
	Diff : { name : Str, unchanged : Cost, changed : Cost, view : (U64 -> Ui.View(Msg)) }

	diffs : List(Diff)
	diffs = [
		diff("text", (5, 2600, 0), (7, 2650, 15), |m| Ui.text(if (m % 2 == 0) "Text" else "Next")),
		diff("vstack spacing", (4, 1757, 0), (6, 1898, 35), |m| Ui.vstack({ spacing: if (m % 2 == 0) 12 else 16 }, [])),
		diff("button emphasis", (9, 5560, 0), (27, 8170, 440), |m| Ui.button("Button", { on_press: Handled(|_| Noop), emphasis: if (m % 2 == 0) Standard else Accent })),
		diff("text_field value", (27, 11420, 0), (29, 11565, 35), |m| Ui.text_field(if (m % 2 == 0) "a" else "b", { label: "Field", on_input: Handled(|_| Noop) })),
		diff("checkbox checked", (15, 7255, 0), (33, 8875, 415), |m| Ui.checkbox("Check", { checked: m % 2 == 0, on_change: Handled(|_| Noop) })),
		diff("slider value", (25, 10530, 0), (33, 11310, 145), |m| Ui.slider(if (m % 2 == 0) 0 else 1, { label: "Slider", on_change: Handled(|_| Noop) })),
		diff("panel radius", (6, 2134, 0), (8, 2278, 26), |m| Ui.panel({ radius: if (m % 2 == 0) 4 else 8 }, Ui.empty())),
		diff("progress_bar progress", (7, 3670, 0), (15, 4455, 148), |m| Ui.progress_bar(Determinate({ completed: if (m % 2 == 0) 1 else 2, total: 10 }), { label: "Bar" })),
		diff("info_bar severity", (14, 4840, 0), (27, 6410, 340), |m| Ui.info_bar({ title: "Note", severity: if (m % 2 == 0) Informational else Warning })),
	]

	## The builders of `TeaUi.roc` that no case mounts.
	missing : List(Builder) -> List(Str)
	missing = |judged| {
		first_word = |name| name.split_on(" ").first() ?? name
		mounts = judged.map(|{ name, .. }| first_word(name))
		ui_source.split_on("\n").keep_oks(builder_name).drop_if(|name| mounts.contains(name))
	}

	## The builders that cost more than they may, and those whose later copies
	## cost more than the earlier ones, each with its cost.
	over! : List(Builder) => List(Str)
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

	## The diff cases that emit unexpected command bytes, cost more than they
	## may, or grow steeper than linear with the number of copies.
	over_diff! : List(Diff) => List(Str)
	over_diff! = |judged| {
		var $over = []
		for { name, unchanged, changed, view } in judged {
			u_few = diff_unchanged!("${name} unchanged few", 16, view)
			u_some = diff_unchanged!("${name} unchanged some", 64, view)
			u_many = diff_unchanged!("${name} unchanged many", 256, view)
			u_cost = each(u_many, u_some, 192)
			u_earlier = each(u_some, u_few, 48)
			if u_many.commands != 0 or u_cost.allocs > unchanged.allocs or u_cost.bytes > unchanged.bytes or u_cost.commands != unchanged.commands {
				$over = $over.append("unchanged diff of ${name}: ${show(u_cost)} (total cmds ${u_many.commands.to_str()}), of at most ${show(unchanged)}")
			}
			if steeper(u_few, u_some, u_many) {
				$over = $over.append("unchanged diff of ${name}: a later copy costs ${show(u_cost)}, and an earlier one ${show(u_earlier)}")
			}

			c_few = diff_changed!("${name} changed few", 16, view)
			c_some = diff_changed!("${name} changed some", 64, view)
			c_many = diff_changed!("${name} changed many", 256, view)
			c_cost = each(c_many, c_some, 192)
			c_earlier = each(c_some, c_few, 48)
			if c_cost.commands == 0 or c_cost.allocs > changed.allocs or c_cost.bytes > changed.bytes or c_cost.commands > changed.commands {
				$over = $over.append("changed diff of ${name}: ${show(c_cost)}, of at most ${show(changed)}")
			}
			if steeper(c_few, c_some, c_many) {
				$over = $over.append("changed diff of ${name}: a later copy costs ${show(c_cost)}, and an earlier one ${show(c_earlier)}")
			}
		}
		$over
	}
}

## A builder is declared as a member of `TeaUi` whose result is a view of `msg`.
builder_name : Str -> Try(Str, [NotABuilder])
builder_name = |line| match line.split_first(" : ") {
	Ok({ before, after }) if before.starts_with("\t") and !before.starts_with("\t\t") and after.contains("-> ") and after.ends_with("-> View(msg)") => Ok(before.drop_prefix("\t"))
	_ => Err(NotABuilder)
}

expect builder_name("\tpanel : PanelProps, View(msg) -> View(msg)") == Ok("panel")
expect builder_name("\tempty : () -> View(msg)") == Ok("empty")
expect builder_name("\tdecode_window_placement : Str -> Try(WindowPlacement, [InvalidPlacementPayload])") == Err(NotABuilder)
expect builder_name("\t\tpage : Str -> View(msg),") == Err(NotABuilder)

steeper : TeaBuilderCost.Cost, TeaBuilderCost.Cost, TeaBuilderCost.Cost -> Bool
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

each : TeaBuilderCost.Cost, TeaBuilderCost.Cost, U64 -> TeaBuilderCost.Cost
each = |more, less, added| {
	one = |a, b| (a - b + added - 1) // added
	{ allocs: one(more.allocs, less.allocs), bytes: one(more.bytes, less.bytes), commands: one(more.commands, less.commands) }
}

show : TeaBuilderCost.Cost -> Str
show = |cost| "${cost.allocs.to_str()} allocations, ${cost.bytes.to_str()} bytes and ${cost.commands.to_str()} bytes of commands"

sample_date : Ui.DateSelection
sample_date = Date(Ui.CivilDate.{ year: 2026, month: 1, day: 1 })

sample_time : Ui.TimeSelection
sample_time = Time(Ui.CivilTime.{ hour: 9, minute: 0 })

empty_chart : Viz.Plan
empty_chart = Charts.bar_plan({ title: "Chart", categories: ["A"], series: [{ key: "s", label: "S", values: [1] }] }) ?? crash "A chart can be valid."

case = |name, (allocs, bytes, commands), view| { name, view, most: { allocs, bytes, commands } }

diff = |name, (ua, ub, uc), (ca, cb, cc), view| { name, view, unchanged: { allocs: ua, bytes: ub, commands: uc }, changed: { allocs: ca, bytes: cb, commands: cc } }

mounted! = |region, count, view| {
	prog = Tea.program({
		init: || ({}, Tea.none()),
		update: |model, msg| match msg {
			Next | Noop => (model, Tea.none())
		},
		view: |_| {
			var $views = List.with_capacity(count)
			while $views.len() < count {
				$views = $views.append(view())
			}
			Ui.vstack({}, $views)
		},
	})
	driver = Program.driver(prog)
	measurement = Star.start_measure!(region)
	(_, commands, _) = (driver.init)([], [])
	stats = measurement.finish!()
	{ allocs: stats.allocs, bytes: stats.requested_bytes, commands: commands.len() }
}

diff_step! = |region, count, view, next_model| {
	prog = Tea.program({
		init: || (0.U64, Tea.none()),
		update: |model, msg| match msg {
			Next => (next_model(model), Tea.none())
			Noop => (model, Tea.none())
		},
		view: |model| {
			var $views = List.with_capacity(count)
			while $views.len() < count {
				$views = $views.append(view(model))
			}
			Ui.window({ close: Handle(Next) }, Ui.vstack({}, $views))
		},
	})
	driver = Program.driver(prog)
	(mounted, _, _) = (driver.init)([], [])
	(before, _, _) = (driver.event)(mounted, [], [], 1, 1, [0, 0])
	measurement = Star.start_measure!(region)
	(_, commands, _) = (driver.event)(before, [], [], 1, 1, [0, 0])
	stats = measurement.finish!()
	{ allocs: stats.allocs, bytes: stats.requested_bytes, commands: commands.len() }
}

diff_unchanged! = |region, count, view| diff_step!(region, count, view, |m| m)

diff_changed! = |region, count, view| diff_step!(region, count, view, |m| m + 1)
