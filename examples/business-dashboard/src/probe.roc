app [grants, main] { logic: "../logic/main.roc", pf: platform "../../../platform/main.roc" }

import Analytics
import pf.Grants
import pf.Program
import pf.Signals as Engine
import pf.SignalsUi as Ui
import pf.Viz

grants = Grants.none

State : { revision : U64, checksum : U64, name : Str }

Workload : [Control, Plan({ category : Str, report : Str }), ForecastSvg]

batch : U64
batch = 32

## The first click switches workload and prepares a single plan. Subsequent
## clicks vary revision and weight and include every result in the checksum.
measure : State, { name : Str, workload : Workload } -> State
measure = |state, { name, workload }| {
	count = if (name == state.name) batch else 1.U64
	var $sum = state.checksum
	for i in 0.U64..<count {
		revision = state.revision + i
		settings = { weight: 40 + (revision % 21).to_i32_wrap(), threshold: 60, filter: "all" }
		observed = match workload {
			Control => revision
			Plan({ category, report }) => {
				plan = Analytics.plan({ category, report, revision, settings })
				plan.rows.len() + plan.marks.len()
			}
			ForecastSvg => Viz.svg(Analytics.plan({ category: "delivery", report: "forecast", revision, settings })).count_utf8_bytes()
		}
		if observed == 0 {
			crash "No measurements for ${name}"
		}
		$sum = $sum + observed
	}
	{ revision: state.revision + count, checksum: $sum, name }
}

main : Program.Program(_)
main = Engine.program(
	|| Engine.state(
		{ revision: 1.U64, checksum: 0.U64, name: "" },
		|state| {
			button = |name, workload| Ui.button(Engine.const(name), { on_press: state.update(|s| measure(s, { name, workload })) })
			controls = Analytics.categories.fold(
				[],
				|list, category| list.concat(Analytics.reports(category).map(|r| button(r.key, Plan({ category, report: r.key })))),
			)
			Ui.window(
				{},
				Ui.vstack(
					{ align: Stretch },
					[
						Ui.text(state.signal().map(|s| s.checksum.to_str())),
						Ui.grid({ columns: FixedColumns(5) }, controls.concat([button("control", Control), button("forecast-svg", ForecastSvg)])),
					],
				),
			)
		},
	),
)

## Control and SVG follow the same one-plan then batch schedule as the reports.
expect {
	cold = measure({ revision: 1, checksum: 0, name: "" }, { name: "control", workload: Control })
	warm = measure(cold, { name: "control", workload: Control })
	svg = measure(warm, { name: "forecast-svg", workload: ForecastSvg })
	cold.revision == 2 and warm.revision == 2 + batch and svg.revision == 3 + batch and svg.checksum > warm.checksum
}
