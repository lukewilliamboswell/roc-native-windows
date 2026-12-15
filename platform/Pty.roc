import engine.EngineHost
import engine.WireCodec
import HandleWire
import PtyHost
import ServiceWire

## Interactive console programs on Windows 10 version 1809 or later.
##
## **When to use:** Choose `Pty` when a program needs a console for prompts,
## colors, line editing or resize events. `Cmd` supplies ordinary pipes.
## **Where to start:** Add `Grants.workers` and `Grants.pty`. Call `Pty.spawn!`
## in a worker and split off a `Control` with `session.writer!()`. Send
## `session.output()` to `Worker.stream`. Separate jobs can use the control
## while the stream waits for more output.
##
## Only grant `Pty` when you trust every dependency to run arbitrary programs
## as the current user. Pasting into a running shell can execute commands.
Pty := [].{

	## A path or a name on PATH. Arguments use Windows executable quoting.
	## Variables override the inherited environment. Dimensions count cells.
	SpawnProps := {
		program : Str,
		args : List(Str) ?? [],
		working_dir : [InheritWorkingDir, InDir(Str)] ?? InheritWorkingDir,
		env : List({ name : Str, value : Str }) ?? [],
		columns : U16 ?? 120,
		rows : U16 ?? 30,
	}

	## Set the console width and height in character cells, each from 1 to 32,767.
	Size : { columns : U16, rows : U16 }

	## Creation can fail before the program starts. `InvalidArgument` identifies the argument and `TooManyHandles` reports the limit.
	SpawnError : [
		NotGranted,
		WrongContext,
		NotFound,
		BatchFile,
		InvalidProgram,
		InvalidArgument({ index : U64 }),
		InvalidSetting,
		InvalidSize,
		TooManyHandles({ limit : U64 }),
		Unavailable(U32),
	]

	## Check whether the session is still open and the requested dimensions are valid. `Unavailable` carries a Windows error code.
	IoError : [Closed, InvalidSize, WrongContext, Unavailable(U32)]

	## Splitting requires an open session in a worker and room for a control handle. A second split returns `Closed`.
	SplitError : [Closed, WrongContext, TooManyHandles({ limit : U64 })]

	## Start the program attached to a Windows pseudoconsole. Each dimension
	## must fit a positive signed 16-bit coordinate. Batch files are refused.
	spawn! : SpawnProps => Try(Session, SpawnError)
	spawn! = |props| {
		handle = EngineHost.handle_from_box(PtyHost.mint!())
		answer = PtyHost.spawn!(
			handle.token(),
			encode(props),
			props.columns,
			props.rows,
		)
		match answer {
			[] => Ok(Pty.Session.{ handle })
			_ => Err(spawn_error(answer, props.args.len()))
		}
	}

	## Sending the session moves it to the recipient. Dropping it ends the
	## program and its descendants, even if a control is still in use.
	Session :: { handle : EngineHost.HostHandle }.{

		## Move input and resize authority to a separate handle. Call once.
		## The session keeps output, wait and kill. Later attempts to split,
		## write or resize through the session answer `Closed`.
		writer! : Session => Try(Control, SplitError)
		writer! = |session| {
			handle = EngineHost.handle_from_box(PtyHost.mint!())
			match PtyHost.writer!(session.handle.token(), handle.token()) {
				[] => Ok(Pty.Control.{ handle })
				[48] => Err(Closed)
				[116, .. as rest] if rest.len() == 8 => Err(TooManyHandles({ limit: limit_of(rest) }))
				[254] => Err(WrongContext)
				_ => crash "contract: unexpected Pty.writer! result"
			}
		}

		## Raw UTF-8 and VT sequences, in chunks that may split a character
		## or escape sequence. Drain while the program runs. A full 1 MiB
		## output buffer makes the console wait for the reader.
		output : Session -> Stream(Try(List(U8), IoError))
		output = |session| Stream.custom(
			Reading,
			Err(Unknown),
			|state| match state {
				Finished => Err(NoMore)
				Reading => match PtyHost.read!(session.handle.token()) {
					[0, .. as bytes] => Ok((Ok(bytes), Reading))
					[1] => Err(NoMore)
					answer => Ok((Err(io_error(answer)), Finished))
				}
			},
		)

		## Wait for the direct child and return its Windows exit code.
		wait! : Session => Try(I32, IoError)
		wait! = |session| match PtyHost.wait!(session.handle.token()) {
			[0, .. as rest] if rest.len() == 4 => Ok(number(rest).to_i32_wrap())
			answer => Err(io_error(answer))
		}

		## Write input bytes in order. Send a carriage return for Enter.
		write! : Session, List(U8) => Try({}, IoError)
		write! = |terminal, bytes| result(PtyHost.write!(terminal.handle.token(), bytes))

		## Change the console size in character cells. Both dimensions must be in 1..=32767.
		resize! : Session, Size => Try({}, IoError)
		resize! = |terminal, { columns, rows }| result(PtyHost.resize!(terminal.handle.token(), columns, rows))

		## End the shell and all its descendants. Safe to repeat.
		kill! : Session => Try({}, [WrongContext])
		kill! = |terminal| killed(PtyHost.kill!(terminal.handle.token()))

		encoder_for : encoding -> (Session, state -> Try(state, err))
			where [encoding.encode_handle : encoding, { attachment : HandleWire.Attachment, metadata : List(WireCodec.Field) }, state -> Try(state, err)]
		encoder_for = |encoding| {
			Encoding : encoding
			|terminal, encoder_state| Encoding.encode_handle(encoding, { attachment: HandleWire.attach(terminal.handle, []), metadata: [] }, encoder_state)
		}

		parser_for : encoding -> (state -> Try({ value : Session, rest : state }, err))
			where [encoding.parse_handle : encoding, { fields : List(WireCodec.FieldKind), state : state } -> Try({ value : { attachment : HandleWire.Attachment, metadata : List(WireCodec.Field) }, rest : state }, err), encoding.invalid_value : encoding, state -> err]
		parser_for = |encoding| {
			Encoding : encoding
			|parser_state| {
				{ value: { attachment, metadata: _ }, rest } = Encoding.parse_handle(encoding, { fields: [], state: parser_state })?
				{ handle, reach: _ } = HandleWire.take(attachment, terminal_kind) ? |_| Encoding.invalid_value(encoding, rest)
				Ok({ value: { handle }, rest })
			}
		}

		is_eq : Session, Session -> Bool
		is_eq = |first, second| first.handle.is_eq(second.handle)

	}

	## Send this handle between input jobs while a stream owns the session.
	## Writes and resizes answer `Closed` once the session goes away.
	Control :: { handle : EngineHost.HostHandle }.{

		## Write input bytes in order. Send a carriage return for Enter.
		write! : Control, List(U8) => Try({}, IoError)
		write! = |terminal, bytes| result(PtyHost.write!(terminal.handle.token(), bytes))

		## Change the console size in character cells. Both dimensions must be in 1..=32767.
		resize! : Control, Size => Try({}, IoError)
		resize! = |terminal, { columns, rows }| result(PtyHost.resize!(terminal.handle.token(), columns, rows))

		## End the shell and all its descendants. Safe to repeat.
		kill! : Control => Try({}, [WrongContext])
		kill! = |terminal| killed(PtyHost.kill!(terminal.handle.token()))

		encoder_for : encoding -> (Control, state -> Try(state, err))
			where [encoding.encode_handle : encoding, { attachment : HandleWire.Attachment, metadata : List(WireCodec.Field) }, state -> Try(state, err)]
		encoder_for = |encoding| {
			Encoding : encoding
			|terminal, encoder_state| Encoding.encode_handle(encoding, { attachment: HandleWire.attach(terminal.handle, []), metadata: [] }, encoder_state)
		}

		parser_for : encoding -> (state -> Try({ value : Control, rest : state }, err))
			where [encoding.parse_handle : encoding, { fields : List(WireCodec.FieldKind), state : state } -> Try({ value : { attachment : HandleWire.Attachment, metadata : List(WireCodec.Field) }, rest : state }, err), encoding.invalid_value : encoding, state -> err]
		parser_for = |encoding| {
			Encoding : encoding
			|parser_state| {
				{ value: { attachment, metadata: _ }, rest } = Encoding.parse_handle(encoding, { fields: [], state: parser_state })?
				{ handle, reach: _ } = HandleWire.take(attachment, terminal_kind) ? |_| Encoding.invalid_value(encoding, rest)
				Ok({ value: { handle }, rest })
			}
		}

		is_eq : Control, Control -> Bool
		is_eq = |first, second| first.handle.is_eq(second.handle)

	}
}

