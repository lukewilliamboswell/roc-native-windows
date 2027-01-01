app [grants, main] { logic: "../logic/main.roc", pf: platform "../../../platform/main.roc" }

import logic.Browser
import pf.Dashboard
import pf.Files
import pf.FluentDataGrid
import pf.Format
import pf.Grants
import pf.Program
import pf.Signals as Engine exposing [Elem, Signal]
import pf.SignalsUi as Ui
import pf.Sqlite
import pf.System
import pf.Worker

main : Program.Program(_)
main = Engine.program_store({}, |_| store, |_| view()).with_workers([read_page.registration(), library.registration()])

grants = Grants.use([Grants.files, Grants.sqlite, Grants.workers])

Source : [Opening, Open(Files.File)]

Connection : [Fresh, Reuse(Sqlite.Db)]

Read : { file : Files.File, connection : Connection, draft : Browser.Draft, skip : U64 }

Pending : [Idle, Running(Read)]

Page : {
	draft : Browser.Draft,
	skip : U64,
	columns : List(Str),
	rows : List(List(Str)),
	completeness : [Complete, Truncated],
	elapsed : U64,
}

Response : { page : Page, database : Sqlite.Db, schema : [Unchanged, Loaded(List(Browser.SchemaObject))] }

Failure : [OpenFailed(Sqlite.OpenError), QueryFailed(Sqlite.QueryError)]

Saved : { id : Str, draft : Browser.Draft }

Action : [Load, Save(Browser.Draft), Remove(Str)]

page_size = 500.U32

sample : Browser.Draft
sample = { sql: "SELECT * FROM events ORDER BY id", parameter: "" }

catalog : Browser.Draft
catalog = { sql: "SELECT type, name, tbl_name FROM sqlite_master ORDER BY type, name", parameter: "" }

schema_sql =
	\\SELECT s.type, s.name, s.tbl_name, coalesce(c.name, ''), coalesce(c.type, '')
	\\FROM sqlite_master s LEFT JOIN pragma_table_info(s.name) c ON s.type IN ('table','view')
	\\WHERE s.type IN ('table','view','index') AND s.name NOT LIKE 'sqlite_%'
	\\ORDER BY s.tbl_name, s.type = 'index', c.cid

read_page : Worker.Task(Read, Response, Failure)
read_page = Worker.task({
	name: "roc-native-windows.example/database-browser/read",
	timeout: Ms(60_000),
	run!: |{ file, connection, draft, skip }| {
		database = match connection {
			Reuse(held) => held
			Fresh => Sqlite.open_readonly_file!(file) ? |error| OpenFailed(error)
		}
		schema = match connection {
			Reuse(_) => Unchanged
			Fresh => {
				result = database.query!({ sql: schema_sql }) ? |error| QueryFailed(error)
				Loaded(Browser.schema(result.rows))
			}
		}
		started = System.monotonic_ms!()
		result = database.query!({
			sql: draft.sql,
			params: Browser.parameters(draft.parameter),
			skip_rows: skip,
			max_rows: page_size,
		}) ? |error| QueryFailed(error)
		elapsed = match (started, System.monotonic_ms!()) {
			(Ok(begin), Ok(end)) => end.elapsed_ms_since(begin) ?? 0
			_ => 0
		}
		rows = result.rows.map(|row| row.map(Browser.display))
		page = { draft, skip, columns: result.columns, rows, completeness: result.completeness, elapsed }
		Ok({ page, database, schema })
	},
})

