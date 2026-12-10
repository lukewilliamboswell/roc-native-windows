import engine.EngineHost
import engine.WireCodec
import CmdHost
import FileInternal
import HandleWire
import ServiceWire

## Subprocess execution and piped streaming from background worker tasks.
##
## **When to use:** Run external executables or packaged helper tools without
## invoking a shell, capturing output or streaming stdout/stderr line by line.
## **Where to start:** Add `Grants.cmd` and `Grants.workers` to `grants`, then
## build commands with `Cmd.new` or `Cmd.asset` and run them via `output!` or
## `spawn!`.
##
## **What the grant means.** An app that lists `Grants.cmd` in its
## `grants` configuration may run any program, with any arguments, as the
## user running the app. The platform does not confine it, and so every
## package the app depends on may run anything too. An app without the
## grant cannot start a process: every call answers `NotPermitted`, and the
## executable does not contain the code that could.
##
## Build a command with `new` (a program on the machine) or `asset` (one
## packaged with the app), add arguments and settings, then run it to the
## end with `output!` or start it with `spawn!`. Both run only in a worker
## task: a preparation and the page get `WrongContext`. A job that started
## a program is never run again from the start (see `Worker`).
##
## Arguments reach the program exactly as given: the platform quotes them.
## It never runs a shell, and it refuses to run a batch file (`.bat`,
## `.cmd`) directly, since `cmd.exe` reads its arguments by other rules: run
## `cmd.exe` yourself, with arguments you trust, if you need one.
Cmd := [].{

	## Why a program did not start or did not finish.
	##
	## - `NotPermitted`: the app did not register `Grants.cmd`.
	## - `WrongContext`: the caller is not a worker task.
	## - `NotFound`: no such program, or no such packaged file.
	## - `BatchFile`: the program is a batch file, which the platform does not
	##   run directly.
	## - `InvalidProgram`: the name cannot name a program (empty, or holding a
	##   NUL or a `"`).
	## - `InvalidArgument`: the argument at `index` holds a NUL.
	## - `FileArgument`: the file at `index` has no path of its own (a task
	##   built it) or is a slice of a file.
	## - `InvalidSetting`: the `cwd` or an `env` variable cannot be given to
	##   Windows.
	## - `TooManyProcesses`: the app runs as many programs as it may.
	## - `TooLarge`: `output!` collected more than `limit` bytes of one stream.
	## - `Unavailable`: Windows refused, with its error code (0 when there is
	##   none). In a spec, a simulated program with no fixture.
	RunError : [
		NotPermitted,
		WrongContext,
		NotFound,
		BatchFile,
		InvalidProgram,
		InvalidArgument({ index : U64 }),
		FileArgument({ index : U64 }),
		InvalidSetting,
		TooManyProcesses({ limit : U64 }),
		TooLarge({ limit : U64 }),
		Unavailable(U32),
	]

	## Why reading from, writing to or waiting on a process failed:
	## `Closed` when the process is not this job's to use (it was sent
	## away) or its input is closed; `WrongContext` outside a worker task;
	## `Unavailable` when Windows refused, with its error code.
	IoError : [Closed, WrongContext, Unavailable(U32)]

	## A line of output that was not UTF-8, or an `IoError`.
	LineError : [BadUtf8, Closed, WrongContext, Unavailable(U32)]

	## What `output!` collected: the exit code and both streams.
	Output : { exit_code : I32, stdout : List(U8), stderr : List(U8) }

	## A program to run, with its arguments and settings. Building one does
	## nothing; `output!` and `spawn!` run it.
	Command :: {
		program : [Named(Str), Packaged(Str)],
		arguments : List([Text(Str), Asset(Str), Held(FileInternal.File)]),
		folder : [Inherit, In(Str)],
		variables : List((Str, Str)),
		errors : [Pipe, Discard, MergeStdout],
	}.{

		## Add arguments, each passed to the program exactly as written.
		args : Command, List(Str) -> Command
		args = |command, more| { ..command, arguments: command.arguments.concat(more.map(|text| Text(text))) }

		## Add the real path of a file packaged with the app, by its name
		## in the app's asset catalog.
		arg_asset : Command, Str -> Command
		arg_asset = |command, name| { ..command, arguments: command.arguments.append(Asset(name)) }

		## Add the path of a file the task holds. A path gives the program
		## the whole file, by name. A file a task built has no path of its
		## own, and a slice is not a whole file: running the command answers
		## `FileArgument` for either.
		arg_file : Command, FileInternal.File -> Command
		arg_file = |command, file| { ..command, arguments: command.arguments.append(Held(file)) }

		## Run the program in `folder`. By default it runs in the app's
		## current folder.
		cwd : Command, Str -> Command
		cwd = |command, folder| { ..command, folder: In(folder) }

		## Set one environment variable for the program, on top of the
		## environment the app started with, which it keeps (`PATH` and
		## `SystemRoot` included). Names are matched as Windows does,
		## ignoring case.
		env : Command, Str, Str -> Command
		env = |command, name, value| { ..command, variables: command.variables.append((name, value)) }

		## What happens to the program's error output: kept in its own
		## stream (`Pipe`, the default), thrown away (`Discard`), or merged
		## into its standard output (`MergeStdout`). See `spawn!` for buffer
		## backpressure details.
		stderr : Command, [Pipe, Discard, MergeStdout] -> Command
		stderr = |command, errors| { ..command, errors }

		## Run the program to its end and collect its exit code and output.
		## Its input is empty. Each stream may hold up to 16 MiB; past that
		## the program is ended and the answer is `TooLarge`. The answer
		## comes when the program has exited and both streams have closed:
		## a program that leaves a child of its own holding them open keeps
		## `output!` waiting until that child ends too.
		output! : Command => Try(Output, RunError)
		output! = |command| {
			answer = CmdHost.output!(encode(command))
			read_output(answer, command.arguments.len())
		}

		## Start the program and answer a `Process` to talk to it while it
		## runs.
		##
		## The host reads both of its output streams whether or not the task
		## does, into a buffer for each that holds up to 1 MiB. When a buffer
		## is full the program waits until the task reads. A task reading
		## only stdout, of a program that writes more than that to stderr,
		## would wait forever, and so would the program: give such a program
		## `stderr(Discard)` or `stderr(MergeStdout)`. A task stopped while it
		## waits still ends promptly, and so does the program.
		spawn! : Command => Try(Process, RunError)
		spawn! = |command| {
			handle = EngineHost.handle_from_box(CmdHost.mint!())
			answer = CmdHost.spawn!(handle.token(), encode(command))
			read_spawned(answer, handle, command.arguments.len())
		}
	}

	## A running program a task started with `spawn!`. It is an exclusive
	## host-owned handle (like `Tcp.Connection`): a task may return it in
	## its answer, the page may keep it in state, and a later task may be
	## sent it to keep talking to the program. It moves with each send, so
	## the sender's copy answers `Closed` afterwards. Dropping the last
	## reference to it ends it and everything it started; so does the end of
	## the job that holds it.
	Process :: { handle : EngineHost.HostHandle }.{

		## The program's standard output, in chunks as it arrives. The
		## stream ends when the program closes it, normally when it exits.
		stdout : Process -> Stream(Try(List(U8), IoError))
		stdout = |process| chunks(process, 0)

		## The program's standard output, line by line, without the line
		## ending (`\n` or `\r\n`). A last line without one is still a line.
		stdout_lines : Process -> Stream(Try(Str, LineError))
		stdout_lines = |process| Stream.custom({ pending: [], ended: Bool.False }, Err(Unknown), |state| next_line!(process, state))

		## The program's error output, in chunks as it arrives: empty with
		## `stderr(Discard)` or `stderr(MergeStdout)`.
		stderr : Process -> Stream(Try(List(U8), IoError))
		stderr = |process| chunks(process, 1)

		## Write `bytes` to the program's input, waiting until it has taken
		## them all. `Closed` once the input is closed or the program
		## stopped reading.
		write! : Process, List(U8) => Try({}, IoError)
		write! = |process, bytes| match CmdHost.write!(process.handle.token(), bytes) {
			[] => Ok({})
			answer => Err(io_error(answer, "Process.write!"))
		}

		## Close the program's input: it reads the end of it.
		close_input! : Process => Try({}, [WrongContext])
		close_input! = |process| read_control(CmdHost.close_input!(process.handle.token()), "Process.close_input!")

		## Wait for the program to exit and answer its exit code. Programs it
		## started may still be running.
		wait! : Process => Try(I32, IoError)
		wait! = |process| read_exit(CmdHost.wait!(process.handle.token()))

		## End the program and everything it started, without waiting. Its
		## exit code is then 1.
		kill! : Process => Try({}, [WrongContext])
		kill! = |process| read_control(CmdHost.kill!(process.handle.token()), "Process.kill!")

		encoder_for : encoding -> (Process, state -> Try(state, err))
			where [encoding.encode_handle : encoding, { attachment : HandleWire.Attachment, metadata : List(WireCodec.Field) }, state -> Try(state, err)]
		encoder_for = |encoding| {
			Encoding : encoding
			|process, encoder_state| Encoding.encode_handle(encoding, { attachment: HandleWire.attach(process.handle, []), metadata: [] }, encoder_state)
		}

		parser_for : encoding -> (state -> Try({ value : Process, rest : state }, err))
			where [encoding.parse_handle : encoding, { fields : List(WireCodec.FieldKind), state : state } -> Try({ value : { attachment : HandleWire.Attachment, metadata : List(WireCodec.Field) }, rest : state }, err), encoding.invalid_value : encoding, state -> err]
		parser_for = |encoding| {
			Encoding : encoding
			|parser_state| {
				{ value: { attachment, metadata: _ }, rest } = Encoding.parse_handle(encoding, { fields: [], state: parser_state })?
				{ handle, reach: _ } = HandleWire.take(attachment, process_kind) ? |_| Encoding.invalid_value(encoding, rest)
				Ok({ value: { handle }, rest })
			}
		}

		## The same process.
		is_eq : Process, Process -> Bool
		is_eq = |a, b| a.handle.is_eq(b.handle)
	}

	## A program on the machine: a path, or a name found in the folders of
	## the app's `PATH` as it started, trying the name and then the name with
	## `.exe`.
	new : Str -> Command
	new = |program| fresh(Named(program))

	## A program packaged with the app, by its name in the app's asset
	## catalog.
	asset : Str -> Command
	asset = |name| fresh(Packaged(name))
}

