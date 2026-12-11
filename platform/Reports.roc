import Evidence
import Format
import ReportOffice
import ReportPdf
import ReportDrawing
import Viz

## Freeze a visible table and the assumptions used to calculate it.
##
## **When to use:** Export the exact rows and order under review, even if the
## app refreshes while a user chooses where to save the file.
## **Where to start:** Call `Reports.freeze` with visible rows, then
## `Reports.csv`, `Reports.workbook` or `Reports.document` for CSV, Excel or Word.
## These functions return data. Use Files to write it.
Reports := [].{

	## Keys stay stable when the visible column header changes.
	Column := { key : Str, label : Str, unit : Str }.{
		is_eq : _
	}

	## Missing and suppressed cells have separate labels and no numeric value.
	Cell : [Number(Evidence.Decimal), Missing(Str), Suppressed, Text(Str)]

	## One cell for each visible column, in display order.
	Row := { key : Str, label : Str, values : List(Cell) }.{
		is_eq : _
	}

	## Link a visible numeric cell to an observation from Evidence.evaluate.
	Source := { row : Str, column : Str, observation : Evidence.Observation }.{
		is_eq : _
	}

	## The caller selects the fields, rows and metadata that may leave the app.
	## Include only public notes and assumptions. Source references, owners,
	## as-of times and private input keys are omitted by default.
	FreezeProps := {
		title : Str,
		revision : U64,
		columns : List(Column),
		rows : List(Row),
		filters : List(Str) ?? [],
		assumptions : List(Str) ?? [],
		notes : List(Str) ?? [],
		palette : List(U32) ?? [],
		page : { width : U32, height : U32 } ?? { width: 960, height: 540 },
		sources : List(Source) ?? [],
		provenance : [Redacted, IncludeSources] ?? Redacted,
	}.{
		is_eq : _
	}

	## An immutable, validated table. Keep this value while saving the file.
	Snapshot :: { props : FreezeProps, sources : List(List(Str)) }.{
		is_eq : _
	}

	## An error identifies a field or stable key. Text and amounts stay private.
	Error : [
		InvalidTitle,
		NoColumns,
		NoRows,
		InvalidColumn(Str),
		InvalidRow(Str),
		DuplicateColumn(Str),
		DuplicateRow(Str),
		InvalidAmount(Str),
		InvalidPage,
		InvalidPalette,
		SourceMismatch(Str),
		DuplicateSource(Str),
		InvalidText(Str),
		PackageTooLarge,
	]

	## Check row width, identity, decimal precision, source references and layout.
	## Limits are 256 columns, 100,000 rows, 500,000 cells and 32,767 UTF-8
	## bytes per text field. Palette entries are 24-bit RGB. Page size is in DIPs.
	freeze : FreezeProps -> Try(Snapshot, Error)
	freeze = |props| {
		if props.title.trim().is_empty() {
			return Err(InvalidTitle)
		}
		if props.columns.is_empty() {
			return Err(NoColumns)
		}
		if props.rows.is_empty() {
			return Err(NoRows)
		}
		if props.columns.len() > 256 or props.rows.len() > 100_000 or props.columns.len() * props.rows.len() > 500_000 {
			return Err(PackageTooLarge)
		}
		if props.page.width == 0 or props.page.height == 0 or props.page.width > 16_384 or props.page.height > 16_384 {
			return Err(InvalidPage)
		}
		if props.palette.any(|entry| entry > 0xFFFFFF) {
			return Err(InvalidPalette)
		}
		for field in [props.title].concat(props.filters).concat(props.assumptions).concat(props.notes) {
			if !is_text(field) {
				return Err(InvalidText("context"))
			}
		}
		var $columns = Dict.empty()
		for column in props.columns {
			if column.key.trim().is_empty() or column.label.trim().is_empty() or !is_text(column.key) or !is_text(header(column)) {
				return Err(InvalidColumn(column.key))
			}
			if $columns.contains(column.key) {
				return Err(DuplicateColumn(column.key))
			}
			$columns = $columns.insert(column.key, { index: $columns.len(), unit: column.unit })
		}
		var $rows = Dict.empty()
		for row in props.rows {
			if row.key.trim().is_empty() or !is_text(row.key) or !is_text(row.label) or row.values.len() != props.columns.len() {
				return Err(InvalidRow(row.key))
			}
			if $rows.contains(row.key) {
				return Err(DuplicateRow(row.key))
			}
			for cell in row.values {
				match cell {
					Number(amount) if amount.scale > 18 => return Err(InvalidAmount(row.key))
					Missing(reason) if !is_text("Missing: ${reason}") => return Err(InvalidText(row.key))
					Text(value) if !is_text(value) => return Err(InvalidText(row.key))
					_ => {}
				}
			}
			$rows = $rows.insert(row.key, row)
		}
		var $sources = Set.empty()
		var $observations = Set.empty()
		for source in props.sources {
			obs = source.observation
			measure = obs.measure
			row = $rows.get(source.row) ? |_| SourceMismatch(source.row)
			column = $columns.get(source.column) ? |_| SourceMismatch(source.column)
			match row.values.get(column.index) {
				Ok(Number(amount)) if amount == obs.amount and column.unit == measure.unit => {}
				_ => return Err(SourceMismatch(measure.key))
			}
			if $sources.contains((source.row, source.column)) or $observations.contains(measure.key) {
				return Err(DuplicateSource(measure.key))
			}
			$sources = $sources.insert((source.row, source.column))
			$observations = $observations.insert(measure.key)
			if !is_text(measure.key) or !is_text(measure.period) {
				return Err(InvalidText(measure.key))
			}
			if props.provenance == IncludeSources and (!is_text(measure.source.owner) or !is_text(measure.source.reference) or !is_text(measure.source.as_of)) {
				return Err(InvalidText(measure.key))
			}
		}
		var $public = [["Row", "Column", "Measure", "Unit", "Period", "Amount", "Basis", "Operation", "Visible inputs", "Reference", "Owner", "As of"]]
		for source in props.sources {
			obs = source.observation
			measure = obs.measure
			meta = if (props.provenance == IncludeSources) measure.source else Evidence.Source.{}
			basis = if (obs.basis == Estimated) "Estimated" else "Observed"
			operation = match measure.origin {
				Recorded(_) => "Recorded"
				Estimate(_) => "Estimate"
				Sum(_) => "Sum"
				Difference(_) => "Difference"
				Ratio(_) => "Ratio"
			}
			inputs = Evidence.inputs(measure.origin).map(|input| if ($observations.contains(input)) input else "(redacted)")
			joined = Str.join_with(inputs, ", ")
			if !is_text(joined) {
				return Err(InvalidText(measure.key))
			}
			$public = $public.append([source.row, source.column, measure.key, measure.unit, measure.period, obs.amount.to_canonical_str(), basis, operation, joined, meta.reference, meta.owner, meta.as_of])
		}
		Ok(Snapshot.({ props: { ..props, sources: [] }, sources: $public }))
	}

	## Office rejects invalid tables, unsupported chart inputs and precision loss.
	ExportError : ReportOffice.Error

	## Create an editable Excel workbook with context and source sheets.
	## Numbers with over 15 significant digits return `NumericPrecision`.
	workbook : Snapshot -> Try(List(U8), ExportError)
	workbook = |snapshot| ReportOffice.sheets(Reports.table(snapshot))

	## Native Excel chart with a backing range on the Review sheet. Every
	## measure must be numeric, share a unit and fit in 15 significant digits.
	## Missing cells stay blank. The Availability sheet records the reason.
	chart_workbook : Snapshot, [Columns, Lines] -> Try(List(U8), ExportError)
	chart_workbook = |snapshot, kind| ReportDrawing.chart(Reports.table(snapshot), kind)

	## A movable card in DIPs within the frozen page.
	Card : ReportDrawing.Card

	## Link cards by key so the spreadsheet can keep them connected when moved.
	Network : ReportDrawing.Network

	## An editable diagram beside the frozen table. Reject out-of-bounds
	## boxes and unresolved links rather than flattening them.
	diagram_workbook : Snapshot, Network -> Try(List(U8), ExportError)
	diagram_workbook = |snapshot, network| ReportDrawing.connected(Reports.table(snapshot), network)

	## Pair the editable table with an explicitly noneditable SVG illustration.
	## Supply a PNG of the same view for readers without SVG support. Both
	## the plan and the PNG must contain only data approved for export.
	preview_workbook : Snapshot, { plan : Viz.Plan, png : List(U8) } -> Try(List(U8), ExportError)
	preview_workbook = |snapshot, image| ReportDrawing.preview(Reports.table(snapshot), image)

	## PDF errors identify unsupported report content or a generation failure.
	PdfError : ReportPdf.Error

	## Write a tagged PDF with an editable source table's values, the
	## review settings and approved sources. Each A4 page follows the
	## orientation of the frozen page. Unsupported glyphs fail the export.
	pdf : Snapshot -> Try(List(U8), PdfError)
	pdf = |snapshot| ReportPdf.write(Reports.table(snapshot))

	## Write a Word brief with editable tables for the review and its sources.
	document : Snapshot -> Try(List(U8), ExportError)
	document = |snapshot| ReportOffice.document(Reports.table(snapshot))

	## CSV includes only the table, with keys in the first column. Formula-like
	## text receives a leading apostrophe. Negative amounts remain numeric.
	csv : Snapshot -> Str
	csv = |Snapshot.(frozen)| {
		props = frozen.props
		headings = ["Key", "Label"].concat(props.columns.map(|column| csv_text(header(column))))
		var $lines = [Str.join_with(headings, ",")]
		for row in props.rows {
			cells = row.values.map(
				|value| match value {
					Number(amount) => amount.to_canonical_str()
					_ => csv_text(cell_text(value))
				},
			)
			$lines = $lines.append(Str.join_with([csv_text(row.key), csv_text(row.label)].concat(cells), ","))
		}
		Str.join_with($lines, "\r\n")
	}

	## A structural view for opt-in packages. Amounts retain decimal spelling.
	## The first two columns are the key and label. Context and source rows
	## include their own headings. Private provenance never crosses this boundary.
	Table : ReportOffice.Table

	## Project one snapshot without loading an Office writer.
	table : Snapshot -> Table
	table = |Snapshot.(frozen)| {
		props = frozen.props
		{
			title: props.title,
			revision: props.revision,
			page: props.page,
			palette: props.palette,
			headings: ["Key", "Label"].concat(props.columns.map(header)),
			units: ["", ""].concat(props.columns.map(|column| column.unit)),
			rows: props.rows.map(
				|row| [Label(row.key), Label(row.label)].concat(
					row.values.map(
						|cell| match cell {
							Number(n) => Amount(n.to_canonical_str())
							Text(text) => Label(text)
							_ => Unavailable(cell_text(cell))
						},
					),
				),
			),
			context: [
				["Field", "Value"],
				["Title", props.title],
				["Revision", props.revision.to_str()],
				["Width (DIP)", props.page.width.to_str()],
				["Height (DIP)", props.page.height.to_str()],
			]
				.concat(props.filters.map(|value| ["Filter", value]))
				.concat(props.assumptions.map(|value| ["Assumption", value]))
				.concat(props.notes.map(|value| ["Note", value]))
				.concat(props.palette.map(|rgb| ["RGB", rgb.to_str()]))
				.concat(props.columns.map(|column| ["Column", column.key, column.label, column.unit])),
			sources: frozen.sources,
		}
	}

}

