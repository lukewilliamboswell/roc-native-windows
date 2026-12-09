import pf.Win

## Fluent 2 styling for the vector graphics showcase: Mica backdrop with
## rounded window corners and elevated radius-8 cards around each canvas.
GraphicsStyle := {
	appearance : Win.Ui.AppearanceProps ?? {
		backdrop: Mica,
		corners: Rounded,
	},
	page : Win.Ui.StackProps ?? { padding: 20, spacing: 10, align: Stretch },
	header : Win.Ui.StackProps ?? { spacing: 4 },
	title : Win.Ui.TextProps ?? { style: Title },
	subtitle : Win.Ui.TextProps ?? { tone: SecondaryText },
	card : Win.Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 12, radius: 8 },
	pane_card : Win.Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, height: Fill, padding: 12, radius: 8 },
	toolbar_row : Win.Ui.StackProps ?? { spacing: 12, align: Center, justify: SpaceBetween },
	readout_group : Win.Ui.StackProps ?? { spacing: 4 },
	section_heading : Win.Ui.TextProps ?? { style: BodyStrong },
	secondary : Win.Ui.TextProps ?? { tone: SecondaryText },
	caption : Win.Ui.TextProps ?? { style: Caption, tone: SecondaryText, numerals: Tabular },
}.{}
