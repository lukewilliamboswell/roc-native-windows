import engine.EngineHost
import Effects
import Engine
import FileInternal
import ServiceWire

## Folder capabilities and worker file builders.
Files := [].{

	FolderSelection : [FolderChosen(Folder), FolderRefused(FolderFailure)]

	FolderFailure : [Unavailable]

	FolderOpenError : [NotFound, InvalidName, Unavailable, Refused]

	## An immediate child of a folder: either an ordinary file or a subdirectory.
	FolderChild : [ChildFile(Engine.File), ChildFolder(Folder)]

	## A chosen directory. The display name omits the location.
	Folder :: { file : Engine.File }.{
		name : Folder -> Str
		name = |folder| folder.file.name()

		## Request immediate ordinary files, in UTF-16 filename order, up to the
		## limit (1 through 256), optionally resuming after a previous filename.
		files : Folder, FolderFilesProps -> Engine.Ask(FolderListing, FolderFailure)
		files = |folder, props| EngineHost.service_ask(
			{
				kind: folder_files_kind,
				payload: list_payload(folder.file, props.limit, props.after),
				handles: [FileInternal.blob_handle(folder.file)],
				policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
				local_refusal: None,
			},
			read_folder_files,
		)

		## Request immediate ordinary files and subdirectories, in UTF-16 name
		## order, up to the limit (1 through 256), optionally resuming after a
		## previous entry name.
		children : Folder, FolderChildrenProps -> Engine.Ask(FolderChildren, FolderFailure)
		children = |folder, props| EngineHost.service_ask(
			{
				kind: folder_children_kind,
				payload: list_payload(folder.file, props.limit, props.after),
				handles: [FileInternal.blob_handle(folder.file)],
				policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
				local_refusal: None,
			},
			read_folder_children,
		)

		## Open a subdirectory relative to this folder by a `/`- or `\`-separated
		## relative path, rejecting traversal segments and reparse points.
		subdirectory : Folder, Str -> Engine.Ask(Folder, FolderOpenError)
		subdirectory = |folder, rel_path| EngineHost.service_ask(
			{
				kind: folder_subdirectory_kind,
				payload: open_payload(folder.file, rel_path),
				handles: [FileInternal.blob_handle(folder.file)],
				policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
				local_refusal: None,
			},
			read_folder_subdirectory,
		)

		## Open an ordinary file relative to this folder by a `/`- or `\`-separated
		## relative path, rejecting traversal segments, directories, and reparse points.
		file : Folder, Str -> Engine.Ask(Engine.File, FolderOpenError)
		file = |folder, rel_path| EngineHost.service_ask(
			{
				kind: folder_file_kind,
				payload: open_payload(folder.file, rel_path),
				handles: [FileInternal.blob_handle(folder.file)],
				policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
				local_refusal: None,
			},
			read_folder_file,
		)
	}

	## Defaults to 16 files from the start. The supported limit is 1 through 256.
	FolderFilesProps := { limit : U16 ?? 16, after : [FromStart, After(Str)] ?? FromStart }

	FolderListing : {
		files : List(Engine.File),
		completeness : [Complete, Partial({ limit_reached : Bool, skipped_entries : Bool })],
	}

	## Defaults to 64 children from the start. The supported limit is 1 through 256.
	FolderChildrenProps := { limit : U16 ?? 64, after : [FromStart, After(Str)] ?? FromStart }

	FolderChildren : {
		children : List(FolderChild),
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

folder_subdirectory_kind : U16
folder_subdirectory_kind = 45

folder_file_kind : U16
folder_file_kind = 46

folder_children_kind : U16
folder_children_kind = 47

put_u16 : List(U8), U16 -> List(U8)
put_u16 = |bytes, value|
	bytes
		.append(value.to_u8_wrap())
		.append(value.shr_zf_wrap(8).to_u8_wrap())

after_text : [FromStart, After(Str)] -> Str
after_text = |cursor| match cursor {
	FromStart => ""
	After(name) => name
}

list_payload : Engine.File, U16, [FromStart, After(Str)] -> List(U8)
list_payload = |file, raw_limit, after| {
	limit = raw_limit.max(1).min(256)
	{ start, len, .. } = FileInternal.file_ref(file)
	ServiceWire.put_str(
		put_u16(ServiceWire.put_u64(ServiceWire.put_u64([], start), len), limit),
		after_text(after),
	)
}

open_payload : Engine.File, Str -> List(U8)
open_payload = |file, rel_path| {
	{ start, len, .. } = FileInternal.file_ref(file)
	ServiceWire.put_str(ServiceWire.put_u64(ServiceWire.put_u64([], start), len), rel_path)
}

decode_completeness : U8 -> [Complete, Partial({ limit_reached : Bool, skipped_entries : Bool })]
decode_completeness = |flags|
	if flags == 0 {
		Complete
	} else {
		Partial({ limit_reached: flags != 2, skipped_entries: flags != 1 })
	}

decode_open_error : U8 -> Files.FolderOpenError
decode_open_error = |code| match code {
	1 => NotFound
	2 => InvalidName
	_ => Unavailable
}

read_folder_files : EngineHost.ServiceOutcome -> Try(Files.FolderListing, Files.FolderFailure)
read_folder_files = |outcome| match outcome {
	Answered({ tag: 40, payload: [flags, .. as rest], handles }) if flags <= 3 =>
		match FileInternal.decode_snapshot_list(rest, handles) {
			Ok(files) => Ok({ files, completeness: decode_completeness(flags) })
			Err(_) => Err(Unavailable)
		}
	_ => Err(Unavailable)
}

read_folder_children : EngineHost.ServiceOutcome -> Try(Files.FolderChildren, Files.FolderFailure)
read_folder_children = |outcome| match outcome {
	Answered({ tag: 51, payload: [flags, .. as rest], handles }) if flags <= 3 =>
		match ServiceWire.get_u32(rest, 0) {
			Ok(count) => {
				n = count.to_u64()
				if n != handles.len() or rest.len() < 4 or n > rest.len() - 4 {
					return Err(Unavailable)
				}
				kinds = rest.sublist({ start: 4, len: n })
				snapshot_bytes = rest.sublist({ start: 0, len: 4 }).concat(rest.drop_first(4 + n))
				match FileInternal.decode_snapshot_list(snapshot_bytes, handles) {
					Ok(files) => {
						var $children = List.with_capacity(files.len())
						var $index = 0.U64
						for file in files {
							match kinds.get($index) {
								Ok(0) => {
									$children = $children.append(ChildFile(file))
								}
								Ok(1) => {
									$children = $children.append(ChildFolder(Files.Folder.{ file }))
								}
								_ => {
									return Err(Unavailable)
								}
							}
							$index = $index + 1
						}
						Ok({ children: $children, completeness: decode_completeness(flags) })
					}
					Err(_) => Err(Unavailable)
				}
			}
			Err(_) => Err(Unavailable)
		}
	_ => Err(Unavailable)
}

read_folder_subdirectory : EngineHost.ServiceOutcome -> Try(Files.Folder, Files.FolderOpenError)
read_folder_subdirectory = |outcome| match outcome {
	Refused => Err(Refused)
	Answered({ tag: 47, payload, handles: [blob] }) =>
		match FileInternal.decode_single_snapshot(payload, blob) {
			Ok(file) => Ok(Files.Folder.{ file })
			Err(_) => Err(Unavailable)
		}
	Answered({ tag: 48, payload: [code], handles: [] }) => Err(decode_open_error(code))
	_ => Err(Unavailable)
}

read_folder_file : EngineHost.ServiceOutcome -> Try(Engine.File, Files.FolderOpenError)
read_folder_file = |outcome| match outcome {
	Refused => Err(Refused)
	Answered({ tag: 49, payload, handles: [blob] }) =>
		match FileInternal.decode_single_snapshot(payload, blob) {
			Ok(file) => Ok(file)
			Err(_) => Err(Unavailable)
		}
	Answered({ tag: 50, payload: [code], handles: [] }) => Err(decode_open_error(code))
	_ => Err(Unavailable)
}

## Folder file listing decodes snapshots, flags, and rejects malformed answers.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	one = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 5), "a.txt"), "text/plain")
	ok_payload = [1].concat(ServiceWire.put_u32([], 1)).concat(one)
	good = match read_folder_files(Answered({ tag: 40, payload: ok_payload, handles: [blob] })) {
		Ok({ files: [file], completeness }) => "${file.name()}:${file.size().to_str()}:${Str.inspect(completeness)}"
		other => Str.inspect(other)
	}
	bad_flags = read_folder_files(Answered({ tag: 40, payload: [4].concat(ServiceWire.put_u32([], 0)), handles: [] }))
	err_tag = read_folder_files(Answered({ tag: 41, payload: [], handles: [] }))
	actual =
		\\good: ${good}
		\\bad_flags: ${Str.inspect(bad_flags)}
		\\err_tag: ${Str.inspect(err_tag)}
	expected =
		\\good: a.txt:5:Partial({ limit_reached: True, skipped_entries: False })
		\\bad_flags: Err(Unavailable)
		\\err_tag: Err(Unavailable)
	actual == expected
}

## Folder list request payloads clamp limits to 1..=256 and encode the cursor.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010002.U64))
	folder_file = FileInternal.blob_snapshot(blob, { name: "root", mime: "", size: 0 })
	from_start = list_payload(folder_file, 0, FromStart)
	after_clamped = list_payload(folder_file, 999, After("b.txt"))
	expected_start = ServiceWire.put_str(put_u16(ServiceWire.put_u64(ServiceWire.put_u64([], 0), 0), 1), "")
	expected_after = ServiceWire.put_str(put_u16(ServiceWire.put_u64(ServiceWire.put_u64([], 0), 0), 256), "b.txt")
	{ from_start, after_clamped } == { from_start: expected_start, after_clamped: expected_after }
}

