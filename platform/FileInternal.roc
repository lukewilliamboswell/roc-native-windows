import engine.Engine
import engine.EngineHost
import engine.WireCodec
import ServiceWire

## Windows file handles, worker file builders, and their request/answer boundary.
FileInternal := [].{

	## An immutable handle to a file given to the app, or a byte range of one.
	## A file carries its display name, media type and size. Its bytes stay
	## outside the UI heap until a read asks for them. Keep it as long as it is
	## needed: its handle is released with its last reference.
	File :: { blob : EngineHost.HostHandle, name : Str, mime : Str, size : U64, start : U64, len : U64, reach : Reach }.{

		## The file's leaf display name, without a directory path.
		name : File -> Str
		name = |file| file.name

		## The file's media type, or `""` when unknown.
		mime : File -> Str
		mime = |file| file.mime

		## How many bytes this file or range holds.
		size : File -> U64
		size = |file| file.len

		## The byte range relative to this file. An outside range answers
		## `Err(OutsideFile)`.
		slice : File, { start : U64, len : U64 } -> Try(File, [OutsideFile])
		slice = |file, { start, len }|
			if start > file.len or len > file.len - start {
				Err(OutsideFile)
			} else {
				Ok({ ..file, start: file.start + start, len })
			}

		## Cover the file with consecutive read spans of at most `chunk`
		## bytes. A zero chunk answers `Err(ZeroChunk)`.
		spans : File, U64 -> Try(List({ start : U64, len : U64 }), [ZeroChunk])
		spans = |file, chunk| {
			if chunk == 0 {
				return Err(ZeroChunk)
			}
			var $spans = []
			var $at = 0.U64
			while $at < file.len {
				len = (file.len - $at).min(chunk)
				$spans = $spans.append({ start: $at, len })
				$at = $at + len
			}
			Ok($spans)
		}

		## Equal files share the same host handle, byte range and name.
		is_eq : File, File -> Bool
		is_eq = |a, b| a.start == b.start and a.len == b.len and a.name == b.name and a.blob.is_eq(b.blob)

		## The file's name and size in diagnostic output.
		to_inspect : File -> Str
		to_inspect = |file| "File(${Str.inspect(file.name)}, ${file.len.to_str()} bytes)"

		## Export this file or range through Windows Save As under its own name
		## or an explicit name. The command is complete when handed off.
		download : File, DownloadProps -> Engine.Command
		download = |file, DownloadProps.({ name: choice })| {
			chosen = match choice {
				Same => file.name
				Named(text) => text
			}
			EngineHost.service_command({
				kind: FileInternal.download_kind,
				payload: ServiceWire.put_str(put_range([], file), chosen),
				handles: [file.blob],
			})
		}

		## Use the file's name, or give the exported file a new leaf name.
		DownloadProps := { name : [Same, Named(Str)] ?? Same }

		## Read this file's bytes into memory, under the request and host limits.
		## A file the host cannot read answers `Unreadable`. Disposal cancels the request.
		read_bytes : File, ReadProps -> Engine.Ask(List(U8), FileError)
		read_bytes = |file, ReadProps.({ max_bytes })| ask_file(
			file,
			{
				kind: 11,
				payload: ServiceWire.put_u64(put_range([1], file), max_bytes),
				read: file_answer(16, |bytes| Ok(bytes)),
			},
		)

		## As `read_bytes`, interpreting the file as UTF-8. An invalid sequence
		## answers `InvalidUtf8`. A byte-order mark is kept.
		read_utf8 : File, ReadProps -> Engine.Ask(Str, FileError)
		read_utf8 = |file, ReadProps.({ max_bytes })| ask_file(
			file,
			{
				kind: 11,
				payload: ServiceWire.put_u64(put_range([2], file), max_bytes),
				read: file_answer(17, |bytes| Str.from_utf8(bytes).map_err(|_| InvalidUtf8)),
			},
		)

		## Ask the host for a 32-byte SHA-256 digest without copying the file
		## into the UI heap.
		sha256 : File -> Engine.Ask(List(U8), FileError)
		sha256 = |file| ask_file(
			file,
			{
				kind: 13,
				payload: put_range([1], file),
				read: file_answer(18, |bytes| if (bytes.len() == 32) Ok(bytes) else bad_answer("SHA-256 needs 32 bytes")),
			},
		)

		## Object URLs are unavailable on native Windows (`Err(Unavailable)`).
		object_url : File -> Engine.Ask(Str, FileError)
		object_url = |file| ask_file(
			file,
			{
				kind: 14,
				payload: put_range([], file),
				read: file_answer(19, |bytes| Ok(Str.from_utf8(bytes) ?? bad_answer("an object URL must be UTF-8"))),
			},
		)

		## Read a checked range of this file in a worker job. Output bytes
		## belong to the job. The range must lie within the file or range, and
		## a stale file answers `Unreadable`.
		read! : File, { start : U64, len : U64 } => Try(List(U8), [Unreadable, OutsideFile])
		read! = |file, { start, len }|
			if start > file.len or len > file.len - start {
				Err(OutsideFile)
			} else {
				read_within!(file, start, len)
			}

		## In a worker job, read the whole file or its range as bytes.
		## For large files use `read!` in spans to bound working memory.
		contents! : File => Try(List(U8), [Unreadable])
		contents! = |file| read_within!(file, 0, file.len)

		## In a worker job, read and decode the file's bytes as UTF-8.
		## Invalid bytes answer `InvalidUtf8`. A byte-order mark is kept.
		contents_utf8! : File => Try(Str, [Unreadable, InvalidUtf8])
		contents_utf8! = |file| {
			bytes = File.contents!(file)?
			Str.from_utf8(bytes).map_err(|_| InvalidUtf8)
		}

		## Carry a file by its read handle across a worker boundary.
		encoder_for : encoding -> (File, state -> Try(state, err))
			where [encoding.encode_handle : encoding, { attachment : WireCodec.Attachment(Scope), metadata : List(WireCodec.Field) }, state -> Try(state, err)]
		encoder_for = |encoding| {
			Encoding : encoding
			|file, encoder_state| {
				attachment = FileInternal.wire_attachment(file)
				Encoding.encode_handle(encoding, { attachment, metadata: [Text(file.name), Text(file.mime), Number(file.size), Number(file.start), Number(file.len)] }, encoder_state)
			}
		}

		## Decode the original file's metadata and validate its exact range.
		parser_for : encoding -> (state -> Try({ value : File, rest : state }, err))
			where [encoding.parse_handle : encoding, { fields : List(WireCodec.FieldKind), state : state } -> Try({ value : { attachment : WireCodec.Attachment(Scope), metadata : List(WireCodec.Field) }, rest : state }, err), encoding.invalid_value : encoding, state -> err]
		parser_for = |encoding| {
			Encoding : encoding
			|parser_state| {
				{ value: { attachment, metadata }, rest } = Encoding.parse_handle(encoding, { fields: [Text, Text, Number, Number, Number], state: parser_state })?
				match metadata {
					[Text(filename), Text(media_type), Number(total), Number(start), Number(len)] => {
						file = FileInternal.placed_file(FileInternal.attachment_file(attachment), { name: filename, mime: media_type, size: total, start, len }) ? |_| Encoding.invalid_value(encoding, rest)
						Ok({ value: file, rest })
					}
					_ => Err(Encoding.invalid_value(encoding, rest))
				}
			}
		}
	}

	## A file a task's job is writing (`Files.build!`): private to the job,
	## which appends to it and then finishes it into an immutable [File].
	Builder :: { handle : Box(U64), name : Str, mime : Str, effects : JobEffects }.{

		## Append a copy of `bytes`. `TooLarge` when the bytes this job has
		## appended to its builders would exceed the host's output budget.
		append! : Builder, List(U8) => Try({}, [TooLarge])
		append! = |b, bytes| match (b.effects.append!)(Box.unbox(b.handle), bytes) {
			0 => Ok({})
			1 => Err(TooLarge)
			status => builder_refused(b, "append!", status)
		}

		## Append a file the job holds, or a range of one. A builder holds at
		## most 64 MiB; an append past that faults the job.
		append_file! : Builder, File => {}
		append_file! = |b, f| {
			{ start, len, blob, .. } = f
			token = blob.token()
			match (b.effects.append_file!)(Box.unbox(b.handle), token, start, len) {
				0 => {}
				status => builder_refused(b, "append_file!", status)
			}
		}

		## Finish the builder into an immutable file holding everything
		## appended, in order. Finishing twice is a contract error.
		finish! : Builder => File
		finish! = |b| {
			handle = (b.effects.mint!)()
			token = Box.unbox(handle)
			match (b.effects.finish!)(Box.unbox(b.handle), token) {
				0 => {}
				status => builder_refused(b, "finish!", status)
			}
			size = (b.effects.size!)(token)
			{ blob: EngineHost.handle_from_box(handle), name: b.name, mime: b.mime, size, start: 0, len: size, reach: InJob(b.effects) }
		}
	}

	## How a task's [Builder] starts: the new file's `name`, its media `mime`
	## type (`Auto` or explicit), and what it starts with (`Empty` or `From(file)`).
	BuildProps := { name : Str, mime : [Auto, Mime(Str)] ?? Auto, start_from : [Empty, From(File)] ?? Empty }

	## Open a builder with the job's hosted effects.
	open_builder! : JobEffects, BuildProps => Builder
	open_builder! = |effects, props| {
		{ name: called, mime: wanted, start_from } = props
		type = match (wanted, start_from) {
			(Mime(m), _) => m
			(Auto, From(source)) => source.mime
			(Auto, Empty) => ""
		}
		handle = (effects.mint!)()
		token = Box.unbox(handle)
		status = match start_from {
			Empty => (effects.open!)(token, called.to_utf8(), type.to_utf8(), 0, 0, 0)
			From(source) => {
				{ start, len, blob, .. } = source
				from = blob.token()
				(effects.open!)(token, called.to_utf8(), type.to_utf8(), from, start, len)
			}
		}
		if status == 1 {
			crash "resource: Files.build! of \"${called}\" starts from more than a builder holds (64 MiB)"
		}
		if status != 0 {
			crash "internal: the host could not open a builder (status ${status.to_str()})"
		}
		{ handle, name: called, mime: type, effects }
	}

	## File operation errors, taken as values by the app or worker task.
	## `Unavailable`: Windows could not supply the result. `Refused`: the
	## request was not admitted or the host could not run it.
	FileError : [Unreadable, TooLarge, InvalidUtf8, Unavailable, Refused, OutsideFile]

	## Caps the bytes a read accepts, independent of the host ceiling.
	ReadProps := { max_bytes : U64 ?? 8388608 }

	## Files received by a file picker or drop, plus the number that could not
	## fit in the instance's handle table.
	Received : { files : List(File), refused : U64 }

	## Listen for files arriving from a file picker, folder picker, or Explorer drop.
	on_files : [Change, Drop, Paste], Engine.HandlerOf(ctx, Received) -> Engine.Attr(ctx)
	on_files = |event, handler| {
		name : Engine.EventType
		name = match event {
			Change => "change"
			Drop => "drop"
			Paste => "paste"
		}
		EngineHost.on_handles({ event: name, kind: FileInternal.event_kind, policy: { prevent: False, stop: False }, decode: decode_files }, handler)
	}

	## The hosted operations a worker's files and builders carry by value.
	JobEffects : {
		read! : U64, U64, U64 => List(U8),
		size! : U64 => U64,
		mint! : () => Box(U64),
		open! : U64, List(U8), List(U8), U64, U64, U64 => U8,
		append! : U64, List(U8) => U8,
		append_file! : U64, U64, U64, U64 => U8,
		finish! : U64, U64 => U8,
	}

	## The attachment scope preserves the receiving instance's authority and metadata.
	Scope :: ScopeData

	## Metadata a wire attachment carries separately from its host handle.
	ScopeData : { name : Str, mime : Str, size : U64, start : U64, len : U64, reach : Reach }

	## Reconstruct a file from a worker wire attachment.
	attachment_file : WireCodec.Attachment(Scope) -> File
	attachment_file = |attachment| {
		{ handle, scope: Scope.({ name, mime, size, start, len, reach }) } = WireCodec.attachment_data(attachment)
		File.{ blob: handle, name, mime, size, start, len, reach }
	}

	## Package a file's handle and metadata for a worker wire codec.
	wire_attachment : File -> WireCodec.Attachment(Scope)
	wire_attachment = |file| WireCodec.hold_attachment({
		handle: file.blob,
		scope: Scope.({ name: file.name, mime: file.mime, size: file.size, start: file.start, len: file.len, reach: file.reach }),
	})

	## Take a file handle staged by the host with checked metadata.
	blob_snapshot : EngineHost.HostHandle, { name : Str, mime : Str, size : U64 } -> File
	blob_snapshot = |blob, { name, mime, size }|
		File.{ blob, name, mime, size, start: 0, len: size, reach: OnHost }

	## Attach the job's effects to boxes minted in the worker instance.
	job_files : List(Box(U64)), JobEffects -> List(File)
	job_files = |handles, effects| handles.map(|handle| { ..FileInternal.held_file(handle), reach: InJob(effects) })

	## An instance's freshly minted file handle. The decoder supplies metadata.
	held_file : Box(U64) -> File
	held_file = |handle| { blob: EngineHost.handle_from_box(handle), name: "", mime: "", size: 0, start: 0, len: 0, reach: OnHost }

	## Fill a receiving file handle with metadata decoded from a payload.
	placed_file : File, { name : Str, mime : Str, size : U64, start : U64, len : U64 } -> Try(File, [Malformed])
	placed_file = |source, { name, mime, size, start, len }|
		if FileInternal.handle_kind(source.blob) != 1 or start > size or len > size - start {
			Err(Malformed)
		} else {
			Ok({ ..source, name, mime, size, start, len })
		}

	## The file facts carried alongside a handle.
	file_parts : File -> { name : Str, mime : Str, size : U64, start : U64, len : U64 }
	file_parts = |file| { name: file.name, mime: file.mime, size: file.size, start: file.start, len: file.len }

	## Resolve the handle and its range for a host service request.
	file_ref : File -> { token : U64, start : U64, len : U64 }
	file_ref = |file| { token: file.blob.token(), start: file.start, len: file.len }

	## Transfer a file's host handle into a service request or command.
	blob_handle : File -> EngineHost.HostHandle
	blob_handle = |file| file.blob

	## Decode worker answer file metadata and handles, followed by task output bytes.
	decode_worker_answer : List(U8), List(EngineHost.HostHandle) -> Try({ output : List(U8), files : List(File) }, Str)
	decode_worker_answer = |bytes, handles| {
		count = get_u32({ bytes, offset: 0 })?
		if count.value.to_u64() != handles.len() or handles.len() > 16 {
			return Err("worker answer's file count does not match its handles")
		}
		var $rest = count.rest
		var $files = []
		for blob in handles {
			decoded = decode_snapshot($rest, blob)?
			$rest = decoded.rest
			$files = $files.append(decoded.file)
		}
		Ok({ output: bytes.drop_first($rest.offset), files: $files })
	}

	## Decode a counted list of file snapshots (`count:u32 (size:u64 name:str mime:str)*count`)
	## with matching host handles and no trailing bytes.
	decode_snapshot_list : List(U8), List(EngineHost.HostHandle) -> Try(List(File), Str)
	decode_snapshot_list = |bytes, handles| {
		count = get_u32({ bytes, offset: 0 })?
		if count.value.to_u64() != handles.len() {
			return Err("file snapshot count does not match handles")
		}
		var $rest = count.rest
		var $files = []
		for blob in handles {
			decoded = decode_snapshot($rest, blob)?
			$rest = decoded.rest
			$files = $files.append(decoded.file)
		}
		finish($rest)?
		Ok($files)
	}

	## Decode a single file snapshot (`size:u64 name:str mime:str`) with its handle
	## and no trailing bytes.
	decode_single_snapshot : List(U8), EngineHost.HostHandle -> Try(File, Str)
	decode_single_snapshot = |bytes, blob| {
		decoded = decode_snapshot({ bytes, offset: 0 }, blob)?
		finish(decoded.rest)?
		Ok(decoded.file)
	}

	## Decode a file-selection payload (`count:u32 refused:u32 (size:u64 name:str mime:str)*count`)
	## with matching host handles and no trailing bytes.
	decode_received : List(U8), List(EngineHost.HostHandle) -> Try(Received, Str)
	decode_received = decode_files

	## Listener payload kind for files delivered by a native picker or drop event.
	event_kind : U8
	event_kind = 2

	## Command kind for exporting a file or range via Windows Save As.
	download_kind : U16
	download_kind = 63

	## Decode a handle's heap kind (bits 16–23).
	handle_kind : EngineHost.HostHandle -> U8
	handle_kind = |handle| handle.token().shr_zf_wrap(16).to_u8_wrap()
}

