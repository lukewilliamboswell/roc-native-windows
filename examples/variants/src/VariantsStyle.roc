import pf.Ui

## Fluent 2 layout for build variants: Mica backdrop, rounded corners and an elevated card.
VariantsStyle := {
	appearance : Ui.AppearanceProps ?? { backdrop: Mica, corners: Rounded },
	page : Ui.StackProps ?? { padding: 24, spacing: 16 },
	header : Ui.StackProps ?? { spacing: 12, align: Center },
	title : Ui.TextProps ?? { style: Title },
	card : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 20, radius: 8 },
	card_body : Ui.StackProps ?? { spacing: 12 },
	section : Ui.TextProps ?? { style: BodyStrong },
	caption : Ui.TextProps ?? { style: Caption, tone: SecondaryText },
	debug_card : Ui.PanelProps ?? { surface: Inset, border: Subtle, width: Fill, padding: 16, radius: 8 },
	debug_body : Ui.StackProps ?? { spacing: 6 },
}
