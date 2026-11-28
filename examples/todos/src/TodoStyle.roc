import pf.Win

## The "Planner" theme: cool blue-grey paper, an indigo accent and title bar.
TodoStyle := {
	appearance : Win.Ui.AppearanceProps ?? {
		accent: CustomAccent({ red: 63, green: 81, blue: 181 }),
		caption: AccentCaption,
		palette: CustomPalette({
			light: {
				window: { red: 244, green: 246, blue: 251 },
				surface: { red: 232, green: 236, blue: 245 },
				text: { red: 30, green: 36, blue: 51 },
			},
			dark: {
				window: { red: 26, green: 29, blue: 41 },
				surface: { red: 36, green: 40, blue: 56 },
				text: { red: 227, green: 231, blue: 242 },
			},
		}),
	},
	page : Win.Ui.StackProps ?? { padding: 16, spacing: 12 },
	header : Win.Ui.StackProps ?? { spacing: 12 },
	title : Win.Ui.TextProps ?? { style: Title },
	summary : Win.Ui.StackProps ?? { spacing: 16, stack_below: 304 },
	remaining : Win.Ui.TextProps ?? { style: Heading, tone: AccentText },
	entry_panel : Win.Ui.PanelProps ?? { surface: AccentTint, border: Outline, width: Fill, padding: 12 },
	entry : Win.Ui.StackProps ?? { spacing: 12 },
	entry_title : Win.Ui.StackProps ?? { spacing: 12, stack_below: 280 },
	entry_due : Win.Ui.StackProps ?? { spacing: 12, stack_below: 420 },
	task_panel : Win.Ui.PanelProps ?? { surface: Inset, border: Outline, width: Fill, padding: 12 },
	task : Win.Ui.StackProps ?? { spacing: 8 },
	task_commands : Win.Ui.StackProps ?? { spacing: 8, stack_below: 400 },
	task_due : Win.Ui.StackProps ?? { spacing: 12, stack_below: 420 },
	task_detail : Win.Ui.TextProps ?? { style: Caption, tone: SecondaryText },
	notes_panel : Win.Ui.PanelProps ?? { surface: AccentTint, width: Fill },
	notes : Win.Ui.StackProps ?? { spacing: 12 },
	notes_commands : Win.Ui.StackProps ?? { spacing: 8 },
}
