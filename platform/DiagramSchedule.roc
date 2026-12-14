import DiagramLayout
import DiagramGraph
import Viz
import Format
import Radix

## Timelines use UTC milliseconds. The compressed calendar removes weekends
## and a caller-supplied set of closed days without altering the raw timestamps.
DiagramSchedule := [].{

	## `Elapsed` preserves wall time. `Workdays` skips weekends and any UTC day named by a Unix millisecond timestamp in `closed_days`.
	Calendar : [Elapsed, Workdays({ closed_days : List(I64) })]

	## Supply start and end in UTC milliseconds. A task must end after it starts. For a milestone, use the same time for both.
	Task := {
		key : Str,
		label : Str,
		owner : Str ?? "",
		start_ms : I64,
		end_ms : I64,
		kind : [Task, Milestone] ?? Task,
		progress : [Unknown, Fraction(F32)] ?? Unknown,
	}.{
		is_eq : _
	}

	## The source task must finish before the target starts. Give the link a key distinct from all task keys.
	Dependency : { key : Str, source : Str, target : Str }

	## Provide 1 to 2,048 tasks and up to 4,096 dependencies. The default timeline spans 760 DIPs and uses elapsed time.
	Props := {
		title : Str,
		tasks : List(Task),
		dependencies : List(Dependency) ?? [],
		calendar : Calendar ?? Elapsed,
		width : F32 ?? 760.0,
		revision : U64 ?? 0,
	}

	## A closed day is identified by any Unix timestamp within it.
	## Duplicate closures and holidays falling on a weekend count once.
	duration_ms : { start_ms : I64, end_ms : I64, calendar : Calendar } -> Try(I64, DiagramLayout.Error)
	duration_ms = |props| {
		if !valid_time(props.start_ms) or !valid_time(props.end_ms) or props.start_ms > props.end_ms {
			return Err(InvalidInterval("calendar"))
		}
		days = ranked(closed(props.calendar)?, [props.start_ms, props.end_ms])
		Ok(coordinate({ ms: props.end_ms, calendar: props.calendar, days }) - coordinate({ ms: props.start_ms, calendar: props.calendar, days }))
	}

	## A row represents one task or milestone. A successor beginning before
	## its prerequisite completes stays visible with a keyed warning.
	roadmap : Props -> Try(Viz.Plan, DiagramLayout.Error)
	roadmap = |props| {
		if !props.width.is_finite() or props.width < 320.0 or props.width > 32768.0 {
			return Err(BadMetrics(props.title))
		}
		if props.tasks.len() > 2048 or props.dependencies.len() > 4096 {
			return Err(TooLarge)
		}
		first = props.tasks.first() ? |_| EmptySchedule
		holidays = closed(props.calendar)?
		var $min = first.start_ms
		var $max = first.end_ms
		var $ids = Dict.empty()
		var $idx = 0.U64
		var $rail = 96.F32
		for task in props.tasks {
			if task.key.is_empty() {
				return Err(EmptyKey)
			}
			if $ids.get(task.key).is_ok() {
				return Err(DuplicateKey(task.key))
			}
			if !valid_time(task.start_ms) or !valid_time(task.end_ms)
				or (task.kind == Task and task.start_ms >= task.end_ms)
				or (task.kind == Milestone and task.start_ms != task.end_ms) {
				return Err(InvalidInterval(task.key))
			}
			$ids = $ids.insert(task.key, $idx)
			$idx = $idx + 1
			$min = $min.min(task.start_ms)
			$max = $max.max(task.end_ms)
			$rail = $rail.max(Viz.measure(task.label, 12.0).max(Viz.measure(task.owner, 11.0)) + 32.0)
		}
		var $issues = []
		var $edges = []
		var $keys = Set.empty()
		var $relations = []
		for link in props.dependencies {
			if link.key.is_empty() {
				return Err(EmptyKey)
			}
			if $keys.contains(link.key) or $ids.get(link.key).is_ok() {
				return Err(DuplicateKey(link.key))
			}
			$keys = $keys.insert(link.key)
			from = $ids.get(link.source) ? |_| MissingNode(link.source)
			to = $ids.get(link.target) ? |_| MissingNode(link.target)
			parent = props.tasks.get(from) ? |_| MissingNode(link.source)
			child = props.tasks.get(to) ? |_| MissingNode(link.target)
			$edges = $edges.append({ from, to })
			$relations = $relations.append(DiagramGraph.Edge.{ key: link.key, source: link.source, target: link.target })
			if parent.end_ms > child.start_ms {
				$issues = $issues.append(Viz.Issue.{ key: link.key, code: "early-start", message: "The successor starts before its prerequisite completes." })
			}
		}
		dependency_order = DiagramGraph.cycle({ nodes: props.tasks.map(|t| DiagramGraph.Vertex.{ key: t.key, label: t.label }), edges: $relations })?
		match dependency_order {
			Cycle(keys) => return Err(DependencyLoop(keys))
			Acyclic => {}
		}
		days = ranked(holidays, if (holidays.is_empty()) [] else props.tasks.join_map(|task| [task.start_ms, task.end_ms]))
		position = |ms| coordinate({ ms, calendar: props.calendar, days })
		origin = position($min)
		extent = position($max) - origin
		left = $rail.min(props.width * 0.4)
		right = props.width - 22.0
		project = |ms| left + ((position(ms) - origin).to_f64() / extent.max(1).to_f64()).to_f32_wrap() * (right - left)
		unit = if ($max - $min) < day_ms {
			Minute
		} else {
			Day
		}
		subtitle = match props.calendar {
			Elapsed => "UTC"
			Workdays(_) => "Workdays"
		}
		var $marks = [
			Viz.Mark.{ shape: Text({ x: 8, y: 14, text: subtitle, anchor: Left }), token: "@viz.label" },
			Viz.Mark.{ shape: Text({ x: left, y: 14, text: Format.time_tick($min, unit, {}), anchor: Left }), token: "@viz.label" },
			Viz.Mark.{ shape: Text({ x: right, y: 14, text: Format.time_tick($max, unit, {}), anchor: Right }), token: "@viz.label" },
			Viz.Mark.{ shape: Line([{ x: left, y: 28 }, { x: right, y: 28 }]), token: "@viz.axis" },
		]
		with_progress = props.tasks.any(|task| task.progress != Unknown)
		var $rows = []
		var $bars = []
		for task in props.tasks {
			y = 55.F32 + $rows.len().to_f32() * 52.0
			a = project(task.start_ms)
			b = project(task.end_ms)
			middle = (a + b) * 0.5
			milestone = task.kind == Milestone
			w = if milestone {
				16.F32
			} else {
				(b - a).max(2.0)
			}
			label = Viz.fit_label(task.label, left - 28.0, 12.0)
			owner = Viz.fit_label(task.owner, left - 28.0, 11.0)
			if label != task.label or owner != task.owner {
				$issues = $issues.append(Viz.Issue.{ key: task.key, code: "compact-label", message: "See the schedule table for full labels." })
			}
			if !milestone and b == a {
				$issues = $issues.append(Viz.Issue.{ key: task.key, code: "closed-span", message: "The task has no visible duration on this calendar." })
			}
			shape = if milestone {
				Polygon([Viz.Point.{ x: a - 8.0, y }, Viz.Point.{ x: a, y: y - 8.0 }, Viz.Point.{ x: a + 8.0, y }, Viz.Point.{ x: a, y: y + 8.0 }])
			} else {
				Box(Viz.Rect.{ x: middle - w * 0.5, y: y - 8.0, w, h: 16.0 })
			}
			a_label = Format.time_tick(task.start_ms, unit, {})
			b_label = Format.time_tick(task.end_ms, unit, {})
			$marks = $marks.append(Viz.Mark.{ key: task.key, label: "${task.label} · ${a_label} – ${b_label}", shape, token: if (milestone) "@viz.2" else "@viz.1" })
				.append(Viz.Mark.{ shape: Text({ x: 8, y: if (owner.is_empty()) y else y - 8.0, text: label, anchor: Left }), token: "@viz.label" })
			if !owner.is_empty() {
				$marks = $marks.append(Viz.Mark.{ shape: Text({ x: 8, y: y + 9.0, text: owner, anchor: Left, size: 11.0 }), token: "@viz.label" })
			}
			progress = match task.progress {
				Unknown => ""
				Fraction(value) => {
					if !value.is_finite() or value < 0 or value > 1 or milestone {
						return Err(OutOfRange(task.key))
					}
					if value > 0 {
						$marks = $marks.append(Viz.Mark.{ key: task.key, label: "${task.label} · ${(value * 100).to_str()}%", shape: Box({ x: middle - w * 0.5, y: y + 3.0, w: w * value, h: 5.0 }), token: "@viz.label" })
					}
					value.to_str()
				}
			}
			cells = [task.owner, task.start_ms.to_str(), task.end_ms.to_str(), (position(task.end_ms) - position(task.start_ms)).to_str()]
			$rows = $rows.append(Viz.Row.{ key: task.key, label: task.label, cells: if (with_progress) cells.append(progress) else cells })
			$bars = $bars.append({ start: middle - w * 0.5, finish: middle + w * 0.5, y })
		}
		height = 44.0 + $rows.len().to_f32() * 52.0

		var $link = 0.U64
		for edge in $edges {
			link = props.dependencies.get($link) ? |_| TooLarge
			from = $bars.get(edge.from) ? |_| MissingNode(link.source)
			to = $bars.get(edge.to) ? |_| MissingNode(link.target)
			points = route(from, to, { right, index: $link })
			$marks = $marks.append(Viz.Mark.{ key: link.key, label: "${link.source} → ${link.target}", shape: Line(points), token: "@viz.label" })
			tip = points.last() ? |_| InvalidPort(link.key)
			$marks = $marks.append(Viz.Mark.{ shape: Line([{ x: tip.x - 5.0, y: tip.y - 3.0 }, tip, { x: tip.x - 5.0, y: tip.y + 3.0 }]), token: "@viz.label" })
			$rows = $rows.append(Viz.Row.{ key: link.key, label: "${link.source} → ${link.target}", cells: if (with_progress) ["Dependency", "", "", "", ""] else ["Dependency", "", "", ""] })
			$link = $link + 1
		}
		columns = ["Owner", "Start UTC ms", "End UTC ms", "Duration ms"]
		Ok(
			Viz.Plan.{ title: props.title, description: "Dependencies and milestones, ${subtitle}.", width: props.width, height, revision: props.revision, marks: $marks, rows: $rows, issues: $issues, columns: if (with_progress) columns.append("Progress fraction") else columns },
		)
	}
}

