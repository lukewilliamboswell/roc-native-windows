import DiagramLayout
import DiagramGraph
import Viz
import Format
import layout.Route

## Timelines use UTC milliseconds. The compressed calendar removes weekends
## and a caller-supplied set of closed days without altering the raw timestamps.
DiagramSchedule := [].{
	Calendar : [Elapsed, Workdays({ closed_days : List(I64) })]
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
	Dependency : { key : Str, source : Str, target : Str }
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
		days = closed(props.calendar)?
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
		days = closed(props.calendar)?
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
		var $positions = []
		var $sizes = []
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
			$positions = $positions.append({ x: middle.to_f64(), y: y.to_f64() })
			$sizes = $sizes.append({ width: w.to_f64(), height: 16.0 })
		}
		height = 44.0 + $rows.len().to_f32() * 52.0
		if !$edges.is_empty() {
			var $attachments = []
			var $e = 0.U64
			for _ in $edges {
				$attachments = $attachments.append({ edge: $e, endpoint: From, attachment: On(Right) }).append({ edge: $e, endpoint: To, attachment: On(Left) })
				$e = $e + 1
			}
			request = { ..Route.default_input, graph: { nodes: $sizes, edges: $edges }, positions: $positions, attachments: $attachments }
			result = match Route.layout(request, Route.default_settings) {
				Ok(value) => value
				Err(_) => return Err(Unsatisfiable(props.dependencies.map(|link| link.key)))
			}
			var $link = 0.U64
			for route in result.layout.routes {
				link = props.dependencies.get($link) ? |_| TooLarge
				pts = match route {
					Line(start, finish) => [start, finish]
					Polyline(points) => points
					Curves(_) => []
				}
				if pts.len() >= 2 and pts.all(|pt| pt.x >= left.to_f64() - 19 and pt.x <= props.width.to_f64() and pt.y > 28 and pt.y <= height.to_f64()) {
					points = pts.map(|pt| Viz.Point.{ x: pt.x.to_f32_wrap(), y: pt.y.to_f32_wrap() })
					$marks = $marks.append(Viz.Mark.{ key: link.key, label: "${link.source} → ${link.target}", shape: Line(points), token: "@viz.label" })
					tip = points.last() ? |_| InvalidPort(link.key)
					$marks = $marks.append(Viz.Mark.{ shape: Line([{ x: tip.x - 5.0, y: tip.y - 3.0 }, tip, { x: tip.x - 5.0, y: tip.y + 3.0 }]), token: "@viz.label" })
				} else {
					$issues = $issues.append(Viz.Issue.{ key: link.key, code: "path-in-table", message: "This dependency is listed in the table." })
				}
				$rows = $rows.append(Viz.Row.{ key: link.key, label: "${link.source} → ${link.target}", cells: if (with_progress) ["Dependency", "", "", "", ""] else ["Dependency", "", "", ""] })
				$link = $link + 1
			}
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

coordinate : { ms : I64, calendar : DiagramSchedule.Calendar, days : List(I64) } -> I64
coordinate = |{ ms, calendar, days }| match calendar {
	Elapsed => ms
	Workdays(_) => {
		day = day_index(ms)
		offset = weekday(day)
		weeks = (day + 3 - offset) // 7
		holiday_count = days.count_if(|closed_day| closed_day < day).to_i64_wrap()
		remainder = if offset >= 5 or days.contains(day) {
			0
		} else {
			ms - day * day_ms
		}
		(weeks * 5 + offset.min(5) - holiday_count) * day_ms + remainder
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
