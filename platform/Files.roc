import engine.EngineHost
import Effects
import Engine
import FileInternal
import ServiceWire

## Folder capabilities and worker file builders.
Files := [].{

	FolderSelection : [FolderChosen(Folder), FolderRefused(FolderFailure)]

	FolderFailure : [Unavailable]

	## Errors returned by scoped folder write operations.
	FolderWriteError : [NotFound, AlreadyExists, InvalidPath, AccessDenied, TooLarge, Unreadable, Unavailable, Refused]

	## Conflict policy when writing, copying, or renaming into a target path.
	ConflictPolicy : [Overwrite, FailIfExists]

	## A chosen directory. The display name omits the location.
	Folder :: { file : Engine.File }.{
		name : Folder -> Str
		name = |{ file }| file.name()

		## Request immediate ordinary files, in filename order, up to the limit.
		files : Folder, FolderFilesProps -> Engine.Ask(FolderListing, FolderFailure)
		files = |{ file }, props| {
			limit = props.limit.max(1).min(16)
			{ start, len, .. } = FileInternal.file_ref(file)
			payload = ServiceWire.put_u64(ServiceWire.put_u64([], start), len).append(limit)
			EngineHost.service_ask(
				{
					kind: folder_files_kind,
					payload,
					handles: [FileInternal.blob_handle(file)],
					policy: folder_service_policy,
					local_refusal: None,
				},
				read_folder_files,
			)
		}

		## Create nested subdirectories relative to this folder, returning a
		## capability to the final directory. Succeeds if the directory already exists.
		create_dir : Folder, Str -> Engine.Ask(Folder, FolderWriteError)
		create_dir = |{ file }, path| {
			{ start, len, .. } = FileInternal.file_ref(file)
			payload = ServiceWire.put_str(ServiceWire.put_u64(ServiceWire.put_u64([], start), len), path)
			EngineHost.service_ask(
				{
					kind: folder_create_dir_kind,
					payload,
					handles: [FileInternal.blob_handle(file)],
					policy: folder_service_policy,
					local_refusal: None,
				},
				read_created_dir,
			)
		}

		## Write up to 32 MiB of bytes to a relative path inside this folder.
		## Parent directories must already exist.
		write_bytes : Folder, WriteBytesProps -> Engine.Ask(Engine.File, FolderWriteError)
		write_bytes = |{ file }, props| {
			too_large = props.bytes.len() > max_inline_write_bytes
			payload = if too_large {
				[]
			} else {
				{ start, len, .. } = FileInternal.file_ref(file)
				head = ServiceWire.put_str(
					ServiceWire.put_u64(ServiceWire.put_u64([], start), len).append(conflict_byte(props.on_conflict)),
					props.path,
				)
				ServiceWire.put_u32(head, props.bytes.len().to_u32_wrap()).concat(props.bytes)
			}
			EngineHost.service_ask(
				{
					kind: folder_write_bytes_kind,
					payload,
					handles: [FileInternal.blob_handle(file)],
					policy: folder_service_policy,
					local_refusal: if (too_large) Refused([5]) else None,
				},
				read_written_file(65, 66),
			)
		}

		## Stream bytes directly from an existing file handle into a relative path
		## inside this folder without copying them into the UI heap.
		write_file : Folder, WriteFileProps -> Engine.Ask(Engine.File, FolderWriteError)
		write_file = |{ file }, props| {
			folder_ref = FileInternal.file_ref(file)
			source_ref = FileInternal.file_ref(props.source)
			head = ServiceWire.put_u64(
				ServiceWire.put_u64(
					ServiceWire.put_u64(ServiceWire.put_u64([], folder_ref.start), folder_ref.len),
					source_ref.start,
				),
				source_ref.len,
			).append(conflict_byte(props.on_conflict))
			payload = ServiceWire.put_str(head, props.path)
			EngineHost.service_ask(
				{
					kind: folder_write_file_kind,
					payload,
					handles: [FileInternal.blob_handle(file), FileInternal.blob_handle(props.source)],
					policy: folder_service_policy,
					local_refusal: None,
				},
				read_written_file(67, 68),
			)
		}

		## Copy an ordinary file from one relative path to another within this folder.
		copy_file : Folder, CopyFileProps -> Engine.Ask(Engine.File, FolderWriteError)
		copy_file = |{ file }, props| {
			{ start, len, .. } = FileInternal.file_ref(file)
			head = ServiceWire.put_u64(ServiceWire.put_u64([], start), len).append(conflict_byte(props.on_conflict))
			payload = ServiceWire.put_str(ServiceWire.put_str(head, props.from), props.to)
			EngineHost.service_ask(
				{
					kind: folder_copy_file_kind,
					payload,
					handles: [FileInternal.blob_handle(file)],
					policy: folder_service_policy,
					local_refusal: None,
				},
				read_written_file(69, 70),
			)
		}

		## Rename or move an ordinary file between relative paths within this folder.
		rename_file : Folder, RenameFileProps -> Engine.Ask(Engine.File, FolderWriteError)
		rename_file = |{ file }, props| {
			{ start, len, .. } = FileInternal.file_ref(file)
			head = ServiceWire.put_u64(ServiceWire.put_u64([], start), len).append(conflict_byte(props.on_conflict))
			payload = ServiceWire.put_str(ServiceWire.put_str(head, props.from), props.to)
			EngineHost.service_ask(
				{
					kind: folder_rename_file_kind,
					payload,
					handles: [FileInternal.blob_handle(file)],
					policy: folder_service_policy,
					local_refusal: None,
				},
				read_written_file(71, 72),
			)
		}

		## Delete an ordinary single-link file at a relative path inside this folder.
		delete_file : Folder, Str -> Engine.Ask({}, FolderWriteError)
		delete_file = |{ file }, path| {
			{ start, len, .. } = FileInternal.file_ref(file)
			payload = ServiceWire.put_str(ServiceWire.put_u64(ServiceWire.put_u64([], start), len), path)
			EngineHost.service_ask(
				{
					kind: folder_delete_file_kind,
					payload,
					handles: [FileInternal.blob_handle(file)],
					policy: folder_service_policy,
					local_refusal: None,
				},
				read_deleted_file,
			)
		}
	}

	## Defaults to 16 files. The supported range is 1 through 16.
	FolderFilesProps := { limit : U8 ?? 16 }

	## Target path, bytes to write (up to 32 MiB), and conflict policy (defaults to `Overwrite`).
	WriteBytesProps := { path : Str, bytes : List(U8), on_conflict : ConflictPolicy ?? Overwrite }

	## Target path, source file handle, and conflict policy (defaults to `Overwrite`).
	WriteFileProps := { path : Str, source : Engine.File, on_conflict : ConflictPolicy ?? Overwrite }

	## Source and destination relative paths and conflict policy (defaults to `FailIfExists`).
	CopyFileProps := { from : Str, to : Str, on_conflict : ConflictPolicy ?? FailIfExists }

	## Source and destination relative paths and conflict policy (defaults to `FailIfExists`).
	RenameFileProps := { from : Str, to : Str, on_conflict : ConflictPolicy ?? FailIfExists }

	FolderListing : {
		files : List(Engine.File),
		completeness : [Complete, Partial({ limit_reached : Bool, skipped_entries : Bool })],
	}

	FolderButtonProps(ctx) := { on_folder : Engine.HandlerOf(ctx, FolderSelection) }

	folder_button : Engine.Signal(ctx, Str), FolderButtonProps(ctx) -> Engine.Elem(ctx)
	folder_button = |title, props| {
		handler = props.on_folder.from_payload_by(
			Engine.const({}),
			|_, { files, refused }| match (files, refused) {
				([file], 0) => FolderChosen(Folder.{ file })
				_ => FolderRefused(Unavailable)
			},
		)
		Engine.element("ui-folder-button", [Engine.on_files(Change, handler)], [Engine.text_s(title)])
	}

	## How a builder starts: the new file's `name`, its media `mime` type
	## (`Auto`: the type of the file it starts from, or none), and what it
	## starts with: nothing (`Empty`), or the bytes of a file the job holds
	## (`From(file)`), by reference, without copying them.
	BuildProps : FileInternal.BuildProps

	## In a task's job: a new builder for a file the job writes. Append to
	## it with `append!` and `append_file!`, then `finish!` it into an
	## immutable file the job can return in its answer.
	build! : BuildProps => Engine.Builder
	build! = |props| FileInternal.open_builder!(Effects.job, props)
}

