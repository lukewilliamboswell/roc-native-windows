app [grants, main] { logic: "../logic/main.roc", pf: platform "../../../platform/main.roc" }

import ReadingStyle
import logic.ReadingList
import pf.Dashboard
import pf.Engine exposing [Elem, Signal]
import pf.Forms
import pf.Grants
import pf.Trace
import pf.Ui

## Entry program for Reading List, loading persisted window placement at startup.
main : Engine.Program(_)
main = Engine.program_store({ storage_keys: ["window-placement"] }, |_| store, |boot| view(boot))

## Capabilities granted to Reading List: image decoding only, with no desktop or network grants.
grants = Grants.use([Grants.image_codecs])

## Most recent reversible item action offered by the undo toast.
UndoOp : [NoUndo, UndoToggle(Str), UndoRemove(ReadingList.Item)]

## Initial undo state before any item is toggled or removed.
initial_undo : UndoOp
initial_undo = NoUndo

## Reactive application store holding reading-list state, filter, selection, and toasts.
store = Engine.store(
	ReadingRoom,
	{
		draft: Engine.cell(""),
		items: Engine.cell(ReadingList.empty),
		filter: Engine.cell(Ui.Selection.Selected("all")),
		selected: Engine.cell(Ui.Selection.NoSelection),
		sorted: Engine.cell(Bool.False),
		toasts: Engine.cell(Dashboard.ToastQueue.empty({})),
		last_undo: Engine.cell(initial_undo),
		saved_placement: Engine.cell(""),
		events: Engine.cell(Trace.log({})),
	}.Engine.Cells,
)

## Typed handles to each cell in `store`.
cells = store.cells()

## Serialize a `Ui.WindowPlacement` into the CSV format accepted by `Ui.decode_window_placement`.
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

