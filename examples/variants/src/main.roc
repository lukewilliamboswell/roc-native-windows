app [main, native] { pf: platform "../../../platform/main.roc" }

import Build
import VariantsStyle
import pf.Engine exposing [Elem, In, Root, State]
import pf.Win

main : Engine.Program(_)
main = Engine.program(|| Engine.state(0.I64, view))

native = Win.Features.use([])

design = VariantsStyle.{}

variant_badge : Build.Kind -> { label : Str, tone : Win.Ui.SemanticTone }
variant_badge = |kind| match kind {
	Release => { label: "Release", tone: Positive }
	Development => { label: "Dev", tone: Warning }
}

## Everything shown comes from `Build.config`, which was fixed when the app
## was built. Rebuild with another `--config` to change it.
view : State(In(Root, I64), I64) -> Elem(In(Root, I64))
view = |_state| {
	config = Build.config
	badge = variant_badge(config.kind)
	Win.Ui.window(
		{
			appearance: Engine.const(design.appearance),
			title: Engine.const(Win.Ui.WindowTitle.Title("Variants: ${config.label}")),
		},
		Win.Ui.vstack(
			design.page,
			[
				Win.Ui.hstack(
					design.header,
					[
						Win.Ui.text_with(Engine.const(config.label), design.title),
						Win.Ui.badge(Engine.const(badge.label), { tone: Engine.const(badge.tone) }),
					],
				),
				Win.Ui.panel(
					design.card,
					Win.Ui.vstack(
						design.card_body,
						[
							Win.Ui.text(Engine.const("Service: ${config.service}")),
							Win.Ui.divider({}),
							Win.Ui.text_with(Engine.const("Values in this window come from Build.config, chosen when the executable was built."), design.caption),
						].concat(debug_panel(config)),
					),
				),
			],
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
			Win.Ui.divider({}),
			Win.Ui.info_bar({
				severity: Engine.const(Warning),
				title: Engine.const("Development build active"),
				message: Engine.const("Diagnostic tools are compiled into this variant only and are excluded from release builds."),
			}),
			Win.Ui.panel(
				design.debug_card,
				Win.Ui.vstack(
					design.debug_body,
					[
						Win.Ui.text_with(Engine.const("Debug panel"), design.section),
						Win.Ui.text(Engine.const("Test account: ${account}")),
					],
				),
			),
		]
	} else {
		[]
	}

expect variant_badge(Release) == { label: "Release", tone: Positive }
expect variant_badge(Development) == { label: "Dev", tone: Warning }
