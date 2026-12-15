import engine.EngineHost
import AudioHost
import Engine
import FileInternal
import ServiceWire

## Shared-mode audio output.
##
## **When to use:** Play music, sound effects or generated audio.
## **Where to start:** Add `Grants.audio` and call `Audio.open` on a packaged
## asset or an `Engine.File`. For generated audio, add `Grants.workers` too
## and write PCM blocks from a `Worker.task`.
Audio := [].{

	## AssetSource takes a declared asset alias. FileSource reads only
	## the granted range, including when the file is a slice.
	Source : [AssetSource(Str), FileSource(Engine.File)]

	## Unsupported includes missing Windows codecs and unseekable media.
	OpenError : [NotGranted, Unreadable, Unsupported, Unavailable, Refused]

	## One seekable track. Releasing the last reference, including any
	## playback subscription, stops the output and releases the device.
	Track :: { handle : EngineHost.HostHandle }.{

		## Equal tracks refer to the same playback session.
		is_eq : Track, Track -> Bool
		is_eq = |a, b| a.handle.is_eq(b.handle)
	}

	## Open stopped. Decoding uses Windows Media Foundation and the
	## codecs installed for the current user. Output follows the default
	## multimedia endpoint until set_device selects an explicit device.
	open : Source -> Engine.Ask(Track, OpenError)
	open = |source| {
		request = match source {
			AssetSource(alias) => { payload: ServiceWire.put_str([], alias), handles: [] }
			FileSource(file) => {
				{ start, len, token: _ } = FileInternal.file_ref(file)
				{ payload: ServiceWire.put_u64(ServiceWire.put_u64([], start), len), handles: [FileInternal.blob_handle(file)] }
			}
		}
		EngineHost.service_ask(
			{ kind: 340, payload: request.payload, handles: request.handles, policy: once, local_refusal: None },
			|outcome| match outcome {
				Answered({ tag: 340, handles: [token], payload: [] }) => Ok({ handle: token })
				Answered({ tag: 343, handles: [], payload: [253] }) => Err(NotGranted)
				Answered({ tag: 343, handles: [], payload: [1] }) => Err(Unavailable)
				Answered({ tag: 343, handles: [], payload: [3] }) => Err(Unsupported)
				Answered({ tag: 343, handles: [], payload: [4] }) => Err(Unreadable)
				_ => Err(Refused)
			},
		)
	}

	## Start or resume. An ended track plays again from the start.
	play : Track -> Engine.Command
	play = |track| control(track, [0])

	## Hold the current position.
	pause : Track -> Engine.Command
	pause = |track| control(track, [1])

	## Stop and rewind.
	stop : Track -> Engine.Command
	stop = |track| control(track, [2])

	## Move to an absolute time, clamped to the track's duration.
	seek : Track, { position_ms : U64 } -> Engine.Command
	seek = |track, { position_ms }| control(track, ServiceWire.put_u64([3], position_ms))

	## Set linear gain, clamped to 0 through 1. Nonfinite values silence output.
	set_volume : Track, F32 -> Engine.Command
	set_volume = |track, gain| control(track, ServiceWire.put_u32([4], gain.to_bits()))

	## Silence or restore the track without changing its gain.
	set_mute : Track, [Muted, Unmuted] -> Engine.Command
	set_mute = |track, mute| control(
		track,
		[
			5,
			match mute {
				Muted => 1
				Unmuted => 0
			},
		],
	)

	## Active output endpoint. Use id with DeviceId. Names may repeat.
	Device : { id : Str, name : Str }

	## DefaultDevice follows Windows when the user changes outputs.
	Output : [DefaultDevice, DeviceId(Str)]

	## Switch outputs. A missing endpoint reports DeviceLost until it
	## returns or a different output is selected.
	set_device : Track, Output -> Engine.Command
	set_device = |track, output| control(track, ServiceWire.put_str([6], device_id(output)))

	## Enumerate the current active render endpoints.
	list_devices : {} -> Engine.Ask(List(Device), [NotGranted, Unavailable, Refused])
	list_devices = |_| EngineHost.service_ask(
		{ kind: 342, payload: [], handles: [], policy: once, local_refusal: None },
		|outcome| match outcome {
			Answered({ tag: 342, payload, handles: [] }) => Ok(decode_devices(payload) ?? crash "contract: invalid audio devices")
			Answered({ tag: 343, handles: [], payload: [253] }) => Err(NotGranted)
			Answered({ tag: 343, handles: [], payload: [1] }) => Err(Unavailable)
			_ => Err(Refused)
		},
	)

	## DeviceLost suspends playback. DecodeFailed means a read failed
	## after the track opened.
	Status : [Stopped, Playing, Paused, Ended, DeviceLost, DecodeFailed]

	## Position and total duration in milliseconds.
	PlaybackState : { status : Status, position_ms : U64, duration_ms : U64 }

	## Subscribe with Engine.watch_latest. Answers on state changes
	## and about every 100 ms while playing.
	watch_playback : Track -> Engine.Ask(PlaybackState, [Refused])
	watch_playback = |track| EngineHost.service_ask(
		{ kind: 341, payload: [], handles: [track.handle], policy: { dispose: Cancel, supersede: Cancel, keep_current: Forbid, delivery: Subscription, exclusive: 0 }, local_refusal: None },
		|outcome| match outcome {
			Answered({ tag: 341, payload, handles: [] }) => Ok(decode_state(payload) ?? crash "contract: invalid playback state")
			_ => Err(Refused)
		},
	)

	## A short snapshot of the track's decoded signal before volume or mute.
	## Each byte is one mono sample, centered at 128. Samples can be empty
	## during buffering and when playback is inactive. Windows overlap or
	## leave gaps depending on the sample rate and delivery interval.
	Waveform : { playback : PlaybackState, sample_rate : U32, samples : List(U8) }

	## Subscribe to playback plus up to 1,024 samples about every 50 ms.
	## Use watch_playback when you only need the clock and transport state.
	watch_waveform : Track -> Engine.Ask(Waveform, [Refused])
	watch_waveform = |track| EngineHost.service_ask(
		{ kind: 341, payload: [1], handles: [track.handle], policy: { dispose: Cancel, supersede: Cancel, keep_current: Forbid, delivery: Subscription, exclusive: 0 }, local_refusal: None },
		|outcome| match outcome {
			Answered({ tag: 341, payload, handles: [] }) => Ok(decode_waveform(payload) ?? crash "contract: invalid audio waveform")
			_ => Err(Refused)
		},
	)

	## Sample rates from 8,000 through 192,000 Hz.
	PcmProps := { sample_rate : U32 ?? 48_000, channels : [Mono, Stereo] ?? Stereo, device : Output ?? DefaultDevice }

	## Opening requires a running worker task and Grants.audio.
	StreamError : [NotGranted, WrongContext, InvalidFormat, DeviceLost, Unavailable, Refused]

	## IncompleteFrame means a stereo block has an odd sample count.
	IoError : [Closed, DeviceLost, IncompleteFrame, WrongContext]

	## A task-local stream. Cancellation or dropping the handle discards
	## pending samples and releases the output client.
	PcmStream :: { handle : EngineHost.HostHandle }.{

		## Write interleaved samples, left first for stereo. Values outside
		## -1 through 1 are clipped. Nonfinite samples become zero. A full
		## 125 ms queue parks the task until playback makes room.
		write_samples! : PcmStream, List(F32) => Try({}, IoError)
		write_samples! = |stream, samples| match AudioHost.write!(stream.handle.token(), samples) {
			0 => Ok({})
			192 => Err(IncompleteFrame)
			48 => Err(Closed)
			193 => Err(DeviceLost)
			254 => Err(WrongContext)
			_ => crash "contract: unknown PCM write result"
		}
	}

	## Open a stream for generated audio on the selected output.
	open_pcm! : PcmProps => Try(PcmStream, StreamError)
	open_pcm! = |props| {
		count = match props.channels {
			Mono => 1
			Stereo => 2
		}
		bytes = ServiceWire.put_str(ServiceWire.put_u32([], props.sample_rate).append(count), device_id(props.device))
		match AudioHost.open!(bytes) {
			[0, .. as token_bytes] => {
				token = ServiceWire.get_u64(token_bytes, 0) ?? crash "contract: missing PCM handle"
				Ok(PcmStream.({ handle: EngineHost.handle_from_box(AudioHost.boxed!(token)) }))
			}
			[194] => Err(Unavailable)
			[195] => Err(Refused)
			[192] => Err(InvalidFormat)
			[193] => Err(DeviceLost)
			[253] => Err(NotGranted)
			[254] => Err(WrongContext)
			_ => crash "contract: unknown PCM open result"
		}
	}
}

