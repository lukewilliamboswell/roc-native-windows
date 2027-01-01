app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.App
import pf.Grants
import pf.Signals exposing [OrderedTable]
import pf.Tea exposing [Cmd, Sub, View]
import pf.TeaUi as Ui
import IslandList

## TEA stress bench app. Boot storage selects the scenario (`tea-bench-scenario`)
## and size (`tea-bench-size`). See `README.adoc`.
main : Tea.Program(Model, Msg)
main = Tea.program_boot(
	{ storage_keys: [scenario_key, size_key] },
	{
		init,
		update,
		view,
		subscriptions,
	},
)

grants = Grants.none

scenario_key = "tea-bench-scenario"

size_key = "tea-bench-size"

Scenario : [Keyed, Lazy, Depth, Island]

KeyedItem : { id : U64, rev : U64 }

IslandPatch : [Same, Reset, Apply({ base_rev : U64, changes : List(IslandList.RowChange) })]

Model : {
	scenario : Scenario,
	size : U64,
	# keyed scenario
	items : List(KeyedItem),
	filter_even : Bool,
	reversed : Bool,
	next_id : U64,
	added : U64,
	picked : [None, Picked(U64)],
	# lazy scenario
	counter : U64,
	heavy_ver : U64,
	# depth scenario
	leaf_ver : U64,
	all_ver : U64,
	# island scenario
	island_rows : OrderedTable(U64, IslandList.Item),
	island_rev : U64,
	island_patch : IslandPatch,
	island_selected : [One(U64), NotOne],
}

Msg : [
	# keyed
	ChangeOne,
	RotateOne,
	ReverseItems,
	ToggleFilter,
	AppendOne,
	PickKeyed(U64),
	# lazy
	IncrementCounter,
	ChangeHeavy,
	# depth
	ChangeLeaf,
	ChangeAll,
	# island
	ToggleFirst,
	MoveInSight,
	IslandEvent(IslandList.Event),
]

parse_scenario : Str -> Scenario
parse_scenario = |raw| match raw {
	"keyed" => Keyed
	"lazy" => Lazy
	"depth" => Depth
	"island" => Island
	_ => crash "bench/tea has no scenario named ${raw}"
}

make_keyed_items : U64 -> List(KeyedItem)
make_keyed_items = |size| (0.U64).until(size).fold(List.with_capacity(size), |acc, id| acc.append({ id, rev: 0 }))

make_island_rows : U64 -> OrderedTable(U64, IslandList.Item)
make_island_rows = |size|
	OrderedTable.from_list(
		(0.U64).until(size).fold(
			List.with_capacity(size),
			|acc, key| acc.append({ key, row: { title: "Item ${key.to_str()}", done: Bool.False } }),
		),
	)
		?? OrderedTable.empty({})

init : App.Boot -> (Model, Cmd(Msg))
init = |boot| {
	scenario = parse_scenario(App.boot_storage(boot, scenario_key) ?? "keyed")
	size = U64.from_str(App.boot_storage(boot, size_key) ?? "") ?? 48
	items = if (scenario == Keyed) make_keyed_items(size) else []
	island_rows = if (scenario == Island) make_island_rows(size) else OrderedTable.empty({})
	(
		{
			scenario,
			size,
			items,
			filter_even: Bool.False,
			reversed: Bool.False,
			next_id: size,
			added: 0,
			picked: None,
			counter: 0,
			heavy_ver: 0,
			leaf_ver: 0,
			all_ver: 0,
			island_rows,
			island_rev: 1,
			island_patch: Reset,
			island_selected: NotOne,
		},
		Tea.none(),
	)
}

subscriptions : Model -> Sub(Msg)
subscriptions = |_| Tea.no_sub()

