app [target] {
	logic: "../../logic/main.roc",
	plots: "../../../../platform/PlotTests.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import logic.Portfolio
import plots.MarkIds
import plots.PlotProjection
import star.Fuzz

## Alternate regular and forced hash collisions. Shuffle repeated business keys.
## An ID may move between positions only if the business key stays the same.
preserves_identity : U64 -> Bool
preserves_identity = |seed| {
	var $items = ["Aa", "B@", "Aa", "東京"]
	var $draw = seed.to_u32_wrap().to_u64()
	for i in 0.U64..<(seed % 13) {
		name = if (i % 3 == 0) "item-${($draw % 17).to_str()}" else "mark-${i.to_str()}"
		$items = $items.append(name)
		$draw = next($draw)
	}
	var $permuted = $items
	var $n = $items.len()
	while $n > 1 {
		$draw = next($draw)
		j = $draw % $n
		$n = $n - 1
		left = $permuted.get(j) ?? crash "generated permutation index"
		right = $permuted.get($n) ?? crash "last permutation index"
		$permuted = $permuted.set(j, right) ?? crash "left swap"
		$permuted = $permuted.set($n, left) ?? crash "right swap"
	}
	base = seed.to_u32_wrap()
	ids = |keys| MarkIds.assign(
		keys,
		{
			bucket: |key| if seed % 2 == 1 {
				key.to_utf8().fold(base, |hash, byte| (hash.to_u64() * 37 + byte.to_u64()).to_u32_wrap())
			} else match key {
				"Aa" | "B@" => base
				"東京" => (base.to_u64() + 2654435761).to_u32_wrap()
				_ => (base.to_u64() + key.to_utf8().len() % 4).to_u32_wrap()
			},
			same: |a, b| a == b,
			identity: |key| key,
		},
	)
	original = ids($items)
	shuffled = ids($permuted)
	if Set.from_list(original).len() != $items.len() or Set.from_list(shuffled).len() != $items.len() {
		return Bool.False
	}
	var $keys = Dict.empty()
	for i in 0.U64..<$items.len() {
		id = original.get(i) ?? crash "missing original ID"
		key = $items.get(i) ?? crash "missing generated key"
		$keys = $keys.insert(id, key)
	}
	for i in 0.U64..<$permuted.len() {
		id = shuffled.get(i) ?? crash "missing permuted ID"
		key = $permuted.get(i) ?? crash "missing permuted key"
		if $keys.get(id) != Ok(key) {
			return Bool.False
		}
	}
	Bool.True
}

## Advance a 32-bit shuffle state with a wider intermediate.
next : U64 -> U64
next = |value| (value * 1664525 + 1013904223).to_u32_wrap().to_u64()

expect preserves_identity(0) and preserves_identity(1) and preserves_identity(U64.highest)

## The integer coordinate is the oracle for both a narrow interval near
## 2^50 and a domain so wide that subtracting its endpoints overflows.
projects : U64 -> Bool
projects = |seed| {
	n = (seed % 2049).to_i64_wrap() - 1024
	expected = n.to_f32()
	origin = 1125899906842624.0.F64
	local : PlotProjection.Scale
	local = { low: origin - 1024, high: origin + 1024, start: -1024, end: 1024 }
	extreme = { ..local, low: -1.0e308, high: 1.0e308 }
	value = (n.to_f64() / 1024) * 1.0e308
	PlotProjection.project(local, origin + n.to_f64()) == expected
		and PlotProjection.project(extreme, value) == expected
		and PlotProjection.project({ ..extreme, start: 1024, end: -1024 }, value) == 0 - expected
		and PlotProjection.project({ ..local, high: local.low }, local.low) == 0
		and PlotProjection.project(local, origin + 2048) == 1024
}

expect projects(0) and projects(1024) and projects(2048) and projects(U64.highest)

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
	if !preserves_identity(seed) {
		crash "permutation reassigned a mark or lost a duplicate"
	}
	if !projects(seed) {
		crash "projection differs from integer coordinate"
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
		Fuzz.example({ name: "maximum", revision: "1", make: || U64.highest }),
	],
})
