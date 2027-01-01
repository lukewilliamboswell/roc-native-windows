import logic.Harbourline
import pf.Dashboard
import pf.Signals as Engine
import pf.Viz
import Panels
import Analytics

initial_size : Dashboard.Breakpoint
initial_size = Expanded

initial_route : Viz.Pick
initial_route = Entity("central")

initial_week : Viz.Pick
initial_week = Cleared

initial_project : Viz.Pick
initial_project = Entity("routing")

## One store keeps plans, selections and frozen finance reports across tabs.
Desk := [Operations].{
	store = Engine.store(
		Desk.Operations,
		{
			game: Engine.cell(Harbourline.start(Harbourline.default_seed)),
			outlook: Engine.cell(Harbourline.outlook(Harbourline.start(Harbourline.default_seed))),
			plan: Engine.cell(Harbourline.default_plan),
			report: Engine.cell(Harbourline.forecast(Harbourline.start(Harbourline.default_seed), Harbourline.default_plan)),
			section: Engine.cell("overview"),
			breakpoint: Engine.cell(initial_size),
			reset: Engine.cell(""),
			route: Engine.cell(initial_route),
			week: Engine.cell(initial_week),
			model: Engine.cell(Analytics.initial),
			pick: Engine.cell(initial_project),
			export: Engine.cell(""),
			status: Engine.cell(""),
			finance: Panels.finance,
			service: Panels.service,
		}.Engine.Cells,
	)

	cells = Desk.store.cells()

	## Compute the sample once per edit so each view shares the same forecast.
	plan_writes : Harbourline.Game, Harbourline.Plan -> List(Engine.Write(_))
	plan_writes = |game, plan| [
		Desk.cells.plan.set(plan),
		Desk.cells.report.set(Harbourline.forecast(game, plan)),
	]
}