folder_files_kind : U16
folder_files_kind = 40

folder_create_dir_kind : U16
folder_create_dir_kind = 53

folder_write_bytes_kind : U16
folder_write_bytes_kind = 54

folder_write_file_kind : U16
folder_write_file_kind = 55

folder_copy_file_kind : U16
folder_copy_file_kind = 56

folder_rename_file_kind : U16
folder_rename_file_kind = 57

folder_delete_file_kind : U16
folder_delete_file_kind = 58

max_inline_write_bytes : U64
max_inline_write_bytes = 33_554_432

folder_service_policy : EngineHost.ServicePolicy
folder_service_policy = { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 }

conflict_byte : Files.ConflictPolicy -> U8
conflict_byte = |policy| match policy {
	FailIfExists => 0
	Overwrite => 1
}

decode_write_error : U8 -> Files.FolderWriteError
decode_write_error = |code| match code {
	1 => NotFound
	2 => AlreadyExists
	3 => InvalidPath
	4 => AccessDenied
	5 => TooLarge
	6 => Unreadable
	7 => Unavailable
	_ => Unavailable
}

read_write_error : U16, EngineHost.ServiceOutcome -> Files.FolderWriteError
read_write_error = |err_tag, outcome| match outcome {
	Refused => Refused
	LocalRefused([5]) => TooLarge
	Answered({ tag, payload: [code], handles: [] }) if tag == err_tag => decode_write_error(code)
	_ => Unavailable
}

