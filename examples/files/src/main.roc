app [grants, main] { logic: "../logic/main.roc", pf: platform "../../../platform/main.roc" }

import FilesStyle
import logic.Inspector
import pf.Dashboard
import pf.Effect
import pf.Files exposing [File]
import pf.Format
import pf.Grants
import pf.Print
import pf.Program
import pf.Signals as Engine exposing [Elem, HandlerOf, Signal]
import pf.SignalsUi as Ui
import pf.SingleInstance

main : Program.Program(_)
main = Engine.program_store(
	{ launch_files: AcceptLaunchFiles },
	|boot| store_with_boot(boot).sending([
		cells.preview_focus.sent_by(
			Engine.on_post(
				|_| [Effect.command(Focus("comparison-divider"))],
				Engine.react(|_, _| []),
			),
		),
	]),
	|_boot| view(),
)

grants = Grants.use([
	Grants.direct3d,
	Grants.files,
	Grants.clipboard,
	Grants.single_instance({ app_id: "Roc.Files" }),
	Grants.print,
])

## The picked files, keyed by the order they were picked in.
Queue : Engine.Table(U64, File)

Queued : { key : Str, file : File }

Selection : [None, Selected(File)]

PreviewBytes : [NoPreview, Loaded(List(U8))]

Photo : [Waiting, PreviewReady(Ui.Raster), PreviewRefused(Str)]

inspection_target : Str
inspection_target = "file-preview-target"

PickNotice : { text : Str, severity : Ui.InfoBarSeverity }

no_notice : PickNotice
no_notice = { text: "", severity: Informational }

WindowEntry := { key : Str, file : Selection }.{
	# A session keeps the same file for the lifetime of its key.
	is_eq : WindowEntry, WindowEntry -> Bool
	is_eq = |first, second| first.key == second.key
}

main_window = WindowEntry.{ key: "main", file: None }

FolderRequest := { sequence : U64, selected : [NoFolder, ReadFolder(Files.Folder)] }.{
	is_eq : FolderRequest, FolderRequest -> Bool
	is_eq = |first, second| first.sequence == second.sequence
}

no_folder = FolderRequest.{ sequence: 0, selected: NoFolder }

store_with_boot = |boot| {
	files = boot.launch_files
	refused = boot.launch_files_refused
	initial_queue = Engine.Table.from_list(files.map_with_index(|file, index| { key: 1.U64 + index, row: file })) ?? Engine.Table.empty({})
	initial_next_key = 1.U64 + files.len()
	(initial_selected, initial_display, initial_expanded, initial_notice) = match files.first() {
		Ok(first) => {
			notice = if (refused > 0) { text: "${refused.to_str()} launch files could not be opened.", severity: Warning } else no_notice
			(
				Selected("1"),
				Inspector.update(Inspector.idle, Choose(first.name(), first.size())),
				Set.empty().insert(group_key(file_type(first))),
				notice,
			)
		}
		Err(_) => {
			notice = if (refused > 0) { text: "${refused.to_str()} launch files could not be opened.", severity: Warning } else no_notice
			display = if (refused > 0) Inspector.update(Inspector.idle, Refused) else Inspector.idle
			(NoSelection, display, Set.empty(), notice)
		}
	}
	Engine.store(
		FilesDemo,
		{
			queue: Engine.table(initial_queue),
			next_key: Engine.cell(initial_next_key),
			selected: Engine.cell(initial_selected),
			display: Engine.cell(initial_display),
			copy_status: Engine.cell(""),
			preview_bytes: Engine.cell(NoPreview),
			photo: Engine.cell(Waiting),
			photo_mode: Engine.cell("original"),
			contrast: Engine.cell(50.I32),
			divider: Engine.cell(50.I32),
			preview_focus: Engine.outbox_cell({}),
			format: Engine.cell("text"),
			detail: Engine.cell("preview"),
			grouped: Engine.cell(Bool.False),
			tree_columns: Engine.cell(Bool.False),
			group_selection: Engine.cell(NoSelection),
			expanded: Engine.cell(initial_expanded),
			folder: Engine.cell(no_folder),
			reading_folder: Engine.cell(Bool.False),
			pick_status: Engine.cell(initial_notice),
			print_seq: Engine.cell(0.U64),
			windows: Engine.cell([main_window]),
			next_window: Engine.cell(1.U64),
		}.Engine.Cells,
	)
}

store = Engine.store(
	FilesDemo,
	{
		queue: Engine.table(Engine.Table.empty({})),
		next_key: Engine.cell(1.U64),
		selected: Engine.cell(NoSelection),
		display: Engine.cell(Inspector.idle),
		copy_status: Engine.cell(""),
		preview_bytes: Engine.cell(NoPreview),
		photo: Engine.cell(Waiting),
		photo_mode: Engine.cell("original"),
		contrast: Engine.cell(50.I32),
		divider: Engine.cell(50.I32),
		preview_focus: Engine.outbox_cell({}),
		format: Engine.cell("text"),
		detail: Engine.cell("preview"),
		grouped: Engine.cell(Bool.False),
		tree_columns: Engine.cell(Bool.False),
		group_selection: Engine.cell(NoSelection),
		expanded: Engine.cell(Set.empty()),
		folder: Engine.cell(no_folder),
		reading_folder: Engine.cell(Bool.False),
		pick_status: Engine.cell(no_notice),
		print_seq: Engine.cell(0.U64),
		windows: Engine.cell([main_window]),
		next_window: Engine.cell(1.U64),
	}.Engine.Cells,
)

cells = store.cells()

design = FilesStyle.{}

