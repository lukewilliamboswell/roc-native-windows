## Translate a media position to and from a 1000-step seek bar.
## Use a wide product so long recordings keep their final tick.
Transport := [].{
	progress : { position_ms : U64, duration_ms : U64 } -> I32
	progress = |{ position_ms, duration_ms }| {
		if duration_ms == 0 {
			return 0
		}
		(position_ms.min(duration_ms).to_u128() * 1000 // duration_ms.to_u128()).to_i32_wrap()
	}

	seek : I32, U64 -> U64
	seek = |tick, duration_ms| {
		product = tick.max(0).min(1000).to_u128_wrap() * duration_ms.to_u128()
		((product + 999) // 1000).to_u64_wrap()
	}

	## Display elapsed time to a tenth of a second. Keep the hour field
	## for a long clip, including its opening moments.
	clock : U64, U64 -> Str
	clock = |ms, duration| {
		minutes = ms // 60000
		seconds = ms // 1000 % 60
		prefix = if (duration >= 3600000 or minutes >= 60) "${(minutes // 60).to_str()}:" else ""
		"${prefix}${pad(minutes % 60)}:${pad(seconds)}.${(ms // 100 % 10).to_str()}"
	}
}

pad : U64 -> Str
pad = |value| if (value < 10) "0${value.to_str()}" else value.to_str()

## Both endpoints and values outside the slider clamp to the media bounds.
expect [-1, 0, 250, 1000, 1001].map(|tick| Transport.seek(tick, 9001)) == [0, 0, 2251, 9001, 9001]

## An empty source has a well-defined progress indicator.
expect Transport.progress({ position_ms: 33, duration_ms: 0 }) == 0

## The display keeps subsecond precision across minute and hour boundaries.
expect [59999, 60000, 3600099].map(|ms| Transport.clock(ms, 3601000)) == ["0:00:59.9", "0:01:00.0", "1:00:00.0"]
