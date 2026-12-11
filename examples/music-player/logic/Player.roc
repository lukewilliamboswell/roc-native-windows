## Queue navigation, time labels and 48 kHz synthesis.
Player := [].{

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

expect Player.step({ index: 0, count: 0 }, Previous) == Finish
expect Player.step({ index: 0, count: 3 }, Previous) == Select(2)
expect Player.step({ index: 2, count: 3 }, Next) == Select(0)
expect Player.step({ index: 2, count: 3 }, Ended) == Finish
expect Player.step({ index: 1, count: 3 }, Ended) == Select(2)
expect Player.seek(10_001, 500) == 5_000
expect Player.seek(U64.highest, 1001) == U64.highest
expect Player.seek(12000, -1) == 0
expect Player.clock(3_661_234) == "61:01"
expect Player.supported("Test.FLAC") and !Player.supported("song.mp3.txt")
expect {
	first = Player.block({ frequency: 440, wave: Sine }, 0)
	second = Player.block({ frequency: 440, wave: Sine }, first.phase)
	first.samples.len() == 480 and first.phase == 19_200 and second.phase == 38_400
}
