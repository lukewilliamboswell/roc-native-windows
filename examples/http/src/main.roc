app [main, native] { pf: platform "../../../platform/main.roc" }

import HttpStyle
import pf.Engine exposing [Elem, Signal]
import pf.Win

main : Engine.Program(_)
main = Engine.program_store({}, |_boot| store, |_boot| view())

allowed_origins : List(Str)
allowed_origins = ["https://example.com", "https://example.test", "http://127.0.0.1:48393"]

native = Win.Features.use([Win.Features.http({ origins: allowed_origins }), Win.Features.image_codecs, Win.Features.taskbar, Win.Features.clipboard])

Request : { url : Str, serial : U64, phase : Phase }

Phase : [Idle, Starting, Fetching(StartMark), Finishing(StartMark, Transfer)]

StartMark : Try(Win.System.Mark, Win.System.Failure)

Transfer : [Received({ status : U16, size : U64, preview : Str }), Failed(Str)]

DiagnosticReference : [AwaitingReference, NoReference, Reference(Str)]

ResponseBadge : [IdleBadge, FetchingBadge, CancelledBadge, StatusBadge(U16), ErrorBadge]

store = Engine.store(
	HttpDemo,
	{
		url: Engine.cell("https://example.com"),
		request: Engine.cell(empty_request),
		reference_for: Engine.cell(0.U64),
		reference: Engine.cell(NoReference),
		completed: Engine.cell(""),
		status: Engine.cell("Enter a URL and press Fetch."),
		error_banner: Engine.cell(""),
		badge: Engine.cell(IdleBadge),
		body: Engine.cell(""),
		copy_feedback: Engine.cell(""),
		diagnostics_open: Engine.cell(Bool.False),
	}.Engine.Cells,
)

cells = store.cells()