once : EngineHost.ServicePolicy
once = { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 }

control : Audio.Track, List(U8) -> Engine.Command
control = |track, payload| EngineHost.service_command({ kind: 343, payload, handles: [track.handle] })

device_id : Audio.Output -> Str
device_id = |output| match output {
	DefaultDevice => ""
	DeviceId(id) => id
}

decode_state : List(U8) -> Try(Audio.PlaybackState, _)
decode_state = |bytes| {
	status = match bytes.first() {
		Ok(0) => Stopped
		Ok(1) => Playing
		Ok(2) => Paused
		Ok(3) => Ended
		Ok(4) => DeviceLost
		Ok(5) => DecodeFailed
		_ => return Err(InvalidStatus)
	}
	position_ms = ServiceWire.get_u64(bytes, 1)?
	duration_ms = ServiceWire.get_u64(bytes, 9)?
	if bytes.len() != 17 or position_ms > duration_ms {
		return Err(InvalidTime)
	}
	Ok({ status, position_ms, duration_ms })
}

decode_waveform : List(U8) -> Try(Audio.Waveform, _)
decode_waveform = |bytes| {
	playback = decode_state(bytes.take_first(17))?
	sample_rate = ServiceWire.get_u32(bytes, 17)?
	if sample_rate < 8000 or sample_rate > 192000 or bytes.len() > 1045 {
		return Err(InvalidWaveform)
	}
	Ok({ playback, sample_rate, samples: bytes.drop_first(21) })
}

