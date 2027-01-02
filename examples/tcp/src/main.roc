app [grants, main] { pf: platform "../../../platform/main.roc" }

import Server
import TcpStyle
import pf.Dashboard
import pf.Format
import pf.Forms
import pf.Grants
import pf.Program
import pf.Signals as Engine exposing [Elem, Signal]
import pf.SignalsUi as Ui
import pf.System
import pf.Tcp
import pf.Worker

main : Program.Program(_)
main = Engine.program_store({}, |_| store, |_| view()).with_workers([open.registration(), ask.registration(), follow.registration()])

## Any host on port 443, and in a dev build the loopback test server in
## config/dev/server.txt. Both lists come from committed files.
grants = Grants.use([Grants.workers, Grants.tcp({ endpoints: Server.endpoints })])

# ── The tasks ──────────────────────────────────────────────────────────

## Where to connect: any host on 443 over TLS, or the dev build's local
## test server without it.
Target : { host : Str, port : U16, security : [Tls, Plain] }

ConnectProblem : [Tls(Tcp.ConnectTlsError), Plain(Tcp.ConnectError)]

AskProblem : [Io(Tcp.IoError), Line(Tcp.LineError), HeadTooLong, ClosedBeforeHeadEnd]

FollowProblem : [Connect(ConnectProblem), Io(Tcp.IoError), Line(Tcp.LineError)]

## Opens a connection and answers it. The page keeps it in its state.
open : Worker.Task(Target, Tcp.Connection, ConnectProblem)
open = Worker.task({
	name: "roc-native-windows.example/tcp/open",
	run!: |target| connect!(target),
})

## Lead with `connect_tls!`: encrypted and verified from the first byte.
## `connect!` is only for the dev build's loopback test server.
## The connect budget covers the lookup, every address and the handshake,
## whose chain check may fetch revocation data, so it is longer than the
## default for a host the user typed.
connect! : Target => Try(Tcp.Connection, ConnectProblem)
connect! = |{ host, port, security }| match security {
	Tls => Tcp.connect_tls!({ host, port, connect_timeout: Ms(15_000) }).map_err(|problem| Tls(problem))
	Plain => Tcp.connect!({ host, port, connect_timeout: Ms(15_000) }).map_err(|problem| Plain(problem))
}

## A request on a connection the page kept, and the connection back with
## the answer.
Asked : { connection : Tcp.Connection, target : Target, path : Str }

Answered : { connection : Tcp.Connection, head : List(Str) }

## Sends `HEAD path` on the page's connection and reads the response's
## head, then answers the connection with it so the next request reuses
## it. The connection moved here with the request; if this fails, it ends
## with the job.
ask : Worker.Task(Asked, Answered, AskProblem)
ask = Worker.task({
	name: "roc-native-windows.example/tcp/ask",
	run!: |{ connection, target, path }| {
		connection.write!(request("HEAD", target, path, "keep-alive")) ? |problem| Io(problem)
		head = head_lines!(connection.lines(), [])?
		Ok({ connection, head })
	},
})

## The response's status line and headers, up to the blank line that ends
## them. Nothing after it is read, so the connection is ready for the next
## request.
head_lines! : Stream(Try(Str, Tcp.LineError)), List(Str) => Try(List(Str), AskProblem)
head_lines! = |lines, so_far| match Stream.next!(lines) {
	One({ item: Ok(""), rest: _ }) => Ok(so_far)
	One({ item: Ok(line), rest }) => if (so_far.len() >= 200) Err(HeadTooLong) else head_lines!(rest, so_far.append(line))
	One({ item: Err(problem), rest: _ }) => Err(Line(problem))
	Skip({ rest }) => head_lines!(rest, so_far)
	Done => Err(ClosedBeforeHeadEnd)
}

## What to stream: a `GET` on a connection of its own.
Fetch : { target : Target, path : Str }

## Opens its own connection, sends `GET path` with `Connection: close`, and
## sends each line of the response to the page as it arrives, until the
## server ends it. Stopping the stream ends the job and closes the
## connection. A stream's updates carry bytes, never a connection, so it
## cannot hand its connection back.
follow : Worker.StreamTask(Fetch, Str, FollowProblem)
follow = Worker.stream({
	name: "roc-native-windows.example/tcp/follow",
	run!: |{ target, path }| {
		connection = connect!(target) ? |problem| Connect(problem)
		connection.write!(request("GET", target, path, "close")) ? |problem| Io(problem)
		# `Stream.map` takes a lambda, not a named function.
		Ok(connection.lines().map(|line| line.map_err(|problem| Line(problem))))
	},
})

