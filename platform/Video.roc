import engine.EngineHost
import Engine exposing [Elem, HandlerOf, Signal]
import FileInternal
import Primitive
import ServiceWire
import Ui

## Local video playback through Windows Media Foundation.
##
## **When to use:** Show a clip from your app's assets or a file the user
## picked. Windows chooses the installed decoder for the container and codec.
## **Where to start:** Add `Grants.video` and call `Video.view` with an
## `AssetSource("demo")` or `FileSource(file)`. Picked files
## also need `Grants.files`. See `examples/media-player` for transport controls.
Video := [].{

	## Choose a packaged asset or a picked file. Switch to `NoVideo` to clear the view.
	Source : [NoVideo, FileSource(Engine.File), AssetSource(Str)]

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
		description : Ui.GraphicDescription(ctx),
		source : Signal(ctx, Source),
		playback : Signal(ctx, Playback),
		volume : Signal(ctx, F32) ?? Engine.const(1.0),
		mute : Signal(ctx, [Muted, Unmuted]) ?? Engine.const(Unmuted),
		playback_rate : Signal(ctx, F32) ?? Engine.const(1.0),
		fit : Signal(ctx, Fit) ?? Engine.const(Contain),
		seek_request : Signal(ctx, SeekRequest) ?? Engine.const(NoSeek),
		on_status : [Ignore, Handle(HandlerOf(ctx, Status))] ?? Ignore,
		width : Ui.Width ?? Fill,
		height : Ui.SizeSpec ?? Fixed(360),
	}

	## A video surface follows layout and clipping. Controls and status updates
	## are independent of frame delivery. Unmounting the view stops playback.
	view : ViewProps(ctx) -> Elem(ctx)
	view = |props| Engine.state(
		0.U64,
		|local| {
			update = { binding: local.signal(), source: props.source.lift() }.Engine.Signal
			bind = Engine.on("roc-video-bind", local.set_value(|_, key| U64.from_str(key) ?? 0))
			attachment = Engine.watch(
				update,
				|{ binding, source }| if (binding == 0) [] else [Engine.command(bind_source(binding, source))],
				Engine.ignore({}),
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
				Decorative => [Engine.attr("graphic-kind", "decorative"), Engine.attr("a11y-hidden", "true")]
				Described(info) => [
					Engine.attr("graphic-kind", "described"),
					Engine.attr("a11y-role", "image"),
					Engine.attr_s("a11y-name", info.label.lift()),
					Engine.attr_s("label", info.label.lift()),
					Engine.attr_presence(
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
				Handle(handler) => [Engine.on("video-status", handler.from_payload_by(Engine.const({}), |_, payload| decode(payload)).lift())]
			}
			attrs = [
				bind,
				Engine.attr("spec-kind", "video"),
				Engine.attr("image-fit", "fill"),
				Engine.attr_s("video-play", props.playback.lift().map(|state| if (state == Playing) "true" else "false")),
				Engine.attr_s("video-muted", props.mute.lift().map(|state| if (state == Muted) "true" else "false")),
				Engine.attr_s("video-volume", props.volume.lift().map(F32.to_str)),
				Engine.attr_s("video-rate", props.playback_rate.lift().map(F32.to_str)),
				Engine.attr_s(
					"video-fit",
					props.fit.lift().map(
						|fit| match fit {
							Contain => "contain"
							Cover => "cover"
							Fill => "fill"
						},
					),
				),
				Engine.attr_s("video-seek", props.seek_request.lift().map(seek_word)),
			]
			Engine.element("prim-image", attrs.concat(Primitive.static_layout_attrs(layout)).concat(a11y).concat(status), [attachment])
		},
	)
}

seek_word : Video.SeekRequest -> Str
seek_word = |request| match request {
	NoSeek => ""
	SeekMs({ sequence, position_ms }) => "${sequence.to_str()},${position_ms.to_str()}"
	Step({ sequence, direction }) => if (direction == Forward) "${sequence.to_str()},+" else "${sequence.to_str()},-"
}

bind_source : U64, Video.Source -> Engine.Command
bind_source = |key, source| {
	prefix = ServiceWire.put_u64([], key)
	match source {
		NoVideo => EngineHost.service_command({ kind: 360, payload: prefix.append(0), handles: [] })
		AssetSource(name) => EngineHost.service_command({ kind: 360, payload: ServiceWire.put_str(prefix.append(1), "asset-ref:${name}"), handles: [] })
		FileSource(file) => {
			{ start, len, .. } = FileInternal.file_ref(file)
			EngineHost.service_command({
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

## A position retains its sequence even when returning to the start.
expect seek_word(SeekMs({ sequence: 7, position_ms: 0 })) == "7,0"

## Playback reports the original dimensions and millisecond position.
expect decode("playing,350,10000,1280,720") == { state: Playing, position_ms: 350, duration_ms: 10000, natural_width: 1280, natural_height: 720 }

## A missing codec and missing permission need different remedies.
expect [decode("unsupported,0,0,0,0").state, decode("denied,0,0,0,0").state] == [Failed(UnsupportedFormat), Failed(NotGranted)]
