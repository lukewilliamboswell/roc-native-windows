app [grants, main] { pf: platform "../../../platform/main.roc" }

import Build
import VariantsStyle
import pf.Engine exposing [Elem, In, Root, State]
import pf.Grants
import pf.Ui

main : Engine.Program(_)
main = Engine.program(|| Engine.state(0.I64, view))

grants = Grants.none

design = VariantsStyle.{}

variant_badge : Build.Kind -> { label : Str, tone : Ui.SemanticTone }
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
	Ui.window(
		{
			appearance: Engine.const(design.appearance),
			title: Engine.const(Ui.WindowTitle.Title("Variants: ${config.label}")),
		},
		Ui.vstack(
			design.page,
			[
				Ui.hstack(
					design.header,
					[
						Ui.text_with(Engine.const(config.label), design.title),
						Ui.badge(Engine.const(badge.label), { tone: Engine.const(badge.tone) }),
					],
				),
				Ui.panel(
					design.card,
					Ui.vstack(
						design.card_body,
						[
							Ui.text(Engine.const("Service: ${config.service}")),
							Ui.divider({}),
							Ui.text_with(Engine.const("Values in this window come from Build.config, chosen when the executable was built."), design.caption),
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
			Ui.divider({}),
			Ui.info_bar({
				severity: Engine.const(Warning),
				title: Engine.const("Development build active"),
				message: Engine.const("Diagnostic tools are compiled into this variant only and are excluded from release builds."),
			}),
			Ui.panel(
				design.debug_card,
				Ui.vstack(
					design.debug_body,
					[
						Ui.text_with(Engine.const("Debug panel"), design.section),
						Ui.text(Engine.const("Test account: ${account}")),
					],
				),
			),
		]
	} else {
		[]
	}

expect variant_badge(Release) == { label: "Release", tone: Positive }
expect variant_badge(Development) == { label: "Dev", tone: Warning }