## The process handle kind (`docs/allocations.adoc`, token bits 16-23).
process_kind : U8
process_kind = 40

## The most bytes one read of a stream asks for.
read_chunk : U64
read_chunk = 65_536

fresh : [Named(Str), Packaged(Str)] -> Cmd.Command
fresh = |program| { program, arguments: [], folder: Inherit, variables: [], errors: Pipe }

## The command as `host_cmd::request` reads it.
encode : Cmd.Command -> List(U8)
encode = |command| {
	head = match command.program {
		Named(name) => ServiceWire.put_str([0], name)
		Packaged(name) => ServiceWire.put_str([1], name)
	}
	with_args = command.arguments.fold(ServiceWire.put_u32(head, command.arguments.len().to_u32_wrap()), put_arg)
	with_folder = match command.folder {
		Inherit => with_args.append(0)
		In(folder) => ServiceWire.put_str(with_args.append(1), folder)
	}
	with_env = command.variables.fold(
		ServiceWire.put_u32(with_folder, command.variables.len().to_u32_wrap()),
		|bytes, (name, value)| ServiceWire.put_str(ServiceWire.put_str(bytes, name), value),
	)
	errors : U8
	errors = match command.errors {
		Pipe => 0
		Discard => 1
		MergeStdout => 2
	}
	with_env.append(errors)
}

