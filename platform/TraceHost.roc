## The hosted function behind a worker task's `Trace.event!`. Only
## `Trace.roc` imports this module, so an app links it only when its worker
## code records events.
##
## Bound in the platform root (`main.roc`) and served by the Windows host
## (`host/src/effects/trace_events.rs`), which adds the event to the
## observatory's trace when a capture is recording and does nothing
## otherwise.
TraceHost := [].{

	## Record one event: a length-prefixed name (`ServiceWire.put_str`),
	## then the encoded value to the end, which is JSON text. Answers an
	## empty list, or the one byte 1 when the bytes are not that.
	event! : List(U8) => List(U8)
}
