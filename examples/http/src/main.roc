app [grants, main] { pf: platform "../../../platform/main.roc" }

import HttpStyle
import pf.App
import pf.Dashboard
import pf.Effect
import pf.Format
import pf.Grants
import pf.Http
import pf.Program
import pf.Signals as Engine exposing [Elem, Signal]
import pf.SignalsUi as Ui
import pf.Storage
import pf.System

main : Program.Program(_)
main = Engine.program_store(
	{ url_schemes: ["roc-http"], storage_keys: ["window-placement"] },
	|boot| store_with_boot(boot),
	|boot| view(boot),
)

allowed_origins : List(Str)
allowed_origins = ["https://example.com", "https://example.test", "http://127.0.0.1:48393"]

## Zero extra desktop grants: `url_schemes` and `on_placement_change` need none.
grants = Grants.use([Grants.http({ origins: allowed_origins }), Grants.image_codecs, Grants.taskbar, Grants.clipboard])

Request : { url : Str, serial : U64, phase : Phase }

Phase : [Idle, Starting, Fetching(StartMark), Finishing(StartMark, Transfer)]

StartMark : Try(System.Mark, System.Failure)

Transfer : [Received({ status : U16, size : U64, preview : Str }), Failed(Str)]

DiagnosticReference : [AwaitingReference, NoReference, Reference(Str)]

ResponseBadge : [IdleBadge, FetchingBadge, CancelledBadge, StatusBadge(U16), ErrorBadge]

initial_error_announce : Ui.AnnouncementEvent
initial_error_announce = { seq: 0, text: "", politeness: Assertive, kind: ActionAborted, activity: "http-error" }

store_with_boot = |boot| {
	boot_url = match App.boot_url(boot) {
		Ok(raw) => raw
		Err(NoUrl) => ""
	}
	initial_url = parse_deep_link_url(boot_url) ?? "https://example.com"
	Engine.store(
		HttpDemo,
		{
			url: Engine.cell(initial_url),
			boot_url: Engine.cell(boot_url),
			request: Engine.cell(empty_request),
			reference_for: Engine.cell(0.U64),
			reference: Engine.cell(NoReference),
			completed: Engine.cell(""),
			formatted_metrics: Engine.cell(""),
			status: Engine.cell("Enter a URL and press Fetch."),
			error_banner: Engine.cell(""),
			error_announce: Engine.cell(initial_error_announce),
			badge: Engine.cell(IdleBadge),
			body: Engine.cell(""),
			copy_feedback: Engine.cell(""),
			diagnostics_open: Engine.cell(Bool.False),
			toasts: Engine.cell(Dashboard.ToastQueue.empty({})),
			saved_placement: Engine.cell(""),
			placement_display: Engine.cell(""),
		}.Engine.Cells,
	)
}

store = Engine.store(
	HttpDemo,
	{
		url: Engine.cell("https://example.com"),
		boot_url: Engine.cell(""),
		request: Engine.cell(empty_request),
		reference_for: Engine.cell(0.U64),
		reference: Engine.cell(NoReference),
		completed: Engine.cell(""),
		formatted_metrics: Engine.cell(""),
		status: Engine.cell("Enter a URL and press Fetch."),
		error_banner: Engine.cell(""),
		error_announce: Engine.cell(initial_error_announce),
		badge: Engine.cell(IdleBadge),
		body: Engine.cell(""),
		copy_feedback: Engine.cell(""),
		diagnostics_open: Engine.cell(Bool.False),
		toasts: Engine.cell(Dashboard.ToastQueue.empty({})),
		saved_placement: Engine.cell(""),
		placement_display: Engine.cell(""),
	}.Engine.Cells,
)

cells = store.cells()

empty_request : Request
empty_request = { url: "", serial: 0, phase: Idle }