view : () -> Elem(Engine.StoreRoot(_))
view = || Ui.windows(
	Engine.each(
		cells.windows.signal().map(|items| Engine.Rows.distinct(items, |entry| entry.key)),
		|row| {
			entry = row.item()
			queue = cells.queue.signal()
			grouped = cells.grouped.signal()
			tree_columns = cells.tree_columns.signal()
			detail = cells.detail.signal()
			status_main = { window: entry, queue }.Signal.map(
				|{ window, queue: entries }| match window.file {
					None =>
						if entries.len() == 0 {
							"Ready — drop files or choose from disk"
						} else {
							"${queue_count_label(entries)} in queue (${Format.bytes(queue_total_bytes(entries), {})})"
						}
					Selected(file) => "Comparing ${file.name()}"
				},
			)
			status_view = { window: entry, grouped, tree_columns }.Signal.map(
				|{ window, grouped: is_grouped, tree_columns: cols }| match window.file {
					None =>
						if is_grouped and cols {
							"TreeGrid (4 cols)"
						} else if is_grouped {
							"Grouped view"
						} else {
							"Flat queue"
						}
					Selected(file) => Format.bytes(file.size(), {})
				},
			)
			status_tab = { window: entry, detail }.Signal.map(
				|{ window, detail: tab_key }| match window.file {
					None => if (tab_key == "fingerprint") "Fingerprint" else "Preview"
					Selected(_) => "Comparison"
				},
			)
			Ui.window(
				{
					appearance: Engine.const(design.appearance),
					startup: { position: Centered, size: Size({ width: 860, height: 640 }) },
					min_size: Engine.const(Constrained({ width: Dip(320), height: Dip(420) })),
					title: entry.map(
						|window| match window.file {
							None => Title("Files")
							Selected(file) => Title("Compare ${file.name()}")
						},
					),
					status_bar: StatusBar(
						Dashboard.status_bar({
							text: status_main,
							trailing: [
								{ text: status_view, width: 124 },
								{ text: status_tab, width: 100 },
							],
						}),
					),
					close: Handle(Engine.handle_by(row.key(), |key, _| close_window(key))),
				},
				Engine.when(row.key().map(|key| key == "main"), || main_inspector(), || comparison(entry)),
			)
		},
	),
)

close_window : Str -> List(Engine.Write(_))
close_window = |key| {
	remove = cells.windows.update(|windows| windows.keep_if(|window| window.key != key))
	if key == "main" {
		[remove].concat(reset(Clear))
	} else {
		[remove]
	}
}

