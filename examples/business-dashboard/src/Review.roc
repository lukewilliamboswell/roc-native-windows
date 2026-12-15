import logic.Ledger
import pf.Charts
import pf.Diagrams
import pf.Evidence
import pf.Reports
import pf.Viz

## Project the quarterly accounts into views and a reviewable export snapshot.
Review := [].{
	Filter : [All, Only(Str)]

	## Only freeze can pair an account table with its rendered comparison.
	Frozen :: { snapshot : Reports.Snapshot, pairs : Viz.Plan, caption : Str }.{
		is_eq : _

		snapshot : Frozen -> Reports.Snapshot
		snapshot = |Frozen.(f)| f.snapshot

		chart : Frozen -> Viz.Plan
		chart = |Frozen.(f)| f.pairs

		caption : Frozen -> Str
		caption = |Frozen.(f)| f.caption
	}

	comparison_size : { width : U32, height : U32 }
	comparison_size = { width: 600, height: 250 }

	tree : Ledger.Review -> Viz.Plan
	tree = |state| {
		children = state.rows.map(
			|row| Diagrams.Layout.Node.{
				key: row.key,
				label: row.label,
				detail: Ledger.display(row.forecast),
				parent: Parent("profit"),
				relation: if (row.role == Expense) Subtract else Add,
			},
		)
		root = Diagrams.Layout.Node.{ key: "profit", label: "Profit", detail: Ledger.display(state.profit) }
		Diagrams.tree({ title: "Operating profit", root: "profit", nodes: [root].concat(children), revision: state.scenario.revision }) ?? crash "Review.tree: invalid built-in account hierarchy"
	}

	comparison : Ledger.Review -> Viz.Plan
	comparison = |state| pairs(state.rows, state.scenario.revision)

	bridge : Ledger.Review -> Try(Viz.Plan, [InvoiceMissing, BalanceError(Charts.ComparisonError)])
	bridge = |state| {
		var $steps = [Charts.BridgeStep.{ key: "plan", label: "Plan", kind: Opening(state.baseline) }]
		for row in state.rows {
			match Ledger.impact(row) {
				Known(delta) => {
					label = row.label
					$steps = $steps.append(Charts.BridgeStep.{ key: row.key, label, kind: Change(delta) })
				}
				NotReceived => return Err(InvoiceMissing)
			}
		}
		match state.reported {
			Known(close) => Charts.bridge({
				title: "Profit bridge",
				revision: state.scenario.revision,
				steps: $steps.append(Charts.BridgeStep.{ key: "profit", label: "Forecast", kind: Closing(close) }),
				decimals: 0,
				width: 600,
				height: 250,
			}).map_err(|error| BalanceError(error))
			NotReceived => Err(InvoiceMissing)
		}
	}

	message : Ledger.Review -> Str
	message = |state| match Review.bridge(state) {
		Err(InvoiceMissing) => "F04 is missing. Forecast profit is unknown until the freight invoice arrives."
		Err(BalanceError(Mismatch({ expected, actual, key }))) => "Check ${key}. The ledger reports ${Ledger.money(actual)} but the drivers total ${Ledger.money(expected)}."
		Err(BalanceError(_)) => "The ledger is inconsistent."
		Ok(_) => ""
	}

	evidence : Ledger.Review, Str -> { heading : Str, amount : Str, source : Str, impact : Str }
	evidence = |state, key| match state.rows.find_first(|row| row.key == key) {
		Ok(row) => {
			origin = if (row.key == "freight" and row.forecast != NotReceived) "${row.reference}  ·  ${Ledger.money(state.scenario.recovery.to_i64() * 100)} recovered" else row.reference
			{
				heading: row.label,
				amount: "${Ledger.money(row.plan)} planned → ${Ledger.display(row.forecast)} forecast",
				source: origin,
				impact: "Profit impact  ${Ledger.display(Ledger.impact(row))}",
			}
		}
		Err(_) => {
			heading: "Operating profit",
			amount: "${Ledger.money(state.baseline)} planned → ${Ledger.display(state.profit)} forecast",
			source: "P05 · Revenue less spoilage, operations and freight",
			impact: match state.profit {
				Known(value) => "Variance  ${Ledger.money(value - state.baseline)}"
				NotReceived => "Variance unavailable"
			},
		}
	}

	## Freeze the exact subset and order. Never derive totals from missing charges.
	freeze : Ledger.Review, Filter -> Try(Frozen, [NoSelection, ReconcileFirst, InvalidMeasure(Evidence.Error), InvalidReport(Reports.Error)])
	freeze = |state, filter| {
		if state.scenario.source == BadTotal {
			return Err(ReconcileFirst)
		}
		visible = Ledger.visible(state, filter)
		if visible.is_empty() {
			return Err(NoSelection)
		}
		var $sources = []
		var $rows = []
		for row in visible {
			plan = Evidence.Measure.{ key: "${row.key}.plan", label: row.label, unit: "USD", period: "Week ${state.week.to_str()}", origin: Recorded(decimal(row.plan)), source: { reference: "No intervention", owner: "Planning" } }
			match row.forecast {
				Known(value) => {
					forecast = { ..plan, key: "${row.key}.forecast", origin: Estimate(decimal(value)), source: { reference: row.reference, owner: "Finance", as_of: "Week ${state.week.to_str()}" } }
					operands = if (row.role == Income) { left: forecast.key, right: plan.key } else { left: plan.key, right: forecast.key }
					impact = { ..plan, key: "${row.key}.impact", origin: Difference(operands), source: { reference: "Signed profit effect" } }
					observations = Evidence.evaluate([plan, forecast, impact]) ? InvalidMeasure
					var $cells = []
					for observation in observations {
						column = if (observation.measure.key == plan.key) "plan" else if (observation.measure.key == forecast.key) "forecast" else "impact"
						amount = observation.amount
						$cells = $cells.append({ column, value: Number({ unscaled: amount.unscaled, scale: amount.scale }) })
						$sources = $sources.append(Reports.Source.{ row: row.key, column, observation })
					}
					$rows = $rows.append({ key: row.key, label: row.label, cells: $cells })
				}
				NotReceived => {
					observations = Evidence.evaluate([plan]) ? InvalidMeasure
					for observation in observations {
						$sources = $sources.append(Reports.Source.{ row: row.key, column: "plan", observation })
					}
					$rows = $rows.append({
						key: row.key,
						label: row.label,
						cells: [
							{ column: "plan", value: Number({ unscaled: row.plan.to_i128(), scale: 0 }) },
							{ column: "forecast", value: Missing("Invoice") },
							{ column: "impact", value: Missing("Invoice") },
						],
					})
				}
			}
		}
		recovery = Ledger.money(state.scenario.recovery.to_i64() * 100)
		scope = match filter {
			All => "All drivers"
			Only(key) => key
		}
		snapshot = Reports.freeze({
			title: "Harbourline · Week ${state.week.to_str()}",
			revision: state.scenario.revision,
			columns: [
				{ key: "plan", label: "Plan", unit: Unit("USD") },
				{ key: "forecast", label: "Forecast", unit: Unit("USD") },
				{ key: "impact", label: "Profit impact", unit: Unit("USD") },
			],
			rows: $rows,
			sources: $sources,
			provenance: IncludeSources,
			filters: [scope],
			assumptions: ["Freight recovery ${recovery}"],
			notes: if (filter == All) ["Operating profit ${Ledger.display(state.profit)}"] else [],
			palette: [0x28658B, 0x13836C, 0xB45424],
		}) ? InvalidReport
		Ok(Frozen.({ snapshot, pairs: pairs(visible, state.scenario.revision), caption: "Week ${state.week.to_str()}  ·  ${scope}  ·  ${recovery} recovered  ·  Revision ${state.scenario.revision.to_str()}" }))
	}
}

