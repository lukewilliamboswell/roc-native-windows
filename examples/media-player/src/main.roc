app [grants, main] { logic: "../logic/main.roc", pf: platform "../../../platform/main.roc" }

import logic.Player
import logic.Transport
import Peaks
import pf.Audio
import pf.Charts
import pf.Effect
import pf.Files
import pf.Grants
import pf.Program
import pf.Signals as Engine exposing [Elem, Signal]
import pf.SignalsUi as Ui
import pf.Video
import pf.Worker

main : Program.Program(_)
main = Engine.program_store({}, |_| store, |_| view()).with_workers([synth.registration()])

grants = Grants.use([Grants.video, Grants.audio, Grants.direct3d, Grants.files, Grants.taskbar, Grants.workers])

Song : { title : Str, artist : Str, source : [Music(Audio.Source), Film(Video.Source)] }

is_video : Song -> Bool
is_video = |song| match song.source {
	Film(_) => Bool.True
	Music(_) => Bool.False
}

from_file : Files.File -> [Added(Song), Unsupported]
from_file = |file| {
	title = file.name()
	match Player.kind(title) {
		VideoClip => Added({ title, artist: "Local video", source: Film(FileSource(file)) })
		AudioTrack => Added({ title, artist: "Local audio", source: Music(FileSource(file)) })
		Unknown => Unsupported
	}
}

playable : List(Files.File) -> List(Song)
playable = |files| files.fold(
	[],
	|songs, file| match from_file(file) {
		Added(song) => songs.append(song)
		Unsupported => songs
	},
)

Queue : { items : List(Song), index : U64, revision : U64 }

Session : [Loading, Ready(Audio.Track)]

Intent : [Play, Pause, Stop]

Folder : [NoFolder, Read(Files.Folder, [Replace, Append])]

ToneInput : { tone : Player.Tone, device : Audio.Output }

