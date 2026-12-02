import engine.EngineHost
import Effects
import Engine
import FileInternal
import ServiceWire

## Folder capabilities, persisted bookmarks, path-based open, and worker file builders.
Files := [].{

	FolderSelection : [FolderChosen(Folder), FolderRefused(FolderFailure)]

	FolderFailure : [Unavailable]

	FolderOpenError : [NotFound, InvalidName, Unavailable, Refused]

	## An immediate child of a folder: either an ordinary file or a subdirectory.
	FolderChild : [ChildFile(Engine.File), ChildFolder(Folder)]

	## Errors returned when opening a folder or file directly by filesystem path.
	PathOpenError : [NotFound, NotADirectory, NotAFile, InvalidPath, AccessDenied, Unavailable, Refused]

	## Errors returned when reopening a folder from a persisted capability bookmark.
	BookmarkError : [NotFound, Unavailable, Refused]

	## Errors returned by scoped folder write operations.
	FolderWriteError : [NotFound, AlreadyExists, InvalidPath, AccessDenied, TooLarge, Unreadable, Unavailable, Refused]

	## Conflict policy when writing, copying, or renaming into a target path.
	ConflictPolicy : [Overwrite, FailIfExists]

	## A persisted folder capability token that can reopen a previously granted folder.
	Bookmark :: Str.{

		## Validate a bookmark string restored from storage.
		from_str : Str -> Try(Bookmark, [InvalidBookmark])
		from_str = |text| if (text.is_empty()) Err(InvalidBookmark) else Ok(Bookmark.(text))

		## Convert this bookmark to a string for persistence in storage.
		to_str : Bookmark -> Str
		to_str = |Bookmark.(text)| text

		is_eq : _
		to_hash : _
	}

	## A chosen directory. The display name omits the location.
	Folder :: { file : Engine.File }.{
		name : Folder -> Str
		name = |folder| folder.file.name()

		## Equal folders share the same host handle and display name.
		is_eq : Folder, Folder -> Bool
		is_eq = |a, b| a.file == b.file

		## Request immediate ordinary files, in UTF-16 filename order, up to the
		## limit (1 through 256), optionally resuming after a previous filename.
		files : Folder, FolderFilesProps -> Engine.Ask(FolderListing, FolderFailure)
		files = |folder, props| EngineHost.service_ask(
			{
				kind: folder_files_kind,
				payload: list_payload(folder.file, props.limit, props.after),
				handles: [FileInternal.blob_handle(folder.file)],
				policy: one_shot_policy,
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
				policy: one_shot_policy,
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
				policy: one_shot_policy,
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
				policy: one_shot_policy,
				local_refusal: None,
			},
			read_folder_file,
		)

		## Request the folder's native filesystem path.
		path : Folder -> Engine.Ask(Str, [Unavailable, Refused])
		path = |folder| EngineHost.service_ask(
			{
				kind: entry_path_kind,
				payload: [],
				handles: [FileInternal.blob_handle(folder.file)],
				policy: one_shot_policy,
				local_refusal: None,
			},
			read_entry_path,
		)

		## Persist a capability bookmark for this folder so it can be reopened in a later session.
		bookmark : Folder -> Engine.Ask(Bookmark, [Unavailable, Refused])
		bookmark = |folder| EngineHost.service_ask(
			{
				kind: folder_bookmark_kind,
				payload: [],
				handles: [FileInternal.blob_handle(folder.file)],
				policy: one_shot_policy,
				local_refusal: None,
			},
			read_folder_bookmark,
		)

		## Create nested subdirectories relative to this folder, returning a
		## capability to the final directory. Succeeds if the directory already exists.
		create_dir : Folder, Str -> Engine.Ask(Folder, FolderWriteError)
		create_dir = |folder, rel_path| {
			EngineHost.service_ask(
				{
					kind: folder_create_dir_kind,
					payload: open_payload(folder.file, rel_path),
					handles: [FileInternal.blob_handle(folder.file)],
					policy: one_shot_policy,
					local_refusal: None,
				},
				read_created_dir,
			)
		}

		## Write up to 32 MiB of bytes to a relative path inside this folder.
		## Parent directories must already exist.
		write_bytes : Folder, WriteBytesProps -> Engine.Ask(Engine.File, FolderWriteError)
		write_bytes = |folder, props| {
			too_large = props.bytes.len() > max_inline_write_bytes
			payload = if too_large {
				[]
			} else {
				{ start, len, .. } = FileInternal.file_ref(folder.file)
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
					handles: [FileInternal.blob_handle(folder.file)],
					policy: one_shot_policy,
					local_refusal: if (too_large) Refused([5]) else None,
				},
				read_written_file(65, 66),
			)
		}

		## Stream bytes directly from an existing file handle into a relative path
		## inside this folder without copying them into the UI heap.
		write_file : Folder, WriteFileProps -> Engine.Ask(Engine.File, FolderWriteError)
		write_file = |folder, props| {
			folder_ref = FileInternal.file_ref(folder.file)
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
					handles: [FileInternal.blob_handle(folder.file), FileInternal.blob_handle(props.source)],
					policy: one_shot_policy,
					local_refusal: None,
				},
				read_written_file(67, 68),
			)
		}

		## Copy an ordinary file from one relative path to another within this folder.
		copy_file : Folder, CopyFileProps -> Engine.Ask(Engine.File, FolderWriteError)
		copy_file = |folder, props| {
			{ start, len, .. } = FileInternal.file_ref(folder.file)
			head = ServiceWire.put_u64(ServiceWire.put_u64([], start), len).append(conflict_byte(props.on_conflict))
			payload = ServiceWire.put_str(ServiceWire.put_str(head, props.from), props.to)
			EngineHost.service_ask(
				{
					kind: folder_copy_file_kind,
					payload,
					handles: [FileInternal.blob_handle(folder.file)],
					policy: one_shot_policy,
					local_refusal: None,
				},
				read_written_file(69, 70),
			)
		}

		## Rename or move an ordinary file between relative paths within this folder.
		rename_file : Folder, RenameFileProps -> Engine.Ask(Engine.File, FolderWriteError)
		rename_file = |folder, props| {
			{ start, len, .. } = FileInternal.file_ref(folder.file)
			head = ServiceWire.put_u64(ServiceWire.put_u64([], start), len).append(conflict_byte(props.on_conflict))
			payload = ServiceWire.put_str(ServiceWire.put_str(head, props.from), props.to)
			EngineHost.service_ask(
				{
					kind: folder_rename_file_kind,
					payload,
					handles: [FileInternal.blob_handle(folder.file)],
					policy: one_shot_policy,
					local_refusal: None,
				},
				read_written_file(71, 72),
			)
		}

		## Delete an ordinary single-link file at a relative path inside this folder.
		delete_file : Folder, Str -> Engine.Ask({}, FolderWriteError)
		delete_file = |folder, rel_path| {
			EngineHost.service_ask(
				{
					kind: folder_delete_file_kind,
					payload: open_payload(folder.file, rel_path),
					handles: [FileInternal.blob_handle(folder.file)],
					policy: one_shot_policy,
					local_refusal: None,
				},
				read_deleted_file,
			)
		}
	}

	## Defaults to 16 files from the start. The supported limit is 1 through 256.
	FolderFilesProps := { limit : U16 ?? 16, after : [FromStart, After(Str)] ?? FromStart }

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

	## Defaults to 64 children from the start. The supported limit is 1 through 256.
	FolderChildrenProps := { limit : U16 ?? 64, after : [FromStart, After(Str)] ?? FromStart }

	FolderChildren : {
		children : List(FolderChild),
		completeness : [Complete, Partial({ limit_reached : Bool, skipped_entries : Bool })],
	}

	FolderButtonProps(ctx) := {
		on_folder : Engine.HandlerOf(ctx, FolderSelection),
		enabled : Engine.Signal(ctx, Bool) ?? Engine.const(Bool.True),
		icon : Engine.Signal(ctx, [NoIcon, IconAsset(Str)]) ?? Engine.const(NoIcon),
		emphasis : [Standard, Accent, Subtle] ?? Standard,
		tooltip : Engine.Signal(ctx, Str) ?? Engine.const(""),
	}

	folder_button : Engine.Signal(ctx, Str), FolderButtonProps(ctx) -> Engine.Elem(ctx)
	folder_button = |title, props| {
		handler = props.on_folder.from_payload_by(
			Engine.const({}),
			|_, { files, refused }| match (files, refused) {
				([file], 0) => FolderChosen(Folder.{ file })
				_ => FolderRefused(Unavailable)
			},
		)
		Engine.element(
			"ui-folder-button",
			[
				Engine.attr_s("enabled", props.enabled.map(folder_bool_word)),
				Engine.attr("emphasis", folder_emphasis_word(props.emphasis)),
				Engine.attr_s("command-icon", props.icon.map(folder_icon_path)),
				Engine.attr_s("tooltip", props.tooltip),
				Engine.on_files(Change, handler),
			],
			[Engine.text_s(title)],
		)
	}

	## Request the native filesystem path of a held file.
	## Temporary worker files and decoded rasters answer `Err(Unavailable)`.
	file_path : Engine.File -> Engine.Ask(Str, [Unavailable, Refused])
	file_path = |file| EngineHost.service_ask(
		{
			kind: entry_path_kind,
			payload: [],
			handles: [FileInternal.blob_handle(file)],
			policy: one_shot_policy,
			local_refusal: None,
		},
		read_entry_path,
	)

	## Reopen a folder previously persisted with `Folder.bookmark`.
	open_bookmark : Bookmark -> Engine.Ask(Folder, BookmarkError)
	open_bookmark = |Bookmark.(token)| EngineHost.service_ask(
		{
			kind: open_bookmark_kind,
			payload: ServiceWire.put_str([], token),
			handles: [],
			policy: one_shot_policy,
			local_refusal: None,
		},
		read_open_bookmark,
	)

	## Open a folder at a local drive path (`C:\...`) or UNC path (`\\server\share\...`).
	open_folder_at : Str -> Engine.Ask(Folder, PathOpenError)
	open_folder_at = |path| EngineHost.service_ask(
		{
			kind: open_folder_at_kind,
			payload: ServiceWire.put_str([], path),
			handles: [],
			policy: one_shot_policy,
			local_refusal: None,
		},
		read_open_folder_at,
	)

	## Open a regular file at a local drive path (`C:\...`) or UNC path (`\\server\share\...`).
	open_file_at : Str -> Engine.Ask(Engine.File, PathOpenError)
	open_file_at = |path| EngineHost.service_ask(
		{
			kind: open_file_at_kind,
			payload: ServiceWire.put_str([], path),
			handles: [],
			policy: one_shot_policy,
			local_refusal: None,
		},
		read_open_file_at,
	)

	## A display label and allowed file extensions (without leading dots) for a file picker.
	FileFilter := { label : Str, extensions : List(Str) }

	## Options for opening the native Windows file picker programmatically.
	PickFilesProps := {
		selection : [SingleFile, MultipleFiles] ?? SingleFile,
		filters : List(FileFilter) ?? [],
	}

	## The user either confirmed one or more files or dismissed the file picker.
	PickFilesResult : [PickedFiles(Engine.Received), Canceled]

	## The user either confirmed a directory or dismissed the folder picker.
	PickFolderResult : [PickedFolder(Folder), Canceled]

	## Open the native Windows file picker programmatically (for toolbar actions,
	## menus, or keyboard shortcuts).
	pick_files : PickFilesProps -> Engine.Ask(PickFilesResult, [Unavailable, Refused])
	pick_files = |props| EngineHost.service_ask(
		{
			kind: pick_files_kind,
			payload: encode_pick_files(props),
			handles: [],
			policy: one_shot_policy,
			local_refusal: None,
		},
		read_pick_files,
	)

	## Open the native Windows folder picker programmatically.
	pick_folder : {} -> Engine.Ask(PickFolderResult, [Unavailable, Refused])
	pick_folder = |{}| EngineHost.service_ask(
		{
			kind: pick_folder_kind,
			payload: [],
			handles: [],
			policy: one_shot_policy,
			local_refusal: None,
		},
		read_pick_folder,
	)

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