## An HTTP/1.1 request with no body.
request : Str, Target, Str, Str -> List(U8)
request = |method, { host, port, security }, path, connection| {
	default_port = match security {
		Tls => 443
		Plain => 80
	}
	authority = if (port == default_port) host else "${host}:${port.to_str()}"
	"${method} ${path} HTTP/1.1\r\nHost: ${authority}\r\nUser-Agent: roc-native-windows-tcp-example\r\nAccept: */*\r\nConnection: ${connection}\r\n\r\n".to_utf8()
}

# ── What each failure says ─────────────────────────────────────────────

connect_problem : Tcp.ConnectTlsError -> Str
connect_problem = |problem| match problem {
	Tls(UnknownIssuer) => "The server's certificate does not lead to an authority Windows trusts."
	Tls(Expired) => "The server's certificate has expired, or is not valid yet."
	Tls(NameMismatch) => "The server's certificate is for another name."
	Tls(HandshakeFailed(status)) => "The TLS handshake failed (Windows status ${status.to_str()})."
	NotGranted => "This app may not connect there. It may reach a host name on port 443${local_note(Server.config.local)}."
	NameNotFound => "No server has that name."
	Refused => "The server refused the connection: nothing listens on that port."
	Unreachable => "The network cannot reach that server."
	TimedOut => "The server did not answer within 15 seconds."
	TooManyConnections({ limit }) => "The app already holds ${limit.to_str()} connections."
	Unavailable(code) => "Windows could not connect (error ${code.to_str()})."
	WrongContext => "Only a worker task can connect."
}

## The same messages for a connect without TLS.
plain_connect_problem : Tcp.ConnectError -> Str
plain_connect_problem = |problem| match problem {
	NotGranted => connect_problem(NotGranted)
	NameNotFound => connect_problem(NameNotFound)
	Refused => connect_problem(Refused)
	Unreachable => connect_problem(Unreachable)
	TimedOut => connect_problem(TimedOut)
	TooManyConnections(limit) => connect_problem(TooManyConnections(limit))
	Unavailable(code) => connect_problem(Unavailable(code))
	WrongContext => connect_problem(WrongContext)
}

local_note : Server.Local -> Str
local_note = |local| match local {
	NoLocal => ""
	Local({ host, port }) => ", and the local test server at ${host}:${port.to_str()}"
}

io_problem : Tcp.IoError -> Str
io_problem = |problem| match problem {
	Closed => "The server closed the connection. Connect again."
	Truncated => "The server ended the TLS stream without close_notify, so the response may be cut short."
	Reset => "The server reset the connection."
	TimedOut => "The server sent nothing for 30 seconds."
	TooLarge({ limit }) => "One read would pass ${limit.to_str()} bytes."
	Unavailable(code) => "Windows reported error ${code.to_str()} on the connection."
	WrongContext => "Only a worker task can use a connection."
}

line_problem : Tcp.LineError -> Str
line_problem = |problem| match problem {
	BadUtf8 => "The server sent a line that is not UTF-8."
	Closed => io_problem(Closed)
	Truncated => io_problem(Truncated)
	Reset => io_problem(Reset)
	TimedOut => io_problem(TimedOut)
	TooLarge(limit) => io_problem(TooLarge(limit))
	Unavailable(code) => io_problem(Unavailable(code))
	WrongContext => io_problem(WrongContext)
}

format_connect_problem : ConnectProblem -> Str
format_connect_problem = |problem| match problem {
	Tls(err) => connect_problem(err)
	Plain(err) => plain_connect_problem(err)
}

format_ask_problem : AskProblem -> Str
format_ask_problem = |problem| match problem {
	Io(err) => io_problem(err)
	Line(err) => line_problem(err)
	HeadTooLong => "The response's head ran past 200 lines."
	ClosedBeforeHeadEnd => "The server closed the connection before the response's head ended. Connect again."
}

format_follow_problem : FollowProblem -> Str
format_follow_problem = |problem| match problem {
	Connect(err) => format_connect_problem(err)
	Io(err) => io_problem(err)
	Line(err) => line_problem(err)
}

task_problem : Worker.Error(err), (err -> Str) -> Str
task_problem = |problem, format_err| match problem {
	Failed(err) => format_err(err)
	Lost(_) => "The task was stopped part way. A task that used a connection is never run again, so connect again."
	other => "The task stopped: ${Str.inspect(other)}"
}

stream_problem : Worker.StreamError(FollowProblem) -> Str
stream_problem = |problem| match problem {
	NotStarted(err) => format_follow_problem(err)
	Failed(err) => format_follow_problem(err)
	Lost(_) => "The stream was stopped part way."
	other => "The stream stopped: ${Str.inspect(other)}"
}

