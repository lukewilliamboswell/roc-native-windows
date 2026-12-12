import Radix
import PlotFrame as Frame
import Viz

## Customer conversion, retention, survey and concentration.
PlotLifecycle := [].{
	Stage : { key : Str, label : Str, count : U64 }

	FunnelProps := {
		frame : Frame.Frame,
		eligible : U64,
		period : Str,
		stages : List(Stage),
	}

	## Nested stage counts with an explicit starting population.
	funnel : FunnelProps -> Try(Viz.Plan, Frame.Error)
	funnel = |props| {
		frame = props.frame
		Frame.validate(frame, props.stages.map(|s| s.key))?
		if props.eligible == 0 or props.period.is_empty() {
			return Err(InvalidBase("eligible"))
		}
		step = (frame.height - 32) / props.stages.len().to_f32()
		description = "${props.period} · ${props.eligible.to_str()} eligible"
		var $marks = [Frame.text(description, { x: 6, y: 12, align: Start })]
		var $rows = []
		var $previous = props.eligible
		var $y = 28 + step * 0.5
		for stage in props.stages {
			if stage.count > $previous {
				return Err(InvalidCount(stage.key))
			}
			percent = stage.count.to_f64() / props.eligible.to_f64()
			ratio = Frame.percent(frame, percent)
			conversion = if ($previous == 0) "Undefined" else Frame.percent(frame, stage.count.to_f64() / $previous.to_f64())
			width = frame.width * 0.46 * percent.to_f32_wrap()
			$marks = $marks.append(Frame.text(Viz.fit_label(stage.label, frame.width * 0.30, 12), { x: 5, y: $y, align: Start }))
				.append(Frame.text(ratio, { x: frame.width - 6, y: $y, align: End }))
			if width > 0 {
				$marks = $marks.append(
					Viz.Mark.{
						key: stage.key,
						label: "${stage.label} · ${stage.count.to_str()} · ${ratio}",
						shape: Box({ x: frame.width * 0.55 - width * 0.5, y: $y - step * 0.45, w: width, h: step * 0.9 }),
					},
				)
			}
			$rows = $rows.append(Viz.Row.{ key: stage.key, label: stage.label, cells: [stage.count.to_str(), ratio, conversion] })
			$previous = stage.count
			$y = $y + step
		}
		Ok(Frame.finish(frame, { description, marks: $marks, columns: ["Count", "Of eligible", "From previous"], rows: $rows }))
	}

	Retained : [Count(U64), NotYetObserved, Missing(Str), Suppressed]
	Cohort : { key : Str, label : Str, eligible : U64, periods : List(Retained) }
	RetentionProps := {
		frame : Frame.Frame,
		periods : List(Str),
		cohorts : List(Cohort),
	}

	## Each row starts with an independent eligible base. Omit only future periods at the end of a row.
	retention : RetentionProps -> Try(Viz.Plan, Frame.Error)
	retention = |props| {
		frame = props.frame
		Frame.validate(frame, props.cohorts.map(|c| c.key))?
		Frame.unique(props.periods)?
		width = (frame.width * 0.74 - 8) / props.periods.len().to_f32()
		height = (frame.height - 30) / props.cohorts.len().to_f32()
		var $marks = []
		var $rows = []
		var $y = 26 + height * 0.5
		for cohort in props.cohorts {
			if cohort.eligible == 0 {
				return Err(InvalidBase(cohort.key))
			}
			if cohort.periods.len() > props.periods.len() {
				return Err(InvalidCount(cohort.key))
			}
			var $cells = [cohort.eligible.to_str()]
			var $future = Bool.False
			var $x = frame.width * 0.26 + width * 0.5
			var $index = 0.U64
			$marks = $marks.append(Frame.text(Viz.fit_label(cohort.label, frame.width * 0.26 - 8, 12), { x: 4, y: $y, align: Start }))
			for period in props.periods {
				if $rows.is_empty() and width >= 36 {
					$marks = $marks.append(Frame.text(Viz.fit_label(period, width - 4, 12), { x: $x, y: 11, align: Mid }))
				}
				observed = cohort.periods.get($index) ?? NotYetObserved
				if $future and observed != NotYetObserved {
					return Err(InvalidOrder(cohort.key))
				}
				cell = match observed {
					NotYetObserved => {
						$future = Bool.True
						{ display: "Not yet observed", caption: "", token: "" }
					}
					Missing(reason) => { display: "Missing · ${reason}", caption: "?", token: "@viz.gridline" }
					Suppressed => { display: "Suppressed", caption: "×", token: "@viz.gridline" }
					Count(kept) => {
						if kept > cohort.eligible {
							return Err(InvalidCount(cohort.key))
						}
						ratio = kept.to_f64() / cohort.eligible.to_f64()
						caption = Frame.percent(frame, ratio)
						level = if (ratio < 0.2) "1" else if (ratio < 0.4) "2" else if (ratio < 0.6) "3" else if (ratio < 0.8) "4" else "5"
						{ display: "${kept.to_str()} · ${caption}", caption, token: "@viz.seq.${level}" }
					}
				}
				if !$future {
					label = "${cohort.label} · ${period} · ${cell.display}"
					$marks = $marks.append(
						Viz.Mark.{ key: cohort.key, part: period, label, token: cell.token, shape: Box({ x: $x - width * 0.48, y: $y - height * 0.48, w: width * 0.96, h: height * 0.96 }) },
					)
					if width >= 48 and height >= 18 {
						$marks = $marks.append(Frame.text(cell.caption, { x: $x, y: $y, align: Mid }))
					}
				}
				$cells = $cells.append(cell.display)
				$index = $index + 1
				$x = $x + width
			}
			$rows = $rows.append(Viz.Row.{ key: cohort.key, label: cohort.label, cells: $cells })
			$y = $y + height
		}
		Ok(Frame.finish(frame, { description: "Retention by period. Blank cells are future periods, ? means missing and × means suppressed.", columns: ["Eligible"].concat(props.periods), rows: $rows, marks: $marks }))
	}

	SurveyQuestion : { key : Str, label : Str, eligible : U64, disagree : U64, neutral : U64, agree : U64 }
	SurveyProps := {
		frame : Frame.Frame,
		period : Str,
		questions : List(SurveyQuestion),
	}

	## Center neutral answers on zero and calculate shares of valid responses.
	survey : SurveyProps -> Try(Viz.Plan, Frame.Error)
	survey = |props| {
		frame = props.frame
		Frame.validate(frame, props.questions.map(|q| q.key))?
		if props.period.is_empty() {
			return Err(InvalidBase("period"))
		}
		step = (frame.height - 36) / props.questions.len().to_f32()
		center = frame.width * 0.635
		scale = frame.width * 0.345
		var $marks = [Frame.text("Disagree  /  Neutral  /  Agree", { x: center, y: 13, align: Mid }), Frame.rule({ x1: center, y1: 30, x2: center, y2: frame.height - 6 })]
		var $rows = []
		var $y = 30 + step * 0.5
		for row in props.questions {
			if row.disagree > row.eligible or row.agree > row.eligible - row.disagree or row.neutral > row.eligible - row.disagree - row.agree {
				return Err(InvalidCount(row.key))
			}
			valid = row.disagree + row.neutral + row.agree
			if valid == 0 {
				return Err(InvalidBase(row.key))
			}
			var $x = center - scale * ((row.disagree.to_f64() + row.neutral.to_f64() * 0.5) / valid.to_f64()).to_f32_wrap()
			var $cells = [row.eligible.to_str(), valid.to_str()]
			$marks = $marks.append(Frame.text(Viz.fit_label(row.label, frame.width * 0.26, 12), { x: 4, y: $y, align: Start }))
			for segment in [{ part: "Disagree", count: row.disagree, token: "@viz.negative" }, { part: "Neutral", count: row.neutral, token: "@viz.gridline" }, { part: "Agree", count: row.agree, token: "@viz.positive" }] {
				ratio = segment.count.to_f64() / valid.to_f64()
				share = Frame.percent(frame, ratio)
				width = scale * ratio.to_f32_wrap()
				if width > 0 {
					$marks = $marks.append(
						Viz.Mark.{ key: row.key, part: segment.part, label: "${row.label} · ${segment.part} · ${share}", token: segment.token, shape: Box({ x: $x, y: $y - step * 0.35, w: width, h: step * 0.7 }) },
					)
					if width > 52 and step > 25 {
						$marks = $marks.append(Frame.text(share, { x: $x + width * 0.5, y: $y, align: Mid }))
					}
				}
				$cells = $cells.append("${segment.count.to_str()} · ${share}")
				$x = $x + width
			}
			$rows = $rows.append(Viz.Row.{ key: row.key, label: row.label, cells: $cells })
			$y = $y + step
		}
		Ok(Frame.finish(frame, { description: "${props.period} · Shares of valid responses, neutral centered", marks: $marks, rows: $rows, columns: ["Eligible", "Responses", "Disagree", "Neutral", "Agree"] }))
	}

	ParetoProps := { frame : Frame.Frame, causes : List(Stage) }

	## Order by frequency and overlay cumulative share on a 0–100% scale.
	pareto : ParetoProps -> Try(Viz.Plan, Frame.Error)
	pareto = |props| {
		frame = props.frame
		Frame.validate(frame, props.causes.map(|row| row.key))?
		sorted = Radix.order(props.causes, |cause| U64.highest - cause.count)
		total = sorted.fold(0.0.F64, |s, c| s + c.count.to_f64())
		if total == 0 {
			return Err(InvalidBase("total"))
		}
		peak = (sorted.first() ? |_| EmptyData).count.to_f64()
		step = (frame.width - 104) / sorted.len().to_f32()
		height = frame.height - 55
		var $marks = [
			Frame.text(Frame.number(frame, peak), { x: 5, y: 14, align: Start }),
			Frame.text("100%", { x: frame.width - 5, y: 14, align: End }),
			Frame.text("0", { x: 5, y: 14 + height, align: Start }),
			Frame.text("0%", { x: frame.width - 5, y: 14 + height, align: End }),
		]
		var $rows = []
		var $cumulative = 0.0.F64
		var $x = 52 + step * 0.5
		var $points = [Viz.Point.{ x: 52, y: 14 + height }]
		for row in sorted {
			$cumulative = $cumulative + row.count.to_f64()
			y = 14 + height * (1 - ($cumulative / total).to_f32_wrap())
			$points = $points.append(Viz.Point.{ x: $x, y })
			h = height * (row.count.to_f64() / peak).to_f32_wrap()
			share = Frame.percent(frame, $cumulative / total)
			caption = "${row.label} · ${row.count.to_str()}"
			if h > 0 {
				$marks = $marks.append(Viz.Mark.{ shape: Box({ x: $x - step * 0.4, y: 14 + height - h, w: step * 0.8, h }), key: row.key, label: caption, token: "@viz.1*0.48" })
			}
			$marks = $marks.append(Viz.Mark.{ shape: Dot({ x: $x, y, r: 3 }), token: "@viz.2", key: row.key, label: "${row.label} · cumulative ${share}", part: "cumulative" })
			if step > 44 {
				$marks = $marks.append(Frame.text(Viz.fit_label(row.label, step - 4, 12), { x: $x, y: frame.height - 17, align: Mid }))
			}
			$rows = $rows.append(Viz.Row.{ key: row.key, label: row.label, cells: [row.count.to_str(), share] })
			$x = $x + step
		}
		$marks = $marks.append(Viz.Mark.{ shape: Line($points), foreground: Bool.True, token: "@viz.2", stroke: 2 })
		Ok(Frame.finish(frame, { description: "Count on the left axis. Cumulative share on the right.", marks: $marks, columns: ["Count", "Cumulative"], rows: $rows }))
	}
}

