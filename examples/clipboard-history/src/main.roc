app [grants, main] { logic: "../logic/main.roc", pf: platform "../../../platform/main.roc" }

import HistoryStyle
import logic.History
import pf.Clipboard
import pf.Dashboard
import pf.Grants
import pf.Program
import pf.Signals as Engine exposing [Elem, Signal]
import pf.SignalsUi as Ui
import pf.Tray

## Entry point for the Fluent 2 Clipboard History app.
main : Program.Program(_)
main = Engine.program_store({}, |_| store, |_| view())

## Opt into clipboard writes (re-copy), clipboard watch/read, and system tray.
grants = Grants.use([Grants.clipboard, Grants.clipboard_read, Grants.tray])

## Pending host clipboard read triggered by an incoming `Clipboard.Summary`.
PendingRead : [Idle, ReadText(Clipboard.Summary), ReadImage(Clipboard.Summary)]

initial_history : History.State(Ui.Raster)
initial_history = History.empty({ max_items: 50 })

initial_filter : History.Filter
initial_filter = All

initial_selection : Ui.Selection
initial_selection = NoSelection

initial_pending : PendingRead
initial_pending = Idle

store = Engine.store(
	ClipboardHistory,
	{
		history: Engine.cell(initial_history),
		query: Engine.cell(""),
		filter: Engine.cell(initial_filter),
		selected: Engine.cell(initial_selection),
		pending_read: Engine.cell(initial_pending),
		status: Engine.cell("Watching clipboard changes"),
		hidden: Engine.cell(Bool.False),
	}.Engine.Cells,
)

cells = store.cells()

## Choose whether a `Clipboard.Summary` should read text or an image.
classify_summary : Clipboard.Summary -> PendingRead
classify_summary = |summary|
	if summary.formats.contains(PlainText) {
		ReadText(summary)
	} else if summary.formats.contains(ImagePng) {
		ReadImage(summary)
	} else {
		Idle
	}

## Convert a `Clipboard.Summary.owner_app` tag to `History.OwnerApp`.
to_owner_app : [Unknown, App(Str)] -> History.OwnerApp
to_owner_app = |owner| match owner {
	Unknown => Unknown
	App(name) => App(name)
}

## Derive a short format badge label from a `Clipboard.Summary`.
summary_text_badge : Clipboard.Summary -> Str
summary_text_badge = |summary|
	if (summary.formats.contains(Html)) "HTML" else "Text"

