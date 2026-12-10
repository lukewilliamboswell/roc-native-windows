import engine.Engine
import engine.EngineHost
import engine.WireCodec
import HandleWire
import ServiceWire
import TcpHost

## Endpoint-granted TCP and TLS connections from background worker tasks.
##
## **When to use:** Speak custom TCP or verified TLS protocols to declared hosts
## from a worker task when HTTP (`Engine.http`) is not enough.
## **Where to start:** Add `Grants.tcp({ endpoints: [...] })` and `Grants.workers`
## to `grants`, then dial with `Tcp.connect_tls!` (or `Tcp.connect!`).
##
## An app lists the endpoints it may reach with `Grants.tcp`; a
## connect to anything else answers `NotPermitted` before any name is
## looked up or socket made. Lead with `connect_tls!`: it is encrypted and
## verified from the first byte, against the Windows certificate store and
## any `extra_roots`, with no way to turn verification off.
##
## A `Connection` is a host-owned handle. A task may return it in its
## answer, the page may keep it in state, and a later task may be sent it
## and carry on mid-conversation, TLS session included. It moves with each
## send: the sender's copy answers `Closed` afterwards. The handle carries
## the authority to talk to its endpoint, which was checked at connect, so
## hand a connection only to code you would let talk to that server.
##
## The host does not pool connections: it cannot know what a protocol has
## bound to one (a login, a transaction, a selected mailbox). A pool is a
## list of connections in the app's state.
##
## Every call waits without holding a worker thread. Each read is bound to
## 1 MiB (`TooLarge`), each read or write by `io_timeout`, and the whole
## connect (lookup, every address, the handshake) by `connect_timeout`.
## Outside a worker task every call answers `WrongContext` and does
## nothing. A task that has used a connection is never run again from the
## start: if the host must stop it for memory it answers
## `Lost(Interrupted)`.
Tcp := [].{

	## Where to connect. `extra_roots` adds trusted roots (PEM
	## certificates) for TLS on this connection, now or at a later
	## `start_tls!`. It adds trust; it never removes a check.
	ConnectProps := { host : Str, port : U16, connect_timeout : [Ms(Engine.Milliseconds)] ?? Ms(5_000), io_timeout : [Ms(Engine.Milliseconds), Unlimited] ?? Ms(30_000), extra_roots : [None, Pem(List(U8))] ?? None }

	## Why a connect failed. `NotPermitted`: the app's grant does not list
	## the endpoint as written. `TimedOut`: `connect_timeout` passed.
	## `TooManyConnections`: the job, or the app, holds as many as it may.
	## `Unavailable`: another Windows error, by its code.
	ConnectError : [NotPermitted, NameNotFound, Refused, Unreachable, TimedOut, TooManyConnections({ limit : U64 }), Unavailable(U32), WrongContext]

	## Why a TLS handshake failed: the certificate chain reaches no trusted
	## root, a certificate is outside its validity period, it does not
	## name the host connected to, or another failure with its Windows
	## status.
	TlsError : [UnknownIssuer, Expired, NameMismatch, HandshakeFailed(U32)]

	## A connect that also failed its handshake.
	ConnectTlsError : [Tls(TlsError), NotPermitted, NameNotFound, Refused, Unreachable, TimedOut, TooManyConnections({ limit : U64 }), Unavailable(U32), WrongContext]

	## Why a read or write failed. `Closed`: the peer ended cleanly, or the
	## connection was closed or moved away. `Truncated`: a TLS peer ended
	## the stream without `close_notify`, so what arrived may be cut short.
	## `TooLarge`: one read would pass its bound.
	IoError : [Closed, Truncated, Reset, TimedOut, TooLarge({ limit : U64 }), Unavailable(U32), WrongContext]

	## Why a line could not be read.
	LineError : [BadUtf8, Closed, Truncated, Reset, TimedOut, TooLarge({ limit : U64 }), Unavailable(U32), WrongContext]

	## Why `start_tls!` failed. `UnreadPlaintext`: bytes arrived before the
	## upgrade and were not read; they would be taken as protected, so
	## nothing was sent. A failed handshake closes the connection.
	StartTlsError : [Tls(TlsError), UnreadPlaintext({ bytes : U64 }), AlreadyTls, Closed, Truncated, Reset, TimedOut, TooLarge({ limit : U64 }), Unavailable(U32), WrongContext]

	## A host-owned connection.
	Connection :: { handle : EngineHost.HostHandle }.{

		## At most `max` bytes, and never none: what has arrived, or the next
		## bytes to arrive.
		read! : Connection, U64 => Try(List(U8), IoError)
		read! = |connection, max| io_bytes(TcpHost.read!(connection.handle.token(), max))

		## Send every byte, in chunks.
		write! : Connection, List(U8) => Try({}, IoError)
		write! = |connection, bytes| io_done(TcpHost.write!(connection.handle.token(), bytes))

		## Read lazily, in chunks of at most 64 KiB, until the peer ends
		## cleanly. A failure is the last item.
		chunks : Connection -> Stream(Try(List(U8), IoError))
		chunks = |connection| Stream.custom(
			Reading,
			Err(Unknown),
			|state| match state {
				Ended => Err(NoMore)
				Reading =>
					match connection.read!(chunk_bytes) {
						Ok(bytes) => Ok((Ok(bytes), Reading))
						Err(Closed) => Err(NoMore)
						Err(failure) => Ok((Err(failure), Ended))
					}
			},
		)

		## Read lazily, a line at a time, without line endings (`\n` or
		## `\r\n`), until the peer ends cleanly. A last line with no line
		## ending is a line too. A failure is the last item.
		lines : Connection -> Stream(Try(Str, LineError))
		lines = |connection| Stream.custom(
			Reading,
			Err(Unknown),
			|state| match state {
				Ended => Err(NoMore)
				Reading =>
					match line_text(TcpHost.read_line!(connection.handle.token())) {
						Ok(line) => Ok((Ok(line), Reading))
						Err(Closed) => Err(NoMore)
						Err(failure) => Ok((Err(failure), Ended))
					}
			},
		)

		## Upgrade to TLS after a protocol's own negotiation, such as LDAP's
		## or SMTP's StartTLS, checking the certificate against the name
		## connected to and the connection's `extra_roots`.
		start_tls! : Connection => Try({}, StartTlsError)
		start_tls! = |connection| upgraded(TcpHost.start_tls!(connection.handle.token()))

		## Close now: a TLS connection sends `close_notify` first. Every
		## later call answers `Closed`. Dropping the last copy closes it too.
		close! : Connection => Try({}, [WrongContext])
		close! = |connection| closed(TcpHost.close!(connection.handle.token()))

		encoder_for : encoding -> (Connection, state -> Try(state, err))
			where [encoding.encode_handle : encoding, { attachment : HandleWire.Attachment, metadata : List(WireCodec.Field) }, state -> Try(state, err)]
		encoder_for = |encoding| {
			Encoding : encoding
			|connection, encoder_state| Encoding.encode_handle(encoding, { attachment: HandleWire.attach(connection.handle, []), metadata: [] }, encoder_state)
		}

		parser_for : encoding -> (state -> Try({ value : Connection, rest : state }, err))
			where [encoding.parse_handle : encoding, { fields : List(WireCodec.FieldKind), state : state } -> Try({ value : { attachment : HandleWire.Attachment, metadata : List(WireCodec.Field) }, rest : state }, err), encoding.invalid_value : encoding, state -> err]
		parser_for = |encoding| {
			Encoding : encoding
			|parser_state| {
				{ value: { attachment, metadata: _ }, rest } = Encoding.parse_handle(encoding, { fields: [], state: parser_state })?
				{ handle, reach: _ } = HandleWire.take(attachment, connection_kind) ? |_| Encoding.invalid_value(encoding, rest)
				Ok({ value: { handle }, rest })
			}
		}

		## Equal connections are the same host handle.
		is_eq : Connection, Connection -> Bool
		is_eq = |a, b| a.handle.is_eq(b.handle)
	}

	## Open a TLS connection that is encrypted and verified from the first byte.
	## Requires `Grants.tcp` and `Grants.workers`; call from a worker task.
	connect_tls! : ConnectProps => Try(Connection, ConnectTlsError)
	connect_tls! = |props| {
		token = opened(TcpHost.connect!(request(True, props)))?
		Ok(adopt!(token))
	}

	## Open a plain TCP connection to an endpoint listed in `Grants.tcp`.
	## Requires `Grants.tcp` and `Grants.workers`; call from a worker task.
	connect! : ConnectProps => Try(Connection, ConnectError)
	connect! = |props| match opened(TcpHost.connect!(request(False, props))) {
		Ok(token) => Ok(adopt!(token))
		Err(Tls(_)) => crash "contract: a plain connect answered a TLS failure"
		Err(NotPermitted) => Err(NotPermitted)
		Err(NameNotFound) => Err(NameNotFound)
		Err(Refused) => Err(Refused)
		Err(Unreachable) => Err(Unreachable)
		Err(TimedOut) => Err(TimedOut)
		Err(TooManyConnections(limit)) => Err(TooManyConnections(limit))
		Err(Unavailable(code)) => Err(Unavailable(code))
		Err(WrongContext) => Err(WrongContext)
	}

	## The handle kind of a connection (token bits 16-23).
	kind : U8
	kind = connection_kind
}