header : Reports.Column -> Str
header = |column| if (column.unit.is_empty()) column.label else "${column.label} (${column.unit})"

is_text : Str -> Bool
is_text = |value|
	value.count_utf8_bytes() <= 32_767
		and !value.contains("\u(FFFE)")
		and !value.contains("\u(FFFF)")
		and value.to_utf8().all(|b| b >= 32 or b == '\n' or b == '\r' or b == '\t')

cell_text : Reports.Cell -> Str
cell_text = |cell| match cell {
	Missing(reason) => "Missing: ${reason}"
	Suppressed => "Suppressed"
	Text(text) => text
	Number(amount) => amount.to_canonical_str()
}

csv_text : Str -> Str
csv_text = |raw| {
	# Spreadsheet importers may strip leading space, a byte-order mark or
	# line breaks before interpreting the first visible character.
	value = raw.trim().drop_prefix("\u(FEFF)").trim()
	guard = ["=", "+", "-", "@", "＝", "＋", "－", "＠"].any(|start| value.starts_with(start))
	Format.csv_field(if (guard) "'${raw}" else raw, { excel_formula_guard: Bool.True })
}

## Preserve exact signed decimals and handle spreadsheet text separately.
expect {
	snapshot = Reports.freeze({
		title: "Review",
		revision: 1,
		columns: [{ key: "plan", label: "Plan", unit: "USD" }, { key: "change", label: "Change", unit: "USD" }],
		rows: [
			{ key: "a", label: "  =cmd", values: [Number({ unscaled: -125, scale: 2 }), Suppressed] },
			{ key: "b", label: "South, Inc.", values: [Missing("no base"), Text("+3")] },
		],
	})
	snapshot.map_ok(Reports.csv) == Ok("Key,Label,Plan (USD),Change (USD)\r\na,'  =cmd,-1.25,Suppressed\r\nb,\"South, Inc.\",Missing: no base,'+3")
}

