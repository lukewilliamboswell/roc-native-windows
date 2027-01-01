# Forged: app code cannot reach the host function inside a grant.
app [grants, main] { pf: platform "../../platform/main.roc" }

import pf.Grants
import pf.Signals
import pf.SignalsUi as Ui

main = Signals.program_store({}, |_| store, |_| Ui.text(Signals.const("Forged registration probe")))

store = Signals.store(Probe, { a: Signals.cell(0.U64), b: Signals.cell(0.U64) }.Signals.Cells)

grants = Grants.none

late = Grants.direct3d.register!
