app [target] { logic: "../../logic/main.roc", star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst" }

import logic.Transport
import star.Fuzz

## The seek bar cannot leave the clip, move backwards on an increasing
## tick, or jump to a different tick on a clip of at least a second.
test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	duration = bytes.take_first(8).fold(0.U64, |value, byte| value * 256 + byte.to_u64())
	tick = bytes.drop_first(8).take_first(2).fold(0.I32, |value, byte| value * 256 + byte.to_i32()) % 1201 - 100
	position = Transport.seek(tick, duration)
	if position > duration or position > Transport.seek(tick + 1, duration) {
		crash "seek left the clip or moved backwards"
	}
	actual = Transport.progress({ position_ms: position, duration_ms: duration })
	if duration >= 1000 and actual != tick.max(0).min(1000) {
		crash "seek did not round-trip"
	}
	Fuzz.keep
}

target = Fuzz.target_with({
	examples: [
		Fuzz.example({ name: "empty", revision: "1", make: || [] }),
		Fuzz.example({ name: "ten seconds", revision: "1", make: || [0, 0, 0, 0, 0, 0, 39, 16, 2, 88] }),
		Fuzz.example({ name: "maximum duration", revision: "1", make: || List.repeat(255, 8).concat([4, 76]) }),
	],
	name: "video-seek",
	generator: Fuzz.bytes,
	test,
	show: |bytes| Str.inspect(bytes),
})