connection_kind : U8
connection_kind = 24

## The most bytes one item of `chunks` asks for.
chunk_bytes : U64
chunk_bytes = 65_536

## A connect request: mode, port, connect timeout, io timeout, host, extra
## roots (`host/src/effects/tcp/mod.rs`, `decode`).
request : Bool, Tcp.ConnectProps -> List(U8)
request = |tls, props| {
	{ host, port, connect_timeout, io_timeout, extra_roots } = props
	Ms(connect_ms) = connect_timeout
	(io_kind, io_ms) = match io_timeout {
		Ms(ms) => (0, ms.to_u32())
		Unlimited => (1, 0)
	}
	head = [if (tls) 1 else 0, port.to_u8_wrap(), port.shr_zf_wrap(8).to_u8_wrap()]
	timeouts = ServiceWire.put_u32(ServiceWire.put_u32(head, connect_ms.to_u32()).append(io_kind), io_ms)
	named = ServiceWire.put_str(timeouts, host)
	match extra_roots {
		None => named.append(0)
		Pem(pem) => ServiceWire.put_u32(named.append(1), pem.len().to_u32_wrap()).concat(pem)
	}
}

## The `u32` or `u64` payload after a code byte.
payload_u32 : List(U8) -> U32
payload_u32 = |answer| ServiceWire.get_u32(answer, 1) ?? crash "contract: a TCP answer lacks its code"

