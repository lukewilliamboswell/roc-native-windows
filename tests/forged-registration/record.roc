# Forged: a record shaped like the platform's grant is not one.
app [main, grants] { pf: platform "../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

main = Engine.program_store({}, |_| store, |_| Ui.text("Forged registration probe"))

store = Engine.store(Probe, { a: Engine.cell(0.U64), b: Engine.cell(0.U64) }.Engine.Cells)

grants = Grants.use([{ register!: || 0 }])
