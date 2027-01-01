import FileInternal
import FluentTokens as Fluent
import IconInternal
import RasterInternal
import ServiceWire
import SystemFacts
import UiWords
import engine.Engine as Upstream
import time.GregorianDate

## Shared pure look, layout, input and drawing value types and their wire
## encoders for both `SignalsUi` and `TeaUi`.
##
## No type in this module references a reactive context, `Signal`, `Handler`,
## or `Elem`. Every wire attribute word and default value is defined here once
## so both frontends speak the exact same host protocol.
##
## **When to use:** You want shared UI value types (`Click`, `KeyChord`,
## `CivilDate`, `Padding`, `Raster`, `Mark`, `SemanticTone`), wire word
## codecs, or `fluent_tokens` without depending on `Signals` or `Tea`.
## **Where to start:** Most apps import `SignalsUi` or `TeaUi` directly (which
## re-export these types); import `Look` directly for shared pure helpers.
Look := [].{

	# --- Shared input & list types ---

	## Facts captured for one click: modifiers and optional link details.
	Click : Upstream.Click

	## A pointer's state when dispatched.
	Pointer : Upstream.Pointer

	## A gesture on a selectable list or table.
	Gesture : Upstream.Gesture

	## A list gesture paired with its sequence number and view order.
	AskedGesture : Upstream.AskedGesture

	## The visible row range of a windowed list or tile grid.
	Window : Upstream.Window

	## A native key and the chord the rendered keymap heard.
	Key : { key : Str, code : Str, ctrl : Bool, alt : Bool, shift : Bool, meta : Bool, repeat : Bool, composing : Bool, heard : KeyChord }

	## A key with exact modifiers, shared by TEA and Signals.
	Chord : KeyChord

	## The chord of Command and `key` (a lower-case letter, or a key name
	## such as `"Enter"`).
	command_key : Str -> Chord
	command_key = |key| KeyChord.plain(key).primary()

	## The chord of `key` with no modifiers, such as `"Escape"`.
	plain_key : Str -> Chord
	plain_key = |key| KeyChord.plain(key)

	## The chord of Control and `key`.
	control : Str -> Chord
	control = |key| KeyChord.plain(key).with_ctrl()

	## Add Shift to a chord.
	with_shift : Chord -> Chord
	with_shift = |chord| chord.with_shift()

	## Add Option (Alt) to a chord.
	with_alt : Chord -> Chord
	with_alt = |chord| chord.with_alt()

	## A command can have a native menu key equivalent.
	KeyEquivalent : [NoKey, Key(Chord)]

	## A pre-encoded drawing scene. Build once when marks change so high-frequency
	## viewport (`space`) changes do not re-serialize unchanged marks.
	Scene :: Str.{
		is_eq : _
	}

	## Encode marks into a reusable [Scene] without retaining the raw mark list.
	scene : List(Mark) -> Scene
	scene = |marks| Scene.(Look.scene_text(marks))

	## Recover the wire encoding of a [Scene].
	encoded_scene : Scene -> Str
	encoded_scene = |Scene.(wire)| wire

	# --- Window types & codecs ---

	## The app's display name or the title text the app supplies.
	WindowTitle : UiWords.WindowTitle

	## An open dimension or a limit in points of content.
	BoundDim : UiWords.BoundDim

	## A size limit's width and height. Either side may remain open.
	WindowBoundAxes : UiWords.WindowBoundAxes

	## An unbounded or axis-specific size limit.
	WindowBounds : UiWords.WindowBounds

	## Whether the user can drag the edges to resize the window.
	WindowResizing : UiWords.WindowResizing

	## The semantic role of an AppKit visual effect.
	Material : UiWords.Material

	## The preferred color scheme.
	WindowScheme : UiWords.WindowScheme

	## The window fill or semantic material. `Solid` is a colour of the app's own,
	## behind the title bar and toolbar too.
	WindowBackground : UiWords.WindowBackground

	## The title bar style.
	WindowTitleBar : UiWords.WindowTitleBar

	## The look of the entire window. The defaults follow the system.
	WindowAppearance := {
		scheme : WindowScheme ?? FollowSystem,
		background : WindowBackground ?? Opaque,
		title_bar : WindowTitleBar ?? Standard,
	}

	## Remember a window's position and size under a name unique among open windows.
	## A saved frame takes precedence over the startup size and position.
	WindowFrame : UiWords.WindowFrame

	## The window's presentation, including a full-screen Space or a minimized window in the Dock.
	WindowState : UiWords.WindowState

	## The opening position, content size and presentation, read once on mount.
	## A FixedSize window cannot open in FullScreen.
	## `At` takes points from the primary display's top-left, y down.
	WindowStartup := {
		position : UiWords.WindowPosition ?? SystemPosition,
		size : UiWords.WindowSize ?? FitContent,
		state : WindowState ?? Normal,
	}

	## Whether the page shows the window. A `Hidden` window stays open with all that is
	## in it, and its timers, tasks and subscriptions go on. macOS and the host never
	## show or hide it against this value.
	WindowVisibility : UiWords.WindowVisibility

	## Why a window hears a request to close: the person closes it, or quits the app.
	CloseReason : UiWords.CloseReason

	## The opening position of a window.
	WindowPosition : UiWords.WindowPosition

	## The opening content size of a window.
	WindowSize : UiWords.WindowSize

	## Encode the app name or a literal title for the native host.
	encode_window_title = UiWords.encode_window_title

	## Parse an encoded title.
	decode_window_title = UiWords.decode_window_title

	## Encode the two axes of a size limit.
	encode_window_bounds = UiWords.encode_window_bounds

	## Parse an encoded size limit.
	decode_window_bounds = UiWords.decode_window_bounds

	## Encode the opening position.
	encode_window_startup_pos = UiWords.encode_window_startup_pos

	## Parse an encoded opening position.
	decode_window_startup_pos = UiWords.decode_window_startup_pos

	## Encode the opening content size.
	encode_window_startup_size = UiWords.encode_window_startup_size

	## Parse an encoded opening content size.
	decode_window_startup_size = UiWords.decode_window_startup_size

	## Encode the preferred color scheme.
	encode_window_scheme = UiWords.encode_window_scheme

	## Parse the preferred color scheme.
	decode_window_scheme = UiWords.decode_window_scheme

	## Encode the window fill or semantic material.
	encode_window_background = UiWords.encode_window_background

	## Parse the window fill or semantic material.
	decode_window_background = UiWords.decode_window_background

	## Encode the title bar style.
	encode_window_title_bar = UiWords.encode_window_title_bar

	## Parse the title bar style.
	decode_window_title_bar = UiWords.decode_window_title_bar

	## Check a frame name before passing it to AppKit.
	encode_frame_name = UiWords.encode_frame_name

	## Encode the initial window presentation for the native host.
	encode_window_state = UiWords.encode_window_state

	## Parse the current presentation of a window.
	decode_window_state = UiWords.decode_window_state

	## Encode whether a window is resizable.
	encode_window_resizing = UiWords.encode_window_resizing

	## Encode whether a window is visible or hidden.
	encode_window_visibility = UiWords.encode_window_visibility

	## Decode the reason a window close was requested.
	decode_close_reason = UiWords.decode_close_reason

	# --- Shared looks ---

	## A side of an element's frame. `Auto` is its natural size; `Fill` takes
	## the room its stack offers on that side (`FillAtLeast(n)` too, but never
	## less than `n` points, and `FillAtMost(n)` never more); the others bound it,
	## in points. The alignment of its container places an element that takes less
	## than the room.
	Length : [Auto, Fill, FillAtLeast(U32), FillAtMost(U32), Fixed(U32), AtLeast(U32), AtMost(U32), Between({ min : U32, max : U32 })]

	## Which element gives way first when its row is too narrow: `Yield`
	## truncates or shrinks before its neighbours, `Resist` after them.
	Squeeze : [Standard, Yield, Resist]

	## Each edge of an inset, in points; name only those that are not zero.
	Edges := { top : U32 ?? 0, leading : U32 ?? 0, bottom : U32 ?? 0, trailing : U32 ?? 0 }

	## Space inside a container's edges: `All(12)`, `Axes({ horizontal: 12,
	## vertical: 4 })` or `Each({ top: 8 })`.
	Insets : [Zero, All(U32), Axes({ horizontal : U32, vertical : U32 }), Each(Edges)]

	## Where a vertical stack places its children across its width; `Fill`
	## stretches each to it.
	HorizontalAlign : [Leading, Center, Trailing, Fill]

	## Where a horizontal stack places its children across its height;
	## `Fill` stretches each to it.
	VerticalAlign : [Top, Center, Bottom, FirstBaseline, Fill]

	## How a stack shares out its length. `Gravity` packs children at the
	## start, and a child with a `Fill` length takes the spare room. With
	## `Fill`, all children share it equally when none of them has one.
	Distribution : [Gravity, Fill, FillEqually, FillProportionally, EqualSpacing, EqualCentering]

	## AppKit's text styles (NSFont.TextStyle), which follow the system font.
	TextStyle : [LargeTitle, Title1, Title2, Title3, Headline, Subheadline, Body, Callout, Footnote, Caption1, Caption2]

	## A text's point size: the text style's own, or a fixed size for a
	## display such as a large readout.
	FontSize : [Standard, Fixed(U32)]

	## A weight over the text style's; `Standard` keeps the style's own.
	Weight : [Standard, Light, Regular, Medium, Semibold, Bold, Heavy]

	## The design of the system font. `Inherited` is that of the `Ui.font`
	## around it, or else `Proportional`, the usual one. `Rounded` and `Serif`
	## suit a title or a large readout, and `Monospaced` gives every character
	## the same width.
	Design : [Inherited, Proportional, Rounded, Serif, Monospaced]

	## The digits of the design. `Monospaced` gives them all the same width, so
	## that a number keeps still while it changes: `{ design: Rounded, digits: Monospaced }`.
	Digits : [Standard, Monospaced]

	## The bold and italic traits requested from a packaged font file.
	FontFace : UiWords.FontFace

	## A static TTF or OTF in assets/, its exact family name and its face.
	PackagedFontProps : UiWords.PackagedFontProps

	## Choose the system face or a face the app ships in assets/.
	TextFont : [SystemFont, PackagedFont(PackagedFontProps)]

	## Choose clipping, an ellipsis, or wrapping when text exceeds its width.
	## `WrapUpTo(n)` limits wrapping to a positive number of lines.
	TextOverflow : [Clip, TruncateHead, TruncateMiddle, TruncateTail, Wrap, WrapUpTo(U32)]

	## How lines of text sit in their frame. `Natural` follows the language.
	TextAlign : [Natural, Leading, Center, Trailing, Justified]

	## A colour. The named ones are AppKit's semantic colours, which follow
	## light and dark mode, increased contrast and the user's accent colour.
	## `Adaptive` is the escape hatch: a `0xRRGGBB` for light windows and one
	## for dark ones, so a chosen colour is never wrong in either.
	Color : UiWords.Color

	## The system size for a control. Most controls default to `Regular`.
	ControlSize : [Mini, Small, Regular, Large]

	## How a button is drawn (NSButton.BezelStyle); `Borderless` draws only
	## its title or symbol. `Help` draws a round question mark and keeps
	## the title as its VoiceOver label.
	## `Face` is a push button whose surface the app describes.
	Bezel : [Push, FlexiblePush, Toolbar, AccessoryBar, Badge, Circular, SmallSquare, Borderless, Help, Face(ButtonFace)]

	## The surface of a button in the words of a `box`, on which the title and the
	## symbol have the `color`. A radius of more than half the height makes a
	## capsule. The button keeps AppKit's size, keys and focus ring, and fades while
	## it is disabled. A `tint` changes nothing on it.
	ButtonFace := {
		fill : FaceFill ?? Solid(ControlBackground),
		border : Border ?? NoBorder,
		radius : U32 ?? 8,
		color : Color ?? Label,
		pressed : PressedFace ?? Shaded,
	}

	## What a `ButtonFace` is filled with.
	FaceFill : [Solid(Color), Gradient(LinearGradient)]

	## How a `ButtonFace` looks while it is held. `Shaded` is a little darker in a
	## light window and lighter in a dark one, as AppKit's own buttons are.
	PressedFace : [Shaded, Look({ fill : FaceFill, border : Border, color : Color })]

	## The colour that marks a control. `Standard` is AppKit's own, which is the
	## accent colour that the user chose wherever AppKit marks something with it.
	## `Tinted` is the app's own, for the few controls that stand for something in
	## the app. AppKit chooses a title that can be read on it, dims it while the
	## control is disabled and takes it away while the window is inactive. The
	## controls that have the option are in docs/ui.adoc, Tints.
	Tint : [Standard, Tinted(Color)]

	## Whether macOS may change what a person types, such as straight quotes to curly
	## ones, two hyphens to a dash, or an abbreviation to its text. `System` follows the
	## person's own settings, and `Off` keeps every character as typed. `Automatic` is
	## `Off` where the view's own `design` is `Monospaced`, because that text is code or
	## data, and `System` elsewhere. Pasted text always stays as it is.
	Substitutions : [Automatic, System, Off]

	## What a button means to its window: `Default` answers Return and is
	## drawn in the accent colour, `Cancel` answers Escape, `Destructive` is
	## drawn as destructive.
	ButtonRole : [Normal, Default, Cancel, Destructive]

	## An SF Symbol beside a control's title, by name (`"trash"`).
	Icon : [NoIcon, Symbol(Str)]

	## Whether a control shows its title. A `Hidden` title still names the
	## control to VoiceOver, so an icon-only button keeps one.
	TitleDisplay : [Visible, Hidden]

	## The line around a box: none, solid or dashed, in points. `Sides` draws
	## a straight line along each edge that has a width, and the box's rounded
	## corners cut off their ends. Light lines at the top and the leading edge and
	## dark ones at the others make a box look raised, and the reverse makes it
	## look sunken.
	Border : [NoBorder, Line({ color : Color, width : U32 }), Dashed({ color : Color, width : U32 }), Sides({ colors : SideColors, widths : Edges })]

	## The colours of a box's side lines: `All(Separator)`, or one for each side.
	SideColors : [All(Color), Each({ top : Color, leading : Color, bottom : Color, trailing : Color })]

	## The scale of an SF Symbol relative to its text style. Images default
	## to `Medium`.
	SymbolScale : [Small, Medium, Large]

	## How the layers of an SF Symbol take their colours. The `color` of the
	## image draws all of them with `Monochrome`, and `Hierarchical` draws the
	## layers behind the first one fainter. With `TwoColors(behind)` it draws
	## the first layer and `behind` the others, and `ThreeColors(second, third)`
	## has a colour for each. `Multicolor` ignores it and draws the symbol's own
	## colours. Use that only for a symbol that has some: AppKit draws a layer
	## without a colour of its own in black, in dark mode too.
	SymbolRendering : [Monochrome, Hierarchical, TwoColors(Color), ThreeColors(Color, Color), Multicolor]

	# --- Containers ---

	## A vertical stack leaves 8 points between children by default, with no

	# --- Containers ---

	## padding and children aligned to the leading edge.
	VStackProps := {
		spacing : U32 ?? 8,
		padding : Insets ?? Zero,
		align : HorizontalAlign ?? Leading,
		distribution : Distribution ?? Gravity,
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Children laid out top to bottom: `Ui.vstack({ spacing: 12, align: Fill }, kids)`,

	## padding and children centred vertically.
	HStackProps := {
		spacing : U32 ?? 8,
		padding : Insets ?? Zero,
		align : VerticalAlign ?? Center,
		distribution : Distribution ?? Gravity,
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Alignment of children along each wrapped line.
	WrapAlign : [Leading, Center, Trailing]

	## Where a wrapped line places a child that is lower than the line.
	## `FirstBaseline` puts the first lines of text on one line; a child
	## without text stands on it.
	LineAlign : [Top, Center, Bottom, FirstBaseline]

	## Wrap spacing and padding in points. By default the wrap fills its
	## parent's width and grows in height as children form more lines.
	WrapProps := {
		spacing_x : U32 ?? 8,
		spacing_y : U32 ?? 8,
		padding : Insets ?? Zero,
		align : WrapAlign ?? Leading,
		line_align : LineAlign ?? Top,
		width : Length ?? Fill,
	}

	## A positive fixed column count, or as many columns as fit at a
	## positive minimum width in points.
	GridColumns : [FixedColumns(U32), AutoFill({ min_width : U32 })]

	## Equal columns, with 8 points between them and no padding by default.
	GridProps := {
		columns : GridColumns ?? AutoFill({ min_width: 220 }),
		spacing_x : U32 ?? 8,
		spacing_y : U32 ?? 8,
		padding : Insets ?? Zero,
		width : Length ?? Fill,
	}

	## Where a column's cells sit across its width.
	ColumnPlacement : [Leading, Center, Trailing, Fill]

	## Vertical text baseline alignment within each form grid row.
	GridBaseline : [FirstBaseline, LastBaseline, Unaligned]

	## Column placement, spacing in points, baseline alignment and the grid's width.
	FormGridProps := {
		columns : List(ColumnPlacement) ?? [Trailing, Leading],
		row_spacing : U32 ?? 8,
		column_spacing : U32 ?? 8,
		baseline : GridBaseline ?? FirstBaseline,
		width : Length ?? Auto,
	}

	## Aligns form rows in columns, with trailing-aligned labels and leading controls

	## What a box is filled with: a colour by its name, a colour that the app
	## already holds as a `Color`, a material, or a gradient. `Material` blurs
	## what the window shows behind the box, and `MaterialBehindWindow` what
	## lies behind the window.
	BoxFill : [
		Solid(Color),
		Material(Material),
		MaterialBehindWindow(Material),
		Gradient(LinearGradient),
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

	## Where a gradient's last colour is. Leading and trailing follow the language.
	GradientDirection : [ToBottom, ToTrailing, ToBottomTrailing, ToTopTrailing]

	## Colours at even distances, the first one at the top or the leading edge.
	LinearGradient := { colors : List(Color), direction : GradientDirection ?? ToBottom }

	## A soft shadow around a box, or none. It takes no room.
	Shadow : [NoShadow, DropShadow(ShadowProps)]

	## The softness and offset of a shadow in points, each at most 100. A
	## positive `down` moves it down, and a positive `across` to the trailing
	## side. `opacity` goes from 0 to 1.
	ShadowProps := {
		blur : U32 ?? 8,
		down : I32 ?? 2,
		across : I32 ?? 0,
		color : Color ?? Adaptive({ light: 0x000000, dark: 0x000000 }),
		opacity : F64 ?? 0.25,
	}

	## A surface around one child: a fill, a border and rounded corners,
	## with `padding` between them and the child. `opacity` goes from 0 to 1 and
	## fades the box with all that is in it, which can still be clicked and read.
	BoxProps := {
		fill : BoxFill ?? ControlBackground,
		border : Border ?? NoBorder,
		shadow : Shadow ?? NoShadow,
		opacity : F64 ?? 1,
		radius : U32 ?? 8,
		padding : Insets ?? All(12),
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Side by side, or the primary pane above the secondary pane.
	SplitAxis : [SideBySide, Stacked]

	## The native divider's thickness and appearance.
	SplitDivider : [Thin, Thick, PaneSplitter]

	## Both panes visible, the primary hidden or the secondary hidden.
	SplitCollapse : [Expanded, FirstCollapsed, SecondCollapsed]

	## Whether a side pane is shown in a window that has nothing remembered.
	PaneState : [Shown, Collapsed]

	## The widths that a person can drag a pane to. `Standard` leaves them to
	## AppKit, and `Between` gives them in points.
	PaneWidth : [Standard, Between({ min : U32, max : U32 })]

	## What is behind a side pane, up to the top of the window. `Standard` is AppKit's
	## own: a material for a sidebar, and the window's background for an inspector.
	PaneBackground : [Standard, Solid(Color)]

	## The direction an area scrolls. Content lays out top to bottom for
	## `Vertical` and `Both`, and leading to trailing for `Horizontal`.
	ScrollAxis : [Vertical, Horizontal, Both]

	## A scroll area. It opens `opening_height` points high (the window opens
	## to fit it) and from then on the window decides its height, within
	## `height`. A window holding a scroll area or a list stops growing to
	## fit its content: the scroll area takes the slack. `opening_width` is
	## the preferred starting width for `Horizontal` and `Both`.
	ScrollProps := {
		axis : ScrollAxis ?? Vertical,
		opening_width : U32 ?? 320,
		opening_height : U32 ?? 240,
		height : Length ?? AtLeast(80),
		width : Length ?? Fill,
		spacing : U32 ?? 8,
		padding : Insets ?? Zero,
	}

	# --- Lists & outlines ---

	## How wide a column is. A `Fill` column takes the room that the others leave in
	## the list, but never less than its `min_width`. Several share that room
	## equally. A person who drags the edge of a column gives it a width that it keeps.
	ColumnWidth : [Points(U32), Fill]

	## One named column under a header. Widths are in points.
	Column := {
		key : Str,
		heading : Str,
		width : ColumnWidth ?? Points(120),
		min_width : U32 ?? 40,
		max_width : [Unbounded, AtMost(U32)] ?? Unbounded,
		align : [Leading, Center, Trailing] ?? Leading,
		resize : [Resizable, Locked] ?? Resizable,
		sort : [Unsortable, Sortable] ?? Unsortable,
	}

	## A headerless list, or a table whose row children follow this declaration.
	Columns : [OneColumn, Columns(List(Column))]

	## The lines of a list or an outline: under each row, and between named columns.
	## Without named columns there are no lines between columns. The usual colour is AppKit's.
	## Another one gets stronger with Increase Contrast.
	GridLines := {
		rows : [NoLine, Solid, Dashed] ?? NoLine,
		columns : [NoLine, Solid] ?? NoLine,
		tint : Tint ?? Standard,
	}

	## The frame around a list, an outline, tiles or a text area. `Bezel` is
	## AppKit's own. `NoBorder` leaves it out, for one that reaches the edges of its
	## window, pane or box. A text area with `background: Clear` as well has no room
	## around its text, so give it a `Ui.box` with padding.
	AreaBorder : [Bezel, NoBorder]

	## The table's native style. Automatic follows the list's placement.
	ListStyle : [Automatic, Inset, FullWidth, Plain, SourceList]

	## The shape behind a selected row or tile. `Automatic` is AppKit's for the style of the
	## list, and slightly rounded for a tile. `Square` has corners. `Pill` has round ends,
	## whose radius is 18 points at most, so that they stay clear of the text in a high row.
	## `Rounded` has a radius of the app's own in points, up to half the height and the width.
	SelectionShape : [Automatic, Square, Pill, Rounded(U32)]

	## The column and direction shown in the header. The app sorts the rows.
	ColumnSort : [Unsorted, Ascending(Str), Descending(Str)]

	## Whether columns can be reordered by the user.
	ColumnOrder : [Fixed, Reorderable]

	## Whether column widths and order are remembered under a name.
	ColumnRemember : [Forget, Remember(Str)]

	## Whether alternating rows are shaded.
	RowStripes : [Plain, Striped]

	## Whether a section header stays pinned while its section scrolls.
	## `Auto` floats in `list` and scrolls in the others.
	SectionHeaders : [Auto, Floating, Scrolling]

	## Whether a row in a list is an item or a section header.
	RowKind : [Item, SectionHeader]

	## Whether the app has selected this row.
	RowSelection : [Selected, Unselected]

	## Whether a row has children and shows them.
	Disclosure : [Leaf, Collapsed, Expanded]

	## Which change the user requested with the triangle or arrow keys.
	DiscloseRequest : [Expand, Collapse]

	## The size in points of each tile in a grid. Both dimensions must be positive.
	TileSize : { width : U32, height : U32 }

	## Whether a label can be edited in place.
	EditingMode : [Editable, Locked]

	# --- Text ---

	## Text defaults to the system's `Body` style and `Label` colour. It shows
	## an ellipsis at the end if it exceeds the available width.
	TextProps := {
		style : TextStyle ?? Body,
		size : FontSize ?? Standard,
		weight : Weight ?? Standard,
		design : Design ?? Inherited,
		digits : Digits ?? Standard,
		font : TextFont ?? SystemFont,
		color : Color ?? Label,
		overflow : TextOverflow ?? TruncateTail,
		align : TextAlign ?? Natural,
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Whether a status text is announced when it changes, and how urgently.
	Announcement : [Quiet, Polite, Assertive]

	## How soon a spoken announcement is presented.
	Politeness : [Polite, Assertive]

	## A status text announces changes politely by default and uses ordinary text styling.
	StatusTextProps := {
		announcement : Announcement ?? Polite,
		text : TextProps ?? {},
	}

	## An announcement's sequence number identifies the event. Give repeated
	## messages fresh numbers, and use empty text to start silently.
	AnnouncementEvent := {
		seq : U64,
		text : Str,
		politeness : Politeness ?? Polite,
	}

	## Encode the face, asset and family after checking them for invalid fields.
	encode_packaged_font = UiWords.encode_packaged_font

	## Read a packaged font attribute without crashing on malformed input.
	decode_packaged_font = UiWords.decode_packaged_font

	# --- Controls ---

	## How prominently the window presents an alert.
	AlertStyle : UiWords.AlertStyle

	## The Cancel button answers Escape. A Destructive button warns of a change that cannot be undone.
	AlertButtonRole : UiWords.AlertButtonRole

	## The app controls whether its window is asking the question.
	AlertPresentation : [Presented, Dismissed]

	## Check a list of alert buttons before passing it to `alert`.
	validate_alert_buttons : List({ role : AlertButtonRole, ..others }) -> Try(List({ role : AlertButtonRole, ..others }), [EmptyButtons, TooManyButtons(U64), MultipleCancelButtons])
	validate_alert_buttons = |buttons| {
		UiWords.validate_alert_roles(buttons.map(|answer| answer.role))?
		Ok(buttons)
	}

	## Whether the sheet is attached to its owner window or waiting to attach.
	SheetPresentation : [Presented, Dismissed]

	## A control's VoiceOver name. Empty and whitespace-only labels are unnamed.
	AccessibleLabel : [Unnamed, Named(Str)]

	## Use `Str.trim` to detect blank labels and send every other label verbatim.
	accessible_label : Str -> AccessibleLabel
	accessible_label = |raw| if (raw.trim().is_empty()) Unnamed else Named(raw)

	## Encode an unnamed control as an empty attribute to clear its native label.
	label_attr_word : Str -> Str
	label_attr_word = |raw| match accessible_label(raw) {
		Unnamed => ""
		Named(name) => name
	}

	## `Hidden` names the control for VoiceOver. `Above` and `Leading` also show the label beside it.
	## A visible label fades while the control is disabled.
	LabelPlacement : [Hidden, Above, Leading]

	## The frame of a field. `Bezel` is AppKit's own, with AppKit's colours.
	## `NoBorder` leaves it out, and only then do the colours apply, because AppKit
	## doesn't fill the whole of a field that has a bezel.
	FieldBorder : [Bezel, NoBorder(FieldColors)]

	## The colours of a field without a border. The placeholder has a faint form
	## of `color`. With `Clear`, what lies behind the field shows through.
	FieldColors := {
		color : Color ?? Label,
		background : Color ?? Clear,
	}

	## The bezel style of a single-line text field.
	FieldBezel : [Square, Rounded]

	## How a token is drawn (NSTokenField.TokenStyle). `Standard` and `Squared` have
	## a fill in a light form of the accent colour. `PlainSquared` has none.
	TokenStyle : [Standard, Squared, PlainSquared]

	## An undirected range of Unicode scalar offsets. Equal endpoints mark a caret.
	TextRange : UiWords.TextRange

	## Place an insertion point before the scalar at `offset`.
	caret_at : U64 -> TextRange
	caret_at = |offset| UiWords.TextRange.{ start: offset, end: offset }

	## The field's text and selection, updated together after an edit.
	TextState : UiWords.TextState

	## What an aggregate checkbox shows.
	CheckState : UiWords.CheckState

	## Derive the aggregate state. An empty list is unchecked.
	check_state : List(Bool) -> CheckState
	check_state = UiWords.check_state

	## The marks along a slider: none, some that only show where the thumb is, or
	## some that it stops at. The number counts both ends, so `Ticks(11)` marks
	## every ten from 0 to 100. Below two there are none.
	SliderTicks : UiWords.SliderTicks

	## What a stepper does at an end of its range.
	StepperEnds : UiWords.StepperEnds

	## Draw a continuous or discrete capacity bar, stars, or a relevancy bar.
	LevelStyle : UiWords.LevelStyle

	## The first value drawn in the warning or critical colour.
	LevelThreshold : UiWords.LevelThreshold

	## Standard opens the colour panel, Minimal opens a popover of swatches,
	## and Expanded offers both.
	ColorWellStyle : [Standard, Minimal, Expanded]

	## An inclusive date bound, or the corresponding edge of the picker range.
	DateLimit : [NoLimit, Limit(GregorianDate)]

	## A date field with an optional stepper, or a month calendar.
	DatePickerStyle : [FieldAndStepper, Field, Calendar]

	## The precision of a time picker.
	TimePrecision : [Minutes, Seconds]

	## The style of a time picker.
	TimePickerStyle : [FieldAndStepper, Field, Clock]

	## A dropdown item, segment, tab or radio button stores `key` and shows `label`. Labels
	## can repeat. Keys must differ, because a pick sends one: of two choices with
	## the same key the first is shown as selected, and the app says so on stderr.
	Choice : UiWords.Choice

	## Use each title as its own key, as in `Ui.choices(["Low", "High"])`.
	choices : List(Str) -> List(Choice)
	choices = |titles| titles.map(|label| { key: label, label })

	## The layout direction of a radio group.
	RadioDirection : [Vertical, Horizontal]

	## Describe what an image tells the reader. Leave it out of the
	## accessibility tree if nearby text already says the same thing.
	Description : [Decorative, Described(Str)]

	## How an SF Symbol is drawn: its colour or colours, and its size and weight
	## as the text style it sits beside, at a scale. `weight` replaces the
	## style's own.
	ImageProps := {
		description : Description ?? Decorative,
		color : Color ?? Label,
		rendering : SymbolRendering ?? Monochrome,
		style : TextStyle ?? Body,
		weight : Weight ?? Standard,
		scale : SymbolScale ?? Medium,
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## How an image fits a frame of another shape: `Fit` shows all of it,
	## `Fill` covers the frame and crops what overflows, `Stretch` distorts
	## it to the frame, and `Original` draws it at its own size, centred and
	## clipped.
	ImageScaling : [Fit, Fill, Stretch, Original]

	## How an image from the app's assets is drawn. Its natural size is the
	## image's own, in points; bound one side and the other follows the
	## image's aspect ratio, bound both and `scaling` fits it. Choose
	## `Described(text)` for an informative image or `Decorative` to skip it.
	AssetImageProps := {
		description : Description,
		scaling : ImageScaling ?? Fit,
		width : Length ?? Auto,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	## Why a file is not shown. `NotAPicture`: macOS reads no picture in it. PDF and SVG
	## files are none here. `TooLarge`: it has more than 256 MiB or 268 million pixels.
	## `Unreadable`: it changed or went since the app got it, or its volume did.
	PictureFailure : [NotAPicture, TooLarge, Unreadable]

	## A task at rest, working toward an unknown total, or counting completed units.
	## A zero total draws as 0/1 and completed units stop at the total.
	Progress : UiWords.Progress

	## Short text displayed beside the app's Dock icon, or no badge.
	DockBadge : UiWords.DockBadge

	## A command of the standard Edit menu that an app can answer.
	EditCommand : [Undo, Redo, Cut, Copy, Delete]

	## Whether a paste handler accepts folders as well as files.
	PasteFolders : [Refuse, Take]

	## Whether a paste handler accepts pictures as well as files.
	PastePictures : [Skip, Take]

	## Whether a file picker accepts one file or several.
	FileSelection : [SingleFile, MultipleFiles]

	## What a status item draws: an SF Symbol by name, or an image from
	## `assets/`. Both are drawn in the one colour of the menu bar, and of an
	## image only its transparency counts.
	StatusIcon : [Symbol(Str), Asset(Str)]

	## How the toolbar sits against the title.
	ToolbarStyle : UiWords.ToolbarStyle

	## The wire word for a toolbar's style.
	encode_toolbar_style = UiWords.encode_toolbar_style

	## Parse the style or return the unrecognized word.
	decode_toolbar_style = UiWords.decode_toolbar_style

	## How toolbar items show their icons and labels.
	ToolbarDisplay : UiWords.ToolbarDisplay

	## The wire word for a toolbar's display.
	encode_toolbar_display = UiWords.encode_toolbar_display

	## Parse the display or return the unrecognized word.
	decode_toolbar_display = UiWords.decode_toolbar_display

	## The window toolbar's placement and item display.
	ToolbarProps := {
		style : ToolbarStyle ?? Automatic,
		display : ToolbarDisplay ?? Standard,
	}

	## A stable, nonempty key unique among buttons and menus in this toolbar.
	ToolbarButtonProps := { key : Str }

	## When a drop zone has an outline: `Always`, dashed until files are over
	## the zone, or only `WhileDragging` them over it, for a zone around content
	## that has a look of its own.
	DropOutline : [Always, WhileDragging]

	## The preferred edge of the anchor. AppKit can choose a different
	## edge when the popover would not fit there.
	PopoverEdge : [Above, Below, Leading, Trailing]

	## Whether to present the popover beside its anchor.
	PopoverPresentation : [Presented, Dismissed]

	# --- Drawing ---

	## A point of a surface's scene, in its `space`'s units.
	Point : { x : F64, y : F64 }

	## A rectangle measured from its top-left corner, with position and size
	## expressed in the surface's coordinate space.
	Area : { x : F64, y : F64, width : F64, height : F64 }

	## A number in a scene: a constant, the latest scalar of the native
	## source named `source` (`Source`), or the value at `index` (from 0) of
	## its latest series (`Element`), as `offset + scale * value`. A source
	## that is not registered, or has nothing yet, and an index past the end
	## of the series, count as 0, so the number is `offset`.
	Number : [
		Value(F64),
		Source({ source : Str, scale : F64, offset : F64 }),
		Element({ source : Str, index : U64, scale : F64, offset : F64 }),
	]

	## One step of a `Path`, from where the last one ended.
	Segment : [MoveTo(Point), LineTo(Point), QuadTo(Point, Point), CurveTo(Point, Point, Point), Close]

	## A shape. `Wave`, `Ring` and `Bars` draw the latest series of the
	## native source named `source`: each value `v` counts as
	## `(v - low) / (high - low)`, 0 at `low` and 1 at `high`. `Wave` is a
	## polyline across `area`, its first value at the left edge, its last at
	## the right, 0 on the bottom edge and 1 on the top. `Ring` is a closed
	## polyline around (`x`, `y`), the first value at the top and the rest
	## clockwise, each `radius + depth * t` from the centre. `Bars` divides
	## `area` into one column per value, `gap` apart, each bar rising from the
	## bottom edge to `t` of the height. `Lissajous` plots the series named
	## `across` against the one named `down`, value by value, as a polyline
	## in `area`: `t` of `across` 0 at the left edge and 1 at the right, `t`
	## of `down` 0 at the bottom and 1 at the top (a stereo vectorscope of
	## `audio.left` and `audio.right`, say); it has as many points as the
	## shorter series. A source that is not registered, or has nothing yet,
	## draws nothing.
	Shape : [
		Rect(Area),
		Oval(Area),
		Polyline(List(Point)),
		Polygon(List(Point)),
		Path(List(Segment)),
		Wave({ source : Str, area : Area, low : F64, high : F64 }),
		Ring({ source : Str, x : F64, y : F64, radius : F64, depth : F64, low : F64, high : F64 }),
		Bars({ source : Str, area : Area, low : F64, high : F64, gap : F64 }),
		Lissajous({ across : Str, down : Str, area : Area, low : F64, high : F64 }),
	]

	## How a shape's outline is drawn: its colour and its line width, in the
	## scene's units, with round joins and caps. The width is a `Number`, so
	## a source can drive it; a width below 0 draws as 0, so nothing.
	Pen : { color : Color, width : Number }

	## The part of a text's box that is at its place. A scene is never
	## mirrored, so these are the sides that a person sees.
	TextAnchor : [Center, Top, Bottom, Left, Right, TopLeft, TopRight, BottomLeft, BottomRight]

	## The design of a text in a scene. A scene is a drawing, so it takes no
	## design from a `Ui.font` around it.
	SceneDesign : [Proportional, Rounded, Serif, Monospaced]

	## One line of text in a scene. `anchor` says which part of it is at `at`.
	## `size` is the size of the font and `max_width` the most room it may take,
	## both in the scene's units, so they grow with it. A longer text ends in
	## an ellipsis, and with room for neither it is not drawn. Line breaks, tabs and other control characters are spaces.
	SceneText := {
		text : Str,
		at : Point,
		color : Color ?? Label,
		size : F64 ?? 11,
		weight : Weight ?? Regular,
		design : SceneDesign ?? Proportional,
		digits : Digits ?? Standard,
		anchor : TextAnchor ?? Center,
		max_width : [Unbounded, AtMost(F64)] ?? Unbounded,
	}.{
		is_eq : _
	}

	## One step of a surface's scene, drawn in order, as a canvas draws.
	## `Fill` and `Stroke` draw a shape, and `Text` a line of text; `Translate`, `Rotate` (radians,
	## clockwise), `Scale` and `Matrix` (`x' = a x + c y + tx`, `y' = b x + d y
	## + ty`) move what is drawn after them, and `Opacity` multiplies its
	## opacity; `Save` keeps the current transform and opacity, and the
	## matching `Restore` returns to them.
	Mark : [
		Fill(Shape, Color),
		Stroke(Shape, Pen),
		Text(SceneText),
		Save,
		Restore,
		Translate(Number, Number),
		Rotate(Number),
		Scale(Number, Number),
		Matrix({ a : F64, b : F64, c : F64, d : F64, tx : F64, ty : F64 }),
		Opacity(Number),
	]

	## A scene's units. `Points`: one unit is one point, from the surface's
	## top-left corner, y down. `Fit(area)`: that rectangle of the scene,
	## scaled without distortion to the largest size that fits the surface,
	## and centred in it, so it follows the surface as it resizes. Another
	## `area` pans and zooms, and sends no scene.
	Space : [Points, Fit(Area)]

	## When a surface draws a new frame. `OnDemand`: when its scene, look or
	## size changes, or a source it reads says it changed. `Display`: at
	## every refresh of its display, while it is in a window and not hidden,
	## reading its native sources each time without a turn of the engine; a
	## change of scene, look or size shows from the next refresh. `Ambient`:
	## at up to 30 frames a second, for a picture that is only there for its
	## looks. It stands still, as with `OnDemand`, while the person has Reduce
	## Motion on or the Mac is in Low Power Mode, and then goes on from there.
	Pacing : [OnDemand, Display, Ambient]

	## Each new frame first draws the previous one beneath it (`Trail`), or
	## not. `half_life_ms` is how long the old picture takes to fade to half
	## its opacity; `zoom` is how much it grows each second (1 for none),
	## `turn` how far it turns each second (radians, clockwise), both about
	## the surface's centre, and `shift` how far it moves each second, in
	## points. All four are rates, so a trail lasts as long at any refresh
	## rate.
	Trail : [NoTrail, Trail({ half_life_ms : F64, zoom : F64, turn : F64, shift : Point })]

	## A surface's own GPU shaders, in two stages (docs/ui.adoc, "Shaders").
	## Each is Metal Shading Language source defining one function,
	## `float4 warp(Frame f, Params p)` or `float4 composite(Frame f, Params p)`,
	## and any helpers above it; the host supplies the header (`Frame`,
	## `Params` and the helpers) and the entry point around it.
	##
	## Each frame, `warp` makes the new frame from the previous one (`f.image`)
	## in place of the trail, the scene's marks are drawn over it, and the
	## result is the next frame's `f.image`. `composite` then maps that frame
	## (its `f.image`) to the screen without feeding back. With `composite`
	## alone, the frame under it is the scene over the background (and the
	## trail, if there is one), drawn fresh.
	##
	## `params` name numbers the stages read as `p.NAME` (a `float`): each a
	## `Number`, so a native source can drive it, read once per frame in the
	## host without a turn of the engine. A name is lowercase letters, digits
	## and `_`, not starting with a digit, at most 32 bytes, and there are at
	## most 16.
	##
	## With `OnDemand` pacing the stages run once for each new frame, and
	## `f.time` is the moment it was drawn.
	##
	## Shaders run only with the Metal renderer. Elsewhere the surface draws its marks and its trail, as without them:
	## `on_shader` reports which (`Fallback`).
	Shader : [NoShader, Shaders(ShaderProps)]

	## The source of one stage, or none.
	Stage : [NoStage, Stage(Str)]

	## Name the stages that the surface has, and the numbers that they read.
	## A stage reads each of its `colors` as a `float4`: the red, green and blue light
	## that the colour has in the view's appearance now, and its opacity.
	ShaderProps := { warp : Stage ?? NoStage, composite : Stage ?? NoStage, params : List((Str, Number)) ?? [], colors : List((Str, Color)) ?? [] }

	## The stage whose source failed. `Warp` transforms the previous frame,
	## and `Composite` maps the current frame to the screen.
	ShaderStage : [Warp, Composite]

	## A compile error at the line and column of the stage's own source,
	## counting from 1; 0 for an error outside it (a missing function, too
	## long a source, a bad param name, the GPU stopping a frame).
	ShaderError : { stage : ShaderStage, line : U32, column : U32, message : Str }

	## What a surface's shaders are doing, reported by `on_shader` whenever
	## it changes: none asked for (`NoShader`); both stages compiled and
	## drawing (`Running`); drawing with Core Graphics, so the marks and the
	## trail alone (`Fallback`); or a stage that does not compile (`Failed`),
	## while the surface keeps drawing that stage's last good source, or none.
	ShaderStatus : [NoShader, Running, Fallback, Failed(List(ShaderError))]

	## What the pointer does on a surface with its main button. Places are in the units
	## of the surface's `space`, and a drag can take them outside the surface.
	##
	## After each `Press` comes exactly one `Release`, while the surface is in the page.
	## A press becomes a drag when the pointer is 3 points away from where it began, so a
	## `Click` has no `Drag` before it. `from` is where the press began, `by` is the way
	## since the last `Drag`, and `at` is the pointer now. `Interruption` means that the
	## press could not end by itself, as when the surface was hidden.
	SurfacePointer : [
		Press({ at : Point }),
		Drag({ from : Point, by : Point, at : Point }),
		Release({ at : Point, after : [Click, Drag, Interruption] }),
	]

	## `by` is the way that the picture should go: a positive `y` is down. `Points` come
	## from a trackpad and are in the units of the surface's `space`. `Lines` come from a wheel
	## with notches. `at` is the place under the pointer.
	SurfaceScroll : { by : Point, at : Point, unit : [Points, Lines] }

	## Two fingers make the picture `factor` times as large, about the place under the
	## pointer.
	SurfaceZoom : { factor : F64, at : Point }

	## Where the pointer is while no button is down.
	SurfaceHover : [Outside, Over(Point)]

	## One read-only part of a drawing, in the same coordinate space as its
	## marks. Keep `key` stable so VoiceOver can stay on it as its value changes.
	Region : {
		key : Str,
		label : Str,
		value : [NoValue, Value(Str)],
		area : Area,
	}

	## Encode one line per region for the host. Empty text is a value in
	## its own right and differs from `NoValue`.
	regions_text : List(Region) -> Str
	regions_text = |regions| Str.join_with(regions.map(region_line), "\n")

	## is inset 16 points from the background's edges.
	## `sized_by` names the child that gives the overlay its size. `Foreground` makes a
	## background as large as the text on it.
	OverlayProps := {
		sized_by : [Background, Foreground] ?? Background,
		horizontal : HorizontalAlign ?? Fill,
		vertical : [Top, Center, Bottom, Fill] ?? Bottom,
		padding : Insets ?? All(16),
		width : Length ?? Fill,
		height : Length ?? Auto,
		squeeze : Squeeze ?? Standard,
	}

	# --- Wire helpers & default attribute words ---

	## An element's frame props.
	Frame : { width : Length, height : Length, squeeze : Squeeze }

	## Whether an attribute is omitted or sent with its wire value.
	AttrValue : [Absent, Present(Str)]

	## Encode an optional packaged font selection as an `AttrValue`.
	font_presence = |font| match font {
		SystemFont => Absent
		PackagedFont(props) => match encode_packaged_font(props) {
			Ok(word) => Present(word)
			Err(EmptyAsset) => crash "text: give the packaged font a path inside assets/."
			Err(EmptyFamily) => crash "text: give the packaged font a family name."
			Err(InvalidFontFieldCharacter) => crash "text: a packaged font path or family cannot contain CR, LF or NUL."
			Err(PathTraversal) => crash "text: a packaged font path cannot contain a .. segment."
		}
	}

	## An announcement setting as its wire word.
	announcement_word : Announcement -> Str
	announcement_word = |level| match level {
		Quiet => "quiet"
		Polite => "polite"
		Assertive => "assertive"
	}

	## A politeness level as its wire word.
	politeness_word : Politeness -> Str
	politeness_word = |level| match level {
		Polite => "polite"
		Assertive => "assertive"
	}

	## Encode `VStackProps` into ordered optional wire attribute values.
	vstack_values : VStackProps -> List([Absent, Present(Str)])
	vstack_values = |p| [
		Present(p.spacing.to_str()),
		Present(insets_word(p.padding)),
		Present(horizontal_align_word(p.align)),
		Present(distribution_word(p.distribution)),
		Present(length_word(p.width)),
		Present(length_word(p.height)),
		Present(squeeze_word(p.squeeze)),
	]

	## Encode `HStackProps` into ordered optional wire attribute values.
	hstack_values : HStackProps -> List([Absent, Present(Str)])
	hstack_values = |p| [
		Present(p.spacing.to_str()),
		Present(insets_word(p.padding)),
		Present(vertical_align_word(p.align)),
		Present(distribution_word(p.distribution)),
		Present(length_word(p.width)),
		Present(length_word(p.height)),
		Present(squeeze_word(p.squeeze)),
	]

	## Encode `BoxProps` into ordered optional wire attribute values.
	box_values : BoxProps -> List([Absent, Present(Str)])
	box_values = |p| [
		Present(fill_word(p.fill)),
		Present(border_word(p.border)),
		match p.shadow {
			NoShadow => Absent
			shadow => Present(shadow_word(shadow))
		},
		if (p.opacity == 1) Absent else Present(num(p.opacity)),
		Present(p.radius.to_str()),
		Present(insets_word(p.padding)),
		Present(length_word(p.width)),
		Present(length_word(p.height)),
		Present(squeeze_word(p.squeeze)),
	]

	## Encode `ImageProps` into ordered optional wire attribute values.
	image_values : ImageProps -> List([Absent, Present(Str)])
	image_values = |p| [
		Present(image_description_word(p.description)),
		Present(symbol_color_word(p.color, p.rendering)),
		Present(text_style_word(p.style)),
		Present(symbol_scale_word(p.scale, p.weight)),
		Present(length_word(p.width)),
		Present(length_word(p.height)),
		Present(squeeze_word(p.squeeze)),
	]

	## Encode `AssetImageProps` into ordered optional wire attribute values.
	asset_image_values : AssetImageProps -> List([Absent, Present(Str)])
	asset_image_values = |p| [
		Present(image_description_word(p.description)),
		Present(image_scaling_word(p.scaling)),
		Present(length_word(p.width)),
		Present(length_word(p.height)),
		Present(squeeze_word(p.squeeze)),
	]

	## Encode `TextProps` into ordered optional wire attribute values.
	text_values : TextProps -> List([Absent, Present(Str)])
	text_values = |p| [
		Present(text_style_word(p.style)),
		Present(font_size_word(p.size)),
		Present(weight_word(p.weight)),
		Present(design_word(p.design, p.digits)),
		Present(color_word(p.color)),
		Present(overflow_word(p.overflow)),
		Present(text_align_word(p.align)),
		font_presence(p.font),
		Present(length_word(p.width)),
		Present(length_word(p.height)),
		Present(squeeze_word(p.squeeze)),
	]

	## What the host takes for an attribute that a view doesn't have. Each is the
	## default of docs/ui.adoc, and the screen "Defaults" of tests/apps/builders
	## holds the host to it.
	usual = {
		pane_opening: "shown",
		pane_background: "standard",
		length: "auto",
		squeeze: "standard",
		spacing: "8",
		padding: "0 0 0 0",
		align_down: "leading",
		align_across: "center",
		line_align: "top",
		distribution: "gravity",
		grid_columns: "auto-fill:220",
		form_columns: "trailing leading",
		baseline: "first-baseline",
		box_fill: "control-background",
		border: "none",
		shadow: "none",
		opacity: "1",
		box_radius: "8",
		box_padding: "12 12 12 12",
		drop_radius: "10",
		drop_padding: "16 16 16 16",
		drop_outline: "always",
		overlay_across: "fill",
		overlay_size: "background",
		overlay_down: "bottom",
		overlay_padding: "16 16 16 16",
		split_axis: "side-by-side",
		divider: "thin",
		opening_primary: "260",
		min_primary: "140",
		min_secondary: "180",
		collapse: "expanded",
		scroll_axis: "vertical",
		scroll_width: "320",
		scroll_height: "240",
		list_height: "320",
		area_border: "bezel",
		selection_shape: "automatic",
		grid: "none none",
		min_row_height: "16",
		list_background: "control-background",
		text_background: "text-background",
		filter: "",
		sort: "none",
		row_kind: "item",
		text_style: "body",
		font_size: "standard",
		weight: "standard",
		design: "inherited",
		color: "label",
		overflow: "truncate-tail",
		text_align: "natural",
		editing: "editable",
		announcement: "polite",
		description: "",
		symbol_scale: "medium",
		scaling: "fit",
		enabled: "true",
		size: "regular",
		role: "normal",
		button_bezel: "push",
		tint: "standard",
		substitutions: "system",
		icon: "none",
		title_display: "visible",
		placeholder: "",
		value_of: "",
		spoken: "",
		ticks: "none",
		field_bezel: "square",
		token_style: "standard",
		field_border: "bezel",
		field_background: "clear",
		placement: "leading",
		step: "1",
		stepper_ends: "stops",
		level_style: "continuous",
		limit: "none",
		well_style: "standard",
		picker_style: "field-and-stepper",
		precision: "minutes",
		direction: "vertical",
		toolbar_style: "automatic",
		toolbar_display: "standard",
		alert_style: "informational",
		detail: "",
		popover_edge: "below",
		regions: "",
		space: "points",
		background: "clear",
		pacing: "on-demand",
		trail: "none",
		reset: "0",
		shader: "",
	}

	## Encode `PaneBackground` as its host wire word.
	pane_background_word : PaneBackground -> Str
	pane_background_word = |background| match background {
		Standard => "standard"
		Solid(color) => "solid:${color_word(color)}"
	}

	## Encode `TokenStyle` as its host wire word.
	token_style_word : TokenStyle -> Str
	token_style_word = |style| match style {
		Standard => "standard"
		Squared => "squared"
		PlainSquared => "plain-squared"
	}

	## Encode `DateLimit` as its host wire word.
	date_limit_word : DateLimit -> Str
	date_limit_word = |limit| match limit {
		NoLimit => "none"
		Limit(date) => date.to_text()
	}

	## Encode a picture-drop acceptance policy as its host wire word.
	pictures_word : [Skip, Take] -> Str
	pictures_word = |pictures| match pictures {
		Skip => "skip"
		Take => "take"
	}

	## Encode `DropOutline` as its host wire word.
	drop_outline_word : DropOutline -> Str
	drop_outline_word = |outline| match outline {
		Always => "always"
		WhileDragging => "while-dragging"
	}

	## Encode a folder-drop acceptance policy as its host wire word.
	folders_word : [Refuse, Take] -> Str
	folders_word = |folders| match folders {
		Refuse => "refuse"
		Take => "take"
	}

	## Encode a `Bool` as `"true"` or `"false"`.
	bool_word : Bool -> Str
	bool_word = |on| if (on) "true" else "false"

	## Encode `Length` as its host wire dimension word.
	length_word : Length -> Str
	length_word = |length|
		match length {
			Auto => "auto"
			Fill => "fill"
			FillAtLeast(points) => "fill-at-least:${points.to_str()}"
			FillAtMost(points) => "fill-at-most:${points.to_str()}"
			Fixed(points) => "fixed:${points.to_str()}"
			AtLeast(points) => "at-least:${points.to_str()}"
			AtMost(points) => "at-most:${points.to_str()}"
			Between({ min, max }) => "between:${min.to_str()}:${max.to_str()}"
		}

	## Encode `Squeeze` as its host wire word.
	squeeze_word : Squeeze -> Str
	squeeze_word = |squeeze|
		match squeeze {
			Standard => "standard"
			Yield => "yield"
			Resist => "resist"
		}

	## Top, leading, bottom and trailing, in points.
	insets_word : Insets -> Str
	insets_word = |insets| {
		word = |top, leading, bottom, trailing| Str.join_with([top.to_str(), leading.to_str(), bottom.to_str(), trailing.to_str()], " ")
		match insets {
			Zero => "0 0 0 0"
			All(points) => word(points, points, points, points)
			Axes({ horizontal, vertical }) => word(vertical, horizontal, vertical, horizontal)
			Each({ top, leading, bottom, trailing }) => word(top, leading, bottom, trailing)
		}
	}

	## Encode `HorizontalAlign` as its host wire word.
	horizontal_align_word : HorizontalAlign -> Str
	horizontal_align_word = |align|
		match align {
			Leading => "leading"
			Center => "center"
			Trailing => "trailing"
			Fill => "fill"
		}

	## Encode `VerticalAlign` as its host wire word.
	vertical_align_word : VerticalAlign -> Str
	vertical_align_word = |align|
		match align {
			Top => "top"
			Center => "center"
			Bottom => "bottom"
			FirstBaseline => "first-baseline"
			Fill => "fill"
		}

	## Encode `Distribution` as its host wire word.
	distribution_word : Distribution -> Str
	distribution_word = |distribution|
		match distribution {
			Gravity => "gravity"
			Fill => "fill"
			FillEqually => "fill-equally"
			FillProportionally => "fill-proportionally"
			EqualSpacing => "equal-spacing"
			EqualCentering => "equal-centering"
		}

	## Encode `TextStyle` as its host wire word.
	text_style_word : TextStyle -> Str
	text_style_word = |style|
		match style {
			LargeTitle => "large-title"
			Title1 => "title1"
			Title2 => "title2"
			Title3 => "title3"
			Headline => "headline"
			Subheadline => "subheadline"
			Body => "body"
			Callout => "callout"
			Footnote => "footnote"
			Caption1 => "caption1"
			Caption2 => "caption2"
		}

	## Encode `FontSize` as its host wire string.
	font_size_word : FontSize -> Str
	font_size_word = |size|
		match size {
			Standard => "standard"
			Fixed(points) => points.to_str()
		}

	## Encode font `Weight` as its host wire word.
	weight_word : Weight -> Str
	weight_word = |weight|
		match weight {
			Standard => "standard"
			Light => "light"
			Regular => "regular"
			Medium => "medium"
			Semibold => "semibold"
			Bold => "bold"
			Heavy => "heavy"
		}

	## The design and its digits are one word, because together they name one font.
	design_word : Design, Digits -> Str
	design_word = |design, digits|
		match (design, digits) {
			(Inherited, Standard) => "inherited"
			(Inherited, Monospaced) => "monospaced-digits"
			(Proportional, Standard) => "proportional"
			(Proportional, Monospaced) => "proportional-monospaced-digits"
			(Rounded, Standard) => "rounded"
			(Rounded, Monospaced) => "rounded-monospaced-digits"
			(Serif, Standard) => "serif"
			(Serif, Monospaced) => "serif-monospaced-digits"
			(Monospaced, _) => "monospaced"
		}

	## Encode `TextOverflow` as its host wire word.
	overflow_word : TextOverflow -> Str
	overflow_word = |overflow|
		match overflow {
			Clip => "clip"
			TruncateHead => "truncate-head"
			TruncateMiddle => "truncate-middle"
			TruncateTail => "truncate-tail"
			Wrap => "wrap"
			WrapUpTo(lines) => "wrap:${lines.to_str()}"
		}

	## Encode `TextAlign` as its host wire word.
	text_align_word : TextAlign -> Str
	text_align_word = |align|
		match align {
			Natural => "natural"
			Leading => "leading"
			Center => "center"
			Trailing => "trailing"
			Justified => "justified"
		}

	## Encode `Tint` as its host wire word.
	tint_word : Tint -> Str
	tint_word = |tint| match tint {
		Standard => "standard"
		Tinted(color) => color_word(color)
	}

	## The design is the view's own. One that comes from a `font` is a look and says nothing of the text.
	substitutions_word : Substitutions, Design -> Str
	substitutions_word = |substitutions, design| match (substitutions, design) {
		(Off, _) | (Automatic, Monospaced) => "off"
		(System, _) | (Automatic, _) => "system"
	}

	## Encode `Color` as its host hex string.
	color_word : Color -> Str
	color_word = UiWords.encode_color

	## Encode `ControlSize` as its host wire word.
	control_size_word : ControlSize -> Str
	control_size_word = |size|
		match size {
			Mini => "mini"
			Small => "small"
			Regular => "regular"
			Large => "large"
		}

	## Encode `Bezel` as its host wire word.
	bezel_word : Bezel -> Str
	bezel_word = |bezel|
		match bezel {
			Push => "push"
			FlexiblePush => "flexible-push"
			Toolbar => "toolbar"
			AccessoryBar => "accessory-bar"
			Badge => "badge"
			Circular => "circular"
			SmallSquare => "small-square"
			Borderless => "borderless"
			Help => "help"
			Face({ fill, border, radius, color, pressed }) => {
				held = match pressed {
					Shaded => ""
					Look(look) => ";${face_word(look)}"
				}
				"face;${radius.to_str()};${face_word({ fill, border, color })}${held}"
			}
		}

	## Encode button face fill, border, and color into a wire descriptor.
	face_word : { fill : FaceFill, border : Border, color : Color } -> Str
	face_word = |{ fill, border, color }| {
		filled = match fill {
			Solid(plain) => color_word(plain)
			Gradient(colors) => fill_word(Gradient(colors))
		}
		"${filled};${border_word(border)};${color_word(color)}"
	}

	## Encode `ButtonRole` as its host wire word.
	role_word : ButtonRole -> Str
	role_word = |role|
		match role {
			Normal => "normal"
			Default => "default"
			Cancel => "cancel"
			Destructive => "destructive"
		}

	## Encode `Icon` as its host wire word.
	icon_word : Icon -> Str
	icon_word = |icon|
		match icon {
			NoIcon => "none"
			Symbol(name) => "symbol:${name}"
		}

	## Encode `TitleDisplay` as its host wire word.
	title_display_word : TitleDisplay -> Str
	title_display_word = |display|
		match display {
			Visible => "visible"
			Hidden => "hidden"
		}

	## Encode `Border` as its host wire word.
	border_word : Border -> Str
	border_word = |border|
		match border {
			NoBorder => "none"
			Line({ color, width }) => "line:${width.to_str()}:${color_word(color)}"
			Dashed({ color, width }) => "dashed:${width.to_str()}:${color_word(color)}"
			Sides({ colors: All(color), widths }) => "sides:${insets_word(Each(widths))}:${color_word(color)}"
			Sides({ colors: Each({ top, leading, bottom, trailing }), widths }) => "sides:${insets_word(Each(widths))}:${Str.join_with([top, leading, bottom, trailing].map(color_word), ",")}"
		}

	## Encode `BoxFill` as its host wire descriptor.
	fill_word : BoxFill -> Str
	fill_word = |fill|
		match fill {
			Solid(color) => color_word(color)
			Material(material) => "material:${encode_window_background(Material(material))}"
			MaterialBehindWindow(material) => "material-behind-window:${encode_window_background(Material(material))}"
			Gradient({ colors, direction }) => "gradient:${gradient_direction_word(direction)}:${Str.join_with(colors.map(color_word), ",")}"
			Label => color_word(Label)
			SecondaryLabel => color_word(SecondaryLabel)
			TertiaryLabel => color_word(TertiaryLabel)
			QuaternaryLabel => color_word(QuaternaryLabel)
			Accent => color_word(Accent)
			Link => color_word(Link)
			PlaceholderText => color_word(PlaceholderText)
			Separator => color_word(Separator)
			WindowBackground => color_word(WindowBackground)
			ControlBackground => color_word(ControlBackground)
			UnderPageBackground => color_word(UnderPageBackground)
			TextBackground => color_word(TextBackground)
			SelectedContentBackground => color_word(SelectedContentBackground)
			Red => color_word(Red)
			Orange => color_word(Orange)
			Yellow => color_word(Yellow)
			Green => color_word(Green)
			Mint => color_word(Mint)
			Teal => color_word(Teal)
			Cyan => color_word(Cyan)
			Blue => color_word(Blue)
			Indigo => color_word(Indigo)
			Purple => color_word(Purple)
			Pink => color_word(Pink)
			Brown => color_word(Brown)
			Gray => color_word(Gray)
			Clear => color_word(Clear)
			Adaptive(pair) => color_word(Adaptive(pair))
		}

	## Encode `GradientDirection` as its host wire word.
	gradient_direction_word : GradientDirection -> Str
	gradient_direction_word = |direction|
		match direction {
			ToBottom => "to-bottom"
			ToTrailing => "to-trailing"
			ToBottomTrailing => "to-bottom-trailing"
			ToTopTrailing => "to-top-trailing"
		}

	## The blur, the offset across and down, the opacity and the colour.
	shadow_word : Shadow -> Str
	shadow_word = |shadow|
		match shadow {
			NoShadow => "none"
			DropShadow({ blur, across, down, opacity, color }) => "drop:${blur.to_str()} ${across.to_str()} ${down.to_str()} ${num(opacity)}:${color_word(color)}"
		}

	## The scale of a symbol, and after a colon a weight in place of the style's.
	symbol_scale_word : SymbolScale, Weight -> Str
	symbol_scale_word = |scale, weight| {
		word = match scale {
			Small => "small"
			Medium => "medium"
			Large => "large"
		}
		if (weight == Standard) word else "${word}:${weight_word(weight)}"
	}

	## All the colours of a symbol in one word. The colours of its layers follow
	## `palette:` in their order, with a space between them.
	symbol_color_word : Color, SymbolRendering -> Str
	symbol_color_word = |color, rendering|
		match rendering {
			Monochrome => color_word(color)
			Hierarchical => "hierarchical:${color_word(color)}"
			TwoColors(behind) => "palette:${color_word(color)} ${color_word(behind)}"
			ThreeColors(second, third) => "palette:${color_word(color)} ${color_word(second)} ${color_word(third)}"
			Multicolor => "multicolor"
		}

	## Encode image `Description` as its accessible label string.
	image_description_word : Description -> Str
	image_description_word = |description|
		match description {
			Decorative => ""
			Described(text) => text
		}

	## Decode a host image decode error code into `PictureFailure`.
	picture_failure : Str -> PictureFailure
	picture_failure = |word| match word {
		"not-a-picture" => NotAPicture
		"too-large" => TooLarge
		"unreadable" => Unreadable
		_ => crash "file_image: the host sent an unknown failure ${Str.inspect(word)}"
	}

	## Encode `ImageScaling` as its host wire word.
	image_scaling_word : ImageScaling -> Str
	image_scaling_word = |scaling|
		match scaling {
			Fit => "fit"
			Fill => "fill"
			Stretch => "stretch"
			Original => "original"
		}

	## Encode interactive `Space` transform state into a wire string.
	space_word : Space -> Str
	space_word = |space|
		match space {
			Points => "points"
			Fit({ x, y, width, height }) => "fit ${num(x)} ${num(y)} ${num(width)} ${num(height)}"
		}

	## Encode animation `Pacing` as its host wire word.
	pacing_word : Pacing -> Str
	pacing_word = |pacing|
		match pacing {
			OnDemand => "on-demand"
			Display => "display"
			Ambient => "ambient"
		}

	## Encode pointer `Trail` mode as its host wire word.
	trail_word : Trail -> Str
	trail_word = |trail|
		match trail {
			NoTrail => "none"
			Trail({ half_life_ms, zoom, turn, shift }) => "trail ${num(half_life_ms)} ${num(zoom)} ${num(turn)} ${num(shift.x)} ${num(shift.y)}"
		}

	## A stage's source, or empty for none.
	shader_source : Shader, ShaderStage -> Str
	shader_source = |shader, stage|
		match shader {
			NoShader => ""
			Shaders({ warp, composite, .. }) =>
				match (if (stage == Warp) warp else composite) {
					Stage(source) => source
					NoStage => ""
				}
		}

	## The params, one `NAME NUMBER` a line, NUMBER as a scene's.
	shader_params_text : Shader -> Str
	shader_params_text = |shader|
		match shader {
			NoShader => ""
			Shaders({ params, .. }) => Str.join_with(params.map(|(name, number)| "${name} ${number_word(number)}"), "\n")
		}

	## Encode `Shader` colors and inputs into the host parameter wire format.
	shader_colors_text : Shader -> Str
	shader_colors_text = |shader|
		match shader {
			NoShader => ""
			Shaders({ colors, .. }) => Str.join_with(colors.map(|(name, color)| "${name} ${color_word(color)}"), "\n")
		}

	## The `shader` event's payload: `none`, `running`, `fallback`, or `failed`
	## and then one `STAGE LINE COLUMN MESSAGE` a line.
	shader_status : Str -> ShaderStatus
	shader_status = |word|
		match word.split_on("\n") {
			["running"] => Running
			["fallback"] => Fallback
			["failed", .. as lines] => Failed(lines.map(shader_error))
			_ => NoShader
		}

	## The host writes these words, so any others are a bug in it.
	surface_pointer : Str -> SurfacePointer
	surface_pointer = |words|
		match words.split_on(" ") {
			["press", x, y] => Press({ at: point_of(x, y) })
			["drag", from_x, from_y, by_x, by_y, x, y] => Drag({ from: point_of(from_x, from_y), by: point_of(by_x, by_y), at: point_of(x, y) })
			["release", "click", x, y] => Release({ at: point_of(x, y), after: Click })
			["release", "drag", x, y] => Release({ at: point_of(x, y), after: Drag })
			["release", "interruption", x, y] => Release({ at: point_of(x, y), after: Interruption })
			_ => crash "the host sent \"${words}\" for the pointer on a surface"
		}

	## Decode a host surface scroll payload into `SurfaceScroll`.
	surface_scroll : Str -> SurfaceScroll
	surface_scroll = |words|
		match words.split_on(" ") {
			["points", by_x, by_y, x, y] => { by: point_of(by_x, by_y), at: point_of(x, y), unit: Points }
			["lines", by_x, by_y, x, y] => { by: point_of(by_x, by_y), at: point_of(x, y), unit: Lines }
			_ => crash "the host sent \"${words}\" for a scroll on a surface"
		}

	## Decode a host surface zoom payload into `SurfaceZoom`.
	surface_zoom : Str -> SurfaceZoom
	surface_zoom = |words|
		match words.split_on(" ") {
			[factor, x, y] => { factor: host_number(factor), at: point_of(x, y) }
			_ => crash "the host sent \"${words}\" for a pinch on a surface"
		}

	## Decode a host surface hover payload into `SurfaceHover`.
	surface_hover : Str -> SurfaceHover
	surface_hover = |words|
		match words.split_on(" ") {
			["outside"] => Outside
			["over", x, y] => Over(point_of(x, y))
			_ => crash "the host sent \"${words}\" for the pointer on a surface"
		}

	## Parse two wire number strings into a 2D `Point`.
	point_of : Str, Str -> Point
	point_of = |x, y| { x: host_number(x), y: host_number(y) }

	## Parse a wire floating-point number string into `F64`.
	host_number : Str -> F64
	host_number = |word|
		match F64.from_str(word) {
			Ok(n) => n
			Err(_) => crash "the host sent \"${word}\" for a number"
		}

	## Decode a host shader error payload into `ShaderError`.
	shader_error : Str -> ShaderError
	shader_error = |line|
		match line.split_on(" ") {
			[stage, row, column, .. as words] =>
				{
					stage: if (stage == "composite") Composite else Warp,
					line: U32.from_str(row) ?? 0,
					column: U32.from_str(column) ?? 0,
					message: Str.join_with(words, " "),
				}
			_ => { stage: Warp, line: 0, column: 0, message: line }
		}

	## A scene, one mark per line (docs/architecture-media.adoc, "Drawing surfaces").
	region_line : Region -> Str
	region_line = |{ key, label, value, area }| {
		field = match value {
			NoValue => ""
			Value(text) => "=${region_field(text)}"
		}
		"${region_field(key)}\t${region_field(label)}\t${field}\t${area_words(area)}"
	}

	## Normalize a region field string for wire serialization.
	region_field : Str -> Str
	region_field = |text| if (!text.to_utf8().any(|byte| byte < 32 or byte == 92)) text else text.replace_each("\\", "\\\\").replace_each("\t", "\\t").replace_each("\n", "\\n").replace_each("\r", "\\r")

	## Serialize a list of drawing `Mark` values into a wire scene string.
	scene_text : List(Mark) -> Str
	scene_text = |marks| Str.join_with(marks.map(mark_line), "\n")

	## Serialize one drawing `Mark` into a single wire scene line.
	mark_line : Mark -> Str
	mark_line = |mark|
		match mark {
			Fill(shape, color) => "fill ${color_word(color)} ${shape_words(shape)}"
			Stroke(shape, { color, width }) => "stroke ${color_word(color)} ${number_word(width)} ${shape_words(shape)}"
			Text(text) => text_line(text)
			Save => "save"
			Restore => "restore"
			Translate(x, y) => "translate ${number_word(x)} ${number_word(y)}"
			Rotate(angle) => "rotate ${number_word(angle)}"
			Scale(x, y) => "scale ${number_word(x)} ${number_word(y)}"
			Matrix({ a, b, c, d, tx, ty }) => "matrix ${nums([a, b, c, d, tx, ty])}"
			Opacity(amount) => "opacity ${number_word(amount)}"
		}

	## Encode `SceneDesign` and coordinate precision into a wire header.
	scene_design_word : SceneDesign, Digits -> Str
	scene_design_word = |design, digits|
		match (design, digits) {
			(Proportional, Standard) => "proportional"
			(Proportional, Monospaced) => "monospaced-digits"
			(Rounded, _) => design_word(Rounded, digits)
			(Serif, _) => design_word(Serif, digits)
			(Monospaced, _) => "monospaced"
		}

	## The text is the rest of the line, so it may have spaces but no line end.
	text_line : SceneText -> Str
	text_line = |{ text, at, color, size, weight, design, digits, anchor, max_width }| {
		room = match max_width {
			Unbounded => "any"
			# A width that an app works out can come out below 0 in a small window.
			AtMost(width) if width > 0 => num(width.min(1_000_000))
			AtMost(_) => "0"
		}
		"text ${point_words(at)} ${num(size)} ${room} ${weight_word(weight)} ${scene_design_word(design, digits)} ${anchor_word(anchor)} ${color_word(color)} ${one_line(text)}"
	}

	## A byte below 32 is never a part of another character.
	one_line : Str -> Str
	one_line = |text| {
		bytes = text.to_utf8()
		if (bytes.any(|byte| byte < 32)) Str.from_utf8(bytes.map(|byte| if (byte < 32) 32 else byte)) ?? "" else text
	}

	## Encode `TextAnchor` as its host wire word.
	anchor_word : TextAnchor -> Str
	anchor_word = |anchor|
		match anchor {
			Center => "center"
			Top => "top"
			Bottom => "bottom"
			Left => "left"
			Right => "right"
			TopLeft => "top-left"
			TopRight => "top-right"
			BottomLeft => "bottom-left"
			BottomRight => "bottom-right"
		}

	## Serialize a geometric `Shape` into wire scene tokens.
	shape_words : Shape -> Str
	shape_words = |shape|
		match shape {
			Rect(area) => "rect ${area_words(area)}"
			Oval(area) => "oval ${area_words(area)}"
			Polyline(points) => "line ${points.len().to_str()} ${points_words(points)}".trim()
			Polygon(points) => "polygon ${points.len().to_str()} ${points_words(points)}".trim()
			Path(segments) => "path ${segments.len().to_str()} ${Str.join_with(segments.map(segment_words), " ")}".trim()
			Wave({ source, area, low, high }) => "wave ${source} ${area_words(area)} ${num(low)} ${num(high)}"
			Ring({ source, x, y, radius, depth, low, high }) => "ring ${source} ${nums([x, y, radius, depth, low, high])}"
			Bars({ source, area, low, high, gap }) => "bars ${source} ${area_words(area)} ${nums([low, high, gap])}"
			Lissajous({ across, down, area, low, high }) => "lissajous ${across} ${down} ${area_words(area)} ${num(low)} ${num(high)}"
		}

	## Serialize a path `Segment` into wire scene tokens.
	segment_words : Segment -> Str
	segment_words = |segment|
		match segment {
			MoveTo(p) => "M ${point_words(p)}"
			LineTo(p) => "L ${point_words(p)}"
			QuadTo(c, p) => "Q ${point_words(c)} ${point_words(p)}"
			CurveTo(c1, c2, p) => "C ${point_words(c1)} ${point_words(c2)} ${point_words(p)}"
			Close => "Z"
		}

	## Serialize an `Area` rectangle into wire scene tokens.
	area_words : Area -> Str
	area_words = |{ x, y, width, height }| "${num(x)} ${num(y)} ${num(width)} ${num(height)}"

	## Serialize one `Point` into wire coordinate tokens.
	point_words : Point -> Str
	point_words = |{ x, y }| "${num(x)} ${num(y)}"

	## Serialize a list of `Point` values into wire coordinate tokens.
	points_words : List(Point) -> Str
	points_words = |points| Str.join_with(points.map(point_words), " ")

	## A constant, `@source:scale:offset`, or `@source[index]:scale:offset`.
	number_word : Number -> Str
	number_word = |number|
		match number {
			Value(v) => num(v)
			Source({ source, scale, offset }) => "@${source}:${num(scale)}:${num(offset)}"
			Element({ source, index, scale, offset }) => "@${source}[${index.to_str()}]:${num(scale)}:${num(offset)}"
		}

	## Format a list of `F64` coordinates as space-separated wire tokens.
	nums : List(F64) -> Str
	nums = |values| Str.join_with(values.map(num), " ")

	## Format one `F64` value for wire scene serialization.
	num : F64 -> Str
	num = |value| value.to_str()

	## Encode `PopoverPresentation` as its host wire word.
	popover_presentation_word : PopoverPresentation -> Str
	popover_presentation_word = |state| match state {
		Presented => "presented"
		Dismissed => "dismissed"
	}

	## Encode `PopoverEdge` as its host wire word.
	popover_edge_word : PopoverEdge -> Str
	popover_edge_word = |edge| match edge {
		Above => "above"
		Below => "below"
		Leading => "leading"
		Trailing => "trailing"
	}

	## Encode `EditCommand` as its host wire word.
	edit_command_word : EditCommand -> Str
	edit_command_word = |command| match command {
		Undo => "undo"
		Redo => "redo"
		Copy => "copy"
		Cut => "cut"
		Delete => "delete"
	}

	# --- Windows Fluent 2 Tokens & Native SceneHost Primitives ---

	## Derived Fluent 2 color, typography, and motion token palette.
	FluentTokens : Fluent.Tokens

	## Derive the full Fluent 2 palette from live Windows system facts.
	fluent_tokens : SystemFacts -> FluentTokens
	fluent_tokens = Fluent.derive

	## Built-in default light Fluent 2 palette.
	fluent_light : FluentTokens
	fluent_light = Fluent.default_light

	## Built-in default dark Fluent 2 palette.
	fluent_dark : FluentTokens
	fluent_dark = Fluent.default_dark

	## UI density scale for Fluent 2 layout rhythm.
	Density : Fluent.Density

	## Three-channel sRGB color used in window appearance overrides.
	Rgb := { red : U8, green : U8, blue : U8 }.{
		is_eq : _
	}

	## Three-color window appearance override (`window`, `surface`, `text`).
	WinTokens := { window : Rgb, surface : Rgb, text : Rgb }.{
		is_eq : _
	}

	## Show, hide, or minimize an open window.
	WinWindowVisibility : [Visible, Hidden, Minimized]

	## Window presentation mode reported in `WinWindowPlacement`.
	WinWindowMode : [Normal, Maximized, Minimized, Fullscreen]

	## Current client-area placement reported on `"window-placement"`.
	WinWindowPlacement : {
		x : I32,
		y : I32,
		width : U32,
		height : U32,
		mode : WinWindowMode,
		dpi : U32,
	}

	## Decode a host `"window-placement"` payload (`"<x>,<y>,<width>,<height>,<mode>,<dpi>"`).
	decode_window_placement : Str -> Try(WinWindowPlacement, [InvalidPlacementPayload])
	decode_window_placement = |raw| match raw.split_on(",") {
		[x_s, y_s, w_s, h_s, mode_s, dpi_s] => {
			x = I32.from_str(x_s) ? |_| InvalidPlacementPayload
			y = I32.from_str(y_s) ? |_| InvalidPlacementPayload
			width = U32.from_str(w_s) ? |_| InvalidPlacementPayload
			height = U32.from_str(h_s) ? |_| InvalidPlacementPayload
			dpi = U32.from_str(dpi_s) ? |_| InvalidPlacementPayload
			mode = match mode_s {
				"normal" => Normal
				"maximized" => Maximized
				"minimized" => Minimized
				"fullscreen" => Fullscreen
				_ => return Err(InvalidPlacementPayload)
			}
			if width == 0 or width > 16384 or height == 0 or height > 16384 or dpi == 0 {
				return Err(InvalidPlacementPayload)
			}
			Ok({ x, y, width, height, mode, dpi })
		}
		_ => Err(InvalidPlacementPayload)
	}

	## One axis of a Windows window bound: open (`Unconstrained`) or DIPs (`Dip(U32)`).
	WinBoundDim : [Unconstrained, Dip(U32)]

	## Per-axis bounds for `WinWindowBounds.Constrained`.
	WinWindowBoundAxes := {
		width : WinBoundDim ?? Unconstrained,
		height : WinBoundDim ?? Unconstrained,
	}.{
		is_eq : _
	}

	## Minimum or maximum client-area bounds in DIP.
	WinWindowBounds : [Unbounded, Constrained(WinWindowBoundAxes)]

	## Initial window placement, size, and state for `ui-window`.
	WinWindowStartup := {
		position : [SystemPosition, Centered, At({ x : I32, y : I32 })] ?? SystemPosition,
		state : [Normal, Minimized, Maximized, Fullscreen] ?? Normal,
		size : [SystemSize, Size({ width : U32, height : U32 })] ?? SystemSize,
	}.{
		is_eq : _
	}

	## Window title source (`AppTitle` or explicit string).
	WinWindowTitle : [AppTitle, Title(Str)]

	## Shader scalar uniform passed to a custom HLSL backdrop or `shader_view`.
	ShaderParameter : { name : Str, value : F32 }

	## HLSL window backdrop configuration.
	ShaderBackdropProps := { shader : Str, parameters : List(ShaderParameter) ?? [] }.{
		is_eq : _
	}

	## Window backdrop material or custom HLSL shader.
	Backdrop : [Solid, Mica, MicaAlt, Acrylic, ShaderBackdrop(ShaderBackdropProps)]

	## Windows DWM / Fluent appearance overrides for `ui-window`.
	AppearanceProps := {
		scheme : [FollowSystem, Light, Dark] ?? FollowSystem,
		accent : [SystemAccent, CustomAccent(Rgb)] ?? SystemAccent,
		palette : [SystemPalette, CustomPalette({ light : WinTokens, dark : WinTokens })] ?? SystemPalette,
		caption : [SystemCaption, AccentCaption, CustomCaption(Rgb)] ?? SystemCaption,
		font : [SystemFont, PackagedFont(PackagedFontProps)] ?? SystemFont,
		border : [SystemBorder, AccentBorder, CustomBorder(Rgb), NoBorder] ?? SystemBorder,
		corners : [SystemCorners, Rounded, SmallRounded, Square] ?? SystemCorners,
		density : Density ?? Standard,
		backdrop : Backdrop ?? Solid,
	}.{
		is_eq : _
	}

	## Encode `AppearanceProps` into the semicolon-delimited wire string expected by `ui-window`.
	appearance_word : AppearanceProps -> Str
	appearance_word = |appearance| {
		scheme = match appearance.scheme {
			FollowSystem => "system"
			Light => "light"
			Dark => "dark"
		}
		accent = match appearance.accent {
			SystemAccent => "system"
			CustomAccent(rgb) => win_rgb_word(rgb)
		}
		palette = match appearance.palette {
			SystemPalette => "system"
			CustomPalette({ light, dark }) => Str.join_with([light.window, light.surface, light.text, dark.window, dark.surface, dark.text].map(win_rgb_word), "/")
		}
		caption = match appearance.caption {
			SystemCaption => "system"
			AccentCaption => "accent"
			CustomCaption(rgb) => win_rgb_word(rgb)
		}
		font = match appearance.font {
			SystemFont => "system"
			PackagedFont(props) => "packaged|${win_face_word(props.face)}|${win_escape_part(props.family)}|${win_escape_part(props.asset)}"
		}
		border = match appearance.border {
			SystemBorder => "system"
			AccentBorder => "accent"
			CustomBorder(rgb) => win_rgb_word(rgb)
			NoBorder => "none"
		}
		corners = match appearance.corners {
			SystemCorners => "system"
			Rounded => "rounded"
			SmallRounded => "small-rounded"
			Square => "square"
		}
		density = win_density_word(appearance.density)
		"${scheme};${accent};${palette};${caption};${font};${border};${corners};${density}"
	}

	## Encode `Backdrop` for `ui-window`'s `"backdrop"` attribute.
	backdrop_word : Backdrop -> Str
	backdrop_word = |backdrop| match backdrop {
		Solid => "solid"
		Mica => "mica"
		MicaAlt => "mica-alt"
		Acrylic => "acrylic"
		ShaderBackdrop(props) =>
			if props.parameters.is_empty() {
				"shader\n${props.shader}"
			} else {
				"shader\n${props.shader}\n${win_shader_parameters(props.parameters)}"
			}
	}

	## Encode `WinWindowVisibility` as its host wire word.
	win_window_visibility_word : WinWindowVisibility -> Str
	win_window_visibility_word = |vis| match vis {
		Visible => "visible"
		Hidden => "hidden"
		Minimized => "minimized"
	}

	## Encode `WinWindowTitle` as its host wire title.
	win_window_title_word : WinWindowTitle -> Str
	win_window_title_word = |title| match title {
		AppTitle => "app"
		Title(text) => "text:${text}"
	}

	## Encode `WinWindowBounds` as its host wire bounds string.
	win_window_bounds_word : WinWindowBounds -> Str
	win_window_bounds_word = |bounds| match bounds {
		Unbounded => "unbounded"
		Constrained({ width, height }) => match (width, height) {
			(Unconstrained, Unconstrained) => "unbounded"
			_ => "${win_bound_dim_word(width)},${win_bound_dim_word(height)}"
		}
	}

	## Encode a window startup position into its wire descriptor.
	win_startup_position_word : [SystemPosition, Centered, At({ x : I32, y : I32 })] -> Str
	win_startup_position_word = |pos| match pos {
		SystemPosition => "system"
		Centered => "centered"
		At({ x, y }) => "${x.to_str()},${y.to_str()}"
	}

	## Encode a window startup state into its host wire word.
	win_startup_state_word : [Normal, Minimized, Maximized, Fullscreen] -> Str
	win_startup_state_word = |st| match st {
		Normal => "normal"
		Minimized => "minimized"
		Maximized => "maximized"
		Fullscreen => "fullscreen"
	}

	## Encode a window startup size into its wire descriptor.
	win_startup_size_word : [SystemSize, Size({ width : U32, height : U32 })] -> Str
	win_startup_size_word = |sz| match sz {
		SystemSize => "system"
		Size({ width, height }) => "${width.to_str()},${height.to_str()}"
	}

	## Encode `Progress` as its host wire value.
	win_progress_word : Progress -> Str
	win_progress_word = UiWords.progress_word

	## Reference an asset declared in the app's assets.json catalog.
	asset : Str -> Str
	asset = |name| "asset-ref:${name}"

	# --- Windows Fluent Layout & Control Types ---

	## Uniform, axis-paired or per-edge padding in device-independent pixels.
	Padding := [Uniform(U32), Axes({ x : U32, y : U32 }), Edges({ top : U32, right : U32, bottom : U32, left : U32 })].{

		## A literal such as `12` applies 12 DIPs to every edge.
		from_numeral : Numeral -> Try(Padding, [InvalidNumeral(Str)])
		from_numeral = |numeral| {
			dip = U32.from_numeral(numeral)?
			Ok(Padding.Uniform(dip))
		}

		is_eq : Padding, Padding -> Bool
		is_eq = |left, right| padding_edges(left) == padding_edges(right)
	}

	## Expand `Padding` into top, right, bottom, and left DIP edges.
	padding_edges : Padding -> { top : U32, right : U32, bottom : U32, left : U32 }
	padding_edges = |padding| match padding {
		Uniform(all) => { top: all, right: all, bottom: all, left: all }
		Axes({ x, y }) => { top: y, right: x, bottom: y, left: x }
		Edges(edges) => edges
	}

	## Encode `Padding` as comma-separated `"top,right,bottom,left"` DIPs.
	padding_word : Padding -> Str
	padding_word = |pad| {
		{ top, right, bottom, left } = padding_edges(pad)
		if top == right and right == bottom and bottom == left {
			top.to_str()
		} else {
			"${top.to_str()},${right.to_str()},${bottom.to_str()},${left.to_str()}"
		}
	}

	## Natural, explicit DIP, or flex-fill size constraint for Fluent layout controls.
	SizeSpec : [Natural, Fixed(U32), Fill]

	## Row-counted, fixed-DIP, or available-height-filling sizing for scrollable controls.
	ControlHeight : [AutoRows, Fixed(U32), Fill]

	## Fixed or fill width constraint. Use a nonnegative integer literal for fixed DIPs.
	Width := [Fixed(U32), Fill].{

		## Construct a fixed DIP `Width` from a nonnegative integer literal.
		from_numeral : Numeral -> Try(Width, [InvalidNumeral(Str)])
		from_numeral = |numeral| {
			dip = U32.from_numeral(numeral)?
			Ok(Width.Fixed(dip))
		}

		is_eq : Width, Width -> Bool
		is_eq = |left, right| match (left, right) {
			(Fixed(a), Fixed(b)) => a == b
			(Fill, Fill) => Bool.True
			_ => Bool.False
		}
	}

	## Cross-axis alignment inside `vstack` / `hstack`.
	StackAlign : [Start, Center, End, Stretch]

	## Main-axis distribution inside `vstack` / `hstack`.
	StackJustify : [Start, Center, End, SpaceBetween]

	## Stack spacing, padding, responsive breakpoint, cross-axis alignment, main-axis justification, and optional `test_id` locator.
	StackProps := {
		spacing : U32 ?? 8,
		padding : Padding ?? 0,
		stack_below : U32 ?? 0,
		align : StackAlign ?? Start,
		justify : StackJustify ?? Start,
		test_id : Str ?? "",
	}.{
		is_eq : _
	}

	## Visual surface fill for a Fluent `panel`.
	PanelSurface : [Inset, Elevated, AccentTint, Transparent, ShaderSurface(ShaderBackdropProps)]

	## Border style for a Fluent `panel`.
	PanelBorder : [NoBorder, Subtle, Outline]

	## Properties for a Fluent `panel` surface container (including optional `test_id` locator).
	PanelProps := {
		surface : PanelSurface ?? Inset,
		border : PanelBorder ?? NoBorder,
		padding : Padding ?? 12,
		width : SizeSpec ?? Natural,
		min_width : U32 ?? 0,
		max_width : U32 ?? 0,
		height : SizeSpec ?? Natural,
		min_height : U32 ?? 0,
		radius : U32 ?? 0,
		test_id : Str ?? "",
	}.{
		is_eq : _
	}

	## Options for a Fluent `scroll_view`.
	WinScrollProps := {
		axis : ScrollAxis ?? Vertical,
		height : SizeSpec ?? Fill,
		width : SizeSpec ?? Fill,
		padding : Padding ?? 0,
		min_height : U32 ?? 0,
		max_height : U32 ?? 0,
	}.{
		is_eq : _
	}

	## Orientation for a Fluent `divider`.
	DividerOrientation : [Horizontal, Vertical]

	## Options for a Fluent `divider`.
	DividerProps := {
		orientation : DividerOrientation ?? Horizontal,
	}.{
		is_eq : _
	}

	## Flow-wrap container options.
	WinWrapProps := {
		spacing_x : U32 ?? 8,
		spacing_y : U32 ?? 8,
		padding : Padding ?? 0,
	}.{
		is_eq : _
	}

	## Equal-column grid options.
	WinGridProps := {
		columns : GridColumns ?? FixedColumns(2),
		column_gap : U32 ?? 12,
		row_gap : U32 ?? 12,
		padding : Padding ?? 0,
	}.{
		is_eq : _
	}

	## Orientation for a `split_pane`.
	SplitOrientation : [Horizontal, Vertical]

	## Sizing mode for a `split_pane` primary pane.
	SplitExtent : [Unmeasured, Measured(F64)]

	## Initial split pane configuration.
	SplitInitial : [Ratio(F64), Primary(U32)]

	## Live controlled split extent value.
	SplitValue : { ratio : F64, offset : F64, extent : SplitExtent }

	## Options for an uncontrolled `split_pane`.
	SplitPaneProps := {
		orientation : SplitOrientation ?? Horizontal,
		initial_primary : U32 ?? 260,
		min_primary : U32 ?? 140,
		min_secondary : U32 ?? 180,
		height : SizeSpec ?? Fill,
	}.{
		is_eq : _
	}

	## Semantic tone for Fluent text and labels.
	TextTone : [PrimaryText, SecondaryText, AccentText, PositiveText, WarningText, CriticalText]

	## Fluent typography ramp style.
	FluentTextStyle : [Body, BodyStrong, Caption, Heading, Subtitle, Title, Display, Monospace]

	## Horizontal text alignment on Windows Fluent text nodes.
	FluentTextAlign : [Start, Center, End]

	## Text wrapping and truncation mode.
	FluentTextOverflow : [Wrap, EllipsizeEnd]

	## Numeral glyph width style.
	NumeralStyle : [Proportional, Tabular]

	## Packaged font face with optical size scaling (`size_scale_pct` clamps `50..=200`).
	WinPackagedFontProps := {
		asset : Str,
		family : Str,
		face : [Regular, Bold, Italic, BoldItalic] ?? Regular,
		size_scale_pct : U16 ?? 100,
	}.{
		is_eq : _
	}

	## Use the system face or a packaged face for one label.
	WinTextFont : [SystemFont, PackagedFont(WinPackagedFontProps)]

	## Options for `text_with` on Windows.
	FluentTextProps := {
		overflow : FluentTextOverflow ?? Wrap,
		style : FluentTextStyle ?? Body,
		tone : TextTone ?? PrimaryText,
		align : FluentTextAlign ?? Start,
		numerals : NumeralStyle ?? Proportional,
		font : WinTextFont ?? SystemFont,
		width : [Natural, Fill] ?? Natural,
	}.{
		is_eq : _
	}

	## Semantic button emphasis in Fluent 2.
	ButtonEmphasis : IconInternal.ButtonEmphasis

	## Named Segoe Fluent Icon glyph or raw codepoint.
	Glyph : IconInternal.Glyph

	## Optional icon rendered beside a control label.
	CommandIcon : IconInternal.CommandIcon

	## Password masking mode for text fields.
	PasswordRevealMode : [Never, ToggleReveal, HoldToReveal]

	## Maximum codepoint / character count on text input controls.
	MaxLength : [Unlimited, MaxChars(U32)]

	## Tick mark placement on `slider` / `range_slider`.
	TickPlacement : [NoTicks, TopLeft, BottomRight, Outside, Inline]

	## Four semantic validation feedback tones plus the neutral cleared state.
	Feedback : [Clear, Info(Str), Warning(Str), Invalid(Str), Success(Str)]

	## Inclusive integer range value for `range_slider`.
	RangeValue := { low : I64, high : I64 }.{
		is_eq : _
	}

	## Inclusive floating-point range value for `range_slider_f64`.
	RangeF64 := { low : F64, high : F64 }.{
		is_eq : _
	}

	## Label visibility mode on selection controls.
	LabelVisibility : [Visible, AccessibleOnly]

	## Selection value for picker and collection controls.
	WinSelection : [NoSelection, Selected(Str)]

	## Calendar date value (`year`, `month` 1-12, `day` 1-31).
	CivilDate := { year : U16, month : U8, day : U8 }.{

		## Validate year/month/day or hour/minute/second fields.
		from_parts : { year : U16, month : U8, day : U8 } -> Try(CivilDate, [YearOutOfRange, InvalidCalendarDate])
		from_parts = |fields| {
			if (fields.year < 1753 or fields.year > 9999) return Err(YearOutOfRange)
			leap = fields.year % 4 == 0 and (fields.year % 100 != 0 or fields.year % 400 == 0)
			limit = match fields.month {
				1 | 3 | 5 | 7 | 8 | 10 | 12 => 31
				4 | 6 | 9 | 11 => 30
				2 => if (leap) 29 else 28
				_ => 0
			}
			if fields.day == 0 or fields.day > limit {
				Err(InvalidCalendarDate)
			} else {
				Ok(CivilDate.{ year: fields.year, month: fields.month, day: fields.day })
			}
		}

		## Extract the underlying date or clock components.
		parts : CivilDate -> { year : U16, month : U8, day : U8 }
		parts = |d| { year: d.year, month: d.month, day: d.day }

		## Format as an ISO 8601 date or clock time string.
		to_iso : CivilDate -> Str
		to_iso = |d| date_word(d)

		is_eq : CivilDate, CivilDate -> Bool
		is_eq = |a, b| a.parts() == b.parts()
	}

	## Selected calendar date or empty.
	DateSelection : [NoDate, Date(CivilDate)]

	## Inclusive calendar date limit.
	WinDateLimit : [NoLimit, Limit(CivilDate)]

	## Day of week in the Gregorian calendar.
	Weekday : [Sunday, Monday, Tuesday, Wednesday, Thursday, Friday, Saturday]

	## Parts for constructing a `CivilTime`.
	CivilTimeParts := { hour : U8, minute : U8, second : U8 ?? 0 }

	## Clock time value (`hour` 0-23, `minute` 0-59, `second` 0-59).
	CivilTime := { hour : U8, minute : U8, second : U8 ?? 0 }.{

		## Validate year/month/day or hour/minute/second fields.
		from_parts : CivilTimeParts -> Try(CivilTime, [InvalidClockTime])
		from_parts = |fields|
			if fields.hour < 24 and fields.minute < 60 and fields.second < 60 {
				Ok(CivilTime.{ hour: fields.hour, minute: fields.minute, second: fields.second })
			} else {
				Err(InvalidClockTime)
			}

		## Extract the underlying date or clock components.
		parts : CivilTime -> { hour : U8, minute : U8, second : U8 }
		parts = |t| { hour: t.hour, minute: t.minute, second: t.second }

		## Format as an ISO 8601 date or clock time string.
		to_iso : CivilTime -> Str
		to_iso = |t|
			if t.second == 0 {
				"${two_digits(t.hour)}:${two_digits(t.minute)}"
			} else {
				"${two_digits(t.hour)}:${two_digits(t.minute)}:${two_digits(t.second)}"
			}

		## Format as an ISO 8601 clock time string at the given precision.
		to_iso_with : CivilTime, WinTimePrecision -> Str
		to_iso_with = |t, precision| match precision {
			Minutes => "${two_digits(t.hour)}:${two_digits(t.minute)}"
			Seconds => "${two_digits(t.hour)}:${two_digits(t.minute)}:${two_digits(t.second)}"
		}

		is_eq : CivilTime, CivilTime -> Bool
		is_eq = |a, b| a.parts() == b.parts()
	}

	## Selected time or empty.
	TimeSelection : [NoTime, Time(CivilTime)]

	## Precision displayed by `time_picker`.
	WinTimePrecision : [Minutes, Seconds]

	## Badge displayed on a `tab`.
	TabBadge : [NoBadge, Badge(Str)]

	## Visual style for `tabs`.
	TabStyle : [Underline, Segmented, Document]

	## Column width rule for Fluent `list_view` and `tree_grid`.
	WinColumnWidth : [Auto, FitContent, Fixed(U32), Fill, Weighted(U32)]

	## Column descriptor for Fluent `list_view` and `tree_grid`.
	WinColumn := {
		key : Str,
		heading : Str,
		width : WinColumnWidth ?? Auto,
		min_width : U32 ?? 20,
		max_width : U32 ?? 0,
		align : FluentTextAlign ?? Start,
		numerals : NumeralStyle ?? Proportional,
		font : [Inherit, Default, Monospace, PackagedFont(WinPackagedFontProps)] ?? Inherit,
	}.{
		is_eq : _
	}

	## Semantic tone for Fluent cells, tree nodes, and info bars.
	SemanticTone : [Primary, Secondary, Accent, Positive, Warning, Critical]

	## Visual presentation for a `list_cell`.
	CellPresentation : [Plain, Pill, Heat1, Heat2, Heat3, Heat4, Heat5, Heat6]

	## Row descriptor for `list_row`.
	ListRowProps := { key : Str, icon : CommandIcon ?? NoIcon }.{
		is_eq : _
	}

	## Cell descriptor for `list_cell`.
	ListCellProps := { tone : SemanticTone ?? Primary, presentation : CellPresentation ?? Plain, tooltip : Str ?? "" }.{
		is_eq : _
	}

	## Payload for a subtle pill badge displayed on a `TreeNode`.
	TreeBadgeProps := { label : Str, tone : SemanticTone ?? Secondary }.{
		is_eq : _
	}

	## Optional subtle pill badge displayed on a `TreeNode`.
	TreeBadge := [NoBadge, Badge(TreeBadgeProps)].{
		is_eq : _
	}

	## Payload for a trailing status indicator displayed on a `TreeNode`.
	TreeStatusProps := { icon : CommandIcon, tone : SemanticTone, tooltip : Str ?? "" }.{
		is_eq : _
	}

	## Optional trailing status indicator displayed on a `TreeNode`.
	TreeStatus := [NoStatus, Status(TreeStatusProps)].{
		is_eq : _
	}

	## Flat tree node descriptor passed to `tree_nodes`.
	TreeNode := {
		key : Str,
		label : Str,
		parent : [Root, ChildOf(Str)],
		icon : CommandIcon ?? NoIcon,
		icon_tone : SemanticTone ?? Secondary,
		tone : SemanticTone ?? Primary,
		metadata : Str ?? "",
		badge : TreeBadge ?? NoBadge,
		status : TreeStatus ?? NoStatus,
		tooltip : Str ?? "",
	}.{
		is_eq : _
	}

	## Recursive literal tree node passed to `tree_literal`.
	TreeLiteral := [Branch(Str, Str, List(TreeLiteral)), Leaf(Str, Str)]

	## Tree node expansion state.
	Expansion : [Expanded, Collapsed]

	## Expansion toggle payload delivered by `tree_view`.
	TreeExpansion : { key : Str, expansion : Expansion }

	## Modal dialog width preset.
	DialogSize : [Compact, Standard, Wide, Max, Custom(U32)]

	## Preferred placement for `flyout`, `tooltip`, and anchored overlays.
	OverlayPlacement : [TopStart, Top, TopEnd, BottomStart, Bottom, BottomEnd, LeftStart, Left, RightStart, Right, Auto, Cursor, Center]

	## Explicit window/client anchor rectangle for `anchored_tooltip` and `anchored_flyout`.
	AnchorRect := { x : F32 ?? 0.0, y : F32 ?? 0.0, w : F32 ?? 0.0, h : F32 ?? 0.0 }.{
		is_eq : _
	}

	## Coordinate space for an `AnchorRect`.
	AnchorSpace : [ParentSpace, WindowSpace]

	## Live-region announcement politeness on Windows UIA.
	AnnouncementPoliteness : [Polite, Assertive]

	## Kind tag attached to `WinAnnouncementEvent`.
	AnnouncementKind : [ActionCompleted, ActionAborted, ItemAdded, ItemRemoved, Other]

	## Announcement mode on `status_text`.
	WinAnnouncement : [Quiet, Polite, Assertive]

	## Announcement payload for `announce`.
	WinAnnouncementEvent := {
		seq : U64 ?? 0,
		text : Str ?? "",
		politeness : AnnouncementPoliteness ?? Polite,
		kind : AnnouncementKind ?? Other,
		activity_id : Str ?? "",
	}.{
		is_eq : _
	}

	## Options for `status_text`.
	WinStatusTextProps := {
		announcement : WinAnnouncement ?? Polite,
		text : FluentTextProps ?? {},
	}.{
		is_eq : _
	}

	## Visual style of a `file_drop_target`.
	DropTargetStyle : [DropZone, Borderless]

	## Result reported by clipboard copy controls.
	CopyResult : [Copied, NotGranted, NotAllowed, Unavailable, InvalidText, TooLarge]

	## Decode a host clipboard result string into `CopyResult`.
	decode_copy_result : Str -> CopyResult
	decode_copy_result = |report| match report {
		"copied" => Copied
		"not-granted" => NotGranted
		"not-allowed" => NotAllowed
		"invalid-text" => InvalidText
		"too-large" => TooLarge
		_ => Unavailable
	}

	## Severity level for `info_bar`.
	InfoBarSeverity : [Informational, Positive, Warning, Critical]

	## Immutable image data in sRGB with straight (unpremultiplied) RGBA input.
	Raster : RasterInternal.Raster

	## Validation and decode failures for `raster` and `decode_image`.
	RasterError : [InvalidDimensions, InvalidBytes, TooLarge, UnsupportedFormat, Unreadable, DecodeFailed, Unavailable, TimedOut, Refused]

	## Supply four bytes per pixel in RGBA order, starting at the top left and reading across each row.
	RasterProps : { width : U32, height : U32, rgba : List(U8) }

	## Use `NoImage` to clear the surface or `RasterImage` to display pixel data.
	ImageSource : [NoImage, RasterImage(Raster)]

	## Validate a top-down row-major RGBA raster before displaying it.
	raster : RasterProps -> Try(Raster, RasterError)
	raster = |props| {
		width = props.width.to_u64()
		height = props.height.to_u64()
		if width == 0 or height == 0 {
			Err(InvalidDimensions)
		} else if width > 8192 or height > 8192 or width * height > 8388608 {
			Err(TooLarge)
		} else if props.rgba.len() != width * height * 4 {
			Err(InvalidBytes)
		} else {
			Ok(RasterInternal.from_raw(props))
		}
	}

	## HLSL shader texture slot binding.
	ShaderTexture := [NoTexture, AssetTexture(Str), RasterTexture(Raster)]

	## Texture filtering mode for `shader_view`.
	Sampling : [Nearest, Linear]

	## Frame performance telemetry reported by `shader_view`.
	ShaderStats : { frames_per_sec : F32, frame_duration_ms : F32 }

	## Decode a host shader-stats payload into `ShaderStats`.
	decode_shader_stats : Str -> ShaderStats
	decode_shader_stats = |payload| match payload.split_on(",") {
		[rate, interval] => match (F32.from_str(rate), F32.from_str(interval)) {
			(Ok(frames_per_sec), Ok(frame_duration_ms)) => { frames_per_sec, frame_duration_ms }
			_ => crash "Invalid shader frame measurements"
		}
		_ => crash "Expected a shader frame rate and interval"
	}

	## Options for `WinAssetImageProps`.
	WinAssetImageProps := {
		width : SizeSpec ?? Natural,
		height : SizeSpec ?? Natural,
		alt : Str ?? "",
		fit : [Stretch, Contain] ?? Stretch,
	}.{
		is_eq : _
	}

	## Encode Windows file dialog filters (`"Label\text1,ext2\n..."`), stripping leading dots and control chars.
	encode_file_filters : List({ label : Str, extensions : List(Str) }) -> Str
	encode_file_filters = |filters| {
		var $lines = []
		for filter in filters {
			label = sanitize_filter_label(filter.label)
			extensions = sanitize_filter_extensions(filter.extensions)
			if !label.is_empty() and !extensions.is_empty() {
				$lines = $lines.append("${label}\t${Str.join_with(extensions, ",")}")
			}
		}
		Str.join_with($lines, "\n")
	}

	# --- Shared SceneHost `prim-*` Attribute Builders ---

	## Encode `SizeSpec` as `"natural"`, `"100%"`, or DIPs.
	size_spec_word : SizeSpec -> Str
	size_spec_word = |spec| match spec {
		Natural => "natural"
		Fixed(n) => n.to_str()
		Fill => "100%"
	}

	## Encode `ControlHeight` as `"auto-rows"`, `"100%"`, or DIPs.
	control_height_word : ControlHeight -> Str
	control_height_word = |h| match h {
		AutoRows => "auto"
		Fixed(n) => n.to_str()
		Fill => "100%"
	}

	## Encode `StackAlign` as its SceneHost wire word.
	stack_align_word : StackAlign -> Str
	stack_align_word = |a| match a {
		Start => "start"
		Center => "center"
		End => "end"
		Stretch => "stretch"
	}

	## Encode `StackJustify` as its SceneHost wire word.
	stack_justify_word : StackJustify -> Str
	stack_justify_word = |j| match j {
		Start => "start"
		Center => "center"
		End => "end"
		SpaceBetween => "space-between"
	}

	## Encode `FluentTextStyle` as its SceneHost typography role word.
	fluent_text_style_word : FluentTextStyle -> Str
	fluent_text_style_word = |s| match s {
		Body => "body"
		BodyStrong => "body-strong"
		Caption => "caption"
		Heading => "heading"
		Subtitle => "subtitle"
		Title => "title"
		Display => "display"
		Monospace => "monospace"
	}

	## Encode `TextTone` as its SceneHost tone word.
	text_tone_word : TextTone -> Str
	text_tone_word = |t| match t {
		PrimaryText => "primary"
		SecondaryText => "secondary"
		AccentText => "accent"
		PositiveText => "positive"
		WarningText => "warning"
		CriticalText => "critical"
	}

	## Encode `SemanticTone` as its SceneHost tone word.
	semantic_tone_word : SemanticTone -> Str
	semantic_tone_word = |t| match t {
		Primary => "primary"
		Secondary => "secondary"
		Accent => "accent"
		Positive => "positive"
		Warning => "warning"
		Critical => "critical"
	}

	## Encode `FluentTextAlign` as its SceneHost alignment word.
	fluent_text_align_word : FluentTextAlign -> Str
	fluent_text_align_word = |a| match a {
		Start => "start"
		Center => "center"
		End => "end"
	}

	## Encode `FluentTextOverflow` as its SceneHost overflow word.
	fluent_text_overflow_word : FluentTextOverflow -> Str
	fluent_text_overflow_word = |o| match o {
		Wrap => "wrap"
		EllipsizeEnd => "ellipsis"
	}

	## Encode `NumeralStyle` as its SceneHost numeral metric word.
	numeral_style_word : NumeralStyle -> Str
	numeral_style_word = |n| match n {
		Proportional => "proportional"
		Tabular => "tabular"
	}

	## Encode `Glyph` as its Segoe Fluent glyph name.
	glyph_word : Glyph -> Str
	glyph_word = IconInternal.glyph_code_hex

	## Encode `CommandIcon` as its SceneHost icon name.
	command_icon_word : CommandIcon -> Str
	command_icon_word = IconInternal.command_icon_wire

	## Encode `ButtonEmphasis` as its SceneHost emphasis word.
	button_emphasis_word : ButtonEmphasis -> Str
	button_emphasis_word = IconInternal.button_emphasis_wire

	## Encode `InfoBarSeverity` as its SceneHost severity word.
	info_bar_severity_word : InfoBarSeverity -> Str
	info_bar_severity_word = |sev| match sev {
		Informational => "informational"
		Positive => "positive"
		Warning => "warning"
		Critical => "critical"
	}

	## Encode `PanelSurface` as its SceneHost background token.
	panel_surface_word : PanelSurface -> Str
	panel_surface_word = |surf| match surf {
		Inset => "@layer.default"
		Elevated | ShaderSurface(_) => "@card.default"
		AccentTint => "@badge.accent.fill"
		Transparent => "transparent"
	}

	## Encode `PanelBorder` as its SceneHost border token.
	panel_border_word : PanelBorder -> Str
	panel_border_word = |border| match border {
		NoBorder => "none"
		Subtle => "@stroke.card.default"
		Outline => "@stroke.surface"
	}

	## Encode `OverlayPlacement` as its SceneHost placement word.
	overlay_placement_word : OverlayPlacement -> Str
	overlay_placement_word = |p| match p {
		TopStart => "top-start"
		Top => "top"
		TopEnd => "top-end"
		BottomStart => "bottom-start"
		Bottom => "bottom"
		BottomEnd => "bottom-end"
		LeftStart => "left-start"
		Left => "left"
		RightStart => "right-start"
		Right => "right"
		Auto => "auto"
		Cursor => "cursor"
		Center => "center"
	}

	## Encode `DialogSize` as its SceneHost width word.
	dialog_size_word : DialogSize -> Str
	dialog_size_word = |s| match s {
		Compact => "compact"
		Standard => "standard"
		Wide => "wide"
		Max => "max"
		Custom(w) => w.to_str()
	}

	## Encode `TabStyle` as its SceneHost tab strip style word.
	tab_style_word : TabStyle -> Str
	tab_style_word = |s| match s {
		Underline => "underline"
		Segmented => "segmented"
		Document => "document"
	}

	## Format `CivilDate` as an ISO `"YYYY-MM-DD"` string.
	date_word : CivilDate -> Str
	date_word = |d| "${d.year.to_str()}-${two_digits(d.month)}-${two_digits(d.day)}"

	## Encode `DateSelection` as an ISO date string or empty string.
	date_selection_word : DateSelection -> Str
	date_selection_word = |sel| match sel {
		NoDate => ""
		Date(d) => date_word(d)
	}

	## Parse an ISO date wire payload into `DateSelection`.
	parse_date_selection : Str -> Try(DateSelection, [InvalidDate])
	parse_date_selection = |raw| {
		if raw.is_empty() {
			return Ok(NoDate)
		}
		match raw.split_on("-") {
			[y_s, m_s, d_s] => {
				year = U16.from_str(y_s) ? |_| InvalidDate
				month = U8.from_str(m_s) ? |_| InvalidDate
				day = U8.from_str(d_s) ? |_| InvalidDate
				if month < 1 or month > 12 or day < 1 or day > 31 {
					Err(InvalidDate)
				} else {
					Ok(Date({ year, month, day }))
				}
			}
			_ => Err(InvalidDate)
		}
	}

	## Format `CivilTime` as an ISO `"HH:MM"` or `"HH:MM:SS"` string.
	time_word : CivilTime -> Str
	time_word = |t| "${two_digits(t.hour)}:${two_digits(t.minute)}:${two_digits(t.second)}"

	## Encode `TimeSelection` as an ISO time string or empty string.
	time_selection_word : TimeSelection -> Str
	time_selection_word = |sel| match sel {
		NoTime => ""
		Time(t) => time_word(t)
	}

	## Parse an ISO time wire payload into `TimeSelection`.
	parse_time_selection : Str -> Try(TimeSelection, [InvalidTime])
	parse_time_selection = |raw| {
		if raw.is_empty() {
			return Ok(NoTime)
		}
		match raw.split_on(":") {
			[h_s, m_s] => {
				hour = U8.from_str(h_s) ? |_| InvalidTime
				minute = U8.from_str(m_s) ? |_| InvalidTime
				if hour > 23 or minute > 59 {
					Err(InvalidTime)
				} else {
					Ok(Time({ hour, minute, second: 0 }))
				}
			}
			[h_s, m_s, s_s] => {
				hour = U8.from_str(h_s) ? |_| InvalidTime
				minute = U8.from_str(m_s) ? |_| InvalidTime
				second = U8.from_str(s_s) ? |_| InvalidTime
				if hour > 23 or minute > 59 or second > 59 {
					Err(InvalidTime)
				} else {
					Ok(Time({ hour, minute, second }))
				}
			}
			_ => Err(InvalidTime)
		}
	}

	## Format `RangeValue` as `"low,high"`.
	range_value_word : RangeValue -> Str
	range_value_word = |r| "${r.low.to_str()},${r.high.to_str()}"

	## Parse a `"low,high"` wire payload into `RangeValue`.
	parse_range_value : Str -> Try(RangeValue, [InvalidRange])
	parse_range_value = |raw| match raw.split_on(",") {
		[low_s, high_s] => {
			low = I64.from_str(low_s) ? |_| InvalidRange
			high = I64.from_str(high_s) ? |_| InvalidRange
			Ok({ low, high })
		}
		_ => Err(InvalidRange)
	}

	## Format `RangeF64` as `"low,high"`.
	range_f64_word : RangeF64 -> Str
	range_f64_word = |r| "${r.low.to_str()},${r.high.to_str()}"

	## Parse a `"low,high"` wire payload into `RangeF64`.
	parse_range_f64 : Str -> Try(RangeF64, [InvalidRange])
	parse_range_f64 = |raw| match raw.split_on(",") {
		[low_s, high_s] => {
			low = F64.from_str(low_s) ? |_| InvalidRange
			high = F64.from_str(high_s) ? |_| InvalidRange
			Ok({ low, high })
		}
		_ => Err(InvalidRange)
	}

	## Format `AnchorRect` as `"x,y,w,h"`.
	anchor_rect_word : AnchorRect -> Str
	anchor_rect_word = |r| {
		w = if (r.w < 0.0) 0.0 else r.w
		h = if (r.h < 0.0) 0.0 else r.h
		"${r.x.to_str()},${r.y.to_str()},${w.to_str()},${h.to_str()}"
	}

	## Encode `AnchorSpace` as its SceneHost coordinate-space word.
	anchor_space_word : AnchorSpace -> Str
	anchor_space_word = |s| match s {
		ParentSpace => "parent"
		WindowSpace => "window"
	}

	## Build SceneHost layout attributes for a `vstack` or `hstack`.
	stack_attrs : Str, StackProps -> List((Str, Str))
	stack_attrs = |dir, props| {
		var $attrs = [
			("layout-dir", dir),
			("layout-gap", props.spacing.to_str()),
			("layout-pad", padding_word(props.padding)),
			("layout-align", stack_align_word(props.align)),
			("layout-justify", stack_justify_word(props.justify)),
			("layout-w", "100%"),
		]
		if dir == "row" and props.stack_below > 0 {
			$attrs = $attrs.append(("layout-stack-below", props.stack_below.to_str()))
		}
		if !props.test_id.is_empty() {
			$attrs = $attrs.append(("data-testid", props.test_id))
		}
		$attrs
	}

	## Build SceneHost surface, border, layout, and radius attributes for `panel`.
	panel_attrs : PanelProps -> List((Str, Str))
	panel_attrs = |props| {
		var $attrs = [
			("spec-kind", "panel"),
			("layout-dir", "column"),
			("layout-align", "stretch"),
			("fill", panel_surface_word(props.surface)),
			("border-color", panel_border_word(props.border)),
			("border-width", if (props.border == NoBorder) "0" else "1"),
			("layout-pad", padding_word(props.padding)),
			("radius", props.radius.to_str()),
		]
		match props.surface {
			ShaderSurface(shader_props) => {
				$attrs = $attrs.append(("backdrop", backdrop_word(ShaderBackdrop(shader_props))))
			}
			_ => {}
		}
		if props.width != Natural {
			$attrs = $attrs.append(("layout-w", size_spec_word(props.width)))
			if props.width != Fill {
				$attrs = $attrs.append(("layout-shrink", "0"))
			}
		}
		if props.min_width > 0 {
			$attrs = $attrs.append(("layout-min-w", props.min_width.to_str()))
		}
		if props.max_width > 0 {
			$attrs = $attrs.append(("layout-max-w", props.max_width.to_str()))
		}
		if props.height != Natural {
			$attrs = $attrs.append(("layout-h", size_spec_word(props.height)))
			if props.height == Fill {
				$attrs = $attrs.append(("layout-grow", "1"))
			}
		}
		if props.min_height > 0 {
			$attrs = $attrs.append(("layout-min-h", props.min_height.to_str()))
		}
		if !props.test_id.is_empty() {
			$attrs = $attrs.append(("data-testid", props.test_id))
		}
		$attrs
	}

	## Build SceneHost scroll and layout attributes for `scroll_view`.
	win_scroll_attrs : WinScrollProps -> List((Str, Str))
	win_scroll_attrs = |props| {
		var $attrs = [
			(
				"scroll-axis",
				match props.axis {
					Vertical => "y"
					Horizontal => "x"
					Both => "both"
				},
			),
			("layout-pad", padding_word(props.padding)),
		]
		if props.width != Natural {
			$attrs = $attrs.append(("layout-w", size_spec_word(props.width)))
		}
		if props.height != Natural {
			$attrs = $attrs.append(("layout-h", size_spec_word(props.height)))
		}
		if props.min_height > 0 {
			$attrs = $attrs.append(("layout-min-h", props.min_height.to_str()))
		}
		if props.max_height > 0 {
			$attrs = $attrs.append(("layout-max-h", props.max_height.to_str()))
		}
		$attrs
	}

	## Build SceneHost typography, tone, alignment, and font attributes for text.
	fluent_text_attrs : FluentTextProps -> List((Str, Str))
	fluent_text_attrs = |props| {
		var $attrs = [
			("text-style", fluent_text_style_word(props.style)),
			("text-tone", text_tone_word(props.tone)),
			("text-align", fluent_text_align_word(props.align)),
			("text-wrap", if (props.overflow == Wrap) "wrap" else "no-wrap"),
			("text-tabular", if (props.numerals == Tabular) "true" else "false"),
			(
				"font-family",
				match props.font {
					SystemFont => "system"
					PackagedFont(p) => "${win_face_word(p.face)}|${p.family}|${p.asset}"
				},
			),
		]
		if props.width == Fill {
			$attrs = $attrs.append(("layout-w", "100%"))
		}
		$attrs
	}

	## Build SceneHost attributes for a Fluent button primitive.
	button_prim_attrs : { emphasis : ButtonEmphasis, enabled : Bool, icon : CommandIcon, width : SizeSpec, focusable : Bool, enter_action : [Standard, WindowDefault], label : Str } -> List((Str, Str))
	button_prim_attrs = |p| {
		fill_tok = match p.emphasis {
			Standard => "@control.default"
			Accent => "@accent.default"
			Subtle => "transparent"
			Critical => "@critical.default"
		}
		hover_tok = match p.emphasis {
			Standard => "@control.secondary"
			Accent => "@accent.secondary"
			Subtle => "@subtle.secondary"
			Critical => "@critical.secondary"
		}
		pressed_tok = match p.emphasis {
			Standard => "@control.tertiary"
			Accent => "@accent.tertiary"
			Subtle => "@subtle.tertiary"
			Critical => "@critical.tertiary"
		}
		border_tok = match p.emphasis {
			Subtle => "transparent"
			Accent | Critical => "@stroke.control.on-accent.default"
			Standard => if (p.enter_action == WindowDefault) "@accent.default" else "@stroke.control.default"
		}
		var $attrs = [
			("spec-kind", "button"),
			("fill", fill_tok),
			("hover-fill", hover_tok),
			("pressed-fill", pressed_tok),
			("border-color", border_tok),
			("border-width", if (p.emphasis == Subtle) "0" else "1"),
			("focus-border-color", "@stroke.focus.outer"),
			("layout-pad", "6,12,6,12"),
			("radius", "4"),
			("emphasis", button_emphasis_word(p.emphasis)),
			("enabled", if (p.enabled) "true" else "false"),
			("icon", command_icon_word(p.icon)),
			("window-default", if (p.enter_action == WindowDefault) "true" else "false"),
			("focusable", if (p.focusable and p.enabled) "true" else "false"),
			("a11y-role", "button"),
			("a11y-name", p.label),
			("spec-label", p.label),
		]
		if p.width != Natural {
			$attrs = $attrs.append(("layout-w", size_spec_word(p.width)))
		}
		$attrs
	}

	## Build SceneHost attributes for a Fluent checkbox primitive.
	checkbox_prim_attrs : { checked : Bool, enabled : Bool, label : Str, width : SizeSpec } -> List((Str, Str))
	checkbox_prim_attrs = |p| {
		var $attrs = [
			("spec-kind", "checkbox"),
			("spec-selected", if (p.checked) "true" else "false"),
			("fill", if (p.checked) "@accent.default" else "@control.default"),
			("hover-fill", if (p.checked) "@accent.secondary" else "@control.secondary"),
			("pressed-fill", if (p.checked) "@accent.tertiary" else "@control.tertiary"),
			("border-color", "@stroke.control.default"),
			("focus-border-color", "@stroke.focus.outer"),
			("enabled", if (p.enabled) "true" else "false"),
			("focusable", if (p.enabled) "true" else "false"),
			("a11y-role", "checkbox"),
			("a11y-checked", if (p.checked) "true" else "false"),
			("a11y-name", p.label),
			("spec-label", p.label),
		]
		if p.width != Natural {
			$attrs = $attrs.append(("layout-w", size_spec_word(p.width)))
		}
		$attrs
	}

	## Build SceneHost attributes for a Fluent toggle switch primitive.
	toggle_switch_prim_attrs : { on : Bool, enabled : Bool, label : Str, width : SizeSpec } -> List((Str, Str))
	toggle_switch_prim_attrs = |p| {
		var $attrs = [
			("spec-kind", "toggle-switch"),
			("spec-selected", if (p.on) "true" else "false"),
			("fill", if (p.on) "@accent.default" else "@control.default"),
			("hover-fill", if (p.on) "@accent.secondary" else "@control.secondary"),
			("pressed-fill", if (p.on) "@accent.tertiary" else "@control.tertiary"),
			("border-color", "@stroke.control.default"),
			("focus-border-color", "@stroke.focus.outer"),
			("enabled", if (p.enabled) "true" else "false"),
			("focusable", if (p.enabled) "true" else "false"),
			("a11y-role", "checkbox"),
			("a11y-checked", if (p.on) "true" else "false"),
			("a11y-name", p.label),
			("spec-label", p.label),
		]
		if p.width != Natural {
			$attrs = $attrs.append(("layout-w", size_spec_word(p.width)))
		}
		$attrs
	}

	## Build SceneHost attributes for a Fluent text field primitive.
	text_field_prim_attrs : { value : Str, placeholder : Str, label : Str, enabled : Bool, read_only : Bool, width : SizeSpec, reveal : PasswordRevealMode } -> List((Str, Str))
	text_field_prim_attrs = |p| {
		var $attrs = [
			("spec-kind", "text-field"),
			("edit-value", p.value),
			("placeholder", p.placeholder),
			("fill", "@field.rest.fill"),
			("hover-fill", "@field.hover.fill"),
			("focus-fill", "@field.focused.fill"),
			("border-color", "@field.rest.border"),
			("focus-border-color", "@field.focused.border"),
			("layout-pad", "6,10,6,10"),
			("radius", "4"),
			("edit-enabled", if (p.enabled and !p.read_only) "true" else "false"),
			("edit-read-only", if (p.read_only) "true" else "false"),
			(
				"password-reveal",
				match p.reveal {
					Never => "never"
					ToggleReveal => "toggle"
					HoldToReveal => "hold"
				},
			),
			("focusable", if (p.enabled) "true" else "false"),
			("a11y-role", "textbox"),
			("a11y-name", p.label),
		]
		if p.width != Natural {
			$attrs = $attrs.append(("layout-w", size_spec_word(p.width)))
		}
		$attrs
	}

	## Build SceneHost attributes for a Fluent slider primitive.
	slider_prim_attrs : { value : I32, min : I32, max : I32, step : I32, label : Str, enabled : Bool, width : SizeSpec } -> List((Str, Str))
	slider_prim_attrs = |p| {
		var $attrs = [
			("spec-kind", "slider"),
			("value", p.value.to_str()),
			("min", p.min.to_str()),
			("max", p.max.to_str()),
			("step", p.step.to_str()),
			("fill", "@slider.track"),
			("focus-border-color", "@stroke.focus.outer"),
			("enabled", if (p.enabled) "true" else "false"),
			("focusable", if (p.enabled) "true" else "false"),
			("a11y-role", "slider"),
			("a11y-value-now", p.value.to_str()),
			("a11y-value-min", p.min.to_str()),
			("a11y-value-max", p.max.to_str()),
			("a11y-value-step", p.step.to_str()),
			("a11y-name", p.label),
			("spec-label", p.label),
		]
		if p.width != Natural {
			$attrs = $attrs.append(("layout-w", size_spec_word(p.width)))
		}
		$attrs
	}

	## Build SceneHost attributes for a Fluent hyperlink button primitive.
	link_prim_attrs : { label : Str, enabled : Bool, focusable : Bool } -> List((Str, Str))
	link_prim_attrs = |p| [
		("spec-kind", "link"),
		("text-tone", "@text.accent"),
		("hover-fill", "@subtle.secondary"),
		("pressed-fill", "@subtle.tertiary"),
		("focus-border-color", "@stroke.focus.outer"),
		("enabled", if (p.enabled) "true" else "false"),
		("focusable", if (p.focusable and p.enabled) "true" else "false"),
		("a11y-role", "link"),
		("a11y-name", p.label),
		("spec-label", p.label),
	]

	## Semantic syntax-highlighting token categories for `code_area`.
	CodeToken : [Plain, Keyword, StringLit, NumberLit, Comment, Punctuation, TypeName, Operator, ErrorToken]

	## UTF-8 byte range inside editor text assigned a semantic [CodeToken].
	CodeSpan : { start : U64, len : U64, token : CodeToken }

	## Default monospace font stack for `code_area`.
	code_font_family : Str
	code_font_family = "Cascadia Mono, Consolas, monospace"

	## Resolve a semantic [CodeToken] to a theme-aware foreground color.
	code_token_color : CodeToken, Fluent.Tokens -> Fluent.Rgba
	code_token_color = |token, tokens| match token {
		Plain => tokens.text_primary
		Keyword => tokens.accent_text
		StringLit => tokens.badge.positive.text
		NumberLit => tokens.badge.warning.text
		Comment => tokens.text_tertiary
		Punctuation => tokens.text_secondary
		TypeName =>
			if tokens.high_contrast {
				tokens.link.text
			} else if tokens.dark {
				Fluent.rgb(0xC5, 0x86, 0xC0)
			} else {
				Fluent.rgb(0x82, 0x3A, 0x9E)
			}
		Operator =>
			if tokens.high_contrast {
				tokens.text_primary
			} else if tokens.dark {
				Fluent.rgb(0xF0, 0x9B, 0x67)
			} else {
				Fluent.rgb(0xA6, 0x42, 0x00)
			}
		ErrorToken => tokens.badge.critical.text
	}

	## Encode syntax-highlighting spans into the compact `edit-spans` wire format
	## (`"start,len,#RRGGBBAA;..."`). Skips `Plain`, zero-length, and out-of-bounds
	## spans and clamps trailing lengths to `text`'s UTF-8 byte length.
	encode_code_spans : Str, List(CodeSpan), Fluent.Tokens -> Str
	encode_code_spans = |text, spans, tokens| {
		total_bytes = Str.count_utf8_bytes(text)
		if total_bytes == 0 or spans.is_empty() {
			return ""
		}
		var $parts = List.with_capacity(spans.len())
		for span in spans {
			if span.token != Plain and span.len > 0 and span.start < total_bytes {
				eff_len = span.len.min(total_bytes - span.start)
				color_hex = Fluent.format_rgba(code_token_color(span.token, tokens))
				$parts = $parts.append("${span.start.to_str()},${eff_len.to_str()},${color_hex}")
			}
		}
		Str.join_with($parts, ";")
	}
}

sanitize_filter_label : Str -> Str
sanitize_filter_label = |label|
	label
		.replace_each("\r", " ")
		.replace_each("\n", " ")
		.replace_each("\t", " ")
		.trim()

sanitize_filter_extensions : List(Str) -> List(Str)
sanitize_filter_extensions = |extensions| {
	var $clean = []
	for raw in extensions {
		ext = strip_leading_dots(raw.trim())
		if is_filter_extension(ext) {
			$clean = $clean.append(ext)
		}
	}
	$clean
}

strip_leading_dots : Str -> Str
strip_leading_dots = |text| {
	var $current = text
	while $current.starts_with(".") {
		$current = $current.drop_prefix(".")
	}
	$current
}

is_filter_extension : Str -> Bool
is_filter_extension = |ext|
	!ext.is_empty()
		and ext.to_utf8().all(
			|byte|
				(byte >= 'a' and byte <= 'z')
					or (byte >= 'A' and byte <= 'Z')
					or (byte >= '0' and byte <= '9')
					or byte == '-'
					or byte == '_',
		)

clamp_bound_dip : U32 -> U32
clamp_bound_dip = |dip|
	if dip < 1 {
		1
	} else if dip > 16384 {
		16384
	} else {
		dip
	}

win_rgb_word : Look.Rgb -> Str
win_rgb_word = |rgb| "${rgb.red.to_str()},${rgb.green.to_str()},${rgb.blue.to_str()}"

win_face_word : [Regular, Bold, Italic, BoldItalic] -> Str
win_face_word = |face| match face {
	Regular => "regular"
	Bold => "bold"
	Italic => "italic"
	BoldItalic => "bold-italic"
}

win_escape_part : Str -> Str
win_escape_part = |text|
	text
		.replace_each("%", "%25")
		.replace_each(";", "%3B")
		.replace_each("|", "%7C")

win_density_word : Fluent.Density -> Str
win_density_word = |d| match d {
	Compact => "compact"
	Standard => "standard"
	Comfortable => "comfortable"
}

win_bound_dim_word : Look.WinBoundDim -> Str
win_bound_dim_word = |dim| match dim {
	Unconstrained => "unconstrained"
	Dip(n) => clamp_bound_dip(n).to_str()
}

win_shader_parameters : List(Look.ShaderParameter) -> Str
win_shader_parameters = |params|
	Str.join_with(params.map(|p| "${p.name}=${p.value.to_str()}"), "\n")

two_digits : U8 -> Str
two_digits = |n| if n < 10 {
	"0${n.to_str()}"
} else {
	n.to_str()
}

KeyChord :: { key : Str, ctrl : Bool, alt : Bool, shift : Bool, meta : Bool, is_primary : Bool }.{
	is_eq : _

	## A chord for `key` with no modifiers, such as `"Escape"`.
	plain : Str -> KeyChord
	plain = |key| { key, ctrl: Bool.False, alt: Bool.False, shift: Bool.False, meta: Bool.False, is_primary: Bool.False }

	## A chord for Command (primary) and `key`.
	command : Str -> KeyChord
	command = |key| plain(key).primary()

	## Mark the chord with the platform's primary shortcut modifier (Command on macOS).
	primary : KeyChord -> KeyChord
	primary = |c| { ..c, is_primary: Bool.True }

	## Add Shift to a chord.
	with_shift : KeyChord -> KeyChord
	with_shift = |c| { ..c, shift: Bool.True }

	## Add Control to a chord.
	with_ctrl : KeyChord -> KeyChord
	with_ctrl = |c| { ..c, ctrl: Bool.True }

	## Add Option (Alt) to a chord.
	with_alt : KeyChord -> KeyChord
	with_alt = |c| { ..c, alt: Bool.True }

	## Add Meta (Command) to a chord.
	with_meta : KeyChord -> KeyChord
	with_meta = |c| { ..c, meta: Bool.True }

	## Convert this chord into roc-signals' opaque `Engine.Chord`.
	to_signals : KeyChord -> Upstream.Chord
	to_signals = |c| {
		var $chord = Upstream.Chord.plain(c.key)
		if c.ctrl {
			$chord = $chord.with_ctrl()
		}
		if c.alt {
			$chord = $chord.with_alt()
		}
		if c.shift {
			$chord = $chord.with_shift()
		}
		if c.meta {
			$chord = $chord.with_meta()
		}
		if c.is_primary {
			$chord = $chord.primary()
		}
		$chord
	}

	## Encode prevented chords as a Protocol 28 `keymap-down` string:
	## `(p|k)(a|o)(C|-)(A|-)(S|-)(M|-)(P|-)<utf8_len>:<key>`.
	keymap_word : List(KeyChord) -> Str
	keymap_word = |chords| Str.join_with(chords.map(encode_chord), "")

	## Encode a single prevented chord for a menu item's key equivalent.
	menu_keymap_word : KeyChord -> Str
	menu_keymap_word = encode_chord
}

encode_chord : KeyChord -> Str
encode_chord = |KeyChord.({ key, ctrl, alt, shift, meta, is_primary })| {
	ctrl_flag = if (ctrl) "C" else "-"
	alt_flag = if (alt) "A" else "-"
	shift_flag = if (shift) "S" else "-"
	meta_flag = if (meta) "M" else "-"
	primary_flag = if (is_primary) "P" else "-"
	"pa${ctrl_flag}${alt_flag}${shift_flag}${meta_flag}${primary_flag}${key.count_utf8_bytes().to_str()}:${key}"
}

# --- Pure Look tests ---

## Chord helpers and Protocol 28 keymap encoding.
expect Look.command_key("l").to_signals() == Upstream.Chord.plain("l").primary()
expect Look.control("a").to_signals() == Upstream.Chord.plain("a").with_ctrl()
expect Look.plain_key("Escape").to_signals() == Upstream.Chord.plain("Escape")
expect Look.with_alt(Look.with_shift(Look.control("x"))).to_signals() == Upstream.Chord.plain("x").with_ctrl().with_shift().with_alt()
expect Look.Chord.keymap_word([Look.command_key("l"), Look.control("a"), Look.plain_key("Escape"), Look.with_shift(Look.plain_key("x")), Look.with_alt(Look.plain_key("x"))]) == "pa----P1:lpaC----1:apa-----6:Escapepa--S--1:xpa-A---1:x"
expect Look.Chord.keymap_word([Look.plain_key("ArrowUp"), Look.command_key("0")]) == "pa-----7:ArrowUppa----P1:0"
expect Look.Chord.menu_keymap_word(Look.command_key("n")) == "pa----P1:n"

## Alert button role validation accepts 1-3 buttons with at most one Cancel.
expect {
	check = |roles| Look.validate_alert_buttons(roles.map(|role| { role, title: "Btn" })).map_ok(List.len)
	check([Normal]) == Ok(1)
		and check([Destructive, Normal, Cancel]) == Ok(3)
		and check([]) == Err(EmptyButtons)
		and check([Normal, Normal, Normal, Normal]) == Err(TooManyButtons(4))
		and check([Cancel, Destructive, Cancel]) == Err(MultipleCancelButtons)
}

## Announcement wire words.
expect [Quiet, Polite, Assertive].map(Look.announcement_word) == ["quiet", "polite", "assertive"]
expect [Polite, Assertive].map(Look.politeness_word) == ["polite", "assertive"]

## Pane background wire words.
expect [Standard, Solid(TextBackground), Solid(Adaptive({ light: 0xf1e7d0, dark: 0x211a13 }))].map(Look.pane_background_word) == ["standard", "solid:text-background", "solid:adaptive:f1e7d0:211a13"]

## Accessible labels.
expect ["", " ", "\t\r\n", "\u(00A0)", "\u(200E)", "\u(200F)"].all(|raw| Look.accessible_label(raw) == Unnamed)
	and ["  音量 🎵  ", "\u(200B)"].all(|raw| Look.accessible_label(raw) == Named(raw))
expect ["", " \t", "\u(200E)\u(200F)", "  音量 🎵  ", "\u(200B)"].map(Look.label_attr_word) == ["", "", "", "  音量 🎵  ", "\u(200B)"]

## Token style, design, tint, substitutions, bezel, shadow, box, symbols.
expect [Standard, Squared, PlainSquared].map(Look.token_style_word) == ["standard", "squared", "plain-squared"]
expect [Inherited, Proportional, Rounded, Serif, Monospaced].map(|design| [Standard, Monospaced].map(|digits| Look.design_word(design, digits)))
	== [["inherited", "monospaced-digits"], ["proportional", "proportional-monospaced-digits"], ["rounded", "rounded-monospaced-digits"], ["serif", "serif-monospaced-digits"], ["monospaced", "monospaced"]]
expect [Standard, Tinted(Purple), Tinted(Adaptive({ light: 0x1a3359, dark: 0xbfd9ff }))].map(Look.tint_word) == ["standard", "purple", "adaptive:1a3359:bfd9ff"]
expect [Automatic, System, Off].map(|choice| [Inherited, Serif, Monospaced].map(|design| Look.substitutions_word(choice, design)))
	== [["system", "system", "off"], ["system", "system", "system"], ["off", "off", "off"]]
expect Look.bezel_word(Help) == "help"
expect Look.bezel_word(Face({ fill: Solid(Pink), radius: 99 })) == "face;99;pink;none;label"
	and Look.bezel_word(Face({ fill: Gradient({ colors: [Blue, Purple] }), border: Line({ color: Red, width: 1 }), pressed: Look({ fill: Solid(Blue), border: NoBorder, color: Yellow }) })) == "face;8;gradient:to-bottom:blue,purple;line:1:red;label;blue;none;yellow"
expect Look.shadow_word(NoShadow) == "none"
	and Look.shadow_word(DropShadow({})) == "drop:8 0 2 0.25:adaptive:000000:000000"
	and Look.shadow_word(DropShadow({ blur: 12, across: -3, down: 4, opacity: 0.5, color: Accent })) == "drop:12 -3 4 0.5:accent"
	and Look.border_word(Sides({ colors: All(Separator), widths: { bottom: 1, leading: 3 } })) == "sides:0 3 1 0:separator"
	and Look.border_word(Sides({ colors: Each({ top: Red, leading: Blue, bottom: Label, trailing: Separator }), widths: { top: 2, bottom: 1 } })) == "sides:2 0 1 0:red,blue,label,separator"
expect Look.box_values({}).keep_if(|value| value == Absent).len() == 2
	and Look.box_values({ shadow: DropShadow({}), opacity: 0.5 }).all(|value| value != Absent)
	and Look.num(1) == Look.usual.opacity
expect Look.symbol_scale_word(Medium, Standard) == "medium" and Look.symbol_scale_word(Large, Bold) == "large:bold"
expect [Monochrome, Hierarchical, TwoColors(Red), ThreeColors(Accent, Adaptive({ light: 0x112233, dark: 0xffffff })), Multicolor].map(|rendering| Look.symbol_color_word(Label, rendering))
	== ["label", "hierarchical:label", "palette:label red", "palette:label accent adaptive:112233:ffffff", "multicolor"]

## Drawing surface codecs.
expect Look.shader_colors_text(Shaders({ colors: [("deep", Adaptive({ light: 0xFFFFFF, dark: 0x0A0F24 })), ("glow", Accent)] })) == "deep adaptive:ffffff:0a0f24\nglow accent"
expect Look.surface_hover("over 1.5 -2.0") == Over({ x: 1.5, y: -2 }) and Look.surface_hover("outside") == Outside
expect Look.surface_pointer("press -1.5 2.5e-05") == Press({ at: { x: -1.5, y: 0.000025 } })
	and Look.surface_pointer("drag 1.0 2.0 3.0 4.0 5.0 6.0") == Drag({ from: { x: 1, y: 2 }, by: { x: 3, y: 4 }, at: { x: 5, y: 6 } })
	and Look.surface_pointer("release interruption 1.0 1e+16") == Release({ at: { x: 1, y: 1e16 }, after: Interruption })
expect Look.surface_scroll("lines 0.0 -3.0 1.0 2.0") == { by: { x: 0, y: -3 }, at: { x: 1, y: 2 }, unit: Lines }
	and Look.surface_zoom("1.5 1.0 2.0") == { factor: 1.5, at: { x: 1, y: 2 } }
expect Look.regions_text([{ key: "a\tb", label: "c\\n", value: Value("é\r\n"), area: { x: -1, y: 0, width: 2.5, height: 3 } }]) == "a\\tb\tc\\\\n\t=é\\r\\n\t-1 0 2.5 3"
expect {
	one = { key: "a", label: "A", value: NoValue, area: { x: 0, y: 0, width: 0, height: 0 } }
	Look.regions_text([]) == ""
		and Look.regions_text([one, { ..one, key: "b", value: Value("") }]) == "a\tA\t\t0 0 0 0\nb\tA\t=\t0 0 0 0"
}
expect Look.image_description_word(Decorative) == ""
	and Look.image_description_word(Described("Done")) == "Done"
	and Look.image_description_word(Described("")) == ""
expect [Fit, Fill, Stretch, Original].map(Look.image_scaling_word) == ["fit", "fill", "stretch", "original"]
expect [Presented, Dismissed].map(Look.popover_presentation_word) == ["presented", "dismissed"]
expect [Above, Below, Leading, Trailing].map(Look.popover_edge_word) == ["above", "below", "leading", "trailing"]

## Packaged font codec.
expect Look.encode_packaged_font({ asset: "fonts/IBMPlexMono-Medium.ttf", family: "IBM Plex Mono" }) == Ok("regular\nfonts/IBMPlexMono-Medium.ttf\nIBM Plex Mono")
expect Look.encode_packaged_font({ asset: "", family: "Plex" }) == Err(EmptyAsset)
	and Look.encode_packaged_font({ asset: "Plex.ttf", family: "" }) == Err(EmptyFamily)
	and Look.encode_packaged_font({ asset: "fonts/../Plex.ttf", family: "Plex" }) == Err(PathTraversal)

## Window & toolbar codecs.
expect [Normal, Minimized, Zoomed, FullScreen].all(|state| Look.decode_window_state(Look.encode_window_state(state)) == Ok(state))
expect Look.decode_window_state("maximized") == Err(UnknownWindowState("maximized"))
expect Look.decode_window_title(Look.encode_window_title(Title("app"))) == Ok(Title("app"))
	and Look.decode_window_title("bare") == Err(MalformedWindowTitle("bare"))
expect Look.decode_window_bounds(Look.encode_window_bounds(Constrained({ width: Points(480) }))) == Ok(Constrained({ width: Points(480) }))
	and Look.decode_window_bounds("1,2,3") == Err(MalformedWindowBounds("1,2,3"))
expect Look.decode_window_startup_pos(Look.encode_window_startup_pos(At({ x: -80, y: 12 }))) == Ok(At({ x: -80, y: 12 }))
	and Look.decode_window_startup_size(Look.encode_window_startup_size(Size({ width: 520, height: 640 }))) == Ok(Size({ width: 520, height: 640 }))
expect [FollowSystem, Dark].map(Look.encode_window_scheme) == ["system", "dark"]
	and [FollowSystem, Dark].all(|value| Look.decode_window_scheme(Look.encode_window_scheme(value)) == Ok(value))
expect [Opaque, Material(Selection)].map(Look.encode_window_background) == ["opaque", "selection"]
	and [Opaque, Material(Selection)].all(|value| Look.decode_window_background(Look.encode_window_background(value)) == Ok(value))
expect [Standard, OverContent].map(Look.encode_window_title_bar) == ["standard", "over-content"]
	and [Standard, OverContent].all(|value| Look.decode_window_title_bar(Look.encode_window_title_bar(value)) == Ok(value))
expect [Automatic, Unified, UnifiedCompact, Expanded].map(Look.encode_toolbar_style) == ["automatic", "unified", "unified-compact", "expanded"]
	and [Automatic, Unified, UnifiedCompact, Expanded].all(|tag| Look.decode_toolbar_style(Look.encode_toolbar_style(tag)) == Ok(tag))
expect [Standard, IconOnly, IconAndLabel, LabelOnly].map(Look.encode_toolbar_display) == ["standard", "icon-only", "icon-and-label", "label-only"]
	and [Standard, IconOnly, IconAndLabel, LabelOnly].all(|tag| Look.decode_toolbar_display(Look.encode_toolbar_display(tag)) == Ok(tag))
expect Look.caret_at(0) == Look.TextRange.{ start: 0, end: 0 }
	and Look.caret_at(5) == Look.TextRange.{ start: 5, end: 5 }
expect Look.choices(["Low", "High"]) == [{ key: "Low", label: "Low" }, { key: "High", label: "High" }]
expect Look.check_state([]) == Unchecked
	and Look.check_state([Bool.True, Bool.False]) == Mixed
	and Look.check_state([Bool.True, Bool.True]) == Checked
expect [Undo, Redo, Cut, Copy, Delete].map(Look.edit_command_word) == ["undo", "redo", "cut", "copy", "delete"]

## Each fill of a box in its grammar. A colour has the same word however it is given.
expect {
	fills : List(BoxFill)
	fills = [
		TextBackground,
		Solid(TextBackground),
		Adaptive({ light: 0x24404b, dark: 0xF0F0F0 }),
		Material(HudWindow),
		MaterialBehindWindow(Sidebar),
		Gradient({ colors: [Blue, Adaptive({ light: 0x24404b, dark: 0xF0F0F0 }), Clear] }),
		Gradient({ colors: [], direction: ToTopTrailing }),
	]
	fills.map(Look.fill_word)
		== [
			"text-background",
			"text-background",
			"adaptive:24404b:f0f0f0",
			"material:hud-window",
			"material-behind-window:sidebar",
			"gradient:to-bottom:blue,adaptive:24404b:f0f0f0,clear",
			"gradient:to-top-trailing:",
		]
}

## A text can't add a mark of its own, whatever is in it.
expect {
	plain : Mark
	plain = Text({ text: "Two  words", at: { x: 1, y: 2.5 } })
	hostile : Mark
	hostile = Text({ text: "é\nsave\t\r", at: { x: 0, y: 0 }, color: Red, size: 9, weight: Bold, digits: Monospaced, anchor: BottomRight, max_width: AtMost(40) })
	rooms : List(Mark)
	rooms = [-3, 0.0 / 0, 0, 2e7].map(|width| Text({ text: "", at: { x: 0, y: 0 }, max_width: AtMost(width) }))
	empty : Mark
	empty = Text({ text: "", at: { x: 0, y: 0 } })
	Look.scene_text([plain, hostile, empty]) == "text 1 2.5 11 any regular proportional center label Two  words\ntext 0 0 9 40 bold monospaced-digits bottom-right red é save  \ntext 0 0 11 any regular proportional center label "
		and Look.scene_text(rooms).split_on("\n").map(|line| line.split_on(" ").get(4)) == [Ok("0"), Ok("0"), Ok("0"), Ok("1000000")]
}

## A scene's marks in their grammar.
expect {
	scene : List(Mark)
	scene = [
		Fill(Rect({ x: 10, y: 20, width: 30.5, height: 40 }), Red),
		Save,
		Translate(Source({ source: "synthetic.level", scale: 200, offset: 10 }), Value(0)),
		Scale(Element({ source: "audio.bands", index: 3, scale: 0.5, offset: 1 }), Value(1)),
		Opacity(Value(0.5)),
		Stroke(Polyline([{ x: 0, y: 0 }, { x: 4, y: 2 }]), { color: Adaptive({ light: 0x112233, dark: 0xffffff }), width: Value(2) }),
		Restore,
		Fill(Path([MoveTo({ x: 0, y: 0 }), LineTo({ x: 1, y: 0 }), Close]), Green),
		Stroke(Wave({ source: "synthetic.wave", area: { x: 0, y: 0, width: 100, height: 50 }, low: -1, high: 1 }), { color: Green, width: Value(1.5) }),
		Fill(Bars({ source: "audio.bands", area: { x: 0, y: 0, width: 240, height: 60 }, low: 0, high: 1, gap: 2 }), Orange),
		Stroke(Ring({ source: "audio.waveform", x: 50, y: 50, radius: 20, depth: 8, low: -1, high: 1 }), { color: Yellow, width: Source({ source: "synthetic.level", scale: 4, offset: 1 }) }),
		Matrix({ a: 1, b: 0, c: 0, d: 1, tx: 3, ty: 4 }),
		Stroke(Polygon([]), { color: Blue, width: Value(1) }),
		Stroke(Lissajous({ across: "audio.left", down: "audio.right", area: { x: 0, y: 0, width: 200, height: 200 }, low: -1, high: 1 }), { color: Green, width: Value(1) }),
	]
	actual = Look.scene_text(scene)
	expected =
		\\fill red rect 10 20 30.5 40
		\\save
		\\translate @synthetic.level:200:10 0
		\\scale @audio.bands[3]:0.5:1 1
		\\opacity 0.5
		\\stroke adaptive:112233:ffffff 2 line 2 0 0 4 2
		\\restore
		\\fill green path 3 M 0 0 L 1 0 Z
		\\stroke green 1.5 wave synthetic.wave 0 0 100 50 -1 1
		\\fill orange bars audio.bands 0 0 240 60 0 1 2
		\\stroke yellow @synthetic.level:4:1 ring audio.waveform 50 50 20 8 -1 1
		\\matrix 1 0 0 1 3 4
		\\stroke blue 1 polygon 0
		\\stroke green 1 lissajous audio.left audio.right 0 0 200 200 -1 1
	actual == expected
}

## A surface's space, pacing and trail in their grammar.
expect {
	actual = "${Look.space_word(Points)}|${Look.space_word(Fit({ x: -10, y: 2.5, width: 400, height: 300 }))}|${Look.pacing_word(Display)}|${Look.pacing_word(Ambient)}|${Look.trail_word(NoTrail)}|${Look.trail_word(Trail({ half_life_ms: 300, zoom: 1.25, turn: 0, shift: { x: 100, y: -2 } }))}"
	actual == "points|fit -10 2.5 400 300|display|ambient|none|trail 300 1.25 0 100 -2"
}

## A surface's shaders in their attributes, and its status read back.
expect {
	shader : Shader
	shader = Shaders({ warp: Stage("float4 warp(Frame f, Params p) { return sample(f, f.uv); }"), params: [("zoom", Value(1.5)), ("push", Source({ source: "audio.bass", scale: 0.2, offset: 1 }))] })
	attrs = (Look.shader_source(shader, Warp), Look.shader_source(shader, Composite), Look.shader_params_text(shader), Look.shader_params_text(NoShader))
	statuses = ["none", "running", "fallback", "failed\nwarp 3 12 use of undeclared identifier 'x'\ncomposite 0 0 too long"].map(Look.shader_status)
	attrs == ("float4 warp(Frame f, Params p) { return sample(f, f.uv); }", "", "zoom 1.5\npush @audio.bass:0.2:1", "")
		and statuses
			== [
				NoShader,
				Running,
				Fallback,
				Failed([{ stage: Warp, line: 3, column: 12, message: "use of undeclared identifier 'x'" }, { stage: Composite, line: 0, column: 0, message: "too long" }]),
			]
}

## Every `Length` reaches the host in its grammar.
expect {
	cases : List(Length)
	cases = [Auto, Fill, FillAtLeast(240), FillAtMost(520), Fixed(36), AtLeast(220), AtMost(400), Between({ min: 80, max: 200 })]
	actual = Str.join_with(cases.map(Look.length_word), "\n")
	expected =
		\\auto
		\\fill
		\\fill-at-least:240
		\\fill-at-most:520
		\\fixed:36
		\\at-least:220
		\\at-most:400
		\\between:80:200
	actual == expected
}

## Insets expand to four numbers: top, leading, bottom, trailing.
expect {
	cases : List(Insets)
	cases = [Zero, All(12), Axes({ horizontal: 8, vertical: 2 }), Each({ top: 4 }), Each({ leading: 1, trailing: 3 })]
	actual = Str.join_with(cases.map(Look.insets_word), "\n")
	expected =
		\\0 0 0 0
		\\12 12 12 12
		\\2 8 2 8
		\\4 0 0 0
		\\0 1 0 3
	actual == expected
}

## Colours: semantic words, and adaptive pairs as six hex digits each.
expect {
	cases : List(Color)
	cases = [Label, SecondaryLabel, SelectedContentBackground, Red, Clear, Adaptive({ light: 0x24404b, dark: 0xF0F0F0 }), Adaptive({ light: 0, dark: 0x0a0b0c })]
	actual = Str.join_with(cases.map(Look.color_word), "\n")
	expected =
		\\label
		\\secondary-label
		\\selected-content-background
		\\red
		\\clear
		\\adaptive:24404b:f0f0f0
		\\adaptive:000000:0a0b0c
	actual == expected
}

## Text styles, sizes, borders and icons in their grammar.
expect {
	actual =
		\\${Look.text_style_word(LargeTitle)} ${Look.text_style_word(Caption2)} ${Look.text_style_word(Title1)}
		\\${Look.font_size_word(Standard)} ${Look.font_size_word(Fixed(36))}
		\\${Look.overflow_word(WrapUpTo(2))} ${Look.overflow_word(TruncateMiddle)}
		\\${Look.border_word(NoBorder)} ${Look.border_word(Line({ color: Separator, width: 1 }))} ${Look.border_word(Dashed({ color: Accent, width: 2 }))}
		\\${Look.icon_word(NoIcon)} ${Look.icon_word(Symbol("trash"))}
		\\${Look.distribution_word(FillEqually)} ${Look.vertical_align_word(FirstBaseline)} ${Look.bezel_word(AccessoryBar)}
	expected =
		\\large-title caption2 title1
		\\standard 36
		\\wrap:2 truncate-middle
		\\none line:1:separator dashed:2:accent
		\\none symbol:trash
		\\fill-equally first-baseline accessory-bar
	actual == expected
}

## Windows SceneHost wire encoders: Padding, Width, SizeSpec Fill->100%, StackProps, asset-ref:, file filters, and window bounds.
expect {
	pad_num : Look.Padding
	pad_num = 16
	pad_axes : Look.Padding
	pad_axes = Axes({ x: 20, y: 8 })
	pad_edges : Look.Padding
	pad_edges = Edges({ top: 4, right: 8, bottom: 12, left: 16 })
	w_num : Look.Width
	w_num = 300
	stack = Look.stack_attrs("row", { spacing: 12, padding: 8, stack_below: 640, align: Center, justify: SpaceBetween })
	stack_tid = Look.stack_attrs("column", { test_id: "stack-id" })
	panel_plain = Look.panel_attrs({})
	panel_tid = Look.panel_attrs({ test_id: "panel-id" })
	pad_num == Uniform(16)
		and pad_num == Axes({ x: 16, y: 16 })
		and Look.padding_word(pad_num) == "16"
		and Look.padding_word(pad_axes) == "8,20,8,20"
		and Look.padding_word(pad_edges) == "4,8,12,16"
		and w_num == Fixed(300)
		and Look.size_spec_word(Fill) == "100%"
		and Look.size_spec_word(Natural) == "natural"
		and Look.control_height_word(Fill) == "100%"
		and Look.asset("glow.cso") == "asset-ref:glow.cso"
		and stack.contains(("layout-gap", "12"))
		and stack.contains(("layout-pad", "8"))
		and stack.contains(("layout-align", "center"))
		and stack.contains(("layout-justify", "space-between"))
		and stack.contains(("layout-stack-below", "640"))
		and stack.contains(("layout-w", "100%"))
		and !stack.any(|(k, _)| k == "data-testid")
		and stack_tid.contains(("data-testid", "stack-id"))
		and !panel_plain.any(|(k, _)| k == "data-testid")
		and panel_tid.contains(("data-testid", "panel-id"))
		and Look.appearance_word({}) == "system;system;system;system;system;system;system;standard"
		and Look.backdrop_word(ShaderBackdrop({ shader: "glow.cso", parameters: [{ name: "hue", value: 0.5 }] })) == "shader\nglow.cso\nhue=0.5"
		and Look.decode_window_placement("-1200,80,1024,720,maximized,144") == Ok({ x: -1200, y: 80, width: 1024, height: 720, mode: Maximized, dpi: 144 })
		and Look.encode_file_filters([{ label: "Spreadsheets\t(Excel)\n", extensions: [".xlsx", "xls"] }]) == "Spreadsheets (Excel)\txlsx,xls"
		and Look.win_window_bounds_word(Constrained({ width: Dip(0), height: Dip(99999) })) == "1,16384"
		and Look.win_window_title_word(AppTitle) == "app"
		and Look.win_window_title_word(Title("app")) == "text:app"
}

## `panel_attrs` and `*_prim_attrs` emit `SceneHost`-valid `@token` names and layout attributes matching `FluentLayout`/`FluentControls`.
expect {
	shader_panel = Look.panel_attrs({
		surface: ShaderSurface({ shader: "glow.cso", parameters: [{ name: "hue", value: 0.5 }] }),
		border: Subtle,
		width: Fixed(240),
		height: Fill,
	})
	accent_panel = Look.panel_attrs({ surface: AccentTint, border: Outline, width: Fill })
	btn_acc = Look.button_prim_attrs({ emphasis: Accent, enabled: Bool.True, icon: NoIcon, width: Natural, focusable: Bool.True, enter_action: Standard, label: "Save" })
	btn_crit = Look.button_prim_attrs({ emphasis: Critical, enabled: Bool.True, icon: NoIcon, width: Natural, focusable: Bool.True, enter_action: Standard, label: "Delete" })
	chk = Look.checkbox_prim_attrs({ checked: Bool.True, enabled: Bool.True, label: "Agree", width: Natural })
	tog = Look.toggle_switch_prim_attrs({ on: Bool.False, enabled: Bool.True, label: "Dark", width: Natural })
	tf = Look.text_field_prim_attrs({ value: "a", placeholder: "b", label: "Name", enabled: Bool.True, read_only: Bool.False, width: Fill, reveal: Never })
	sl = Look.slider_prim_attrs({ value: 5, min: 0, max: 10, step: 1, label: "Vol", enabled: Bool.True, width: Fill })
	lnk = Look.link_prim_attrs({ label: "Docs", enabled: Bool.True, focusable: Bool.True })
	shader_panel.contains(("spec-kind", "panel"))
		and shader_panel.contains(("layout-dir", "column"))
		and shader_panel.contains(("layout-align", "stretch"))
		and shader_panel.contains(("fill", "@card.default"))
		and shader_panel.contains(("border-color", "@stroke.card.default"))
		and shader_panel.contains(("backdrop", "shader\nglow.cso\nhue=0.5"))
		and shader_panel.contains(("layout-shrink", "0"))
		and shader_panel.contains(("layout-grow", "1"))
		and accent_panel.contains(("fill", "@badge.accent.fill"))
		and accent_panel.contains(("border-color", "@stroke.surface"))
		and !accent_panel.any(|(k, _)| k == "layout-shrink")
		and btn_acc.contains(("fill", "@accent.default"))
		and btn_acc.contains(("focus-border-color", "@stroke.focus.outer"))
		and btn_crit.contains(("fill", "@critical.default"))
		and chk.contains(("fill", "@accent.default"))
		and chk.contains(("border-color", "@stroke.control.default"))
		and tog.contains(("fill", "@control.default"))
		and tf.contains(("fill", "@field.rest.fill"))
		and tf.contains(("focus-border-color", "@field.focused.border"))
		and sl.contains(("fill", "@slider.track"))
		and lnk.contains(("hover-fill", "@subtle.secondary"))
		and lnk.contains(("focus-border-color", "@stroke.focus.outer"))
}

## `encode_code_spans` skips Plain/empty/out-of-bounds spans, clamps length, and resolves theme colors.
expect {
	light = Fluent.default_light
	dark = Fluent.default_dark
	sample = "let x = 42"
	spans : List(Look.CodeSpan)
	spans = [
		{ start: 0, len: 3, token: Keyword },
		{ start: 3, len: 1, token: Plain },
		{ start: 6, len: 0, token: Operator },
		{ start: 8, len: 99, token: NumberLit },
		{ start: 50, len: 2, token: ErrorToken },
	]
	encoded_light = Look.encode_code_spans(sample, spans, light)
	encoded_dark = Look.encode_code_spans(sample, spans, dark)
	kw_l = Fluent.format_rgba(Look.code_token_color(Keyword, light))
	num_l = Fluent.format_rgba(Look.code_token_color(NumberLit, light))
	kw_d = Fluent.format_rgba(Look.code_token_color(Keyword, dark))
	num_d = Fluent.format_rgba(Look.code_token_color(NumberLit, dark))
	encoded_light == "0,3,${kw_l};8,2,${num_l}"
		and encoded_dark == "0,3,${kw_d};8,2,${num_d}"
		and encoded_light != encoded_dark
		and Look.encode_code_spans("", spans, light) == ""
		and Look.encode_code_spans(sample, [], light) == ""
}

## Non-comment syntax-highlighting token colors maintain >= 4.5:1 contrast on both light and dark field surfaces.
expect {
	light = Fluent.default_light
	dark = Fluent.default_dark
	light_bg = Fluent.blend_over(light.field.focused.fill, light.card)
	dark_bg = Fluent.blend_over(dark.field.focused.fill, dark.card)
	checked : List(Look.CodeToken)
	checked = [Plain, Keyword, StringLit, NumberLit, TypeName, Operator, ErrorToken]
	checked.all(
		|tok|
			Fluent.contrast_on(Look.code_token_color(tok, light), light_bg) >= 4.5
				and Fluent.contrast_on(Look.code_token_color(tok, dark), dark_bg) >= 4.5,
	)
}