Reach : [OnHost, InJob(FileInternal.JobEffects)]

ask_file : FileInternal.File, { kind : U16, payload : List(U8), read : EngineHost.ServiceOutcome -> Try(value, FileInternal.FileError) } -> Engine.Ask(value, FileInternal.FileError)
ask_file = |file, { kind, payload, read }| EngineHost.service_ask(
	{
		kind,
		payload,
		handles: [file.blob],
		policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
		local_refusal: None,
	},
	read,
)

Cursor : { bytes : List(U8), offset : U64 }

put_range : List(U8), FileInternal.File -> List(U8)
put_range = |out, file| ServiceWire.put_u64(ServiceWire.put_u64(out, file.start), file.len)

take : Cursor, U64 -> Try({ part : List(U8), rest : Cursor }, Str)
take = |cursor, count| {
	if cursor.offset > cursor.bytes.len() or count > cursor.bytes.len() - cursor.offset {
		return Err("truncated file record")
	}
	Ok({
		part: cursor.bytes.sublist({ start: cursor.offset, len: count }),
		rest: { ..cursor, offset: cursor.offset + count },
	})
}

get_u32 : Cursor -> Try({ value : U32, rest : Cursor }, Str)
get_u32 = |cursor| match cursor.bytes.drop_first(cursor.offset) {
	[a, b, c, d, ..] => {
		value = a.to_u32() + b.to_u32().shl_wrap(8) + c.to_u32().shl_wrap(16) + d.to_u32().shl_wrap(24)
		Ok({ value, rest: { ..cursor, offset: cursor.offset + 4 } })
	}
	_ => Err("truncated file record")
}

