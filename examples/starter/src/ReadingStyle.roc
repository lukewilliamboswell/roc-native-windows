import pf.Ui

## Library theme and layout defaults for Reading List: warm paper grounds,
## ink text, oxblood accent, and the packaged Crimson Text title font.
ReadingStyle := {
	appearance : Ui.AppearanceProps ?? {
		accent: CustomAccent({ red: 122, green: 31, blue: 43 }),
		caption: AccentCaption,
		corners: Rounded,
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
	page : Ui.StackProps ?? { spacing: 12, padding: 16, align: Stretch },
	heading : Ui.StackProps ?? { spacing: 12, align: Center },
	entry_group : Ui.StackProps ?? { spacing: 4, align: Stretch },
	entry : Ui.StackProps ?? { spacing: 12, stack_below: 300, align: Center },
	page_title : Ui.TextProps ?? {
		style: Title,
		tone: AccentText,
		font: PackagedFont({ asset: Ui.asset("title-font"), family: "Crimson Text", face: Bold }),
	},
	entry_panel : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 14, radius: 8 },
	browse_panel : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 14, radius: 8 },
	list_panel : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 12, radius: 8 },
	browse : Ui.StackProps ?? { spacing: 10, align: Stretch },
}
