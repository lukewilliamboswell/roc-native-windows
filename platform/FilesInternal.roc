import engine.WireCodec
import HandleWire
import engine.EngineHost
import Effects
import Engine
import FileInternal
import ServiceWire

## Folder capabilities, persisted bookmarks, path-based open, and worker file builders.
FilesInternal := [].{

	FolderSelection : [FolderChosen(Folder), FolderRefused(FolderFailure)]

	FolderFailure : [Unavailable]

	## Why a folder listing produced no page: `Grants.files` was not registered
	## (`NotGranted`), Windows could not read the folder (`Unavailable`), the
	## listing took longer than 10 seconds (`TimedOut`), or the request was not
	## admitted or the host could not run it (`Refused`).
	FolderListError : [NotGranted, Unavailable, TimedOut, Refused]

	## Errors returned when opening a subdirectory or file relative to a folder.
	## `NotGranted` means `Grants.files` was not registered; `TimedOut` means
	## the open took longer than 10 seconds.
	FolderOpenError : [NotGranted, NotFound, InvalidName, SharingViolation, Unavailable, TimedOut, Refused]

	## An immediate child of a folder: either an ordinary file or a subdirectory.
	FolderChild : [ChildFile(Engine.File), ChildFolder(Folder)]

	## Errors returned when opening a folder or file directly by filesystem path.
	## `NotGranted` means `Grants.files` was not registered; `TimedOut` means
	## the open took longer than 10 seconds.
	PathOpenError : [NotGranted, NotFound, NotADirectory, NotAFile, InvalidPath, AccessDenied, SharingViolation, Unavailable, TimedOut, Refused]

	## Errors returned when reopening a folder from a persisted capability bookmark.
	## `NotGranted` means `Grants.files` was not registered; `TimedOut` means
	## reopening took longer than 10 seconds.
	BookmarkError : [NotGranted, NotFound, Unavailable, TimedOut, Refused]

	## Errors returned by scoped folder write operations. `NotGranted` means
	## `Grants.files` was not registered; `Refused` means the request was not
	## admitted or the host could not run it.
	FolderWriteError : [NotGranted, NotFound, AlreadyExists, InvalidPath, AccessDenied, TooLarge, Unreadable, Unavailable, Refused]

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

	folder_token : Folder -> U64
	folder_token = |folder| FileInternal.file_ref(folder.file).token

	## A chosen directory. The display name omits the location.
	Folder :: { file : Engine.File }.{

		## Show the selected folder’s name without displaying its full path.
		name : Folder -> Str
		name = |folder| folder.file.name()

		## Carry the underlying directory handle to a worker.
		encoder_for : encoding -> (Folder, state -> Try(state, err))
			where [encoding.encode_handle : encoding, { attachment : HandleWire.Attachment, metadata : List(WireCodec.Field) }, state -> Try(state, err)]
		encoder_for = |encoding| |folder, state| FileInternal.File.encoder_for(encoding)(folder.file, state)

		parser_for : encoding -> (state -> Try({ value : Folder, rest : state }, err))
			where [encoding.parse_handle : encoding, { fields : List(WireCodec.FieldKind), state : state } -> Try({ value : { attachment : HandleWire.Attachment, metadata : List(WireCodec.Field) }, rest : state }, err), encoding.invalid_value : encoding, state -> err]
		parser_for = |encoding| |state| {
			{ value: directory, rest } = FileInternal.File.parser_for(encoding)(state)?
			Ok({ value: { file: directory }, rest })
		}

		## Equal folders share the same host handle and display name.
		is_eq : Folder, Folder -> Bool
		is_eq = |a, b| a.file == b.file

		## Request immediate ordinary files, in UTF-16 filename order, up to the
		## limit (1 through 256), optionally resuming after a previous filename.
		files : Folder, FolderFilesProps -> Engine.Ask(FolderListing, FolderListError)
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
		children : Folder, FolderChildrenProps -> Engine.Ask(FolderChildren, FolderListError)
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

		## Request immediate entries (files and subdirectories) of a folder.
		## Alias of `Folder.children`.
		entries : Folder, FolderChildrenProps -> Engine.Ask(FolderChildren, FolderListError)
		entries = |folder, props| Folder.children(folder, props)

		## Request immediate subdirectories, in UTF-16 name order, up to the
		## limit (1 through 256), optionally resuming after a previous folder name.
		subdirectories : Folder, FolderChildrenProps -> Engine.Ask(FolderSubdirectories, FolderListError)
		subdirectories = |folder, props| EngineHost.service_ask(
			{
				kind: folder_subdirectories_kind,
				payload: list_payload(folder.file, props.limit, props.after),
				handles: [FileInternal.blob_handle(folder.file)],
				policy: one_shot_policy,
				local_refusal: None,
			},
			read_folder_subdirectories,
		)

		## Traverse descendants recursively without opening per-file handles,
		## returning relative `/` paths, leaf names, entry kinds, and file byte sizes.
		walk : Folder, WalkProps -> Engine.Ask(FolderWalk, FolderListError)
		walk = |folder, props| EngineHost.service_ask(
			{
				kind: folder_walk_kind,
				payload: walk_payload(folder.file, props),
				handles: [FileInternal.blob_handle(folder.file)],
				policy: one_shot_policy,
				local_refusal: None,
			},
			read_folder_walk,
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
		path : Folder -> Engine.Ask(Str, [NotGranted, Unavailable, Refused])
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
		bookmark : Folder -> Engine.Ask(Bookmark, [NotGranted, Unavailable, Refused])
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

	## One page of subdirectories returned by `Folder.subdirectories`.
	FolderSubdirectories : {
		folders : List(Folder),
		completeness : [Complete, Partial({ limit_reached : Bool, skipped_entries : Bool })],
	}

	## Defaults to 4,096 entries and depth 32 (capped at 16,384 entries and depth 64).
	WalkProps := { max_entries : U32 ?? 4096, max_depth : U16 ?? 32 }

	## A recursive descendant entry discovered by `Folder.walk`.
	WalkEntry : {
		path : Str,
		name : Str,
		kind : [File, Folder],
		size : U64,
	}

	## Recursive directory traversal result returned by `Folder.walk`.
	FolderWalk : {
		entries : List(WalkEntry),
		completeness : [Complete, Partial({ limit_reached : Bool, skipped_entries : Bool })],
	}

	## Change classification emitted by `Files.watch_paths`.
	WatchChangeKind : [Modified, Removed]

	## A debounced change event for one explicitly watched file path.
	WatchEvent : { path : Str, kind : WatchChangeKind }

	## Typed failures returned by `Files.watch_paths`.
	WatchError : [NotGranted, InvalidPath, Unavailable, Refused]

	## Paths to watch and per-path debounce window in milliseconds (default 200 ms).
	WatchPathsProps := { paths : List(Str), debounce_ms : U32 ?? 200 }

	## Watch exact file paths for modifications, atomic replacements, and
	## removals, ignoring temporary `~$*` Office lock files. Requires `Grants.files`.
	watch_paths : WatchPathsProps -> Engine.Ask(WatchEvent, WatchError)
	watch_paths = |props| EngineHost.service_ask(
		{
			kind: watch_paths_kind,
			payload: encode_watch_paths(props),
			handles: [],
			policy: { dispose: Cancel, supersede: Cancel, keep_current: Forbid, delivery: Subscription, exclusive: 0 },
			local_refusal: None,
		},
		read_watch_paths,
	)

	## Result reported after writing to a deferred `SaveTarget`.
	SaveTargetWriteResult : { name : Str, path : Str, bytes_written : U64 }

	## Deferred destination bound by `Files.pick_save_file` or `Ui.save_file_button`.
	## Inspect `target.path()` before calling `target.write(...)`; rejecting a
	## destination without calling `write` leaves the disk untouched.
	SaveTarget :: { blob : EngineHost.HostHandle, name : Str, path : Str }.{

		## Display leaf name of the chosen save destination.
		name : SaveTarget -> Str
		name = |target| target.name

		## Native filesystem path of the chosen save destination.
		path : SaveTarget -> Str
		path = |target| target.path

		## Write bytes, UTF-8 text, or a file handle into this save target once.
		write : SaveTarget, SavePayload -> Engine.Ask(SaveTargetWriteResult, SaveError)
		write = |target, payload| {
			encoded = encode_write_save_target(target, payload)
			EngineHost.service_ask(
				{
					kind: write_save_target_kind,
					payload: encoded.payload,
					handles: encoded.handles,
					policy: one_shot_policy,
					local_refusal: if (encoded.too_large) Refused([3]) else None,
				},
				read_write_save_target,
			)
		}
	}

	## Options for opening the native Windows Save As dialog without writing yet.
	PickSaveFileProps := {
		suggested_name : Str ?? "",
		filters : List(FileFilter) ?? [],
		default_extension : [NoDefaultExtension, Extension(Str)] ?? NoDefaultExtension,
	}

	## Outcome of `Files.pick_save_file`: a deferred write target or `Cancelled`.
	PickSaveFileResult : [Chosen(SaveTarget), Cancelled]

	## Typed failures returned when opening the Save As target picker.
	PickSaveFileError : [NotGranted, NotAllowed, AccessDenied, InvalidName, Unavailable, Refused]

	## Outcome of `Ui.save_file_button`: a deferred write target, cancellation, or refusal.
	SaveFileButtonResult : [SaveTargetChosen(SaveTarget), SaveTargetCancelled, SaveTargetRefused(PickSaveFileError)]

	## Internal constructor used by `Ui.save_file_button` to wrap a host-granted save target.
	save_target_from_file : Engine.File -> SaveTarget
	save_target_from_file = |file| SaveTarget.{
		blob: FileInternal.blob_handle(file),
		name: file.name(),
		path: file.mime(),
	}

	## Internal constructor used by `Ui.folder_button` to wrap a host-granted folder handle.
	folder_from_file : Engine.File -> Folder
	folder_from_file = |file| Folder.{ file }

	## Request the native filesystem path of a held file.
	## Temporary worker files and decoded rasters answer `Err(Unavailable)`.
	file_path : Engine.File -> Engine.Ask(Str, [NotGranted, Unavailable, Refused])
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

	## Payload to write in `Files.save_file`: inline `Bytes` or UTF-8 `Text`
	## (up to 64 MiB), or an existing `Engine.File` handle streamed off the UI thread.
	SavePayload : [Bytes(List(U8)), Text(Str), File(Engine.File)]

	## Options and payload for opening the native Windows Save As dialog.
	SaveFileProps := {
		suggested_name : Str,
		filters : List(FileFilter) ?? [],
		default_extension : [NoDefaultExtension, Extension(Str)] ?? NoDefaultExtension,
		payload : SavePayload,
	}

	## Outcome of `Files.save_file`: the confirmed file name and byte count, or `Cancelled`.
	SaveResult : [Saved({ name : Str, bytes_written : U64 }), Cancelled]

	## Typed failures returned by `Files.save_file`.
	SaveError : [NotGranted, NotAllowed, TooLarge, AccessDenied, DiskFull, InvalidName, Unavailable, Refused]

	## Open the native Windows file picker programmatically (for toolbar actions,
	## menus, or keyboard shortcuts).
	pick_files : PickFilesProps -> Engine.Ask(PickFilesResult, [NotGranted, Unavailable, Refused])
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
	pick_folder : {} -> Engine.Ask(PickFolderResult, [NotGranted, Unavailable, Refused])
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

	## Open the native Windows Save As dialog and write bytes, UTF-8 text, or
	## an existing file handle to the user-chosen destination. Requires
	## `Grants.files` and active user-gesture authority. Inline `Bytes` and
	## `Text` payloads are capped at 64 MiB; `File` streams off the UI thread.
	save_file : SaveFileProps -> Engine.Ask(SaveResult, SaveError)
	save_file = |props| {
		encoded = encode_save_file(props)
		EngineHost.service_ask(
			{
				kind: save_file_kind,
				payload: encoded.payload,
				handles: encoded.handles,
				policy: one_shot_policy,
				local_refusal: if (encoded.too_large) Refused([3]) else None,
			},
			read_save_file,
		)
	}

	## Open the native Windows Save As dialog and return a deferred `SaveTarget`
	## carrying the chosen path before anything is created or truncated on disk.
	## Requires `Grants.files` and active user-gesture authority.
	pick_save_file : PickSaveFileProps -> Engine.Ask(PickSaveFileResult, PickSaveFileError)
	pick_save_file = |props| EngineHost.service_ask(
		{
			kind: pick_save_target_kind,
			payload: encode_pick_save_file(props),
			handles: [],
			policy: one_shot_policy,
			local_refusal: None,
		},
		read_pick_save_file,
	)

	## How a builder starts: the new file's `name`, its media `mime` type
	## (`Auto`: the type of the file it starts from, or none), and what it
	## starts with: nothing (`Empty`), or a copy of a file the job holds
	## (`From(file)`).
	BuildProps : FileInternal.BuildProps

	## How far a builder would go: its `limit` in bytes, the bytes it holds
	## (`size`) and the bytes a refused call would have added (`adding`).
	BuildLimit : FileInternal.BuildLimit

	## Why a finished builder could not be written out.
	WriteProblem : FileInternal.WriteProblem

	## Every reason a builder operation answers instead of doing it:
	## `TooLarge`, `Unreadable`, `TooManyHandles` and `Unwritable`. Each
	## operation answers some of them, so `?` gathers exactly the ones a
	## job's code can meet; this names them all, for a task's error type.
	BuildError : FileInternal.BuildError

	## In a task's job: a new builder for a file the job writes. Append to
	## it with `append!` and `append_file!`, then `finish!` it into an
	## immutable file the job can return in its answer. A builder holds at
	## most 64 MiB, whatever else the job writes. Answers:
	##
	## - `TooLarge`: `From(file)` is more than a builder holds (`size` is
	##   0), checked before anything is read;
	## - `Unreadable`: `From(file)` changed or went away;
	## - `TooManyHandles`: the job holds as many handles as it may, the
	##   files it was given included.
	build! : BuildProps => Try(Engine.Builder, [TooLarge(BuildLimit), Unreadable, TooManyHandles({ limit : U64 })])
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

save_file_kind : U16
save_file_kind = 65

save_file_ok_tag : U16
save_file_ok_tag = 264

save_file_err_tag : U16
save_file_err_tag = 265

watch_paths_kind : U16
watch_paths_kind = 66

watch_event_tag : U16
watch_event_tag = 266

watch_error_tag : U16
watch_error_tag = 267

pick_save_target_kind : U16
pick_save_target_kind = 68

pick_save_target_ok_tag : U16
pick_save_target_ok_tag = 274

pick_save_target_err_tag : U16
pick_save_target_err_tag = 275

write_save_target_kind : U16
write_save_target_kind = 69

write_save_target_ok_tag : U16
write_save_target_ok_tag = 276

write_save_target_err_tag : U16
write_save_target_err_tag = 277

folder_subdirectories_kind : U16
folder_subdirectories_kind = 70

folder_subdirectories_ok_tag : U16
folder_subdirectories_ok_tag = 278

folder_subdirectories_err_tag : U16
folder_subdirectories_err_tag = 279

folder_walk_kind : U16
folder_walk_kind = 71

folder_walk_ok_tag : U16
folder_walk_ok_tag = 280

folder_walk_err_tag : U16
folder_walk_err_tag = 281

max_inline_write_bytes : U64
max_inline_write_bytes = 33_554_432

max_save_inline_bytes : U64
max_save_inline_bytes = 67_108_864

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

walk_payload : Engine.File, FilesInternal.WalkProps -> List(U8)
walk_payload = |file, props| {
	max_entries = props.max_entries.max(1).min(16_384)
	max_depth = props.max_depth.max(1).min(64)
	{ start, len, .. } = FileInternal.file_ref(file)
	put_u16(ServiceWire.put_u32(ServiceWire.put_u64(ServiceWire.put_u64([], start), len), max_entries), max_depth)
}

encode_watch_paths : FilesInternal.WatchPathsProps -> List(U8)
encode_watch_paths = |props| {
	if props.paths.len() > 4294967295 {
		crash "contract: watched path count exceeds wire width"
	}
	header = ServiceWire.put_u32(ServiceWire.put_u32([], props.debounce_ms), props.paths.len().to_u32_wrap())
	props.paths.fold(header, |acc, path| ServiceWire.put_str(acc, path))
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

## Contract violations detected while decoding a host file-service answer.
ContractError : [
	UnrelatedResult,
	UnknownOpenErrorCode(U8),
	UnknownListErrorCode(U8),
	UnknownWriteErrorCode(U8),
	UnknownPathErrorCode(U8),
	UnknownSaveErrorCode(U8),
	UnknownPickSaveErrorCode(U8),
	UnknownWatchErrorCode(U8),
	InvalidSavePayload,
	InvalidPickSavePayload,
	InvalidWatchPayload,
	InvalidWalkPayload,
	ChildrenCountMismatch,
	UnknownChildKind,
	InvalidPathPayload,
	EmptyBookmark,
	InvalidBookmarkUtf8,
	InvalidCreatedDirSnapshot,
	FileWire(FileInternal.WireError),
	Wire(ServiceWire.WireError),
]

format_contract_error : ContractError -> Str
format_contract_error = |err| match err {
	UnrelatedResult => "an unrelated result"
	UnknownOpenErrorCode(code) => "unknown folder open error code ${code.to_str()}"
	UnknownListErrorCode(code) => "unknown folder listing error code ${code.to_str()}"
	UnknownWriteErrorCode(code) => "unknown folder write error code ${code.to_str()}"
	UnknownPathErrorCode(code) => "unknown path open error code ${code.to_str()}"
	UnknownSaveErrorCode(code) => "unknown save file error code ${code.to_str()}"
	UnknownPickSaveErrorCode(code) => "unknown save picker error code ${code.to_str()}"
	UnknownWatchErrorCode(code) => "unknown file watch error code ${code.to_str()}"
	InvalidSavePayload => "a save file reply with an empty name or trailing bytes"
	InvalidPickSavePayload => "a save target picker reply with an empty name, empty path, or trailing bytes"
	InvalidWatchPayload => "a file watch event with an unknown kind, empty path, or trailing bytes"
	InvalidWalkPayload => "a folder walk reply with an unknown entry kind or trailing bytes"
	ChildrenCountMismatch => "a children count that does not match its handles"
	UnknownChildKind => "an unknown child kind"
	InvalidPathPayload => "a path that is empty or not UTF-8"
	EmptyBookmark => "an empty bookmark"
	InvalidBookmarkUtf8 => "a bookmark that is not UTF-8"
	InvalidCreatedDirSnapshot => "a created directory with a size or media type"
	FileWire(wire_err) => FileInternal.format_wire_error(wire_err)
	Wire(wire_err) => ServiceWire.format_wire_error(wire_err)
}

## Accept a decoded answer, or stop on one outside the service's contract. A
## decoder answers `Err(problem)` only for such an answer; every failure the
## host can report is an inner `Err` the app handles.
checked : Str, Try(Try(value, error), ContractError) -> Try(value, error)
checked = |service, decoded| match decoded {
	Ok(result) => result
	Err(problem) => crash "contract: ${service} received ${format_contract_error(problem)}"
}

decode_open_error : U8 -> Try(FilesInternal.FolderOpenError, [UnknownOpenErrorCode(U8)])
decode_open_error = |code| match code {
	1 => Ok(NotFound)
	2 => Ok(InvalidName)
	3 => Ok(Unavailable)
	4 => Ok(TimedOut)
	5 => Ok(Refused)
	6 => Ok(SharingViolation)
	253 => Ok(NotGranted)
	_ => Err(UnknownOpenErrorCode(code))
}

decode_list_error : U8 -> Try(FilesInternal.FolderListError, [UnknownListErrorCode(U8)])
decode_list_error = |code| match code {
	1 => Ok(Unavailable)
	2 => Ok(TimedOut)
	3 => Ok(Refused)
	253 => Ok(NotGranted)
	_ => Err(UnknownListErrorCode(code))
}

conflict_byte : FilesInternal.ConflictPolicy -> U8
conflict_byte = |policy| match policy {
	FailIfExists => 0
	Overwrite => 1
}

decode_write_error : U8 -> Try(FilesInternal.FolderWriteError, [UnknownWriteErrorCode(U8)])
decode_write_error = |code| match code {
	1 => Ok(NotFound)
	2 => Ok(AlreadyExists)
	3 => Ok(InvalidPath)
	4 => Ok(AccessDenied)
	5 => Ok(TooLarge)
	6 => Ok(Unreadable)
	7 => Ok(Unavailable)
	8 => Ok(Refused)
	253 => Ok(NotGranted)
	_ => Err(UnknownWriteErrorCode(code))
}

decode_write_failure : U16, EngineHost.ServiceOutcome -> Try(Try(value, FilesInternal.FolderWriteError), ContractError)
decode_write_failure = |err_tag, outcome| match outcome {
	Refused => Ok(Err(Refused))
	LocalRefused([5]) => Ok(Err(TooLarge))
	Answered({ tag, payload: [code], handles: [] }) if tag == err_tag => Ok(Err(decode_write_error(code) ? |UnknownWriteErrorCode(c)| UnknownWriteErrorCode(c)))
	_ => Err(UnrelatedResult)
}

encode_filters : List(U8), List(FilesInternal.FileFilter) -> List(U8)
encode_filters = |bytes, filters| {
	if filters.len() > 4294967295 {
		crash "contract: file filter count exceeds wire width"
	}
	header = ServiceWire.put_u32(bytes, filters.len().to_u32_wrap())
	filters.fold(
		header,
		|out, filter| {
			if filter.extensions.len() > 4294967295 {
				crash "contract: file filter extension count exceeds wire width"
			}
			with_label = ServiceWire.put_u32(ServiceWire.put_str(out, filter.label), filter.extensions.len().to_u32_wrap())
			filter.extensions.fold(with_label, |acc, ext| ServiceWire.put_str(acc, ext))
		},
	)
}

encode_pick_files : FilesInternal.PickFilesProps -> List(U8)
encode_pick_files = |props| {
	multiple : U8
	multiple = match props.selection {
		SingleFile => 0
		MultipleFiles => 1
	}
	encode_filters([multiple], props.filters)
}

encode_save_file : FilesInternal.SaveFileProps -> { payload : List(U8), handles : List(EngineHost.HostHandle), too_large : Bool }
encode_save_file = |props| {
	too_large = match props.payload {
		Bytes(bytes) => bytes.len() > max_save_inline_bytes
		Text(text) => text.to_utf8().len() > max_save_inline_bytes
		File(_) => Bool.False
	}
	if too_large {
		return { payload: [], handles: [], too_large: Bool.True }
	}
	with_name = ServiceWire.put_str([], props.suggested_name)
	with_filters = encode_filters(with_name, props.filters)
	with_ext = match props.default_extension {
		NoDefaultExtension => with_filters.append(0)
		Extension(ext) => ServiceWire.put_str(with_filters.append(1), ext)
	}
	match props.payload {
		Bytes(bytes) => {
			payload = ServiceWire.put_u32(with_ext.append(0), bytes.len().to_u32_wrap()).concat(bytes)
			{ payload, handles: [], too_large: Bool.False }
		}
		Text(text) => {
			payload = ServiceWire.put_str(with_ext.append(1), text)
			{ payload, handles: [], too_large: Bool.False }
		}
		File(file) => {
			{ start, len, .. } = FileInternal.file_ref(file)
			payload = ServiceWire.put_u64(ServiceWire.put_u64(with_ext.append(2), start), len)
			{ payload, handles: [FileInternal.blob_handle(file)], too_large: Bool.False }
		}
	}
}

encode_pick_save_file : FilesInternal.PickSaveFileProps -> List(U8)
encode_pick_save_file = |props| {
	with_name = ServiceWire.put_str([], props.suggested_name)
	with_filters = encode_filters(with_name, props.filters)
	match props.default_extension {
		NoDefaultExtension => with_filters.append(0)
		Extension(ext) => ServiceWire.put_str(with_filters.append(1), ext)
	}
}

encode_write_save_target : FilesInternal.SaveTarget, FilesInternal.SavePayload -> { payload : List(U8), handles : List(EngineHost.HostHandle), too_large : Bool }
encode_write_save_target = |target, payload| {
	too_large = match payload {
		Bytes(bytes) => bytes.len() > max_save_inline_bytes
		Text(text) => text.to_utf8().len() > max_save_inline_bytes
		File(_) => Bool.False
	}
	if too_large {
		return { payload: [], handles: [], too_large: Bool.True }
	}
	match payload {
		Bytes(bytes) => {
			wire = ServiceWire.put_u32([0], bytes.len().to_u32_wrap()).concat(bytes)
			{ payload: wire, handles: [target.blob], too_large: Bool.False }
		}
		Text(text) => {
			wire = ServiceWire.put_str([1], text)
			{ payload: wire, handles: [target.blob], too_large: Bool.False }
		}
		File(file) => {
			{ start, len, .. } = FileInternal.file_ref(file)
			wire = ServiceWire.put_u64(ServiceWire.put_u64([2], start), len)
			{ payload: wire, handles: [target.blob, FileInternal.blob_handle(file)], too_large: Bool.False }
		}
	}
}

decode_pick_save_error : U8 -> Try(FilesInternal.PickSaveFileError, [UnknownPickSaveErrorCode(U8)])
decode_pick_save_error = |code| match code {
	1 => Ok(NotGranted)
	2 => Ok(NotAllowed)
	3 => Ok(AccessDenied)
	4 => Ok(InvalidName)
	5 => Ok(Unavailable)
	6 => Ok(Refused)
	_ => Err(UnknownPickSaveErrorCode(code))
}

read_pick_save_file : EngineHost.ServiceOutcome -> Try(FilesInternal.PickSaveFileResult, FilesInternal.PickSaveFileError)
read_pick_save_file = |outcome| checked("a save target picker", decode_pick_save_file(outcome))

decode_pick_save_file : EngineHost.ServiceOutcome -> Try(Try(FilesInternal.PickSaveFileResult, FilesInternal.PickSaveFileError), ContractError)
decode_pick_save_file = |outcome| match outcome {
	Refused => Ok(Err(Refused))
	Answered({ tag, payload: [0], handles: [] }) if tag == pick_save_target_ok_tag => Ok(Ok(Cancelled))
	Answered({ tag, payload: [1, .. as rest], handles: [blob] }) if tag == pick_save_target_ok_tag => {
		(name, next) = ServiceWire.get_str(rest, 0) ? |err| Wire(err)
		(path, end) = ServiceWire.get_str(rest, next) ? |err| Wire(err)
		if end != rest.len() or name.is_empty() or path.is_empty() {
			return Err(InvalidPickSavePayload)
		}
		Ok(Ok(Chosen(FilesInternal.SaveTarget.{ blob, name, path })))
	}
	Answered({ tag, payload: [code], handles: [] }) if tag == pick_save_target_err_tag =>
		Ok(Err(decode_pick_save_error(code) ? |UnknownPickSaveErrorCode(c)| UnknownPickSaveErrorCode(c)))
	_ => Err(UnrelatedResult)
}

read_write_save_target : EngineHost.ServiceOutcome -> Try(FilesInternal.SaveTargetWriteResult, FilesInternal.SaveError)
read_write_save_target = |outcome| checked("a save target write", decode_write_save_target(outcome))

decode_write_save_target : EngineHost.ServiceOutcome -> Try(Try(FilesInternal.SaveTargetWriteResult, FilesInternal.SaveError), ContractError)
decode_write_save_target = |outcome| match outcome {
	Refused => Ok(Err(Refused))
	LocalRefused([3]) => Ok(Err(TooLarge))
	Answered({ tag, payload, handles: [] }) if tag == write_save_target_ok_tag => {
		bytes_written = ServiceWire.get_u64(payload, 0) ? |_| Wire(ShortOperand)
		(name, next) = ServiceWire.get_str(payload, 8) ? |err| Wire(err)
		(path, end) = ServiceWire.get_str(payload, next) ? |err| Wire(err)
		if end != payload.len() or name.is_empty() or path.is_empty() {
			return Err(InvalidSavePayload)
		}
		Ok(Ok({ name, path, bytes_written }))
	}
	Answered({ tag, payload: [code], handles: [] }) if tag == write_save_target_err_tag =>
		Ok(Err(decode_save_error(code) ? |UnknownSaveErrorCode(c)| UnknownSaveErrorCode(c)))
	_ => Err(UnrelatedResult)
}

read_watch_paths : EngineHost.ServiceOutcome -> Try(FilesInternal.WatchEvent, FilesInternal.WatchError)
read_watch_paths = |outcome| checked("a file watcher", decode_watch_paths(outcome))

decode_watch_paths : EngineHost.ServiceOutcome -> Try(Try(FilesInternal.WatchEvent, FilesInternal.WatchError), ContractError)
decode_watch_paths = |outcome| match outcome {
	Refused => Ok(Err(Refused))
	Answered({ tag, payload: [kind_byte, .. as rest], handles: [] }) if tag == watch_event_tag => {
		kind = match kind_byte {
			0 => Modified
			1 => Removed
			_ => return Err(InvalidWatchPayload)
		}
		(path, end) = ServiceWire.get_str(rest, 0) ? |err| Wire(err)
		if end != rest.len() or path.is_empty() {
			return Err(InvalidWatchPayload)
		}
		Ok(Ok({ path, kind }))
	}
	Answered({ tag, payload: [code], handles: [] }) if tag == watch_error_tag => match code {
		1 => Ok(Err(InvalidPath))
		2 => Ok(Err(Unavailable))
		3 => Ok(Err(Refused))
		253 => Ok(Err(NotGranted))
		_ => Err(UnknownWatchErrorCode(code))
	}
	_ => Err(UnrelatedResult)
}

decode_save_error : U8 -> Try(FilesInternal.SaveError, [UnknownSaveErrorCode(U8)])
decode_save_error = |code| match code {
	1 => Ok(NotGranted)
	2 => Ok(NotAllowed)
	3 => Ok(TooLarge)
	4 => Ok(AccessDenied)
	5 => Ok(DiskFull)
	6 => Ok(InvalidName)
	7 => Ok(Unavailable)
	8 => Ok(Refused)
	_ => Err(UnknownSaveErrorCode(code))
}

read_save_file : EngineHost.ServiceOutcome -> Try(FilesInternal.SaveResult, FilesInternal.SaveError)
read_save_file = |outcome| checked("a file save", decode_save_file(outcome))

decode_save_file : EngineHost.ServiceOutcome -> Try(Try(FilesInternal.SaveResult, FilesInternal.SaveError), ContractError)
decode_save_file = |outcome| match outcome {
	Refused => Ok(Err(Refused))
	LocalRefused([3]) => Ok(Err(TooLarge))
	Answered({ tag, payload: [0], handles: [] }) if tag == save_file_ok_tag => Ok(Ok(Cancelled))
	Answered({ tag, payload: [1, .. as rest], handles: [] }) if tag == save_file_ok_tag => {
		bytes_written = ServiceWire.get_u64(rest, 0) ? |_| Wire(ShortOperand)
		(name, end) = ServiceWire.get_str(rest, 8) ? |err| Wire(err)
		if end != rest.len() or name.is_empty() {
			return Err(InvalidSavePayload)
		}
		Ok(Ok(Saved({ name, bytes_written })))
	}
	Answered({ tag, payload: [code], handles: [] }) if tag == save_file_err_tag =>
		Ok(Err(decode_save_error(code) ? |UnknownSaveErrorCode(c)| UnknownSaveErrorCode(c)))
	_ => Err(UnrelatedResult)
}

read_pick_files : EngineHost.ServiceOutcome -> Try(FilesInternal.PickFilesResult, [NotGranted, Unavailable, Refused])
read_pick_files = |outcome| checked("the file picker", decode_pick_files(outcome))

decode_pick_files : EngineHost.ServiceOutcome -> Try(Try(FilesInternal.PickFilesResult, [NotGranted, Unavailable, Refused]), ContractError)
decode_pick_files = |outcome| match outcome {
	Refused => Ok(Err(Refused))
	Answered({ tag: 75, payload, handles }) => Ok(Ok(PickedFiles(FileInternal.decode_received(payload, handles) ? |err| FileWire(err))))
	Answered({ tag: 76, payload: [], handles: [] }) => Ok(Ok(Canceled))
	Answered({ tag: 77, payload: [253], handles: [] }) => Ok(Err(NotGranted))
	Answered({ tag: 77, payload: [], handles: [] }) => Ok(Err(Unavailable))
	_ => Err(UnrelatedResult)
}

read_pick_folder : EngineHost.ServiceOutcome -> Try(FilesInternal.PickFolderResult, [NotGranted, Unavailable, Refused])
read_pick_folder = |outcome| checked("the folder picker", decode_pick_folder(outcome))

decode_pick_folder : EngineHost.ServiceOutcome -> Try(Try(FilesInternal.PickFolderResult, [NotGranted, Unavailable, Refused]), ContractError)
decode_pick_folder = |outcome| match outcome {
	Refused => Ok(Err(Refused))
	Answered({ tag: 78, payload, handles: [handle] }) =>
		Ok(Ok(PickedFolder(FilesInternal.Folder.{ file: FileInternal.decode_single_snapshot(payload, handle) ? |err| FileWire(err) })))
	Answered({ tag: 79, payload: [], handles: [] }) => Ok(Ok(Canceled))
	Answered({ tag: 80, payload: [253], handles: [] }) => Ok(Err(NotGranted))
	Answered({ tag: 80, payload: [], handles: [] }) => Ok(Err(Unavailable))
	_ => Err(UnrelatedResult)
}

read_folder_files : EngineHost.ServiceOutcome -> Try(FilesInternal.FolderListing, FilesInternal.FolderListError)
read_folder_files = |outcome| checked("a folder listing", decode_folder_files(outcome))

decode_folder_files : EngineHost.ServiceOutcome -> Try(Try(FilesInternal.FolderListing, FilesInternal.FolderListError), ContractError)
decode_folder_files = |outcome| match outcome {
	Answered({ tag: 40, payload: [flags, .. as rest], handles }) if flags <= 3 =>
		Ok(Ok({ files: FileInternal.decode_snapshot_list(rest, handles) ? |err| FileWire(err), completeness: decode_completeness(flags) }))
	Answered({ tag: 41, payload: [code], handles: [] }) => Ok(Err(decode_list_error(code) ? |UnknownListErrorCode(c)| UnknownListErrorCode(c)))
	Refused => Ok(Err(Refused))
	_ => Err(UnrelatedResult)
}

read_folder_children : EngineHost.ServiceOutcome -> Try(FilesInternal.FolderChildren, FilesInternal.FolderListError)
read_folder_children = |outcome| checked("a folder children listing", decode_folder_children(outcome))

decode_folder_children : EngineHost.ServiceOutcome -> Try(Try(FilesInternal.FolderChildren, FilesInternal.FolderListError), ContractError)
decode_folder_children = |outcome| match outcome {
	Answered({ tag: 51, payload: [flags, .. as rest], handles }) if flags <= 3 => {
		n = (ServiceWire.get_u32(rest, 0) ? |_| Wire(ShortOperand)).to_u64()
		if n != handles.len() or n > rest.len() - 4 {
			return Err(ChildrenCountMismatch)
		}
		kinds = rest.sublist({ start: 4, len: n })
		snapshot_bytes = rest.sublist({ start: 0, len: 4 }).concat(rest.drop_first(4 + n))
		files = FileInternal.decode_snapshot_list(snapshot_bytes, handles) ? |err| FileWire(err)
		var $children = List.with_capacity(files.len())
		var $index = 0.U64
		for file in files {
			match kinds.get($index) {
				Ok(0) => {
					$children = $children.append(ChildFile(file))
				}
				Ok(1) => {
					$children = $children.append(ChildFolder(FilesInternal.Folder.{ file }))
				}
				_ => {
					return Err(UnknownChildKind)
				}
			}
			$index = $index + 1
		}
		Ok(Ok({ children: $children, completeness: decode_completeness(flags) }))
	}
	Answered({ tag: 52, payload: [code], handles: [] }) => Ok(Err(decode_list_error(code) ? |UnknownListErrorCode(c)| UnknownListErrorCode(c)))
	Refused => Ok(Err(Refused))
	_ => Err(UnrelatedResult)
}

read_folder_subdirectories : EngineHost.ServiceOutcome -> Try(FilesInternal.FolderSubdirectories, FilesInternal.FolderListError)
read_folder_subdirectories = |outcome| checked("a folder subdirectories listing", decode_folder_subdirectories(outcome))

decode_folder_subdirectories : EngineHost.ServiceOutcome -> Try(Try(FilesInternal.FolderSubdirectories, FilesInternal.FolderListError), ContractError)
decode_folder_subdirectories = |outcome| match outcome {
	Answered({ tag, payload: [flags, .. as rest], handles }) if tag == folder_subdirectories_ok_tag and flags <= 3 => {
		files = FileInternal.decode_snapshot_list(rest, handles) ? |err| FileWire(err)
		folders = files.map(|file| FilesInternal.Folder.{ file })
		Ok(Ok({ folders, completeness: decode_completeness(flags) }))
	}
	Answered({ tag, payload: [code], handles: [] }) if tag == folder_subdirectories_err_tag =>
		Ok(Err(decode_list_error(code) ? |UnknownListErrorCode(c)| UnknownListErrorCode(c)))
	Refused => Ok(Err(Refused))
	_ => Err(UnrelatedResult)
}

read_folder_walk : EngineHost.ServiceOutcome -> Try(FilesInternal.FolderWalk, FilesInternal.FolderListError)
read_folder_walk = |outcome| checked("a folder recursive walk", decode_folder_walk(outcome))

decode_folder_walk : EngineHost.ServiceOutcome -> Try(Try(FilesInternal.FolderWalk, FilesInternal.FolderListError), ContractError)
decode_folder_walk = |outcome| match outcome {
	Answered({ tag, payload: [flags, .. as rest], handles: [] }) if tag == folder_walk_ok_tag and flags <= 3 => {
		count = (ServiceWire.get_u32(rest, 0) ? |_| Wire(ShortOperand)).to_u64()
		var $entries = List.with_capacity(count)
		var $at = 4.U64
		var $index = 0.U64
		while $index < count {
			(path, next_a) = ServiceWire.get_str(rest, $at) ? |err| Wire(err)
			(name, next_b) = ServiceWire.get_str(rest, next_a) ? |err| Wire(err)
			kind_byte = rest.get(next_b) ? |_| Wire(ShortOperand)
			kind = match kind_byte {
				0 => File
				1 => Folder
				_ => return Err(InvalidWalkPayload)
			}
			size = ServiceWire.get_u64(rest, next_b + 1) ? |_| Wire(ShortOperand)
			$entries = $entries.append({ path, name, kind, size })
			$at = next_b + 9
			$index = $index + 1
		}
		if $at != rest.len() {
			return Err(InvalidWalkPayload)
		}
		Ok(Ok({ entries: $entries, completeness: decode_completeness(flags) }))
	}
	Answered({ tag, payload: [code], handles: [] }) if tag == folder_walk_err_tag =>
		Ok(Err(decode_list_error(code) ? |UnknownListErrorCode(c)| UnknownListErrorCode(c)))
	Refused => Ok(Err(Refused))
	_ => Err(UnrelatedResult)
}

read_folder_subdirectory : EngineHost.ServiceOutcome -> Try(FilesInternal.Folder, FilesInternal.FolderOpenError)
read_folder_subdirectory = |outcome| checked("a subdirectory open", decode_folder_subdirectory(outcome))

decode_folder_subdirectory : EngineHost.ServiceOutcome -> Try(Try(FilesInternal.Folder, FilesInternal.FolderOpenError), ContractError)
decode_folder_subdirectory = |outcome| match outcome {
	Refused => Ok(Err(Refused))
	Answered({ tag: 47, payload, handles: [blob] }) => Ok(Ok(FilesInternal.Folder.{ file: FileInternal.decode_single_snapshot(payload, blob) ? |err| FileWire(err) }))
	Answered({ tag: 48, payload: [code], handles: [] }) => Ok(Err(decode_open_error(code) ? |UnknownOpenErrorCode(c)| UnknownOpenErrorCode(c)))
	_ => Err(UnrelatedResult)
}

read_folder_file : EngineHost.ServiceOutcome -> Try(Engine.File, FilesInternal.FolderOpenError)
read_folder_file = |outcome| checked("a folder file open", decode_folder_file(outcome))

decode_folder_file : EngineHost.ServiceOutcome -> Try(Try(Engine.File, FilesInternal.FolderOpenError), ContractError)
decode_folder_file = |outcome| match outcome {
	Refused => Ok(Err(Refused))
	Answered({ tag: 49, payload, handles: [blob] }) => Ok(Ok(FileInternal.decode_single_snapshot(payload, blob) ? |err| FileWire(err)))
	Answered({ tag: 50, payload: [code], handles: [] }) => Ok(Err(decode_open_error(code) ? |UnknownOpenErrorCode(c)| UnknownOpenErrorCode(c)))
	_ => Err(UnrelatedResult)
}

read_entry_path : EngineHost.ServiceOutcome -> Try(Str, [NotGranted, Unavailable, Refused])
read_entry_path = |outcome| checked("a path request", decode_entry_path(outcome))

decode_entry_path : EngineHost.ServiceOutcome -> Try(Try(Str, [NotGranted, Unavailable, Refused]), ContractError)
decode_entry_path = |outcome| match outcome {
	Refused => Ok(Err(Refused))
	Answered({ tag: 53, payload, handles: [] }) =>
		match Str.from_utf8(payload) {
			Ok(path) if !path.is_empty() => Ok(Ok(path))
			_ => Err(InvalidPathPayload)
		}
	Answered({ tag: 54, payload: [253], handles: [] }) => Ok(Err(NotGranted))
	Answered({ tag: 54, payload: [], handles: [] }) => Ok(Err(Unavailable))
	_ => Err(UnrelatedResult)
}

read_folder_bookmark : EngineHost.ServiceOutcome -> Try(FilesInternal.Bookmark, [NotGranted, Unavailable, Refused])
read_folder_bookmark = |outcome| checked("a bookmark request", decode_folder_bookmark(outcome))

decode_folder_bookmark : EngineHost.ServiceOutcome -> Try(Try(FilesInternal.Bookmark, [NotGranted, Unavailable, Refused]), ContractError)
decode_folder_bookmark = |outcome| match outcome {
	Refused => Ok(Err(Refused))
	Answered({ tag: 55, payload, handles: [] }) =>
		match Str.from_utf8(payload) {
			Ok(token) => Ok(Ok(FilesInternal.Bookmark.from_str(token).map_err(|_| EmptyBookmark)?))
			Err(_) => Err(InvalidBookmarkUtf8)
		}
	Answered({ tag: 56, payload: [253], handles: [] }) => Ok(Err(NotGranted))
	Answered({ tag: 56, payload: [], handles: [] }) => Ok(Err(Unavailable))
	_ => Err(UnrelatedResult)
}

read_open_bookmark : EngineHost.ServiceOutcome -> Try(FilesInternal.Folder, FilesInternal.BookmarkError)
read_open_bookmark = |outcome| checked("a bookmark open", decode_open_bookmark(outcome))

decode_open_bookmark : EngineHost.ServiceOutcome -> Try(Try(FilesInternal.Folder, FilesInternal.BookmarkError), ContractError)
decode_open_bookmark = |outcome| match outcome {
	Refused => Ok(Err(Refused))
	Answered({ tag: 57, payload, handles: [blob] }) => Ok(Ok(FilesInternal.Folder.{ file: FileInternal.decode_single_snapshot(payload, blob) ? |err| FileWire(err) }))
	Answered({ tag: 58, payload: [1], handles: [] }) => Ok(Err(NotFound))
	Answered({ tag: 58, payload: [2], handles: [] }) => Ok(Err(Unavailable))
	Answered({ tag: 58, payload: [3], handles: [] }) => Ok(Err(TimedOut))
	Answered({ tag: 58, payload: [4], handles: [] }) => Ok(Err(Refused))
	Answered({ tag: 58, payload: [253], handles: [] }) => Ok(Err(NotGranted))
	_ => Err(UnrelatedResult)
}

decode_path_error : U8, FilesInternal.PathOpenError -> Try(FilesInternal.PathOpenError, [UnknownPathErrorCode(U8)])
decode_path_error = |code, wrong_kind| match code {
	1 => Ok(NotFound)
	2 => Ok(wrong_kind)
	3 => Ok(InvalidPath)
	4 => Ok(AccessDenied)
	5 => Ok(Unavailable)
	6 => Ok(TimedOut)
	7 => Ok(Refused)
	8 => Ok(SharingViolation)
	253 => Ok(NotGranted)
	_ => Err(UnknownPathErrorCode(code))
}

read_open_folder_at : EngineHost.ServiceOutcome -> Try(FilesInternal.Folder, FilesInternal.PathOpenError)
read_open_folder_at = |outcome| checked("a folder path open", decode_open_folder_at(outcome))

decode_open_folder_at : EngineHost.ServiceOutcome -> Try(Try(FilesInternal.Folder, FilesInternal.PathOpenError), ContractError)
decode_open_folder_at = |outcome| match outcome {
	Refused => Ok(Err(Refused))
	Answered({ tag: 59, payload, handles: [blob] }) => Ok(Ok(FilesInternal.Folder.{ file: FileInternal.decode_single_snapshot(payload, blob) ? |err| FileWire(err) }))
	Answered({ tag: 60, payload: [code], handles: [] }) => Ok(Err(decode_path_error(code, NotADirectory) ? |UnknownPathErrorCode(c)| UnknownPathErrorCode(c)))
	_ => Err(UnrelatedResult)
}

read_open_file_at : EngineHost.ServiceOutcome -> Try(Engine.File, FilesInternal.PathOpenError)
read_open_file_at = |outcome| checked("a file path open", decode_open_file_at(outcome))

decode_open_file_at : EngineHost.ServiceOutcome -> Try(Try(Engine.File, FilesInternal.PathOpenError), ContractError)
decode_open_file_at = |outcome| match outcome {
	Refused => Ok(Err(Refused))
	Answered({ tag: 61, payload, handles: [blob] }) => Ok(Ok(FileInternal.decode_single_snapshot(payload, blob) ? |err| FileWire(err)))
	Answered({ tag: 62, payload: [code], handles: [] }) => Ok(Err(decode_path_error(code, NotAFile) ? |UnknownPathErrorCode(c)| UnknownPathErrorCode(c)))
	_ => Err(UnrelatedResult)
}

read_created_dir : EngineHost.ServiceOutcome -> Try(FilesInternal.Folder, FilesInternal.FolderWriteError)
read_created_dir = |outcome| checked("a directory creation", decode_created_dir(outcome))

decode_created_dir : EngineHost.ServiceOutcome -> Try(Try(FilesInternal.Folder, FilesInternal.FolderWriteError), ContractError)
decode_created_dir = |outcome| match outcome {
	Answered({ tag: 63, payload, handles: [blob] }) => {
		file = FileInternal.decode_single_snapshot(payload, blob) ? |err| FileWire(err)
		if file.size() == 0 and file.mime() == "" {
			Ok(Ok(FilesInternal.Folder.{ file }))
		} else {
			Err(InvalidCreatedDirSnapshot)
		}
	}
	other => decode_write_failure(64, other)
}

read_written_file : U16, U16 -> (EngineHost.ServiceOutcome -> Try(Engine.File, FilesInternal.FolderWriteError))
read_written_file = |ok_tag, err_tag| |outcome| checked("a folder write", decode_written_file(ok_tag, err_tag, outcome))

decode_written_file : U16, U16, EngineHost.ServiceOutcome -> Try(Try(Engine.File, FilesInternal.FolderWriteError), ContractError)
decode_written_file = |ok_tag, err_tag, outcome| match outcome {
	Answered({ tag, payload, handles: [blob] }) if tag == ok_tag => Ok(Ok(FileInternal.decode_single_snapshot(payload, blob) ? |err| FileWire(err)))
	other => decode_write_failure(err_tag, other)
}

read_deleted_file : EngineHost.ServiceOutcome -> Try({}, FilesInternal.FolderWriteError)
read_deleted_file = |outcome| checked("a file deletion", decode_deleted_file(outcome))

decode_deleted_file : EngineHost.ServiceOutcome -> Try(Try({}, FilesInternal.FolderWriteError), ContractError)
decode_deleted_file = |outcome| match outcome {
	Answered({ tag: 73, payload: [], handles: [] }) => Ok(Ok({}))
	other => decode_write_failure(74, other)
}

## Show a decoded answer in an expect: its result, or `contract` for an answer
## outside the service's contract, which the reader turns into a crash.
decoded_text : Try(Try(value, error), ContractError), (Try(value, error) -> Str) -> Str
decoded_text = |decoded, show| match decoded {
	Ok(result) => show(result)
	Err(_) => "contract"
}

## Folder file listing decodes snapshots, flags, failure codes, and rejects malformed answers.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	one = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 5), "a.txt"), "text/plain")
	ok_payload = [1].concat(ServiceWire.put_u32([], 1)).concat(one)
	show = |outcome| decoded_text(
		decode_folder_files(outcome),
		|result| match result {
			Ok({ files: [file], completeness }) => "${file.name()}:${file.size().to_str()}:${Str.inspect(completeness)}"
			other => Str.inspect(other.map_ok(|listing| listing.files.len()))
		},
	)
	actual =
		\\good: ${show(Answered({ tag: 40, payload: ok_payload, handles: [blob] }))}
		\\bad_flags: ${show(Answered({ tag: 40, payload: [4].concat(ServiceWire.put_u32([], 0)), handles: [] }))}
		\\unavailable: ${show(Answered({ tag: 41, payload: [1], handles: [] }))}
		\\timed_out: ${show(Answered({ tag: 41, payload: [2], handles: [] }))}
		\\host_refused: ${show(Answered({ tag: 41, payload: [3], handles: [] }))}
		\\refused: ${show(Refused)}
		\\empty_error: ${show(Answered({ tag: 41, payload: [], handles: [] }))}
		\\unknown_code: ${show(Answered({ tag: 41, payload: [9], handles: [] }))}
	expected =
		\\good: a.txt:5:Partial({ limit_reached: True, skipped_entries: False })
		\\bad_flags: contract
		\\unavailable: Err(Unavailable)
		\\timed_out: Err(TimedOut)
		\\host_refused: Err(Refused)
		\\refused: Err(Refused)
		\\empty_error: contract
		\\unknown_code: contract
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

## Folder children decoding separates files and subfolders, decodes failure codes, and rejects bad kind tags or lengths.
expect {
	blob_a = EngineHost.handle_from_box(Box.box(0x1010003.U64))
	blob_b = EngineHost.handle_from_box(Box.box(0x1010004.U64))
	snap_file = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 12), "a.txt"), "text/plain")
	snap_dir = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 0), "sub"), "")
	ok_payload = [2].concat(ServiceWire.put_u32([], 2)).concat([0, 1]).concat(snap_file).concat(snap_dir)
	show = |outcome| decoded_text(
		decode_folder_children(outcome),
		|result| match result {
			Ok({ children: [ChildFile(f), ChildFolder(d)], completeness }) =>
				"${f.name()}:${f.size().to_str()},${d.name()}:${Str.inspect(completeness)}"
			other => Str.inspect(other.map_ok(|listing| listing.children.len()))
		},
	)
	bad_kind_payload = [0].concat(ServiceWire.put_u32([], 1)).concat([2]).concat(snap_file)
	short_payload = [0].concat(ServiceWire.put_u32([], 1))
	actual =
		\\good: ${show(Answered({ tag: 51, payload: ok_payload, handles: [blob_a, blob_b] }))}
		\\bad_kind: ${show(Answered({ tag: 51, payload: bad_kind_payload, handles: [blob_a] }))}
		\\short: ${show(Answered({ tag: 51, payload: short_payload, handles: [blob_a] }))}
		\\mismatch: ${show(Answered({ tag: 51, payload: ok_payload, handles: [blob_a] }))}
		\\unavailable: ${show(Answered({ tag: 52, payload: [1], handles: [] }))}
		\\timed_out: ${show(Answered({ tag: 52, payload: [2], handles: [] }))}
		\\host_refused: ${show(Answered({ tag: 52, payload: [3], handles: [] }))}
		\\empty_error: ${show(Answered({ tag: 52, payload: [], handles: [] }))}
	expected =
		\\good: a.txt:12,sub:Partial({ limit_reached: False, skipped_entries: True })
		\\bad_kind: contract
		\\short: contract
		\\mismatch: contract
		\\unavailable: Err(Unavailable)
		\\timed_out: Err(TimedOut)
		\\host_refused: Err(Refused)
		\\empty_error: contract
	actual == expected
}

