## Staged for pure tests only. Any attempted native effect is a test failure.
TcpHost := [].{
	connect! : List(U8) => List(U8)
	connect! = |_| crash "roc-star: Windows effects unavailable"

	boxed! : U64 => Box(U64)
	boxed! = |_| crash "roc-star: Windows effects unavailable"

	read! : U64, U64 => List(U8)
	read! = |_, _| crash "roc-star: Windows effects unavailable"

	read_line! : U64 => List(U8)
	read_line! = |_| crash "roc-star: Windows effects unavailable"

	write! : U64, List(U8) => List(U8)
	write! = |_, _| crash "roc-star: Windows effects unavailable"

	start_tls! : U64 => List(U8)
	start_tls! = |_| crash "roc-star: Windows effects unavailable"

	close! : U64 => List(U8)
	close! = |_| crash "roc-star: Windows effects unavailable"
}