## Catch malformed rows, duplicate keys and invalid XML before export.
expect {
	row = Reports.Row.{ key: "east", label: "East", values: [Suppressed] }
	props = Reports.FreezeProps.{ title: "Units", revision: 1, columns: [{ key: "units", label: "Units", unit: "kg" }], rows: [row] }
	Reports.freeze({ ..props, rows: [row, row] }) == Err(DuplicateRow("east"))
		and Reports.freeze({ ..props, rows: [{ ..row, values: [] }] }) == Err(InvalidRow("east"))
		and Reports.freeze({ ..props, notes: ["bad\u(0001)"] }) == Err(InvalidText("context"))
}

## Drop provenance at freeze time. A hidden row cannot reappear via a source.
expect {
	observations = Evidence.evaluate([
		{ key: "base", label: "Base", unit: "USD", period: "Q1", origin: Estimate({ unscaled: 90, scale: 2 }) },
		{ key: "total", label: "Total", unit: "USD", period: "Q1", origin: Sum(["base"]), source: { owner: "Private" } },
	])
	match observations {
		Ok([_, observation]) => {
			props = Reports.FreezeProps.{
				title: "Forecast",
				revision: 3,
				columns: [{ key: "forecast", label: "Forecast", unit: "USD" }],
				rows: [{ key: "freight", label: "Freight", values: [Number(observation.amount)] }],
				sources: [{ row: "freight", column: "forecast", observation }],
			}
			sheet = |settings| Reports.freeze(settings).map_ok(|s| Reports.table(s).sources.last())
			sheet(props) == Ok(Ok(["freight", "forecast", "total", "USD", "Q1", "0.90", "Estimated", "Sum", "(redacted)", "", "", ""]))
				and sheet({ ..props, provenance: IncludeSources }) == Ok(Ok(["freight", "forecast", "total", "USD", "Q1", "0.90", "Estimated", "Sum", "(redacted)", "", "Private", ""]))
				and Reports.freeze({ ..props, sources: [{ row: "missing", column: "forecast", observation }] }) == Err(SourceMismatch("missing"))
		}
		_ => Bool.False
	}
}

## A tagged PDF, complete through the trailer.
expect {
	snapshot = Reports.freeze({
		title: "Q1 operating review",
		revision: 3,
		columns: [{ key: "plan", label: "Plan", unit: "USD" }, { key: "forecast", label: "Forecast", unit: "USD" }],
		rows: [{ key: "goods", label: "Cost of goods", values: [Number({ unscaled: 320, scale: 1 }), Number({ unscaled: 375, scale: 1 })] }],
		assumptions: ["No recovery"],
	})
	match snapshot {
		Ok(report) => {
			res = Reports.pdf(report)
			match res {
				Ok(bytes) => bytes.take_first(5) == "%PDF-".to_utf8() and Str.from_utf8_lossy(bytes).contains("%%EOF")
				Err(_) => Bool.False
			}
		}
		Err(_) => Bool.False
	}
}
