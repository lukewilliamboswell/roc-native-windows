import pf.Signals as Engine exposing [Elem, OrderedTable, OrderedWrite, Signal]
import pf.SignalsUi as Ui
import pf.Tea

## A virtualized Signals ordered-list island embedded inside the TEA bench app.
##
## Outer TEA owns the source of truth (`OrderedTable(U64, Item)`) and pushes
## O(changed) `Apply` deltas across the `Wire.Sendable` boundary. Selection
## changes inside the list are emitted back to TEA via `Tea.emit_to_tea`.
IslandList := [].{

	Item : { title : Str, done : Bool }

	PackedRow : (U64, Str, Bool)

	RowChange : OrderedWrite(U64, Item)

	Sync : [
		Same,
		Reset(List(PackedRow)),
		Apply({ base_rev : U64, changes : List(RowChange) }),
	]

	Props : {
		rev : U64,
		sync : Sync,
	}

	Event : [
		NeedSync,
		SelectionChanged([One(U64), NotOne]),
		Toggled(U64, Bool),
	]

	pack_rows : List({ key : U64, row : Item }) -> List(PackedRow)
	pack_rows = |rows| rows.map(|{ key, row }| (key, row.title, row.done))

	mount : Tea.Island(Props, Event)
	mount = Tea.island_store({
		start: || island_store.sending([
			island_cells.emit.sent_by(
				Engine.on_post(
					|event| [Engine.command(Tea.emit_to_tea(event))],
					Engine.ignore({}),
				),
			),
		]),
		view: island_view,
		on_props: Engine.handle_by(island_cells.rev.signal(), apply_props),
	})
}

IslandTag := [BenchIslandList]

island_store = Engine.store(
	IslandTag.BenchIslandList,
	{
		rows: Engine.selectable_ordered_table({ rows: OrderedTable.empty({}), selectable: |_, _| Bool.True }),
		rev: Engine.cell(0.U64),
		emit: Engine.outbox_cell({}),
	}.Engine.Cells,
)

island_cells : {
	rows : Engine.SelectableOrderedTable(_, U64, IslandList.Item),
	rev : Engine.Cell(_, U64),
	emit : Engine.OutboxCell(_, IslandList.Event),
}
island_cells = island_store.cells()

emit_event : IslandList.Event -> Engine.Write(_)
emit_event = |event| island_cells.emit.post(event)

apply_props : U64, IslandList.Props -> List(Engine.Write(_))
apply_props = |held_rev, props|
	if props.rev == held_rev {
		[]
	} else {
		match props.sync {
			Reset(packed) => {
				rows = packed.map(|(key, title, done)| { key, row: { title, done } })
				[
					island_cells.rows.rows.set(OrderedTable.from_list(rows) ?? crash "IslandList: duplicate row key"),
					island_cells.rev.set(props.rev),
				]
			}
			Apply({ base_rev, changes }) if held_rev == base_rev =>
				if changes.is_empty() {
					[island_cells.rev.set(props.rev)]
				} else {
					[
						island_cells.rows.rows.update(|table| table.apply(changes)),
						island_cells.rev.set(props.rev),
					]
				}
			Same | Apply(_) => [emit_event(NeedSync)]
		}
	}

island_view : () -> Elem(Engine.StoreRoot(_))
island_view = || Ui.vstack(
	{ spacing: 0, align: Stretch },
	[
		Engine.element(
			"prim-scroll",
			[
				Engine.attr("scroll-axis", "y"),
				Engine.attr("scrollbar-mode", "gutter"),
				Engine.attr("layout-dir", "column"),
				Engine.attr("layout-align", "stretch"),
				Engine.attr("layout-w", "100%"),
				Engine.attr("layout-h", "360"),
				Engine.attr("virtual-row-height", "32"),
				Engine.attr("virtual-window-start", "0"),
				Engine.test_id("island-list-scroll"),
			],
			[
				Engine.ordered_view_where(
					island_cells.rows.rows,
					{
						query: Engine.const({}),
						keep: |_| |_, _| Bool.True,
						window: Engine.const({ start: 0, count: 24 }),
						count: Counted("virtual-count"),
					},
					|key, item| row(key, item.signal()),
				),
			],
		),
		Engine.selected_in_ordered(
			island_cells.rows,
			{ query: Engine.const({}), keep: |_| |_, _| Bool.True },
			|{ only, .. }| Engine.watch_changes(only, |picked| [Engine.command(Tea.emit_to_tea(SelectionChanged(picked)))], Engine.ignore({})),
		),
	],
)

row : Signal(r, U64), Signal(r, IslandList.Item) -> Elem(r)
	where [r.store : () -> Engine.Reach(r, _)]
row = |key, item| {
	title = item.map(|it| it.title)
	done = item.map(|it| it.done)
	label = title.map2(done, |t, is_done| if (is_done) "${t} (done)" else t)
	Engine.element(
		"prim-box",
		[
			Engine.attr("layout-dir", "row"),
			Engine.attr("layout-align", "center"),
			Engine.attr("layout-col-gap", "8"),
			Engine.attr("layout-pad", "4,8,4,8"),
			Engine.attr("layout-h", "32"),
			Engine.attr("focusable", "true"),
			Engine.test_id_s(key.map(|k| "island-row-${k.to_str()}")),
			Engine.on_click(Engine.handle_by(key, |id, _| [island_cells.rows.selection.select([id])])),
		],
		[
			Ui.checkbox(
				Engine.const(""),
				{
					checked: done,
					on_change: Engine.handle_by(key, |id, checked| [emit_event(Toggled(id, checked))]),
				},
			),
			Ui.text(label),
		],
	)
}
