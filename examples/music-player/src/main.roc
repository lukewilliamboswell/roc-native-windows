app [grants, main] { logic: "../logic/main.roc", pf: platform "../../../platform/main.roc" }

import logic.Player
import Peaks
import pf.Audio
import pf.Charts
import pf.Dashboard
import pf.Engine exposing [Elem, Signal]
import pf.Files
import pf.Grants
import pf.Ui
import pf.Worker

main : Engine.Program(_)
main = Engine.program_store({}, |_| store, |_| view()).with_workers([synth.registration()])

grants = Grants.use([Grants.audio, Grants.direct3d, Grants.files, Grants.taskbar, Grants.workers])

Song : { title : Str, source : Audio.Source }

Queue : { items : List(Song), index : U64, revision : U64 }

Session : [Loading, Ready(Audio.Track)]

Transport : [Play, Pause, Stop]

Folder : [NoFolder, Read(Files.Folder, [Replace, Append])]

ToneInput : { tone : Player.Tone, device : Audio.Output }

synth : Worker.Task(ToneInput, {}, Str)
synth = Worker.task({
	name: "roc-native-windows.example/music-player/tone",
	run!: |{ tone, device }| {
		stream = Audio.open_pcm!({ channels: Mono, device }) ? |err| Str.inspect(err)
		var $phase = 0.U64
		while Bool.True {
			next = Player.block(tone, $phase)
			_ = stream.write_samples!(next.samples) ? |err| Str.inspect(err)
			$phase = next.phase
		}
	},
})

bundled : List(Song)
bundled = [
	{ title: "Polymorphic Defunctionalization", source: AssetSource("polymorphic") },
	{ title: "Tidal", source: AssetSource("tidal") },
	{ title: "Glass", source: AssetSource("glass") },
	{ title: "Afterglow", source: AssetSource("afterglow") },
]

initial : Queue
initial = { items: bundled, index: 0, revision: 0 }

stopped : Audio.PlaybackState
stopped = { status: Stopped, position_ms: 0, duration_ms: 0 }

initial_tone : Player.Tone
initial_tone = { wave: Sine, frequency: 440 }

store = Engine.store(
	MusicPlayer,
	{
		queue: Engine.cell(initial),
		session: Engine.cell(Loading),
		transport: Engine.cell(Stop),
		state: Engine.cell(stopped),
		bands: Engine.cell(Player.bands([], 48000)),
		visual: Engine.cell(Bool.True),
		reduced: Engine.cell(Bool.False),
		seek: Engine.cell({ position_ms: 0.U64, serial: 0.U64 }),
		volume: Engine.cell(70.I32),
		muted: Engine.cell(Bool.False),
		output: Engine.cell(DefaultDevice),
		devices: Engine.cell([]),
		refresh: Engine.cell(0.U64),
		tab: Engine.cell("player"),
		tone: Engine.cell(initial_tone),
		synth: Engine.cell(Silent),
		pick: Engine.cell(0.U64),
		folder: Engine.cell(NoFolder),
		problem: Engine.cell(""),
	}.Engine.Cells,
)

cells = store.cells()

current : Queue -> Song
current = |queue| queue.items.get(queue.index) ?? crash "queue must have a selected track"

choose : Queue, Transport -> List(Engine.Write(_))
choose = |queue, action| [
	cells.session.set(Loading),
	cells.queue.set({ ..queue, revision: queue.revision + 1 }),
	cells.state.set(stopped),
	cells.bands.set(Player.bands([], 48000)),
	cells.transport.set(action),
	cells.seek.set({ position_ms: 0, serial: 0 }),
	cells.problem.set(""),
]

skip : Queue, Player.Step -> List(Engine.Write(_))
skip = |queue, action| match Player.step({ index: queue.index, count: queue.items.len() }, action) {
	Select(index) => choose({ ..queue, index }, Play)
	Finish => [cells.transport.set(Pause)]
}

choose_output : Ui.Selection -> List(Engine.Write(_))
choose_output = |selection| match selection {
	Selected("default") => [cells.output.set(DefaultDevice)]
	Selected(id) => [cells.output.set(DeviceId(id))]
	NoSelection => []
}

read_folder : Files.FolderListing, Folder -> List(Engine.Write(_))
read_folder = |listing, request| {
	items = listing.files.keep_if(|file| Player.supported(file.name())).map(|file| { title: file.name(), source: FileSource(file) })
	if items.is_empty() {
		return [cells.folder.set(NoFolder), cells.problem.set("No playable tracks in the first 256 files.")]
	}
	writes = match request {
		Read(_, Append) => [cells.queue.update(|q| { ..q, items: q.items.concat(items) }), cells.problem.set("")]
		Read(_, Replace) => choose({ items, index: 0, revision: 0 }, Stop)
		NoFolder => []
	}
	writes.concat([cells.folder.set(NoFolder)]).concat(
		match listing.completeness {
			Complete => []
			Partial(_) => [cells.problem.set("Only the first 256 readable files are scanned. Some files may be missing.")]
		},
	)
}