decimal : I64 -> Evidence.Decimal
decimal = |n| { unscaled: n.to_i128(), scale: 0 }

pairs : List(Ledger.Row), U64 -> Viz.Plan
pairs = |rows, revision| {
	plan = Charts.dumbbell({
		title: "Plan and forecast",
		revision,
		width: Review.comparison_size.width.to_f32(),
		height: Review.comparison_size.height.to_f32(),
		baseline: IncludeZero,
		rows: rows.map(
			|row| Charts.Pair.{
				key: row.key,
				label: row.label,
				left: Value(row.plan.to_f64()),
				right: match row.forecast {
					Known(amount) => Value(amount.to_f64())
					NotReceived => Missing("Invoice")
				},
			},
		),
	}) ?? crash "Review.comparison: invalid built-in account keys"

	match rows.find_first(|row| row.key == "freight") {
		Err(_) => plan
		Ok(row) => {
			text = match row.forecast {
				NotReceived => "Awaiting invoice"
				Known(value) if value == row.plan => "On plan"
				Known(value) if value < row.plan => "${Ledger.money(row.plan - value)} under plan"
				Known(value) => "${Ledger.money(value - row.plan)} over plan"
			}
			placement = if (rows.len() == 1) Above else After
			Viz.annotate(plan, [{ key: "freight", placement, text }])
		}
	}
}

## The frozen comparison and CSV keep only the selected driver after sorting.
expect {
	state = Ledger.review({ recovery: 9, order: ImpactOrder })
	frozen = Review.freeze(state, Only("freight"))?
	svg = Viz.svg(frozen.chart())
	actual = {
		tree: Review.tree(state).rows.any(|row| row.key == "freight"),
		bridge: Review.bridge(state).is_ok(),
		drivers: frozen.chart().rows.map(|row| row.key),
		credit: svg.contains("$900 under plan"),
		included_revenue: svg.contains("Revenue"),
		csv: Reports.csv(frozen.snapshot()).ends_with(",900"),
	}
	actual == {
		tree: Bool.True,
		bridge: Bool.True,
		drivers: ["freight"],
		credit: Bool.True,
		included_revenue: Bool.False,
		csv: Bool.True,
	}
}

## An incomplete close retains only approved facts and names the missing invoice.
expect {
	incomplete = Ledger.review({ source: MissingFreight })
	frozen = Review.freeze(incomplete, Only("freight"))?
	var $columns = []
	match frozen.snapshot().evidence() {
		Evidence(table) => {
			for row in table.rows {
				for cell in row.cells {
					if cell.column == "column" {
						$columns = $columns.append(cell.value)
					}
				}
			}
		}
		NoEvidence => {}
	}
	$columns == [Text("plan")] and Reports.csv(frozen.snapshot()).ends_with(",Missing: Invoice,Missing: Invoice") and Review.message(incomplete).contains("F04")
}

## A bad close or a selection outside the ledger cannot replace the prior freeze.
expect {
	bad = Ledger.review({ source: BadTotal })
	match (Review.freeze(bad, All), Review.freeze(Ledger.review({}), Only("other"))) {
		(Err(ReconcileFirst), Err(NoSelection)) => Review.message(bad).contains("Check profit")
		_ => Bool.False
	}
}