read_folder_files : EngineHost.ServiceOutcome -> Try(Files.FolderListing, Files.FolderFailure)
read_folder_files = |outcome| match outcome {
	Answered({ tag: 40, payload: [flags, .. as rest], handles }) if flags <= 3 =>
		match FileInternal.decode_snapshot_list(rest, handles) {
			Ok(files) => {
				completeness = if flags == 0 {
					Complete
				} else {
					Partial({ limit_reached: flags != 2, skipped_entries: flags != 1 })
				}
				Ok({ files, completeness })
			}
			Err(_) => Err(Unavailable)
		}
	_ => Err(Unavailable)
}

read_created_dir : EngineHost.ServiceOutcome -> Try(Files.Folder, Files.FolderWriteError)
read_created_dir = |outcome| match outcome {
	Answered({ tag: 63, payload, handles: [blob] }) =>
		match FileInternal.decode_single_snapshot(payload, blob) {
			Ok(file) if file.size() == 0 and file.mime() == "" => Ok(Files.Folder.{ file })
			_ => Err(Unavailable)
		}
	other => Err(read_write_error(64, other))
}

read_written_file : U16, U16 -> (EngineHost.ServiceOutcome -> Try(Engine.File, Files.FolderWriteError))
read_written_file = |ok_tag, err_tag| |outcome| match outcome {
	Answered({ tag, payload, handles: [blob] }) if tag == ok_tag =>
		match FileInternal.decode_single_snapshot(payload, blob) {
			Ok(file) => Ok(file)
			Err(_) => Err(Unavailable)
		}
	other => Err(read_write_error(err_tag, other))
}

read_deleted_file : EngineHost.ServiceOutcome -> Try({}, Files.FolderWriteError)
read_deleted_file = |outcome| match outcome {
	Answered({ tag: 73, payload: [], handles: [] }) => Ok({})
	other => Err(read_write_error(74, other))
}

## Folder listing decodes a partial snapshot response and preserves file metadata.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	one = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 5), "a.txt"), "text/plain")
	payload = [1].concat(ServiceWire.put_u32([], 1)).concat(one)
	match read_folder_files(Answered({ tag: 40, payload, handles: [blob] })) {
		Ok({ files: [file], completeness: Partial({ limit_reached: True, skipped_entries: False }) }) => file.name() == "a.txt" and file.size() == 5
		_ => False
	}
}

## Conflict policies encode to the wire overwrite flag byte.
expect (conflict_byte(FailIfExists), conflict_byte(Overwrite)) == (0, 1)

## Folder write error codes decode every documented variant and fall back to Unavailable.
expect {
	codes : List(U8)
	codes = [1, 2, 3, 4, 5, 6, 7, 0, 99]
	actual = codes.map(decode_write_error)
	expected : List(Files.FolderWriteError)
	expected = [NotFound, AlreadyExists, InvalidPath, AccessDenied, TooLarge, Unreadable, Unavailable, Unavailable, Unavailable]
	actual == expected
}

## Created directory decoder accepts a zero-sized directory snapshot and rejects malformed or error outcomes.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	bad_kind = EngineHost.handle_from_box(Box.box(0x1020001.U64))
	dir_snap = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 0), "originals"), "")
	nonzero_snap = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 4), "originals"), "")
	mime_snap = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 0), "originals"), "text/plain")
	actual =
		\\ok: ${Str.inspect(read_created_dir(Answered({ tag: 63, payload: dir_snap, handles: [blob] })).map_ok(|dir| dir.name()))}
		\\nonzero: ${Str.inspect(read_created_dir(Answered({ tag: 63, payload: nonzero_snap, handles: [blob] })).map_ok(|dir| dir.name()))}
		\\mime: ${Str.inspect(read_created_dir(Answered({ tag: 63, payload: mime_snap, handles: [blob] })).map_ok(|dir| dir.name()))}
		\\trailing: ${Str.inspect(read_created_dir(Answered({ tag: 63, payload: dir_snap.append(0), handles: [blob] })).map_ok(|dir| dir.name()))}
		\\bad_kind: ${Str.inspect(read_created_dir(Answered({ tag: 63, payload: dir_snap, handles: [bad_kind] })).map_ok(|dir| dir.name()))}
		\\no_handle: ${Str.inspect(read_created_dir(Answered({ tag: 63, payload: dir_snap, handles: [] })).map_ok(|dir| dir.name()))}
		\\invalid_path: ${Str.inspect(read_created_dir(Answered({ tag: 64, payload: [3], handles: [] })).map_ok(|dir| dir.name()))}
		\\wrong_err_tag: ${Str.inspect(read_created_dir(Answered({ tag: 66, payload: [3], handles: [] })).map_ok(|dir| dir.name()))}
		\\refused: ${Str.inspect(read_created_dir(Refused).map_ok(|dir| dir.name()))}
	expected =
		\\ok: Ok("originals")
		\\nonzero: Err(Unavailable)
		\\mime: Err(Unavailable)
		\\trailing: Err(Unavailable)
		\\bad_kind: Err(Unavailable)
		\\no_handle: Err(Unavailable)
		\\invalid_path: Err(InvalidPath)
		\\wrong_err_tag: Err(Unavailable)
		\\refused: Err(Refused)
	actual == expected
}