terminal_kind : U8
terminal_kind = 85

encode : Pty.SpawnProps -> List(U8)
encode = |props| {
	head = ServiceWire.put_str([0], props.program)
	args = props.args.fold(
		ServiceWire.put_u32(head, props.args.len().to_u32_wrap()),
		|bytes, text| ServiceWire.put_str(bytes.append(0), text),
	)
	cwd = match props.working_dir {
		InheritWorkingDir => args.append(0)
		InDir(dir) => ServiceWire.put_str(args.append(1), dir)
	}
	props.env.fold(
		ServiceWire.put_u32(cwd, props.env.len().to_u32_wrap()),
		|bytes, { name, value }| ServiceWire.put_str(ServiceWire.put_str(bytes, name), value),
	).append(2)
}

limit_of : List(U8) -> U64
limit_of = |bytes| ServiceWire.get_u64(bytes, 0) ?? crash "contract: short Pty limit"

number : List(U8) -> U32
number = |bytes| ServiceWire.get_u32(bytes, 0) ?? crash "contract: short Pty number"

spawn_error : List(U8), U64 -> Pty.SpawnError
spawn_error = |answer, count| match answer {
	[112] => NotFound
	[113] => BatchFile
	[114] => InvalidProgram
	[115, .. as rest] if rest.len() == 4 and number(rest).to_u64() < count => InvalidArgument({ index: number(rest).to_u64() })
	[116, .. as rest] if rest.len() == 8 => TooManyHandles({ limit: limit_of(rest) })
	[118, .. as rest] if rest.len() == 4 => Unavailable(number(rest))
	[120] => InvalidSetting
	[122] => InvalidSize
	[253] => NotGranted
	[254] => WrongContext
	_ => crash "contract: unexpected Pty.spawn! result"
}

