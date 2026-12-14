app [target] { star: platform "../../../build/roc-star-trace/platform/main.roc" }

# The host's turn pump, as the trace records it at debug level, checked
# against the rules of `models/host_pump.qnt`.
#
#     roc test pump.roc
#     roc build --fuzz pump.roc --output=pump.exe
#     pump.exe validate CAPTURE.db --query-file=queries/pump.sql
#     pump.exe show recordings/pump/starter-live.recording
#
# `queries/pump.sql` selects a capture's rows, and each file under
# `recordings/pump/` is one run as `validate` saved it. The capture must be
# recorded with `--host-observe-trace=debug`.

import star.Fuzz
import star.Model
import "recordings/pump/http-simulated.recording" as http_simulated : List(U8)
import "recordings/pump/starter-live.recording" as starter_live : List(U8)
import "recordings/pump/workers-export.recording" as workers_export : List(U8)
import "recordings/pump/starter-boundary.recording" as starter_boundary : List(U8)
import "recordings/pump/fixture-killed.recording" as fixture_killed : List(U8)
import "recordings/pump/fixture-page-crash.recording" as fixture_page_crash : List(U8)
import "recordings/pump/window-tray.recording" as window_tray : List(U8)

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

## How the run ended: in the ordinary way, stopped by its driver, given up
## on by the host, or in a crash.
Ending : [Exit, Interrupted, Error, Crash]

## What the host records of its pump: its timer is armed and disarmed; an
## event joins the queue and is taken from it; a turn begins, returns from
## Roc and ends once its results are applied; a batch of turns that share
## one native sync opens and closes; a thread sends an answer and the pump
## receives it; the pump exits. `Ticked` is the one thing a spec run does
## that a live run does not: the runner ran a tick itself in place of the
## timer. `Ended` closes the run.
Event : [
	Ticked,
	Armed,
	Disarmed(Settled),
	Queued,
	Taken(Source),
	Began([Mount, Other]),
	Returned,
	Finished(Outcome),
	BatchOpened,
	BatchClosed(Closed),
	Sent,
	Received,
	Exited(Left),
	Ended(Ending),
]

## The turn in hand: none, an event taken for one, a turn running in Roc,
## a turn's results being applied, or a window's mount.
Turn : [Idle, Taken, InFlight, Applying, Mounting]

## The pump: the turn in hand, whether its timer is armed, how many events
## wait in its queue, whether a batch is open, how many turns ran in the
## open batch, whether a stopped pump was armed again, how many answers
## threads have sent that the pump has not received, and whether the pump
## has exited and the run ended.
State : { turn : Turn, armed : Bool, queued : U64, batch : Bool, batched : U64, woken : Bool, sent : U64, exited : Bool, ended : Bool }

less : U64 -> U64
less = |count| if (count == 0) 0 else count - 1

