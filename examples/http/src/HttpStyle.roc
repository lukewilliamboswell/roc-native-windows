import pf.Win

## "Terminal": a near-black developer tool with a cyan prompt accent. The
## light tokens are a matching paper terminal, used only if `scheme` changes.
HttpStyle := {
	appearance : Win.Ui.AppearanceProps ?? {
		scheme: Dark,
		corners: Rounded,
		accent: CustomAccent({ red: 38, green: 208, blue: 224 }),
		palette: CustomPalette({
			light: {
				window: { red: 243, green: 241, blue: 234 },
				surface: { red: 232, green: 229, blue: 219 },
				text: { red: 30, green: 35, blue: 38 },
			},
			dark: {
				window: { red: 12, green: 15, blue: 18 },
				surface: { red: 21, green: 26, blue: 31 },
				text: { red: 214, green: 226, blue: 231 },
			},
		}),
		caption: CustomCaption({ red: 12, green: 15, blue: 18 }),
	},
	page : Win.Ui.StackProps ?? { padding: 14, spacing: 10, align: Stretch },
	header_bar : Win.Ui.StackProps ?? { spacing: 10, align: Center, justify: SpaceBetween },
	header : Win.Ui.StackProps ?? { spacing: 10, align: Center },
	title : Win.Ui.TextProps ?? { style: Title, tone: AccentText },
	request_panel : Win.Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 12, radius: 8 },
	request : Win.Ui.StackProps ?? { spacing: 8, align: Stretch },
	request_actions : Win.Ui.StackProps ?? { spacing: 8, stack_below: 260, align: Center },
	request_progress : Win.Ui.PanelProps ?? { surface: Transparent, width: Fill, padding: 0 },

	## A thin scan line. Windows draws progress bars light even in dark
	## windows, so the bar stays slim to keep it from dominating.
	progress_height : U32 ?? 4,
	response_panel : Win.Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, padding: 12, radius: 8 },
	response : Win.Ui.StackProps ?? { spacing: 8, align: Stretch },
	response_header : Win.Ui.StackProps ?? { spacing: 8, align: Center, justify: SpaceBetween, stack_below: 260 },
	response_status : Win.Ui.TextProps ?? {
		style: Monospace,
		tone: AccentText,
		font: PackagedFont({ asset: Win.asset("response-font"), family: "IBM Plex Mono" }),
	},
	response_well : Win.Ui.PanelProps ?? { surface: Inset, border: Subtle, width: Fill, padding: 8, radius: 6 },
	response_scroll : Win.Ui.ScrollViewProps ?? { height: Fixed(108), width: Fill },
	response_body : Win.Ui.TextProps ?? {
		style: Monospace,
		width: Fill,
		font: PackagedFont({ asset: Win.asset("response-font"), family: "IBM Plex Mono" }),
	},
	copy_row : Win.Ui.StackProps ?? { spacing: 8, align: Center, stack_below: 260 },
	copy_feedback : Win.Ui.TextProps ?? { style: Caption, tone: SecondaryText },
	diagnostics : Win.Ui.StackProps ?? { spacing: 4, align: Stretch },
	diagnostic_heading : Win.Ui.TextProps ?? { style: BodyStrong },
	diagnostic_line : Win.Ui.TextProps ?? {
		style: Monospace,
		tone: SecondaryText,
		font: PackagedFont({ asset: Win.asset("response-font"), family: "IBM Plex Mono" }),
	},
}
