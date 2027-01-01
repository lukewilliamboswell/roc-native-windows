import engine.Engine as Shared
import engine.EngineHost
import Boot
import Clock
import Effect
import Environment
import Program
import ServiceWire
import WorkerRuntime

## The Windows program owns its declarations and validates boot facts before
## handing them to the pure engine. It stores no mounted application data.
ProgramCore := [].{

	## An app can omit boot facts while still supplying a view.
	program : (() -> Shared.Elem(Shared.Root)) -> Program.Program(EngineHost.App({}))
	program = |view| ProgramCore.program_boot({}, |_| view())

	## Initialize directly from the sample taken at mount.
	program_boot : Boot.ProgramProps, (Boot.Facts -> Shared.Elem(Shared.Root)) -> Program.Program(EngineHost.App({}))
	program_boot = |props, view| to_program(
		wrap_raw(
			props,
			|handles| EngineHost.program_raw({ max_inflight: props.max_inflight }, |bytes| view(boot_facts(props, bytes, handles))),
		),
	)

	## Store and view receive the same checked boot sample.
	program_store : Boot.ProgramProps, (Boot.Facts -> Shared.Store(st, h)), (Boot.Facts -> Shared.Elem(Shared.StoreRoot(st))) -> Program.Program(EngineHost.App(st))
	program_store = |props, start, view| to_program(
		wrap_raw(
			props,
			|handles| EngineHost.program_raw_store(
				{ max_inflight: props.max_inflight },
				|bytes| {
					facts = boot_facts(props, bytes, handles)
					{ start: start(facts), view: view(facts) }
				},
			),
		),
	)

	## Validate boot input without making live facts available to the first frame.
	program_startup : Boot.ProgramProps, Shared.Entries(route), (route -> Shared.Elem(Shared.Root)) -> Program.Program(EngineHost.App({}))
	program_startup = |props, entries, view| to_program(
		wrap_raw(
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
		),
	)

	## The fixed route constructs both the initial store and the view.
	program_startup_store : Boot.ProgramProps, Shared.Entries(route), (route -> Shared.Store(st, h)), (route -> Shared.Elem(Shared.StoreRoot(st))) -> Program.Program(EngineHost.App(st))
	program_startup_store = |props, entries, start, view| to_program(
		wrap_raw(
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
		),
	)
}

RawProgram(st) : {
	make_shared : List(EngineHost.HostHandle) -> Shared.Program(st),
	snapshot_declarations : List(U8),
	url_schemes : List(Str),
	accept_launch_files : Bool,
}

to_program : RawProgram(st) -> Program.Program(EngineHost.App(st))
to_program = |raw| Program.with_driver_builder(
	program_drivers(raw, [], 0),
	|worker_names, worker_budget_mib| program_drivers(raw, worker_names, worker_budget_mib),
)

program_drivers : RawProgram(st), List(Str), U32 -> (Program.Driver(EngineHost.App(st)), Program.HostDriver(EngineHost.App(st)))
program_drivers = |raw, worker_names, worker_budget_mib| {
	plain = |handles| engine_driver(raw, handles, worker_names, worker_budget_mib)
	default_plain = plain([])
	driver : Program.Driver(EngineHost.App(st))
	driver = {
		version: default_plain.version,
		keys: default_plain.keys,
		init: |boot, raw_handles| {
			handles = raw_handles.map(EngineHost.handle_from_box)
			(plain(handles).init)(boot)
		},
		event: EngineHost.deliver_event,
		handles: EngineHost.deliver_handles,
		collect: default_plain.collect,
		settle: EngineHost.settle_answers,
	}
	host : Program.HostDriver(EngineHost.App(st))
	host = {
		init: |boot, raw_handles| {
			handles = raw_handles.map(EngineHost.handle_from_box)
			(state, cmds, work) = (plain(handles).init)(boot)
			{ cmds, state: Box.box(state), work }
		},
		event: |boxed, buf, wbuf, node, handler, payload| {
			(next, cmds, work) = EngineHost.deliver_event(Box.unbox(boxed), buf, wbuf, node, handler, payload)
			{ cmds, state: Box.box(next), work }
		},
		handles: |boxed, buf, wbuf, node, handler, record, blobs| {
			(next, cmds, work) = EngineHost.deliver_handles(Box.unbox(boxed), buf, wbuf, node, handler, record, blobs)
			{ cmds, state: Box.box(next), work }
		},
		collect: |boxed, id, record, handles| Box.box((default_plain.collect)(Box.unbox(boxed), id, record, handles)),
		settle: |boxed, buf, wbuf| {
			(next, cmds, work) = EngineHost.settle_answers(Box.unbox(boxed), buf, wbuf)
			{ cmds, state: Box.box(next), work }
		},
	}
	(driver, host)
}

