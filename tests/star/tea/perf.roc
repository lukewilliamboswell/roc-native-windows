app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.Effect
import pf.Program
import pf.Signals
import pf.Tea
import pf.TeaRuntime
import pf.TeaUi
import star.Bench
import star.Star

target = Star.suite([
	Bench.workload({
		name: "tea-mount-linear",
		cases: [64, 128, 256, 512, 1024],
		setup: |size| row_keys(size),
		run: |keys| {
			prog = keyed_rows_program(keys)
			(Program.driver(prog).init)([], [])
		},
		max_growth: Linear,
	}),
	Bench.workload({
		name: "tea-diff-unchanged-linear",
		cases: [64, 128, 256, 512, 1024],
		setup: |size| {
			prog = keyed_rows_program(row_keys(size))
			d = Program.driver(prog)
			(s0, _b0, w0) = (d.init)([], [])
			{ state: s0, work: w0 }
		},
		run: |{ state, work }| {
			d = Program.driver(keyed_rows_program([]))
			(d.event)(state, [], work, 1, 1, [0, 0])
		},
		max_growth: Linear,
	}),
	Bench.workload({
		name: "tea-keyed-rotate-1-linear",
		cases: [64, 128, 256, 512, 1024],
		setup: |size| {
			prog = keyed_rows_program(row_keys(size))
			d = Program.driver(prog)
			(s0, _b0, w0) = (d.init)([], [])
			{ state: s0, work: w0 }
		},
		run: |{ state, work }| {
			d = Program.driver(keyed_rows_program([]))
			(d.event)(state, [], work, 1, 2, [0, 0])
		},
		max_growth: Linear,
	}),
	Bench.workload({
		name: "tea-keyed-reverse-linear",
		cases: [32, 64, 128, 256, 512],
		setup: |size| {
			prog = keyed_rows_program(row_keys(size))
			d = Program.driver(prog)
			(s0, _b0, w0) = (d.init)([], [])
			{ state: s0, work: w0 }
		},
		run: |{ state, work }| {
			d = Program.driver(keyed_rows_program([]))
			(d.event)(state, [], work, 1, 3, "0,0,800,600,normal,96".to_utf8())
		},
		max_growth: Linear,
	}),
	Bench.workload({
		name: "tea-lazy-skip-constant",
		cases: [64, 256, 1024, 4096],
		setup: |size| {
			prog = lazy_skip_program(size)
			d = Program.driver(prog)
			(s0, _b0, w0) = (d.init)([], [])
			{ size, state: s0, work: w0 }
		},
		run: |{ size, state, work }| step_lazy_turns(size, state, work, 512),
		max_growth: Constant,
	}),
	Bench.in_place({
		name: "tea-update-in-place-constant",
		cases: [1_000, 10_000, 40_000],
		setup: |size| {
			prog = update_in_place_program(size)
			d = Program.driver(prog)
			(s0, _b0, w0) = (d.init)([], [])
			{ state: s0, work: w0 }
		},
		update: |{ state, work }| step_update_in_place_turns(state, work, 64),
		max_growth: Constant,
	}),
	Bench.workload({
		name: "tea-batch-cmds-linear",
		cases: [64, 128, 256, 512, 1024],
		setup: |size| {
			prog = batch_cmds_program(size)
			d = Program.driver(prog)
			(s0, _b0, w0) = (d.init)([], [])
			{ size, state: s0, work: w0 }
		},
		run: |{ size, state, work }| {
			d = Program.driver(batch_cmds_program(size))
			(d.event)(state, [], work, 1, 1, [0, 0])
		},
		max_growth: Linear,
	}),
	Bench.workload({
		name: "tea-island-props-skip",
		cases: [64, 128, 256, 512, 1024],
		setup: |size| {
			prog = island_skip_program(row_keys(size))
			d = Program.driver(prog)
			(s0, _b0, w0) = (d.init)([], [])
			{ state: s0, work: w0 }
		},
		run: |{ state, work }| {
			d = Program.driver(island_skip_program([]))
			(d.event)(state, [], work, 2, 1, [0, 0])
		},
		max_growth: Linear,
	}),
])

row_keys : U64 -> List(Str)
row_keys = |size| (0.U64).until(size).map(|i| "r${i.to_str()}").collect()

rotate_by_1 : List(Str) -> List(Str)
rotate_by_1 = |keys|
	match keys.last() {
		Ok(last) => [last].concat(keys.take_first(keys.len() - 1))
		Err(_) => keys
	}

reverse_keys : List(Str) -> List(Str)
reverse_keys = |keys| {
	var $out = List.with_capacity(keys.len())
	var $i = keys.len()
	while $i > 0 {
		$i = $i - 1
		match keys.get($i) {
			Ok(k) => {
				$out = $out.append(k)
			}
			Err(_) => {}
		}
	}
	$out
}

# Root `ui-window` has 3 listeners (close=1, minimize=2, window-placement=3) mapped to
# unchanged, rotate-by-1, and reverse so each bench case fires one turn with minimal decoding.
keyed_rows_program : List(Str) -> Tea.Program(List(Str), [Same, Rotate1, Reverse])
keyed_rows_program = |initial|
	Tea.program({
		init: || (initial, Tea.none()),
		update: |keys, msg| match msg {
			Same => (keys, Tea.none())
			Rotate1 => (rotate_by_1(keys), Tea.none())
			Reverse => (reverse_keys(keys), Tea.none())
		},
		view: |keys|
			TeaUi.window(
				{
					close: Handle(Same),
					on_minimize: Handle(Rotate1),
					on_placement_change: Handle(|_| Reverse),
				},
				TeaUi.vstack(
					{},
					keys.map(|k| Tea.keyed(k, TeaUi.text(k))),
				),
			),
	})