update : Model, Msg -> (Model, Cmd(Msg))
update = |model, msg| match msg {
	ChangeOne => (
		{
			..model,
			items: model.items.map(|item| if (item.id == 0) { ..item, rev: item.rev + 1 } else item),
		},
		Tea.none(),
	)
	RotateOne => (
		{
			..model,
			items: rotate_last_to_front(model.items),
		},
		Tea.none(),
	)
	ReverseItems => (
		{
			..model,
			items: reverse_list(model.items),
			reversed: !model.reversed,
		},
		Tea.none(),
	)
	ToggleFilter => (
		{
			..model,
			filter_even: !model.filter_even,
		},
		Tea.none(),
	)
	AppendOne => (
		{
			..model,
			items: model.items.append({ id: model.next_id, rev: 0 }),
			next_id: model.next_id + 1,
			added: model.added + 1,
		},
		Tea.none(),
	)
	PickKeyed(id) => ({ ..model, picked: Picked(id) }, Tea.none())
	IncrementCounter => ({ ..model, counter: model.counter + 1 }, Tea.none())
	ChangeHeavy => ({ ..model, heavy_ver: model.heavy_ver + 1 }, Tea.none())
	ChangeLeaf => ({ ..model, leaf_ver: model.leaf_ver + 1 }, Tea.none())
	ChangeAll => ({ ..model, leaf_ver: model.leaf_ver + 1, all_ver: model.all_ver + 1 }, Tea.none())
	ToggleFirst => (toggle_island_row(model, 0), Tea.none())
	MoveInSight => (move_island_in_sight(model), Tea.none())
	IslandEvent(event) => (apply_island_event(model, event), Tea.none())
}

rotate_last_to_front : List(a) -> List(a)
rotate_last_to_front = |list| match list.last() {
	Err(_) => list
	Ok(last) => list.drop_last(1).prepend(last)
}

reverse_list : List(a) -> List(a)
reverse_list = |list| {
	len = list.len()
	var $out = List.with_capacity(len)
	var $i = len
	while $i > 0 {
		$i = $i - 1
		match list.get($i) {
			Ok(item) => {
				$out = $out.append(item)
			}
			Err(_) => {}
		}
	}
	$out
}

toggle_island_row : Model, U64 -> Model
toggle_island_row = |model, id| match model.island_rows.get(id) {
	Err(_) => model
	Ok(item) => {
		next_item = { ..item, done: !item.done }
		set_island_row(model, id, next_item)
	}
}

set_island_row : Model, U64, IslandList.Item -> Model
set_island_row = |model, id, next_item| {
	base_rev = model.island_rev
	next_rev = base_rev + 1
	{
		..model,
		island_rows: model.island_rows.replace(id, next_item),
		island_rev: next_rev,
		island_patch: Apply({ base_rev, changes: [Put(id, next_item, Last)] }),
	}
}

move_island_in_sight : Model -> Model
move_island_in_sight = |model| {
	base_rev = model.island_rev
	next_rev = base_rev + 1
	{
		..model,
		island_rows: model.island_rows.move(5, First),
		island_rev: next_rev,
		island_patch: Apply({ base_rev, changes: [Move(5, First)] }),
	}
}

apply_island_event : Model, IslandList.Event -> Model
apply_island_event = |model, event| match event {
	NeedSync => {
		..model,
		island_rev: model.island_rev + 1,
		island_patch: Reset,
	}
	SelectionChanged(picked) => { ..model, island_selected: picked }
	Toggled(id, checked) => match model.island_rows.get(id) {
		Err(_) => model
		Ok(item) => set_island_row(model, id, { ..item, done: checked })
	}
}

view : Model -> View(Msg)
view = |model| Ui.window(
	{
		title: Title("TEA Bench"),
		startup: { size: Size({ width: 900, height: 500 }) },
		close: Handle(ChangeOne),
	},
	match model.scenario {
		Keyed => view_keyed(model)
		Lazy => view_lazy(model)
		Depth => view_depth(model)
		Island => view_island(model)
	},
)

row_label : KeyedItem -> Str
row_label = |{ id, rev }| if (rev == 0) "Item ${id.to_str()}" else "Item ${id.to_str()} is ${rev.to_str()}"

view_keyed : Model -> View(Msg)
view_keyed = |model| {
	shown = if model.filter_even {
		model.items.keep_if(|item| item.id % 2 == 0)
	} else {
		model.items
	}
	order_text = if (model.reversed) "Order: reversed" else "Order: normal"
	picked_text = match model.picked {
		None => "Picked: none"
		Picked(id) => "Picked: ${id.to_str()}"
	}
	Ui.vstack(
		{ spacing: 8, padding: 12, align: Stretch },
		[
			Ui.hstack(
				{ spacing: 6 },
				[
					Ui.button("Change one", { on_press: Handled(|_| ChangeOne) }),
					Ui.button("Rotate one", { on_press: Handled(|_| RotateOne) }),
					Ui.button("Reverse", { on_press: Handled(|_| ReverseItems) }),
					Ui.button("Filter", { on_press: Handled(|_| ToggleFilter) }),
					Ui.button("Append one", { on_press: Handled(|_| AppendOne) }),
					Ui.text(order_text),
					Ui.text("Added: ${model.added.to_str()}"),
					Ui.text(picked_text),
				],
			),
			Ui.scroll_view(
				{ height: Fixed(360), width: Fill },
				Ui.vstack(
					{ spacing: 2, align: Stretch },
					shown.map(
						|item| Tea.keyed(
							item.id.to_str(),
							Ui.hstack(
								{ spacing: 6 },
								[
									Ui.text(row_label(item)),
									Ui.button("Pick", { on_press: Handled(|_| PickKeyed(item.id)) }),
								],
							),
						),
					),
				),
			),
		],
	)
}