put_arg : List(U8), [Text(Str), Asset(Str), Held(FileInternal.File)] -> List(U8)
put_arg = |bytes, arg| match arg {
	Text(text) => ServiceWire.put_str(bytes.append(0), text)
	Asset(name) => ServiceWire.put_str(bytes.append(1), name)
	Held(file) => {
		at = FileInternal.file_ref(file)
		size = FileInternal.file_parts(file).size
		[at.token, at.start, at.len, size].fold(bytes.append(2), ServiceWire.put_u64)
	}
}

u32_at : List(U8), U64 -> U32
u32_at = |bytes, at| ServiceWire.get_u32(bytes, at) ?? crash "contract: a short Cmd answer"

## A failure a launch answered. The index an argument failure names is
## checked against the command's argument count.
run_error : List(U8), U64, Str -> Cmd.RunError
run_error = |answer, count, what| match answer {
	[112] => NotFound
	[113] => BatchFile
	[114] => InvalidProgram
	[115, .. as rest] if rest.len() == 4 and u32_at(rest, 0).to_u64() < count => InvalidArgument({ index: u32_at(rest, 0).to_u64() })
	[116, .. as rest] if rest.len() == 8 => TooManyProcesses({ limit: ServiceWire.get_u64(rest, 0) ?? 0 })
	[117, .. as rest] if rest.len() == 8 => TooLarge({ limit: ServiceWire.get_u64(rest, 0) ?? 0 })
	[118, .. as rest] if rest.len() == 4 => Unavailable(u32_at(rest, 0))
	[118] => Unavailable(0)
	[119, .. as rest] if rest.len() == 4 and u32_at(rest, 0).to_u64() < count => FileArgument({ index: u32_at(rest, 0).to_u64() })
	[120] => InvalidSetting
	[code] if code >= 160 and code <= 175 => Unavailable(code.to_u32())
	[253] => NotPermitted
	[254] => WrongContext
	_ => crash "contract: ${what} received an unrelated answer"
}

