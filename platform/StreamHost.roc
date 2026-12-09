## The hosted function behind a streaming task's updates. Only
## `WorkerRuntime.roc` imports this module, and only the pull loop of a
## streaming task (`Worker.stream`) calls it, so an app reaches it only
## through a streaming task; it is not in the job effects record
## (`Effects.job`) every app's worker entry references.
##
## Bound in the platform root (`main.roc`) and served by the Windows host
## (`host/src/effects/streams.rs`), which queues the update for the page.
## When the page has not read enough of the updates before it, the job
## waits for it with its fiber parked: it holds no worker thread meanwhile.
StreamHost := [].{

	## Queue one update, the bytes of a `Wire` payload, and answer an empty
	## list; or answer a code byte without queueing: 144 when the job is not
	## a streaming task's, 145 and the byte bound (U32) when the update is
	## larger than it, and 254 (`WrongContext`) outside a worker task.
	emit! : List(U8) => List(U8)
}
