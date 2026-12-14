app [target] { star: platform "../../../build/roc-star-trace/platform/main.roc" }

# The life of an effect ask, as the host's trace records it, checked
# against the rules of `models/effect_pool.qnt`.
#
#     roc test effects.roc
#     roc build --fuzz effects.roc --output=effects.exe
#     effects.exe validate CAPTURE.db --query-file=queries/effects.sql
#     effects.exe show recordings/effects/http-cancel.recording
#
# `queries/effects.sql` selects a capture's rows, and each file under
# `recordings/effects/` is one run as `validate` saved it.

import star.Fuzz
import star.Model
import "recordings/effects/http-cancel.recording" as http_cancel : List(U8)
import "recordings/effects/http-simulated.recording" as http_simulated : List(U8)
import "recordings/effects/workers-export.recording" as workers_export : List(U8)
import "recordings/effects/fixture-boundary.recording" as fixture_boundary : List(U8)
import "recordings/effects/fixture-killed.recording" as fixture_killed : List(U8)
import "recordings/effects/fixture-exit-running.recording" as fixture_exit_running : List(U8)
import "recordings/effects/fixture-page-crash.recording" as fixture_page_crash : List(U8)
import "recordings/effects/terminal-workspace.recording" as terminal_workspace : List(U8)

## Whether an answer is an ask's last.
Answer : [Final, Part]

## How a job's run ended: with a result, stopped by a cancel, evicted to
## run again, or abandoned at shutdown.
Ran : [Finished, Stopped, Evicted, Abandoned]

## How the run ended: in the ordinary way, stopped by its driver, given up
## on by the host, or in a crash.
Ending : [Exit, Interrupted, Error, Crash]

## How a spec stood in for the world: a step answered an ask the host held
## for it, or the spec's clock passed the ask's deadline.
Stood : [Answer, Deadline]

## What the host records of an ask: the app requests it; a job for it is
## queued, runs and ends; or the host completes it with no job. The host
## queues each answer for the app and then delivers it in a turn. The app
## may cancel, and a deadline may pass. `Ended` closes the run.
##
## Two more are a spec run's alone: `SpecAnswered` says the next answer is
## the spec's and not the world's, and `ClockMoved` that a step moved the
## spec's clocks, which a live run's time does on its own.
Event : [
	SpecAnswered(U64, Stood),
	ClockMoved,
	Requested(U64),
	Queued(U64),
	RunBegan(U64),
	RunEnded(U64, Ran),
	Progress(U64),
	Completed(U64),
	TimedOut(U64),
	Answered(U64, Answer),
	Delivered(U64, Answer),
	Cancelled(U64),
	CancelIgnored(U64),
	Ended(Ending),
]

## An ask: when it was requested, as the number of times the spec's clock
## had moved; its job, whether the host owes it a final answer, whether it
## was cancelled, whether its final answer was queued, the answers queued
## and not yet delivered, and whether its final answer was delivered.
Ask : {
	id : U64,
	asked : U64,
	run : [NotRun, Waiting, Running, Ran],
	owed : Bool,
	cancelled : Bool,
	answered : Bool,
	finals : U64,
	parts : U64,
	done : Bool,
}

## Every ask of the run, oldest first, how many times a spec's clock has
## moved, and whether the run has ended.
State : { asks : List(Ask), clock : U64, ended : Bool }

fresh : U64, U64 -> Ask
fresh = |id, asked| { id, asked, run: NotRun, owed: Bool.False, cancelled: Bool.False, answered: Bool.False, finals: 0, parts: 0, done: Bool.False }

ask_of : State, U64 -> Try(Ask, [Unknown])
ask_of = |state, id| state.asks.find_first(|ask| ask.id == id).map_err(|_| Unknown)

running : State -> U64
running = |state| state.asks.count_if(|ask| ask.run == Running)

