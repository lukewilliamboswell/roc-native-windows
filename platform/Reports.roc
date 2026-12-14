import Csv
import Evidence

## Freeze the visible rows, assumptions and approved evidence before saving.
##
## **When to use:** Keep the exact values and order even if the app refreshes
## while a user chooses a file. Apply disclosure rules to keys and totals first.
## **Where to start:** Call `Reports.freeze`, then pass `snapshot.table()` to
## the app's writer or call `Reports.csv(snapshot)`. Save the result with Files.
Reports :: [].{

	## Display labels may repeat or change. Keys identify columns.
	Column : { key : Str, label : Str, unit : [Unit(Str), Unitless] }

	## A decimal is its exact signed coefficient times 10 to the negative scale.
	## A missing or withheld value has no numeric representation.
	Cell : [Number({ unscaled : I128, scale : U8 }), Text(Str), Missing(Str), Suppressed]

	## Supply exactly one cell per column in any order. Freeze binds by key.
	Row : { key : Str, label : Str, cells : List({ column : Str, value : Cell }) }

	## Structural records travel directly to independent writers. Create
	## the iterator in the task that consumes it, once per export.
	Table : { columns : List(Column), rows : Iter(Row) }

	## Link a numeric cell to an observation from Evidence.evaluate.
	Source := { row : Str, column : Str, observation : Evidence.Observation }.{
		is_eq : _
	}

	## Only include public notes, assumptions and labels. References,
	## owners and dates require explicit approval. Inputs outside the
	## visible observations stay hidden even when sharing sources.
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

	## A snapshot retains only sanitized records. Store it across the save
	## dialog and project its data, settings and evidence independently.
	Snapshot :: Frozen.{
		is_eq : _

		## Use the title captured at freeze time, even if the live report has since changed.
		title : Snapshot -> Str
		title = |Snapshot.(frozen)| frozen.title

		## Compare this revision to the live data revision before offering an export.
		revision : Snapshot -> U64
		revision = |Snapshot.(frozen)| frozen.revision

		## Width and height in DIPs.
		page : Snapshot -> { width : U32, height : U32 }
		page = |Snapshot.(frozen)| frozen.page

		## Ordered 24-bit RGB colors.
		palette : Snapshot -> List(U32)
		palette = |Snapshot.(frozen)| frozen.palette

		## Reattach column keys one row at a time in frozen order.
		table : Snapshot -> Table
		table = |Snapshot.({ columns, rows, .. })| {
			columns,
			rows: rows.iter().map(
				|row| {
					key: row.key,
					label: row.label,
					cells: row.values.map_with_index(
						|value, index| {
							column = columns.get(index) ?? crash "Snapshot.table: validated row exceeds its columns"
							{ column: column.key, value }
						},
					),
				},
			),
		}

		## A separate settings table. Revision stays literal text even
		## when the destination cannot preserve a 64-bit numeric identifier.
		context : Snapshot -> Table
		context = |Snapshot.(frozen)| {
			fields = [
				{ key: "title", label: "Title", value: Text(frozen.title) },
				{ key: "revision", label: "Revision", value: Text(frozen.revision.to_str()) },
				{ key: "width", label: "Width (DIP)", value: Number({ unscaled: frozen.page.width.to_i128(), scale: 0 }) },
				{ key: "height", label: "Height (DIP)", value: Number({ unscaled: frozen.page.height.to_i128(), scale: 0 }) },
			]
				.concat(frozen.filters.map_with_index(|text, i| { key: "filter.${i.to_str()}", label: "Filter", value: Text(text) }))
				.concat(frozen.assumptions.map_with_index(|text, i| { key: "assumption.${i.to_str()}", label: "Assumption", value: Text(text) }))
				.concat(frozen.notes.map_with_index(|text, i| { key: "note.${i.to_str()}", label: "Note", value: Text(text) }))
				.concat(frozen.palette.map_with_index(|rgb, i| { key: "rgb.${i.to_str()}", label: "RGB", value: Number({ unscaled: rgb.to_i128(), scale: 0 }) }))
				.concat(
					frozen.columns.map(
						|column| {
							key: "column.${column.key}",
							label: column.label,
							value: Text(
								match column.unit {
									Unit(name) => name
									Unitless => "Unitless"
								},
							),
						},
					),
				)
			{
				columns: [{ key: "value", label: "Value", unit: Unitless }],
				rows: fields.iter().map(|field| { key: field.key, label: field.label, cells: [{ column: "value", value: field.value }] }),
			}
		}

		## One row per operand, in calculation order. A recorded amount
		## has a single row without an input. Hidden inputs are Suppressed.
		evidence : Snapshot -> [NoEvidence, Evidence(Table)]
		evidence = |Snapshot.({ observations, relationships, .. })| {
			if observations.is_empty() {
				return NoEvidence
			}
			Evidence({
				columns: evidence_columns,
				rows: relationships.iter().map(
					|link| {
						observation = observations.get(link.index) ?? crash "Snapshot.evidence: missing frozen observation"
						evidence_row(observation, link)
					},
				),
			})
		}
	}

	## Row and column keys that identify a cell in the source report.
	Location : { row : Str, column : Str }

	## A failed freeze identifies the invalid field or key without including cell text or amounts.
	Error : [
		InvalidTitle,
		NoColumns,
		NoRows,
		InvalidColumn(Str),
		InvalidRow(Str),
		DuplicateColumn(Str),
		DuplicateRow(Str),
		DuplicateCell(Location),
		UnknownColumn(Location),
		MissingCell(Location),
		InvalidAmount(Str),
		InvalidPage,
		InvalidPalette,
		SourceMismatch(Str),
		DuplicateSource(Str),
		InvalidText(Str),
		PackageTooLarge,
	]

	## Limits are 256 columns, 100,000 rows, 500,000 cells and 32,767 UTF-8
	## bytes per text field. Scales range from 0 through 18. A supplied
	## observation must match the exact amount, scale and unit of its cell.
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
			if column.key.trim().is_empty() or column.label.trim().is_empty() or !is_text("column.${column.key}") or !is_text(Reports.header(column)) {
				return Err(InvalidColumn(column.key))
			}
			match column.unit {
				Unit(name) if name.trim().is_empty() => return Err(InvalidColumn(column.key))
				_ => {}
			}
			if $columns.contains(column.key) {
				return Err(DuplicateColumn(column.key))
			}
			$columns = $columns.insert(column.key, { index: $columns.len(), unit: column.unit })
		}
		var $indices = Dict.empty()
		var $rows = List.with_capacity(props.rows.len())
		for row in props.rows {
			if row.key.trim().is_empty() or !is_text(row.key) or !is_text(row.label) {
				return Err(InvalidRow(row.key))
			}
			if $indices.contains(row.key) {
				return Err(DuplicateRow(row.key))
			}
			var $by_column = Dict.empty()
			for cell in row.cells {
				at = { row: row.key, column: cell.column }
				if !$columns.contains(cell.column) {
					return Err(UnknownColumn(at))
				}
				if $by_column.contains(cell.column) {
					return Err(DuplicateCell(at))
				}
				match cell.value {
					Number(amount) if amount.scale > 18 => return Err(InvalidAmount(row.key))
					Missing(reason) if !is_text("Missing: ${reason}") => return Err(InvalidText(row.key))
					Text(value) if !is_text(value) => return Err(InvalidText(row.key))
					_ => {}
				}
				$by_column = $by_column.insert(cell.column, cell.value)
			}
			var $values = List.with_capacity(props.columns.len())
			for column in props.columns {
				value = $by_column.get(column.key) ? |_| MissingCell({ row: row.key, column: column.key })
				$values = $values.append(value)
			}
			$indices = $indices.insert(row.key, $rows.len())
			$rows = $rows.append({ key: row.key, label: row.label, values: $values })
		}
		var $sources = Set.empty()
		var $visible = Set.empty()
		for source in props.sources {
			observation = source.observation
			measure = observation.measure
			index = $indices.get(source.row) ? |_| SourceMismatch(source.row)
			row = $rows.get(index) ?? crash "Reports.freeze: missing indexed row"
			column = $columns.get(source.column) ? |_| SourceMismatch(source.column)
			match row.values.get(column.index) {
				Ok(Number(amount)) if amount.unscaled == observation.amount.unscaled and amount.scale == observation.amount.scale and column.unit == Unit(measure.unit) => {}
				_ => return Err(SourceMismatch(measure.key))
			}
			location = { row: source.row, column: source.column }
			if $sources.contains(location) or $visible.contains(measure.key) {
				return Err(DuplicateSource(measure.key))
			}
			$sources = $sources.insert(location)
			$visible = $visible.insert(measure.key)
			if measure.key.trim().is_empty() or measure.period.trim().is_empty() or !is_text(measure.key) or !is_text(measure.period) {
				return Err(InvalidText(measure.key))
			}
			if props.provenance == IncludeSources and (!is_text(measure.source.owner) or !is_text(measure.source.reference) or !is_text(measure.source.as_of)) {
				return Err(InvalidText(measure.key))
			}
		}

		# Sanitize before storage. The complete observation contains the raw
		# origin expression, including keys the caller may have filtered out.
		var $approved = List.with_capacity(props.sources.len())
		var $links = []
		for source in props.sources {
			observation = source.observation
			measure = observation.measure
			meta = match props.provenance {
				IncludeSources => Approved(measure.source)
				Redacted => Redacted
			}
			operation = match measure.origin {
				Recorded(_) => "Recorded"
				Estimate(_) => "Estimate"
				Sum(_) => "Sum"
				Difference(_) => "Difference"
				Ratio(_) => "Ratio"
			}
			index = $approved.len()
			inputs = Evidence.inputs(measure.origin)
			if inputs.is_empty() {
				$links = $links.append({ index, slot: 0, input: RecordedValue })
			}
			var $slot = 0.U64
			for input in inputs {
				visible = if ($visible.contains(input)) Visible(input) else Hidden
				$slot = $slot + 1
				$links = $links.append({ index, slot: $slot, input: visible })
			}
			$approved = $approved.append({
				row: source.row,
				column: source.column,
				key: measure.key,
				unit: measure.unit,
				period: measure.period,
				amount: observation.amount,
				basis: observation.basis,
				operation,
				meta,
			})
		}
		Ok(
			Snapshot.(
				{
					title: props.title,
					revision: props.revision,
					page: props.page,
					palette: props.palette,
					filters: props.filters,
					assumptions: props.assumptions,
					notes: props.notes,
					columns: props.columns,
					rows: $rows,
					observations: $approved,
					relationships: $links,
				},
			),
		)
	}

	## Include the unit exactly once in display headings.
	header : Column -> Str
	header = |column| match column.unit {
		Unit(name) => "${column.label} (${name})"
		Unitless => column.label
	}

	## Canonical display text for documents. Spreadsheet adapters should
	## retain the original cell tags and write numbers as numeric cells.
	cell_text : Cell -> Str
	cell_text = |cell| match cell {
		Missing(reason) => "Missing: ${reason}"
		Suppressed => "Suppressed"
		Text(text) => text
		Number(amount) => Evidence.Decimal.{ unscaled: amount.unscaled, scale: amount.scale }.to_canonical_str()
	}

	## CSV includes only the table, with keys in the first column. Formula-like
	## text receives a leading apostrophe. Negative amounts remain numeric.
	csv : Snapshot -> Str
	csv = |Snapshot.(frozen)| {
		headings = ["Key", "Label"].concat(frozen.columns.map(|column| csv_text(Reports.header(column))))
		var $lines = [Str.join_with(headings, ",")]
		for row in frozen.rows {
			cells = row.values.map(
				|value| match value {
					Number(_) => Reports.cell_text(value)
					_ => csv_text(Reports.cell_text(value))
				},
			)
			$lines = $lines.append(Str.join_with([csv_text(row.key), csv_text(row.label)].concat(cells), ","))
		}
		Str.join_with($lines, "\r\n")
	}
}

