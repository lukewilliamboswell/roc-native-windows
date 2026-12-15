import engine.EngineHost
import Engine
import ServiceWire

## Read-only resource measurements from Windows.
##
## **When to use:** Plot system load or show which programs use memory and CPU.
## **Where to start:** Add `Grants.telemetry` and subscribe to `watch_system({})`
## with `Engine.watch_latest`. The grant lets dependencies see running program names.
Telemetry := [].{

	## `NotGranted` means the app omitted `Grants.telemetry`. `Unavailable`
	## means sampling failed. `Refused` means the host could not admit the request.
	Error : [NotGranted, Unavailable, Refused]

	## Adapter-wide dedicated memory use and the local memory budget Windows
	## assigns to this app. Use can exceed the budget. Missing performance
	## counters report zero usage.
	GpuAdapter : { name : Str, dedicated_used_bytes : U64, dedicated_budget_bytes : U64 }

	## CPU percentages cover the interval since the previous sample. Each core
	## is a logical processor. Disk and network rates count bytes per second
	## across physical disks and non-loopback interfaces. Unavailable counters
	## yield zero rates. Adapters without a DXGI budget are absent.
	SystemSample : {
		cpu_total_percent : F32,
		cpu_per_core_percent : List(F32),
		memory_used_bytes : U64,
		memory_total_bytes : U64,
		commit_used_bytes : U64,
		commit_limit_bytes : U64,
		uptime_ms : U64,
		disk_read_bytes_per_sec : U64,
		disk_write_bytes_per_sec : U64,
		network_received_bytes_per_sec : U64,
		network_sent_bytes_per_sec : U64,
		gpus : List(GpuAdapter),
	}

	## CPU is a percentage of whole-machine capacity, zero on first sight.
	## Protected processes retain their IDs, name and thread count. Windows
	## may deny the other counters, in which case those fields read zero.
	Process : {
		process_id : U32,
		parent_process_id : U32,
		name : Str,
		cpu_percent : F32,
		working_set_bytes : U64,
		private_bytes : U64,
		thread_count : U32,
		handle_count : U32,
	}

	## First use takes two readings at least 100 ms apart on the sampler thread.
	## Requires `Grants.telemetry`.
	sample_system : {} -> Engine.Ask(SystemSample, Error)
	sample_system = |_| EngineHost.service_ask(
		{ kind: 300, payload: [], handles: [], policy: one_shot, local_refusal: None },
		read_system,
	)

	## Request a sample every second by default. Windows clamps shorter
	## intervals to at least 250 ms.
	WatchProps := { interval_ms : Engine.Milliseconds ?? 1_000 }

	## Subscribe with `Engine.watch_latest`. The sampler issues the first
	## reading immediately, then waits at least `interval_ms` between answers.
	## Disposing or replacing the watch stops sampling. Requires `Grants.telemetry`.
	watch_system : WatchProps -> Engine.Ask(SystemSample, Error)
	watch_system = |{ interval_ms }| EngineHost.service_ask(
		{
			kind: 301,
			payload: ServiceWire.put_u32([], interval_ms.to_u32()),
			handles: [],
			policy: { dispose: Cancel, supersede: Cancel, keep_current: Forbid, delivery: Subscription, exclusive: 0 },
			local_refusal: None,
		},
		read_system,
	)

	## Enumerate up to 2,048 running processes in Windows snapshot order.
	## Requires `Grants.telemetry`.
	list_processes : {} -> Engine.Ask(List(Process), Error)
	list_processes = |_| EngineHost.service_ask(
		{ kind: 302, payload: [], handles: [], policy: one_shot, local_refusal: None },
		read_processes,
	)
}

one_shot : EngineHost.ServicePolicy
one_shot = { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 }

