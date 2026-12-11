import xlsx.Xlsx
import docx.Docx
import docx.Build
import docx.Document
import zip.Zip

## Optional Office exports for frozen report tables.
##
## **When to use:** An analyst needs editable spreadsheet data or a Word brief.
## **Where to start:** Pass `Reports.table(snapshot)` to `ReportOffice.sheets` or
## `ReportOffice.document`. Write the result with the app's own save action.
ReportOffice := [].{

	## Structural boundary. Decimal strings retain their original scale.
	Table : {
		title : Str,
		revision : U64,
		palette : List(U32),
		page : { width : U32, height : U32 },
		headings : List(Str),
		units : List(Str),
		rows : List(List([Label(Str), Amount(Str), Unavailable(Str)])),
		context : List(List(Str)),
		sources : List(List(Str)),
	}

	## Fail before saving when an export cannot preserve the selected representation.
	Error : [InvalidTable, NumericPrecision(Str), IncompatibleSeries, SpreadsheetError, DocumentError, DrawingError, InvalidShape(Str), InvalidPreview]

	## Create a Word document with an editable table and source notes.
	## Word supports at most 63 columns per table.
	document : Table -> Try(List(U8), Error)
	document = |table| {
		validate(table)?
		if table.headings.len() > 63 {
			return Err(InvalidTable)
		}
		doc = Docx.new_document({}) ? |_| DocumentError
		rows = table.rows.map(
			|row| row.map(
				|value| match value {
					Label(text) | Amount(text) | Unavailable(text) => text
				},
			),
		)
		var $body = [
			Build.paragraph({ style: Heading(1) }, [Build.text(table.title, {})]),
			Build.paragraph({}, [Build.text("Revision ${table.revision.to_str()}", {})]),
			word_table([table.headings].concat(rows)),
			Build.paragraph({ style: Heading(2) }, [Build.text("Review settings", {})]),
		]
		for setting in table.context.drop_first(1) {
			$body = $body.append(Build.paragraph({}, [Build.text(Str.join_with(setting, " · "), {})]))
		}
		if table.sources.len() > 1 {
			$body = $body.append(Build.paragraph({ style: Heading(2) }, [Build.text("Sources", {})]))
			for source in table.sources.drop_first(1) {
				$body = $body.append(Build.paragraph({}, [Build.text(Str.join_with(source.keep_if(|part| !part.is_empty()), " · "), {})]))
			}
		}
		sized = Build.page_setup(doc, { orientation: if (table.page.width > table.page.height) Landscape else Portrait })
		Docx.to_bytes(Build.append(sized, $body)).map_err(|_| DocumentError)
	}

	## A plain workbook retains literal numeric cells for further calculations.
	## Reject amounts exceeding Excel's 15 significant digits.
	sheets : Table -> Try(List(U8), Error)
	sheets = |table| build_sheets(table, Literal)

	## Missing values in the backing range must remain blank on recalculate.
	chart_sheets : Table -> Try(List(U8), Error)
	chart_sheets = |table| build_sheets(table, Numeric)
}

build_sheets : ReportOffice.Table, [Literal, Numeric] -> Try(List(U8), ReportOffice.Error)
build_sheets = |table, mode| {
	var $missing = [[Text("Row"), Text("Column"), Text("Reason")]]
	validate(table)?
	var $rows = [table.headings.map(|name| Text(name))]
	for row in table.rows {
		var $cells = []
		for cell in row {
			match cell {
				Label(_) if mode == Numeric and $cells.len() >= 2 => return Err(IncompatibleSeries)
				Unavailable(text) if mode == Numeric => {
					name = table.headings.get($cells.len()) ?? crash "ReportOffice.sheets: missing heading"
					identifier = $cells.first() ?? crash "ReportOffice.sheets: missing row key"
					$missing = $missing.append([identifier, Text(name), Text(text)])
					$cells = $cells.append(Blank)
				}
				Label(text) | Unavailable(text) => {
					$cells = $cells.append(Text(text))
				}
				Amount(spelling) => {
					digits = spelling.to_utf8().keep_if(|b| b >= '0' and b <= '9')
					var $significant = 0
					var $last = 0
					for digit in digits {
						if digit != '0' or $significant > 0 {
							$significant = $significant + 1
							if digit != '0' {
								$last = $significant
							}
						}
					}
					if $last > 15 {
						name = table.headings.get($cells.len()) ?? crash "ReportOffice.sheets: missing heading"
						return Err(NumericPrecision(name))
					}
					number = Xlsx.Number.from_str(spelling) ? |_| InvalidTable
					$cells = $cells.append(Number(number))
				}
			}
		}
		$rows = $rows.append($cells)
	}
	text_rows = |rows| rows.map(|row| row.map(|value| Text(value)))
	sheets = [
		{ name: "Review", rows: $rows },
		{ name: "Context", rows: text_rows(table.context) },
		{ name: "Sources", rows: text_rows(table.sources) },
	]
	all_sheets = if ($missing.len() > 1) sheets.append({ name: "Availability", rows: $missing }) else sheets
	bytes = Xlsx.create(all_sheets) ? |_| SpreadsheetError
	Ok(bytes)
}

validate : ReportOffice.Table -> Try({}, ReportOffice.Error)
validate = |table| {
	if table.rows.is_empty() or table.headings.len() < 3 or table.headings.len() > 258 or table.units.len() != table.headings.len() or table.rows.len() > 100_000 {
		return Err(InvalidTable)
	}
	for row in table.rows {
		match row {
			[Label(_), Label(_), ..] if row.len() == table.headings.len() => {}
			_ => return Err(InvalidTable)
		}
	}
	Ok({})
}

word_table : List(List(Str)) -> Document.Block
word_table = |rows| Build.table(
	{ header_rows: 1 },
	rows.map_with_index(|row, i| row.map(|text|
		Build.cell({}, [Build.paragraph({}, [Build.text(text, { bold: if (i == 0) On else Unset })])]))),
)

sample : ReportOffice.Table
sample = {
	title: "Forecast & sales",
	revision: 42,
	page: { width: 800, height: 400 },
	palette: [0x005577, 0x118855],
	headings: ["Key", "Label", "Plan", "Forecast"],
	units: ["", "", "USD", "USD"],
	rows: [
		[Label("freight"), Label("East & <North>"), Amount("-1.20"), Amount("2.30")],
		[Label("second"), Label("=1+1"), Amount("4.50"), Unavailable("Suppressed")],
	],
	context: [["Field", "Value"], ["Filter", "Quarter 1"]],
	sources: [["Measure", "Unit"], ["freight", "USD"]],
}

## Both packages accept their editable outputs. User text stays literal.
expect {
	bytes = ReportOffice.sheets(sample) ?? []
	word = ReportOffice.document(sample) ?? []
	workbook = Xlsx.open(bytes, {})
	parts = Zip.extract(word) ?? []
	workbook.is_ok() and parts.any(|part| part.path == "word/document.xml") and Docx.parse(word).is_ok()
}

## Report amounts outside Excel's numeric precision instead of silently rounding.
expect {
	ReportOffice.sheets({ ..sample, rows: [[Label("large"), Label("Large"), Amount("1000000000000001"), Amount("0")]] }) == Err(NumericPrecision("Plan"))
}
