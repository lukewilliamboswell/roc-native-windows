## A planner reaching a Windows effect fails the test immediately.
JobInputHost := [].{
	label_widths! : List(U8) => List(U8)
	label_widths! = |_| crash "roc-star: Windows effects unavailable"
	random! : U64 => List(U8)
	random! = |_| crash "roc-star: Windows effects unavailable"
	now! : () => List(U8)
	now! = || crash "roc-star: Windows effects unavailable"
	monotonic! : () => List(U8)
	monotonic! = || crash "roc-star: Windows effects unavailable"
}