## Folder subdirectory and file openers decode snapshots, every error code, and reject malformed replies.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010005.U64))
	dir_snap = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 0), "nested"), "")
	file_snap = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 9), "data.csv"), "text/csv")
	sub = |outcome| decoded_text(decode_folder_subdirectory(outcome), |result| Str.inspect(result.map_ok(|folder| folder.name())))
	file = |outcome| decoded_text(decode_folder_file(outcome), |result| Str.inspect(result.map_ok(|f| "${f.name()}:${f.mime()}:${f.size().to_str()}")))
	codes = [1, 2, 3, 4, 5, 6]
	actual =
		\\sub_ok: ${sub(Answered({ tag: 47, payload: dir_snap, handles: [blob] }))}
		\\file_ok: ${file(Answered({ tag: 49, payload: file_snap, handles: [blob] }))}
		\\sub_errors: ${Str.inspect(codes.map(|code| sub(Answered({ tag: 48, payload: [code], handles: [] }))))}
		\\file_errors: ${Str.inspect(codes.map(|code| file(Answered({ tag: 50, payload: [code], handles: [] }))))}
		\\refused: ${sub(Refused)}, ${file(Refused)}
		\\malformed: ${sub(Answered({ tag: 48, payload: [], handles: [] }))}, ${sub(Answered({ tag: 47, payload: dir_snap.append(0), handles: [blob] }))}, ${file(Answered({ tag: 49, payload: file_snap, handles: [] }))}, ${file(Answered({ tag: 50, payload: [7], handles: [] }))}
	expected =
		\\sub_ok: Ok("nested")
		\\file_ok: Ok("data.csv:text/csv:9")
		\\sub_errors: ["Err(NotFound)", "Err(InvalidName)", "Err(Unavailable)", "Err(TimedOut)", "Err(Refused)", "Err(SharingViolation)"]
		\\file_errors: ["Err(NotFound)", "Err(InvalidName)", "Err(Unavailable)", "Err(TimedOut)", "Err(Refused)", "Err(SharingViolation)"]
		\\refused: Err(Refused), Err(Refused)
		\\malformed: contract, contract, contract, contract
	actual == expected
}