connect_failure_title : Worker.Error(ConnectProblem) -> Str
connect_failure_title = |problem| match problem {
	Failed(Tls(Tls(_))) => "TLS handshake failed"
	Failed(Tls(NotGranted)) | Failed(Plain(NotGranted)) => "Connection not permitted"
	_ => "Connection failed"
}

ask_failure_title : Worker.Error(AskProblem) -> Str
ask_failure_title = |problem| match problem {
	Failed(Io(Truncated)) | Failed(Line(Truncated)) => "TLS stream truncated"
	_ => "Request failed"
}

stream_failure_title : Worker.StreamError(FollowProblem) -> Str
stream_failure_title = |problem| match problem {
	NotStarted(Connect(Tls(Tls(_)))) | Failed(Connect(Tls(Tls(_)))) => "TLS handshake failed"
	NotStarted(Io(Truncated)) | Failed(Io(Truncated)) | NotStarted(Line(Truncated)) | Failed(Line(Truncated)) => "TLS stream truncated"
	_ => "Stream failed"
}

# ── Endpoint validation & timing ───────────────────────────────────────

port_mask : Forms.MaskPattern
port_mask = Forms.compile_mask("#####") ?? Forms.mask_us_postal

EndpointInput : { host : Str, port : U16 }

validate_endpoint : Str, Str -> Forms.Check(EndpointInput)
validate_endpoint = |raw_host, raw_port|
	{
		host: Forms.Check.required("host", "tcp-host", "Enter a host name.", raw_host),
		port: Forms.Check.port("port", "tcp-port", "Enter a TCP port from 1 to 65535.", raw_port),
	}.Forms.Check

ClockPhase : [ClockIdle, ClockStarting(U64), ClockRunning(U64, System.Mark), ClockFinishing(U64, System.Mark)]

initial_clock : ClockPhase
initial_clock = ClockIdle

# ── The page ───────────────────────────────────────────────────────────

## The page's connection: none, being opened, held in state between
## requests, or away with a request.
Session : [Disconnected, Opening(U64, Target), Connected(Held), Asking(U64, Held, Str)]

## A connection the page holds, where it goes and how many requests it
## carried.
Held : { connection : Tcp.Connection, target : Target, requests : U64 }

## A streamed response, by its serial.
Streaming : [NotStreaming, Following(U64, Fetch)]

FailureBanner : [NoFailure, Failure({ title : Str, message : Str })]

OutputLine : { key : Str, text : Str }

store = Engine.store(
	Wire,
	{
		host: Engine.cell(Server.config.host),
		port: Engine.cell("443"),
		local: Engine.cell(Server.config.local != NoLocal),
		path: Engine.cell("/"),
		serial: Engine.cell(0.U64),
		session: Engine.cell(Disconnected),
		connection_status: Engine.cell("Not connected."),
		answer_status: Engine.cell("Connect, then send a request on the connection."),
		head: Engine.cell([]),
		streaming: Engine.cell(NotStreaming),
		stream_status: Engine.cell("Streams a GET on a connection of its own."),
		stream_lines: Engine.cell([]),
		error_banner: Engine.cell(NoFailure),
		inspector_open: Engine.cell(Bool.False),
		bytes_received: Engine.cell(0.U64),
		clock: Engine.cell(initial_clock),
		last_duration: Engine.cell(""),
	}.Engine.Cells,
)

cells = store.cells()

start_clock : Engine.Write(_)
start_clock = cells.clock.update(
	|phase| match phase {
		ClockIdle => ClockStarting(1)
		ClockStarting(seq) | ClockRunning(seq, _) | ClockFinishing(seq, _) => ClockStarting(seq + 1)
	},
)

stop_clock : Engine.Write(_)
stop_clock = cells.clock.update(
	|phase| match phase {
		ClockRunning(seq, started) => ClockFinishing(seq, started)
		_ => ClockIdle
	},
)

## Where the form points: the typed host and validated port over TLS, or the dev
## build's local test server.
target_of : Str, Str, Bool -> Target
target_of = |host, raw_port, local| local_target(host, raw_port, local, Server.config.local)

local_target : Str, Str, Bool, Server.Local -> Target
local_target = |host, raw_port, local, server| match server {
	Local({ host: local_host, port }) if local => { host: local_host, port, security: Plain }
	_ => {
		parsed_port = match Forms.Check.port("port", "tcp-port", "Invalid port", raw_port).to_try() {
			Ok(p) => p
			Err(_) => 443
		}
		{ host: host.trim(), port: parsed_port, security: Tls }
	}
}

describe : Target -> Str
describe = |{ host, port, security }| match security {
	Tls => "${host}:${port.to_str()} over TLS"
	Plain => "${host}:${port.to_str()} without TLS"
}

