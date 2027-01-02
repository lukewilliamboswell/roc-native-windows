app [grants, main] {
	pf: platform "../../../platform/main.roc",
	time: "https://github.com/lukewilliamboswell/roc-time/releases/download/0.6.1/roc-time-BXJSgpnY5WHHL3ww6LnqE4M8K3uYU8p9G5bvvn2pdQAb.tar.zst",
}

import pf.App
import pf.Clock
import pf.Dashboard
import pf.Effect
import pf.Forms
import pf.Grants
import pf.Notifications
import pf.Program
import pf.Signals as Engine exposing [Elem, Signal]
import pf.SignalsUi as Ui
import pf.SingleInstance
import pf.Storage
import pf.Tray
import TaskList exposing [Task]
import TodoStyle

main : Program.Program(_)
main = Engine.program_store(
	{
		zone_days: 366,
		url_schemes: ["roc-todos"],
		storage_keys: ["window-placement"],
	},
	|boot| store_with_boot(boot),
	|boot| view(boot),
)

grants = Grants.use([
	Grants.image_codecs,
	Grants.tray,
	Grants.notifications({ app_id: "Roc.Todos" }),
	Grants.single_instance({ app_id: "Roc.Todos" }),
])

ClockSample : { now : I64, zone : App.Zone }

default_clock : ClockSample
default_clock = { now: 0, zone: App.utc }

clock_interval : Clock.Milliseconds
clock_interval = 60_000

NoteEditor : [Closed, Editing({ id : U64, title : Str, draft : Str })]

closed_editor : NoteEditor
closed_editor = Closed

initial_date_range : Forms.DateRangeSelection
initial_date_range = NoRange

initial_feedback : Forms.Feedback
initial_feedback = Clear

initial_announce : Ui.AnnouncementEvent
initial_announce = { seq: 0, text: "", politeness: Assertive, kind: ActionAborted, activity: "todos-validation" }

DueNotification : [NoDueNotice, NotifyDue({ seq : U64, id : U64, title : Str })]

initial_due_notice : DueNotification
initial_due_notice = NoDueNotice

initial_ordered : Engine.OrderedTable(U64, Task)
initial_ordered = Engine.OrderedTable.empty({})

initial_history : Forms.UndoStack(List(Task))
initial_history = Forms.UndoStack.init([])

DeepLink : [NoLink, FilterQuery(Str), FocusTask(U64)]

parse_deep_link : Str -> DeepLink
parse_deep_link = |raw| {
	trimmed = raw.trim()
	if trimmed.starts_with("roc-todos://filter?q=") {
		q = trimmed.drop_prefix("roc-todos://filter?q=").trim()
		if (q.is_empty()) NoLink else FilterQuery(q)
	} else if trimmed.starts_with("roc-todos://task/") {
		id_str = trimmed.drop_prefix("roc-todos://task/").trim()
		match U64.from_str(id_str) {
			Ok(id) => FocusTask(id)
			Err(_) => NoLink
		}
	} else {
		NoLink
	}
}

encode_placement : Ui.WindowPlacement -> Str
encode_placement = |p| {
	mode = match p.mode {
		Normal => "normal"
		Maximized => "maximized"
		Minimized => "minimized"
		Fullscreen => "fullscreen"
	}
	"${p.x.to_str()},${p.y.to_str()},${p.width.to_str()},${p.height.to_str()},${mode},${p.dpi.to_str()}"
}

format_placement_display : Ui.WindowPlacement -> Str
format_placement_display = |p| {
	mode = match p.mode {
		Normal => "normal"
		Maximized => "maximized"
		Minimized => "minimized"
		Fullscreen => "fullscreen"
	}
	"${p.x.to_str()},${p.y.to_str()},${p.width.to_str()}x${p.height.to_str()},${mode}"
}

startup_from_boot : App.Boot -> Ui.WindowStartup
startup_from_boot = |boot|
	match App.boot_storage(boot, "window-placement") {
		Ok(raw) => match Ui.decode_window_placement(raw) {
			Ok(p) => {
				position: At({ x: p.x, y: p.y }),
				size: Size({ width: p.width, height: p.height }),
				state: p.mode,
			}
			Err(_) => {}
		}
		Err(_) => {}
	}

