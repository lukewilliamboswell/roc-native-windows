app [main, native] { logic: "../logic/main.roc", pf: platform "../../../platform/main.roc" }

import ReadingStyle
import logic.ReadingList
import pf.Engine exposing [Elem, Signal]
import pf.Win

main : Engine.Program(_)
main = Engine.program_store({}, |_| store, |_| view())

native = Win.Features.use([Win.Features.image_codecs])

store = Engine.store(
	ReadingRoom,
	{
		draft: Engine.cell(""),
		items: Engine.cell(ReadingList.empty),
		filter: Engine.cell(Win.Ui.Selection.Selected("all")),
		selected: Engine.cell(Win.Ui.Selection.NoSelection),
		sorted: Engine.cell(Bool.False),
	}.Engine.Cells,
)

cells = store.cells()

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	design = ReadingStyle.{}
	draft = cells.draft.signal()
	items = cells.items.signal()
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
	badge_label = items.map(
		|list| {
			unread = ReadingList.remaining(list)
			if list.is_empty() {
				"0 titles"
			} else if unread == 0 {
				"All ${list.len().to_str()} read"
			} else {
				"${unread.to_str()} unread"
			}
		},
	)
	badge_tone = items.map(
		|list|
			if list.is_empty() {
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
		Ok(item) => [change(Toggle(item.title))]
		Err(_) => []
	}
	remove_selected = |result, _| match result {
		Ok(item) => [change(Remove(item.title)), cells.selected.set(NoSelection)]
		Err(_) => []
	}
	content = Win.Ui.vstack(
		design.page,
		[
			Win.Ui.hstack(
				design.heading,
				[
					Win.Ui.asset_image(Engine.const(Win.asset("app-art")), { description: Decorative, width: 40, height: 40 }),
					Win.Ui.text_with("Reading list", design.page_title),
					Win.Ui.spacer(),
					Win.Ui.badge(badge_label, { tone: badge_tone }),
				],
			),
			Win.Ui.panel(
				design.entry_panel,
				Win.Ui.hstack(
					design.entry,
					[
						Win.Ui.flex(
							1,
							Win.Ui.text_field(
								draft,
								{
									label: "Title",
									placeholder: "Add something to read",
									tooltip: "Enter a book or article title",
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
								tooltip: "Add this title to your reading list",
								enabled: draft.map(|text| !text.trim().is_empty()),
								on_press: Engine.handle_by(draft, |title, _| [change(Add(title)), cells.selected.set(Selected(title.trim())), cells.draft.set("")]),
							},
						),
					],
				),
			),
			Win.Ui.panel(
				design.browse_panel,
				Win.Ui.vstack(
					design.browse,
					[
						Win.Ui.combo_box(
							{
								label: "Status filter",
								selected: filter,
								on_select: Engine.handle(|value| [cells.filter.set(value)]),
							},
							Win.Ui.options([
								{ key: "all", label: "All statuses" },
								{ key: "unread", label: "Unread" },
								{ key: "read", label: "Read" },
							]),
						),
						Win.Ui.toolbar(
							{ label: "Reading list actions" },
							[
								Win.Ui.toolbar_button(
									toggle_label,
									{
										key: "mark",
										icon: Engine.const(IconGlyph(Check)),
										tooltip: toggle_tooltip,
										enabled: active.map(Try.is_ok),
										on_press: Engine.handle_by(active, toggle_selected),
									},
								),
								Win.Ui.toolbar_separator(),
								Win.Ui.toolbar_button(
									"Remove",
									{
										key: "remove",
										icon: Engine.const(IconGlyph(Delete)),
										tooltip: "Remove the selected title from the reading list",
										enabled: active.map(Try.is_ok),
										on_press: Engine.handle_by(active, remove_selected),
									},
								),
							],
						),
					],
				),
			),
			Win.Ui.panel(
				design.list_panel,
				Win.Ui.context_menu(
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
					Win.Ui.list_view(
						{
							label: "Titles",
							visible_rows: 6,
							columns: [
								{ key: "title", heading: "Title", width: Fill },
								{ key: "status", heading: "Status", width: Fixed(108) },
							],
							selected,
							on_select: Engine.handle(|selection| [cells.selected.set(selection)]),
							on_activate: Handle(Engine.handle(|key| [change(Toggle(key))])),
							on_column_press: Handle(Engine.handle(|key| if (key == "title") [cells.sorted.update(|sorted| !sorted)] else [])),
							sort: cells.sorted.signal().map(|sorted| if (sorted) Ascending("title") else Unsorted),
						},
						[
							Engine.each(
								rows,
								|item| item.title,
								|row| {
									item = row.item()
									title = item.map(|entry| entry.title)
									Win.Ui.list_row(
										{ key: title },
										[
											Win.Ui.list_cell(title, { column: "title" }),
											Win.Ui.list_cell(
												item.map(|entry| if (entry.read) "Read" else "Unread"),
												{
													column: "status",
													tone: item.map(|entry| if (entry.read) Positive else Warning),
													presentation: Engine.const(Pill),
												},
											),
										],
									)
								},
							),
						],
					),
				),
			),
		],
	)
	visible_count = visible_items.map(|list| "${list.len().to_str()} visible")
	unread_count = items.map(|list| "${ReadingList.remaining(list).to_str()} unread")
	Win.Ui.window(
		{
			appearance: Engine.const(design.appearance),
			status_bar: StatusBar({ text: visible_count, trailing: [{ text: unread_count }] }),
		},
		content,
	)
}

change : ReadingList.Action -> Engine.Write(_)
change = |action| cells.items.update(|items| ReadingList.update(items, action))

compare_title : List(U8), List(U8) -> [Before, Same, After]
compare_title = |left, right| match (left, right) {
	([], []) => Same
	([], [_, ..]) => Before
	([_, ..], []) => After
	([a, .. as tail_left], [b, .. as tail_right]) =>
		if (a < b) Before else if (a > b) After else compare_title(tail_left, tail_right)
}
