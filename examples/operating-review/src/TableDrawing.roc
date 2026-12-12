# Adapted from roc-xlsx's table authoring code for the released workbook API.
# SPDX-License-Identifier: Apache-2.0
## Internal worksheet authoring. A drawing captures one renderer, so an
## application only references the encoders it constructs.
import xml.Node
import xml.Element
import xml.Document

TableDrawing :: [].{
	Column : { key : Str, label : Str, unit : [Unit(Str), Unitless] }
	Cell : [Number({ unscaled : I128, scale : U8 }), Text(Str), Missing(Str), Suppressed]
	Row : { key : Str, label : Str, cells : List({ column : Str, value : Cell }) }
	Table : { columns : List(Column), rows : Iter(Row) }
	Page : { width : U32, height : U32 }
	Card : { key : Str, label : Str, x : U32, y : U32, width : U32, height : U32 }
	Diagram : { page : Page, cards : List(Card), links : List({ from : Str, to : Str }) }
	Chart := { series : List(Str), kind : [Columns, Lines] ?? Columns, page : Page ?? { width: 960, height: 540 } }
	Preview := { svg : Str, png : List(U8), description : Str, page : Page ?? { width: 960, height: 540 } }
	Error : [
		InvalidDrawing(Str),
		InvalidPreview(Str),
		InvalidCard(Str),
		InvalidConnection({ from : Str, to : Str }),
		InvalidSeriesCount(Str),
		UnknownSeries(Str),
		DuplicateSeries(Str),
		MixedUnits(Str),
		NonNumeric({ sheet : Str, row : Str, column : Str }),
		InvalidDrawingText(Str),
	]
	Part : { path : Str, content : List(U8) }
	Datum : [Amount(Str), Label(Str), Gap]
	BoundRow : { key : Str, label : Str, values : List(Datum) }
	Sheet : { name : Str, columns : List(Column), rows : List(BoundRow) }
	Drawing :: { render : Input -> Try(Rendered, Error), page : Page }
	chart : Chart -> Drawing
	chart = |props| Drawing.({ page: props.page, render: |input| chart_parts(input, props) })
	diagram : Diagram -> Drawing
	diagram = |props| Drawing.({ page: props.page, render: |input| diagram_parts(input, props) })
	preview : Preview -> Drawing
	preview = |props| Drawing.({ page: props.page, render: |input| image_parts(input, props) })

	heading : Column -> Str
	heading = |column| match column.unit {
		Unit(unit) => "${column.label} (${unit})"
		Unitless => column.label
	}

	parts : Sheet, { drawings : List(Drawing), number : Str, next : U64 } -> Try({ parts : List(Part), types : List(Str), next : U64 }, Error)
	parts = |sheet, { drawings, number, next }| {
		var $anchors = []
		var $parts = []
		var $types = []
		var $links = []
		var $offset = 0.U64
		var $serial = next
		for Drawing.({ render, page }) in drawings {
			if page.width == 0 or page.height == 0 or page.width > 16384 or page.height > 16384 or $offset > 1000000 {
				return Err(InvalidDrawing(sheet.name))
			}
			result = render({
				sheet,
				offset: $offset,
				first: $anchors.len() + 1,
				serial: $serial.to_str(),
			})?
			$anchors = $anchors.concat(result.anchors)
			$links = $links.concat(result.links)
			$types = $types.concat(result.types)
			$parts = $parts.concat(result.parts)
			$serial = $serial + 1
			$offset = $offset + page.height.to_u64() + 16
		}
		drawing = "drawing${number}.xml"
		target = "xl/drawings/${drawing}"
		body = xml({
			tag: "xdr:wsDr",
			attributes: Dict.from_list([("xmlns:xdr", drawing_ns), ("xmlns:a", art_ns), ("xmlns:r", office_ns)]),
			children: $anchors,
		})?
		$parts = $parts.append({ path: target, content: body })
		$types = $types.append(override({ path: target, mime: "application/vnd.openxmlformats-officedocument.drawing+xml" }))
		sheet_links = relationships([relationship({ id: "rId1", kind: "drawing", target: "../drawings/${drawing}" })])?
		$parts = $parts.append({ path: "xl/worksheets/_rels/sheet${number}.xml.rels", content: sheet_links })
		if !$links.is_empty() {
			$parts = $parts.append({ path: "xl/drawings/_rels/${drawing}.rels", content: relationships($links)? })
		}
		Ok({ parts: $parts, types: $types, next: $serial })
	}
}