## Bookmark tokens round-trip through strings and reject empty values.
expect {
	valid = FilesInternal.Bookmark.from_str("bm-0123456789abcdef0123456789abcdef")
	[
		valid.map_ok(|bm| bm.to_str()) == Ok("bm-0123456789abcdef0123456789abcdef"),
		FilesInternal.Bookmark.from_str("") == Err(InvalidBookmark),
	] == [True, True]
}

## Entry path decoder accepts non-empty UTF-8 paths, decodes failures, and rejects empty or invalid UTF-8 paths.
expect {
	show = |outcome| decoded_text(decode_entry_path(outcome), Str.inspect)
	actual = [
		show(Answered({ tag: 53, payload: "C:\\work\\pricing".to_utf8(), handles: [] })),
		show(Answered({ tag: 54, payload: [], handles: [] })),
		show(Refused),
		show(Answered({ tag: 53, payload: [], handles: [] })),
		show(Answered({ tag: 53, payload: [0xff], handles: [] })),
		show(Answered({ tag: 54, payload: [1], handles: [] })),
	]
	actual == ["Ok(\"C:\\\\work\\\\pricing\")", "Err(Unavailable)", "Err(Refused)", "contract", "contract", "contract"]
}

## Folder bookmark decoder wraps valid tokens in Bookmark, decodes failures, and rejects empty or invalid UTF-8 tokens.
expect {
	show = |outcome| decoded_text(decode_folder_bookmark(outcome), |result| Str.inspect(result.map_ok(|bookmark| bookmark.to_str())))
	actual = [
		show(Answered({ tag: 55, payload: "bm-abcdef0123456789abcdef0123456789".to_utf8(), handles: [] })),
		show(Answered({ tag: 56, payload: [], handles: [] })),
		show(Refused),
		show(Answered({ tag: 55, payload: [], handles: [] })),
		show(Answered({ tag: 55, payload: [0xff], handles: [] })),
	]
	actual == ["Ok(\"bm-abcdef0123456789abcdef0123456789\")", "Err(Unavailable)", "Err(Refused)", "contract", "contract"]
}

