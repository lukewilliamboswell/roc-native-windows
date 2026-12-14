import engine.Engine as SharedEngine
import engine.EngineHost
import Engine
import ServiceWire
import TraceHost

## Record your app's own events in the observatory's trace, in your app's
## own terms: "a title was added", not "handler 17 on node 4 ran".
##
## The observatory already records what the host sees: each turn, each
## effect and each command. It cannot see what a turn meant. An event gives
## that meaning a name and a typed value, so a test or a model can check
## the recorded run against your logic. See `docs/observatory.adoc`.
##
## **When to use:** Record the decisions your page makes and the steps your
## worker tasks take, when you check recorded runs with roc-star or want
## your own markers beside the host's timings.
## **Where to start:** Keep a `Trace.Log` cell in your store, write to it
## from a handler with `Trace.write`, and mount `Trace.record` once.
##
## An event costs nothing when no capture is recording beyond encoding its
## value. The value is recorded only when the capture keeps payloads
## (`--host-observe-payloads=full`, the default in a spec run); otherwise
## the trace holds the event's name alone, or a hash of the value.
Trace := [].{

	## One event: a name and a value, already encoded as JSON.
	Event :: { name : Str, json : Str }.{

		## Compare two events by name and encoded value.
		is_eq : _
	}

	## An event named `name` carrying `value`, encoded with the JSON
	## encoding Roc derives for its type: a tag union such as
	## `Add("Roc guide")` is `{"Add":"Roc guide"}`, and a record is an
	## object. Pick a stable, dotted name such as `"reading_list.action"`,
	## and change it when the meaning changes.
	event : Str, a -> Event where [a.Json.Encodable([])]
	event = |name, value| Event.({ name, json: Json.to_str(value) })

	## The events one turn recorded, kept in a cell of your store. A
	## handler writes to it and `Trace.record` sends what was written.
	Log : Engine.Outbox(List(Event))

	## A log with nothing recorded, for the store's initial state.
	log : {} -> Log
	log = |_| Engine.outbox({})

	## Record `events` from this turn, in order. Use it once per turn on a
	## log: a turn that records several events passes them all in one
	## list. The page stays pure. The host records the events when it
	## applies the turn's results, inside the turn's span. Where they fall
	## among the effects the same turn asked for is the engine's order of
	## the turn's commands, not the order the handler wrote them in.
	write : Log, List(Event) -> Log
	write = |current, events| current.post(events)

	## Mount once, anywhere in the view: sends what handlers write to
	## `events` in the turn that wrote it. It renders nothing.
	record : Engine.Signal(ctx, Log) -> Engine.Elem(ctx)
	record = |events| Engine.on_post(events, |list| list.map(|item| Engine.command(command(item))), Engine.ignore({}))

	## The command that records one event, for a plan that already issues
	## commands (`Engine.watch`, `Engine.on_post`).
	command : Event -> Engine.Command
	command = |Event.({ name, json })| EngineHost.service_command({ kind: 400, payload: encoded(name, json), handles: [] })

	## In a worker task, record an event now. It lands in the trace inside
	## the task's run, in the order the task did things.
	event! : Str, a => {} where [a.Json.Encodable([])]
	event! = |name, value| match TraceHost.event!(encoded(name, Json.to_str(value))) {
		[] => {}
		_ => crash "internal: Trace.event! sent bytes the host could not read"
	}
}

encoded : Str, Str -> List(U8)
encoded = |name, json| ServiceWire.put_str(ServiceWire.put_str([], name), json)

expect Trace.event("list.action", Add("Roc \"guide\"")) == Trace.event("list.action", Add("Roc \"guide\""))
expect Trace.event("list.action", Add("a")) != Trace.event("list.action", Remove("a"))
expect {
	Trace.Event.({ name, json }) = Trace.event("list.action", { title: "x", read: Bool.True })
	name == "list.action" and json == "{\"read\":true,\"title\":\"x\"}"
}
expect {
	posted : Trace.Log
	posted = Trace.write(Trace.log({}), [Trace.event("a", 1.U64)])
	posted.last() == Posted([Trace.event("a", 1.U64)])
}