decode_devices : List(U8) -> Try(List(Audio.Device), _)
decode_devices = |bytes| {
	count = ServiceWire.get_u32(bytes, 0)?.to_u64()
	var $pos = 4.U64
	var $devices = []
	while $devices.len() < count {
		(id, next) = ServiceWire.get_str(bytes, $pos)?
		(name, end) = ServiceWire.get_str(bytes, next)?
		$devices = $devices.append({ id, name })
		$pos = end
	}
	if $pos != bytes.len() {
		return Err(ExtraBytes)
	}
	Ok($devices)
}

## A lost output device retains the track position and duration.
expect {
	bytes = ServiceWire.put_u64(ServiceWire.put_u64([4], 2_000), 8_000)
	decode_state(bytes) == Ok({ status: DeviceLost, position_ms: 2_000, duration_ms: 8_000 })
}

## A status without a position or duration is incomplete.
expect decode_state([0]) == Err(ShortOperand)

## Unknown playback states are invalid.
expect decode_state([9]) == Err(InvalidStatus)

## A position beyond the end of a track is invalid.
expect decode_state(ServiceWire.put_u64(ServiceWire.put_u64([3], 11), 10)) == Err(InvalidTime)

## Each device descriptor pairs its identifier and display name.
expect {
	bytes = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u32([], 1), "id"), "Headphones")
	decode_devices(bytes) == Ok([{ id: "id", name: "Headphones" }])
}

## An empty device list ends immediately after its count.
expect decode_devices([0, 0, 0, 0, 0]) == Err(ExtraBytes)

## The waveform follows the usual 17-byte playback header.
expect {
	header = ServiceWire.put_u64(ServiceWire.put_u64([1.U8], 50), 1000)
	bytes = ServiceWire.put_u32(header, 44100)
	decode_waveform(bytes.concat([1, 128, 255])) == Ok({ playback: { status: Playing, position_ms: 50, duration_ms: 1000 }, sample_rate: 44100, samples: [1, 128, 255] }) and
		decode_waveform(bytes.concat(List.repeat(0, 1025))) == Err(InvalidWaveform) and
			decode_waveform(ServiceWire.put_u32(header, 0)) == Err(InvalidWaveform) and decode_waveform(header) == Err(ShortOperand)
}
