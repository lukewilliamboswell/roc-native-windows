app [main, native] { pf: platform "../../../../platform/main.roc" }

import pf.Engine exposing [Elem]
import pf.Win

## Minimal UI Automation fixture mounting a virtualized four-column data grid
## with 100,000 logical rows so bounded tree exposure, `IItemContainerProvider`,
## `IVirtualizedItemProvider::Realize()`, and `IScrollProvider` can be verified.
main : Engine.Program({})
main = Engine.program(|| Engine.state({}, |_| view()))

native = Win.Features.use([Win.Features.grid])

## Logical row count mounted into the virtualized grid.
row_count : U64
row_count = 100_000

## Build the zero-based sequence of logical row indices `0 .. count - 1`.
row_indices : U64 -> List(U64)
row_indices = |count| {
	var $indices = List.with_capacity(count)
	var $i = 0.U64
	while $i < count {
		$indices = $indices.append($i)
		$i = $i + 1
	}
	$indices
}

## Row name exposed in column 0 (`"Row 0"`, `"Row 75000"`, ...), matching
## `ItemContainer.FindItemByProperty(Name, "Row 75000")` and `Grid.GetItem(75000, _)`.
row_label : U64 -> Str
row_label = |index| "Row ${index.to_str()}"

## Deterministic tabular code for column 1 (`Code`).
row_code : U64 -> Str
row_code = |index| "VG-${index.to_str()}"

## Deterministic category label for column 2 (`Group`).
row_group : U64 -> Str
row_group = |index| match index % 4 {
	0 => "Alpha"
	1 => "Beta"
	2 => "Gamma"
	_ => "Delta"
}

## Deterministic numeric value for column 3 (`Value`).
row_value : U64 -> Str
row_value = |index| ((index * 7 + 13) % 1000).to_str()

view : () -> Elem(Engine.In(Engine.Root, {}))
view = || Win.Ui.window(
	{
		title: Engine.const(Title("Virtual grid fixture")),
		startup: { size: Size({ width: 760, height: 480 }) },
	},
	Win.Ui.vstack(
		{ padding: Uniform(16), spacing: 8 },
		[
			Win.Ui.data_grid(
				{
					label: "Virtual grid",
					columns: [
						{ key: "row", heading: "Row", width: Fixed(140) },
						{ key: "code", heading: "Code", width: Fixed(140), numerals: Tabular },
						{ key: "group", heading: "Group", width: Fill },
						{ key: "value", heading: "Value", width: Fixed(100), align: End, numerals: Tabular },
					],
					visible_rows: 12,
				},
				Engine.each(
					Engine.const(row_indices(row_count)),
					U64.to_str,
					|row| {
						index = row.item()
						Win.Ui.grid_row([
							Win.Ui.grid_cell(index.map(row_label), { column: "row" }),
							Win.Ui.grid_cell(index.map(row_code), { column: "code" }),
							Win.Ui.grid_cell(index.map(row_group), { column: "group" }),
							Win.Ui.grid_cell(index.map(row_value), { column: "value" }),
						])
					},
				),
			),
		],
	),
)

## The fixture targets 100,000 logical rows.
expect row_count == 100_000

## `row_indices` produces consecutive zero-based indices.
expect row_indices(4) == [0, 1, 2, 3]

## `row_label` formats zero-based row indices so row 75,000 is named `"Row 75000"`.
expect row_label(0) == "Row 0"

## `row_label` matches the Proposal 06 Section 5.2 probe target at index 75,000.
expect row_label(75_000) == "Row 75000"

## `row_code` formats deterministic tabular codes.
expect row_code(75_000) == "VG-75000"

## `row_group` cycles cleanly across four groups.
expect [row_group(0), row_group(1), row_group(2), row_group(3)] == ["Alpha", "Beta", "Gamma", "Delta"]

## `row_value` produces deterministic bounded numeric strings.
expect row_value(75_000) == "13"
