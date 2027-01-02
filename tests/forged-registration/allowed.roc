# The control: an app that lists the platform's own grants checks.
# `scripts/build.roc` requires this to pass and each forged app beside it to
# fail, so a broken platform cannot pass for a refused forgery.
app [grants, main] { pf: platform "../../platform/main.roc" }

import pf.Grants
import pf.Signals
import pf.SignalsUi as Ui

main = Signals.program_store({}, |_| store, |_| Ui.text(Signals.const("Forged registration probe")))

store = Signals.store(Probe, { a: Signals.cell(0.U64), b: Signals.cell(0.U64) }.Signals.Cells)

grants = Grants.use([Grants.direct3d, Grants.http({ origins: ["https://example.com"] })])