entry_path_kind : U16
entry_path_kind = 48

folder_bookmark_kind : U16
folder_bookmark_kind = 49

open_bookmark_kind : U16
open_bookmark_kind = 50

open_folder_at_kind : U16
open_folder_at_kind = 51

open_file_at_kind : U16
open_file_at_kind = 52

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

pick_files_kind : U16
pick_files_kind = 59

pick_folder_kind : U16
pick_folder_kind = 60

max_inline_write_bytes : U64
max_inline_write_bytes = 33_554_432

one_shot_policy : EngineHost.ServicePolicy
one_shot_policy = { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 }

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

encode_pick_files : Files.PickFilesProps -> List(U8)
encode_pick_files = |props| {
	multiple : U8
	multiple = match props.selection {
		SingleFile => 0
		MultipleFiles => 1
	}
	if props.filters.len() > 4294967295 {
		crash "contract: file filter count exceeds wire width"
	}
	header = ServiceWire.put_u32([multiple], props.filters.len().to_u32_wrap())
	props.filters.fold(
		header,
		|bytes, filter| {
			if filter.extensions.len() > 4294967295 {
				crash "contract: file filter extension count exceeds wire width"
			}
			with_label = ServiceWire.put_u32(ServiceWire.put_str(bytes, filter.label), filter.extensions.len().to_u32_wrap())
			filter.extensions.fold(with_label, |out, ext| ServiceWire.put_str(out, ext))
		},
	)
}