## Save the editor text and its binding in a separate writable database.
## The app never runs user SQL against this connection.
library : Worker.Task(Action, List(Saved), Failure)
library = Worker.task({
	name: "roc-native-windows.example/database-browser/library",
	run!: |action| {
		db = Sqlite.open_app_db!({ name: "queries" }) ? |error| OpenFailed(error)
		updated = db.transaction!(
			|tx| {
				_ = tx.execute!({ sql: "CREATE TABLE IF NOT EXISTS queries(id INTEGER PRIMARY KEY, sql TEXT, parameter TEXT, UNIQUE(sql, parameter))" })?
				match action {
					Load => {}
					Save(draft) => {
						_ = tx.execute!({ sql: "INSERT OR REPLACE INTO queries(sql, parameter) VALUES (?1, ?2)", params: [Text(draft.sql), Text(draft.parameter)] })?
					}
					Remove(id) => {
						_ = tx.execute!({ sql: "DELETE FROM queries WHERE id = ?1", params: [Text(id)] })?
					}
				}
				tx.query!({ sql: "SELECT id, sql, parameter FROM queries ORDER BY id DESC" })
			},
		)
		result = updated ? |failure| match failure {
			Db(error) | User(error) => QueryFailed(error)
		}
		_ = db.close!() ? |_| QueryFailed(WrongContext)
		Ok(
			result.rows.keep_oks(
				|row| match row {
					[Int(id), Text(sql), Text(parameter)] => Ok({ id: id.to_str(), draft: { sql, parameter } })
					_ => Err(InvalidSavedQuery)
				},
			),
		)
	},
})

empty_page : Page
empty_page = { draft: sample, skip: 0, columns: [], rows: [], completeness: Complete, elapsed: 0 }

empty_rows : Engine.Table(U64, List(Str))
empty_rows = Engine.Table.empty({})

store = Engine.store(
	DatabaseBrowser,
	{
		source: Engine.cell(Opening),
		connection: Engine.cell(Fresh),
		pending: Engine.cell(Idle),
		draft: Engine.cell(sample),
		schema: Engine.cell([]),
		selected: Engine.cell(NoSelection),
		expanded: Engine.cell(Set.empty()),
		page: Engine.cell(empty_page),
		grid: Engine.cell(FluentDataGrid.GridController.init({ target: "query-results" })),
		rows: Engine.table(empty_rows),
		first_column: Engine.cell(0.U64),
		tab: Engine.cell("query"),
		pick: Engine.cell(0.U64),
		export: Engine.cell(""),
		action: Engine.cell(Load),
		saved: Engine.cell([]),
		saved_id: Engine.cell(NoSelection),
		status: Engine.cell("Opening sample.db…"),
		problem: Engine.cell(""),
	}.Engine.Cells,
)

cells = store.cells()

describe : Worker.Error(Failure) -> Str
describe = |error| match error {
	Failed(QueryFailed(Sql(reason))) | Failed(OpenFailed(Unavailable(reason))) => reason
	Timeout => "Query exceeded the one-minute limit."
	other => Str.inspect(other)
}

start : Source, { connection : Connection, draft : Browser.Draft, skip : U64 } -> List(Engine.Write(_))
start = |source, { connection, draft, skip }| match source {
	Opening => []
	Open(file) => [
		cells.connection.set(Fresh),
		cells.draft.set(draft),
		cells.pending.set(Running({ file, connection, draft, skip })),
		cells.status.set("Running query…"),
		cells.problem.set(""),
		cells.tab.set("query"),
	]
}

open_file : Files.File, Browser.Draft -> List(Engine.Write(_))
open_file = |file, draft| [
	cells.source.set(Open(file)),
	cells.first_column.set(0),
	cells.selected.set(NoSelection),
	cells.expanded.set(Set.empty()),
	cells.schema.set([]),
	cells.page.set(empty_page),
	cells.rows.set(empty_rows),
].concat(start(Open(file), { connection: Fresh, draft, skip: 0 }))