Input : { sheet : TableDrawing.Sheet, offset : U64, first : U64, serial : Str }

Rendered : { anchors : List(Node), links : List(Node), types : List(Str), parts : List(TableDrawing.Part) }

drawing_ns = "http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing"

art_ns = "http://schemas.openxmlformats.org/drawingml/2006/main"

chart_ns = "http://schemas.openxmlformats.org/drawingml/2006/chart"

office_ns = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

xml : { tag : Str, attributes : Dict(Str, Str), children : List(Node) } -> Try(List(U8), TableDrawing.Error)
xml = |{ tag, attributes, children }| {
	root = Element.new(tag, attributes, children) ? |_| InvalidDrawingText(tag)
	Ok(Document.render(root).to_utf8())
}

branch : Str, List(Node) -> Node
branch = |tag, children| Node.element(tag, Dict.empty(), children)

attr : Str, List((Str, Str)) -> Node
attr = |tag, fields| Node.element(tag, Dict.from_list(fields), [])

val : { tag : Str, value : Str } -> Node
val = |{ tag, value }| Node.element("c:${tag}", Dict.single("val", value), [])

relationships : List(Node) -> Try(List(U8), TableDrawing.Error)
relationships = |links| xml({ tag: "Relationships", attributes: Dict.single("xmlns", "http://schemas.openxmlformats.org/package/2006/relationships"), children: links })

relationship : { id : Str, kind : Str, target : Str } -> Node
relationship = |{ id, kind, target }| attr("Relationship", [("Id", id), ("Type", "${office_ns}/${kind}"), ("Target", target)])

# Paths use only fixed part names and serial numbers.
override : { path : Str, mime : Str } -> Str
override = |{ path, mime }| "<Override PartName='/${path}' ContentType='${mime}'/>"

emu : U64 -> Str
emu = |dip| (dip * 9525).to_str()

extent : TableDrawing.Page -> Dict(Str, Str)
extent = |size| Dict.from_list([("cx", emu(size.width.to_u64())), ("cy", emu(size.height.to_u64()))])

# Start after the row labels and data columns. All positions use DIPs.
anchor : Input, { x : U32, y : U32, size : TableDrawing.Page, body : Node } -> Node
anchor = |input, { x, y, size, body }| branch(
	"xdr:oneCellAnchor",
	[
		branch(
			"xdr:from",
			[
				branch("xdr:col", [Node.text((input.sheet.columns.len() + 2).min(16383).to_str())]),
				branch("xdr:colOff", [Node.text(emu(x.to_u64()))]),
				branch("xdr:row", [Node.text("0")]),
				branch("xdr:rowOff", [Node.text(emu(input.offset + y.to_u64()))]),
			],
		),
		Node.element("xdr:ext", extent(size), []),
		body,
		branch("xdr:clientData", []),
	],
)

column_letters : U32 -> Str
column_letters = |column| {
	# The worksheet column bound gives a maximum of three letters.
	var $number = column
	var $letters = List.with_capacity(3)
	while $number > 0 {
		zero_based = $number - 1
		$letters = $letters.prepend('A' + (zero_based % 26).to_u8_wrap())
		$number = zero_based // 26
	}
	Str.from_utf8($letters) ?? crash "column_letters: generated ASCII only"
}

range_ref : { name : Str, column : U32, first : U64, last : U64 } -> Str
range_ref = |{ name, column, first, last }| {
	letters = column_letters(column)
	quoted = if (name.to_utf8().all(|byte| (byte >= 'A' and byte <= 'Z') or (byte >= 'a' and byte <= 'z'))) name else "'${Str.join_with(name.split_on("'"), "''")}'"
	start = "${quoted}!$${letters}$${first.to_str()}"
	if (first == last) start else "${start}:$${letters}$${last.to_str()}"
}