io_error : List(U8) -> Pty.IoError
io_error = |answer| match answer {
	[48] => Closed
	[118] => Unavailable(0)
	[118, .. as rest] if rest.len() == 4 => Unavailable(number(rest))
	[122] => InvalidSize
	[254] => WrongContext
	_ => crash "contract: unexpected Pty I/O error"
}

result : List(U8) -> Try({}, Pty.IoError)
result = |answer| match answer {
	[] => Ok({})
	_ => Err(io_error(answer))
}

killed : List(U8) -> Try({}, [WrongContext])
killed = |answer| match answer {
	[] => Ok({})
	[254] => Err(WrongContext)
	_ => crash "contract: unexpected Pty.kill! result"
}

## Command arguments, directory and environment retain their order.
expect encode({ program: "a", args: ["b"], working_dir: InDir("c"), env: [{ name: "K", value: "v" }] })
	== [0, 1, 0, 0, 0, 'a', 1, 0, 0, 0, 0, 1, 0, 0, 0, 'b', 1, 1, 0, 0, 0, 'c', 1, 0, 0, 0, 1, 0, 0, 0, 'K', 1, 0, 0, 0, 'v', 2]

## Startup distinguishes permission, context, configuration and Windows errors.
expect [[112], [113], [114], [115, 0, 0, 0, 0], [116, 64, 0, 0, 0, 0, 0, 0, 0], [118, 5, 0, 0, 0], [120], [122], [253], [254]].map(|answer| spawn_error(answer, 1)) == [NotFound, BatchFile, InvalidProgram, InvalidArgument({ index: 0 }), TooManyHandles({ limit: 64 }), Unavailable(5), InvalidSetting, InvalidSize, NotGranted, WrongContext]

## A closed handle and bad dimensions have different recovery paths.
expect [[48], [118], [118, 5, 0, 0, 0], [122], [254]].map(io_error) == [Closed, Unavailable(0), Unavailable(5), InvalidSize, WrongContext]
