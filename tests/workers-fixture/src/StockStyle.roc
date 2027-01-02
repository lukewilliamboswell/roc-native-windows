import pf.SignalsUi as Ui

## "Ledger": slate surfaces with an amber accent that follow the Windows
## light or dark mode. Compact stock-count views share this appearance.
StockStyle := {
	appearance : Ui.AppearanceProps ?? {
		accent: CustomAccent(StockStyle.amber),
		corners: Rounded,
		palette: CustomPalette({
			light: {
				window: { red: 243, green: 245, blue: 248 },
				surface: { red: 230, green: 234, blue: 240 },
				text: { red: 24, green: 32, blue: 43 },
			},
			dark: {
				window: { red: 19, green: 24, blue: 31 },
				surface: { red: 29, green: 36, blue: 46 },
				text: { red: 226, green: 232, blue: 240 },
			},
		}),
	},
	page : Ui.StackProps ?? { padding: 12, spacing: 8, align: Stretch },
	header : Ui.StackProps ?? { spacing: 12, stack_below: 230, align: Center },
	commands : Ui.StackProps ?? { spacing: 8, stack_below: 300, align: Center },
	title : Ui.TextProps ?? { style: Title, tone: AccentText },
	metadata : Ui.TextProps ?? { tone: SecondaryText },
	grid_panel : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 10, radius: 8 },
	results_panel : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 10, radius: 8 },
	results : Ui.StackProps ?? { spacing: 6, align: Stretch },
	summary : Ui.TextProps ?? { style: Heading },
	metric : Ui.TextProps ?? { style: Monospace, tone: SecondaryText },

	## The variance meter fills with the accent over a translucent track of
	## the same color, so the track takes on the panel in either scheme.
	meter : { fill : Ui.Rgb, track_opacity : F32 } ?? { fill: StockStyle.amber, track_opacity: 0.22 },
}.{
	amber : Ui.Rgb
	amber = { red: 214, green: 138, blue: 18 }
}
