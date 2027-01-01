app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import star.Fuzz
import star.Star
import TeaBuilderCost

target = Star.suite([
	Fuzz.target_with!({
		name: "tea-builder-cost",
		# A case has room for 512 measurements, so each judges a part of the builders.
		generator: Fuzz.u64_in(0, parts - 1),
		test!: |part| {
			missing = TeaBuilderCost.missing(TeaBuilderCost.builders)
			if !missing.is_empty() {
				crash "Add a case to TeaBuilderCost.builders for ${Str.join_with(missing, ", ")}."
			}
			over = TeaBuilderCost.over!(part_of(TeaBuilderCost.builders, part)).concat(TeaBuilderCost.over_diff!(part_of(TeaBuilderCost.diffs, part)))
			if (over.is_empty()) Fuzz.keep else crash "A builder costs more than it may.\n${Str.join_with(over, "\n")}"
		},
		show: Str.inspect,
		examples: [0.U64, 1].map(|part| Fuzz.example({ name: "part ${part.to_str()}", revision: "1", make: || part })),
	}),
])

parts : U64
parts = 2

## Every other builder, from the first or the second.
part_of : List(a), U64 -> List(a)
part_of = |all, part| all.map_with_index(|one, at| if (at % parts == part) [one] else []).join()
