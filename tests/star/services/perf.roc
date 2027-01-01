app [target] {
	engine: "https://github.com/lukewilliamboswell/roc-signals/releases/download/0.12.0-rc1/engine-owLCHocYdfCxmR9gPQ1CovP1yASHdcndf9YXpCXxHzC.tar.zst",
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import engine.EngineHost
import pf.Boot
import pf.FileInternal
import pf.FileWire
import pf.ServiceWire
import pf.Signals
import pf.Wire
import pf.WorkerRuntime
import star.Bench
import star.Star

field_counts : List(U64)
field_counts = [64, 128, 256, 512, 1024, 2048]

environment_sizes : List(U64)
environment_sizes = [128, 512, 2048, 8192, 32768]

message_sizes : List(U64)
message_sizes = [1024, 4096, 16384, 65536, 262144, 1048576]

handle_counts : List(U64)
handle_counts = [1, 2, 4, 8, 16, 32, 64]

row_counts : List(U64)
row_counts = [64, 256, 1024, 4096, 16384, 65536]

target = Star.suite([
	Bench.workload({
		name: "boot-facts",
		cases: field_counts,
		setup: |count| Boot.write_environment(boot_facts(count)),
		run: |bytes| Boot.read_environment(bytes, []),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "boot-environment",
		cases: environment_sizes,
		setup: |size| Boot.write_environment(boot_environment(size)),
		run: |bytes| Boot.read_environment(bytes, []),
		measure: Bench.input(|bytes| { bytes: bytes.len() }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "response-head",
		cases: field_counts,
		setup: response_head,
		run: ServiceWire.response_head,
		max_growth: Linear,
	}),
	Bench.workload({
		name: "worker-message-encode",
		cases: message_sizes,
		setup: worker_message,
		run: encode_message,
		measure: Bench.output(|bytes| { bytes: bytes.len() }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "worker-message-decode",
		cases: message_sizes,
		setup: |size| encode_message(worker_message(size)),
		run: decode_message,
		measure: Bench.input(|bytes| { bytes: bytes.len() }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "worker-request-handles",
		cases: handle_counts,
		setup: files,
		run: |value| FileWire.encode_with_handles("bench/handles", value, AsGiven).map_ok(|sent| WorkerRuntime.request({ task: "bench/handles", input: sent.bytes, handles: sent.handles, timeout_ms: 0, memory_expect_mib: 0, memory_limit_mib: 0, on_dispose: Stop, on_cancel: Stop, prepared: Unprepared, refusal: None })),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "rows-distinct",
		cases: row_counts,
		setup: |count| rows(count, count // 2),
		run: |items| Signals.Rows.distinct(items, |item| item.key),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "rows-from-list",
		cases: row_counts,
		setup: |count| rows(count, count),
		run: |items| Signals.Rows.from_list(items, |item| item.key),
		max_growth: Linear,
	}),
])

boot_facts : U64 -> Boot.Facts
boot_facts = |count| {
	storage: (0.U64).until(count).map(|index| ("key-${(10000 + index).to_str()}", "sample value")).collect(),
}

boot_environment : U64 -> Boot.Facts
boot_environment = |size| {
	value = Str.join_with(List.repeat("x", size), "")
	{ env: (0.U64).until(32).map(|index| ("APP_ITEM_${index.to_str()}", value)).collect() }
}

response_head : U64 -> List(U8)
response_head = |count| {
	var $bytes = ServiceWire.put_u32([200, 0], count.to_u32_wrap())
	for index in (0.U64).until(count) {
		$bytes = ServiceWire.put_str(ServiceWire.put_str($bytes, "X-Item-${index.to_str()}"), "sample value")
	}
	$bytes
}

MessageRow : { seq : U64, done : Bool, label : Str }

worker_message : U64 -> List(MessageRow)
worker_message = |size| {
	item = { seq: 1, done: True, label: "sample record for the worker message benchmark" }
	row_size = encode_message([item]).len() - encode_message([]).len()
	List.repeat(item, size // row_size)
}

encode_message : List(MessageRow) -> List(U8)
encode_message = |items| (FileWire.encode_with_handles("bench/message", items, AsGiven) ?? crash "A small record must encode").bytes

decode_message : List(U8) -> Try(List(MessageRow), Wire.Error)
decode_message = |bytes| FileWire.decode_with_held(bytes, [])

files : U64 -> List(FileInternal.File)
files = |count| (0.U64).until(count).map(|index| FileInternal.blob_snapshot(EngineHost.handle_from_box(Box.box(0x1010001 + index)), { name: "a.txt", mime: "text/plain", size: 9 })).collect()

rows : U64, U64 -> List({ key : Str, index : U64 })
rows = |count, unique| (0.U64).until(count).map(|index| { key: (index % unique).to_str(), index }).collect()

## The benchmark inputs reach the intended decoder paths and size range.
expect field_counts.all(
	|count| {
		facts = boot_facts(count)
		Boot.read_environment(Boot.write_environment(facts), []) == Ok(facts)
			and ServiceWire.response_head(response_head(count)).map_ok(|head| head.headers.len()) == Ok(count)
	},
)
expect environment_sizes.all(
	|size| {
		facts = boot_environment(size)
		bytes = Boot.write_environment(facts)
		bytes.len() >= size * 32 and Boot.read_environment(bytes, []) == Ok(facts)
	},
)
expect {
	small = worker_message(1024)
	big = worker_message(1048576)
	small_bytes = encode_message(small)
	big_bytes = encode_message(big)
	small_bytes.len() >= 950 and small_bytes.len() <= 1100
		and big_bytes.len() >= 1048400 and big_bytes.len() <= 1048700
		and decode_message(small_bytes) == Ok(small)
		and decode_message(big_bytes) == Ok(big)
}
expect {
	duplicates = rows(64, 32)
	unique = rows(64, 64)
	Signals.Rows.distinct(duplicates, |item| item.key).to_list() == duplicates.take_first(32)
		and Signals.Rows.from_list(unique, |item| item.key).map_ok(|keyed| keyed.to_list()) == Ok(unique)
		and Signals.Rows.from_list(duplicates, |item| item.key) == Err(DuplicateKey("0"))
}
