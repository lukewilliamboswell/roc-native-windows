# The control: an app that lists the platform's own registrations checks.
# `scripts/build.roc` requires this to pass and each forged app beside it to
# fail, so a broken platform cannot pass for a refused forgery.
app [main, native] { pf: platform "../../platform/main.roc" }

import pf.Engine
import pf.Ui
import pf.Win

main = Engine.program_store({}, |_| store, |_| Ui.text("Forged registration probe"))

store = Engine.store(Probe, { a: Engine.cell(0.U64), b: Engine.cell(0.U64) }.Engine.Cells)

native = Win.Features.use([Win.Features.direct3d, Win.Features.http({ origins: ["https://example.com"] })])
