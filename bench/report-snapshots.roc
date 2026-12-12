app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	finance: "../platform/FinanceTests.roc",
	roc: "0.1.0",
}

import cli.OsStr
import cli.Stdin
import cli.Stdout
import finance.Reports

## The parent samples process memory before letting the next phase begin.
checkpoint! : Str => Try({}, _)
checkpoint! = |label| {
	Stdout.line!(label)?
	match Stdin.line!()? {
		"next" => Ok({})
		_ => Err(UnexpectedCommand)
	}
}

## A rectangular input with distinct amounts. Reverse the incoming cells
## so the writer must observe the order established during freeze.
review : U64 -> Reports.FreezeProps
review = |width| {
	var $columns = List.with_capacity(width)
	for column in 0.U64..<width {
		$columns = $columns.append({ key: column.to_str(), label: "USD", unit: Unit("USD") })
	}
	height = 500_000 // width
	var $rows = List.with_capacity(height)
	for row in 0.U64..<height {
		var $cells = List.with_capacity(width)
		for index in 0.U64..<width {
			column = width - 1 - index
			amount = (row * width + column).to_i128()
			$cells = $cells.append({
				column: column.to_str(),
				value: Number({ unscaled: amount, scale: 2 }),
			})
		}
		$rows = $rows.append({ key: row.to_str(), label: "Freight", cells: $cells })
	}
	Reports.FreezeProps.{ title: "Amounts", revision: 1, columns: $columns, rows: $rows }
}

## Include the column identity and amount order in the independent check.
check_row : Reports.Row, U64 -> Try(U64, [OutOfOrder])
check_row = |row, start| {
	var $count = start
	for cell in row.cells {
		match cell.value {
			Number(amount) if amount.scale == 2 and amount.unscaled == $count.to_i128() and cell.column == ($count - start).to_str() => {
				$count = $count + 1
			}
			_ => return Err(OutOfOrder)
		}
	}
	Ok($count)
}

main! : List(OsStr) => Try({}, _)
main! = |args| {
	width = match args.map(OsStr.display) {
		["tall"] => 5.U64
		["wide"] => 250.U64
		_ => return Err(ChooseTallOrWide)
	}
	checkpoint!("startup")?
	props = review(width)
	checkpoint!("input")?
	snapshot = Reports.freeze(props)?
	checkpoint!("frozen")?
	var $count = 0.U64
	for row in snapshot.table().rows {
		$count = check_row(row, $count)?
	}
	if $count != 500_000 {
		return Err(BadCount($count))
	}
	checkpoint!("iterated")?
	var $rows = []
	for row in snapshot.table().rows {
		$rows = $rows.append(row)
	}
	checkpoint!("collected")?
	$count = 0
	for row in $rows {
		$count = check_row(row, $count)?
	}
	if $count != 500_000 {
		return Err(BadCount($count))
	}
	# Read the snapshot again to keep it live through both passes.
	if snapshot.revision() != 1 {
		return Err(BadRevision)
	}
	Ok({})
}
