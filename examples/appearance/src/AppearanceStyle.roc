import pf.Win

## Layout for the gallery, on a 4/8/12/16/24 DIP scale. Settings cards are
## rounded Elevated panels with a subtle hairline border on the window ground.
## The accent stays on the controls that carry state: the default button,
## switches, the selected tab and the tinted sample surface.
AppearanceStyle := {
	page : Win.Ui.StackProps ?? { padding: 24, spacing: 16 },
	intro : Win.Ui.StackProps ?? { spacing: 8 },
	header : Win.Ui.StackProps ?? { spacing: 12, align: Center },
	title : Win.Ui.TextProps ?? { style: Title },
	subtitle : Win.Ui.TextProps ?? { tone: SecondaryText },
	columns : Win.Ui.StackProps ?? { spacing: 16, stack_below: 720 },
	section : Win.Ui.TextProps ?? { style: Heading },
	card : Win.Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: Axes({ x: 20, y: 16 }), radius: 8 },
	card_content : Win.Ui.StackProps ?? { spacing: 24 },
	group : Win.Ui.StackProps ?? { spacing: 12 },
	split : Win.Ui.StackProps ?? { spacing: 24, stack_below: 400 },
	half : Win.Ui.PanelProps ?? { surface: Transparent, width: Fill, padding: 0 },
	setting : Win.Ui.StackProps ?? { spacing: 4 },
	hint : Win.Ui.TextProps ?? { style: Caption, tone: SecondaryText },
	row : Win.Ui.StackProps ?? { spacing: 8, align: Center },
	icon_row : Win.Ui.StackProps ?? { spacing: 12, align: Center },
	wrap_row : Win.Ui.WrapProps ?? { spacing_x: 8, spacing_y: 8 },
	tones : Win.Ui.StackProps ?? { spacing: 16 },
	surfaces : Win.Ui.GridProps ?? { columns: AutoFill({ min_width: 260 }), column_gap: 16, row_gap: 16 },
	inset_sample : Win.Ui.PanelProps ?? { surface: Inset, border: Subtle, width: Fill, padding: 16, radius: 8 },
	tint_sample : Win.Ui.PanelProps ?? { surface: AccentTint, border: Subtle, width: Fill, padding: 16, radius: 8 },
	tab_page : Win.Ui.StackProps ?? { spacing: 10, padding: Axes({ x: 12, y: 12 }) },
	art : { width : U32, height : U32 } ?? { width: 32, height: 32 },
}
