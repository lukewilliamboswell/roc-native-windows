app [main, native] { pf: platform "../../../platform/main.roc" }

import Server
import TcpStyle
import pf.Engine exposing [Elem, Signal]
import pf.Win
import pf.Worker

main : Engine.Program(_)
main = Engine.program_store({}, |_| store, |_| view()).with_workers([open.registration(), ask.registration(), follow.registration()])

## Any host on port 443, and in a dev build the loopback test server in
## config/dev/server.txt. Both lists come from committed files.
native = Win.Features.use([Win.Features.workers, Win.Features.tcp({ endpoints: Server.endpoints })])

# ── The tasks ──────────────────────────────────────────────────────────

## Where to connect: any host on 443 over TLS, or the dev build's local
## test server without it.
Target : { host : Str, port : U16, security : [Tls, Plain] }

ConnectProblem : [Tls(Win.Tcp.ConnectTlsError), Plain(Win.Tcp.ConnectError)]

AskProblem : [Io(Win.Tcp.IoError), Line(Win.Tcp.LineError), HeadTooLong, ClosedBeforeHeadEnd]

FollowProblem : [Connect(ConnectProblem), Io(Win.Tcp.IoError), Line(Win.Tcp.LineError)]

## Opens a connection and answers it. The page keeps it in its state.
open : Worker.Task(Target, Win.Tcp.Connection, ConnectProblem)
open = Worker.task({
	name: "roc-native-windows.example/tcp/open",
	run!: |target| connect!(target),
})

## Lead with `connect_tls!`: encrypted and verified from the first byte.
## `connect!` is only for the dev build's loopback test server.
## The connect budget covers the lookup, every address and the handshake,
## whose chain check may fetch revocation data, so it is longer than the
## default for a host the user typed.
connect! : Target => Try(Win.Tcp.Connection, ConnectProblem)
connect! = |{ host, port, security }| match security {
	Tls => Win.Tcp.connect_tls!({ host, port, connect_timeout: Ms(15_000) }).map_err(|problem| Tls(problem))
	Plain => Win.Tcp.connect!({ host, port, connect_timeout: Ms(15_000) }).map_err(|problem| Plain(problem))
}

## A request on a connection the page kept, and the connection back with
## the answer.
Asked : { connection : Win.Tcp.Connection, target : Target, path : Str }

Answered : { connection : Win.Tcp.Connection, head : List(Str) }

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
head_lines! : Stream(Try(Str, Win.Tcp.LineError)), List(Str) => Try(List(Str), AskProblem)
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

connect_problem : Win.Tcp.ConnectTlsError -> Str
connect_problem = |problem| match problem {
	Tls(UnknownIssuer) => "The server's certificate does not lead to an authority Windows trusts."
	Tls(Expired) => "The server's certificate has expired, or is not valid yet."
	Tls(NameMismatch) => "The server's certificate is for another name."
	Tls(HandshakeFailed(status)) => "The TLS handshake failed (Windows status ${status.to_str()})."
	NotPermitted => "This app may not connect there. It may reach a host name on port 443${local_note(Server.config.local)}."
	NameNotFound => "No server has that name."
	Refused => "The server refused the connection: nothing listens on that port."
	Unreachable => "The network cannot reach that server."
	TimedOut => "The server did not answer within 15 seconds."
	TooManyConnections({ limit }) => "The app already holds ${limit.to_str()} connections."
	Unavailable(code) => "Windows could not connect (error ${code.to_str()})."
	WrongContext => "Only a worker task can connect."
}