## The ask an event is about. `Ended` is about none.
subject : Event -> Try(U64, [None])
subject = |event| match event {
	Requested(id) | Queued(id) | RunBegan(id) | RunEnded(id, _) | Progress(id) | Completed(id) | TimedOut(id) | Answered(id, _) | Delivered(id, _) | Cancelled(id) | CancelIgnored(id) | SpecAnswered(id, _) => Ok(id)
	ClockMoved | Ended(_) => Err(None)
}

less : U64 -> U64
less = |count| if (count == 0) 0 else count - 1

## What an event does to its ask.
moved : Ask, Event -> Ask
moved = |ask, event| {
	open = !ask.cancelled and !ask.answered
	match event {
		Queued(_) => { ..ask, run: Waiting }
		RunBegan(_) => { ..ask, run: Running }
		RunEnded(_, Evicted) => { ..ask, run: Waiting }
		RunEnded(_, Finished) => { ..ask, run: Ran, owed: ask.owed or open }
		RunEnded(_, _) => { ..ask, run: Ran }
		Completed(_) | TimedOut(_) => { ..ask, owed: ask.owed or open }
		Answered(_, Final) => { ..ask, owed: Bool.False, answered: Bool.True, finals: ask.finals + 1 }
		Answered(_, Part) => { ..ask, parts: ask.parts + 1 }
		Delivered(_, Final) => { ..ask, finals: less(ask.finals), done: Bool.True }
		Delivered(_, Part) => { ..ask, parts: less(ask.parts) }
		Cancelled(_) => { ..ask, cancelled: Bool.True, owed: Bool.False }
		_ => ask
	}
}

step : State, Event -> State
step = |state, event| match event {
	Requested(id) => { ..state, asks: state.asks.append(fresh(id, state.clock)) }
	ClockMoved => { ..state, clock: state.clock + 1 }
	Ended(_) => { ..state, ended: Bool.True }
	_ => match subject(event) {
		Ok(id) => { ..state, asks: state.asks.map(|ask| if (ask.id == id) moved(ask, event) else ask) }
		Err(None) => state
	}
}

## What the trace's own shape rules out, each with its reason: a record
## after the end, an ask requested twice, a record about an ask never
## requested, and a run that ends without beginning or begins while open.
## What the host must get right is left to the rules, which name it.
allows : State, Event -> Try({}, Str)
allows = |state, event| {
	if state.ended {
		return Err("the run had already ended")
	}
	match event {
		Ended(_) | ClockMoved => Ok({})
		CancelIgnored(_) => Ok({})
		Requested(id) => if (ask_of(state, id).is_ok()) Err("ask ${id.to_str()} was requested twice") else Ok({})
		_ => {
			id = subject(event) ?? 0
			match (ask_of(state, id), event) {
				(Err(Unknown), _) => Err("ask ${id.to_str()} was never requested")
				(Ok({ run: Running, .. }), RunBegan(_)) => Err("ask ${id.to_str()} began a run while one was open")
				(Ok({ run: Running, .. }), RunEnded(_, _)) => Ok({})
				(Ok(_), RunEnded(_, _)) => Err("ask ${id.to_str()} ended a run that was not open")
				_ => Ok({})
			}
		}
	}
}

## Whether `check` holds of the ask an event is about, as it was before.
of_ask : State, U64, (Ask -> Bool) -> Bool
of_ask = |state, id, check| match ask_of(state, id) {
	Ok(ask) => check(ask)
	Err(Unknown) => Bool.True
}