## A failure a running process answered.
io_error : List(U8), Str -> Cmd.IoError
io_error = |answer, what| match answer {
	[48] => Closed
	[118, .. as rest] if rest.len() == 4 => Unavailable(u32_at(rest, 0))
	[118] => Unavailable(0)
	[code] if code >= 160 and code <= 175 => Unavailable(code.to_u32())
	[254] => WrongContext
	_ => crash "contract: ${what} received an unrelated answer"
}

## Answer of a fire-and-forget control call (`close_input!`, `kill!`): an
## empty answer, a dead handle (`48`), a simulation mismatch (`160..175`,
## which has already failed the spec), or `WrongContext`.
read_control : List(U8), Str -> Try({}, [WrongContext])
read_control = |answer, what| match answer {
	[] | [48] => Ok({})
	[code] if code >= 160 and code <= 175 => Ok({})
	[254] => Err(WrongContext)
	_ => crash "contract: ${what} received an unrelated answer"
}

read_output : List(U8), U64 -> Try(Cmd.Output, Cmd.RunError)
read_output = |answer, count| match answer {
	[0, .. as rest] if rest.len() >= 8 => {
		out_len = u32_at(rest, 4).to_u64()
		if out_len > rest.len() - 8 {
			crash "contract: Cmd.output! received a short answer"
		}
		Ok({ exit_code: u32_at(rest, 0).to_i32_wrap(), stdout: rest.sublist({ start: 8, len: out_len }), stderr: rest.drop_first(8 + out_len) })
	}
	_ => Err(run_error(answer, count, "Cmd.output!"))
}

read_spawned : List(U8), EngineHost.HostHandle, U64 -> Try(Cmd.Process, Cmd.RunError)
read_spawned = |answer, handle, count| match answer {
	[] => Ok(Cmd.Process.{ handle })
	_ => Err(run_error(answer, count, "Cmd.spawn!"))
}

read_exit : List(U8) -> Try(I32, Cmd.IoError)
read_exit = |answer| match answer {
	[0, .. as rest] if rest.len() == 4 => Ok(u32_at(rest, 0).to_i32_wrap())
	_ => Err(io_error(answer, "Process.wait!"))
}

## One read of a stream: some bytes, its end, or a failure.
read_chunk_answer : List(U8), Str -> [Bytes(List(U8)), End, Failed(Cmd.IoError)]
read_chunk_answer = |answer, what| match answer {
	[0, .. as bytes] => Bytes(bytes)
	[1] => End
	_ => Failed(io_error(answer, what))
}

chunks : Cmd.Process, U64 -> Stream(Try(List(U8), Cmd.IoError))
chunks = |process, stream| Stream.custom(
	Bool.False,
	Err(Unknown),
	|finished| {
		if finished {
			return Err(NoMore)
		}
		what = if (stream == 1) "Process.stderr" else "Process.stdout"
		match read_chunk_answer(CmdHost.read!(process.handle.token(), stream, read_chunk), what) {
			Bytes(bytes) => Ok((Ok(bytes), Bool.False))
			End => Err(NoMore)
			Failed(error) => Ok((Err(error), Bool.True))
		}
	},
)

## The next line of stdout: split what is buffered, or read more.
next_line! : Cmd.Process, { pending : List(U8), ended : Bool } => Try((Try(Str, Cmd.LineError), { pending : List(U8), ended : Bool }), [NoMore])
next_line! = |process, { pending, ended }| match split_line(pending, ended) {
	Line(line, rest) => Ok((line, { pending: rest, ended }))
	Finished => Err(NoMore)
	More =>
		match read_chunk_answer(CmdHost.read!(process.handle.token(), 0, read_chunk), "Process.stdout_lines") {
			Bytes(bytes) => next_line!(process, { pending: pending.concat(bytes), ended })
			End => next_line!(process, { pending, ended: Bool.True })
			Failed(error) => Ok((Err(widen(error)), { pending: [], ended: Bool.True }))
		}
}

widen : Cmd.IoError -> Cmd.LineError
widen = |error| match error {
	Closed => Closed
	WrongContext => WrongContext
	Unavailable(code) => Unavailable(code)
}

## A complete line at the front of `pending`, and what follows it; once the
## stream ended, what is left is the last line.
split_line : List(U8), Bool -> [Line(Try(Str, Cmd.LineError), List(U8)), Finished, More]
split_line = |pending, ended| match pending.find_first_index(|byte| byte == '\n') {
	Ok(at) => Line(line_text(pending.sublist({ start: 0, len: at })), pending.drop_first(at + 1))
	Err(_) if ended and pending.is_empty() => Finished
	Err(_) if ended => Line(line_text(pending), [])
	Err(_) => More
}