empty_request : Request
empty_request = { url: "", serial: 0, phase: Idle }

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	design = HttpStyle.{}
	request = cells.request.signal()
	progress = request.map(|pending| if (pending.phase != Idle) Win.Ui.Progress.Indeterminate else Win.Ui.Progress.Idle)
	url = cells.url.signal()
	start = { url, previous: request }.Signal.map(|{ url: typed, previous }| { url: typed.trim(), serial: previous.serial + 1, phase: Starting })
	details = { completed: cells.completed.signal(), reference: cells.reference.signal() }.Signal.map(
		|{ completed, reference }| match reference {
			_ if completed.is_empty() => ""
			AwaitingReference => ""
			NoReference => "${completed}\nReference: unavailable"
			Reference(id) => "${completed}\nReference: ${id}"
		},
	)
	badge = cells.badge.signal()
	reference_line = cells.reference.signal().map(
		|ref| match ref {
			AwaitingReference => "Reference: generating…"
			NoReference => "Reference: unavailable"
			Reference(id) => "Reference: ${id}"
		},
	)
	origins_summary = Str.join_with(allowed_origins, "\n")
	status_bar_text = { status: cells.status.signal(), error: cells.error_banner.signal() }.Signal.map(
		|{ status, error }| if (!error.is_empty()) "Request failed" else status,
	)
	status_bar_trailing = badge.map(badge_label)
	content = Win.Ui.vstack(
		design.page,
		[
			Win.Ui.hstack(
				design.header_bar,
				[
					Win.Ui.hstack(
						design.header,
						[
							Win.Ui.asset_image(Engine.const(Win.asset("app-art")), { description: Decorative, width: 28, height: 28 }),
							Win.Ui.text_with("HTTP", design.title),
						],
					),
					Win.Ui.badge(badge.map(badge_label), { tone: badge.map(badge_tone) }),
				],
			),
			Win.Ui.panel(
				design.request_panel,
				Win.Ui.vstack(
					design.request,
					[
						Win.Ui.text_field(
							url,
							{
								label: "URL",
								placeholder: "https://example.com",
								tooltip: Engine.const("Enter a URL on one of the app's allowed origins"),
								on_input: Engine.handle(|typed| [cells.url.set(typed)]),
							},
						),
						Win.Ui.hstack(
							design.request_actions,
							[
								Win.Ui.button(
									"Fetch",
									{
										emphasis: Accent,
										icon: Engine.const(IconGlyph(Download)),
										tooltip: Engine.const("Send an HTTP GET request to the URL above"),
										enter_action: WindowDefault,
										enabled: start.map(|r| !r.url.is_empty()),
										on_press: Engine.handle_by(
											start,
											|r, _| [
												cells.request.set(r),
												cells.status.set("Fetching…"),
												cells.error_banner.set(""),
												cells.badge.set(FetchingBadge),
												cells.body.set(""),
												cells.copy_feedback.set(""),
												cells.reference_for.set(r.serial),
												cells.reference.set(AwaitingReference),
												cells.completed.set(""),
											],
										),
									},
								),
								Win.Ui.button(
									"Cancel",
									{
										emphasis: Subtle,
										icon: Engine.const(IconGlyph(Close)),
										tooltip: Engine.const("Cancel the active HTTP request"),
										enabled: request.map(|r| r.phase != Idle),
										on_press: Engine.handle(
											|_| [
												cells.request.update(|r| { ..r, phase: Idle }),
												cells.reference_for.set(0),
												cells.status.set("Cancelled."),
												cells.error_banner.set(""),
												cells.badge.set(CancelledBadge),
												cells.copy_feedback.set(""),
											],
										),
									},
								),
								Win.Ui.progress_ring(progress, { label: "Fetch activity", size: 20 }),
								Win.Ui.panel(
									design.request_progress,
									Win.Ui.progress_bar(progress, { label: "Request progress", height: design.progress_height }),
								),
							],
						),
					],
				),
			),
			Engine.when(
				cells.error_banner.signal().map(|message| !message.is_empty()),
				|| Win.Ui.info_bar({
					severity: Engine.const(Critical),
					title: Engine.const("Request failed"),
					message: cells.error_banner.signal(),
					dismiss: Dismissible(Engine.handle(|_| [cells.error_banner.set("")])),
				}),
				|| Win.Ui.vstack({}, []),
			),
			Win.Ui.panel(
				design.response_panel,
				Win.Ui.vstack(
					design.response,
					[
						Win.Ui.status_text(cells.status.signal(), { text: design.response_status }),
						Engine.when(
							cells.body.signal().map(|body| !body.is_empty()),
							|| Win.Ui.panel(
								design.response_well,
								Win.Ui.scroll_view(
									design.response_scroll,
									Win.Ui.text_with(cells.body.signal(), design.response_body),
								),
							),
							|| Win.Ui.vstack({}, []),
						),
						Win.Ui.hstack(
							design.copy_row,
							[
								Win.Ui.copy_button(
									"Copy request details",
									{
										icon: Engine.const(IconGlyph(Copy)),
										tooltip: Engine.const("Copy status, timing and request reference to the clipboard"),
										enabled: details.map(|value| !value.is_empty()),
										text: details,
										on_result: Engine.handle(
											|result| [
												cells.copy_feedback.set(copy_result_message(result)),
											],
										),
									},
								),
								Win.Ui.status_text(cells.copy_feedback.signal(), { text: design.copy_feedback }),
							],
						),
					],
				),
			),
			Win.Ui.expander(
				{
					title: Engine.const("Request diagnostics"),
					subtitle: Engine.const("Allowed origins, reference ID and transfer summary"),
					expanded: cells.diagnostics_open.signal(),
					on_toggle: Engine.handle(|open| [cells.diagnostics_open.set(open)]),
				},
				Win.Ui.vstack(
					design.diagnostics,
					[
						Win.Ui.text_with("Allowed origins", design.diagnostic_heading),
						Win.Ui.text_with(Engine.const(origins_summary), design.diagnostic_line),
						Win.Ui.divider({}),
						Win.Ui.text_with("Latest request", design.diagnostic_heading),
						Win.Ui.text_with(reference_line, design.diagnostic_line),
						Win.Ui.text_with(
							cells.completed.signal().map(|summary| if (summary.is_empty()) "No completed request yet." else summary),
							design.diagnostic_line,
						),
					],
				),
			),
			Engine.watch_latest(
				request,
				|r| if (r.phase == Starting) [Win.System.monotonic({})] else [],
				Engine.react(|r, mark| [cells.request.set({ ..r, phase: Fetching(mark) })]),
			),
			Engine.watch_latest(
				cells.reference_for.signal(),
				|serial| if (serial == 0) [] else [Win.System.secure_random(16)],
				Engine.react(
					|_, result| [
						cells.reference.set(
							match result {
								Ok(bytes) => Reference(hex(bytes))
								Err(_) => NoReference
							},
						),
					],
				),
			),
			Engine.watch_latest(
				request,
				|r| match r.phase {
					Fetching(_) => [Engine.http({ url: r.url, timeout: Ms(15_000), cache: NoStore })]
					_ => []
				},
				Engine.react(answered),
			),
			Engine.watch_latest(
				request,
				|r| match r.phase {
					Finishing(_, _) => [Win.System.monotonic({})]
					_ => []
				},
				Engine.react(completed),
			),
		],
	)
	Win.Ui.window(
		{
			appearance: Engine.const(design.appearance),
			taskbar_progress: progress,
			status_bar: StatusBar({ text: status_bar_text, trailing: [{ text: status_bar_trailing, width: 120 }] }),
		},
		content,
	)
}