playback : Queue, Audio.PlaybackState -> List(Engine.Write(_))
playback = |queue, state| match state.status {
	Ended => if queue.index + 1 < queue.items.len() {
		skip(queue, Ended)
	} else {
		[cells.state.set(state), cells.transport.set(Pause)]
	}
	DecodeFailed => [cells.state.set(state), cells.problem.set("Windows could not decode the rest of this track."), cells.transport.set(Pause)]
	_ => [cells.state.set(state)]
}

visualizing : () -> Signal(Engine.StoreRoot(_), Bool)
visualizing = || { visual: cells.visual.signal(), reduced: cells.reduced.signal(), tab: cells.tab.signal() }.Engine.Signal.map(|v| v.visual and !v.reduced and v.tab == "player")

effects : () -> List(Elem(Engine.StoreRoot(_)))
effects = || {
	session = cells.session.signal()
	mix = { session, output: cells.output.signal(), volume: cells.volume.signal(), muted: cells.muted.signal() }.Signal.map(|value| value)
	tone = { mode: cells.synth.signal(), tone: cells.tone.signal(), device: cells.output.signal() }.Signal.map(|value| value)
	[
		Engine.watch_latest(
			cells.refresh.signal(),
			|_| [Audio.list_devices({})],
			Engine.react(
				|_, result| match result {
					Ok(devices) => [cells.devices.set(devices)]
					Err(err) => [cells.problem.set("Output devices unavailable. ${Str.inspect(err)}")]
				},
			),
		),
		Engine.watch_changes(
			cells.pick.signal(),
			|_| [Files.pick_folder({})],
			Engine.react(
				|_, result| match result {
					Ok(PickedFolder(folder)) => [cells.folder.set(Read(folder, Replace))]
					Ok(Canceled) => []
					Err(err) => [cells.problem.set("Cannot open folder. ${Str.inspect(err)}")]
				},
			),
		),
		Engine.watch_latest(
			cells.folder.signal(),
			|folder| match folder {
				Read(directory, _) => [directory.files({ limit: 256 })]
				NoFolder => []
			},
			Engine.react(
				|request, result| match result {
					Ok(listing) => read_folder(listing, request)
					Err(err) => [cells.folder.set(NoFolder), cells.problem.set("Cannot list folder. ${Str.inspect(err)}")]
				},
			),
		),
		Engine.watch_latest(
			cells.queue.signal().map(|q| { song: current(q), revision: q.revision }),
			|selection| [Audio.open(selection.song.source)],
			Engine.react(
				|selection, result| match result {
					Ok(track) => [cells.session.set(Ready(track))]
					Err(err) => [cells.problem.set("Cannot play ${selection.song.title}. ${Str.inspect(err)}")]
				},
			),
		),
		Engine.watch(
			mix,
			|m| match m.session {
				Loading => []
				Ready(track) => [
					Engine.command(Audio.set_device(track, m.output)),
					Engine.command(Audio.set_volume(track, m.volume.to_f32() / 100)),
					Engine.command(
						Audio.set_mute(
							track,
							if m.muted {
								Muted
							} else {
								Unmuted
							},
						),
					),
				]
			},
			Engine.ignore({}),
		),
		Engine.watch(
			session.map2(cells.transport.signal(), |s, action| (s, action)),
			|(s, action)| match s {
				Loading => []
				Ready(track) => [
					Engine.command(
						match action {
							Play => Audio.play(track)
							Pause => Audio.pause(track)
							Stop => Audio.stop(track)
						},
					),
				]
			},
			Engine.ignore({}),
		),
		Engine.watch_changes(
			session.map2(cells.seek.signal(), |s, request| (s, request)),
			|(s, request)| match s {
				Ready(track) if request.serial > 0 => [Engine.command(Audio.seek(track, { position_ms: request.position_ms }))]
				_ => []
			},
			Engine.ignore({}),
		),
		Engine.when(
			visualizing(),
			|| Engine.watch_latest(
				session,
				|s| match s {
					Ready(track) => [Audio.watch_waveform(track)]
					Loading => []
				},
				Engine.react_by(
					cells.queue.signal(),
					|queue, _, result| match result {
						Ok(sample) => {
							writes = playback(queue, sample.playback)
							if sample.playback.status == Playing {
								writes.append(cells.bands.set(Player.bands(sample.samples, sample.sample_rate)))
							} else {
								writes
							}
						}
						Err(_) => [cells.problem.set("Playback updates unavailable.")]
					},
				),
			),
			|| Engine.watch_latest(
				session,
				|s| match s {
					Ready(track) => [Audio.watch_playback(track)]
					Loading => []
				},
				Engine.react_by(
					cells.queue.signal(),
					|queue, _, result| match result {
						Ok(state) => playback(queue, state)
						Err(_) => [cells.problem.set("Playback updates unavailable.")]
					},
				),
			),
		),
		Engine.watch_latest(
			tone,
			|request| match request.mode {
				Silent => []
				Sound => [synth.ask({ tone: request.tone, device: request.device })]
			},
			Engine.react(
				|_, result| match result {
					Ok(_) => [cells.synth.set(Silent)]
					Err(err) => [cells.synth.set(Silent), cells.problem.set("Tone interrupted. ${Str.inspect(err)}")]
				},
			),
		),
	]
}

