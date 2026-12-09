app [main, native] {
	pf: platform "../../../platform/main.roc",
	time: "https://github.com/lukewilliamboswell/roc-time/releases/download/0.6.0/roc-time-EPUCLzWt4R5qArvySKHuGM1HM5Hc5q1X7pQwoQzx93jd.tar.zst",
}

import pf.Engine exposing [Elem, Signal]
import pf.Win
import TaskList exposing [Task]
import TodoStyle

main : Engine.Program(_)
main = Engine.program_store({ zone_days: 366 }, |boot| store.with_initial(cells.clock, { now: boot.now_ms, zone: boot.zone }), |_boot| view())

native = Win.Features.use([Win.Features.image_codecs])

Clock : { now : I64, zone : Engine.Zone }

default_clock : Clock
default_clock = { now: 0, zone: Engine.utc }

clock_interval = 60_000.U32

NoteEditor : [Closed, Editing({ id : U64, title : Str, draft : Str })]

closed_editor : NoteEditor
closed_editor = Closed

store = Engine.store(
	Todos,
	{
		draft: Engine.cell(""),
		search: Engine.cell(""),
		clock: Engine.cell(default_clock),
		due_date: Engine.cell(NoDate),
		due_time: Engine.cell(NoTime),
		next_id: Engine.cell(1.U64),
		todos: Engine.cell([]),
		note_editor: Engine.cell(closed_editor),
	}.Engine.Cells,
)

cells = store.cells()

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	design = TodoStyle.{}
	draft = cells.draft.signal()
	search = cells.search.signal()
	due_date = cells.due_date.signal()
	due_time = cells.due_time.signal()
	todos = cells.todos.signal()
	visible_todos = { todos, search }.Signal.map(|state| TaskList.ordered(TaskList.filter_tasks(state.todos, state.search)))
	clock = cells.clock.signal()
	outside = clock.map(|sample| if (sample.zone.offset_at(sample.now).is_err()) [sample.now] else [])
	new_todo = { draft, due_date, due_time, id: cells.next_id.signal() }.Signal.map(
		|{ draft: text, due_date: date, due_time: time, id }| { id, title: text.trim(), done: Bool.False, notes: "", due_date: date, due_time: time },
	)
	empty_state = { total: todos.map(List.len), visible: visible_todos.map(List.len) }.Signal.map(
		|counts|
			if counts.total == 0 {
				NoTasks
			} else if counts.visible == 0 {
				NoMatches
			} else {
				HasTasks
			},
	)
	content = Win.Ui.vstack(
		design.page,
		[
			Win.Ui.hstack(
				design.header,
				[
					Win.Ui.asset_image(Engine.const(Win.asset("app-art")), { description: Decorative, width: 32, height: 32 }),
					Win.Ui.text_with("To-do list", design.title),
				],
			),
			Win.Ui.panel(
				design.entry_panel,
				Win.Ui.vstack(
					design.entry,
					[
						Win.Ui.hstack(
							design.entry_title,
							[
								Win.Ui.flex(
									1,
									Win.Ui.text_field(
										draft,
										{
											label: "New to-do",
											placeholder: "What needs doing?",
											tooltip: "Enter a task title",
											on_input: Engine.handle(|text| [cells.draft.set(text)]),
										},
									),
								),
								Win.Ui.button(
									"Add",
									{
										emphasis: Accent,
										enter_action: WindowDefault,
										icon: Engine.const(IconGlyph(Add)),
										tooltip: "Add this task to the list",
										enabled: new_todo.map(|t| !t.title.is_empty()),
										on_press: Engine.handle_by(new_todo, |todo, _| add(todo)),
									},
								),
							],
						),
						Win.Ui.hstack(
							design.entry_due,
							[
								Win.Ui.date_field(due_date, { label: "New due date", on_change: Engine.handle(draft_date) }),
								Win.Ui.time_field(due_time, { label: "New due time", enabled: due_date.map(TaskList.has_due_date), on_change: Engine.handle(|time| [cells.due_time.set(time)]) }),
							],
						),
					],
				),
			),
			Win.Ui.panel(
				design.filter_panel,
				Win.Ui.vstack(
					design.filter_stack,
					[
						Win.Ui.search_box(
							search,
							{
								label: "Filter tasks",
								placeholder: "Filter by title or notes...",
								on_input: Engine.handle(|text| [cells.search.set(text)]),
							},
						),
						Win.Ui.hstack(
							design.summary,
							[
								Win.Ui.text_with(visible_todos.map(TaskList.remaining), design.remaining),
								Win.Ui.spacer(),
								Win.Ui.aggregate_checkbox(
									"Complete all visible tasks",
									{
										state: visible_todos.map(TaskList.completion),
										enabled: visible_todos.map(|all| !all.is_empty()),
										on_change: Engine.handle_by(
											visible_todos,
											|shown, done| {
												ids = shown.map(|task| task.id)
												[cells.todos.update(|all| all.map(|task| if (ids.contains(task.id)) { ..task, done } else task))]
											},
										),
									},
								),
							],
						),
					],
				),
			),
			notes_panel(),
			Win.Ui.scroll_view(
				{ axis: Vertical, height: Fill },
				Win.Ui.vstack(
					design.task_list,
					[
						Engine.when(
							empty_state.map(|state| state != HasTasks),
							|| Win.Ui.info_bar({
								severity: Engine.const(Informational),
								title: empty_state.map(|state| if (state == NoTasks) "No tasks yet" else "No matching tasks"),
								message: empty_state.map(
									|state|
										if state == NoTasks {
											"Add a task above with an optional due date and time to get started."
										} else {
											"Try a different search term or clear the filter."
										},
								),
							}),
							|| Engine.text_s(Engine.const("")),
						),
						Engine.each(
							visible_todos,
							|todo| todo.id.to_str(),
							|row| todo_row(row.item()),
						),
					],
				),
			),
			Engine.watch(
				Engine.const({}),
				|_| [Engine.interval(clock_interval)],
				Engine.react(
					|_, sample| match sample {
						Ok(now) => [cells.clock.update(|prior| { ..prior, now })]
						Err(_) => []
					},
				),
			),
			Engine.watch_latest(
				outside,
				|samples| samples.map(|_| Engine.environment({})),
				Engine.react(
					|_, outcome| match outcome {
						Ok(facts) => [cells.clock.set({ now: facts.now_ms, zone: facts.zone })]
						Err(_) => []
					},
				),
			),
		],
	)
	open_text = todos.map(|all| "${TaskList.open_count(all).to_str()} open")
	done_text = todos.map(|all| "${TaskList.done_count(all).to_str()} completed")
	Win.Ui.window(
		{
			appearance: Engine.const(design.appearance),
			status_bar: StatusBar({ text: open_text, trailing: [{ text: done_text }] }),
		},
		content,
	)
}

