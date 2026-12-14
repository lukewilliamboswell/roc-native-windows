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
## **Where to start:** Put `Trace.event(name, value)` in the list of writes
## a handler returns, beside the writes that change your cells.
##
## An event costs nothing when no capture is recording beyond encoding its
## value. The value is recorded only when the capture keeps payloads
## (`--host-observe-payloads=full`, the default in a spec run); otherwise
## the trace holds the event's name alone, or a hash of the value.
##
## A value is recorded in the encoding Roc derives for its type, which a
## test reads back into the same type. The encoding is JSON today: a tag
## union such as `Add("Roc guide")` is `{"Add":"Roc guide"}`, and a record
## is an object. `docs/observatory.adoc` says which encoding a capture
## holds; no function here names one, so it can change without a change
## to an app.
Trace := [].{

	## A type an event's value can have: one Roc derives an encoding for,
	## which is every record, tag union, list, string and number. Name it
	## in the `where` clause of a function that passes a type variable to
	## `Trace.event`: `where [a.Trace.Recorded]`.
	a.Recorded :
		where [a.Json.Encodable([])]

	## Record an event named `name` carrying `value`, from a handler: a
	## write that changes no cell. Pick a stable, dotted name such as
	## `"reading_list.action"`, and change it when the meaning changes.
	##
	## ```
	## Engine.handle(|title| [Trace.event("reading_list.action", Add(title)), cells.items.update(...)])
	## ```
	##
	## The page stays pure. The host records the turn's events when it
	## applies the turn's results, inside the turn's span, in the order
	## the handler wrote them and before any command the turn's other
	## writes cause, such as a `watch` that asks for something once a
	## cell has changed.
	event : Str, a -> Engine.Write(Engine.Stored(tag, st)) where [a.Trace.Recorded]
	event = |name, value| SharedEngine.emit(command(name, value))

	## The command that records one event, for a plan that already issues
	## commands (`Engine.watch`, `Engine.on_post`): the event is recorded
	## where the plan's commands fall in the turn.
	command : Str, a -> Engine.Command where [a.Trace.Recorded]
	command = |name, value| EngineHost.service_command({ kind: 400, payload: encoded(name, value), handles: [] })

	## In a worker task, record an event now. It lands in the trace inside
	## the task's run, in the order the task did things.
	event! : Str, a => {} where [a.Trace.Recorded]
	event! = |name, value| match TraceHost.event!(encoded(name, value)) {
		[] => {}
		_ => crash "internal: Trace.event! sent bytes the host could not read"
	}
}

## What the host is sent for one event: the name with its length before
## it, then the encoded value to the end.
##
## This is the one place a value is encoded. It is JSON text today. CBOR,
## with the roc-cbor package, is the intended encoding once the Roc
## compiler bug that affects that package is fixed: `Cbor.encode(value)`
## then replaces the line below, and the host stores the bytes as they are.
encoded : Str, a -> List(U8) where [a.Trace.Recorded]
encoded = |name, value| ServiceWire.put_str([], name).concat(Json.to_str(value).to_utf8())

expect Trace.command("list.action", Add("Roc \"guide\"")) == Trace.command("list.action", Add("Roc \"guide\""))
expect Trace.command("list.action", Add("a")) != Trace.command("list.action", Remove("a"))
expect {
	# The name with its length before it, then the encoded value to the end.
	sent = encoded("list.action", { title: "x", read: Bool.True })
	sent == [11, 0, 0, 0].concat("list.action{\"read\":true,\"title\":\"x\"}".to_utf8())
}
