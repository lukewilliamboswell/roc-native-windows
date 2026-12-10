# The control: an app that lists the platform's own grants checks.
# `scripts/build.roc` requires this to pass and each forged app beside it to
# fail, so a broken platform cannot pass for a refused forgery.
app [grants, main] { pf: platform "../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

main = Engine.program_store({}, |_| store, |_| Ui.text("Forged registration probe"))

store = Engine.store(Probe, { a: Engine.cell(0.U64), b: Engine.cell(0.U64) }.Engine.Cells)

grants = Grants.use([Grants.direct3d, Grants.http({ origins: ["https://example.com"] })])