get_u64 : Cursor -> Try({ value : U64, rest : Cursor }, Str)
get_u64 = |cursor| {
	low = get_u32(cursor)?
	high = get_u32(low.rest)?
	Ok({ value: low.value.to_u64() + high.value.to_u64().shl_wrap(32), rest: high.rest })
}

get_text : Cursor -> Try({ value : Str, rest : Cursor }, Str)
get_text = |cursor| {
	length = get_u32(cursor)?
	piece = take(length.rest, length.value.to_u64())?
	value = Str.from_utf8(piece.part) ? |_| "a file record contains invalid UTF-8"
	Ok({ value, rest: piece.rest })
}

finish : Cursor -> Try({}, Str)
finish = |cursor| if (cursor.offset == cursor.bytes.len()) Ok({}) else Err("trailing bytes in a file record")

decode_files : List(U8), List(EngineHost.HostHandle) -> Try(FileInternal.Received, Str)
decode_files = |bytes, handles| {
	count = get_u32({ bytes, offset: 0 })?
	refused = get_u32(count.rest)?
	if count.value.to_u64() != handles.len() {
		return Err("file event's count does not match its handles")
	}
	var $rest = refused.rest
	var $files = []
	for handle in handles {
		row = decode_snapshot($rest, handle)?
		$rest = row.rest
		$files = $files.append(row.file)
	}
	finish($rest)?
	Ok({ files: $files, refused: refused.value.to_u64() })
}