main_inspector = || {
	queue = cells.queue.signal()
	selected = cells.selected.signal()
	format = cells.format.signal()
	detail = cells.detail.signal()
	pick_status = cells.pick_status.signal()
	reading_folder = cells.reading_folder.signal()
	on_files = Engine.handle_by(cells.next_key.signal(), receive)
	selection = { queue, selected }.Signal.map(|{ queue: entries, selected: key }| active(entries, key))
	can_print = {
		selection,
		detail,
		mode: cells.photo_mode.signal(),
		photo_ready: cells.photo.signal().map(
			|photo| match photo {
				PreviewReady(_) => Bool.True
				_ => Bool.False
			},
		),
	}.Signal.map(
		|current| match current.selection {
			None => Bool.False
			Selected(_) if current.detail == "preview" and is_photo(current.selection) =>
				current.mode == "calibration" or current.photo_ready
			Selected(_) => Bool.True
		},
	)
	comparison_input = { selection, windows: cells.windows.signal(), serial: cells.next_window.signal() }.Signal.map(|value| value)
	can_open_window = comparison_input.map(
		|current| match current.selection {
			Selected(_) => current.windows.len() == 1
			None => Bool.False
		},
	)
	open_window_writes = |current, _| match current.selection {
		Selected(file) if current.windows.len() == 1 => [
			cells.windows.update(|windows| windows.append(WindowEntry.{ key: current.serial.to_str(), file: Selected(file) })),
			cells.next_window.set(current.serial + 1),
		]
		_ => []
	}
	group_selection = cells.group_selection.signal()
	tree_selected = { selected, group_selection }.Signal.map(
		|value|
			match value.group_selection {
				Selected(_) => value.group_selection
				NoSelection => value.selected
			},
	)
	group_summary = { queue, group_selection }.Signal.map(
		|value|
			match value.group_selection {
				Selected(group) => group_title(value.queue, group.drop_prefix("type:"))
				NoSelection => ""
			},
	)
	breadcrumb_items = { selection, grouped: cells.grouped.signal(), group_selection }.Signal.map(
		|{ selection: current, grouped, group_selection: grp }| {
			base = [Dashboard.BreadcrumbItem.{ key: "root", label: "Files" }]
			match (grouped, grp, current) {
				(Bool.True, Selected(g), _) => {
					ext = g.drop_prefix("type:")
					label = if (ext.is_empty()) "No extension" else ".${ext}"
					base.append(Dashboard.BreadcrumbItem.{ key: g, label })
				}
				(Bool.True, NoSelection, Selected(file)) => {
					ext = file_type(file)
					label = if (ext.is_empty()) "No extension" else ".${ext}"
					base.append(Dashboard.BreadcrumbItem.{ key: group_key(ext), label }).append(Dashboard.BreadcrumbItem.{ key: "file", label: file.name() })
				}
				(_, _, Selected(file)) => base.append(Dashboard.BreadcrumbItem.{ key: "file", label: file.name() })
				_ => base
			}
		},
	)
	tree_grid_nodes_sig = { queue, expanded: cells.expanded.signal(), selected }.Signal.map(
		|{ queue: entries, expanded, selected: sel }| group_tree_grid_nodes(entries, expanded, sel),
	)
	queue_size_caption = queue.map(|entries| if (entries.len() == 0) "" else "Queue size: ${Format.bytes(queue_total_bytes(entries), {})}")
	display = cells.display.signal()
	checksum = display.map(|state| if (state.digest.starts_with("SHA-256: ")) state.digest.drop_prefix("SHA-256: ") else "")
	preview = { display, bytes: cells.preview_bytes.signal(), format }.Signal.map(
		|{ display: state, bytes, format: mode }| match (mode, bytes) {
			("hex", Loaded(raw)) => Inspector.hex(raw)
			_ => state.preview
		},
	)
	queue_menu_items : List(Ui.MenuItem(_))
	queue_menu_items = [
		MenuAction({
			key: "open-window",
			label: Engine.const("Open in New Window"),
			enabled: can_open_window,
			on_select: Engine.handle_by(comparison_input, open_window_writes),
		}),
		MenuAction({
			key: "toggle-group",
			label: Engine.const("Group by file type"),
			checked: cells.grouped.signal(),
			on_select: Engine.handle_by(
				{ grouped: cells.grouped.signal(), selection }.Signal.map(|value| value),
				|current, _| toggle_grouped(current.selection, !current.grouped),
			),
		}),
		MenuSeparator,
		MenuAction({
			key: "clear-queue",
			label: Engine.const("Clear Queue"),
			enabled: queue.map(|entries| entries.len() > 0),
			on_select: Engine.handle(|_| reset(Clear)),
		}),
	]
	queue_body = Ui.vstack(
		{ spacing: 8, align: Stretch },
		[
			Ui.hstack(
				design.queue_header,
				[
					Ui.text_with("Queue", design.queue_title),
					Ui.hstack(
						design.progress_row,
						[
							Engine.when(
								reading_folder,
								|| Ui.progress_ring(Engine.const(Indeterminate), { label: Engine.const("Reading folder"), size: 16 }),
								|| Ui.vstack({}, []),
							),
							Ui.badge(
								queue.map(queue_count_label),
								{ tone: queue.map(|entries| if (entries.len() == 0) Secondary else Accent) },
							),
						],
					),
				],
			),
			Engine.when(
				queue_size_caption.map(|caption| !caption.is_empty()),
				|| Ui.text_with(queue_size_caption, design.caption),
				|| Ui.empty(),
			),
			Ui.checkbox(
				"Group by file type",
				{ checked: cells.grouped.signal(), on_change: Engine.handle_by(selection, toggle_grouped) },
			),
			Engine.when(
				cells.grouped.signal(),
				|| Ui.checkbox(
					"TreeGrid columns",
					{
						checked: cells.tree_columns.signal(),
						on_change: Engine.handle(|enabled| [cells.tree_columns.set(enabled)]),
					},
				),
				|| Ui.empty(),
			),
			Engine.when(
				cells.grouped.signal(),
				|| Ui.vstack(
					{ spacing: 6, align: Stretch },
					[
						Engine.when(
							cells.tree_columns.signal(),
							|| Engine.element(
								"prim-box",
								[Engine.test_id("picked-files-tree-grid"), Engine.attr("layout-dir", "column"), Engine.attr("layout-w", "100%")],
								[
									Ui.tree_grid(
										{
											label: Engine.const("Picked files"),
											columns: [
												{ key: "name", heading: "Name", width: Fixed(120) },
												{ key: "type", heading: "Type", width: Fixed(76) },
												{ key: "size", heading: "Size", width: Fixed(88), align: End, numerals: Tabular },
												{ key: "status", heading: "Status", width: Fixed(92) },
											],
											selected: tree_selected,
											on_select: Engine.handle_by(queue, select_tree),
											on_expand: Engine.handle(expand_group),
											visible_rows: 5,
										},
										tree_grid_nodes_sig,
									),
								],
							),
							|| Ui.tree_view(
								{
									label: "Picked files",
									selected: tree_selected,
									on_select: Engine.handle_by(queue, select_tree),
									on_expand: Engine.handle(expand_group),
									visible_rows: 5,
								},
								Ui.tree_nodes(queue.map(group_nodes), cells.expanded.signal()),
							),
						),
						Engine.when(group_summary.map(|title| !title.is_empty()), || Ui.text(group_summary), || Ui.vstack({}, [])),
					],
				),
				|| Ui.list_box(
					{
						label: "Picked files",
						selected,
						on_select: Engine.handle_by(queue, select),
						visible_rows: 4,
					},
					Ui.rows_by(
						cells.queue,
						|key, _| key,
						|key, file| Ui.option(file.signal().map(|picked| picked.name()), { key: key.map(U64.to_str) }),
					),
				),
			),
		],
	)
	queue_pane = Ui.file_drop_target(
		{ label: "Drop files here", on_files },
		Ui.context_menu(queue_menu_items, queue_body),
	)
	details = Engine.element(
		"prim-box",
		[Print.target(inspection_target), Engine.attr("layout-dir", "column"), Engine.attr("layout-w", "100%")],
		[
			Ui.vstack(
				design.details,
				[
					Engine.when(
						display.map(|state| state.name.is_empty()),
						|| Engine.when(
							display.map(|state| state.status == "Could not open the selected file."),
							|| Ui.info_bar({
								severity: Engine.const(Critical),
								title: display.map(|state| state.status),
							}),
							|| Ui.text_with(display.map(|state| state.status), design.idle_status),
						),
						|| file_heading(display.map(|state| state.name), display.map(|state| state.size)),
					),
					inspection_tabs(
						detail,
						Engine.handle(|key| [cells.detail.set(key)]),
						|| Engine.when(
							selection.map(is_photo),
							|| photo_preview(),
							|| Ui.vstack(
								{ spacing: 8, align: Stretch },
								[
									Ui.radio_group(
										{
											label: "Preview format",
											selected: format,
											on_select: Engine.handle(|format_key| [cells.format.set(format_key)]),
										},
										[
											Ui.radio("text", "Text", {}),
											# Hex shows the bytes read for the preview, so it waits for them.
											Ui.radio("hex", "Hex", { enabled: cells.preview_bytes.signal().map(|bytes| bytes != NoPreview) }),
										],
									),
									Ui.text_area(preview, { label: "Contents" }),
								],
							),
						),
						|| Ui.vstack(
							{ spacing: 8 },
							[
								Ui.text_with(display.map(|state| state.digest), design.digest),
								Ui.copy_button(
									"Copy SHA-256",
									{
										enabled: checksum.map(|text| !text.is_empty()),
										text: checksum,
										icon: Engine.const(IconGlyph(Copy)),
										tooltip: Engine.const("Copy the SHA-256 digest to the clipboard"),
										on_result: Engine.handle(|answer| [cells.copy_status.set(if (answer == Copied) "SHA-256 copied." else "Could not copy SHA-256.")]),
									},
								),
								Ui.status_text(cells.copy_status.signal(), {}),
							],
						),
					),
				],
			),
		],
	)
	Ui.vstack(
		design.page,
		[
			Ui.hstack(
				design.header,
				[
					Ui.asset_image(Engine.const(Ui.asset("app-art")), { description: Described({ label: "A document in a folder" }), width: 32, height: 32, fit: Contain }),
					Ui.text_with("Files", design.title),
				],
			),
			Dashboard.breadcrumb_bar({
				items: breadcrumb_items,
				on_navigate: Engine.handle(
					|crumb|
						if crumb == "root" {
							[cells.group_selection.set(NoSelection)]
						} else if crumb.starts_with("type:") {
							[cells.grouped.set(Bool.True), cells.group_selection.set(Selected(crumb)), cells.expanded.update(|e| e.insert(crumb))]
						} else {
							[]
						},
				),
				label: Engine.const("File location"),
			}),
			Ui.wrap(
				design.commands,
				[
					Ui.file_button(
						"Choose Files…",
						{
							selection: MultipleFiles,
							on_files,
							emphasis: Accent,
							icon: Engine.const(IconGlyph(File)),
							tooltip: Engine.const("Choose one or more files to inspect"),
						},
					),
					Ui.folder_button(
						"Choose Folder…",
						{
							on_folder: Engine.handle(receive_folder),
							icon: Engine.const(IconGlyph(Folder)),
							tooltip: Engine.const("Open immediate files from a folder"),
						},
					),
					Ui.button(
						"Clear",
						{
							on_press: Engine.handle(|_| reset(Clear)),
							emphasis: Subtle,
							icon: Engine.const(IconGlyph(Delete)),
							tooltip: Engine.const("Clear the file queue and current preview"),
						},
					),
					Ui.button(
						"Open in New Window",
						{
							enabled: can_open_window,
							on_press: Engine.handle_by(comparison_input, open_window_writes),
							icon: Engine.const(IconGlyph(Eye)),
							tooltip: Engine.const("Compare the selected file in a separate window"),
						},
					),
					Ui.button(
						"Print…",
						{
							enabled: can_print,
							on_press: Engine.handle(|_| [cells.print_seq.update(|n| n + 1)]),
							icon: Engine.const(IconGlyph(Codepoint(0xE749))),
							tooltip: Engine.const("Print the active file inspection panel"),
						},
					),
				],
			),
			Engine.when(
				pick_status.map(|notice| !notice.text.is_empty()),
				|| Ui.info_bar({
					severity: pick_status.map(|notice| notice.severity),
					title: pick_status.map(|notice| notice.text),
					dismiss: Dismissible(Engine.handle(|_| [cells.pick_status.set(no_notice)])),
				}),
				|| Ui.vstack({}, []),
			),
			Ui.flex(
				1,
				Ui.split_pane(
					{
						orientation: Horizontal,
						initial_primary: 224,
						min_primary: 112,
						min_secondary: 152,
						height: Fill,
					},
					Ui.panel(design.queue_panel, queue_pane),
					Ui.panel(design.details_panel, Ui.scroll_view({ axis: Vertical, height: Fill, width: Fill }, details)),
				),
			),
			Engine.watch(
				Engine.const({}),
				|_| [SingleInstance.activations({})],
				Engine.react_by(
					{ queue, next_key: cells.next_key.signal() }.Signal.map(|s| s),
					|state, _, result| match result {
						Ok({ files, refused, .. }) => append_forwarded_files(state.queue, state.next_key, files, refused)
						Err(_) => []
					},
				),
			),
			Engine.watch_latest(
				cells.print_seq.signal(),
				|seq|
					if seq == 0 {
						[]
					} else {
						[
							Print.scene({
								target_ref: inspection_target,
								doc_name: "File Inspection",
								quality: Draft,
							}),
						]
					},
				Engine.react(
					|_, result| match result {
						Ok({ pages_printed, copies }) => {
							page_word = if (pages_printed == 1) "page" else "pages"
							copy_word = if (copies == 1) "copy" else "copies"
							[cells.pick_status.set({ text: "Printed ${pages_printed.to_str()} ${page_word} (${copies.to_str()} ${copy_word}).", severity: Positive })]
						}
						Err(Cancelled) => [cells.pick_status.set({ text: "Printing cancelled.", severity: Informational })]
						Err(problem) => [cells.pick_status.set({ text: "Printing failed: ${Str.inspect(problem)}", severity: Critical })]
					},
				),
			),
			Engine.watch_latest(
				cells.folder.signal(),
				|request| match request.selected {
					NoFolder => []
					ReadFolder(folder) => [folder.files({})]
				},
				Engine.react_by(cells.next_key.signal(), folder_listed),
			),
			Engine.watch_latest(
				selection,
				preview_requests,
				Engine.react(
					|_, result| [
						cells.preview_bytes.set(
							match result {
								Ok(bytes) => Loaded(bytes)
								Err(_) => NoPreview
							},
						),
						change(Preview(read_outcome(result))),
					],
				),
			),
			Engine.watch_latest(
				selection,
				photo_requests,
				Engine.react(|_, answer| [cells.photo.set(photo_result(answer))]),
			),
			Engine.watch_latest(
				selection,
				digest_requests,
				Engine.react(|_, result| [change(Digest(read_outcome(result)))]),
			),
		],
	)
}