## Restore window startup geometry from local storage when a valid placement was saved.
startup_from_boot : Engine.Boot -> Ui.WindowStartup
startup_from_boot = |boot|
	match Engine.boot_storage(boot, "window-placement") {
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

## Root Reading List window tree driven by `store` signals and startup `boot` state.
view : Engine.Boot -> Elem(Engine.StoreRoot(_))
view = |boot| {
	design = ReadingStyle.{}
	draft = cells.draft.signal()
	model = cells.items.signal()
	items = model.map(ReadingList.entries)
	filter = cells.filter.signal()
	visible_items = { items, filter }.Signal.map(
		|{ items: all, filter: choice }|
			match choice {
				Selected("unread") => all.keep_if(|item| !item.read)
				Selected("read") => all.keep_if(|item| item.read)
				_ => all
			},
	)
	selected = cells.selected.signal()
	rows = { items: visible_items, sorted: cells.sorted.signal() }.Signal.map(|state|
		if (state.sorted) state.items.sort_with(|a, b| compare_title(a.title.to_utf8(), b.title.to_utf8())) else state.items)
	active = { items: visible_items, selected }.Signal.map(
		|state| match state.selected {
			NoSelection => Err(NoTitle)
			Selected(key) => state.items.find_first(|item| item.title == key).map_err(|_| NoTitle)
		},
	)
	draft_feedback : Signal(_, Forms.Feedback)
	draft_feedback = { draft, items: model }.Signal.map(
		|{ draft: raw, items: all }| {
			trimmed = raw.trim()
			if !trimmed.is_empty() and ReadingList.find(all, trimmed).is_ok() {
				Warning("Already on your reading list.")
			} else {
				Clear
			}
		},
	)
	badge_label = model.map(
		|list| {
			unread = ReadingList.remaining(list)
			if list.count == 0 {
				"0 titles"
			} else if unread == 0 {
				"All ${list.count.to_str()} read"
			} else {
				"${unread.to_str()} unread"
			}
		},
	)
	badge_tone = model.map(
		|list|
			if list.count == 0 {
				Secondary
			} else if ReadingList.remaining(list) == 0 {
				Positive
			} else {
				Accent
			},
	)
	toggle_label = active.map(
		|result| match result {
			Ok(item) if item.read => "Mark unread"
			_ => "Mark read"
		},
	)
	toggle_tooltip = active.map(
		|result| match result {
			Ok(item) if item.read => "Mark the selected title as unread"
			_ => "Mark the selected title as read"
		},
	)
	toggle_selected = |result, _| match result {
		Ok(item) => {
			toast_title = if (item.read) "Marked unread" else "Marked read"
			change([Toggle(item.title)]).concat([
				cells.last_undo.set(UndoToggle(item.title)),
				cells.toasts.update(|q| q.push({ title: toast_title, message: item.title, severity: Success, action: Action({ key: "undo", label: "Undo" }) }).0),
			])
		}
		Err(_) => []
	}
	remove_selected = |result, _| match result {
		Ok(item) => change([Remove(item.title)]).concat([
			cells.selected.set(NoSelection),
			cells.last_undo.set(UndoRemove(item)),
			cells.toasts.update(|q| q.push({ title: "Removed title", message: item.title, severity: Info, action: Action({ key: "undo", label: "Undo" }) }).0),
		])
		Err(_) => []
	}
	on_toast_action = Engine.handle_by(
		cells.last_undo.signal(),
		|undo_op, { id, action_key }| {
			dismiss = cells.toasts.update(|q| q.dismiss(id))
			if action_key != "undo" {
				return [dismiss]
			}
			match undo_op {
				NoUndo => [dismiss]
				UndoToggle(title) => change([Toggle(title)]).concat([
					cells.last_undo.set(NoUndo),
					dismiss,
				])
				UndoRemove(item) => change(if (item.read) [Add(item.title), Toggle(item.title)] else [Add(item.title)]).concat([
					cells.selected.set(Selected(item.title)),
					cells.last_undo.set(NoUndo),
					dismiss,
				])
			}
		},
	)
	is_filtered = filter.map(
		|choice| match choice {
			Selected("unread") | Selected("read") => Bool.True
			_ => Bool.False
		},
	)
	empty_title = { total: model.map(|list| list.count), is_filtered }.Signal.map(
		|{ total, is_filtered: filtered }|
			if total == 0 {
				"No titles yet"
			} else if filtered {
				"No matching titles"
			} else {
				"No titles yet"
			},
	)
	empty_description = { total: model.map(|list| list.count), is_filtered }.Signal.map(
		|{ total, is_filtered: filtered }|
			if total == 0 {
				"Add a book or article above to start your reading list."
			} else if filtered {
				"No titles match the selected status filter."
			} else {
				"Add a book or article above to start your reading list."
			},
	)
	content = Ui.vstack(
		design.page,
		[
			Ui.hstack(
				design.heading,
				[
					Ui.asset_image(Engine.const(Ui.asset("app-art")), { description: Decorative, width: 40, height: 40 }),
					Ui.text_with("Reading list", design.page_title),
					Ui.spacer(),
					Ui.badge(badge_label, { tone: badge_tone }),
				],
			),
			Ui.panel(
				design.entry_panel,
				Ui.vstack(
					design.entry_group,
					[
						Engine.element(
							"prim-text",
							[
								Engine.attr("a11y-id", "field-title-label"),
								Engine.attr("text-style", "body"),
								Engine.attr("color", "@text.primary"),
							],
							[Engine.text("Title")],
						),
						Forms.field(
							{
								label: Engine.const("Title"),
								label_placement: AccessibleOnly,
								density: Compact,
								feedback: draft_feedback,
							},
							Ui.hstack(
								design.entry,
								[
									Ui.flex(
										1,
										Ui.text_field(
											draft,
											{
												label: "Title",
												label_visibility: AccessibleOnly,
												placeholder: "Add something to read",
												tooltip: "Enter a book or article title",
												on_input: Engine.handle(|text| [cells.draft.set(text)]),
											},
										),
									),
									Ui.button(
										"Add",
										{
											emphasis: Accent,
											enter_action: WindowDefault,
											icon: Engine.const(IconGlyph(Add)),
											tooltip: "Add this title to your reading list",
											enabled: draft.map(|text| !text.trim().is_empty()),
											on_press: Engine.handle_by(draft, |title, _| change([Add(title)]).concat([cells.selected.set(Selected(title.trim())), cells.draft.set("")])),
										},
									),
								],
							),
						),
					],
				),
			),
			Ui.panel(
				design.browse_panel,
				Ui.vstack(
					design.browse,
					[
						Ui.combo_box(
							{
								label: "Status filter",
								selected: filter,
								on_select: Engine.handle(|value| [cells.filter.set(value)]),
							},
							Ui.options([
								{ key: "all", label: "All statuses" },
								{ key: "unread", label: "Unread" },
								{ key: "read", label: "Read" },
							]),
						),
						Dashboard.command_bar({
							label: Engine.const("Reading list actions"),
							primary: [
								Command({
									key: "mark",
									label: toggle_label,
									icon: IconGlyph(Check),
									tooltip: toggle_tooltip,
									enabled: active.map(Try.is_ok),
									on_press: Engine.handle_by(active, toggle_selected),
								}),
								Separator,
								Command({
									key: "remove",
									label: Engine.const("Remove"),
									icon: IconGlyph(Delete),
									tooltip: Engine.const("Remove the selected title from the reading list"),
									enabled: active.map(Try.is_ok),
									on_press: Engine.handle_by(active, remove_selected),
								}),
							],
							secondary: [
								MenuAction({
									key: "clear-filter",
									label: Engine.const("Show all statuses"),
									enabled: is_filtered,
									on_select: Engine.handle(|_| [cells.filter.set(Selected("all"))]),
								}),
							],
						}),
					],
				),
			),
			Ui.panel(
				design.list_panel,
				Ui.vstack(
					{ spacing: 8, align: Stretch },
					[
						Ui.context_menu(
							[
								MenuAction({
									key: "toggle-read",
									label: toggle_label,
									enabled: active.map(Try.is_ok),
									on_select: Engine.handle_by(active, toggle_selected),
								}),
								MenuSeparator,
								MenuAction({
									key: "remove-title",
									label: "Remove",
									enabled: active.map(Try.is_ok),
									on_select: Engine.handle_by(active, remove_selected),
								}),
							],
							Ui.list_view(
								{
									label: "Titles",
									visible_rows: 6,
									columns: [
										{ key: "title", heading: "Title", width: Fill },
										{ key: "status", heading: "Status", width: Fixed(108) },
									],
									selected,
									on_select: Engine.handle(|selection| [cells.selected.set(selection)]),
									on_activate: Handle(Engine.handle(|key| change([Toggle(key)]))),
									on_column_press: Handle(Engine.handle(|key| if (key == "title") [cells.sorted.update(|sorted| !sorted)] else [])),
									sort: cells.sorted.signal().map(|sorted| if (sorted) Ascending("title") else Unsorted),
								},
								rows.map(
									|entries| {
										var $list = List.with_capacity(entries.len())
										for entry in entries {
											$list = $list.append(
												Ui.list_row(
													{ key: entry.title },
													[
														Ui.list_cell(entry.title, {}),
														Ui.list_cell(
															if (entry.read) "Read" else "Unread",
															{
																tone: if (entry.read) Positive else Warning,
																presentation: Pill,
															},
														),
													],
												),
											)
										}
										$list
									},
								),
							),
						),
						Engine.when(
							rows.map(List.is_empty),
							|| Dashboard.empty_state({
								icon: Search,
								size: Compact,
								title: empty_title,
								description: empty_description,
								primary_action: Engine.when(
									is_filtered,
									|| Ui.button(
										"Clear filter",
										{
											emphasis: Subtle,
											on_press: Engine.handle(|_| [cells.filter.set(Selected("all"))]),
										},
									),
									|| Ui.empty(),
								),
							}),
							|| Ui.empty(),
						),
					],
				),
			),
			Engine.watch(
				cells.saved_placement.signal(),
				|encoded| if (encoded.is_empty()) [] else [Engine.command(Engine.storage_set(Local, { key: "window-placement", value: encoded }))],
				Engine.ignore({}),
			),
			# The observatory's trace: each action a handler applied, then
			# the list it left. `tests/star/trace.roc` checks a recorded run
			# against `ReadingList.update`.
			Trace.record(cells.events.signal()),
			Engine.watch(
				model.map(observed),
				|list| [Engine.command(Trace.command(Trace.event("reading_list.changed", list)))],
				Engine.ignore({}),
			),
		],
	)
	visible_count = visible_items.map(|list| "${list.len().to_str()} visible")
	unread_count = model.map(|list| "${ReadingList.remaining(list).to_str()} unread")
	Ui.window(
		{
			appearance: Engine.const(design.appearance),
			startup: startup_from_boot(boot),
			on_placement_change: Handle(Engine.handle(|p| [cells.saved_placement.set(encode_placement(p))])),
			status_bar: StatusBar(Dashboard.status_bar({ text: visible_count, trailing: [{ text: unread_count }] })),
			toast_layer: ToastLayer(
				Dashboard.toast_stack({
					queue: cells.toasts.signal(),
					on_queue_change: Engine.handle(|q| [cells.toasts.set(q)]),
					on_action: on_toast_action,
				}),
			),
		},
		content,
	)
}

## Apply `actions` to the `items` cell in order, and record each in the
## observatory's trace. A handler calls it once: one turn writes the trace
## log once.
change : List(ReadingList.Action) -> List(Engine.Write(_))
change = |actions| [
	cells.items.update(|items| actions.fold(items, ReadingList.update)),
	cells.events.update(|log| Trace.write(log, actions.map(|action| Trace.event("reading_list.action", action)))),
]

## What the trace records of the list after a change: its titles in order,
## with how many there are and how many are unread.
observed : ReadingList.Model -> { count : U64, unread : U64, titles : List(Str) }
observed = |list| {
	count: list.count,
	unread: ReadingList.remaining(list),
	titles: ReadingList.entries(list).map(|item| item.title),
}

## Lexicographic UTF-8 byte comparison used when sorting titles by column header.
compare_title : List(U8), List(U8) -> [Before, Same, After]
compare_title = |left, right| match (left, right) {
	([], []) => Same
	([], [_, ..]) => Before
	([_, ..], []) => After
	([a, .. as tail_left], [b, .. as tail_right]) =>
		if (a < b) Before else if (a > b) After else compare_title(tail_left, tail_right)
}

## `encode_placement` formats coordinates, dimensions, mode, and DPI in wire order.
expect encode_placement({ x: 100, y: 80, width: 640, height: 520, mode: Normal, dpi: 96 }) == "100,80,640,520,normal,96"

## Encoded window placement round-trips losslessly through `Ui.decode_window_placement`.
expect Ui.decode_window_placement(encode_placement({ x: 100, y: 80, width: 640, height: 520, mode: Normal, dpi: 96 })) == Ok({ x: 100, y: 80, width: 640, height: 520, mode: Normal, dpi: 96 })

## The Reading List program mounts a non-empty UI tree at startup.
expect Engine.mounts(main) > 0
