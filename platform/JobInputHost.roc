## Worker label batches use a separate one-byte status and F32 widths.
## The hosted functions behind a worker task's clocks and random bytes
## (`System.random_bytes!`, `System.now_ms!`, `System.monotonic_ms!`). Only
## `System.roc` imports this module, and only those three functions call
## these, so an app reaches them only through code that names them: they
## are not in the job effects record (`Effects.job`) every app's worker
## entry references.
##
## Each is bound in the platform root (`main.roc`) and served by the Windows
## host (`host/src/effects/job_input.rs`) on the worker thread running the
## job. Each answers `[0]` followed by its value, or one code byte and
## nothing else, every number little-endian:
##
## - 108: `random!` was asked for more than 65,536 bytes; nothing was drawn.
## - 109: Windows could not supply the value.
## - 160-175: a spec's simulation could not supply it (`job-inputs` ran
##   out); the spec runner reports why.
## - 254 (`WrongContext`): the caller is not a worker task. A preparation's
##   state must be a function of its input, and the page asks through
##   `System.secure_random` and `System.monotonic` instead.
JobInputHost := [].{

	## Request F32 size and length-prefixed text, reply with widths in DIPs.
	label_widths! : List(U8) => List(U8)

	## `count` bytes from Windows CNG, after the code byte 0.
	random! : U64 => List(U8)

	## The wall clock in signed Unix milliseconds (I64), after the code byte 0.
	now! : () => List(U8)

	## The monotonic clock in milliseconds since the app process started
	## (U64), after the code byte 0: the scale `System.Mark` uses.
	monotonic! : () => List(U8)
}
