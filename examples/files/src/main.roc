app [main, native] { logic: "../logic/main.roc", pf: platform "../../../platform/main.roc" }

import FilesStyle
import logic.Inspector
import pf.Engine exposing [Elem, File, HandlerOf, Signal]
import pf.Win

main : Engine.Program(_)
main = Engine.program_store({}, |_boot| store, |_boot| view())

native = Win.Features.use([Win.Features.direct3d, Win.Features.files, Win.Features.clipboard])

## The picked files, keyed by the order they were picked in.
Queue : Engine.Table(U64, File)

Queued : { key : Str, file : File }

Selection : [None, Selected(File)]

PreviewBytes : [NoPreview, Loaded(List(U8))]

Photo : [Waiting, PreviewReady(Win.Ui.Raster), PreviewRefused(Str)]

WindowEntry := { key : Str, file : Selection }.{
	# A session keeps the same file for the lifetime of its key.
	is_eq : WindowEntry, WindowEntry -> Bool
	is_eq = |first, second| first.key == second.key
}

main_window = WindowEntry.{ key: "main", file: None }

FolderRequest := { sequence : U64, selected : [NoFolder, ReadFolder(Win.Files.Folder)] }.{
	is_eq : FolderRequest, FolderRequest -> Bool
	is_eq = |first, second| first.sequence == second.sequence
}

no_folder = FolderRequest.{ sequence: 0, selected: NoFolder }

store = Engine.store(
	FilesDemo,
	{
		queue: Engine.table(Engine.Table.empty({})),
		next_key: Engine.cell(1.U64),
		selected: Engine.cell(Win.Ui.Selection.NoSelection),
		display: Engine.cell(Inspector.idle),
		copy_status: Engine.cell(""),
		preview_bytes: Engine.cell(NoPreview),
		photo: Engine.cell(Waiting),
		photo_mode: Engine.cell("original"),
		contrast: Engine.cell(50.I32),
		divider: Engine.cell(50.I32),
		preview_focus: Engine.cell(Engine.outbox({})),
		format: Engine.cell("text"),
		detail: Engine.cell("preview"),
		grouped: Engine.cell(Bool.False),
		group_selection: Engine.cell(Win.Ui.Selection.NoSelection),
		expanded: Engine.cell(Set.empty()),
		folder: Engine.cell(no_folder),
		pick_status: Engine.cell(""),
		windows: Engine.cell([main_window]),
		next_window: Engine.cell(1.U64),
	}.Engine.Cells,
)

cells = store.cells()

design = FilesStyle.{}