lazy_skip_program : U64 -> Tea.Program(U64, [Bump])
lazy_skip_program = |size|
	Tea.program({
		init: || (0.U64, Tea.none()),
		update: |n, Bump| (n + 1, Tea.none()),
		view: |n|
			TeaUi.vstack(
				{},
				[
					TeaUi.button("bump", { on_press: Handled(|_| Bump) }),
					TeaUi.text(n.to_str()),
					Tea.lazy(
						"heavy",
						|| TeaUi.vstack(
							{},
							(0.U64).until(size).map(|i| TeaRuntime.text("item-${i.to_str()}")).collect(),
						),
					),
				],
			),
	})

step_lazy_turns = |size, state, work, turns| {
	d = Program.driver(lazy_skip_program(size))
	var $state = state
	var $work = work
	var $cmds = []
	var $i = 0.U64
	while $i < turns {
		(next_state, cmds, next_work) = (d.event)($state, [], $work, 2, 1, [0, 0])
		$state = next_state
		$cmds = cmds
		$work = next_work
		$i = $i + 1
	}
	($state, $cmds, $work)
}

UpdateInPlaceModel : {
	seq : U64,
	rows : List(U64),
}

update_in_place_program : U64 -> Tea.Program(UpdateInPlaceModel, [SetFirst])
update_in_place_program = |size|
	Tea.program({
		init: || ({ seq: 0.U64, rows: List.repeat(0.U64, size) }, Tea.none()),
		update: |model, SetFirst| {
			{ seq, rows } = model
			next_seq = seq + 1
			next_rows = rows.set(0, next_seq) ?? []
			({ seq: next_seq, rows: next_rows }, Tea.none())
		},
		view: |model|
			TeaUi.window(
				{ close: Handle(SetFirst) },
				TeaUi.text(model.seq.to_str()),
			),
	})

step_update_in_place_turns = |state, work, turns| {
	d = Program.driver(update_in_place_program(0))
	var $state = state
	var $work = work
	var $i = 0.U64
	while $i < turns {
		(next_state, _cmds, next_work) = (d.event)($state, [], $work, 1, 1, [0, 0])
		$state = next_state
		$work = next_work
		$i = $i + 1
	}
	{ state: $state, work: $work }
}

batch_cmds_program : U64 -> Tea.Program(U64, [Fire, Tick])
batch_cmds_program = |size|
	Tea.program({
		init: || (0.U64, Tea.none()),
		update: |n, msg| match msg {
			Fire => (
				n,
				Tea.batch(
					(0.U64).until(size).map(
						|i| if (i % 2 == 0) Tea.exec(Focus("input")) else Tea.send(Effect.again({}), |_| Tick),
					).collect(),
				),
			)
			Tick => (n + 1, Tea.none())
		},
		view: |n|
			TeaRuntime.elem({
				tag: "prim-box",
				key: NoKey,
				attrs: [{ name: "spec-kind", value: "button" }],
				props: [],
				listeners: [{ event: "click", kind: 0, policies: 0, handler: Tap(Fire) }],
				focus_name: Named("input"),
				children: [TeaUi.text("fire ${n.to_str()}")],
			}),
	})

# --- Signals-inside-TEA island for tea-island-props-skip ---

PerfIslandTag := [PerfIsland]

PerfIslandProps : { title : Str, version : U64 }

PerfIslandEmit : [Ping]

perf_island_store = Signals.store(
	PerfIslandTag.PerfIsland,
	{
		props: Signals.cell({ title: "init", version: 0.U64 }),
		emit: Signals.outbox_cell({}),
	}.Signals.Cells,
)

# TODO(open-top-level)
perf_island_cells : {
	props : Signals.Cell(_, PerfIslandProps),
	emit : Signals.OutboxCell(_, PerfIslandEmit),
}
perf_island_cells = perf_island_store.cells()

perf_island_mount : Tea.Island(PerfIslandProps, PerfIslandEmit)
perf_island_mount = Tea.island_store({
	start: || perf_island_store.sending([
		perf_island_cells.emit.sent_by(
			Signals.on_post(
				|ev| [Signals.command(Tea.emit_to_tea(ev))],
				Signals.ignore({}),
			),
		),
	]),
	view: || Signals.element(
		"prim-text",
		[],
		[Signals.text_s(perf_island_cells.props.signal().map(|p| p.title))],
	),
	on_props: Signals.handle(|p| [perf_island_cells.props.set(p)]),
})

island_skip_program : List(Str) -> Tea.Program({ count : U64, rows : List(Str) }, [Bump, FromIsland])
island_skip_program = |initial|
	Tea.program({
		init: || ({ count: 0.U64, rows: initial }, Tea.none()),
		update: |m, msg| match msg {
			Bump => ({ ..m, count: m.count + 1 }, Tea.none())
			FromIsland => (m, Tea.none())
		},
		view: |m|
			TeaUi.vstack(
				{},
				[
					TeaUi.button("bump", { on_press: Handled(|_| Bump) }),
					TeaUi.text(m.count.to_str()),
					Tea.island({
						key: "bench-island",
						props: { title: "stable", version: 1 },
						mount: perf_island_mount,
						on_emit: |_| FromIsland,
					}),
					TeaUi.vstack(
						{},
						m.rows.map(|k| Tea.keyed(k, TeaUi.text(k))),
					),
				],
			),
	})
