import pf.SignalsUi as Ui

## "Console": Fluent's neutral greys with the user's Windows accent, in
## light or dark mode as Windows is. Each use of `Cmd` sits on its own
## card, and program output reads as monospace on an inset well.
CmdStyle := {
	appearance : Ui.AppearanceProps ?? {
		accent: SystemAccent,
		corners: Rounded,
		backdrop: Mica,
		palette: CustomPalette({
			light: {
				window: { red: 243, green: 243, blue: 243 },
				surface: { red: 249, green: 249, blue: 249 },
				text: { red: 27, green: 27, blue: 27 },
			},
			dark: {
				window: { red: 32, green: 32, blue: 32 },
				surface: { red: 43, green: 43, blue: 43 },
				text: { red: 242, green: 242, blue: 242 },
			},
		}),
	},
	page : Ui.StackProps ?? { padding: 20, spacing: 16, align: Stretch },
	header : Ui.StackProps ?? { spacing: 4, align: Stretch },
	title : Ui.TextProps ?? { style: Title },
	subtitle : Ui.TextProps ?? { tone: SecondaryText },
	cards : Ui.StackProps ?? { spacing: 12, align: Stretch },
	card : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 16, radius: 8 },
	card_body : Ui.StackProps ?? { spacing: 10, align: Stretch },
	card_header : Ui.StackProps ?? { spacing: 8, align: Center, justify: SpaceBetween },
	card_title : Ui.TextProps ?? { style: Subtitle },
	explanation : Ui.TextProps ?? { tone: SecondaryText },
	command_line : Ui.TextProps ?? { style: Monospace, tone: AccentText, width: Fill },
	actions : Ui.StackProps ?? { spacing: 8, stack_below: 360, align: Center },
	well : Ui.PanelProps ?? { surface: Inset, border: Subtle, width: Fill, padding: 10, radius: 6 },
	output : Ui.ScrollViewProps ?? { height: Fixed(150), width: Fill },
	output_lines : Ui.StackProps ?? { spacing: 2 },
	output_line : Ui.TextProps ?? { style: Monospace },
	facts : Ui.StackProps ?? { spacing: 4 },
	fact : Ui.TextProps ?? { style: Monospace },
	digest : Ui.TextProps ?? { style: Monospace, overflow: Wrap, width: Fill },
	status : Ui.TextProps ?? { style: BodyStrong },
	copy_feedback : Ui.TextProps ?? { style: Caption, tone: SecondaryText },
}