connected : Session -> Bool
connected = |session| match session {
	Connected(_) => Bool.True
	_ => Bool.False
}

busy : Session -> Bool
busy = |session| match session {
	Opening(_, _) | Asking(_, _, _) => Bool.True
	_ => Bool.False
}

connection_badge_label : Session -> Str
connection_badge_label = |session| match session {
	Disconnected => "Disconnected"
	Opening(_, _) => "Connecting"
	Connected(held) | Asking(_, held, _) => match held.target.security {
		Tls => "Connected · TLS"
		Plain => "Connected · Plain"
	}
}

connection_badge_tone : Session -> Ui.SemanticTone
connection_badge_tone = |session| match session {
	Disconnected => Secondary
	Opening(_, _) => Accent
	Connected(held) | Asking(_, held, _) => match held.target.security {
		Tls => Positive
		Plain => Warning
	}
}

request_count_label : Session -> Str
request_count_label = |session| match session {
	Connected(held) | Asking(_, held, _) => count(held.requests, "request")
	Disconnected | Opening(_, _) => "0 requests"
}

request_count_tone : Session -> Ui.SemanticTone
request_count_tone = |session| match session {
	Asking(_, _, _) => Accent
	Connected(held) if held.requests > 0 => Positive
	_ => Secondary
}

stream_badge_label : Streaming, U64 -> Str
stream_badge_label = |streaming, line_count| match streaming {
	Following(_, _) => "Streaming · ${count(line_count, "line")}"
	NotStreaming => if (line_count == 0) "Idle" else count(line_count, "line")
}

stream_badge_tone : Streaming, U64 -> Ui.SemanticTone
stream_badge_tone = |streaming, line_count| match streaming {
	Following(_, _) => Accent
	NotStreaming => if (line_count > 0) Positive else Secondary
}

window_status_text : { session : Session, streaming : Streaming, error : FailureBanner } -> Str
window_status_text = |{ session, streaming, error }| match error {
	Failure({ title, message: _ }) => title
	NoFailure => match streaming {
		Following(_, { target, path }) => "Streaming GET ${path} from ${describe(target)}…"
		NotStreaming => match session {
			Opening(_, target) => "Connecting to ${describe(target)}…"
			Asking(_, _, path) => "Sending HEAD ${path}…"
			Connected(held) => "${describe(held.target)} · ${count(held.requests, "request")}"
			Disconnected => "Ready · connect over TLS on port 443"
		}
	}
}