## Open bookmark decoder decodes folder snapshots, every failure code, and rejects malformed answers.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	snapshot = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 0), "pricing"), "")
	show = |outcome| decoded_text(decode_open_bookmark(outcome), |result| Str.inspect(result.map_ok(|folder| folder.name())))
	actual = [
		show(Answered({ tag: 57, payload: snapshot, handles: [blob] })),
		show(Answered({ tag: 58, payload: [1], handles: [] })),
		show(Answered({ tag: 58, payload: [2], handles: [] })),
		show(Answered({ tag: 58, payload: [3], handles: [] })),
		show(Answered({ tag: 58, payload: [4], handles: [] })),
		show(Refused),
		show(Answered({ tag: 57, payload: snapshot, handles: [] })),
		show(Answered({ tag: 57, payload: snapshot.append(0), handles: [blob] })),
		show(Answered({ tag: 58, payload: [99], handles: [] })),
		show(Answered({ tag: 58, payload: [], handles: [] })),
	]
	actual == ["Ok(\"pricing\")", "Err(NotFound)", "Err(Unavailable)", "Err(TimedOut)", "Err(Refused)", "Err(Refused)", "contract", "contract", "contract", "contract"]
}

## Open folder at path decoder decodes folder snapshots, every path error code, and rejects malformed answers.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	snapshot = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 0), "master"), "")
	show = |outcome| decoded_text(decode_open_folder_at(outcome), |result| Str.inspect(result.map_ok(|folder| folder.name())))
	actual = [
		show(Answered({ tag: 59, payload: snapshot, handles: [blob] })),
		show(Refused),
	].concat([1, 2, 3, 4, 5, 6, 7, 8].map(|code| show(Answered({ tag: 60, payload: [code], handles: [] }))))
		.concat([
			show(Answered({ tag: 59, payload: [], handles: [blob] })),
			show(Answered({ tag: 60, payload: [], handles: [] })),
			show(Answered({ tag: 60, payload: [9], handles: [] })),
		])
	expected = [
		"Ok(\"master\")",
		"Err(Refused)",
		"Err(NotFound)",
		"Err(NotADirectory)",
		"Err(InvalidPath)",
		"Err(AccessDenied)",
		"Err(Unavailable)",
		"Err(TimedOut)",
		"Err(Refused)",
		"Err(SharingViolation)",
		"contract",
		"contract",
		"contract",
	]
	actual == expected
}

