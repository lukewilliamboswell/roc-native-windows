import pf.SignalsUi as Ui

## Plain system styling, kept compact so large scenarios stay cheap to lay out.
BenchStyle := {
	page : Ui.StackProps ?? { padding: 12, spacing: 8 },
	commands : Ui.StackProps ?? { spacing: 6 },
	title : Ui.TextProps ?? { style: Heading },
	rows : Ui.StackProps ?? { spacing: 2 },
	row : Ui.StackProps ?? { spacing: 6 },
	row_panel : Ui.PanelProps ?? { border: Outline, padding: 2 },
	level : Ui.PanelProps ?? { border: Outline, padding: 2 },
	level_stack : Ui.StackProps ?? { spacing: 2 },
	long_text : Ui.TextProps ?? { overflow: Wrap },
	packaged : Ui.TextProps ?? {
		style: Monospace,
		font: PackagedFont({ asset: Ui.asset("bench-font"), family: "IBM Plex Mono" }),
	},
	ticker : Ui.TextProps ?? { style: Caption, tone: SecondaryText },
}