store_with_boot = |boot| {
	boot_url = match App.boot_url(boot) {
		Ok(raw) => raw
		Err(NoUrl) => ""
	}
	initial_search = match parse_deep_link(boot_url) {
		FilterQuery(q) => q
		_ => ""
	}
	Engine.store(
		Todos,
		{
			draft: Engine.cell(""),
			search: Engine.cell(initial_search),
			date_range: Engine.cell(initial_date_range),
			clock: Engine.cell({ now: boot.now_ms, zone: boot.zone }),
			due_date: Engine.cell(NoDate),
			due_time: Engine.cell(NoTime),
			next_id: Engine.cell(1.U64),
			todos: Engine.ordered_table(initial_ordered),
			history: Engine.cell(initial_history),
			note_editor: Engine.cell(closed_editor),
			form_feedback: Engine.cell(initial_feedback),
			focus_invalid: Engine.cell({ seq: 0.U64, reference: "" }),
			announce: Engine.cell(initial_announce),
			toasts: Engine.cell(Dashboard.ToastQueue.empty({})),
			hidden: Engine.cell(Bool.False),
			tray_menu_open: Engine.cell(Bool.False),
			quit_requested: Engine.cell(Bool.False),
			notified_ids: Engine.cell(Set.empty()),
			due_notice: Engine.cell(initial_due_notice),
			active_link: Engine.cell(boot_url),
			saved_placement: Engine.cell(""),
			placement_display: Engine.cell(""),
		}.Engine.Cells,
	)
}

store = Engine.store(
	Todos,
	{
		draft: Engine.cell(""),
		search: Engine.cell(""),
		date_range: Engine.cell(initial_date_range),
		clock: Engine.cell(default_clock),
		due_date: Engine.cell(NoDate),
		due_time: Engine.cell(NoTime),
		next_id: Engine.cell(1.U64),
		todos: Engine.ordered_table(initial_ordered),
		history: Engine.cell(initial_history),
		note_editor: Engine.cell(closed_editor),
		form_feedback: Engine.cell(initial_feedback),
		focus_invalid: Engine.cell({ seq: 0.U64, reference: "" }),
		announce: Engine.cell(initial_announce),
		toasts: Engine.cell(Dashboard.ToastQueue.empty({})),
		hidden: Engine.cell(Bool.False),
		tray_menu_open: Engine.cell(Bool.False),
		quit_requested: Engine.cell(Bool.False),
		notified_ids: Engine.cell(Set.empty()),
		due_notice: Engine.cell(initial_due_notice),
		active_link: Engine.cell(""),
		saved_placement: Engine.cell(""),
		placement_display: Engine.cell(""),
	}.Engine.Cells,
)

cells = store.cells()

table_to_tasks : Engine.OrderedTable(U64, Task) -> List(Task)
table_to_tasks = |tbl| tbl.fold([], |acc, _, task| acc.append(task))

tasks_to_table : List(Task) -> Engine.OrderedTable(U64, Task)
tasks_to_table = |list|
	list.fold(Engine.OrderedTable.empty({}), |tbl, task| tbl.insert_at(task.id, task, Last))

validate_new_task : Str, Ui.DateSelection, Ui.TimeSelection -> Forms.Check({ title : Str, due_date : Ui.DateSelection, due_time : Ui.TimeSelection })
validate_new_task = |raw_title, due_date, due_time|
	{
		title: Forms.Check.required("title", "new-todo-input", "Enter a task title.", raw_title)
			.and_then(|t| Forms.Check.min_len("title", "new-todo-input", 2, t)),
		due_date: Forms.Check.ok(due_date),
		due_time: Forms.Check.ok(due_time),
	}.Forms.Check.and_then(
		|entry|
			match (entry.due_date, entry.due_time) {
				(NoDate, Time(_)) => Forms.Check.fail(
					Forms.FieldError.{
						field: "due_date",
						reference: "new-due-date",
						code: CrossField("due-time-needs-date"),
						message: "Choose a due date before setting a due time.",
					},
				)
				_ => Forms.Check.ok(entry)
			},
	)

commit_tasks : Str, List(Task) -> List(Engine.Write(_))
commit_tasks = |label, next_list| [
	cells.todos.set(tasks_to_table(next_list)),
	cells.history.update(|stack| stack.push(label, next_list)),
]

push_toast : Str, Str, Dashboard.ToastSeverity -> Engine.Write(_)
push_toast = |title, message, severity|
	cells.toasts.update(|q| q.push({ title, message, severity }).0)

announce_message : Str, Ui.AnnouncementPoliteness, Ui.AnnouncementKind -> Engine.Write(_)
announce_message = |text, politeness, kind|
	cells.announce.update(|prev| { seq: prev.seq + 1, text, politeness, kind, activity: "todos" })