step : State, Event -> State
step = |state, event| match event {
	Ticked => state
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
	Sent => { ..state, sent: state.sent + 1 }
	Received => { ..state, sent: less(state.sent) }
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
	# invNoLostWakeup. It holds of a spec run as of a live one: a step that
	# stands for a message wakes the pump as the message would, and an ask
	# the spec holds is work in hand.
	Model.always("queued work keeps the pump awake", |state| state.queued == 0 or state.armed or state.turn != Idle or state.exited or state.ended),
	# A spec's runner may bring a tick forward. It may not run one the
	# timer would never have delivered.
	Model.step_always("a spec's tick runs an armed pump", |{ before, event, after: _ }| event != Ticked or before.armed),
	Model.step_always("an answer is received only after it is sent", |{ before, event, after: _ }| event != Received or before.sent > 0),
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
	Model.step_sometimes("a spec's tick finds an event waiting", |{ before, event, after: _ }| event == Ticked and before.queued > 0),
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
	if state.armed {
		$events = $events.append(Ticked)
	}
	if state.sent == 0 {
		$events = $events.append(Sent)
	} else {
		$events = $events.append(Received)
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
	init: { turn: Idle, armed: Bool.True, queued: 0, batch: Bool.False, batched: 0, woken: Bool.False, sent: 0, exited: Bool.False, ended: Bool.False },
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

## The columns `queries/pump.sql` selects. A fact is NULL on the records
## that do not carry it, and a JSON true or false arrives as 1 or 0.
Row : {
	seq : U64,
	name : Str,
	phase : Str,
	outcome : Try(Str, [Null]),
	kind : Try(Str, [Null]),
	pending : Try(U64, [Null]),
	private_turns : Try(U64, [Null]),
	effects_idle : Try(Bool, [Null]),
	unsynced : Try(Bool, [Null]),
	batch_open : Try(Bool, [Null]),
	flush : Try(Bool, [Null]),
	in_flight : Try(Bool, [Null]),
	ending : Try(Str, [Null]),
}

## A recording's rows as events. A record this build does not know is an
## error: the rules cannot be trusted over a run half read.
decode : { meta : Dict(Str, Str), rows : List(Row) } -> Try(List(Event), Str)
decode = |{ meta: _, rows }| Model.map_rows(rows, event_of)

event_of : Row -> Try(Event, Str)
event_of = |row| {
	unknown = Err("record ${row.seq.to_str()} is not a pump record this build knows: ${row.name} ${row.phase}")
	match (row.name, row.phase, row.outcome) {
		("spec.tick", _, _) => Ok(Ticked)
		("effect.sent", _, _) => Ok(Sent)
		("effect.drained", _, _) => Ok(Received)
		("pump.arm", _, Ok("armed")) => Ok(Armed)
		("pump.disarm", _, _) => match (row.pending, row.private_turns, row.effects_idle, row.unsynced, row.batch_open) {
			(Ok(pending), Ok(private_turns), Ok(effects_idle), Ok(unsynced), Ok(batch_open)) => Ok(Disarmed({ pending, private_turns, effects_idle, unsynced, batch_open }))
			_ => unknown
		}
		("pump.exit", _, _) => match (row.pending, row.in_flight) {
			(Ok(pending), Ok(in_flight)) => Ok(Exited({ pending, in_flight }))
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
			(Ok(flush), Ok(unsynced)) => Ok(BatchClosed({ flush, unsynced }))
			_ => unknown
		}
		("run.end", _, _) => match row.ending {
			Ok("exit") => Ok(Ended(Exit))
			Ok("interrupted") => Ok(Ended(Interrupted))
			Ok("error") => Ok(Ended(Error))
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

## In a spec run a step that stands for a message wakes the pump before
## its event is queued, and the runner's tick then takes it.
expect Model.check_trace(machine, checks, [Disarmed(settled), Armed, Queued, Ticked, Taken(Queue), Began(Other), Returned, Finished(Applied), Ended(Exit)]).is_accepted()

## A runner that ticked a stopped pump would be a second driver, and one
## that queued an event without waking the pump breaks the same rule a
## live run would.
expect match Model.check_trace(machine, checks, [Disarmed(settled), Ticked, Ended(Exit)]) {
	Violated({ rule: "a spec's tick runs an armed pump", at: 1, .. }) => Bool.True
	_ => Bool.False
}

expect match Model.check_trace(machine, checks, [Disarmed(settled), Queued, Ticked, Ended(Exit)]) {
	Violated({ rule: "queued work keeps the pump awake", at: 1, .. }) => Bool.True
	_ => Bool.False
}

## An answer received that no thread sent is refused by name.
expect match Model.check_trace(machine, checks, [Sent, Received, Received, Ended(Exit)]) {
	Violated({ rule: "an answer is received only after it is sent", at: 2, .. }) => Bool.True
	_ => Bool.False
}

## A second turn begun before the first ended breaks another.
expect match Model.check_trace(machine, checks, [Queued, Queued, Taken(Queue), Began(Other), Taken(Queue), Ended(Exit)]) {
	Violated({ rule: "one turn runs at a time", at: 4, .. }) => Bool.True
	_ => Bool.False
}

## What a recording is checked with.
##
## `needs` lists the two settings the machine depends on. Most of the
## pump's records are debug records: a run recorded at `boundary` holds its
## turns and its end and none of the arming, queueing, taking and batching,
## so the rules would be asked about half a run. And the names, outcomes
## and endings `event_of` reads are those of trace version 2. The machine reads only facts the host made, which it writes at every
## payload setting, and the rules hold of a spec run as of a live one, so
## `payloads` and `driver` are not listed.
config : Model.TraceTarget(State, Event, Row)
config = {
	name: "turn pump",
	machine,
	needs: [("trace_version", ["2"]), ("detail", ["debug"])],
	decode,
	allows,
	finished: checks.finished,
	examples: [
		Fuzz.saved({ name: "a live run of the starter", revision: "3", bytes: starter_live }),
		Fuzz.saved({ name: "two worker jobs in a spec", revision: "3", bytes: workers_export }),
		Fuzz.saved({ name: "simulated answers and virtual time in a spec", revision: "2", bytes: http_simulated }),
		Fuzz.saved({ name: "a spec that quits from the tray", revision: "1", bytes: window_tray }),
		Fuzz.saved({ name: "a live run whose page crashes", revision: "1", bytes: fixture_page_crash }),
	],
}

## An accepted run, as the state it ends in and the goals it reached.
ends : State, List(Str) -> Model.TraceVerdict(State, Event)
ends = |state, reached| Accepted({ state, reached, unreached: Model.goals(machine).drop_if(|goal| reached.contains(goal)) })

at_rest : State
at_rest = { ..machine.init, ended: Bool.True }

## The recordings beside this file, pinned as they are. A live run of the
## starter stops its pump when idle, is woken, and exits.
expect Model.check_recording(config, starter_live) == ends(
	{ ..at_rest, woken: Bool.True, exited: Bool.True },
	["the pump stops when idle", "a stopped pump is woken by an event", "an event waits while a turn is in hand"],
)

## A spec run ends when its last step passes, before the pump exits. These
## two keep their pumps armed throughout, so they reach few goals: they pin
## the answers threads send and a spec's own ticks.
expect Model.check_recording(config, workers_export) == ends(at_rest, [])

expect Model.check_recording(config, http_simulated) == ends(at_rest, ["a batch spans two turns"])

## Whether a recording is accepted and reaches exactly these goals.
reaches : List(U8), List(Str) -> Bool
reaches = |bytes, goals| match Model.check_recording(config, bytes) {
	Accepted({ reached, .. }) => reached == goals
	_ => Bool.False
}

## Two runs for the goals the others miss: a spec whose app quits with
## work in hand, and a live run whose page crashes inside a turn. One goal
## is left that no recording of any app's specs reaches, a spec's tick that
## finds an event waiting, so `TARGET check` stays inconclusive.
expect reaches(window_tray, ["the pump exits with work in hand"])

expect reaches(fixture_page_crash, ["the pump stops when idle", "a stopped pump is woken by an event", "the run crashes inside a turn"])

## The starter's run recorded at the `boundary` level holds its turns and
## its end and nothing else of the pump, so `needs` refuses it. Without
## `needs` the machine would blame the host for a turn that began with no
## event taken, when the record of the taking was never made.
expect Model.check_recording(config, starter_boundary) == Unreadable("the recording's detail is \"boundary\", and this machine needs \"debug\"")

expect match Model.check_recording({ ..config, needs: [] }, starter_boundary) {
	Violated({ rule: "one turn runs at a time", event: Began(Other), .. }) => Bool.True
	_ => Bool.False
}

## A run whose process was killed wrote no end record. The machine is not
## asked about it.
expect Model.check_recording(config, fixture_killed) == Incomplete({ lost: 0, ended: Bool.False })

target = Model.trace_target(config)