## The same messages for a connect without TLS.
plain_connect_problem : Win.Tcp.ConnectError -> Str
plain_connect_problem = |problem| match problem {
	NotPermitted => connect_problem(NotPermitted)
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

io_problem : Win.Tcp.IoError -> Str
io_problem = |problem| match problem {
	Closed => "The server closed the connection. Connect again."
	Truncated => "The server ended the TLS stream without close_notify, so the response may be cut short."
	Reset => "The server reset the connection."
	TimedOut => "The server sent nothing for 30 seconds."
	TooLarge({ limit }) => "One read would pass ${limit.to_str()} bytes."
	Unavailable(code) => "Windows reported error ${code.to_str()} on the connection."
	WrongContext => "Only a worker task can use a connection."
}

line_problem : Win.Tcp.LineError -> Str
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
	Failed(Tls(NotPermitted)) | Failed(Plain(NotPermitted)) => "Connection not permitted"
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

# ── The page ───────────────────────────────────────────────────────────

## The page's connection: none, being opened, held in state between
## requests, or away with a request.
Session : [Disconnected, Opening(U64, Target), Connected(Held), Asking(U64, Held, Str)]

## A connection the page holds, where it goes and how many requests it
## carried.
Held : { connection : Win.Tcp.Connection, target : Target, requests : U64 }

## A streamed response, by its serial.
Streaming : [NotStreaming, Following(U64, Fetch)]

FailureBanner : [NoFailure, Failure({ title : Str, message : Str })]

OutputLine : { key : Str, text : Str }

store = Engine.store(
	Wire,
	{
		host: Engine.cell(Server.config.host),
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
	}.Engine.Cells,
)

cells = store.cells()

## Where the form points: the typed host on 443 over TLS, or the dev
## build's local test server.
target_of : Str, Bool -> Target
target_of = |host, local| local_target(host, local, Server.config.local)

local_target : Str, Bool, Server.Local -> Target
local_target = |host, local, server| match server {
	Local({ host: local_host, port }) if local => { host: local_host, port, security: Plain }
	_ => { host: host.trim(), port: 443, security: Tls }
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

connection_badge_tone : Session -> Win.Ui.SemanticTone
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

request_count_tone : Session -> Win.Ui.SemanticTone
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

stream_badge_tone : Streaming, U64 -> Win.Ui.SemanticTone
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

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	design = TcpStyle.{}
	session = cells.session.signal()
	streaming = cells.streaming.signal()
	error_banner = cells.error_banner.signal()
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
	content = Win.Ui.vstack(
		design.page,
		[
			Win.Ui.vstack(
				design.header,
				[
					Win.Ui.text_with("Talk to a server over TCP", design.title),
					Win.Ui.text_with("A worker task opens a TLS connection and answers it; the page keeps it and sends it with each request, which hands it back. Disconnect drops it.", design.subtitle),
				],
			),
			Engine.when(
				error_banner.map(|banner| banner != NoFailure),
				|| Win.Ui.info_bar({
					severity: Engine.const(Critical),
					title: banner_title,
					message: banner_message,
					dismiss: Dismissible(Engine.handle(|_| [cells.error_banner.set(NoFailure)])),
				}),
				|| Win.Ui.vstack({}, []),
			),
			Win.Ui.vstack(design.cards, [connection_card(design), ask_card(design), stream_card(design)]),
		],
	)
	Win.Ui.window(
		{
			appearance: Engine.const(design.appearance),
			status_bar: StatusBar({ text: status_text, trailing: [{ text: status_trailing, width: 148 }] }),
		},
		Win.Ui.scroll_view({}, content),
	)
}

card : TcpStyle, Str, Signal(ctx, Str), Signal(ctx, Win.Ui.SemanticTone), Str, List(Elem(ctx)) -> Elem(ctx)
card = |design, title, badge_text, badge_tone, explanation, body| Win.Ui.panel(
	design.card,
	Win.Ui.vstack(
		design.card_body,
		[
			Win.Ui.hstack(
				design.card_header,
				[
					Win.Ui.text_with(Engine.const(title), design.card_title),
					Win.Ui.badge(badge_text, { tone: badge_tone }),
				],
			),
			Win.Ui.text_with(Engine.const(explanation), design.explanation),
		].concat(body),
	),
)

target_signal = || { host: cells.host.signal(), local: cells.local.signal() }.Signal.map(|{ host, local }| target_of(host, local))

connection_card = |design| {
	session = cells.session.signal()
	target = target_signal()
	opening_progress = session.map(
		|s| match s {
			Opening(_, _) => Win.Ui.Progress.Indeterminate
			_ => Win.Ui.Progress.Idle
		},
	)
	card(
		design,
		"Connection",
		session.map(connection_badge_label),
		session.map(connection_badge_tone),
		"Any host on port 443, over TLS. The certificate is checked against the Windows certificate store, and there is no switch to skip that.",
		[
			Win.Ui.hstack(
				design.form,
				[
					Win.Ui.text_field(
						cells.host.signal(),
						{
							label: "Host",
							placeholder: "example.com",
							tooltip: Engine.const("Host name to connect to on port 443 over TLS"),
							enabled: cells.local.signal().map(|local| !local),
							on_input: Engine.handle(|typed| [cells.host.set(typed)]),
						},
					),
				].concat(local_toggle(Server.config.local)),
			),
			Win.Ui.text_with(target.map(|t| describe(t)), design.endpoint),
			Win.Ui.hstack(
				design.actions,
				[
					Win.Ui.button(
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
								],
							),
						},
					),
					Win.Ui.button(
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
									cells.error_banner.set(NoFailure),
								],
							),
						},
					),
					Win.Ui.progress_ring(opening_progress, { label: "Connection activity", size: 20 }),
				],
			),
			Win.Ui.status_text(cells.connection_status.signal(), { text: design.status }),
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
							NoneAsked => target_of("", Bool.False)
						}
						match result {
							Ok(connection) => [
								cells.session.set(Connected({ connection, target: t, requests: 0 })),
								cells.connection_status.set("Connected to ${describe(t)}."),
								cells.error_banner.set(NoFailure),
							]
							Err(problem) => [
								cells.session.set(Disconnected),
								cells.connection_status.set("Not connected."),
								cells.error_banner.set(Failure({ title: connect_failure_title(problem), message: task_problem(problem, format_connect_problem) })),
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
		Win.Ui.toggle_switch(
			Engine.const("Local test server (${server.host}:${server.port.to_str()}, no TLS)"),
			{ checked: cells.local.signal(), on_change: Engine.handle(|on| [cells.local.set(on)]) },
		),
	]
}