lines_byte_count : List(Str) -> U64
lines_byte_count = |lines| lines.fold(0.U64, |acc, line| acc + line.count_utf8_bytes() + 2)

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	design = TcpStyle.{}
	session = cells.session.signal()
	streaming = cells.streaming.signal()
	error_banner = cells.error_banner.signal()
	bytes_text = cells.bytes_received.signal().map(|n| Format.bytes(n, {}))
	duration_text = cells.last_duration.signal().map(|d| if (d.is_empty()) "—" else d)
	status_text = { session, streaming, error: error_banner }.Signal.map(window_status_text)
	status_trailing = session.map(connection_badge_label)
	banner_title = error_banner.map(
		|banner| match banner {
			Failure({ title, message: _ }) => title
			NoFailure => ""
		},
	)
	banner_message = error_banner.map(
		|banner| match banner {
			Failure({ title: _, message }) => message
			NoFailure => ""
		},
	)
	target = target_signal()
	endpoint_check = { host: cells.host.signal(), port: cells.port.signal() }.Signal.map(
		|{ host, port }| validate_endpoint(host, port),
	)
	validation_summary = endpoint_check.map(
		|chk| if (chk.is_valid()) "Valid host and port" else "${chk.errors().len().to_str()} validation issue(s)",
	)
	content = Ui.vstack(
		design.page,
		[
			Ui.vstack(
				design.header,
				[
					Ui.text_with("Talk to a server over TCP", design.title),
					Ui.text_with("A worker task opens a TLS connection and answers it; the page keeps it and sends it with each request, which hands it back. Disconnect drops it.", design.subtitle),
				],
			),
			Engine.when(
				error_banner.map(|banner| banner != NoFailure),
				|| Ui.info_bar({
					severity: Engine.const(Critical),
					title: banner_title,
					message: banner_message,
					dismiss: Dismissible(Engine.handle(|_| [cells.error_banner.set(NoFailure)])),
				}),
				|| Ui.vstack({}, []),
			),
			Ui.vstack(design.cards, [connection_card(design, endpoint_check), ask_card(design), stream_card(design)]),
			Dashboard.drawer(
				{
					open: cells.inspector_open.signal(),
					on_close: Engine.handle(|_| [cells.inspector_open.set(Bool.False)]),
					title: Engine.const("Connection inspector"),
					subtitle: target.map(describe),
				},
				Ui.vstack(
					{ spacing: 12, align: Stretch },
					[
						Dashboard.property_grid(
							{},
							[
								{ key: "endpoint", label: Engine.const("Target"), value: Ui.text(target.map(describe)) },
								{ key: "state", label: Engine.const("Session"), value: Ui.text(session.map(connection_badge_label)) },
								{ key: "requests", label: Engine.const("Requests"), value: Ui.text(session.map(request_count_label)) },
								{ key: "bytes", label: Engine.const("Received"), value: Ui.text(bytes_text) },
								{ key: "latency", label: Engine.const("Last round-trip"), value: Ui.text(duration_text) },
								{ key: "validation", label: Engine.const("Endpoint check"), value: Ui.text(validation_summary) },
							],
						),
					],
				),
			),
			Engine.watch_latest(
				cells.clock.signal(),
				|phase| match phase {
					ClockStarting(_) | ClockFinishing(_, _) => [System.monotonic({})]
					ClockIdle | ClockRunning(_, _) => []
				},
				Engine.react(
					|phase, result| match (phase, result) {
						(ClockStarting(seq), Ok(started)) => [cells.clock.set(ClockRunning(seq, started))]
						(ClockFinishing(_, started), Ok(finished)) => match finished.elapsed_ms_since(started) {
							Ok(ms) => [
								cells.last_duration.set(Format.duration_ms(ms.to_i64_wrap(), {})),
								cells.clock.set(ClockIdle),
							]
							Err(_) => [cells.clock.set(ClockIdle)]
						}
						_ => [cells.clock.set(ClockIdle)]
					},
				),
			),
		],
	)
	Ui.window(
		{
			appearance: Engine.const(design.appearance),
			status_bar: StatusBar(
				Dashboard.status_bar({
					text: status_text,
					trailing: [
						{ text: bytes_text, width: 88 },
						{ text: status_trailing, width: 148 },
					],
				}),
			),
		},
		Ui.scroll_view({}, content),
	)
}

card : TcpStyle, Str, Signal(ctx, Str), Signal(ctx, Ui.SemanticTone), Str, List(Elem(ctx)) -> Elem(ctx)
card = |design, title, badge_text, badge_tone, explanation, body| Ui.panel(
	design.card,
	Ui.vstack(
		design.card_body,
		[
			Ui.hstack(
				design.card_header,
				[
					Ui.text_with(Engine.const(title), design.card_title),
					Ui.badge(badge_text, { tone: badge_tone }),
				],
			),
			Ui.text_with(Engine.const(explanation), design.explanation),
		].concat(body),
	),
)

target_signal = || { host: cells.host.signal(), port: cells.port.signal(), local: cells.local.signal() }.Signal.map(|{ host, port, local }| target_of(host, port, local))