## Open file at path decoder decodes file snapshots, every path error code, and rejects malformed answers.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	snapshot = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 42), "master.txt"), "text/plain")
	show = |outcome| decoded_text(decode_open_file_at(outcome), |result| Str.inspect(result.map_ok(|file| "${file.name()}:${file.size().to_str()}")))
	actual = [
		show(Answered({ tag: 61, payload: snapshot, handles: [blob] })),
		show(Refused),
	].concat([1, 2, 3, 4, 5, 6, 7, 8].map(|code| show(Answered({ tag: 62, payload: [code], handles: [] }))))
		.concat([
			show(Answered({ tag: 61, payload: snapshot, handles: [] })),
			show(Answered({ tag: 62, payload: [99], handles: [] })),
		])
	expected = [
		"Ok(\"master.txt:42\")",
		"Err(Refused)",
		"Err(NotFound)",
		"Err(NotAFile)",
		"Err(InvalidPath)",
		"Err(AccessDenied)",
		"Err(Unavailable)",
		"Err(TimedOut)",
		"Err(Refused)",
		"Err(SharingViolation)",
		"contract",
		"contract",
	]
	actual == expected
}

## Conflict policies encode to the wire overwrite flag byte.
expect (conflict_byte(FailIfExists), conflict_byte(Overwrite)) == (0, 1)

