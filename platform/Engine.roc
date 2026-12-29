import Boot as HostBoot
import Environment
import FileInternal
import HostEffects
import Layout
import ProgramCore
import ServiceWire
import WorkerRuntime
import engine.Engine as SharedEngine

## Reactive state, signals, stores, tables, queries, HTTP, storage, and app lifecycle.
##
## **When to use:** Every application uses `Engine` to declare `main`, manage state
## (`Signal`, `Cell`, `Table`, `OrderedTable`), handle events, and run async effects.
## **Where to start:** Build `main` with `Engine.program` or `Engine.program_store`,
## hold reactive state in `Engine.cell` / `Engine.store`, and derive views with `map`.
Engine := [].{

	## Validated element tag name.
	Tag : SharedEngine.Tag

	## Attribute name grammar.
	AttrName : SharedEngine.AttrName

	## Open nonempty event type for a text handler.
	EventType : SharedEngine.EventType

	## An HTTP method token held by requests.
	Method : ServiceWire.Method

	## The context at the top of an application without a store: the context of
	## the [Elem] that `program`'s view returns. Nested contexts ([In], [Row])
	## are built on top of it.
	Root : SharedEngine.Root

	## Root context for the view you pass to `program_store`. Write its
	## return type as `Engine.Elem(Engine.StoreRoot(_))`. Use [Reach] for a
	## component that also works inside a row or local state.
	StoreRoot(st) : SharedEngine.StoreRoot(st)

	## Require access to a store of type `st`. This lets a component read
	## the same cell at the root, inside local state or in a table row.
	##
	## ```roc
	## count_badge : Engine.Cell(st, U64) -> Engine.Elem(ctx)
	## 	where [ctx.store : () -> Engine.Reach(ctx, st)]
	## count_badge = |count| Ui.text(count.signal().map(|n| n.to_str()))
	## ```
	Reach(ctx, st) : SharedEngine.Reach(ctx, st)

	## The storage type of the store that `tag` names, whose cells'
	## types nest as `st` (see `store`). It is what `st` stands for in a
	## [Cell], a [Write] and a [Reach] of that store.
	Stored(tag, st) : SharedEngine.Stored(tag, st)

	## Read a value of type `a` from store `st` with `cell.signal()`.
	## Return `cell.set(value)` or `cell.update(change)` from a handler or
	## reaction to refresh the cell's readers. Get the handles from
	## `store.cells()`. Nested contexts can use them without `lift`.
	Cell(st, a) : SharedEngine.Cell(st, a)

	## A handler or reaction returns a list of writes. The engine applies
	## them in order and refreshes the readers of the affected cells.
	##
	## Two writes of one cell are applied in order too. An `update` changes
	## what the write before it left, and a write after the reset of its group
	## refines the reset ("start again, but with this"). A `set` or a reset
	## replaces what an earlier write left, without a word. So use `set` only
	## for a value that doesn't come from the cell, and `update` for
	## everything else.
	Write(st) : SharedEngine.Write(st)

	## Use the event payload to decide which cells to write. With the
	## [store] example, record the new name and count each edit.
	##
	## ```roc
	## Ui.text_field(profile.name.signal(), {
	## 	label: "Name",
	## 	on_input: Engine.handle(|name| [
	## 		profile.name.set(name),
	## 		profile.count.update(|n| n + 1),
	## 	]),
	## })
	## ```
	##
	## Returning `[]` leaves every cell unchanged. Use `Handler.also` to
	## compose a store handler with a local state handler.
	handle : (p -> List(Write(st))) -> HandlerOf(ctx, p)
		where [ctx.store : () -> Reach(ctx, st)]
	handle = SharedEngine.handle

	## Read a signal once when the event fires. The decision receives
	## that value and the event payload. Here `profile` holds the handles
	## from the [store] example.
	##
	## ```roc
	## Ui.button("Clear name", {
	## 	on_press: Engine.handle_by(profile.name.signal(), |name, _click|
	## 		if (name.is_empty()) [] else [profile.name.set("")]),
	## })
	## ```
	##
	## Combine signals with a record builder to read several values.
	## In `first.also(second)`, the second handler sees the first handler's
	## writes. Put the decision first if it needs the original value.
	handle_by : Signal(ctx, b), (b, p -> List(Write(st))) -> HandlerOf(ctx, p)
		where [ctx.store : () -> Reach(ctx, st)]
	handle_by = SharedEngine.handle_by

	## Supply fixed writes when the handler needs neither the event payload
	## nor a signal. Reset both cells from the [store] example.
	##
	## ```roc
	## Ui.button("Reset", {
	## 	on_press: Engine.does([profile.count.set(0), profile.name.set("")]),
	## })
	## ```
	##
	## The list is built once when you create the handler. Use [handle] or
	## [handle_by] to decide what to write when the event fires.
	does : List(Write(st)) -> HandlerOf(ctx, p)
		where [ctx.store : () -> Reach(ctx, st)]
	does = SharedEngine.does

	## `react(decide)` is an effect site's [Reaction] that writes the cells
	## `decide` names, given the value the request was issued for and its
	## result: an answer's whole transition, as `handle` is an event's.
	react : (r, result -> List(Write(st))) -> Reaction(ctx, r, result)
		where [ctx.store : () -> Reach(ctx, st)]
	react = SharedEngine.react

	## As `react`, where `decide` also receives `v`, read once when
	## the result arrives and before any of this decision's own writes.
	## Composed after another reaction (`Reaction.also`), the reading is
	## taken after that reaction has written.
	react_by : Signal(ctx, b), (b, r, result -> List(Write(st))) -> Reaction(ctx, r, result)
		where [ctx.store : () -> Reach(ctx, st)]
	react_by = SharedEngine.react_by

	## Describe a group of cells with a record builder. Groups can nest,
	## so a feature can declare its own fields and the app can include them
	## in a larger store.
	##
	## ```roc
	## contact = { name: Engine.cell(""), email: Engine.cell("") }.Engine.Cells
	## schema = { contact, notes: Engine.cell("") }.Engine.Cells
	## ```
	##
	## `whole` is the type of the entire store, `st` describes this group's
	## storage and `h` describes its handles.
	Cells(whole, st, h) : SharedEngine.Cells(whole, st, h)

	## Set a cell's initial value. Combine two or more fields with the
	## record builder.
	##
	## ```roc
	## { count: Engine.cell(0.U64), title: Engine.cell("") }.Engine.Cells
	## ```
	##
	## For a single field, use `map` to name the handle.
	##
	## ```roc
	## Engine.cell("").map(|source| { source })
	## ```
	cell : a -> Cells(whole, a, Cell(whole, a))
	cell = SharedEngine.cell

	## Keyed rows held in a table cell. Change them through the cell’s update
	## decision; table views reflect those writes in the same turn. A table
	## has no display order: its table views choose filtering and order.
	Table(k, v) : SharedEngine.Table(k, v)

	## Store rows by key. This task list uses integer keys and text titles.
	## The [table_view] and [RowCount] examples use its `tasks`
	## handles. Import `pf.Advanced` for the virtual viewport.
	##
	## ```roc
	## initial_tasks : Engine.Table(U64, Str)
	## initial_tasks = Engine.Table.empty({}).put(1.U64, "Check invoice")
	## task_store = Engine.store(
	## 	TaskList,
	## 	{
	## 		titles: Engine.table(initial_tasks),
	## 		search: Engine.cell(""),
	## 		selected_id: Engine.cell(1.U64),
	## 		viewport: Engine.cell(Advanced.Primitives.VirtualViewport.init({})),
	## 	}.Engine.Cells,
	## )
	## tasks = task_store.cells()
	## ```
	##
	## Use `Table.from_list` to load initial rows and handle duplicate keys.
	## Update a row through the cell to preserve the other rows.
	##
	## ```roc
	## Ui.button("Rename task", {
	## 	on_press: Engine.handle_by(tasks.selected_id.signal(), |id, _click|
	## 		[tasks.titles.update(|titles| titles.update(id, |_title| "Review invoice"))]),
	## })
	## ```
	##
	## A [table_view] updates its filter and order for the changed rows.
	## Replacing the table with `set` rebuilds every view, even if you
	## restore a saved copy. A reader of `tasks.titles.signal()` runs on
	## every write. A derived signal only refreshes its readers when its
	## result changes.
	table : Table(k, v) -> Cells(whole, Table(k, v), Cell(whole, Table(k, v)))
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	table = SharedEngine.table

	## `keep` selects rows. `sort` supplies the value used to order them.
	## Equal sort values preserve the order in which keys entered the table.
	QueryPlan(k, v, s) : SharedEngine.QueryPlan(k, v, s)

	## The part of a view that is drawn: `count` rows from position
	## `start` of the view's order. A window that reaches past the last row
	## draws the rows there are.
	Window : SharedEngine.Window

	## Show every matching row with `window: Engine.const(Engine.every_row)`.
	## Use this for a short list, such as the fields in a form. The cost
	## of moving a row grows with the number of mounted rows. Limit the
	## window for long lists.
	every_row : Window
	every_row = SharedEngine.every_row

	## Whether a view also sets the attribute of this name on its parent
	## element to the number of rows it keeps, in decimal. Pass
	## `count: Counted("virtual-count")` in [TableViewProps], [OrderedViewProps],
	## or [OrderedViewWhereProps] to report the full filtered count to a virtual
	## viewport.
	##
	## ```roc
	## {
	## 	window = tasks.viewport.signal().map(|viewport| viewport.window())
	## 	row_height = 32.F32
	## 	Advanced.Primitives.virtual_scroll(
	## 		{
	## 			row_height: Engine.const(row_height),
	## 			window_start: window.map(|slice| slice.start),
	## 			on_window: Engine.handle(|result| match result {
	## 				Ok(event) => [tasks.viewport.update(|viewport| viewport.apply_event(event))]
	## 				Err(_) => []
	## 			}),
	## 		},
	## 		[
	## 			Engine.table_view(
	## 				tasks.titles,
	## 				{
	## 					query: tasks.search.signal(),
	## 					plan: |search| { keep: |_id, title| title.contains(search), sort: |id, _title| id },
	## 					window,
	## 					count: Counted("virtual-count"),
	## 				},
	## 				|_id, title| Advanced.Primitives.box({ layout: { h: Px(row_height) } }, [Ui.text(title.signal())]),
	## 			),
	## 		],
	## 	)
	## }
	## ```
	##
	## The view must sit directly inside its parent element, outside any `each`
	## or table rows, and outside wrapper sites such as `state`, `derive`,
	## `selected_in`, `outbox`, and `resource`. Give the count attribute a
	## single writer.
	RowCount : SharedEngine.RowCount

	## Whether a view also answers an event of its parent element that names
	## rows by position: see [view_ranges] and [row_gestures].
	RowRanges(ctx, k, v) : SharedEngine.RowRanges(ctx, k, v)

	## An event of a view's parent element that the view answers with keys,
	## made by [view_ranges].
	ViewRanges(ctx, k) : SharedEngine.ViewRanges(ctx, k)

	## The gestures of a list whose rows the user selects, made by [row_gestures].
	RowGestures(ctx, k, v) : SharedEngine.RowGestures(ctx, k, v)

	## What the user did on a selectable list.
	Gesture : SharedEngine.Gesture

	## A gesture as the page sends it, with a sequence number and order number.
	AskedGesture : SharedEngine.AskedGesture

	## The selection that a gesture leaves.
	Chosen(k) : SharedEngine.Chosen(k)

	## The rows that the user dragged ([row_gestures]), and where they go.
	Moved(k) : SharedEngine.Moved(k)

	## What a list does with gestures ([row_gestures]).
	RowGesturesProps(ctx, k) : SharedEngine.RowGesturesProps(ctx, k)

	## `row_gestures(contacts, { event, order, answer, read })` lets the user
	## select the rows of a selectable table in a view of it. Give the view
	## `ranges: Selecting(...)`.
	row_gestures : Selectable(st, tb, k, v), RowGesturesProps(ctx, k) -> RowGestures(ctx, k, v)
		where [ctx.store : () -> Reach(ctx, st)]
	row_gestures = SharedEngine.row_gestures

	## A number identifying the table of a selection within its store.
	table_number : Selectable(st, tb, k, v) -> U64
	table_number = SharedEngine.table_number

	## What a page asks of a view's order: the order number it saw and the
	## windows to read.
	AskedRanges(t) : SharedEngine.AskedRanges(t)

	## The keys at one asked window, in the view's order.
	RangeKeys(t, k) : SharedEngine.RangeKeys(t, k)

	## Turn positions in a view's order into its rows' keys without evaluating
	## rows or reading the table.
	view_ranges : { event : EventType, order : AttrName, read : (Str -> AskedRanges(t)), on_keys : HandlerOf(ctx, Try(List(RangeKeys(t, k)), [OrderChanged])) } -> ViewRanges(ctx, k)
	view_ranges = SharedEngine.view_ranges

	## What a `table_view` shows of its table. `query` is plain data
	## the site can compare (the filter and order the user chose) and
	## `plan` turns it into the [QueryPlan] that selects and orders rows;
	## `window` is the part of that order to draw. `count` and `ranges` can be
	## left out: they report the kept row count ([RowCount]) and answer
	## position queries ([view_ranges]).
	TableViewProps(ctx, q, k, v, s) : SharedEngine.TableViewProps(ctx, q, k, v, s)

	## Filter the titles in the [table] example by the current search text
	## and show the matches in key order.
	##
	## ```roc
	## Engine.table_view(
	## 	tasks.titles,
	## 	{
	## 		query: tasks.search.signal(),
	## 		plan: |search| { keep: |_id, title| title.contains(search), sort: |id, _title| id },
	## 		window: Engine.const(Engine.every_row),
	## 	},
	## 	|_id, title| Ui.text(title.signal()),
	## )
	## ```
	##
	## The row template returns one element. It receives a key signal
	## and the row's [State]. The key stays fixed while the row is mounted.
	## Use `row.signal()` and `row.update(change)` to read and edit that row.
	## Use `lift_row` to bring a signal from the enclosing context into it.
	##
	## The view tracks ordered keys without copying the rows. A keyed write
	## updates the affected rows. A new query or a replacement table
	## rebuilds the index over the entire table. Changing the window only
	## requires comparing the old and new windows.
	##
	## The engine applies all changes from one event before updating the
	## window. Rows that move within it keep their local state. Rows that
	## leave lose it. New rows mount in display order.
	##
	## If a handler removes a row by key and then reads it in the same turn,
	## it sees the previous value. Reading a removed row after replacing
	## the entire table raises a contract error.
	table_view : Cell(st, Table(k, v)), TableViewProps(ctx, q, k, v, s), (Signal(ViewRow(ctx, k), k), State(ViewRow(ctx, k), v) -> Elem(ViewRow(ctx, k))) -> Elem(ctx)
		where [ctx.store : () -> Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, q.is_eq : q, q -> Bool, s.order_relative_to : s, s -> [Before, Same, After]]
	table_view = SharedEngine.table_view

	## Where a row goes in an [OrderedTable]: first, last, or just before or
	## just after the row of another key.
	Place(k) : SharedEngine.Place(k)

	## One write of an ordered table, as `OrderedTable.inverse` gives it and
	## `OrderedTable.apply` replays it: `Put` replaces a held key's row where
	## it is or adds an absent key at its place, `Move` moves a held key and
	## `Remove` removes one.
	OrderedWrite(k, v) : SharedEngine.OrderedWrite(k, v)

	## Keyed rows in the order the user placed them: a to-do list ordered by
	## hand, the cards of a column, the steps of a plan, an outline. A row is
	## found by its key, as in a [Table], and also has a place: a write says
	## which row moves and where it goes (`Before(key)`, `After(key)`,
	## `First`, `Last`), so moving one row writes one row, never the rank of
	## every row. Draw it with `ordered_view` or `ordered_view_where`.
	##
	## A write that cannot apply leaves the table as it was and records
	## nothing: `insert_at` of a key the table holds; `move`, `replace`,
	## `update` and `remove` of a key it does not; an anchor it does not hold;
	## a row anchored at itself; and a move to where the row already is. An
	## earlier write of the same event may have removed the row or the
	## anchor; a decision that must tell the user reads the table first.
	## `neighbours(key)` gives the keys around a row, for "move up" and "move
	## down". `inverse` undoes the last writing turn's rows and order alike.
	## Rows sorted by a field rather than placed by hand are a [Table] drawn
	## through a `table_view`.
	OrderedTable(k, v) : SharedEngine.OrderedTable(k, v)

	## Keep rows in an order the user controls. Given an ordered table cell
	## `steps` and a signal `selected_id` holding a step key, move that step
	## to the front.
	##
	## ```roc
	## Ui.button("Move to top", {
	## 	on_press: Engine.handle_by(selected_id, |id, _click|
	## 		[steps.update(|table| table.move(id, First))]),
	## })
	## ```
	##
	## Use `update` for individual moves. Setting or resetting the cell
	## replaces the whole table.
	ordered_table : OrderedTable(k, v) -> Cells(whole, OrderedTable(k, v), Cell(whole, OrderedTable(k, v)))
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	ordered_table = SharedEngine.ordered_table

	## Two cells of a store: a table whose rows the user can select, and the
	## selection. Describe them with [selectable_table] or
	## [selectable_ordered_table].
	Selectable(st, tb, k, v) : SharedEngine.Selectable(st, tb, k, v)

	## The cells of [selectable_table].
	SelectableTable(st, k, v) : SharedEngine.SelectableTable(st, k, v)

	## The cells of [selectable_ordered_table].
	SelectableOrderedTable(st, k, v) : SharedEngine.SelectableOrderedTable(st, k, v)

	## The opaque value that a selection's cell holds.
	RowPicks(k) : SharedEngine.RowPicks(k)

	## What the engine keeps of a selectable table's description, for [row_gestures].
	RowRules(tb, k, v) : SharedEngine.RowRules(tb, k, v)

	## The selected rows of one table of the store.
	RowSelection(st, k) : SharedEngine.RowSelection(st, k)

	## A table whose rows the user can select, starting with `rows`, and the
	## cell of its selection, which starts empty.
	selectable_table : { rows : Table(k, v), selectable : (k, v -> Bool) } -> Cells(whole, (Table(k, v), RowPicks(k)), SelectableTable(whole, k, v))
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	selectable_table = SharedEngine.selectable_table

	## [selectable_table] for rows in the order the user placed them.
	selectable_ordered_table : { rows : OrderedTable(k, v), selectable : (k, v -> Bool) } -> Cells(whole, (OrderedTable(k, v), RowPicks(k)), SelectableOrderedTable(whole, k, v))
		where [k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	selectable_ordered_table = SharedEngine.selectable_ordered_table

	## What a [selected_in] body's context adds to the one around it.
	Tallied(q, k) : SharedEngine.Tallied(q, k)

	## What [selected_in] tells its body: how many selected rows the view shows,
	## and the key of the row if exactly one is selected.
	ShownSelected(ctx, k) : SharedEngine.ShownSelected(ctx, k)

	## Observe the selected rows that a view with this query and plan shows.
	selected_in : SelectableTable(st, k, v), { query : Signal(ctx, q), plan : (q -> QueryPlan(k, v, s)) }, (ShownSelected(In(ctx, Tallied(q, k)), k) -> Elem(In(ctx, Tallied(q, k)))) -> Elem(ctx)
		where [ctx.store : () -> Reach(ctx, st), q.is_eq : q, q -> Bool, k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	selected_in = SharedEngine.selected_in

	## [selected_in] for an ordered table, with the `keep` of its [ordered_view_where].
	selected_in_ordered : SelectableOrderedTable(st, k, v), { query : Signal(ctx, q), keep : (q -> (k, v -> Bool)) }, (ShownSelected(In(ctx, Tallied(q, k)), k) -> Elem(In(ctx, Tallied(q, k)))) -> Elem(ctx)
		where [ctx.store : () -> Reach(ctx, st), q.is_eq : q, q -> Bool, k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	selected_in_ordered = SharedEngine.selected_in_ordered

	## A handler for a command on the selected rows that a view shows, in the
	## view's order.
	handle_shown : SelectableTable(st, k, v), { query : Signal(ctx, q), plan : (q -> QueryPlan(k, v, s)) }, (Iter(k), p -> List(Write(st))) -> HandlerOf(ctx, p)
		where [ctx.store : () -> Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, s.order_relative_to : s, s -> [Before, Same, After]]
	handle_shown = SharedEngine.handle_shown

	## [handle_shown] for an ordered table, with the `keep` of its [ordered_view_where].
	handle_shown_ordered : SelectableOrderedTable(st, k, v), { query : Signal(ctx, q), keep : (q -> (k, v -> Bool)) }, (Iter(k), p -> List(Write(st))) -> HandlerOf(ctx, p)
		where [ctx.store : () -> Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	handle_shown_ordered = SharedEngine.handle_shown_ordered

	## What an `ordered_view` shows of its table: `window` is the part of its
	## order to draw. `count` and `ranges` can be left out, as in
	## [TableViewProps].
	OrderedViewProps(ctx, k, v) : SharedEngine.OrderedViewProps(ctx, k, v)

	## `ordered_view(table, { window }, template)` renders one row for each
	## row of an ordered table cell in `window` of the table's order. The
	## template is the one a `table_view` takes, a row's key and a [State]
	## of its row, so one row component draws both.
	##
	## The view keeps no order of its own: mounting it, scrolling and a
	## whole rewrite cost the rows drawn, however long the table. A write of
	## a row re-evaluates that drawn row. A move or an insert in the window
	## is one move or one new row, and a move after the window draws
	## nothing. Rows read selections (`Selection.select`) as a table view's
	## rows do. A row removed from the table must not be read again by the
	## handler that removed it: that is a contract error.
	ordered_view : Cell(st, OrderedTable(k, v)), OrderedViewProps(ctx, k, v), (Signal(ViewRow(ctx, k), k), State(ViewRow(ctx, k), v) -> Elem(ViewRow(ctx, k))) -> Elem(ctx)
		where [ctx.store : () -> Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	ordered_view = SharedEngine.ordered_view

	## What an `ordered_view_where` shows of its table. `query` is plain data
	## the site can compare, and `keep` turns it into the test a row must pass;
	## `window` is the part of the rows kept to draw. `count` and `ranges` can
	## be left out, as in [TableViewProps], and are of the rows kept.
	OrderedViewWhereProps(ctx, q, k, v) : SharedEngine.OrderedViewWhereProps(ctx, q, k, v)

	## `ordered_view_where(table, { query, keep, window }, template)` draws
	## the rows of an ordered table that `keep(query)` lets through, in the
	## table's order: the active items of a list ordered by hand, or the
	## visible rows of an outline. `query` is plain data the view can
	## compare (a filter the user chose); `keep` turns it into the test.
	##
	## A write costs the rows it wrote: a row enters or leaves as `keep` now
	## answers, and a moved or inserted row finds its place against the
	## table's order. A change of `query` to an unequal value, a whole
	## rewrite and a turn that writes a large part of the table pass over the
	## table once.
	ordered_view_where : Cell(st, OrderedTable(k, v)), OrderedViewWhereProps(ctx, q, k, v), (Signal(ViewRow(ctx, k), k), State(ViewRow(ctx, k), v) -> Elem(ViewRow(ctx, k))) -> Elem(ctx)
		where [ctx.store : () -> Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, q.is_eq : q, q -> Bool]
	ordered_view_where = SharedEngine.ordered_view_where

	## An app's store: the cells it holds, their starting values, and the
	## cells it gives to readers. Build it once with `store`, as a top-level value a
	## module that composes the app can import, and hand it to
	## `program_store`.
	Store(st, h) : SharedEngine.Store(st, h)

	## Give each store its own tag and declare its cells together.
	## Use `profile` in handlers and pass `AppStore.store` to `program_store`.
	##
	## ```roc
	## AppStore := [Conduit].{
	## 	store = Engine.store(
	## 		AppStore.Conduit,
	## 		{ count: Engine.cell(0.U64), name: Engine.cell("") }.Engine.Cells,
	## 	)
	## }
	## profile = AppStore.store.cells()
	## ```
	##
	## The tag distinguishes stores even if their cells have identical
	## types. The compiler rejects a cell from another store.
	store : tag, Cells(Stored(tag, st), st, h) -> Store(Stored(tag, st), h)
	store = SharedEngine.store

	## The context inside a `state`, `derive` or resource body: it can read a
	## value of type `s` beside what `outer` can read. Signals and handlers
	## from `outer` enter with `lift`.
	In(outer, s) : SharedEngine.In(outer, s)

	## The context inside one row of an `each` template, nested in `outer`:
	## the row's text key and its item. Values and handlers from `outer`
	## enter with `lift_row`.
	Row(outer, item) : SharedEngine.Row(outer, item)

	## The context inside one drawn row of a `table_view`, nested in
	## `outer`: the table's key of the row, fixed for the drawn row's
	## lifetime. Values and handlers from `outer` enter with `lift_row`,
	## as in an `each` row.
	ViewRow(outer, k) : SharedEngine.ViewRow(outer, k)

	## How a row context `row`, nested in `outer`, gives its key of type `k`
	## to a reader: the answer of the `row_key` method a [Row] and a
	## [ViewRow] have, and nothing else does. A function that must run
	## directly in a row asks for it, as `Selection.select` and `lift_row` do:
	## `where [row.row_key : () -> Engine.KeyReach(row, outer, k)]`. It is
	## opaque: only the engine builds one.
	KeyReach(row, outer, k) : SharedEngine.KeyReach(row, outer, k)

	## A read-only signal of type `a`, readable in context `ctx`.
	##
	## A signal declares what it reads when it is built; dependencies are never
	## discovered by running a reader. Only readers of what a turn wrote are
	## re-evaluated. Make a signal with `const`, `State.signal`, `Cell.signal`,
	## a [RowRef] accessor or `derive`, then transform it with `map` and `map2`.
	## A varying signal is a recipe, not a cache: its mapping functions run each
	## time its reader is re-evaluated. A constant maps once at construction.
	## Mapping functions must be pure and should be cheap
	## (`derive` memoises an expensive or shared result).
	##
	## `map2` has the shape Roc's record builder calls, so several signals
	## combine into one signal of a record, which reads what all of them
	## read: `{ filter: cells.filter.signal(), sort: cells.sort.signal() }.Engine.Signal`.
	## It is how a decision takes a reading of several cells (`handle_by`,
	## `react_by`) and how a table view's query is made of two.
	Signal(ctx, a) : SharedEngine.Signal(ctx, a)

	## An event handler usable in context `ctx`: what an event writes, given
	## a payload of type `p`. An attach function chooses the payload kind, so
	## text and received files use the same reducers, decisions and composition. Make one with the [State] methods for local state, or
	## with `handle` for the store's cells, and attach it with `on`,
	## `on_click` or a `Ui` control. A handler runs once per event, in the
	## turn that delivers it.
	HandlerOf(ctx, p) : SharedEngine.HandlerOf(ctx, p)

	## Text events use the generic handler family with a text payload.
	Handler(ctx) : SharedEngine.Handler(ctx)

	## File events use that same family with received handles and refusals.
	FilesHandler(ctx) : HandlerOf(ctx, Received)

	## A file the user gave the app, or a range of one (`File.slice`): a handle
	## with its `name`, `size` and `mime` type. Send it to a worker task in the
	## task's input and read its bytes in the job with `read!` or `contents!`.
	## For a small file, `read_bytes({})` and `read_utf8({})` ask for its bytes
	## on the UI thread instead. A file stays available while any value holds
	## it, and is released when nothing does.
	File : FileInternal.File

	## The files one event delivered, and how many more it carried than the
	## instance could hold (they were not delivered).
	Received : FileInternal.Received

	## How much a read of a file into memory accepts: `max_bytes`, 8 MiB unless
	## the app says otherwise (`file.read_bytes({ max_bytes: n })`), under the
	## host ceiling.
	ReadProps : FileInternal.ReadProps

	## Cache policy for HTTP requests.
	Cache : ServiceWire.Cache

	## Credential policy for HTTP requests.
	Credentials : ServiceWire.Credentials

	## An awaited request with typed success and failure. Return asks from an
	## effect plan, and map their answers when the plan mixes different requests.
	## `sent` exposes the original request for pure request/answer tests.
	Ask(output, error) : SharedEngine.Ask(output, error)

	## An HTTP response at any status, for applications that classify statuses.
	Response : ServiceWire.Response

	## Why an HTTP request produced no response.
	HttpFailure : ServiceWire.HttpFailure

	## A non-zero duration in milliseconds (1 to 4,294,967,295 ms). Numeric
	## literals check this while compiling, so `Ms(0)` and `Engine.interval(0)`
	## are compile errors; computed durations enter through `Milliseconds.from_u32`.
	Milliseconds : SharedEngine.Milliseconds

	## Issue a command, which has no result, alongside a plan's typed asks.
	command : Command -> Ask(output, error)
	command = SharedEngine.command

	## Ask for a 2xx response body, treating other statuses as HttpError.Status.
	http_body : HttpProps -> Ask(Str, HttpError)
	http_body = |props| HostEffects.http(props).map(
		|result| match result {
			Ok(response) => if (response.status >= 200 and response.status < 300) Ok(response.body) else Err(Status(response.status))
			Err(error) => Err(error)
		},
	)

	## Request current boot facts and declared storage/media values after
	## construction. The normal in-flight bound applies; admission beyond it,
	## or a host that cannot run the sampler, answers `Err(Refused)`. A sampler
	## past its deadline answers `Err(TimedOut)`, and `Err(Unavailable(fact))`
	## names the fact Windows could not supply: `Clock`, `Seed`, or `TimeZone`
	## (no offsets cover the sample instant).
	environment : {} -> Ask(Boot, EnvironmentError)
	environment = Environment.snapshot

	## Sample the wall clock once after the delay; `timer(0)` is a legal sample.
	## `Unavailable` means Windows reported a wall clock outside signed Unix
	## milliseconds.
	timer : U32 -> Ask(I64, [Refused, Unavailable])
	timer = HostEffects.timer

	## Sample the wall clock on each interval tick until its site is disposed.
	## A tick whose wall clock cannot be read delivers `Unavailable`, and the
	## interval keeps running.
	interval : Milliseconds -> Ask(I64, [Refused, Unavailable])
	interval = HostEffects.interval

	## Queue a follow-up in this turn, answered with an empty value.
	again : {} -> Ask({}, error)
	again = SharedEngine.again

	## Follow matching changes for a declared media query.
	media_changes : Str -> Ask(Bool, [Refused])
	media_changes = Environment.media_changes

	## Read one local-storage key, distinguishing absence from empty text.
	storage_get : Str -> Ask(Str, [Missing, Refused])
	storage_get = |key| HostEffects.storage_get(Local, key)

	## Read one session-storage key with the same absence semantics.
	session_get : Str -> Ask(Str, [Missing, Refused])
	session_get = |key| HostEffects.storage_get(Session, key)

	## Follow changes to a local-storage key.
	storage_changes : Str -> Ask([Set(Str), Removed], [Refused])
	storage_changes = HostEffects.storage_changes

	## Follow failures of writes to local/session storage.
	storage_write_failures : {} -> Ask({ store : [Local, Session], key : Str, reason : [Quota, Unavailable] }, [Refused])
	storage_write_failures = HostEffects.storage_write_failures

	## Set the application window title.
	title : Str -> Command
	title = HostEffects.title

	## Write a text key in local or session storage.
	storage_set : [Local, Session], { key : Str, value : Str } -> Command
	storage_set = HostEffects.storage_set

	## Remove a text key from local or session storage.
	storage_remove : [Local, Session], Str -> Command
	storage_remove = HostEffects.storage_remove

	## Object URLs are unavailable on native Windows (`Err(Unavailable)`).
	object_url : File -> Ask(Str, FileError)
	object_url = FileInternal.File.object_url

	## Ask for the SHA-256 digest of the file or range without copying it into memory.
	sha256 : File -> Ask(List(U8), FileError)
	sha256 = FileInternal.File.sha256

	## Read a bounded file or range into memory as bytes.
	read_bytes : File, ReadProps -> Ask(List(U8), FileError)
	read_bytes = FileInternal.File.read_bytes

	## Read a bounded file or range into memory as UTF-8 text.
	read_utf8 : File, ReadProps -> Ask(Str, FileError)
	read_utf8 = FileInternal.File.read_utf8

	## HTTP options; only the URL is required.
	HttpProps : HostEffects.HttpProps

	## Send an HTTP request and inspect any returned status.
	http : HttpProps -> Ask(Response, HttpFailure)
	http = HostEffects.http

	## A piece of state as context `ctx` sees it, holding an `s`.
	## `state` makes a local one, `Cell.state` gives a cell as one, and a
	## table view gives each drawn row its row as one.
	##
	## Read it with `signal`; write it only through handlers (`update`, `set_value`,
	## ...) and reactions (`on_result`). A write marks the state changed and its
	## readers refresh; equality pruning happens where the value is read (text,
	## attributes, rows, `derive`), not at the state, so a reducer that returns an
	## equal value still costs a refresh pass but emits no scene updates. Reducers
	## receive the value uniquely owned, so list and record updates happen in place.
	State(ctx, s) : SharedEngine.State(ctx, s)

	## What each drawn row of an `each` or a `table_view` sees as a
	## function of its key, read in the row with `select`. A selection
	## knows which keys a change concerns, so a change re-evaluates only the
	## drawn rows of those keys instead of every row. Make one with `keyed`
	## (one selected key), `keyed_maybe` (one key or none) or `keyed_table`
	## (a table cell: a set of keys, or state that belongs to a key).
	Selection(outer, k, v) : SharedEngine.Selection(outer, k, v)

	## `keyed(selected, yes, no)`: rows whose key equals `selected` see `yes`, all
	## others `no`. Read through `select`, a change of `selected`
	## re-evaluates exactly the previously and the newly selected rows instead of
	## every row.
	keyed : Signal(ctx, k), v, v -> Selection(ctx, k, v)
		where [k.is_eq : k, k -> Bool]
	keyed = SharedEngine.keyed

	## `keyed_maybe(selected, yes, no)`: as `keyed`, for a selection that may
	## name no row (`Unselected`), such as a focused row of a table whose keys
	## are numbers with no spare value. A change re-evaluates at most the row
	## it leaves and the row it selects.
	keyed_maybe : Signal(ctx, [Selected(k), Unselected]), v, v -> Selection(ctx, k, v)
		where [k.is_eq : k, k -> Bool]
	keyed_maybe = SharedEngine.keyed_maybe

	## Look up each row's key in another table. The lookup returns the
	## stored row or `Err(Missing)`. For example, use a table of empty
	## records as a set of selected keys.
	##
	## ```roc
	## picked = Engine.keyed_table(selected_keys, |held| held.is_ok())
	## ```
	##
	## Read `picked.select()` inside the row template. A change to a key
	## only refreshes mounted rows with that key. Replacing the table or
	## changing as many keys as there are mounted rows refreshes all of
	## them. A plain signal on the whole table runs on every write.
	keyed_table : Cell(st, Table(k, a)), (Try(a, [Missing]) -> v) -> Selection(ctx, k, v)
		where [ctx.store : () -> Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher]
	keyed_table = SharedEngine.keyed_table

	## The current row of an `each` template. The template runs once per `each`
	## site, not once per row, so it reads the row through these accessors rather
	## than receiving a row value.
	RowRef(outer, item) : SharedEngine.RowRef(outer, item)

	## An attribute, event listener or focus reference on an element, in context
	## `ctx`. Make one with `attr`, `attr_s`, `attr_presence`, `class`,
	## `class_s`, `test_id`,
	## `test_id_s`, `on`, `on_click`, `ref` or `ref_s`.
	Attr(ctx) : SharedEngine.Attr(ctx)

	## A piece of UI in context `ctx`: an element, a text node or a dynamic site
	## (`state`, `derive`, `resource`, `when`, `switch`, `remount_on`, `each`,
	## `table_view` or an effect site).
	## An `Elem` is a description; the engine mounts it once and afterwards updates
	## only what reads a state or cell the turn wrote.
	Elem(ctx) : SharedEngine.Elem(ctx)

	## `state(init, body)` holds local state, starting at `init`, for the elements
	## `body` builds. There is one instance per mount of the site (so one per row
	## inside an `each` row) and it lives as long as the enclosing scope: it is
	## dropped when its branch or row is disposed, and starts again at
	## `init` if remounted. Values from the enclosing context enter `body` with
	## `lift`. Contexts nest without limit: past 64 nested states or derived
	## signals on one path a
	## write can cost a few extra evaluations, which equality pruning discards.
	state : s, (State(In(ctx, s), s) -> Elem(In(ctx, s))) -> Elem(ctx)
	state = SharedEngine.state

	## A list of items whose text keys are unique by construction, for `each`.
	## Build one from outside data with `Rows.from_list` (which answers
	## `DuplicateKey(key)` rather than poisoning), keep the first item of each
	## key with `Rows.distinct`, or key by 0-based position with
	## `Rows.by_position`. Draw a part with `Rows.slice`, combine with
	## `Rows.union`, and read the keys with `Rows.keys`.
	Rows(item) : SharedEngine.Rows(item)

	## `each(rows, template)` renders one row per keyed item of `rows`.
	## The engine matches rows by key. A row that moves keeps its state.
	## Unchanged items need no work. When an item changes, only the parts
	## of its row that read the item run again.
	##
	## `template` runs once per site against a [RowRef] and must return a single
	## element. Keys are unique by construction (`Rows`). A row may name an element
	## with `ref_s`, usually from its key; reference names must be unique among
	## live elements, and the empty name names nothing.
	each : Signal(ctx, Rows(item)), (RowRef(ctx, item) -> Elem(Row(ctx, item))) -> Elem(ctx)
		where [item.is_eq : item, item -> Bool]
	each = SharedEngine.each

	## `when(cond, yes, no)` builds only the branch `cond` selects, and rebuilds it
	## when `cond` changes, disposing the old branch with everything it owns.
	## Because the unselected branch is never built, recursive UI can be expressed
	## directly.
	when : Signal(ctx, Bool), (() -> Elem(ctx)), (() -> Elem(ctx)) -> Elem(ctx)
	when = SharedEngine.when

	## `switch(sel, cases, body)` builds `body(k)` for the current value `k` of
	## `sel`, and rebuilds it when `sel` changes to a different case. `cases` lists
	## every value `sel` can take, so the site listens to everything any branch
	## could read; a value outside `cases` is a contract error.
	switch : Signal(ctx, k), List(k), (k -> Elem(ctx)) -> Elem(ctx)
		where [k.is_eq : k, k -> Bool]
	switch = SharedEngine.switch

	## Rebuild a subtree when the key changes. For the [table] example,
	## start a fresh draft each time the user selects another task.
	##
	## ```roc
	## Engine.remount_on(tasks.selected_id.signal(), ||
	## 	Engine.state("", |draft|
	## 		Ui.text_field(draft.signal(), {
	## 			label: "Private note",
	## 			on_input: draft.set_value(|_old, text| text),
	## 		})))
	## ```
	##
	## A new key removes the old nodes, resets local state and cancels timers
	## and subscriptions. Pending requests still finish. The engine skips
	## writes to disposed state. Keep the key small because the engine saves
	## it to compare with the next value.
	remount_on : Signal(ctx, k), (() -> Elem(ctx)) -> Elem(ctx)
		where [k.is_eq : k, k -> Bool]
	remount_on = SharedEngine.remount_on

	## `derive(input, body)` evaluates `input` once per change of what it
	## reads and gives `body` the result as a new signal. Readers inside `body` that
	## read only the derived value do no work while it is equal to the previous
	## result, so use `derive` for a value that is expensive or read in many
	## places. Values from the enclosing context enter `body` with `lift`.
	derive : Signal(ctx, a), (Signal(In(ctx, a), a) -> Elem(In(ctx, a))) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool]
	derive = SharedEngine.derive

	## A request from an effect site.
	##
	## Commands are emitted and forgotten: `Push` and `Replace` (history), `Title`,
	## `StorageSet` and `StorageRemove` (local storage), and `Focus`, `Blur` and
	## `SelectText` on a reference named with `ref` (resolved at the end of the
	## turn; a reference that is not mounted then is counted stale). With
	## `PortCommand` and `Save` they are the tags of [Command].
	##
	## In an [Ask], awaited requests deliver typed results to the site's
	## [Reaction]. The underlying request kinds `Http`,
	## `StorageGet` and `Timer` deliver one; `Interval`, `Popstate`,
	## `OnlineChanges` and `VisibilityChanges` are subscriptions that deliver any
	## number until their site is disposed. `Self` asks for a follow-up turn whose
	## result is `Now`, so a site can write state in response to its value changing.
	## `Http`'s `timeout_ms` of 0 means no timeout; it is capped at 10 minutes.
	##
	## `Work` runs a job of the worker task registered under `task` (see
	## `Program.with_workers`) on `input`, off the page's thread, where it may
	## read the `files` its input holds through effects and answer with files
	## of its own; it delivers one `Work` answer or `WorkLost(fault)`.
	## `timeout_ms` 0 means no timeout; it is capped at 10 minutes and
	## delivers `Timeout` when it expires. `on_dispose` says whether disposing
	## its site stops the job (`Stop`, like a timer) or keeps it, delivering
	## its answer to the nearest surviving ancestor (`Keep`); `on_cancel`
	## whether a cancelled running job ends its worker (`Stop`) or completes
	## with its answer dropped (`Finish`). A preparation's task is `Prepared`,
	## its input led by the preparation's. Issuing work for a task that is not
	## registered is a contract error. Apps use the typed API, `Worker`,
	## which builds it.
	##
	## Use `file.read_bytes({})` or `file.read_utf8({})` for small files.
	## Both default to an 8 MiB read limit. Use `file.sha256()` to compute
	## a digest without loading the bytes into the UI. Windows returns
	## `Err(Unavailable)` for `file.object_url()`. Disposing the requesting
	## element cancels these operations.
	## `Upload` is an HTTP request whose body is a file (`File.upload`): it is
	## answered and kept as `Http` is.
	##
	Request : SharedEngine.Request

	## The opaque operands of a platform service. Use its typed ask to build
	## the request and retain the reader for its answer.
	ServiceRequest : SharedEngine.ServiceRequest

	## A service command constructed by a typed platform operation, such as
	## a port's send. Include it in an effect plan or a scope's cleanup.
	ServiceCommand : SharedEngine.ServiceCommand

	## An answer to a platform service. Its typed operation reads it.
	ServiceResult : SharedEngine.ServiceResult

	## A request that is emitted and forgotten: the commands of [Request],
	## and nothing that awaits a result. It is what the plan of an
	## `on_cleanup` returns, where a request that awaits a result would
	## outlive the scope that asked for it: this type has no such tag, so a
	## cleanup that asks for one does not compile.
	##
	## Each tag carries what the tag of the same name in [Request] carries,
	## and a value written as a tag (`Title("Inbox")`), or built by
	## `File.download` or a port command's `send`, fits a list of either type.
	Command : SharedEngine.Command

	## The result of an awaited request, consumed by typed service asks.
	Result : SharedEngine.Result

	## File operations report the reason a request failed.
	##
	## - `Unreadable` means the host could no longer read the file.
	## - `TooLarge` means the operation exceeded its limit. For UI reads,
	##   `max_bytes` defaults to 8 MiB and the host also enforces a ceiling.
	## - `InvalidUtf8` means a text read encountered invalid UTF-8.
	## - `Unavailable` includes object URLs on Windows.
	## - `Refused` means the app reached its in-flight request limit.
	## - `OutsideFile` means a read or slice extends past the file.
	##
	## A worker that propagates a file error reports it as `Failed(error)`.
	FileError : FileInternal.FileError

	## Why a `Work` request produced no answer: the worker's instance faulted
	## running the job (`Contract`, `ResourceLimit`, `OutOfMemory`, `AppCrash`,
	## `ExpectFailed`, and `Internal`, the fault classes of an instance; `ResourceLimit`
	## also when the page has no room for the files of an answer), the
	## host has no workers enabled (`Grants.workers` missing) or a job running on
	## the UI thread reached a worker-only effect (`Unavailable`), the worker itself failed
	## (`Executor`), a handle the request carried was not the page's to send
	## (`HandleUnavailable`: it was sent already, closed, or carried twice; a
	## handle of a kind that moves goes with the request that carries it), or
	## the request gave a handle of a kind that moves to a preparation, whose
	## state outlives it (`ExclusiveInPreparation`). `Interrupted` is a job
	## the host stopped for memory after it had called a waiting effect: it
	## may have acted on the outside world, so it is not run again. The
	## diagnostic goes to the page's console, never into the result.
	WorkFault : WorkerRuntime.WorkFault

	## Why an HTTP request did not produce a successful response, as `http_body`
	## reports it: the host could not reach the server (`Network`, with the
	## transport error message), the request's `timeout_ms` expired (`Timeout`), the
	## server answered outside 2xx (`Status`), or the in-flight bound refused the
	## request (`Refused`).
	HttpError : [Network(Str), Timeout, Status(U16), Refused]

	## A file a task's job is writing: make one with `Files.build!`, append
	## to it with `append!` and `append_file!`, and `finish!` it into a
	## [File]. It lives only in the job that opened it, and holds at most
	## 64 MiB; `Files.BuildError` lists what its operations answer.
	Builder : FileInternal.Builder

	## What an effect site does with a result: what it writes, given the value
	## the request was issued for and its typed result. Make one with `State.on_result`
	## for local state or with `react` for the store's cells, or use `ignore`.
	## `first.also(second)` runs both on one result, in order, as one atomic
	## transition, the second seeing the first's writes, like `Handler.also`.
	## `with_progress(props, handler)` attaches a separate sampled transfer
	## reaction to this site’s HTTP, upload and fetch requests. The handler
	## receives the original issued-for item; a report keeps its request live.
	## Composing attached reactions with `also` runs their progress writes in
	## operand order, atomically, at the smaller requested interval. Calling
	## `with_progress` again replaces the resulting attachment.
	Reaction(ctx, a, result) : SharedEngine.Reaction(ctx, a, result)

	## A sampled count from one transfer, with a truthful known or unknown total.
	Transfer : SharedEngine.Transfer

	## A progress handler receives the original issued-for item and sampled counts.
	ProgressReaction(ctx, a) : SharedEngine.ProgressReaction(ctx, a)

	## The requested sampling interval, with a 16 ms minimum.
	ProgressProps : SharedEngine.ProgressProps

	## Turn a sampled count into a pure decision over store cells.
	react_progress : (a, Transfer -> List(Write(st))) -> ProgressReaction(ctx, a)
		where [ctx.store : () -> Reach(ctx, st)]
	react_progress = SharedEngine.react_progress

	## A reaction that discards every result, for sites that only issue commands.
	ignore : {} -> Reaction(ctx, a, result)
	ignore = SharedEngine.ignore

	## `on_cleanup(name, v, plan)` runs `plan` on `v`, read in the scope's last
	## environment, when the scope this site is mounted in is disposed, and issues
	## the commands in the disposing turn. A plan returns [Command]s (history,
	## title, storage writes, focus, port commands, saves): a request that awaits
	## a result would outlive its owner, and the type has none, so the compiler
	## rejects it. Each run is counted by `name`. The site renders nothing and
	## reads nothing while it is live.
	on_cleanup : Str, Signal(ctx, a), (a -> List(Command)) -> Elem(ctx)
	on_cleanup = SharedEngine.on_cleanup

	## A cleanup site that issues nothing and only counts its runs under `name`.
	cleanup : Str -> Elem(ctx)
	cleanup = SharedEngine.cleanup

	## `watch(v, plan, reaction)` issues `plan(v)` when the site mounts and again
	## whenever `v` changes to an unequal value; results go to `reaction`. Awaited
	## requests belong to the site: when it is disposed, its subscriptions,
	## timers, operations on files and worker jobs are cancelled, and admitted
	## `Http`, `Upload`, `Fetch` and `StorageGet` requests, port calls and the
	## jobs of tasks that say `on_dispose: Keep` are delivered to the nearest
	## surviving ancestor instead. At most 32 requests are
	## in flight by default (see `program_boot`); beyond that a request is answered
	## with `Refused`.
	watch : Signal(ctx, a), (a -> List(Ask(output, error))), Reaction(ctx, a, Try(output, error)) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool]
	watch = SharedEngine.watch

	## Keep every request while accepting only the latest issuing step's results.
	## Older results and progress still count as delivered to the site, but run
	## neither their retained reader nor their reaction. After disposal, a kept
	## request must also still match this signal in its surviving ancestor.
	## A changed value with an empty plan invalidates the older step too.
	## Subscriptions are a contract error here; use watch_latest to stop them.
	keep_current : Signal(ctx, a), (a -> List(Ask(output, error))), Reaction(ctx, a, Try(output, error)) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool]
	keep_current = SharedEngine.keep_current

	## Like `watch`, but issues only when `v` changes after mount, never for its
	## initial value.
	watch_changes : Signal(ctx, a), (a -> List(Ask(output, error))), Reaction(ctx, a, Try(output, error)) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool]
	watch_changes = SharedEngine.watch_changes

	## `watch_latest(v, plan, reaction)` issues like `watch` (at mount, and whenever `v`
	## changes to an unequal value) but keeps only the requests of the current
	## value: the latest value wins. Before it issues for a new value, every
	## awaited request it still owns from earlier ones is cancelled, whatever its
	## kind (an `Http` request is aborted, a subscription stops, a timer is
	## cleared), and follow-ups or refusals still queued for it are dropped, all
	## counted (`cancelled`, `stale`). A late answer for a superseded value never
	## reaches `reaction`, so a search box or a selected item needs no request
	## serial in its state. A `plan` that returns `[]` makes a change a pure
	## cancel.
	##
	## Supersession is this site's explicit policy; `watch` and `watch_changes` never
	## cancel what they issued. Disposal follows `watch`: subscriptions and timers
	## stop, and admitted `Http` and `StorageGet` requests of the current value
	## are delivered to the nearest surviving ancestor. A change costs one read of
	## `v` plus work linear in the requests the site owns.
	watch_latest : Signal(ctx, a), (a -> List(Ask(output, error))), Reaction(ctx, a, Try(output, error)) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool]
	watch_latest = SharedEngine.watch_latest

	## `resource(input, cfg, body)` gives `body` a signal whose value follows
	## results of the requests issued for `input`. `Worker.resource` and
	## `Port.resource` follow one answer; use this form for another value,
	## such as a count of answers or a list built from several.
	##
	## At mount the value starts at `cfg.pending(cfg.init, a)` for the input's
	## value `a`, and `cfg.plan(a)` is issued. When `input` changes to an unequal
	## value, the site supersedes requests as `watch_latest` does, sets its value
	## to `cfg.pending(s, a)` and issues `cfg.plan(a)`, in one pass before `body`
	## reads the signal. The turn that changed the input therefore shows the
	## start of the new request, such as a loading state keeping the old answer.
	## Each result for a request the site owns sets the value to
	## `cfg.resolve(s, a, res)`, with the value `a` it was issued for.
	##
	## Readers of only this signal do no work when `pending` or `resolve`
	## returns a value equal to the previous one. To compare, the site holds
	## that previous value while they run, so they receive it shared: keep it
	## small, or build a fresh value rather than update a large one in place.
	## The value lives as long as the site's scope. Disposal drops it, stops
	## the site's scoped requests, and reparents admitted requests to the
	## nearest surviving ancestor, where writes to the retired state are
	## skipped and counted. Signals from outside enter `body` with `lift`.
	resource : Signal(ctx, a), { init : s, pending : (s, a -> s), plan : (a -> List(Ask(output, error))), resolve : (s, a, Try(output, error) -> s) }, (Signal(In(ctx, s), s) -> Elem(In(ctx, s))) -> Elem(ctx)
		where [a.is_eq : a, a -> Bool, s.is_eq : s, s -> Bool]
	resource = SharedEngine.resource

	## What a resource that follows one answer holds (`Worker.resource`,
	## `Port.resource`): whether a request for the current input is in flight,
	## and the latest answer.
	##
	## - `request` is `Pending` from the turn the input changes until its
	##   answer arrives, and `Idle` otherwise.
	## - `answer` is `Unanswered` before the first answer, `Answered(output)`
	##   once there is one, or `Failed(error)` when a request produced none.
	##   A new input keeps the previous answer, so a view can go on showing it
	##   while the next one is wanted.
	##
	## `remote.answered()` reads the latest answer as a `Try`: `?? default`
	## shows a fallback, `.map_ok(f)` picks from it, and a handler matches
	## `Ok(output)`. It keeps the answer while a newer request is pending,
	## and is `Err(NoAnswer)` before the first answer and after a failure.
	Remote(output, error) : SharedEngine.Remote(output, error)

	## One job of a gathered question: `Working`, `Answered(output)` or
	## `Failed(error)`.
	JobState(output, error) : SharedEngine.JobState(output, error)

	## What a `gather` resource holds: `jobs`, the current question's jobs in
	## input order, each shown as it settles, `all`, the whole list as a
	## [Remote]: `Pending` while any job works, `Answered(outputs)` in input
	## order once every job has answered, `Failed(error)` (the first in
	## input order) once none works and one failed, and the previous
	## question's answer meanwhile, and `working`, counting the jobs that have
	## yet to answer.
	Gathered(output, error) : SharedEngine.Gathered(output, error)

	## `gather(ask, inputs, body)` asks `ask(input)` for each input, all at
	## once, and gives `body` a signal gathering the answers (see
	## [Gathered]): a worker task's jobs over shards of one question, an HTTP
	## request per URL, or a port call per item (`Worker.gather` adapts tasks
	## directly). An empty list is answered at once with `[]`.
	##
	## A new, unequal list stops every request of the old one and asks
	## again, as `resource` does; an equal list asks nothing. Each request
	## takes a slot of the in-flight bound, and one refused there is its
	## job's `Failed`, so split a question into no more parts than the bound
	## allows (32 by default). Disposal follows `resource`.
	gather : (input -> Ask(output, error)), Signal(ctx, List(input)), (Signal(In(ctx, Gathered(output, error)), Gathered(output, error)) -> Elem(In(ctx, Gathered(output, error)))) -> Elem(ctx)
		where [input.is_eq : input, input -> Bool, output.is_eq : output, output -> Bool, error.is_eq : error, error -> Bool]
	gather = SharedEngine.gather

	## An outbox as context `ctx` sees it: what a handler posts for its
	## sender to send. [outbox] makes a local one, and `OutboxCell.outbox`
	## gives one of the store.
	##
	## It names its sender and holds no posts, so a copy of it in a state
	## below the sender loses none. A turn may post several times, and to
	## several outboxes, and all its posts are sent when it ends.
	Outbox(ctx, a) : SharedEngine.Outbox(ctx, a)

	## What the layer of an [outbox] holds, as `In(ctx, Engine.Posts(item))`
	## names it. Nothing in an app reads it.
	Posts(a) : SharedEngine.Posts(a)

	## What sends the posts of an outbox: [on_post] or [on_post_by].
	Sender(ctx, a) : SharedEngine.Sender(ctx, a)

	## The sender of one outbox of the store, for `Store.sending`.
	StoreSender(st) : SharedEngine.StoreSender(st)

	## `outbox(sender, body)` gives `body` an outbox of its own, as [state]
	## gives it a state, and `sender` sends what is posted to it. Each mount
	## has its own, so a component or a row can keep its requests to itself.
	## `sender` reads and writes what is around the outbox. In `body` those
	## values enter with `lift`.
	outbox : Sender(ctx, a), (Outbox(In(ctx, Posts(a)), a) -> Elem(In(ctx, Posts(a)))) -> Elem(ctx)
	outbox = SharedEngine.outbox

	## An outbox of the store: post with `cells.saving.post(item)`, a [Write]
	## in the list that a decision returns, next to the writes that change the
	## cells.
	OutboxCell(st, a) : SharedEngine.OutboxCell(st, a)

	## The description of an outbox of the store, a field of the record that
	## its cells are described with. Its sender goes in the list of
	## `Store.sending`. A group's reset doesn't take a post back.
	outbox_cell : {} -> Cells(whole, Posts(a), OutboxCell(whole, a))
	outbox_cell = SharedEngine.outbox_cell

	## `on_post(plan, reaction)` sends the posts of the outbox that it is
	## given to ([outbox], `Store.sending`): at the end of a turn that posted,
	## it issues `plan(item)` for each post, in the order in which they were
	## made, and each result reaches `reaction` with the item it was posted
	## with. When as many requests are in flight as the app may have, a posted
	## request waits and is sent as soon as another is answered.
	on_post : (a -> List(Ask(output, error))), Reaction(ctx, a, Try(output, error)) -> Sender(ctx, a)
	on_post = SharedEngine.on_post

	## [on_post] whose plan is also given a reading, taken only when a post is
	## sent. The site and its requests keep the small item, not the reading;
	## the reaction receives that same posted item.
	on_post_by : Signal(ctx, reading), (reading, item -> List(Ask(output, error))), Reaction(ctx, item, Try(output, error)) -> Sender(ctx, item)
	on_post_by = SharedEngine.on_post_by

	## Environment facts from a boot-based first render or an environment
	## request.
	Boot : HostBoot.Facts

	## Why `environment` produced no snapshot.
	EnvironmentError : Environment.Error

	## The user's UTC offsets over an inclusive millisecond span, as boot
	## measured them (`boot.zone`).
	Zone : HostBoot.Zone

	## An offset of zero covering the entire I64 wall-clock range.
	utc : Zone
	utc = HostBoot.utc

	## A session draft read before mount, or Missing when no value was stored.
	boot_session : Boot, Str -> Try(Str, [Missing])
	boot_session = HostBoot.boot_session

	## Keep the leave warning while any live guard reads True.
	## This site renders nothing, takes no in-flight slot and settles once per turn.
	guard_leave : Signal(ctx, Bool) -> Elem(ctx)
	guard_leave = SharedEngine.guard_leave

	## Text from the native paste event, or a refusal at the deployment's bound.
	Paste : SharedEngine.Paste

	## Deliver a checkbox's or radio's Boolean checked state on change.
	on_checked : HandlerOf(ctx, Bool) -> Attr(ctx)
	on_checked = SharedEngine.on_checked

	## Attach text paste through the typed payload codec, preventing its default.
	on_paste_text : HandlerOf(ctx, Paste) -> Attr(ctx)
	on_paste_text = SharedEngine.on_paste_text

	## The boot value of a declared storage key, or `Missing` if it has none.
	boot_storage : Boot, Str -> Try(Str, [Missing])
	boot_storage = HostBoot.boot_storage

	## The boot value of a declared environment variable, or `Missing` if it was
	## unset (or undeclared). Distinguishes an empty string `Ok("")` from `Err(Missing)`.
	boot_env : Boot, Str -> Try(Str, [Missing])
	boot_env = HostBoot.boot_env

	## A declared media query's first-paint value, or Undeclared for a query
	## absent from ProgramProps.media. Test that error in the app's pure logic.
	boot_media : Boot, Str -> Try(Bool, [Undeclared])
	boot_media = HostBoot.boot_media

	## The allowlisted custom-scheme URL passed when launching the app, or `NoUrl`
	## when launched normally (or when the argument's scheme was not declared in
	## `ProgramProps.url_schemes`).
	boot_url : Boot -> Try(Str, [NoUrl])
	boot_url = HostBoot.boot_url

	## A signal that never changes. It reads no state or cell, so it triggers no refresh.
	const : a -> Signal(ctx, a)
	const = SharedEngine.const

	## Build a low-level element from a checked tag, attributes, and children.
	## Prefer `Ui` controls or `Advanced.Primitives` for native UI trees.
	element : Tag, List(Attr(ctx)), List(Elem(ctx)) -> Elem(ctx)
	element = SharedEngine.element

	## Follow scroll offsets through the report queue, keeping the newest
	## value before the next frame rather than dispatching every native event.
	on_scroll : HandlerOf(ctx, Layout.Scroll) -> Attr(ctx)
	on_scroll = SharedEngine.on_scroll

	## Observe the content box until the declaring element's scope is disposed.
	on_size : HandlerOf(ctx, Layout.Size) -> Attr(ctx)
	on_size = SharedEngine.on_size

	## Visibility's optional one-screen-ahead observation.
	SeenProps : SharedEngine.SeenProps

	## Report intersection changes through the ordinary typed handler family.
	on_seen : SeenProps, HandlerOf(ctx, Layout.Seen) -> Attr(ctx)
	on_seen = SharedEngine.on_seen

	## A dialog element controlled by a signal: shown while `open` is `True`.
	## Closing it sends `False` to `on_close`; the app writes the state that
	## `open` reads. Content stays mounted while the dialog is open. Prefer
	## `Ui.dialog` for Fluent 2 dialogs.
	dialog_element : { label : Str, open : Signal(ctx, Bool), on_close : HandlerOf(ctx, Bool), modal : [Modal, NonModal], attrs : List(Attr(ctx)), children : List(Elem(ctx)) } -> Elem(ctx)
	dialog_element = SharedEngine.dialog_element

	## A popover element controlled by a signal. Host dismissal sends `False` to
	## `on_toggle` so the app can update the state read by `open`. Content stays
	## mounted while the popover is open. Prefer `Ui.flyout` or
	## `Advanced.Overlay.flyout` for Fluent 2 popovers.
	popover_element : { label : Str, open : Signal(ctx, Bool), on_toggle : HandlerOf(ctx, Bool), dismiss : [Auto, Manual], attrs : List(Attr(ctx)), children : List(Elem(ctx)) } -> Elem(ctx)
	popover_element = SharedEngine.popover_element

	## A static text node.
	text : Str -> Elem(ctx)
	text = SharedEngine.text

	## Follow a text signal and update the scene only when the text changes.
	text_s : Signal(ctx, Str) -> Elem(ctx)
	text_s = SharedEngine.text_s

	## Set literal attribute text, including empty and `"false"` text as present.
	## Typed control helpers handle optional attribute omission upstream. Use a
	## property builder for names a control claims.
	attr : AttrName, Str -> Attr(ctx)
	attr = SharedEngine.attr

	## Follow a signal with an attribute, writing only when it changes. An
	## empty string or "false" keeps any attribute present. Names claimed by
	## an element property are rejected on that property's elements; use
	## `prop_s` for live control state.
	attr_s : AttrName, Signal(ctx, Str) -> Attr(ctx)
	attr_s = SharedEngine.attr_s

	## Pair an attribute with its edit event so accepted edits are not echoed back.
	attr_edited : { name : AttrName, value : Signal(ctx, Str), event : EventType, shown : (Str -> Str), on_edit : Handler(ctx) } -> Attr(ctx)
	attr_edited = SharedEngine.attr_edited

	## Follow explicit presence: empty and `"false"` text remain present, and
	## `Absent` alone removes an attribute. Typed control helpers choose absence
	## upstream. As with `attr_s`,
	## names claimed by a property must use that property's builder instead.
	attr_presence : AttrName, Signal(ctx, [Absent, Present(Str)]) -> Attr(ctx)
	attr_presence = SharedEngine.attr_presence

	## A static `class` attribute.
	class : Str -> Attr(ctx)
	class = SharedEngine.class

	## A `class` attribute that follows a value.
	class_s : Signal(ctx, Str) -> Attr(ctx)
	class_s = SharedEngine.class_s

	## A static `data-testid` attribute, for spec locators.
	test_id : Str -> Attr(ctx)
	test_id = SharedEngine.test_id

	## A `data-testid` attribute that follows a value.
	test_id_s : Signal(ctx, Str) -> Attr(ctx)
	test_id_s = SharedEngine.test_id_s

	## Listen for an event's text payload by its bare event name. Custom names
	## may contain a colon. An `EventType` never ends in a retired policy or
	## files suffix and is never `keydown` or `keyup`: use `on_with` for
	## policies, `on_files` for file handles and `on_key` for keys.
	on : EventType, Handler(ctx) -> Attr(ctx)
	on = SharedEngine.on

	## Event dispatch policies fixed at declaration: preventing the default action
	## and stopping a bubbling event before it reaches listeners outside the mount.
	Policy : SharedEngine.Policy

	## Facts captured for one click: ctrl, alt, shift, meta, and link as NoLink
	## or Link({ href, target, download }). Text is authored, never URL-resolved.
	Click : SharedEngine.Click

	## A pointer's state when the host dispatches it. `at` is the nearest
	## declared zone under the pointer, independently of capture; its x and y
	## are fractions from 0 to 10000. `Outside` means there is no usable zone.
	Pointer : SharedEngine.Pointer

	## Listen for text with policies whose fields the compiler checks.
	## `prevent` prevents the default; `stop` keeps a bubbling event from
	## listeners outside this mount. On a non-bubbling event `stop` does nothing,
	## so the target's own host listeners still run.
	on_with : EventType, Policy, Handler(ctx) -> Attr(ctx)
	on_with = SharedEngine.on_with

	## Receive a typed pointer press, move, release or cancellation. Ordinary
	## moves remain separate occurrences, suitable for drawing a stroke.
	on_pointer : [Down, Move, Up, Cancel], HandlerOf(ctx, Pointer) -> Attr(ctx)
	on_pointer = SharedEngine.on_pointer

	## Receive pointerdown and ask its declaring element to capture that
	## pointer before the event can wait. A refused capture still dispatches.
	on_pointer_capture : HandlerOf(ctx, Pointer) -> Attr(ctx)
	on_pointer_capture = SharedEngine.on_pointer_capture

	## Receive the newest waiting pointermove per pointer at the frame. An
	## occurrence such as pointerup drains its earlier waiting move first.
	on_pointer_paced : HandlerOf(ctx, Pointer) -> Attr(ctx)
	on_pointer_paced = SharedEngine.on_pointer_paced

	## A key event and the chord the rendered keymap heard.
	Key : SharedEngine.Key

	## A key with exact modifiers; compare it with Key.heard.
	Chord : SharedEngine.Chord

	## An ordered key filter and per-chord default-action policy.
	Keymap : SharedEngine.Keymap

	## Evidence that a declaration is outside every row lifetime.
	OutsideRows(ctx) : SharedEngine.OutsideRows(ctx)

	## The required rendered map with a key phase and propagation policy.
	KeyProps(ctx) : SharedEngine.KeyProps(ctx)

	## A document shortcut's required rendered map, phase and stop policy.
	DocumentKeyProps(ctx) : SharedEngine.DocumentKeyProps(ctx)

	## Receive only keys the rendered map hears; other keys pass to ancestors.
	on_key : KeyProps(ctx), HandlerOf(ctx, Key) -> Attr(ctx)
	on_key = SharedEngine.on_key

	## Hear document keys after this mount's element handlers. A declaration
	## cannot sit under a row, and the most recently mounted matching one wins.
	on_document_key : DocumentKeyProps(ctx), HandlerOf(ctx, Key) -> Attr(ctx)
		where [ctx.outside_rows : () -> OutsideRows(ctx)]
	on_document_key = SharedEngine.on_document_key

	## A typed row of the platform's closed element-property vocabulary.
	Prop(a) : SharedEngine.Prop(a)

	## Set an element property from a row that fixes its value type. A property
	## on an unsupported element, a duplicate declaration, or an ordinary
	## attribute with a name the row claims is a contract error at mount.
	prop : Prop(a), a -> Attr(ctx)
	prop = SharedEngine.prop

	## Follow a signal with a property, writing only when its value changes.
	prop_s : Prop(a), Signal(ctx, a) -> Attr(ctx)
	prop_s = SharedEngine.prop_s

	## Where the host aligns a target within its scrolling ancestors.
	Align : SharedEngine.Align

	## One axis of an explicit scroll; `End` is resolved by the host.
	Edge : SharedEngine.Edge

	## Whether a scroll uses the default behavior, moves instantly, or animates.
	ScrollBehavior : SharedEngine.ScrollBehavior

	## Scroll alignment with nearest-edge behavior unless the caller chooses otherwise.
	ScrollProps : SharedEngine.ScrollProps

	## Scroll a named element after the batch; a missing name counts as stale.
	## Its narrow tag also fits a cleanup plan.
	scroll_into_view : Str, ScrollProps -> [ScrollIntoView(Str, { block : Align, inline : Align, behavior : ScrollBehavior })]
	scroll_into_view = SharedEngine.scroll_into_view

	## Name this element as a focus reference for `Focus`, `Blur` and `SelectText`
	## requests, so the app never handles engine node ids. Names are unique
	## among live elements and released with the element. An empty name names
	## nothing. Use `ref_s` when the name depends on a signal or row key.
	ref : Str -> Attr(ctx)
	ref = SharedEngine.ref

	## Name this element from a signal, including a row key. An empty name
	## registers nothing; two live elements with one name are a contract error
	## checked at the end of the turn. Changing a name leaves the scene unchanged.
	ref_s : Signal(ctx, Str) -> Attr(ctx)
	ref_s = SharedEngine.ref_s

	## Receive modifiers and the nearest link's authored destination, target and
	## download presence, captured at dispatch within this mount.
	on_click : HandlerOf(ctx, Click) -> Attr(ctx)
	on_click = SharedEngine.on_click

	## Receive typed click facts with synchronous prevention and propagation
	## declared here. Roc receives raw destinations and decides app navigation.
	on_click_with : Policy, HandlerOf(ctx, Click) -> Attr(ctx)
	on_click_with = SharedEngine.on_click_with

	## Receive files from a picker, a drop or a paste. An event without
	## files skips the handler. For a picker or Explorer drop, declare
	## `Grants.files` and use `Ui.file_button` or `Ui.file_drop_target`.
	on_files : [Change, Drop, Paste], FilesHandler(ctx) -> Attr(ctx)
	on_files = FileInternal.on_files

	## What the host drives: an app built with `program`, `program_boot`, or
	## `program_store`, bound as the app's `main`. The platform mounts it with
	## the boot data and runs one turn per UI event or effect result.
	## `with_workers` adds the worker tasks its requests may name:
	## `Engine.program(view).with_workers([count.registration()])`.
	## `with_worker_budget` overrides the pool-wide worker memory budget.
	Program(st) : ProgramCore.Program(st)

	## Check the default first page while the app compiles. Bind this call as
	## a top-level constant in main.roc: a contract error or crash reached by
	## that mount is then reported at the call. The result is the mount batch's
	## byte length. Remove the constant to stop checking that default page.
	mounts : Program(st) -> U64
	mounts = ProgramCore.mounts

	## A worker task or preparation for `Program.with_workers`. Make one with
	## a typed task's or preparation's `registration` (see `Worker`).
	Registration : WorkerRuntime.Registration

	## A canonical root-relative initial-entry path. Literal and computed path
	## constructors refuse query/fragment facts and spellings needing repair.
	EntryPath : SharedEngine.EntryPath

	## Choose a mount and an optional fallback entry path. By default
	## the app rejects an unknown path.
	EntryProps : SharedEngine.EntryProps

	## An immutable finite route catalogue reused by build enumeration, initial
	## entry selection and typed path lookup. Each mounted app owns fresh state.
	Entries(route) : SharedEngine.Entries(route)

	## Declare concrete initial entries once. Paths and typed routes are unique;
	## a fallback must name a declared path. An invalid constant fails while the
	## catalogue is built. The catalogue holds at most 4096 entries and 65536
	## encoded path bytes, with each path at most 2048 UTF-8 bytes.
	entries : EntryProps, List({ path : EntryPath, route : route }) -> Entries(route)
		where [route.is_eq : route, route -> Bool, route.to_hash : route, Hasher -> Hasher]
	entries = SharedEngine.entries

	## Build a deterministic first frame for every declared entry. The callback
	## receives its fixed route, without live `Boot`. Later host facts arrive
	## through ordinary effects.
	program_startup : ProgramProps, Entries(route), (route -> Elem(Root)) -> Program({})
	program_startup = ProgramCore.program_startup

	## Start each deterministic route with its own fresh store and scopes. The
	## fixed-route initializer may return an ordinary prepared `Store` description;
	## it cannot sample live `Boot` facts or share mounted instance state.
	program_startup_store : ProgramProps, Entries(route), (route -> Store(st, h)), (route -> Elem(StoreRoot(st))) -> Program(st)
	program_startup_store = ProgramCore.program_startup_store

	## The [Program] for an app that needs no boot data: mount `view()` with the
	## default in-flight bound of 32.
	program : (() -> Elem(Root)) -> Program({})
	program = ProgramCore.program

	## Declare values the app reads at boot (`storage_keys`, `session_keys`,
	## `env_vars`, `media`, `zone_days`, `max_inflight`, `url_schemes`,
	## `launch_files`). Every field has a default, so callers name only what
	## differs. Worker tasks use `with_workers` on the resulting program.
	## `zone_days` asks for that many days of zone offsets on each side of mount
	## (default 366, at most 7305); zero asks only for the offset at mount.
	ProgramProps : HostBoot.ProgramProps

	## The [Program] for an app that reads boot data: the host reads
	## `storage_keys` from local storage, `session_keys` from session storage and
	## `env_vars` from the process environment before mount, and `view` receives
	## them in the [Boot] with the URL and connectivity. `max_inflight` bounds the
	## awaited requests in flight at once.
	program_boot : ProgramProps, (Boot -> Elem(Root)) -> Program({})
	program_boot = ProgramCore.program_boot

	## The [Program] for an app with a [Store]: as `program_boot`, with the
	## store `start` gives for the boot data held beside the sites, where every
	## context of `view` reaches its cells. `start` is usually the app's store
	## with the cells that depend on the boot data set (`Store.with_initial`).
	program_store : ProgramProps, (Boot -> Store(st, h)), (Boot -> Elem(StoreRoot(st))) -> Program(st)
	program_store = ProgramCore.program_store

}