badge_label : ResponseBadge -> Str
badge_label = |state| match state {
	IdleBadge => "Ready"
	FetchingBadge => "Fetching"
	CancelledBadge => "Cancelled"
	StatusBadge(code) => "HTTP ${code.to_str()}"
	ErrorBadge => "Failed"
}

badge_tone : ResponseBadge -> Win.Ui.SemanticTone
badge_tone = |state| match state {
	IdleBadge => Secondary
	FetchingBadge => Accent
	CancelledBadge => Warning
	StatusBadge(code) =>
		if code >= 200 and code < 300 {
			Positive
		} else if code >= 300 and code < 500 {
			Warning
		} else {
			Critical
		}
	ErrorBadge => Critical
}

copy_result_message : Win.Ui.CopyResult -> Str
copy_result_message = |result| match result {
	Copied => "Request details copied."
	TooLarge => "Request details are too large to copy."
	InvalidText => "Request details could not be copied."
	Unavailable => "Clipboard is busy; try again."
}

answered : Request, Try(Engine.Response, Engine.HttpFailure) -> List(Engine.Write(_))
answered = |request, result| {
	transfer = match result {
		Ok(response) => Received({ status: response.status, size: response.body.count_utf8_bytes(), preview: preview(response.body) })
		Err(Network(message)) => Failed("Network error: ${message}")
		Err(Timeout) => Failed("The request timed out.")
		Err(Refused) => Failed("The request was refused.")
	}
	match request.phase {
		Fetching(mark) => [cells.request.set({ ..request, phase: Finishing(mark, transfer) })]
		_ => []
	}
}

completed : Request, StartMark -> List(Engine.Write(_))
completed = |request, finished| match request.phase {
	Finishing(started, transfer) => {
		elapsed = match (started, finished) {
			(Ok(first), Ok(last)) => match last.elapsed_ms_since(first) {
				Ok(ms) => "${ms.to_str()} ms"
				Err(_) => "elapsed time unavailable"
			}
			_ => "elapsed time unavailable"
		}
		writes = match transfer {
			Received(reply) => {
				base = "HTTP ${reply.status.to_str()} · ${reply.size.to_str()} bytes"
				[
					cells.status.set("${base} · ${elapsed}"),
					cells.error_banner.set(""),
					cells.badge.set(StatusBadge(reply.status)),
					cells.completed.set("${base}\nElapsed: ${elapsed}"),
					cells.body.set(reply.preview),
				]
			}
			Failed(message) => [
				cells.status.set("Request failed · ${elapsed}"),
				cells.error_banner.set(message),
				cells.badge.set(ErrorBadge),
				cells.completed.set("${message}\nElapsed: ${elapsed}"),
			]
		}
		writes.append(cells.request.set({ ..request, phase: Idle }))
	}
	_ => []
}

hex : List(U8) -> Str
hex = |bytes| {
	digits = "0123456789abcdef".to_utf8()
	to_digit = |n| digits.get(n.to_u64()) ?? 48
	Str.from_utf8_lossy(bytes.fold([], |out, byte| out.append(to_digit(byte // 16)).append(to_digit(byte % 16))))
}

preview : Str -> Str
preview = |body| Str.from_utf8_lossy(body.to_utf8().take_first(200))

expect preview("a\n  b") == "a\n  b"
expect badge_tone(StatusBadge(200)) == Positive
expect badge_tone(StatusBadge(404)) == Warning
expect badge_tone(StatusBadge(503)) == Critical
expect badge_tone(ErrorBadge) == Critical
expect copy_result_message(Copied) == "Request details copied."
