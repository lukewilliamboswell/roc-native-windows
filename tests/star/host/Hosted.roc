## A planner reaching a Windows effect fails the test immediately.
Hosted := [].{
	read! : U64, U64, U64 => List(U8)
	read! = |_, _, _| crash "roc-star: Windows effects unavailable"
	size! : U64 => U64
	size! = |_| crash "roc-star: Windows effects unavailable"
	mint! : () => Box(U64)
	mint! = || crash "roc-star: Windows effects unavailable"
	open! : U64, List(U8), List(U8), U64, U64, U64 => List(U8)
	open! = |_, _, _, _, _, _| crash "roc-star: Windows effects unavailable"
	append! : U64, List(U8) => List(U8)
	append! = |_, _| crash "roc-star: Windows effects unavailable"
	append_file! : U64, U64, U64, U64 => List(U8)
	append_file! = |_, _, _, _| crash "roc-star: Windows effects unavailable"
	finish! : U64 => List(U8)
	finish! = |_| crash "roc-star: Windows effects unavailable"
}
