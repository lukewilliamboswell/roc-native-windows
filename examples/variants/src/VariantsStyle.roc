import pf.Win

## Fluent 2 layout for build variants: Mica backdrop, rounded corners and an elevated card.
VariantsStyle := {
	appearance : Win.Ui.AppearanceProps ?? { backdrop: Mica, corners: Rounded },
	page : Win.Ui.StackProps ?? { padding: 24, spacing: 16 },
	header : Win.Ui.StackProps ?? { spacing: 12, align: Center },
	title : Win.Ui.TextProps ?? { style: Title },
	card : Win.Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 20, radius: 8 },
	card_body : Win.Ui.StackProps ?? { spacing: 12 },
	section : Win.Ui.TextProps ?? { style: BodyStrong },
	caption : Win.Ui.TextProps ?? { style: Caption, tone: SecondaryText },
	debug_card : Win.Ui.PanelProps ?? { surface: Inset, border: Subtle, width: Fill, padding: 16, radius: 8 },
	debug_body : Win.Ui.StackProps ?? { spacing: 6 },
}
