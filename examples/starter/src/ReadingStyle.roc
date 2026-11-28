import pf.Win

## The "Library" theme: warm paper, ink text, an oxblood accent and a serif title.
ReadingStyle := {
	appearance : Win.Ui.AppearanceProps ?? {
		accent: CustomAccent({ red: 122, green: 31, blue: 43 }),
		caption: AccentCaption,
		palette: CustomPalette({
			light: {
				window: { red: 251, green: 246, blue: 236 },
				surface: { red: 243, green: 234, blue: 217 },
				text: { red: 43, green: 33, blue: 24 },
			},
			dark: {
				window: { red: 34, green: 29, blue: 25 },
				surface: { red: 46, green: 39, blue: 33 },
				text: { red: 237, green: 227, blue: 207 },
			},
		}),
	},
	page : Win.Ui.StackProps ?? { spacing: 12, padding: 16 },
	heading : Win.Ui.StackProps ?? { spacing: 12 },
	entry : Win.Ui.StackProps ?? { spacing: 12, stack_below: 300 },
	page_title : Win.Ui.TextProps ?? {
		style: Display,
		tone: AccentText,
		font: PackagedFont({ asset: Win.asset("title-font"), family: "Crimson Text", face: Bold }),
	},
	entry_panel : Win.Ui.PanelProps ?? { surface: AccentTint, border: Outline, width: Fill, padding: 12 },
	browse_panel : Win.Ui.PanelProps ?? { surface: Inset, border: Outline, width: Fill, padding: 12 },
	browse : Win.Ui.StackProps ?? { spacing: 8 },
}