comparison = |entry| Engine.state(
	{ detail: "preview", display: Inspector.idle, photo: Waiting },
	|local| {
		window = entry.lift()
		current = local.signal()
		detail = current.map(|state| state.detail)
		Ui.vstack(
			design.comparison,
			[
				file_heading(
					window.map(
						|value| match value.file {
							None => ""
							Selected(file) => file.name()
						},
					),
					window.map(
						|value| match value.file {
							None => ""
							Selected(file) => "${file.size().to_str()} bytes"
						},
					),
				),
				Ui.panel(
					design.details_panel,
					inspection_tabs(
						detail,
						local.set_value(|state, key| { ..state, detail: key }),
						|| Engine.when(
							window.map(|value| is_photo(value.file)),
							|| original_photo(current.map(|state| state.photo)),
							|| Ui.text_area(current.map(|state| state.display.preview), { label: "Contents" }),
						),
						|| Ui.text_with(current.map(|state| state.display.digest), design.digest),
					),
				),
				Engine.watch_latest(
					window,
					|value| preview_requests(value.file),
					local.on_result(
						|state, _, result| {
							..state,
							display: Inspector.update(state.display, Preview(read_outcome(result))),
						},
					),
				),
				Engine.watch_latest(
					window,
					|value| digest_requests(value.file),
					local.on_result(
						|state, _, result| {
							..state,
							display: Inspector.update(state.display, Digest(read_outcome(result))),
						},
					),
				),
				Engine.watch_latest(
					window,
					|value| photo_requests(value.file),
					local.on_result(
						|state, _, result| {
							..state,
							photo: photo_result(result),
						},
					),
				),
			],
		)
	},
)