read_pick_files : EngineHost.ServiceOutcome -> Try(Files.PickFilesResult, [Unavailable, Refused])
read_pick_files = |outcome| match outcome {
	Refused => Err(Refused)
	Answered({ tag: 75, payload, handles }) =>
		match FileInternal.decode_received(payload, handles) {
			Ok(received) => Ok(PickedFiles(received))
			Err(_) => Err(Unavailable)
		}
	Answered({ tag: 76, payload: [], handles: [] }) => Ok(Canceled)
	Answered({ tag: 77, payload: [], handles: [] }) => Err(Unavailable)
	_ => Err(Unavailable)
}

read_pick_folder : EngineHost.ServiceOutcome -> Try(Files.PickFolderResult, [Unavailable, Refused])
read_pick_folder = |outcome| match outcome {
	Refused => Err(Refused)
	Answered({ tag: 78, payload, handles: [handle] }) =>
		match FileInternal.decode_single_snapshot(payload, handle) {
			Ok(file) => Ok(PickedFolder(Files.Folder.{ file }))
			Err(_) => Err(Unavailable)
		}
	Answered({ tag: 79, payload: [], handles: [] }) => Ok(Canceled)
	Answered({ tag: 80, payload: [], handles: [] }) => Err(Unavailable)
	_ => Err(Unavailable)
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

read_entry_path : EngineHost.ServiceOutcome -> Try(Str, [Unavailable, Refused])
read_entry_path = |outcome| match outcome {
	Refused => Err(Refused)
	Answered({ tag: 53, payload, handles: [] }) =>
		match Str.from_utf8(payload) {
			Ok(path) if !path.is_empty() => Ok(path)
			_ => Err(Unavailable)
		}
	Answered({ tag: 54, payload: [], handles: [] }) => Err(Unavailable)
	_ => Err(Unavailable)
}

read_folder_bookmark : EngineHost.ServiceOutcome -> Try(Files.Bookmark, [Unavailable, Refused])
read_folder_bookmark = |outcome| match outcome {
	Refused => Err(Refused)
	Answered({ tag: 55, payload, handles: [] }) =>
		match Str.from_utf8(payload) {
			Ok(token) => Files.Bookmark.from_str(token).map_err(|_| Unavailable)
			Err(_) => Err(Unavailable)
		}
	Answered({ tag: 56, payload: [], handles: [] }) => Err(Unavailable)
	_ => Err(Unavailable)
}

read_open_bookmark : EngineHost.ServiceOutcome -> Try(Files.Folder, Files.BookmarkError)
read_open_bookmark = |outcome| match outcome {
	Refused => Err(Refused)
	Answered({ tag: 57, payload, handles: [blob] }) =>
		match FileInternal.decode_single_snapshot(payload, blob) {
			Ok(file) => Ok(Files.Folder.{ file })
			Err(_) => Err(Unavailable)
		}
	Answered({ tag: 58, payload: [1], handles: [] }) => Err(NotFound)
	Answered({ tag: 58, payload: [2], handles: [] }) => Err(Unavailable)
	_ => Err(Unavailable)
}

read_open_folder_at : EngineHost.ServiceOutcome -> Try(Files.Folder, Files.PathOpenError)
read_open_folder_at = |outcome| match outcome {
	Refused => Err(Refused)
	Answered({ tag: 59, payload, handles: [blob] }) =>
		match FileInternal.decode_single_snapshot(payload, blob) {
			Ok(file) => Ok(Files.Folder.{ file })
			Err(_) => Err(Unavailable)
		}
	Answered({ tag: 60, payload: [1], handles: [] }) => Err(NotFound)
	Answered({ tag: 60, payload: [2], handles: [] }) => Err(NotADirectory)
	Answered({ tag: 60, payload: [3], handles: [] }) => Err(InvalidPath)
	Answered({ tag: 60, payload: [4], handles: [] }) => Err(AccessDenied)
	Answered({ tag: 60, payload: [5], handles: [] }) => Err(Unavailable)
	_ => Err(Unavailable)
}

read_open_file_at : EngineHost.ServiceOutcome -> Try(Engine.File, Files.PathOpenError)
read_open_file_at = |outcome| match outcome {
	Refused => Err(Refused)
	Answered({ tag: 61, payload, handles: [blob] }) =>
		match FileInternal.decode_single_snapshot(payload, blob) {
			Ok(file) => Ok(file)
			Err(_) => Err(Unavailable)
		}
	Answered({ tag: 62, payload: [1], handles: [] }) => Err(NotFound)
	Answered({ tag: 62, payload: [2], handles: [] }) => Err(NotAFile)
	Answered({ tag: 62, payload: [3], handles: [] }) => Err(InvalidPath)
	Answered({ tag: 62, payload: [4], handles: [] }) => Err(AccessDenied)
	Answered({ tag: 62, payload: [5], handles: [] }) => Err(Unavailable)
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

## Bookmark tokens round-trip through strings and reject empty values.
expect {
	valid = Files.Bookmark.from_str("bm-0123456789abcdef0123456789abcdef")
	[
		valid.map_ok(|bm| bm.to_str()) == Ok("bm-0123456789abcdef0123456789abcdef"),
		Files.Bookmark.from_str("") == Err(InvalidBookmark),
	] == [True, True]
}

## Entry path decoder accepts non-empty UTF-8 paths and rejects empty, invalid UTF-8, error, and refused outcomes.
expect {
	[
		read_entry_path(Answered({ tag: 53, payload: "C:\\work\\pricing".to_utf8(), handles: [] })) == Ok("C:\\work\\pricing"),
		read_entry_path(Answered({ tag: 53, payload: [], handles: [] })) == Err(Unavailable),
		read_entry_path(Answered({ tag: 53, payload: [0xff], handles: [] })) == Err(Unavailable),
		read_entry_path(Answered({ tag: 54, payload: [], handles: [] })) == Err(Unavailable),
		read_entry_path(Refused) == Err(Refused),
	] == List.repeat(True, 5)
}

## Folder bookmark decoder wraps valid tokens in Bookmark and rejects empty, invalid UTF-8, error, and refused outcomes.
expect {
	expected = Files.Bookmark.from_str("bm-abcdef0123456789abcdef0123456789")
	[
		read_folder_bookmark(Answered({ tag: 55, payload: "bm-abcdef0123456789abcdef0123456789".to_utf8(), handles: [] })) == expected.map_err(|_| Unavailable),
		read_folder_bookmark(Answered({ tag: 55, payload: [], handles: [] })) == Err(Unavailable),
		read_folder_bookmark(Answered({ tag: 55, payload: [0xff], handles: [] })) == Err(Unavailable),
		read_folder_bookmark(Answered({ tag: 56, payload: [], handles: [] })) == Err(Unavailable),
		read_folder_bookmark(Refused) == Err(Refused),
	] == List.repeat(True, 5)
}

## Open bookmark decoder decodes folder snapshots and classifies missing, unavailable, malformed, and refused outcomes.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	snapshot = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 0), "pricing"), "")
	ok_name = match read_open_bookmark(Answered({ tag: 57, payload: snapshot, handles: [blob] })) {
		Ok(folder) => folder.name() == "pricing"
		Err(_) => False
	}
	[
		ok_name,
		read_open_bookmark(Answered({ tag: 57, payload: snapshot, handles: [] })).is_err(),
		read_open_bookmark(Answered({ tag: 57, payload: snapshot.append(0), handles: [blob] })).is_err(),
		read_open_bookmark(Answered({ tag: 58, payload: [1], handles: [] })) == Err(NotFound),
		read_open_bookmark(Answered({ tag: 58, payload: [2], handles: [] })) == Err(Unavailable),
		read_open_bookmark(Answered({ tag: 58, payload: [99], handles: [] })) == Err(Unavailable),
		read_open_bookmark(Refused) == Err(Refused),
	] == List.repeat(True, 7)
}

## Open folder at path decoder decodes folder snapshots and classifies all path error codes and malformed outcomes.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	snapshot = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 0), "master"), "")
	ok_name = match read_open_folder_at(Answered({ tag: 59, payload: snapshot, handles: [blob] })) {
		Ok(folder) => folder.name() == "master"
		Err(_) => False
	}
	[
		ok_name,
		read_open_folder_at(Answered({ tag: 59, payload: [], handles: [blob] })).is_err(),
		read_open_folder_at(Answered({ tag: 60, payload: [1], handles: [] })) == Err(NotFound),
		read_open_folder_at(Answered({ tag: 60, payload: [2], handles: [] })) == Err(NotADirectory),
		read_open_folder_at(Answered({ tag: 60, payload: [3], handles: [] })) == Err(InvalidPath),
		read_open_folder_at(Answered({ tag: 60, payload: [4], handles: [] })) == Err(AccessDenied),
		read_open_folder_at(Answered({ tag: 60, payload: [5], handles: [] })) == Err(Unavailable),
		read_open_folder_at(Answered({ tag: 60, payload: [], handles: [] })) == Err(Unavailable),
		read_open_folder_at(Refused) == Err(Refused),
	] == List.repeat(True, 9)
}

