import pf.Reports
import docx.Build
import docx.Document
import docx.Docx
import Brief

## Compose editable Word blocks from the selected drivers and their context.
Word :: [].{
	table : Reports.Table -> Try(Document.Block, [TooManyWordColumns])
	table = |report| {
		headings = Brief.headings(report)
		if headings.len() > 63 {
			return Err(TooManyWordColumns)
		}
		header = headings.map(|title| Build.cell({}, [Build.paragraph({}, [Build.text(title, { bold: On })])]))
		var $rows = [header]
		for row in report.rows {
			values = [row.key, row.label].concat(row.cells.map(|cell| Reports.cell_text(cell.value)))
			$rows = $rows.append(values.map(|text| Build.cell({}, [Build.paragraph({}, [Build.text(text, {})])])))
		}
		Ok(Build.table({ header_rows: 1 }, $rows))
	}

	document : Reports.Snapshot -> Try(List(U8), _)
	document = |snapshot| {
		doc = Docx.new_document({})?
		page = snapshot.page()
		setup = Build.page_setup(doc, { orientation: if (page.width > page.height) Landscape else Portrait })
		sources = Brief.sources(snapshot)
		body = [
			Build.paragraph({ style: Heading(1) }, [Build.text(snapshot.title(), {})]),
			Build.paragraph({}, [Build.text("Revision ${snapshot.revision().to_str()}", {})]),
			Word.table(snapshot.table())?,
			Build.paragraph({ style: Heading(2) }, [Build.text("Review settings", {})]),
			Word.table(snapshot.context())?,
		]
		appendix = if sources.is_empty() {
			[]
		} else {
			[Build.paragraph({ style: Heading(2) }, [Build.text("Sources", {})])]
				.concat(sources.map(|line| Build.paragraph({}, [Build.text(line, {})])))
		}
		bytes = Docx.to_bytes(Build.append(setup, body.concat(appendix)))?
		Ok(bytes)
	}
}

## Word's 63-column limit includes the key and label.
expect {
	var $columns = []
	for index in 0.U64..<62 {
		$columns = $columns.append({ key: index.to_str(), label: "Amount", unit: Unitless })
	}
	match Word.table({ columns: $columns, rows: [].iter() }) {
		Err(TooManyWordColumns) => Bool.True
		_ => Bool.False
	}
}