file_heading : Signal(ctx, Str), Signal(ctx, Str) -> Elem(ctx)
file_heading = |name, size| {
	ext_badge = name.map(extension_badge)
	Ui.panel(
		design.file_panel,
		Ui.vstack(
			design.file_lines,
			[
				Ui.text_with(name, design.file_name),
				Ui.hstack(
					design.file_header,
					[
						Ui.text_with(size, design.file_size),
						Engine.when(
							ext_badge.map(|label| !label.is_empty()),
							|| Ui.badge(ext_badge, { tone: Engine.const(Primary) }),
							|| Ui.vstack({}, []),
						),
					],
				),
			],
		),
	)
}

extension_badge : Str -> Str
extension_badge = |name| {
	ext = Inspector.extension(name)
	if ext.is_empty() {
		""
	} else {
		Str.from_utf8_lossy(ext.to_utf8().map(|byte| if (byte >= 'a' and byte <= 'z') byte - 32 else byte))
	}
}

queue_count_label : Queue -> Str
queue_count_label = |queue| {
	count = queue.len()
	if (count == 1) "1 file" else "${count.to_str()} files"
}

queue_total_bytes : Queue -> U64
queue_total_bytes = |queue| queue.fold(0.U64, |acc, _, file| acc + file.size())

is_photo : Selection -> Bool
is_photo = |selection| match selection {
	None => Bool.False
	Selected(file) => ["png", "jpeg", "jpg", "bmp"].contains(Inspector.extension(file.name()))
}

photo_requests : Selection -> List(Effect.Ask(Ui.Raster, Ui.RasterError))
photo_requests = |selection| match selection {
	Selected(file) if is_photo(selection) => [Ui.decode_image(file)]
	_ => []
}

photo_result : Try(Ui.Raster, Ui.RasterError) -> Photo
photo_result = |answer| match answer {
	Ok(raster) => PreviewReady(raster)
	Err(problem) => PreviewRefused("Could not preview image: ${Str.inspect(problem)}")
}

preview_stage : Elem(ctx) -> Elem(ctx)
preview_stage = |child| Ui.panel(
	design.preview_frame,
	Ui.hstack({ justify: Center, align: Center }, [child]),
)

photo_preview : () -> Elem(ctx) where [ctx.store : () -> Engine.Reach(ctx, _)]
photo_preview = || {
	photo = cells.photo.signal()
	mode = cells.photo_mode.signal()
	Ui.vstack(
		{ spacing: 6, align: Stretch },
		[
			Ui.combo_box(
				{
					label: "Image view",
					selected: mode.map(|key| Selected(key)),
					on_select: Engine.handle(
						|choice| match choice {
							Selected(key) => [cells.photo_mode.set(key)]
							NoSelection => []
						},
					),
				},
				Ui.options([
					{ key: "original", label: "Original" },
					{ key: "contrast", label: "Adjust contrast" },
					{ key: "compare", label: "Compare to calibration" },
					{ key: "calibration", label: "Calibration reference" },
				]),
			),
			Engine.switch(
				mode,
				["original", "contrast", "compare", "calibration"],
				|key| match key {
					"contrast" => contrast_photo(photo)
					"compare" => compare_photo(photo)
					"calibration" => preview_stage(
						Ui.image(
							Engine.const(calibration.map_ok(|raster| RasterImage(raster)) ?? NoImage),
							{ description: Described({ label: "Calibration reference" }), width: 300, height: 150, fit: Contain },
						),
					)
					_ => original_photo(photo)
				},
			),
		],
	)
}