point : { index : U64, text : Str } -> Node
point = |{ index, text }| Node.element("c:pt", Dict.single("idx", index.to_str()), [branch("c:v", [Node.text(text)])])

reference : { kind : [Numeric, Strings], formula : Str, count : U64, points : List(Node) } -> Node
reference = |{ kind, formula, count, points }| {
	prefix = if (kind == Numeric) "num" else "str"
	format = if (kind == Numeric) [branch("c:formatCode", [Node.text("General")])] else []
	branch(
		"c:${prefix}Ref",
		[
			branch("c:f", [Node.text(formula)]),
			branch("c:${prefix}Cache", format.append(val({ tag: "ptCount", value: count.to_str() })).concat(points)),
		],
	)
}

chart_parts : Input, TableDrawing.Chart -> Try(Rendered, TableDrawing.Error)
chart_parts = |input, props| {
	sheet = input.sheet
	if props.series.is_empty() or props.series.len() > 255 {
		return Err(InvalidSeriesCount(sheet.name))
	}
	columns = sheet.columns.map_with_index(|column, index| (column.key, { column, index }))
	lookup = Dict.from_list(columns)
	var $seen = Set.empty()
	var $series = []
	count = sheet.rows.len()
	categories = reference({
		kind: Strings,
		formula: range_ref({ name: sheet.name, column: 2, first: 2, last: count + 1 }),
		count,
		points: sheet.rows.map_with_index(|row, index| point({ index, text: row.label })),
	})
	first = props.series.first() ? |_| InvalidSeriesCount(sheet.name)
	base = lookup.get(first) ? |_| UnknownSeries(first)
	for key in props.series {
		if $seen.contains(key) {
			return Err(DuplicateSeries(key))
		}
		$seen = $seen.insert(key)
		selected = lookup.get(key) ? |_| UnknownSeries(key)
		if selected.column.unit != base.column.unit {
			return Err(MixedUnits(key))
		}
		column = selected.index.to_u32_wrap() + 3
		var $points = []
		var $index = 0.U64
		for row in sheet.rows {
			match row.values.get(selected.index) {
				Ok(Amount(text)) => {
					$points = $points.append(point({ index: $index, text }))
				}
				Ok(Label(_)) => return Err(NonNumeric({ sheet: sheet.name, row: row.key, column: key }))
				Ok(Gap) => {}
				Err(_) => crash "TableDrawing.chart_parts: validated row width"
			}
			$index = $index + 1
		}
		title = reference({
			kind: Strings,
			formula: range_ref({ name: sheet.name, column, first: 1, last: 1 }),
			count: 1,
			points: [point({ index: 0, text: TableDrawing.heading(selected.column) })],
		})
		amounts = reference({
			kind: Numeric,
			formula: range_ref({ name: sheet.name, column, first: 2, last: count + 1 }),
			count,
			points: $points,
		})
		order = $series.len().to_str()
		$series = $series.append(
			branch(
				"c:ser",
				[
					val({ tag: "idx", value: order }),
					val({ tag: "order", value: order }),
					branch("c:tx", [title]),
					branch("c:cat", [categories]),
					branch("c:val", [amounts]),
				],
			),
		)
	}
	axes = [val({ tag: "axId", value: "1" }), val({ tag: "axId", value: "2" })]
	series = $series.concat(axes)
	plot = match props.kind {
		Columns => branch("c:barChart", [val({ tag: "barDir", value: "col" }), val({ tag: "grouping", value: "clustered" })].concat(series))
		Lines => branch("c:lineChart", [val({ tag: "grouping", value: "standard" })].concat(series))
	}
	scaling = branch("c:scaling", [val({ tag: "orientation", value: "minMax" })])
	area = branch(
		"c:plotArea",
		[
			branch("c:layout", []),
			plot,
			branch("c:catAx", [val({ tag: "axId", value: "1" }), scaling, val({ tag: "axPos", value: "b" }), val({ tag: "crossAx", value: "2" })]),
			branch("c:valAx", [val({ tag: "axId", value: "2" }), scaling, val({ tag: "axPos", value: "l" }), branch("c:majorGridlines", []), val({ tag: "crossAx", value: "1" })]),
		],
	)
	content = xml({
		tag: "c:chartSpace",
		attributes: Dict.single("xmlns:c", chart_ns),
		children: [
			branch(
				"c:chart",
				[
					area,
					branch("c:legend", [val({ tag: "legendPos", value: "b" })]),
					val({ tag: "plotVisOnly", value: "1" }),
					val({ tag: "dispBlanksAs", value: "gap" }),
				],
			),
		],
	})?
	id = "chart${input.serial}"
	path = "xl/charts/${id}.xml"
	frame = Node.element(
		"xdr:graphicFrame",
		Dict.single("macro", ""),
		[
			branch(
				"xdr:nvGraphicFramePr",
				[
					attr("xdr:cNvPr", [("id", input.first.to_str()), ("name", id), ("descr", sheet.name)]),
					branch("xdr:cNvGraphicFramePr", []),
				],
			),
			branch("xdr:xfrm", [attr("a:off", [("x", "0"), ("y", "0")]), Node.element("a:ext", extent(props.page), [])]),
			branch("a:graphic", [Node.element("a:graphicData", Dict.single("uri", chart_ns), [attr("c:chart", [("xmlns:c", chart_ns), ("r:id", id)])])]),
		],
	)
	Ok({
		anchors: [anchor(input, { x: 0, y: 0, size: props.page, body: frame })],
		links: [relationship({ id, kind: "chart", target: "../charts/${id}.xml" })],
		types: [override({ path, mime: "application/vnd.openxmlformats-officedocument.drawingml.chart+xml" })],
		parts: [{ path, content }],
	})
}

