import pf.Win

## Pure data, curated Fluent 2 palettes, category metadata, search filtering,
## collection sorting, and data-grid validation for the Fluent 2 Gallery.
GalleryData := [].{
	Theme : {
		key : Str,
		label : Str,
		accent_hex : Str,
		hue_turn : F32,
		summary : Str,
		accent : [SystemAccent, CustomAccent(Win.Ui.Rgb)],
		light : Win.Ui.Tokens,
		dark : Win.Ui.Tokens,
	}

	Category : {
		key : Str,
		label : Str,
		subtitle : Str,
		badge : Str,
		keywords : Str,
	}

	AppearanceChoice : {
		mode : Str,
		theme : Str,
		backdrop : Str,
	}

	CatalogRow : {
		key : Str,
		name : Str,
		category : Str,
		status : Str,
		tone : Win.Ui.SemanticTone,
		version : Str,
	}

	MetricRow : {
		id : U64,
		component : Str,
		group : Str,
		score : I32,
		coverage : Str,
		feedback : Win.Ui.Feedback,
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
			summary: "Restrained architectural steel-slate accent with crisp monochrome surfaces.",
			accent: CustomAccent(rgb(76, 90, 103)),
			light: { window: rgb(242, 244, 247), surface: rgb(250, 251, 252), text: rgb(26, 32, 38) },
			dark: { window: rgb(27, 32, 38), surface: rgb(37, 44, 52), text: rgb(236, 240, 244) },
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

	## The 7 WinUI 3 Gallery categories.
	categories : List(Category)
	categories = [
		{
			key: "tokens",
			label: "Tokens & Themes",
			subtitle: "Fluent 2 typography ramp, elevation surfaces, borders, radii, and semantic color tokens.",
			badge: "Design",
			keywords: "tokens themes typography display title heading body caption monospace tabular surfaces elevation elevated inset accent tint border radius swatch palette light dark colors",
		},
		{
			key: "basic-input",
			label: "Basic Input",
			subtitle: "Interactive push buttons, selection toggles, checkboxes, sliders, histogram range sliders, dropdowns, and hyperlinks.",
			badge: "9 controls",
			keywords: "basic input button standard accent subtle critical disabled checkbox aggregate mixed toggle switch radio group slider range histogram bins combo box dropdown link hyperlink",
		},
		{
			key: "text-pickers",
			label: "Text & Pickers",
			subtitle: "Single-line and password fields with validation, multiline text area, search box, civil date and time pickers, and clipboard copy.",
			badge: "6 controls",
			keywords: "text pickers text field password validation error disabled text area multiline search box date field picker calendar time clock copy button clipboard",
		},
		{
			key: "collections",
			label: "Collections & Data",
			subtitle: "Scrollable lists, sortable multi-column list views, hierarchical icon trees, and inline-editable tabular data grids.",
			badge: "4 controls",
			keywords: "collections data list box list view sortable columns pill tone tree view folder file icons data grid inline edit tabular heat map",
		},
		{
			key: "layout",
			label: "Layout & Navigation",
			subtitle: "Underline and segmented tabs, command toolbars, accordions, resizable split panes, auto-fill grids, wrap flows, dividers, and drop zones.",
			badge: "8 controls",
			keywords: "layout navigation tabs underline segmented icon badge toolbar separator expander accordion split pane grid autofill wrap divider file drop target",
		},
		{
			key: "status-overlays",
			label: "Status & Overlays",
			subtitle: "Severity banners, semantic pill badges, determinate and indeterminate progress indicators, menus, tooltips, and modal Fluent ContentDialogs.",
			badge: "8 controls",
			keywords: "status overlays info bar banner informational positive success warning critical badge progress bar ring determinate indeterminate menu button context menu tooltip dialog modal contentdialog",
		},
		{
			key: "graphics",
			label: "Graphics & Surfaces",
			subtitle: "Retained Direct2D vector canvas with linear gradients, interactive pan and zoom, mark picking, and animated viewport reset.",
			badge: "Vector 2D",
			keywords: "graphics surfaces canvas vector gradient linear pan zoom viewport animate reset view marks chart retained",
		},
	]

	default_category : Category
	default_category = categories.first() ?? {
		key: "tokens",
		label: "Tokens & Themes",
		subtitle: "Fluent 2 typography ramp, elevation surfaces, borders, radii, and semantic color tokens.",
		badge: "Design",
		keywords: "tokens themes",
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

	backdrop_label : Str -> Str
	backdrop_label = |backdrop| match backdrop {
		"mica" => "Mica"
		"mica-alt" => "Mica Alt"
		"acrylic" => "Acrylic"
		"glow" => "Ambient Glow"
		_ => "Solid"
	}

	appearance_for : AppearanceChoice -> Win.Ui.AppearanceProps
	appearance_for = |choice| {
		theme = find_theme(choice.theme)
		{
			scheme: match choice.mode {
				"light" => Light
				"dark" => Dark
				_ => FollowSystem
			},
			accent: theme.accent,
			palette: CustomPalette({ light: theme.light, dark: theme.dark }),
			caption: SystemCaption,
			corners: Rounded,
			backdrop: match choice.backdrop {
				"mica" => Mica
				"mica-alt" => MicaAlt
				"acrylic" => Acrylic
				"glow" =>
					ShaderBackdrop({
						shader: Win.asset("glow"),
						parameters: [
							{ name: "hue", value: theme.hue_turn },
							{ name: "strength", value: 1.0.F32 },
						],
					})
				_ => Solid
			},
		}
	}

	## Aggregate checkbox state from three independent flags.
	aggregate_state : Bool, Bool, Bool -> Win.Ui.CheckState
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

	next_sort : Win.Ui.ColumnSort, Str -> Win.Ui.ColumnSort
	next_sort = |current, column| match current {
		Ascending(col) if col == column => Descending(column)
		Descending(col) if col == column => Unsorted
		_ => Ascending(column)
	}

	sort_catalog : List(CatalogRow), Win.Ui.ColumnSort -> List(CatalogRow)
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
	project_tree : List(Win.Ui.TreeNode)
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

	## Initial rows for the inline-editable DataGrid.
	initial_metrics : List(MetricRow)
	initial_metrics = [
		{ id: 1, component: "Fluent Button", group: "Input", score: 96, coverage: "98.4%", feedback: Clear },
		{ id: 2, component: "Fluent Tabs", group: "Navigation", score: 84, coverage: "92.1%", feedback: Clear },
		{ id: 3, component: "Data Grid", group: "Collections", score: 71, coverage: "86.5%", feedback: Clear },
		{ id: 4, component: "Date Picker", group: "Pickers", score: 58, coverage: "79.0%", feedback: Clear },
		{ id: 5, component: "Content Dialog", group: "Overlays", score: 91, coverage: "95.0%", feedback: Clear },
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

	apply_metric_edit : MetricRow, Win.Ui.CellEdit -> MetricRow
	apply_metric_edit = |row, edit| match parse_score(edit.draft) {
		Ok(score) => { ..row, score, feedback: Clear }
		Err(EmptyDraft) => { ..row, feedback: Invalid("Enter a score from 0 to 100") }
		Err(NotAnInteger) => { ..row, feedback: Invalid("Score must be a whole number") }
		Err(OutOfRange) => { ..row, feedback: Invalid("Score must be between 0 and 100") }
	}

	heat_presentation : I32 -> Win.Ui.CellPresentation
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

	health_tone : I32 -> Win.Ui.SemanticTone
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
}

rgb : U8, U8, U8 -> Win.Ui.Rgb
rgb = |red, green, blue| { red, green, blue }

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

expect GalleryData.themes.len() == 6
expect GalleryData.themes.map(|t| t.key) == ["default", "iris", "forest", "amber", "rose", "slate"]
expect GalleryData.find_theme("iris").accent_hex == "#635BFF"
expect GalleryData.find_theme("unknown").key == "default"

expect GalleryData.categories.len() == 7
expect GalleryData.categories.map(|c| c.key) == ["tokens", "basic-input", "text-pickers", "collections", "layout", "status-overlays", "graphics"]
expect GalleryData.find_category("graphics").label == "Graphics & Surfaces"
expect GalleryData.find_category("missing").key == "tokens"

expect GalleryData.filter_categories("").len() == 7
expect GalleryData.filter_categories("  DIALOG ").map(|c| c.key) == ["status-overlays"]
expect GalleryData.filter_categories("histogram").map(|c| c.key) == ["basic-input"]
expect GalleryData.filter_categories("gradient").map(|c| c.key) == ["graphics"]
expect GalleryData.filter_categories("no-such-control").is_empty()

expect {
	chosen = GalleryData.appearance_for({ mode: "dark", theme: "forest", backdrop: "acrylic" })
	scheme_ok = chosen.scheme == Dark
	corners_ok = chosen.corners == Rounded
	backdrop_ok = match chosen.backdrop {
		Acrylic => Bool.True
		_ => Bool.False
	}
	accent_ok = match chosen.accent {
		CustomAccent(c) => c.red == 16 and c.green == 124 and c.blue == 16
		_ => Bool.False
	}
	scheme_ok and corners_ok and backdrop_ok and accent_ok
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
