app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.Ui

main = Engine.program(|| Engine.state({}, |_| Ui.window({}, progress)))

grants = Grants.none

progress = Ui.progress_bar(Engine.const(Determinate({ completed: 1, total: 4 })), { label: "Transfer progress" })
