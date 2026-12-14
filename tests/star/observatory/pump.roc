app [target] { star: platform "../../../build/roc-star-trace/platform/main.roc" }

# The host's turn pump, as the trace records it at debug level, checked
# against the rules of `models/host_pump.qnt`.
#
#     roc test pump.roc
#     roc build --fuzz pump.roc --output=pump.exe
#     pump.exe validate CAPTURE.db --query-file=queries/pump.sql
#
# `queries/pump.sql` selects a capture's rows, and each file under
# `recordings/pump/` holds the rows of one run. The capture must be recorded
# with `--host-observe-trace=debug`.

import star.Fuzz
import star.Model
import "recordings/pump/starter-live.jsonl" as starter_live : List(U8)
import "recordings/pump/workers-export.jsonl" as workers_export : List(U8)

## Where the pump took a turn's event from.
Source : [Private, Opportunity, Queue, Input]

## How a turn ended.
Outcome : [Applied, Failed, NotStarted]

## What the pump read as it stopped its timer.
Settled : { pending : U64, private_turns : U64, effects_idle : Bool, unsynced : Bool, batch_open : Bool }

## What a closing batch did.
Closed : { flush : Bool, unsynced : Bool }

## What the exit left behind.
Left : { pending : U64, in_flight : Bool }

## How the run ended.
Ending : [Exit, Crash]

## What the host records of its pump: its timer is armed and disarmed; an
## event joins the queue and is taken from it; a turn begins, returns from
## Roc and ends once its results are applied; a batch of turns that share
## one native sync opens and closes; the pump exits. A spec's step drives
## the pump itself. `Ended` closes the run.
Event : [
	Stepped,
	Armed,
	Disarmed(Settled),
	Queued,
	Taken(Source),
	Began([Mount, Other]),
	Returned,
	Finished(Outcome),
	BatchOpened,
	BatchClosed(Closed),
	Exited(Left),
	Ended(Ending),
]

## The turn in hand: none, an event taken for one, a turn running in Roc,
## a turn's results being applied, or a window's mount.
Turn : [Idle, Taken, InFlight, Applying, Mounting]

## The pump: the turn in hand, whether its timer is armed, how many events
## wait in its queue, whether a batch is open, how many turns ran in the
## open batch, whether a stopped pump was armed again, whether a spec
## drives the run, and whether the pump has exited and the run ended.
State : { turn : Turn, armed : Bool, queued : U64, batch : Bool, batched : U64, woken : Bool, spec : Bool, exited : Bool, ended : Bool }

less : U64 -> U64
less = |count| if (count == 0) 0 else count - 1

step : State, Event -> State
step = |state, event| match event {
	Stepped => { ..state, spec: Bool.True }
	Armed => { ..state, armed: Bool.True, woken: Bool.True }
	Disarmed(_) => { ..state, armed: Bool.False }
	Queued => { ..state, queued: state.queued + 1 }
	Taken(Queue) => { ..state, turn: Taken, queued: less(state.queued) }
	Taken(_) => { ..state, turn: Taken }
	Began(Mount) => { ..state, turn: Mounting }
	Began(Other) => { ..state, turn: InFlight, batched: if (state.batch) state.batched + 1 else 0 }
	Returned => { ..state, turn: Applying }
	Finished(_) => { ..state, turn: Idle }
	BatchOpened => { ..state, batch: Bool.True, batched: 0 }
	BatchClosed(_) => { ..state, batch: Bool.False, batched: 0 }
	Exited(_) => { ..state, exited: Bool.True }
	Ended(_) => { ..state, ended: Bool.True }
}

## What the trace's own shape rules out, each with its reason. What the
## pump must get right is left to the rules, which name it.
allows : State, Event -> Try({}, Str)
allows = |state, event| {
	if state.ended {
		return Err("the run had already ended")
	}
	match (event, state.turn) {
		(Returned, InFlight) | (Finished(_), InFlight) | (Finished(_), Applying) | (Finished(_), Mounting) | (Finished(NotStarted), Taken) => Ok({})
		(Returned, _) => Err("a turn returned when none was running")
		(Finished(_), _) => Err("a turn ended when none had begun")
		_ => match (event, state.batch) {
			(BatchOpened, True) => Err("a batch opened inside a batch")
			(BatchClosed(_), False) => Err("a batch closed when none was open")
			_ => Ok({})
		}
	}
}

