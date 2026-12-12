app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.Player
import logic.Transport
import star.Fuzz

verify : U64 -> Fuzz.Outcome
verify = |seed| {
	frequency = (seed % 19_981).to_i32_wrap() + 20
	wave = match seed % 3 {
		0 => Sine
		1 => Triangle
		_ => Square
	}
	block = Player.block({ frequency, wave }, seed)
	if block.phase != ((seed % 48000) + 480 * frequency.to_u64_wrap()) % 48000 or block.samples.len() != 480 {
		crash "a synthesis block skipped a sample or lost phase"
	}
	for value in block.samples {
		if !(value >= -0.081 and value <= 0.081) {
			crash "invalid or overdriven tone"
		}
	}
	bands = Player.bands(block.samples.map(|sample| (128 + sample * 127).to_u8_wrap()), 48000)
	for amplitude in [bands.bass, bands.middle, bands.treble] {
		if !(amplitude >= 0 and amplitude <= 1) {
			crash "invalid music visualization intensity"
		}
	}
	step = (seed % 1000).to_i32_wrap()
	if Transport.seek(step, seed) > Transport.seek(step + 1, seed) or Transport.seek(step + 1, seed) > seed {
		crash "non-monotone or out-of-bounds seek"
	}
	count = 1 + seed % 256
	index = (seed // 256) % count
	match Player.step({ index, count }, Next) {
		Select(next) => if Player.step({ index: next, count }, Previous) != Select(index) {
			crash "skipping and going back changed queue position"
		}
		Finish => crash "manual skip stopped a nonempty queue"
	}

	## One clock serves both kinds of media. Include ticks beyond either end.
	tick = ((seed // 17) % 1201).to_i32_wrap() - 100
	position = Transport.seek(tick, seed)
	if position > seed or position > Transport.seek(tick + 1, seed) {
		crash "seek left the clip or moved backwards"
	}
	actual = Transport.progress({ position_ms: position, duration_ms: seed })
	if seed >= 1000 and actual != tick.max(0).min(1000) {
		crash "seek did not round-trip"
	}
	now = { position_ms: seed // 17, duration_ms: seed }
	if Transport.scrub(now, Transport.progress(now)) != Stay {
		crash "the seek bar changed position without a change in tick"
	}
	Fuzz.keep
}

target = Fuzz.target_with({
	name: "media-player",
	generator: Fuzz.u64,
	test: verify,
	show: U64.to_str,
	examples: [
		Fuzz.example({ name: "zero", revision: "1", make: || 0 }),
		Fuzz.example({ name: "ten seconds", revision: "1", make: || 10_000 }),
		Fuzz.example({ name: "phase boundary", revision: "1", make: || 47_999 }),
		Fuzz.example({ name: "maximum", revision: "1", make: || U64.highest }),
	],
})
