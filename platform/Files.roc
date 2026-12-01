import engine.EngineHost
import Effects
import Engine
import FileInternal
import ServiceWire

## Folder capabilities and worker file builders.
Files := [].{

	FolderSelection : [FolderChosen(Folder), FolderRefused(FolderFailure)]

	FolderFailure : [Unavailable]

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
					policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
					local_refusal: None,
				},
				read_folder_files,
			)
		}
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
			policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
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
			policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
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

pick_files_kind : U16
pick_files_kind = 59

pick_folder_kind : U16
pick_folder_kind = 60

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

## Folder listings decode file snapshots and completeness flags.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	one = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 5), "a.txt"), "text/plain")
	payload = [1].concat(ServiceWire.put_u32([], 1)).concat(one)
	match read_folder_files(Answered({ tag: 40, payload, handles: [blob] })) {
		Ok({ files: [file], completeness: Partial({ limit_reached: True, skipped_entries: False }) }) => (file.name(), file.size()) == ("a.txt", 5)
		_ => False
	}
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