Frozen : {
	title : Str,
	revision : U64,
	page : { width : U32, height : U32 },
	palette : List(U32),
	filters : List(Str),
	assumptions : List(Str),
	notes : List(Str),
	columns : List(Reports.Column),
	rows : List({ key : Str, label : Str, values : List(Reports.Cell) }),
	observations : List(PublicObservation),
	relationships : List(Relationship),
}

PublicObservation : {
	row : Str,
	column : Str,
	key : Str,
	unit : Str,
	period : Str,
	amount : Evidence.Decimal,
	basis : [Observed, Estimated],
	operation : Str,
	meta : [Approved(Evidence.Source), Redacted],
}

Relationship : { index : U64, slot : U64, input : [RecordedValue, Visible(Str), Hidden] }

evidence_columns : List(Reports.Column)
evidence_columns = [
	{ key: "row", label: "Row", unit: Unitless },
	{ key: "column", label: "Column", unit: Unitless },
	{ key: "measure", label: "Measure", unit: Unitless },
	{ key: "unit", label: "Unit", unit: Unitless },
	{ key: "period", label: "Period", unit: Unitless },
	{ key: "amount", label: "Amount", unit: Unitless },
	{ key: "basis", label: "Basis", unit: Unitless },
	{ key: "operation", label: "Operation", unit: Unitless },
	{ key: "input", label: "Input", unit: Unitless },
	{ key: "reference", label: "Reference", unit: Unitless },
	{ key: "owner", label: "Owner", unit: Unitless },
	{ key: "as_of", label: "As of", unit: Unitless },
]