## Open file at path decoder decodes file snapshots and classifies all path error codes and malformed outcomes.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	snapshot = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 42), "master.txt"), "text/plain")
	ok_file = match read_open_file_at(Answered({ tag: 61, payload: snapshot, handles: [blob] })) {
		Ok(file) => file.name() == "master.txt" and file.size() == 42
		Err(_) => False
	}
	[
		ok_file,
		read_open_file_at(Answered({ tag: 61, payload: snapshot, handles: [] })).is_err(),
		read_open_file_at(Answered({ tag: 62, payload: [1], handles: [] })) == Err(NotFound),
		read_open_file_at(Answered({ tag: 62, payload: [2], handles: [] })) == Err(NotAFile),
		read_open_file_at(Answered({ tag: 62, payload: [3], handles: [] })) == Err(InvalidPath),
		read_open_file_at(Answered({ tag: 62, payload: [4], handles: [] })) == Err(AccessDenied),
		read_open_file_at(Answered({ tag: 62, payload: [5], handles: [] })) == Err(Unavailable),
		read_open_file_at(Answered({ tag: 62, payload: [99], handles: [] })) == Err(Unavailable),
		read_open_file_at(Refused) == Err(Refused),
	] == List.repeat(True, 9)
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

## Programmatic file picker encodes selection mode and filters on the wire.
expect {
	actual = encode_pick_files({
		selection: MultipleFiles,
		filters: [{ label: "CSV", extensions: ["csv", "tsv"] }],
	})
	expected =
		ServiceWire.put_u32([1], 1)
			|> ServiceWire.put_str("CSV")
			|> ServiceWire.put_u32(2)
			|> ServiceWire.put_str("csv")
			|> ServiceWire.put_str("tsv")
	actual == expected
}

