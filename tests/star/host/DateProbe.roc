import Signals exposing [Table]
import time.GregorianDate

## Only staged for tests. A generic builder alone would accept a date from
## another release of roc-time, so bind both sides to the platform's date.
DateProbe := [].{
	table : GregorianDate -> Table(U64, GregorianDate)
	table = |day| Table.empty({}).insert(1, day)
}
