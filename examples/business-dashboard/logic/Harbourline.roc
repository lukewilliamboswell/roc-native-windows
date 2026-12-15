import rand.Random

## Manage a refrigerated distribution network for a thirteen-week quarter.
## Cash flows use whole dollars, volumes use pallets, and rates use basis points.
Harbourline := [].{

	## One dispatch decision. Only the capital purchase persists automatically.
	Plan : { priority : Str, overtime : I32, response : Str, project : Str }

	## A rejected purchase leaves the operating forecast in place.
	Rejection : [
		InvalidShifts,
		InvalidPriority,
		InvalidResponse,
		UnknownProject,
		AlreadyFunded(Str),
		OverBudget(Str),
	]

	## Delivered pallets exclude both unfilled orders and spoilage.
	Route : {
		key : Str,
		name : Str,
		lane : Str,
		demand : I32,
		capacity : I32,
		delivered : I32,
		losses : I32,
		service : I32,
		revenue : I32,
		cost : I32,
		profit : I32,
	}

	## A one-time capital purchase. Impact and readiness use a 0–100 scale.
	Initiative : { key : Str, name : Str, cost : I32, impact : I32, readiness : I32, owner : Str, effect : Str }

	## Central demand with the 10th and 90th percentiles of the weekly sample.
	Band : { week : I32, demand : I32, low : I32, high : I32 }

	## Forecasts and posted weeks share the same ledger. Risk measures the
	## share of 40 scenarios that missed the service target under this plan.
	## Capital spend reduces the investment budget, separate from operating cost.
	Report : {
		week : I32,
		demand : I32,
		capacity : I32,
		delivered : I32,
		service : I32,
		revenue : I32,
		cost : I32,
		profit : I32,
		margin : I32,
		losses : I32,
		fixed_cost : I32,
		handling : I32,
		write_off : I32,
		overtime_cost : I32,
		response_cost : I32,
		incident : Str,
		detail : Str,
		affected : Str,
		routes : List(Route),
		spend : I32,
		approval : [Approved, Rejected(Rejection)],
		low : I32,
		high : I32,
		deviation : I32,
		risk : I32,
		plan : Plan,
	}

	## The quarter to date, including the plan and actuals of each closed week.
	Game : {
		seed : U64,
		week : I32,
		budget : I32,
		funded : List(Str),
		history : List(Report),
		service : I32,
		margin : I32,
		profit : I32,
		losses : I32,
		finished : Bool,
		won : Bool,
	}
	default_seed : U64
	default_seed = 2026
	default_plan : Plan
	default_plan = { priority: "balanced", overtime: 0, response: "monitor", project: "none" }
	weeks : I32
	weeks = 13
	service_target : I32
	service_target = 9500
	margin_target : I32
	margin_target = 1400
	loss_limit : I32
	loss_limit = 145
	initial_budget : I32
	initial_budget = 120000
	initiatives : List(Initiative)
	initiatives = [
		{ key: "fleet", name: "Refrigerated trailers", cost: 70000, impact: 95, readiness: 64, owner: "Fleet", effect: "Add 18 pallet spaces per depot each week." },
		{ key: "chillers", name: "Cooling retrofit", cost: 55000, impact: 85, readiness: 78, owner: "Engineering", effect: "Cut routine spoilage by 60% across all three depots." },
		{ key: "routing", name: "Dispatch software", cost: 35000, impact: 70, readiness: 91, owner: "Dispatch", effect: "Save $3 in handling per shipped pallet." },
		{ key: "standby", name: "Backup carriers", cost: 45000, impact: 75, readiness: 82, owner: "Procurement", effect: "Halve capacity lost to disruptions." },
	]

	## Assign this percentage of the decision to impact and the rest to readiness.
	score : Initiative, I32 -> I32
	score = |project, weight| {
		share = weight.max(0).min(100)
		project.impact * share + project.readiness * (100 - share)
	}

	## Reusing the seed restores the same incidents and demand shocks.
	start : U64 -> Game
	start = |seed| {
		seed,
		week: 1,
		budget: Harbourline.initial_budget,
		funded: [],
		history: [],
		service: 0,
		margin: 0,
		profit: 0,
		losses: 0,
		finished: Bool.False,
		won: Bool.False,
	}

	## Filter projects using an inclusive threshold on both scoring dimensions.
	quadrant : Initiative, I32 -> Str
	quadrant = |project, threshold| match (project.impact >= threshold, project.readiness >= threshold) {
		(Bool.True, Bool.True) => "now"
		(Bool.True, Bool.False) => "prepare"
		(Bool.False, Bool.True) => "quick"
		(Bool.False, Bool.False) => "wait"
	}

	## Rank the selected quadrant by weighted score, preserving ties in proposal order.
	ranked : { weight : I32, threshold : I32, filter : Str } -> List(Initiative)
	ranked = |settings| Harbourline.initiatives
		.keep_if(|project| settings.filter == "all" or Harbourline.quadrant(project, settings.threshold) == settings.filter)
		.sort_with(|a, b| Harbourline.score(b, settings.weight).order_relative_to(Harbourline.score(a, settings.weight)))

	## Price the plan at the week's central demand, retaining the same disruption
	## and demand scenarios for every alternative the director considers.
	forecast : Game, Plan -> Report
	forecast = |game, plan| {
		if game.finished {
			return game.history.last() ?? crash "contract: a completed quarter has a final week"
		}
		report({ game, plan, actual: Bool.False })
	}

	## Compare with the opening plan, excluding purchases made at final close.
	baseline : Game -> Report
	baseline = |game| {
		opening = if game.finished {
			last = game.history.last() ?? crash "contract: a completed quarter has a final week"
			{ ..game, funded: game.funded.keep_if(|key| key != last.plan.project), budget: game.budget + last.spend }
		} else {
			game
		}
		report({ game: opening, plan: Harbourline.default_plan, actual: Bool.False })
	}

	## Commit one week. Rejected decisions and closed quarters are immutable.
	## Quarter ratios use total revenue and demand as denominators.
	advance : Game, Plan -> Game
	advance = |game, plan| {
		if game.finished {
			return game
		}
		close = report({ game, plan, actual: Bool.True })
		if close.approval != Approved {
			return game
		}
		history = game.history.append(close)
		profit = game.profit + close.profit
		losses = game.losses + close.losses
		demand = history.fold(0.I32, |total, row| total + row.demand)
		delivered = history.fold(0.I32, |total, row| total + row.delivered)
		revenue = history.fold(0.I32, |total, row| total + row.revenue)
		service = rate(delivered, demand)
		margin = rate(profit, revenue)
		finished = game.week == Harbourline.weeks
		won = finished and service >= Harbourline.service_target and margin >= Harbourline.margin_target and losses <= Harbourline.loss_limit
		{
			..game,
			week: (game.week + 1).min(Harbourline.weeks),
			budget: game.budget - close.spend,
			funded: if (close.spend > 0) game.funded.append(plan.project) else game.funded,
			history,
			service,
			margin,
			profit,
			losses,
			finished,
			won,
		}
	}

	## Demand does not depend on which carriers the director books.
	outlook : Game -> List(Band)
	outlook = |game| {
		var $bands = []
		if !game.finished {
			for week in game.week..<(Harbourline.weeks + 1) {
				$bands = $bands.append(distribution(game.seed, week).band)
			}
		}
		$bands
	}
}

