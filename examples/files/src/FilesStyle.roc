import pf.Win

## "Darkroom": graphite surfaces and a safelight orange, so scans and photos
## sit on a neutral dark ground. The main and comparison windows share it.
## The light tokens are a matching neutral set, used only if `scheme` changes.
FilesStyle := {
	appearance : Win.Ui.AppearanceProps ?? {
		scheme: Dark,
		accent: CustomAccent(FilesStyle.safelight),
		palette: CustomPalette({
			light: {
				window: { red: 242, green: 241, blue: 239 },
				surface: { red: 230, green: 228, blue: 225 },
				text: { red: 31, green: 30, blue: 29 },
			},
			dark: {
				window: FilesStyle.graphite,
				surface: { red: 35, green: 35, blue: 38 },
				text: { red: 232, green: 229, blue: 224 },
			},
		}),
		caption: CustomCaption(FilesStyle.graphite),
		corners: Rounded,
	},
	page : Win.Ui.StackProps ?? { padding: 12, spacing: 8, align: Stretch },
	header : Win.Ui.StackProps ?? { spacing: 10, align: Center },
	title : Win.Ui.TextProps ?? { style: Title, tone: AccentText },
	commands : Win.Ui.StackProps ?? { spacing: 8, stack_below: 480, align: Center },
	queue_panel : Win.Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, height: Fill, padding: 10, radius: 8 },
	queue_header : Win.Ui.StackProps ?? { spacing: 8, align: Center, justify: SpaceBetween },
	queue_title : Win.Ui.TextProps ?? { style: BodyStrong },
	details_panel : Win.Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, height: Fill, padding: 10, radius: 8 },
	details : Win.Ui.StackProps ?? { spacing: 6, align: Stretch },
	idle_status : Win.Ui.TextProps ?? { tone: SecondaryText },

	## A digest is one long token, so it ends with an ellipsis rather than
	## clipping. Its accessible name and the copy button keep the full value.
	digest : Win.Ui.TextProps ?? { style: Monospace, overflow: EllipsizeEnd },
	file_panel : Win.Ui.PanelProps ?? { surface: AccentTint, border: Subtle, width: Fill, padding: 8, radius: 8 },
	file_header : Win.Ui.StackProps ?? { spacing: 8, align: Center, justify: SpaceBetween },
	file_lines : Win.Ui.StackProps ?? { spacing: 2 },
	file_name : Win.Ui.TextProps ?? { style: Heading, tone: AccentText, overflow: EllipsizeEnd },
	file_size : Win.Ui.TextProps ?? { style: Caption, tone: SecondaryText, numerals: Tabular },
	caption : Win.Ui.TextProps ?? { style: Caption, tone: SecondaryText },
	progress_row : Win.Ui.StackProps ?? { spacing: 8, align: Center },
	comparison : Win.Ui.StackProps ?? { padding: 16, spacing: 12, align: Stretch },

	## The comparison guide is drawn in the accent with a graphite edge, so
	## it stays visible over light and dark parts of an image.
	guide : { line : Win.Ui.Rgb, edge : Win.Ui.Rgb } ?? { line: FilesStyle.safelight, edge: FilesStyle.graphite },
}.{

	## The orange of the original Files accent (151, 80, 22), lifted to
	## read on graphite.
	safelight : Win.Ui.Rgb
	safelight = { red: 230, green: 126, blue: 44 }

	graphite : Win.Ui.Rgb
	graphite = { red: 24, green: 24, blue: 26 }
}
