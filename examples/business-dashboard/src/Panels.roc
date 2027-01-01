import pf.Signals as Engine
import pf.Viz
import logic.Ledger
import Order
import Review

Panels := [].{
	Snapshot : [Draft, Frozen(Review.Frozen)]

	Document : { extension : Str, bytes : List(U8) }

	Destination : [Idle, Write(Document)]

	initial : Viz.Pick
	initial = Entity("freight")

	draft : Snapshot
	draft = Draft
	idle : Destination
	idle = Idle
	finance = {
		scenario: Engine.cell(Ledger.Scenario.{}),
		selection: Engine.cell(initial),
		calculation: Engine.cell(Bool.True),
		section: Engine.cell("pairs"),
		subset: Engine.cell(Bool.False),
		frozen: Engine.cell(draft),
		capture: Engine.cell(draft),
		destination: Engine.cell(idle),
		status: Engine.cell("Select a driver to inspect its effect on profit."),
	}.Engine.Cells
	waiting : Order.Result
	waiting = Waiting

	stock : Viz.Pick
	stock = Entity("stock")

	service = {
		picked: Engine.cell(stock),
		page: Engine.cell("owners"),
		retry: Engine.cell(Bool.True),
		compact: Engine.cell(Bool.False),
		upstream: Engine.cell(Bool.True),
		result: Engine.cell(waiting),
	}.Engine.Cells
}