choice : Str, Str -> Ui.Choice
choice = |key, label| Ui.Choice.{ key, label }

wave_name : Player.Wave -> Str
wave_name = |wave| match wave {
	Sine => "Sine"
	Triangle => "Triangle"
	Square => "Square"
}

tone_panel : () -> Elem(Engine.StoreRoot(_))
tone_panel = || {
	tone = cells.tone.signal()
	running = cells.synth.signal().map(|mode| mode == Sound)
	Ui.panel(
		{ surface: Elevated, border: Subtle, padding: 24, radius: 8, width: Fill },
		Ui.vstack(
			{ spacing: 16, align: Stretch },
			[
				Ui.hstack(
					{ align: Center, spacing: 12 },
					[
						Ui.text_with(tone.map(|input| "${input.frequency.to_str()} Hz"), { style: Title }),
						Ui.badge("48 kHz mono", { tone: Engine.const(Secondary) }),
						Ui.flex(1, Ui.empty()),
						Ui.badge(
							running.map(
								|on| if on {
									"Synth playing"
								} else {
									"Silent"
								},
							),
							{ tone: Engine.const(Accent) },
						),
					],
				),
				Charts.sparkline({
					values: tone.map(|input| Player.block(input, 0).samples.take_first(240).map(|x| x.to_f64())),
					width: Fixed(856),
					height: 108,
					area_fill: Bool.False,
					show_last_dot: Bool.False,
				}),
				Ui.slider(
					tone.map(|input| input.frequency),
					{
						label: "Frequency",
						range: { min: 110, max: 1760 },
						on_change: Engine.handle(|frequency| [cells.tone.update(|before| { ..before, frequency })]),
					},
				),
				Ui.combo_box(
					{
						label: "Waveform",
						selected: tone.map(|input| Selected(wave_name(input.wave))),
						on_select: Engine.handle(
							|selection| {
								wave = match selection {
									Selected("Triangle") => Triangle
									Selected("Square") => Square
									_ => Sine
								}
								[cells.tone.update(|before| { ..before, wave })]
							},
						),
					},
					Ui.options([Sine, Triangle, Square].map(|wave| choice(wave_name(wave), wave_name(wave)))),
				),
				Ui.hstack(
					{ spacing: 8, align: Center },
					[
						Ui.button("Start", { emphasis: Accent, enabled: running.map(|on| !on), on_press: Engine.handle(|_| [cells.synth.set(Sound), cells.problem.set("")]) }),
						Ui.button("Stop", { enabled: running, on_press: Engine.handle(|_| [cells.synth.set(Silent)]) }),
						Ui.button("Reset to 440 Hz", { on_press: Engine.handle(|_| [cells.tone.set(initial_tone)]) }),
						Ui.text_with("The tone uses its own low output level.", { tone: SecondaryText }),
					],
				),
			],
		),
	)
}

