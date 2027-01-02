app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.Grants
import pf.Tea
import pf.TeaUi as Ui
import pf.Video

grants : Grants.Config
grants = Grants.none

Model : { message : Str, active : Bool }

Msg : [VideoStatus(Video.Status)]

main : Tea.Program(Model, Msg)
main = Tea.program({
	init: || ({ message: "Loading", active: Bool.True }, Tea.none()),
	update: |_, VideoStatus(status)| ({ message: Str.inspect(status.state), active: Bool.False }, Tea.none()),
	view: |model| Ui.window(
		{},
		Ui.vstack(
			{},
			[
				Ui.text(model.message),
				Video.tea_view({
					description: Decorative,
					source: AssetSource("missing"),
					playback: if (model.active) Playing else Paused,
					on_status: Handle(|status| VideoStatus(status)),
				}),
			],
		),
	),
})