read_system : EngineHost.ServiceOutcome -> Try(Telemetry.SystemSample, Telemetry.Error)
read_system = |outcome| match outcome {
	Answered({ tag: 300, handles: [], payload }) => Ok(decode_system(payload) ?? crash "contract: malformed system sample")
	failed => Err(failure(failed))
}

read_processes : EngineHost.ServiceOutcome -> Try(List(Telemetry.Process), Telemetry.Error)
read_processes = |outcome| match outcome {
	Answered({ tag: 302, handles: [], payload }) => Ok(decode_processes(payload) ?? crash "contract: malformed process list")
	failed => Err(failure(failed))
}

failure : EngineHost.ServiceOutcome -> Telemetry.Error
failure = |outcome| match outcome {
	Answered({ tag: 301, handles: [], payload: [253] }) => NotGranted
	Answered({ tag: 301, handles: [], payload: [1] }) => Unavailable
	Answered({ tag: 301, handles: [], payload: [2] }) => Refused
	Refused => Refused
	_ => crash "contract: unknown telemetry answer"
}

decode_system : List(U8) -> Try(Telemetry.SystemSample, _)
decode_system = |bytes| {
	cpu_total_percent = F32.from_bits(ServiceWire.get_u32(bytes, 0)?)
	memory_used_bytes = ServiceWire.get_u64(bytes, 4)?
	memory_total_bytes = ServiceWire.get_u64(bytes, 12)?
	commit_used_bytes = ServiceWire.get_u64(bytes, 20)?
	commit_limit_bytes = ServiceWire.get_u64(bytes, 28)?
	uptime_ms = ServiceWire.get_u64(bytes, 36)?
	disk_read_bytes_per_sec = ServiceWire.get_u64(bytes, 44)?
	disk_write_bytes_per_sec = ServiceWire.get_u64(bytes, 52)?
	network_received_bytes_per_sec = ServiceWire.get_u64(bytes, 60)?
	network_sent_bytes_per_sec = ServiceWire.get_u64(bytes, 68)?
	cores = ServiceWire.get_u32(bytes, 76)?.to_u64()
	var $at = 80.U64
	var $values = []
	while $values.len() < cores {
		$values = $values.append(F32.from_bits(ServiceWire.get_u32(bytes, $at)?))
		$at = $at + 4
	}
	count = ServiceWire.get_u32(bytes, $at)?.to_u64()
	$at = $at + 4
	var $gpus = []
	while $gpus.len() < count {
		(name, end) = ServiceWire.get_str(bytes, $at)?
		dedicated_used_bytes = ServiceWire.get_u64(bytes, end)?
		dedicated_budget_bytes = ServiceWire.get_u64(bytes, end + 8)?
		$gpus = $gpus.append({ name, dedicated_used_bytes, dedicated_budget_bytes })
		$at = end + 16
	}
	if ($at != bytes.len()) return Err(TrailingBytes)
	Ok({
		cpu_total_percent,
		cpu_per_core_percent: $values,
		memory_used_bytes,
		memory_total_bytes,
		commit_used_bytes,
		commit_limit_bytes,
		uptime_ms,
		disk_read_bytes_per_sec,
		disk_write_bytes_per_sec,
		network_received_bytes_per_sec,
		network_sent_bytes_per_sec,
		gpus: $gpus,
	})
}

decode_processes : List(U8) -> Try(List(Telemetry.Process), _)
decode_processes = |bytes| {
	count = ServiceWire.get_u32(bytes, 0)?.to_u64()
	var $at = 4.U64
	var $rows = []
	while $rows.len() < count {
		process_id = ServiceWire.get_u32(bytes, $at)?
		parent_process_id = ServiceWire.get_u32(bytes, $at + 4)?
		cpu_percent = F32.from_bits(ServiceWire.get_u32(bytes, $at + 8)?)
		working_set_bytes = ServiceWire.get_u64(bytes, $at + 12)?
		private_bytes = ServiceWire.get_u64(bytes, $at + 20)?
		thread_count = ServiceWire.get_u32(bytes, $at + 28)?
		handle_count = ServiceWire.get_u32(bytes, $at + 32)?
		(name, end) = ServiceWire.get_str(bytes, $at + 36)?
		$rows = $rows.append({
			process_id,
			parent_process_id,
			name,
			cpu_percent,
			working_set_bytes,
			private_bytes,
			thread_count,
			handle_count,
		})
		$at = end
	}
	if ($at != bytes.len()) return Err(TrailingBytes)
	Ok($rows)
}

