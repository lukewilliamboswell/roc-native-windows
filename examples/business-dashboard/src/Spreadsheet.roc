import pf.Reports
import pf.Viz
import xlsx.Xlsx
import Review
import logic.Ledger

## Keep the native chart, connected shapes and image preview separate choices.
Spreadsheet :: [].{
	workbook : Reports.Snapshot -> Try(List(U8), Xlsx.CreateTablesError)
	workbook = |snapshot| with_drawing(snapshot, Xlsx.chart({ series: ["plan", "forecast", "impact"] }))

	## Arrange up to four accounts in the order of the frozen ledger.
	diagram : Reports.Snapshot -> Try(List(U8), Xlsx.CreateTablesError)
	diagram = |snapshot| {
		var $cards = [{ key: "review", label: snapshot.title(), x: 50, y: 220, width: 320, height: 80 }]
		var $links = []
		var $y = 24.U32
		for row in snapshot.table().rows {
			$cards = $cards.append({ key: row.key, label: row.label, x: 520, y: $y, width: 360, height: 80 })
			$links = $links.append({ from: "review", to: row.key })
			$y = $y + 126
		}
		with_drawing(snapshot, Xlsx.diagram({ page: snapshot.page(), cards: $cards, links: $links }))
	}

	## The PNG comes only from the frozen comparison's canvas. Check the
	## request again on completion before pairing its bytes with this SVG.
	preview : Review.Frozen, Review.Frozen, List(U8) -> Try(List(U8), [StalePreview, InvalidPlan, Workbook(Xlsx.CreateTablesError)])
	preview = |requested, mounted, png| {
		if requested != mounted {
			return Err(StalePreview)
		}
		plan = requested.chart()
		if plan.issues.any(|issue| issue.severity == Error) {
			return Err(InvalidPlan)
		}
		image = Xlsx.preview({
			svg: Viz.svg(plan),
			png,
			description: plan.title,
			page: Review.comparison_size,
		})
		with_drawing(requested.snapshot(), image).map_err(|error| Workbook(error))
	}

	with_drawing : Reports.Snapshot, Xlsx.Drawing -> Try(List(U8), Xlsx.CreateTablesError)
	with_drawing = |snapshot, drawing| {
		sheets : List(Xlsx.TableSheet)
		sheets = [
			{
				name: "Review",
				table: snapshot.table(),
				drawings: [drawing],
			},
			{ name: "Context", table: snapshot.context() },
		]
		Xlsx.create_tables(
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