decode_snapshot : Cursor, EngineHost.HostHandle -> Try({ file : FileInternal.File, rest : Cursor }, Str)
decode_snapshot = |cursor, blob| {
	if FileInternal.handle_kind(blob) != 1 {
		return Err("a file snapshot needs a file handle")
	}
	size = get_u64(cursor)?
	name = get_text(size.rest)?
	mime = get_text(name.rest)?
	Ok({
		file: FileInternal.blob_snapshot(blob, { name: name.value, mime: mime.value, size: size.value }),
		rest: mime.rest,
	})
}

bad_answer : Str -> value
bad_answer = |reason| crash "contract: file service result: ${reason}"

file_answer : U16, (List(U8) -> Try(value, FileInternal.FileError)) -> (EngineHost.ServiceOutcome -> Try(value, FileInternal.FileError))
file_answer = |expected, decode| |outcome| match outcome {
	Refused => Err(Refused)
	Answered({ tag: 13, payload: [1], handles: [] }) => Err(Unreadable)
	Answered({ tag: 13, payload: [2], handles: [] }) => Err(TooLarge)
	Answered({ tag: 13, payload: [3], handles: [] }) => Err(Unavailable)
	Answered({ tag: 13, payload: [4], handles: [] }) => Err(Refused)
	Answered({ tag, payload, handles: [] }) if tag == expected => decode(payload)
	_ => bad_answer("wrong outcome for a file read")
}

