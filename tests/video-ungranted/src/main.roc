app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui
import pf.Video

grants = Grants.none

main : Engine.Program(_)
main = Engine.program_store({}, |_| store, |_| view())

store = Engine.store(Denied, { message: Engine.cell("Loading"), active: Engine.cell(Bool.True) }.Engine.Cells)

cells = store.cells()

view = || Ui.window(
	{},
	Ui.vstack(
		{},
		[
			Ui.text(cells.message.signal()),
			Video.view({
				description: Decorative,
				source: Engine.const(AssetSource("missing")),
				playback: cells.active.signal().map(|on| if (on) Playing else Paused),
				on_status: Handle(Engine.handle(|status| [cells.message.set(Str.inspect(status.state)), cells.active.set(Bool.False)])),
			}),
		],
	),
)
