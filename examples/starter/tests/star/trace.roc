app [target] {
	logic: "../../logic/main.roc",
	star: platform "../../../../build/roc-star-trace/platform/main.roc",
}

# A recorded run of the reading list, run through the app's own
# `ReadingList.update` and checked against rules about its list.
#
#     roc test trace.roc
#     roc ../../cli/windows.roc -- test --validate    (in the app's folder)
#
# `queries/trace.sql` selects a capture's rows, and
# `recordings/reading-list.jsonl` holds those of one run of
# `tests/specs/reading-list.scm`.

import logic.ReadingList
import star.Fuzz
import star.Model
import "recordings/reading-list.jsonl" as reading_list : List(U8)

## What the app records of its list after a change, as `observed` in
## `src/main.roc` builds it.
Shown : { count : U64, unread : U64, titles : List(Str) }

## A record of the run: an action a handler applied, the list the app then
## showed, the end of a turn, and the record that ends the run.
Event : [Did(ReadingList.Action), Showed(Shown), TurnEnded, Ended]

## The list the actions so far make, the list the app last showed, and
## whether the run has ended.
State : { list : ReadingList.Model, shown : Shown, ended : Bool }

shown_of : ReadingList.Model -> Shown
shown_of = |list| {
	count: list.count,
	unread: ReadingList.remaining(list),
	titles: ReadingList.entries(list).map(|item| item.title),
}

## The app's `update` is the machine's step for an action.
step : State, Event -> State
step = |state, event| match event {
	Did(action) => { ..state, list: ReadingList.update(state.list, action) }
	Showed(shown) => { ..state, shown }
	TurnEnded => state
	Ended => { ..state, ended: Bool.True }
}

unique : List(Str) -> Bool
unique = |titles| titles.len() == Set.from_list(titles).len()

rules : List(Model.Rule(State, Event, Bool))
rules = [
	Model.step_always(
		"the app shows the list its actions make",
		|{ before, event, after: _ }| match event {
			Showed(shown) => shown == shown_of(before.list)
			_ => Bool.True
		},
	),
	Model.step_always(
		"a turn ends with the current list shown",
		|{ before, event, after: _ }| event != TurnEnded or before.shown == shown_of(before.list),
	),
	Model.always(
		"titles are trimmed, present and unique",
		|state| {
			titles = shown_of(state.list).titles
			unique(titles) and titles.all(|title| !title.is_empty() and title == title.trim())
		},
	),
	Model.always("no more titles are unread than are listed", |state| ReadingList.remaining(state.list) <= state.list.count),
	Model.step_always(
		"adding never removes a title",
		|{ before, event, after }| match event {
			Did(Add(_)) => shown_of(before.list).titles.all(|title| shown_of(after.list).titles.contains(title))
			_ => Bool.True
		},
	),
	Model.step_sometimes(
		"an action changes nothing",
		|{ before, event, after }| match event {
			Did(_) => after.list == before.list
			_ => Bool.False
		},
	),
	Model.step_sometimes("a title is removed", |{ before, event: _, after }| after.list.count < before.list.count),
	Model.sometimes("every title is read", |state| state.list.count > 0 and ReadingList.remaining(state.list) == 0),
]

## A small world for a search: two titles, one of them padded. The app
## shows its list after each action and then ends the turn.
machine : Model.Machine(State, Event)
machine = {
	init: { list: ReadingList.empty, shown: shown_of(ReadingList.empty), ended: Bool.False },
	enabled: |state| if state.ended {
		[]
	} else if state.shown != shown_of(state.list) {
		[Showed(shown_of(state.list))]
	} else {
		[Did(Add(" a ")), Did(Add("b")), Did(Toggle("a")), Did(Remove("a")), Did(Remove("b")), TurnEnded, Ended]
	},
	step,
	rules,
}

## Every run of the small world.
expect Model.check(machine, { depth: 30 }).verdict == Holds(Exhausted)

## The columns `queries/trace.sql` selects. `value` is an app record's
## payload: the app's value as the JSON `Trace.event` made of it.
Row : { seq : U64, scope : Str, name : Str, value : Try(Str, [Null]), payloads : Str, lost : U64 }

