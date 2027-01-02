# Forged: a record shaped like the platform's grant is not one.
app [grants, main] { pf: platform "../../platform/main.roc" }

import pf.Grants
import pf.Signals
import pf.SignalsUi as Ui

main = Signals.program_store({}, |_| store, |_| Ui.text(Signals.const("Forged registration probe")))

store = Signals.store(Probe, { a: Signals.cell(0.U64), b: Signals.cell(0.U64) }.Signals.Cells)

grants = Grants.use([{ register!: || 0 }])