show : Response -> List(Engine.Write(_))
show = |{ page, database, schema }| {
	records = page.rows.map_with_index(|row, index| { key: page.skip + index, row })
	table = Engine.Table.from_list(records) ?? crash "row indexes must be unique"
	[
		cells.pending.set(Idle),
		cells.connection.set(Reuse(database)),
		cells.page.set(page),
		cells.first_column.set(0),
		cells.rows.set(table),
		cells.grid.set(FluentDataGrid.GridController.init({ target: "query-results" })),
		cells.status.set("${page.rows.len().to_str()} rows in ${page.elapsed.to_str()} ms"),
	].concat(
		match schema {
			Unchanged => []
			Loaded(objects) => [cells.schema.set(objects)]
		},
	)
}

effects : () -> List(Elem(Engine.StoreRoot(_)))
effects = || [
	Engine.watch(
		Engine.const({}),
		|_| [Files.open_asset("sample")],
		Engine.react(
			|_, result| match result {
				Ok(file) => open_file(file, sample)
				Err(error) => [cells.problem.set("Cannot open sample.db. ${Str.inspect(error)}"), cells.status.set("Choose a database.")]
			},
		),
	),
	Engine.watch_changes(
		cells.pick.signal(),
		|_| [Files.pick_files({ filters: [{ label: "SQLite databases", extensions: ["db", "sqlite", "sqlite3"] }] })],
		Engine.react(
			|_, result| match result {
				Ok(PickedFiles({ files, .. })) => match files.first() {
					Ok(file) => open_file(file, catalog)
					Err(_) => [cells.problem.set("The selected file is unavailable.")]
				}
				Ok(Canceled) => []
				Err(error) => [cells.problem.set(Str.inspect(error))]
			},
		),
	),
	Engine.watch_latest(
		cells.pending.signal(),
		|pending| match pending {
			Idle => []
			Running(request) => [read_page.ask(request)]
		},
		Engine.react(
			|_, result| match result {
				Ok(response) => show(response)
				Err(error) => [cells.pending.set(Idle), cells.status.set("Query failed"), cells.problem.set(describe(error))]
			},
		),
	),
	Engine.watch(
		cells.action.signal(),
		|action| [library.ask(action)],
		Engine.react(
			|action, result| match result {
				Ok(entries) => [cells.saved.set(entries)].concat(
					match action {
						Load => []
						Save(_) => [cells.status.set("Query saved")]
						Remove(_) => [cells.status.set("Query removed")]
					},
				)
				Err(error) => [cells.problem.set("Saved queries unavailable. ${describe(error)}")]
			},
		),
	),
	Engine.watch(
		cells.export.signal(),
		|csv| if csv.is_empty() {
			[]
		} else {
			[Files.save_file({ suggested_name: "results.csv", default_extension: Extension("csv"), filters: [{ label: "CSV", extensions: ["csv"] }], payload: Text(csv) })]
		},
		Engine.react(
			|_, result| [cells.export.set("")].concat(
				match result {
					Ok(Saved({ name, .. })) => [cells.status.set("Exported ${name}")]
					Ok(Cancelled) => [cells.status.set("Export cancelled")]
					Err(error) => [cells.problem.set(Str.inspect(error))]
				},
			),
		),
	),
]

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	source = cells.source.signal()
	status = cells.status.signal()
	problem = cells.problem.signal()
	tab = cells.tab.signal()
	filename = source.map(
		|current| match current {
			Opening => "Database Browser"
			Open(file) => file.name()
		},
	)
	body = Ui.vstack(
		{ align: Stretch, spacing: 12, padding: 16 },
		effects().concat([
			Ui.hstack(
				{ align: Center, spacing: 12 },
				[
					Ui.text_with(filename, { style: Title }),
					Ui.badge("Read only", { tone: Engine.const(Secondary) }),
					Ui.flex(1, Ui.empty()),
					Ui.button("Open .db File...", { on_press: Engine.handle(|_| [cells.pick.update(|seq| seq + 1)]) }),
				],
			),
			Engine.when(
				problem.map(|message| !message.is_empty()),
				|| Ui.info_bar({
					severity: Engine.const(Critical),
					title: "Database error",
					message: problem,
					dismiss: Dismissible(Engine.handle(|_| [cells.problem.set("")])),
				}),
				|| Ui.empty(),
			),
			Ui.split_pane(
				{ orientation: Horizontal, initial_primary: 296, min_primary: 164, min_secondary: 450, height: Natural },
				Ui.panel({ surface: Elevated, border: Subtle, padding: 12, radius: 8, width: Fill }, schema_tree()),
				Ui.tabs(
					{ label: "Workspace", label_visibility: AccessibleOnly, selected: tab, on_select: Engine.handle(|key| [cells.tab.set(key)]) },
					[Ui.tab("query", "Query"), Ui.tab("saved", "Saved Queries")],
					Engine.switch(
						tab,
						["query", "saved"],
						|key| if key == "query" {
							editor()
						} else {
							saved_queries()
						},
					),
				),
			),
		]),
	)
	Ui.window(
		{
			startup: { position: Centered, size: Size({ width: 1200, height: 850 }) },
			status_bar: StatusBar(Dashboard.status_bar({ text: status, trailing: [{ text: "SQLite", width: 80 }] })),
		},
		Ui.scroll_view({}, body),
	)
}