## A capture's rows as events. A record under a name this build does not
## write is an error, and so is a capture without the app's values: a rule
## cannot be trusted over a run it half read.
decode : List(U8) -> Try(List(Event), Str)
decode = |bytes| {
	rows : List(Row)
	rows = Model.json_lines(bytes)?
	Model.none_lost(rows, |row| row.lost)?
	match rows.find_first(|row| row.payloads != "full") {
		Ok(row) => {
			return Err("the capture kept payloads as `${row.payloads}`, and the app's values are needed: record it with --host-observe-payloads=full")
		}
		Err(_) => {}
	}
	rows.map_try(
		|row| match (row.scope, row.name, row.value) {
			("app", "reading_list.action", Ok(value)) => Model.json_text(value).map_ok(|action| Did(action)).map_err(|problem| "row ${row.seq.to_str()}: not an action: ${problem}")
			("app", "reading_list.changed", Ok(value)) => Model.json_text(value).map_ok(|shown| Showed(shown)).map_err(|problem| "row ${row.seq.to_str()}: not a list: ${problem}")
			("host", "turn", _) => Ok(TurnEnded)
			("host", "run.end", _) => Ok(Ended)
			_ => Err("row ${row.seq.to_str()}: not a record this build knows: ${row.scope} ${row.name}")
		},
	)
}

## `update` takes any action in any state, so only the end of the run is
## refused more records. A run is finished by the host's end record.
checks = {
	allows: |state, _| if (state.ended) Err("the run had already ended") else Ok({}),
	finished: |state| state.ended,
}

## A short run pinned as events: a padded title is shown trimmed.
expect Model.check_trace(machine, checks, [Did(Add(" a ")), Showed({ count: 1, unread: 1, titles: ["a"] }), TurnEnded, Ended]).is_accepted()

## An app that showed the title as typed breaks the first rule by name.
expect Model.check_trace(machine, checks, [Did(Add(" a ")), Showed({ count: 1, unread: 1, titles: [" a "] }), TurnEnded, Ended]) == Violated({
	rule: "the app shows the list its actions make",
	at: 1,
	event: Showed({ count: 1, unread: 1, titles: [" a "] }),
	before: { list: ReadingList.update(ReadingList.empty, Add("a")), shown: shown_of(ReadingList.empty), ended: Bool.False },
	after: { list: ReadingList.update(ReadingList.empty, Add("a")), shown: { count: 1, unread: 1, titles: [" a "] }, ended: Bool.False },
})

## An app that changed its list and showed nothing breaks the second.
expect match Model.check_trace(machine, checks, [Did(Add("a")), TurnEnded, Ended]) {
	Violated({ rule: "a turn ends with the current list shown", at: 1, .. }) => Bool.True
	_ => Bool.False
}

## The recorded run of `tests/specs/reading-list.scm` is accepted. It ends
## with one unread title and never has every title read.
verdict : Model.Machine(State, Event) -> Try(Model.TraceVerdict(State, Event), Str)
verdict = |checked| Ok(Model.check_trace(checked, checks, decode(reading_list)?))

expect verdict(machine) == Ok(
	Accepted({
		state: { list: [Add("API guide")].fold(ReadingList.empty, ReadingList.update), shown: { count: 1, unread: 1, titles: ["API guide"] }, ended: Bool.True },
		reached: ["an action changes nothing", "a title is removed"],
		unreached: ["every title is read"],
	}),
)

## The same recording against an `update` that keeps a title as typed: the
## spec adds a padded title, and the rule names the record that shows it
## trimmed.
untrimmed : Model.Machine(State, Event)
untrimmed = {
	..machine,
	step: |state, event| match event {
		Did(Add(raw)) => { ..state, list: ReadingList.update(state.list, Add("${raw}.")) }
		_ => step(state, event)
	},
}

expect match verdict(untrimmed) {
	Ok(Violated({ rule: "the app shows the list its actions make", at: 4, event: Showed({ count: 1, unread: 1, titles: ["Roc guide"] }), .. })) => Bool.True
	_ => Bool.False
}

target = Model.trace_target({
	name: "reading list",
	machine,
	decode,
	allows: checks.allows,
	finished: checks.finished,
	examples: [Fuzz.saved({ name: "the reading-list spec", revision: "1", bytes: reading_list })],
})