line_text : List(U8) -> Try(Str, Cmd.LineError)
line_text = |bytes| {
	text = if (bytes.last() == Ok('\r')) bytes.drop_last(1) else bytes
	Str.from_utf8(text).map_err(|_| BadUtf8)
}

## The bytes `host_cmd::request`'s test pins for the same command.
expect {
	command = Cmd.asset("tool").args(["a b"]).env("K", "v").stderr(Discard)
	encode(command) == [1, 4, 0, 0, 0, 't', 'o', 'o', 'l', 1, 0, 0, 0, 0, 3, 0, 0, 0, 'a', ' ', 'b', 0, 1, 0, 0, 0, 1, 0, 0, 0, 'K', 1, 0, 0, 0, 'v', 1]
}

## A named program, a folder, a packaged argument and a held file encode in
## order; the file carries its token, range and whole size.
expect {
	file = match FileInternal.placed_file(FileInternal.held_file(EngineHost.handle_from_box(Box.box(0x1010005.U64))), { name: "a", mime: "", size: 9, start: 0, len: 9 }) {
		Ok(f) => f
		Err(_) => crash "a file"
	}
	command = Cmd.new("git").arg_asset("notes").arg_file(file).cwd("C:\\w").stderr(MergeStdout)
	expected = [0.U8, 3, 0, 0, 0, 'g', 'i', 't', 2, 0, 0, 0, 1, 5, 0, 0, 0, 'n', 'o', 't', 'e', 's', 2]
		.concat([5, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0, 0])
		.concat([1, 4, 0, 0, 0, 'C', ':', '\\', 'w', 0, 0, 0, 0, 2])
	encode(command) == expected
}

## Every launch failure decodes to its case; an index past the arguments
## and an unknown code are contract errors (not tested: they crash).
expect {
	failures = [
		[112],
		[113],
		[114],
		ServiceWire.put_u32([115], 1),
		ServiceWire.put_u64([116], 1024),
		ServiceWire.put_u64([117], 16),
		ServiceWire.put_u32([118], 5),
		[118],
		ServiceWire.put_u32([119], 0),
		[120],
		[160],
		[175],
		[253],
		[254],
	]
	failures.map(|answer| run_error(answer, 2, "test"))
		== [
			NotFound,
			BatchFile,
			InvalidProgram,
			InvalidArgument({ index: 1 }),
			TooManyProcesses({ limit: 1024 }),
			TooLarge({ limit: 16 }),
			Unavailable(5),
			Unavailable(0),
			FileArgument({ index: 0 }),
			InvalidSetting,
			Unavailable(160),
			Unavailable(175),
			NotPermitted,
			WrongContext,
		]
}

## `output!`'s answer splits into the exit code and the two streams; a
## negative exit code survives the trip.
expect {
	answer = ServiceWire.put_u32(ServiceWire.put_u32([0], 0xFFFF_FFFF), 2).concat(['o', 'k', 'e'])
	read_output(answer, 0) == Ok({ exit_code: -1, stdout: ['o', 'k'], stderr: ['e'] })
		and read_output([253], 0) == Err(NotPermitted)
}

## A running process's answers: an exit code, `Closed`, Windows' error,
## simulation mismatches, `WrongContext`, and control calls.
expect {
	read_exit(ServiceWire.put_u32([0], 3)) == Ok(3)
		and read_exit([48]) == Err(Closed)
		and read_exit(ServiceWire.put_u32([118], 6)) == Err(Unavailable(6))
		and read_exit([162]) == Err(Unavailable(162))
		and read_exit([254]) == Err(WrongContext)
		and read_chunk_answer([0, 7], "test") == Bytes([7])
		and read_chunk_answer([1], "test") == End
		and read_chunk_answer([162], "test") == Failed(Unavailable(162))
		and read_control([], "test") == Ok({})
		and read_control([48], "test") == Ok({})
		and read_control([162], "test") == Ok({})
		and read_control([254], "test") == Err(WrongContext)
}

## Lines split on `\n`, drop a `\r` before it, keep a last line without
## one, and report bytes that are not UTF-8.
expect {
	split_line(['a', '\r', '\n', 'b'], Bool.False) == Line(Ok("a"), ['b'])
		and split_line(['b'], Bool.False) == More
		and split_line(['b'], Bool.True) == Line(Ok("b"), [])
		and split_line([], Bool.True) == Finished
		and split_line([0xFF, '\n'], Bool.False) == Line(Err(BadUtf8), [])
}
