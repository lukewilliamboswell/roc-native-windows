## Staged for pure tests only. Any attempted native effect is a test failure.
DeviceHost := [].{
	serial! : U64, List(U8) => List(U8)
	serial! = |_, _| crash "roc-star: Windows effects unavailable"

	hid! : U64, List(U8) => List(U8)
	hid! = |_, _| crash "roc-star: Windows effects unavailable"

	boxed! : U64 => Box(U64)
	boxed! = |_| crash "roc-star: Windows effects unavailable"
}