view_lazy : Model -> View(Msg)
view_lazy = |model| Ui.vstack(
	{ spacing: 8, padding: 12, align: Stretch },
	[
		Ui.hstack(
			{ spacing: 8 },
			[
				Ui.button("Increment", { on_press: Handled(|_| IncrementCounter) }),
				Ui.button("Change heavy", { on_press: Handled(|_| ChangeHeavy) }),
				Ui.text("Counter: ${model.counter.to_str()}"),
				Ui.text("Heavy version: ${model.heavy_ver.to_str()}"),
			],
		),
		Tea.lazy(
			"heavy-${model.heavy_ver.to_str()}",
			|| Ui.scroll_view(
				{ height: Fixed(360), width: Fill },
				Ui.vstack(
					{ spacing: 2, align: Stretch },
					(0.U64).until(model.size).fold(
						List.with_capacity(model.size),
						|acc, id| acc.append(
							Ui.text("Heavy ${id.to_str()} v${model.heavy_ver.to_str()}"),
						),
					),
				),
			),
		),
	],
)

view_depth : Model -> View(Msg)
view_depth = |model| {
	leaf_text = if (model.leaf_ver == 0) "Leaf 0" else "Leaf ${model.leaf_ver.to_str()}"
	innermost = Ui.text(leaf_text)
	nested = (0.U64).until(model.size).fold(
		innermost,
		|inside, level| Ui.vstack(
			{ spacing: 0 },
			[
				inside,
				Ui.text(if (model.all_ver == 0) "." else "${level.to_str()}.${model.all_ver.to_str()}"),
			],
		),
	)
	Ui.vstack(
		{ spacing: 8, padding: 12, align: Stretch },
		[
			Ui.hstack(
				{ spacing: 8 },
				[
					Ui.button("Change leaf", { on_press: Handled(|_| ChangeLeaf) }),
					Ui.button("Change all", { on_press: Handled(|_| ChangeAll) }),
				],
			),
			nested,
		],
	)
}

view_island : Model -> View(Msg)
view_island = |model| {
	selected_text = match model.island_selected {
		NotOne => "Selected: none"
		One(id) => "Selected: Item ${id.to_str()}"
	}
	Ui.vstack(
		{ spacing: 8, padding: 12, align: Stretch },
		[
			Ui.hstack(
				{ spacing: 8 },
				[
					Ui.button("Toggle first", { on_press: Handled(|_| ToggleFirst) }),
					Ui.button("Move in sight", { on_press: Handled(|_| MoveInSight) }),
					Ui.text(selected_text),
				],
			),
			Tea.lazy(
				"island-${model.island_rev.to_str()}",
				|| Tea.island({
					key: "bench-island",
					props: island_props(model),
					mount: IslandList.mount,
					on_emit: |event| IslandEvent(event),
				}),
			),
		],
	)
}

island_props : Model -> IslandList.Props
island_props = |model| {
	sync : IslandList.Sync
	sync = match model.island_patch {
		Same => Same
		Reset => Reset(IslandList.pack_rows(model.island_rows.to_list()))
		Apply(delta) => Apply(delta)
	}
	{ rev: model.island_rev, sync }
}

expect rotate_last_to_front([1, 2, 3, 4]) == [4, 1, 2, 3]
expect rotate_last_to_front([]) == []
expect reverse_list([1, 2, 3, 4]) == [4, 3, 2, 1]
expect row_label({ id: 0, rev: 0 }) == "Item 0"
expect row_label({ id: 0, rev: 2 }) == "Item 0 is 2"
expect parse_scenario("keyed") == Keyed
expect parse_scenario("lazy") == Lazy
expect parse_scenario("depth") == Depth
expect parse_scenario("island") == Island
