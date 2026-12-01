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

expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	one = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 5), "a.txt"), "text/plain")
	payload = [1].concat(ServiceWire.put_u32([], 1)).concat(one)
	match read_folder_files(Answered({ tag: 40, payload, handles: [blob] })) {
		Ok({ files: [file], completeness: Partial({ limit_reached: True, skipped_entries: False }) }) => file.name() == "a.txt" and file.size() == 5
		_ => False
	}
}
