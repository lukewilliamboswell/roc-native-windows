app [grants, main] {
	docx: "https://github.com/lukewilliamboswell/roc-docx/releases/download/0.4.1-rc1/EY14QFEsHsY9G8spny8TttQxXeymi9Gs9NdrEbNLKUbG.tar.zst",
	logic: "../logic/main.roc",
	pdf: "https://github.com/lukewilliamboswell/roc-pdf/releases/download/0.7.0/92FuzV6jfMirJt255b2HbswRf1xgAX7XFQQ6DdYosc5J.tar.zst",
	pf: platform "../../../platform/main.roc",
	xlsx: "https://github.com/lukewilliamboswell/roc-xlsx/releases/download/0.3.0-rc2/GH294uDGAzbsEDG9qiCQvH7XSrmoqpzpdpp5NpGPo3DC.tar.zst",
}

import logic.Harbourline
import pf.Dashboard
import pf.Grants
import pf.Program
import pf.Signals as Engine exposing [Elem, Signal]
import pf.SignalsUi as Ui
import Analytics
import Desk
import Exports
import Investment
import Operations
import Service

grants = Grants.use([Grants.files, Grants.workers])

main : Program.Program(_)
main = Engine.program_store(
	{ media: Dashboard.breakpoint_queries },
	|boot| Desk.store.with_initial(cells.breakpoint, Dashboard.initial_breakpoint(boot)),
	|boot| view(Dashboard.initial_breakpoint(boot)),
).with_workers([Service.place.registration()])

cells = Desk.cells

sections : List(Ui.Choice)
sections = [
	{ key: "overview", label: "Weekly plan" },
	{ key: "portfolio", label: "Investment" },
	{ key: "service", label: "Service operations" },
	{ key: "finance", label: "Finance" },
	{ key: "history", label: "Quarter log" },
]

## Preserve the operating policy across weeks. A capital order is a one-time purchase.
advance : Harbourline.Game, Harbourline.Plan -> List(Engine.Write(_))
advance = |game, plan| {
	next = Harbourline.advance(game, plan)
	if next.history.len() == game.history.len() {
		return []
	}
	revised = if (next.finished) plan else { ..plan, project: "none" }
	Desk.plan_writes(next, revised).concat([
		cells.game.set(next),
		cells.outlook.set(Harbourline.outlook(next)),
		cells.week.set(Entity(game.week.to_str())),
		cells.section.set(if (next.finished) "history" else "overview"),
	])
}

restart : U64 -> List(Engine.Write(_))
restart = |seed| {
	game = Harbourline.start(seed)
	Desk.plan_writes(game, Harbourline.default_plan).concat([
		cells.game.set(game),
		cells.outlook.set(Harbourline.outlook(game)),
		cells.section.set("overview"),
		cells.route.set(Entity("central")),
		cells.week.set(Cleared),
		cells.pick.set(Entity("routing")),
		cells.model.set(Analytics.initial),
		cells.status.set(""),
		cells.reset.set(""),
	]).concat(Exports.reset()).concat(Service.reset())
}

restart_dialog : () -> Elem(Engine.StoreRoot(_))
restart_dialog = || {
	close = Engine.handle(|_| [cells.reset.set("")])
	seed = cells.game.signal().map(|game| game.seed)
	Ui.dialog(
		{
			title: "Start another quarter?",
			open: cells.reset.signal().map(|key| !key.is_empty()),
			on_close_request: close,
			size: Custom(490),
			footer: Footer(
				Ui.hstack(
					{ spacing: 8, align: Center },
					[
						Ui.button("Cancel", { on_press: Engine.handle(|_| [cells.reset.set("")]) }),
						Ui.spacer(),
						Ui.button("Replay quarter", { on_press: Engine.handle_by(seed, |s, _| restart(s)) }),
						Ui.button("New scenario", { emphasis: Accent, on_press: Engine.handle_by(seed, |s, _| restart(s + 1)) }),
					],
				),
			),
		},
		Ui.vstack(
			{ align: Stretch, spacing: 8 },
			[
				Ui.text("This clears the current plan, results and unsaved reports."),
				Ui.text_with(seed.map(|s| "Replay scenario ${s.to_str()} to try a different strategy against the same events. A new scenario changes demand and incidents."), { tone: SecondaryText }),
			],
		),
	)
}