## The first week's booked volume, weekly capacity and fixed costs, dollars
## per delivered and shipped pallet, and routine losses per thousand shipped.
Depot : { key : Str, name : Str, lane : Str, base : I32, slots : I32, fixed : I32, price : I32, handling : I32, spoilage : I32 }

depots : List(Depot)
depots = [
	{ key: "north", name: "North Quay", lane: "Port to northern stores", base: 325, slots: 344, fixed: 8000, price: 110, handling: 65, spoilage: 9 },
	{ key: "central", name: "Central Market", lane: "Markets to metro stores", base: 405, slots: 421, fixed: 10000, price: 118, handling: 69, spoilage: 12 },
	{ key: "south", name: "South Bay", lane: "Dairies to coastal stores", base: 295, slots: 312, fixed: 8000, price: 122, handling: 67, spoilage: 10 },
]

Incident : { name : Str, affected : Str, detail : Str, reduction : I32, exposed : I32 }

incident : U64, I32 -> Incident
incident = |seed, week| {
	state = Random.init({ seed, stream: week.to_u64_wrap() * 3 })
	location = Random.step(state, Random.bounded_u64(0, 2))
	depot = depots.get(location.value) ?? crash "contract: three depots"
	event = Random.next(location, Random.bounded_i32(0, 4))
	(name, reduction, exposed) = match event.value {
		0 => ("Refrigeration fault", 36.I32, 10.I32)
		1 => ("Bridge restrictions", 84, 2)
		2 => ("Late inbound freight", 48, 6)
		3 => ("Loading bay outage", 68, 4)
		_ => ("Heatwave alert", 28, 12)
	}
	detail = "${depot.name} could lose ${reduction.to_str()} pallet spaces and spoil ${exposed.to_str()} extra pallets."
	{ name, affected: depot.key, reduction, exposed, detail }
}

