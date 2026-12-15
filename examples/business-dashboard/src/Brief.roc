import pf.Reports

## Display text shared by the Word and PDF briefs.
Brief :: [].{
	headings : Reports.Table -> List(Str)
	headings = |table| ["Key", "Label"].concat(table.columns.map(Reports.header))

	## A row per evidence relationship would make a 14-column table. Instead,
	## describe each relationship as a paragraph using the approved fields.
	sources : Reports.Snapshot -> List(Str)
	sources = |snapshot| match snapshot.evidence() {
		NoEvidence => []
		Evidence(table) => {
			var $lines = []
			for row in table.rows {
				parts = row.cells.map(
					|cell| {
						text = Reports.cell_text(cell.value)
						if (text.is_empty()) "" else "${cell.column} = ${text}"
					},
				)
				$lines = $lines.append(Str.join_with(parts.drop_if(Str.is_empty), " · "))
			}
			$lines
		}
	}
}