ask_card = |design| {
	session = cells.session.signal()
	asking_progress = session.map(
		|s| match s {
			Asking(_, _, _) => Win.Ui.Progress.Indeterminate
			_ => Win.Ui.Progress.Idle
		},
	)
	card(
		design,
		"Requests on the open connection",
		session.map(request_count_label),
		session.map(request_count_tone),
		"Each request takes the connection from the page's state to a task, which sends HEAD and reads the response's head, and gives it back.",
		[
			Win.Ui.text_field(
				cells.path.signal(),
				{
					label: "Path",
					placeholder: "/",
					tooltip: Engine.const("HTTP request path starting with /"),
					on_input: Engine.handle(|typed| [cells.path.set(typed)]),
				},
			),
			Win.Ui.hstack(
				design.actions,
				[
					Win.Ui.button(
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
									]
									Connected(_) => [cells.answer_status.set("A path starts with / and has no spaces.")]
									_ => []
								},
							),
						},
					),
					Win.Ui.progress_ring(asking_progress, { label: "HEAD request activity", size: 20 }),
				],
			),
			Win.Ui.status_text(cells.answer_status.signal(), { text: design.status }),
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
							[
								cells.session.set(Connected({ ..held, connection, requests })),
								cells.answer_status.set("${status}: request ${requests.to_str()} on this connection."),
								cells.head.set(keyed(head)),
								cells.error_banner.set(NoFailure),
							]
						}
						(_, Err(problem)) => [
							# The connection went with the request and ended with its job.
							cells.session.set(Disconnected),
							cells.connection_status.set("Not connected."),
							cells.answer_status.set("Request failed."),
							cells.error_banner.set(Failure({ title: ask_failure_title(problem), message: task_problem(problem, format_ask_problem) })),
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
	stream_progress = streaming.map(|s| if (s != NotStreaming) Win.Ui.Progress.Indeterminate else Win.Ui.Progress.Idle)
	stream_badge = { streaming, count: stream_lines.map(|lines| lines.len()) }.Signal.map(|state| state)
	card(
		design,
		"A long response, as it arrives",
		stream_badge.map(|{ streaming: s, count: n }| stream_badge_label(s, n)),
		stream_badge.map(|{ streaming: s, count: n }| stream_badge_tone(s, n)),
		"A streaming task opens its own connection, sends GET, and sends each line of the response to the page as it is read.",
		[
			Win.Ui.hstack(
				design.actions,
				[
					Win.Ui.button(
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
										]
									} else {
										[cells.stream_status.set("A path starts with / and has no spaces.")]
									},
							),
						},
					),
					Win.Ui.button(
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
					Win.Ui.progress_ring(stream_progress, { label: "Stream activity", size: 20 }),
				],
			),
			Win.Ui.status_text(cells.stream_status.signal(), { text: design.status }),
			output_well(design, stream_lines),
			Engine.watch_latest(
				streaming,
				|s| match s {
					Following(_, fetch) => [follow.ask(fetch)]
					NotStreaming => []
				},
				Engine.react(
					|_, frame| match frame {
						Ok(Update(text)) => [cells.stream_lines.update(|lines| lines.append({ key: lines.len().to_str(), text }))]
						Ok(Ended) => [
							cells.streaming.set(NotStreaming),
							cells.stream_status.update(|_| "The server ended the response."),
						]
						Err(problem) => [
							cells.streaming.set(NotStreaming),
							cells.stream_status.set("Stream failed."),
							cells.error_banner.set(Failure({ title: stream_failure_title(problem), message: stream_problem(problem) })),
						]
					},
				),
			),
		],
	)
}

output_well = |design, lines| Win.Ui.panel(
	design.well,
	Win.Ui.scroll_view(
		design.output,
		Win.Ui.vstack(
			design.output_lines,
			[
				Engine.each(
					lines,
					|line| line.key,
					|row| Win.Ui.text_with(row.item().map(|line| line.text), design.output_line),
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
		connect_problem(NotPermitted),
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
expect Engine.mounts(main) > 0
