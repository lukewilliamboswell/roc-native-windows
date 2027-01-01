## Translate native control attributes and events at the edge of the page.
UiWords :: [].{

	## Decode the single prevented chord carried by property 4 for a menu item.
	## The key length counts UTF-8 bytes, and P is the primary modifier.
	decode_menu_keymap : Str -> Try({ key : Str, flags : U8 }, [MalformedKeymap, InvalidMenuKey(Str)])
	decode_menu_keymap = |word| match word.to_utf8() {
		['p', 'a', ctrl, opt, shift, meta, primary, .. as rest] => {
			ctrl_flag = key_flag(ctrl, 'C', 1)?
			opt_flag = key_flag(opt, 'A', 2)?
			shift_flag = key_flag(shift, 'S', 4)?
			meta_flag = key_flag(meta, 'M', 8)?
			primary_flag = key_flag(primary, 'P', 8)?
			flags = U8.bitwise_or(U8.bitwise_or(ctrl_flag, opt_flag), U8.bitwise_or(shift_flag, U8.bitwise_or(meta_flag, primary_flag)))
			suffix = Str.from_utf8(rest) ? |_| MalformedKeymap
			{ before, after: key } = suffix.split_first(":") ? |_| MalformedKeymap
			if before != key.to_utf8().len().to_str() {
				return Err(MalformedKeymap)
			}
			deletion = key == "Backspace" or key == "Delete" or key == "\u(F728)"
			if !menu_key_name(key) or (deletion and U8.bitwise_and(flags, 11) == 0) {
				return Err(InvalidMenuKey(key))
			}
			Ok({ key, flags })
		}
		_ => Err(MalformedKeymap)
	}

	## Offsets count Unicode scalars from the start of the text.
	TextRange := { start : U64, end : U64 }.{
		is_eq : _
	}

	## Text and its selected range travel together on each committed edit.
	TextState := { text : Str, selection : TextRange }.{
		is_eq : _
	}

	## Keep both endpoints. The editor orders and bounds them against its text.
	text_range_word : TextRange -> Str
	text_range_word = |range| "${range.start.to_str()},${range.end.to_str()}"

	## A selection holds exactly two unsigned decimal offsets.
	parse_text_range : Str -> Try(TextRange, [InvalidTextRange(Str)])
	parse_text_range = |word| match word.split_on(",") {
		[a, b] if decimal_word(a) and decimal_word(b) => {
			start = U64.from_str(a) ? |_| InvalidTextRange(word)
			end = U64.from_str(b) ? |_| InvalidTextRange(word)
			Ok(TextRange.{ start, end })
		}
		_ => Err(InvalidTextRange(word))
	}

	## Only the first newline is structural. The text may itself contain newlines.
	parse_text_state : Str -> Try(TextState, [InvalidTextState(Str)])
	parse_text_state = |payload| {
		{ before, after } = payload.split_first("\n") ? |_| InvalidTextState(payload)
		selection = parse_text_range(before) ? |_| InvalidTextState(payload)
		Ok(TextState.{ text: after, selection })
	}

	## The text that a caret field shows after an edit, without its selection.
	edited_text : Str -> Str
	edited_text = |payload| payload.split_first("\n").map_ok(|{ after, .. }| after) ?? payload

	## What an integer stepper does when it would cross an endpoint.
	StepperEnds : [Stops, Wraps]

	## The two stepper modes on the wire.
	stepper_ends_word : StepperEnds -> Str
	stepper_ends_word = |ends| match ends {
		Stops => "stops"
		Wraps => "wraps"
	}

	## The marks along a slider, evenly spaced from one end to the other.
	SliderTicks : [NoTicks, Ticks(U32), StopAtTicks(U32)]

	## Fewer than two marks can't be at both ends, so that is a slider without marks.
	slider_ticks_word : SliderTicks -> Str
	slider_ticks_word = |ticks| match ticks {
		Ticks(count) if count > 1 => "marks ${count.to_str()}"
		StopAtTicks(count) if count > 1 => "stops ${count.to_str()}"
		_ => "none"
	}

	## The four native level indicator styles.
	LevelStyle : [ContinuousCapacity, DiscreteCapacity, Rating, Relevancy]

	## The style tokens used by the native level indicator.
	level_style_word : LevelStyle -> Str
	level_style_word = |style| match style {
		ContinuousCapacity => "continuous"
		DiscreteCapacity => "discrete"
		Rating => "rating"
		Relevancy => "relevancy"
	}

	## The start of a warning or critical level, if specified.
	LevelThreshold : [NoThreshold, From(I64)]

	## Encode absence separately from every integer, including the maximum.
	level_threshold_word : LevelThreshold -> Str
	level_threshold_word = |threshold| match threshold {
		NoThreshold => "none"
		From(n) => n.to_str()
	}

	## Both ends in one word, so that a control never has one of them without the
	## other. A reversed range collapses to its minimum.
	range_word : { min : I64, max : I64 } -> Str
	range_word = |range| "${range.min.to_str()} ${range.max.max(range.min).to_str()}"

	## Zero and negative increments step by one.
	positive_step : I64 -> I64
	positive_step = |step| step.max(1)

	## Progress when the total amount of work may be unknown.
	Progress : [Idle, Indeterminate, Determinate({ completed : U64, total : U64 })]

	## Short text beside the app's Dock icon, or no badge.
	DockBadge : [NoBadge, Badge(Str)]

	## Clear an empty badge and keep the literal label separate from the wire prefix.
	dock_badge_word : DockBadge -> [Absent, Word(Str)]
	dock_badge_word = |badge| match badge {
		NoBadge => Absent
		Badge(text) => {
			label = text.replace_each("\u(0000)", "")
			if (label.is_empty()) Absent else Word("text:${label}")
		}
	}

	## Empty work has an empty, non-zero range. Excess work fills it.
	bounded_counts : { completed : U64, total : U64 } -> { completed : U64, total : U64 }
	bounded_counts = |{ completed, total }| if (total == 0) { completed: 0, total: 1 } else { completed: completed.min(total), total }

	## A native bar or spinner receives the entire state as one attribute.
	progress_word : Progress -> Str
	progress_word = |progress| match progress {
		Idle => "idle"
		Indeterminate => "indeterminate"
		Determinate(counts) => {
			{ completed, total } = bounded_counts(counts)
			"${completed.to_str()}/${total.to_str()}"
		}
	}

	## Decode canonical unsigned decimal counts and reject out-of-range pairs.
	parse_progress_word : Str -> Try(Progress, [InvalidProgressWord(Str)])
	parse_progress_word = |word| match word.split_on("/") {
		["idle"] => Ok(Idle)
		["indeterminate"] => Ok(Indeterminate)
		[c, t] if decimal_word(c) and decimal_word(t) => {
			completed = U64.from_str(c) ? |_| InvalidProgressWord(word)
			total = U64.from_str(t) ? |_| InvalidProgressWord(word)
			if total > 0 and completed <= total and c == completed.to_str() and t == total.to_str() {
				Ok(Determinate({ completed, total }))
			} else {
				Err(InvalidProgressWord(word))
			}
		}
		_ => Err(InvalidProgressWord(word))
	}

	## The Dock uses the same counts in its own wire format.
	dock_progress_word : Progress -> Str
	dock_progress_word = |progress| match progress {
		Idle => "idle"
		Indeterminate => "indeterminate"
		Determinate(counts) => {
			{ completed, total } = bounded_counts(counts)
			"determinate ${completed.to_str()} ${total.to_str()}"
		}
	}

	## Decode only the Dock progress wire grammar, with ASCII decimal counts.
	parse_dock_progress_word : Str -> Try(Progress, [BadProgressWord(Str)])
	parse_dock_progress_word = |word| match word.split_on(" ") {
		["idle"] => Ok(Idle)
		["indeterminate"] => Ok(Indeterminate)
		["determinate", c, t] if decimal_word(c) and decimal_word(t) => {
			completed = U64.from_str(c) ? |_| BadProgressWord(word)
			total = U64.from_str(t) ? |_| BadProgressWord(word)
			if (total > 0 and completed <= total) Ok(Determinate({ completed, total })) else Err(BadProgressWord(word))
		}
		_ => Err(BadProgressWord(word))
	}

	decimal_word : Str -> Bool
	decimal_word = |word| !word.is_empty() and word.to_utf8().all(|byte| byte >= '0' and byte <= '9')

	## The app name or literal title bar text.
	WindowTitle : [AppTitle, Title(Str)]

	## One dimension of a content size limit in points.
	BoundDim : [Unconstrained, Points(U32)]

	## Specify either or both dimensions of a content size limit.
	WindowBoundAxes := { width : BoundDim ?? Unconstrained, height : BoundDim ?? Unconstrained }.{
		is_eq : WindowBoundAxes, WindowBoundAxes -> Bool
		is_eq = |WindowBoundAxes.(a), WindowBoundAxes.(b)| a == b
	}

	## A content size limit in points.
	WindowBounds : [Unbounded, Constrained(WindowBoundAxes)]

	## The opening position relative to the primary display's top-left.
	WindowPosition : [SystemPosition, Centered, At({ x : I32, y : I32 })]

	## The opening size in points of content.
	WindowSize : [FitContent, Size({ width : U32, height : U32 })]

	## How the toolbar sits against the title.
	ToolbarStyle : [Automatic, Unified, UnifiedCompact, Expanded]

	## The wire word for a toolbar's style.
	encode_toolbar_style : ToolbarStyle -> Str
	encode_toolbar_style = |value| match value {
		Automatic => "automatic"
		Unified => "unified"
		UnifiedCompact => "unified-compact"
		Expanded => "expanded"
	}

	## Parse a toolbar's style without losing an unrecognized word.
	decode_toolbar_style : Str -> Try(ToolbarStyle, [UnknownToolbarStyle(Str)])
	decode_toolbar_style = |word| match word {
		"automatic" => Ok(Automatic)
		"unified" => Ok(Unified)
		"unified-compact" => Ok(UnifiedCompact)
		"expanded" => Ok(Expanded)
		_ => Err(UnknownToolbarStyle(word))
	}

	## How toolbar items show their icons and labels.
	ToolbarDisplay : [Standard, IconOnly, IconAndLabel, LabelOnly]

	## The wire word for a toolbar's display.
	encode_toolbar_display : ToolbarDisplay -> Str
	encode_toolbar_display = |value| match value {
		Standard => "standard"
		IconOnly => "icon-only"
		IconAndLabel => "icon-and-label"
		LabelOnly => "label-only"
	}

	## Parse a toolbar's display without losing an unrecognized word.
	decode_toolbar_display : Str -> Try(ToolbarDisplay, [UnknownToolbarDisplay(Str)])
	decode_toolbar_display = |word| match word {
		"standard" => Ok(Standard)
		"icon-only" => Ok(IconOnly)
		"icon-and-label" => Ok(IconAndLabel)
		"label-only" => Ok(LabelOnly)
		_ => Err(UnknownToolbarDisplay(word))
	}

	## AppKit chooses colors and contrast for the material's role.
	Material : [UnderWindowBackground, WindowBackground, ContentBackground, UnderPageBackground, Sidebar, HeaderView, Titlebar, Menu, Popover, Sheet, HudWindow, FullScreenUi, ToolTip, Selection]

	## The preferred color scheme.
	WindowScheme : [FollowSystem, Light, Dark]

	## Encode the preferred color scheme for AppKit.
	encode_window_scheme : WindowScheme -> Str
	encode_window_scheme = |value| match value {
		FollowSystem => "system"
		Light => "light"
		Dark => "dark"
	}

	## Parse the preferred color scheme without changing unknown words.
	decode_window_scheme : Str -> Try(WindowScheme, [UnknownWindowScheme(Str)])
	decode_window_scheme = |word| match word {
		"system" => Ok(FollowSystem)
		"light" => Ok(Light)
		"dark" => Ok(Dark)
		_ => Err(UnknownWindowScheme(word))
	}

	## A colour that follows light and dark mode, by its AppKit name or as one `0xRRGGBB` for each.
	Color : [
		Label,
		SecondaryLabel,
		TertiaryLabel,
		QuaternaryLabel,
		Accent,
		Link,
		PlaceholderText,
		Separator,
		WindowBackground,
		ControlBackground,
		UnderPageBackground,
		TextBackground,
		SelectedContentBackground,
		Red,
		Orange,
		Yellow,
		Green,
		Mint,
		Teal,
		Cyan,
		Blue,
		Indigo,
		Purple,
		Pink,
		Brown,
		Gray,
		Clear,
		Adaptive({ light : U32, dark : U32 }),
	]

	## The wire word for a colour.
	encode_color : Color -> Str
	encode_color = |color| match color {
		Label => "label"
		SecondaryLabel => "secondary-label"
		TertiaryLabel => "tertiary-label"
		QuaternaryLabel => "quaternary-label"
		Accent => "accent"
		Link => "link"
		PlaceholderText => "placeholder-text"
		Separator => "separator"
		WindowBackground => "window-background"
		ControlBackground => "control-background"
		UnderPageBackground => "under-page-background"
		TextBackground => "text-background"
		SelectedContentBackground => "selected-content-background"
		Red => "red"
		Orange => "orange"
		Yellow => "yellow"
		Green => "green"
		Mint => "mint"
		Teal => "teal"
		Cyan => "cyan"
		Blue => "blue"
		Indigo => "indigo"
		Purple => "purple"
		Pink => "pink"
		Brown => "brown"
		Gray => "gray"
		Clear => "clear"
		Adaptive({ light, dark }) => "adaptive:${UiWords.hex6(light)}:${UiWords.hex6(dark)}"
	}

	## Parse a colour without losing an unrecognized word.
	decode_color : Str -> Try(Color, [UnknownColor(Str)])
	decode_color = |word| match word {
		"label" => Ok(Label)
		"secondary-label" => Ok(SecondaryLabel)
		"tertiary-label" => Ok(TertiaryLabel)
		"quaternary-label" => Ok(QuaternaryLabel)
		"accent" => Ok(Accent)
		"link" => Ok(Link)
		"placeholder-text" => Ok(PlaceholderText)
		"separator" => Ok(Separator)
		"window-background" => Ok(WindowBackground)
		"control-background" => Ok(ControlBackground)
		"under-page-background" => Ok(UnderPageBackground)
		"text-background" => Ok(TextBackground)
		"selected-content-background" => Ok(SelectedContentBackground)
		"red" => Ok(Red)
		"orange" => Ok(Orange)
		"yellow" => Ok(Yellow)
		"green" => Ok(Green)
		"mint" => Ok(Mint)
		"teal" => Ok(Teal)
		"cyan" => Ok(Cyan)
		"blue" => Ok(Blue)
		"indigo" => Ok(Indigo)
		"purple" => Ok(Purple)
		"pink" => Ok(Pink)
		"brown" => Ok(Brown)
		"gray" => Ok(Gray)
		"clear" => Ok(Clear)
		_ if word.starts_with("adaptive:") and word.count_utf8_bytes() == 22 => match word.split_on(":") {
			["adaptive", light, dark] =>
				match (UiWords.parse_hex6(light), UiWords.parse_hex6(dark)) {
					(Ok(in_light), Ok(in_dark)) => Ok(Adaptive({ light: in_light, dark: in_dark }))
					_ => Err(UnknownColor(word))
				}
			_ => Err(UnknownColor(word))
		}
		_ => Err(UnknownColor(word))
	}

	## The window fill or semantic material.
	WindowBackground : [Opaque, Solid(Color), Material(Material)]

	## Encode the window fill or semantic material for AppKit.
	encode_window_background : WindowBackground -> Str
	encode_window_background = |value| match value {
		Opaque => "opaque"
		Solid(color) => "solid:${UiWords.encode_color(color)}"
		Material(UnderWindowBackground) => "under-window-background"
		Material(WindowBackground) => "window-background"
		Material(ContentBackground) => "content-background"
		Material(UnderPageBackground) => "under-page-background"
		Material(Sidebar) => "sidebar"
		Material(HeaderView) => "header-view"
		Material(Titlebar) => "titlebar"
		Material(Menu) => "menu"
		Material(Popover) => "popover"
		Material(Sheet) => "sheet"
		Material(HudWindow) => "hud-window"
		Material(FullScreenUi) => "full-screen-ui"
		Material(ToolTip) => "tool-tip"
		Material(Selection) => "selection"
	}

	## Parse the window fill or semantic material without changing unknown words.
	decode_window_background : Str -> Try(WindowBackground, [UnknownWindowBackground(Str)])
	decode_window_background = |word| match word {
		"opaque" => Ok(Opaque)
		"under-window-background" => Ok(Material(UnderWindowBackground))
		"window-background" => Ok(Material(WindowBackground))
		"content-background" => Ok(Material(ContentBackground))
		"under-page-background" => Ok(Material(UnderPageBackground))
		"sidebar" => Ok(Material(Sidebar))
		"header-view" => Ok(Material(HeaderView))
		"titlebar" => Ok(Material(Titlebar))
		"menu" => Ok(Material(Menu))
		"popover" => Ok(Material(Popover))
		"sheet" => Ok(Material(Sheet))
		"hud-window" => Ok(Material(HudWindow))
		"full-screen-ui" => Ok(Material(FullScreenUi))
		"tool-tip" => Ok(Material(ToolTip))
		"selection" => Ok(Material(Selection))
		_ if word.starts_with("solid:") =>
			match UiWords.decode_color(word.drop_prefix("solid:")) {
				Ok(color) => Ok(Solid(color))
				Err(_) => Err(UnknownWindowBackground(word))
			}
		_ => Err(UnknownWindowBackground(word))
	}

	## The title bar style.
	WindowTitleBar : [Standard, Transparent, OverContent]

	## Encode the title bar style for AppKit.
	encode_window_title_bar : WindowTitleBar -> Str
	encode_window_title_bar = |value| match value {
		Standard => "standard"
		Transparent => "transparent"
		OverContent => "over-content"
	}

	## Parse the title bar style without changing unknown words.
	decode_window_title_bar : Str -> Try(WindowTitleBar, [UnknownWindowTitleBar(Str)])
	decode_window_title_bar = |word| match word {
		"standard" => Ok(Standard)
		"transparent" => Ok(Transparent)
		"over-content" => Ok(OverContent)
		_ => Err(UnknownWindowTitleBar(word))
	}

	## A name lets AppKit remember one window's position and size.
	WindowFrame : [Forget, Remember(Str)]

	## Omit the attribute for Forget. Names are nonempty and cannot contain NUL.
	encode_frame_name : WindowFrame -> Try([Absent, Name(Str)], [EmptyFrameName, InvalidFrameNameCharacter])
	encode_frame_name = |frame| match frame {
		Forget => Ok(Absent)
		Remember("") => Err(EmptyFrameName)
		Remember(name) if name.contains("\u(0000)") => Err(InvalidFrameNameCharacter)
		Remember(name) => Ok(Name(name))
	}

	## Whether the page shows the window.
	WindowVisibility : [Visible, Hidden]

	## Encode whether the window is on the screen.
	encode_window_visibility : WindowVisibility -> Str
	encode_window_visibility = |visibility| match visibility {
		Visible => "visible"
		Hidden => "hidden"
	}

	## Why a window hears a request to close.
	CloseReason : [Close, Quit]

	## Parse the reason of a request to close.
	decode_close_reason : Str -> Try(CloseReason, [UnknownCloseReason(Str)])
	decode_close_reason = |word| match word {
		"close" => Ok(Close)
		"quit" => Ok(Quit)
		_ => Err(UnknownCloseReason(word))
	}

	## The window's initial presentation and the state reported by AppKit.
	WindowState : [Normal, Minimized, Zoomed, FullScreen]

	## Encode a presentation for the startup-state attribute.
	encode_window_state : WindowState -> Str
	encode_window_state = |state| match state {
		Normal => "normal"
		Minimized => "minimized"
		Zoomed => "zoomed"
		FullScreen => "full-screen"
	}

	## Decode a window-state event, preserving any unexpected payload.
	decode_window_state : Str -> Try(WindowState, [UnknownWindowState(Str)])
	decode_window_state = |word| match word {
		"normal" => Ok(Normal)
		"minimized" => Ok(Minimized)
		"zoomed" => Ok(Zoomed)
		"full-screen" => Ok(FullScreen)
		_ => Err(UnknownWindowState(word))
	}

	## Distinguish the app name from every literal title, including "app".
	encode_window_title : WindowTitle -> Str
	encode_window_title = |title| match title {
		AppTitle => "app"
		Title(text) => "text:${text}"
	}

	## Read a window title without interpreting its literal contents.
	decode_window_title : Str -> Try(WindowTitle, [MalformedWindowTitle(Str)])
	decode_window_title = |word| {
		if word == "app" {
			return Ok(AppTitle)
		}
		if word.starts_with("text:") {
			return Ok(Title(word.drop_prefix("text:")))
		}
		Err(MalformedWindowTitle(word))
	}

	## Write both limit dimensions, including unconstrained sides.
	encode_window_bounds : WindowBounds -> Str
	encode_window_bounds = |bounds| match bounds {
		Unbounded => "unbounded"
		Constrained(WindowBoundAxes.({ width, height })) => "${bound_word(width)},${bound_word(height)}"
	}

	## Read two unsigned dimensions or the unbounded word.
	decode_window_bounds : Str -> Try(WindowBounds, [MalformedWindowBounds(Str)])
	decode_window_bounds = |word| {
		if word == "unbounded" {
			return Ok(Unbounded)
		}
		match word.split_on(",") {
			[w, h] => {
				width = bound(w) ? |_| MalformedWindowBounds(word)
				height = bound(h) ? |_| MalformedWindowBounds(word)
				Ok(Constrained(WindowBoundAxes.{ width, height }))
			}
			_ => Err(MalformedWindowBounds(word))
		}
	}

	## Write the opening placement or the signed x and y coordinates.
	encode_window_startup_pos : WindowPosition -> Str
	encode_window_startup_pos = |position| match position {
		SystemPosition => "system"
		Centered => "centered"
		At({ x, y }) => "${x.to_str()},${y.to_str()}"
	}

	## Read signed point coordinates or a named opening placement.
	decode_window_startup_pos : Str -> Try(WindowPosition, [MalformedWindowPos(Str)])
	decode_window_startup_pos = |word| match word {
		"system" => Ok(SystemPosition)
		"centered" => Ok(Centered)
		_ => match word.split_on(",") {
			[x_word, y_word] if digits(x_word.drop_prefix("-")) and digits(y_word.drop_prefix("-")) => {
				x = I32.from_str(x_word) ? |_| MalformedWindowPos(word)
				y = I32.from_str(y_word) ? |_| MalformedWindowPos(word)
				Ok(At({ x, y }))
			}
			_ => Err(MalformedWindowPos(word))
		}
	}

	## Write the natural fit word or the unsigned width and height.
	encode_window_startup_size : WindowSize -> Str
	encode_window_startup_size = |size| match size {
		FitContent => "fit"
		Size({ width, height }) => "${width.to_str()},${height.to_str()}"
	}

	## Read the natural fit word or two sizes in points.
	decode_window_startup_size : Str -> Try(WindowSize, [MalformedWindowSize(Str)])
	decode_window_startup_size = |word| match word {
		"fit" => Ok(FitContent)
		_ => match word.split_on(",") {
			[w, h] if digits(w) and digits(h) => {
				width = U32.from_str(w) ? |_| MalformedWindowSize(word)
				height = U32.from_str(h) ? |_| MalformedWindowSize(word)
				Ok(Size({ width, height }))
			}
			_ => Err(MalformedWindowSize(word))
		}
	}

	## The style mask's resizable flag.
	WindowResizing : [Resizable, FixedSize]

	## Write whether the user can resize the window.
	encode_window_resizing : WindowResizing -> Str
	encode_window_resizing = |resizing| match resizing {
		Resizable => "resizable"
		FixedSize => "fixed"
	}

	## Read the two resizing words.
	decode_window_resizing : Str -> Try(WindowResizing, [MalformedWindowResizing(Str)])
	decode_window_resizing = |word| match word {
		"resizable" => Ok(Resizable)
		"fixed" => Ok(FixedSize)
		_ => Err(MalformedWindowResizing(word))
	}

	## Alert styles choose the native icon and emphasis.
	AlertStyle : [Informational, Warning, Critical]

	## Cancel is the Escape action. Destructive adds AppKit's destructive emphasis.
	AlertButtonRole : [Normal, Cancel, Destructive]

	## The style attribute on a mounted alert.
	alert_style_word : AlertStyle -> Str
	alert_style_word = |style| match style {
		Informational => "informational"
		Warning => "warning"
		Critical => "critical"
	}

	## Read a style word without treating an unknown style as informational.
	alert_style : Str -> Try(AlertStyle, [UnknownAlertStyle(Str)])
	alert_style = |word| match word {
		"informational" => Ok(Informational)
		"warning" => Ok(Warning)
		"critical" => Ok(Critical)
		_ => Err(UnknownAlertStyle(word))
	}

	## The role attribute on one alert button.
	alert_role_word : AlertButtonRole -> Str
	alert_role_word = |role| match role {
		Normal => "normal"
		Cancel => "cancel"
		Destructive => "destructive"
	}

	## Read a button role, retaining the word if the host cannot recognise it.
	alert_role : Str -> Try(AlertButtonRole, [UnknownAlertRole(Str)])
	alert_role = |word| match word {
		"normal" => Ok(Normal)
		"cancel" => Ok(Cancel)
		"destructive" => Ok(Destructive)
		_ => Err(UnknownAlertRole(word))
	}

	## An alert must have an answer, and at most one Escape action.
	validate_alert_roles : List(AlertButtonRole) -> Try({}, [EmptyButtons, TooManyButtons(U64), MultipleCancelButtons])
	validate_alert_roles = |roles| {
		if roles.is_empty() {
			return Err(EmptyButtons)
		}
		if roles.len() > 3 {
			return Err(TooManyButtons(roles.len()))
		}
		if roles.keep_if(|role| role == Cancel).len() > 1 {
			return Err(MultipleCancelButtons)
		}
		Ok({})
	}

	## The bold and italic traits requested from a packaged font file.
	FontFace : [Regular, Bold, Italic, BoldItalic]

	## The font file inside assets/ and the family and face it must contain.
	PackagedFontProps := {
		asset : Str,
		family : Str,
		face : FontFace ?? Regular,
	}.{
		is_eq : _
	}

	## Encode a face and its asset and family, one per line.
	encode_packaged_font : PackagedFontProps -> Try(Str, [EmptyAsset, EmptyFamily, InvalidFontFieldCharacter, PathTraversal])
	encode_packaged_font = |props| {
		validate_font_fields(props.asset, props.family)?
		word = match props.face {
			Regular => "regular"
			Bold => "bold"
			Italic => "italic"
			BoldItalic => "bold-italic"
		}
		Ok("${word}\n${props.asset}\n${props.family}")
	}

	## Read the attribute, retaining the source text of malformed values.
	decode_packaged_font : Str -> Try(PackagedFontProps, [MalformedFontAttr(Str), UnknownFontFace(Str)])
	decode_packaged_font = |value| match value.split_on("\n") {
		[word, asset, family] => {
			face = match word {
				"regular" => Regular
				"bold" => Bold
				"italic" => Italic
				"bold-italic" => BoldItalic
				_ => return Err(UnknownFontFace(word))
			}
			props = PackagedFontProps.{ asset, family, face }
			validate_font_fields(asset, family) ? |_| MalformedFontAttr(value)
			Ok(props)
		}
		_ => Err(MalformedFontAttr(value))
	}

	## The state an aggregate checkbox shows.
	CheckState : [Unchecked, Checked, Mixed]

	## Empty and entirely false lists are unchecked. A nonempty list of true
	## values is checked. A list containing both values is mixed.
	check_state : List(Bool) -> CheckState
	check_state = |items|
		if !items.any(|on| on) {
			Unchecked
		} else if items.all(|on| on) {
			Checked
		} else {
			Mixed
		}

	## Encode the native checkbox's three states.
	check_state_word : CheckState -> Str
	check_state_word = |state| match state {
		Unchecked => "false"
		Checked => "true"
		Mixed => "mixed"
	}

	## Decode exactly the three native checkbox state words.
	parse_check_state : Str -> Try(CheckState, [InvalidCheckState(Str)])
	parse_check_state = |word| match word {
		"false" => Ok(Unchecked)
		"true" => Ok(Checked)
		"mixed" => Ok(Mixed)
		_ => Err(InvalidCheckState(word))
	}

	## Keep the value an app stores separate from the words it shows.
	Choice : { key : Str, label : Str }

	## Each choice takes two lines, its key and its label. A key can hold any
	## text, so its backslashes and line breaks are escaped.
	choice_lines : List(Choice) -> Str
	choice_lines = |items|
		Str.join_with(items.map(|item| "${escaped_line(item.key)}\n${single_line(item.label)}"), "\n")

	## A combo box offers nonempty suggestions, each on its own line.
	## An empty word clears the native menu.
	lines : List(Str) -> Str
	lines = |suggestions| Str.join_with(suggestions.drop_if(Str.is_empty).map(single_line), "\n")

	## Each token occupies a line. Flatten line breaks and discard blank tokens.
	token_lines : List(Str) -> Str
	token_lines = |tokens|
		Str.join_with(tokens.map(|text| single_line(text).trim()).drop_if(Str.is_empty), "\n")

	## Decode the requested tokens in their original order, omitting blank lines.
	parse_token_lines : Str -> List(Str)
	parse_token_lines = |word| word.split_on("\n").map(Str.trim).drop_if(Str.is_empty)

	## Native whole-number events carry signed decimal digits.
	parse_whole_number : Str -> Try(I64, [InvalidWholeNumber(Str)])
	parse_whole_number = |word| {
		if !digits(word.drop_prefix("-")) {
			return Err(InvalidWholeNumber(word))
		}
		I64.from_str(word).map_err(|_| InvalidWholeNumber(word))
	}

	## Six lowercase hexadecimal digits; a value above 0xffffff keeps its low 24 bits.
	hex6 : U32 -> Str
	hex6 = |value| {
		# A scene writes two of these for each mark. Six digits fit inside a
		# Str, so choosing literals keeps the word off the heap.
		digit = |place| hex_digit((value // place) % 16)
		"${digit(0x100000)}${digit(0x10000)}${digit(0x1000)}${digit(0x100)}${digit(0x10)}${digit(1)}"
	}

	## Six ASCII hexadecimal digits (either case) give an alpha-free sRGB colour.
	parse_hex6 : Str -> Try(U32, [InvalidHex6(Str)])
	parse_hex6 = |word| {
		bytes = word.to_utf8()
		if bytes.len() != 6 {
			return Err(InvalidHex6(word))
		}
		var $rgb = 0.U32
		for byte in bytes {
			digit = match byte {
				b if b >= '0' and b <= '9' => b - '0'
				b if b >= 'a' and b <= 'f' => b - 'a' + 10
				b if b >= 'A' and b <= 'F' => b - 'A' + 10
				_ => return Err(InvalidHex6(word))
			}
			$rgb = $rgb * 16 + digit.to_u32()
		}
		Ok($rgb)
	}
}

validate_font_fields : Str, Str -> Try({}, [EmptyAsset, EmptyFamily, InvalidFontFieldCharacter, PathTraversal])
validate_font_fields = |asset, family| {
	if asset.is_empty() {
		return Err(EmptyAsset)
	}
	if family.is_empty() {
		return Err(EmptyFamily)
	}
	if invalid_font_field(asset) or invalid_font_field(family) {
		return Err(InvalidFontFieldCharacter)
	}
	if asset.split_on("/").contains("..") {
		return Err(PathTraversal)
	}
	Ok({})
}

invalid_font_field : Str -> Bool
invalid_font_field = |value| value.to_utf8().any(|byte| byte == 0 or byte == 10 or byte == 13)

hex_digit : U32 -> Str
hex_digit = |nibble| match nibble {
	0 => "0"
	1 => "1"
	2 => "2"
	3 => "3"
	4 => "4"
	5 => "5"
	6 => "6"
	7 => "7"
	8 => "8"
	9 => "9"
	10 => "a"
	11 => "b"
	12 => "c"
	13 => "d"
	14 => "e"
	_ => "f"
}

single_line : Str -> Str
single_line = |text| text.replace_each("\n", " ").replace_each("\r", " ")

escaped_line : Str -> Str
escaped_line = |text| text.replace_each("\\", "\\\\").replace_each("\n", "\\n").replace_each("\r", "\\r")

digits : Str -> Bool
digits = |word| !word.is_empty() and word.to_utf8().all(|c| c >= '0' and c <= '9')

## Empty and uniform lists are unchecked or checked, and order does not change a mixed state.
expect [[], [Bool.False], [Bool.True, Bool.True], [Bool.True, Bool.False], [Bool.False, Bool.True]].map(UiWords.check_state) == [Unchecked, Unchecked, Checked, Mixed, Mixed]

## Every checkbox state round trips, and other words are rejected verbatim.
expect [Unchecked, Checked, Mixed].all(|state| UiWords.parse_check_state(UiWords.check_state_word(state)) == Ok(state))
	and ["", "TRUE", "mixed "].all(|word| UiWords.parse_check_state(word) == Err(InvalidCheckState(word)))

## No choices and one blank choice are different words.
expect UiWords.choice_lines([]) == "" and UiWords.choice_lines([{ key: "", label: "" }]) == "\n"

## A label takes one line. A key keeps its line breaks and its backslashes.
expect UiWords.choice_lines([{ key: "x\\n\r\n", label: "a\nb\rc" }, { key: "y", label: "" }]) == "x\\\\n\\r\\n\na b c\ny\n"

## Both ends of the signed range survive the round trip.
expect [-9223372036854775808, -1, 0, 1, 9223372036854775807].all(|n| UiWords.parse_whole_number(n.to_str()) == Ok(n))

## Refuse overflow, separators, non-decimal digits and fractional text.
expect ["", "-", "--1", "+1", " 3", "1_2", "0xff", "１２", "nan", "1.5", "9223372036854775808", "-9223372036854775809"].all(|word|
	UiWords.parse_whole_number(word) == Err(InvalidWholeNumber(word)))

## Empty suggestions do not create blank lines or trailing separators.
expect UiWords.lines([]) == "" and UiWords.lines(["", ""]) == "" and UiWords.lines(["", "Paris", "", "Oslo", ""]) == "Paris\nOslo"

## Suggestions keep their order, duplicates and spaces. Each CR or LF becomes one space.
expect UiWords.lines(["North\nBeach", "City\r\nCentre", "東京", "東京", " "]) == "North Beach\nCity  Centre\n東京\n東京\n "

## Every alert style has one exact spelling on the wire.
expect [Informational, Warning, Critical].all(|style| UiWords.alert_style(UiWords.alert_style_word(style)) == Ok(style))
	and UiWords.alert_style("Warning") == Err(UnknownAlertStyle("Warning"))

## Only a button with role Cancel answers Escape.
expect [Normal, Cancel, Destructive].all(|role| UiWords.alert_role(UiWords.alert_role_word(role)) == Ok(role))
	and UiWords.alert_role("default") == Err(UnknownAlertRole("default"))

## Invalid counts take precedence over duplicate cancellation roles.
expect UiWords.validate_alert_roles([Normal]) == Ok({})
	and UiWords.validate_alert_roles([]) == Err(EmptyButtons)
	and UiWords.validate_alert_roles([Normal, Cancel, Destructive, Cancel]) == Err(TooManyButtons(4))
	and UiWords.validate_alert_roles([Cancel, Cancel]) == Err(MultipleCancelButtons)

## Parse black, white and mixed-case sRGB colours, and write only the low 24 bits.
expect UiWords.parse_hex6("000000") == Ok(0)
	and UiWords.parse_hex6("FFFFFF") == Ok(0xffffff)
	and UiWords.parse_hex6("12aBeF") == Ok(0x12abef)
	and UiWords.hex6(0xff12abef) == "12abef"

## Refuse prefixes, wrong lengths, signs, spaces, non-hex ASCII and non-ASCII digits.
expect ["", "+12345", "12345", "1234567", "#ff9500", "0xff00", "ab cd0", "00gg00", "０012"].all(|word|
	UiWords.parse_hex6(word) == Err(InvalidHex6(word)))

## An empty or NUL-only label clears the badge. Literal text keeps its prefix.
expect UiWords.dock_badge_word(NoBadge) == Absent
	and UiWords.dock_badge_word(Badge("")) == Absent
	and UiWords.dock_badge_word(Badge("\u(0000)")) == Absent
	and UiWords.dock_badge_word(Badge("none")) == Word("text:none")
	and UiWords.dock_badge_word(Badge("🍵\u(0000)茶")) == Word("text:🍵茶")

## The two uncounted states have distinct words and round-trip.
expect UiWords.progress_word(Idle) == "idle"
	and UiWords.progress_word(Indeterminate) == "indeterminate"
	and UiWords.parse_progress_word("idle") == Ok(Idle)
	and UiWords.parse_progress_word("indeterminate") == Ok(Indeterminate)

## Clamping prevents a zero range or overfull bar. Large counts stay exact.
expect UiWords.progress_word(Determinate({ completed: 99, total: 0 })) == "0/1"
	and UiWords.progress_word(Determinate({ completed: 9, total: 8 })) == "8/8"
	and UiWords.progress_word(Determinate({ completed: 3, total: 8 })) == "3/8"
	and UiWords.parse_progress_word("18446744073709551614/18446744073709551615") == Ok(Determinate({ completed: 18446744073709551614, total: 18446744073709551615 }))

## Reject signs, extra separators, overflows, leading zeros and invalid ranges.
expect ["", "Idle", "busy", "/2", "1/", "1/2/3", "1//2", "+1/2", "1/-2", "0/0", "3/2", "nan/1", "1/inf", "1/2.0", "1/02", "00/1", "٠/١", "1/2\n", "1/18446744073709551616"].all(
	|word| UiWords.parse_progress_word(word) == Err(InvalidProgressWord(word)),
)

## A zero total gives an empty bar, and completing too much gives a full bar.
expect UiWords.dock_progress_word(Determinate({ completed: 50, total: 0 })) == "determinate 0 1"
	and UiWords.dock_progress_word(Determinate({ completed: 50, total: 40 })) == "determinate 40 40"
	and UiWords.parse_dock_progress_word("determinate 0 18446744073709551615") == Ok(Determinate({ completed: 0, total: 18446744073709551615 }))

## Invalid formatting, out-of-range pairs and overflowing counts name the rejected word.
expect ["Idle", "busy", "indeterminate ", "determinate 0 0", "determinate 3 1", "determinate  0 1", "determinate +0 1", "determinate 0 18446744073709551616"].all(
	|word| UiWords.parse_dock_progress_word(word) == Err(BadProgressWord(word)),
)

## A declared path and family survive the wire unchanged for every face.
expect [Regular, Bold, Italic, BoldItalic].all(
	|face| {
		props = UiWords.PackagedFontProps.{ asset: "fonts/Plex.ttf", family: "IBM Plex Mono", face }
		match UiWords.encode_packaged_font(props) {
			Ok(value) => UiWords.decode_packaged_font(value) == Ok(props)
			Err(_) => Bool.False
		}
	},
)

## Decode preserves the error details for malformed values and unknown faces.
expect UiWords.decode_packaged_font("medium\nPlex.ttf\nIBM Plex Mono") == Err(UnknownFontFace("medium"))
	and UiWords.decode_packaged_font("regular\nPlex.ttf") == Err(MalformedFontAttr("regular\nPlex.ttf"))
	and UiWords.decode_packaged_font("regular\n../Plex.ttf\nIBM Plex Mono") == Err(MalformedFontAttr("regular\n../Plex.ttf\nIBM Plex Mono"))

bound_word : UiWords.BoundDim -> Str
bound_word = |dim| match dim {
	Unconstrained => "unconstrained"
	Points(n) => n.to_str()
}

bound : Str -> Try(UiWords.BoundDim, [BadBound])
bound = |word| {
	if word == "unconstrained" {
		return Ok(Unconstrained)
	}
	if !digits(word) {
		return Err(BadBound)
	}
	U32.from_str(word).map_ok(|n| Points(n)).map_err(|_| BadBound)
}

## Round-trip the preferred color scheme with stable wire words.
expect [FollowSystem, Light, Dark].map(UiWords.encode_window_scheme) == ["system", "light", "dark"]
	and [FollowSystem, Light, Dark].all(|value| UiWords.decode_window_scheme(UiWords.encode_window_scheme(value)) == Ok(value))

## Reject unknown scheme words and preserve the input for diagnostics.
expect ["", "unknown", "DARK", "system "].all(|word| UiWords.decode_window_scheme(word) == Err(UnknownWindowScheme(word)))

## Round-trip the window fill or semantic material with stable wire words.
expect [Opaque, Material(UnderWindowBackground), Material(WindowBackground), Material(ContentBackground), Material(UnderPageBackground), Material(Sidebar), Material(HeaderView), Material(Titlebar), Material(Menu), Material(Popover), Material(Sheet), Material(HudWindow), Material(FullScreenUi), Material(ToolTip), Material(Selection)].map(UiWords.encode_window_background) == ["opaque", "under-window-background", "window-background", "content-background", "under-page-background", "sidebar", "header-view", "titlebar", "menu", "popover", "sheet", "hud-window", "full-screen-ui", "tool-tip", "selection"]
	and [Opaque, Material(UnderWindowBackground), Material(WindowBackground), Material(ContentBackground), Material(UnderPageBackground), Material(Sidebar), Material(HeaderView), Material(Titlebar), Material(Menu), Material(Popover), Material(Sheet), Material(HudWindow), Material(FullScreenUi), Material(ToolTip), Material(Selection)].all(|value| UiWords.decode_window_background(UiWords.encode_window_background(value)) == Ok(value))

## Reject unknown background words and preserve the input for diagnostics.
expect [Solid(TextBackground), Solid(Adaptive({ light: 0xfaf3e3, dark: 0x2a2118 }))].map(UiWords.encode_window_background) == ["solid:text-background", "solid:adaptive:faf3e3:2a2118"]
	and [Solid(TextBackground), Solid(Clear), Solid(Adaptive({ light: 0xfaf3e3, dark: 0x2a2118 }))].all(|value| UiWords.decode_window_background(UiWords.encode_window_background(value)) == Ok(value))

expect ["", "unknown", "SELECTION", "opaque ", "solid", "solid:", "solid:beige", "solid:adaptive:faf3e3", "solid:adaptive:faf3e3:2a211g"].all(|word| UiWords.decode_window_background(word) == Err(UnknownWindowBackground(word)))

## Round-trip the title bar style with stable wire words.
expect [Standard, Transparent, OverContent].map(UiWords.encode_window_title_bar) == ["standard", "transparent", "over-content"]
	and [Standard, Transparent, OverContent].all(|value| UiWords.decode_window_title_bar(UiWords.encode_window_title_bar(value)) == Ok(value))

## Reject unknown title bar words and preserve the input for diagnostics.
expect ["", "unknown", "OVER-CONTENT", "standard "].all(|word| UiWords.decode_window_title_bar(word) == Err(UnknownWindowTitleBar(word)))

## Forget leaves out the attribute. Valid names preserve whitespace and Unicode.
expect UiWords.encode_frame_name(Forget) == Ok(Absent)
	and UiWords.encode_frame_name(Remember(" Résumé 🪟 ")) == Ok(Name(" Résumé 🪟 "))

## An empty name would turn off autosave and a NUL would truncate the name.
expect UiWords.encode_frame_name(Remember("")) == Err(EmptyFrameName)
	and ["\u(0000)", "\u(0000)file", "file\u(0000)one", "file\u(0000)"].all(|name| UiWords.encode_frame_name(Remember(name)) == Err(InvalidFrameNameCharacter))

## The four window presentations have distinct, stable spellings.
expect [Normal, Minimized, Zoomed, FullScreen].map(UiWords.encode_window_state) == ["normal", "minimized", "zoomed", "full-screen"]
	and [Normal, Minimized, Zoomed, FullScreen].all(|state| UiWords.decode_window_state(UiWords.encode_window_state(state)) == Ok(state))

## Spelling, case and whitespace matter, including for an unknown state.
expect ["", "zoom", "fullscreen", "Normal", "minimized ", "🔍"].all(|word| UiWords.decode_window_state(word) == Err(UnknownWindowState(word)))

## The app title and arbitrary literal text keep distinct spellings.
expect UiWords.decode_window_title("app") == Ok(AppTitle)
	and ["", "app", ":", "a\n東京", "\u(0301)東京"].all(|text| UiWords.decode_window_title(UiWords.encode_window_title(Title(text))) == Ok(Title(text)))
	and ["", "Title", "text", "App"].all(|word| UiWords.decode_window_title(word) == Err(MalformedWindowTitle(word)))

## Limits allow zero and the full unsigned range, with either side open.
expect UiWords.decode_window_bounds("unbounded") == Ok(Unbounded)
	and UiWords.decode_window_bounds("0,4294967295") == Ok(Constrained(UiWords.WindowBoundAxes.{ width: Points(0), height: Points(U32.highest) }))
	and UiWords.encode_window_bounds(Constrained(UiWords.WindowBoundAxes.{ height: Points(1) })) == "unconstrained,1"
	and ["-1,2", "1", "1,2,3", "1,+2", ",2", "1,4294967296"].all(|word| UiWords.decode_window_bounds(word) == Err(MalformedWindowBounds(word)))

## The coordinate pair is signed and both named positions are recognised.
expect UiWords.decode_window_startup_pos("system") == Ok(SystemPosition)
	and UiWords.decode_window_startup_pos("centered") == Ok(Centered)
	and UiWords.decode_window_startup_pos(UiWords.encode_window_startup_pos(At({ x: I32.lowest, y: I32.highest }))) == Ok(At({ x: I32.lowest, y: I32.highest }))
	and ["", "1", "1,2,3", "--1,2", "+1,2", "1, 2", "2147483648,0"].all(|word| UiWords.decode_window_startup_pos(word) == Err(MalformedWindowPos(word)))

## Opening sizes accept only two unsigned sizes or the fit word.
expect UiWords.decode_window_startup_size("fit") == Ok(FitContent)
	and UiWords.decode_window_startup_size(UiWords.encode_window_startup_size(Size({ width: 0, height: U32.highest }))) == Ok(Size({ width: 0, height: U32.highest }))
	and ["", "0", "-0,1", "0x1,2", "1,2,3", "1,4294967296"].all(|word| UiWords.decode_window_startup_size(word) == Err(MalformedWindowSize(word)))

## Only the exact native resizing words are accepted.
expect UiWords.decode_window_resizing(UiWords.encode_window_resizing(Resizable)) == Ok(Resizable)
	and UiWords.decode_window_resizing(UiWords.encode_window_resizing(FixedSize)) == Ok(FixedSize)
	and UiWords.decode_window_resizing("fixed-size") == Err(MalformedWindowResizing("fixed-size"))

## A caret has equal endpoints. A reversed range survives a round trip.
expect {
	caret = UiWords.TextRange.{ start: 0, end: 0 }
	reversed = UiWords.TextRange.{ start: 18446744073709551615, end: 3 }
	UiWords.parse_text_state("0,0\n") == Ok(UiWords.TextState.{ text: "", selection: caret })
		and UiWords.parse_text_range(UiWords.text_range_word(reversed)) == Ok(reversed)
}

## Preserve punctuation, further lines and non-ASCII scalars.
expect UiWords.parse_text_state("2,3\n🙂,e\u(0301)\nline 2") == Ok(UiWords.TextState.{ text: "🙂,e\u(0301)\nline 2", selection: UiWords.TextRange.{ start: 2, end: 3 } })

## Refuse a missing separator, signs, extra endpoints and numeric overflow.
expect ["", "01", "1,", ",2", "1, 0", "1,2,3", "0,-1", "+1,2", "18446744073709551616,2"].all(
	|bad| UiWords.parse_text_range(bad) == Err(InvalidTextRange(bad)) and UiWords.parse_text_state("${bad}\ntext") == Err(InvalidTextState("${bad}\ntext")),
) and UiWords.parse_text_state("1,2") == Err(InvalidTextState("1,2"))

## The engine compares the app's text with the edit's own, further lines included.
expect ["2,3\n🙂,e\u(0301)\nline 2", "0,0\n", "1,1\na\n"].all(|payload| Ok(UiWords.edited_text(payload)) == UiWords.parse_text_state(payload).map_ok(|state| state.text))

## Both end behaviours have distinct wire words.
expect UiWords.stepper_ends_word(Stops) == "stops" and UiWords.stepper_ends_word(Wraps) == "wraps"

expect [Ticks(11), StopAtTicks(2), Ticks(1), StopAtTicks(0), NoTicks].map(UiWords.slider_ticks_word) == ["marks 11", "stops 2", "none", "none", "none"]

## All four level styles keep distinct wire words.
expect [ContinuousCapacity, DiscreteCapacity, Rating, Relevancy].map(UiWords.level_style_word) == ["continuous", "discrete", "rating", "relevancy"]

## A real threshold at the maximum differs from an absent threshold.
expect UiWords.level_threshold_word(NoThreshold) == "none" and UiWords.level_threshold_word(From(9223372036854775807)) == "9223372036854775807"

## Reversed bounds collapse and nonpositive steps become one.
expect UiWords.range_word({ min: 3, max: -2 }) == "3 3"
	and UiWords.range_word({ min: -2, max: 3 }) == "-2 3"
	and [0, -2, 3].map(UiWords.positive_step) == [1, 1, 3]

key_flag : U8, U8, U8 -> Try(U8, [MalformedKeymap])
key_flag = |byte, letter, flag|
	if byte == letter {
		Ok(flag)
	} else if byte == '-' {
		Ok(0)
	} else {
		Err(MalformedKeymap)
	}

menu_key_name : Str -> Bool
menu_key_name = |key|
	if ["Enter", "Tab", "Backspace", "Escape", "Delete", "ArrowLeft", "ArrowRight", "ArrowDown", "ArrowUp", "Home", "End", "PageUp", "PageDown", "F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12"].contains(key) {
		Bool.True
	} else {
		bytes = key.to_utf8()
		match bytes {
			[byte] => byte >= 32 and byte != 127
			[194, byte] if byte >= 128 and byte <= 159 => Bool.False
			_ => bytes.keep_if(|byte| byte < 128 or byte >= 192).len() == 1
		}
	}

## Primary and Meta each map to Command. UTF-8 length counts bytes.
expect UiWords.decode_menu_keymap("pa----P1:n") == Ok({ key: "n", flags: 8 })
	and UiWords.decode_menu_keymap("pa---M-2:é") == Ok({ key: "é", flags: 8 })
	and UiWords.decode_menu_keymap("paCASMP5:Enter") == Ok({ key: "Enter", flags: 15 })

## Empty, truncated and multi-chord words are invalid. Deletion needs a
## non-Shift modifier, and one scalar or a supported key name is required.
expect UiWords.decode_menu_keymap("") == Err(MalformedKeymap)
	and UiWords.decode_menu_keymap("pa----P1:é") == Err(MalformedKeymap)
	and UiWords.decode_menu_keymap("pa----P1:npa-----1:x") == Err(MalformedKeymap)
	and UiWords.decode_menu_keymap("pa--S--9:Backspace") == Err(InvalidMenuKey("Backspace"))
	and UiWords.decode_menu_keymap("pa-----6:Delete") == Err(InvalidMenuKey("Delete"))
	and UiWords.decode_menu_keymap("pa----P4:Oops") == Err(InvalidMenuKey("Oops"))
	and UiWords.decode_menu_keymap("pa----P2:\u(0085)") == Err(InvalidMenuKey("\u(0085)"))
	and UiWords.decode_menu_keymap("pa----P9:Backspace") == Ok({ key: "Backspace", flags: 8 })

## AppKit's literal forward Delete character has the same modifier rule
## as the named key. Literal Backspace and DEL are control characters.
expect UiWords.decode_menu_keymap("pa-----3:\u(F728)") == Err(InvalidMenuKey("\u(F728)"))
	and UiWords.decode_menu_keymap("pa--S--3:\u(F728)") == Err(InvalidMenuKey("\u(F728)"))
	and UiWords.decode_menu_keymap("pa----P3:\u(F728)") == Ok({ key: "\u(F728)", flags: 8 })
	and UiWords.decode_menu_keymap("pa----P1:\u(08)") == Err(InvalidMenuKey("\u(08)"))
	and UiWords.decode_menu_keymap("pa----P1:\u(7F)") == Err(InvalidMenuKey("\u(7F)"))

## List encoding preserves order, duplicates, and commas, and flattens LF and CR.
expect UiWords.token_lines(["  work ", "  \r\n ", "one\ntwo\rthree", "a,b", "work"]) == "work\none two three\na,b\nwork"

## The empty list has an empty wire word. Blank payload lines never become tokens.
expect UiWords.token_lines([]) == "" and UiWords.parse_token_lines("") == []
	and UiWords.parse_token_lines("\n one \n \t \n two\r\n") == ["one", "two"]

## Every toolbar style has its own word and round-trips.
expect [Automatic, Unified, UnifiedCompact, Expanded].map(UiWords.encode_toolbar_style) == ["automatic", "unified", "unified-compact", "expanded"]
	and [Automatic, Unified, UnifiedCompact, Expanded].all(|tag| UiWords.decode_toolbar_style(UiWords.encode_toolbar_style(tag)) == Ok(tag))

## Reject missing, unrecognized and noncanonical toolbar style words.
expect ["", "other", "UNIFIED", "automatic "].all(|word| UiWords.decode_toolbar_style(word) == Err(UnknownToolbarStyle(word)))

## Every toolbar display has its own word and round-trips.
expect [Standard, IconOnly, IconAndLabel, LabelOnly].map(UiWords.encode_toolbar_display) == ["standard", "icon-only", "icon-and-label", "label-only"]
	and [Standard, IconOnly, IconAndLabel, LabelOnly].all(|tag| UiWords.decode_toolbar_display(UiWords.encode_toolbar_display(tag)) == Ok(tag))

## Reject missing, unrecognized and noncanonical toolbar display words.
expect ["", "other", "ICON-ONLY", "standard "].all(|word| UiWords.decode_toolbar_display(word) == Err(UnknownToolbarDisplay(word)))
