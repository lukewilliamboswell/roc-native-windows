# Adapted from roc-xlsx's table authoring code for the released workbook API.
# SPDX-License-Identifier: Apache-2.0
import xlsx.Xlsx
import zip.Zip
import TableDrawing

## Adapt the example's keyed tables to roc-xlsx 0.3.0-rc1.
## Replace this module and TableDrawing with the native table API once released.
Workbook :: [].{

	## A structural table with unique keys and values in column order.
	## Recreate its row iterator for each export. No platform types are required.
	Table : TableDrawing.Table
	TableColumn : TableDrawing.Column
	TableRow : TableDrawing.Row
	TableCell : TableDrawing.Cell
	Drawing : TableDrawing.Drawing
	ChartProps : TableDrawing.Chart
	DiagramProps : TableDrawing.Diagram
	PreviewProps : TableDrawing.Preview
	TableSheet := { name : Str, table : Table, drawings : List(Drawing) ?? [] }

	## Series are column keys. The first two worksheet columns hold row
	## keys and labels. Labels are the category axis.
	chart : ChartProps -> Drawing
	chart = TableDrawing.chart

	## Connect movable rectangular cards by key. All dimensions are DIPs.
	diagram : DiagramProps -> Drawing
	diagram = TableDrawing.diagram

	## Embed an SVG preview and its PNG fallback with the same description.
	## The caller supplies matching images from a trusted renderer.
	preview : PreviewProps -> Drawing
	preview = TableDrawing.preview

	Location : { sheet : Str, row : Str, column : Str }
	CreateTablesError : [
		SheetError(Xlsx.CreateError),
		InvalidPackage(Str),
		DrawingError({ sheet : Str, problem : TableDrawing.Error }),
		InvalidColumns(Str),
		InvalidColumn({ sheet : Str, column : Str }),
		InvalidRow({ sheet : Str, row : Str }),
		NoRows(Str),
		WrongColumn(Location),
		NumericPrecision(Location),
		InvalidScale(Location),
	]

	## Write editable worksheets and optional drawings. Decimal values have
	## at most 15 significant digits and scale 0 through 18. Gaps stay blank
	## with their reasons on an additional Availability sheet.
	create_tables : List(TableSheet) -> Try(List(U8), CreateTablesError)
	create_tables = |sheets| {
		var $tabs = []
		var $sheets_with_drawings = Set.empty()
		var $parts = []
		var $types = []
		var $serial = 1.U64
		var $gaps = [[Text("Sheet"), Text("Row"), Text("Column"), Text("State"), Text("Reason")]]
		var $index = 0.U64
		for sheet in sheets {
			$index = $index + 1
			number = $index.to_str()
			columns = sheet.table.columns
			if columns.is_empty() or columns.len() > 16382 {
				return Err(InvalidColumns(sheet.name))
			}
			var $keys = Set.empty()
			for column in columns {
				if column.key.trim().is_empty() or $keys.contains(column.key) {
					return Err(InvalidColumn({ sheet: sheet.name, column: column.key }))
				}
				$keys = $keys.insert(column.key)
			}
			var $seen = Set.empty()
			var $rows = [[Text("Key"), Text("Label")].concat(columns.map(|column| Text(TableDrawing.heading(column))))]
			var $bound = []
			for row in sheet.table.rows {
				if row.key.trim().is_empty() or $seen.contains(row.key) or row.cells.len() != columns.len() {
					return Err(InvalidRow({ sheet: sheet.name, row: row.key }))
				}
				if $rows.len() >= 1048576 {
					return Err(SheetError(UnwritableRow({ sheet: sheet.name, number: $rows.len() + 1, reason: Number })))
				}
				$seen = $seen.insert(row.key)
				var $cells = [Text(row.key), Text(row.label)]
				var $values = []
				for cell in row.cells {
					expected = columns.get($cells.len() - 2) ?? crash "Workbook.create_tables: validated row width"
					at = { sheet: sheet.name, row: row.key, column: expected.key }
					if cell.column != expected.key {
						return Err(WrongColumn(at))
					}
					value : Xlsx.Value
					value = match cell.value {
						Text(text) => Text(text)
						Number(amount) => {
							if amount.scale > 18 {
								return Err(InvalidScale(at))
							}
							spelling = table_number(amount) ? |_| NumericPrecision(at)
							Number(Xlsx.Number.from_str(spelling) ? |_| NumericPrecision(at))
						}
						Missing(_) | Suppressed => {
							status = match cell.value {
								Missing(reason) => { name: "Missing", reason }
								_ => { name: "Suppressed", reason: "" }
							}
							$gaps = $gaps.append([Text(sheet.name), Text(row.key), Text(cell.column), Text(status.name), Text(status.reason)])
							Blank
						}
					}
					if !sheet.drawings.is_empty() {
						datum = match value {
							Text(text) => Label(text)
							Number(amount) => Amount(amount.to_str())
							Blank => Gap
							_ => crash "Workbook.create_tables: table only contains text, numbers or gaps"
						}
						$values = $values.append(datum)
					}
					$cells = $cells.append(value)
				}
				if !sheet.drawings.is_empty() {
					$bound = $bound.append({ key: row.key, label: row.label, values: $values })
				}
				$rows = $rows.append($cells)
			}
			if $seen.is_empty() {
				return Err(NoRows(sheet.name))
			}
			$tabs = $tabs.append({ name: sheet.name, rows: $rows })
			if !sheet.drawings.is_empty() {
				$sheets_with_drawings = $sheets_with_drawings.insert("xl/worksheets/sheet${number}.xml")
				result = TableDrawing.parts(
					{ name: sheet.name, columns, rows: $bound },
					{ drawings: sheet.drawings, number, next: $serial },
				) ? |problem| DrawingError({ sheet: sheet.name, problem })
				$parts = $parts.concat(result.parts)
				$types = $types.concat(result.types)
				$serial = result.next
			}
		}
		if $gaps.len() > 1 {
			$tabs = $tabs.append({ name: "Availability", rows: $gaps })
		}
		bytes = Xlsx.create($tabs) ? SheetError
		if $sheets_with_drawings.is_empty() {
			return Ok(bytes)
		}
		attach(bytes, { sheets_with_drawings: $sheets_with_drawings, types: Str.join_with($types, ""), parts: $parts })
	}
}