queue_panel : () -> Elem(Engine.StoreRoot(_))
queue_panel = || {
	queue = cells.queue.signal()
	Ui.vstack(
		{ spacing: 12, align: Stretch },
		[
			Ui.hstack(
				{ spacing: 8, align: Center },
				[
					Ui.folder_button(
						"Add folder...",
						{
							on_folder: Engine.handle(
								|result| match result {
									FolderChosen(folder) => [cells.folder.set(Read(folder, Append))]
									FolderRefused(_) => [cells.problem.set("Cannot add this folder.")]
								},
							),
						},
					),
					Ui.flex(1, Ui.empty()),
					Ui.text_with(queue.map(|q| "Queue  ·  ${q.items.len().to_str()}"), { style: Subtitle }),
				],
			),
			Ui.list_box(
				{
					label: "Tracks",
					visible_rows: 9,
					selected: queue.map(|q| Selected(q.index.to_str())),
					on_select: Engine.handle_by(
						queue,
						|q, selection| match selection {
							Selected(id) => match U64.from_str(id) {
								Ok(index) if index < q.items.len() => choose({ ..q, index }, Play)
								_ => []
							}
							NoSelection => []
						},
					),
				},
				Ui.options_s(queue.map(|q| q.items.map_with_index(|song, index| choice(index.to_str(), "${(index + 1).to_str()}   ${song.title}")))),
			),
			Ui.hstack(
				{ spacing: 8 },
				[
					Ui.button(
						"Remove",
						{
							enabled: queue.map(|q| q.items.len() > 1),
							on_press: Engine.handle_by(
								queue,
								|q, _| {
									items = q.items.take_first(q.index).concat(q.items.drop_first(q.index + 1))
									choose({ ..q, items, index: q.index.min(items.len() - 1) }, Stop)
								},
							),
						},
					),
					Ui.button("Demo tracks", { on_press: Engine.handle_by(queue, |q, _| choose({ ..initial, revision: q.revision }, Stop)) }),
				],
			),
		],
	)
}

