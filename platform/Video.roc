import Effect
import FileInternal
import FluentLayout
import Look
import Primitive
import Program
import ServiceWire
import Signals exposing [Elem, HandlerOf, Signal]
import Tea

## Local video playback through Windows Media Foundation.
##
## **When to use:** Show a clip from your app's assets or a file the user
## picked. Windows chooses the installed decoder for the container and codec.
## **Where to start:** Add `Grants.video` and call `Video.view` with an
## `AssetSource("demo")` or `FileSource(file)`. Picked files
## also need `Grants.files`. See `examples/media-player` for transport controls.
Video := [].{

	## Choose a packaged asset or a picked file. Switch to `NoVideo` to clear the view.
	Source : [NoVideo, FileSource(FileInternal.File), AssetSource(Str)]

	## Request playback or pause. Read `Status.state` to see whether playback has actually started.
	Playback : [Playing, Paused]

	## `Contain` keeps the whole frame visible. `Cover` crops it to fill the view. `Fill` stretches it.
	Fit : [Contain, Cover, Fill]

	## `NotGranted` means the app lacks permission. A protected clip, unsupported format and decoding failure have separate tags.
	Error : [NotGranted, Unreadable, UnsupportedFormat, Protected, DecodeFailed, Unavailable]

	## Change the sequence to repeat a seek. Frame steps apply while paused.
	SeekRequest : [
		NoSeek,
		SeekMs({ sequence : U64, position_ms : U64 }),
		Step({ sequence : U64, direction : [Forward, Backward] }),
	]

	## Follow playback through `on_status`. Position and duration use milliseconds, and the natural dimensions describe the source frame.
	Status : {
		state : [Idle, Loading, Ready, Playing, Paused, Ended, Failed(Error)],
		position_ms : U64,
		duration_ms : U64,
		natural_width : U32,
		natural_height : U32,
	}

	## The host clamps `volume` to 0–1 and `playback_rate` to 0.25–4. Both default to 1.0.
	## Use `mute` to silence playback without changing the volume.
	ViewProps(ctx) := {
		description : FluentLayout.GraphicDescription(ctx),
		source : Signal(ctx, Source),
		playback : Signal(ctx, Playback),
		volume : Signal(ctx, F32) ?? Signals.const(1.0),
		mute : Signal(ctx, [Muted, Unmuted]) ?? Signals.const(Unmuted),
		playback_rate : Signal(ctx, F32) ?? Signals.const(1.0),
		fit : Signal(ctx, Fit) ?? Signals.const(Contain),
		seek_request : Signal(ctx, SeekRequest) ?? Signals.const(NoSeek),
		on_status : [Ignore, Handle(HandlerOf(ctx, Status))] ?? Ignore,
		width : Look.Width ?? Fill,
		height : Look.SizeSpec ?? Fixed(360),
	}

	## Accessible description for `Video.tea_view` and `Video.island`.
	TeaDescription : [
		Decorative,
		Described({ label : Str, details : [NoDetails, Details(Str)] }),
	]

	## `Wire.Sendable` props payload accepted by [Video.island].
	IslandProps : {
		description : TeaDescription,
		source : Source,
		playback : Playback,
		volume : F32,
		mute : [Muted, Unmuted],
		playback_rate : F32,
		fit : Fit,
		seek_request : SeekRequest,
		track_status : Bool,
		width : [Fixed(U32), Fill],
		height : Look.SizeSpec,
	}

	## Configuration for embedding a live Media Foundation video surface inside TEA via [Video.tea_view].
	TeaProps(msg) := {
		key : Str ?? "video",
		description : TeaDescription ?? Decorative,
		source : Source,
		playback : Playback,
		volume : F32 ?? 1.0,
		mute : [Muted, Unmuted] ?? Unmuted,
		playback_rate : F32 ?? 1.0,
		fit : Fit ?? Contain,
		seek_request : SeekRequest ?? NoSeek,
		on_status : [Ignore, Handle(Status -> msg)] ?? Ignore,
		width : Look.Width ?? Fill,
		height : Look.SizeSpec ?? Fixed(360),
	}

	## Alias for [Video.view] matching the `*.signals_view` convention across widgets.
	signals_view : ViewProps(ctx) -> Elem(ctx)
	signals_view = view

	## A video surface follows layout and clipping. Controls and status updates
	## are independent of frame delivery. Unmounting the view stops playback.
	view : ViewProps(ctx) -> Elem(ctx)
	view = |props| Signals.state(
		0.U64,
		|local| {
			update = { binding: local.signal(), source: props.source.lift() }.Signals.Signal
			bind = Signals.on("roc-video-bind", local.set_value(|_, key| U64.from_str(key) ?? 0))
			attachment = Signals.watch(
				update,
				|{ binding, source }| if (binding == 0) [] else [Effect.command(bind_source(binding, source))],
				Signals.ignore({}),
			)
			layout = Primitive.Layout.{
				w: match props.width {
					Fixed(size) => Px(size.to_f32())
					Fill => Pct(100.0)
				},
				h: match props.height {
					Fixed(size) => Px(size.to_f32())
					Natural => Px(360.0)
					Fill => Pct(100.0)
				},
			}
			a11y = match props.description {
				Decorative => [Signals.attr("graphic-kind", "decorative"), Signals.attr("a11y-hidden", "true")]
				Described(info) => [
					Signals.attr("graphic-kind", "described"),
					Signals.attr("a11y-role", "image"),
					Signals.attr_s("a11y-name", info.label.lift()),
					Signals.attr_s("label", info.label.lift()),
					Signals.attr_presence(
						"a11y-description",
						info.details.lift().map(
							|details| match details {
								NoDetails => Absent
								Details(text) => Present(text)
							},
						),
					),
				]
			}
			status = match props.on_status {
				Ignore => []
				Handle(handler) => [Signals.on("video-status", handler.from_payload_by(Signals.const({}), |_, payload| decode(payload)).lift())]
			}
			fit_sig = props.fit.lift().map(fit_word)
			attrs = [
				bind,
				Signals.attr("spec-kind", "video"),
				Signals.attr_s("image-fit", fit_sig),
				Signals.attr_s("video-play", props.playback.lift().map(|state| if (state == Playing) "true" else "false")),
				Signals.attr_s("video-muted", props.mute.lift().map(|state| if (state == Muted) "true" else "false")),
				Signals.attr_s("video-volume", props.volume.lift().map(F32.to_str)),
				Signals.attr_s("video-rate", props.playback_rate.lift().map(F32.to_str)),
				Signals.attr_s("video-fit", fit_sig),
				Signals.attr_s("video-seek", props.seek_request.lift().map(seek_word)),
			]
			Signals.element("prim-image", attrs.concat(Primitive.static_layout_attrs(layout)).concat(a11y).concat(status), [attachment])
		},
	)

	## Live Signals-inside-TEA island mounting a video playback surface.
	island : Tea.Island(IslandProps, Status)
	island = Tea.island_store({
		start: || video_island_store.sending([
			video_island_cells.emit.sent_by(
				Signals.on_post(
					|ev| [Effect.command(Tea.emit_to_tea(ev))],
					Signals.ignore({}),
				),
			),
		]),
		view: || {
			p_sig = video_island_cells.props.signal()
			is_described = p_sig.map(
				|p| match p.description {
					Decorative => Bool.False
					Described(_) => Bool.True
				},
			)
			desc_label = p_sig.map(
				|p| match p.description {
					Decorative => ""
					Described({ label, .. }) => label
				},
			)
			desc_details = p_sig.map(
				|p| match p.description {
					Decorative => NoDetails
					Described({ details, .. }) => details
				},
			)
			build_surface = |desc, w_spec, h_spec| Signals.state(
				0.U64,
				|local| {
					p_lift = p_sig.lift()
					update = { binding: local.signal(), source: p_lift.map(|p| p.source) }.Signals.Signal
					bind = Signals.on("roc-video-bind", local.set_value(|_, key| U64.from_str(key) ?? 0))
					attachment = Signals.watch(
						update,
						|{ binding, source }| if (binding == 0) [] else [Effect.command(bind_source(binding, source))],
						Signals.ignore({}),
					)
					status_attr = Signals.on(
						"video-status",
						Signals.handle_by(
							p_lift.map(|p| p.track_status),
							|track, payload| if (track) [video_island_cells.emit.post(decode(payload))] else [],
						),
					)
					a11y = match desc {
						Decorative => [Signals.attr("graphic-kind", "decorative"), Signals.attr("a11y-hidden", "true")]
						Described => [
							Signals.attr("graphic-kind", "described"),
							Signals.attr("a11y-role", "image"),
							Signals.attr_s("a11y-name", desc_label.lift()),
							Signals.attr_s("label", desc_label.lift()),
							Signals.attr_presence(
								"a11y-description",
								desc_details.lift().map(
									|d| match d {
										NoDetails => Absent
										Details(text) => Present(text)
									},
								),
							),
						]
					}
					fit_sig = p_lift.map(|p| fit_word(p.fit))
					attrs = [
						bind,
						status_attr,
						Signals.attr("spec-kind", "video"),
						Signals.attr_s("image-fit", fit_sig),
						Signals.attr_s("layout-w", w_spec.lift()),
						Signals.attr_s("layout-h", h_spec.lift()),
						Signals.attr_s("video-play", p_lift.map(|p| if (p.playback == Playing) "true" else "false")),
						Signals.attr_s("video-muted", p_lift.map(|p| if (p.mute == Muted) "true" else "false")),
						Signals.attr_s("video-volume", p_lift.map(|p| p.volume.to_str())),
						Signals.attr_s("video-rate", p_lift.map(|p| p.playback_rate.to_str())),
						Signals.attr_s("video-fit", fit_sig),
						Signals.attr_s("video-seek", p_lift.map(|p| seek_word(p.seek_request))),
					]
					Signals.element("prim-image", attrs.concat(a11y), [attachment])
				},
			)
			w_str = p_sig.map(
				|p| match p.width {
					Fixed(size) => Primitive.encode_dim(Px(size.to_f32()))
					Fill => Primitive.encode_dim(Pct(100.0))
				},
			)
			h_str = p_sig.map(
				|p| match p.height {
					Fixed(size) => Primitive.encode_dim(Px(size.to_f32()))
					Natural => Primitive.encode_dim(Px(360.0))
					Fill => Primitive.encode_dim(Pct(100.0))
				},
			)
			Signals.when(
				is_described,
				|| build_surface(Described, w_str, h_str),
				|| build_surface(Decorative, w_str, h_str),
			)
		},
		on_props: Signals.handle(|p| [video_island_cells.props.set(p)]),
	})

	## Embed a live Media Foundation video surface inside a TEA `view`.
	tea_view : TeaProps(msg) -> Tea.View(msg)
	tea_view = |props| {
		w : [Fixed(U32), Fill]
		w = match props.width {
			Fixed(n) => Fixed(n)
			Fill => Fill
		}
		(track_status, on_emit) = match props.on_status {
			Ignore => (Bool.False, |_| crash "unreachable: Video.tea_view status emitted while Ignore")
			Handle(to_msg) => (Bool.True, to_msg)
		}
		Tea.island({
			key: props.key,
			props: {
				description: props.description,
				source: props.source,
				playback: props.playback,
				volume: props.volume,
				mute: props.mute,
				playback_rate: props.playback_rate,
				fit: props.fit,
				seek_request: props.seek_request,
				track_status,
				width: w,
				height: props.height,
			},
			mount: island,
			on_emit,
		})
	}
}