image_parts : Input, TableDrawing.Preview -> Try(Rendered, TableDrawing.Error)
image_parts = |input, props| {
	if props.png.len() < 57 or props.png.take_first(16) != [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82] or props.png.take_last(12) != [0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130] or !props.svg.contains("<svg") or props.description.trim().is_empty() {
		return Err(InvalidPreview(input.sheet.name))
	}
	name = "preview${input.serial}"
	vector = "svg${input.serial}"
	fallback = "png${input.serial}"
	svg = attr("asvg:svgBlip", [("xmlns:asvg", "http://schemas.microsoft.com/office/drawing/2016/SVG/main"), ("r:embed", vector)])
	extension = Node.element("a:ext", Dict.single("uri", "{96DAC541-7B7A-43D3-8B79-37D633B846F1}"), [svg])
	pic = branch(
		"xdr:pic",
		[
			branch("xdr:nvPicPr", [attr("xdr:cNvPr", [("id", input.first.to_str()), ("name", name), ("descr", props.description)]), branch("xdr:cNvPicPr", [])]),
			branch(
				"xdr:blipFill",
				[
					Node.element("a:blip", Dict.single("r:embed", fallback), [branch("a:extLst", [extension])]),
					branch("a:stretch", [branch("a:fillRect", [])]),
				],
			),
			branch("xdr:spPr", [Node.element("a:prstGeom", Dict.single("prst", "rect"), [branch("a:avLst", [])])]),
		],
	)
	Ok({
		anchors: [anchor(input, { x: 0, y: 0, size: props.page, body: pic })],
		links: [
			relationship({ id: vector, kind: "image", target: "../media/${name}.svg" }),
			relationship({ id: fallback, kind: "image", target: "../media/${name}.png" }),
		],
		types: [
			override({ path: "xl/media/${name}.svg", mime: "image/svg+xml" }),
			override({ path: "xl/media/${name}.png", mime: "image/png" }),
		],
		parts: [
			{ path: "xl/media/${name}.svg", content: props.svg.to_utf8() },
			{ path: "xl/media/${name}.png", content: props.png },
		],
	})
}

