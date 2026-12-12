import pf.Reports
import pf.Viz
import Workbook
import Review
import logic.Ledger

## Keep the native chart, connected shapes and image preview separate choices.
Spreadsheet :: [].{
	workbook : Reports.Snapshot -> Try(List(U8), Workbook.CreateTablesError)
	workbook = |snapshot| with_drawing(snapshot, Workbook.chart({ series: ["plan", "forecast", "impact"] }))

	## Arrange up to four accounts in the order of the frozen ledger.
	diagram : Reports.Snapshot -> Try(List(U8), Workbook.CreateTablesError)
	diagram = |snapshot| {
		var $cards = [{ key: "review", label: snapshot.title(), x: 50, y: 220, width: 320, height: 80 }]
		var $links = []
		var $y = 24.U32
		for row in snapshot.table().rows {
			$cards = $cards.append({ key: row.key, label: row.label, x: 520, y: $y, width: 360, height: 80 })
			$links = $links.append({ from: "review", to: row.key })
			$y = $y + 126
		}
		with_drawing(snapshot, Workbook.diagram({ page: snapshot.page(), cards: $cards, links: $links }))
	}

	## The PNG comes only from the frozen comparison's canvas. Check the
	## request again on completion before pairing its bytes with this SVG.
	preview : Review.Frozen, Review.Frozen, List(U8) -> Try(List(U8), [StalePreview, InvalidPlan, Workbook(Workbook.CreateTablesError)])
	preview = |requested, mounted, png| {
		if requested != mounted {
			return Err(StalePreview)
		}
		plan = requested.chart()
		if plan.issues.any(|issue| issue.severity == Error) {
			return Err(InvalidPlan)
		}
		image = Workbook.preview({
			svg: Viz.svg(plan),
			png,
			description: plan.title,
			page: Review.comparison_size,
		})
		with_drawing(requested.snapshot(), image).map_err(|error| Workbook(error))
	}

	with_drawing : Reports.Snapshot, Workbook.Drawing -> Try(List(U8), Workbook.CreateTablesError)
	with_drawing = |snapshot, drawing| {
		sheets : List(Workbook.TableSheet)
		sheets = [
			{
				name: "Review",
				table: snapshot.table(),
				drawings: [drawing],
			},
			{ name: "Context", table: snapshot.context() },
		]
		Workbook.create_tables(
			match snapshot.evidence() {
				NoEvidence => sheets
				Evidence(sources) => sheets.append({ name: "Sources", table: sources })
			},
		)
	}
}

## Selection and order can change without a new revision. Never accept
## an old canvas, even when the two snapshots have matching revisions.
expect {
	state = Ledger.review({})
	all = Review.freeze(state, All)?
	only = Review.freeze(state, Only("freight"))?
	changed = Review.freeze(Ledger.review({ recovery: 9 }), Only("freight"))?
	newer = Review.freeze(Ledger.review({ revision: 42 }), Only("freight"))?
	stale = |mounted| match Spreadsheet.preview(only, mounted, []) {
		Err(StalePreview) => Bool.True
		_ => Bool.False
	}
	stale(all) and stale(changed) and stale(newer)
}

author_table : Workbook.TableCell -> Workbook.Table
author_table = |amount| {
	columns: [
		{ key: "plan", label: "Q2", unit: Unit("USD") },
		{ key: "forecast", label: "Q2", unit: Unit("USD") },
		{ key: "note", label: "Details", unit: Unitless },
	],
	rows: [
		{
			key: "freight",
			label: "East & <North>",
			cells: [
				{ column: "plan", value: Number({ unscaled: 600, scale: 2 }) },
				{ column: "forecast", value: amount },
				{ column: "note", value: Text("=literal") },
			],
		},
		{
			key: "tax",
			label: "Tax",
			cells: [
				{ column: "plan", value: Missing("Invoice") },
				{ column: "forecast", value: Suppressed },
				{ column: "note", value: Text("other") },
			],
		},
	].iter(),
}

## Reject columns reordered independently of their keyed values.
expect {
	original = author_table(Suppressed)
	table = { ..original, columns: original.columns.drop_first(2).concat(original.columns.take_first(2)) }
	match Workbook.create_tables([{ name: "Review", table }]) {
		Err(WrongColumn({ sheet: "Review", row: "freight", column: "note" })) => Bool.True
		_ => Bool.False
	}
}

expect {
	match Workbook.create_tables([{ name: "Review", table: author_table(Number({ unscaled: 1, scale: 19 })) }]) {
		Err(InvalidScale({ column: "forecast", .. })) => Bool.True
		_ => Bool.False
	}
}

expect {
	match Workbook.create_tables([{ name: "Review", table: author_table(Suppressed), drawings: [Workbook.chart({ series: ["missing"] })] }]) {
		Err(DrawingError({ problem: UnknownSeries("missing"), .. })) => Bool.True
		_ => Bool.False
	}
}

expect {
	match Workbook.create_tables([{ name: "Review", table: author_table(Suppressed), drawings: [Workbook.chart({ series: ["plan", "note"] })] }]) {
		Err(DrawingError({ problem: MixedUnits("note"), .. })) => Bool.True
		_ => Bool.False
	}
}

expect {
	match Workbook.create_tables([{ name: "Review", table: author_table(Suppressed), drawings: [Workbook.chart({ series: ["note"] })] }]) {
		Err(DrawingError({ problem: NonNumeric({ column: "note", .. }), .. })) => Bool.True
		_ => Bool.False
	}
}

expect {
	drawing = Workbook.diagram({
		page: { width: 320, height: 180 },
		cards: [{ key: "a", label: "A", x: 5, y: 5, width: 80, height: 40 }],
		links: [{ from: "a", to: "b" }],
	})
	match Workbook.create_tables([{ name: "Review", table: author_table(Suppressed), drawings: [drawing] }]) {
		Err(DrawingError({ problem: InvalidConnection({ from: "a", to: "b" }), .. })) => Bool.True
		_ => Bool.False
	}
}

expect {
	drawing = Workbook.preview({ description: "Truncated", svg: "<svg/>", png: [137, 80, 78, 71, 13, 10, 26, 10] })
	match Workbook.create_tables([{ name: "Review", table: author_table(Suppressed), drawings: [drawing] }]) {
		Err(DrawingError({ problem: InvalidPreview("Review"), .. })) => Bool.True
		_ => Bool.False
	}
}
