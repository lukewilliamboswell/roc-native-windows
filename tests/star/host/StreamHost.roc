## A planner reaching a Windows effect fails the test immediately.
StreamHost := [].{
	emit! : List(U8) => List(U8)
	emit! = |_| crash "roc-star: Windows effects unavailable"
}
