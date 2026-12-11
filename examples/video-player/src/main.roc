app [grants, main] { logic: "../logic/main.roc", pf: platform "../../../platform/main.roc" }

import logic.Transport
import pf.Engine exposing [Elem, Signal]
import pf.Files
import pf.Grants
import pf.Ui
import pf.Video

grants = Grants.use([Grants.video, Grants.files])

main : Engine.Program(_)
main = Engine.program_store({}, |_| store, |_| view())

Clip : { source : Video.Source, title : Str }

demo : Clip
demo = { source: AssetSource("demo"), title: "Sync test · 30 fps" }

initial : Video.Status
initial = { state: Idle, position_ms: 0, duration_ms: 0, natural_width: 0, natural_height: 0 }

Action : [Jump(U64), Frame([Forward, Backward])]

Request : { number : U64, action : Action }

start : Request
start = { number: 0, action: Jump(0) }

play : Video.Playback
play = Playing

fit : Video.Fit
fit = Contain

store = Engine.store(
	Player,
	{
		clip: Engine.cell(demo),
		status: Engine.cell(initial),
		playback: Engine.cell(play),
		request: Engine.cell(start),
		rate: Engine.cell(1.0.F32),
		muted: Engine.cell(Bool.False),
		volume: Engine.cell(40.I32),
		fit: Engine.cell(fit),
		details: Engine.cell(Bool.False),
		full: Engine.cell(Bool.False),
		pick: Engine.cell(0.U64),
		problem: Engine.cell(""),
	}.Engine.Cells,
)

cells = store.cells()

request : Action -> Engine.Write(_)
request = |action| cells.request.update(|old| { number: old.number + 1, action })

seek : Request -> Video.SeekRequest
seek = |{ number, action }| match action {
	Jump(position_ms) => if (number == 0) NoSeek else SeekMs({ sequence: number, position_ms })
	Frame(direction) => Step({ sequence: number, direction })
}

open : Clip -> List(Engine.Write(_))
open = |clip| [
	cells.clip.set(clip),
	cells.playback.set(Playing),
	request(Jump(0)),
	cells.problem.set(""),
]

pick : () -> Elem(Engine.StoreRoot(_))
pick = || Engine.watch_changes(
	cells.pick.signal(),
	|_| [Files.pick_files({ filters: [{ label: "Videos", extensions: ["mp4", "m4v", "mov", "mkv", "webm", "wmv"] }] })],
	Engine.react(
		|_, result| match result {
			Ok(PickedFiles({ files, .. })) => match files.first() {
				Ok(file) => open({ source: FileSource(file), title: file.name() })
				Err(_) => [cells.problem.set("The picker returned no file.")]
			}
			Ok(Canceled) => []
			Err(error) => [cells.problem.set("The picker failed. ${Str.inspect(error)}")]
		},
	),
)

problem : Video.Error -> Str
problem = |error| match error {
	NotGranted => "The app needs permission to play this source."
	Unreadable => "Windows could not read the file. Open it again."
	UnsupportedFormat => "No installed decoder can play this format. Try an H.264 MP4."
	Protected => "This player cannot open protected media."
	DecodeFailed => "Windows could not decode the video. Check the file or try another clip."
	Unavailable => "Windows Media Foundation or DirectComposition is unavailable."
}

status_changed : Video.Status -> List(Engine.Write(_))
status_changed = |status| {
	update = cells.status.set(status)
	match status.state {
		Ended => [update, cells.playback.set(Paused)]
		Failed(error) => [update, cells.playback.set(Paused), cells.problem.set(problem(error))]
		_ => [update]
	}
}

size_label : Video.Status -> Str
size_label = |s| "${s.natural_width.to_str()} × ${s.natural_height.to_str()}"

duration_label : Video.Status -> Str
duration_label = |s| Transport.clock(s.duration_ms, s.duration_ms)

time_label : Video.Status -> Str
time_label = |s| "${Transport.clock(s.position_ms, s.duration_ms)} / ${duration_label(s)}"

speed : F32 -> Str
speed = |rate| if (rate == 0.5) "0.5×" else if (rate == 1.5) "1.5×" else if (rate == 2.0) "2×" else "1×"

