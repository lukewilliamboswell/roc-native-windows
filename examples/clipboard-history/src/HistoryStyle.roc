import pf.SignalsUi as Ui

## Fluent 2 styling tokens for the Clipboard History example.
HistoryStyle := {
	appearance : Ui.AppearanceProps ?? {
		scheme: FollowSystem,
		accent: SystemAccent,
		corners: Rounded,
		backdrop: Mica,
		density: Standard,
	},
	page : Ui.StackProps ?? { spacing: 12, padding: 16, align: Stretch },
	header_row : Ui.StackProps ?? { spacing: 10, align: Center },
	toolbar_row : Ui.StackProps ?? { spacing: 8, stack_below: 640, align: Center },
	filter_pills : Ui.StackProps ?? { spacing: 6, align: Center },
	toolbar_panel : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 12, radius: 8 },
	pane_panel : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, height: Fill, padding: 12, radius: 8 },
	detail_body_panel : Ui.PanelProps ?? { surface: Inset, border: Subtle, width: Fill, padding: 12, radius: 6 },
	page_title : Ui.TextProps ?? { style: Title, tone: PrimaryText },
	section_heading : Ui.TextProps ?? { style: Subtitle, tone: PrimaryText },
	caption : Ui.TextProps ?? { style: Caption, tone: SecondaryText },
	body : Ui.TextProps ?? { style: Body, tone: PrimaryText, width: Fill },
	monospace_body : Ui.TextProps ?? { style: Monospace, tone: PrimaryText, width: Fill },
}