read_within! : FileInternal.File, U64, U64 => Try(List(U8), [Unreadable])
read_within! = |file, start, len| match file.reach {
	InJob(effects) => {
		bytes = (effects.read!)(file.blob.token(), file.start + start, len)
		if (bytes.len() == len) Ok(bytes) else Err(Unreadable)
	}
	OnHost => crash "contract: File.read! on \"${file.name}\" outside a worker job"
}

builder_refused : FileInternal.Builder, Str, U8 -> a
builder_refused = |b, what, status| {
	if status == 1 {
		crash "resource: Builder.${what} on \"${b.name}\" would take it past what a builder holds (64 MiB)"
	}
	if status == 3 {
		crash "contract: Builder.${what} on \"${b.name}\", a builder that outlived the call that opened it; a builder never leaves its job, so keep the file it finishes instead"
	}
	crash "contract: Builder.${what} on \"${b.name}\" after it was finished"
}

## A file's spans cover it in order, the last one shorter; a range's spans are
## relative to the range; a zero chunk and an out-of-bounds range are refused.
expect {
	file = |len| match FileInternal.placed_file(FileInternal.held_file(Box.box(16842752.U64)), { name: "log", mime: "", size: 10, start: 0, len }) {
		Ok(placed) => placed
		Err(Malformed) => crash "spans expect: the file lies within its size"
	}
	actual =
		\\ten by four: ${Str.inspect(file(10).spans(4))}
		\\ten by ten: ${Str.inspect(file(10).spans(10))}
		\\ten by twenty: ${Str.inspect(file(10).spans(20))}
		\\empty: ${Str.inspect(file(0).spans(4))}
		\\range: ${Str.inspect(file(10).slice({ start: 3, len: 5 }).map_ok(|range| range.spans(2)))}
		\\zero: ${Str.inspect(file(10).spans(0))}
		\\outside: ${Str.inspect(file(10).slice({ start: 8, len: 3 }).map_ok(|range| range.size()))}
	expected =
		\\ten by four: Ok([{ len: 4, start: 0 }, { len: 4, start: 4 }, { len: 2, start: 8 }])
		\\ten by ten: Ok([{ len: 10, start: 0 }])
		\\ten by twenty: Ok([{ len: 10, start: 0 }])
		\\empty: Ok([])
		\\range: Ok(Ok([{ len: 2, start: 0 }, { len: 2, start: 2 }, { len: 1, start: 4 }]))
		\\zero: Err(ZeroChunk)
		\\outside: Err(OutsideFile)
	actual == expected
}