day_ms = 86_400_000.I64

valid_time : I64 -> Bool
valid_time = |ms| ms >= -62135596800000 and ms <= 253402300799999

## Floor division for negative Unix timestamps.
day_index : I64 -> I64
day_index = |ms| if (ms < 0) ((ms + 1) // day_ms - 1) else ms // day_ms

weekday : I64 -> I64
weekday = |day| ((day + 3).rem_by(7) + 7).rem_by(7)

closed : DiagramSchedule.Calendar -> Try(List(I64), DiagramLayout.Error)
closed = |calendar| match calendar {
	Elapsed => Ok([])
	Workdays({ closed_days }) => {
		var $seen = Set.empty()
		var $days = []
		for ms in closed_days {
			if !valid_time(ms) {
				return Err(InvalidInterval("holiday"))
			}
			day = day_index(ms)
			if weekday(day) < 5 and !$seen.contains(day) {
				$days = $days.append(day)
				$seen = $seen.insert(day)
			}
		}
		Ok($days)
	}
}

Bar : { start : F32, finish : F32, y : F32 }

## There is one bar per row. Use its right and left ports, turning in the
## 36 DIP gap between rows. Longer dependencies pass intervening rows
## outside the last possible milestone. Four tracks separate nearby links.
route : Bar, Bar, { right : F32, index : U64 } -> List(Viz.Point)
route = |from, to, { right, index }| {
	first = Viz.Point.{ x: from.finish, y: from.y }
	last = Viz.Point.{ x: to.start, y: to.y }
	offset = if (to.y > from.y) 26.F32 else -26.F32
	adjacent = from.y + offset == to.y - offset
	if adjacent and from.finish + 16 < to.start {
		mid = (from.finish + to.start) * 0.5
		return [first, { x: mid, y: from.y }, { x: mid, y: to.y }, last]
	}
	track = (index % 4).to_f32()
	exit = from.finish + 6.0 + track
	enter = to.start - 6.0 - track
	path = [first, Viz.Point.{ x: exit, y: from.y }, { x: exit, y: from.y + offset }]
	via = if adjacent {
		path
	} else {
		x = right + 12.0 + track * 3.0
		path.append({ x, y: from.y + offset }).append({ x, y: to.y - offset })
	}
	via.append({ x: enter, y: to.y - offset }).append({ x: enter, y: to.y }).append(last)
}

Ranks : Dict(I64, { before : I64, closed : Bool })

## Compute holiday prefixes once for all queried dates. Sorting fixed-width
## day numbers takes a bounded number of byte passes, including before 1970.
ranked : List(I64), List(I64) -> Ranks
ranked = |days, times| {
	if days.is_empty() {
		return Dict.empty()
	}
	holidays = days.fold(Set.empty(), |keys, key| keys.insert(key))
	dates = Radix.order(days.concat(times.map(day_index)), |d| (d + 719162).to_u64_wrap())
	var $ranks = Dict.empty()
	var $before = 0.I64
	for day in dates {
		if $ranks.get(day).is_err() {
			is_holiday = holidays.contains(day)
			$ranks = $ranks.insert(day, { before: $before, closed: is_holiday })
			if is_holiday {
				$before = $before + 1
			}
		}
	}
	$ranks
}

coordinate : { ms : I64, calendar : DiagramSchedule.Calendar, days : Ranks } -> I64
coordinate = |{ ms, calendar, days }| match calendar {
	Elapsed => ms
	Workdays(_) => {
		day = day_index(ms)
		offset = weekday(day)
		weeks = (day + 3 - offset) // 7
		rank = days.get(day) ?? { before: 0, closed: Bool.False }
		remainder = if offset >= 5 or rank.closed {
			0
		} else {
			ms - day * day_ms
		}
		(weeks * 5 + offset.min(5) - rank.before) * day_ms + remainder
	}
}

## Friday to Tuesday counts two weekdays, or one with a Monday closure.
expect {
	start_ms = day_ms
	end_ms = day_ms * 5
	DiagramSchedule.duration_ms({ start_ms, end_ms, calendar: Workdays({ closed_days: [] }) }) == Ok(day_ms * 2)
		and DiagramSchedule.duration_ms({ start_ms, end_ms, calendar: Workdays({ closed_days: [day_ms * 4, day_ms * 4 + 2] }) }) == Ok(day_ms)
		and DiagramSchedule.duration_ms({ start_ms: -day_ms, end_ms: 0, calendar: Workdays({ closed_days: [] }) }) == Ok(day_ms)
}

## Milestones have a single timestamp. Starting a task too early surfaces its dependency key.
expect {
	match DiagramSchedule.roadmap({
		title: "Delivery",
		tasks: [
			{ key: "pick", label: "Pick", start_ms: 1000, end_ms: 7200000 },
			{ key: "release", label: "Release", start_ms: 6000000, end_ms: 6000000, kind: Milestone },
		],
		dependencies: [{ key: "cutoff", source: "pick", target: "release" }],
	}) {
		Ok(plan) => plan.issues.any(|issue| issue.key == "cutoff" and issue.code == "early-start")
		Err(_) => Bool.False
	}
}

## A cycle is an actionable sequence with its start repeated at the end.
expect {
	tasks = [DiagramSchedule.Task.{ key: "intake", label: "Intake", start_ms: 0, end_ms: 20 }, { key: "approval", label: "Approval", start_ms: 20, end_ms: 40 }]
	links = [{ key: "request", source: "intake", target: "approval" }, { key: "return", source: "approval", target: "intake" }]
	DiagramSchedule.roadmap({ title: "Approval", tasks, dependencies: links }) == Err(DependencyLoop(["intake", "approval", "intake"]))
		and DiagramSchedule.roadmap({ title: "Approval", tasks, dependencies: [{ key: "intake", source: "intake", target: "approval" }] }) == Err(DuplicateKey("intake"))
		and DiagramSchedule.roadmap({ title: "Bad progress", tasks: [{ key: "bad", label: "Bad", start_ms: 0, end_ms: 1, progress: Fraction(F32.nan) }] }) == Err(OutOfRange("bad"))
}

## Test both directions and every gap, including links over a bar spanning
## the entire timeline. Each path enters its destination from the left.
expect {
	bars = [
		{ start: 90.F32, finish: 180.F32, y: 55.F32 },
		{ start: 72, finish: 608, y: 107 },
		{ start: 300, finish: 480, y: 159 },
		{ start: 520, finish: 580, y: 211 },
	]
	var $idx = 0.U64
	for from in bars {
		for to in bars {
			if from != to {
				points = route(from, to, { right: 600, index: $idx })
				$idx = $idx + 1
				if points.first() != Ok(Viz.Point.{ x: from.finish, y: from.y }) or points.last() != Ok(Viz.Point.{ x: to.start, y: to.y }) {
					crash "Wrong dependency endpoint"
				}
				var $last = points.first() ?? crash "Empty dependency path"
				for p in points.drop_first(1) {
					if p.x < 60 or p.x > 622 or (p.x != $last.x and p.y != $last.y) {
						crash "Route outside schedule lanes"
					}
					for bar in bars {
						if p.x.min($last.x) < bar.finish and p.x.max($last.x) > bar.start and p.y.min($last.y) < bar.y + 8 and p.y.max($last.y) > bar.y - 8 {
							crash "Route crosses task"
						}
					}
					$last = p
				}
			}
		}
	}
	$idx == 12
}

## A shared holiday index counts each closure once in overlapping spans.
## The first task runs Thursday to Tuesday, the second Tuesday to Friday.
expect {
	plan = DiagramSchedule.roadmap({
		title: "Local closures",
		tasks: [
			{ key: "one", label: "Upstream", start_ms: 0, end_ms: 5 * day_ms },
			{ key: "two", label: "Shipping", start_ms: 5 * day_ms, end_ms: 8 * day_ms },
			{ key: "both", label: "Release", start_ms: 0, end_ms: 8 * day_ms },
		],
		calendar: Workdays({ closed_days: [6 * day_ms, 4 * day_ms, day_ms, 4 * day_ms + 5, 2 * day_ms] }),
	})?
	plan.rows.map(|r| r.cells.last()) == [Ok(day_ms.to_str()), Ok((2 * day_ms).to_str()), Ok((3 * day_ms).to_str())]
}
