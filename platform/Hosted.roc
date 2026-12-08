## The hosted functions a worker task calls (design.md, "Workers"): the
## platform's closed vocabulary of synchronous effects on handles. They are
## not an app-extensible import table, and apps never call them directly.
## Only `Effects.roc` imports this module: it hands them to the engine as a
## record of lambdas with each job, and the engine's `File` and `Builder`
## methods call them through the files and builders that carry it, and
## decide every verdict from the facts these report. The engine itself
## never imports them, so it builds as a package (`main-fuzz.roc`) too.
##
## Each one is bound in the platform root (`main.roc`) and served by the
## Windows host (`host/src/effects/workers.rs`) on the worker thread running
## the job, against the handles of that job alone: a job's handles are
## released when it ends.
##
## A token names a handle in the job's table; it is read from a `Box(U64)`
## the caller holds for the length of the call, so the handle cannot be
## released during it.
##
## `open!`, `append!`, `append_file!` and `finish!` answer an empty list when
## they did what was asked. Otherwise they did nothing, and answer a code
## byte and its payload, every number little-endian:
##
## - 1, then the builder bound (U64), the bytes the builder holds (U64) and
##   the bytes the call would add (U64): that would take the builder past
##   its bound. A builder holds at most 64 MiB, whatever else the job
##   writes.
## - 2: the source file could not be read; it changed or went away.
## - 3, then the handle limit (U64): the job holds as many handles as it
##   may, so `mint!` had no room for the new builder.
## - 4, then a problem byte (1 disk full, 2 access denied, 3 another
##   problem) and the Windows error code (U32, 0 for none): the finished
##   file could not be written. The builder stays open.
##
## Codes 16 and above are contract violations, which `FileInternal` turns
## into a crash naming the call: 16 `open!` of a handle that is not fresh,
## 17 a builder that was finished, 18 a builder (and 19 a source file) that
## is not one of this job's, from an earlier job, 20 a range outside its
## source file, and 254 (`WrongContext`) a call from code that is not a
## worker preparation or task. Called there, `size!` answers 0, `read!`
## answers no bytes, and `mint!` a token that names nothing.
Hosted := [].{

	## The `len` bytes at `start` of the file behind `token`: exactly `len`
	## bytes, or none when the file can no longer be read. The list is fresh
	## and owned by Roc.
	read! : U64, U64, U64 => List(U8)

	## The size in bytes of the file behind `token` (a file the job was
	## sent, or one a builder finished).
	size! : U64 => U64

	## A fresh handle in the job's table, with no object behind it yet, for
	## `open!` to make a builder. When the job holds as many handles as it
	## may, the handle stays out of the table and `open!` answers 3.
	mint! : () => Box(U64)

	## Make the handle `token` a builder of a file named `name` (UTF-8) of
	## media type `mime`, starting with a copy of the range `start`, `len`
	## of the file behind `from`, or empty when `from` is 0. Answers 1 when
	## the range is more than a builder holds (checked before reading), 2,
	## 3, 16, 19 or 20.
	open! : U64, List(U8), List(U8), U64, U64, U64 => List(U8)

	## Append a copy of `bytes` to the builder `token`. Answers 1, 17 or 18.
	append! : U64, List(U8) => List(U8)

	## Append a copy of the range `start`, `len` of the file behind `file`
	## to the builder `token`. Answers 1 (checked before reading), 2, 17,
	## 18, 19 or 20.
	append_file! : U64, U64, U64, U64 => List(U8)

	## Finish the builder `token` into an immutable file behind the same
	## handle, which takes nothing more: `size!` and `read!` see the file.
	## Answers 4, 17 or 18.
	finish! : U64 => List(U8)
}