player_panel : () -> Elem(Engine.StoreRoot(_))
player_panel = || {
	queue = cells.queue.signal()
	state = cells.state.signal()
	ready = cells.session.signal().map(|session| session != Loading)
	playing = cells.transport.signal().map(|action| action == Play)
	muted = cells.muted.signal()
	info = Ui.vstack(
		{ align: Stretch, spacing: 14 },
		[
			Ui.hstack(
				{ spacing: 8, align: Center },
				[
					Ui.text_with("NOW PLAYING", { tone: SecondaryText, style: Caption }),
					Ui.button(
						visualizing().map(|on| if (on) "Waveform" else "Visualize"),
						{ enabled: cells.reduced.signal().map(|reduced| !reduced), on_press: Engine.handle(|_| [cells.visual.update(|on| !on)]) },
					),
					Ui.flex(1, Ui.empty()),
					Ui.badge(state.map(|s| Str.inspect(s.status)), { tone: Engine.const(Accent) }),
				],
			),
			Ui.text_with(queue.map(|q| current(q).title), { style: Title }),
			Engine.when(
				visualizing(),
				|| Ui.shader_view({
					description: Described({ label: "Music visualization responding to bass, midrange and treble" }),
					shader: Ui.asset("aurora"),
					width: Fill,
					height: 174,
					clock: Animated({ playback: state.map(|s| if (s.status == Playing) Running else Paused), max_fps: Cap(60) }),
					parameters: cells.bands.signal().map(
						|v| [
							{ name: "bass", value: v.bass },
							{ name: "middle", value: v.middle },
							{ name: "treble", value: v.treble },
						],
					),
				}),
				|| Engine.when(
					queue.map(
						|q| match current(q).source {
							AssetSource(_) => Bool.True
							FileSource(_) => Bool.False
						},
					),
					|| Charts.sparkline({
						values: queue.map(
							|q| match current(q).source {
								AssetSource("tidal") => Peaks.tidal
								AssetSource("glass") => Peaks.glass
								AssetSource("polymorphic") => Peaks.polymorphic
								_ => Peaks.afterglow
							},
						),
						width: Fixed(606),
						height: 174,
						show_last_dot: Bool.False,
					}),
					|| Ui.text_with("Local library", { tone: SecondaryText }),
				),
			),
			Ui.slider(
				state.map(
					|s| if s.duration_ms == 0 {
						0
					} else {
						(s.position_ms * 1000 // s.duration_ms).to_i32_wrap()
					},
				),
				{
					label: "Seek",
					range: { min: 0, max: 1000 },
					enabled: ready,
					on_change: Engine.handle_by(
						state,
						|s, value| [
							cells.transport.update(
								|before| if before == Stop {
									Pause
								} else {
									before
								},
							),
							cells.seek.update(|prev| { position_ms: Player.seek(s.duration_ms, value), serial: prev.serial + 1 }),
						],
					),
				},
			),
			Ui.hstack(
				{ align: Center },
				[
					Ui.text_with(state.map(|s| Player.clock(s.position_ms)), { style: BodyStrong }),
					Ui.flex(1, Ui.empty()),
					Ui.text_with(state.map(|s| Player.clock(s.duration_ms)), { tone: SecondaryText }),
				],
			),
			Ui.hstack(
				{ spacing: 8, align: Center },
				[
					Ui.button("Previous", { on_press: Engine.handle_by(queue, |q, _| skip(q, Previous)) }),
					Ui.button(
						playing.map(
							|on| if on {
								"Pause"
							} else {
								"Play"
							},
						),
						{
							emphasis: Accent,
							enabled: ready,
							on_press: Engine.handle_by(
								playing,
								|on, _| [
									cells.transport.set(
										if on {
											Pause
										} else {
											Play
										},
									),
								],
							),
						},
					),
					Ui.button("Stop", { enabled: ready, on_press: Engine.handle(|_| [cells.transport.set(Stop)]) }),
					Ui.button("Next", { on_press: Engine.handle_by(queue, |q, _| skip(q, Next)) }),
				],
			),
			Ui.hstack(
				{ spacing: 14, align: Center },
				[
					Ui.flex(1, Ui.slider(cells.volume.signal(), { label: "Volume", on_change: Engine.handle(|volume| [cells.volume.set(volume)]) })),
					Ui.button(
						muted.map(
							|on| if on {
								"Unmute"
							} else {
								"Mute"
							},
						),
						{ on_press: Engine.handle(|_| [cells.muted.update(|on| !on)]) },
					),
				],
			),
		],
	)
	Ui.hstack(
		{ spacing: 16, align: Stretch },
		[
			Ui.flex(2, Ui.panel({ surface: Elevated, border: Subtle, padding: 20, radius: 8, width: Fill }, info)),
			Ui.flex(1, queue_panel()),
		],
	)
}

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	tab = cells.tab.signal()
	state = cells.state.signal()
	body = Ui.vstack(
		{ spacing: 14, padding: 20, align: Stretch },
		effects().concat([
			Ui.hstack(
				{ spacing: 12, align: Center },
				[
					Ui.text_with("Music Player", { style: Title }),
					Ui.flex(1, Ui.empty()),
					Ui.button("Open Music Folder...", { on_press: Engine.handle(|_| [cells.pick.update(|n| n + 1), cells.tab.set("player"), cells.synth.set(Silent)]) }),
				],
			),
			Engine.when(
				cells.problem.signal().map(|message| !message.is_empty()),
				|| Ui.info_bar({
					severity: Engine.const(Warning),
					title: "Music Player",
					message: cells.problem.signal(),
					dismiss: Dismissible(Engine.handle(|_| [cells.problem.set("")])),
				}),
				|| Ui.empty(),
			),
			Ui.tabs(
				{
					label: "Music",
					label_visibility: AccessibleOnly,
					selected: tab,
					on_select: Engine.handle(|key| [cells.tab.set(key), cells.synth.set(Silent), cells.transport.set(Pause)]),
				},
				[Ui.tab("player", "Now playing"), Ui.tab("tone", "Tone Synth")],
				Engine.switch(
					tab,
					["player", "tone"],
					|key| if key == "tone" {
						tone_panel()
					} else {
						player_panel()
					},
				),
			),
			Ui.hstack(
				{ spacing: 12, align: Center },
				[
					Ui.text_with("Output", { style: BodyStrong }),
					Ui.flex(
						1,
						Ui.combo_box(
							{
								label: "Output device",
								label_visibility: AccessibleOnly,
								selected: cells.output.signal().map(
									|output| Selected(
										match output {
											DefaultDevice => "default"
											DeviceId(id) => id
										},
									),
								),
								on_select: Engine.handle(choose_output),
							},
							Ui.options_s(cells.devices.signal().map(|devices| [choice("default", "Windows default")].concat(devices.map(|d| choice(d.id, d.name))))),
						),
					),
					Ui.button("Refresh devices", { on_press: Engine.handle(|_| [cells.refresh.update(|n| n + 1)]) }),
				],
			),
		]),
	)
	Ui.window(
		{
			startup: { position: Centered, size: Size({ width: 1024, height: 816 }) },
			on_system_facts: Handle(Engine.handle(|facts| [cells.reduced.set(facts.reduced_motion)])),
			taskbar_progress: state.map(
				|s| if s.status == Playing and s.duration_ms > 0 {
					Determinate({ completed: s.position_ms, total: s.duration_ms })
				} else {
					Idle
				},
			),
			status_bar: StatusBar(
				Dashboard.status_bar({
					text: state.map(
						|s| if s.status == DeviceLost {
							"Output disconnected. Select another device or reconnect it."
						} else {
							"Shared audio output"
						},
					),
					trailing: [{ text: "Stereo / mono", width: 112 }],
				}),
			),
		},
		Ui.scroll_view({}, body),
	)
}
