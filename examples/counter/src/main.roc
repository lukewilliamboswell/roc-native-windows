app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.Engine exposing [Elem, In, Root, State]
import pf.Grants
import pf.Ui

## Entry program mounting the counter with initial state `0`.
main : Engine.Program(_)
main = Engine.program(|| Engine.state(0.I64, view))

## Capabilities granted to Counter: image decoding only for the bundled icon.
grants = Grants.use([Grants.image_codecs])

## Fluent 2 layout and typography defaults with a Mica window backdrop.
CounterStyle := {
	appearance : Ui.AppearanceProps ?? { backdrop: Mica, corners: Rounded },
	page : Ui.StackProps ?? { padding: 24, spacing: 16 },
	header : Ui.StackProps ?? { spacing: 12, align: Center },
	commands : Ui.StackProps ?? { spacing: 8, stack_below: 284 },
	title : Ui.TextProps ?? { style: Title },
	readout_panel : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 24, radius: 8 },
	readout_body : Ui.StackProps ?? { spacing: 16 },
	readout_row : Ui.StackProps ?? { spacing: 12, align: Center },
	readout : Ui.TextProps ?? { style: Display, numerals: Tabular },
}

## Map the current count to its badge label and semantic tone.
count_badge : I64 -> { label : Str, tone : Ui.SemanticTone }
count_badge = |value|
	if value < 0 {
		{ label: "Negative", tone: Critical }
	} else if value > 0 {
		{ label: "Positive", tone: Positive }
	} else {
		{ label: "Zero", tone: Secondary }
	}

## Root Counter window with readout, status badge, and increment/decrement/reset controls.
view : State(In(Root, I64), I64) -> Elem(In(Root, I64))
view = |count| {
	design = CounterStyle.{}
	value = count.signal()
	badge = value.map(count_badge)
	Ui.window(
		{
			appearance: Engine.const(design.appearance),
			min_size: Engine.const(Constrained({ width: Dip(320), height: Dip(240) })),
			max_size: Engine.const(Constrained({ width: Dip(640), height: Dip(480) })),
		},
		Ui.vstack(
			design.page,
			[
				Ui.hstack(
					design.header,
					[
						Ui.asset_image(Engine.const(Ui.asset("app-art")), { description: Decorative, width: 32, height: 32 }),
						Ui.text_with("Counter", design.title),
					],
				),
				Ui.panel(
					design.readout_panel,
					Ui.vstack(
						design.readout_body,
						[
							Ui.hstack(
								design.readout_row,
								[
									Ui.text_with(value.map(|n| "Count: ${n.to_str()}"), design.readout),
									Ui.badge(badge.map(|item| item.label), { tone: badge.map(|item| item.tone) }),
								],
							),
							Ui.hstack(
								design.commands,
								[
									Ui.button(
										"Decrease",
										{
											on_press: count.update(|n| n - 1),
											tooltip: Engine.const("Decrease the count by one"),
										},
									),
									Ui.button(
										"Reset",
										{
											on_press: count.update(|_| 0),
											emphasis: Subtle,
											icon: Engine.const(IconGlyph(Refresh)),
											tooltip: Engine.const("Reset the count to zero"),
										},
									),
									Ui.button(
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

## Negative values use the `Critical` semantic tone.
expect count_badge(-3) == { label: "Negative", tone: Critical }

## Zero uses the `Secondary` semantic tone.
expect count_badge(0) == { label: "Zero", tone: Secondary }

## Positive values use the `Positive` semantic tone.
expect count_badge(4) == { label: "Positive", tone: Positive }
