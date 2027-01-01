import Effect
import FileInternal
import FilesInternal

## Folder capabilities, persisted bookmarks, async pickers, and worker file builders.
##
## **When to use:** Read or write user-chosen files and folders, open local or
## UNC paths and bookmarks, or build output files in background workers.
## **Where to start:** Add `Grants.files` to `grants`, then call `Files.pick_files`,
## `Files.pick_folder`, or mount `Ui.file_button` / `Ui.folder_button`.
Files := [].{

	## Open the native Windows file picker programmatically (for toolbar actions,
	## menus, or keyboard shortcuts). Requires `Grants.files`.
	pick_files : PickFilesProps -> Effect.Ask(PickFilesResult, [NotGranted, Unavailable, Refused])
	pick_files = FilesInternal.pick_files

	## Open the native Windows folder picker programmatically. Requires `Grants.files`.
	pick_folder : {} -> Effect.Ask(PickFolderResult, [NotGranted, Unavailable, Refused])
	pick_folder = FilesInternal.pick_folder

	## Open the native Windows Save As dialog and write bytes, UTF-8 text, or
	## an existing file handle to the user-chosen destination. Requires
	## `Grants.files` and active user-gesture authority. Inline `Bytes` and
	## `Text` payloads are capped at 64 MiB; `File` streams off the UI thread.
	save_file : SaveFileProps -> Effect.Ask(SaveResult, SaveError)
	save_file = FilesInternal.save_file

	## Open the native Windows Save As dialog and return a deferred `SaveTarget`
	## carrying the chosen path before anything is created or truncated on disk.
	## Inspect `target.path()`, reject invalid destinations without calling
	## `target.write(...)`, or call `target.write(...)` to write once. Requires
	## `Grants.files` and active user-gesture authority.
	pick_save_file : PickSaveFileProps -> Effect.Ask(PickSaveFileResult, PickSaveFileError)
	pick_save_file = FilesInternal.pick_save_file

	## Watch exact file paths for modifications, atomic replacements, and
	## removals, ignoring temporary `~$*` Office lock files. Requires `Grants.files`.
	watch_paths : WatchPathsProps -> Effect.Ask(WatchEvent, WatchError)
	watch_paths = FilesInternal.watch_paths

	## Reopen a folder previously persisted with `Folder.bookmark`. Requires `Grants.files`.
	open_bookmark : Bookmark -> Effect.Ask(Folder, BookmarkError)
	open_bookmark = FilesInternal.open_bookmark

	## Open a folder at a local drive path (`C:\...`) or UNC path (`\\server\share\...`).
	## Requires `Grants.files`.
	open_folder_at : Str -> Effect.Ask(Folder, PathOpenError)
	open_folder_at = FilesInternal.open_folder_at

	## Open a regular file at a local drive path (`C:\...`) or UNC path (`\\server\share\...`).
	## Requires `Grants.files`.
	open_file_at : Str -> Effect.Ask(File, PathOpenError)
	open_file_at = FilesInternal.open_file_at

	## Open a packaged asset by its assets.json alias. Requires Grants.files.
	open_asset : Str -> Effect.Ask(File, PathOpenError)
	open_asset = |alias| FilesInternal.open_file_at("asset-ref:${alias}")

	## Request the native filesystem path of a held file.
	## Returns `Err(NotGranted)` without `Grants.files`, and `Err(Unavailable)`
	## for temporary worker files and decoded rasters.
	file_path : File -> Effect.Ask(Str, [NotGranted, Unavailable, Refused])
	file_path = FilesInternal.file_path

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
	build! : BuildProps => Try(Builder, [TooLarge(BuildLimit), Unreadable, TooManyHandles({ limit : U64 })])
	build! = FilesInternal.build!

	## An immutable handle to a file or byte range.
	File : FileInternal.File

	## Errors returned by `File` read, UTF-8 decoding, and hash operations
	## (`Unreadable`, `TooLarge`, `InvalidUtf8`, `Unavailable`, `Refused`,
	## `OutsideFile`).
	FileError : FileInternal.FileError

	## A file builder inside a worker job.
	Builder : FileInternal.Builder

	## Files received by a file picker or drop event.
	Received : FileInternal.Received

	## A chosen directory. The display name omits the location.
	Folder : FilesInternal.Folder

	## A persisted folder capability token that can reopen a previously granted folder.
	Bookmark : FilesInternal.Bookmark

	## A display label and allowed file extensions (without leading dots) for a file picker.
	FileFilter : FilesInternal.FileFilter

	## Options for opening the native Windows file picker programmatically.
	PickFilesProps : FilesInternal.PickFilesProps

	## The user either confirmed one or more files or dismissed the file picker.
	PickFilesResult : FilesInternal.PickFilesResult

	## The user either confirmed a directory or dismissed the folder picker.
	PickFolderResult : FilesInternal.PickFolderResult

	## Payload to write in `Files.save_file`: inline `Bytes` or UTF-8 `Text`
	## (up to 64 MiB), or an existing `Engine.File` handle streamed off the UI thread.
	SavePayload : FilesInternal.SavePayload

	## Options and payload for opening the native Windows Save As dialog.
	SaveFileProps : FilesInternal.SaveFileProps

	## Outcome of `Files.save_file`: the confirmed file name and byte count, or `Cancelled`.
	SaveResult : FilesInternal.SaveResult

	## Typed failures returned by `Files.save_file` and `SaveTarget.write`.
	SaveError : FilesInternal.SaveError

	## Deferred destination bound by `Files.pick_save_file` or `Ui.save_file_button`.
	SaveTarget : FilesInternal.SaveTarget

	## Result reported after writing to a deferred `SaveTarget`.
	SaveTargetWriteResult : FilesInternal.SaveTargetWriteResult

	## Options for opening the native Windows Save As dialog without writing yet.
	PickSaveFileProps : FilesInternal.PickSaveFileProps

	## Outcome of `Files.pick_save_file`: a deferred write target or `Cancelled`.
	PickSaveFileResult : FilesInternal.PickSaveFileResult

	## Typed failures returned when opening the Save As target picker.
	PickSaveFileError : FilesInternal.PickSaveFileError

	## Outcome of `Ui.save_file_button`: a deferred write target, cancellation, or refusal.
	SaveFileButtonResult : FilesInternal.SaveFileButtonResult

	## Change classification emitted by `Files.watch_paths`.
	WatchChangeKind : FilesInternal.WatchChangeKind

	## A debounced change event for one explicitly watched file path.
	WatchEvent : FilesInternal.WatchEvent

	## Typed failures returned by `Files.watch_paths`.
	WatchError : FilesInternal.WatchError

	## Paths to watch and per-path debounce window in milliseconds (default 200 ms).
	WatchPathsProps : FilesInternal.WatchPathsProps

	## Result of a folder picker button (`FolderChosen(Folder)` or `FolderRefused(FolderFailure)`).
	FolderSelection : FilesInternal.FolderSelection

	## Error reported when a folder dialog cannot open (`Unavailable`).
	FolderFailure : FilesInternal.FolderFailure

	## Why a folder listing produced no page: Windows could not read the folder
	## (`Unavailable`), the listing took longer than 10 seconds (`TimedOut`), or
	## the request was not admitted or the host could not run it (`Refused`).
	FolderListError : FilesInternal.FolderListError

	## Errors returned when opening a subdirectory or file relative to a folder.
	## `TimedOut` means the open took longer than 10 seconds.
	FolderOpenError : FilesInternal.FolderOpenError

	## An immediate child of a folder: either an ordinary file or a subdirectory.
	FolderChild : FilesInternal.FolderChild

	## Errors returned when opening a folder or file directly by filesystem path.
	## `TimedOut` means the open took longer than 10 seconds.
	PathOpenError : FilesInternal.PathOpenError

	## Errors returned when reopening a folder from a persisted capability bookmark.
	## `TimedOut` means reopening took longer than 10 seconds.
	BookmarkError : FilesInternal.BookmarkError

	## Errors returned by scoped folder write operations. `Refused` means the
	## request was not admitted or the host could not run it.
	FolderWriteError : FilesInternal.FolderWriteError

	## Conflict policy when writing, copying, or renaming into a target path.
	ConflictPolicy : FilesInternal.ConflictPolicy

	## Defaults to 16 files from the start. The supported limit is 1 through 256.
	FolderFilesProps : FilesInternal.FolderFilesProps

	## Target path, bytes to write (up to 32 MiB), and conflict policy (defaults to `Overwrite`).
	WriteBytesProps : FilesInternal.WriteBytesProps

	## Target path, source file handle, and conflict policy (defaults to `Overwrite`).
	WriteFileProps : FilesInternal.WriteFileProps

	## Source and destination relative paths and conflict policy (defaults to `FailIfExists`).
	CopyFileProps : FilesInternal.CopyFileProps

	## Source and destination relative paths and conflict policy (defaults to `FailIfExists`).
	RenameFileProps : FilesInternal.RenameFileProps

	## One page of files returned by `Folder.files`, with continuation cursor state.
	FolderListing : FilesInternal.FolderListing

	## Defaults to 64 children from the start. The supported limit is 1 through 256.
	FolderChildrenProps : FilesInternal.FolderChildrenProps

	## One page of immediate children (files and subdirectories) returned by `Folder.children` or `Folder.entries`.
	FolderChildren : FilesInternal.FolderChildren

	## One page of immediate subdirectories returned by `Folder.subdirectories`.
	FolderSubdirectories : FilesInternal.FolderSubdirectories

	## Defaults to 4,096 entries and depth 32 (capped at 16,384 entries and depth 64).
	WalkProps : FilesInternal.WalkProps

	## A recursive descendant entry discovered by `Folder.walk`.
	WalkEntry : FilesInternal.WalkEntry

	## Recursive directory traversal result returned by `Folder.walk`.
	FolderWalk : FilesInternal.FolderWalk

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
}

## `Files.save_file` emits service kind 65 with encoded name, filters, extension, and payload.
expect {
	png_ok = match Files.save_file({
		suggested_name: "series-chart.png",
		filters: [{ label: "PNG Image", extensions: ["png"] }],
		default_extension: Extension("png"),
		payload: Bytes([0x89, 0x50, 0x4E, 0x47]),
	}).sent() {
		ServiceRequest(req) => req.kind() == 65 and !req.payload().is_empty()
		_ => Bool.False
	}
	text_ok = match Files.save_file({
		suggested_name: "export.csv",
		payload: Text("a,b\n1,2\n"),
	}).sent() {
		ServiceRequest(req) => req.kind() == 65 and !req.payload().is_empty()
		_ => Bool.False
	}
	png_ok and text_ok
}

## `Files.FileError` is exposed for app-side error formatters on `File` reads.
expect {
	err : Files.FileError
	err = Unreadable
	format_err : Files.FileError -> Str
	format_err = |e| match e {
		Unreadable => "unreadable"
		TooLarge => "too-large"
		InvalidUtf8 => "invalid-utf8"
		Unavailable => "unavailable"
		Refused => "refused"
		OutsideFile => "outside-file"
	}
	format_err(err) == "unreadable"
}