evidence_row : PublicObservation, Relationship -> Reports.Row
evidence_row = |observation, link| {
	meta = match observation.meta {
		Approved(source) => { reference: Text(source.reference), owner: Text(source.owner), as_of: Text(source.as_of) }
		Redacted => { reference: Suppressed, owner: Suppressed, as_of: Suppressed }
	}
	input = match link.input {
		RecordedValue => Text("")
		Visible(key) => Text(key)
		Hidden => Suppressed
	}
	{
		key: "${link.index.to_str()}.${link.slot.to_str()}",
		label: observation.key,
		cells: [
			{ column: "row", value: Text(observation.row) },
			{ column: "column", value: Text(observation.column) },
			{ column: "measure", value: Text(observation.key) },
			{ column: "unit", value: Text(observation.unit) },
			{ column: "period", value: Text(observation.period) },
			{ column: "amount", value: Number({ unscaled: observation.amount.unscaled, scale: observation.amount.scale }) },
			{ column: "basis", value: Text(if (observation.basis == Estimated) "Estimated" else "Observed") },
			{ column: "operation", value: Text(observation.operation) },
			{ column: "input", value: input },
			{ column: "reference", value: meta.reference },
			{ column: "owner", value: meta.owner },
			{ column: "as_of", value: meta.as_of },
		],
	}
}