VideoIslandTag := [VideoTeaIsland]

default_video_island_props : Video.IslandProps
default_video_island_props = {
	description: Decorative,
	source: NoVideo,
	playback: Paused,
	volume: 1.0,
	mute: Unmuted,
	playback_rate: 1.0,
	fit: Contain,
	seek_request: NoSeek,
	track_status: Bool.False,
	width: Fill,
	height: Fixed(360),
}

video_island_store = Signals.store(
	VideoIslandTag.VideoTeaIsland,
	{
		props: Signals.cell(default_video_island_props),
		emit: Signals.outbox_cell({}),
	}.Signals.Cells,
)

video_island_cells : {
	props : Signals.Cell(_, Video.IslandProps),
	emit : Signals.OutboxCell(_, Video.Status),
}
video_island_cells = video_island_store.cells()

fit_word : Video.Fit -> Str
fit_word = |fit| match fit {
	Contain => "contain"
	Cover => "cover"
	Fill => "fill"
}

seek_word : Video.SeekRequest -> Str
seek_word = |request| match request {
	NoSeek => ""
	SeekMs({ sequence, position_ms }) => "${sequence.to_str()},${position_ms.to_str()}"
	Step({ sequence, direction }) => if (direction == Forward) "${sequence.to_str()},+" else "${sequence.to_str()},-"
}