payload_u64 : List(U8) -> U64
payload_u64 = |answer| ServiceWire.get_u64(answer, 1) ?? crash "contract: a TCP answer lacks its limit"

## A TLS failure's code, if `answer` is one.
tls_failure : List(U8) -> Try(Tcp.TlsError, [NotTls])
tls_failure = |answer| match answer {
	[80] => Ok(UnknownIssuer)
	[81] => Ok(Expired)
	[82] => Ok(NameMismatch)
	[83, ..] if answer.len() == 5 => Ok(HandshakeFailed(payload_u32(answer)))
	_ => Err(NotTls)
}

## An I/O failure, if `answer` is one. 48 is H's dead handle: closed,
## moved away, or not the job's.
io_failure : List(U8) -> Try(Tcp.IoError, [NotIo])
io_failure = |answer| match answer {
	[48] | [72] => Ok(Closed)
	[73] => Ok(Truncated)
	[74] => Ok(Reset)
	[75] => Ok(TimedOut)
	[76, ..] if answer.len() == 9 => Ok(TooLarge({ limit: payload_u64(answer) }))
	[77, ..] if answer.len() == 5 => Ok(Unavailable(payload_u32(answer)))
	[code] if code >= 160 and code <= 175 => Ok(Unavailable(code.to_u32()))
	[254] => Ok(WrongContext)
	_ => Err(NotIo)
}

## Take the box of the connection the job just opened.
adopt! : U64 => Tcp.Connection
adopt! = |token| Tcp.Connection.({ handle: EngineHost.handle_from_box(TcpHost.boxed!(token)) })

## A connect's answer: the new connection's token, or why it failed.
opened : List(U8) -> Try(U64, Tcp.ConnectTlsError)
opened = |answer| match answer {
	[0, .. as rest] if rest.len() == 8 => Ok(ServiceWire.get_u64(rest, 0) ?? crash "contract: malformed connection token")
	[253] => Err(NotPermitted)
	[254] => Err(WrongContext)
	[64] => Err(NameNotFound)
	[65] => Err(Refused)
	[66] => Err(Unreachable)
	[67] => Err(TimedOut)
	[68, ..] if answer.len() == 9 => Err(TooManyConnections({ limit: payload_u64(answer) }))
	[69, ..] if answer.len() == 5 => Err(Unavailable(payload_u32(answer)))
	[code] if code >= 160 and code <= 175 => Err(Unavailable(code.to_u32()))
	_ =>
		match tls_failure(answer) {
			Ok(failure) => Err(Tls(failure))
			Err(NotTls) => crash "contract: Tcp.connect! received an unrelated answer"
		}
}

