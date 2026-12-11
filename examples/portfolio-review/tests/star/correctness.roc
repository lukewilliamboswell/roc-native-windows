app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import logic.Portfolio
import star.Fuzz

test : U64 -> Fuzz.Outcome
test = |seed| {
	weight = (seed % 101).to_i32_wrap()
	threshold = ((seed // 101) % 101).to_i32_wrap()
	var $seen = Set.empty()
	for filter in ["now", "prepare", "quick", "wait"] {
		ranking = Portfolio.ranked({ weight, threshold, filter })
		var $previous = 10000.I32
		for p in ranking {
			if $seen.contains(p.key) {
				crash "a project appeared twice"
			}
			$seen = $seen.insert(p.key)
			# Independent linear interpolation anchored at the readiness endpoint.
			score = p.readiness * 100 + weight * (p.impact - p.readiness)
			if score > $previous or score != Portfolio.score(p, weight) {
				crash "unexpected weighted order"
			}
			$previous = score
			if (p.impact >= threshold) != ["now", "prepare"].contains(filter) or (p.readiness >= threshold) != ["now", "quick"].contains(filter) {
				crash "incorrect quadrant"
			}
		}
	}
	if $seen.len() != Portfolio.proposals.len() {
		crash "a project was lost"
	}
	Fuzz.keep
}

target = Fuzz.target_with({
	name: "portfolio-priorities",
	generator: Fuzz.u64,
	test,
	show: Str.inspect,
	examples: [
		Fuzz.example({ name: "all-ready", revision: "1", make: || 0 }),
		Fuzz.example({ name: "full-impact", revision: "1", make: || 10200 }),
		Fuzz.example({ name: "boundary", revision: "1", make: || 6615 }),
	],
})