## `limit` is the most jobs that may run at once.
rules : U64 -> List(Model.Rule(State, Event, Bool))
rules = |limit| [
	# invNoStaleAnswerAfterCancel
	Model.step_always(
		"no answer is queued for a cancelled ask",
		|{ before, event, after: _ }| match event {
			Answered(id, _) => of_ask(before, id, |ask| !ask.cancelled)
			_ => Bool.True
		},
	),
	# invAtMostOneTerminalOutcome
	Model.step_always(
		"an ask's final answer is the last queued for it",
		|{ before, event, after: _ }| match event {
			Answered(id, _) => of_ask(before, id, |ask| !ask.answered)
			_ => Bool.True
		},
	),
	Model.step_always(
		"an answer is delivered only after it is queued",
		|{ before, event, after: _ }| match event {
			Delivered(id, Final) => of_ask(before, id, |ask| ask.finals > 0)
			Delivered(id, Part) => of_ask(before, id, |ask| ask.parts > 0)
			_ => Bool.True
		},
	),
	# invThreadCeilingRespected
	Model.always("no more jobs run at once than the limit", |state| running(state) <= limit),
	# invNoSlotLeak
	Model.step_always(
		"a job is queued before it runs",
		|{ before, event, after: _ }| match event {
			RunBegan(id) => of_ask(before, id, |ask| ask.run == Waiting)
			_ => Bool.True
		},
	),
	Model.step_always(
		"a cancelled ask begins no run",
		|{ before, event, after: _ }| match event {
			RunBegan(id) => of_ask(before, id, |ask| !ask.cancelled)
			_ => Bool.True
		},
	),
	Model.step_always(
		"an orderly end leaves no job running",
		|{ before, event, after: _ }| match event {
			Ended(Crash) => Bool.True
			Ended(_) => running(before) == 0
			_ => Bool.True
		},
	),
	# A spec that answers in the world's place answers only what the
	# world could: an ask still waiting on it, which no job serves.
	Model.step_always(
		"a spec answers only an ask that waits with no job",
		|{ before, event, after: _ }| match event {
			SpecAnswered(id, _) => of_ask(before, id, |ask| !ask.cancelled and !ask.answered and ask.run == NotRun)
			_ => Bool.True
		},
	),
	Model.step_always(
		"a spec's deadline passes only after its clock moves",
		|{ before, event, after: _ }| match event {
			SpecAnswered(id, Deadline) => of_ask(before, id, |ask| before.clock > ask.asked)
			_ => Bool.True
		},
	),
	Model.step_sometimes(
		"a job's answer is delivered",
		|{ before, event, after: _ }| match event {
			Delivered(id, Final) => of_ask(before, id, |ask| ask.run == Ran)
			_ => Bool.False
		},
	),
	Model.step_sometimes(
		"an ask is completed with no job",
		|{ before, event, after: _ }| match event {
			Completed(id) => of_ask(before, id, |ask| ask.run == NotRun)
			_ => Bool.False
		},
	),
	Model.step_sometimes(
		"a cancel reaches a live ask",
		|{ before: _, event, after: _ }| match event {
			Cancelled(_) => Bool.True
			_ => Bool.False
		},
	),
	Model.step_sometimes(
		"a cancel finds nothing live",
		|{ before: _, event, after: _ }| match event {
			CancelIgnored(_) => Bool.True
			_ => Bool.False
		},
	),
	Model.step_sometimes(
		"a running job is cancelled",
		|{ before, event, after: _ }| match event {
			Cancelled(id) => of_ask(before, id, |ask| ask.run == Running)
			_ => Bool.False
		},
	),
	Model.step_sometimes(
		"an answer queued before a cancel is delivered after it",
		|{ before, event, after: _ }| match event {
			Delivered(id, _) => of_ask(before, id, |ask| ask.cancelled)
			_ => Bool.False
		},
	),
	Model.step_sometimes(
		"a spec answers an ask",
		|{ before: _, event, after: _ }| match event {
			SpecAnswered(_, Answer) => Bool.True
			_ => Bool.False
		},
	),
	Model.step_sometimes(
		"an ask times out",
		|{ before: _, event, after: _ }| match event {
			TimedOut(_) => Bool.True
			_ => Bool.False
		},
	),
	Model.sometimes("a job waits while another runs", |state| running(state) > 0 and state.asks.any(|ask| ask.run == Waiting)),
	Model.step_sometimes(
		"the run crashes with a job running",
		|{ before, event, after: _ }| event == Ended(Crash) and running(before) > 0,
	),
]