## A shared demand shock of up to 6% and independent lane shocks of up
## to 8% surround booked volume. Demand builds toward quarter end.
Distribution : { central : List(I32), samples : List(List(I32)), band : Harbourline.Band, deviation : I32 }

distribution : U64, I32 -> Distribution
distribution = |seed, week| {
	central = depots.map(|depot| depot.base + (week - 1) * 3)
	samples = scenarios({ seed, week, central, actual: Bool.False })
	totals = samples.map(|values| values.fold(0.I32, |sum, n| sum + n)).sort_with(I32.order_relative_to)
	count = totals.len().to_f64()
	mean = totals.fold(0.F64, |sum, n| sum + n.to_f64()) / count
	squares = totals.fold(
		0.F64,
		|sum, n| {
			diff = n.to_f64() - mean
			sum + diff * diff
		},
	)
	# Nearest-rank percentiles of the 40 simulated weeks.
	band = {
		week,
		demand: central.fold(0.I32, |sum, n| sum + n),
		low: totals.get(3) ?? crash "contract: 40 forecast scenarios",
		high: totals.get(35) ?? crash "contract: 40 forecast scenarios",
	}
	deviation = (squares / count).sqrt().round_to_i64_try() ?? crash "contract: bounded demand"
	{ central, samples, band, deviation: deviation.to_i32_wrap() }
}

## Separate weekly streams prevent re-planning from altering the realized draw.
scenarios : { seed : U64, week : I32, central : List(I32), actual : Bool } -> List(List(I32))
scenarios = |{ seed, week, central, actual }| {
	stream = week.to_u64_wrap() * 3 + if (actual) 2 else 1
	state = Random.init({ seed, stream })
	sample = Random.list(Random.bounded_i32(-100, 100), 4)
	draws = Random.step(state, Random.list(sample, if (actual) 1 else 40)).value
	draws.map(
		|values| {
			common = values.first() ?? crash "contract: network shock"
			central.map_with_index(
				|base, i| {
					local = values.get(i + 1) ?? crash "contract: three lane shocks"
					(base * (10000 + common * 6 + local * 8) + 5000) // 10000
				},
			)
		},
	)
}

