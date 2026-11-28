import pf.Win

## "Terminal": a near-black developer tool with a cyan prompt accent. The
## light tokens are a matching paper terminal, used only if `scheme` changes.
HttpStyle := {
	appearance : Win.Ui.AppearanceProps ?? {
		scheme: Dark,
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
	page : Win.Ui.StackProps ?? { padding: 16, spacing: 12 },
	header : Win.Ui.StackProps ?? { spacing: 12 },
	title : Win.Ui.TextProps ?? { style: Title, tone: AccentText },
	request_panel : Win.Ui.PanelProps ?? { border: Outline, width: Fill, padding: 12 },
	request : Win.Ui.StackProps ?? { spacing: 8 },
	request_actions : Win.Ui.StackProps ?? { spacing: 8, stack_below: 260 },
	request_progress : Win.Ui.PanelProps ?? { width: Fill, padding: 0 },

	## A thin scan line. Windows draws progress bars light even in dark
	## windows, so the bar stays slim to keep it from dominating.
	progress_height : U32 ?? 4,
	response_panel : Win.Ui.PanelProps ?? { border: Outline, width: Fill, padding: 12 },
	response : Win.Ui.StackProps ?? { spacing: 8 },
	response_status : Win.Ui.TextProps ?? {
		style: Monospace,
		tone: AccentText,
		font: PackagedFont({ asset: Win.asset("response-font"), family: "IBM Plex Mono" }),
	},
	response_body : Win.Ui.TextProps ?? {
		style: Monospace,
		font: PackagedFont({ asset: Win.asset("response-font"), family: "IBM Plex Mono" }),
	},
}