io_bytes : List(U8) -> Try(List(U8), Tcp.IoError)
io_bytes = |answer| match answer {
	[0, .. as bytes] => Ok(bytes)
	_ => Err(io_failure(answer) ?? crash "contract: a TCP read received an unrelated answer")
}

io_done : List(U8) -> Try({}, Tcp.IoError)
io_done = |answer| match answer {
	[0] => Ok({})
	_ => Err(io_failure(answer) ?? crash "contract: Tcp write! received an unrelated answer")
}

line_text : List(U8) -> Try(Str, Tcp.LineError)
line_text = |answer| match io_bytes(answer) {
	Ok(bytes) => Str.from_utf8(bytes).map_err(|_| BadUtf8)
	Err(Closed) => Err(Closed)
	Err(Truncated) => Err(Truncated)
	Err(Reset) => Err(Reset)
	Err(TimedOut) => Err(TimedOut)
	Err(TooLarge(limit)) => Err(TooLarge(limit))
	Err(Unavailable(code)) => Err(Unavailable(code))
	Err(WrongContext) => Err(WrongContext)
}

upgraded : List(U8) -> Try({}, Tcp.StartTlsError)
upgraded = |answer| match answer {
	[0] => Ok({})
	[85, ..] if answer.len() == 9 => Err(UnreadPlaintext({ bytes: payload_u64(answer) }))
	[86] => Err(AlreadyTls)
	_ =>
		match tls_failure(answer) {
			Ok(failure) => Err(Tls(failure))
			Err(NotTls) =>
				match io_failure(answer) {
					Ok(Closed) => Err(Closed)
					Ok(Truncated) => Err(Truncated)
					Ok(Reset) => Err(Reset)
					Ok(TimedOut) => Err(TimedOut)
					Ok(TooLarge(limit)) => Err(TooLarge(limit))
					Ok(Unavailable(code)) => Err(Unavailable(code))
					Ok(WrongContext) => Err(WrongContext)
					Err(NotIo) => crash "contract: Tcp start_tls! received an unrelated answer"
				}
		}
}

closed : List(U8) -> Try({}, [WrongContext])
closed = |answer| match answer {
	[0] | [48] => Ok({})
	[254] => Err(WrongContext)
	_ => crash "contract: Tcp close! received an unrelated answer"
}

## The connect request carries every field, little-endian.
expect {
	props = Tcp.ConnectProps.({ host: "ab", port: 0x0102, connect_timeout: Ms(3), io_timeout: Unlimited, extra_roots: Pem([9]) })
	request(True, props) == [1, 2, 1, 3, 0, 0, 0, 1, 0, 0, 0, 0, 2, 0, 0, 0, 97, 98, 1, 1, 0, 0, 0, 9]
}

## The answers decode to their types, a dead handle as `Closed`.
expect {
	io_bytes([0, 7]) == Ok([7])
		and io_bytes([48]) == Err(Closed)
		and io_bytes([76, 0, 0, 16, 0, 0, 0, 0, 0]) == Err(TooLarge({ limit: 1048576 }))
		and io_bytes([254]) == Err(WrongContext)
		and io_bytes([161]) == Err(Unavailable(161))
		and io_done([75]) == Err(TimedOut)
		and line_text([0, 0xFF]) == Err(BadUtf8)
		and line_text([0, 104, 105]) == Ok("hi")
		and upgraded([85, 3, 0, 0, 0, 0, 0, 0, 0]) == Err(UnreadPlaintext({ bytes: 3 }))
		and upgraded([83, 1, 0, 0, 0]) == Err(Tls(HandshakeFailed(1)))
		and upgraded([86]) == Err(AlreadyTls)
		and closed([48]) == Ok({})
}

## Failed connects decode without touching a handle.
expect {
	opened([0, 1, 0, 0, 0, 0, 0, 0, 0]) == Ok(1)
		and opened([253]) == Err(NotPermitted)
		and opened([80]) == Err(Tls(UnknownIssuer))
		and opened([68, 0, 1, 0, 0, 0, 0, 0, 0]) == Err(TooManyConnections({ limit: 256 }))
		and opened([160]) == Err(Unavailable(160))
}