is_text : Str -> Bool
is_text = |value|
	value.count_utf8_bytes() <= 32_767
		and !value.contains("\u(FFFE)")
		and !value.contains("\u(FFFF)")
		and value.to_utf8().all(|b| b >= 32 or b == '\n' or b == '\r' or b == '\t')

csv_text : Str -> Str
csv_text = |raw| {
	# Spreadsheet importers may trim leading space, a byte-order mark
	# or line breaks before interpreting the first visible character.
	value = raw.trim().drop_prefix("\u(FEFF)").trim()
	guard = ["=", "+", "-", "@", "＝", "＋", "－", "＠"].any(|start| value.starts_with(start))
	Csv.field(if (guard) "'${raw}" else raw, { delimiter: ",", guard: Guard })
}

ordered_review : Reports.FreezeProps
ordered_review = Reports.FreezeProps.{
	title: "Q2 costs",
	revision: U64.highest,
	columns: [
		{ key: "plan", label: "Q2", unit: Unit("USD") },
		{ key: "change", label: "Q2", unit: Unit("USD") },
	],
	rows: [
		{
			key: "a",
			label: "  =cmd",
			cells: [
				{ column: "change", value: Suppressed },
				{ column: "plan", value: Number({ unscaled: -125, scale: 2 }) },
			],
		},
		{
			key: "b",
			label: "South, Inc.",
			cells: [
				{ column: "plan", value: Missing("no base") },
				{ column: "change", value: Text("+3") },
			],
		},
	],
	filters: ["Q2"],
	assumptions: ["No recovery"],
	notes: ["Internal"],
	palette: [0x112233],
}