synth : Worker.Task(ToneInput, {}, Str)
synth = Worker.task({
	name: "roc-native-windows.example/media-player/tone",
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

idle : Video.Status
idle = { state: Idle, position_ms: 0, duration_ms: 0, natural_width: 0, natural_height: 0 }

Action : [Jump(U64), Frame([Forward, Backward])]

Request : { number : U64, action : Action }

start : Request
start = { number: 0, action: Jump(0) }

fit : Video.Fit
fit = Contain

bundled : List(Song)
bundled = [
	{ title: "Polymorphic Defunctionalization", artist: "Luke Boswell", source: Music(AssetSource("polymorphic")) },
	{ title: "Tidal", artist: "Aurora Sessions", source: Music(AssetSource("tidal")) },
	{ title: "Glass", artist: "Aurora Sessions", source: Music(AssetSource("glass")) },
	{ title: "Afterglow", artist: "Aurora Sessions", source: Music(AssetSource("afterglow")) },
	{ title: "Signal", artist: "Aurora Films  ·  30 fps", source: Film(AssetSource("signal")) },
]

initial : Queue
initial = { items: bundled, index: 0, revision: 0 }

sync_clip : Song
sync_clip = { title: "A/V sync", artist: "Beep at zero  ·  60 fps", source: Film(AssetSource("sync-test")) }

is_sync_clip : Song -> Bool
is_sync_clip = |item| match item.source {
	Film(AssetSource("sync-test")) => Bool.True
	_ => Bool.False
}

## Keep the test out of normal listening until requested. Put it last
## so playback stops after the final marker, even after adding files.
with_sync_clip : Queue -> Queue
with_sync_clip = |queue| {
	items = queue.items.drop_if(is_sync_clip)
	{ ..queue, items: items.append(sync_clip), index: items.len() }
}

stopped : Audio.PlaybackState
stopped = { status: Stopped, position_ms: 0, duration_ms: 0 }

initial_tone : Player.Tone
initial_tone = { wave: Sine, frequency: 440 }

store = Engine.store(
	MediaPlayer,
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
		status: Engine.cell(idle),
		request: Engine.cell(start),
		rate: Engine.cell(1.0.F32),
		fit: Engine.cell(fit),
		full: Engine.cell(Bool.False),
		dialog: Engine.cell(Closed),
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

choose : Queue, Intent -> List(Engine.Write(_))
choose = |queue, action| [
	cells.session.set(Loading),
	cells.status.set(idle),
	cells.request.set(start),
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

request_video : Action -> Engine.Write(_)
request_video = |action| cells.request.update(|old| { number: old.number + 1, action })

## Restart the same Video.view at normal speed with the whole ruler visible.
## Leave mute and volume under the listener's control.
start_sync_test : Queue -> List(Engine.Write(_))
start_sync_test = |queue| {
	next = with_sync_clip(queue)
	play = if is_sync_clip(current(queue)) {
		[cells.queue.set(next), cells.transport.set(Play), request_video(Jump(0))]
	} else {
		choose(next, Play)
	}
	play.concat([cells.rate.set(1.0), cells.fit.set(Contain)])
}

seek : Request -> Video.SeekRequest
seek = |{ number, action }| match action {
	Jump(position_ms) => if (number == 0) NoSeek else SeekMs({ sequence: number, position_ms })
	Frame(direction) => Step({ sequence: number, direction })
}

problem : Video.Error -> Str
problem = |error| match error {
	NotGranted => "The app needs permission to play this source."
	Unreadable => "Windows could not read the file. Open it again."
	UnsupportedFormat => "No installed decoder can play this format. Try an H.264 MP4."
	Protected => "This player cannot open protected media."
	DecodeFailed => "Windows could not decode the video. Check the file or try another clip."
	Unavailable => "Windows Media Foundation or DirectComposition is unavailable."
}

status_changed : Queue, Video.Status -> List(Engine.Write(_))
status_changed = |queue, status| {
	if !is_video(current(queue)) {
		return []
	}
	update = cells.status.set(status)
	match status.state {
		Ended if queue.index + 1 < queue.items.len() => skip(queue, Ended)
		Ended => [update, cells.transport.set(Pause)]
		Failed(error) => [update, cells.transport.set(Pause), cells.problem.set(problem(error))]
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

read_folder : Files.FolderListing, Folder -> List(Engine.Write(_))
read_folder = |listing, request| {
	items = playable(listing.files)
	if items.is_empty() {
		return [cells.folder.set(NoFolder), cells.problem.set("No playable files in the first 256 files.")]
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

## Reduced motion stops both the shader clock and the waveform feed.
## Keep the selected artwork visible and the view switch available.
motion_enabled : () -> Signal(Engine.StoreRoot(_), Bool)
motion_enabled = || { visual: cells.visual.signal(), reduced: cells.reduced.signal(), video: cells.queue.signal().map(|q| is_video(current(q))) }.Engine.Signal.map(|v| v.visual and !v.reduced and !v.video)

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

		## Keep the decoded track when fullscreen remounts the window.
		Engine.when(
			session.map(|state| state == Loading),
			|| Engine.watch_latest(
				cells.queue.signal().map(|q| { song: current(q), revision: q.revision }),
				|selection| match selection.song.source {
					Music(source) => [Audio.open(source)]
					Film(_) => []
				},
				Engine.react(
					|selection, result| match result {
						Ok(track) => [cells.session.set(Ready(track))]
						Err(err) => [cells.transport.set(Pause), cells.problem.set("Cannot play ${selection.song.title}. ${Str.inspect(err)}")]
					},
				),
			),
			|| Ui.empty(),
		),
		Engine.watch(
			mix,
			|m| match m.session {
				Loading => []
				Ready(track) => [
					Effect.command(Audio.set_device(track, m.output)),
					Effect.command(Audio.set_volume(track, m.volume.to_f32() / 100)),
					Effect.command(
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
					Effect.command(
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
				Ready(track) if request.serial > 0 => [Effect.command(Audio.seek(track, { position_ms: request.position_ms }))]
				_ => []
			},
			Engine.ignore({}),
		),
		Engine.when(
			motion_enabled(),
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
choice = |key, label| { key, label }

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
					width: Fixed(320),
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
						Ui.button("Stop tone", { enabled: running, on_press: Engine.handle(|_| [cells.synth.set(Silent)]) }),
						Ui.button("Reset to 440 Hz", { on_press: Engine.handle(|_| [cells.tone.set(initial_tone)]) }),

					],
				),
			],
		),
	)
}

## A single clock keeps the scrubber and the taskbar on the selected stream.
Clock : { position_ms : U64, duration_ms : U64, video : Bool, ended : Bool }

clock : () -> Signal(Engine.StoreRoot(_), Clock)
clock = || {
	video: cells.queue.signal().map(|q| is_video(current(q))),
	track: cells.state.signal(),
	clip: cells.status.signal(),
}.Engine.Signal.map(
	|{ video, track, clip }| if video {
		{ video, position_ms: clip.position_ms, duration_ms: clip.duration_ms, ended: clip.state == Ended }
	} else {
		{ video, position_ms: track.position_ms, duration_ms: track.duration_ms, ended: track.status == Ended }
	},
)

scrub : Clock, I32 -> List(Engine.Write(_))
scrub = |now, tick| {
	position_ms = match Transport.scrub({ position_ms: now.position_ms, duration_ms: now.duration_ms }, tick) {
		Stay => return []
		Seek(ms) => ms
	}
	[
		cells.transport.update(|action| if (action == Stop) Pause else action),
		if now.video {
			request_video(Jump(position_ms))
		} else {
			cells.seek.update(|prev| { position_ms, serial: prev.serial + 1 })
		},
	]
}

toggle : { now : Clock, playing : Bool } -> List(Engine.Write(_))
toggle = |{ now, playing }| {
	if playing {
		return [cells.transport.set(Pause)]
	}
	if now.video and now.ended {
		return [cells.transport.set(Play), request_video(Jump(0))]
	}
	[cells.transport.set(Play)]
}

## Repeat the five-bar mark in the current queue row.
mark : Bool -> Elem(ctx)
mark = |small| Ui.hstack(
	{ spacing: if (small) 2 else 3, align: Center },
	[
		("10", "5", "#56E7F4FF"),
		("22", "11", "#5BCDFDFF"),
		("32", "16", "#7AA6FFFF"),
		("18", "9", "#9884FFFF"),
		("10", "5", "#B981FFFF"),
	].map(
		|(large, mini, tint)| Engine.element(
			"prim-box",
			[
				Engine.attr("layout-w", if (small) "2" else "4"),
				Engine.attr("layout-h", if (small) mini else large),
				Engine.attr("radius", "2"),
				Engine.attr("fill", tint),
			],
			[],
		),
	),
)

art : Song -> Str
art = |song| match song.source {
	Music(AssetSource("polymorphic")) => "radial(0.2,0.9,1,#28CDD8FF@0,#5467DCFF@0.5,#A445E8FF@1)"
	Music(AssetSource("tidal")) => "linear(75,#214D99FF@0,#31D2CFFF@0.5,#2943A3FF@1)"
	Music(AssetSource("glass")) => "linear(135,#7C3DE1FF@0,#E67FCBFF@0.5,#5732A5FF@0.52,#282C75FF@1)"
	Music(AssetSource("afterglow")) => "radial(0.55,0.75,0.9,#FFBF73FF@0,#EF597AFF@0.4,#662075FF@1)"
	Music(_) => "linear(105,#207199FF@0,#5043A0FF@1)"
	Film(AssetSource("sync-test")) => "linear(120,#137275FF@0,#236A7DFF@0.55,#BC8731FF@1)"
	Film(_) => "linear(120,#28535EFF@0,#256BA6FF@0.5,#222B65FF@1)"
}

tile : Signal(ctx, Song) -> Elem(ctx)
tile = |song| Engine.element(
	"prim-box",
	[
		Engine.attr("layout-w", "48"),
		Engine.attr("layout-h", "48"),
		Engine.attr("layout-align", "center"),
		Engine.attr("layout-justify", "center"),
		Engine.attr("radius", "8"),
		Engine.attr_s("fill", song.map(art)),
	],
	[Ui.icon({ glyph: song.map(|item| if (is_video(item)) Codepoint(0xE714) else Codepoint(0xE8D6)), size: 20 })],
)

queue_panel : () -> Elem(Engine.StoreRoot(_))
queue_panel = || {
	queue = cells.queue.signal()
	items = queue.map(
		|q| Engine.Rows.distinct(
			q.items.map_with_index(|song, index| { song, index, selected: index == q.index }),
			|item| item.index.to_str(),
		),
	)
	rows = Engine.each(
		items,
		|row| {
			item = row.item()
			song = item.map(|r| r.song)
			selected = item.map(|r| r.selected)
			name = song.map(|entry| "Play ${entry.title}")
			snapshot = { queue: queue.lift_row(), item, now: clock().lift_row() }.Signal
			select = |s, _| if s.item.selected and s.now.duration_ms > 0 {
				toggle({ now: s.now, playing: Bool.False })
			} else {
				choose({ ..s.queue, index: s.item.index }, Play)
			}
			Engine.element(
				"prim-box",
				[
					Engine.attr("layout-w", "100%"),
					Engine.attr("layout-dir", "row"),
					Engine.attr("layout-align", "center"),
					Engine.attr("layout-pad", "10"),
					Engine.attr("layout-gap", "12"),
					Engine.attr("radius", "10"),
					Engine.attr_s("fill", selected.map(|yes| if (yes) "#25374FFF" else "@subtle.transparent")),
					Engine.attr("hover-fill", "#30415CFF"),
					Engine.attr("pressed-fill", "#252F49FF"),
					Engine.attr("border-width", "1"),
					Engine.attr_s("border-color", selected.map(|yes| if (yes) "#3E5C7AFF" else "@subtle.transparent")),
					Engine.attr("focus-border", "@stroke.focus.outer"),
					Engine.attr("cursor", "pointer"),
					Engine.attr("focusable", "true"),
					Engine.attr("capture-pointer", "true"),
					Engine.attr("spec-kind", "button"),
					Engine.attr("a11y-role", "button"),
					Engine.attr_s("a11y-name", name),
					Engine.attr_s("a11y-description", item.map(|entry| if (entry.selected) "Selected · Item ${(entry.index + 1).to_str()}" else "Item ${(entry.index + 1).to_str()} · ${entry.song.artist}")),
					Engine.attr_s("tooltip", name),
					Engine.attr("a11y-actions", "click,focus"),
					Engine.on_click(Engine.handle_by(snapshot, select)),
					Engine.on("a11y-click", Engine.handle_by(snapshot, select)),
				],
				[
					tile(song),
					Ui.flex(
						1,
						Ui.vstack(
							{ spacing: 4, align: Stretch },
							[
								Ui.text_with(song.map(|entry| entry.title), { style: BodyStrong, width: Fill, overflow: EllipsizeEnd }),
								Ui.text_with(song.map(|entry| entry.artist), { style: Caption, tone: SecondaryText, width: Fill, overflow: EllipsizeEnd }),
							],
						),
					),
					Engine.when(selected, || mark(Bool.True), || Ui.empty()),
				],
			)
		},
	)
	Engine.element(
		"prim-box",
		[
			Engine.attr("layout-w", "372"),
			Engine.attr("layout-shrink", "0"),
			Engine.attr("layout-dir", "column"),
			Engine.attr("layout-align", "stretch"),
			Engine.attr("layout-pad", "16"),
			Engine.attr("layout-gap", "14"),
			Engine.attr("radius", "16"),
			Engine.attr("fill", "#151B2AFF"),
			Engine.attr("border-width", "1"),
			Engine.attr("border-color", "#273146FF"),
		],
		[
			Ui.hstack(
				{ align: Center, spacing: 10 },
				[
					Ui.text_with("Queue", { style: Subtitle }),
					Ui.flex(1, Ui.empty()),
					Ui.text_with(queue.map(|q| "${(q.index + 1).to_str()}  /  ${q.items.len().to_str()}"), { tone: SecondaryText, numerals: Tabular }),
				],
			),
			Ui.flex(1, Ui.scroll_view({}, Ui.vstack({ align: Stretch, spacing: 6 }, [rows]))),
			Ui.hstack(
				{ align: Center, spacing: 6 },
				[
					Ui.folder_button(
						"Add folder",
						{
							icon: Engine.const(IconGlyph(Codepoint(0xE8B7))),
							on_folder: Engine.handle(
								|result| match result {
									FolderChosen(folder) => [cells.folder.set(Read(folder, Append))]
									FolderRefused(_) => [cells.problem.set("Cannot add this folder.")]
								},
							),
						},
					),
					Ui.flex(1, Ui.empty()),
					Ui.menu_button(
						"Manage",
						{},
						[
							Ui.MenuItem.MenuAction({ key: "replace", label: Engine.const("Replace with folder…"), on_select: Engine.handle(|_| [cells.pick.update(|n| n + 1)]) }),
							Ui.MenuItem.MenuAction({
								key: "remove",
								label: Engine.const("Remove current item"),
								enabled: queue.map(|q| q.items.len() > 1),
								on_select: Engine.handle_by(
									queue,
									|q, _| {
										if q.items.len() < 2 {
											return []
										}
										remaining = q.items.take_first(q.index).concat(q.items.drop_first(q.index + 1))
										choose({ ..q, items: remaining, index: q.index.min(remaining.len() - 1) }, Stop)
									},
								),
							}),
							Ui.MenuItem.MenuAction({ key: "reset", label: Engine.const("Restore collection"), on_select: Engine.handle_by(queue, |q, _| choose({ ..initial, revision: q.revision }, Stop)) }),
						],
					),
				],
			),
		],
	)
}

stage : () -> Elem(Engine.StoreRoot(_))
stage = || {
	song = cells.queue.signal().map(current)
	state = cells.state.signal()
	Engine.element(
		"prim-box",
		[
			Engine.attr("layout-dir", "column"),
			Engine.attr("layout-align", "stretch"),
			Engine.attr("layout-justify", "center"),
			Engine.attr("layout-w", "100%"),
			Engine.attr("layout-h", "100%"),
			Engine.attr("fill", "#050918FF"),
			Engine.attr("radius", "16"),
			Engine.attr("clip", "true"),
		],
		[
			Engine.when(
				song.map(is_video),
				|| Video.signals_view({
					description: Described({ label: song.map(|entry| entry.title), details: cells.status.signal().map(|s| Details(time_label(s))) }),
					source: song.map(
						|entry| match entry.source {
							Film(source) => source
							Music(_) => NoVideo
						},
					),
					playback: cells.transport.signal().map(|action| if (action == Play) Playing else Paused),
					volume: cells.volume.signal().map(|v| v.to_f32() / 100.0),
					mute: cells.muted.signal().map(|silent| if (silent) Muted else Unmuted),
					playback_rate: cells.rate.signal(),
					seek_request: cells.request.signal().map(seek),
					fit: cells.fit.signal(),
					height: Fill,
					on_status: Handle(Engine.handle_by(cells.queue.signal(), status_changed)),
				}),
				|| Engine.when(
					cells.visual.signal(),
					|| Ui.shader_view({
						description: Described({ label: "Music visualization responding to bass, midrange and treble" }),
						shader: Ui.asset("aurora"),
						width: Fill,
						height: 720,
						clock: Animated({ playback: state.map2(motion_enabled(), |s, motion| if (motion and s.status == Playing) Running else Paused), max_fps: Cap(60) }),
						parameters: cells.bands.signal().map(
							|v| [
								{ name: "bass", value: v.bass },
								{ name: "middle", value: v.middle },
								{ name: "treble", value: v.treble },
							],
						),
					}),
					|| Engine.when(
						song.map(
							|item| match item.source {
								Music(AssetSource(_)) => Bool.True
								_ => Bool.False
							},
						),
						|| Ui.vstack(
							{ padding: Axes({ x: 24, y: 20 }), align: Stretch },
							[
								Charts.sparkline({
									values: song.map(
										|item| match item.source {
											Music(AssetSource("tidal")) => Peaks.tidal
											Music(AssetSource("glass")) => Peaks.glass
											Music(AssetSource("polymorphic")) => Peaks.polymorphic
											_ => Peaks.afterglow
										},
									),
									color_token: "@accent.default",
									width: Fill,
									height: 280,
									show_last_dot: Bool.False,
								}),
							],
						),
						|| Ui.hstack(
							{ justify: Center },
							[
								Engine.element(
									"prim-box",
									[
										Engine.attr("layout-w", "194"),
										Engine.attr("layout-h", "194"),
										Engine.attr("layout-align", "center"),
										Engine.attr("layout-justify", "center"),
										Engine.attr("radius", "18"),
										Engine.attr("fill", "radial(0.2,0.9,1,#2FBECDFF@0,#45499AFF@0.5,#8B43B3FF@1)"),
									],
									[Ui.icon({ glyph: Engine.const(Codepoint(0xE8D6)), size: 68 })],
								),
							],
						),
					),
				),
			),
		],
	)
}

video_controls : () -> Elem(Engine.StoreRoot(_))
video_controls = || {
	speed_items = [0.5.F32, 1.0, 1.5, 2.0].map(
		|rate| Ui.MenuItem.MenuAction({
			key: speed(rate),
			label: Engine.const(speed(rate)),
			on_select: Engine.handle(|_| [cells.rate.set(rate)]),
		}),
	)
	Ui.hstack(
		{ align: Center, spacing: 6 },
		[
			Ui.button("−1 frame", { tooltip: "Previous frame", emphasis: Subtle, on_press: Engine.handle(|_| [cells.transport.set(Pause), request_video(Frame(Backward))]) }),
			Ui.button("+1 frame", { tooltip: "Next frame", emphasis: Subtle, on_press: Engine.handle(|_| [cells.transport.set(Pause), request_video(Frame(Forward))]) }),
			Ui.menu_button(cells.rate.signal().map(speed), { tooltip: Engine.const("Playback speed") }, speed_items),
			Ui.menu_button(
				cells.fit.signal().map(fit_name),
				{ tooltip: "Picture fit" },
				[Contain, Cover, Fill].map(
					|mode| Ui.MenuItem.MenuAction({
						key: fit_name(mode),
						label: Engine.const(fit_name(mode)),
						on_select: Engine.handle(|_| [cells.fit.set(mode)]),
					}),
				),
			),
			Ui.button("", { tooltip: "Clip details", icon: Engine.const(IconGlyph(Info)), emphasis: Subtle, on_press: Engine.handle(|_| [cells.dialog.set(Details)]) }),
		],
	)
}

## Grow both sides from the same base so Play stays on the stage's centreline.
wing : Elem(ctx) -> Elem(ctx)
wing = |child| Engine.element(
	"prim-box",
	[
		Engine.attr("layout-w", "152"),
		Engine.attr("layout-grow", "1"),
		Engine.attr("layout-align", "stretch"),
	],
	[child],
)

transport : () -> Elem(Engine.StoreRoot(_))
transport = || {
	queue = cells.queue.signal()
	now = clock()
	playing = cells.transport.signal().map(|action| action == Play)
	muted = cells.muted.signal()
	ready = now.map(|t| t.duration_ms > 0)
	Ui.vstack(
		{ align: Stretch, spacing: 14 },
		[
			Ui.hstack(
				{ align: Center, spacing: 14 },
				[
					Ui.text_with(now.map(|t| if (t.video) Transport.clock(t.position_ms, t.duration_ms) else Player.clock(t.position_ms)), { style: BodyStrong, numerals: Tabular }),
					Ui.flex(
						1,
						Ui.slider(
							now.map(|s| Transport.progress({ position_ms: s.position_ms, duration_ms: s.duration_ms })),
							{
								label: "Seek",
								label_visibility: AccessibleOnly,
								range: { min: 0, max: 1000 },
								enabled: ready,
								on_change: Engine.handle_by(now, scrub),
							},
						),
					),
					Ui.text_with(now.map(|t| if (t.video) Transport.clock(t.duration_ms, t.duration_ms) else Player.clock(t.duration_ms)), { tone: SecondaryText, numerals: Tabular }),
				],
			),
			Ui.hstack(
				{ align: Center, spacing: 8 },
				[
					wing(
						Ui.hstack(
							{ align: Center, spacing: 8 },
							[
								Ui.button(
									"",
									{
										tooltip: muted.map(|on| if (on) "Unmute" else "Mute"),
										icon: muted.map(|on| IconGlyph(Codepoint(if (on) 0xE74F else 0xE767))),
										emphasis: Subtle,
										on_press: Engine.handle(|_| [cells.muted.update(|on| !on)]),
									},
								),
								Engine.element(
									"prim-box",
									[Engine.attr("layout-w", "112"), Engine.attr("layout-align", "stretch")],
									[
										Ui.slider(
											cells.volume.signal().map2(muted, |vol, silent| if (silent) 0 else vol),
											{
												label: "Volume",
												label_visibility: AccessibleOnly,
												on_change: Engine.handle(|volume| [cells.volume.set(volume)]),
											},
										),
									],
								),
							],
						),
					),
					Ui.button("", { tooltip: "Previous", icon: Engine.const(IconGlyph(Codepoint(0xE892))), emphasis: Subtle, on_press: Engine.handle_by(queue, |q, _| skip(q, Previous)) }),
					Engine.element(
						"prim-box",
						[
							Engine.attr("layout-w", "58"),
							Engine.attr("layout-h", "58"),
							Engine.attr("radius", "29"),
							Engine.attr("layout-align", "center"),
							Engine.attr("layout-justify", "center"),
							Engine.attr("fill", "#70E2F5FF"),
							Engine.attr("hover-fill", "#A1F0FFFF"),
							Engine.attr("pressed-fill", "#5BC7DDFF"),
							Engine.attr("border-width", "2"),
							Engine.attr("focus-border", "@stroke.focus.outer"),
							Engine.attr("cursor", "pointer"),
							Engine.attr("focusable", "true"),
							Engine.attr("capture-pointer", "true"),
							Engine.attr("a11y-role", "button"),
							Engine.attr("spec-kind", "button"),
							Engine.attr("a11y-actions", "click,focus"),
							Engine.attr_s("a11y-name", playing.map(|on| if (on) "Pause" else "Play")),
							Engine.attr_s("tooltip", playing.map(|on| if (on) "Pause (Ctrl+P)" else "Play (Ctrl+P)")),
							Engine.on_click(Engine.handle_by({ now, playing }.Signal, |s, _| toggle(s))),
							Engine.on("a11y-click", Engine.handle_by({ now, playing }.Signal, |s, _| toggle(s))),
						],
						[Engine.element("prim-text", [Engine.attr("font-family", "Segoe Fluent Icons"), Engine.attr("font-size", "22"), Engine.attr("color", "#0C172AFF")], [Engine.text_s(playing.map(|on| if (on) "" else ""))])],
					),
					Ui.button("", { tooltip: "Next", icon: Engine.const(IconGlyph(Codepoint(0xE893))), emphasis: Subtle, on_press: Engine.handle_by(queue, |q, _| skip(q, Next)) }),
					wing(
						Ui.hstack(
							{ align: Center, spacing: 8, justify: End },
							[
								Ui.button(
									"",
									{
										tooltip: "Stop",
										icon: Engine.const(IconGlyph(Codepoint(0xE71A))),
										emphasis: Subtle,
										on_press: Engine.handle_by(
											now,
											|t, _| if t.video {
												[cells.transport.set(Stop), request_video(Jump(0))]
											} else {
												[cells.transport.set(Stop)]
											},
										),
									},
								),
								Ui.button("", { tooltip: cells.full.signal().map(|full| if (full) "Exit fullscreen" else "Fullscreen"), icon: cells.full.signal().map(|full| IconGlyph(Codepoint(if (full) 0xE73F else 0xE740))), emphasis: Subtle, on_press: Engine.handle_by(now, |t, _| change_view(t)) }),
							],
						),
					),
				],
			),
		],
	)
}

dialog : () -> Elem(Engine.StoreRoot(_))
dialog = || {
	close = || [cells.dialog.set(Closed), cells.synth.set(Silent)]
	status = cells.status.signal()
	song = cells.queue.signal().map(current)
	Engine.switch(
		cells.dialog.signal(),
		[Closed, Details, Tone, Output],
		|panel| if panel == Closed {
			Ui.empty()
		} else {
			Ui.dialog(
				{
					open: Engine.const(Bool.True),
					dismiss_on_outside: Bool.True,
					title: Engine.const(
						match panel {
							Details => "Clip details"
							Tone => "Tone synth"
							_ => "Audio output"
						},
					),
					subtitle: if panel == Details {
						song.map(|item| item.title)
					} else if panel == Tone {
						Engine.const("A low-level reference tone for checking your speakers.")
					} else {
						Engine.const("Music and tones use this device. Video uses the Windows default.")
					},
					on_close_request: Engine.handle(|_| close()),
					footer: Footer(Ui.button("Done", { emphasis: Accent, on_press: Engine.handle(|_| close()) })),
					size: Custom(520),
				},
				match panel {
					Tone => tone_panel()
					Details => Ui.vstack(
						{ spacing: 12 },
						[
							Ui.text_with("Native resolution", { style: Caption, tone: SecondaryText }),
							Ui.text_with(status.map(size_label), { style: Subtitle }),
							Ui.text_with("Duration", { style: Caption, tone: SecondaryText }),
							Ui.text_with(status.map(duration_label), { style: Subtitle, numerals: Tabular }),
							Ui.text(
								song.map(
									|item| match item.source {
										Film(FileSource(file)) => "${file.size().to_str()} bytes · local file"
										Film(AssetSource("sync-test")) => "Beep left of zero = audio early. Right = audio late."
										_ => "Bundled H.264 clip · one flash and tone each second"
									},
								),
							),
						],
					)
					_ => Ui.vstack(
						{ spacing: 12, align: Stretch },
						[
							Ui.combo_box(
								{
									label: "Output device",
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
								Ui.options_s(cells.devices.signal().map(|devices| [choice("default", "Windows default")].concat(devices.map(|device| choice(device.id, device.name))))),
							),
							Ui.button("Refresh devices", { on_press: Engine.handle(|_| [cells.refresh.update(|n| n + 1)]) }),
						],
					)
				},
			)
		},
	)
}

header : () -> Elem(Engine.StoreRoot(_))
header = || Ui.hstack(
	{ align: Center, spacing: 12 },
	[
		mark(Bool.False),
		Ui.text_with("Aurora", { style: Title }),
		Ui.flex(1, Ui.empty()),
		Ui.button("Audio output", { icon: Engine.const(IconGlyph(Codepoint(0xE7F5))), emphasis: Subtle, on_press: Engine.handle(|_| [cells.dialog.set(Output)]) }),
		Ui.button("Tone synth", { icon: Engine.const(IconGlyph(Codepoint(0xE9D9))), emphasis: Subtle, on_press: Engine.handle(|_| [cells.transport.set(Pause), cells.dialog.set(Tone)]) }),
		Ui.button(
			"Sync test",
			{
				icon: Engine.const(IconGlyph(Codepoint(0xE714))),
				emphasis: Subtle,
				tooltip: "Play a 10-second video. Each beep should coincide with the center flash.",
				on_press: Engine.handle_by(cells.queue.signal(), |queue, _| start_sync_test(queue)),
			},
		),
		Ui.file_button(
			"Open files",
			{
				icon: Engine.const(IconGlyph(Codepoint(0xE8E5))),
				selection: MultipleFiles,
				filters: [{ label: "Music and video", extensions: ["wav", "mp3", "flac", "aac", "m4a", "wma", "ogg", "mp4", "m4v", "mov", "mkv", "webm", "wmv"] }],
				on_files: Engine.handle_by(
					cells.queue.signal(),
					|q, batch| {
						additions = playable(batch.files)
						if additions.is_empty() {
							return [cells.problem.set("No supported audio or video files selected.")]
						}
						choose({ ..q, items: q.items.concat(additions), index: q.items.len() }, Play)
					},
				),
			},
		),
	],
)

deck : () -> Elem(Engine.StoreRoot(_))
deck = || {
	song = cells.queue.signal().map(current)
	Engine.element(
		"prim-box",
		[
			Engine.test_id("deck"),
			Engine.attr("layout-dir", "column"),
			Engine.attr("layout-align", "stretch"),
			Engine.attr("layout-gap", "18"),
			Engine.attr("layout-w", "100%"),
			Engine.attr("layout-h", "100%"),
		],
		[
			Ui.flex(1, stage()),
			Ui.hstack(
				{ align: Center, spacing: 10 },
				[
					Ui.flex(
						1,
						Ui.vstack(
							{ align: Stretch, spacing: 4 },
							[
								Ui.text_with(song.map(|item| item.title), { style: Title, width: Fill, overflow: EllipsizeEnd }),
								Ui.text_with(song.map(|item| item.artist), { tone: SecondaryText, width: Fill, overflow: EllipsizeEnd }),
							],
						),
					),
					Engine.when(
						song.map(is_video),
						|| video_controls(),
						|| Ui.button(
							{ active: cells.visual.signal(), song }.Signal.map(
								|v| if v.active {
									match v.song.source {
										Music(FileSource(_)) => "Cover"
										_ => "Waveform"
									}
								} else {
									"Visualize"
								},
							),
							{ icon: Engine.const(IconGlyph(Codepoint(0xE9D9))), emphasis: Subtle, on_press: Engine.handle(|_| [cells.visual.update(|on| !on)]) },
						),
					),
				],
			),
			transport(),
		],
	)
}

change_view : Clock -> List(Engine.Write(_))
change_view = |now| {
	resize = cells.full.update(|full| !full)
	if (now.video) [request_video(Jump(now.position_ms)), resize] else [resize]
}

shortcuts : () -> Engine.Attr(Engine.StoreRoot(_))
shortcuts = || {
	play_key = Engine.Chord.plain("p").with_ctrl()
	mute_key = Engine.Chord.plain("m").with_ctrl()
	next_key = Engine.Chord.plain("ArrowRight").with_ctrl()
	back_key = Engine.Chord.plain("ArrowLeft").with_ctrl()
	full_key = Engine.Chord.plain("F11")
	exit_key = Engine.Chord.plain("Escape")
	keys = Engine.Keymap.prevent([play_key, mute_key, next_key, back_key, full_key, exit_key]).outside_text()
	context = {
		now: clock(),
		queue: cells.queue.signal(),
		action: cells.transport.signal(),
		full: cells.full.signal(),
		panel: cells.dialog.signal(),
	}.Signal
	Engine.on_document_key(
		{ keymap: Engine.const(keys) },
		Engine.handle_by(
			context,
			|s, event| {
				if s.panel != Closed {
					return []
				}
				if event.heard == play_key {
					toggle({ now: s.now, playing: s.action == Play })
				} else if event.heard == mute_key {
					[cells.muted.update(|muted| !muted)]
				} else if event.heard == next_key {
					skip(s.queue, Next)
				} else if event.heard == back_key {
					skip(s.queue, Previous)
				} else if event.heard == full_key or (event.heard == exit_key and s.full) {
					change_view(s.now)
				} else {
					[]
				}
			},
		),
	)
}

view : () -> Elem(Engine.StoreRoot(_))
view = || Engine.switch(
	cells.full.signal(),
	[Bool.False, Bool.True],
	|full| {
		now = clock()
		message = { problem: cells.problem.signal(), state: cells.state.signal() }.Signal.map(
			|s| if s.state.status == DeviceLost {
				"Output disconnected. Select another device or reconnect it."
			} else {
				s.problem
			},
		)
		Ui.window(
			{
				title: Engine.const(Title("Aurora")),
				startup: { state: if (full) Fullscreen else Normal, position: Centered, size: Size({ width: 1160, height: 760 }) },
				min_size: Engine.const(Constrained({ width: Dip(980), height: Dip(680) })),
				appearance: Engine.const({
					scheme: Dark,
					corners: Rounded,
					accent: CustomAccent({ red: 101, green: 221, blue: 246 }),
					palette: CustomPalette({
						light: { window: { red: 241, green: 245, blue: 249 }, surface: { red: 230, green: 240, blue: 249 }, text: { red: 17, green: 19, blue: 27 } },
						dark: { window: { red: 11, green: 15, blue: 26 }, surface: { red: 21, green: 27, blue: 42 }, text: { red: 240, green: 245, blue: 255 } },
					}),
				}),
				on_system_facts: Handle(Engine.handle(|facts| [cells.reduced.set(facts.reduced_motion)])),
				taskbar_progress: now.map2(
					cells.transport.signal(),
					|s, action| if action == Play and s.duration_ms > 0 {
						Determinate({ completed: s.position_ms, total: s.duration_ms })
					} else {
						Idle
					},
				),
			},
			Engine.element(
				"prim-box",
				[
					Engine.attr("layout-dir", "column"),
					Engine.attr("layout-align", "stretch"),
					Engine.attr("layout-gap", "20"),
					Engine.attr("layout-w", "100%"),
					Engine.attr("layout-h", "100%"),
					Engine.attr("layout-pad", "22,26,26,26"),
					shortcuts(),
				],
				effects().concat([
					if (full) Ui.empty() else header(),
					Engine.when(message.map(|msg| !msg.is_empty()), || Ui.info_bar({ severity: Engine.const(Warning), title: "Aurora", message, dismiss: Dismissible(Engine.handle(|_| [cells.problem.set("")])) }), || Ui.empty()),
					Ui.flex(
						1,
						Engine.element(
							"prim-box",
							[Engine.attr("layout-dir", "row"), Engine.attr("layout-gap", "24"), Engine.attr("layout-align", "stretch"), Engine.attr("layout-w", "100%"), Engine.attr("layout-h", "100%")],
							[
								Ui.flex(1, deck()),
								if (full) Ui.empty() else queue_panel(),
							],
						),
					),
					dialog(),
				]),
			),
		)
	},
)

## The sequence survives direction changes and repeated steps.
expect seek({ number: 9, action: Frame(Backward) }) == Step({ sequence: 9, direction: Backward })

## Repeating the test keeps one copy after the listener's existing queue.
expect {
	first = with_sync_clip(initial)
	second = with_sync_clip({ ..first, items: first.items.append(current(initial)) })
	is_sync_clip(current(first)) and is_sync_clip(current(second)) and
		second.items.len() == bundled.len() + 2 and second.index == second.items.len() - 1
}