rules : List(Model.Rule(State, Event, Bool))
rules = [
	# invSingleTurnInFlight
	Model.step_always(
		"one turn runs at a time",
		|{ before, event, after: _ }| match event {
			Taken(_) => before.turn == Idle
			Began(Mount) => before.turn == Idle
			Began(Other) => before.turn == Taken
			_ => Bool.True
		},
	),
	# invApplyDiscipline
	Model.step_always(
		"a turn's results are applied once, after it returns",
		|{ before, event, after: _ }| match event {
			Finished(Applied) => before.turn == Applying or before.turn == Mounting
			_ => Bool.True
		},
	),
	Model.step_always(
		"an event is taken only after it is queued",
		|{ before, event, after: _ }| event != Taken(Queue) or before.queued > 0,
	),
	# invNoLostWakeup. A spec's step hands the pump its event and polls
	# it, timer or no timer, so only a live run can break this.
	Model.always("queued work keeps the pump awake", |state| state.queued == 0 or state.armed or state.turn != Idle or state.spec or state.exited or state.ended),
	# invIdleMeansSettled
	Model.step_always(
		"the pump stops only when settled",
		|{ before, event, after: _ }| match event {
			Disarmed(read) => before.turn == Idle and before.queued == 0 and !before.batch and read.pending == 0 and read.private_turns == 0 and read.effects_idle and !read.unsynced and !read.batch_open
			_ => Bool.True
		},
	),
	# invBatchBounded
	Model.step_always(
		"a closing batch flushes what it left unsynced",
		|{ before, event, after: _ }| match event {
			BatchClosed({ flush, unsynced }) => flush or !unsynced or before.exited
			_ => Bool.True
		},
	),
	# invExitedStopsTurns
	Model.step_always(
		"no turn begins after the pump exits",
		|{ before, event, after: _ }| match event {
			Began(_) | Taken(_) => !before.exited
			_ => Bool.True
		},
	),
	Model.step_sometimes(
		"the pump stops when idle",
		|{ before: _, event, after: _ }| match event {
			Disarmed(_) => Bool.True
			_ => Bool.False
		},
	),
	Model.step_sometimes("a stopped pump is woken by an event", |{ before, event, after: _ }| event == Queued and before.woken),
	Model.step_sometimes("an event waits while a turn is in hand", |{ before, event, after: _ }| event == Queued and before.turn != Idle),
	Model.sometimes("a batch spans two turns", |state| state.batch and state.batched >= 2),
	Model.step_sometimes(
		"the pump exits with work in hand",
		|{ before: _, event, after: _ }| match event {
			Exited({ pending, in_flight }) => pending > 0 or in_flight
			_ => Bool.False
		},
	),
	Model.step_sometimes("the run crashes inside a turn", |{ before, event, after: _ }| event == Ended(Crash) and before.turn != Idle),
]

settled : Settled
settled = { pending: 0, private_turns: 0, effects_idle: Bool.True, unsynced: Bool.False, batch_open: Bool.False }

## A pump that keeps the rules, in a world small enough to search: at most
## `queue` events waiting. An event wakes the pump before it is queued.
small_world : { queue : U64 } -> (State -> List(Event))
small_world = |{ queue }| |state| {
	if state.ended {
		return []
	}
	if state.exited {
		return [Ended(Exit)]
	}
	var $events = [Ended(Crash), Exited({ pending: state.queued, in_flight: state.turn != Idle })]
	if !state.armed {
		$events = $events.append(Armed)
	}
	if state.armed and state.queued < queue {
		$events = $events.append(Queued)
	}
	match state.turn {
		Idle => {
			if state.queued > 0 {
				$events = $events.append(Taken(Queue))
				if !state.batch {
					$events = $events.append(BatchOpened)
				}
			} else if state.batch {
				$events = $events.append(BatchClosed({ flush: Bool.True, unsynced: Bool.True }))
			} else if state.armed {
				$events = $events.append(Disarmed(settled))
			}
		}
		Taken => {
			$events = $events.concat([Began(Other), Finished(NotStarted)])
		}
		InFlight => {
			$events = $events.concat([Returned, Finished(Failed)])
		}
		Applying | Mounting => {
			$events = $events.append(Finished(Applied))
		}
	}
	$events
}

machine : Model.Machine(State, Event)
machine = {
	init: { turn: Idle, armed: Bool.True, queued: 0, batch: Bool.False, batched: 0, woken: Bool.False, spec: Bool.False, exited: Bool.False, ended: Bool.False },
	enabled: small_world({ queue: 2 }),
	step,
	rules,
}

## Every run of a pump with two events waiting at most. `batched` counts
## without bound in an open batch, so the search stops at a depth.
expect match Model.check(machine, { depth: 14 }).verdict {
	Holds(_) => Bool.True
	_ => Bool.False
}

checks = {
	allows,
	finished: |state| state.ended,
}

## The columns `queries/pump.sql` selects.
Row : {
	seq : U64,
	name : Str,
	phase : Str,
	outcome : Try(Str, [Null]),
	kind : Try(Str, [Null]),
	pending : Try(U64, [Null]),
	private_turns : Try(U64, [Null]),
	effects_idle : Try(U64, [Null]),
	unsynced : Try(U64, [Null]),
	batch_open : Try(U64, [Null]),
	flush : Try(U64, [Null]),
	in_flight : Try(U64, [Null]),
	ending : Try(Str, [Null]),
	detail : Str,
	lost : U64,
}

