## A planner reaching a Windows effect fails the test immediately.
WaitHost := [].{
	sleep! : U64 => List(U8)
	sleep! = |_| crash "roc-star: Windows effects unavailable"
}