connection_card = |design, endpoint_check| {
	session = cells.session.signal()
	target = target_signal()
	opening_progress = session.map(
		|s| match s {
			Opening(_, _) => Indeterminate
			_ => Idle
		},
	)
	host_feedback : Signal(_, Forms.Feedback)
	host_feedback = { chk: endpoint_check, raw: cells.host.signal() }.Signal.map(
		|{ chk, raw }| match chk.field_feedback("host") {
			Invalid(msg) => Invalid(msg)
			_ => if (raw.contains(":")) Warning("Put the port in the Port field; grants admit port 443.") else Clear
		},
	)
	port_feedback : Signal(_, Forms.Feedback)
	port_feedback = { chk: endpoint_check, local: cells.local.signal() }.Signal.map(
		|{ chk, local }|
			if local {
				Clear
			} else {
				chk.field_feedback("port")
			},
	)
	card(
		design,
		"Connection",
		session.map(connection_badge_label),
		session.map(connection_badge_tone),
		"Any host on port 443, over TLS. The certificate is checked against the Windows certificate store, and there is no switch to skip that.",
		[
			Ui.hstack(
				design.form,
				[
					Ui.flex(
						1,
						Forms.field(
							{
								label: Engine.const("Host"),
								density: Compact,
								feedback: host_feedback,
							},
							Ui.text_field(
								cells.host.signal(),
								{
									label: "Host",
									label_visibility: AccessibleOnly,
									placeholder: "example.com",
									tooltip: Engine.const("Host name to connect to on port 443 over TLS"),
									enabled: cells.local.signal().map(|local| !local),
									on_input: Engine.handle(|typed| [cells.host.set(typed)]),
								},
							),
						),
					),
					Forms.field(
						{
							label: Engine.const("Port"),
							density: Compact,
							width: Fixed(104),
							feedback: port_feedback,
						},
						Forms.masked_text_field(
							cells.port.signal(),
							{
								label: Engine.const("Port"),
								label_visibility: AccessibleOnly,
								pattern: port_mask,
								placeholder: "443",
								width: Fill,
								enabled: cells.local.signal().map(|local| !local),
								on_change: Engine.handle(|raw| [cells.port.set(raw)]),
							},
						),
					),
				].concat(local_toggle(Server.config.local)),
			),
			Ui.text_with(target.map(|t| describe(t)), design.endpoint),
			Ui.hstack(
				design.actions,
				[
					Ui.button(
						"Connect",
						{
							emphasis: Accent,
							icon: target.map(|t| if (t.security == Tls) IconGlyph(Lock) else IconGlyph(Link)),
							tooltip: target.map(|t| if (t.security == Tls) "Open a verified TLS connection on port 443" else "Open a plain TCP connection to the local test server"),
							enabled: { session, target }.Signal.map(|{ session: s, target: t }| !busy(s) and !t.host.is_empty()),
							on_press: Engine.handle_by(
								{ target, serial: cells.serial.signal() }.Signal.map(|both| both),
								|{ target: t, serial }, _| [
									cells.serial.set(serial + 1),
									# The old connection, if any, is dropped and so closed.
									cells.session.set(Opening(serial + 1, t)),
									cells.connection_status.set("Connecting to ${describe(t)}…"),
									cells.error_banner.set(NoFailure),
									start_clock,
								],
							),
						},
					),
					Ui.button(
						"Disconnect",
						{
							emphasis: Subtle,
							icon: Engine.const(IconGlyph(Close)),
							tooltip: Engine.const("Drop the held TCP connection to close it"),
							enabled: session.map(|s| connected(s)),
							on_press: Engine.handle(
								|_| [
									cells.session.set(Disconnected),
									cells.connection_status.set("Disconnected. Dropping the connection closed it."),
									cells.answer_status.set("Connection closed."),
									cells.error_banner.set(NoFailure),
								],
							),
						},
					),
					Ui.button(
						"Inspector",
						{
							emphasis: Subtle,
							icon: Engine.const(IconGlyph(Info)),
							tooltip: Engine.const("Open the connection metrics and endpoint inspector drawer"),
							on_press: Engine.handle(|_| [cells.inspector_open.update(|shown| !shown)]),
						},
					),
					Ui.progress_ring(opening_progress, { label: "Connection activity", size: 20 }),
				],
			),
			Ui.status_text(cells.connection_status.signal(), { text: design.status }),
			Engine.watch_latest(
				session.map(
					|s| match s {
						Opening(serial, t) => Some(serial, t)
						_ => NoneAsked
					},
				),
				|asked| match asked {
					Some(_, t) => [open.ask(t)]
					NoneAsked => []
				},
				Engine.react(
					|asked, result| {
						t = match asked {
							Some(_, opened) => opened
							NoneAsked => target_of("", "443", Bool.False)
						}
						match result {
							Ok(connection) => [
								cells.session.set(Connected({ connection, target: t, requests: 0 })),
								cells.connection_status.set("Connected to ${describe(t)}."),
								cells.error_banner.set(NoFailure),
								stop_clock,
							]
							Err(problem) => [
								cells.session.set(Disconnected),
								cells.connection_status.set("Not connected."),
								cells.error_banner.set(Failure({ title: connect_failure_title(problem), message: task_problem(problem, format_connect_problem) })),
								stop_clock,
							]
						}
					},
				),
			),
		],
	)
}

## In a dev build, a switch between the typed host and the local test
## server.
local_toggle = |local| match local {
	NoLocal => []
	Local(server) => [
		Ui.toggle_switch(
			Engine.const("Local test server (${server.host}:${server.port.to_str()}, no TLS)"),
			{ checked: cells.local.signal(), on_change: Engine.handle(|on| [cells.local.set(on)]) },
		),
	]
}

