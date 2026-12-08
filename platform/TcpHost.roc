## The hosted functions behind `Win.Tcp`. Only `Tcp.roc` imports this
## module, so an app reaches them only through code that names `Tcp`: they
## are not in the job effects record (`Effects.job`) every app's worker
## entry references, and an app that never connects links none of the
## host's socket or TLS code (D11).
##
## Each is bound in the platform root (`main.roc`) and served by the
## Windows host (`host/src/effects/tcp/mod.rs`) on the worker thread
## running the job; a call that waits parks the job, which then holds no
## thread. Each answers `[0]` followed by its value, or one code byte and
## its payload, every number little-endian. `Tcp.roc` decodes them, and
## lists the codes.
TcpHost := [].{

	## Open a connection: `[0]` and the new connection's token (U64).
	connect! : List(U8) => List(U8)

	## The box of the connection the job just opened, by its token.
	boxed! : U64 => Box(U64)

	## At most `max` bytes, and never none: `[0]` and the bytes.
	read! : U64, U64 => List(U8)

	## The next line, without its line ending: `[0]` and the line.
	read_line! : U64 => List(U8)

	## Send every byte: `[0]`.
	write! : U64, List(U8) => List(U8)

	## Upgrade to TLS: `[0]`.
	start_tls! : U64 => List(U8)

	## Close now: `[0]`.
	close! : U64 => List(U8)
}
