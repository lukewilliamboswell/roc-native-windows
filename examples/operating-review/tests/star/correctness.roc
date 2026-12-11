app [target] {
	finance: "../../../../platform/FinanceTests.roc",
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}
import finance.Comparisons
import finance.Evidence
import logic.Ledger
import star.Fuzz

## The same preparation and reconciliation functions used by Charts. Vary
## expense signs and order, keep labels identical and include withheld costs.
comparison : U64 -> Bool
comparison = |seed| {
	plan = (seed % 1_000_001).to_i64_wrap() - 500_000
	forecast = ((seed // 1_000_001) % 1_000_001).to_i64_wrap() - 500_000
	delta = forecast - plan
	base = Comparisons.Pair.{ key: "hours", label: "Cost", left: Value(plan.to_f64()), right: Value(forecast.to_f64()) }
	tied = { ..base, key: "parts", left: base.right, right: base.left }
	absent = { ..base, key: "invoice", right: Missing("Awaiting close") }
	withheld = { ..base, key: "payroll", right: Suppressed }
	(a, b) = if (seed % 2 == 0) (base, tied) else (tied, base)
	data : Comparisons.Input
	data = { width: 600, height: 240, order: LargestGapFirst, baseline: IncludeZero, target: NoTarget, rows: [absent, a, withheld, b] }
	prepared = Comparisons.prepare(data, Deltas) ?? crash "Valid comparison rejected"
	if prepared.rows != [a, b, absent, withheld] or prepared.values.len() != 3 or Comparisons.gap(base) != Value(delta.to_f64()) or Comparisons.gap(withheld) != Suppressed {
		return Bool.False
	}
	steps : List(Comparisons.Step)
	steps = [
		{ key: "opening", label: "Plan", kind: Opening(plan) },
		{ key: "movement", label: "Change", kind: Change(delta) },
		{ key: "subtotal", label: "Subtotal", kind: Subtotal(forecast) },
		{ key: "expense", label: "Cost", kind: Change(-plan) },
		{ key: "closing", label: "Forecast", kind: Closing(delta) },
	]
	balances = Comparisons.reconcile(steps) ?? crash "Valid bridge rejected"
	bad = steps.take_first(2).append(Comparisons.Step.{ key: "wrong", label: "Subtotal", kind: Subtotal(forecast + 1) })
	corrected = balances.map(|s| s.end) == [plan, forecast, forecast, delta, delta]
	corrected and Comparisons.reconcile(bad) == Err(Mismatch({ key: "wrong", expected: forecast, actual: forecast + 1 }))
		and Comparisons.prepare({ ..data, rows: [a, a] }, Dots) == Err(DuplicateKey(a.key))
}

expect comparison(0) and comparison(1) and comparison(U64.highest)

expect {
	opening = Comparisons.Step.{ key: "plan", label: "Opening", kind: Opening(9223372036854775807) }
	adjustment = Comparisons.Step.{ key: "cost", label: "Adjustment", kind: Change(1) }
	Comparisons.reconcile([opening, adjustment]) == Err(Overflow("cost"))
}

## An independent integer calculation checks scale alignment and half-even
## ties for a signed ratio. Estimates must propagate through both branches.
evidence : U64 -> Bool
evidence = |seed| {
	a = (seed % 1_000_001).to_i128() - 500_000
	b = ((seed // 1_000_001) % 1_000_001).to_i128() - 500_000
	budget = Evidence.Measure.{ key: "budget", label: "Plan", period: "Q2", unit: "USD", origin: Recorded({ unscaled: a, scale: 1 }) }
	forecast = { ..budget, key: "forecast", origin: Estimate({ unscaled: b, scale: 2 }) }
	change = { ..budget, key: "change", origin: Difference({ left: "forecast", right: "budget" }) }
	total = { ..budget, key: "total", origin: Sum(["budget", "change"]) }
	two = { ..budget, key: "base", origin: Recorded({ unscaled: 2, scale: 2 }) }
	half = { ..budget, key: "share", unit: "ratio", origin: Ratio({ numerator: "total", denominator: "base", scale: 0 }) }
	inputs = if (seed % 2 == 0) [half, total, change, budget, forecast, two] else [two, budget, forecast, change, total, half]
	out = Evidence.evaluate(inputs) ?? crash "Valid evidence rejected"
	delta = out.find_first(|n| n.measure.key == "change") ?? crash "No difference"
	sum = out.find_first(|n| n.measure.key == "total") ?? crash "No sum"
	ratio = out.find_first(|n| n.measure.key == "share") ?? crash "No ratio"
	magnitude = b.abs()
	truncated = magnitude // 2
	nearest = if (magnitude % 4 == 3) truncated + 1 else truncated
	expected = if (b < 0) 0 - nearest else nearest
	zero = { ..two, origin: Recorded({ unscaled: 0, scale: 2 }) }
	bad = { ..budget, unit: "EUR" }
	cycle = { ..forecast, origin: Sum(["total"]) }
	delta.amount.unscaled == b - a * 10 and delta.amount.scale == 2 and delta.basis == Estimated
		and sum.amount.unscaled == b and sum.amount.scale == 2 and sum.basis == Estimated
		and ratio.amount.unscaled == expected and ratio.amount.scale == 0 and ratio.basis == Estimated
		and out.map(|o| o.measure.key) == inputs.map(|input| input.key)
		and Evidence.evaluate([half, total, change, budget, forecast, zero]) == Err(ZeroDenominator("share"))
		and Evidence.evaluate([change, bad, forecast]) == Err(MismatchedUnit("change"))
		and Evidence.evaluate([total, change, budget, cycle]) == Err(Cycle(["total", "change", "forecast", "total"]))
}

expect evidence(0) and evidence(1_000_001) and evidence(3_000_003) and evidence(U64.highest)

verify : U64 -> Fuzz.Outcome
verify = |seed| {
	recovery = (seed % 40).to_i32_wrap() - 12
	source = match (seed // 40) % 3 {
		0 => Posted
		1 => MissingFreight
		_ => BadTotal
	}
	settings = Ledger.Scenario.{ recovery, source, revision: seed }
	original = Ledger.review(settings)
	sorted = Ledger.review({ ..settings, order: ImpactOrder })
	pick = (seed // 120) % 4
	key = (original.rows.get(pick) ?? crash "missing driver").key
	if Ledger.visible(original, Only(key)) != Ledger.visible(sorted, Only(key)) or sorted.profit != original.profit {
		crash "Sorting moved a selection or changed profit"
	}
	cut = recovery.to_i64().max(0).min(15)
	if source == MissingFreight {
		if original.profit != NotReceived or original.reported != NotReceived {
			crash "A missing freight charge became zero"
		}
	} else {
		var $bridge = 120.I64
		for row in sorted.rows {
			match Ledger.impact(row) {
				Known(amount) => {
					$bridge = $bridge + amount
				}
				NotReceived => crash "Unexpected gap"
			}
		}
		if $bridge != 100 + cut or sorted.profit != Known($bridge) or (sorted.profit == sorted.reported) != (source == Posted) {
			crash "Signed contributions did not reconcile"
		}
	}
	if !comparison(seed) {
		crash "Comparison lost order, observations or signed balances"
	}
	if !evidence(seed) {
		crash "Derived amount, basis or dependencies disagree"
	}
	Fuzz.keep
}

target = Fuzz.target_with({
	name: "operating-review",
	generator: Fuzz.u64,
	test: verify,
	show: U64.to_str,
	examples: [
		Fuzz.example({ name: "negative proposal", revision: "1", make: || 0 }),
		Fuzz.example({ name: "recover nine tenths", revision: "1", make: || 21 }),
		Fuzz.example({ name: "missing invoice", revision: "1", make: || 52 }),
		Fuzz.example({ name: "overstated close", revision: "1", make: || 92 }),
		Fuzz.example({ name: "maximum", revision: "1", make: || U64.highest }),
	],
})
