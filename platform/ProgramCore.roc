import engine.Engine as Shared
import engine.EngineHost
import Boot
import Environment
import ServiceWire
import WorkerRuntime

## The Windows program owns its declarations and validates boot facts before
## handing them to the pure engine. It stores no mounted application data.
ProgramCore := [].{

	## The shared program plus the platform declarations and worker registrations.
	Program(st) :: { shared : Shared.Program(st), snapshot_declarations : List(U8), workers : List(WorkerRuntime.Registration), worker_names : List(Str) }.{

		## Register the worker tasks the program's requests may use.
		with_workers : Program(st), List(WorkerRuntime.Registration) -> Program(st)
		with_workers = |held, registrations| {
			combined = held.workers.concat(registrations)
			catalogue = match WorkerRuntime.catalogue(combined) {
				Ok(task_names) => task_names
				Err(reason) => crash reason
			}
			{ ..held, workers: combined, worker_names: catalogue }
		}
	}

	## An app can omit boot facts while still supplying a view.
	program : (() -> Shared.Elem(Shared.Root)) -> Program({})
	program = |view| ProgramCore.program_boot({}, |_| view())

	## Initialize directly from the sample taken at mount.
	program_boot : Boot.ProgramProps, (Boot.Facts -> Shared.Elem(Shared.Root)) -> Program({})
	program_boot = |props, view| wrap(props, EngineHost.program_raw({ max_inflight: props.max_inflight }, |bytes| view(boot_facts(props, bytes))))

	## Store and view receive the same checked boot sample.
	program_store : Boot.ProgramProps, (Boot.Facts -> Shared.Store(st, h)), (Boot.Facts -> Shared.Elem(Shared.StoreRoot(st))) -> Program(st)
	program_store = |props, start, view| wrap(
		props,
		EngineHost.program_raw_store(
			{ max_inflight: props.max_inflight },
			|bytes| {
				facts = boot_facts(props, bytes)
				{ start: start(facts), view: view(facts) }
			},
		),
	)

	## Validate boot input without making live facts available to the first frame.
	program_startup : Boot.ProgramProps, Shared.Entries(route), (route -> Shared.Elem(Shared.Root)) -> Program({})
	program_startup = |props, entries, view| wrap(
		props,
		EngineHost.program_startup(
			{ max_inflight: props.max_inflight },
			entries,
			{
				check: |bytes| {
					_ = boot_facts(props, bytes)
					{}
				},
				view,
			},
		),
	)

	## The fixed route constructs both the initial store and the view.
	program_startup_store : Boot.ProgramProps, Shared.Entries(route), (route -> Shared.Store(st, h)), (route -> Shared.Elem(Shared.StoreRoot(st))) -> Program(st)
	program_startup_store = |props, entries, start, view| wrap(
		props,
		EngineHost.program_startup_store(
			{ max_inflight: props.max_inflight },
			entries,
			{
				check: |bytes| {
					_ = boot_facts(props, bytes)
					{}
				},
				start,
				view,
			},
		),
	)

	## Bind the engine driver with platform declarations and service checks.
	driver : Program(st) -> EngineHost.Driver(st)
	driver = |Program.({ shared, snapshot_declarations, worker_names, .. })| {
		checked = EngineHost.with_service_check(
			shared,
			|kind, bytes| WorkerRuntime.check(worker_names, kind, bytes),
		)
		plain = EngineHost.driver(checked)
		do_init = plain.init
		do_event = plain.event
		do_handles = plain.handles
		{
			..plain,
			init: |boot| {
				if boot.first() == Ok(13) {
					crash "contract: boot section 1 (location) missing section"
				}
				do_init(boot)
			},
			event: |state, cmds, work, node, handler, record| do_event(
				state,
				cmds,
				work,
				node,
				handler,
				if (node == 0xffffffff) Environment.prepare_result(snapshot_declarations, record) else record,
			),
			handles: |state, cmds, work, node, handler, record, handles| do_handles(
				state,
				cmds,
				work,
				node,
				handler,
				if (node == 0xffffffff) Environment.prepare_result(snapshot_declarations, record) else record,
				handles,
			),
		}
	}

	## The worker catalogue a worker thread uses without mounting a window.
	workers : Program(st) -> List(WorkerRuntime.Registration)
	workers = |Program.({ workers: catalogue, .. })| catalogue

	## Exercise the default mounting path at compile time.
	mounts : Program(st) -> U64
	mounts = |held| {
		(_, commands, _) = (ProgramCore.driver(held).init)([])
		commands.len()
	}
}

wrap : Boot.ProgramProps, Shared.Program(st) -> ProgramCore.Program(st)
wrap = |props, shared| {
	if props.zone_days > 7305 {
		crash "contract: ProgramProps.zone_days must be at most 7305"
	}
	media = match Boot.media_catalogue(props.media) {
		Ok(queries) => queries
		Err(reason) => crash reason
	}
	declarations = [
		{ section: 2, bytes: names(props.storage_keys), entries: [] },
		{ section: 6, bytes: names(media), entries: [] },
		{ section: 10, bytes: [props.zone_days.to_u8_wrap(), props.zone_days.shr_zf_wrap(8).to_u8_wrap()], entries: [] },
		{ section: 11, bytes: names(props.session_keys), entries: [] },
	]
	declared = declarations.fold(shared, EngineHost.with_declaration)
	checked = EngineHost.with_service_check(
		declared,
		|kind, bytes| {
			if kind == Environment.media_kind {
				query = Environment.media_query(bytes)?
				if !media.contains(query) {
					return Err("media query ${Str.inspect(query)} is not declared")
				}
			}
			Ok({})
		},
	)
	ProgramCore.Program.({ shared: checked, snapshot_declarations: Environment.snapshot_declarations(props), workers: [], worker_names: [] })
}

names : List(Str) -> List(U8)
names = |declared| declared.fold(ServiceWire.put_u32([], declared.len().to_u32_wrap()), ServiceWire.put_str)

boot_facts : Boot.ProgramProps, List(U8) -> Boot.Facts
boot_facts = |props, bytes| {
	facts = match Boot.read_environment(bytes, props.media) {
		Ok(boot) => boot
		Err(reason) => crash reason
	}
	match Boot.check_keys(facts, { local_keys: props.storage_keys, session_keys: props.session_keys }) {
		Ok(_) => facts
		Err(reason) => crash reason
	}
}
