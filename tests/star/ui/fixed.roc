app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import star.Fuzz
import star.Star
import BuilderCost

target = Star.suite([
	Fuzz.target_with!({
		name: "builder-cost",
		# A case has room for 512 measurements, so each judges a part of the builders.
		generator: Fuzz.u64_in(0, parts - 1),
		test!: |part| {
			missing = BuilderCost.missing(BuilderCost.builders)
			if !missing.is_empty() {
				crash "Add a case to BuilderCost.builders for ${Str.join_with(missing, ", ")}."
			}
			over = BuilderCost.over!(part_of(BuilderCost.builders, part)).concat(BuilderCost.over_changed!(part_of(BuilderCost.changes, part)))
			if (over.is_empty()) Fuzz.keep else crash "A builder costs more than it may.\n${Str.join_with(over, "\n")}"
		},
		show: Str.inspect,
		examples: [0.U64, 1].map(|part| Fuzz.example({ name: "part ${part.to_str()}", revision: "2", make: || part })),
	}),
])

parts : U64
parts = 2

## Every other builder, from the first or the second.
part_of : List(a), U64 -> List(a)
part_of = |all, part| all.map_with_index(|one, at| if (at % parts == part) [one] else []).join()