## A file in a job carries the job's effects, and nothing else about it changes.
expect {
	effects : FileInternal.JobEffects
	effects = {
		read!: |_, _, len| List.repeat(7, len),
		size!: |_| 0,
		mint!: || Box.box(0),
		open!: |_, _, _, _, _, _| 0,
		append!: |_, _| 0,
		append_file!: |_, _, _, _| 0,
		finish!: |_, _| 0,
	}
	parts = { name: "a.txt", mime: "text/plain", size: 9, start: 2, len: 5 }
	in_job = FileInternal.placed_file(FileInternal.job_files([Box.box(16842755.U64)], effects).first() ?? crash "one file", parts) ?? crash "in range"
	on_host = FileInternal.placed_file(FileInternal.held_file(Box.box(16842755.U64)), parts) ?? crash "in range"
	actual = { equal: in_job == on_host, inspected: Str.inspect(in_job) == Str.inspect(on_host), wire: FileInternal.file_ref(in_job) == FileInternal.file_ref(on_host), parts: FileInternal.file_parts(in_job) == parts }
	actual == { equal: Bool.True, inspected: Bool.True, wire: Bool.True, parts: Bool.True }
}

## Snapshot list and single snapshot decoding validate handle kinds and exact length.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	bad_kind = EngineHost.handle_from_box(Box.box(0x1020001.U64))
	one = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 12), "note.txt"), "text/plain")
	list = ServiceWire.put_u32([], 1).concat(one)
	[
		FileInternal.decode_single_snapshot(one, blob).map_ok(|f| (f.name(), f.size())) == Ok(("note.txt", 12)),
		FileInternal.decode_single_snapshot(one, bad_kind).is_err(),
		FileInternal.decode_single_snapshot(one.append(0), blob).is_err(),
		FileInternal.decode_snapshot_list(list, [blob]).map_ok(|fs| fs.len()) == Ok(1),
		FileInternal.decode_snapshot_list(list, []).is_err(),
		FileInternal.decode_snapshot_list(list.append(0), [blob]).is_err(),
	] == List.repeat(True, 6)
}

## File task failures decode to their own result, a host refusal included.
expect {
	read = file_answer(16, |bytes| Ok(bytes))
	[1, 2, 3, 4].map(|code| read(Answered({ tag: 13, payload: [code], handles: [] })))
		== [Err(Unreadable), Err(TooLarge), Err(Unavailable), Err(Refused)]
		and read(Refused) == Err(Refused)
		and read(Answered({ tag: 16, payload: [7], handles: [] })) == Ok([7])
}