## A host that keeps the rules, in a world small enough to search: `asks`
## asks and `limit` jobs at once. An ask is a job, an answer with no job,
## or a subscription that answers in parts.
small_world : { asks : U64, limit : U64 } -> (State -> List(Event))
small_world = |{ asks, limit }| |state| {
	if state.ended {
		return []
	}
	var $events = [Ended(Crash)]
	if running(state) == 0 {
		$events = $events.append(Ended(Exit))
	}
	if state.asks.len() < asks {
		$events = $events.append(Requested(state.asks.len() + 1))
	}
	for ask in state.asks {
		id = ask.id
		open = !ask.cancelled and !ask.answered and !ask.owed
		if open and ask.run == NotRun {
			# A spec stands in for the world here. Its clock is left out:
			# it only counts up, which no small world can exhaust.
			$events = $events.concat([Queued(id), Completed(id), SpecAnswered(id, Answer)])
			if ask.parts == 0 {
				$events = $events.append(Answered(id, Part))
			}
		}
		if open and ask.run == Waiting {
			$events = $events.append(TimedOut(id))
			if running(state) < limit {
				$events = $events.append(RunBegan(id))
			}
		}
		if ask.run == Running {
			$events = $events.concat([RunEnded(id, Finished), RunEnded(id, Abandoned)])
			if open {
				$events = $events.concat([RunEnded(id, Evicted), TimedOut(id)])
			}
			if ask.cancelled {
				$events = $events.append(RunEnded(id, Stopped))
			}
		}
		if ask.owed and !ask.cancelled and !ask.answered {
			$events = $events.append(Answered(id, Final))
		}
		if ask.finals > 0 {
			$events = $events.append(Delivered(id, Final))
		}
		if ask.parts > 0 {
			$events = $events.append(Delivered(id, Part))
		}
		if ask.cancelled or ask.answered {
			$events = $events.append(CancelIgnored(id))
		} else {
			$events = $events.append(Cancelled(id))
		}
	}
	$events
}

machine_of : { asks : U64, limit : U64 } -> Model.Machine(State, Event)
machine_of = |world| {
	init: { asks: [], clock: 0, ended: Bool.False },
	enabled: small_world(world),
	step,
	rules: rules(world.limit),
}

## Every run of two asks with one job at a time.
expect Model.check(machine_of({ asks: 2, limit: 1 }), { depth: 40 }).verdict == Holds(Exhausted)

## The small world offers only records the trace's shape allows.
expect {
	small = machine_of({ asks: 1, limit: 1 })
	states = [Requested(1), Queued(1), RunBegan(1), Cancelled(1)].fold(
		[small.init],
		|seen, event| match seen.last() {
			Ok(state) => seen.append(step(state, event))
			Err(_) => seen
		},
	)
	states.all(|state| (small.enabled)(state).all(|event| allows(state, event).is_ok()))
}

## A recorded run is checked against the host's own limits: 128 pool
## threads and 32 worker jobs (`MAX_THREADS` and `WORKER_LIMIT` in
## `host/src/effects.rs`).
machine : Model.Machine(State, Event)
machine = machine_of({ asks: 2, limit: 160 })

checks = {
	allows,
	finished: |state| state.ended,
}

## The columns `queries/effects.sql` selects.
Row : { seq : U64, name : Str, phase : Str, id : U64, outcome : Try(Str, [Null]), ending : Try(Str, [Null]) }

