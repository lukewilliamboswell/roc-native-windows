## Queue navigation, time labels and 48 kHz synthesis.
Player := [].{

	## Split the mono preview with two low-pass filters at 180 Hz and
	## 2.4 kHz. Average the magnitude in each band and compress the range.
	Bands : { bass : F32, middle : F32, treble : F32 }

	bands : List(U8), U32 -> Bands
	bands = |samples, rate| {
		slow = 1131.F32 / (rate.to_f32() + 1131)
		fast = 15080.F32 / (rate.to_f32() + 15080)
		var $low = 0.F32
		var $wide = 0.F32
		var $bass = 0.F32
		var $middle = 0.F32
		var $treble = 0.F32
		for sample in samples {
			x = (sample.to_f32() - 128) / 128
			$low = $low + slow * (x - $low)
			$wide = $wide + fast * (x - $wide)
			$bass = $bass + $low.abs()
			$middle = $middle + ($wide - $low).abs()
			$treble = $treble + (x - $wide).abs()
		}
		n = samples.len().max(1).to_f32()
		level = |sum| sum / (sum + 0.09 * n)
		{ bass: level($bass), middle: level($middle), treble: level($treble) }
	}

	## Ended stops at the final item. Manual skips wrap the queue.
	Step : [Next, Previous, Ended]

	step : { index : U64, count : U64 }, Step -> [Select(U64), Finish]
	step = |{ index, count }, action| {
		if index >= count {
			return Finish
		}
		match action {
			Previous => Select(
				if index == 0 {
					count - 1
				} else {
					index - 1
				},
			)
			Next => Select((index + 1) % count)
			Ended => if index + 1 == count {
				Finish
			} else {
				Select(index + 1)
			}
		}
	}

	## The slider has 1,000 steps. Split the product to avoid overflow.
	seek : U64, I32 -> U64
	seek = |duration, slider| {
		portion = slider.max(0).min(1000).to_u64_wrap()
		(duration // 1000) * portion + (duration % 1000) * portion // 1000
	}

	clock : U64 -> Str
	clock = |milliseconds| {
		seconds = (milliseconds // 1000) % 60
		pad = if seconds < 10 {
			"0"
		} else {
			""
		}
		"${(milliseconds // 60000).to_str()}:${pad}${seconds.to_str()}"
	}

	supported : Str -> Bool
	supported = |name| {
		lower = Str.from_utf8_lossy(name.to_utf8().map(|b| if (b >= 'A' and b <= 'Z') b + 32 else b))
		[".wav", ".mp3", ".flac", ".aac", ".m4a", ".wma", ".ogg"].any(|suffix| lower.ends_with(suffix))
	}

	Wave : [Sine, Triangle, Square]

	## Phase is expressed in 1/48,000 of a cycle. Keeping it integral
	## avoids drift and keeps consecutive blocks continuous.
	Tone : { frequency : I32, wave : Wave }

	block : Tone, U64 -> { samples : List(F32), phase : U64 }
	block = |tone, phase| {
		increment = tone.frequency.max(20).min(20000).to_u64_wrap()
		var $phase = phase % 48000
		var $samples = List.with_capacity(480)
		while $samples.len() < 480 {
			p = $phase.to_f32() / 48000.0
			value = match tone.wave {
				Sine => (p * 6.2831855).sin()
				Triangle => 1.0 - 4.0 * (p - 0.5).abs()
				Square => if p < 0.5 {
					1.0
				} else {
					-1.0
				}
			}
			$samples = $samples.append(value * 0.08)
			$phase = ($phase + increment) % 48000
		}
		{ samples: $samples, phase: $phase }
	}
}

## An empty queue has no previous track.
expect Player.step({ index: 0, count: 0 }, Previous) == Finish

## Previous wraps from the first track to the last.
expect Player.step({ index: 0, count: 3 }, Previous) == Select(2)

## Next wraps from the last track to the first.
expect Player.step({ index: 2, count: 3 }, Next) == Select(0)

## Automatic playback stops after the final track.
expect Player.step({ index: 2, count: 3 }, Ended) == Finish

## Playback advances to the next track when a song ends.
expect Player.step({ index: 1, count: 3 }, Ended) == Select(2)

## Seeking halfway rounds down to a whole millisecond.
expect Player.seek(10_001, 500) == 5_000

## Seeking past the end clamps without overflowing the duration.
expect Player.seek(U64.highest, 1001) == U64.highest

## Dragging left of the slider starts at zero.
expect Player.seek(12000, -1) == 0

## The clock counts total minutes and pads seconds.
expect Player.clock(3_661_234) == "61:01"

## Only the final extension determines whether a track appears.
expect Player.supported("Test.FLAC") and !Player.supported("song.mp3.txt")

## Consecutive ten-millisecond blocks retain the phase of the oscillator.
expect {
	first = Player.block({ frequency: 440, wave: Sine }, 0)
	second = Player.block({ frequency: 440, wave: Sine }, first.phase)
	first.samples.len() == 480 and first.phase == 19_200 and second.phase == 38_400
}

## Silence stays dark. Slow and alternating signals light different bands.
expect Player.bands([], 48000) == Player.bands(List.repeat(128, 512), 48000)
expect {
	low = Player.bands(List.repeat(230, 1024), 44100)
	high = Player.bands(List.repeat([32.U8, 224], 512).join(), 44100)
	low.bass > low.middle and low.middle > low.treble and high.treble > high.middle and high.middle > high.bass
}