schema_nodes : List(Browser.SchemaObject) -> List(Ui.TreeNode)
schema_nodes = |objects| {
	var $nodes = []
	var $seen = Set.empty()
	for object in objects {
		parent = "table:${object.table}"
		if !$seen.contains(parent) {
			$seen = $seen.insert(parent)
			$nodes = $nodes.append(Ui.TreeNode.{ key: parent, label: "${object.table}  ·  ${object.kind}", parent: Root })
		}
		if object.kind == "index" {
			$nodes = $nodes.append(Ui.TreeNode.{ key: "index:${object.name}", label: "${object.name}  ·  index", parent: ChildOf(parent) })
		} else if !object.column.is_empty() {
			$nodes = $nodes.append(Ui.TreeNode.{ key: "column:${$nodes.len().to_str()}", label: "${object.column}   ${object.declared}", parent: ChildOf(parent) })
		}
	}
	$nodes
}

schema_tree : () -> Elem(Engine.StoreRoot(_))
schema_tree = || {
	schema = cells.schema.signal()
	state = { schema, source: cells.source.signal(), connection: cells.connection.signal() }.Signal.map(|fields| fields)
	Ui.tree_view(
		{
			label: "Schema",
			selected: cells.selected.signal(),
			visible_rows: 18,
			density: Compact,
			on_expand: Engine.handle(
				|{ key, expansion }| [
					cells.expanded.update(
						|open| match expansion {
							Expanded => open.insert(key)
							Collapsed => open.remove(key)
						},
					),
				],
			),
			on_select: Engine.handle_by(
				state,
				|current, selection| {
					writes = [cells.selected.set(selection)]
					match selection {
						NoSelection => writes
						Selected(key) => match current.schema.find_first(|object| key == "table:${object.table}") {
							Ok(object) => writes.concat(start(current.source, { connection: current.connection, draft: Browser.select_table(object.table), skip: 0 }))
							Err(_) => writes
						}
					}
				},
			),
		},
		Ui.tree_nodes(schema.map(schema_nodes), cells.expanded.signal()),
	)
}

preset : Str, Browser.Draft -> Elem(Engine.StoreRoot(_))
preset = |label, draft| Ui.button(
	Engine.const(label),
	{
		emphasis: Subtle,
		on_press: Engine.handle(|_| [cells.draft.set(draft)]),
	},
)