## A funnel with no survivors has no conversion rate in the next stage.
expect {
	p = PlotLifecycle.FunnelProps.{ frame: { title: "Visits" }, period: "April", eligible: 10, stages: [{ key: "a", label: "Trial", count: 0 }, { key: "b", label: "Sale", count: 0 }] }
	PlotLifecycle.funnel(p).map_ok(|plan| plan.rows.last().map_ok(|row| row.cells.last())) == Ok(Ok(Ok("Undefined")))
}

## A future observation stays distinguishable from zero and redaction.
expect {
	p = PlotLifecycle.RetentionProps.{ frame: { title: "Retention" }, periods: ["M1", "M2", "M3"], cohorts: [{ key: "a", label: "May", eligible: 50, periods: [Count(0), Suppressed] }] }
	PlotLifecycle.retention(p).map_ok(|plan| plan.rows.first().map_ok(|r| r.cells)) == Ok(Ok(["50", "0 · 0.0%", "Suppressed", "Not yet observed"]))
}

## The survey count check also handles numbers at U64 maximum.
expect PlotLifecycle.survey({ frame: { title: "Satisfaction" }, period: "Q2", questions: [{ key: "x", label: "Delivery", eligible: 18446744073709551615, agree: 18446744073709551615, neutral: 1, disagree: 0 }] }) == Err(InvalidCount("x"))

## Cumulative share uses the full population denominator.
expect PlotLifecycle.pareto({ frame: { title: "Tickets" }, causes: [{ key: "a", label: "Timeout", count: 1 }, { key: "b", label: "Reset", count: 4 }] }).map_ok(|p| p.rows.map(|r| r.cells)) == Ok([["4", "80.0%"], ["1", "100.0%"]])
