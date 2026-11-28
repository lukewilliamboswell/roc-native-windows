import pf.Win

## Plain system styling, kept compact so large scenarios stay cheap to lay out.
BenchStyle := {
	page : Win.Ui.StackProps ?? { padding: 12, spacing: 8 },
	commands : Win.Ui.StackProps ?? { spacing: 6 },
	title : Win.Ui.TextProps ?? { style: Heading },
	rows : Win.Ui.StackProps ?? { spacing: 2 },
	row : Win.Ui.StackProps ?? { spacing: 6 },
	row_panel : Win.Ui.PanelProps ?? { border: Outline, padding: 2 },
	level : Win.Ui.PanelProps ?? { border: Outline, padding: 2 },
	level_stack : Win.Ui.StackProps ?? { spacing: 2 },
	long_text : Win.Ui.TextProps ?? { overflow: Wrap },
	packaged : Win.Ui.TextProps ?? {
		style: Monospace,
		font: PackagedFont({ asset: Win.asset("bench-font"), family: "IBM Plex Mono" }),
	},
	ticker : Win.Ui.TextProps ?? { style: Caption, tone: SecondaryText },
}