## Preserve signed decimals and quote text that could become a spreadsheet formula.
expect {
	snapshot = Reports.freeze(ordered_review)?
	Reports.csv(snapshot) == "Key,Label,Q2 (USD),Q2 (USD)\r\na,'  =cmd,-1.25,Suppressed\r\nb,\"South, Inc.\",Missing: no base,'+3"
}

## Match a column by key even when labels repeat and the cells arrive out of order.
expect {
	snapshot = Reports.freeze(ordered_review)?
	table = snapshot.table()
	var $rows = []
	for row in table.rows {
		$rows = $rows.append(row)
	}
	match $rows {
		[first, second] => {
			actual = { first: first.cells, second: second.cells }
			actual == {
				first: [
					{ column: "plan", value: Number({ unscaled: -125, scale: 2 }) },
					{ column: "change", value: Suppressed },
				],
				second: [
					{ column: "plan", value: Missing("no base") },
					{ column: "change", value: Text("+3") },
				],
			}
		}
		_ => Bool.False
	}
}

## Settings retain exact identifiers, page size, palette and the approved notes.
expect {
	snapshot = Reports.freeze(ordered_review)?
	var $fields = Dict.empty()
	for row in snapshot.context().rows {
		match row.cells {
			[{ column: "value", value }] => {
				$fields = $fields.insert(row.key, Reports.cell_text(value))
			}
			_ => crash "Reports.context: expected one value per setting"
		}
	}
	$fields == Dict.from_list([
		("title", snapshot.title()),
		("revision", snapshot.revision().to_str()),
		("width", snapshot.page().width.to_str()),
		("height", snapshot.page().height.to_str()),
		("rgb.0", snapshot.palette().first()?.to_str()),
		("filter.0", "Q2"),
		("assumption.0", "No recovery"),
		("note.0", "Internal"),
		("column.plan", "USD"),
		("column.change", "USD"),
	])
}

## A review with no observations has no evidence appendix.
expect {
	snapshot = Reports.freeze(ordered_review)?
	match snapshot.evidence() {
		NoEvidence => Bool.True
		Evidence(_) => Bool.False
	}
}

## A malformed row cannot silently supply a missing value.
expect {
	row = ordered_review.rows.first()?
	Reports.freeze({ ..ordered_review, rows: [{ ..row, cells: row.cells.drop_first(1) }] }) == Err(MissingCell({ row: "a", column: "change" }))
}

## A duplicate key cannot overwrite a suppressed value.
expect {
	row = ordered_review.rows.first()?
	cells = row.cells.append({ column: "change", value: Text("Visible") })
	Reports.freeze({ ..ordered_review, rows: [{ ..row, cells }] }) == Err(DuplicateCell({ row: "a", column: "change" }))
}

## A column removed from the review cannot return in an exported row.
expect {
	row = ordered_review.rows.first()?
	cells = row.cells.append({ column: "hidden", value: Text("Private") })
	Reports.freeze({ ..ordered_review, rows: [{ ..row, cells }] }) == Err(UnknownColumn({ row: "a", column: "hidden" }))
}

## A repeated row identity prevents an ambiguous attachment.
expect {
	row = ordered_review.rows.first()?
	Reports.freeze({ ..ordered_review, rows: [row, row] }) == Err(DuplicateRow("a"))
}

