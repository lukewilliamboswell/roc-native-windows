app [main, native] { pf: platform "../../../platform/main.roc" }

import pf.Engine exposing [Elem, In, Root, State]
import pf.Win

main : Engine.Program(_)
main = Engine.program(|| Engine.state(0.I64, view))

native = Win.Features.use([Win.Features.image_codecs!])

## The plain Windows look: system accent, colors, font and light or dark mode.
CounterStyle := {
	appearance : Win.Ui.AppearanceProps ?? {},
	page : Win.Ui.StackProps ?? { padding: 24, spacing: 16 },
	header : Win.Ui.StackProps ?? { spacing: 12 },
	commands : Win.Ui.StackProps ?? { spacing: 8, stack_below: 284 },
	title : Win.Ui.TextProps ?? { style: Title },
	readout_panel : Win.Ui.PanelProps ?? { surface: Inset, border: Outline, width: Fill, padding: 24 },
	readout_body : Win.Ui.StackProps ?? { spacing: 16 },
	readout : Win.Ui.TextProps ?? { style: Display },
}

view : State(In(Root, I64), I64) -> Elem(In(Root, I64))
view = |count| {
	design = CounterStyle.{}
	Win.Ui.window(
		{ appearance: Engine.const(design.appearance) },
		Win.Ui.vstack(
			design.page,
			[
				Win.Ui.hstack(
					design.header,
					[
						Win.Ui.asset_image(Engine.const(Win.asset("app-art")), { description: Decorative, width: 32, height: 32 }),
						Win.Ui.text_with("Counter", design.title),
					],
				),
				Win.Ui.panel(
					design.readout_panel,
					Win.Ui.vstack(
						design.readout_body,
						[
							Win.Ui.text_with(count.signal().map(|value| "Count: ${value.to_str()}"), design.readout),
							Win.Ui.hstack(
								design.commands,
								[
									Win.Ui.button("Decrease", { on_press: count.update(|value| value - 1) }),
									Win.Ui.button("Reset", { on_press: count.update(|_| 0) }),
									Win.Ui.button("Increase", { on_press: count.update(|value| value + 1) }),
								],
							),
						],
					),
				),
			],
		),
	)
}
