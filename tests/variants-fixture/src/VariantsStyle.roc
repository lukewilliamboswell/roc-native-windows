import pf.SignalsUi as Ui

## Fluent 2 layout for build variants: Mica backdrop, rounded corners and an elevated card.
VariantsStyle := {
	appearance : Ui.AppearanceProps ?? { backdrop: Mica, corners: Rounded },
	page : Ui.StackProps ?? { padding: 20, spacing: 14 },
	header : Ui.StackProps ?? { spacing: 12, align: Center, justify: SpaceBetween },
	title_row : Ui.StackProps ?? { spacing: 10, align: Center },
	title : Ui.TextProps ?? { style: Title },
	card : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 16, radius: 8 },
	card_body : Ui.StackProps ?? { spacing: 10 },
	section : Ui.TextProps ?? { style: BodyStrong },
	caption : Ui.TextProps ?? { style: Caption, tone: SecondaryText },
	mono : Ui.TextProps ?? { style: Monospace, numerals: Tabular },
	row : Ui.StackProps ?? { spacing: 10, align: Center },
	row_between : Ui.StackProps ?? { spacing: 10, align: Center, justify: SpaceBetween },
	controls : Ui.StackProps ?? { spacing: 12, stack_below: 560 },
	debug_card : Ui.PanelProps ?? { surface: Inset, border: Subtle, width: Fill, padding: 14, radius: 8 },
	debug_body : Ui.StackProps ?? { spacing: 6 },
	scope_card : Ui.PanelProps ?? { surface: Inset, border: Subtle, width: Fill, padding: 12, radius: 6 },
}
