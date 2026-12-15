## Worker-only inputs for `System`. Calls are linked when an app uses them.
## The Windows host measures label batches in `effects/label_widths.rs`
## and serves clock and entropy requests in `effects/job_input.rs`.
## A successful reply starts with 0 followed by little-endian values.
## Failures return one byte.
##
## - 1: The label batch was malformed or too large.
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
