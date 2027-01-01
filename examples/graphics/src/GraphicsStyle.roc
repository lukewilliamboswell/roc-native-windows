import pf.SignalsUi as Ui

## Fluent 2 styling for the vector graphics showcase: Mica backdrop with
## rounded window corners and elevated radius-8 cards around each canvas.
GraphicsStyle := {
	appearance : Ui.AppearanceProps ?? {
		backdrop: Mica,
		corners: Rounded,
	},
	page : Ui.StackProps ?? { padding: 20, spacing: 10, align: Stretch },
	header : Ui.StackProps ?? { spacing: 4 },
	title : Ui.TextProps ?? { style: Title },
	subtitle : Ui.TextProps ?? { tone: SecondaryText },
	card : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 12, radius: 8 },
	pane_card : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, height: Fill, padding: 12, radius: 8 },
	toolbar_row : Ui.StackProps ?? { spacing: 12, align: Center, justify: SpaceBetween },
	readout_group : Ui.StackProps ?? { spacing: 4 },
	section_heading : Ui.TextProps ?? { style: BodyStrong },
	secondary : Ui.TextProps ?? { tone: SecondaryText },
	caption : Ui.TextProps ?? { style: Caption, tone: SecondaryText, numerals: Tabular },
}.{}
