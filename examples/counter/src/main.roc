app [main, native] { pf: platform "../../../platform/main.roc" }

import pf.Engine exposing [Elem, In, Root, State]
import pf.Win

main : Engine.Program(_)
main = Engine.program(|| Engine.state(0.I64, view))

native = Win.Features.use([Win.Features.image_codecs])

## Fluent 2 styling: Mica window backdrop, rounded corners and an elevated card.
CounterStyle := {
	appearance : Win.Ui.AppearanceProps ?? { backdrop: Mica, corners: Rounded },
	page : Win.Ui.StackProps ?? { padding: 24, spacing: 16 },
	header : Win.Ui.StackProps ?? { spacing: 12, align: Center },
	commands : Win.Ui.StackProps ?? { spacing: 8, stack_below: 284 },
	title : Win.Ui.TextProps ?? { style: Title },
	readout_panel : Win.Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 24, radius: 8 },
	readout_body : Win.Ui.StackProps ?? { spacing: 16 },
	readout_row : Win.Ui.StackProps ?? { spacing: 12, align: Center },
	readout : Win.Ui.TextProps ?? { style: Display, numerals: Tabular },
}

count_badge : I64 -> { label : Str, tone : Win.Ui.SemanticTone }
count_badge = |value|
	if value < 0 {
		{ label: "Negative", tone: Critical }
	} else if value > 0 {
		{ label: "Positive", tone: Positive }
	} else {
		{ label: "Zero", tone: Secondary }
	}

view : State(In(Root, I64), I64) -> Elem(In(Root, I64))
view = |count| {
	design = CounterStyle.{}
	value = count.signal()
	badge = value.map(count_badge)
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
							Win.Ui.hstack(
								design.readout_row,
								[
									Win.Ui.text_with(value.map(|n| "Count: ${n.to_str()}"), design.readout),
									Win.Ui.badge(badge.map(|item| item.label), { tone: badge.map(|item| item.tone) }),
								],
							),
							Win.Ui.hstack(
								design.commands,
								[
									Win.Ui.button(
										"Decrease",
										{
											on_press: count.update(|n| n - 1),
											tooltip: Engine.const("Decrease the count by one"),
										},
									),
									Win.Ui.button(
										"Reset",
										{
											on_press: count.update(|_| 0),
											emphasis: Subtle,
											icon: Engine.const(IconGlyph(Refresh)),
											tooltip: Engine.const("Reset the count to zero"),
										},
									),
									Win.Ui.button(
										"Increase",
										{
											on_press: count.update(|n| n + 1),
											emphasis: Accent,
											enter_action: WindowDefault,
											icon: Engine.const(IconGlyph(Add)),
											tooltip: Engine.const("Increase the count by one"),
										},
									),
								],
							),
						],
					),
				),
			],
		),
	)
}

expect count_badge(-3) == { label: "Negative", tone: Critical }
expect count_badge(0) == { label: "Zero", tone: Secondary }
expect count_badge(4) == { label: "Positive", tone: Positive }
