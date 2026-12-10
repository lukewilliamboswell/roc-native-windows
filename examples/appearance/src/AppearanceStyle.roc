import pf.Ui

## Layout for the gallery, on a 4/8/12/16/24 DIP scale. Settings cards are
## rounded Elevated panels with a subtle hairline border on the window ground.
## The accent stays on the controls that carry state: the default button,
## switches, the selected tab and the tinted sample surface.
AppearanceStyle := {
	page : Ui.StackProps ?? { padding: 24, spacing: 16 },
	intro : Ui.StackProps ?? { spacing: 8 },
	header : Ui.StackProps ?? { spacing: 12, align: Center },
	title : Ui.TextProps ?? { style: Title },
	subtitle : Ui.TextProps ?? { tone: SecondaryText },
	columns : Ui.StackProps ?? { spacing: 16, stack_below: 720 },
	section : Ui.TextProps ?? { style: Heading },
	card : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: Axes({ x: 20, y: 16 }), radius: 8 },
	card_content : Ui.StackProps ?? { spacing: 24 },
	group : Ui.StackProps ?? { spacing: 12 },
	split : Ui.StackProps ?? { spacing: 24, stack_below: 400 },
	half : Ui.PanelProps ?? { surface: Transparent, width: Fill, padding: 0 },
	setting : Ui.StackProps ?? { spacing: 4 },
	hint : Ui.TextProps ?? { style: Caption, tone: SecondaryText },
	row : Ui.StackProps ?? { spacing: 8, align: Center },
	icon_row : Ui.StackProps ?? { spacing: 12, align: Center },
	wrap_row : Ui.WrapProps ?? { spacing_x: 8, spacing_y: 8 },
	tones : Ui.StackProps ?? { spacing: 16 },
	surfaces : Ui.GridProps ?? { columns: AutoFill({ min_width: 260 }), column_gap: 16, row_gap: 16 },
	inset_sample : Ui.PanelProps ?? { surface: Inset, border: Subtle, width: Fill, padding: 16, radius: 8 },
	tint_sample : Ui.PanelProps ?? { surface: AccentTint, border: Subtle, width: Fill, padding: 16, radius: 8 },
	density_columns : Ui.GridProps ?? { columns: AutoFill({ min_width: 240 }), column_gap: 12, row_gap: 12 },
	density_sample : Ui.PanelProps ?? { surface: Inset, border: Subtle, width: Fill, padding: 12, radius: 8 },
	header_between : Ui.StackProps ?? { spacing: 12, align: Center, justify: SpaceBetween },
	tab_page : Ui.StackProps ?? { spacing: 10, padding: Axes({ x: 12, y: 12 }) },
	art : { width : U32, height : U32 } ?? { width: 32, height: 32 },
}