# Only extend the archive just produced by Xlsx.create. Check the expected
# part names and closing tags before adding drawing relationships.
attach : List(U8), { sheets_with_drawings : Set(Str), types : Str, parts : List(Zip.ZipEntry) } -> Try(List(U8), Workbook.CreateTablesError)
attach = |bytes, { sheets_with_drawings, types, parts }| {
	entries = Zip.extract(bytes) ? |_| InvalidPackage("Could not read the new workbook")
	var $pending = sheets_with_drawings.insert("[Content_Types].xml")
	var $out = []
	for entry in entries {
		path = entry.path
		if !$pending.contains(path) {
			$out = $out.append(entry)
		} else {
			text = Str.from_utf8(entry.content) ? |_| InvalidPackage(path)
			drawing = "<drawing xmlns:r='http://schemas.openxmlformats.org/officeDocument/2006/relationships' r:id='rId1'/>"
			{ closing, addition } = if path == "[Content_Types].xml" {
				{ closing: "</Types>", addition: types }
			} else {
				{ closing: "</worksheet>", addition: drawing }
			}
			if !text.ends_with(closing) {
				return Err(InvalidPackage(path))
			}
			content = "${text.drop_suffix(closing)}${addition}${closing}".to_utf8()
			$out = $out.append({ path, content })
			$pending = $pending.remove(path)
		}
	}
	if !$pending.is_empty() {
		return Err(InvalidPackage("Missing worksheet or content types"))
	}
	Zip.create($out.concat(parts), None).map_err(|_| InvalidPackage("Could not package workbook drawings"))
}

# Exact decimal spelling. Neither negation nor a floating point conversion
# is needed, including at the lower end of the signed integer range.
table_number : { unscaled : I128, scale : U8 } -> Try(Str, [Precision])
table_number = |{ unscaled, scale }| {
	var $significant = unscaled
	while $significant != 0 and $significant % 10 == 0 {
		$significant = $significant // 10
	}
	if $significant <= -1_000_000_000_000_000 or $significant >= 1_000_000_000_000_000 {
		return Err(Precision)
	}
	spelling = unscaled.to_str()
	if scale == 0 {
		return Ok(spelling)
	}
	sign = if (unscaled < 0) "-" else ""
	digits = spelling.drop_prefix("-").to_utf8()
	width = scale.to_u64()
	if digits.len() <= width {
		padding = Str.repeat("0", width - digits.len())
		return Ok("${sign}0.${padding}${spelling.drop_prefix("-")}")
	}
	cut = digits.len() - width
	integral = Str.from_utf8(digits.take_first(cut)) ?? crash "table_number: signed integer digits"
	fractional = Str.from_utf8(digits.drop_first(cut)) ?? crash "table_number: signed integer digits"
	Ok("${sign}${integral}.${fractional}")
}

## Bind by key even when labels repeat. Leave missing cells blank and
## include their original reason in the Availability sheet.
expect {
	table : Workbook.Table
	table = {
		columns: [
			{ key: "plan", label: "Q2", unit: Unit("USD") },
			{ key: "actual", label: "Q2", unit: Unit("USD") },
		],
		rows: [
			{
				key: "freight",
				label: "East & North",
				cells: [
					{ column: "plan", value: Missing("Invoice") },
					{ column: "actual", value: Number({ unscaled: -660, scale: 2 }) },
				],
			},
		].iter(),
	}
	bytes = Workbook.create_tables([{ name: "Review", table, drawings: [Workbook.chart({ series: ["actual"] })] }])?
	book = Xlsx.open(bytes, {})?
	availability = book.sheet("Availability")?.read_rows()?
	entries = Zip.extract(bytes)?
	part = entries.find_first(|entry| entry.path == "xl/charts/chart1.xml")?
	chart = Str.from_utf8(part.content)?
	chart.contains("Review!$D$2") and chart.contains("<c:v>-6.60</c:v>") and availability.len() == 2
}

## Reject values that exceed Excel's significant digit limit.
expect table_number({ unscaled: 9007199254740993, scale: 0 }) == Err(Precision)