## A capture's rows as events. A record this build does not know, or a
## capture without the debug records, is an error: the rules cannot be
## trusted over a run half read.
decode : List(U8) -> Try(List(Event), Str)
decode = |bytes| {
	rows : List(Row)
	rows = Model.json_lines(bytes)?
	Model.none_lost(rows, |row| row.lost)?
	if rows.any(|row| row.detail != "debug") {
		return Err("the capture holds no debug records: record it with --host-observe-trace=debug")
	}
	rows.map_try(event_of)
}

event_of : Row -> Try(Event, Str)
event_of = |row| {
	unknown = Err("row ${row.seq.to_str()}: not a pump record this build knows: ${row.name} ${row.phase}")
	match (row.name, row.phase, row.outcome) {
		("spec.step", _, _) => Ok(Stepped)
		("pump.arm", _, Ok("armed")) => Ok(Armed)
		("pump.disarm", _, _) => match (row.pending, row.private_turns, row.effects_idle, row.unsynced, row.batch_open) {
			(Ok(pending), Ok(private_turns), Ok(effects_idle), Ok(unsynced), Ok(batch_open)) => Ok(Disarmed({ pending, private_turns, effects_idle: effects_idle == 1, unsynced: unsynced == 1, batch_open: batch_open == 1 }))
			_ => unknown
		}
		("pump.exit", _, _) => match (row.pending, row.in_flight) {
			(Ok(pending), Ok(in_flight)) => Ok(Exited({ pending, in_flight: in_flight == 1 }))
			_ => unknown
		}
		("event.queued", _, _) => Ok(Queued)
		("event.taken", _, Ok("private")) => Ok(Taken(Private))
		("event.taken", _, Ok("opportunity")) => Ok(Taken(Opportunity))
		("event.taken", _, Ok("queue")) => Ok(Taken(Queue))
		("event.taken", _, Ok("input")) => Ok(Taken(Input))
		("turn", "begin", _) => if (row.kind == Ok("mount")) Ok(Began(Mount)) else Ok(Began(Other))
		("turn.returned", _, _) => Ok(Returned)
		("turn", "end", Ok("applied")) => Ok(Finished(Applied))
		("turn", "end", Ok("failed")) => Ok(Finished(Failed))
		("turn", "end", Ok("not-started")) => Ok(Finished(NotStarted))
		("batch.open", _, _) => Ok(BatchOpened)
		("batch.close", _, _) => match (row.flush, row.unsynced) {
			(Ok(flush), Ok(unsynced)) => Ok(BatchClosed({ flush: flush == 1, unsynced: unsynced == 1 }))
			_ => unknown
		}
		("run.end", _, _) => match row.ending {
			Ok("exit") => Ok(Ended(Exit))
			Ok("crash") => Ok(Ended(Crash))
			_ => unknown
		}
		_ => unknown
	}
}

## A window mounts, an event wakes nothing because the pump is armed, and
## its turn runs.
expect Model.check_trace(machine, checks, [Began(Mount), Finished(Applied), Queued, Taken(Queue), Began(Other), Returned, Finished(Applied), Ended(Exit)]).is_accepted()

## A pump that stopped its timer with an event waiting breaks two rules,
## and the first is named.
expect match Model.check_trace(machine, checks, [Queued, Disarmed(settled), Ended(Exit)]) {
	Violated({ rule: "queued work keeps the pump awake", at: 1, .. }) => Bool.True
	_ => Bool.False
}

## In a spec run the step that queued the event polls the pump itself.
expect Model.check_trace(machine, checks, [Disarmed(settled), Stepped, Queued, Taken(Queue), Began(Other), Returned, Finished(Applied), Ended(Exit)]).is_accepted()

## A second turn begun before the first ended breaks another.
expect match Model.check_trace(machine, checks, [Queued, Queued, Taken(Queue), Began(Other), Taken(Queue), Ended(Exit)]) {
	Violated({ rule: "one turn runs at a time", at: 4, .. }) => Bool.True
	_ => Bool.False
}

## The recordings beside this file are accepted.
accepted : List(U8) -> Try(Bool, Str)
accepted = |bytes| Ok(Model.check_trace(machine, checks, decode(bytes)?).is_accepted())

expect accepted(starter_live) == Ok(Bool.True)

expect accepted(workers_export) == Ok(Bool.True)

target = Model.trace_target({
	name: "turn pump",
	machine,
	decode,
	allows,
	finished: checks.finished,
	examples: [
		Fuzz.saved({ name: "a live run of the starter", revision: "1", bytes: starter_live }),
		Fuzz.saved({ name: "two worker jobs in a spec", revision: "1", bytes: workers_export }),
	],
})