fit_name : Video.Fit -> Str
fit_name = |mode| match mode {
	Contain => "Contain"
	Cover => "Cover"
	Fill => "Fill"
}

details : () -> Elem(Engine.StoreRoot(_))
details = || {
	status = cells.status.signal()
	close = || [cells.details.set(Bool.False)]
	Ui.dialog(
		{
			title: Engine.const("Clip details"),
			subtitle: cells.clip.signal().map(|clip| clip.title),
			open: cells.details.signal(),
			dismiss_on_outside: Bool.True,
			on_close_request: Engine.handle(|_| close()),
			footer: Footer(Ui.button("Done", { emphasis: Accent, on_press: Engine.handle(|_| close()) })),
		},
		Ui.vstack(
			{ spacing: 12 },
			[
				Ui.text_with("Native resolution", { style: Caption, tone: SecondaryText }),
				Ui.text_with(status.map(size_label), { style: Subtitle }),
				Ui.text_with("Duration", { style: Caption, tone: SecondaryText }),
				Ui.text_with(status.map(duration_label), { style: Subtitle, numerals: Tabular }),
				Ui.text(
					cells.clip.signal().map(
						|clip| match clip.source {
							FileSource(file) => "${file.size().to_str()} bytes · local file"
							AssetSource(_) => "Bundled H.264 clip · one flash and tone each second"
							NoVideo => "No video selected"
						},
					),
				),
			],
		),
	)
}

toolbar : () -> Elem(Engine.StoreRoot(_))
toolbar = || Ui.hstack(
	{ align: Center, spacing: 10 },
	[
		Ui.text_with("Video Player", { style: Title }),
		Ui.spacer(),
		Ui.button("Demo", { on_press: Engine.handle(|_| open(demo)) }),
		Ui.button("Open Video…", { on_press: Engine.handle(|_| [cells.pick.update(|count| count + 1)]), emphasis: Accent }),
		Ui.button("Metadata", { on_press: Engine.handle(|_| [cells.details.set(Bool.True)]) }),
	],
)

controls : Signal(Engine.StoreRoot(_), Video.Status) -> Elem(Engine.StoreRoot(_))
controls = |status| {
	playback = cells.playback.signal()
	muted = cells.muted.signal()
	ready = status.map(|s| s.duration_ms > 0)
	speed_items = [0.5.F32, 1.0, 1.5, 2.0].map(
		|rate| Ui.MenuItem.MenuAction({
			key: speed(rate),
			label: Engine.const(speed(rate)),
			on_select: Engine.handle(|_| [cells.rate.set(rate)]),
		}),
	)
	Ui.vstack(
		{ spacing: 12 },
		[
			Ui.hstack(
				{ align: Center, spacing: 16 },
				[
					Ui.flex(
						1,
						Ui.slider(
							status.map(|s| Transport.progress({ position_ms: s.position_ms, duration_ms: s.duration_ms })),
							{
								label: "Position",
								range: { min: 0, max: 1000 },
								enabled: ready,
								on_change: Engine.handle_by(status, |s, tick| [request(Jump(Transport.seek(tick, s.duration_ms)))]),
							},
						),
					),
					Ui.text_with(status.map(time_label), { numerals: Tabular }),
				],
			),
			Ui.hstack(
				{ align: Center, spacing: 8 },
				[
					Ui.button(
						playback.map(|state| if (state == Playing) "Pause" else "Play"),
						{
							emphasis: Accent,
							enabled: ready,
							on_press: Engine.handle_by(
								{ playback, status }.Engine.Signal,
								|state, _| {
									if state.playback == Playing {
										return [cells.playback.set(Paused)]
									}
									resume = cells.playback.set(Playing)
									if (state.status.state == Ended) [resume, request(Jump(0))] else [resume]
								},
							),
						},
					),
					Ui.button("Previous", { tooltip: Engine.const("Previous frame"), enabled: ready, on_press: Engine.handle(|_| [cells.playback.set(Paused), request(Frame(Backward))]) }),
					Ui.button("Next", { tooltip: Engine.const("Next frame"), enabled: ready, on_press: Engine.handle(|_| [cells.playback.set(Paused), request(Frame(Forward))]) }),
					Ui.menu_button(cells.rate.signal().map(speed), { tooltip: Engine.const("Playback speed") }, speed_items),
					Ui.button(muted.map(|silent| if (silent) "Unmute" else "Mute"), { on_press: Engine.handle(|_| [cells.muted.update(|silent| !silent)]) }),
					Ui.flex(1, Ui.slider(cells.volume.signal(), { label: "Volume", on_change: Engine.handle(|level| [cells.volume.set(level)]) })),
					Ui.button(
						cells.full.signal().map(|full| if (full) "Exit fullscreen" else "Fullscreen"),
						{
							on_press: Engine.handle_by(status, |s, _| [request(Jump(s.position_ms)), cells.full.update(|full| !full)]),
						},
					),
				],
			),
		],
	)
}

