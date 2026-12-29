import engine.Engine as Shared
import engine.EngineHost
import Boot
import Environment
import ServiceWire
import WorkerRuntime

## The Windows program owns its declarations and validates boot facts before
## handing them to the pure engine. It stores no mounted application data.
ProgramCore := [].{

	## The shared program builder plus the platform declarations and worker registrations.
	Program(st) :: {
		make_shared : List(EngineHost.HostHandle) -> Shared.Program(st),
		snapshot_declarations : List(U8),
		workers : List(WorkerRuntime.Registration),
		worker_names : List(Str),
		worker_budget_mib : U32,
		url_schemes : List(Str),
		accept_launch_files : Bool,
	}.{

		## Register the worker tasks the program's requests may use.
		with_workers : Program(st), List(WorkerRuntime.Registration) -> Program(st)
		with_workers = |held, registrations| {
			combined = held.workers.concat(registrations)
			catalogue = match WorkerRuntime.catalogue(combined) {
				Ok(task_names) => task_names
				Err(err) => crash WorkerRuntime.format_catalogue_error(err)
			}
			{ ..held, workers: combined, worker_names: catalogue }
		}

		## Set the pool-wide worker memory budget (`Auto` derives from free
		## physical memory; `Mib(n)` sets an explicit budget in MiB).
		## `ROC_HOST_WORKER_BUDGET_MIB` overrides this declaration, and an OS
		## low-memory notification still shrinks whichever applies.
		## `Mib(0)` and values above 1,048,576 (1 TiB) are contract errors.
		with_worker_budget : Program(st), [Auto, Mib(U32)] -> Program(st)
		with_worker_budget = |held, budget| {
			mib = match validate_worker_budget(budget) {
				Ok(value) => value
				Err(err) => crash format_worker_budget_error(err)
			}
			{ ..held, worker_budget_mib: mib }
		}
	}

	## An app can omit boot facts while still supplying a view.
	program : (() -> Shared.Elem(Shared.Root)) -> Program({})
	program = |view| ProgramCore.program_boot({}, |_| view())

	## Initialize directly from the sample taken at mount.
	program_boot : Boot.ProgramProps, (Boot.Facts -> Shared.Elem(Shared.Root)) -> Program({})
	program_boot = |props, view| wrap(props, |handles| EngineHost.program_raw({ max_inflight: props.max_inflight }, |bytes| view(boot_facts(props, bytes, handles))))

	## Store and view receive the same checked boot sample.
	program_store : Boot.ProgramProps, (Boot.Facts -> Shared.Store(st, h)), (Boot.Facts -> Shared.Elem(Shared.StoreRoot(st))) -> Program(st)
	program_store = |props, start, view| wrap(
		props,
		|handles| EngineHost.program_raw_store(
			{ max_inflight: props.max_inflight },
			|bytes| {
				facts = boot_facts(props, bytes, handles)
				{ start: start(facts), view: view(facts) }
			},
		),
	)

	## Validate boot input without making live facts available to the first frame.
	program_startup : Boot.ProgramProps, Shared.Entries(route), (route -> Shared.Elem(Shared.Root)) -> Program({})
	program_startup = |props, entries, view| wrap(
		props,
		|handles| EngineHost.program_startup(
			{ max_inflight: props.max_inflight },
			entries,
			{
				check: |bytes| {
					_ = boot_facts(props, bytes, handles)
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
		|handles| EngineHost.program_startup_store(
			{ max_inflight: props.max_inflight },
			entries,
			{
				check: |bytes| {
					_ = boot_facts(props, bytes, handles)
					{}
				},
				start,
				view,
			},
		),
	)

	## Bind the engine driver with platform declarations and service checks.
	driver : Program(st) -> EngineHost.Driver(st)
	driver = |held| driver_with_handles(held, [])

	## Mount the program with boot bytes and host-staged cold-launch file handles.
	init_with_handles : Program(st), List(U8), List(Box(U64)) -> (EngineHost.App(st), List(U8), List(U8))
	init_with_handles = |held, boot, raw_handles| {
		handles = raw_handles.map(EngineHost.handle_from_box)
		((driver_with_handles(held, handles)).init)(boot)
	}

	## Deliver a service answer to its waiting request after prefixing any
	## environment snapshot answer with the program's immutable declarations.
	deliver_answer : Program(st), EngineHost.App(st), List(U8), List(U8), { id : U64, record : List(U8), handles : List(Box(U64)) } -> (EngineHost.App(st), List(U8), List(U8))
	deliver_answer = |Program.({ snapshot_declarations, .. }), state, cmds, work, { id, record, handles }| EngineHost.deliver_answer(state, cmds, work, id, Environment.prepare_result(snapshot_declarations, record), handles)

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

driver_with_handles : ProgramCore.Program(st), List(EngineHost.HostHandle) -> EngineHost.Driver(st)
driver_with_handles = |ProgramCore.Program.({ make_shared, snapshot_declarations, worker_names, worker_budget_mib, url_schemes, accept_launch_files, .. }), launch_handles| {
	shared = make_shared(launch_handles)
	with_budget = EngineHost.with_declaration(
		shared,
		{ section: 15, bytes: ServiceWire.put_u32([], worker_budget_mib), entries: [] },
	)
	launch_decl_bytes = names(url_schemes).append(if (accept_launch_files) 1 else 0)
	with_launch = EngineHost.with_declaration(
		with_budget,
		{ section: 16, bytes: launch_decl_bytes, entries: [] },
	)
	# EngineHost.with_service_check requires Try({}, Str) at the engine boundary.
	checked = EngineHost.with_service_check(
		with_launch,
		|kind, bytes| WorkerRuntime.check(worker_names, kind, bytes).map_err(WorkerRuntime.format_check_error),
	)
	plain = EngineHost.driver(checked)
	do_init = plain.init
	{
		..plain,
		init: |boot| {
			if boot.first() == Ok(13) {
				crash "contract: boot section 1 (location) missing section"
			}
			do_init(boot)
		},
		event: EngineHost.deliver_event,
		handles: EngineHost.deliver_handles,
		answer: |state, cmds, work, id, record, handles| EngineHost.deliver_answer(
			state,
			cmds,
			work,
			id,
			Environment.prepare_result(snapshot_declarations, record),
			handles,
		),
	}
}

wrap : Boot.ProgramProps, (List(EngineHost.HostHandle) -> Shared.Program(st)) -> ProgramCore.Program(st)
wrap = |props, make_raw| {
	if props.zone_days > 7305 {
		crash "contract: ProgramProps.zone_days must be at most 7305"
	}
	media = match Boot.media_catalogue(props.media) {
		Ok(queries) => queries
		Err(err) => crash Boot.format_media_catalogue_error(err)
	}
	env_vars = match Boot.env_catalogue(props.env_vars) {
		Ok(vars) => vars
		Err(err) => crash Boot.format_env_catalogue_error(err)
	}
	url_schemes = match Boot.url_scheme_catalogue(props.url_schemes) {
		Ok(schemes) => schemes
		Err(err) => crash Boot.format_url_scheme_catalogue_error(err)
	}
	accept_launch_files = match props.launch_files {
		AcceptLaunchFiles => True
		IgnoreLaunchFiles => False
	}
	declarations = [
		{ section: 2, bytes: names(props.storage_keys), entries: [] },
		{ section: 6, bytes: names(media), entries: [] },
		{ section: 10, bytes: [props.zone_days.to_u8_wrap(), props.zone_days.shr_zf_wrap(8).to_u8_wrap()], entries: [] },
		{ section: 11, bytes: names(props.session_keys), entries: [] },
		{ section: 12, bytes: names(env_vars), entries: [] },
	]
	make_shared = |handles| {
		declared = declarations.fold(make_raw(handles), EngineHost.with_declaration)
		# EngineHost.with_service_check requires Try({}, Str) at the engine boundary.
		EngineHost.with_service_check(
			declared,
			|kind, bytes| check_media_service(media, kind, bytes).map_err(format_media_check_error),
		)
	}
	ProgramCore.Program.(
		{
			make_shared,
			snapshot_declarations: Environment.snapshot_declarations(props),
			workers: [],
			worker_names: [],
			worker_budget_mib: 0,
			url_schemes,
			accept_launch_files,
		},
	)
}

MediaCheckError : [InvalidPayload(Environment.MediaQueryError), UndeclaredQuery(Str)]

check_media_service : List(Str), U16, List(U8) -> Try({}, MediaCheckError)
check_media_service = |media, kind, bytes| {
	if kind == Environment.media_kind {
		query = Environment.media_query(bytes) ? |err| InvalidPayload(err)
		if !media.contains(query) {
			return Err(UndeclaredQuery(query))
		}
	}
	Ok({})
}

format_media_check_error : MediaCheckError -> Str
format_media_check_error = |err| match err {
	InvalidPayload(query_err) => Environment.format_media_query_error(query_err)
	UndeclaredQuery(query) => "media query ${Str.inspect(query)} is not declared"
}

WorkerBudgetError : [ZeroMib, ExceedsLimit(U32)]

format_worker_budget_error : WorkerBudgetError -> Str
format_worker_budget_error = |err| match err {
	ZeroMib => "contract: with_worker_budget Mib(0) would be read as Auto; write Auto instead"
	ExceedsLimit(n) => "contract: with_worker_budget Mib(${n.to_str()}) exceeds 1048576 MiB (1 TiB)"
}

validate_worker_budget : [Auto, Mib(U32)] -> Try(U32, WorkerBudgetError)
validate_worker_budget = |budget| match budget {
	Auto => Ok(0)
	Mib(0) => Err(ZeroMib)
	Mib(n) if n > 1048576 => Err(ExceedsLimit(n))
	Mib(n) => Ok(n)
}

names : List(Str) -> List(U8)
names = |declared| declared.fold(ServiceWire.put_u32([], declared.len().to_u32_wrap()), ServiceWire.put_str)

boot_facts : Boot.ProgramProps, List(U8), List(EngineHost.HostHandle) -> Boot.Facts
boot_facts = |props, bytes, launch_handles| {
	facts = match Boot.read_environment_with_handles(bytes, props.media, launch_handles) {
		Ok(boot) => boot
		Err(err) => crash Boot.format_environment_error(err)
	}
	match Boot.check_keys(facts, { local_keys: props.storage_keys, session_keys: props.session_keys, env_vars: props.env_vars }) {
		Ok(_) => facts
		Err(err) => crash Boot.format_key_check_error(err)
	}
}

## Worker budget validation rejects Mib(0) and values above 1 TiB.
expect {
	[
		validate_worker_budget(Auto) == Ok(0),
		validate_worker_budget(Mib(1)) == Ok(1),
		validate_worker_budget(Mib(512)) == Ok(512),
		validate_worker_budget(Mib(1048576)) == Ok(1048576),
		validate_worker_budget(Mib(0)).is_err(),
		validate_worker_budget(Mib(1048577)).is_err(),
	]
		== [True, True, True, True, True, True]
}

## Declarations carry section 15 (4-byte LE MiB) for both default Auto and explicit budget.
expect {
	default_keys = ((ProgramCore.driver(ProgramCore.program(|| Shared.text("")))).keys)()
	budgeted_keys = ((ProgramCore.driver(ProgramCore.program(|| Shared.text("")).with_worker_budget(Mib(512)))).keys)()
	tags = |bytes| {
		var $at = 0.U64
		var $out = []
		while $at < bytes.len() {
			tag = bytes.get($at) ?? 0
			len = (ServiceWire.get_u32(bytes, $at + 1) ?? 0).to_u64()
			body = bytes.sublist({ start: $at + 5, len })
			$out = $out.append((tag, body))
			$at = $at + 5 + len
		}
		$out
	}
	default_tags = tags(default_keys)
	budgeted_tags = tags(budgeted_keys)
	default_15 = default_tags.find_first(|(tag, _)| tag == 15)
	budgeted_15 = budgeted_tags.find_first(|(tag, _)| tag == 15)
	default_tags.map(|(tag, _)| tag) == [2, 6, 10, 11, 12, 14, 15, 16]
		and default_15 == Ok((15, [0, 0, 0, 0]))
		and budgeted_15 == Ok((15, [0, 2, 0, 0]))
}

## Boot sections 12 (env) and 16 (launch-files) pass cleanly through EngineHost section splitting around root (13) and startup (14).
expect {
	env_program = ProgramCore.program_boot(
		{ env_vars: ["APP_FLAG"], url_schemes: ["myapp"], launch_files: AcceptLaunchFiles },
		|boot| Shared.text(Boot.boot_env(boot, "APP_FLAG") ?? "missing"),
	)
	put_section = |bytes, tag, body| ServiceWire.put_u32(bytes.append(tag), body.len().to_u32_wrap()).concat(body)
	root_body = ServiceWire.put_str(ServiceWire.put_str([0], ""), "div")
	env_with_16 = Boot.write_environment({ url: "myapp://open", env: [("APP_FLAG", "enabled")] })
	# Split off trailing section 16 (13 bytes: tag 16 + len 8 + count 0 + refused 0) so tags ascend: 1..12, 13, 14, 16.
	env_1_to_12 = env_with_16.drop_last(13)
	section_16 = env_with_16.take_last(13)
	boot_bytes = put_section(put_section(env_1_to_12, 13, root_body), 14, [0]).concat(section_16)
	(_, cmds, _) = ProgramCore.init_with_handles(env_program, boot_bytes, [])
	!cmds.is_empty()
}