photo_status_row : Signal(ctx, Photo) -> Elem(ctx)
photo_status_row = |photo| Ui.hstack(
	design.progress_row,
	[
		Engine.when(
			photo.map(|current| current == Waiting),
			|| Ui.progress_ring(Engine.const(Indeterminate), { label: Engine.const("Decoding image"), size: 16 }),
			|| Ui.vstack({}, []),
		),
		Ui.text_with(photo.map(photo_status), design.caption),
	],
)

original_photo : Signal(ctx, Photo) -> Elem(ctx)
original_photo = |photo| Ui.vstack(
	{ spacing: 6, align: Stretch },
	[
		preview_stage(
			Ui.image(
				photo.map(
					|current| match current {
						PreviewReady(raster) => RasterImage(raster)
						_ => NoImage
					},
				),
				{ description: Described({ label: "Original image" }), width: 300, height: 150, fit: Contain },
			),
		),
		photo_status_row(photo),
	],
)

photo_status : Photo -> Str
photo_status = |current| match current {
	Waiting => "Decoding image…"
	PreviewReady(_) => "Image ready"
	PreviewRefused(message) => message
}

photo_texture : Photo -> Ui.ShaderTexture
photo_texture = |current| match current {
	PreviewReady(raster) => RasterTexture(raster)
	_ => NoTexture
}

contrast_photo : Signal(ctx, Photo) -> Elem(ctx) where [ctx.store : () -> Engine.Reach(ctx, _)]
contrast_photo = |photo| {
	value = cells.contrast.signal()
	Ui.vstack(
		{ spacing: 6, align: Stretch },
		[
			preview_stage(
				Ui.shader_view({
					description: Described({ label: "Contrast-adjusted image" }),
					shader: Ui.asset("scan-contrast"),
					width: 300,
					height: 150,
					texture: photo.map(photo_texture),
					parameters: value.map(|percent| [{ name: "contrast", value: percent.to_f32() / 50.F32 }]),
				}),
			),
			Ui.slider(value, { label: "Contrast", on_change: Engine.handle(|percent| [cells.contrast.set(percent)]) }),
			photo_status_row(photo),
		],
	)
}

compare_photo : Signal(ctx, Photo) -> Elem(ctx) where [ctx.store : () -> Engine.Reach(ctx, _)]
compare_photo = |photo| Engine.state(
	Bool.False,
	|drag| {
		photo_at_surface = photo.lift()
		divider = cells.divider.signal()
		on_press = Engine.handle(
			|pointer| {
				if pointer.button == Main {
					[cells.preview_focus.post({})].concat(divider_position(pointer))
				} else {
					[]
				}
			},
		).also(drag.set_value(|_, pointer| pointer.button == Main))
		on_move = Engine.handle_by(
			drag.signal(),
			|dragging, pointer| {
				if (dragging) divider_position(pointer) else []
			},
		)
		stop = drag.update(|_| Bool.False)
		Ui.vstack(
			{ spacing: 6, align: Stretch },
			[
				preview_stage(
					Ui.shader_view({
						description: Described({ label: "Image comparison" }),
						shader: Ui.asset("image-compare"),
						width: 300,
						height: 150,
						texture: photo_at_surface.map(photo_texture),
						second_texture: Engine.const(calibration.map_ok(|raster| RasterTexture(raster)) ?? NoTexture),
						parameters: divider.map(|percent| [{ name: "divider", value: percent.to_f32() / 100.F32 }].concat(guide_parameters)),
						input: Interactive({
							pointer: Pointer({
								zone: "calibration-comparison",
								down: Handle(on_press),
								move: Handle(on_move),
								up: Handle(stop),
								cancel: Handle(stop),
								capture: CaptureOnPress,
								move_policy: LatestMove,
							}),
						}),
					}),
				),
				Ui.slider(
					divider,
					{
						label: "Comparison divider",
						reference: "comparison-divider",
						on_change: Engine.handle(|percent| [cells.divider.set(percent)]),
					},
				),
				Ui.text_with(divider.map(|percent| "Comparison divider: ${percent.to_str()}%"), design.caption),
			],
		)
	},
)

## The comparison guide colors as normalized sRGB shader parameters.
guide_parameters : List(Ui.ShaderParameter)
guide_parameters = {
	channel = |name, value| { name, value: value.to_f32() / 255.F32 }
	{ line, edge } = design.guide
	[
		channel("line_red", line.red),
		channel("line_green", line.green),
		channel("line_blue", line.blue),
		channel("edge_red", edge.red),
		channel("edge_green", edge.green),
		channel("edge_blue", edge.blue),
	]
}

