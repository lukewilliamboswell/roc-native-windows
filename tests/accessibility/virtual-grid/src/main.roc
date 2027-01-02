app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.FluentDataGrid
import pf.Grants
import pf.Program
import pf.Signals as Engine exposing [Elem]
import pf.SignalsUi as Ui

## Minimal UI Automation fixture mounting a pure-Roc virtualized four-column data grid
## with 100,000 logical rows so bounded tree exposure, `IItemContainerProvider`,
## `IVirtualizedItemProvider::Realize()`, and `IScrollProvider` can be verified
## with zero grants.
main : Program.Program(_)
main = Engine.program_store({}, |_| store, |_| view())

grants = Grants.none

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

## Build an `Engine.Table` of `count` zero-based rows in linear time.
row_table : U64 -> Engine.Table(U64, {})
row_table = |count| {
	var $entries = List.with_capacity(count)
	var $i = 0.U64
	while $i < count {
		$entries = $entries.append({ key: $i, row: {} })
		$i = $i + 1
	}
	Engine.Table.from_list($entries) ?? Engine.Table.empty({})
}

store = Engine.store(
	VirtualGridFixture,
	{
		rows: Engine.table(row_table(row_count)),
		grid: Engine.cell(FluentDataGrid.GridController.init({ target: "virtual-grid" })),
	}.Engine.Cells,
)

cells = store.cells()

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

## O(1) off-screen UIA `FindItemByProperty` lookup matching `"Row <N>"` or `"VG-<N>"`.
find_virtual_row : {}, Str, Str -> Try(FluentDataGrid.FindRowMatch, [NotFound])
find_virtual_row = |_, _, needle| {
	parsed =
		if needle.starts_with("Row ") {
			U64.from_str(needle.drop_prefix("Row "))
		} else if needle.starts_with("VG-") {
			U64.from_str(needle.drop_prefix("VG-"))
		} else {
			Err(InvalidNumStr)
		}
	match parsed {
		Ok(index) if index < row_count =>
			Ok({ row_index: index, row_key: index.to_str(), name: row_label(index) })
		_ => Err(NotFound)
	}
}

view : () -> Elem(Engine.StoreRoot(_))
view = || Ui.window(
	{
		title: Engine.const(Title("Virtual grid fixture")),
		startup: { size: Size({ width: 760, height: 480 }) },
	},
	Ui.vstack(
		{ padding: Uniform(16), spacing: 8 },
		[
			FluentDataGrid.signals_view({
				id: "virtual",
				label: "Virtual grid",
				controller: cells.grid,
				source: TableSource({
					table: cells.rows,
					query: Engine.const({}),
					plan: |_| { keep: |_, _| Bool.True, sort: |key, _| key },
					row_key: U64.to_str,
					row_name: RowName(|key, _| row_label(key)),
					find_row: FindRow(find_virtual_row),
				}),
				columns: [
					{
						key: "row",
						heading: "Row",
						width: Fixed(140),
						cell: TextCell({ value: |key, _| key.map(row_label) }),
					},
					{
						key: "code",
						heading: "Code",
						width: Fixed(140),
						numerals: Tabular,
						cell: TextCell({ value: |key, _| key.map(row_code) }),
					},
					{
						key: "group",
						heading: "Group",
						width: Fill,
						cell: TextCell({ value: |key, _| key.map(row_group) }),
					},
					{
						key: "value",
						heading: "Value",
						width: Fixed(100),
						align: End,
						numerals: Tabular,
						cell: TextCell({ value: |key, _| key.map(row_value) }),
					},
				],
				visible_rows: 12,
			}),
		],
	),
)

## The fixture targets 100,000 logical rows.
expect row_count == 100_000

## `row_indices` produces consecutive zero-based indices.
expect row_indices(4) == [0, 1, 2, 3]

## `row_label` formats zero-based row indices so row 75,000 is named `"Row 75000"`.
expect row_label(0) == "Row 0"

## `row_label` matches the UIA accessibility probe target at index 75,000.
expect row_label(75_000) == "Row 75000"

## `row_code` formats deterministic tabular codes.
expect row_code(75_000) == "VG-75000"

## `row_group` cycles cleanly across four groups.
expect [row_group(0), row_group(1), row_group(2), row_group(3)] == ["Alpha", "Beta", "Gamma", "Delta"]

## `row_value` produces deterministic bounded numeric strings.
expect row_value(75_000) == "13"

## `find_virtual_row` resolves off-screen Row 75,000 in O(1).
expect find_virtual_row({}, "name", "Row 75000") == Ok({ row_index: 75_000, row_key: "75000", name: "Row 75000" })
