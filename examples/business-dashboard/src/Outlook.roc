import logic.Harbourline exposing [Game, Report]
import pf.Viz
import pf.Format

## All plans use the same vertical scale. Closed weeks replace the uncertainty band.
Outlook := [].{
	plot : Game, Report, List(Harbourline.Band) -> Viz.Plan
	plot = |game, report, forecast| {
		actual = game.history
		future_line = forecast.map(|b| point(b.week, b.demand))
		past_line = actual.map(|r| point(r.week, r.demand))
		upper = forecast.map(|b| point(b.week, b.high))
		lower = forecast.map(|b| point(b.week, b.low))
		centre = if (past_line.is_empty()) future_line else [past_line.last() ?? crash "completed week"].concat(future_line)

		var $marks = []
		for count in [900.I32, 1000, 1100, 1200, 1300] {
			y = level(count)
			$marks = $marks.append(Viz.Mark.{ shape: Line([{ x: 54, y }, { x: 645, y }]), token: "@viz.gridline", stroke: 1 })
				.append(Viz.Mark.{ shape: Text({ x: 20, y, text: count.to_str() }), token: "@viz.label" })
		}
		if forecast.len() > 1 {
			$marks = $marks.append(Viz.Mark.{ shape: Polygon(upper.concat(lower.fold([], |acc, p| [p].concat(acc)))), token: "@viz.1*0.18" })
		}
		if centre.len() > 1 {
			$marks = $marks.append(Viz.Mark.{ shape: Line(centre), token: "@viz.1", stroke: 2.5, dash: [6, 4] })
		}
		if past_line.len() > 1 {
			$marks = $marks.append(Viz.Mark.{ shape: Line(past_line), token: "@viz.1", stroke: 2.5 })
		}
		$marks = $marks.append(Viz.Mark.{ shape: Line([point(1, report.capacity), point(13, report.capacity)]), token: "@viz.negative", stroke: 1.5, dash: [3, 3] })

		var $rows = []
		for r in actual {
			label = "Week ${r.week.to_str()} · ${r.demand.to_str()} pallets ordered, ${r.delivered.to_str()} delivered"
			$marks = $marks.concat(sample(r.week, r.demand, label, Bool.True))
			$rows = $rows.append(Viz.Row.{ key: r.week.to_str(), label, cells: [r.demand.to_str(), r.delivered.to_str()] })
		}
		for b in forecast {
			label = "Week ${b.week.to_str()} · ${b.demand.to_str()} booked · P10–P90   ${b.low.to_str()}–${b.high.to_str()} pallets"
			$marks = $marks.concat(sample(b.week, b.demand, label, Bool.False))
			$rows = $rows.append(Viz.Row.{ key: b.week.to_str(), label, cells: [b.demand.to_str(), "Pending"] })
		}
		Viz.Plan.{
			width: 670,
			height: 180,
			title: "Pallet demand by week",
			description: "Solid line for actual orders, dashed for booked pallets. Shading shows the 10th to 90th percentile across 40 scenarios. The red line marks this week’s capacity.",
			revision: report.week.to_u64_wrap(),
			marks: $marks,
			columns: ["Demand", "Delivered"],
			rows: $rows,
		}
	}

	route_plot : Report -> Viz.Plan
	route_plot = |report| {
		var $marks = []
		for (r, i) in report.routes.map_with_index(|r, i| (r, i)) {
			y = 20.F32 + i.to_f32() * 42
			x = 137.F32
			scale = 0.78.F32
			label = "${r.name} · ${r.delivered.to_str()} delivered of ${r.demand.to_str()} · ${r.capacity.to_str()} spaces"
			base = Viz.Mark.{ key: r.key, label, shape: Box({ x, y: y - 8, w: scale * r.demand.to_f32(), h: 16 }), token: "@viz.gridline" }
			$marks = $marks.append(base)
				.append({ ..base, shape: Box({ x, y: y - 8, w: scale * r.delivered.to_f32(), h: 16 }), token: if (r.service >= Harbourline.service_target) "@viz.positive" else "@viz.1", part: "delivered" })
				.append(Viz.Mark.{ shape: Text({ x: 0, y, text: r.name, anchor: Left, size: 13 }), token: "@viz.title" })
				.append(Viz.Mark.{ shape: Text({ x: 570, y, text: "${r.delivered.to_str()} / ${r.demand.to_str()}", size: 13 }), token: "@viz.label" })
				.append(Viz.Mark.{ shape: Text({ x: 665, y, text: Format.percent(r.service.to_f64() / 10000, {}), anchor: Right, size: 13 }), token: "@viz.title" })
			value = x + scale * r.capacity.to_f32()
			$marks = $marks.append(Viz.Mark.{ shape: Line([{ x: value, y: y - 12 }, { x: value, y: y + 12 }]), token: "@viz.title", stroke: 2.5 })
		}
		Viz.Plan.{ width: 670, height: 126, title: "Delivered pallets by depot", description: "Each bar shows delivered pallets against demand. A vertical tick marks available capacity.", revision: report.week.to_u64_wrap(), marks: $marks }
	}
}

level : I32 -> F32
level = |n| 12.0 + (1300 - n).to_f32() * 0.28

point : I32, I32 -> Viz.Point
point = |week, n| Viz.Point.{ x: 54.0 + (week - 1).to_f32() * 49.0, y: level(n) }

sample : I32, I32, Str, Bool -> List(Viz.Mark)
sample = |week, value, label, closed| {
	p = point(week, value)
	[
		Viz.Mark.{ shape: Dot({ x: p.x, y: p.y, r: 4 }), token: "@viz.1", key: week.to_str(), label },
		Viz.Mark.{ shape: Text({ x: p.x, y: 168, text: "W${week.to_str()}" }), token: if (closed) "@viz.title" else "@viz.label" },
	]
}