engine_driver : RawProgram(st), List(EngineHost.HostHandle), List(Str), U32 -> EngineHost.Driver(st)
engine_driver = |{ make_shared, snapshot_declarations, url_schemes, accept_launch_files }, launch_handles, worker_names, worker_budget_mib| {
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
		answer: |state, cmds, work, id, record, handles| EngineHost.deliver_answer(state, cmds, work, id, Environment.prepare_result(snapshot_declarations, record), handles),
		collect: |state, id, record, handles| EngineHost.collect_answer(state, id, Environment.prepare_result(snapshot_declarations, record), handles),
	}
}

wrap_raw : Boot.ProgramProps, (List(EngineHost.HostHandle) -> Shared.Program(st)) -> RawProgram(st)
wrap_raw = |props, make_raw| {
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
		EngineHost.with_service_check(
			declared,
			|kind, bytes| check_media_service(media, kind, bytes).map_err(format_media_check_error),
		)
	}
	{
		make_shared,
		snapshot_declarations: Environment.snapshot_declarations(props),
		url_schemes,
		accept_launch_files,
	}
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

## Declarations carry section 15 (4-byte LE MiB) for both default Auto and explicit budget.
expect {
	default_keys = (Program.driver(ProgramCore.program(|| Shared.text(""))).keys)()
	budgeted_keys = (Program.driver(ProgramCore.program(|| Shared.text("")).with_worker_budget(Mib(512))).keys)()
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
	(_, cmds, _) = (Program.driver(env_program).init)(boot_bytes, [])
	!cmds.is_empty()
}

## Through the driver a non-final interval tick updates the view and keeps the request live.
expect {
	props : Boot.ProgramProps
	props = {}
	view = || Shared.state(
		"waiting",
		|status| Shared.element(
			"main",
			[],
			[
				Shared.text_s(status.signal()),
				Shared.watch_latest(
					Shared.const({}),
					|_| [Clock.interval(47)],
					status.on_result(
						|_, _, outcome| match outcome {
							Ok(ms) => "tick ${ms.to_str()}"
							Err(_) => "clock error"
						},
					),
				),
			],
		),
	)
	driver = engine_driver(wrap_raw(props, |_handles| EngineHost.program_raw({ max_inflight: props.max_inflight }, |_| view())), [], [], 0)
	(initial, issued, _) = (driver.init)([])
	tick = |ms| ServiceWire.put_i64([32, 0, 5, 0, 0, 0, 0, 0, 8, 0, 0, 0], ms)
	(first, update_one, _) = (driver.answer)(initial, [], [], 1, tick(100), [])
	(last, update_two, _) = (driver.answer)(first, [], [], 1, tick(147), [])
	issued.take_last(27) == [32, 1, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0, 47, 0, 0, 0]
		and update_one.take_last(8) == "tick 100".to_utf8()
		and update_two.take_last(8) == "tick 147".to_utf8()
		and (driver.live)(last) == [1]
}

## An environment answer reads the same whether it has a turn of its own or
## shares one. Each path has to add the declarations first.
expect {
	props : Boot.ProgramProps
	props = { media: ["(color)"], storage_keys: ["theme"], session_keys: ["draft"] }
	view = |_| Shared.state(
		"waiting",
		|status| Shared.element(
			"main",
			[],
			[
				Shared.text_s(status.signal()),
				Shared.watch_latest(
					Shared.const({}),
					|_| [Environment.snapshot({})],
					status.on_result(
						|_, _, result| match result {
							Ok(fresh) => fresh.storage.fold("", |text, (key, value)| "${text}${key}=${value}")
							Err(_) => "refused"
						},
					),
				),
			],
		),
	)
	facts : Boot.Facts
	facts = { url: "/", now_ms: 1, seed: 2, media: [("(color)", True)], storage: [("theme", "dark")], session: [] }
	body = Boot.write_environment(facts)
	answer = ServiceWire.put_u32([32, 1, 31, 0, 0, 0, 0, 0], body.len().to_u32_wrap()).concat(body)
	driver = engine_driver(wrap_raw(props, |handles| EngineHost.program_raw({ max_inflight: props.max_inflight }, |bytes| view(boot_facts(props, bytes, handles)))), [], [], 0)
	mounted = || {
		(state, _, _) = (driver.init)([])
		state
	}
	(_, alone, _) = (driver.answer)(mounted(), [], [], 1, answer, [])
	(_, shared, _) = EngineHost.settle_answers((driver.collect)(mounted(), 1, answer, []), [], [])
	[alone, shared].map(|batch| batch.take_last(10)) == List.repeat("theme=dark".to_utf8(), 2)
}
