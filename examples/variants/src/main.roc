app [main, native] { pf: platform "../../../platform/main.roc" }

import Build
import pf.Engine exposing [Elem, In, Root, State]
import pf.Win

main : Engine.Program(_)
main = Engine.program(|| Engine.state(0.I64, view))

native = Win.Features.use([])

## Everything shown comes from `Build.config`, which was fixed when the app
## was built. Rebuild with another `--config` to change it.
view : State(In(Root, I64), I64) -> Elem(In(Root, I64))
view = |_state| {
	config = Build.config
	Win.Ui.window(
		{ title: Engine.const(Win.Ui.WindowTitle.Title("Variants: ${config.label}")) },
		Win.Ui.vstack(
			{ padding: 24, spacing: 12 },
			[
				Win.Ui.text_with(Engine.const(config.label), { style: Title }),
				Win.Ui.text(Engine.const("Service: ${config.service}")),
			].concat(debug_panel(config)),
		),
	)
}

## Present in a build whose variant turns it on. When the value is off at
## compile time, the panel's text is left out of the EXE altogether.
debug_panel : Build.Config -> List(Elem(In(Root, I64)))
debug_panel = |config|
	if config.debug_panel {
		account = if (config.test_account.is_empty()) "none" else config.test_account
		[
			Win.Ui.panel(
				{ border: Outline, width: Fill },
				Win.Ui.vstack(
					{ spacing: 4 },
					[
						Win.Ui.text_with(Engine.const("Debug panel"), { style: BodyStrong }),
						Win.Ui.text(Engine.const("Test account: ${account}")),
					],
				),
			),
		]
	} else {
		[]
	}