## The default interval reaches Windows as one second, little endian.
expect match Telemetry.watch_system({}).sent() {
	ServiceRequest(request) => { kind: request.kind(), payload: request.payload() } == { kind: 301, payload: [232, 3, 0, 0] }
	_ => Bool.False
}

## One-shot requests need no operands.
expect match (Telemetry.sample_system({}).sent(), Telemetry.list_processes({}).sent()) {
	(ServiceRequest(sample), ServiceRequest(list)) => [{ kind: sample.kind(), payload: sample.payload() }, { kind: list.kind(), payload: list.payload() }] == [{ kind: 300, payload: [] }, { kind: 302, payload: [] }]
	_ => Bool.False
}

## Both kinds of sample preserve grant denial and host errors.
expect [
	failure(Answered({ tag: 301, payload: [253], handles: [] })),
	failure(Answered({ tag: 301, payload: [1], handles: [] })),
	failure(Answered({ tag: 301, payload: [2], handles: [] })),
	failure(Refused),
] == [NotGranted, Unavailable, Refused, Refused]

## A missing adapter count invalidates the sample.
expect decode_system(List.repeat(0, 80)).is_err()

## A process list must end after its declared rows.
expect decode_processes([0, 0, 0, 0, 1]).is_err()

## A truncated process row fails without decoding an empty name.
expect decode_processes([1, 0, 0, 0]).is_err()

## All nine counters and nested lists decode in wire order.
expect {
	numbers : List(U64)
	numbers = [1, 2, 3, 4, 5, 6, 7, 8, 9]
	head = numbers.fold(ServiceWire.put_u32([], (50.0.F32).to_bits()), ServiceWire.put_u64)
	cores = ServiceWire.put_u32(ServiceWire.put_u32(head, 1), (25.0.F32).to_bits())
	gpu = ServiceWire.put_str(ServiceWire.put_u32(cores, 1), "GPU")
	sample = decode_system(ServiceWire.put_u64(ServiceWire.put_u64(gpu, 10), 11))?
	sample == {
		cpu_total_percent: 50.0,
		cpu_per_core_percent: [25.0],
		memory_used_bytes: 1,
		memory_total_bytes: 2,
		commit_used_bytes: 3,
		commit_limit_bytes: 4,
		uptime_ms: 5,
		disk_read_bytes_per_sec: 6,
		disk_write_bytes_per_sec: 7,
		network_received_bytes_per_sec: 8,
		network_sent_bytes_per_sec: 9,
		gpus: [{ name: "GPU", dedicated_used_bytes: 10, dedicated_budget_bytes: 11 }],
	}
}

## Process names use a byte length and can contain non-ASCII text.
expect {
	prefix : List(U32)
	prefix = [1, 23, 12, (2.5.F32).to_bits()]
	memory = ServiceWire.put_u64(ServiceWire.put_u64(prefix.fold([], ServiceWire.put_u32), 1024), 512)
	counts = ServiceWire.put_u32(ServiceWire.put_u32(memory, 6), 7)
	rows = decode_processes(ServiceWire.put_str(counts, "デモ.exe"))?
	rows == [
		{
			process_id: 23,
			parent_process_id: 12,
			cpu_percent: 2.5,
			working_set_bytes: 1024,
			private_bytes: 512,
			thread_count: 6,
			handle_count: 7,
			name: "デモ.exe",
		},
	]
}
