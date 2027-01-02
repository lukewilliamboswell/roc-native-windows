## Staged for pure tests only. Any attempted native effect is a test failure.
CmdHost := [].{
	mint! : () => Box(U64)
	mint! = || crash "roc-star: Windows effects unavailable"

	spawn! : U64, List(U8) => List(U8)
	spawn! = |_, _| crash "roc-star: Windows effects unavailable"

	output! : List(U8) => List(U8)
	output! = |_| crash "roc-star: Windows effects unavailable"

	read! : U64, U64, U64 => List(U8)
	read! = |_, _, _| crash "roc-star: Windows effects unavailable"

	write! : U64, List(U8) => List(U8)
	write! = |_, _| crash "roc-star: Windows effects unavailable"

	close_input! : U64 => List(U8)
	close_input! = |_| crash "roc-star: Windows effects unavailable"

	wait! : U64 => List(U8)
	wait! = |_| crash "roc-star: Windows effects unavailable"

	kill! : U64 => List(U8)
	kill! = |_| crash "roc-star: Windows effects unavailable"
}
