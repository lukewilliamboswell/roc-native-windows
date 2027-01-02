app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Grants
import pf.Tea
import pf.TeaUi as Ui

main : Tea.Program({}, {})
main = Tea.program({
	init: || ({}, Tea.none()),
	update: |m, _| (m, Tea.none()),
	view: |_| Ui.window({}, progress),
})

grants : Grants.Config
grants = Grants.none

progress : Ui.View({})
progress = Ui.progress_bar(Determinate({ completed: 1, total: 4 }), { label: "Transfer progress" })