view : App.Boot -> Elem(Engine.StoreRoot(_))
view = |boot| {
	design = TodoStyle.{}
	draft = cells.draft.signal()
	search = cells.search.signal()
	date_range = cells.date_range.signal()
	due_date = cells.due_date.signal()
	due_time = cells.due_time.signal()
	todos_table = cells.todos.signal()
	todos = todos_table.map(table_to_tasks)
	visible_todos = { todos, search, date_range }.Signal.map(
		|state| TaskList.filter_by_date_range(TaskList.filter_tasks(state.todos, state.search), state.date_range),
	)
	clock = cells.clock.signal()
	today_sel = clock.map(|sample| TaskList.project_date(sample.zone, sample.now))
	today_civil = today_sel.map(
		|sel| match sel {
			Date(d) => { year: d.year, month: d.month, day: d.day }
			NoDate => { year: 2027, month: 3, day: 14 }
		},
	)
	outside = clock.map(|sample| if (sample.zone.offset_at(sample.now).is_err()) [sample.now] else [])
	add_context = { draft, due_date, due_time, id: cells.next_id.signal(), todos }.Signal.map(|v| v)
	history = cells.history.signal()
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
	do_undo = |stack| {
		if !stack.can_undo() {
			return []
		}
		next_stack = stack.undo()
		restored = next_stack.current()
		[
			cells.history.set(next_stack),
			cells.todos.set(tasks_to_table(restored)),
			push_toast("Undid change", "Restored previous task list.", Info),
			announce_message("Undid last task change.", Polite, ActionCompleted),
		]
	}
	do_redo = |stack| {
		if !stack.can_redo() {
			return []
		}
		next_stack = stack.redo()
		restored = next_stack.current()
		[
			cells.history.set(next_stack),
			cells.todos.set(tasks_to_table(restored)),
			push_toast("Redid change", "Reapplied task change.", Info),
			announce_message("Redid task change.", Polite, ActionCompleted),
		]
	}
	content = Ui.vstack(
		design.page,
		[
			Ui.announce(cells.announce.signal()),
			Forms.focus_first_invalid(cells.focus_invalid.signal()),
			Forms.undo_accelerators({
				outside_text: Bool.True,
				on_action: Engine.handle_by(
					history,
					|stack, action| match action {
						Undo => do_undo(stack)
						Redo => do_redo(stack)
					},
				),
			}),
			Ui.hstack(
				design.header,
				[
					Ui.asset_image(Engine.const(Ui.asset("app-art")), { description: Decorative, width: 32, height: 32 }),
					Ui.text_with("To-do list", design.title),
					Ui.spacer(),
					Ui.button(
						"Undo",
						{
							emphasis: Subtle,
							enabled: history.map(|s| s.can_undo()),
							tooltip: Engine.const("Undo the last task change (Ctrl+Z)"),
							on_press: Engine.handle_by(history, |stack, _| do_undo(stack)),
						},
					),
					Ui.button(
						"Redo",
						{
							emphasis: Subtle,
							enabled: history.map(|s| s.can_redo()),
							tooltip: Engine.const("Redo the undone task change (Ctrl+Y)"),
							on_press: Engine.handle_by(history, |stack, _| do_redo(stack)),
						},
					),
				],
			),
			Engine.when(
				cells.active_link.signal().map(|raw| !raw.is_empty()),
				|| Engine.element(
					"prim-text",
					[
						Engine.test_id("active-deep-link"),
						Engine.attr("color", "@text.secondary"),
						Engine.attr("text-style", "caption"),
					],
					[Engine.text_s(cells.active_link.signal())],
				),
				|| Ui.empty(),
			),
			Ui.panel(
				design.entry_panel,
				Ui.vstack(
					design.entry,
					[
						Ui.hstack(
							design.entry_title,
							[
								Ui.flex(
									1,
									Forms.field(
										{
											label: Engine.const("New to-do"),
											label_placement: AccessibleOnly,
											density: Compact,
											required: Bool.True,
											feedback: cells.form_feedback.signal(),
										},
										Ui.text_field(
											draft,
											{
												label: "New to-do",
												placeholder: "What needs doing?",
												tooltip: "Enter a task title",
												reference: "new-todo-input",
												on_input: Engine.handle(|text| [cells.draft.set(text), cells.form_feedback.set(Clear)]),
											},
										),
									),
								),
								Ui.button(
									"Add",
									{
										emphasis: Accent,
										enter_action: WindowDefault,
										icon: Engine.const(IconGlyph(Add)),
										tooltip: "Add this task to the list",
										enabled: draft.map(|t| !t.trim().is_empty()),
										on_press: Engine.handle_by(
											add_context,
											|ctx, _| submit_new_task(ctx.todos, ctx.id, ctx.draft, ctx.due_date, ctx.due_time),
										),
									},
								),
							],
						),
						Ui.hstack(
							design.entry_due,
							[
								Forms.field(
									{
										label: Engine.const("New due date"),
										label_placement: AccessibleOnly,
										density: Compact,
									},
									Ui.date_field(
										due_date,
										{
											label: "New due date",
											today: today_sel,
											show_today: Bool.True,
											show_clear: Bool.True,
											reference: "new-due-date",
											on_change: Engine.handle(draft_date),
										},
									),
								),
								Forms.field(
									{
										label: Engine.const("New due time"),
										label_placement: AccessibleOnly,
										density: Compact,
									},
									Ui.time_field(
										due_time,
										{
											label: "New due time",
											enabled: due_date.map(TaskList.has_due_date),
											on_change: Engine.handle(|time| [cells.due_time.set(time)]),
										},
									),
								),
							],
						),
					],
				),
			),
			Ui.panel(
				design.filter_panel,
				Ui.vstack(
					design.filter_stack,
					[
						Ui.search_box(
							search,
							{
								label: "Filter tasks",
								placeholder: "Filter by title or notes...",
								on_input: Engine.handle(|text| [cells.search.set(text)]),
							},
						),
						Engine.element(
							"prim-box",
							[Engine.test_id("due-date-range"), Engine.attr("layout-dir", "column"), Engine.attr("layout-w", "100%"), Engine.attr("layout-gap", "6")],
							[
								Forms.date_range_picker({
									label: Engine.const("Due date window"),
									value: date_range,
									today: today_civil,
									presets: [Today, Last7Days, ThisMonth, Last30Days],
									on_change: Engine.handle(|sel| [cells.date_range.set(sel)]),
								}),
								Ui.hstack(
									{ spacing: 6, align: Center },
									[
										Ui.button(
											"Filter today",
											{
												emphasis: Subtle,
												on_press: Engine.handle_by(today_civil, |day, _| [cells.date_range.set(Range(Forms.resolve_preset(Today, day)))]),
											},
										),
										Ui.button(
											"Filter this month",
											{
												emphasis: Subtle,
												on_press: Engine.handle_by(today_civil, |day, _| [cells.date_range.set(Range(Forms.resolve_preset(ThisMonth, day)))]),
											},
										),
										Ui.button(
											"All dates",
											{
												emphasis: Subtle,
												enabled: date_range.map(|sel| sel != NoRange),
												on_press: Engine.handle(|_| [cells.date_range.set(NoRange)]),
											},
										),
									],
								),
							],
						),
						Ui.hstack(
							design.summary,
							[
								Ui.text_with(visible_todos.map(TaskList.remaining), design.remaining),
								Ui.spacer(),
								Ui.aggregate_checkbox(
									"Complete all visible tasks",
									{
										state: visible_todos.map(TaskList.completion),
										enabled: visible_todos.map(|all| !all.is_empty()),
										on_change: Engine.handle_by(
											{ all: todos, shown: visible_todos }.Signal.map(|s| s),
											|{ all, shown }, done| {
												ids = shown.map(|task| task.id)
												next_list = all.map(|task| if (ids.contains(task.id)) { ..task, done } else task)
												commit_tasks(if (done) "Complete visible" else "Reopen visible", next_list)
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
			Ui.scroll_view(
				{ axis: Vertical, height: Fill },
				Ui.vstack(
					design.task_list,
					[
						Engine.when(
							empty_state.map(|state| state != HasTasks),
							|| Ui.info_bar({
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
							visible_todos.map(|items| Engine.Rows.distinct(items, |todo| todo.id.to_str())),
							|row| todo_row(row.item()),
						),
					],
				),
			),
			Engine.when(
				cells.placement_display.signal().map(|p| !p.is_empty()),
				|| Engine.element(
					"prim-text",
					[
						Engine.test_id("window-placement"),
						Engine.attr("color", "@text.secondary"),
						Engine.attr("text-style", "caption"),
					],
					[Engine.text_s(cells.placement_display.signal())],
				),
				|| Ui.empty(),
			),
			Engine.watch(
				cells.saved_placement.signal(),
				|encoded| if (encoded.is_empty()) [] else [Effect.command(Storage.set(Local, { key: "window-placement", value: encoded }))],
				Engine.ignore({}),
			),
			Engine.watch(
				Engine.const({}),
				|_| [Clock.interval(clock_interval)],
				Engine.react_by(
					{ todos, clock, notified: cells.notified_ids.signal() }.Signal.map(|s| s),
					|state, _, sample| match sample {
						Ok(now) => {
							next_clock = { ..state.clock, now }
							next_today = TaskList.project_date(next_clock.zone, now)
							base = [cells.clock.set(next_clock)]
							match find_unnotified_due_task(state.todos, next_today, state.notified) {
								Ok(task) => base.concat([
									cells.notified_ids.update(|ids| ids.insert(task.id)),
									cells.due_notice.update(
										|prev| {
											seq = match prev {
												NoDueNotice => 1
												NotifyDue({ seq: n, .. }) => n + 1
											}
											NotifyDue({ seq, id: task.id, title: task.title })
										},
									),
								])
								Err(NoneDue) => base
							}
						}
						Err(_) => []
					},
				),
			),
			Engine.watch_latest(
				outside,
				|samples| samples.map(|_| App.environment({})),
				Engine.react(
					|_, outcome| match outcome {
						Ok(facts) => [cells.clock.set({ now: facts.now_ms, zone: facts.zone })]
						Err(_) => []
					},
				),
			),
			Engine.watch(
				cells.due_notice.signal(),
				|notice| match notice {
					NoDueNotice => []
					NotifyDue({ id, title, .. }) => [
						Notifications.send({
							title: "Task Due",
							body: title,
							tag: "due-${id.to_str()}",
							group: "todos",
							payload: id.to_str(),
							actions: [
								{ id: "done", label: "Mark Done" },
								{ id: "snooze", label: "Snooze 15m" },
							],
						}),
					]
				},
				Engine.ignore({}),
			),
			Engine.watch(
				Engine.const({}),
				|_| [Notifications.events({})],
				Engine.react_by(
					todos,
					|all, _, result| match result {
						Ok(Activated({ action: Button("done"), payload, .. })) => match U64.from_str(payload) {
							Ok(id) => {
								next_list = TaskList.update(all, id, |t| { ..t, done: Bool.True })
								commit_tasks("Mark done from notification", next_list).append(
									push_toast("Marked done", "Completed task from notification.", Success),
								)
							}
							Err(_) => []
						}
						Ok(Activated({ action: Button("snooze"), payload, .. })) => [
							push_toast("Snoozed 15m", "Reminder snoozed for task #${payload}.", Info),
						]
						Ok(Activated({ action: Body, .. })) => [cells.hidden.set(Bool.False)]
						_ => []
					},
				),
			),
			Engine.watch(
				Engine.const({}),
				|_| [SingleInstance.activations({})],
				Engine.react(
					|_, result| match result {
						Ok({ url: Url(raw), .. }) => {
							base = [cells.hidden.set(Bool.False), cells.active_link.set(raw)]
							match parse_deep_link(raw) {
								FilterQuery(q) => base.append(cells.search.set(q))
								FocusTask(id) => base.append(push_toast("Opened task", "Focused task #${id.to_str()} from deep link.", Info))
								NoLink => base
							}
						}
						Ok(_) => [cells.hidden.set(Bool.False)]
						Err(_) => []
					},
				),
			),
			Engine.watch(
				cells.quit_requested.signal(),
				|quit| if (quit) [Effect.command(Tray.force_quit({}))] else [],
				Engine.ignore({}),
			),
		],
	)
	open_text = todos.map(|all| "${TaskList.open_count(all).to_str()} open")
	done_text = todos.map(|all| "${TaskList.done_count(all).to_str()} completed")
	tray_tooltip = todos.map(|all| "To-do list (${TaskList.open_count(all).to_str()} open)")
	tray_items = [
		MenuAction({
			key: "show",
			label: Engine.const("Show To-do list"),
			on_select: Engine.handle(|_| [cells.hidden.set(Bool.False), cells.tray_menu_open.set(Bool.False)]),
		}),
		MenuSeparator,
		MenuAction({
			key: "quit",
			label: Engine.const("Quit"),
			on_select: Engine.handle(|_| [cells.tray_menu_open.set(Bool.False), cells.quit_requested.set(Bool.True)]),
		}),
	]
	Ui.window(
		{
			appearance: Engine.const(design.appearance),
			startup: startup_from_boot(boot),
			visibility: cells.hidden.signal().map(|h| if (h) Hidden else Visible),
			on_minimize: Handle(Engine.handle(|_| [cells.hidden.set(Bool.True)])),
			on_placement_change: Handle(Engine.handle(|p| [cells.saved_placement.set(encode_placement(p)), cells.placement_display.set(format_placement_display(p))])),
			tray: Tray({
				tooltip: tray_tooltip,
				on_event: Engine.handle(
					|ev| match ev {
						Click | DoubleClick => [cells.hidden.set(Bool.False), cells.tray_menu_open.set(Bool.False)]
						ContextMenu => [cells.tray_menu_open.set(Bool.True)]
						MiddleClick => []
					},
				),
				menu: Menu({
					open: cells.tray_menu_open.signal(),
					on_dismiss: Engine.handle(|_| [cells.tray_menu_open.set(Bool.False)]),
					items: tray_items,
				}),
			}),
			status_bar: StatusBar(Dashboard.status_bar({ text: open_text, trailing: [{ text: done_text }] })),
			toast_layer: ToastLayer(
				Dashboard.toast_stack({
					queue: cells.toasts.signal(),
					on_queue_change: Engine.handle(|q| [cells.toasts.set(q)]),
					on_action: Engine.handle(|{ id, .. }| [cells.toasts.update(|q| q.dismiss(id))]),
				}),
			),
		},
		content,
	)
}

find_unnotified_due_task : List(Task), Ui.DateSelection, Set(U64) -> Try(Task, [NoneDue])
find_unnotified_due_task = |tasks, today, notified|
	tasks
		.find_first(
			|task| {
				status = TaskList.due_status(task, today)
				(status == DueToday or status == Overdue) and !notified.contains(task.id)
			},
		)
		.map_err(|_| NoneDue)

reorder_in_list : List(Task), U64, U64, [Before, After, Inside] -> List(Task)
reorder_in_list = |tasks, source_id, target_id, placement| {
	if source_id == target_id {
		return tasks
	}
	tbl = tasks_to_table(tasks)
	place = match placement {
		Before => Before(target_id)
		After | Inside => After(target_id)
	}
	table_to_tasks(tbl.move(source_id, place))
}

move_task_step : List(Task), U64, [MoveUp, MoveDown] -> List(Task)
move_task_step = |tasks, id, direction| {
	match tasks.find_first_index(|t| t.id == id) {
		Err(_) => tasks
		Ok(idx) => match direction {
			MoveUp =>
				if idx == 0 {
					tasks
				} else {
					match tasks.get(idx - 1) {
						Ok(prev) => reorder_in_list(tasks, id, prev.id, Before)
						Err(_) => tasks
					}
				}
			MoveDown =>
				match tasks.get(idx + 1) {
					Ok(next) => reorder_in_list(tasks, id, next.id, After)
					Err(_) => tasks
				}
		}
	}
}

todo_row = |item| {
	design = TodoStyle.{}
	all_todos = cells.todos.signal().map(table_to_tasks)
	today = cells.clock.signal().map(|sample| TaskList.project_date(sample.zone, sample.now))
	date = item.map(|todo| todo.due_date)
	detail = { item, today }.Signal.map(|reading| TaskList.due_summary(reading.item, reading.today))
	status = { item, today }.Signal.map(|reading| TaskList.due_status(reading.item, reading.today))
	row_key = item.map(|todo| todo.id.to_str())
	row_ctx = { todo: item, all: all_todos }.Signal.map(|s| s)
	row_panel = Ui.panel(
		design.task_panel,
		Ui.vstack(
			design.task,
			[
				Ui.hstack(
					{ spacing: 8, align: Center },
					[
						Ui.checkbox(
							item.map(|todo| todo.title),
							{
								checked: item.map(|todo| todo.done),
								on_change: Engine.handle_by(
									row_ctx,
									|{ todo, all }, done|
										commit_tasks("Toggle task", TaskList.update(all, todo.id, |task| { ..task, done })),
								),
							},
						),
					],
				),
				Ui.wrap(
					{ spacing_x: 6, spacing_y: 6 },
					[
						Ui.button(
							item.map(|todo| "Move up ${todo.title}"),
							{
								emphasis: Subtle,
								tooltip: Engine.const("Move task higher in priority (Alt+Up)"),
								on_press: Engine.handle_by(
									row_ctx,
									|{ todo, all }, _|
										commit_tasks("Reorder task", move_task_step(all, todo.id, MoveUp))
											.append(announce_message("Moved ${todo.title} up.", Polite, ActionCompleted)),
								),
							},
						),
						Ui.button(
							item.map(|todo| "Move down ${todo.title}"),
							{
								emphasis: Subtle,
								tooltip: Engine.const("Move task lower in priority (Alt+Down)"),
								on_press: Engine.handle_by(
									row_ctx,
									|{ todo, all }, _|
										commit_tasks("Reorder task", move_task_step(all, todo.id, MoveDown))
											.append(announce_message("Moved ${todo.title} down.", Polite, ActionCompleted)),
								),
							},
						),
						Ui.button(
							item.map(|todo| "Notes for ${todo.title}"),
							{
								emphasis: Subtle,
								icon: Engine.const(IconGlyph(Edit)),
								tooltip: "Open notes for this task",
								on_press: Engine.handle_by(item, |todo, _| [cells.note_editor.set(Editing({ id: todo.id, title: todo.title, draft: todo.notes }))]),
							},
						),
						Ui.button(
							"Remove",
							{
								emphasis: Critical,
								icon: Engine.const(IconGlyph(Delete)),
								tooltip: "Delete this task",
								on_press: Engine.handle_by(row_ctx, |{ todo, all }, _| remove(all, todo.id, todo.title)),
							},
						),
					],
				),
				Ui.hstack(
					design.task_due,
					[
						Ui.date_field(
							date,
							{
								label: item.map(|todo| "Due date for ${todo.title}"),
								today,
								show_today: Bool.True,
								show_clear: Bool.True,
								on_change: Engine.handle_by(
									row_ctx,
									|{ todo, all }, value|
										commit_tasks("Update due date", TaskList.update(all, todo.id, |task| TaskList.with_date(task, value))),
								),
							},
						),
						Ui.time_field(
							item.map(|todo| todo.due_time),
							{
								label: item.map(|todo| "Due time for ${todo.title}"),
								enabled: date.map(TaskList.has_due_date),
								on_change: Engine.handle_by(
									row_ctx,
									|{ todo, all }, value|
										commit_tasks("Update due time", TaskList.update(all, todo.id, |task| TaskList.with_time(task, value))),
								),
							},
						),
					],
				),
				Ui.hstack(
					design.task_meta,
					[
						Ui.text_with(detail, design.task_detail),
						Engine.when(
							status.map(|state| state != Normal),
							|| Ui.badge(
								status.map(|state| if (state == Overdue) "Overdue" else "Due today"),
								{ tone: status.map(|state| if (state == Overdue) Critical else Warning) },
							),
							|| Engine.text_s(Engine.const("")),
						),
					],
				),
			],
		),
	)
	Engine.element(
		"prim-box",
		[
			Engine.test_id_s(row_key.map(|k| "todo-row-${k}")),
			Engine.attr("layout-dir", "column"),
			Engine.attr("layout-w", "100%"),
			Engine.attr("focusable", "true"),
			Engine.on(
				"key-down",
				Engine.handle_by(
					row_ctx,
					|{ todo, all }, payload|
						if payload.contains("Alt+ArrowUp") {
							commit_tasks("Reorder task", move_task_step(all, todo.id, MoveUp))
						} else if payload.contains("Alt+ArrowDown") {
							commit_tasks("Reorder task", move_task_step(all, todo.id, MoveDown))
						} else {
							[]
						},
				),
			),
			Engine.attr_s("drag-source", row_key),
			Engine.attr("drag-channel", "todo-row"),
			Engine.attr("drag-axis", "y"),
			Engine.attr_s("drop-zone", row_key),
			Engine.attr("drop-accepts", "todo-row"),
			Engine.attr("drop-modes", "before,after"),
			Engine.attr("drop-axis", "y"),
			Engine.on(
				"drop",
				Engine.handle_by(
					all_todos,
					|all, payload| match payload.split_on("\u(0000)") {
						[source_key, target_key, _, place_s] => {
							placement = if (place_s == "before") Before else if (place_s == "inside") Inside else After
							match (U64.from_str(source_key), U64.from_str(target_key)) {
								(Ok(src), Ok(dst)) =>
									commit_tasks("Reorder task", reorder_in_list(all, src, dst, placement))
										.append(announce_message("Reordered task.", Polite, ActionCompleted))
								_ => []
							}
						}
						_ => []
					},
				),
			),
		],
		[row_panel],
	)
}

notes_panel : () -> Elem(Engine.StoreRoot(_))
notes_panel = || {
	design = TodoStyle.{}
	editor = cells.note_editor.signal()
	todos = cells.todos.signal().map(table_to_tasks)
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
	Ui.dialog(
		{
			title,
			subtitle: "Add details or reminders for this task.",
			open: is_open,
			size: Standard,
			dismiss_on_outside: Bool.True,
			initial_focus: "notes-area",
			on_close_request: Engine.handle(|_| [cells.note_editor.set(Closed)]),
			footer: Footer(
				Ui.hstack(
					design.notes_commands,
					[
						Ui.spacer(),
						Ui.button(
							"Cancel",
							{
								emphasis: Subtle,
								tooltip: "Discard unsaved note changes",
								on_press: Engine.handle(|_| [cells.note_editor.set(Closed)]),
							},
						),
						Ui.button(
							"Save notes",
							{
								emphasis: Accent,
								enter_action: WindowDefault,
								icon: Engine.const(IconGlyph(Save)),
								tooltip: "Save notes for this task",
								on_press: Engine.handle_by(
									{ current: editor, all: todos }.Signal.map(|s| s),
									|{ current, all }, _| save_note(all, current),
								),
							},
						),
					],
				),
			),
		},
		Ui.text_area(draft, { label: "Notes", rows: 5, reference: "notes-area", mode: Editable(Engine.handle(write_note)) }),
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

save_note : List(Task), NoteEditor -> List(Engine.Write(_))
save_note = |all, current|
	match current {
		Closed => []
		Editing(fields) =>
			commit_tasks("Save notes", TaskList.update(all, fields.id, |task| { ..task, notes: fields.draft }))
				.append(cells.note_editor.set(Closed))
	}

remove : List(Task), U64, Str -> List(Engine.Write(_))
remove = |all, id, title| {
	next_list = all.keep_if(|task| task.id != id)
	commit_tasks("Remove task", next_list).concat([
		cells.note_editor.update(
			|current| match current {
				Editing(fields) if fields.id == id => Closed
				_ => current
			},
		),
		push_toast("Removed task", title, Info),
	])
}

draft_date : Ui.DateSelection -> List(Engine.Write(_))
draft_date = |date|
	if TaskList.has_due_date(date) {
		[cells.due_date.set(date)]
	} else {
		[cells.due_date.set(NoDate), cells.due_time.set(NoTime)]
	}

submit_new_task : List(Task), U64, Str, Ui.DateSelection, Ui.TimeSelection -> List(Engine.Write(_))
submit_new_task = |all, id, raw_title, due_date, due_time|
	match validate_new_task(raw_title, due_date, due_time).to_try() {
		Ok({ title, due_date: valid_date, due_time: valid_time }) => {
			todo = { id, title, done: Bool.False, notes: "", due_date: valid_date, due_time: valid_time }
			next_list = all.append(todo)
			commit_tasks("Add task", next_list).concat([
				cells.next_id.set(id + 1),
				cells.draft.set(""),
				cells.due_date.set(NoDate),
				cells.due_time.set(NoTime),
				cells.form_feedback.set(Clear),
				push_toast("Added task", title, Success),
			])
		}
		Err(errs) => match errs.first() {
			Ok(first) => [
				cells.form_feedback.set(Invalid(first.message)),
				cells.focus_invalid.update(|prev| { seq: prev.seq + 1, reference: first.reference }),
				announce_message(first.message, Assertive, ActionAborted),
			]
			Err(_) => []
		}
	}

expect parse_deep_link("roc-todos://filter?q=proposal") == FilterQuery("proposal")
expect parse_deep_link("roc-todos://task/42") == FocusTask(42)
expect validate_new_task("Review proposal", NoDate, NoTime).is_valid()
expect !validate_new_task("a", NoDate, NoTime).is_valid()
expect {
	t1 = { id: 1, title: "Alpha", done: Bool.False, notes: "", due_date: NoDate, due_time: NoTime }
	t2 = { id: 2, title: "Beta", done: Bool.False, notes: "", due_date: NoDate, due_time: NoTime }
	reorder_in_list([t1, t2], 2, 1, Before).map(|t| t.id) == [2, 1]
		and move_task_step([t1, t2], 2, MoveUp).map(|t| t.id) == [2, 1]
}
expect Program.mounts(main) > 0
