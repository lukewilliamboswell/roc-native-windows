# Forged: a record shaped like the platform's registration is not one.
app [main, native] { pf: platform "../../platform/main.roc" }

import pf.Engine
import pf.Ui
import pf.Win

main = Engine.program_store({}, |_| store, |_| Ui.text("Forged registration probe"))

store = Engine.store(Probe, { a: Engine.cell(0.U64), b: Engine.cell(0.U64) }.Engine.Cells)

native = Win.Features.use([{ register!: || 0 }])
