import ServiceWire
import WorkerRuntime

## The Windows program: a runtime driver paired with its registered worker
## tasks and worker pool memory budget. Both `Tea.program*` and
## `Signals.program*` construct a `Program`.
##
## **When to use:** You want to register background worker tasks or cap worker
## pool memory on a `Tea` or `Signals` program.
## **Where to start:** Pass a `Program` from `Signals.program*` or
## `Tea.program*`, then chain `with_workers` or `with_worker_budget`.
Program := [].{

	## Runtime operations that the Windows host drives through `platform/main.roc`.
	Driver(state) : {
		version : U32,
		keys : () -> List(U8),
		init : List(U8), List(Box(U64)) -> (state, List(U8), List(U8)),
		event : state, List(U8), List(U8), U32, U32, List(U8) -> (state, List(U8), List(U8)),
		handles : state, List(U8), List(U8), U32, U32, List(U8), List(Box(U64)) -> (state, List(U8), List(U8)),
		collect : state, U64, List(U8), List(Box(U64)) -> state,
		settle : state, List(U8), List(U8) -> (state, List(U8), List(U8)),
	}

	## One host call's result using an already-boxed state so polymorphic
	## `platform/main.roc` entry points do not unbox and re-box `state` across
	## the driver closure boundary.
	HostStep(state) : { cmds : List(U8), state : Box(state), work : List(U8) }

	## Boxed-state runtime operations invoked by `platform/main.roc`.
	HostDriver(state) : {
		init : List(U8), List(Box(U64)) -> HostStep(state),
		event : Box(state), List(U8), List(U8), U32, U32, List(U8) -> HostStep(state),
		handles : Box(state), List(U8), List(U8), U32, U32, List(U8), List(Box(U64)) -> HostStep(state),
		collect : Box(state), U64, List(U8), List(Box(U64)) -> Box(state),
		settle : Box(state), List(U8), List(U8) -> HostStep(state),
	}

	## A Windows program bound to a runtime driver, worker catalogue, and memory budget.
	Program(state) : ProgramValue(state)

	## Construct a program directly from a runtime driver.
	from_driver : Driver(state) -> ProgramValue(state)
	from_driver = |d| {
		h = host_from_driver(d)
		ProgramValue.(
			{
				driver: d,
				host: h,
				rebuild: |_, _| (d, h),
				workers: [],
				worker_names: [],
				worker_budget_mib: 0,
			},
		)
	}

	## Construct a program whose driver can rebind its worker-name check and
	## worker memory budget when `with_workers` or `with_worker_budget` is called.
	with_driver_builder : (Driver(state), HostDriver(state)), (List(Str), U32 -> (Driver(state), HostDriver(state))) -> ProgramValue(state)
	with_driver_builder = |(d, h), rebuild| ProgramValue.(
		{
			driver: d,
			host: h,
			rebuild,
			workers: [],
			worker_names: [],
			worker_budget_mib: 0,
		},
	)

	## Check the default page with an empty boot sample. Calling this in a
	## top-level constant checks the mount at compile time, including the
	## platform's service declarations. The result is the command batch size.
	mounts : ProgramValue(state) -> U64
	mounts = |program_to_check| {
		(_, commands, _) = (Program.driver(program_to_check).init)([], [])
		commands.len()
	}

	## The runtime driver bound to this program.
	driver : ProgramValue(state) -> Driver(state)
	driver = |ProgramValue.({ driver: found, .. })| found

	## The boxed-state host driver bound to this program.
	host : ProgramValue(state) -> HostDriver(state)
	host = |ProgramValue.({ host: found, .. })| found

	## The worker catalogue a worker thread uses without mounting a window.
	workers : ProgramValue(state) -> List(WorkerRuntime.Registration)
	workers = |ProgramValue.({ workers: catalogue, .. })| catalogue

	## The declared pool-wide worker memory budget in MiB (`0` = `Auto`).
	worker_budget_mib : ProgramValue(state) -> U32
	worker_budget_mib = |ProgramValue.({ worker_budget_mib: mib, .. })| mib

	## Validate and encode a worker budget into MiB (`0` for `Auto`).
	validate_worker_budget : [Auto, Mib(U32)] -> Try(U32, WorkerBudgetError)
	validate_worker_budget = |budget| match budget {
		Auto => Ok(0)
		Mib(0) => Err(ZeroMib)
		Mib(n) if n > 1048576 => Err(ExceedsLimit(n))
		Mib(n) => Ok(n)
	}

	## Format a [WorkerBudgetError] for a contract diagnostic.
	format_worker_budget_error : WorkerBudgetError -> Str
	format_worker_budget_error = |err| match err {
		ZeroMib => "contract: with_worker_budget Mib(0) would be read as Auto; write Auto instead"
		ExceedsLimit(n) => "contract: with_worker_budget Mib(${n.to_str()}) exceeds 1048576 MiB (1 TiB)"
	}

	## Validation errors for `with_worker_budget`.
	WorkerBudgetError : [ZeroMib, ExceedsLimit(U32)]

	## Backing record for [Program.Program] carrying the runtime driver, worker catalogue, and budget.
	ProgramValue(state) :: {
		driver : Program.Driver(state),
		host : Program.HostDriver(state),
		rebuild : List(Str), U32 -> (Program.Driver(state), Program.HostDriver(state)),
		workers : List(WorkerRuntime.Registration),
		worker_names : List(Str),
		worker_budget_mib : U32,
	}.{

		## Register the worker tasks the program's requests may use.
		with_workers : ProgramValue(state), List(WorkerRuntime.Registration) -> ProgramValue(state)
		with_workers = |held, registrations| {
			combined = held.workers.concat(registrations)
			catalogue = match WorkerRuntime.catalogue(combined) {
				Ok(task_names) => task_names
				Err(err) => crash WorkerRuntime.format_catalogue_error(err)
			}
			(next_driver, next_host) = (held.rebuild)(catalogue, held.worker_budget_mib)
			{ ..held, driver: next_driver, host: next_host, workers: combined, worker_names: catalogue }
		}

		## Set the pool-wide worker memory budget (`Auto` derives from free
		## physical memory; `Mib(n)` sets an explicit budget in MiB).
		## `ROC_HOST_WORKER_BUDGET_MIB` overrides this declaration, and an OS
		## low-memory notification still shrinks whichever applies.
		## `Mib(0)` and values above 1,048,576 (1 TiB) are contract errors.
		with_worker_budget : ProgramValue(state), [Auto, Mib(U32)] -> ProgramValue(state)
		with_worker_budget = |held, budget| {
			mib = match Program.validate_worker_budget(budget) {
				Ok(value) => value
				Err(err) => crash Program.format_worker_budget_error(err)
			}
			(next_driver, next_host) = (held.rebuild)(held.worker_names, mib)
			{ ..held, driver: next_driver, host: next_host, worker_budget_mib: mib }
		}
	}
}