editor : () -> Elem(Engine.StoreRoot(_))
editor = || {
	draft = cells.draft.signal()
	running = cells.pending.signal().map(
		|pending| match pending {
			Running(_) => Bool.True
			Idle => Bool.False
		},
	)
	query = { draft, connection: cells.connection.signal(), source: cells.source.signal() }.Signal.map(|fields| fields)
	Ui.vstack(
		{ align: Stretch, spacing: 10 },
		[
			Ui.hstack(
				{ align: Center, spacing: 4, stack_below: 600 },
				[
					preset("Events", sample),
					preset("Summary", { sql: "SELECT * FROM summary ORDER BY mean_ms DESC", parameter: "" }),
					preset("Typed values", { sql: "SELECT NULL AS missing, ?1 AS count, 1.25 AS ratio, 'London' AS city, X'00CAFE' AS trace", parameter: "42" }),
					preset("Slow recursive query", { sql: "WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<1000000000) SELECT sum(i) FROM n", parameter: "" }),
				],
			),
			Ui.text_area(
				draft.map(|value| value.sql),
				{
					label: "SQL",
					rows: 3,
					mode: Editable(Engine.handle(|sql| [cells.draft.update(|previous| { ..previous, sql })])),
				},
			),
			Ui.hstack(
				{ align: Center, spacing: 8, stack_below: 440 },
				[
					Ui.flex(
						1,
						Ui.text_field(
							draft.map(|value| value.parameter),
							{
								label: "Parameter ?1",
								label_visibility: AccessibleOnly,
								placeholder: "?1 · number, NULL, :text",
								on_input: Engine.handle(|parameter| [cells.draft.update(|previous| { ..previous, parameter })]),
							},
						),
					),
					Ui.button(
						"Run",
						{
							emphasis: Accent,
							enabled: query.map2(running, |current, busy| !busy and current.source != Opening and !current.draft.sql.trim().is_empty()),
							on_press: Engine.handle_by(query, |current, _| start(current.source, { draft: current.draft, connection: current.connection, skip: 0 })),
						},
					),
					Ui.button(
						"Cancel",
						{
							enabled: running,
							on_press: Engine.handle(|_| [cells.pending.set(Idle), cells.status.set("Query cancelled")]),
						},
					),
					Ui.button(
						"Save query",
						{
							enabled: draft.map(|value| !value.sql.trim().is_empty()),
							on_press: Engine.handle_by(draft, |value, _| [cells.action.set(Save(value))]),
						},
					),
				],
			),
			results(),
		],
	)
}

results : () -> Elem(Engine.StoreRoot(_))
results = || {
	page = cells.page.signal()
	first = cells.first_column.signal()
	current = { page, source: cells.source.signal(), connection: cells.connection.signal() }.Signal.map(|fields| fields)
	next = page.map(|value| value.completeness == Truncated and !value.rows.is_empty())
	badge = page.map(
		|value| {
			last = value.skip + value.rows.len()
			suffix = if value.completeness == Truncated {
				" · truncated"
			} else {
				" · complete"
			}
			if (value.rows.is_empty()) "0 rows" else "${(value.skip + 1).to_str()}–${last.to_str()}${suffix}"
		},
	)
	Ui.vstack(
		{ align: Stretch, spacing: 8 },
		[
			Ui.hstack(
				{ align: Center, spacing: 8 },
				[
					Ui.badge(badge, { tone: next.map(|more| if (more) Warning else Positive) }),
					Ui.button(
						"Previous",
						{
							enabled: page.map(|value| value.skip > 0),
							on_press: Engine.handle_by(current, |value, _| start(value.source, { connection: value.connection, draft: value.page.draft, skip: value.page.skip - value.page.skip.min(page_size.to_u64()) })),
						},
					),
					Ui.button(
						"Next",
						{
							enabled: next,
							on_press: Engine.handle_by(current, |value, _| start(value.source, { connection: value.connection, draft: value.page.draft, skip: value.page.skip + value.page.rows.len() })),
						},
					),
					Ui.flex(1, Ui.empty()),
					Ui.button(
						"Export CSV",
						{
							enabled: page.map(|value| !value.columns.is_empty()),
							on_press: Engine.handle_by(page, |value, _| [cells.export.set(Format.csv_table(value.columns, value.rows, {}))]),
						},
					),
				],
			),
			Engine.when(
				page.map(|value| value.columns.len() > 6),
				|| Ui.hstack(
					{ align: Center, spacing: 8 },
					[
						Ui.button("Earlier columns", { enabled: first.map(|position| position > 0), on_press: Engine.handle(|_| [cells.first_column.update(|position| position - position.min(6))]) }),
						Ui.button("More columns", { enabled: first.map2(page, |position, value| position + 6 < value.columns.len()), on_press: Engine.handle(|_| [cells.first_column.update(|position| position + 6)]) }),
					],
				),
				|| Ui.empty(),
			),
			Engine.switch(
				page.map2(first, |value, position| value.columns.len().max(position) - position).map(|count| count.min(6)),
				[0, 1, 2, 3, 4, 5, 6],
				|width| if width == 0 {
					Ui.empty()
				} else {
					result_grid(width)
				},
			),
		],
	)
}