## Folder write error codes decode every documented variant and reject unknown codes.
expect {
	codes : List(U8)
	codes = [1, 2, 3, 4, 5, 6, 7, 8]
	actual = codes.map(decode_write_error)
	expected : List(Try(FilesInternal.FolderWriteError, [UnknownWriteErrorCode(U8)]))
	expected = [Ok(NotFound), Ok(AlreadyExists), Ok(InvalidPath), Ok(AccessDenied), Ok(TooLarge), Ok(Unreadable), Ok(Unavailable), Ok(Refused)]
	actual == expected and decode_write_error(0).is_err() and decode_write_error(99).is_err()
}

## Created directory decoder accepts a zero-sized directory snapshot, decodes failures, and rejects malformed answers.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	bad_kind = EngineHost.handle_from_box(Box.box(0x1020001.U64))
	dir_snap = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 0), "originals"), "")
	nonzero_snap = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 4), "originals"), "")
	mime_snap = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 0), "originals"), "text/plain")
	show = |outcome| decoded_text(decode_created_dir(outcome), |result| Str.inspect(result.map_ok(|dir| dir.name())))
	actual =
		\\ok: ${show(Answered({ tag: 63, payload: dir_snap, handles: [blob] }))}
		\\invalid_path: ${show(Answered({ tag: 64, payload: [3], handles: [] }))}
		\\host_refused: ${show(Answered({ tag: 64, payload: [8], handles: [] }))}
		\\refused: ${show(Refused)}
		\\nonzero: ${show(Answered({ tag: 63, payload: nonzero_snap, handles: [blob] }))}
		\\mime: ${show(Answered({ tag: 63, payload: mime_snap, handles: [blob] }))}
		\\trailing: ${show(Answered({ tag: 63, payload: dir_snap.append(0), handles: [blob] }))}
		\\bad_kind: ${show(Answered({ tag: 63, payload: dir_snap, handles: [bad_kind] }))}
		\\no_handle: ${show(Answered({ tag: 63, payload: dir_snap, handles: [] }))}
		\\wrong_err_tag: ${show(Answered({ tag: 66, payload: [3], handles: [] }))}
	expected =
		\\ok: Ok("originals")
		\\invalid_path: Err(InvalidPath)
		\\host_refused: Err(Refused)
		\\refused: Err(Refused)
		\\nonzero: contract
		\\mime: contract
		\\trailing: contract
		\\bad_kind: contract
		\\no_handle: contract
		\\wrong_err_tag: contract
	actual == expected
}

