import pf.Reports
import pdf.Document
import pdf.Pdf
import Brief

## Compose tagged PDF blocks with repeating headers and split long rows.
PrintReview :: [].{
	table : Reports.Table -> Document.Block
	table = |report| {
		headings = Brief.headings(report)
		headers = headings.map(|name| Pdf.header_cell(Column, [Pdf.text(name)]))
		var $rows = []
		for row in report.rows {
			cells = [
				Pdf.cell([Pdf.text(row.key)]),
				Pdf.header_cell(Row, [Pdf.text(row.label)]),
			].concat(row.cells.map(|cell| Pdf.cell([Pdf.text(Reports.cell_text(cell.value))])))
			$rows = $rows.append(Pdf.row(cells))
		}
		columns = [
			{ width: Share(1), align: Start },
			{ width: Share(1), align: Start },
		].concat(report.columns.map(|column| { width: Share(1), align: if (column.unit == Unitless) Start else End }))
		Pdf.table({
			caption: Pdf.no_caption,
			footer_rows: [],
			columns,
			header_rows: [Pdf.row(headers)],
			body_rows: $rows,
			row_split: SplitRows,
		})
	}

	pdf : Reports.Snapshot -> Try(List(U8), Pdf.Error)
	pdf = |snapshot| {
		page = snapshot.page()
		sources = Brief.sources(snapshot)
		body = [
			Pdf.title(snapshot.title()),
			Pdf.paragraph("Revision ${snapshot.revision().to_str()}"),
			PrintReview.table(snapshot.table()),
			Pdf.heading(1, "Review settings"),
			PrintReview.table(snapshot.context()),
		]
		appendix = if sources.is_empty() {
			[]
		} else {
			[Pdf.heading(1, "Sources")].concat(sources.map(Pdf.paragraph))
		}
		doc = Pdf.document({
			title: snapshot.title(),
			language: "en",
			contents: body.concat(appendix),
		})
		Pdf.to_bytes_with(doc, { page_size: if (page.width > page.height) A4Landscape else A4 })
	}
}