divider_position : Engine.Pointer -> List(Engine.Write(_))
divider_position = |pointer| match pointer.at {
	In({ zone: "calibration-comparison", x, .. }) =>
		[cells.divider.set((x.to_i32() + 50) // 100)]
	_ => []
}

calibration : Try(Ui.Raster, Ui.RasterError)
calibration = {
	width = 80
	height = 40
	colors = [[16, 32, 56, 255], [34, 86, 111, 255], [40, 126, 140, 255], [222, 129, 82, 255], [246, 222, 170, 255]]
	row = List.join(colors.map(|color| List.join(List.repeat(color, 16))))
	Ui.raster({ width, height, rgba: List.join(List.repeat(row, height.to_u64())) })
}

inspection_tabs : Signal(ctx, Str), HandlerOf(ctx, Str), (() -> Elem(ctx)), (() -> Elem(ctx)) -> Elem(ctx)
inspection_tabs = |detail, on_select, preview, fingerprint| Ui.tabs(
	{ label: "File details", selected: detail, on_select },
	[
		Ui.tab_with("preview", "Preview", { icon: Engine.const(IconGlyph(Eye)) }),
		Ui.tab_with("fingerprint", "Fingerprint", { icon: Engine.const(IconGlyph(Lock)) }),
	],
	Engine.switch(detail, ["preview", "fingerprint"], |key| if (key == "preview") preview() else fingerprint()),
)

preview_requests = |current| match current {
	Selected(file) if !is_photo(current) =>
		match file.slice({ start: 0, len: file.size().min(Inspector.preview_limit) }) {
			Ok(head) => [head.read_bytes({ max_bytes: Inspector.preview_limit })]
			Err(_) => []
		}
	_ => []
}

digest_requests = |current| match current {
	Selected(file) => [file.sha256()]
	None => []
}

file_type : File -> Str
file_type = |file| Inspector.extension(file.name())

group_key : Str -> Str
group_key = |extension| "type:${extension}"

group_title : Queue, Str -> Str
group_title = |queue, extension| {
	name = if (extension.is_empty()) "No extension" else ".${extension}"
	count = queue.fold(0.U64, |total, _, file| if (file_type(file) == extension) total + 1 else total)
	"${name} (${count.to_str()})"
}

group_bytes : Queue, Str -> U64
group_bytes = |queue, extension|
	queue.fold(0.U64, |total, _, file| if (file_type(file) == extension) total + file.size() else total)

## The picked files in the order they were picked.
in_order : Queue -> List(Queued)
in_order = |queue|
	queue
		.to_list()
		.sort_with(|left, right| if (left.key < right.key) Before else if (left.key > right.key) After else Same)
		.map(|entry| { key: entry.key.to_str(), file: entry.row })

group_nodes : Queue -> List(Ui.TreeNode)
group_nodes = |queue| {
	entries = in_order(queue)
	extensions = entries.fold(
		[],
		|types, item| {
			extension = file_type(item.file)
			if (types.contains(extension)) types else types.append(extension)
		},
	)
	roots = extensions.map(|extension| Ui.TreeNode.{ key: group_key(extension), label: group_title(queue, extension), parent: Root, icon: IconGlyph(Folder) })
	leaves = entries.map(|item| Ui.TreeNode.{ key: item.key, label: item.file.name(), parent: ChildOf(group_key(file_type(item.file))), icon: IconGlyph(File) })
	roots.concat(leaves)
}

group_tree_grid_nodes : Queue, Set(Str), Ui.Selection -> List(Ui.TreeGridNode)
group_tree_grid_nodes = |queue, expanded, selected| {
	entries = in_order(queue)
	extensions = entries.fold(
		[],
		|types, item| {
			extension = file_type(item.file)
			if (types.contains(extension)) types else types.append(extension)
		},
	)
	roots = extensions.map(
		|extension| {
			gkey = group_key(extension)
			type_label = if (extension.is_empty()) "None" else ".${extension}"
			{
				key: gkey,
				parent: Root,
				expanded: expanded.contains(gkey),
				icon: "glyph:\u(E8B7)",
				cells: [
					Ui.list_cell(group_title(queue, extension), {}),
					Ui.list_cell(type_label, { tone: Secondary }),
					Ui.list_cell(Format.bytes(group_bytes(queue, extension), {}), { tone: Secondary }),
					Ui.list_cell("Group", { tone: Accent, presentation: Pill }),
				],
			}
		},
	)
	leaves = entries.map(
		|item| {
			ext = file_type(item.file)
			type_label = if (ext.is_empty()) "File" else ".${ext}"
			is_active = match selected {
				Selected(k) => k == item.key
				NoSelection => Bool.False
			}
			{
				key: item.key,
				parent: ChildOf(group_key(ext)),
				expanded: Bool.False,
				icon: "glyph:\u(E8A5)",
				cells: [
					Ui.list_cell(item.file.name(), {}),
					Ui.list_cell(type_label, { tone: Secondary }),
					Ui.list_cell(Format.bytes(item.file.size(), {}), {}),
					Ui.list_cell(
						if (is_active) "Active" else "Queued",
						{
							tone: if (is_active) Positive else Secondary,
							presentation: Pill,
						},
					),
				],
			}
		},
	)
	roots.concat(leaves)
}

toggle_grouped : Selection, Bool -> List(Engine.Write(_))
toggle_grouped = |selection, grouped| {
	writes = [cells.grouped.set(grouped), cells.group_selection.set(NoSelection)]
	match (grouped, selection) {
		(Bool.True, Selected(file)) => writes.append(open_group(file))
		_ => writes
	}
}

open_group : File -> Engine.Write(_)
open_group = |file| {
	key = group_key(file_type(file))
	cells.expanded.update(|expanded| expanded.insert(key))
}

expand_group : Ui.TreeExpansion -> List(Engine.Write(_))
expand_group = |{ key, expansion }| [
	cells.expanded.update(
		|expanded| match expansion {
			Expanded => expanded.insert(key)
			Collapsed => expanded.remove(key)
		},
	),
]

select_tree : Queue, Ui.Selection -> List(Engine.Write(_))
select_tree = |queue, wanted|
	match wanted {
		Selected(key) if key.starts_with("type:") => [cells.group_selection.set(wanted)]
		_ => [cells.group_selection.set(NoSelection)].concat(select(queue, wanted))
	}

active : Queue, Ui.Selection -> Selection
active = |queue, selection|
	match selection {
		NoSelection => None
		Selected(key) =>
			match U64.from_str(key) {
				Ok(serial) => queue.get(serial).map_ok(|file| Selected(file)) ?? None
				Err(_) => None
			}
	}

select : Queue, Ui.Selection -> List(Engine.Write(_))
select = |queue, selection| {
	action = match active(queue, selection) {
		Selected(file) => Choose(file.name(), file.size())
		None => Clear
	}
	[cells.selected.set(selection), cells.preview_bytes.set(NoPreview), cells.photo.set(Waiting), cells.copy_status.set(""), change(action)]
}

receive : U64, Files.Received -> List(Engine.Write(_))
receive = |base, { files, refused }| {
	if files.is_empty() and refused == 0 {
		[]
	} else {
		notice = if (refused > 0 and !files.is_empty()) { text: "${refused.to_str()} selected files could not be opened.", severity: Warning } else no_notice
		action = if (refused > 0) Refused else Clear
		[clear_folder, cells.reading_folder.set(Bool.False), cells.pick_status.set(notice)].concat(set_queue(base, files, action))
	}
}

append_forwarded_files : Queue, U64, List(File), U64 -> List(Engine.Write(_))
append_forwarded_files = |existing, base, files, refused| {
	if files.is_empty() and refused == 0 {
		return []
	}
	notice = if refused > 0 {
		{ text: "${refused.to_str()} forwarded files could not be opened.", severity: Warning }
	} else {
		{ text: "Opened ${files.len().to_str()} forwarded file(s).", severity: Informational }
	}
	match files.first() {
		Ok(first) => {
			var $next_queue = existing
			var $idx = 0.U64
			for file in files {
				$next_queue = $next_queue.put(base + $idx, file)
				$idx = $idx + 1
			}
			next_queue = $next_queue
			[
				cells.queue.set(next_queue),
				cells.next_key.set(base + files.len()),
				cells.group_selection.set(NoSelection),
				cells.expanded.update(|expanded| expanded.insert(group_key(file_type(first)))),
				cells.pick_status.set(notice),
			].concat(select(next_queue, Selected(base.to_str())))
		}
		Err(_) => [cells.pick_status.set(notice)]
	}
}

receive_folder : Files.FolderSelection -> List(Engine.Write(_))
receive_folder = |choice| match choice {
	FolderChosen(folder) => [
		cells.folder.update(|previous| FolderRequest.{ sequence: previous.sequence + 1, selected: ReadFolder(folder) }),
		cells.reading_folder.set(Bool.True),
		cells.pick_status.set({ text: "Reading ${folder.name()}…", severity: Informational }),
	]
	FolderRefused(_) => [
		clear_folder,
		cells.reading_folder.set(Bool.False),
		cells.pick_status.set({ text: "Could not open the selected folder.", severity: Critical }),
	]
}

folder_listed : U64, FolderRequest, Try(Files.FolderListing, Files.FolderListError) -> List(Engine.Write(_))
folder_listed = |base, request, answer| match (request.selected, answer) {
	(ReadFolder(folder), Ok({ files, completeness })) => {
		name = folder.name()
		notice = match completeness {
			Complete if files.is_empty() => { text: "${name} contains no files.", severity: Informational }
			Complete => { text: "Opened ${files.len().to_str()} files from ${name}.", severity: Informational }
			Partial(_) => { text: "Opened ${files.len().to_str()} files from ${name}. Some entries were omitted.", severity: Warning }
		}
		[cells.reading_folder.set(Bool.False), cells.pick_status.set(notice)].concat(set_queue(base, files, Clear))
	}
	(ReadFolder(_), Err(NotGranted)) => [cells.reading_folder.set(Bool.False), cells.pick_status.set({ text: "Folder reading requires Grants.files.", severity: Critical })]
	(ReadFolder(_), Err(Unavailable)) => [cells.reading_folder.set(Bool.False), cells.pick_status.set({ text: "Could not read the selected folder.", severity: Critical })]
	(ReadFolder(_), Err(TimedOut)) => [cells.reading_folder.set(Bool.False), cells.pick_status.set({ text: "Reading the selected folder took too long.", severity: Critical })]
	(ReadFolder(_), Err(Refused)) => [cells.reading_folder.set(Bool.False), cells.pick_status.set({ text: "The folder could not be read right now. Try again.", severity: Critical })]
	(NoFolder, _) => []
}

set_queue : U64, List(File), Inspector.Action -> List(Engine.Write(_))
set_queue = |base, files, empty_action| {
	queue = Engine.Table.from_list(files.map_with_index(|file, index| { key: base + index, row: file })) ?? Engine.Table.empty({})
	match files.first() {
		Ok(first) => [
			cells.queue.set(queue),
			cells.next_key.set(base + files.len()),
			cells.group_selection.set(NoSelection),
			cells.expanded.set(Set.empty().insert(group_key(file_type(first)))),
		].concat(select(queue, Selected(base.to_str())))
		Err(_) => empty_queue(empty_action)
	}
}

read_outcome : Try(List(U8), _) -> Inspector.ReadOutcome
read_outcome = |result| match result {
	Ok(bytes) => Bytes(bytes)
	Err(err) => Failed(Str.inspect(err))
}

change : Inspector.Action -> Engine.Write(_)
change = |action| cells.display.update(|display| Inspector.update(display, action))

reset : Inspector.Action -> List(Engine.Write(_))
reset = |action| [clear_folder, cells.reading_folder.set(Bool.False), cells.pick_status.set(no_notice)].concat(empty_queue(action))

clear_folder : Engine.Write(_)
clear_folder = cells.folder.update(|previous| FolderRequest.{ sequence: previous.sequence + 1, selected: NoFolder })

empty_queue : Inspector.Action -> List(Engine.Write(_))
empty_queue = |action| [
	cells.queue.set(Engine.Table.empty({})),
	cells.selected.set(NoSelection),
	cells.group_selection.set(NoSelection),
	cells.expanded.set(Set.empty()),
	cells.preview_bytes.set(NoPreview),
	cells.photo.set(Waiting),
	cells.copy_status.set(""),
	change(action),
]

expect extension_badge("inspection.png") == "PNG" and extension_badge(".profile") == ""
expect Format.bytes(72, {}) == "72 B"
expect Program.mounts(main) > 0
