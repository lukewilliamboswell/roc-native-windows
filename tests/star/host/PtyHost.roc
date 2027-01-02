## Staged for pure tests only. Any attempted native effect is a test failure.
PtyHost := [].{
	kill! : U64 => List(U8)
	kill! = |_| crash "roc-star: Windows effects unavailable"

	mint! : () => Box(U64)
	mint! = || crash "roc-star: Windows effects unavailable"

	read! : U64 => List(U8)
	read! = |_| crash "roc-star: Windows effects unavailable"

	resize! : U64, U16, U16 => List(U8)
	resize! = |_, _, _| crash "roc-star: Windows effects unavailable"

	spawn! : U64, List(U8), U16, U16 => List(U8)
	spawn! = |_, _, _, _| crash "roc-star: Windows effects unavailable"

	wait! : U64 => List(U8)
	wait! = |_| crash "roc-star: Windows effects unavailable"

	write! : U64, List(U8) => List(U8)
	write! = |_, _| crash "roc-star: Windows effects unavailable"

	writer! : U64, U64 => List(U8)
	writer! = |_, _| crash "roc-star: Windows effects unavailable"
}