## Written file decoders handle snapshots, local size refusals, wire error codes, and reject malformed replies across all write kinds.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	snap = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 12), "report.csv"), "text/csv")
	show = |ok_tag, err_tag, outcome| decoded_text(
		decode_written_file(ok_tag, err_tag, outcome),
		|result| Str.inspect(result.map_ok(|f| "${f.name()}:${f.mime()}:${f.size().to_str()}")),
	)
	actual =
		\\write_bytes: ${show(65, 66, Answered({ tag: 65, payload: snap, handles: [blob] }))}
		\\write_file: ${show(67, 68, Answered({ tag: 67, payload: snap, handles: [blob] }))}
		\\copy_file: ${show(69, 70, Answered({ tag: 69, payload: snap, handles: [blob] }))}
		\\rename_file: ${show(71, 72, Answered({ tag: 71, payload: snap, handles: [blob] }))}
		\\local_too_large: ${show(65, 66, LocalRefused([5]))}
		\\exists: ${show(69, 70, Answered({ tag: 70, payload: [2], handles: [] }))}
		\\unreadable: ${show(67, 68, Answered({ tag: 68, payload: [6], handles: [] }))}
		\\host_refused: ${show(65, 66, Answered({ tag: 66, payload: [8], handles: [] }))}
		\\refused: ${show(71, 72, Refused)}
		\\wrong_tag: ${show(65, 66, Answered({ tag: 67, payload: snap, handles: [blob] }))}
		\\extra_handle: ${show(65, 66, Answered({ tag: 65, payload: snap, handles: [blob, blob] }))}
		\\truncated: ${show(65, 66, Answered({ tag: 65, payload: [1, 2, 3], handles: [blob] }))}
		\\unknown_code: ${show(65, 66, Answered({ tag: 66, payload: [9], handles: [] }))}
	expected =
		\\write_bytes: Ok("report.csv:text/csv:12")
		\\write_file: Ok("report.csv:text/csv:12")
		\\copy_file: Ok("report.csv:text/csv:12")
		\\rename_file: Ok("report.csv:text/csv:12")
		\\local_too_large: Err(TooLarge)
		\\exists: Err(AlreadyExists)
		\\unreadable: Err(Unreadable)
		\\host_refused: Err(Refused)
		\\refused: Err(Refused)
		\\wrong_tag: contract
		\\extra_handle: contract
		\\truncated: contract
		\\unknown_code: contract
	actual == expected
}