## Default file picker request uses single-file selection and no filters.
expect encode_pick_files({}) == [0, 0, 0, 0, 0]

## Programmatic file picker decodes picked files, cancellation, refusal, and malformed payloads.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	one = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 9), "data.csv"), "text/csv")
	picked_payload = ServiceWire.put_u32(ServiceWire.put_u32([], 1), 2).concat(one)
	describe = |outcome| match read_pick_files(outcome) {
		Ok(PickedFiles({ files: [file], refused })) => "picked:${file.name()}:${file.size().to_str()}:${refused.to_str()}"
		Ok(PickedFiles(_)) => "picked:other"
		Ok(Canceled) => "canceled"
		Err(Unavailable) => "unavailable"
		Err(Refused) => "refused"
	}
	actual =
		\\picked: ${describe(Answered({ tag: 75, payload: picked_payload, handles: [blob] }))}
		\\canceled: ${describe(Answered({ tag: 76, payload: [], handles: [] }))}
		\\unavailable: ${describe(Answered({ tag: 77, payload: [], handles: [] }))}
		\\refused: ${describe(Refused)}
		\\bad-handles: ${describe(Answered({ tag: 75, payload: picked_payload, handles: [] }))}
		\\bad-cancel: ${describe(Answered({ tag: 76, payload: [1], handles: [] }))}
	expected =
		\\picked: picked:data.csv:9:2
		\\canceled: canceled
		\\unavailable: unavailable
		\\refused: refused
		\\bad-handles: unavailable
		\\bad-cancel: unavailable
	actual == expected
}