## A failed approval leaves the live plan and the capital balance untouched.
approval : Harbourline.Game, Harbourline.Plan -> Try(I32, Harbourline.Rejection)
approval = |game, plan| {
	if plan.overtime < 0 or plan.overtime > 3 {
		return Err(InvalidShifts)
	}
	if !["balanced", "north", "central", "south"].contains(plan.priority) {
		return Err(InvalidPriority)
	}
	if !["monitor", "reroute", "expedite"].contains(plan.response) {
		return Err(InvalidResponse)
	}
	if plan.project == "none" {
		return Ok(0)
	}
	for initiative in Harbourline.initiatives {
		if plan.project == initiative.key {
			if game.funded.contains(initiative.key) {
				return Err(AlreadyFunded(initiative.name))
			}
			if initiative.cost > game.budget {
				return Err(OverBudget(initiative.name))
			}
			return Ok(initiative.cost)
		}
	}
	Err(UnknownProject)
}

rate : I32, I32 -> I32
rate = |numerator, denominator| {
	if (denominator == 0) 0 else ((numerator.to_i64() * 10000) // denominator.to_i64()).to_i32_wrap()
}

Prepared : { depot : Depot, slots : I32, handling : I32, overhead : I32, exposed : I32, cooling : I32 }

Decision : { plan : Harbourline.Plan, funded : List(Str), event : Incident, response_cost : I32 }

prepare : Depot, Decision -> Prepared
prepare = |depot, { plan, funded, event, response_cost }| {
	affected = event.affected == depot.key
	recovery = if !affected or plan.response == "expedite" {
		0.I32
	} else if plan.response == "reroute" {
		1
	} else {
		2
	}
	priority = if (plan.priority == "balanced") 0 else if (plan.priority == depot.key) 24 else -12
	extra = if (funded.contains("fleet")) 18 else 0
	reduction = event.reduction * recovery // (if (funded.contains("standby")) 4 else 2)
	{
		depot,
		slots: depot.slots + plan.overtime * 12 + priority + extra - reduction,
		handling: depot.handling - if (funded.contains("routing")) 3 else 0,
		overhead: depot.fixed + plan.overtime * 700 + if (affected) response_cost else 0,
		exposed: event.exposed * recovery // 2,
		cooling: if (funded.contains("chillers")) 4 else 10,
	}
}

## Spoiled orders use capacity and incur handling, but earn no revenue.
settle : Prepared, I32 -> Harbourline.Route
settle = |line, demand| {
	depot = line.depot
	shipped = demand.min(line.slots)
	losses = ((shipped * depot.spoilage * line.cooling + 5000) // 10000 + line.exposed).min(shipped)
	delivered = shipped - losses
	revenue = delivered * depot.price
	cost = shipped * line.handling + line.overhead + losses * 180
	{
		key: depot.key,
		name: depot.name,
		lane: depot.lane,
		capacity: line.slots,
		demand,
		delivered,
		losses,
		service: rate(delivered, demand),
		revenue,
		cost,
		profit: revenue - cost,
	}
}

report : { game : Harbourline.Game, plan : Harbourline.Plan, actual : Bool } -> Harbourline.Report
report = |{ game, plan, actual }| {
	week = game.week
	event = incident(game.seed, week)
	# Keep the rejected selection in the editor. The report describes only
	# the plan that produced its numbers, with no unapproved purchase.
	review = match approval(game, plan) {
		Ok(spend) => {
			approval: Approved,
			plan,
			spend,
		}
		Err(problem) => {
			approval: Rejected(problem),
			plan: match problem {
				UnknownProject | AlreadyFunded(_) | OverBudget(_) => { ..plan, project: "none" }
				InvalidShifts | InvalidPriority | InvalidResponse => Harbourline.default_plan
			},
			spend: 0,
		}
	}
	funded = if (review.spend > 0) game.funded.append(review.plan.project) else game.funded
	response_cost = match review.plan.response {
		"reroute" => 2200.I32
		"expedite" => 5000
		_ => 0
	}
	lines = depots.map(|depot| prepare(depot, { plan: review.plan, funded, event, response_cost }))
	stats = distribution(game.seed, week)
	volumes = if actual {
		scenarios({ seed: game.seed, week, central: stats.central, actual }).first() ?? crash "contract: one realized week"
	} else {
		stats.central
	}
	resolve = |values| lines.map_with_index(|line, i| settle(line, values.get(i) ?? crash "contract: weekly lane volume"))
	routes = resolve(volumes)
	demand = routes.fold(0.I32, |sum, row| sum + row.demand)
	delivered = routes.fold(0.I32, |sum, row| sum + row.delivered)
	capacity = routes.fold(0.I32, |sum, row| sum + row.capacity)
	revenue = routes.fold(0.I32, |sum, row| sum + row.revenue)
	cost = routes.fold(0.I32, |sum, row| sum + row.cost)
	losses = routes.fold(0.I32, |sum, row| sum + row.losses)
	fixed_cost = depots.fold(0.I32, |sum, depot| sum + depot.fixed)
	write_off = losses * 180
	overtime_cost = review.plan.overtime * 2100
	handling = cost - fixed_cost - overtime_cost - write_off - response_cost
	profit = revenue - cost
	misses = stats.samples.fold(
		0.I32,
		|count, sample| {
			total = sample.fold(0.I32, |sum, lane| sum + lane)
			served = resolve(sample).fold(0.I32, |sum, row| sum + row.delivered)
			if (rate(served, total) < Harbourline.service_target) count + 1 else count
		},
	)
	{
		week,
		demand,
		capacity,
		delivered,
		service: rate(delivered, demand),
		revenue,
		cost,
		profit,
		margin: rate(profit, revenue),
		losses,
		fixed_cost,
		handling,
		write_off,
		overtime_cost,
		response_cost,
		incident: event.name,
		detail: event.detail,
		affected: event.affected,
		routes,
		spend: review.spend,
		approval: review.approval,
		low: stats.band.low,
		high: stats.band.high,
		deviation: stats.deviation,
		risk: rate(misses, stats.samples.len().to_i32_wrap()),
		plan: review.plan,
	}
}

## Re-pricing an unchanged plan reproduces its demand, event and risk.
expect {
	game = Harbourline.start(Harbourline.default_seed)
	first = Harbourline.forecast(game, Harbourline.default_plan)
	first.approval == Approved and first.routes.len() == 3 and first == Harbourline.forecast(game, Harbourline.default_plan)
}

## The opening forecast is reproducible across targets. Demand bands are
## independent of operating decisions and omit weeks already closed.
expect {
	game = Harbourline.start(2026)
	view = Harbourline.baseline(game)
	outlook = Harbourline.outlook(game)
	next = Harbourline.advance(game, { ..Harbourline.default_plan, project: "routing" })
	view.incident == "Bridge restrictions" and view.affected == "central"
		and view.demand == 1025 and view.delivered == 945 and view.losses == 12
		and view.risk == 8750 and view.deviation == 41
		and view.profit == 17799 and view.margin == 1616
		and outlook.first() == Ok({ week: 1, demand: 1025, low: 976, high: 1093 })
		and outlook.len() == 13 and Harbourline.outlook(next) == outlook.drop_first(1)
		and Harbourline.outlook(Harbourline.start(2027)) != outlook
}

## Moving slots conserves total capacity. Overtime adds 36 slots per shift.
## The same demand is realized regardless of the chosen response.
expect {
	game = Harbourline.start(2026)
	plan = Harbourline.default_plan
	base = Harbourline.baseline(game)
	priority = Harbourline.forecast(game, { ..plan, priority: "central" })
	shifts = Harbourline.forecast(game, { ..plan, overtime: 2 })
	alternate = { ..plan, response: "reroute", priority: "central" }
	rerouted = Harbourline.forecast(game, alternate)
	insured = Harbourline.forecast(game, { ..plan, project: "standby" })
	rush = Harbourline.forecast(game, { ..plan, response: "expedite" })
	a = Harbourline.advance(game, plan).history.first() ?? crash "missing close"
	b = Harbourline.advance(game, alternate).history.first() ?? crash "missing rerouted close"
	priority.capacity == base.capacity and priority.routes.map(|row| row.capacity) == [332, 361, 300]
		and shifts.capacity == base.capacity + 72 and shifts.overtime_cost == 4200
		and rerouted.capacity == base.capacity + 42 and insured.capacity == rerouted.capacity
		and rush.capacity == base.capacity + 84 and rush.risk < base.risk
		and a.routes.map(|row| row.demand) == b.routes.map(|row| row.demand)
		and a.demand != base.demand and a.incident == b.incident
}

## No duplicate purchases, overdrafts or invalid controls can advance the clock.
expect {
	base = Harbourline.default_plan
	game = Harbourline.start(2026)
	with_fleet = Harbourline.advance(game, { ..base, project: "fleet" })
	if with_fleet.budget != 50000 or with_fleet.funded != ["fleet"] {
		crash "fleet commitment lost"
	}
	for plan in [
		{ ..base, project: "fleet" },
		{ ..base, project: "chillers" },
		{ ..base, project: "unknown" },
		{ ..base, priority: "unknown" },
		{ ..base, response: "unknown" },
		{ ..base, overtime: I32.highest },
		{ ..base, overtime: -1 },
	] {
		preview = Harbourline.forecast(with_fleet, plan)
		if preview.approval == Approved or Harbourline.advance(with_fleet, plan) != with_fleet {
			crash "invalid commitment accepted"
		}
	}
	after = Harbourline.advance(with_fleet, base)
	after.budget == 50000 and after.funded == ["fleet"] and after.history.len() == 2
}

## A rejected cooling retrofit keeps the same shifts, response and depot priority as holding cash.
expect {
	week = Harbourline.advance(Harbourline.start(2026), { ..Harbourline.default_plan, project: "fleet" })
	operations : Harbourline.Plan
	operations = {
		priority: "central",
		response: "reroute",
		overtime: 2,
		project: "none",
	}
	hold = Harbourline.forecast(week, operations)
	rejected = Harbourline.forecast(week, { ..operations, project: "chillers" })
	rejected == { ..hold, approval: Rejected(OverBudget("Cooling retrofit")) }
}

## A quarter can be won or lost from the same seed. Weekly plan history
## reproduces all realized values and the board uses volume-weighted ratios.
expect {
	game = Harbourline.start(2026)
	base = Harbourline.default_plan
	var $passive = game
	var $managed = game
	for week in 1.I32..<14 {
		project = match week {
			1 => "chillers"
			2 => "routing"
			_ => "none"
		}
		$passive = Harbourline.advance($passive, base)
		$managed = Harbourline.advance($managed, { ..base, response: "reroute", project })
	}
	closed = $managed
	missed = $passive
	replayed = closed.history.fold(game, |state, row| Harbourline.advance(state, row.plan))
	closed.finished and closed.won and closed.week == 13 and closed.history.len() == 13
		and closed.service == 9616 and closed.margin == 1940 and closed.losses == 89
		and missed.finished and !missed.won and missed.service == 9262 and missed.losses == 211
		and replayed == closed and Harbourline.advance(closed, base) == closed
		and Harbourline.outlook(closed).is_empty() and closed.history.last() == Ok(Harbourline.forecast(closed, base))
}

## Final-week purchases cannot rewrite the baseline used for the bridge.
expect {
	var $game = Harbourline.start(2026)
	for _ in 0.I32..<12 {
		$game = Harbourline.advance($game, Harbourline.default_plan)
	}
	open = $game
	closed = Harbourline.advance(open, { ..Harbourline.default_plan, project: "fleet" })
	closed.finished and closed.funded == ["fleet"] and Harbourline.baseline(closed) == Harbourline.baseline(open)
}
