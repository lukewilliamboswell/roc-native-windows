app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.App
import pf.Look
import pf.Signals
import pf.SignalsUi as Ui
import pf.UiWords
import star.Bench
import star.Star

target = Star.suite([
	Bench.workload({
		name: "window-title-mount",
		cases: [64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536],
		setup: |size| Str.repeat("a", size),
		run: encode_message,
		measure: Bench.input(|message| { bytes: message.to_utf8().len() }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "dock-progress",
		cases: [1, 4, 16, 64, 256, 1024, 4096],
		setup: |size| Determinate({ completed: 18446744073709540000 + size, total: 18446744073709551615 }),
		run: UiWords.dock_progress_word,
		max_growth: Constant,
	}),
	Bench.workload({
		name: "dock-badge",
		cases: [1, 4, 16, 64, 256, 1024, 4096],
		setup: |size| Badge(Str.repeat("a", size)),
		run: UiWords.dock_badge_word,
		max_growth: Linear,
	}),
	Bench.workload({
		name: "window-scheme",
		cases: [64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536],
		setup: |size| Str.repeat("x", size),
		run: |word| (Look.encode_window_scheme(Dark), Look.decode_window_scheme(word)),
		measure: Bench.input(|word| { bytes: word.count_utf8_bytes() }),
		max_growth: Constant,
	}),
	Bench.workload({
		name: "window-background",
		cases: [64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536],
		setup: |size| Str.repeat("x", size),
		run: |word| (Look.encode_window_background(Material(Selection)), Look.decode_window_background(word)),
		measure: Bench.input(|word| { bytes: word.count_utf8_bytes() }),
		max_growth: Constant,
	}),
	Bench.workload({
		name: "window-title-bar",
		cases: [64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536],
		setup: |size| Str.repeat("x", size),
		run: |word| (Look.encode_window_title_bar(OverContent), Look.decode_window_title_bar(word)),
		measure: Bench.input(|word| { bytes: word.count_utf8_bytes() }),
		max_growth: Constant,
	}),
	Bench.workload({
		name: "window-frame",
		cases: [64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536],
		setup: |size| Str.repeat("a", size),
		run: |name| Look.encode_frame_name(Remember(name)),
		measure: Bench.input(|name| { bytes: name.count_utf8_bytes() }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "window-state",
		cases: [1, 4, 16, 64, 256, 1024, 4096],
		setup: |size| Str.repeat("s", size),
		run: Look.decode_window_state,
		measure: Bench.input(|word| { bytes: word.count_utf8_bytes() }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "window-title",
		cases: [32768, 65536, 131072, 262144, 524288, 1048576],
		setup: |size| Str.repeat("a", size),
		run: |text| Look.encode_window_title(Title(text)),
		measure: Bench.input(|text| { bytes: text.count_utf8_bytes() }),
		max_growth: Linear,
	}),
	Bench.workload({
		name: "window-bounds",
		cases: dimensions,
		setup: complementary_axes,
		run: |{ width, height }| Look.encode_window_bounds(Constrained({ width: Points(width), height: Points(height) })),
		measure: Bench.input(|{ width, .. }| { points: width.to_u64() }),
		max_growth: Constant,
	}),
	Bench.workload({
		name: "window-startup-position",
		cases: dimensions,
		setup: complementary_axes,
		run: |{ width, height }| Look.encode_window_startup_pos(At({ x: width.to_i32_wrap(), y: -height.to_i32_wrap() })),
		measure: Bench.input(|{ width, .. }| { points: width.to_u64() }),
		max_growth: Constant,
	}),
	Bench.workload({
		name: "window-startup-size",
		cases: dimensions,
		setup: complementary_axes,
		run: |axes| Look.encode_window_startup_size(Size(axes)),
		measure: Bench.input(|{ width, .. }| { points: width.to_u64() }),
		max_growth: Constant,
	}),
])

## Measure the actual mount batch, including the window title command.
encode_message : Str -> U64
encode_message = |message|
	App.mounts(
		Signals.program(
			|| Ui.window(
				{ title: Signals.const(Title(message)) },
				Ui.text(""),
			),
		),
	)

## Every additional byte in the title reaches the command stream.
expect encode_message(Str.repeat("x", 65536)) == encode_message(Str.repeat("x", 64)) + 65536 - 64

## Vary one dimension over nine decimal magnitudes.
dimensions : List(U64)
dimensions = [1, 10, 100, 1000, 10000, 100000, 1000000, 10000000, 100000000, 1000000000]

## Move digits from one axis to the other across the full set of sizes.
## Each pair carries eleven decimal digits, so the measurement varies
## coordinate magnitude with the same number of bytes written.
complementary_axes : U64 -> { width : U32, height : U32 }
complementary_axes = |n| { width: n.to_u32_wrap(), height: (1000000000 // n).to_u32_wrap() }
