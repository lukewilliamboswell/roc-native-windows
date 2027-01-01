import pf.SignalsUi as Ui

## The "Planner" theme: cool blue-grey paper, an indigo accent and title bar.
TodoStyle := {
	appearance : Ui.AppearanceProps ?? {
		accent: CustomAccent({ red: 63, green: 81, blue: 181 }),
		caption: AccentCaption,
		corners: Rounded,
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
	page : Ui.StackProps ?? { padding: 16, spacing: 12, align: Stretch },
	header : Ui.StackProps ?? { spacing: 12, align: Center },
	title : Ui.TextProps ?? { style: Title },
	summary : Ui.StackProps ?? { spacing: 16, stack_below: 304, align: Center },
	remaining : Ui.TextProps ?? { style: Heading, tone: AccentText },
	entry_panel : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 14, radius: 8 },
	entry : Ui.StackProps ?? { spacing: 12, align: Stretch },
	entry_title : Ui.StackProps ?? { spacing: 12, stack_below: 280, align: End },
	entry_due : Ui.StackProps ?? { spacing: 12, stack_below: 420 },
	filter_panel : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 12, radius: 8 },
	filter_stack : Ui.StackProps ?? { spacing: 10, align: Stretch },
	task_list : Ui.StackProps ?? { spacing: 8, align: Stretch },
	task_panel : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 12, radius: 8 },
	task : Ui.StackProps ?? { spacing: 8, align: Stretch },
	task_commands : Ui.StackProps ?? { spacing: 8, stack_below: 400, align: Center },
	task_due : Ui.StackProps ?? { spacing: 12, stack_below: 420 },
	task_meta : Ui.StackProps ?? { spacing: 8, align: Center },
	task_detail : Ui.TextProps ?? { style: Caption, tone: SecondaryText },
	notes_commands : Ui.StackProps ?? { spacing: 8, align: Center },
}
