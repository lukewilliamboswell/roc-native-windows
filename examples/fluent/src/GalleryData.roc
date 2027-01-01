import pf.Charts
import pf.Dashboard
import pf.FluentDataGrid
import pf.Format
import pf.Forms
import pf.SignalsUi as Ui

## Pure data, curated Fluent 2 palettes, category metadata, search filtering,
## collection sorting, drag-reorder helpers, command palette entries, chart
## datasets, and data-grid validation for the Fluent 2 Gallery.
GalleryData := [].{
	Theme : {
		key : Str,
		label : Str,
		accent_hex : Str,
		hue_turn : F32,
		summary : Str,
		accent : [SystemAccent, CustomAccent(Ui.Rgb)],
		light : Ui.Tokens,
		dark : Ui.Tokens,
	}

	Category : {
		key : Str,
		label : Str,
		subtitle : Str,
		badge : Str,
		keywords : Str,
		icon : Ui.Glyph,
	}

	AppearanceChoice : {
		mode : Str,
		theme : Str,
		backdrop : Str,
		density : Str,
		accent_caption : Bool,
		custom_palette : Bool,
		custom_accent : Bool,
		hue : I32,
		border : Str,
		corners : Str,
	}

	default_appearance : AppearanceChoice
	default_appearance = {
		mode: "system",
		theme: "default",
		backdrop: "mica",
		density: "standard",
		accent_caption: Bool.False,
		custom_palette: Bool.True,
		custom_accent: Bool.False,
		hue: 210,
		border: "system",
		corners: "rounded",
	}

	CatalogRow : {
		key : Str,
		name : Str,
		category : Str,
		status : Str,
		tone : Ui.SemanticTone,
		version : Str,
	}

	MetricRow : {
		id : U64,
		component : Str,
		group : Str,
		score : I32,
		coverage : Str,
		coverage_pct : U64,
		feedback : Ui.Feedback,
	}

	QueueItem : {
		key : Str,
		label : Str,
		hex : Str,
		role : Str,
	}

	DocTab : {
		key : Str,
		title : Str,
		dirty : Bool,
		summary : Str,
	}

	ScoreParseError : [EmptyDraft, NotAnInteger, OutOfRange]

	## Curated Fluent 2 themes, starting with Windows 11 Default (#0078D4).
	themes : List(Theme)
	themes = [
		{
			key: "default",
			label: "Windows 11 Default",
			accent_hex: "#0078D4",
			hue_turn: 0.57,
			summary: "Official Windows 11 Fluent 2 neutral greys with Communication Blue accent.",
			accent: CustomAccent(rgb(0, 120, 212)),
			light: { window: rgb(243, 243, 243), surface: rgb(251, 251, 251), text: rgb(27, 27, 27) },
			dark: { window: rgb(32, 32, 32), surface: rgb(43, 43, 43), text: rgb(255, 255, 255) },
		},
		{
			key: "iris",
			label: "Iris",
			accent_hex: "#635BFF",
			hue_turn: 0.68,
			summary: "Electric indigo accent paired with cool lavender-tinted Fluent surfaces.",
			accent: CustomAccent(rgb(99, 91, 255)),
			light: { window: rgb(244, 243, 251), surface: rgb(252, 252, 255), text: rgb(28, 26, 46) },
			dark: { window: rgb(26, 25, 38), surface: rgb(36, 35, 54), text: rgb(244, 243, 255) },
		},
		{
			key: "forest",
			label: "Forest",
			accent_hex: "#107C10",
			hue_turn: 0.33,
			summary: "Botanical green accent over calm sage-balanced light and deep pine dark layers.",
			accent: CustomAccent(rgb(16, 124, 16)),
			light: { window: rgb(241, 246, 242), surface: rgb(250, 253, 250), text: rgb(23, 35, 25) },
			dark: { window: rgb(25, 34, 27), surface: rgb(34, 46, 37), text: rgb(239, 248, 240) },
		},
		{
			key: "amber",
			label: "Amber",
			accent_hex: "#CA5010",
			hue_turn: 0.06,
			summary: "Warm terracotta-amber accent on sandstone light paper and espresso dark cards.",
			accent: CustomAccent(rgb(202, 80, 16)),
			light: { window: rgb(248, 244, 239), surface: rgb(255, 253, 249), text: rgb(40, 29, 22) },
			dark: { window: rgb(35, 29, 25), surface: rgb(48, 39, 33), text: rgb(250, 243, 236) },
		},
		{
			key: "rose",
			label: "Rose",
			accent_hex: "#C239B3",
			hue_turn: 0.85,
			summary: "Vibrant orchid-rose accent balanced with soft blush and plum-charcoal grounds.",
			accent: CustomAccent(rgb(194, 57, 179)),
			light: { window: rgb(248, 243, 247), surface: rgb(255, 252, 254), text: rgb(39, 26, 37) },
			dark: { window: rgb(35, 26, 34), surface: rgb(48, 35, 46), text: rgb(251, 240, 249) },
		},
		{
			key: "slate",
			label: "Slate",
			accent_hex: "#4C5A67",
			hue_turn: 0.58,
			summary: "Steel-slate accent paired with neutral monochrome surfaces.",
			accent: CustomAccent(rgb(76, 90, 103)),
			light: { window: rgb(242, 244, 247), surface: rgb(250, 251, 252), text: rgb(26, 32, 38) },
			dark: { window: rgb(27, 32, 38), surface: rgb(37, 44, 52), text: rgb(236, 240, 244) },
		},
		{
			key: "fluent",
			accent_hex: "System",
			hue_turn: 0.57,
			label: "Windows accent",
			summary: "Windows 11 greys with your system accent.",
			accent: SystemAccent,
			light: { window: rgb(243, 243, 243), surface: rgb(251, 251, 251), text: rgb(27, 27, 27) },
			dark: { window: rgb(32, 32, 32), surface: rgb(43, 43, 43), text: rgb(255, 255, 255) },
		},
		{
			key: "library",
			accent_hex: "#7A1F2B",
			hue_turn: 0.98,
			label: "Library",
			summary: "Warm paper, ink and an oxblood accent.",
			accent: CustomAccent(rgb(122, 31, 43)),
			light: { window: rgb(251, 246, 236), surface: rgb(243, 234, 217), text: rgb(43, 33, 24) },
			dark: { window: rgb(34, 29, 25), surface: rgb(46, 39, 33), text: rgb(237, 227, 207) },
		},
		{
			key: "planner",
			accent_hex: "#3F51B5",
			hue_turn: 0.64,
			label: "Planner",
			summary: "Cool blue-grey with an indigo accent.",
			accent: CustomAccent(rgb(63, 81, 181)),
			light: { window: rgb(244, 246, 251), surface: rgb(232, 236, 245), text: rgb(30, 36, 51) },
			dark: { window: rgb(26, 29, 41), surface: rgb(36, 40, 56), text: rgb(227, 231, 242) },
		},
		{
			key: "terminal",
			accent_hex: "#26D0E0",
			hue_turn: 0.51,
			label: "Terminal",
			summary: "Near-black panes and a cyan prompt.",
			accent: CustomAccent(rgb(38, 208, 224)),
			light: { window: rgb(243, 241, 234), surface: rgb(232, 229, 219), text: rgb(30, 35, 38) },
			dark: { window: rgb(12, 15, 18), surface: rgb(21, 26, 31), text: rgb(214, 226, 231) },
		},
		{
			key: "ledger",
			accent_hex: "#D68A12",
			hue_turn: 0.1,
			label: "Ledger",
			summary: "Slate surfaces with an amber accent.",
			accent: CustomAccent(rgb(214, 138, 18)),
			light: { window: rgb(243, 245, 248), surface: rgb(230, 234, 240), text: rgb(24, 32, 43) },
			dark: { window: rgb(19, 24, 31), surface: rgb(29, 36, 46), text: rgb(226, 232, 240) },
		},
		{
			key: "darkroom",
			accent_hex: "#E67E2C",
			hue_turn: 0.07,
			label: "Darkroom",
			summary: "Graphite and a safelight orange.",
			accent: CustomAccent(rgb(230, 126, 44)),
			light: { window: rgb(242, 241, 239), surface: rgb(230, 228, 225), text: rgb(31, 30, 29) },
			dark: { window: rgb(24, 24, 26), surface: rgb(35, 35, 38), text: rgb(232, 229, 224) },
		},
	]

	default_theme : Theme
	default_theme = themes.first() ?? {
		key: "default",
		label: "Windows 11 Default",
		accent_hex: "#0078D4",
		hue_turn: 0.57,
		summary: "Official Windows 11 Fluent 2 neutral greys with Communication Blue accent.",
		accent: CustomAccent(rgb(0, 120, 212)),
		light: { window: rgb(243, 243, 243), surface: rgb(251, 251, 251), text: rgb(27, 27, 27) },
		dark: { window: rgb(32, 32, 32), surface: rgb(43, 43, 43), text: rgb(255, 255, 255) },
	}

	find_theme : Str -> Theme
	find_theme = |key| themes.find_first(|theme| theme.key == key) ?? default_theme

	## Category order is shared by the search list and the compact rail.
	categories : List(Category)
	categories = [
		{
			key: "tokens",
			label: "Tokens & Themes",
			subtitle: "Fluent 2 typography ramp, elevation surfaces, density scoping, Advanced custom controls, and semantic color tokens.",
			badge: "Design",
			keywords: "tokens themes typography display title heading body caption monospace tabular surfaces elevation elevated inset accent tint border radius swatch palette light dark colors density scope advanced custom",
			icon: Home,
		},
		{
			key: "appearance",
			label: "Appearance",
			subtitle: "Try a palette, change the title bar and set limits on window size.",
			badge: "Window",
			keywords: "accent hue theme palette border corners resize sizing maximize compact density motion animation preview progress ring",
			icon: Settings,
		},
		{
			key: "basic-input",
			label: "Basic Input",
			subtitle: "Push buttons, toggles, checkboxes, sliders, Forms NumberBox, paired range sliders, and guided 3-step Wizard.",
			badge: "Forms",
			keywords: "basic input button standard accent subtle critical disabled checkbox aggregate mixed toggle switch radio group slider range histogram bins combo box dropdown link hyperlink number box wizard stepper undo",
			icon: Edit,
		},
		{
			key: "text-pickers",
			label: "Text & Pickers",
			subtitle: "Validated Forms fields, masked inputs, AutoSuggestBox, SearchableComboBox, TagPicker, DateRangePicker, and clipboard copy.",
			badge: "Pickers",
			keywords: "text pickers text field password validation error disabled text area multiline search box date field picker calendar time clock copy button clipboard forms field mask auto suggest combo tag date range",
			icon: Calendar,
		},
		{
			key: "collections",
			label: "Collections & Data",
			subtitle: "Virtualized ListView, TreeView, multi-column TreeGrid, pinned/sortable custom-cell DataGrid, in-scene drag-reorder, and anchored flyouts.",
			badge: "Data",
			keywords: "collections data list box list view sortable columns pill tone tree view tree grid folder file icons data grid inline edit tabular heat map pinned custom cell drag drop reorder flyout",
			icon: Folder,
		},
		{
			key: "layout",
			label: "Layout & Navigation",
			subtitle: "KPI cards, gauges, stat strips, chips, pagination, Underline/Segmented/Document tabs, toolbars, accordions, split panes, and drop zones.",
			badge: "Shell",
			keywords: "layout navigation tabs underline segmented document closable icon badge toolbar separator expander accordion split pane grid autofill wrap divider file drop target kpi gauge stat strip chip pagination",
			icon: Filter,
		},
		{
			key: "status-overlays",
			label: "Status & Overlays",
			subtitle: "Severity banners, badges, progress indicators, skeletons, empty states, rich tooltips, teaching tips, passive toasts, menus, and ContentDialog.",
			badge: "Overlays",
			keywords: "status overlays info bar banner informational positive success warning critical badge progress bar ring determinate indeterminate menu button context menu tooltip dialog modal contentdialog skeleton empty state teaching tip toast announce",
			icon: Info,
		},
		{
			key: "graphics",
			label: "Graphics & Surfaces",
			subtitle: "Host-tokenized @viz.* vector canvas, Format locale readouts, micro-charts (sparkline, bullet), and core Charts (line, bar, donut).",
			badge: "Charts",
			keywords: "graphics surfaces canvas vector gradient linear pan zoom viewport animate reset view marks chart retained viz tokens sparkline bullet line bar donut format locale",
			icon: Star,
		},
	]

	default_category : Category
	default_category = categories.first() ?? {
		key: "tokens",
		label: "Tokens & Themes",
		subtitle: "Fluent 2 typography ramp, elevation surfaces, borders, radii, and semantic color tokens.",
		badge: "Design",
		keywords: "tokens themes",
		icon: Home,
	}

	find_category : Str -> Category
	find_category = |key| categories.find_first(|cat| cat.key == key) ?? default_category

	ascii_lower : Str -> Str
	ascii_lower = |value|
		Str.from_utf8_lossy(value.to_utf8().map(|byte| if (byte >= 'A' and byte <= 'Z') byte + 32 else byte))

	matches_category : Str, Category -> Bool
	matches_category = |query, category| {
		needle = ascii_lower(query.trim())
		if needle.is_empty() {
			Bool.True
		} else {
			ascii_lower(category.label).contains(needle)
				or ascii_lower(category.subtitle).contains(needle)
				or ascii_lower(category.keywords).contains(needle)
		}
	}

	filter_categories : Str -> List(Category)
	filter_categories = |query| categories.keep_if(|cat| matches_category(query, cat))

	mode_label : Str -> Str
	mode_label = |mode| match mode {
		"light" => "Light"
		"dark" => "Dark"
		_ => "System"
	}

	next_mode : Str -> Str
	next_mode = |mode| match mode {
		"system" => "light"
		"light" => "dark"
		_ => "system"
	}

	backdrop_label : Str -> Str
	backdrop_label = |backdrop| match backdrop {
		"mica" => "Mica"
		"mica-alt" => "Mica Alt"
		"acrylic" => "Acrylic"
		"glow" => "Ambient Glow"
		_ => "Solid"
	}

	next_backdrop : Str -> Str
	next_backdrop = |backdrop| match backdrop {
		"mica" => "mica-alt"
		"mica-alt" => "acrylic"
		"acrylic" => "solid"
		"solid" => "glow"
		_ => "mica"
	}

	density_for : Str -> Ui.Density
	density_for = |density| match density {
		"compact" => Compact
		"comfortable" => Comfortable
		_ => Standard
	}

	density_label : Str -> Str
	density_label = |density| match density {
		"compact" => "Compact"
		"comfortable" => "Comfortable"
		_ => "Standard"
	}

	breakpoint_label : Dashboard.Breakpoint -> Str
	breakpoint_label = |bp| match bp {
		Compact => "Compact"
		Medium => "Medium"
		Expanded => "Expanded"
		Wide => "Wide"
	}

	BoundsPreset : [GalleryPreset, UnboundedPreset, Min640x480Preset, CompactRangePreset]

	min_bounds_for : BoundsPreset -> Ui.WindowBounds
	min_bounds_for = |preset| match preset {
		GalleryPreset => Constrained({ width: Dip(480), height: Dip(480) })
		UnboundedPreset => Unbounded
		Min640x480Preset => Constrained({ width: Dip(640), height: Dip(480) })
		CompactRangePreset => Constrained({ width: Dip(480), height: Dip(360) })
	}

	max_bounds_for : BoundsPreset -> Ui.WindowBounds
	max_bounds_for = |preset| match preset {
		GalleryPreset => Unbounded
		UnboundedPreset => Unbounded
		Min640x480Preset => Unbounded
		CompactRangePreset => Constrained({ width: Dip(800), height: Dip(600) })
	}

	## Sweep a fixed saturation and brightness through six hue sectors.
	hue_accent : I32 -> Ui.Rgb
	hue_accent = |degrees| {
		hue = ((degrees % 360) + 360) % 360
		high = 200
		low = 56
		step = (high - low) * (hue % 60) // 60
		rise = low + step
		fall = high - step
		channels = match hue // 60 {
			0 => [high, rise, low]
			1 => [fall, high, low]
			2 => [low, high, rise]
			3 => [low, fall, high]
			4 => [rise, low, high]
			_ => [high, low, fall]
		}
		channel = |index| (channels.get(index) ?? low).to_u8_wrap()
		{ red: channel(0), green: channel(1), blue: channel(2) }
	}

	## Keep the inspector, token samples and window on the same accent.
	resolved_theme : AppearanceChoice -> Theme
	resolved_theme = |choice| {
		theme = find_theme(choice.theme)
		if (!choice.custom_accent) return theme
		color = hue_accent(choice.hue)
		digits = "0123456789ABCDEF".to_utf8()
		pair = |byte| [digits.get((byte // 16).to_u64()) ?? '0', digits.get((byte % 16).to_u64()) ?? '0']
		hex = Str.from_utf8_lossy(pair(color.red).concat(pair(color.green)).concat(pair(color.blue)))
		{ ..theme, accent: CustomAccent(color), accent_hex: "#${hex}", hue_turn: choice.hue.to_f32() / 360.F32, summary: "Custom hue at ${choice.hue.to_str()}°." }
	}

	appearance_for : AppearanceChoice -> Ui.AppearanceProps
	appearance_for = |choice| {
		theme = resolved_theme(choice)
		{
			scheme: match choice.mode {
				"light" => Light
				"dark" => Dark
				_ => FollowSystem
			},
			accent: theme.accent,
			palette: if (choice.custom_palette) CustomPalette({ light: theme.light, dark: theme.dark }) else SystemPalette,
			caption: if (choice.accent_caption) AccentCaption else SystemCaption,
			border: match choice.border {
				"accent" => AccentBorder
				"custom" => CustomBorder(hue_accent(choice.hue))
				"none" => NoBorder
				_ => SystemBorder
			},
			corners: match choice.corners {
				"rounded" => Rounded
				"small" => SmallRounded
				"square" => Square
				_ => SystemCorners
			},
			density: density_for(choice.density),
			backdrop: match choice.backdrop {
				"mica" => Mica
				"mica-alt" => MicaAlt
				"acrylic" => Acrylic
				"glow" =>
					ShaderBackdrop({
						shader: Ui.asset("glow"),
						parameters: [
							{ name: "hue", value: theme.hue_turn },
							{ name: "strength", value: 1.0.F32 },
						],
					})
				_ => Solid
			},
		}
	}

	## Command Palette actions across categories, themes, modes, density, and shell drawers.
	palette_commands : List(Dashboard.PaletteCommand)
	palette_commands = {
		commands : List(Dashboard.PaletteCommand)
		commands = [
			{ key: "cat:tokens", title: "Go to Tokens & Themes", group: "Categories", subtitle: "Typography, density scopes, and custom controls", icon: IconGlyph(Home), keywords: "tokens themes palette" },
			{ key: "cat:appearance", title: "Go to Appearance", group: "Categories", subtitle: "Palette, title bar and window size", icon: IconGlyph(Settings), keywords: "accent hue border corners controls motion" },
			{ key: "cat:basic-input", title: "Go to Basic Input", group: "Categories", subtitle: "Buttons, sliders, NumberBox, and 3-step Wizard", icon: IconGlyph(Edit), keywords: "input forms wizard numberbox" },
			{ key: "cat:text-pickers", title: "Go to Text & Pickers", group: "Categories", subtitle: "Validated fields, masks, AutoSuggest, TagPicker, DateRange", icon: IconGlyph(Calendar), keywords: "text pickers forms range tag" },
			{ key: "cat:collections", title: "Go to Collections & Data", group: "Categories", subtitle: "DataGrid pinning, TreeGrid, ListView, drag-reorder", icon: IconGlyph(Folder), keywords: "grid table tree drag drop" },
			{ key: "cat:layout", title: "Go to Layout & Navigation", group: "Categories", subtitle: "KPI cards, gauges, Document tabs, pagination", icon: IconGlyph(Filter), keywords: "layout kpi gauge tabs pagination" },
			{ key: "cat:status-overlays", title: "Go to Status & Overlays", group: "Categories", subtitle: "InfoBar, Skeleton, EmptyState, TeachingTip, Toasts, Dialog", icon: IconGlyph(Info), keywords: "status overlays toast dialog skeleton" },
			{ key: "cat:graphics", title: "Go to Graphics & Surfaces", group: "Categories", subtitle: "@viz.* canvas, Format readouts, sparklines, Charts", icon: IconGlyph(Star), keywords: "graphics charts canvas sparkline" },
			{ key: "mode:light", title: "Switch to Light Mode", group: "Appearance", shortcut: "Alt+L", icon: IconGlyph(Eye), keywords: "light scheme" },
			{ key: "mode:dark", title: "Switch to Dark Mode", group: "Appearance", shortcut: "Alt+D", icon: IconGlyph(Eye), keywords: "dark scheme" },
			{ key: "density:compact", title: "Density: Compact", group: "Density", subtitle: "28 DIP high-density controls", icon: IconGlyph(Filter), keywords: "compact dense" },
			{ key: "density:standard", title: "Density: Standard", group: "Density", subtitle: "32 DIP desktop default", icon: IconGlyph(Filter), keywords: "standard normal" },
			{ key: "density:comfortable", title: "Density: Comfortable", group: "Density", subtitle: "40 DIP touch-friendly spacing", icon: IconGlyph(Filter), keywords: "comfortable spacious" },
			{ key: "action:inspector", title: "Toggle Theme Inspector Drawer", group: "Shell", shortcut: "Ctrl+I", icon: IconGlyph(Settings), keywords: "drawer inspector properties" },
			{ key: "action:dialog", title: "Open ContentDialog", group: "Overlays", icon: IconGlyph(Info), keywords: "dialog modal preset" },
		]
		theme_commands : List(Dashboard.PaletteCommand)
		theme_commands = themes.map(
			|theme| {
				key: "theme:${theme.key}",
				title: "Theme: ${theme.label}",
				group: "Themes",
				subtitle: theme.accent_hex,
				icon: IconGlyph(Star),
				keywords: theme.summary,
			},
		)
		commands.concat(theme_commands)
	}

	## Aggregate checkbox state from three independent flags.
	aggregate_state : Bool, Bool, Bool -> Ui.CheckState
	aggregate_state = |a, b, c|
		if a and b and c {
			Checked
		} else if !a and !b and !c {
			Unchecked
		} else {
			Mixed
		}

	## Sample rows for the sortable ListView in Collections & Data.
	catalog_rows : List(CatalogRow)
	catalog_rows = [
		{ key: "button", name: "Button", category: "Input", status: "Stable", tone: Positive, version: "2.4" },
		{ key: "range-slider", name: "RangeSlider", category: "Input", status: "Preview", tone: Accent, version: "2.5" },
		{ key: "data-grid", name: "DataGrid", category: "Data", status: "Stable", tone: Positive, version: "2.4" },
		{ key: "date-picker", name: "DatePicker", category: "Pickers", status: "Review", tone: Warning, version: "2.3" },
		{ key: "info-bar", name: "InfoBar", category: "Status", status: "Stable", tone: Positive, version: "2.4" },
		{ key: "legacy-dialog", name: "OldDialog", category: "Overlay", status: "Deprecated", tone: Critical, version: "1.9" },
	]

	next_sort : Ui.ColumnSort, Str -> Ui.ColumnSort
	next_sort = |current, column| match current {
		Ascending(col) if col == column => Descending(column)
		Descending(col) if col == column => Unsorted
		_ => Ascending(column)
	}

	sort_catalog : List(CatalogRow), Ui.ColumnSort -> List(CatalogRow)
	sort_catalog = |rows, sort| match sort {
		Unsorted => rows
		Ascending(col) => insert_sort_catalog(rows, col, Bool.False)
		Descending(col) => insert_sort_catalog(rows, col, Bool.True)
	}

	catalog_field : CatalogRow, Str -> Str
	catalog_field = |row, col| match col {
		"category" => row.category
		"status" => row.status
		"version" => row.version
		_ => row.name
	}

	## Sample TreeView nodes using Segoe Fluent Icons.
	project_tree : List(Ui.TreeNode)
	project_tree = [
		{ key: "root-design", label: "Fluent 2", parent: Root, icon: IconGlyph(Star) },
		{ key: "dir-tokens", label: "Tokens", parent: ChildOf("root-design"), icon: IconGlyph(Folder) },
		{ key: "file-colors", label: "Colors.roc", parent: ChildOf("dir-tokens"), icon: IconGlyph(File) },
		{ key: "file-type", label: "Type.roc", parent: ChildOf("dir-tokens"), icon: IconGlyph(File) },
		{ key: "dir-controls", label: "Controls", parent: ChildOf("root-design"), icon: IconGlyph(Folder) },
		{ key: "file-buttons", label: "Buttons.roc", parent: ChildOf("dir-controls"), icon: IconGlyph(File) },
		{ key: "file-grid", label: "Grid.roc", parent: ChildOf("dir-controls"), icon: IconGlyph(File) },
		{ key: "file-settings", label: "Theme.json", parent: ChildOf("root-design"), icon: IconGlyph(Settings) },
	]

	## Multi-column hierarchical nodes for the virtualized Ui.tree_grid showcase.
	project_tree_grid : Set(Str) -> List(Ui.TreeGridNode)
	project_tree_grid = |expanded| [
		{
			key: "tg-root",
			parent: Root,
			expanded: expanded.contains("tg-root"),
			icon: "\u(E734)",
			cells: [
				Ui.list_cell("Fluent 2 Platform", {}),
				Ui.list_cell("Package", { tone: Secondary }),
				Ui.list_cell("100%", { tone: Positive, presentation: Pill }),
			],
		},
		{
			key: "tg-tokens",
			parent: ChildOf("tg-root"),
			expanded: expanded.contains("tg-tokens"),
			icon: "\u(E8B7)",
			cells: [
				Ui.list_cell("Design Tokens", {}),
				Ui.list_cell("Folder", { tone: Secondary }),
				Ui.list_cell("42 active", { tone: Accent, presentation: Pill }),
			],
		},
		{
			key: "tg-viz",
			parent: ChildOf("tg-tokens"),
			expanded: Bool.False,
			icon: "\u(E8A5)",
			cells: [
				Ui.list_cell("VizPalette.roc", {}),
				Ui.list_cell("Module", { tone: Secondary }),
				Ui.list_cell("WCAG AA", { tone: Positive, presentation: Pill }),
			],
		},
		{
			key: "tg-controls",
			parent: ChildOf("tg-root"),
			expanded: expanded.contains("tg-controls"),
			icon: "\u(E8B7)",
			cells: [
				Ui.list_cell("Virtual Collections", {}),
				Ui.list_cell("Folder", { tone: Secondary }),
				Ui.list_cell("0-grant", { tone: Positive, presentation: Pill }),
			],
		},
		{
			key: "tg-grid",
			parent: ChildOf("tg-controls"),
			expanded: Bool.False,
			icon: "\u(E8A5)",
			cells: [
				Ui.list_cell("FluentDataGrid.roc", {}),
				Ui.list_cell("Module", { tone: Secondary }),
				Ui.list_cell("100k rows", { tone: Accent, presentation: Pill }),
			],
		},
	]

	## Initial rows for the inline-editable DataGrid.
	initial_metrics : List(MetricRow)
	initial_metrics = [
		{ id: 1, component: "Fluent Button", group: "Input", score: 96, coverage: "98.4%", coverage_pct: 98, feedback: Clear },
		{ id: 2, component: "Fluent Tabs", group: "Navigation", score: 84, coverage: "92.1%", coverage_pct: 92, feedback: Clear },
		{ id: 3, component: "Data Grid", group: "Collections", score: 71, coverage: "86.5%", coverage_pct: 87, feedback: Clear },
		{ id: 4, component: "Date Picker", group: "Pickers", score: 58, coverage: "79.0%", coverage_pct: 79, feedback: Clear },
		{ id: 5, component: "Content Dialog", group: "Overlays", score: 91, coverage: "95.0%", coverage_pct: 95, feedback: Clear },
	]

	## Drag-reorderable palette priority queue for in-scene DnD showcase.
	initial_queue : List(QueueItem)
	initial_queue = [
		{ key: "default", label: "Communication Blue", hex: "#0078D4", role: "Primary" },
		{ key: "iris", label: "Iris Indigo", hex: "#635BFF", role: "Creative" },
		{ key: "forest", label: "Forest Botanical", hex: "#107C10", role: "Success" },
		{ key: "amber", label: "Amber Terracotta", hex: "#CA5010", role: "Warm" },
	]

	reorder_queue : List(QueueItem), Str, Str, [Before, Inside, After] -> List(QueueItem)
	reorder_queue = |items, source_key, target_key, placement| {
		if source_key == target_key {
			return items
		}
		moved = match items.find_first(|it| it.key == source_key) {
			Ok(it) => it
			Err(_) => return items
		}
		remaining = items.drop_if(|it| it.key == source_key)
		var $out = List.with_capacity(items.len())
		var $inserted = Bool.False
		for item in remaining {
			if item.key == target_key {
				match placement {
					Before => {
						$out = $out.append(moved).append(item)
						$inserted = Bool.True
					}
					Inside | After => {
						$out = $out.append(item).append(moved)
						$inserted = Bool.True
					}
				}
			} else {
				$out = $out.append(item)
			}
		}
		if !$inserted {
			$out = $out.append(moved)
		}
		$out
	}

	## Initial closable Document tabs for Layout & Navigation.
	initial_doc_tabs : List(DocTab)
	initial_doc_tabs = [
		{ key: "doc-tokens", title: "Tokens.roc", dirty: Bool.True, summary: "Unsaved semantic color & density token overrides." },
		{ key: "doc-shell", title: "Shell.roc", dirty: Bool.False, summary: "Adaptive NavigationView & BreadcrumbBar configuration." },
		{ key: "doc-charts", title: "Charts.roc", dirty: Bool.False, summary: "Retained @viz.* line, bar, and donut analytics." },
	]

	## Lookup options for Forms AutoSuggestBox, SearchableComboBox, and TagPicker.
	control_lookup_options : List(Forms.LookupOption(Str))
	control_lookup_options = [
		{ key: "data-grid", label: "DataGrid", subtitle: "Virtualized pinned grid", group: "Collections" },
		{ key: "tree-grid", label: "TreeGrid", subtitle: "Hierarchical multi-column grid", group: "Collections" },
		{ key: "number-box", label: "NumberBox", subtitle: "Decimal & expression input", group: "Forms" },
		{ key: "date-range", label: "DateRangePicker", subtitle: "Presets & dual calendar", group: "Forms" },
		{ key: "command-palette", label: "CommandPalette", subtitle: "Ctrl+K fuzzy launcher", group: "Dashboard" },
		{ key: "line-chart", label: "LineChart", subtitle: "@viz.* analytical series", group: "Charts" },
	]

	region_lookup_options : List(Forms.LookupOption(Str))
	region_lookup_options = [
		{ key: "us-west", label: "US West (Seattle)", subtitle: "Primary Fluent studio", group: "Americas" },
		{ key: "us-east", label: "US East (Virginia)", subtitle: "Low-latency edge", group: "Americas" },
		{ key: "eu-central", label: "EU Central (Frankfurt)", subtitle: "GDPR compliant", group: "Europe" },
		{ key: "ap-southeast", label: "Asia Pacific (Sydney)", subtitle: "ANZ regional hub", group: "APAC" },
	]

	tag_lookup_options : List(Forms.LookupOption(Str))
	tag_lookup_options = [
		{ key: "fluent2", label: "Fluent 2", subtitle: "WinUI 3 design tokens", group: "Design" },
		{ key: "uia", label: "UI Automation", subtitle: "Screen-reader parity", group: "Quality" },
		{ key: "dcomp", label: "DirectComposition", subtitle: "Single-surface 60 FPS", group: "Rendering" },
		{ key: "zero-grant", label: "Zero-Grant", subtitle: "Zero host capabilities", group: "Security" },
		{ key: "high-contrast", label: "High Contrast", subtitle: "WCAG AA tokens", group: "Quality" },
	]

	parse_score : Str -> Try(I32, ScoreParseError)
	parse_score = |draft| {
		trimmed = draft.trim()
		if trimmed.is_empty() {
			Err(EmptyDraft)
		} else {
			match I32.from_str(trimmed) {
				Ok(value) =>
					if value >= 0 and value <= 100 {
						Ok(value)
					} else {
						Err(OutOfRange)
					}
				Err(_) => Err(NotAnInteger)
			}
		}
	}

	apply_metric_edit : MetricRow, { draft : Str } -> MetricRow
	apply_metric_edit = |row, edit| match parse_score(edit.draft) {
		Ok(score) => { ..row, score, feedback: Clear }
		Err(EmptyDraft) => { ..row, feedback: Invalid("Enter a score from 0 to 100") }
		Err(NotAnInteger) => { ..row, feedback: Invalid("Score must be a whole number") }
		Err(OutOfRange) => { ..row, feedback: Invalid("Score must be between 0 and 100") }
	}

	## Numeric sort key for Engine.QueryPlan supporting Asc/Desc on Component, Category, and Score.
	metric_sort_key : MetricRow, FluentDataGrid.MultiSort -> I64
	metric_sort_key = |row, terms| match terms.first() {
		Ok({ column: "score", direction: Asc }) => row.score.to_i64()
		Ok({ column: "score", direction: Desc }) => 0 - row.score.to_i64()
		Ok({ column: "component", direction: Asc }) => str_order_code(row.component)
		Ok({ column: "component", direction: Desc }) => 0 - str_order_code(row.component)
		Ok({ column: "group", direction: Asc }) => str_order_code(row.group)
		Ok({ column: "group", direction: Desc }) => 0 - str_order_code(row.group)
		_ => row.id.to_i64_wrap()
	}

	heat_presentation : I32 -> Ui.CellPresentation
	heat_presentation = |score|
		if score >= 92 {
			Heat6
		} else if score >= 82 {
			Heat5
		} else if score >= 72 {
			Heat4
		} else if score >= 62 {
			Heat3
		} else if score >= 50 {
			Heat2
		} else {
			Heat1
		}

	health_label : I32 -> Str
	health_label = |score|
		if score >= 85 {
			"Excellent"
		} else if score >= 65 {
			"Good"
		} else {
			"Needs work"
		}

	health_tone : I32 -> Ui.SemanticTone
	health_tone = |score|
		if score >= 85 {
			Positive
		} else if score >= 65 {
			Warning
		} else {
			Critical
		}

	## Format a scale float like 1.00x cleanly.
	format_zoom : F32 -> Str
	format_zoom = |scale| {
		hundredths = (scale.to_f64() * 100.0).round_to_i64_try() ?? 0
		magnitude = hundredths.abs()
		whole = magnitude // 100
		frac = magnitude % 100
		frac_str = if (frac < 10) "0${frac.to_str()}" else frac.to_str()
		"${whole.to_str()}.${frac_str}x"
	}

	## Format a pan coordinate in whole DIPs.
	format_pan : F32 -> Str
	format_pan = |value| (value.to_f64().round_to_i64_try() ?? 0).to_str()

	## Locale preset lookup for the Graphics & Surfaces Format showcase.
	locale_for : Str -> Format.LocaleInfo
	locale_for = |key| match key {
		"de-DE" => Format.de_de
		"ja-JP" => Format.ja_jp
		_ => Format.en_us
	}

	format_demo_readouts : Str -> { compact_val : Str, currency_val : Str, delta_val : Str, bytes_val : Str, duration_val : Str }
	format_demo_readouts = |locale_key| {
		locale = locale_for(locale_key)
		{
			compact_val: Format.compact(1_480_000.0, { locale, max_decimals: 1 }),
			currency_val: Format.currency(84250.75, { locale, decimals: locale.currency_decimals }),
			delta_val: Format.delta(0.142, { locale, kind: DeltaPercent, decimals: 1 }),
			bytes_val: Format.bytes(6_815_744, { locale, base: BinaryIec, decimals: 1 }),
			duration_val: Format.duration_ms(4120, {}),
		}
	}

	## Charts datasets for Graphics & Surfaces.
	spark_fps_values : List(F64)
	spark_fps_values = [58.2, 59.4, 60.0, 59.8, 60.0, 59.6, 60.0, 60.0, 59.9, 60.0]

	spark_frame_ms : List(F64)
	spark_frame_ms = [5.1, 4.4, 3.9, 4.2, 3.6, 3.8, 3.4, 3.7]

	throughput_line_series : List(Charts.LineSeries)
	throughput_line_series = [
		{
			key: "dcomp",
			label: "DirectComposition",
			points: [
				{ x: 1.0, y: 42.0 },
				{ x: 2.0, y: 51.0 },
				{ x: 3.0, y: 57.0 },
				{ x: 4.0, y: 60.0 },
				{ x: 5.0, y: 60.0 },
				{ x: 6.0, y: 60.0 },
			],
		},
		{
			key: "legacy",
			label: "Legacy GDI",
			points: [
				{ x: 1.0, y: 24.0 },
				{ x: 2.0, y: 29.0 },
				{ x: 3.0, y: 31.0 },
				{ x: 4.0, y: 34.0 },
				{ x: 5.0, y: 33.0 },
				{ x: 6.0, y: 35.0 },
			],
		},
	]

	bar_categories : List(Str)
	bar_categories = ["Input", "Forms", "Data", "Shell", "Charts"]

	bar_series : List(Charts.BarSeries)
	bar_series = [
		{ key: "controls", label: "Controls", values: [14.0, 11.0, 9.0, 16.0, 12.0] },
		{ key: "specs", label: "Specs", values: [12.0, 9.0, 11.0, 13.0, 10.0] },
	]

	donut_slices : List(Charts.PieSlice)
	donut_slices = [
		{ key: "roc-ui", label: "Roc UI Layer", value: 68.0 },
		{ key: "scene", label: "Direct2D Scene", value: 22.0 },
		{ key: "os", label: "Opt-in OS Grants", value: 10.0 },
	]

	## Canvas node marks for the Graphics & Surfaces page.
	CanvasNode : { id : U32, label : Str, role : Str, x : F32, y : F32, value : Str }

	canvas_nodes : List(CanvasNode)
	canvas_nodes = [
		{ id: 0, label: "Tokens", role: "Palette & Type", x: 110.0, y: 120.0, value: "42 tokens" },
		{ id: 1, label: "Primitives", role: "D2D + DComp", x: 295.0, y: 80.0, value: "60 FPS" },
		{ id: 2, label: "Controls", role: "Fluent 2 UI", x: 485.0, y: 140.0, value: "36 widgets" },
		{ id: 3, label: "Surfaces", role: "Mica & Shaders", x: 670.0, y: 95.0, value: "5 backdrops" },
	]

	find_canvas_node : U32 -> CanvasNode
	find_canvas_node = |id| canvas_nodes.find_first(|n| n.id == id) ?? {
		id: 0,
		label: "Tokens",
		role: "Palette & Type",
		x: 110.0,
		y: 120.0,
		value: "42 tokens",
	}

	## Serialize DataGrid metric rows to RFC 4180 CSV for disk export.
	metrics_to_csv : List(MetricRow) -> Str
	metrics_to_csv = |rows| {
		var $lines = ["Component,Category,Score,Coverage,Health"]
		for row in rows {
			line = "${csv_cell(row.component)},${csv_cell(row.group)},${row.score.to_str()},${csv_cell(row.coverage)},${csv_cell(health_label(row.score))}"
			$lines = $lines.append(line)
		}
		"${Str.join_with($lines, "\n")}\n"
	}
}

csv_cell : Str -> Str
csv_cell = |value|
	if value.contains(",") or value.contains("\"") or value.contains("\n") or value.contains("\r") {
		escaped = Str.join_with(value.split_on("\""), "\"\"")
		"\"${escaped}\""
	} else {
		value
	}

rgb : U8, U8, U8 -> Ui.Rgb
rgb = |red, green, blue| { red, green, blue }

str_order_code : Str -> I64
str_order_code = |text| {
	bytes = text.to_utf8()
	b0 = (bytes.get(0) ?? 0).to_i64()
	b1 = (bytes.get(1) ?? 0).to_i64()
	b2 = (bytes.get(2) ?? 0).to_i64()
	b3 = (bytes.get(3) ?? 0).to_i64()
	b0 * 16_777_216 + b1 * 65_536 + b2 * 256 + b3
}

str_less_than : Str, Str -> Bool
str_less_than = |a, b| {
	left = a.to_utf8()
	right = b.to_utf8()
	limit = if (left.len() < right.len()) left.len() else right.len()
	var $i = 0.U64
	while $i < limit {
		lb = left.get($i) ?? 0
		rb = right.get($i) ?? 0
		if lb != rb {
			return lb < rb
		}
		$i = $i + 1
	}
	left.len() < right.len()
}

insert_sort_catalog : List(GalleryData.CatalogRow), Str, Bool -> List(GalleryData.CatalogRow)
insert_sort_catalog = |rows, col, descending| {
	var $sorted = []
	for row in rows {
		key = GalleryData.catalog_field(row, col)
		var $next = []
		var $placed = Bool.False
		for existing in $sorted {
			existing_key = GalleryData.catalog_field(existing, col)
			comes_before = if (descending) str_less_than(existing_key, key) else str_less_than(key, existing_key)
			if !$placed and comes_before {
				$next = $next.append(row)
				$placed = Bool.True
			}
			$next = $next.append(existing)
		}
		if !$placed {
			$next = $next.append(row)
		}
		$sorted = $next
	}
	$sorted
}

# --- Pure unit expects ---

expect GalleryData.themes.len() == 12
expect GalleryData.themes.map(|t| t.key) == ["default", "iris", "forest", "amber", "rose", "slate", "fluent", "library", "planner", "terminal", "ledger", "darkroom"]
expect GalleryData.find_theme("iris").accent_hex == "#635BFF"
expect GalleryData.find_theme("unknown").key == "default"

expect GalleryData.categories.len() == 8
expect GalleryData.categories.map(|c| c.key) == ["tokens", "appearance", "basic-input", "text-pickers", "collections", "layout", "status-overlays", "graphics"]
expect GalleryData.find_category("graphics").label == "Graphics & Surfaces"
expect GalleryData.find_category("missing").key == "tokens"

expect GalleryData.filter_categories("").len() == 8
expect GalleryData.filter_categories("  DIALOG ").map(|c| c.key) == ["status-overlays"]
expect GalleryData.filter_categories("histogram").map(|c| c.key) == ["basic-input"]
expect GalleryData.filter_categories("gradient").map(|c| c.key) == ["graphics"]
expect GalleryData.filter_categories("no-such-control").is_empty()

expect {
	chosen = GalleryData.appearance_for({ ..GalleryData.default_appearance, mode: "dark", theme: "forest", backdrop: "acrylic", density: "compact" })
	scheme_ok = chosen.scheme == Dark
	corners_ok = chosen.corners == Rounded
	density_ok = chosen.density == Compact
	backdrop_ok = match chosen.backdrop {
		Acrylic => Bool.True
		_ => Bool.False
	}
	accent_ok = match chosen.accent {
		CustomAccent(c) => c.red == 16 and c.green == 124 and c.blue == 16
		_ => Bool.False
	}
	scheme_ok and corners_ok and density_ok and backdrop_ok and accent_ok
}

expect GalleryData.aggregate_state(Bool.True, Bool.True, Bool.True) == Checked
expect GalleryData.aggregate_state(Bool.False, Bool.False, Bool.False) == Unchecked
expect GalleryData.aggregate_state(Bool.True, Bool.False, Bool.False) == Mixed

expect GalleryData.next_sort(Unsorted, "name") == Ascending("name")
expect GalleryData.next_sort(Ascending("name"), "name") == Descending("name")
expect GalleryData.next_sort(Descending("name"), "name") == Unsorted
expect GalleryData.next_sort(Ascending("name"), "status") == Ascending("status")

expect {
	asc = GalleryData.sort_catalog(GalleryData.catalog_rows, Ascending("name")).map(|r| r.name)
	desc = GalleryData.sort_catalog(GalleryData.catalog_rows, Descending("name")).map(|r| r.name)
	(asc.first() ?? "") == "Button" and (desc.first() ?? "") == "RangeSlider"
}

expect GalleryData.reorder_queue(GalleryData.initial_queue, "amber", "default", Before).map(|i| i.key) == ["amber", "default", "iris", "forest"]
expect GalleryData.reorder_queue(GalleryData.initial_queue, "default", "forest", After).map(|i| i.key) == ["iris", "forest", "default", "amber"]

expect GalleryData.parse_score("85") == Ok(85)
expect GalleryData.parse_score("  0 ") == Ok(0)
expect GalleryData.parse_score("") == Err(EmptyDraft)
expect GalleryData.parse_score("abc") == Err(NotAnInteger)
expect GalleryData.parse_score("140") == Err(OutOfRange)

expect GalleryData.heat_presentation(95) == Heat6
expect GalleryData.heat_presentation(75) == Heat4
expect GalleryData.heat_presentation(40) == Heat1
expect GalleryData.health_label(90) == "Excellent"
expect GalleryData.health_label(70) == "Good"
expect GalleryData.health_label(50) == "Needs work"
expect GalleryData.format_zoom(1.0) == "1.00x"
expect GalleryData.format_zoom(2.5) == "2.50x"
expect GalleryData.format_demo_readouts("en-US").compact_val == "1.5M"
expect GalleryData.format_demo_readouts("en-US").currency_val == "$84,250.75"
expect GalleryData.format_demo_readouts("de-DE").currency_val == "84.250,75 €"
expect GalleryData.palette_commands.len() == 27

## CSV export formats DataGrid rows with header and RFC 4180 quoting.
expect {
	csv = GalleryData.metrics_to_csv([
		{ id: 1, component: "Button, Primary", group: "Input", score: 95, coverage: "98%", coverage_pct: 98, feedback: Clear },
	])
	csv == "Component,Category,Score,Coverage,Health\n\"Button, Primary\",Input,95,98%,Excellent\n"
}

## The hue wheel wraps in both directions and drives all accent readouts.
expect {
	base = GalleryData.default_appearance
	theme = GalleryData.resolved_theme({ ..base, custom_accent: Bool.True, hue: 120 })
	channels = |color| [color.red, color.green, color.blue]
	theme.accent_hex == "#38C838" and channels(GalleryData.hue_accent(-120)) == channels(GalleryData.hue_accent(240))
}

## Title, border and palette switches are independent of the chosen theme.
expect {
	props = GalleryData.appearance_for({
		..GalleryData.default_appearance,
		theme: "ledger",
		custom_palette: Bool.False,
		accent_caption: Bool.True,
		border: "custom",
		hue: 0,
		corners: "small",
	})
	match (props.accent, props.palette, props.caption, props.border, props.corners) {
		(CustomAccent({ red: 214, green: 138, blue: 18 }), SystemPalette, AccentCaption, CustomBorder({ red: 200, green: 56, blue: 56 }), SmallRounded) => Bool.True
		_ => Bool.False
	}
}

## Compact limits constrain a restored window in both directions.
expect {
	match (GalleryData.min_bounds_for(CompactRangePreset), GalleryData.max_bounds_for(CompactRangePreset)) {
		(Constrained({ width: Dip(480), height: Dip(360) }), Constrained({ width: Dip(800), height: Dip(600) })) => Bool.True
		_ => Bool.False
	}
}

## Ambient Glow uses the custom hue when the accent override is on.
expect {
	props = GalleryData.appearance_for({ ..GalleryData.default_appearance, custom_accent: Bool.True, hue: 90, backdrop: "glow" })
	match props.backdrop {
		ShaderBackdrop(shader) => shader.parameters.map(|p| p.value) == [0.25, 1.0]
		_ => Bool.False
	}
}