host_from_driver : Program.Driver(state) -> Program.HostDriver(state)
host_from_driver = |d| {
	init: |boot, launch_handles| {
		(state, cmds, work) = (d.init)(boot, launch_handles)
		{ cmds, state: Box.box(state), work }
	},
	event: |boxed, buf, wbuf, node, handler, payload| {
		(next, cmds, work) = (d.event)(Box.unbox(boxed), buf, wbuf, node, handler, payload)
		{ cmds, state: Box.box(next), work }
	},
	handles: |boxed, buf, wbuf, node, handler, record, blobs| {
		(next, cmds, work) = (d.handles)(Box.unbox(boxed), buf, wbuf, node, handler, record, blobs)
		{ cmds, state: Box.box(next), work }
	},
	collect: |boxed, id, record, handles| Box.box((d.collect)(Box.unbox(boxed), id, record, handles)),
	settle: |boxed, buf, wbuf| {
		(next, cmds, work) = (d.settle)(Box.unbox(boxed), buf, wbuf)
		{ cmds, state: Box.box(next), work }
	},
}

## Worker budget validation rejects Mib(0) and values above 1 TiB.
expect {
	[
		Program.validate_worker_budget(Auto) == Ok(0),
		Program.validate_worker_budget(Mib(1)) == Ok(1),
		Program.validate_worker_budget(Mib(512)) == Ok(512),
		Program.validate_worker_budget(Mib(1048576)) == Ok(1048576),
		Program.validate_worker_budget(Mib(0)).is_err(),
		Program.validate_worker_budget(Mib(1048577)).is_err(),
	]
		== [True, True, True, True, True, True]
}