ask_card = |design| {
	session = cells.session.signal()
	asking_progress = session.map(
		|s| match s {
			Asking(_, _, _) => Indeterminate
			_ => Idle
		},
	)
	card(
		design,
		"Requests on the open connection",
		session.map(request_count_label),
		session.map(request_count_tone),
		"Each request takes the connection from the page's state to a task, which sends HEAD and reads the response's head, and gives it back.",
		[
			Ui.text_field(
				cells.path.signal(),
				{
					label: "Path",
					placeholder: "/",
					tooltip: Engine.const("HTTP request path starting with /"),
					on_input: Engine.handle(|typed| [cells.path.set(typed)]),
				},
			),
			Ui.hstack(
				design.actions,
				[
					Ui.button(
						"Send HEAD",
						{
							emphasis: Accent,
							icon: Engine.const(IconGlyph(Link)),
							tooltip: Engine.const("Send an HTTP HEAD request over the held connection and reuse it"),
							enabled: session.map(|s| connected(s)),
							on_press: Engine.handle_by(
								{ session, path: cells.path.signal(), serial: cells.serial.signal() }.Signal.map(|all| all),
								|{ session: s, path, serial }, _| match s {
									Connected(held) if valid_path(path) => [
										cells.serial.set(serial + 1),
										cells.session.set(Asking(serial + 1, held, path)),
										cells.answer_status.set("Sending HEAD ${path}…"),
										cells.error_banner.set(NoFailure),
										start_clock,
									]
									Connected(_) => [cells.answer_status.set("A path starts with / and has no spaces.")]
									_ => []
								},
							),
						},
					),
					Ui.progress_ring(asking_progress, { label: "HEAD request activity", size: 20 }),
				],
			),
			Ui.status_text(cells.answer_status.signal(), { text: design.status }),
			output_well(design, cells.head.signal()),
			Engine.watch_latest(
				session.map(
					|s| match s {
						Asking(serial, held, path) => Some(serial, held, path)
						_ => NoneAsked
					},
				),
				|asked| match asked {
					Some(_, held, path) => [ask.ask({ connection: held.connection, target: held.target, path })]
					NoneAsked => []
				},
				Engine.react(
					|asked, result| match (asked, result) {
						(Some(_, held, _), Ok({ connection, head })) => {
							requests = held.requests + 1
							status = head.first() ?? "No status line"
							bytes = lines_byte_count(head)
							[
								cells.session.set(Connected({ ..held, connection, requests })),
								cells.answer_status.set("${status}: request ${requests.to_str()} on this connection."),
								cells.head.set(keyed(head)),
								cells.bytes_received.update(|n| n + bytes),
								cells.error_banner.set(NoFailure),
								stop_clock,
							]
						}
						(_, Err(problem)) => [
							# The connection went with the request and ended with its job.
							cells.session.set(Disconnected),
							cells.connection_status.set("Not connected."),
							cells.answer_status.set("Request failed."),
							cells.error_banner.set(Failure({ title: ask_failure_title(problem), message: task_problem(problem, format_ask_problem) })),
							stop_clock,
						]
						(NoneAsked, Ok(_)) => []
					},
				),
			),
		],
	)
}

stream_card = |design| {
	streaming = cells.streaming.signal()
	stream_lines = cells.stream_lines.signal()
	stream_progress = streaming.map(|s| if (s != NotStreaming) Indeterminate else Idle)
	stream_badge = { streaming, count: stream_lines.map(|lines| lines.len()) }.Signal.map(|state| state)
	card(
		design,
		"A long response, as it arrives",
		stream_badge.map(|{ streaming: s, count: n }| stream_badge_label(s, n)),
		stream_badge.map(|{ streaming: s, count: n }| stream_badge_tone(s, n)),
		"A streaming task opens its own connection, sends GET, and sends each line of the response to the page as it is read.",
		[
			Ui.hstack(
				design.actions,
				[
					Ui.button(
						"Stream GET",
						{
							emphasis: Accent,
							icon: Engine.const(IconGlyph(Refresh)),
							tooltip: Engine.const("Open a dedicated connection, send HTTP GET, and stream lines as they arrive"),
							enabled: { streaming, target: target_signal() }.Signal.map(|{ streaming: s, target: t }| s == NotStreaming and !t.host.is_empty()),
							on_press: Engine.handle_by(
								{ target: target_signal(), path: cells.path.signal(), serial: cells.serial.signal() }.Signal.map(|all| all),
								|{ target: t, path, serial }, _|
									if valid_path(path) {
										[
											cells.serial.set(serial + 1),
											cells.streaming.set(Following(serial + 1, { target: t, path })),
											cells.stream_lines.set([]),
											cells.stream_status.set("Streaming GET ${path} from ${describe(t)}…"),
											cells.error_banner.set(NoFailure),
											start_clock,
										]
									} else {
										[cells.stream_status.set("A path starts with / and has no spaces.")]
									},
							),
						},
					),
					Ui.button(
						"Stop",
						{
							emphasis: Subtle,
							icon: Engine.const(IconGlyph(Close)),
							tooltip: Engine.const("Stop streaming and close the dedicated connection"),
							enabled: streaming.map(|s| s != NotStreaming),
							on_press: Engine.handle_by(
								stream_lines,
								|lines, _| [cells.streaming.set(NotStreaming), cells.stream_status.set("Stopped after ${count(lines.len(), "line")}. Ending the job closed its connection.")],
							),
						},
					),
					Ui.progress_ring(stream_progress, { label: "Stream activity", size: 20 }),
				],
			),
			Ui.status_text(cells.stream_status.signal(), { text: design.status }),
			output_well(design, stream_lines),
			Engine.watch_latest(
				streaming,
				|s| match s {
					Following(_, fetch) => [follow.ask(fetch)]
					NotStreaming => []
				},
				Engine.react(
					|_, frame| match frame {
						Ok(Update(text)) => [
							cells.stream_lines.update(|lines| lines.append({ key: lines.len().to_str(), text })),
							cells.bytes_received.update(|n| n + text.count_utf8_bytes() + 2),
						]
						Ok(Ended) => [
							cells.streaming.set(NotStreaming),
							cells.stream_status.update(|_| "The server ended the response."),
							stop_clock,
						]
						Err(problem) => [
							cells.streaming.set(NotStreaming),
							cells.stream_status.set("Stream failed."),
							cells.error_banner.set(Failure({ title: stream_failure_title(problem), message: stream_problem(problem) })),
							stop_clock,
						]
					},
				),
			),
		],
	)
}

