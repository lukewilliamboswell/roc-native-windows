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
# `queries/trace.sql` selects a capture's rows, and each file under
# `recordings/` is one run as `validate` saved it: runs of two specs in
# `tests/specs/`, and three of the app used by hand.

import logic.ReadingList
import star.Fuzz
import star.Model
import "recordings/reading-list.recording" as reading_list : List(U8)
import "recordings/toast-empty-state.recording" as toast_empty_state : List(U8)
import "recordings/live.recording" as live : List(U8)
import "recordings/live-hashed.recording" as live_hashed : List(U8)
import "recordings/live-none.recording" as live_none : List(U8)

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
## payload, the app's value as the JSON `Trace.event` made of it, and NULL
## on the host's rows.
Row : { seq : U64, scope : Str, name : Str, value : Try(Str, [Null]) }

## A recording's rows as events. A record under a name this build does not
## write is an error, and so is a value that is not of the app's own type:
## a rule cannot be trusted over a run it half read.
decode : { meta : Dict(Str, Str), rows : List(Row) } -> Try(List(Event), Str)
decode = |{ meta: _, rows }| Model.map_rows(
	rows,
	|row| match (row.scope, row.name, row.value) {
		("app", "reading_list.action", Ok(value)) => {
			action : Try(ReadingList.Action, [InvalidJson(Str)])
			action = Json.parse(value)
			action.map_ok(|did| Did(did)).map_err(|_| "record ${row.seq.to_str()} is not an action this build knows: ${value}")
		}
		("app", "reading_list.changed", Ok(value)) => {
			shown : Try(Shown, [InvalidJson(Str)])
			shown = Json.parse(value)
			shown.map_ok(|list| Showed(list)).map_err(|_| "record ${row.seq.to_str()} is not a list this build knows: ${value}")
		}
		("host", "turn", _) => Ok(TurnEnded)
		("host", "run.end", _) => Ok(Ended)
		_ => Err("record ${row.seq.to_str()} is not a record this build knows: ${row.scope} ${row.name}")
	},
)

expect decode({ meta: Dict.empty(), rows: [{ seq: 7, scope: "app", name: "reading_list.action", value: Ok("{\"Add\":\"Roc guide\"}") }] }) == Ok([Did(Add("Roc guide"))])
expect decode({ meta: Dict.empty(), rows: [{ seq: 7, scope: "app", name: "reading_list.action", value: Ok("{\"Archive\":\"Roc guide\"}") }] }) == Err("row 1: record 7 is not an action this build knows: {\"Archive\":\"Roc guide\"}")

## `update` takes any action in any state, so only the end of the run is
## refused more records. A run is finished by the host's end record.
checks = {
	allows: |state, _| if (state.ended) Err("the run had already ended") else Ok({}),
	finished: |state| state.ended,
}

## What a recording is checked with.
##
## `needs` lists what the machine depends on. It reads the app's values, in
## the encoding `decode` reads: a run recorded with `hashed` payloads holds
## a hash where each value was, and one recorded with `none` holds nothing.
## And it reads the host's turn ends and end record under the names trace
## version 2 gives them: under other names the query would select no turn,
## and the rule about a turn's end would hold of a run that broke it. App
## records, turn ends and the end record are written at both trace levels,
## and the rules hold of a spec run as of a live one, so `detail` and
## `driver` are not listed.
config : Model.TraceTarget(State, Event, Row)
config = {
	name: "reading list",
	machine,
	needs: [("payloads", ["full"]), ("payload_encoding", ["json"]), ("trace_version", ["2"])],
	decode,
	allows: checks.allows,
	finished: checks.finished,
	examples: [
		Fuzz.saved({ name: "the reading-list spec", revision: "2", bytes: reading_list }),
		Fuzz.saved({ name: "the toast-empty-state spec", revision: "1", bytes: toast_empty_state }),
		Fuzz.saved({ name: "two titles added by hand", revision: "1", bytes: live }),
	],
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
expect Model.check_recording(config, reading_list) == Accepted({
	state: { list: [Add("API guide")].fold(ReadingList.empty, ReadingList.update), shown: { count: 1, unread: 1, titles: ["API guide"] }, ended: Bool.True },
	reached: ["an action changes nothing", "a title is removed"],
	unreached: ["every title is read"],
})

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

expect match Model.check_recording({ ..config, machine: untrimmed }, reading_list) {
	Violated({ rule: "the app shows the list its actions make", at: 4, event: Showed({ count: 1, unread: 1, titles: ["Roc guide"] }), .. }) => Bool.True
	_ => Bool.False
}

## The recorded run of `tests/specs/toast-empty-state.scm` reads its one
## title and removes it, which the other runs never do. The three
## recordings together reach every goal, so `TARGET check` has nothing
## left unreached.
expect match Model.check_recording(config, toast_empty_state) {
	Accepted({ reached, .. }) => reached == ["a title is removed", "every title is read"]
	_ => Bool.False
}

## A run nobody scripted: two titles added in the app's window.
expect Model.check_recording(config, live) == Accepted({
	state: { list: [Add("Roc guide"), Add("API guide")].fold(ReadingList.empty, ReadingList.update), shown: { count: 2, unread: 2, titles: ["Roc guide", "API guide"] }, ended: Bool.True },
	reached: [],
	unreached: ["an action changes nothing", "a title is removed", "every title is read"],
})

## The same run recorded without the app's values holds nothing to read.
expect Model.check_recording(config, live_hashed) == Unreadable("the recording's payloads is \"hashed\", and this machine needs \"full\"")

expect Model.check_recording(config, live_none) == Unreadable("the recording's payloads is \"none\", and this machine needs \"full\"")

target = Model.trace_target(config)
