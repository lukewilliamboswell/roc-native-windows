app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.Monitor
import star.Fuzz

test : List(U64) -> Fuzz.Outcome
test = |samples| {
	history = samples.fold([], Monitor.append_sample)
	if history != samples.drop_first(samples.len() - samples.len().min(60)) {
		crash "the chart dropped or reordered a reading"
	}
	match samples {
		[a, b, ..] => {
			row = |size| { process_id: 1.U32, cpu_percent: 1.0.F32, working_set_bytes: size, private_bytes: 0.U64, thread_count: 2.U32, handle_count: 8.U32 }
			terms = [{ column: "working", direction: Desc }]
			left = Monitor.sort_key(row(a), terms)
			right = Monitor.sort_key(row(b), terms)
			if left.order_relative_to(right) != b.order_relative_to(a) {
				crash "working set ordering disagrees with descending byte counts"
			}
		}
		_ => {}
	}
	Fuzz.keep
}

target = Fuzz.target_with({
	name: "monitor-history-and-sort",
	generator: Fuzz.list(Fuzz.u64, 128),
	test,
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "rollover", revision: "1", make: || [U64.highest, 0].concat(List.repeat(1, 59)) }),
		Fuzz.example({ name: "empty", revision: "1", make: || [] }),
	],
})
