## Staged for pure tests only. Any attempted native effect is a test failure.
AudioHost := [].{
	boxed! : U64 => Box(U64)
	boxed! = |_| crash "roc-star: Windows effects unavailable"

	open! : List(U8) => List(U8)
	open! = |_| crash "roc-star: Windows effects unavailable"

	write! : U64, List(F32) => U8
	write! = |_, _| crash "roc-star: Windows effects unavailable"
}