## Folder children decoding separates files and subfolders and rejects bad kind tags or lengths.
expect {
	blob_a = EngineHost.handle_from_box(Box.box(0x1010003.U64))
	blob_b = EngineHost.handle_from_box(Box.box(0x1010004.U64))
	snap_file = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 12), "a.txt"), "text/plain")
	snap_dir = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 0), "sub"), "")
	ok_payload = [2].concat(ServiceWire.put_u32([], 2)).concat([0, 1]).concat(snap_file).concat(snap_dir)
	good = match read_folder_children(Answered({ tag: 51, payload: ok_payload, handles: [blob_a, blob_b] })) {
		Ok({ children: [ChildFile(f), ChildFolder(d)], completeness }) =>
			"${f.name()}:${f.size().to_str()},${d.name()}:${Str.inspect(completeness)}"
		other => Str.inspect(other)
	}
	bad_kind_payload = [0].concat(ServiceWire.put_u32([], 1)).concat([2]).concat(snap_file)
	bad_kind = read_folder_children(Answered({ tag: 51, payload: bad_kind_payload, handles: [blob_a] }))
	short_payload = [0].concat(ServiceWire.put_u32([], 1))
	short = read_folder_children(Answered({ tag: 51, payload: short_payload, handles: [blob_a] }))
	mismatch = read_folder_children(Answered({ tag: 51, payload: ok_payload, handles: [blob_a] }))
	err_tag = read_folder_children(Answered({ tag: 52, payload: [], handles: [] }))
	actual =
		\\good: ${good}
		\\bad_kind: ${Str.inspect(bad_kind)}
		\\short: ${Str.inspect(short)}
		\\mismatch: ${Str.inspect(mismatch)}
		\\err_tag: ${Str.inspect(err_tag)}
	expected =
		\\good: a.txt:12,sub:Partial({ limit_reached: False, skipped_entries: True })
		\\bad_kind: Err(Unavailable)
		\\short: Err(Unavailable)
		\\mismatch: Err(Unavailable)
		\\err_tag: Err(Unavailable)
	actual == expected
}