## A recording's rows as events. A record this build does not know is an
## error, so a rule is never trusted over a run it half read.
decode : { meta : Dict(Str, Str), rows : List(Row) } -> Try(List(Event), Str)
decode = |{ meta: _, rows }| Model.map_rows(
	rows,
	|row| match (row.name, row.phase, row.outcome) {
		("effect.requested", _, _) => Ok(Requested(row.id))
		("effect.queued", _, _) => Ok(Queued(row.id))
		("effect.run", "begin", _) => Ok(RunBegan(row.id))
		("effect.run", "end", Ok("cancelled")) => Ok(RunEnded(row.id, Stopped))
		("effect.run", "end", Ok("evicted")) => Ok(RunEnded(row.id, Evicted))
		("effect.run", "end", Ok("abandoned")) => Ok(RunEnded(row.id, Abandoned))
		("effect.run", "end", Ok(_)) => Ok(RunEnded(row.id, Finished))
		("effect.progress", _, _) => Ok(Progress(row.id))
		("effect.completed", _, _) => Ok(Completed(row.id))
		("effect.timed-out", _, _) => Ok(TimedOut(row.id))
		("effect.answered", _, Ok("final")) => Ok(Answered(row.id, Final))
		("effect.answered", _, Ok("progress")) => Ok(Answered(row.id, Part))
		("effect.delivered", _, Ok("final")) => Ok(Delivered(row.id, Final))
		("effect.delivered", _, Ok("progress")) => Ok(Delivered(row.id, Part))
		("effect.cancelled", _, _) => Ok(Cancelled(row.id))
		("effect.cancel-ignored", _, _) => Ok(CancelIgnored(row.id))
		("spec.answer", _, Ok("answer")) => Ok(SpecAnswered(row.id, Answer))
		("spec.answer", _, Ok("deadline")) => Ok(SpecAnswered(row.id, Deadline))
		("spec.clock", _, _) => Ok(ClockMoved)
		("run.end", _, _) => match row.ending {
			Ok("exit") => Ok(Ended(Exit))
			Ok("interrupted") => Ok(Ended(Interrupted))
			Ok("error") => Ok(Ended(Error))
			Ok("crash") => Ok(Ended(Crash))
			_ => Err("record ${row.seq.to_str()} is a run.end with no known ending")
		}
		_ => Err("record ${row.seq.to_str()} is not an effect record this build knows: ${row.name} ${row.phase}")
	},
)

## A job from request to delivery, pinned as events.
expect Model.check_trace(machine, checks, [Requested(1), Queued(1), RunBegan(1), RunEnded(1, Finished), Answered(1, Final), Delivered(1, Final), Ended(Exit)]).is_accepted()

## A host that queued an answer for an ask the app had cancelled breaks the
## rule by name.
expect match Model.check_trace(machine, checks, [Requested(1), Queued(1), RunBegan(1), Cancelled(1), RunEnded(1, Finished), Answered(1, Final), Ended(Exit)]) {
	Violated({ rule: "no answer is queued for a cancelled ask", at: 5, .. }) => Bool.True
	_ => Bool.False
}

## A host that exits with a job running breaks another, and a record about
## an ask the trace never saw requested is refused with its reason.
expect match Model.check_trace(machine, checks, [Requested(1), Queued(1), RunBegan(1), Ended(Exit)]) {
	Violated({ rule: "an orderly end leaves no job running", at: 3, .. }) => Bool.True
	_ => Bool.False
}

expect match Model.check_trace(machine, checks, [Delivered(7, Final)]) {
	Refused({ at: 0, why: "ask 7 was never requested", .. }) => Bool.True
	_ => Bool.False
}

## A spec answers an ask it holds, and its clock passes another's deadline.
expect Model.check_trace(machine, checks, [Requested(1), SpecAnswered(1, Answer), Completed(1), Answered(1, Final), Delivered(1, Final), Requested(2), ClockMoved, SpecAnswered(2, Deadline), TimedOut(2), Answered(2, Final), Delivered(2, Final), Ended(Exit)]).is_accepted()

## A spec that answered an ask the app had cancelled, or timed one out
## while its clock stood still, breaks a rule by name.
expect match Model.check_trace(machine, checks, [Requested(1), Cancelled(1), SpecAnswered(1, Answer), Ended(Exit)]) {
	Violated({ rule: "a spec answers only an ask that waits with no job", at: 2, .. }) => Bool.True
	_ => Bool.False
}