## Reject a duplicate heading key even if the headings look different.
expect {
	column = ordered_review.columns.first()?
	Reports.freeze({ ..ordered_review, columns: [column, { ..column, label: "Q3" }] }) == Err(DuplicateColumn("plan"))
}

## Retain the platform bounds on source text, even for settings.
expect Reports.freeze({ ..ordered_review, notes: ["bad\u(0001)"] }) == Err(InvalidText("context"))

## Never round an invalid decimal into the approved data.
expect {
	row = ordered_review.rows.first()?
	cells = [{ column: "plan", value: Number({ unscaled: 1, scale: 19 }) }]
	Reports.freeze({ ..ordered_review, rows: [{ ..row, cells }] }) == Err(InvalidAmount(row.key))
}

## A number retains its coefficient and scale, including a final zero.
expect Reports.cell_text(Number({ unscaled: 660, scale: 2 })) == "6.60"

## A unitless column needs no suffix.
expect Reports.header({ key: "owner", label: "Owner", unit: Unitless }) == "Owner"

## Formula guards also cover whitespace, a byte-order mark and wide triggers.
expect csv_text(" \u(FEFF) ＝2") == "' \u(FEFF) ＝2"

## One visible input contains punctuation. Neither a hidden operand nor its
## owner's details may be retained in a redacted snapshot.
expect {
	observations = Evidence.evaluate([
		{ key: "base, plan", label: "Plan", unit: "USD", period: "Q1", origin: Recorded({ unscaled: 80, scale: 2 }) },
		{ key: "hidden", label: "Other", unit: "USD", period: "Q1", origin: Estimate({ unscaled: 10, scale: 2 }) },
		{ key: "total", label: "Total", unit: "USD", period: "Q1", origin: Sum(["base, plan", "hidden"]), source: { owner: "Private", reference: "Invoice", as_of: "Friday" } },
	])?
	base = observations.first()?
	total = observations.last()?
	props = Reports.FreezeProps.{
		title: "Forecast",
		revision: 3,
		columns: [{ key: "cost", label: "Cost", unit: Unit("USD") }],
		rows: [
			{ key: "freight", label: "Freight", cells: [{ column: "cost", value: Number({ unscaled: 90, scale: 2 }) }] },
			{ key: "baseline", label: "Baseline", cells: [{ column: "cost", value: Number({ unscaled: 80, scale: 2 }) }] },
		],
		sources: [
			{ row: "freight", column: "cost", observation: total },
			{ row: "baseline", column: "cost", observation: base },
		],
	}
	redacted = Reports.freeze(props)?
	shared = Reports.freeze({ ..props, provenance: IncludeSources })?
	projected = |snapshot| match snapshot.evidence() {
		NoEvidence => []
		Evidence(table) => {
			var $rows = []
			for row in table.rows {
				if row.label == "total" {
					$rows = $rows.append(
						row.cells.keep_if(|cell| ["input", "owner", "reference", "as_of"].contains(cell.column)).map(|cell| cell.value),
					)
				}
			}
			$rows
		}
	}
	{ redacted: projected(redacted), shared: projected(shared) } == {
		redacted: [
			[Text("base, plan"), Suppressed, Suppressed, Suppressed],
			[Suppressed, Suppressed, Suppressed, Suppressed],
		],
		shared: [
			[Text("base, plan"), Text("Invoice"), Text("Private"), Text("Friday")],
			[Suppressed, Text("Invoice"), Text("Private"), Text("Friday")],
		],
	}
}

## Reject a source with the right number of cents but the wrong currency.
expect {
	observations = Evidence.evaluate([
		{ key: "cost", label: "Cost", unit: "EUR", period: "Q2", origin: Recorded({ unscaled: -125, scale: 2 }) },
	])?
	source = Reports.Source.{ row: "a", column: "plan", observation: observations.first()? }
	Reports.freeze({ ..ordered_review, sources: [source] }) == Err(SourceMismatch("cost"))
}