todo_row = |item| {
	design = TodoStyle.{}
	today = cells.clock.signal().map(|sample| TaskList.project_date(sample.zone, sample.now))
	date = item.map(|todo| todo.due_date)
	detail = { item, today }.Signal.map(|reading| TaskList.due_summary(reading.item, reading.today))
	status = { item, today }.Signal.map(|reading| TaskList.due_status(reading.item, reading.today))
	content = Win.Ui.vstack(
		design.task,
		[
			Win.Ui.hstack(
				design.task_commands,
				[
					Win.Ui.checkbox(
						item.map(|todo| todo.title),
						{ checked: item.map(|todo| todo.done), on_change: Engine.handle_by(item, |todo, done| update(todo.id, |task| { ..task, done })) },
					),
					Win.Ui.spacer(),
					Win.Ui.button(
						item.map(|todo| "Notes for ${todo.title}"),
						{
							emphasis: Subtle,
							icon: Engine.const(IconGlyph(Edit)),
							tooltip: "Open notes for this task",
							on_press: Engine.handle_by(item, |todo, _| [cells.note_editor.set(Editing({ id: todo.id, title: todo.title, draft: todo.notes }))]),
						},
					),
					Win.Ui.button(
						"Remove",
						{
							emphasis: Critical,
							icon: Engine.const(IconGlyph(Delete)),
							tooltip: "Delete this task",
							on_press: Engine.handle_by(item, |todo, _| remove(todo.id)),
						},
					),
				],
			),
			Win.Ui.hstack(
				design.task_due,
				[
					Win.Ui.date_field(
						date,
						{
							label: item.map(|todo| "Due date for ${todo.title}"),
							on_change: Engine.handle_by(item, |todo, value| update(todo.id, |task| TaskList.with_date(task, value))),
						},
					),
					Win.Ui.time_field(
						item.map(|todo| todo.due_time),
						{
							label: item.map(|todo| "Due time for ${todo.title}"),
							enabled: date.map(TaskList.has_due_date),
							on_change: Engine.handle_by(item, |todo, value| update(todo.id, |task| TaskList.with_time(task, value))),
						},
					),
				],
			),
			Win.Ui.hstack(
				design.task_meta,
				[
					Win.Ui.text_with(detail, design.task_detail),
					Engine.when(
						status.map(|state| state != Normal),
						|| Win.Ui.badge(
							status.map(|state| if (state == Overdue) "Overdue" else "Due today"),
							{ tone: status.map(|state| if (state == Overdue) Critical else Warning) },
						),
						|| Engine.text_s(Engine.const("")),
					),
				],
			),
		],
	)
	Win.Ui.panel(design.task_panel, content)
}

