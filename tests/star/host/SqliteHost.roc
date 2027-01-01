## Staged for pure tests only. Any attempted native effect is a test failure.
SqliteHost := [].{
	open! : List(U8) => List(U8)
	open! = |_| crash "roc-star: Windows effects unavailable"

	boxed! : U64 => Box(U64)
	boxed! = |_| crash "roc-star: Windows effects unavailable"

	run! : U64, List(U8) => List(U8)
	run! = |_, _| crash "roc-star: Windows effects unavailable"
}