## Written file decoders handle snapshots, local size refusals, wire error codes, and malformed replies across all write kinds.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	snap = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 12), "report.csv"), "text/csv")
	summary = |result| result.map_ok(|f| "${f.name()}:${f.mime()}:${f.size().to_str()}")
	actual =
		\\write_bytes: ${Str.inspect(summary(read_written_file(65, 66)(Answered({ tag: 65, payload: snap, handles: [blob] }))))}
		\\write_file: ${Str.inspect(summary(read_written_file(67, 68)(Answered({ tag: 67, payload: snap, handles: [blob] }))))}
		\\copy_file: ${Str.inspect(summary(read_written_file(69, 70)(Answered({ tag: 69, payload: snap, handles: [blob] }))))}
		\\rename_file: ${Str.inspect(summary(read_written_file(71, 72)(Answered({ tag: 71, payload: snap, handles: [blob] }))))}
		\\local_too_large: ${Str.inspect(summary(read_written_file(65, 66)(LocalRefused([5]))))}
		\\exists: ${Str.inspect(summary(read_written_file(69, 70)(Answered({ tag: 70, payload: [2], handles: [] }))))}
		\\unreadable: ${Str.inspect(summary(read_written_file(67, 68)(Answered({ tag: 68, payload: [6], handles: [] }))))}
		\\wrong_tag: ${Str.inspect(summary(read_written_file(65, 66)(Answered({ tag: 67, payload: snap, handles: [blob] }))))}
		\\extra_handle: ${Str.inspect(summary(read_written_file(65, 66)(Answered({ tag: 65, payload: snap, handles: [blob, blob] }))))}
		\\truncated: ${Str.inspect(summary(read_written_file(65, 66)(Answered({ tag: 65, payload: [1, 2, 3], handles: [blob] }))))}
		\\refused: ${Str.inspect(summary(read_written_file(71, 72)(Refused)))}
	expected =
		\\write_bytes: Ok("report.csv:text/csv:12")
		\\write_file: Ok("report.csv:text/csv:12")
		\\copy_file: Ok("report.csv:text/csv:12")
		\\rename_file: Ok("report.csv:text/csv:12")
		\\local_too_large: Err(TooLarge)
		\\exists: Err(AlreadyExists)
		\\unreadable: Err(Unreadable)
		\\wrong_tag: Err(Unavailable)
		\\extra_handle: Err(Unavailable)
		\\truncated: Err(Unavailable)
		\\refused: Err(Refused)
	actual == expected
}

## Delete file decoder accepts an empty tag 73 answer and rejects unexpected payloads, handles, or errors.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	actual =
		\\ok: ${Str.inspect(read_deleted_file(Answered({ tag: 73, payload: [], handles: [] })))}
		\\not_found: ${Str.inspect(read_deleted_file(Answered({ tag: 74, payload: [1], handles: [] })))}
		\\denied: ${Str.inspect(read_deleted_file(Answered({ tag: 74, payload: [4], handles: [] })))}
		\\extra_byte: ${Str.inspect(read_deleted_file(Answered({ tag: 73, payload: [0], handles: [] })))}
		\\extra_handle: ${Str.inspect(read_deleted_file(Answered({ tag: 73, payload: [], handles: [blob] })))}
		\\wrong_tag: ${Str.inspect(read_deleted_file(Answered({ tag: 71, payload: [], handles: [] })))}
		\\refused: ${Str.inspect(read_deleted_file(Refused))}
	expected =
		\\ok: Ok({})
		\\not_found: Err(NotFound)
		\\denied: Err(AccessDenied)
		\\extra_byte: Err(Unavailable)
		\\extra_handle: Err(Unavailable)
		\\wrong_tag: Err(Unavailable)
		\\refused: Err(Refused)
	actual == expected
}
