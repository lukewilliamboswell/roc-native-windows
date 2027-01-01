app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.Grants
import pf.Tea
import pf.TeaUi as Ui

## Entry program mounting the counter with initial state `0`.
main : Tea.Program(Model, Msg)
main = Tea.program({ init, update, view })

## Capabilities granted to Counter: image decoding only for the bundled icon.
grants : Grants.Config
grants = Grants.use([Grants.image_codecs])

## The signed tally shown in the window.
Model : I64

## User actions that change the tally.
Msg : [Increment, Decrement, Reset]

init : () -> (Model, Tea.Cmd(Msg))
init = || (0.I64, Tea.none())

update : Model, Msg -> (Model, Tea.Cmd(Msg))
update = |count, msg| {
	next = match msg {
		Increment => count + 1
		Decrement => count - 1
		Reset => 0
	}
	(next, Tea.none())
}

## Fluent 2 layout and typography defaults with a Mica window backdrop.
CounterStyle := {
	appearance : Ui.AppearanceProps ?? { backdrop: Mica, corners: Rounded },
	page : Ui.StackProps ?? { padding: 20, spacing: 12 },
	header : Ui.StackProps ?? { spacing: 12, align: Center },
	commands : Ui.StackProps ?? { spacing: 8, stack_below: 284 },
	title : Ui.TextProps ?? { style: Title },
	readout_panel : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 20, radius: 8 },
	readout_body : Ui.StackProps ?? { spacing: 12 },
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
view : Model -> Ui.View(Msg)
view = |count| {
	design = CounterStyle.{}
	badge = count_badge(count)
	Ui.window(
		{
			appearance: design.appearance,
			startup: { size: Size({ width: 480, height: 304 }), position: Centered },
			min_size: Constrained({ width: Dip(320), height: Dip(240) }),
			max_size: Constrained({ width: Dip(640), height: Dip(480) }),
		},
		Ui.vstack(
			design.page,
			[
				Ui.hstack(
					design.header,
					[
						Ui.asset_image(Ui.asset("app-art"), { description: Decorative, width: 32, height: 32 }),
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
									Ui.text_with("Count: ${count.to_str()}", design.readout),
									Ui.badge(badge.label, { tone: badge.tone }),
								],
							),
							Ui.hstack(
								design.commands,
								[
									Ui.button(
										"Decrease",
										{
											on_press: Handled(|_| Decrement),
											tooltip: "Decrease the count by one",
										},
									),
									Ui.button(
										"Reset",
										{
											on_press: Handled(|_| Reset),
											emphasis: Subtle,
											icon: IconGlyph(Refresh),
											tooltip: "Reset the count to zero",
										},
									),
									Ui.button(
										"Increase",
										{
											on_press: Handled(|_| Increment),
											emphasis: Accent,
											enter_action: WindowDefault,
											icon: IconGlyph(Add),
											tooltip: "Increase the count by one",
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

## Updating the counter transitions cleanly across positive, negative, and reset.
expect {
	(s1, _) = update(0, Increment)
	(s2, _) = update(0, Decrement)
	(s3, _) = update(s1, Reset)
	(s1, s2, s3) == (1, -1, 0)
}