header : () -> Elem(Engine.StoreRoot(_))
header = || {
	game = cells.game.signal()
	decision = { game, plan: cells.plan.signal(), report: cells.report.signal() }.Signal
	week = game.map(|g| if (g.finished) "Quarter complete" else "Week ${g.week.to_str()} of 13")
	buttons = Ui.hstack(
		{ align: Center, spacing: 10 },
		[
			Ui.button("New quarter", { on_press: Engine.handle(|_| [cells.reset.set("confirm")]) }),
			Ui.button(
				"Advance week",
				{
					emphasis: Accent,
					icon: Engine.const(IconGlyph(Codepoint(0xE72A))),
					enabled: decision.map(|d| !d.game.finished and d.report.approval == Approved),
					on_press: Engine.handle_by(decision, |d, _| advance(d.game, d.plan)),
				},
			),
		],
	)
	Engine.when(
		cells.breakpoint.signal().map(|bp| bp == Compact or bp == Medium),
		|| Ui.vstack(
			{ align: Stretch, spacing: 8 },
			[
				Ui.hstack(
					{ align: Center },
					[
						Ui.text_with("Harbourline", { style: Subtitle }),
						Ui.spacer(),
						Ui.text_with(week, { style: BodyStrong }),
					],
				),
				Ui.hstack(
					{ align: Center, stack_below: 510, spacing: 8 },
					[
						Ui.text_with(game.map(|g| "${Operations.money(g.budget)} capital available"), { tone: SecondaryText }),
						Ui.spacer(),
						buttons,
					],
				),
			],
		),
		|| Ui.hstack(
			{ align: Center, spacing: 22 },
			[
				Ui.hstack(
					{ align: Center, spacing: 12 },
					[
						Engine.element(
							"prim-box",
							[Engine.attr("fill", "#006C68FF"), Engine.attr("radius", "9"), Engine.attr("layout-w", "44"), Engine.attr("layout-h", "44"), Engine.attr("layout-align", "center"), Engine.attr("layout-justify", "center")],
							[
								Engine.element("prim-text", [Engine.attr("font-weight", "700"), Engine.attr("font-size", "26"), Engine.attr("color", "#FFFFFFFF")], [Engine.text("H")]),
							],
						),
						Ui.vstack(
							{ spacing: 0 },
							[
								Ui.text_with("Harbourline", { style: Title }),
								Ui.text_with("Cold chain operations", { style: Caption, tone: SecondaryText }),
							],
						),
					],
				),
				Ui.flex(
					1,
					Ui.vstack(
						{ spacing: 4, align: Stretch },
						[
							Ui.hstack(
								{ align: Center, stack_below: 460 },
								[
									Ui.text_with(week, { style: BodyStrong, numerals: Tabular }),
									Ui.spacer(),
									Ui.text_with(game.map(|g| if (g.history.is_empty()) "Targets   95% service   ·   14% margin   ·   ≤145 lost" else "To date    ${Operations.display_percent(g.service)} service   ·   ${Operations.display_percent(g.margin)} margin   ·   ${g.losses.to_str()} lost"), { style: Caption, tone: SecondaryText, numerals: Tabular }),
								],
							),
							Ui.grid(
								{ columns: FixedColumns(13), column_gap: 4 },
								[1.I32, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13].map(
									|index| Engine.element(
										"prim-box",
										[
											Engine.attr("layout-h", "5"),
											Engine.attr("radius", "2"),
											Engine.attr_s("fill", game.map(|g| if (index < g.week or g.finished) "#006C68FF" else if (index == g.week) "#3B9D9AFF" else "#CBD9DFFF")),
										],
										[],
									),
								),
							),
						],
					),
				),
				Ui.vstack(
					{ spacing: 0 },
					[
						Ui.text_with("Capital available", { style: Caption, tone: SecondaryText }),
						Ui.text_with(game.map(|g| Operations.money(g.budget)), { style: Subtitle, numerals: Tabular }),
					],
				),
				buttons,
			],
		),
	)
}

page : () -> Elem(Engine.StoreRoot(_))
page = || Engine.switch(
	cells.section.signal(),
	sections.map(|s| s.key),
	|key| Ui.scroll_view(
		{},
		Ui.vstack(
			{ align: Stretch, spacing: 12, padding: Edges({ top: 8, bottom: 20, left: 2, right: 16 }) },
			[
				match key {
					"portfolio" => Investment.view()
					"service" => Service.view()
					"finance" => Exports.view()
					"history" => Operations.history()
					_ => Operations.overview()
				},
			],
		),
	),
)

view : Dashboard.Breakpoint -> Elem(Engine.StoreRoot(_))
view = |breakpoint| {
	selected = cells.section.signal()
	Ui.window(
		{
			title: Engine.const(Title("Harbourline  ·  Operations director")),
			appearance: Engine.const({
				scheme: Light,
				backdrop: Solid,
				accent: CustomAccent({ red: 0, green: 108, blue: 104 }),
				caption: CustomCaption({ red: 22, green: 47, blue: 64 }),
				palette: CustomPalette({
					light: { window: { red: 239, green: 243, blue: 246 }, surface: { red: 255, green: 255, blue: 255 }, text: { red: 20, green: 46, blue: 64 } },
					dark: { window: { red: 21, green: 38, blue: 51 }, surface: { red: 31, green: 55, blue: 70 }, text: { red: 232, green: 242, blue: 248 } },
				}),
			}),
			startup: { position: Centered, size: Size({ width: 1340, height: 890 }) },
			min_size: Engine.const(Constrained({ width: Dip(320), height: Dip(580) })),
		},
		Ui.vstack(
			{ spacing: 10, align: Stretch, padding: Axes({ x: 18, y: 12 }) },
			[
				Dashboard.watch_breakpoint({ initial: breakpoint, on_change: |bp| [cells.breakpoint.set(bp)] }),
				Investment.save(),
				restart_dialog(),
				header(),
				Ui.flex(
					1,
					Engine.when(
						cells.breakpoint.signal().map(|bp| bp == Compact),
						|| Ui.vstack(
							{ align: Stretch, spacing: 6 },
							[
								Ui.combo_box(
									{
										label: "Workspace",
										label_visibility: AccessibleOnly,
										selected: selected.map(|key| Selected(key)),
										on_select: Engine.handle(
											|choice| match choice {
												Selected(key) => [cells.section.set(key)]
												NoSelection => []
											},
										),
									},
									Ui.options(sections),
								),
								Ui.flex(1, page()),
							],
						),
						|| Ui.tabs({ label: "Workspace", label_visibility: AccessibleOnly, selected, on_select: Engine.handle(|key| [cells.section.set(key)]) }, sections.map(|s| Ui.tab(s.key, Engine.const(s.label))), page()),
					),
				),
			],
		),
	)
}
