import logic.Ledger
import pf.Charts
import pf.Diagrams
import pf.Evidence
import pf.Reports
import pf.Viz

## Project the quarterly accounts into views and a reviewable export snapshot.
Review := [].{
	Filter : [All, Only(Str)]
	Frozen : { snapshot : Reports.Snapshot, pairs : Viz.Plan, caption : Str }

	tree : Ledger.Review -> Viz.Plan
	tree = |state| {
		children = Ledger.review({ ..state.scenario, order: LedgerOrder }).rows.map(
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
		var $steps = [Charts.BridgeStep.{ key: "plan", label: "Plan", kind: Opening(120) }]
		for row in state.rows {
			match Ledger.impact(row) {
				Known(delta) => {
					label = if (row.key == "goods") "Goods" else row.label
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
				decimals: 1,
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
			origin = if (row.key == "freight" and row.forecast != NotReceived) "${row.reference}  ·  $7.5m less ${Ledger.money(state.scenario.recovery.to_i64())} recovered" else row.reference
			{
				heading: row.label,
				amount: "${Ledger.money(row.plan)} planned → ${Ledger.display(row.forecast)} forecast",
				source: origin,
				impact: "Profit impact  ${Ledger.display(Ledger.impact(row))}",
			}
		}
		Err(_) => {
			heading: "Operating profit",
			amount: "$12.0m planned → ${Ledger.display(state.profit)} forecast",
			source: "P05 · Revenue less cost of goods, operations and freight",
			impact: match state.profit {
				Known(value) => "Variance  ${Ledger.money(value - 120)}"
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
			plan = Evidence.Measure.{ key: "${row.key}.plan", label: row.label, unit: "USD m", period: "Q2", origin: Recorded(decimal(row.plan)), source: { reference: "Approved plan", owner: "Planning" } }
			match row.forecast {
				Known(value) => {
					forecast = { ..plan, key: "${row.key}.forecast", origin: Estimate(decimal(value)), source: { reference: row.reference, owner: "Finance", as_of: "Q2 close" } }
					operands = if (row.role == Income) { left: forecast.key, right: plan.key } else { left: plan.key, right: forecast.key }
					impact = { ..plan, key: "${row.key}.impact", origin: Difference(operands), source: { reference: "Signed profit effect" } }
					observations = Evidence.evaluate([plan, forecast, impact]) ? InvalidMeasure
					$rows = $rows.append(Reports.Row.{ key: row.key, label: row.label, values: observations.map(|obs| Number(obs.amount)) })
					for observation in observations {
						column = if (observation.measure.key == plan.key) "plan" else if (observation.measure.key == forecast.key) "forecast" else "impact"
						$sources = $sources.append(Reports.Source.{ row: row.key, column, observation })
					}
				}
				NotReceived => {
					observations = Evidence.evaluate([plan]) ? InvalidMeasure
					for observation in observations {
						$sources = $sources.append(Reports.Source.{ row: row.key, column: "plan", observation })
					}
					$rows = $rows.append(Reports.Row.{ key: row.key, label: row.label, values: [Number(decimal(row.plan)), Missing("Invoice"), Missing("Invoice")] })
				}
			}
		}
		recovery = Ledger.money(state.scenario.recovery.to_i64())
		scope = match filter {
			All => "All drivers"
			Only(key) => key
		}
		snapshot = Reports.freeze({
			title: "Q2 operating review",
			revision: state.scenario.revision,
			columns: [{ key: "plan", label: "Plan", unit: "USD m" }, { key: "forecast", label: "Forecast", unit: "USD m" }, { key: "impact", label: "Profit impact", unit: "USD m" }],
			rows: $rows,
			sources: $sources,
			provenance: IncludeSources,
			filters: [scope],
			assumptions: ["Freight recovery ${recovery}"],
			notes: if (filter == All) ["Operating profit ${Ledger.display(state.profit)}"] else [],
			palette: [0x28658B, 0x13836C, 0xB45424],
		}) ? InvalidReport
		Ok({ snapshot, pairs: pairs(visible, state.scenario.revision), caption: "${scope}  ·  ${recovery} recovered  ·  Revision ${state.scenario.revision.to_str()}" })
	}
}

decimal : I64 -> Evidence.Decimal
decimal = |n| { unscaled: n.to_i128(), scale: 1 }

pairs : List(Ledger.Row), U64 -> Viz.Plan
pairs = |rows, revision| {
	plan = Charts.dumbbell({
		title: "Plan and forecast",
		revision,
		width: 600,
		height: 250,
		baseline: IncludeZero,
		rows: rows.map(
			|row| Charts.Pair.{
				key: row.key,
				label: row.label,
				left: Value(row.plan.to_f64() / 10),
				right: match row.forecast {
					Known(amount) => Value(amount.to_f64() / 10)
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
				Known(value) => "${Ledger.money(value - row.plan)} over plan"
			}
			placement = if (rows.len() == 1) Above else After
			Viz.annotate(plan, [{ key: "freight", placement, text }])
		}
	}
}

## All three projections use the same signed amounts and stable keys.
expect {
	state = Ledger.review({ recovery: 9, order: ImpactOrder })
	match Review.freeze(state, Only("freight")) {
		Ok(frozen) => {
			csv = Reports.csv(frozen.snapshot)
			Review.tree(state).rows.any(|row| row.key == "freight")
				and Review.bridge(state).is_ok()
				and frozen.pairs.rows.map(|r| r.key) == ["freight"]
				and Viz.svg(frozen.pairs).contains("$0.6m over plan") and !Viz.svg(frozen.pairs).contains("Revenue")
				and Reports.table(frozen.snapshot).context.contains(["Assumption", "Freight recovery $0.9m"])
				and csv.contains("freight,Freight,6.0,6.6,-0.6") and !csv.contains("revenue")
				and Review.message(Ledger.review({ source: BadTotal })).contains("Check profit")
				and Review.message(Ledger.review({ source: MissingFreight })).contains("F04")
		}
		Err(_) => Bool.False
	}
}

## An incomplete close keeps the approved amount. A bad close blocks export.
expect {
	incomplete = Ledger.review({ source: MissingFreight })
	bad = Ledger.review({ source: BadTotal })
	match Review.freeze(incomplete, Only("freight")) {
		Ok(item) => {
			table = Reports.table(item.snapshot)
			table.sources.len() == 2 and Reports.csv(item.snapshot).contains("Missing")
				and Review.freeze(bad, All).is_err()
				and Review.freeze(incomplete, Only("other")).is_err()
		}
		Err(_) => Bool.False
	}
}

## Exact signed observations match an integer oracle, regardless of definition
## order. The public report sees one derived value and no private inputs.
check_report : U64 -> Bool
check_report = |seed| {
	a = (seed % 1_000_000).to_i128() - 500_000
	b = ((seed // 1_000_000) % 1_000_000).to_i128() - 500_000
	first = Evidence.Measure.{ key: "private.plan", label: "Plan", unit: "USD", period: "Q1", origin: Recorded({ unscaled: a, scale: 2 }) }
	second = { ..first, key: "private.forecast", origin: Estimate({ unscaled: b, scale: 2 }) }
	delta = { ..first, key: "delta", source: { reference: "private.source" }, origin: Difference({ left: second.key, right: first.key }) }
	measures = if (seed % 2 == 0) [first, second, delta] else [delta, first, second]
	values = Evidence.evaluate(measures) ?? crash "Valid forecast rejected"
	obs = values.find_first(|v| v.measure.key == "delta") ?? crash "Missing derived measure"
	if obs.amount.unscaled != b - a or obs.amount.scale != 2 or obs.basis != Estimated {
		return Bool.False
	}
	prefix = ["+", "-", "=", "@", "＝", "＋", "－", "＠"].get(seed % 8) ?? crash "Invalid prefix"
	name = "${prefix}input"
	row = Reports.Row.{ key: "visible", label: name, values: [Number(obs.amount)] }
	props = Reports.FreezeProps.{ title: "Scenario", revision: seed, columns: [{ key: "impact", label: "Impact", unit: "USD" }], rows: [row], sources: [{ row: "visible", column: "impact", observation: obs }] }
	snapshot = Reports.freeze(props) ?? crash "Valid amount rejected"
	table = Reports.table(snapshot)
	csv = Reports.csv(snapshot)
	wrong = { ..row, values: [Number({ unscaled: b - a + 1, scale: 2 })] }
	table.revision == seed
		and !table.sources.any(|source| source.any(|field| field.contains("private.")))
		and csv.ends_with("visible,'${name},${obs.amount.to_canonical_str()}")
		and Reports.freeze({ ..props, rows: [wrong] }) == Err(SourceMismatch("delta"))
}

expect {
	var $seed = 0.U64
	while $seed < 128 {
		if !check_report($seed * 999_999_937) {
			crash "Report lost precision or exposed hidden evidence"
		}
		$seed = $seed + 1
	}
	check_report(U64.highest)
}