## Delete file decoder accepts an empty tag 73 answer, decodes failures, and rejects unexpected payloads, handles, or tags.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	show = |outcome| decoded_text(decode_deleted_file(outcome), Str.inspect)
	actual =
		\\ok: ${show(Answered({ tag: 73, payload: [], handles: [] }))}
		\\not_found: ${show(Answered({ tag: 74, payload: [1], handles: [] }))}
		\\denied: ${show(Answered({ tag: 74, payload: [4], handles: [] }))}
		\\refused: ${show(Refused)}
		\\extra_byte: ${show(Answered({ tag: 73, payload: [0], handles: [] }))}
		\\extra_handle: ${show(Answered({ tag: 73, payload: [], handles: [blob] }))}
		\\wrong_tag: ${show(Answered({ tag: 71, payload: [], handles: [] }))}
	expected =
		\\ok: Ok({})
		\\not_found: Err(NotFound)
		\\denied: Err(AccessDenied)
		\\refused: Err(Refused)
		\\extra_byte: contract
		\\extra_handle: contract
		\\wrong_tag: contract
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

## Programmatic file picker decodes picked files, cancellation, refusal, and rejects malformed payloads.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	one = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 9), "data.csv"), "text/csv")
	picked_payload = ServiceWire.put_u32(ServiceWire.put_u32([], 1), 2).concat(one)
	describe = |outcome| match decode_pick_files(outcome) {
		Ok(Ok(PickedFiles({ files: [file], refused }))) => "picked:${file.name()}:${file.size().to_str()}:${refused.to_str()}"
		Ok(Ok(PickedFiles(_))) => "picked:other"
		Ok(Ok(Canceled)) => "canceled"
		Ok(Err(NotGranted)) => "not-granted"
		Ok(Err(Unavailable)) => "unavailable"
		Ok(Err(Refused)) => "refused"
		Err(_) => "contract"
	}
	actual =
		\\picked: ${describe(Answered({ tag: 75, payload: picked_payload, handles: [blob] }))}
		\\canceled: ${describe(Answered({ tag: 76, payload: [], handles: [] }))}
		\\not-granted: ${describe(Answered({ tag: 77, payload: [253], handles: [] }))}
		\\unavailable: ${describe(Answered({ tag: 77, payload: [], handles: [] }))}
		\\refused: ${describe(Refused)}
		\\bad-handles: ${describe(Answered({ tag: 75, payload: picked_payload, handles: [] }))}
		\\bad-cancel: ${describe(Answered({ tag: 76, payload: [1], handles: [] }))}
	expected =
		\\picked: picked:data.csv:9:2
		\\canceled: canceled
		\\not-granted: not-granted
		\\unavailable: unavailable
		\\refused: refused
		\\bad-handles: contract
		\\bad-cancel: contract
	actual == expected
}

## Programmatic folder picker decodes a chosen folder, cancellation, refusal, and rejects malformed payloads.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	folder_payload = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 0), "Master"), "")
	describe = |outcome| match decode_pick_folder(outcome) {
		Ok(Ok(PickedFolder(folder))) => "folder:${folder.name()}"
		Ok(Ok(Canceled)) => "canceled"
		Ok(Err(NotGranted)) => "not-granted"
		Ok(Err(Unavailable)) => "unavailable"
		Ok(Err(Refused)) => "refused"
		Err(_) => "contract"
	}
	actual =
		\\picked: ${describe(Answered({ tag: 78, payload: folder_payload, handles: [blob] }))}
		\\canceled: ${describe(Answered({ tag: 79, payload: [], handles: [] }))}
		\\not-granted: ${describe(Answered({ tag: 80, payload: [253], handles: [] }))}
		\\unavailable: ${describe(Answered({ tag: 80, payload: [], handles: [] }))}
		\\refused: ${describe(Refused)}
		\\missing-handle: ${describe(Answered({ tag: 78, payload: folder_payload, handles: [] }))}
		\\trailing-byte: ${describe(Answered({ tag: 78, payload: folder_payload.append(0), handles: [blob] }))}
	expected =
		\\picked: folder:Master
		\\canceled: canceled
		\\not-granted: not-granted
		\\unavailable: unavailable
		\\refused: refused
		\\missing-handle: contract
		\\trailing-byte: contract
	actual == expected
}

## Save file requests encode suggested name, filters, default extension, and Bytes/Text/File payloads.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010009.U64))
	file = FileInternal.blob_snapshot(blob, { name: "data.bin", mime: "application/octet-stream", size: 12 })
	bytes_enc = encode_save_file({
		suggested_name: "chart.png",
		filters: [{ label: "PNG Image", extensions: ["png"] }],
		default_extension: Extension("png"),
		payload: Bytes([1, 2, 3]),
	})
	expected_bytes =
		ServiceWire.put_str([], "chart.png")
			|> ServiceWire.put_u32(1)
			|> ServiceWire.put_str("PNG Image")
			|> ServiceWire.put_u32(1)
			|> ServiceWire.put_str("png")
			|> List.append(1)
			|> ServiceWire.put_str("png")
			|> List.append(0)
			|> ServiceWire.put_u32(3)
			|> List.concat([1, 2, 3])
	text_enc = encode_save_file({
		suggested_name: "notes.txt",
		payload: Text("hi"),
	})
	expected_text =
		ServiceWire.put_str([], "notes.txt")
			|> ServiceWire.put_u32(0)
			|> List.append(0)
			|> List.append(1)
			|> ServiceWire.put_str("hi")
	file_enc = encode_save_file({
		suggested_name: "copy.bin",
		payload: File(file),
	})
	expected_file =
		ServiceWire.put_str([], "copy.bin")
			|> ServiceWire.put_u32(0)
			|> List.append(0)
			|> List.append(2)
			|> ServiceWire.put_u64(0)
			|> ServiceWire.put_u64(12)
	bytes_enc.payload == expected_bytes
		and bytes_enc.handles.is_empty()
		and !bytes_enc.too_large
		and text_enc.payload == expected_text
		and text_enc.handles.is_empty()
		and file_enc.payload == expected_file
		and file_enc.handles.len() == 1
}

## Save file decoder handles Saved, Cancelled, every SaveError code, local size refusal, and rejects malformed replies.
expect {
	saved_payload = ServiceWire.put_str(ServiceWire.put_u64([1], 4096), "series-chart.png")
	empty_name_payload = ServiceWire.put_str(ServiceWire.put_u64([1], 10), "")
	show = |outcome| decoded_text(
		decode_save_file(outcome),
		|result| match result {
			Ok(Saved({ name, bytes_written })) => "saved:${name}:${bytes_written.to_str()}"
			Ok(Cancelled) => "cancelled"
			Err(err) => "err:${Str.inspect(err)}"
		},
	)
	codes : List(U8)
	codes = [1, 2, 3, 4, 5, 6, 7, 8]
	actual =
		\\saved: ${show(Answered({ tag: 264, payload: saved_payload, handles: [] }))}
		\\cancelled: ${show(Answered({ tag: 264, payload: [0], handles: [] }))}
		\\errors: ${Str.inspect(codes.map(|code| show(Answered({ tag: 265, payload: [code], handles: [] }))))}
		\\local_too_large: ${show(LocalRefused([3]))}
		\\refused: ${show(Refused)}
		\\bad_empty_name: ${show(Answered({ tag: 264, payload: empty_name_payload, handles: [] }))}
		\\bad_trailing: ${show(Answered({ tag: 264, payload: saved_payload.append(0), handles: [] }))}
		\\bad_cancel: ${show(Answered({ tag: 264, payload: [0, 1], handles: [] }))}
		\\bad_code: ${show(Answered({ tag: 265, payload: [99], handles: [] }))}
		\\bad_tag: ${show(Answered({ tag: 263, payload: [0], handles: [] }))}
	expected =
		\\saved: saved:series-chart.png:4096
		\\cancelled: cancelled
		\\errors: ["err:NotGranted", "err:NotAllowed", "err:TooLarge", "err:AccessDenied", "err:DiskFull", "err:InvalidName", "err:Unavailable", "err:Refused"]
		\\local_too_large: err:TooLarge
		\\refused: err:Refused
		\\bad_empty_name: contract
		\\bad_trailing: contract
		\\bad_cancel: contract
		\\bad_code: contract
		\\bad_tag: contract
	actual == expected
}

## All Files and Folder error decoders map missing-grant code 253 to NotGranted.
expect {
	decode_list_error(253) == Ok(NotGranted)
		and decode_open_error(253) == Ok(NotGranted)
		and decode_write_error(253) == Ok(NotGranted)
		and decode_path_error(253, NotADirectory) == Ok(NotGranted)
		and decode_open_bookmark(Answered({ tag: 58, payload: [253], handles: [] })) == Ok(Err(NotGranted))
		and decode_entry_path(Answered({ tag: 54, payload: [253], handles: [] })) == Ok(Err(NotGranted))
		and decode_folder_bookmark(Answered({ tag: 56, payload: [253], handles: [] })) == Ok(Err(NotGranted))
		and decode_pick_files(Answered({ tag: 77, payload: [253], handles: [] })) == Ok(Err(NotGranted))
		and decode_pick_folder(Answered({ tag: 80, payload: [253], handles: [] })) == Ok(Err(NotGranted))
}
