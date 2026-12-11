app [suite] {
	logic: "../../logic/main.roc",
	star: platform "./harness/main.roc",
}

import logic.ReadingList
import star.Star

## State-machine correctness suite exported for `tests/star/`.
suite : Star.Suite
suite = {
	name: "reading-list-correctness",
	kind: Correctness,
	cases: [
		{ name: "state-machine-oracle", iterations: 250 },
		{ name: "whitespace-and-duplicates", iterations: 64 },
		{ name: "toggle-and-remove-roundtrip", iterations: 64 },
	],
}

## Independent reference model tracking ordered unique titles and read states.
Oracle : { order : List(Str), read_map : Dict(Str, Bool) }

## Paired state holding both the system under test and the reference oracle.
Pair : { actual : ReadingList.Model, oracle : Oracle }

## Initial paired state for the ReadingList state-machine oracle.
initial_pair : Pair
initial_pair = {
	actual: ReadingList.empty,
	oracle: { order: [], read_map: Dict.empty() },
}

## Apply a ReadingList action to the independent reference oracle.
step_oracle : Oracle, ReadingList.Action -> Oracle
step_oracle = |oracle, action|
	match action {
		Add(raw) => {
			title = raw.trim()
			if title.is_empty() or oracle.read_map.contains(title) {
				oracle
			} else {
				{
					order: oracle.order.append(title),
					read_map: oracle.read_map.insert(title, Bool.False),
				}
			}
		}
		Toggle(title) =>
			match oracle.read_map.get(title) {
				Ok(is_read) => { ..oracle, read_map: oracle.read_map.insert(title, !is_read) }
				Err(_) => oracle
			}
		Remove(title) =>
			if oracle.read_map.contains(title) {
				{
					order: oracle.order.drop_if(|entry| entry == title),
					read_map: oracle.read_map.remove(title),
				}
			} else {
				oracle
			}
	}

## Candidate titles covering empty, whitespace-padded, punctuation, and normal entries.
title_pool : List(Str)
title_pool = [
	"",
	"   ",
	"  Roc Guide  ",
	"Roc Guide",
	"Design Systems",
	"  Design Systems\t",
	"Fluent 2 Tokens",
	"Win32 Layout",
	"State Machines",
	"Unicode — Καλημέρα",
	"Notes (2026)",
	"  Short  ",
]

## Generate a deterministic ReadingList action that exercises both existing
## entries and boundary titles from `title_pool`.
choose_action : Star.Rng, Pair -> (Star.Rng, ReadingList.Action)
choose_action = |rng, pair| {
	(rng1, kind) = Star.next_bound(rng, 5)
	(rng2, pool_idx) = Star.next_bound(rng1, title_pool.len())
	pool_title = title_pool.get(pool_idx) ?? "Roc Guide"
	if kind <= 1 {
		(rng2, Add(pool_title))
	} else if kind <= 3 {
		if pair.actual.is_empty() {
			(rng2, Toggle(pool_title))
		} else {
			(rng3, row_idx) = Star.next_bound(rng2, pair.actual.len())
			chosen = (pair.actual.get(row_idx).map_ok(|item| item.title)) ?? pool_title
			(rng3, Toggle(chosen))
		}
	} else if pair.actual.is_empty() {
		(rng2, Remove(pool_title))
	} else {
		(rng3, row_idx) = Star.next_bound(rng2, pair.actual.len())
		chosen = (pair.actual.get(row_idx).map_ok(|item| item.title)) ?? pool_title
		(rng3, Remove(chosen))
	}
}

## Advance both ReadingList and the reference oracle with the same action.
step_pair : Pair, ReadingList.Action -> Pair
step_pair = |pair, action| {
	actual: ReadingList.update(pair.actual, action),
	oracle: step_oracle(pair.oracle, action),
}

## Verify all ReadingList invariants against the reference oracle after a step.
check_invariants : Pair -> Try({}, Str)
check_invariants = |{ actual, oracle }| {
	if actual.len() != oracle.order.len() {
		return Err("length diverged from oracle")
	}
	var $seen = Set.empty()
	var $expected_unread = 0.U64
	var $index = 0.U64
	for item in actual {
		if item.title.is_empty() or item.title != item.title.trim() {
			return Err("stored title was blank or untrimmed: ${item.title}")
		}
		if $seen.contains(item.title) {
			return Err("duplicate title stored: ${item.title}")
		}
		$seen = $seen.insert(item.title)
		expected_title = oracle.order.get($index) ?? ""
		if item.title != expected_title {
			return Err("title order diverged at index ${$index.to_str()}")
		}
		expected_read = oracle.read_map.get(item.title) ?? Bool.False
		if item.read != expected_read {
			return Err("read flag diverged for ${item.title}")
		}
		if !expected_read {
			$expected_unread = $expected_unread + 1
		}
		$index = $index + 1
	}
	if ReadingList.remaining(actual) != $expected_unread {
		return Err("remaining count diverged from unread items")
	}
	Ok({})
}

## Run a seeded state-machine trace of `steps` transitions against the oracle.
run_trace : U64, U64 -> Star.TraceResult
run_trace = |seed, steps|
	Star.run_state_machine({
		seed,
		steps,
		initial: initial_pair,
		choose_action,
		step: step_pair,
		check: check_invariants,
	})

## Seeded 250-step state-machine traces preserve all ReadingList invariants.
expect run_trace(1, 250) == Passed({ steps: 250 })

## Independent seeds exercise different interleavings of Add, Toggle, and Remove.
expect run_trace(42, 250) == Passed({ steps: 250 }) and run_trace(9001, 250) == Passed({ steps: 250 })

## Adding trimmed duplicates, toggling twice, and removing every entry reaches empty.
expect {
	inputs = [" Roc ", "", "   ", "Roc", "Guide", " Guide "]
	added = inputs.fold(ReadingList.empty, |list, title| ReadingList.update(list, Add(title)))
	toggled_once = added.fold(added, |list, item| ReadingList.update(list, Toggle(item.title)))
	toggled_twice = toggled_once.fold(toggled_once, |list, item| ReadingList.update(list, Toggle(item.title)))
	drained = added.fold(toggled_once, |list, item| ReadingList.update(list, Remove(item.title)))
	added.map(|item| item.title) == ["Roc", "Guide"]
		and ReadingList.remaining(added) == 2
		and ReadingList.remaining(toggled_once) == 0
		and ReadingList.remaining(toggled_twice) == 2
		and drained == ReadingList.empty
}

## Re-adding a previously read and removed title resets its read flag to False.
expect {
	after_add = ReadingList.update(ReadingList.empty, Add("Compiler Notes"))
	after_read = ReadingList.update(after_add, Toggle("Compiler Notes"))
	after_remove = ReadingList.update(after_read, Remove("Compiler Notes"))
	after_readd = ReadingList.update(after_remove, Add("Compiler Notes"))
	after_readd == [{ title: "Compiler Notes", read: Bool.False }]
		and ReadingList.remaining(after_readd) == 1
}
