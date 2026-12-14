app [target] {
	logic: "../../logic/main.roc",
	pf: "../../../../platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}
import pf.Comparisons
import pf.Evidence
import pf.Reports
import pf.MarkIds
import pf.PlotProjection
import pf.DiagramLayout as Tree
import pf.DiagramGraph as Graph
import logic.Harbourline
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

## Compare positive, negative and extreme seeds.
expect comparison(0) and comparison(1) and comparison(U64.highest)

## An overflowing step names the affected driver.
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

## Scale alignment and half-even rounding cover both signs.
expect evidence(0) and evidence(1_000_001) and evidence(3_000_003) and evidence(U64.highest)

## Derive a signed amount from private inputs. Vary cell order, formula-like
## labels and missing or suppressed data. Only the approved delta is visible.
is_safe_export : U64 -> Bool
is_safe_export = |seed| {
	plan = (seed % 1_000_000).to_i128() - 500_000
	forecast = ((seed // 1_000_000) % 1_000_000).to_i128() - 500_000
	first = Evidence.Measure.{ key: "private.plan", label: "Plan", unit: "USD", period: "Q1", origin: Recorded({ unscaled: plan, scale: 2 }) }
	second = { ..first, key: "private.forecast", origin: Estimate({ unscaled: forecast, scale: 2 }) }
	delta = { ..first, key: "delta", source: { reference: "private.source" }, origin: Difference({ left: second.key, right: first.key }) }
	measures = if (seed % 2 == 0) [first, second, delta] else [delta, first, second]
	observations = Evidence.evaluate(measures) ?? crash "is_safe_export: valid forecast rejected"
	observation = observations.find_first(|value| value.measure.key == "delta") ?? crash "is_safe_export: missing derived measure"
	prefix = ["+", "-", "=", "@", "＝", "＋", "－", "＠"].get(seed % 8) ?? crash "is_safe_export: missing formula prefix"
	label = "${prefix}input"
	amount = { column: "impact", value: Number({ unscaled: forecast - plan, scale: 2 }) }
	gap = { column: "owner", value: if (seed % 3 == 0) Suppressed else Missing("Invoice") }
	row : Reports.Row
	row = { key: "visible", label, cells: if (seed % 2 == 0) [amount, gap] else [gap, amount] }
	props = Reports.FreezeProps.{
		title: "Scenario",
		revision: seed,
		columns: [
			{ key: "impact", label: "Impact", unit: Unit("USD") },
			{ key: "owner", label: "Owner", unit: Unitless },
		],
		rows: [row],
		sources: [{ row: "visible", column: "impact", observation }],
	}
	snapshot = Reports.freeze(props) ?? crash "is_safe_export: valid amount rejected"
	for projected in snapshot.table().rows {
		if projected.cells != [amount, gap] {
			return Bool.False
		}
	}
	var $hidden = 0
	match snapshot.evidence() {
		NoEvidence => return Bool.False
		Evidence(table) => {
			for source in table.rows {
				for cell in source.cells {
					if Reports.cell_text(cell.value).contains("private.") {
						return Bool.False
					}
					if cell.column == "input" and cell.value == Suppressed {
						$hidden = $hidden + 1
					}
				}
			}
		}
	}
	wrong = { ..amount, value: Number({ unscaled: forecast - plan + 1, scale: 2 }) }
	expected = "visible,'${label},${observation.amount.to_canonical_str()},${Reports.cell_text(gap.value)}"
	snapshot.revision() == seed and $hidden == 2 and Reports.csv(snapshot).ends_with(expected)
		and Reports.freeze({ ..props, rows: [{ ..row, cells: [wrong, gap] }] }) == Err(SourceMismatch("delta"))
}

## Keep fixed replay cases on platforms without the fuzzing backend.
expect {
	var $seed = 0.U64
	while $seed < 128 {
		if !is_safe_export($seed * 999_999_937) {
			crash "is_safe_export: lost precision, order or redaction"
		}
		$seed = $seed + 1
	}
	is_safe_export(U64.highest)
}

ledger : U64 -> Bool
ledger = |seed| {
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
		var $bridge = original.baseline
		for row in sorted.rows {
			match Ledger.impact(row) {
				Known(amount) => {
					$bridge = $bridge + amount
				}
				NotReceived => crash "Unexpected gap"
			}
		}
		if $bridge != original.baseline + 100 * cut or sorted.profit != Known($bridge) or sorted.reported != Known($bridge + if (source == BadTotal) 200 else 0) {
			crash "Signed contributions did not reconcile"
		}
	}
	if !comparison(seed) {
		crash "Comparison lost order, observations or signed balances"
	}
	if !evidence(seed) {
		crash "Derived amount, basis or dependencies disagree"
	}
	if !is_safe_export(seed) {
		crash "verify: report lost precision or exposed private evidence"
	}
	Bool.True
}

## Alternate regular and forced hash collisions. Shuffle repeated business keys.
## An ID may move between positions only if the business key stays the same.
preserves_identity : U64 -> Bool
preserves_identity = |seed| {
	var $items = ["Aa", "B@", "Aa", "東京"]
	var $draw = seed.to_u32_wrap().to_u64()
	for i in 0.U64..<(seed % 13) {
		name = if (i % 3 == 0) "item-${($draw % 17).to_str()}" else "mark-${i.to_str()}"
		$items = $items.append(name)
		$draw = next($draw)
	}
	var $permuted = $items
	var $n = $items.len()
	while $n > 1 {
		$draw = next($draw)
		j = $draw % $n
		$n = $n - 1
		left = $permuted.get(j) ?? crash "generated permutation index"
		right = $permuted.get($n) ?? crash "last permutation index"
		$permuted = $permuted.set(j, right) ?? crash "left swap"
		$permuted = $permuted.set($n, left) ?? crash "right swap"
	}
	base = seed.to_u32_wrap()
	ids = |keys| MarkIds.assign(
		keys,
		{
			bucket: |key| if seed % 2 == 1 {
				key.to_utf8().fold(base, |hash, byte| (hash.to_u64() * 37 + byte.to_u64()).to_u32_wrap())
			} else match key {
				"Aa" | "B@" => base
				"東京" => (base.to_u64() + 2654435761).to_u32_wrap()
				_ => (base.to_u64() + key.to_utf8().len() % 4).to_u32_wrap()
			},
			same: |a, b| a == b,
			identity: |key| key,
		},
	)
	original = ids($items)
	shuffled = ids($permuted)
	if Set.from_list(original).len() != $items.len() or Set.from_list(shuffled).len() != $items.len() {
		return Bool.False
	}
	var $keys = Dict.empty()
	for i in 0.U64..<$items.len() {
		id = original.get(i) ?? crash "missing original ID"
		key = $items.get(i) ?? crash "missing generated key"
		$keys = $keys.insert(id, key)
	}
	for i in 0.U64..<$permuted.len() {
		id = shuffled.get(i) ?? crash "missing permuted ID"
		key = $permuted.get(i) ?? crash "missing permuted key"
		if $keys.get(id) != Ok(key) {
			return Bool.False
		}
	}
	Bool.True
}

## Advance a 32-bit shuffle state with a wider intermediate.
next : U64 -> U64
next = |value| (value * 1664525 + 1013904223).to_u32_wrap().to_u64()

## Shuffled marks retain their keys even with forced collisions.
expect preserves_identity(0) and preserves_identity(1) and preserves_identity(U64.highest)

## The integer coordinate is the oracle for both a narrow interval near
## 2^50 and a domain so wide that subtracting its endpoints overflows.
projects : U64 -> Bool
projects = |seed| {
	n = (seed % 2049).to_i64_wrap() - 1024
	expected = n.to_f32()
	origin = 1125899906842624.0.F64
	local : PlotProjection.Scale
	local = { low: origin - 1024, high: origin + 1024, start: -1024, end: 1024 }
	extreme = { ..local, low: -1.0e308, high: 1.0e308 }
	value = (n.to_f64() / 1024) * 1.0e308
	PlotProjection.project(local, origin + n.to_f64()) == expected
		and PlotProjection.project(extreme, value) == expected
		and PlotProjection.project({ ..extreme, start: 1024, end: -1024 }, value) == 0 - expected
		and PlotProjection.project({ ..local, high: local.low }, local.low) == 0
		and PlotProjection.project(local, origin + 2048) == 1024
}

## Test the mid-point and both ends of the projection.
expect projects(0) and projects(1024) and projects(2048) and projects(U64.highest)

investment : U64 -> Bool
investment = |seed| {
	weight = (seed % 101).to_i32_wrap()
	threshold = ((seed // 101) % 101).to_i32_wrap()
	var $seen = Set.empty()
	for filter in ["now", "prepare", "quick", "wait"] {
		ranking = Harbourline.ranked({ weight, threshold, filter })
		var $previous = 10000.I32
		for p in ranking {
			if $seen.contains(p.key) {
				crash "a project appeared twice"
			}
			$seen = $seen.insert(p.key)
			# Independent linear interpolation anchored at the readiness endpoint.
			score = p.readiness * 100 + weight * (p.impact - p.readiness)
			if score > $previous or score != Harbourline.score(p, weight) {
				crash "unexpected weighted order"
			}
			$previous = score
			if (p.impact >= threshold) != ["now", "prepare"].contains(filter) or (p.readiness >= threshold) != ["now", "quick"].contains(filter) {
				crash "incorrect quadrant"
			}
		}
	}
	if $seen.len() != Harbourline.initiatives.len() {
		crash "a project was lost"
	}
	if !preserves_identity(seed) {
		crash "permutation reassigned a mark or lost a duplicate"
	}
	if !projects(seed) {
		crash "projection differs from integer coordinate"
	}
	Bool.True
}

## Grow an ordered hierarchy from arbitrary bytes. Repeated zeroes make a
## star, ascending bytes a chain. Vary orientation and measured extents.
hierarchy : List(U8) -> Bool
hierarchy = |bytes| {
	var $nodes = [Tree.Node.{ key: "0", label: "Total" }]
	for byte in bytes.take_first(15) {
		i = $nodes.len()
		key = i.to_str()
		parent = Parent((byte.to_u64() % i).to_str())
		label = if (byte > 200) "مبيعات الشركة للسنة الحالية" else "Region"
		$nodes = $nodes.append({ key, parent, label, metrics: Measured({ width: byte.to_f64() + 70, height: (byte % 40).to_f64() + 12 }) })
	}
	direction = if ((bytes.first() ?? 0) % 2 == 0) LeftToRight else TopDown
	props = Tree.TreeProps.{ root: "0", direction, nodes: $nodes }
	match Tree.tree(props) {
		Err(_) => crash "an acyclic hierarchy did not fit"
		Ok(plan) => {
			if plan.branches.len() != $nodes.len() or plan.connectors.len() + 1 != $nodes.len() or Tree.tree(props) != Ok(plan) {
				crash "missing node, missing branch or unstable placement"
			}
			for branch in plan.branches {
				a = branch.rect
				if !a.x.is_finite() or !a.y.is_finite() or a.x < 0 or a.y < 0 or a.x + a.w > plan.width or a.y + a.h > plan.height {
					crash "non-finite or clipped card"
				}
				for other in plan.branches {
					if branch.node.key != other.node.key and overlaps(a, other.rect) {
						crash "overlapping cards"
					}
				}
				match branch.node.parent {
					Root => {}
					Parent(key) => if Tree.navigate(plan, { key: branch.node.key, move: Parent }) != Ok(key) {
						crash "parent navigation changed the key"
					}
				}
			}
			match Tree.tree({ ..props, collapsed: ["0"] }) {
				Err(_) => crash "could not collapse the root"
				Ok(folded) => folded.branches.len() == 1 and folded.branches.first().map_ok(|r| r.node) == $nodes.first() and Tree.navigate(folded, { key: "0", move: FirstChild }) == Err(Boundary)
			}
		}
	}
}

overlaps : Tree.Rect, Tree.Rect -> Bool
overlaps = |a, b| a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h

## A diamond has two routes from intake to dispatch. The optional return
## link makes one component. Extra isolated cards form a second component.
diamond : U8 -> Bool
diamond = |seed| {
	links = [
		Graph.Edge.{ key: "ab", source: "a", target: "b" },
		{ key: "ac", source: "a", target: "c" },
		{ key: "bd", source: "b", target: "d" },
		{ key: "cd", source: "c", target: "d" },
	]
	cycle = seed % 2 == 1
	graph : Graph.Input
	graph = {
		nodes: [
			{ key: "a", label: "A" },
			{ key: "b", label: "B", metrics: Measured({ width: seed.to_f64() + 12, height: 24 }) },
			{ key: "c", label: "B" },
			{ key: "d", label: "D" },
			{ key: "e", label: "E" },
		],
		edges: if (cycle) links.append({ key: "da", source: "d", target: "a", kind: Feedback }) else links,
	}
	direction = if (seed > 127) TopDown else LeftToRight
	if Graph.trace(graph, { key: "a", direction: Downstream }) != Ok(["a", "b", "c", "d"]) or Graph.loops(graph).map_ok(List.len) != Ok(if (cycle) 1 else 0) {
		crash "inconsistent trace or loop"
	}
	match Graph.directed(graph, direction) {
		Err(_) => crash "diamond placement failed"
		Ok(plan) => {
			for link in plan.links {
				if link.points.len() < 2 and !plan.warnings.contains(Reroute(link.edge.key)) {
					crash "missing link without diagnostic"
				}
				var $before = link.points.first()
				for b in link.points.drop_first(1) {
					a = $before ?? b
					if !b.x.is_finite() or !b.y.is_finite() or (a.x != b.x and a.y != b.y) {
						crash "invalid orthogonal route"
					}
					for card in plan.cards {
						k = card.vertex.key
						if k != link.edge.source and k != link.edge.target and overlaps(card.rect, { x: a.x.min(b.x), y: a.y.min(b.y), w: (a.x - b.x).abs(), h: (a.y - b.y).abs() }) {
							crash "unreported route through unrelated card"
						}
					}
					$before = Ok(b)
				}
			}
			Graph.directed(graph, direction) == Ok(plan)
		}
	}
}

reject : U8 -> Bool
reject = |seed| {
	x = seed.to_f64()
	pin = Pinned({ x, y: 8.F64 })
	conflict = Graph.directed({ nodes: [{ key: "a", label: "A", position: pin }, { key: "b", label: "B", position: pin }], edges: [] }, TopDown)
	broken = Tree.tree({ root: "z", nodes: [{ key: "z", label: "Z" }, { key: "a", label: "A", parent: Parent("b") }, { key: "b", label: "B", parent: Parent("a") }] })
	conflict.is_err() and broken == Err(Cycle(["a", "b", "a"]))
}

## Preserve hierarchy shape for a single node, a chain and a wide fan-out.
expect hierarchy([]) and hierarchy([0, 1, 2, 3, 4, 5, 6, 7]) and hierarchy(List.repeat(0, 15)) and hierarchy([211, 55, 39, 0, 255, 160])

## Both flow directions preserve routing and feedback edges.
expect diamond(0) and diamond(255)

## Reject contradictory pin positions and cyclic hierarchies.
expect reject(0) and reject(255)

## Compare the posted route totals and commitments to an independent ledger.
operations : U64 -> Bool
operations = |seed| {
	game = Harbourline.start(seed)
	option = Harbourline.initiatives.get(seed % 4) ?? crash "Missing initiative"
	priority = ["balanced", "north", "central", "south"].get((seed // 4) % 4) ?? crash "Missing depot"
	response = ["monitor", "reroute", "expedite"].get((seed // 16) % 3) ?? crash "Missing response"
	plan : Harbourline.Plan
	plan = { priority, response, overtime: ((seed // 48) % 4).to_i32_wrap(), project: option.key }
	expected = Harbourline.forecast(game, plan)
	posted = Harbourline.advance(game, plan)
	actual = posted.history.first() ?? crash "No close for valid plan"
	if expected.risk < 0 or expected.risk > 10000 or expected.low > expected.high or expected.deviation < 0 {
		crash "Demand distribution is inconsistent"
	}
	if expected.incident != actual.incident or expected.affected != actual.affected or expected.capacity != actual.capacity {
		crash "Confirmed plan lost capacity or switched incident"
	}
	if posted.budget != Harbourline.initial_budget - option.cost or posted.funded != [option.key] or posted.week != 2 or posted.finished {
		crash "Incorrect capital commitment or week"
	}
	var $revenue = 0.I32
	var $handling = 0.I32
	var $waste = 0.I32
	for route in actual.routes {
		shipped = route.capacity.min(route.demand)
		if shipped != route.delivered + route.losses or route.delivered < 0 or route.losses < 0 {
			crash "A shipment disappeared or appeared twice"
		}
		(price, charge) = match route.key {
			"north" => (110.I32, 65.I32)
			"central" => (118, 69)
			"south" => (122, 67)
			_ => crash "Unknown lane"
		}
		$revenue = $revenue + route.delivered * price
		$handling = $handling + shipped * (charge - if (option.key == "routing") 3 else 0)
		$waste = $waste + route.losses * 180
	}
	response_cost = match response {
		"monitor" => 0.I32
		"reroute" => 2200
		_ => 5000
	}
	expense = 26000 + $handling + $waste + response_cost + plan.overtime * 2100
	actual.cost == expense and actual.revenue == $revenue and posted.profit == $revenue - expense
		and posted.service == actual.delivered * 10000 // actual.demand and actual.profit == posted.profit
}

## Use all bytes for hierarchy shapes and the first eight for replayable seeds.
test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	seed = bytes.take_first(8).fold(0.U64, |acc, byte| acc * 256 + byte.to_u64())
	last = bytes.last() ?? 0
	if !hierarchy(bytes) or !diamond(last) or !reject(last) {
		crash "fold, diamond, cycle or impossible pin failed"
	}
	if !ledger(seed) or !investment(seed) or !operations(seed) {
		crash "Weekly close did not reconcile"
	}
	Fuzz.keep
}

target = Fuzz.target_with({
	name: "harbourline",
	generator: Fuzz.bytes,
	test,
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "negative proposal and all ready", revision: "1", make: || [0] }),
		Fuzz.example({ name: "recover 900 dollars", revision: "1", make: || [21] }),
		Fuzz.example({ name: "missing invoice", revision: "1", make: || [52] }),
		Fuzz.example({ name: "overstated close", revision: "1", make: || [92] }),
		Fuzz.example({ name: "full impact", revision: "1", make: || [39, 216] }),
		Fuzz.example({ name: "boundary", revision: "1", make: || [25, 215] }),
		Fuzz.example({ name: "opening week", revision: "1", make: || [7, 234] }),
		Fuzz.example({ name: "maximum", revision: "1", make: || List.repeat(255, 8) }),
		Fuzz.example({ name: "chain", revision: "1", make: || [0, 1, 2, 3, 4, 5, 6, 7] }),
		Fuzz.example({ name: "star", revision: "1", make: || List.repeat(0, 15) }),
		Fuzz.example({ name: "mixed metrics", revision: "1", make: || [211, 55, 39, 0, 255, 160] }),
	],
})

## Replay the ledger, investment and operating assertions during roc test.
expect {
	for seed in [0.U64, 21, 52, 92, 2026, 6615, 10200, U64.highest] {
		if !ledger(seed) or !investment(seed) or !operations(seed) {
			crash "Quarter checks disagree"
		}
	}
	Bool.True
}
