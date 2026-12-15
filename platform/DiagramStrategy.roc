import Viz
import DiagramLayout

## Qualitative comparisons with explicit categories. Columns are ordinary
## text measures. No numeric scale or ranking is inferred.
DiagramStrategy := [].{

	## Identify the same member across sets by key. Its label must agree wherever it appears.
	Topic : { key : Str, label : Str }

	## Pair the earlier and later descriptions under one row key.
	Change : { key : Str, label : Str, before : Str, after : Str }

	## Use `before` and `after` to replace the two column headings, for example with review dates.
	Changes := { title : Str, rows : List(Change), before : Str ?? "Before", after : Str ?? "After", revision : U64 ?? 0 }

	## Use `Unknown` for a missing assessment and `Gap` for an assessed shortfall.
	Finding : [Available, Partial, Gap, Unknown, NotApplicable]

	## List one finding per column, in column order.
	Capability : { key : Str, label : Str, ratings : List(Finding) }

	## Name the alternatives in `columns`. A row with a different number of ratings returns `RowWidth`.
	Capabilities := { title : Str, columns : List(Str), rows : List(Capability), revision : U64 ?? 0 }

	## Give each row a stable key and one text cell per column.
	Comparison : { key : Str, label : Str, cells : List(Str) }

	## Provide at least one column. Rows retain their input order and must match the column count.
	Matrix := { title : Str, columns : List(Str), rows : List(Comparison), revision : U64 ?? 0 }

	## A named set of topics. List each member at most once in the set.
	Segment : { key : Str, label : Str, members : List(Topic) }

	## Supply one or more groups for `ecosystem`, or two or three sets for `overlaps`.
	Ecosystem := { title : Str, segments : List(Segment), revision : U64 ?? 0 }

	## Compare two descriptions of the same process or decision.
	changes : Changes -> Try(Viz.Plan, DiagramLayout.Error)
	changes = |props| grid(
		{
			title: props.title,
			columns: [props.before, props.after],
			revision: props.revision,
			rows: props.rows.map(|row| { key: row.key, label: row.label, cells: [row.before, row.after] }),
		},
		Transition,
	)

	## Cell order follows the column labels.
	matrix : Matrix -> Try(Viz.Plan, DiagramLayout.Error)
	matrix = |props| grid(props, Plain)

	## Unknown capability remains distinct from an assessed gap.
	capabilities : Capabilities -> Try(Viz.Plan, DiagramLayout.Error)
	capabilities = |props| grid(
		{
			title: props.title,
			columns: props.columns,
			revision: props.revision,
			rows: props.rows.map(
				|row| {
					key: row.key,
					label: row.label,
					cells: row.ratings.map(
						|rating| match rating {
							Available => "Available"
							Partial => "Partial"
							Gap => "Gap"
							Unknown => "Unknown"
							NotApplicable => "N/A"
						},
					),
				},
			),
		},
		Assessment,
	)

	## Place named groups in columns and preserve order within each group.
	ecosystem : Ecosystem -> Try(Viz.Plan, DiagramLayout.Error)
	ecosystem = |props| {
		if props.segments.is_empty() {
			return Err(EmptyColumns)
		}
		var $seen = Set.empty()
		var $x = 10.F32
		var $height = 52.F32
		var $marks = []
		var $rows = []
		for segment in props.segments {
			if segment.key.is_empty() {
				return Err(EmptyKey)
			}
			if $seen.contains(segment.key) {
				return Err(DuplicateKey(segment.key))
			}
			$seen = $seen.insert(segment.key)
			max_width = segment.members.fold(Viz.measure(segment.label, 13.0), |w, item| w.max(Viz.measure(item.label, 12.0)))
			width = (max_width + 36.0).max(128.0)
			if width > 8192 {
				return Err(BadMetrics(segment.key))
			}
			x = $x + width * 0.5
			$marks = $marks.append(Viz.Mark.{ shape: Box({ x: $x, y: 8, w: width, h: 32 }), token: "@viz.1*0.26" })
				.append(Viz.Mark.{ shape: Text({ x, y: 24, text: segment.label, size: 13 }), token: "@viz.label" })
			var $y = 48.F32
			for member in segment.members {
				if member.key.is_empty() {
					return Err(EmptyKey)
				}
				if $seen.contains(member.key) {
					return Err(DuplicateKey(member.key))
				}
				$seen = $seen.insert(member.key)
				$marks = $marks.append(Viz.Mark.{ shape: Box({ x: $x, y: $y, w: width, h: 34 }), token: "@viz.1*0.1", key: member.key, label: "${segment.label} · ${member.label}" })
					.append(Viz.Mark.{ shape: Text({ x, y: $y + 17.0, text: member.label }), token: "@viz.label" })
				$rows = $rows.append(Viz.Row.{ key: member.key, label: member.label, cells: [segment.label] })
				$y = $y + 42
			}
			$x = $x + width + 10.0
			$height = $height.max($y)
		}
		Ok(Viz.Plan.{ title: props.title, width: $x, height: $height, marks: $marks, rows: $rows, columns: ["Segment"], revision: props.revision })
	}

	## A member may occur in more than one set, with a consistent label.
	## Count each member once, in its exact membership intersection.
	overlaps : Ecosystem -> Try(Viz.Plan, DiagramLayout.Error)
	overlaps = |props| {
		if props.segments.len() < 2 or props.segments.len() > 3 {
			return Err(SetCount)
		}
		var $names = Dict.empty()
		var $order = []
		var $membership = Dict.empty()
		var $seen = Set.empty()
		var $i = 1.U64
		for segment in props.segments {
			if segment.key.is_empty() {
				return Err(EmptyKey)
			}
			if Viz.measure(segment.label, 12.0) > 135.0 {
				return Err(BadMetrics(segment.key))
			}
			if $seen.contains(segment.key) {
				return Err(DuplicateKey(segment.key))
			}
			$seen = $seen.insert(segment.key)
			var $local = Set.empty()
			for member in segment.members {
				if member.key.is_empty() {
					return Err(EmptyKey)
				}
				if $local.contains(member.key) {
					return Err(DuplicateKey(member.key))
				}
				$local = $local.insert(member.key)
				match $names.get(member.key) {
					Ok(label) if label != member.label => return Err(DuplicateKey(member.key))
					Ok(_) => {}
					Err(_) => {
						$order = $order.append(member.key)
						$names = $names.insert(member.key, member.label)
					}
				}
				$membership = $membership.insert(member.key, ($membership.get(member.key) ?? 0) + $i)
			}
			$i = $i * 2
		}
		var $counts = Dict.empty()
		var $rows = []
		for key in $order {
			if $seen.contains(key) {
				return Err(DuplicateKey(key))
			}
			mask = $membership.get(key) ? |_| MissingNode(key)
			$counts = $counts.insert(mask, ($counts.get(mask) ?? 0.U64) + 1)
			label = $names.get(key) ? |_| MissingNode(key)
			names = props.segments.map_with_index(|segment, i| (segment.label, [1.U64, 2, 4].get(i) ?? 1)).keep_if(|(_, bit)| (mask // bit) % 2 == 1).map(|(title, _)| title)
			$rows = $rows.append(Viz.Row.{ key, label, cells: [Str.join_with(names, ", ")] })
		}
		triple = props.segments.len() == 3
		centers = [{ x: 132.F32, y: 112.F32 }, { x: 252.F32, y: 112.F32 }, { x: 192.F32, y: 214.F32 }]
		var $marks = []
		var $idx = 0.U64
		for segment in props.segments {
			center = centers.get($idx) ? |_| SetCount
			token = "@viz.${($idx + 1).to_str()}*0.18"
			title_x = match $idx {
				0 => 98.F32
				1 => 286.F32
				_ => 192.F32
			}
			title_y = if $idx == 2 {
				316.F32
			} else {
				12.F32
			}
			$marks = $marks.append(Viz.Mark.{ shape: Dot({ x: center.x, y: center.y, r: 88 }), token })
				.append(Viz.Mark.{ shape: Text({ x: title_x, y: title_y, text: segment.label }), token: "@viz.label" })
			$idx = $idx + 1
		}
		locations = [
			{ mask: 1.U64, x: 105.F32, y: 108.F32 },
			{ mask: 2, x: 279, y: 108 },
			{ mask: 3, x: 192, y: if (triple) 86 else 108 },
			{ mask: 4, x: 192, y: 246 },
			{ mask: 5, x: 139, y: 172 },
			{ mask: 6, x: 245, y: 172 },
			{ mask: 7, x: 192, y: 146 },
		]
		for area in locations.take_first(if (triple) 7 else 3) {
			count = $counts.get(area.mask) ?? 0
			$marks = $marks.append(Viz.Mark.{ shape: Text({ x: area.x, y: area.y, text: count.to_str(), size: 14 }), token: "@viz.label" })
		}
		h = if (triple) 352.F32 else 230.F32
		$marks = $marks.append(Viz.Mark.{ shape: Text({ x: 192, y: h - 12, text: "Schematic · area does not encode count", size: 11 }), token: "@viz.label" })
		Ok(
			Viz.Plan.{ title: props.title, width: 384, height: h, description: "Exact intersection counts. Use the member table for names.", marks: $marks, rows: $rows, columns: ["Member of"], revision: props.revision },
		)
	}
}

grid : DiagramStrategy.Matrix, [Transition, Plain, Assessment] -> Try(Viz.Plan, DiagramLayout.Error)
grid = |props, style| {
	if props.columns.is_empty() {
		return Err(EmptyColumns)
	}
	if props.columns.len() > 128 or props.rows.len() > 8192 {
		return Err(TooLarge)
	}
	var $seen = Set.empty()
	var $span = 118.F32
	for row in props.rows {
		if row.key.is_empty() {
			return Err(EmptyKey)
		}
		if $seen.contains(row.key) {
			return Err(DuplicateKey(row.key))
		}
		if row.cells.len() != props.columns.len() {
			return Err(RowWidth(row.key))
		}
		$seen = $seen.insert(row.key)
		$span = $span.max(Viz.measure(row.label, 12.0) + 24.0)
	}
	var $widths = []
	var $x = $span
	var $marks = []
	for title in props.columns {
		i = $widths.len()
		first = Viz.measure(title, 12.0)
		extent = props.rows.fold(first, |w, row| w.max(Viz.measure(row.cells.get(i) ?? "", 12.0)))
		width = (extent + 36.0).max(92.0)
		if width > 8192 or $span > 8192 {
			return Err(BadMetrics(props.title))
		}
		$widths = $widths.append(width)
		$marks = $marks.append(Viz.Mark.{ shape: Text({ x: $x + width * 0.5, y: 16.0, text: title }), token: "@viz.label" })
		$x = $x + width
	}
	var $y = 36.F32
	var $rows = []
	for row in props.rows {
		$marks = $marks.append(Viz.Mark.{ shape: Text({ x: 10.0, y: $y + 18.0, anchor: Left, text: row.label }), token: "@viz.label" })
		var $cursor = $span
		var $i = 0.U64
		for cell in row.cells {
			width = $widths.get($i) ? |_| RowWidth(row.key)
			bg = if style == Assessment {
				match cell {
					"Gap" => "@viz.negative*0.18"
					"Available" => "@viz.positive*0.2"
					"Partial" => "@viz.3*0.16"
					_ => "@viz.gridline*0.5"
				}
			} else if style == Transition and $i == 1 {
				"@viz.2*0.16"
			} else {
				"@viz.1*0.1"
			}
			gutter = if style == Transition {
				10.F32
			} else {
				2.F32
			}
			title = props.columns.get($i) ? |_| RowWidth(row.key)
			$marks = $marks.append(Viz.Mark.{ shape: Box({ x: $cursor + gutter, y: $y, w: width - 2.0 * gutter, h: 36 }), token: bg, key: row.key, label: "${row.label} · ${title} · ${cell}" })
				.append(Viz.Mark.{ shape: Text({ x: $cursor + width * 0.5, y: $y + 18.0, text: cell }), token: "@viz.label" })
			if style == Transition and $i == 1 {
				$marks = $marks.append(Viz.Mark.{ shape: Text({ x: $cursor, y: $y + 18.0, text: "→" }), token: "@viz.label" })
			}
			$i = $i + 1
			$cursor = $cursor + width
		}
		$rows = $rows.append(Viz.Row.{ key: row.key, label: row.label, cells: row.cells })
		$y = $y + 40.0
	}
	Ok(
		Viz.Plan.{ title: props.title, width: $x + 10.0, height: $y + 4.0, revision: props.revision, marks: $marks, columns: props.columns, rows: $rows },
	)
}

## Ratings keep unknown and absent support distinct.
expect {
	match DiagramStrategy.capabilities({ title: "Support", columns: ["East", "West"], rows: [{ key: "dispatch", label: "Dispatch", ratings: [Unknown, Gap] }] }) {
		Ok(plan) => plan.rows.map(|r| r.cells) == [["Unknown", "Gap"]]
		Err(_) => Bool.False
	}
}

## Shared membership contributes to exactly one intersection.
expect {
	item = { key: "city", label: "Urban" }
	match DiagramStrategy.overlaps({
		title: "Routes",
		segments: [
			{ key: "air", label: "Air", members: [item] },
			{ key: "road", label: "Road", members: [item] },
		],
	}) {
		Ok(plan) => plan.rows.map(|r| r.cells) == [["Air, Road"]]
		Err(_) => Bool.False
	}
}