notes_panel : () -> Elem(Engine.StoreRoot(_))
notes_panel = || {
	design = TodoStyle.{}
	editor = cells.note_editor.signal()
	is_open = editor.map(
		|current| match current {
			Closed => Bool.False
			Editing(_) => Bool.True
		},
	)
	title = editor.map(
		|current| match current {
			Closed => ""
			Editing(fields) => "Notes for ${fields.title}"
		},
	)
	draft = editor.map(
		|current| match current {
			Closed => ""
			Editing(fields) => fields.draft
		},
	)
	Win.Ui.dialog(
		{
			title,
			subtitle: "Add details or reminders for this task.",
			open: is_open,
			on_close_request: Engine.handle(|_| [cells.note_editor.set(Closed)]),
			footer: Footer(
				Win.Ui.hstack(
					design.notes_commands,
					[
						Win.Ui.spacer(),
						Win.Ui.button(
							"Cancel",
							{
								emphasis: Subtle,
								tooltip: "Discard unsaved note changes",
								on_press: Engine.handle(|_| [cells.note_editor.set(Closed)]),
							},
						),
						Win.Ui.button(
							"Save notes",
							{
								emphasis: Accent,
								enter_action: WindowDefault,
								icon: Engine.const(IconGlyph(Save)),
								tooltip: "Save notes for this task",
								on_press: Engine.handle_by(editor, |current, _| save_note(current)),
							},
						),
					],
				),
			),
		},
		Win.Ui.text_area(draft, { label: "Notes", rows: 5, mode: Editable(Engine.handle(write_note)) }),
	)
}

write_note : Str -> List(Engine.Write(_))
write_note = |draft| [
	cells.note_editor.update(
		|current| match current {
			Closed => Closed
			Editing(fields) => Editing({ ..fields, draft })
		},
	),
]

save_note : NoteEditor -> List(Engine.Write(_))
save_note = |current|
	match current {
		Closed => []
		Editing(fields) => update(fields.id, |task| { ..task, notes: fields.draft }).append(cells.note_editor.set(Closed))
	}

remove : U64 -> List(Engine.Write(_))
remove = |id| [
	cells.todos.update(|all| all.keep_if(|task| task.id != id)),
	cells.note_editor.update(
		|current| match current {
			Editing(fields) if fields.id == id => Closed
			_ => current
		},
	),
]

draft_date : Win.Ui.DateSelection -> List(Engine.Write(_))
draft_date = |date|
	if TaskList.has_due_date(date) {
		[cells.due_date.set(date)]
	} else {
		[cells.due_date.set(NoDate), cells.due_time.set(NoTime)]
	}

add : Task -> List(Engine.Write(_))
add = |todo|
	if todo.title.is_empty() {
		[]
	} else {
		[
			cells.todos.update(|all| all.append(todo)),
			cells.next_id.set(todo.id + 1),
			cells.draft.set(""),
			cells.due_date.set(NoDate),
			cells.due_time.set(NoTime),
		]
	}

update : U64, (Task -> Task) -> List(Engine.Write(_))
update = |id, change| [cells.todos.update(|all| TaskList.update(all, id, change))]