output_well = |design, lines| Ui.panel(
	design.well,
	Ui.scroll_view(
		design.output,
		Ui.vstack(
			design.output_lines,
			[
				Engine.each(
					lines.map(|items| Engine.Rows.distinct(items, |line| line.key)),
					|row| Ui.text_with(row.item().map(|line| line.text), design.output_line),
				),
			],
		),
	),
)

## A path a request line can carry.
valid_path : Str -> Bool
valid_path = |path| path.starts_with("/") and !path.to_utf8().any(|byte| byte <= ' ' or byte == 127)

keyed : List(Str) -> List(OutputLine)
keyed = |lines| lines.fold([], |out, text| out.append({ key: out.len().to_str(), text }))

## `n` of a thing, as a person would write it.
count : U64, Str -> Str
count = |n, thing| if (n == 1) "1 ${thing}" else "${n.to_str()} ${thing}s"

expect request("HEAD", { host: "example.com", port: 443, security: Tls }, "/", "keep-alive") == "HEAD / HTTP/1.1\r\nHost: example.com\r\nUser-Agent: roc-native-windows-tcp-example\r\nAccept: */*\r\nConnection: keep-alive\r\n\r\n".to_utf8()
expect Str.from_utf8(request("GET", { host: "127.0.0.1", port: 47700, security: Plain }, "/long", "close")).map_ok(|text| text.contains("Host: 127.0.0.1:47700\r\n")) == Ok(Bool.True)
expect valid_path("/a?b=c")
expect !valid_path("/a b")
expect !valid_path("a")
expect {
	messages = [
		connect_problem(Tls(UnknownIssuer)),
		connect_problem(Tls(Expired)),
		connect_problem(Tls(NameMismatch)),
		connect_problem(Tls(HandshakeFailed(1))),
		connect_problem(NotGranted),
		connect_problem(NameNotFound),
		connect_problem(Refused),
		connect_problem(Unreachable),
		connect_problem(TimedOut),
		connect_problem(TooManyConnections({ limit: 1 })),
		connect_problem(Unavailable(1)),
		connect_problem(WrongContext),
		line_problem(BadUtf8),
		io_problem(Closed),
		io_problem(Truncated),
		io_problem(Reset),
		io_problem(TimedOut),
		io_problem(TooLarge({ limit: 1 })),
		io_problem(Unavailable(1)),
		io_problem(WrongContext),
	]
	# Every failure says something of its own.
	messages.all(|m| messages.count_if(|other| other == m) == 1)
}
expect connection_badge_label(Disconnected) == "Disconnected"
expect connection_badge_tone(Disconnected) == Secondary
expect request_count_label(Disconnected) == "0 requests"
expect stream_badge_label(NotStreaming, 0) == "Idle"
expect stream_badge_label(NotStreaming, 3) == "3 lines"
expect connect_failure_title(Failed(Tls(Tls(Expired)))) == "TLS handshake failed"
expect ask_failure_title(Failed(Io(Truncated))) == "TLS stream truncated"
expect count(1, "line") == "1 line"
expect validate_endpoint("example.com", "443").is_valid()
expect !validate_endpoint("", "99999").is_valid()
expect Format.bytes(2048, {}) == "2.0 KiB"
expect Format.duration_ms(45, {}) == "45ms"
expect Program.mounts(main) > 0
