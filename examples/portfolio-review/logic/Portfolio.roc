## Delivery investment scorecards. Scores use basis points to avoid tie-breaking by floating-point noise.
Portfolio := [].{
	Project : {
		key : Str,
		name : Str,
		impact : I32,
		readiness : I32,
		cost : U64,
		parcels : U64,
		owner : Str,
		action : Str,
	}
	proposals : List(Project)
	proposals = [
		{ key: "lockers", name: "Parcel lockers", impact: 90, readiness: 42, cost: 670, parcels: 180, owner: "Retail", action: "Secure leases at six stations before ordering hardware." },
		{ key: "routing", name: "Route planner", impact: 74, readiness: 84, cost: 280, parcels: 240, owner: "Dispatch", action: "Run a two-depot pilot against last quarter’s routes." },
		{ key: "scanners", name: "Scan upgrades", impact: 47, readiness: 94, cost: 110, parcels: 135, owner: "Fleet", action: "Replace the handhelds with the highest failure rate first." },
		{ key: "returns", name: "Return kiosks", impact: 66, readiness: 65, cost: 370, parcels: 88, owner: "Retail", action: "Confirm supplier capacity for the autumn rollout." },
		{ key: "linehaul", name: "Overnight rail", impact: 32, readiness: 26, cost: 510, parcels: 65, owner: "Freight", action: "Wait for a revised rail timetable before reserving capacity." },
		{ key: "notifications", name: "Delivery alerts", impact: 56, readiness: 73, cost: 90, parcels: 160, owner: "Support", action: "Test opt-in reminders with customers who missed a delivery." },
	]

	Settings : { weight : I32, threshold : I32, filter : Str }

	## Percentage assigned to impact. Readiness receives the remainder.
	score : Project, I32 -> I32
	score = |project, weight| {
		share = weight.max(0).min(100)
		project.impact * share + project.readiness * (100 - share)
	}

	## Both dimensions use an inclusive upper threshold.
	quadrant : Project, I32 -> Str
	quadrant = |p, threshold| match (p.impact >= threshold, p.readiness >= threshold) {
		(Bool.True, Bool.True) => "now"
		(Bool.True, Bool.False) => "prepare"
		(Bool.False, Bool.True) => "quick"
		(Bool.False, Bool.False) => "wait"
	}

	## Equal scores keep their initial committee order.
	ranked : Settings -> List(Project)
	ranked = |settings| Portfolio.proposals
		.keep_if(|p| settings.filter == "all" or Portfolio.quadrant(p, settings.threshold) == settings.filter)
		.sort_with(|a, b| Portfolio.score(b, settings.weight).order_relative_to(Portfolio.score(a, settings.weight)))
}

## Reducing readiness's influence makes the locker project more attractive than routing.
expect {
	settings = { weight: 50.I32, threshold: 60.I32, filter: "all" }
	Portfolio.ranked(settings).first().map_ok(|p| p.key) == Ok("routing") and Portfolio.ranked({ ..settings, weight: 90 }).first().map_ok(|p| p.key) == Ok("lockers")
}

## Either axis can lie exactly on a threshold.
expect Portfolio.ranked({ weight: 50, threshold: 65, filter: "now" }).map(|p| p.key) == ["routing", "returns"]