diagram_parts : Input, TableDrawing.Diagram -> Try(Rendered, TableDrawing.Error)
diagram_parts = |input, props| {
	if props.cards.is_empty() {
		return Err(InvalidDrawing(input.sheet.name))
	}
	var $by_key = Dict.empty()
	var $anchors = []
	for card in props.cards {
		if card.key.trim().is_empty() or $by_key.contains(card.key) or card.width == 0 or card.height == 0 or card.width > props.page.width or card.height > props.page.height or card.x > props.page.width - card.width or card.y > props.page.height - card.height or card.label.count_utf8_bytes() > 32767 {
			return Err(InvalidCard(card.key))
		}
		id = (input.first + $anchors.len()).to_str()
		$by_key = $by_key.insert(card.key, { card, id })
		shape = branch(
			"xdr:sp",
			[
				branch("xdr:nvSpPr", [attr("xdr:cNvPr", [("id", id), ("name", card.key), ("descr", card.label)]), branch("xdr:cNvSpPr", [])]),
				branch(
					"xdr:spPr",
					[
						Node.element("a:prstGeom", Dict.single("prst", "rect"), [branch("a:avLst", [])]),
						branch("a:solidFill", [attr("a:srgbClr", [("val", "EAF2FB")])]),
						branch("a:ln", [branch("a:solidFill", [attr("a:srgbClr", [("val", "336699")])])]),
					],
				),
				branch(
					"xdr:txBody",
					[
						attr("a:bodyPr", [("anchor", "ctr")]),
						branch("a:lstStyle", []),
						branch(
							"a:p",
							[
								attr("a:pPr", [("algn", "ctr")]),
								branch(
									"a:r",
									[
										branch("a:rPr", [branch("a:solidFill", [attr("a:srgbClr", [("val", "123456")])])]),
										branch("a:t", [Node.text(card.label)]),
									],
								),
							],
						),
					],
				),
			],
		)
		$anchors = $anchors.append(anchor(input, { x: card.x, y: card.y, size: { width: card.width, height: card.height }, body: shape }))
	}
	for link in props.links {
		start = $by_key.get(link.from) ? |_| InvalidConnection(link)
		end = $by_key.get(link.to) ? |_| InvalidConnection(link)
		if link.from == link.to {
			return Err(InvalidConnection(link))
		}
		ports = connection({ start: start.card, end: end.card })
		size = { width: ports.x1.max(ports.x2) - ports.x1.min(ports.x2), height: ports.y1.max(ports.y2) - ports.y1.min(ports.y2) }
		id = (input.first + $anchors.len()).to_str()
		connector = branch(
			"xdr:cxnSp",
			[
				branch(
					"xdr:nvCxnSpPr",
					[
						attr("xdr:cNvPr", [("id", id), ("name", "Connector ${id}")]),
						branch("xdr:cNvCxnSpPr", [attr("a:stCxn", [("id", start.id), ("idx", ports.start)]), attr("a:endCxn", [("id", end.id), ("idx", ports.end)])]),
					],
				),
				branch(
					"xdr:spPr",
					[
						attr("a:xfrm", [("flipH", if (ports.x1 > ports.x2) "1" else "0"), ("flipV", if (ports.y1 > ports.y2) "1" else "0")]),
						Node.element("a:prstGeom", Dict.single("prst", "line"), [branch("a:avLst", [])]),
						branch("a:ln", [branch("a:solidFill", [attr("a:srgbClr", [("val", "336699")])]), attr("a:tailEnd", [("type", "triangle")])]),
					],
				),
			],
		)
		$anchors = $anchors.append(anchor(input, { x: ports.x1.min(ports.x2), y: ports.y1.min(ports.y2), size, body: connector }))
	}
	Ok({ anchors: $anchors, links: [], types: [], parts: [] })
}

connection : { start : TableDrawing.Card, end : TableDrawing.Card } -> { x1 : U32, y1 : U32, x2 : U32, y2 : U32, start : Str, end : Str }
connection = |{ start, end }| {
	if start.x + start.width <= end.x or end.x + end.width <= start.x {
		forward = start.x < end.x
		{
			x1: if (forward) start.x + start.width else start.x,
			y1: start.y + start.height // 2,
			x2: if (forward) end.x else end.x + end.width,
			y2: end.y + end.height // 2,
			start: if (forward) "3" else "1",
			end: if (forward) "1" else "3",
		}
	} else {
		down = start.y < end.y
		{
			x1: start.x + start.width // 2,
			y1: if (down) start.y + start.height else start.y,
			x2: end.x + end.width // 2,
			y2: if (down) end.y else end.y + end.height,
			start: if (down) "2" else "0",
			end: if (down) "0" else "2",
		}
	}
}