expect match Model.check_trace(machine, checks, [ClockMoved, Requested(1), SpecAnswered(1, Deadline), Ended(Exit)]) {
	Violated({ rule: "a spec's deadline passes only after its clock moves", at: 2, .. }) => Bool.True
	_ => Bool.False
}

## A run cut before its end record is unfinished.
expect match Model.check_trace(machine, checks, [Requested(1)]) {
	Unfinished(_) => Bool.True
	_ => Bool.False
}

## What a recording is checked with.
##
## `needs` lists the one setting the machine depends on: the names,
## outcomes and endings `decode` reads are those of trace version 2. Every
## record the query selects is a boundary record, which the host writes at
## both trace levels, and each carries only facts the host made, which it
## writes at every payload setting. The rules hold of a spec run as of a
## live one. So `detail`, `payloads` and `driver` are not listed.
config : Model.TraceTarget(State, Event, Row)
config = {
	name: "effect lifecycle",
	machine,
	needs: [("trace_version", ["2"])],
	decode,
	allows,
	finished: checks.finished,
	examples: [
		Fuzz.saved({ name: "an HTTP request replaced and cancelled", revision: "3", bytes: http_cancel }),
		Fuzz.saved({ name: "two worker jobs", revision: "3", bytes: workers_export }),
		Fuzz.saved({ name: "a spec answers a request and times another out", revision: "2", bytes: http_simulated }),
		Fuzz.saved({ name: "a live run that cancels a running job", revision: "1", bytes: fixture_boundary }),
		Fuzz.saved({ name: "a live run that exits with a job running", revision: "1", bytes: fixture_exit_running }),
		Fuzz.saved({ name: "a live run whose page crashes with a job running", revision: "1", bytes: fixture_page_crash }),
		Fuzz.saved({ name: "a spec that cancels asks already answered", revision: "1", bytes: terminal_workspace }),
	],
}

## Whether a recording is accepted and reaches exactly these goals.
reaches : List(U8), List(Str) -> Bool
reaches = |bytes, goals| match Model.check_recording(config, bytes) {
	Accepted({ reached, .. }) => reached == goals
	_ => Bool.False
}

## The recordings beside this file, pinned as they are: three spec runs and
## the goals each reached.
expect reaches(http_cancel, ["an ask is completed with no job", "a cancel reaches a live ask"])

expect reaches(workers_export, ["a job's answer is delivered"])

expect reaches(http_simulated, ["an ask is completed with no job", "a spec answers an ask", "an ask times out"])

## A run nobody scripted, recorded at the `boundary` level with payloads
## `none`: a job is cancelled while it runs and another delivers its answer.
## The machine reads it as it reads a debug run, which is why `needs` lists
## neither setting.
expect reaches(fixture_boundary, ["a job's answer is delivered", "a cancel reaches a live ask", "a running job is cancelled"])

## Three runs for the goals the others miss: a live run that exits while a
## job waits behind another, a live run whose page crashes with a job
## running, and the terminal workspace's spec, whose cancels find asks the
## host had already answered. One goal is left that no recording of any
## app's specs reaches, an answer queued before a cancel and delivered
## after it, so `TARGET check` stays inconclusive.
expect reaches(fixture_exit_running, ["a job's answer is delivered", "a job waits while another runs"])

expect reaches(fixture_page_crash, ["the run crashes with a job running"])

expect reaches(terminal_workspace, ["a job's answer is delivered", "an ask is completed with no job", "a cancel finds nothing live", "a job waits while another runs"])

## A run whose process was killed with a job running wrote no end record.
## The machine is not asked about it.
expect Model.check_recording(config, fixture_killed) == Incomplete({ lost: 0, ended: Bool.False })

## A recording made by a host with another vocabulary is refused before a
## row is read.
expect Model.check_recording({ ..config, needs: [("trace_version", ["3"])] }, http_cancel) == Unreadable("the recording's trace_version is \"2\", and this machine needs \"3\"")

target = Model.trace_target(config)
