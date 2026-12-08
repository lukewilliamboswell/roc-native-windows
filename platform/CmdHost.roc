## The hosted functions behind `Win.Cmd`. Only `Cmd.roc` imports this
## module, so an app reaches them only through code that runs a program;
## an app that does not use `Cmd` links none of them (D11). They are not
## in the job effects record (`Effects.job`) every app's worker entry
## references.
##
## Bound in the platform root (`main.roc`) and served by the Windows host
## (`host/src/effects/cmd.rs`). Each answers at once, or parks the job's
## fiber while it waits: the job holds no worker thread while a program
## runs. The answer codes are listed in `Cmd.roc` and in
## `docs/internal/allocations.adoc`.
CmdHost := [].{

	## An empty process slot for `spawn!` to fill, or a box that names no
	## process when the call is refused (`spawn!` then answers why).
	mint! : () => Box(U64)

	## Start the encoded command in the slot `mint!` gave: an empty answer,
	## or a failure.
	spawn! : U64, List(U8) => List(U8)

	## Run the encoded command to its end: `[0]`, the exit code (`u32`), the
	## stdout length (`u32`), stdout and stderr; or a failure.
	output! : List(U8) => List(U8)

	## Up to `max` bytes of stdout (stream 0) or stderr (1): `[0]` and the
	## bytes, `[1]` at the end, or a failure.
	read! : U64, U64, U64 => List(U8)

	## Write all the bytes to the child's input: an empty answer, or a
	## failure.
	write! : U64, List(U8) => List(U8)

	## Close the child's input: an empty answer, or `WrongContext`.
	close_input! : U64 => List(U8)

	## Wait for the direct child to exit: `[0]` and its exit code (`u32`),
	## or a failure.
	wait! : U64 => List(U8)

	## End the child and everything it started, without waiting: an empty
	## answer, or `WrongContext`.
	kill! : U64 => List(U8)
}