## Build one virtualized `Ui.list_view` row from a captured history entry.
history_row : History.Entry(Ui.Raster) -> Ui.ListItem
history_row = |entry| {
	kind_tone = match entry.content {
		Text(_) => Accent
		Image(_) => Positive
	}
	icon : Ui.CommandIcon
	icon = if (entry.pinned) IconGlyph(Star) else NoIcon
	Ui.list_row(
		{ key: entry.id, icon },
		[
			Ui.list_cell(entry.format_label, { tone: kind_tone, presentation: Pill }),
			Ui.list_cell(History.preview_snippet(entry), { tone: Primary }),
			Ui.list_cell(History.owner_label(entry.owner_app), { tone: Secondary }),
		],
	)
}

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	design = HistoryStyle.{}
	history = cells.history.signal()
	query = cells.query.signal()
	filter = cells.filter.signal()
	selected = cells.selected.signal()
	paused = history.map(|h| h.paused)
	visible_entries = { history, query, filter }.Signal.map(
		|{ history: h, query: q, filter: f }| History.visible(h, { query: q, filter: f }),
	)
	list_rows = visible_entries.map(|entries| entries.map(history_row))
	active_entry = { entries: visible_entries, selected }.Signal.map(
		|{ entries, selected: sel }| match sel {
			NoSelection => entries.first().map_err(|_| NoneSelected)
			Selected(key) => entries.find_first(|entry| entry.id == key).map_err(|_| NoneSelected)
		},
	)
	effective_selection = active_entry.map(
		|res| match res {
			Ok(entry) => Selected(entry.id)
			Err(_) => NoSelection
		},
	)
	count_badge = history.map(
		|h| {
			total = h.entries.len()
			pinned = History.pinned_count(h)
			if h.paused {
				"Paused · ${total.to_str()} saved"
			} else if pinned > 0 {
				"Capturing · ${total.to_str()} (${pinned.to_str()} pinned)"
			} else {
				"Capturing · ${total.to_str()} saved"
			}
		},
	)
	count_tone = paused.map(|is_paused| if (is_paused) Warning else Accent)
	pause_label = paused.map(|is_paused| if (is_paused) "Resume Capture" else "Pause Capture")
	pause_icon : Signal(_, Ui.CommandIcon)
	pause_icon = paused.map(|is_paused| if (is_paused) IconGlyph(Codepoint(0xE768)) else IconGlyph(Codepoint(0xE769)))
	has_unpinned = history.map(|h| History.unpinned_count(h) > 0)
	tray_tooltip = history.map(|h| "Clipboard History (${h.entries.len().to_str()} items)")
	window_visibility = cells.hidden.signal().map(|is_hidden| if (is_hidden) Hidden else Visible)

	watch_clipboard = Engine.watch(
		paused,
		|is_paused| if (is_paused) [] else [Clipboard.watch_changes({})],
		Engine.react(
			|_, res| match res {
				Ok(summary) => match classify_summary(summary) {
					Idle => [cells.status.set("Ignored non-text/image clipboard update (#${summary.sequence.to_str()})")]
					next_read => [cells.pending_read.set(next_read)]
				}
				Err(NotGranted) => [cells.status.set("Clipboard watching requires Grants.clipboard_read")]
				Err(Unavailable) => [cells.status.set("Clipboard watcher is unavailable")]
				Err(Refused) => [cells.status.set("Clipboard watch request was refused")]
			},
		),
	)

	read_pending = Engine.watch(
		cells.pending_read.signal(),
		|req| match req {
			Idle => []
			ReadText(_) => [Clipboard.read_text({})]
			ReadImage(_) => []
		},
		Engine.react(
			|req, res| match (req, res) {
				(ReadText(summary), Ok(text)) => [
					cells.history.update(
						|h| History.record_text(
							h,
							{
								sequence: summary.sequence,
								text,
								owner_app: to_owner_app(summary.owner_app),
								format_label: summary_text_badge(summary),
							},
						),
					),
					cells.pending_read.set(Idle),
					cells.status.set("Captured text from ${History.owner_label(to_owner_app(summary.owner_app))}"),
				]
				(ReadText(_), Err(Empty)) => [cells.pending_read.set(Idle)]
				(ReadText(_), Err(TooLarge)) => [cells.pending_read.set(Idle), cells.status.set("Skipped text larger than 1 MiB")]
				(ReadText(_), Err(_)) => [cells.pending_read.set(Idle), cells.status.set("Could not read clipboard text")]
				_ => []
			},
		),
	)

	read_pending_image = Engine.watch(
		cells.pending_read.signal(),
		|req| match req {
			ReadImage(_) => [Clipboard.read_image({})]
			_ => []
		},
		Engine.react(
			|req, res| match (req, res) {
				(ReadImage(summary), Ok(raster)) => [
					cells.history.update(
						|h| History.record_image(
							h,
							{
								sequence: summary.sequence,
								image: raster,
								owner_app: to_owner_app(summary.owner_app),
								format_label: "Image",
							},
						),
					),
					cells.pending_read.set(Idle),
					cells.status.set("Captured image from ${History.owner_label(to_owner_app(summary.owner_app))}"),
				]
				(ReadImage(_), Err(Empty)) => [cells.pending_read.set(Idle)]
				(ReadImage(_), Err(TooLarge)) => [cells.pending_read.set(Idle), cells.status.set("Skipped image larger than 32 MiB")]
				(ReadImage(_), Err(InvalidImage)) => [cells.pending_read.set(Idle), cells.status.set("Clipboard image could not be decoded")]
				(ReadImage(_), Err(_)) => [cells.pending_read.set(Idle), cells.status.set("Could not read clipboard image")]
				_ => []
			},
		),
	)

	filter_pill = |label, target_filter| {
		is_active = filter.map(|f| f == target_filter)
		make_pill = |emphasis| Ui.button(
			Engine.const(label),
			{
				emphasis,
				tooltip: Engine.const("Show ${label} items"),
				on_press: Engine.handle(|_| [cells.filter.set(target_filter)]),
			},
		)
		Engine.when(is_active, || make_pill(Accent), || make_pill(Standard))
	}

	top_bar = Ui.panel(
		design.toolbar_panel,
		Ui.hstack(
			design.toolbar_row,
			[
				Ui.flex(
					1,
					Ui.text_field(
						query,
						{
							label: Engine.const("Search clipboard history"),
							label_visibility: AccessibleOnly,
							placeholder: "Search text, format, or app...",
							leading: GlyphAffix(Search),
							clearable: Bool.True,
							on_input: Engine.handle(|text| [cells.query.set(text)]),
						},
					),
				),
				Ui.hstack(
					design.filter_pills,
					[
						filter_pill("All", All),
						filter_pill("Text", TextOnly),
						filter_pill("Images", ImagesOnly),
					],
				),
				Ui.button(
					pause_label,
					{
						icon: pause_icon,
						tooltip: Engine.const("Pause or resume capturing clipboard updates"),
						on_press: Engine.handle(
							|_| [
								cells.history.update(History.toggle_paused),
								cells.status.set("Toggled capture state"),
							],
						),
					},
				),
				Ui.button(
					Engine.const("Clear unpinned"),
					{
						icon: Engine.const(IconGlyph(Delete)),
						enabled: has_unpinned,
						tooltip: Engine.const("Remove all unpinned items while keeping pinned entries"),
						on_press: Engine.handle(
							|_| [
								cells.history.update(History.clear_unpinned),
								cells.selected.set(NoSelection),
								cells.status.set("Cleared unpinned clipboard entries"),
							],
						),
					},
				),
			],
		),
	)

	left_pane = Ui.panel(
		design.pane_panel,
		Ui.vstack(
			{ spacing: 8, align: Stretch },
			[
				Ui.list_view(
					{
						label: Engine.const("Captured clipboard items"),
						label_visibility: AccessibleOnly,
						columns: [
							{ key: "format", heading: "Type", width: Fixed(76) },
							{ key: "preview", heading: "Preview", width: Fill },
							{ key: "owner", heading: "Source", width: Fixed(130) },
						],
						selected: effective_selection,
						on_select: Engine.handle(|sel| [cells.selected.set(sel)]),
						visible_rows: 12,
						height: Fill,
					},
					list_rows,
				),
			],
		),
	)

	right_pane = Ui.panel(
		design.pane_panel,
		detail_pane(design, active_entry),
	)

	Ui.window(
		{
			title: Engine.const(Title("Clipboard History")),
			appearance: Engine.const(design.appearance),
			startup: { size: Size({ width: 960, height: 640 }) },
			visibility: window_visibility,
			on_minimize: Handle(Engine.handle(|_| [cells.hidden.set(Bool.True)])),
			tray: Tray({
				tooltip: tray_tooltip,
				on_event: Engine.handle(
					|ev| match ev {
						Click | DoubleClick => [cells.hidden.set(Bool.False)]
						MiddleClick | ContextMenu => [cells.hidden.set(Bool.False)]
					},
				),
			}),
		},
		Ui.vstack(
			design.page,
			[
				watch_clipboard,
				read_pending,
				read_pending_image,
				Ui.hstack(
					design.header_row,
					[
						Ui.text_with(Engine.const("Clipboard History"), design.page_title),
						Ui.spacer(),
						Ui.badge(count_badge, { tone: count_tone }),
					],
				),
				top_bar,
				Ui.flex(
					1,
					Ui.split_pane(
						{
							orientation: Horizontal,
							initial_primary: 430,
							min_primary: 260,
							min_secondary: 300,
							height: Fill,
						},
						left_pane,
						right_pane,
					),
				),
				Ui.status_text(cells.status.signal(), { announcement: Polite, text: design.caption }),
			],
		),
	)
}

