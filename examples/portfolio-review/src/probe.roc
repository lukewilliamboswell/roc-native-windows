app [grants, main] { logic: "../logic/main.roc", pf: platform "../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui
import pf.Viz
import Review

grants = Grants.none

## The first click for each report builds one plan. Later clicks time a
## batch in one Roc event. Revision and scoring weight vary on each call.
## Keep the workload observable by displaying a running checksum.
State : { revision : U64, checksum : U64, name : Str }

batch = 32.U64

measure : State, Str, Str, Str, Bool -> State
measure = |state, name, category, report, svg| {
	count = if (name == state.name) batch else 1.U64
	var $sum = state.checksum
	var $i = 0.U64
	while $i < count {
		revision = state.revision + $i
		if report.is_empty() {
			$sum = $sum + revision
		} else {
			plan = Review.plan({ category, report, revision, settings: { weight: 40 + (revision % 21).to_i32_wrap(), threshold: 60, filter: "all" } })
			observed = if (svg) Viz.svg(plan).count_utf8_bytes() else plan.rows.len() + plan.marks.len()
			if observed == 0 {
				crash "No measurements"
			}
			$sum = $sum + observed
		}
		$i = $i + 1
	}
	{ revision: state.revision + count, checksum: $sum, name }
}

main : Engine.Program(_)
main = Engine.program(
	|| Engine.state(
		{ revision: 1.U64, checksum: 0.U64, name: "" },
		|state| {
			button = |name, category, report, svg| Ui.button(Engine.const(name), { on_press: state.update(|s| measure(s, name, category, report, svg)) })
			controls = Review.categories.fold([], |list, category| list.concat(Review.reports(category).map(|r| button(r.key, category, r.key, Bool.False))))
			Ui.window({}, Ui.vstack({ align: Stretch }, [Ui.text(state.signal().map(|s| s.checksum.to_str())), Ui.grid({ columns: FixedColumns(5) }, controls.concat([button("control", "", "", Bool.False), button("forecast-svg", "delivery", "forecast", Bool.True)]))]))
		},
	),
)