view : () -> Elem(Engine.StoreRoot(_))
view = || Engine.switch(
	cells.full.signal(),
	[Bool.False, Bool.True],
	|full| {
		status = cells.status.signal()
		issue = cells.problem.signal()
		Ui.window(
			{
				title: cells.clip.signal().map(|clip| Title(clip.title)),
				startup: { state: if (full) Fullscreen else Normal, size: Size({ width: 1056, height: 760 }), position: Centered },
				min_size: Engine.const(Constrained({ width: Dip(800), height: Dip(560) })),
				appearance: Engine.const({ backdrop: Mica, scheme: Dark }),
			},
			Engine.element(
				"prim-box",
				[
					Engine.attr("layout-dir", "column"),
					Engine.attr("layout-align", "stretch"),
					Engine.attr("layout-w", "100%"),
					Engine.attr("layout-h", "100%"),
					Engine.attr("layout-pad", "18"),
					Engine.attr("layout-gap", "12"),
				],
				[
					pick(),
					if (full) Ui.empty() else toolbar(),
					Engine.switch(issue.map(Str.is_empty), [Bool.True, Bool.False], |empty| if (empty) Ui.empty() else Ui.info_bar({ severity: Engine.const(Critical), title: Engine.const("Video unavailable"), message: issue })),
					Ui.flex(
						1,
						Video.view({
							description: Described({ label: cells.clip.signal().map(|clip| clip.title), details: status.map(|s| Details(time_label(s))) }),
							source: cells.clip.signal().map(|clip| clip.source),
							playback: cells.playback.signal(),
							volume: cells.volume.signal().map(|v| v.to_f32() / 100.0),
							mute: cells.muted.signal().map(|silent| if (silent) Muted else Unmuted),
							playback_rate: cells.rate.signal(),
							seek_request: cells.request.signal().map(seek),
							fit: cells.fit.signal(),
							height: Fill,
							on_status: Handle(Engine.handle(status_changed)),
						}),
					),
					Ui.hstack(
						{ align: Center, spacing: 14 },
						[
							Ui.flex(1, Ui.text_with(cells.clip.signal().map(|clip| clip.title), { style: Subtitle, width: Fill, overflow: EllipsizeEnd })),
							Ui.badge(status.map(|s| Str.inspect(s.state)), {}),
							Engine.element(
								"prim-box",
								[Engine.attr("layout-w", "202")],
								[
									Ui.tabs(
										{
											label: "Fit",
											label_visibility: AccessibleOnly,
											style: Segmented,
											selected: cells.fit.signal().map(fit_name),
											on_select: Engine.handle(
												|key| [
													cells.fit.set(
														match key {
															"Cover" => Cover
															"Fill" => Fill
															_ => Contain
														},
													),
												],
											),
										},
										["Contain", "Cover", "Fill"].map(|label| Ui.tab_with(label, Engine.const(label), {})),
										Ui.empty(),
									),
								],
							),
						],
					),
					controls(status),
					details(),
				],
			),
		)
	},
)

## The player carries the seek sequence across repeated frame steps.
expect seek({ number: 9, action: Frame(Backward) }) == Step({ sequence: 9, direction: Backward })