bind_source : U64, Video.Source -> Effect.Command
bind_source = |key, source| {
	prefix = ServiceWire.put_u64([], key)
	match source {
		NoVideo => Effect.service_command({ kind: 360, payload: prefix.append(0), handles: [] })
		AssetSource(name) => Effect.service_command({ kind: 360, payload: ServiceWire.put_str(prefix.append(1), "asset-ref:${name}"), handles: [] })
		FileSource(file) => {
			{ start, len, .. } = FileInternal.file_ref(file)
			Effect.service_command({
				kind: 360,
				payload: ServiceWire.put_u64(ServiceWire.put_u64(prefix.append(2), start), len),
				handles: [FileInternal.blob_handle(file)],
			})
		}
	}
}

decode : Str -> Video.Status
decode = |payload| match payload.split_on(",") {
	[word, position, duration, width, height] => {
		state: match word {
			"idle" => Idle
			"loading" => Loading
			"ready" => Ready
			"playing" => Playing
			"paused" => Paused
			"ended" => Ended
			"denied" => Failed(NotGranted)
			"unreadable" => Failed(Unreadable)
			"unsupported" => Failed(UnsupportedFormat)
			"protected" => Failed(Protected)
			"decode" => Failed(DecodeFailed)
			"unavailable" => Failed(Unavailable)
			_ => crash "unknown video state"
		},
		position_ms: U64.from_str(position) ?? crash "invalid video position",
		duration_ms: U64.from_str(duration) ?? crash "invalid video duration",
		natural_width: U32.from_str(width) ?? crash "invalid video width",
		natural_height: U32.from_str(height) ?? crash "invalid video height",
	}
	_ => crash "invalid video status"
}

## Fit modes map identically for `image-fit` and `video-fit`.
expect [fit_word(Contain), fit_word(Cover), fit_word(Fill)] == ["contain", "cover", "fill"]

## A position retains its sequence even when returning to the start.
expect seek_word(SeekMs({ sequence: 7, position_ms: 0 })) == "7,0"

## Playback reports the original dimensions and millisecond position.
expect decode("playing,350,10000,1280,720") == { state: Playing, position_ms: 350, duration_ms: 10000, natural_width: 1280, natural_height: 720 }

## A missing codec and missing permission need different remedies.
expect [decode("unsupported,0,0,0,0").state, decode("denied,0,0,0,0").state] == [Failed(UnsupportedFormat), Failed(NotGranted)]

## Video.tea_view embeds a live Signals island inside a TEA view and mounts cleanly.
expect {
	prog = Tea.program({
		init: || ({ status: "idle" }, Tea.none()),
		update: |m, msg| match msg {
			VideoStatus(s) => ({ ..m, status: Str.inspect(s.state) }, Tea.none())
		},
		view: |_| Video.tea_view({
			source: AssetSource("demo"),
			playback: Playing,
			on_status: Handle(|s| VideoStatus(s)),
		}),
	})
	Program.mounts(prog) > 0
}
