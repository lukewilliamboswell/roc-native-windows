import pf.SignalsUi as Ui

## "Darkroom": graphite surfaces and a safelight orange, so scans and photos
## sit on a neutral dark ground. The main and comparison windows share it.
## The light tokens are a matching neutral set, used only if `scheme` changes.
FilesStyle := {
	appearance : Ui.AppearanceProps ?? {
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
	page : Ui.StackProps ?? { padding: 12, spacing: 8, align: Stretch },
	header : Ui.StackProps ?? { spacing: 10, align: Center },
	title : Ui.TextProps ?? { style: Title, tone: AccentText },
	commands : Ui.WrapProps ?? { spacing_x: 8, spacing_y: 8 },
	preview_frame : Ui.PanelProps ?? { surface: Inset, border: Subtle, width: Fill, padding: 8, radius: 8 },
	queue_panel : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, height: Fill, padding: 10, radius: 8 },
	queue_header : Ui.StackProps ?? { spacing: 8, align: Center, justify: SpaceBetween },
	queue_title : Ui.TextProps ?? { style: BodyStrong },
	details_panel : Ui.PanelProps ?? { surface: Elevated, border: Subtle, width: Fill, height: Fill, padding: 10, radius: 8 },
	details : Ui.StackProps ?? { spacing: 6, align: Stretch },
	idle_status : Ui.TextProps ?? { tone: SecondaryText },

	## A digest is one long token, so it ends with an ellipsis rather than
	## clipping. Its accessible name and the copy button keep the full value.
	digest : Ui.TextProps ?? { style: Monospace, overflow: EllipsizeEnd },
	file_panel : Ui.PanelProps ?? { surface: AccentTint, border: Subtle, width: Fill, padding: 8, radius: 8 },
	file_header : Ui.StackProps ?? { spacing: 8, align: Center, justify: SpaceBetween },
	file_lines : Ui.StackProps ?? { spacing: 2 },
	file_name : Ui.TextProps ?? { style: Heading, tone: AccentText, overflow: EllipsizeEnd },
	file_size : Ui.TextProps ?? { style: Caption, tone: SecondaryText, numerals: Tabular },
	caption : Ui.TextProps ?? { style: Caption, tone: SecondaryText },
	progress_row : Ui.StackProps ?? { spacing: 8, align: Center },
	comparison : Ui.StackProps ?? { padding: 16, spacing: 12, align: Stretch },

	## The comparison guide is drawn in the accent with a graphite edge, so
	## it stays visible over light and dark parts of an image.
	guide : { line : Ui.Rgb, edge : Ui.Rgb } ?? { line: FilesStyle.safelight, edge: FilesStyle.graphite },
}.{

	## The orange of the original Files accent (151, 80, 22), lifted to
	## read on graphite.
	safelight : Ui.Rgb
	safelight = { red: 230, green: 126, blue: 44 }

	graphite : Ui.Rgb
	graphite = { red: 24, green: 24, blue: 26 }
}