detail_pane : HistoryStyle, Signal(Engine.StoreRoot(_), Try(History.Entry(Ui.Raster), [NoneSelected])) -> Elem(Engine.StoreRoot(_))
detail_pane = |design, active_entry| {
	has_item = active_entry.map(Try.is_ok)
	heading_text = active_entry.map(
		|res| match res {
			Ok(entry) => "${entry.format_label} · #${entry.sequence.to_str()}"
			Err(_) => "No item selected"
		},
	)
	meta_text = active_entry.map(
		|res| match res {
			Ok(entry) => {
				pin_word = if (entry.pinned) "Pinned" else "Unpinned"
				"Source: ${History.owner_label(entry.owner_app)} · ${pin_word}"
			}
			Err(_) => "Waiting for clipboard activity"
		},
	)
	pin_label = active_entry.map(
		|res| match res {
			Ok(entry) if entry.pinned => "Unpin"
			_ => "Pin"
		},
	)
	selected_text = active_entry.map(
		|res| match res {
			Ok(entry) => match entry.content {
				Text(t) => t
				Image(_) => ""
			}
			Err(_) => ""
		},
	)
	is_text = active_entry.map(
		|res| match res {
			Ok(entry) => match entry.content {
				Text(_) => Bool.True
				Image(_) => Bool.False
			}
			Err(_) => Bool.False
		},
	)
	is_image = active_entry.map(
		|res| match res {
			Ok(entry) => match entry.content {
				Image(_) => Bool.True
				Text(_) => Bool.False
			}
			Err(_) => Bool.False
		},
	)
	image_source : Signal(_, Ui.ImageSource)
	image_source = active_entry.map(
		|res| match res {
			Ok(entry) => match entry.content {
				Image(raster) => RasterImage(raster)
				Text(_) => NoImage
			}
			Err(_) => NoImage
		},
	)
	text_preview = active_entry.map(
		|res| match res {
			Ok(entry) => match entry.content {
				Text(t) => t
				Image(_) => "Decoded clipboard raster preview shown below."
			}
			Err(_) => ""
		},
	)

	Ui.vstack(
		{ spacing: 10, align: Stretch },
		[
			Ui.hstack(
				{ spacing: 8, align: Center },
				[
					Ui.vstack(
						{ spacing: 2, align: Stretch },
						[
							Ui.text_with(heading_text, design.section_heading),
							Ui.text_with(meta_text, design.caption),
						],
					),
					Ui.spacer(),
					Ui.button(
						pin_label,
						{
							icon: Engine.const(IconGlyph(Star)),
							enabled: has_item,
							tooltip: Engine.const("Pin or unpin this clipboard entry"),
							on_press: Engine.handle_by(
								active_entry,
								|res, _| match res {
									Ok(entry) => [
										cells.history.update(|h| History.toggle_pin(h, entry.id)),
										cells.status.set(if (entry.pinned) "Unpinned entry" else "Pinned entry"),
									]
									Err(_) => []
								},
							),
						},
					),
					Ui.copy_button(
						Engine.const("Copy"),
						{
							text: selected_text,
							enabled: is_text,
							emphasis: Accent,
							icon: Engine.const(IconGlyph(Copy)),
							tooltip: Engine.const("Copy this text back to the clipboard"),
							on_result: Engine.handle_by(
								selected_text,
								|copied_text, outcome| match outcome {
									Copied => [
										cells.history.update(|h| History.suppress_next_text(h, copied_text)),
										cells.status.set("Copied back to clipboard"),
									]
									NotGranted => [cells.status.set("Clipboard copy requires Grants.clipboard")]
									NotAllowed => [cells.status.set("Clipboard copy requires a user action")]
									TooLarge => [cells.status.set("Text exceeds 64 KiB copy limit")]
									InvalidText => [cells.status.set("Text contains invalid NUL bytes")]
									Unavailable => [cells.status.set("Clipboard is busy or unavailable")]
								},
							),
						},
					),
				],
			),
			Engine.when(
				has_item,
				|| Ui.panel(
					design.detail_body_panel,
					Engine.when(
						is_image,
						|| Ui.vstack(
							{ spacing: 10, align: Stretch },
							[
								Ui.text_with(text_preview, design.caption),
								Ui.image(
									image_source,
									{
										description: Described({ label: Engine.const("Captured clipboard image preview") }),
										width: 340,
										height: 220,
										fit: Contain,
									},
								),
							],
						),
						|| Ui.text_with(text_preview, design.monospace_body),
					),
				),
				|| Dashboard.empty_state({
					icon: Copy,
					size: Standard,
					title: Engine.const("No clipboard item selected"),
					description: Engine.const("Copy text or an image in any app to capture it here. Password manager entries are automatically skipped."),
				}),
			),
		],
	)
}

## `classify_summary` prioritizes plain text and classifies image-only summaries cleanly.
expect {
	text_sum : Clipboard.Summary
	text_sum = { sequence: 1, formats: [PlainText, Html], owner_app: App("edge.exe") }
	img_sum : Clipboard.Summary
	img_sum = { sequence: 2, formats: [ImagePng], owner_app: App("snip.exe") }
	other_sum : Clipboard.Summary
	other_sum = { sequence: 3, formats: [FileList], owner_app: Unknown }
	classify_summary(text_sum) == ReadText(text_sum)
		and classify_summary(img_sum) == ReadImage(img_sum)
		and classify_summary(other_sum) == Idle
		and summary_text_badge(text_sum) == "HTML"
}
