app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.ReadingList
import star.Fuzz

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

## Advance both ReadingList and the reference oracle with the same action.
step_pair : Pair, ReadingList.Action -> Pair
step_pair = |pair, action| {
	actual: ReadingList.update(pair.actual, action),
	oracle: step_oracle(pair.oracle, action),
}

## Verify all ReadingList invariants against the reference oracle after a step.
check_invariants : Pair -> Try({}, Str)
check_invariants = |{ actual, oracle }| {
	entries = ReadingList.entries(actual)
	if entries.len() != oracle.order.len() or actual.count != entries.len() {
		return Err("length diverged from oracle")
	}
	var $seen = Set.empty()
	var $expected_unread = 0.U64
	var $index = 0.U64
	if actual.rows.len() > 2 * entries.len() {
		return Err("removed rows accumulated")
	}
	for item in entries {
		slot = actual.positions.get(item.title) ?? return Err("missing title index")
		if actual.rows.get(slot) != Ok(Entry(item)) {
			return Err("index points to the wrong row")
		}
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

# One byte per action lets the fuzzer shrink a failing trace by dropping steps.
check_trace : List(U8) -> Try({}, Str)
check_trace = |steps| {
	var $pair = initial_pair
	for step in steps {
		index = step.to_u64()
		title = title_pool.get((index // 3) % title_pool.len()) ?? ""
		action = match index % 3 {
			0 => Add(title)
			1 => Toggle(title.trim())
			_ => Remove(title.trim())
		}
		$pair = step_pair($pair, action)
		check_invariants($pair)?
	}
	Ok({})
}

target = Fuzz.target_with({
	name: "reading-list",
	generator: Fuzz.list(Fuzz.u8, 256),
	test: |steps| match check_trace(steps) {
		Ok({}) => Fuzz.keep
		Err(reason) => crash reason
	},
	show: |steps| Str.inspect(steps),
	examples: [
		Fuzz.example({ name: "trim and deduplicate", revision: "1", make: || [0, 3, 6, 9, 10] }),
		Fuzz.example({ name: "read remove and re-add", revision: "1", make: || [18, 19, 20, 18] }),
	],
})

## Every action preserves the reference model across repeated passes through all titles.
expect {
	var $steps = []
	var $index = 0.U64
	while $index < 250 {
		$steps = $steps.append((($index * 17) % 36).to_u8_wrap())
		$index = $index + 1
	}
	check_trace($steps) == Ok({})
}

## Adding trimmed duplicates, toggling twice, and removing every entry reaches empty.
expect {
	inputs = [" Roc ", "", "   ", "Roc", "Guide", " Guide "]
	added = inputs.fold(ReadingList.empty, |list, title| ReadingList.update(list, Add(title)))
	toggled_once = ReadingList.entries(added).fold(added, |list, item| ReadingList.update(list, Toggle(item.title)))
	toggled_twice = ReadingList.entries(toggled_once).fold(toggled_once, |list, item| ReadingList.update(list, Toggle(item.title)))
	drained = ReadingList.entries(added).fold(toggled_once, |list, item| ReadingList.update(list, Remove(item.title)))
	ReadingList.entries(added).map(|item| item.title) == ["Roc", "Guide"]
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
	ReadingList.entries(after_readd) == [{ title: "Compiler Notes", read: Bool.False }]
		and ReadingList.remaining(after_readd) == 1
}
