app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.Studio
import star.Fuzz

check : I32 -> Fuzz.Outcome
check = |value| {
	result = Studio.uniforms({ speed: value, gloss: value, hue: value })
	if result.speed < 0 or result.speed > 2 or result.gloss < 0 or result.gloss > 1 or result.hue != result.gloss {
		crash "Slider escaped its uniform range"
	}
	if value >= 0 and value <= 100 and result.speed != value.to_f32() / 50.0 {
		crash "Speed scale changed"
	}
	Fuzz.keep
}

target = Fuzz.target_with({
	name: "studio-uniforms",
	generator: Fuzz.i32,
	test: check,
	show: |value| value.to_str(),
	examples: [
		Fuzz.example({ name: "negative", revision: "1", make: || I32.lowest }),
		Fuzz.example({ name: "midpoint", revision: "1", make: || 50 }),
		Fuzz.example({ name: "upper-bound", revision: "1", make: || I32.highest }),
	],
})
