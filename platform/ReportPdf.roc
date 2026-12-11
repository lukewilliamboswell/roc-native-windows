import pdf.Pdf
import ReportOffice

## Convert a frozen report to paginated, tagged text and numeric columns.
ReportPdf := [].{
	Error : [InvalidDocument(List(Str)), GenerationFailed, InvalidFont, InvalidMetadata, InvalidNavigation]

	write : ReportOffice.Table -> Try(List(U8), Error)
	write = |report| {
		headers = report.headings.map(|name| Pdf.header_cell(Column, [Pdf.text(name)]))
		rows = report.rows.map(
			|row| Pdf.row(
				row.map_with_index(
					|cell, i| match cell {
						Label(text) if i == 0 => Pdf.header_cell(Row, [Pdf.text(text)])
						Label(text) | Unavailable(text) | Amount(text) => Pdf.cell([Pdf.text(text)])
					},
				),
			),
		)
		table = Pdf.table({
			caption: Pdf.caption("Revision ${report.revision.to_str()}"),
			columns: report.headings.map_with_index(|_, i| { width: Share(1), align: if (i < 2) Start else End }),
			header_rows: [Pdf.row(headers)],
			body_rows: rows,
			row_split: SplitRows,
		})
		contents = [Pdf.title(report.title), table, Pdf.heading(1, "Review settings")]
			.concat(report.context.drop_first(1).map(|row| Pdf.paragraph(Str.join_with(row, " - "))))
			.concat(if (report.sources.len() > 1) [Pdf.heading(1, "Sources")].concat(report.sources.drop_first(1).map(|row| Pdf.paragraph(Str.join_with(row.keep_if(|part| !part.is_empty()), " - ")))) else [])
		doc = Pdf.document({ title: report.title, language: "en", contents })
		Pdf.to_bytes_with(doc, { page_size: if (report.page.width > report.page.height) A4Landscape else A4 }).map_err(
			|failure| match failure {
				InvalidDocument(batch) => InvalidDocument(batch.diagnostics.map(|diagnostic| Str.inspect(diagnostic.code)))
				InvalidFontResource(_) | InvalidFontSelection(_) => InvalidFont
				InvalidMetadata(_) => InvalidMetadata
				InvalidNavigation(_) => InvalidNavigation
				InternalGenerationFailure => GenerationFailed
			},
		)
	}
}