view : () -> Elem(Engine.StoreRoot(_))
view = || Win.Ui.windows(
	Engine.each(
		cells.windows.signal(),
		|entry| entry.key,
		|row| {
			entry = row.item()
			Win.Ui.window(
				{
					appearance: Engine.const(design.appearance),
					title: entry.map(
						|window| match window.file {
							None => Title("Files")
							Selected(file) => Title("Compare ${file.name()}")
						},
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
	on_files = Engine.handle_by(cells.next_key.signal(), receive)
	selection = { queue, selected }.Signal.map(|{ queue: entries, selected: key }| active(entries, key))
	comparison_input = { selection, windows: cells.windows.signal(), serial: cells.next_window.signal() }.Signal.map(|value| value)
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
	display = cells.display.signal()
	checksum = display.map(|state| if (state.digest.starts_with("SHA-256: ")) state.digest.drop_prefix("SHA-256: ") else "")
	preview = { display, bytes: cells.preview_bytes.signal(), format }.Signal.map(
		|{ display: state, bytes, format: mode }| match (mode, bytes) {
			("hex", Loaded(raw)) => Inspector.hex(raw)
			_ => state.preview
		},
	)
	queue_pane = Win.Ui.file_drop_target(
		{ label: "Drop files here", on_files },
		Win.Ui.vstack(
			{},
			[
				Win.Ui.checkbox(
					"Group by file type",
					{ checked: cells.grouped.signal(), on_change: Engine.handle_by(selection, toggle_grouped) },
				),
				Engine.when(
					cells.grouped.signal(),
					|| Win.Ui.vstack(
						{},
						[
							Win.Ui.tree_view(
								{
									label: "Picked files",
									selected: tree_selected,
									on_select: Engine.handle_by(queue, select_tree),
									on_expand: Engine.handle(expand_group),
									visible_rows: 5,
								},
								Win.Ui.tree_nodes(queue.map(group_nodes), cells.expanded.signal()),
							),
							Engine.when(group_summary.map(|title| !title.is_empty()), || Win.Ui.text(group_summary), || Win.Ui.vstack({}, [])),
						],
					),
					|| Win.Ui.list_box(
						{
							label: "Picked files",
							selected,
							on_select: Engine.handle_by(queue, select),
							visible_rows: 4,
						},
						Win.Ui.rows_by(
							cells.queue,
							|key, _| key,
							|key, file| Win.Ui.option(file.signal().map(|picked| picked.name()), { key: key.map(U64.to_str) }),
						),
					),
				),
			],
		),
	)
	details = Win.Ui.vstack(
		design.details,
		[
			Engine.when(
				display.map(|state| state.name.is_empty()),
				|| Win.Ui.text_with(display.map(|state| state.status), design.idle_status),
				|| file_heading(display.map(|state| state.name), display.map(|state| state.size)),
			),
			inspection_tabs(
				detail,
				Engine.handle(|key| [cells.detail.set(key)]),
				|| Engine.when(
					selection.map(is_photo),
					|| photo_preview(),
					|| Win.Ui.vstack(
						{},
						[
							Win.Ui.radio_group(
								{
									label: "Preview format",
									selected: format,
									on_select: Engine.handle(|format_key| [cells.format.set(format_key)]),
								},
								[
									Win.Ui.radio("text", "Text", {}),
									# Hex shows the bytes read for the preview, so it waits for them.
									Win.Ui.radio("hex", "Hex", { enabled: cells.preview_bytes.signal().map(|bytes| bytes != NoPreview) }),
								],
							),
							Win.Ui.text_area(preview, { label: "Contents" }),
						],
					),
				),
				|| Win.Ui.vstack(
					{},
					[
						Win.Ui.text_with(display.map(|state| state.digest), design.digest),
						Win.Ui.copy_button(
							"Copy SHA-256",
							{
								enabled: checksum.map(|text| !text.is_empty()),
								text: checksum,
								on_result: Engine.handle(|answer| [cells.copy_status.set(if (answer == Copied) "SHA-256 copied." else "Could not copy SHA-256.")]),
							},
						),
						Win.Ui.status_text(cells.copy_status.signal(), {}),
					],
				),
			),
		],
	)
	Win.Ui.vstack(
		design.page,
		[
			Win.Ui.hstack(
				design.header,
				[
					Win.Ui.asset_image(Engine.const(Win.asset("app-art")), { description: Described({ label: "A document in a folder" }), width: 36, height: 36, fit: Contain }),
					Win.Ui.text_with("Files", design.title),
				],
			),
			Win.Ui.hstack(
				design.commands,
				[
					Win.Ui.file_button("Choose Files…", { selection: MultipleFiles, on_files }),
					Win.Ui.folder_button("Choose Folder…", { on_folder: Engine.handle(receive_folder) }),
					Win.Ui.button("Clear", { on_press: Engine.handle(|_| reset(Clear)) }),
					Win.Ui.button(
						"Open in New Window",
						{
							enabled: comparison_input.map(
								|current| match current.selection {
									Selected(_) => current.windows.len() == 1
									None => Bool.False
								},
							),
							on_press: Engine.handle_by(
								comparison_input,
								|current, _| match current.selection {
									Selected(file) if current.windows.len() == 1 => [
										cells.windows.update(|windows| windows.append(WindowEntry.{ key: current.serial.to_str(), file: Selected(file) })),
										cells.next_window.set(current.serial + 1),
									]
									_ => []
								},
							),
						},
					),
				],
			),
			Engine.when(
				cells.pick_status.signal().map(|status| !status.is_empty()),
				|| Win.Ui.text_with(cells.pick_status.signal(), design.pick_status),
				|| Win.Ui.vstack({}, []),
			),
			Win.Ui.hstack(
				design.columns,
				[
					Win.Ui.panel(design.queue_panel, queue_pane),
					Win.Ui.panel(design.details_panel, details),
				],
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
			Engine.on_post(
				cells.preview_focus.signal(),
				|_| [Engine.command(Focus("comparison-divider"))],
				Engine.react(|_, _| []),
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
		Win.Ui.vstack(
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
				inspection_tabs(
					detail,
					local.set_value(|state, key| { ..state, detail: key }),
					|| Engine.when(
						window.map(|value| is_photo(value.file)),
						|| original_photo(current.map(|state| state.photo)),
						|| Win.Ui.text_area(current.map(|state| state.display.preview), { label: "Contents" }),
					),
					|| Win.Ui.text_with(current.map(|state| state.display.digest), design.digest),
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
file_heading = |name, size| Win.Ui.panel(
	design.file_panel,
	Win.Ui.vstack(
		design.file_lines,
		[
			Win.Ui.text_with(name, design.file_name),
			Win.Ui.text_with(size, design.file_size),
		],
	),
)

is_photo : Selection -> Bool
is_photo = |selection| match selection {
	None => Bool.False
	Selected(file) => ["png", "jpeg", "jpg", "bmp"].contains(Inspector.extension(file.name()))
}

photo_requests : Selection -> List(Engine.Ask(Win.Ui.Raster, Win.Ui.RasterError))
photo_requests = |selection| match selection {
	Selected(file) if is_photo(selection) => [Win.Ui.decode_image(file)]
	_ => []
}

photo_result : Try(Win.Ui.Raster, Win.Ui.RasterError) -> Photo
photo_result = |answer| match answer {
	Ok(raster) => PreviewReady(raster)
	Err(problem) => PreviewRefused("Could not preview image: ${Str.inspect(problem)}")
}

photo_preview : () -> Elem(ctx) where [ctx.store : () -> Engine.Reach(ctx, _)]
photo_preview = || {
	photo = cells.photo.signal()
	mode = cells.photo_mode.signal()
	Win.Ui.vstack(
		{},
		[
			Win.Ui.combo_box(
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
				Win.Ui.options([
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
					"calibration" => Win.Ui.image(
						Engine.const(calibration.map_ok(|raster| RasterImage(raster)) ?? NoImage),
						{ description: Described({ label: "Calibration reference" }), width: 300, height: 150, fit: Contain },
					)
					_ => original_photo(photo)
				},
			),
		],
	)
}

original_photo : Signal(ctx, Photo) -> Elem(ctx)
original_photo = |photo| Win.Ui.vstack(
	{},
	[
		Win.Ui.image(
			photo.map(
				|current| match current {
					PreviewReady(raster) => RasterImage(raster)
					_ => NoImage
				},
			),
			{ description: Described({ label: "Original image" }), width: 300, height: 150, fit: Contain },
		),
		Win.Ui.text_with(photo.map(photo_status), design.caption),
	],
)

photo_status : Photo -> Str
photo_status = |current| match current {
	Waiting => "Decoding image…"
	PreviewReady(_) => "Image ready"
	PreviewRefused(message) => message
}

photo_texture : Photo -> Win.Ui.ShaderTexture
photo_texture = |current| match current {
	PreviewReady(raster) => RasterTexture(raster)
	_ => NoTexture
}

contrast_photo : Signal(ctx, Photo) -> Elem(ctx) where [ctx.store : () -> Engine.Reach(ctx, _)]
contrast_photo = |photo| {
	value = cells.contrast.signal()
	Win.Ui.vstack(
		{},
		[
			Win.Ui.shader_view({
				description: Described({ label: "Contrast-adjusted image" }),
				shader: Win.asset("scan-contrast"),
				width: 300,
				height: 150,
				texture: photo.map(photo_texture),
				parameters: value.map(|percent| [{ name: "contrast", value: percent.to_f32() / 50.F32 }]),
			}),
			Win.Ui.slider(value, { label: "Contrast", on_change: Engine.handle(|percent| [cells.contrast.set(percent)]) }),
			Win.Ui.text_with(photo.map(photo_status), design.caption),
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
					[cells.preview_focus.update(|outbox| outbox.post({}))].concat(divider_position(pointer))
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
		Win.Ui.vstack(
			{},
			[
				Win.Ui.shader_view({
					description: Described({ label: "Image comparison" }),
					shader: Win.asset("image-compare"),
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
				Win.Ui.slider(
					divider,
					{
						label: "Comparison divider",
						reference: "comparison-divider",
						on_change: Engine.handle(|percent| [cells.divider.set(percent)]),
					},
				),
				Win.Ui.text_with(divider.map(|percent| "Comparison divider: ${percent.to_str()}%"), design.caption),
			],
		)
	},
)

## The comparison guide colors as normalized sRGB shader parameters.
guide_parameters : List(Win.Ui.ShaderParameter)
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

calibration : Try(Win.Ui.Raster, Win.Ui.RasterError)
calibration = {
	width = 80
	height = 40
	colors = [[16, 32, 56, 255], [34, 86, 111, 255], [40, 126, 140, 255], [222, 129, 82, 255], [246, 222, 170, 255]]
	row = List.join(colors.map(|color| List.join(List.repeat(color, 16))))
	Win.Ui.raster({ width, height, rgba: List.join(List.repeat(row, height.to_u64())) })
}

inspection_tabs : Signal(ctx, Str), HandlerOf(ctx, Str), (() -> Elem(ctx)), (() -> Elem(ctx)) -> Elem(ctx)
inspection_tabs = |detail, on_select, preview, fingerprint| Win.Ui.tabs(
	{ label: "File details", selected: detail, on_select },
	[Win.Ui.tab("preview", "Preview"), Win.Ui.tab("fingerprint", "Fingerprint")],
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

## The picked files in the order they were picked.
in_order : Queue -> List(Queued)
in_order = |queue|
	queue
		.to_list()
		.sort_with(|left, right| if (left.key < right.key) Before else if (left.key > right.key) After else Same)
		.map(|entry| { key: entry.key.to_str(), file: entry.row })

group_nodes : Queue -> List(Win.Ui.TreeNode)
group_nodes = |queue| {
	entries = in_order(queue)
	extensions = entries.fold(
		[],
		|types, item| {
			extension = file_type(item.file)
			if (types.contains(extension)) types else types.append(extension)
		},
	)
	roots = extensions.map(|extension| Win.Ui.TreeNode.{ key: group_key(extension), label: group_title(queue, extension), parent: Root, icon: IconGlyph(Folder) })
	leaves = entries.map(|item| Win.Ui.TreeNode.{ key: item.key, label: item.file.name(), parent: ChildOf(group_key(file_type(item.file))), icon: IconGlyph(File) })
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

expand_group : Win.Ui.TreeExpansion -> List(Engine.Write(_))
expand_group = |{ key, expansion }| [
	cells.expanded.update(
		|expanded| match expansion {
			Expanded => expanded.insert(key)
			Collapsed => expanded.remove(key)
		},
	),
]

select_tree : Queue, Win.Ui.Selection -> List(Engine.Write(_))
select_tree = |queue, wanted|
	match wanted {
		Selected(key) if key.starts_with("type:") => [cells.group_selection.set(wanted)]
		_ => [cells.group_selection.set(NoSelection)].concat(select(queue, wanted))
	}

active : Queue, Win.Ui.Selection -> Selection
active = |queue, selection|
	match selection {
		NoSelection => None
		Selected(key) =>
			match U64.from_str(key) {
				Ok(serial) => queue.get(serial).map_ok(|file| Selected(file)) ?? None
				Err(_) => None
			}
	}

select : Queue, Win.Ui.Selection -> List(Engine.Write(_))
select = |queue, selection| {
	action = match active(queue, selection) {
		Selected(file) => Choose(file.name(), file.size())
		None => Clear
	}
	[cells.selected.set(selection), cells.preview_bytes.set(NoPreview), cells.photo.set(Waiting), cells.copy_status.set(""), change(action)]
}

receive : U64, Engine.Received -> List(Engine.Write(_))
receive = |base, { files, refused }| {
	if files.is_empty() and refused == 0 {
		[]
	} else {
		status = if (refused > 0 and !files.is_empty()) "${refused.to_str()} selected files could not be opened." else ""
		action = if (refused > 0) Refused else Clear
		[clear_folder, cells.pick_status.set(status)].concat(set_queue(base, files, action))
	}
}

receive_folder : Win.Files.FolderSelection -> List(Engine.Write(_))
receive_folder = |choice| match choice {
	FolderChosen(folder) => [
		cells.folder.update(|previous| FolderRequest.{ sequence: previous.sequence + 1, selected: ReadFolder(folder) }),
		cells.pick_status.set("Reading ${folder.name()}…"),
	]
	FolderRefused(_) => [clear_folder, cells.pick_status.set("Could not open the selected folder.")]
}

folder_listed : U64, FolderRequest, Try(Win.Files.FolderListing, Win.Files.FolderListError) -> List(Engine.Write(_))
folder_listed = |base, request, answer| match (request.selected, answer) {
	(ReadFolder(folder), Ok({ files, completeness })) => {
		name = folder.name()
		status = match completeness {
			Complete if files.is_empty() => "${name} contains no files."
			Complete => "Opened ${files.len().to_str()} files from ${name}."
			Partial(_) => "Opened ${files.len().to_str()} files from ${name}. Some entries were omitted."
		}
		[cells.pick_status.set(status)].concat(set_queue(base, files, Clear))
	}
	(ReadFolder(_), Err(Unavailable)) => [cells.pick_status.set("Could not read the selected folder.")]
	(ReadFolder(_), Err(TimedOut)) => [cells.pick_status.set("Reading the selected folder took too long.")]
	(ReadFolder(_), Err(Refused)) => [cells.pick_status.set("The folder could not be read right now. Try again.")]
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

read_outcome : Try(List(U8), Engine.FileError) -> Inspector.ReadOutcome
read_outcome = |result| match result {
	Ok(bytes) => Bytes(bytes)
	Err(err) => Failed(Str.inspect(err))
}

change : Inspector.Action -> Engine.Write(_)
change = |action| cells.display.update(|display| Inspector.update(display, action))

reset : Inspector.Action -> List(Engine.Write(_))
reset = |action| [clear_folder, cells.pick_status.set("")].concat(empty_queue(action))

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