## Extract a target URL from `roc-http://inspect?url=https://example.com`.
parse_deep_link_url : Str -> Try(Str, [NoTarget])
parse_deep_link_url = |raw| {
	trimmed = raw.trim()
	if !trimmed.starts_with("roc-http://") {
		return Err(NoTarget)
	}
	match trimmed.split_on("?") {
		[_, query, ..] => {
			for param in query.split_on("&") {
				if param.starts_with("url=") {
					value = param.drop_prefix("url=").trim()
					if !value.is_empty() {
						return Ok(value)
					}
				}
			}
			Err(NoTarget)
		}
		_ => Err(NoTarget)
	}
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

default_startup : Ui.WindowStartup
default_startup = { size: Size({ width: 560, height: 680 }), position: Centered }

startup_from_boot : App.Boot -> Ui.WindowStartup
startup_from_boot = |boot|
	match App.boot_storage(boot, "window-placement") {
		Ok(raw) => match Ui.decode_window_placement(raw) {
			Ok(p) => {
				position: At({ x: p.x, y: p.y }),
				size: Size({ width: p.width, height: p.height }),
				state: p.mode,
			}
			Err(_) => default_startup
		}
		Err(_) => default_startup
	}

view : App.Boot -> Elem(Engine.StoreRoot(_))
view = |boot| {
	design = HttpStyle.{}
	request = cells.request.signal()
	progress = request.map(|pending| if (pending.phase != Idle) Indeterminate else Idle)
	is_fetching = request.map(|pending| pending.phase != Idle)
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
	response_state = { body: cells.body.signal(), fetching: is_fetching, error: cells.error_banner.signal() }.Signal.map(
		|{ body, fetching, error }|
			if !body.is_empty() {
				HasBody
			} else if fetching {
				Loading
			} else if !error.is_empty() {
				Failed
			} else {
				Empty
			},
	)
	begin_fetch = |r| [
		cells.request.set(r),
		cells.status.set("Fetching…"),
		cells.error_banner.set(""),
		cells.badge.set(FetchingBadge),
		cells.body.set(""),
		cells.formatted_metrics.set(""),
		cells.copy_feedback.set(""),
		cells.reference_for.set(r.serial),
		cells.reference.set(AwaitingReference),
		cells.completed.set(""),
	]
	content = Ui.vstack(
		design.page,
		[
			Ui.announce(cells.error_announce.signal()),
			Ui.hstack(
				design.header_bar,
				[
					Ui.hstack(
						design.header,
						[
							Ui.asset_image(Engine.const(Ui.asset("app-art")), { description: Decorative, width: 28, height: 28 }),
							Ui.text_with("HTTP", design.title),
						],
					),
					Ui.badge(badge.map(badge_label), { tone: badge.map(badge_tone) }),
				],
			),
			Ui.panel(
				design.request_panel,
				Ui.vstack(
					design.request,
					[
						Ui.text_field(
							url,
							{
								label: "URL",
								placeholder: "https://example.com",
								tooltip: Engine.const("Enter a URL on one of the app's allowed origins"),
								on_input: Engine.handle(|typed| [cells.url.set(typed)]),
							},
						),
						Ui.hstack(
							design.request_actions,
							[
								Ui.button(
									"Fetch",
									{
										emphasis: Accent,
										icon: Engine.const(IconGlyph(Download)),
										tooltip: Engine.const("Send an HTTP GET request to the URL above"),
										enter_action: WindowDefault,
										enabled: start.map(|r| !r.url.is_empty()),
										on_press: Engine.handle_by(start, |r, _| begin_fetch(r)),
									},
								),
								Ui.button(
									"Cancel",
									{
										emphasis: Subtle,
										icon: Engine.const(IconGlyph(Close)),
										tooltip: Engine.const("Cancel the active HTTP request"),
										enabled: is_fetching,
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
								Ui.progress_ring(progress, { label: "Fetch activity", size: 20 }),
								Ui.panel(
									design.request_progress,
									Ui.progress_bar(progress, { label: "Request progress", height: design.progress_height }),
								),
							],
						),
					],
				),
			),
			Engine.when(
				cells.error_banner.signal().map(|message| !message.is_empty()),
				|| Ui.info_bar({
					severity: Engine.const(Critical),
					title: Engine.const("Request failed"),
					message: cells.error_banner.signal(),
					dismiss: Dismissible(Engine.handle(|_| [cells.error_banner.set("")])),
				}),
				|| Ui.vstack({}, []),
			),
			Ui.panel(
				design.response_panel,
				Ui.vstack(
					design.response,
					[
						Ui.status_text(cells.status.signal(), { text: design.response_status }),
						Engine.when(
							cells.formatted_metrics.signal().map(|m| !m.is_empty()),
							|| Ui.text_with(cells.formatted_metrics.signal(), design.diagnostic_line),
							|| Ui.empty(),
						),
						Engine.when(
							response_state.map(|s| s == HasBody),
							|| Ui.panel(
								design.response_well,
								Ui.scroll_view(
									design.response_scroll,
									Ui.text_with(cells.body.signal(), design.response_body),
								),
							),
							|| Engine.when(
								response_state.map(|s| s == Loading),
								|| Engine.element(
									"prim-box",
									[Engine.test_id("response-skeleton")],
									[
										Dashboard.skeleton({
											shape: TextBlock({ lines: 3, last_line_pct: 65 }),
											label: "Loading HTTP response",
										}),
									],
								),
								|| Engine.when(
									response_state.map(|s| s == Empty),
									|| Dashboard.empty_state({
										icon: Download,
										size: Compact,
										title: Engine.const("No response yet"),
										description: Engine.const("Enter an allowlisted URL above or fetch example.com."),
										primary_action: Ui.button(
											"Fetch example.com",
											{
												emphasis: Standard,
												on_press: Engine.handle_by(
													request,
													|previous, _| [cells.url.set("https://example.com")].concat(
														begin_fetch({ url: "https://example.com", serial: previous.serial + 1, phase: Starting }),
													),
												),
											},
										),
									}),
									|| Ui.empty(),
								),
							),
						),
						Ui.hstack(
							design.copy_row,
							[
								Ui.copy_button(
									"Copy request details",
									{
										icon: Engine.const(IconGlyph(Copy)),
										tooltip: Engine.const("Copy status, timing and request reference to the clipboard"),
										enabled: details.map(|value| !value.is_empty()),
										text: details,
										on_result: Engine.handle(
											|result| {
												msg = copy_result_message(result)
												if result == Copied {
													[
														cells.copy_feedback.set(msg),
														cells.toasts.update(|q| q.push({ title: "Copied details", message: msg, severity: Success }).0),
													]
												} else {
													[cells.copy_feedback.set(msg)]
												}
											},
										),
									},
								),
								Ui.status_text(cells.copy_feedback.signal(), { text: design.copy_feedback }),
							],
						),
					],
				),
			),
			Ui.expander(
				{
					title: Engine.const("Request diagnostics"),
					subtitle: Engine.const("Allowed origins, reference ID and transfer summary"),
					expanded: cells.diagnostics_open.signal(),
					on_toggle: Engine.handle(|open| [cells.diagnostics_open.set(open)]),
				},
				Ui.vstack(
					design.diagnostics,
					[
						Ui.text_with("Allowed origins", design.diagnostic_heading),
						Ui.text_with(Engine.const(origins_summary), design.diagnostic_line),
						Ui.divider({}),
						Ui.text_with("Latest request", design.diagnostic_heading),
						Ui.text_with(reference_line, design.diagnostic_line),
						Ui.text_with(
							cells.completed.signal().map(|summary| if (summary.is_empty()) "No completed request yet." else summary),
							design.diagnostic_line,
						),
						Engine.when(
							cells.boot_url.signal().map(|raw| !raw.is_empty()),
							|| Ui.text_with(cells.boot_url.signal().map(|raw| "Launch URL: ${raw}"), design.diagnostic_line),
							|| Ui.empty(),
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
			Engine.watch_latest(
				request,
				|r| if (r.phase == Starting) [System.monotonic({})] else [],
				Engine.react(|r, mark| [cells.request.set({ ..r, phase: Fetching(mark) })]),
			),
			Engine.watch_latest(
				cells.reference_for.signal(),
				|serial| if (serial == 0) [] else [System.secure_random(16)],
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
					Fetching(_) => [Http.http({ url: r.url, timeout: Ms(15_000), cache: NoStore })]
					_ => []
				},
				Engine.react(answered),
			),
			Engine.watch_latest(
				request,
				|r| match r.phase {
					Finishing(_, _) => [System.monotonic({})]
					_ => []
				},
				Engine.react(completed),
			),
		],
	)
	Ui.window(
		{
			appearance: Engine.const(design.appearance),
			startup: startup_from_boot(boot),
			on_placement_change: Handle(Engine.handle(|p| [cells.saved_placement.set(encode_placement(p)), cells.placement_display.set(format_placement_display(p))])),
			taskbar_progress: progress,
			status_bar: StatusBar(Dashboard.status_bar({ text: status_bar_text, trailing: [{ text: status_bar_trailing, width: 120 }] })),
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

badge_label : ResponseBadge -> Str
badge_label = |state| match state {
	IdleBadge => "Ready"
	FetchingBadge => "Fetching"
	CancelledBadge => "Cancelled"
	StatusBadge(code) => "HTTP ${code.to_str()}"
	ErrorBadge => "Failed"
}

badge_tone : ResponseBadge -> Ui.SemanticTone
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

copy_result_message : Ui.CopyResult -> Str
copy_result_message = |result| match result {
	Copied => "Request details copied."
	NotGranted => "Clipboard copy requires Grants.clipboard."
	NotAllowed => "Clipboard copy requires a user action."
	TooLarge => "Request details are too large to copy."
	InvalidText => "Request details could not be copied."
	Unavailable => "Clipboard is busy; try again."
}

answered : Request, Try(Http.Response, Http.HttpFailure) -> List(Engine.Write(_))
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
		(elapsed, formatted_duration) = match (started, finished) {
			(Ok(first), Ok(last)) => match last.elapsed_ms_since(first) {
				Ok(ms) => ("${ms.to_str()} ms", Format.duration_ms(ms.to_i64_wrap(), {}))
				Err(_) => ("elapsed time unavailable", "n/a")
			}
			_ => ("elapsed time unavailable", "n/a")
		}
		writes = match transfer {
			Received(reply) => {
				base = "HTTP ${reply.status.to_str()} · ${reply.size.to_str()} bytes"
				metrics = "Transfer: ${Format.bytes(reply.size, {})} in ${formatted_duration}"
				[
					cells.status.set("${base} · ${elapsed}"),
					cells.formatted_metrics.set(metrics),
					cells.error_banner.set(""),
					cells.badge.set(StatusBadge(reply.status)),
					cells.completed.set("${base}\nElapsed: ${elapsed}"),
					cells.body.set(reply.preview),
					# Title intentionally avoids "HTTP 200" prefix so UIA live-region probe sees exact single status announcement.
					cells.toasts.update(|q| q.push({ title: "Response ready", message: metrics, severity: Success }).0),
				]
			}
			Failed(message) => [
				cells.status.set("Request failed · ${elapsed}"),
				cells.formatted_metrics.set("Elapsed: ${formatted_duration}"),
				cells.error_banner.set(message),
				cells.error_announce.update(|prev| { seq: prev.seq + 1, text: "Request failed: ${message}", politeness: Assertive, kind: ActionAborted, activity: "http-error" }),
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
expect parse_deep_link_url("roc-http://inspect?url=https://example.test/api") == Ok("https://example.test/api")
expect parse_deep_link_url("https://example.com") == Err(NoTarget)
expect encode_placement({ x: 40, y: 50, width: 640, height: 520, mode: Normal, dpi: 96 }) == "40,50,640,520,normal,96"
expect Program.mounts(main) > 0
