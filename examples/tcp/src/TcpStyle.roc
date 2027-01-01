import pf.SignalsUi as Ui

## "Wire": Fluent's neutral greys with the user's Windows accent, in light
## or dark mode as Windows is. The connection, the requests sent on it and
## the streamed response each sit on their own card; what crossed the wire
## reads as monospace on an inset well.
TcpStyle := {
	appearance : Ui.AppearanceProps ?? {
		accent: SystemAccent,
		corners: Rounded,
		backdrop: Mica,
		palette: CustomPalette({
			light: {
				window: { red: 243, green: 243, blue: 243 },
				surface: { red: 251, green: 251, blue: 251 },
				text: { red: 26, green: 26, blue: 26 },
			},
			dark: {
				window: { red: 32, green: 32, blue: 32 },
				surface: { red: 44, green: 44, blue: 44 },
				text: { red: 241, green: 241, blue: 241 },
			},
		}),
	},
	page : Ui.StackProps ?? { padding: 20, spacing: 14, align: Stretch },
	header : Ui.StackProps ?? { spacing: 4, align: Stretch },
	title : Ui.TextProps ?? { style: Title },
	subtitle : Ui.TextProps ?? { tone: SecondaryText },
	cards : Ui.StackProps ?? { spacing: 12, align: Stretch },
	card : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 16, radius: 8 },
	card_body : Ui.StackProps ?? { spacing: 10, align: Stretch },
	card_header : Ui.StackProps ?? { spacing: 8, align: Center, justify: SpaceBetween },
	card_title : Ui.TextProps ?? { style: Subtitle },
	explanation : Ui.TextProps ?? { tone: SecondaryText },
	endpoint : Ui.TextProps ?? { style: Monospace, tone: AccentText, width: Fill },
	form : Ui.StackProps ?? { spacing: 12, stack_below: 480, align: Center },
	actions : Ui.StackProps ?? { spacing: 8, stack_below: 360, align: Center },
	status : Ui.TextProps ?? { style: BodyStrong },
	well : Ui.PanelProps ?? { surface: Inset, border: Subtle, width: Fill, padding: 10, radius: 6 },
	output : Ui.ScrollViewProps ?? { height: Fixed(180), width: Fill },
	output_lines : Ui.StackProps ?? { spacing: 2 },
	output_line : Ui.TextProps ?? { style: Monospace, overflow: EllipsizeEnd, width: Fill },
}