## Folder subdirectory and file openers decode snapshots, error codes, and malformed replies.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010005.U64))
	dir_snap = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 0), "nested"), "")
	file_snap = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 9), "data.csv"), "text/csv")
	sub_ok = match read_folder_subdirectory(Answered({ tag: 47, payload: dir_snap, handles: [blob] })) {
		Ok(folder) => folder.name()
		Err(err) => Str.inspect(err)
	}
	file_ok = match read_folder_file(Answered({ tag: 49, payload: file_snap, handles: [blob] })) {
		Ok(f) => "${f.name()}:${f.mime()}:${f.size().to_str()}"
		Err(err) => Str.inspect(err)
	}
	sub_errors = [
		read_folder_subdirectory(Answered({ tag: 48, payload: [1], handles: [] })),
		read_folder_subdirectory(Answered({ tag: 48, payload: [2], handles: [] })),
		read_folder_subdirectory(Answered({ tag: 48, payload: [3], handles: [] })),
		read_folder_subdirectory(Answered({ tag: 48, payload: [], handles: [] })),
		read_folder_subdirectory(Refused),
		read_folder_subdirectory(Answered({ tag: 47, payload: dir_snap.append(0), handles: [blob] })),
	]
	file_errors = [
		read_folder_file(Answered({ tag: 50, payload: [1], handles: [] })),
		read_folder_file(Answered({ tag: 50, payload: [2], handles: [] })),
		read_folder_file(Answered({ tag: 50, payload: [3], handles: [] })),
		read_folder_file(Answered({ tag: 50, payload: [], handles: [] })),
		read_folder_file(Refused),
		read_folder_file(Answered({ tag: 49, payload: file_snap, handles: [] })),
	]
	actual =
		\\sub_ok: ${sub_ok}
		\\file_ok: ${file_ok}
		\\sub_errors: ${Str.inspect(sub_errors)}
		\\file_errors: ${Str.inspect(file_errors)}
	expected =
		\\sub_ok: nested
		\\file_ok: data.csv:text/csv:9
		\\sub_errors: [Err(NotFound), Err(InvalidName), Err(Unavailable), Err(Unavailable), Err(Refused), Err(Unavailable)]
		\\file_errors: [Err(NotFound), Err(InvalidName), Err(Unavailable), Err(Unavailable), Err(Refused), Err(Unavailable)]
	actual == expected
}
