import engine.EngineHost
import Effects
import Engine
import FileInternal
import ServiceWire

## Folder capabilities, persisted bookmarks, path-based open, and worker file builders.
Files := [].{

	FolderSelection : [FolderChosen(Folder), FolderRefused(FolderFailure)]

	FolderFailure : [Unavailable]

	## Errors returned when opening a folder or file directly by filesystem path.
	PathOpenError : [NotFound, NotADirectory, NotAFile, InvalidPath, AccessDenied, Unavailable, Refused]

	## Errors returned when reopening a folder from a persisted capability bookmark.
	BookmarkError : [NotFound, Unavailable, Refused]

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
		name = |{ file }| file.name()

		## Equal folders share the same host handle and display name.
		is_eq : Folder, Folder -> Bool
		is_eq = |a, b| a.file == b.file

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
					policy: one_shot_policy,
					local_refusal: None,
				},
				read_folder_files,
			)
		}

		## Request the folder's native filesystem path.
		path : Folder -> Engine.Ask(Str, [Unavailable, Refused])
		path = |{ file }| EngineHost.service_ask(
			{
				kind: entry_path_kind,
				payload: [],
				handles: [FileInternal.blob_handle(file)],
				policy: one_shot_policy,
				local_refusal: None,
			},
			read_entry_path,
		)

		## Persist a capability bookmark for this folder so it can be reopened in a later session.
		bookmark : Folder -> Engine.Ask(Bookmark, [Unavailable, Refused])
		bookmark = |{ file }| EngineHost.service_ask(
			{
				kind: folder_bookmark_kind,
				payload: [],
				handles: [FileInternal.blob_handle(file)],
				policy: one_shot_policy,
				local_refusal: None,
			},
			read_folder_bookmark,
		)
	}

	## Defaults to 16 files. The supported range is 1 through 16.
	FolderFilesProps := { limit : U8 ?? 16 }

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

one_shot_policy : EngineHost.ServicePolicy
one_shot_policy = { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 }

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

## Folder listing decoding preserves snapshot metadata and completeness flags.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	one = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 5), "a.txt"), "text/plain")
	payload = [1].concat(ServiceWire.put_u32([], 1)).concat(one)
	match read_folder_files(Answered({ tag: 40, payload, handles: [blob] })) {
		Ok({ files: [file], completeness: Partial({ limit_reached: True, skipped_entries: False }) }) => file.name() == "a.txt" and file.size() == 5
		_ => False
	}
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