folder_bool_word : Bool -> Str
folder_bool_word = |value| if (value) "true" else "false"

folder_emphasis_word : [Standard, Accent, Subtle] -> Str
folder_emphasis_word = |emphasis| match emphasis {
	Standard => "standard"
	Accent => "accent"
	Subtle => "subtle"
}

folder_icon_path : [NoIcon, IconAsset(Str)] -> Str
folder_icon_path = |icon| match icon {
	NoIcon => ""
	IconAsset(path) => path
}

## Folder button wire helpers encode enabled state, emphasis, and optional icon asset paths.
expect {
	emphases = [Standard, Accent, Subtle].map(folder_emphasis_word)
	icons = [NoIcon, IconAsset("folder.ico")].map(folder_icon_path)
	flags = [Bool.True, Bool.False].map(folder_bool_word)
	emphases == ["standard", "accent", "subtle"]
		and icons == ["", "folder.ico"]
		and flags == ["true", "false"]
}

## Folder button accepts defaulted props as well as explicit enabled, icon, and emphasis options.
expect {
	_ = Engine.state(
		{},
		|local| {
			on_folder = local.set_value(|_, _| {})
			defaulted = Files.folder_button(Engine.const("Pick folder"), { on_folder: on_folder })
			styled = Files.folder_button(
				Engine.const("Choose & Open"),
				{
					on_folder,
					enabled: Engine.const(Bool.False),
					icon: Engine.const(IconAsset("folder.ico")),
					emphasis: Subtle,
				},
			)
			Engine.element("ui-vstack", [], [defaulted, styled])
		},
	)
	Bool.True
}

## Programmatic folder picker decodes a chosen folder, cancellation, refusal, and malformed payloads.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	folder_payload = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 0), "Master"), "")
	describe = |outcome| match read_pick_folder(outcome) {
		Ok(PickedFolder(folder)) => "folder:${folder.name()}"
		Ok(Canceled) => "canceled"
		Err(Unavailable) => "unavailable"
		Err(Refused) => "refused"
	}
	actual =
		\\picked: ${describe(Answered({ tag: 78, payload: folder_payload, handles: [blob] }))}
		\\canceled: ${describe(Answered({ tag: 79, payload: [], handles: [] }))}
		\\unavailable: ${describe(Answered({ tag: 80, payload: [], handles: [] }))}
		\\refused: ${describe(Refused)}
		\\missing-handle: ${describe(Answered({ tag: 78, payload: folder_payload, handles: [] }))}
		\\trailing-byte: ${describe(Answered({ tag: 78, payload: folder_payload.append(0), handles: [blob] }))}
	expected =
		\\picked: folder:Master
		\\canceled: canceled
		\\unavailable: unavailable
		\\refused: refused
		\\missing-handle: unavailable
		\\trailing-byte: unavailable
	actual == expected
}
