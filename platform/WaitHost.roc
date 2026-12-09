## The hosted function behind a worker task's `System.sleep!`. Only
## `System.roc` imports this module, and only `System.sleep!` calls it, so an
## app reaches it only through code that sleeps; it is not in the job
## effects record (`Effects.job`) every app's worker entry references.
##
## Bound in the platform root (`main.roc`) and served by the Windows host
## (`host/src/effects/waits.rs`), which parks the job's fiber until the
## deadline: the job holds no worker thread while it sleeps.
WaitHost := [].{

	## Sleep at least `ms` milliseconds (at most 4,294,967,295) and answer an
	## empty list, or answer the one byte 254 (`WrongContext`) at once when
	## the caller is not a worker task.
	sleep! : U64 => List(U8)
}