result_grid : U64 -> Elem(Engine.StoreRoot(_))
result_grid = |width| {
	first = cells.first_column.signal()
	headings = cells.page.signal().map(|value| value.columns)
	columns = List.repeat({}, width).map_with_index(
		|_, index| FluentDataGrid.GridColumnDef.{
			key: index.to_str(),
			heading: headings.map2(first, |names, offset| names.get(offset + index) ?? ""),
			width: if (width == 6 and index == 2) Fixed(190) else Fill,
			cell: TextCell({ value: |_, row| row.signal().map2(first.lift_row(), |values, offset| values.get(index + offset) ?? "") }),
		},
	)
	FluentDataGrid.data_grid({
		id: "results",
		label: "Query results",
		controller: cells.grid,
		source: TableSource({
			table: cells.rows,
			query: Engine.const({}),
			plan: |_| { keep: |_, _| Bool.True, sort: |key, _| key },
			row_key: U64.to_str,
		}),
		visible_rows: 12,
		density: Compact,
		resizable_columns: Bool.True,
		columns,
	})
}

saved_queries : () -> Elem(Engine.StoreRoot(_))
saved_queries = || {
	selected = cells.saved_id.signal()
	saved = cells.saved.signal()
	Ui.vstack(
		{ align: Stretch, spacing: 12 },
		[
			Ui.text_with("Select a query to load it into the editor.", { tone: SecondaryText }),
			Ui.list_view(
				{
					label: "Saved statements",
					columns: [{ key: "sql", heading: "SQL", width: Fill }, { key: "parameter", heading: "?1", width: Fixed(100) }],
					selected,
					visible_rows: 12,
					on_select: Engine.handle_by(
						saved,
						|entries, selection| match selection {
							Selected(id) => match entries.find_first(|entry| entry.id == id) {
								Ok(entry) => [cells.draft.set(entry.draft), cells.saved_id.set(selection)]
								Err(_) => []
							}
							NoSelection => [cells.saved_id.set(NoSelection)]
						},
					),
				},
				saved.map(|entries| entries.map(|entry| Ui.list_row({ key: entry.id }, [Ui.list_cell(entry.draft.sql, {}), Ui.list_cell(entry.draft.parameter, {})]))),
			),
			Ui.hstack(
				{ align: Center, spacing: 8 },
				[
					Ui.button(
						"Edit query",
						{
							enabled: selected.map(
								|choice| match choice {
									Selected(_) => Bool.True
									NoSelection => Bool.False
								},
							),
							on_press: Engine.handle(|_| [cells.tab.set("query")]),
						},
					),
					Ui.button(
						"Delete",
						{
							enabled: selected.map(
								|choice| match choice {
									Selected(_) => Bool.True
									NoSelection => Bool.False
								},
							),
							on_press: Engine.handle_by(
								selected,
								|choice, _| match choice {
									Selected(id) => [cells.action.set(Remove(id)), cells.saved_id.set(NoSelection)]
									NoSelection => []
								},
							),
						},
					),
				],
			),
		],
	)
}
