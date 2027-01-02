import Effect
import Program
import Signals exposing [Attr, Elem, Handler, HandlerOf, Signal]
import FileInternal
import Geometry
import ServiceWire
import SystemFacts

## Platform-private typed builders and wire codecs for the composable UI
## primitive elements (`prim-box`, `prim-text`, `prim-shape`, `prim-scroll`,
## `prim-text-edit`, `prim-image`).
Primitive := [].{

	## Straight-alpha sRGB color (`#RRGGBBAA` on the wire).
	Rgba : SystemFacts.Rgba

	## Flex/stack child flow direction (`layout-dir`).
	Direction : [Row, Column, Stack]

	## Cross-axis alignment (`layout-align`).
	Align : [Start, Center, End, Stretch]

	## Per-child cross-axis alignment override (`layout-align-self`).
	AlignSelf : [Auto, Start, Center, End, Stretch]

	## Main-axis distribution (`layout-justify`).
	Justify : [Start, Center, End, Between]

	## Dimension sizing token (`auto`, `<px>`, or `<pct>%`).
	Dim : [Auto, Px(F32), Pct(F32)]

	## Four-edge DIP scalar values (`t,r,b,l`).
	Edges := { top : F32 ?? 0.0, right : F32 ?? 0.0, bottom : F32 ?? 0.0, left : F32 ?? 0.0 }.{
		is_eq : _
	}

	## Four-edge inset dimensions (`t,r,b,l`; `Auto` encodes as empty).
	Insets := { top : Dim ?? Auto, right : Dim ?? Auto, bottom : Dim ?? Auto, left : Dim ?? Auto }.{
		is_eq : _
	}

	## Positioning mode (`layout-pos`).
	Position : [Relative, Absolute]

	## Minimum track sizing function inside `MinMax`.
	GridTrackMin : [MinPx(F32), MinPct(F32), MinAuto, MinContent, MaxContent]

	## Maximum track sizing function inside `MinMax`.
	GridTrackMax : [MaxPx(F32), MaxPct(F32), MaxFr(F32), MaxAuto, MinContent, MaxContent, FitContentPx(F32)]

	## Track sizing function valid inside `repeat(...)`.
	GridTrackSimple : [SimplePx(F32), SimplePct(F32), SimpleFr(F32), SimpleAuto, SimpleMinMax(GridTrackMin, GridTrackMax)]

	## One track sizing function in a CSS Grid template (`layout-grid-tracks` / `layout-grid-row-tracks`).
	GridTrack : [
		Px(F32),
		Pct(F32),
		Fr(F32),
		Auto,
		MinContent,
		MaxContent,
		MinMax(GridTrackMin, GridTrackMax),
		RepeatFixed(U16, GridTrackSimple),
		RepeatAutoFill(GridTrackSimple),
		RepeatAutoFit(GridTrackSimple),
	]

	## Optional 1-based explicit grid line placement (`layout-grid-col-start` / `layout-grid-row-start`).
	GridLine : [AutoPlace, Line(U16)]

	## Sticky pinning edges within the nearest enclosing `prim-scroll` (`layout-sticky`).
	StickyEdge : [
		NotSticky,
		StickyTop,
		StickyBottom,
		StickyLeft,
		StickyRight,
		StickyTopLeft,
		StickyTopRight,
		StickyBottomLeft,
		StickyBottomRight,
	]

	## Layout properties shared by all `prim-*` elements.
	Layout := {
		dir : Direction ?? Column,
		gap : F32 ?? 0.0,
		pad : Edges ?? Edges.{ top: 0.0, right: 0.0, bottom: 0.0, left: 0.0 },
		layout_margin : Edges ?? Edges.{ top: 0.0, right: 0.0, bottom: 0.0, left: 0.0 },
		align : Align ?? Stretch,
		align_self : AlignSelf ?? Auto,
		fill_w : Bool ?? Bool.False,
		justify : Justify ?? Start,
		grow : F32 ?? 0.0,
		shrink : F32 ?? 1.0,
		w : Dim ?? Auto,
		h : Dim ?? Auto,
		min_w : Dim ?? Auto,
		min_h : Dim ?? Auto,
		max_w : Dim ?? Auto,
		max_h : Dim ?? Auto,
		pos : Position ?? Relative,
		inset : Insets ?? Insets.{ top: Auto, right: Auto, bottom: Auto, left: Auto },
		wrap : Bool ?? Bool.False,
		stack_below : F32 ?? 0.0,
		grid_tracks : List(GridTrack) ?? [],
		grid_row_tracks : List(GridTrack) ?? [],
		grid_col_start : GridLine ?? AutoPlace,
		grid_col_span : U16 ?? 1,
		grid_row_start : GridLine ?? AutoPlace,
		grid_row_span : U16 ?? 1,
		sticky : StickyEdge ?? NotSticky,
		row_gap : F32 ?? 0.0,
		col_gap : F32 ?? 0.0,

		## Density metric `@token` override for `layout-gap` (e.g. `"@space.gap"`).
		gap_token : Str ?? "",

		## Density metric `@token` override for `layout-pad` (e.g. `"@space.pad-y,@space.pad-x"` or `"@space.card-pad"`).
		pad_token : Str ?? "",

		## Density metric `@token` override for `layout-min-h` when `min_h == Auto` (e.g. `"@size.control-h"`).
		min_h_token : Str ?? "",

		## Density metric `@token` override for `layout-h` when `h == Auto` (e.g. `"@size.control-h"`).
		h_token : Str ?? "",

		## Density metric `@token` override for `layout-w` when `w == Auto` (e.g. `"@size.icon"`).
		w_token : Str ?? "",
	}.{
		is_eq : _
	}

	## Uniform or per-edge border thickness (`border-width`).
	BorderWidth : [Uniform(F32), PerEdge(Edges)]

	## Pointer cursor shape (`cursor`).
	Cursor : [Default, Pointer, Text, EwResize, NsResize]

	## Transition easing curve.
	Ease : [Linear, EaseIn, EaseOut, EaseInOut]

	## Property animation transition (`<prop>:<ms>:<ease>[:loop]`). `Loop`
	## (`transform` only) repeats forever from the identity transform to the
	## node's `transform`, so `rotate_deg: 360.0` spins seamlessly.
	Transition := {
		prop : Str,
		duration_ms : U32,
		ease : Ease ?? EaseOut,
		repeat : [Once, Loop] ?? Once,
	}.{
		is_eq : _
	}

	## Post-layout 2D transform (`transform`): translate, rotate (degrees)
	## and scale about an origin given in percent of the node's layout box.
	Transform2D := {
		tx : F32 ?? 0.0,
		ty : F32 ?? 0.0,
		rotate_deg : F32 ?? 0.0,
		sx : F32 ?? 1.0,
		sy : F32 ?? 1.0,
		origin_x_pct : F32 ?? 50.0,
		origin_y_pct : F32 ?? 50.0,
	}.{
		is_eq : _
	}

	## Visual paint properties for `prim-box` and `prim-shape`.
	Paint := {
		fill : [NoFill, Color(Rgba)] ?? NoFill,
		border_color : [NoBorder, Color(Rgba)] ?? NoBorder,
		border_width : BorderWidth ?? Uniform(0.0),
		radius : F32 ?? 0.0,
		opacity : F32 ?? 1.0,
		scale : F32 ?? 1.0,
		clip : Bool ?? Bool.False,
		cursor : Cursor ?? Default,
		transitions : List(Transition) ?? [],
		transform : Transform2D ?? Transform2D.{ tx: 0.0, ty: 0.0, rotate_deg: 0.0, sx: 1.0, sy: 1.0, origin_x_pct: 50.0, origin_y_pct: 50.0 },

		## A gradient replaces `fill` while it is set (`fill` attribute).
		gradient : [NoGradient, Gradient(Gradient)] ?? NoGradient,

		## Semantic token or `#RRGGBBAA` override for `fill` when `fill == NoFill` and `gradient == NoGradient`.
		fill_token : Str ?? "",

		## Semantic token or `#RRGGBBAA` override for `border-color` when `border_color == NoBorder`.
		border_token : Str ?? "",

		## Host-driven state-paint tokens/colors (`@token.name` or `#RRGGBBAA`),
		## emitted statically by `static_paint_attrs` when non-empty.
		hover_fill : Str ?? "",
		pressed_fill : Str ?? "",
		disabled_fill : Str ?? "",
		focus_fill : Str ?? "",
		hover_border : Str ?? "",
		pressed_border : Str ?? "",
		disabled_border : Str ?? "",
		focus_border : Str ?? "",
		hover_color : Str ?? "",
		pressed_color : Str ?? "",
		disabled_color : Str ?? "",
		focus_color : Str ?? "",
	}.{
		is_eq : _
	}

	## One colour stop of a [Gradient]; `offset` runs from `0` to `1`.
	## `color` may be a literal `Color(Rgba)` or a host-resolved `Token(Str)`
	## (such as `Token("@viz.1*0.35")`).
	GradientStop : { color : MarkColor, offset : F32 }

	## Construct a literal RGBA [GradientStop].
	color_stop : Rgba, F32 -> GradientStop
	color_stop = |color, offset| { color: Color(color), offset }

	## Construct a host-resolved token [GradientStop] (e.g. `"@viz.1*0.35"`).
	token_stop : Str, F32 -> GradientStop
	token_stop = |token, offset| { color: Token(token), offset }

	## A gradient fill. Positions are fractions of the painted bounds (a
	## box's border box, or each mark's bounds on a layer): `0,0` is the
	## top-left corner and `1,1` the bottom-right. `Linear` runs through the
	## bounds' centre at `angle_deg` (`0` left to right, `90` top to bottom)
	## and spans the bounds along that line. `Radial` centres at (`cx`, `cy`)
	## with radius `r` as a fraction of the larger side. Stops paint in list
	## order.
	Gradient : [
		Linear({ angle_deg : F32, stops : List(GradientStop) }),
		Radial({ cx : F32, cy : F32, r : F32, stops : List(GradientStop) }),
	]

	## Horizontal text alignment (`text-align`).
	TextAlign : [Start, Center, End]

	## Line wrapping and truncation policy (`text-wrap`).
	TextWrap : [Wrap, NoWrap, Ellipsis]

	## Font slant (`text-italic`).
	FontSlant : [Normal, Italic]

	## Digit width alignment (`text-tabular`).
	Numerals : [Proportional, Tabular]

	## Text rendering properties for `prim-text`.
	TextPaint := {
		font_family : Str ?? "Segoe UI Variable Text",
		font_size : F32 ?? 14.0,
		font_weight : U16 ?? 400,
		color : Rgba ?? SystemFacts.rgb(0x1A, 0x1A, 0x1A),
		align : TextAlign ?? Start,
		wrap : TextWrap ?? Wrap,
		line_height : F32 ?? 0.0,
		slant : FontSlant ?? Normal,
		numerals : Numerals ?? Proportional,

		## Host-resolved semantic typography preset (`text-style`, e.g. `"body"`,
		## `"caption"`, `"heading"`, `"title"`, `"monospace"`, `"body-strong"`,
		## `"subtitle"`, `"badge"`). Default `font_family`, `font_size`, and
		## `font_weight` are omitted in static encoding unless overridden.
		text_style : Str ?? "",

		## Host-resolved semantic foreground tone (`text-tone`, e.g. `"primary"`,
		## `"secondary"`, `"accent"`, `"critical"`, `"success"`, `"warning"`,
		## `"on-accent"`). Default `color` is omitted in static encoding when set.
		text_tone : Str ?? "",

		## Semantic token or `#RRGGBBAA` override for `color` (`"@..."`).
		color_token : Str ?? "",

		## Host-driven state foreground tokens/colors (`@token.name` or `#RRGGBBAA`),
		## emitted statically by `static_text_paint_attrs` when non-empty.
		hover_color : Str ?? "",
		pressed_color : Str ?? "",
		disabled_color : Str ?? "",
		focus_color : Str ?? "",
	}.{
		is_eq : _
	}

	## One normalized bar (`0..1` coordinates) in a `shape-bars` vector chart.
	ShapeBar := {
		x : F32,
		y : F32,
		w : F32,
		h : F32,
		r : F32,
		color : Rgba,
	}.{
		is_eq : _
	}

	## Vector geometry rendered by `prim-shape`.
	ShapeKind : [Path(Str), Bars(List(ShapeBar)), Circle]

	## Stroke corner join (`stroke-join`).
	StrokeJoin : [Miter, Round, Bevel]

	## Stroke end cap (`stroke-cap`).
	StrokeCap : [Butt, Round, Square]

	## Path fill rule (`fill-rule`), shared by painting and hit-testing.
	FillRule : [NonZero, EvenOdd]

	## Whether stroke width follows the node's transforms (`World`) or stays
	## a constant DIP width on screen (`Screen`) (`stroke-scaling`).
	StrokeScaling : [World, Screen]

	## Explicit pointer hit policy (`pick`, SVG `pointer-events` semantics).
	PickMode : [NotPickable, PickFill, PickStroke, PickBounds, PickVisiblePainted]

	## Vector geometry and stroke/fill paint properties for `prim-shape`.
	ShapePaint := {
		kind : ShapeKind,
		fill : [NoFill, Color(Rgba)] ?? NoFill,
		stroke_color : [NoStroke, Color(Rgba)] ?? NoStroke,
		stroke_width : F32 ?? 0.0,
		stroke_join : StrokeJoin ?? Round,
		stroke_cap : StrokeCap ?? Round,
		dash : List(F32) ?? [],
		dash_offset : F32 ?? 0.0,
		fill_rule : FillRule ?? NonZero,
		stroke_scaling : StrokeScaling ?? World,
		opacity : F32 ?? 1.0,
		scale : F32 ?? 1.0,
		cursor : Cursor ?? Default,
		transitions : List(Transition) ?? [],
		transform : Transform2D ?? Transform2D.{ tx: 0.0, ty: 0.0, rotate_deg: 0.0, sx: 1.0, sy: 1.0, origin_x_pct: 50.0, origin_y_pct: 50.0 },

		## Semantic token or `#RRGGBBAA` override for `fill` when `fill == NoFill`.
		fill_token : Str ?? "",

		## Semantic token or `#RRGGBBAA` override for `stroke-color` when `stroke_color == NoStroke`.
		stroke_token : Str ?? "",

		## Host-driven state-paint tokens/colors (`@token.name` or `#RRGGBBAA`),
		## emitted statically by `static_shape_paint_attrs` when non-empty.
		hover_fill : Str ?? "",
		pressed_fill : Str ?? "",
		disabled_fill : Str ?? "",
		focus_fill : Str ?? "",
	}.{
		is_eq : _
	}

	## Scrollable axis for `prim-scroll`.
	ScrollAxis : [Y, X, Both]

	## Input masking mode for `prim-text-edit`.
	TextEditMode : [Plain, Password]

	## Accessibility role (`a11y-role`).
	Role : [
		Status,
		Button,
		Link,
		CheckBox,
		Radio,
		Slider,
		TextInput,
		Group,
		Region,
		Heading,
		Progress,
		Disclosure,
		Label,
		Generic,
		Image,
		TabList,
		Tab,
		ComboBox,
		ListBox,
		ListBoxOption,
		Toolbar,
		Table,
		Grid,
		TreeGrid,
		Header,
		Row,
		Cell,
		ColumnHeader,
		RowHeader,
		Tree,
		TreeItem,
		Menu,
		MenuItem,
		Dialog,
		Tooltip,
		Splitter,
		GraphicsDocument,
		GraphicsObject,
		GraphicsSymbol,
		Figure,
		List,
		ListItem,
		RowGroup,
		MenuBar,
		Navigation,
		TabPanel,
		Alert,
		SpinButton,
	]

	## Live-region announcement politeness (`a11y-live`).
	Live : [Off, Polite, Assertive]

	## Tri-state checked value (`a11y-checked`).
	CheckedState : [Unchecked, Checked, Mixed]

	## Supported UIA/a11y actions (`a11y-actions`).
	A11yActionKind : [
		Click,
		Focus,
		SetValue,
		Increment,
		Decrement,
		Expand,
		Collapse,
		Select,
		AddToSelection,
		RemoveFromSelection,
	]

	## Accessibility attributes shared by all `prim-*` elements.
	A11y := {
		id : Str ?? "",
		role : [NoRole, Role(Role)] ?? NoRole,
		name : Str ?? "",
		description : Str ?? "",
		live : Live ?? Off,
		disabled : Bool ?? Bool.False,
		expanded : [Unset, Expanded(Bool)] ?? Unset,
		checked : [Unset, Checked(CheckedState)] ?? Unset,
		selected : [NotSelectable, Selected(Bool)] ?? NotSelectable,
		invalid : Bool ?? Bool.False,
		read_only : Bool ?? Bool.False,
		value_now : [Unset, Val(F64)] ?? Unset,
		value_min : [Unset, Val(F64)] ?? Unset,
		value_max : [Unset, Val(F64)] ?? Unset,
		value_step : [Unset, Val(F64)] ?? Unset,
		value_text : Str ?? "",
		labelled_by : Str ?? "",
		described_by : Str ?? "",
		actions : List(A11yActionKind) ?? [],

		## Decorative: omit this node and its subtree from assistive technology.
		hidden : Bool ?? Bool.False,

		## Localized role name announced instead of the default.
		role_description : Str ?? "",

		## 1-based position within a set (`a11y-pos-in-set`).
		pos_in_set : [Unset, Pos(U64)] ?? Unset,

		## Total number of items in the set (`a11y-set-size`).
		set_size : [Unset, Size(U64)] ?? Unset,

		## Marks a major desktop landmark region for `F6` / `Shift+F6` cycling (`a11y-landmark`).
		landmark : Bool ?? Bool.False,

		## Marks a required form input (`a11y-required`).
		required : Bool ?? Bool.False,

		## Space-separated or single `a11y-id` of the currently active descendant (`a11y-active-descendant`).
		active_descendant : Str ?? "",

		## Space-separated `a11y-id` references of elements controlled by this element (`a11y-controls`).
		controls : Str ?? "",
	}.{
		is_eq : _
	}

	## Pointer capture policy (`capture-pointer`).
	CapturePointer : [NoCapture, CaptureOnPress]

	## Wheel routing policy (`wheel-policy`).
	WheelPolicy : [Default, CaptureWhenFocused]

	## Unicode scalar maximum length cap for `prim-text-edit` (`max-length`).
	MaxLength : [Unlimited, MaxChars(U32)]

	## Unicode scalar `(anchor, focus)` selection range inside `prim-text-edit`
	## (`selection-range` attr and `selection-change` event payload `<anchor>,<focus>`).
	SelectionRange := {
		anchor : U64,
		focus : U64,
	}.{
		is_eq : _
	}

	## Controlled selection range for `Primitive.static_text_edit` without an
	## unconditional signal hole.
	StaticSelectionRange(ctx) : [
		Uncontrolled,
		SelectionRange(SelectionRange),
		SelectionRangeS(Signal(ctx, [Unset, Range(SelectionRange)])),
	]

	## Decoded `wheel` event payload (`<dx>,<dy>,<mods>`).
	WheelEvent := {
		dx : F64,
		dy : F64,
		mods : KeyMods,
	}.{
		is_eq : _
	}

	## Decoded `pointer-down` / `pointer-move` / `pointer-up` payload (`x_frac,y_frac,x_dip,y_dip,button`).
	PointerEvent := {
		x_frac : F64,
		y_frac : F64,
		x_dip : F64,
		y_dip : F64,
		button : U8,
	}.{
		is_eq : _
	}

	## Keyboard modifier flags decoded from `key-down`.
	KeyMods := {
		ctrl : Bool ?? Bool.False,
		alt : Bool ?? Bool.False,
		shift : Bool ?? Bool.False,
		meta : Bool ?? Bool.False,
	}.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## Decoded `key-down` payload (`<key>|<mods>`).
	KeyEvent := {
		key : Str,
		mods : KeyMods,
	}.{
		is_eq : _
	}

	## Decoded `a11y-action` payload (`click` | `increment` | `decrement` |
	## `expand` | `collapse` | `select` | `add-to-selection` |
	## `remove-from-selection` | `set-value:<f64>`, or on a canvas
	## `mark:<layer>:<mark_id>:click` | `mark:<layer>:<mark_id>:focus`).
	A11yActionEvent : [
		Click,
		Increment,
		Decrement,
		SetValue(F64),
		Expand,
		Collapse,
		Select,
		AddToSelection,
		RemoveFromSelection,
		MarkClick({ layer : Str, mark_id : U32 }),
		MarkFocus({ layer : Str, mark_id : U32 }),
	]

	## Decoded `scroll` payload (`x,y,view_w,view_h,content_w,content_h`).
	ScrollEvent := {
		x : F64,
		y : F64,
		view_w : F64,
		view_h : F64,
		content_w : F64,
		content_h : F64,
	}.{
		is_eq : _
	}

	## Finite float parsing error for event wire payloads.
	FloatError : [InvalidFloat(Str), NonFinite(Str)]

	## Coordinate field within a [PointerEvent] wire payload.
	PointerField : [XFrac, YFrac, XDip, YDip]

	## Decoding error for `pointer-down` / `pointer-move` / `pointer-up` payloads.
	PointerDecodeError : [WrongFieldCount(U64), InvalidCoord(PointerField, FloatError), InvalidButton(Str)]

	## Decoding error for `key-down` payloads.
	KeyDecodeError : [InvalidFormat(Str), EmptyKey, UnknownModifier(Str)]

	## Decoding error for `a11y-action` payloads.
	A11yActionDecodeError : [UnknownAction(Str), InvalidSetValue(FloatError), InvalidMarkId(Str)]

	## Numeric field within a [ScrollEvent] wire payload.
	ScrollField : [X, Y, ViewW, ViewH, ContentW, ContentH]

	## Decoding error for `scroll` payloads.
	ScrollDecodeError : [WrongFieldCount(U64), InvalidField(ScrollField, FloatError)]

	## Decoding error for `selection-change` payloads (`<anchor>,<focus>`).
	SelectionDecodeError : [WrongFieldCount(U64), InvalidAnchor(Str), InvalidFocus(Str)]

	## Delta field within a [WheelEvent] wire payload.
	WheelField : [Dx, Dy]

	## Decoding error for `wheel` payloads (`<dx>,<dy>,<mods>`).
	WheelDecodeError : [WrongFieldCount(U64), InvalidDelta(WheelField, FloatError), InvalidMods([UnknownModifier(Str)])]

	## Visual policy for built-in Fluent 2 scrollbars on `prim-scroll` (`scrollbar-mode`).
	ScrollbarMode : [Overlay, Gutter, Hidden]

	## Vertical alignment when jumping to a row index via `scene_scroll` (`ServiceCommand(122)`).
	ScrollAlign : [Nearest, Start, Center, End]

	## Motion policy for programmatic scroll commands.
	ScrollBehavior : [Instant, Smooth]

	## Discrete window update emitted by a virtual `prim-scroll` (`viewport-window`).
	ViewportWindowEvent := {
		start : U64,
		count : U64,
		total : U64,
		scroll_y : F64,
		view_height : F64,
	}.{
		is_eq : _
	}

	## Field within a `viewport-window` wire payload that failed to decode.
	ViewportWindowField : [Start, Count, Total, ScrollY, ViewHeight]

	## Structured decode error for `viewport-window` wire payloads.
	ViewportWindowError : [
		WrongFieldCount(U64),
		InvalidUnsigned(ViewportWindowField, Str),
		InvalidFloat(ViewportWindowField, FloatError),
	]

	## Movement constraint for the floating drag ghost (`drag-axis`).
	DragAxis : [BothAxes, HorizontalOnly, VerticalOnly]

	## Visual representation drawn by `host-scene` while dragging (`drag-ghost`).
	DragGhost : [CloneNode, CompactPill(Str), NoGhost]

	## Discrete drop slot relative to the hovered `drop-zone`.
	DropPlacement : [Before, After, Inside]

	## Allowed drop placements on a `drop-zone` (`drop-modes`).
	DropModes : [BeforeAfter, InsideOnly, BeforeAfterInside]

	## Axis used to split a `drop-zone` into `Before` / `Inside` / `After` (`drop-axis`).
	DropAxis : [AutoAxis, VerticalSplit, HorizontalSplit]

	## Payload emitted on `drag-start`.
	DragStartEvent := { source_key : Str, channel : Str }.{
		is_eq : _
	}

	## Payload emitted on `drag-over` (discrete â€” only when target or placement changes).
	DragOverEvent := {
		source_key : Str,
		target_key : Str,
		channel : Str,
		placement : DropPlacement,
	}.{
		is_eq : _
	}

	## Payload emitted on `drop`.
	DropEvent := {
		source_key : Str,
		target_key : Str,
		channel : Str,
		placement : DropPlacement,
	}.{
		is_eq : _
	}

	## Payload emitted on `drag-end`.
	DragEndEvent := {
		source_key : Str,
		channel : Str,
		outcome : [Accepted, Cancelled],
	}.{
		is_eq : _
	}

	## Field within a drag-and-drop payload that was unexpectedly empty.
	DragDropField : [SourceKey, TargetKey, Channel]

	## Structured decode error for NUL-delimited drag-and-drop wire payloads.
	DragDropError : [
		WrongFieldCount(U64),
		EmptyField(DragDropField),
		UnknownPlacement(Str),
		UnknownOutcome(Str),
	]

	## Input attributes and event listeners shared by interactive primitives.
	Input(ctx) := {
		focusable : Signal(ctx, Bool) ?? Signals.const(Bool.False),
		capture_pointer : CapturePointer ?? NoCapture,

		## `Auto` hits painted geometry for shape paths and the layout box otherwise.
		pick : [Auto, Pick(PickMode)] ?? Auto,
		wheel_policy : WheelPolicy ?? Default,
		on_click : [NoHandler, OnClick(HandlerOf(ctx, Signals.Click)), OnClickRaw(Handler(ctx))] ?? NoHandler,
		on_pointer_down : [NoHandler, Handle(HandlerOf(ctx, Try(PointerEvent, PointerDecodeError)))] ?? NoHandler,
		on_pointer_move : [NoHandler, Handle(HandlerOf(ctx, Try(PointerEvent, PointerDecodeError)))] ?? NoHandler,
		on_pointer_up : [NoHandler, Handle(HandlerOf(ctx, Try(PointerEvent, PointerDecodeError)))] ?? NoHandler,
		on_hover_change : [NoHandler, Handle(HandlerOf(ctx, Bool))] ?? NoHandler,
		on_focus_change : [NoHandler, Handle(HandlerOf(ctx, Bool))] ?? NoHandler,
		on_key_down : [NoHandler, Handle(HandlerOf(ctx, Try(KeyEvent, KeyDecodeError)))] ?? NoHandler,
		on_key_up : [NoHandler, Handle(HandlerOf(ctx, Try(KeyEvent, KeyDecodeError)))] ?? NoHandler,
		on_wheel : [NoHandler, Handle(HandlerOf(ctx, Try(WheelEvent, WheelDecodeError)))] ?? NoHandler,
		on_a11y_action : [NoHandler, Handle(HandlerOf(ctx, Try(A11yActionEvent, A11yActionDecodeError)))] ?? NoHandler,
	}

	## Focusability for static primitives without an unconditional signal hole.
	StaticFocusable(ctx) : [NotFocusable, Focusable, FocusableS(Signal(ctx, Bool))]

	## Input attributes and event listeners for static primitives (0 signal holes by default).
	StaticInput(ctx) := {
		focusable : StaticFocusable(ctx) ?? NotFocusable,
		capture_pointer : CapturePointer ?? NoCapture,

		## `Auto` hits painted geometry for shape paths and the layout box otherwise.
		pick : [Auto, Pick(PickMode)] ?? Auto,
		wheel_policy : WheelPolicy ?? Default,
		on_click : [NoHandler, OnClick(HandlerOf(ctx, Signals.Click)), OnClickRaw(Handler(ctx))] ?? NoHandler,
		on_pointer_down : [NoHandler, Handle(HandlerOf(ctx, Try(PointerEvent, PointerDecodeError)))] ?? NoHandler,
		on_pointer_move : [NoHandler, Handle(HandlerOf(ctx, Try(PointerEvent, PointerDecodeError)))] ?? NoHandler,
		on_pointer_up : [NoHandler, Handle(HandlerOf(ctx, Try(PointerEvent, PointerDecodeError)))] ?? NoHandler,
		on_hover_change : [NoHandler, Handle(HandlerOf(ctx, Bool))] ?? NoHandler,
		on_focus_change : [NoHandler, Handle(HandlerOf(ctx, Bool))] ?? NoHandler,
		on_key_down : [NoHandler, Handle(HandlerOf(ctx, Try(KeyEvent, KeyDecodeError)))] ?? NoHandler,
		on_key_up : [NoHandler, Handle(HandlerOf(ctx, Try(KeyEvent, KeyDecodeError)))] ?? NoHandler,
		on_wheel : [NoHandler, Handle(HandlerOf(ctx, Try(WheelEvent, WheelDecodeError)))] ?? NoHandler,
		on_a11y_action : [NoHandler, Handle(HandlerOf(ctx, Try(A11yActionEvent, A11yActionDecodeError)))] ?? NoHandler,
	}

	## Enabled state for `Primitive.static_text_edit` without an unconditional signal hole.
	StaticEnabled(ctx) : [Enabled, Disabled, EnabledS(Signal(ctx, Bool))]

	## Helper for uniform four-edge padding/border values.
	edges_all : F32 -> Edges
	edges_all = |v| Edges.{ top: v, right: v, bottom: v, left: v }

	## Helper for symmetric horizontal/vertical padding/border values.
	edges_xy : F32, F32 -> Edges
	edges_xy = |x, y| Edges.{ top: y, right: x, bottom: y, left: x }

	## Props for `Primitive.box` (`prim-box`).
	BoxProps(ctx) := {
		layout : Signal(ctx, Layout) ?? Signals.const({}),
		paint : Signal(ctx, Paint) ?? Signals.const({}),
		a11y : Signal(ctx, A11y) ?? Signals.const({}),
		input : Input(ctx) ?? {},
		reference : Str ?? "",
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Emit a `prim-box` layout/paint container element.
	box : BoxProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	box = |props, children| {
		ref_count = if (props.reference.is_empty()) 0 else 1
		cap = ref_count + 21 + 10 + 21 + input_attr_count(props.input) + props.extra_attrs.len()
		var $attrs = List.with_capacity(cap)
		if !props.reference.is_empty() {
			$attrs = $attrs.append(Signals.ref(props.reference))
		}
		$attrs = append_layout_attrs($attrs, props.layout)
		$attrs = append_paint_attrs($attrs, props.paint)
		$attrs = append_a11y_attrs($attrs, props.a11y)
		$attrs = append_input_attrs($attrs, props.input)
		$attrs = append_all($attrs, props.extra_attrs)
		Signals.element("prim-box", $attrs, children)
	}

	## Props for `Primitive.static_box` (`prim-box` with zero-hole static attributes).
	StaticBoxProps(ctx) := {
		layout : Layout ?? {},
		paint : Paint ?? {},
		a11y : A11y ?? {},
		input : StaticInput(ctx) ?? {},
		reference : Str ?? "",
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Emit a `prim-box` with static non-default attributes (0 signal holes by default).
	static_box : StaticBoxProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	static_box = |props, children| {
		ref_cap = if (props.reference.is_empty()) 0 else 1
		layout_cap = if (props.layout == default_layout) 0 else 6
		paint_cap = if (props.paint == default_paint) 0 else 6
		a11y_cap = if (props.a11y == default_a11y) 0 else 4
		cap = ref_cap + layout_cap + paint_cap + a11y_cap + static_input_attr_count(props.input) + props.extra_attrs.len()
		var $attrs = List.with_capacity(cap)
		if !props.reference.is_empty() {
			$attrs = $attrs.append(Signals.ref(props.reference))
		}
		$attrs = append_static_layout_attrs($attrs, props.layout)
		$attrs = append_static_paint_attrs($attrs, props.paint)
		$attrs = append_static_a11y_attrs($attrs, props.a11y)
		$attrs = append_static_input_attrs($attrs, props.input)
		$attrs = append_all($attrs, props.extra_attrs)
		Signals.element("prim-box", $attrs, children)
	}

	## Props for `Primitive.text` (`prim-text`).
	TextProps(ctx) := {
		layout : Signal(ctx, Layout) ?? Signals.const({}),
		style : Signal(ctx, TextPaint) ?? Signals.const({}),
		a11y : Signal(ctx, A11y) ?? Signals.const({}),
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Emit a `prim-text` text rendering element.
	text : Signal(ctx, Str), TextProps(ctx) -> Elem(ctx)
	text = |content, props| {
		cap = 21 + 9 + 21 + props.extra_attrs.len()
		var $attrs = List.with_capacity(cap)
		$attrs = append_layout_attrs($attrs, props.layout)
		$attrs = append_text_paint_attrs($attrs, props.style)
		$attrs = append_a11y_attrs($attrs, props.a11y)
		$attrs = append_all($attrs, props.extra_attrs)
		Signals.element("prim-text", $attrs, [Signals.text_s(content)])
	}

	## Props for `Primitive.static_text` and `Primitive.static_text_literal` (`prim-text`).
	StaticTextProps(ctx) := {
		layout : Layout ?? {},
		style : TextPaint ?? {},
		a11y : A11y ?? {},
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Emit a single flat `prim-text` with static non-default attributes and a reactive text node.
	static_text : Signal(ctx, Str), StaticTextProps(ctx) -> Elem(ctx)
	static_text = |content, props| {
		layout_cap = if (props.layout == default_layout) 0 else 4
		a11y_cap = if (props.a11y == default_a11y) 0 else 3
		cap = layout_cap + 4 + a11y_cap + props.extra_attrs.len()
		var $attrs = List.with_capacity(cap)
		$attrs = append_static_layout_attrs($attrs, props.layout)
		$attrs = append_static_text_paint_attrs($attrs, props.style)
		$attrs = append_static_a11y_attrs($attrs, props.a11y)
		$attrs = append_all($attrs, props.extra_attrs)
		Signals.element("prim-text", $attrs, [Signals.text_s(content)])
	}

	## Emit a single flat `prim-text` with static non-default attributes and a literal text node (0 signal holes).
	static_text_literal : Str, StaticTextProps(ctx) -> Elem(ctx)
	static_text_literal = |content, props| {
		layout_cap = if (props.layout == default_layout) 0 else 4
		a11y_cap = if (props.a11y == default_a11y) 0 else 3
		cap = layout_cap + 4 + a11y_cap + props.extra_attrs.len()
		var $attrs = List.with_capacity(cap)
		$attrs = append_static_layout_attrs($attrs, props.layout)
		$attrs = append_static_text_paint_attrs($attrs, props.style)
		$attrs = append_static_a11y_attrs($attrs, props.a11y)
		$attrs = append_all($attrs, props.extra_attrs)
		Signals.element("prim-text", $attrs, [Signals.text(content)])
	}

	## Props for `Primitive.shape` (`prim-shape`).
	ShapeProps(ctx) := {
		layout : Signal(ctx, Layout) ?? Signals.const({}),
		shape : Signal(ctx, ShapePaint),
		a11y : Signal(ctx, A11y) ?? Signals.const({}),
		input : Input(ctx) ?? {},
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Emit a `prim-shape` vector geometry element (`path`, `bars`, or `circle`).
	shape : ShapeProps(ctx) -> Elem(ctx)
	shape = |props| {
		cap = 21 + 16 + 21 + input_attr_count(props.input) + props.extra_attrs.len()
		var $attrs = List.with_capacity(cap)
		$attrs = append_layout_attrs($attrs, props.layout)
		$attrs = append_shape_paint_attrs($attrs, props.shape)
		$attrs = append_a11y_attrs($attrs, props.a11y)
		$attrs = append_input_attrs($attrs, props.input)
		$attrs = append_all($attrs, props.extra_attrs)
		Signals.element("prim-shape", $attrs, [])
	}

	## Props for `Primitive.static_shape` (`prim-shape` with zero-hole static attributes).
	StaticShapeProps(ctx) := {
		layout : Layout ?? {},
		shape : ShapePaint,
		a11y : A11y ?? {},
		input : StaticInput(ctx) ?? {},
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Emit a `prim-shape` with static non-default attributes (0 signal holes by default).
	static_shape : StaticShapeProps(ctx) -> Elem(ctx)
	static_shape = |props| {
		layout_cap = if (props.layout == default_layout) 0 else 4
		a11y_cap = if (props.a11y == default_a11y) 0 else 3
		cap = layout_cap + 6 + a11y_cap + static_input_attr_count(props.input) + props.extra_attrs.len()
		var $attrs = List.with_capacity(cap)
		$attrs = append_static_layout_attrs($attrs, props.layout)
		$attrs = append_static_shape_paint_attrs($attrs, props.shape)
		$attrs = append_static_a11y_attrs($attrs, props.a11y)
		$attrs = append_static_input_attrs($attrs, props.input)
		$attrs = append_all($attrs, props.extra_attrs)
		Signals.element("prim-shape", $attrs, [])
	}

	## Props for `Primitive.scroll` (`prim-scroll`).
	ScrollProps(ctx) := {
		axis : ScrollAxis ?? Y,
		layout : Signal(ctx, Layout) ?? Signals.const({}),
		paint : Signal(ctx, Paint) ?? Signals.const({}),
		a11y : Signal(ctx, A11y) ?? Signals.const({}),
		on_scroll : [NoHandler, Handle(HandlerOf(ctx, Try(ScrollEvent, ScrollDecodeError)))] ?? NoHandler,
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Emit a `prim-scroll` scrollable viewport element.
	scroll : ScrollProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	scroll = |props, children| {
		scroll_count = match props.on_scroll {
			NoHandler => 0
			Handle(_) => 1
		}
		cap = 1 + 21 + 10 + 21 + scroll_count + props.extra_attrs.len()
		var $attrs = List.with_capacity(cap)
		$attrs = $attrs.append(Signals.attr("scroll-axis", encode_scroll_axis(props.axis)))
		$attrs = append_layout_attrs($attrs, props.layout)
		$attrs = append_paint_attrs($attrs, props.paint)
		$attrs = append_a11y_attrs($attrs, props.a11y)
		match props.on_scroll {
			NoHandler => {}
			Handle(handler) => {
				$attrs = $attrs.append(Signals.on("scroll", handler.from_payload_by(Signals.const({}), |_, payload| decode_scroll(payload))))
			}
		}
		$attrs = append_all($attrs, props.extra_attrs)
		Signals.element("prim-scroll", $attrs, children)
	}

	## Props for `Primitive.static_scroll` (`prim-scroll` with zero-hole static attributes).
	StaticScrollProps(ctx) := {
		axis : ScrollAxis ?? Y,
		layout : Layout ?? {},
		paint : Paint ?? {},
		a11y : A11y ?? {},
		on_scroll : [NoHandler, Handle(HandlerOf(ctx, Try(ScrollEvent, ScrollDecodeError)))] ?? NoHandler,
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Emit a `prim-scroll` with static non-default attributes (0 signal holes by default).
	static_scroll : StaticScrollProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	static_scroll = |props, children| {
		axis_cap = if (props.axis == Y) 0 else 1
		layout_cap = if (props.layout == default_layout) 0 else 6
		paint_cap = if (props.paint == default_paint) 0 else 6
		a11y_cap = if (props.a11y == default_a11y) 0 else 4
		scroll_cap = match props.on_scroll {
			NoHandler => 0
			Handle(_) => 1
		}
		cap = axis_cap + layout_cap + paint_cap + a11y_cap + scroll_cap + props.extra_attrs.len()
		var $attrs = List.with_capacity(cap)
		if props.axis != Y {
			$attrs = $attrs.append(Signals.attr("scroll-axis", encode_scroll_axis(props.axis)))
		}
		$attrs = append_static_layout_attrs($attrs, props.layout)
		$attrs = append_static_paint_attrs($attrs, props.paint)
		$attrs = append_static_a11y_attrs($attrs, props.a11y)
		match props.on_scroll {
			NoHandler => {}
			Handle(handler) => {
				$attrs = $attrs.append(Signals.on("scroll", handler.from_payload_by(Signals.const({}), |_, payload| decode_scroll(payload))))
			}
		}
		$attrs = append_all($attrs, props.extra_attrs)
		Signals.element("prim-scroll", $attrs, children)
	}

	## Visual styling for `prim-text-edit`.
	TextEditStyle := {
		font_family : Str ?? "Segoe UI Variable Text",
		font_size : F32 ?? 14.0,
		color : Rgba ?? SystemFacts.rgb(0x1A, 0x1A, 0x1A),
		placeholder_color : Rgba ?? SystemFacts.rgb(0x66, 0x66, 0x66),
		selection_color : Rgba ?? SystemFacts.rgba(0x00, 0x67, 0xC0, 96),
		caret_color : Rgba ?? SystemFacts.rgb(0x1A, 0x1A, 0x1A),
		text_align : TextAlign ?? Start,
		numerals : Numerals ?? Proportional,

		## Semantic token overrides (`@token.name`), used instead of the RGBA
		## fields when non-empty.
		color_token : Str ?? "",
		placeholder_color_token : Str ?? "",
		selection_color_token : Str ?? "",
		caret_color_token : Str ?? "",
	}.{
		is_eq : _
	}

	## Props for `Primitive.text_edit` (`prim-text-edit`).
	TextEditProps(ctx) := {
		value : Signal(ctx, Str),
		placeholder : Str ?? "",
		input_mode : TextEditMode ?? Plain,
		multiline : Bool ?? Bool.False,
		read_only : Bool ?? Bool.False,
		max_length : MaxLength ?? Unlimited,
		selection_range : Signal(ctx, [Unset, Range(SelectionRange)]) ?? Signals.const(Unset),
		wheel_policy : WheelPolicy ?? Default,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		layout : Signal(ctx, Layout) ?? Signals.const({}),
		style : Signal(ctx, TextEditStyle) ?? Signals.const({}),
		a11y : Signal(ctx, A11y) ?? Signals.const({}),
		on_input : Handler(ctx),
		on_focus_change : [NoHandler, Handle(HandlerOf(ctx, Bool))] ?? NoHandler,
		on_key_down : [NoHandler, Handle(HandlerOf(ctx, Try(KeyEvent, KeyDecodeError)))] ?? NoHandler,
		on_selection_change : [NoHandler, Handle(HandlerOf(ctx, Try(SelectionRange, SelectionDecodeError)))] ?? NoHandler,
		on_wheel : [NoHandler, Handle(HandlerOf(ctx, Try(WheelEvent, WheelDecodeError)))] ?? NoHandler,
		reference : Str ?? "",
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Emit a `prim-text-edit` native text-editing surface.
	text_edit : TextEditProps(ctx) -> Elem(ctx)
	text_edit = |props| {
		effective_a11y = if props.read_only {
			props.a11y.map(|a| { ..a, read_only: Bool.True })
		} else {
			props.a11y
		}
		ref_count = if (props.reference.is_empty()) 0 else 1
		ro_count = if (props.read_only) 1 else 0
		max_len_count = match props.max_length {
			Unlimited => 0
			MaxChars(_) => 1
		}
		wheel_policy_count = match props.wheel_policy {
			Default => 0
			CaptureWhenFocused => 1
		}
		focus_count = match props.on_focus_change {
			NoHandler => 0
			Handle(_) => 1
		}
		key_count = match props.on_key_down {
			NoHandler => 0
			Handle(_) => 1
		}
		sel_event_count = match props.on_selection_change {
			NoHandler => 0
			Handle(_) => 1
		}
		wheel_event_count = match props.on_wheel {
			NoHandler => 0
			Handle(_) => 1
		}
		cap = ref_count + ro_count + max_len_count + wheel_policy_count + 15 + focus_count + key_count + sel_event_count + wheel_event_count + 21 + 21 + props.extra_attrs.len()
		var $attrs = List.with_capacity(cap)
		if !props.reference.is_empty() {
			$attrs = $attrs.append(Signals.ref(props.reference))
		}
		if props.read_only {
			$attrs = $attrs.append(Signals.attr("edit-read-only", "true"))
		}
		$attrs = $attrs.append(Signals.attr_s("value", props.value))
		$attrs = $attrs.append(Signals.attr("placeholder", props.placeholder))
		$attrs = $attrs.append(Signals.attr("input-mode", encode_text_edit_mode(props.input_mode)))
		$attrs = $attrs.append(Signals.attr("multiline", bool_word(props.multiline)))
		match props.max_length {
			Unlimited => {}
			MaxChars(limit) => {
				$attrs = $attrs.append(Signals.attr("max-length", limit.to_str()))
			}
		}
		$attrs = $attrs.append(
			Signals.attr_presence(
				"selection-range",
				props.selection_range.map(
					|sel| match sel {
						Unset => Absent
						Range(r) => Present(Primitive.encode_selection_range(r))
					},
				),
			),
		)
		match props.wheel_policy {
			Default => {}
			CaptureWhenFocused => {
				$attrs = $attrs.append(Signals.attr("wheel-policy", Primitive.encode_wheel_policy(CaptureWhenFocused)))
			}
		}
		$attrs = $attrs.append(Signals.attr_s("enabled", props.enabled.map(bool_word)))
		$attrs = $attrs.append(Signals.attr_s("font-family", props.style.map(|s| s.font_family)))
		$attrs = $attrs.append(Signals.attr_s("font-size", props.style.map(|s| s.font_size.to_str())))
		$attrs = $attrs.append(Signals.attr_s("text-align", props.style.map(|s| Primitive.encode_text_align(s.text_align))))
		$attrs = $attrs.append(Signals.attr_presence("text-tabular", props.style.map(|s| if (s.numerals == Tabular) Present("true") else Absent)))
		$attrs = $attrs.append(Signals.attr_s("color", props.style.map(|s| if (!s.color_token.is_empty()) s.color_token else SystemFacts.format_rgba(s.color))))
		$attrs = $attrs.append(
			Signals.attr_s(
				"placeholder-color",
				props.style.map(|s| if (!s.placeholder_color_token.is_empty()) s.placeholder_color_token else SystemFacts.format_rgba(s.placeholder_color)),
			),
		)
		$attrs = $attrs.append(
			Signals.attr_s(
				"selection-color",
				props.style.map(|s| if (!s.selection_color_token.is_empty()) s.selection_color_token else SystemFacts.format_rgba(s.selection_color)),
			),
		)
		$attrs = $attrs.append(
			Signals.attr_s(
				"caret-color",
				props.style.map(|s| if (!s.caret_color_token.is_empty()) s.caret_color_token else SystemFacts.format_rgba(s.caret_color)),
			),
		)
		$attrs = $attrs.append(Signals.on("input", props.on_input))
		match props.on_focus_change {
			NoHandler => {}
			Handle(handler) => {
				$attrs = $attrs.append(Signals.on("focus-change", handler.from_payload_by(Signals.const({}), |_, payload| payload == "true")))
			}
		}
		match props.on_key_down {
			NoHandler => {}
			Handle(handler) => {
				$attrs = $attrs.append(Signals.on("key-down", handler.from_payload_by(Signals.const({}), |_, payload| Primitive.decode_key(payload))))
			}
		}
		match props.on_selection_change {
			NoHandler => {}
			Handle(handler) => {
				$attrs = $attrs.append(Signals.on("selection-change", handler.from_payload_by(Signals.const({}), |_, payload| Primitive.decode_selection_change(payload))))
			}
		}
		match props.on_wheel {
			NoHandler => {}
			Handle(handler) => {
				$attrs = $attrs.append(Signals.on("wheel", handler.from_payload_by(Signals.const({}), |_, payload| Primitive.decode_wheel(payload))))
			}
		}
		$attrs = append_layout_attrs($attrs, props.layout)
		$attrs = append_a11y_attrs($attrs, effective_a11y)
		$attrs = append_all($attrs, props.extra_attrs)
		Signals.element("prim-text-edit", $attrs, [])
	}

	## Props for `Primitive.static_text_edit` (`prim-text-edit` with zero-hole static attributes).
	StaticTextEditProps(ctx) := {
		value : Signal(ctx, Str),
		placeholder : Str ?? "",
		input_mode : TextEditMode ?? Plain,
		multiline : Bool ?? Bool.False,
		read_only : Bool ?? Bool.False,
		max_length : MaxLength ?? Unlimited,
		selection_range : StaticSelectionRange(ctx) ?? Uncontrolled,
		wheel_policy : WheelPolicy ?? Default,
		enabled : StaticEnabled(ctx) ?? Enabled,
		layout : Layout ?? {},
		style : TextEditStyle ?? {},
		a11y : A11y ?? {},
		on_input : Handler(ctx),
		on_focus_change : [NoHandler, Handle(HandlerOf(ctx, Bool))] ?? NoHandler,
		on_key_down : [NoHandler, Handle(HandlerOf(ctx, Try(KeyEvent, KeyDecodeError)))] ?? NoHandler,
		on_selection_change : [NoHandler, Handle(HandlerOf(ctx, Try(SelectionRange, SelectionDecodeError)))] ?? NoHandler,
		on_wheel : [NoHandler, Handle(HandlerOf(ctx, Try(WheelEvent, WheelDecodeError)))] ?? NoHandler,
		reference : Str ?? "",
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Emit a `prim-text-edit` with static non-default attributes (only `value` and optional `enabled`/`selection_range` are signal holes).
	static_text_edit : StaticTextEditProps(ctx) -> Elem(ctx)
	static_text_edit = |props| {
		effective_a11y = if props.read_only {
			{ ..props.a11y, read_only: Bool.True }
		} else {
			props.a11y
		}
		layout_cap = if (props.layout == default_layout) 0 else 4
		a11y_cap = if (effective_a11y == default_a11y) 0 else 4
		cap = 15 + layout_cap + a11y_cap + props.extra_attrs.len()
		var $attrs = List.with_capacity(cap)
		if !props.reference.is_empty() {
			$attrs = $attrs.append(Signals.ref(props.reference))
		}
		if props.read_only {
			$attrs = $attrs.append(Signals.attr("edit-read-only", "true"))
		}
		$attrs = $attrs.append(Signals.attr_s("value", props.value))
		if !props.placeholder.is_empty() {
			$attrs = $attrs.append(Signals.attr("placeholder", props.placeholder))
		}
		if props.input_mode != Plain {
			$attrs = $attrs.append(Signals.attr("input-mode", encode_text_edit_mode(props.input_mode)))
		}
		if props.multiline {
			$attrs = $attrs.append(Signals.attr("multiline", "true"))
		}
		match props.max_length {
			Unlimited => {}
			MaxChars(limit) => {
				$attrs = $attrs.append(Signals.attr("max-length", limit.to_str()))
			}
		}
		match props.selection_range {
			Uncontrolled => {}
			SelectionRange(r) => {
				$attrs = $attrs.append(Signals.attr("selection-range", Primitive.encode_selection_range(r)))
			}
			SelectionRangeS(sig) => {
				$attrs = $attrs.append(
					Signals.attr_presence(
						"selection-range",
						sig.map(
							|sel| match sel {
								Unset => Absent
								Range(r) => Present(Primitive.encode_selection_range(r))
							},
						),
					),
				)
			}
		}
		match props.wheel_policy {
			Default => {}
			CaptureWhenFocused => {
				$attrs = $attrs.append(Signals.attr("wheel-policy", Primitive.encode_wheel_policy(CaptureWhenFocused)))
			}
		}
		match props.enabled {
			Enabled => {}
			Disabled => {
				$attrs = $attrs.append(Signals.attr("enabled", "false"))
			}
			EnabledS(sig) => {
				$attrs = $attrs.append(Signals.attr_s("enabled", sig.map(bool_word)))
			}
		}
		$attrs = append_static_text_edit_style_attrs($attrs, props.style)
		$attrs = $attrs.append(Signals.on("input", props.on_input))
		match props.on_focus_change {
			NoHandler => {}
			Handle(handler) => {
				$attrs = $attrs.append(Signals.on("focus-change", handler.from_payload_by(Signals.const({}), |_, payload| payload == "true")))
			}
		}
		match props.on_key_down {
			NoHandler => {}
			Handle(handler) => {
				$attrs = $attrs.append(Signals.on("key-down", handler.from_payload_by(Signals.const({}), |_, payload| Primitive.decode_key(payload))))
			}
		}
		match props.on_selection_change {
			NoHandler => {}
			Handle(handler) => {
				$attrs = $attrs.append(Signals.on("selection-change", handler.from_payload_by(Signals.const({}), |_, payload| Primitive.decode_selection_change(payload))))
			}
		}
		match props.on_wheel {
			NoHandler => {}
			Handle(handler) => {
				$attrs = $attrs.append(Signals.on("wheel", handler.from_payload_by(Signals.const({}), |_, payload| Primitive.decode_wheel(payload))))
			}
		}
		$attrs = append_static_layout_attrs($attrs, props.layout)
		$attrs = append_static_a11y_attrs($attrs, effective_a11y)
		$attrs = append_all($attrs, props.extra_attrs)
		Signals.element("prim-text-edit", $attrs, [])
	}

	## Bitmap scaling mode for `prim-image` (`image-fit`).
	ImageFit : [Contain, Cover, Fill]

	## Props for `Primitive.image` (`prim-image`).
	ImageProps(ctx) := {
		fit : ImageFit ?? Contain,
		layout : Signal(ctx, Layout) ?? Signals.const({}),
		paint : Signal(ctx, Paint) ?? Signals.const({}),
		a11y : Signal(ctx, A11y) ?? Signals.const({}),
		input : Input(ctx) ?? {},
		reference : Str ?? "",
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Emit a `prim-image` retained bitmap element.
	image : ImageProps(ctx) -> Elem(ctx)
	image = |props| {
		ref_count = if (props.reference.is_empty()) 0 else 1
		cap = ref_count + 1 + 21 + 10 + 21 + input_attr_count(props.input) + props.extra_attrs.len()
		var $attrs = List.with_capacity(cap)
		if !props.reference.is_empty() {
			$attrs = $attrs.append(Signals.ref(props.reference))
		}
		$attrs = $attrs.append(Signals.attr("image-fit", encode_image_fit(props.fit)))
		$attrs = append_layout_attrs($attrs, props.layout)
		$attrs = append_paint_attrs($attrs, props.paint)
		$attrs = append_a11y_attrs($attrs, props.a11y)
		$attrs = append_input_attrs($attrs, props.input)
		$attrs = append_all($attrs, props.extra_attrs)
		Signals.element("prim-image", $attrs, [])
	}

	## Props for `Primitive.static_image` (`prim-image` with zero-hole static attributes).
	StaticImageProps(ctx) := {
		fit : ImageFit ?? Contain,
		layout : Layout ?? {},
		paint : Paint ?? {},
		a11y : A11y ?? {},
		input : StaticInput(ctx) ?? {},
		reference : Str ?? "",
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Emit a `prim-image` with static non-default attributes (0 signal holes by default).
	static_image : StaticImageProps(ctx) -> Elem(ctx)
	static_image = |props| {
		ref_cap = if (props.reference.is_empty()) 0 else 1
		fit_cap = if (props.fit == Contain) 0 else 1
		layout_cap = if (props.layout == default_layout) 0 else 4
		paint_cap = if (props.paint == default_paint) 0 else 4
		a11y_cap = if (props.a11y == default_a11y) 0 else 3
		cap = ref_cap + fit_cap + layout_cap + paint_cap + a11y_cap + static_input_attr_count(props.input) + props.extra_attrs.len()
		var $attrs = List.with_capacity(cap)
		if !props.reference.is_empty() {
			$attrs = $attrs.append(Signals.ref(props.reference))
		}
		if props.fit != Contain {
			$attrs = $attrs.append(Signals.attr("image-fit", encode_image_fit(props.fit)))
		}
		$attrs = append_static_layout_attrs($attrs, props.layout)
		$attrs = append_static_paint_attrs($attrs, props.paint)
		$attrs = append_static_a11y_attrs($attrs, props.a11y)
		$attrs = append_static_input_attrs($attrs, props.input)
		$attrs = append_all($attrs, props.extra_attrs)
		Signals.element("prim-image", $attrs, [])
	}

	# --- Zero-hole static attribute encoders ---

	## Encode a subtree `density` attribute (`"compact"`, `"standard"`, `"comfortable"`, `"inherit"`).
	density_attr : [Compact, Standard, Comfortable, Inherit] -> Attr(ctx)
	density_attr = |density| {
		word = match density {
			Compact => "compact"
			Standard => "standard"
			Comfortable => "comfortable"
			Inherit => "inherit"
		}
		Signals.attr("density", word)
	}

	## Encode only non-default [Layout] fields into `attrs` using a polymorphic attribute constructor `mk`.
	append_static_layout_attrs_with : List(a), Layout, (name, Str -> a) -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	append_static_layout_attrs_with = encode_static_layout_attrs_with

	## Encode only non-default [Paint] fields and non-empty token/state-paint fields into `attrs` using `mk`.
	append_static_paint_attrs_with : List(a), Paint, (name, Str -> a) -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	append_static_paint_attrs_with = encode_static_paint_attrs_with

	## Encode only non-default [TextPaint] fields and non-empty semantic/state fields into `attrs` using `mk`.
	append_static_text_paint_attrs_with : List(a), TextPaint, (name, Str -> a) -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	append_static_text_paint_attrs_with = encode_static_text_paint_attrs_with

	## Encode only non-default [ShapePaint] fields and non-empty token/state fields into `attrs` using `mk`.
	append_static_shape_paint_attrs_with : List(a), ShapePaint, (name, Str -> a) -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	append_static_shape_paint_attrs_with = encode_static_shape_paint_attrs_with

	## Encode only non-default [TextEditStyle] fields and non-empty token overrides into `attrs` using `mk`.
	append_static_text_edit_style_attrs_with : List(a), TextEditStyle, (name, Str -> a) -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	append_static_text_edit_style_attrs_with = encode_static_text_edit_style_attrs_with

	## Encode only non-default [A11y] fields into `attrs` using `mk`.
	append_static_a11y_attrs_with : List(a), A11y, (name, Str -> a) -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	append_static_a11y_attrs_with = encode_static_a11y_attrs_with

	## Encode only non-default [Layout] fields as static `Signals.attr` values (0 signal holes).
	static_layout_attrs : Layout -> List(Attr(ctx))
	static_layout_attrs = |layout| {
		if layout == default_layout {
			return []
		}
		append_static_layout_attrs(List.with_capacity(6), layout)
	}

	## Encode only non-default [Paint] fields and non-empty token/state-paint fields as static `Signals.attr` values (0 signal holes).
	static_paint_attrs : Paint -> List(Attr(ctx))
	static_paint_attrs = |paint| {
		if paint == default_paint {
			return []
		}
		append_static_paint_attrs(List.with_capacity(6), paint)
	}

	## Encode only non-default [TextPaint] fields and non-empty semantic/state fields as static `Signals.attr` values (0 signal holes).
	static_text_paint_attrs : TextPaint -> List(Attr(ctx))
	static_text_paint_attrs = |style| append_static_text_paint_attrs(List.with_capacity(4), style)

	## Encode only non-default [A11y] fields as static `Signals.attr` values (0 signal holes).
	static_a11y_attrs : A11y -> List(Attr(ctx))
	static_a11y_attrs = |a11y| {
		if a11y == default_a11y {
			return []
		}
		append_static_a11y_attrs(List.with_capacity(4), a11y)
	}

	## Encode reactive [A11y] signal attributes.
	a11y_attrs : Signal(ctx, A11y) -> List(Attr(ctx))
	a11y_attrs = |sig| append_a11y_attrs([], sig)

	## Encode only non-default [ShapePaint] fields and non-empty token/state fields as static `Signals.attr` values (0 signal holes).
	static_shape_paint_attrs : ShapePaint -> List(Attr(ctx))
	static_shape_paint_attrs = |shape_paint| append_static_shape_paint_attrs(List.with_capacity(6), shape_paint)

	## Encode only non-default [TextEditStyle] fields and non-empty token overrides as static `Signals.attr` values (0 signal holes).
	static_text_edit_style_attrs : TextEditStyle -> List(Attr(ctx))
	static_text_edit_style_attrs = |style| append_static_text_edit_style_attrs(List.with_capacity(6), style)

	## Encode only non-default [StaticInput] fields and listeners (0 signal holes unless `FocusableS` is passed).
	static_input_attrs : StaticInput(ctx) -> List(Attr(ctx))
	static_input_attrs = |input| {
		cap = static_input_attr_count(input)
		if cap == 0 {
			return []
		}
		append_static_input_attrs(List.with_capacity(cap), input)
	}

	# --- Vector canvas (`prim-canvas`, `prim-layer`) ---

	## How `canvas-world` maps into the content box (`canvas-fit`).
	CanvasFit : Geometry.CanvasFit

	## Direction of world +Y (`canvas-y`); `YUp` suits charts and maps.
	CanvasYAxis : Geometry.CanvasYAxis

	## Committed viewport relative to the fitted rest view (`canvas-viewport`).
	Viewport : Geometry.Viewport

	## Axis constraint for canvas pan or zoom (`pan-axis:*`, `zoom-axis:*`).
	AxisLock : [Both, X, Y]

	## Axis mode for rectangular brush selection (`brush-x`, `brush-y`, `brush-xy`).
	BrushAxis : [BrushX, BrushY, BrushXY]

	## Primary-button pointer drag mode (`drag:*`).
	DragMode : [DragPan, DragBrush(BrushAxis), DragLasso]

	## Alt+drag freehand polygon lasso mode (`alt-lasso:none|poly`).
	AltLassoMode : [NoAltLasso, AltLassoPoly]

	## Optional clip rectangle for a canvas layer (`layer-clip`), in the
	## layer's own space (`WorldSpace` or `ScreenSpace`).
	LayerClip : [NoClip, ClipRect(Geometry.WorldRect)]

	## Distance units for the host-painted zero-turn scale bar (`canvas-scale-bar`).
	ScaleBarUnits : [Metric, Imperial, Dual]

	## Corner anchor for the host-painted zero-turn scale bar.
	ScaleBarAnchor : [BottomRight, BottomLeft]

	## Nominal settings for a host-rendered zero-turn scale bar.
	ScaleBarSpec := {
		meters_per_world_unit : F64,
		units : ScaleBarUnits ?? Metric,
		anchor : ScaleBarAnchor ?? BottomRight,
		margin_x : F32 ?? 12.0,
		margin_y : F32 ?? 12.0,
		max_width_dip : F32 ?? 140.0,
	}.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## Zero-turn host-rendered scale bar configuration (`canvas-scale-bar`).
	ScaleBarConfig : [NoScaleBar, ScaleBar(ScaleBarSpec)]

	## Colours for the host brush / lasso preview overlay (`canvas-brush-style`).
	BrushStyle : [HostBrushStyle, BrushStyle({ fill : MarkColor, stroke : MarkColor })]

	## Where pointer-drag pan may take the view (`bounds:*`).
	PanBounds : [Unbounded, ClampToWorld]

	## What the mouse wheel does over a canvas (`wheel:*`).
	WheelMode : [WheelScrollsPage, WheelZooms, CtrlWheelZooms]

	## Gestures that move the live viewport or select regions (`canvas-interaction`).
	## `zoom` bounds `scale_x` (and `scale_y` unless `zoom_y` overrides it);
	## `inertia` lets pans coast after release; `drag`, `shift_brush`, and
	## `alt_lasso` configure world-space rectangular brush and polygon lasso.
	Interaction := {
		pan : [NoPan, Pan(PanBounds)] ?? NoPan,
		pan_axis : AxisLock ?? Both,
		zoom : [NoZoom, Zoom({ min : F32, max : F32 })] ?? NoZoom,
		zoom_y : [SameAsX, ZoomY({ min : F32, max : F32 })] ?? SameAsX,
		zoom_axis : AxisLock ?? Both,
		wheel : WheelMode ?? CtrlWheelZooms,
		inertia : Bool ?? Bool.False,
		drag : DragMode ?? DragPan,
		shift_brush : [NoShiftBrush, ShiftBrush(BrushAxis)] ?? NoShiftBrush,
		alt_lasso : AltLassoMode ?? NoAltLasso,
		lasso_step_dip : F32 ?? 4.0,
	}.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## How a committed `canvas-viewport` change reaches the screen: at once,
	## or animated by the host (`viewport:<ms>:<ease>` transition; scale
	## eases in log space and reduced motion snaps).
	ViewportMotion : [Instant, Animate({ duration_ms : U32, ease : Ease })]

	## Whether the host may cache world layers as pixels (`canvas-cache`).
	CanvasCache : [AutoCache, NoCache]

	## Colours of the ring drawn around a focused mark (`canvas-focus-ring`
	## `outer;inner`); `HostFocusRing` keeps the host's own.
	FocusRingColors : [HostFocusRing, FocusRing({ outer : Rgba, inner : Rgba })]

	## Stage of a viewport gesture.
	ViewportPhase : [Begin, Update, End, Cancel]

	## Input that moved the viewport.
	ViewportSource : [Pointer, Wheel, Touchpad, Touch, Keyboard, App]

	## Decoded `viewport-change` payload
	## (`phase,tx,ty,scale_x,scale_y,source,momentum`): the host's live preview.
	## The app commits it by setting `canvas-viewport`.
	ViewportChange := {
		phase : ViewportPhase,
		viewport : Viewport,
		source : ViewportSource,
		momentum : Bool,
	}.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## Decoding error for `viewport-change` payloads.
	ViewportDecodeError : [
		WrongFieldCount(U64),
		InvalidPhase(Str),
		InvalidNumber(FloatError),
		InvalidSource(Str),
		InvalidMomentum(Str),
	]

	## Decoded `brush-change` payload
	## (`phase|axis|x0|y0|x1|y1|dip_x0|dip_y0|dip_x1|dip_y1|mods`).
	BrushEvent := {
		phase : ViewportPhase,
		axis : BrushAxis,
		world : Geometry.WorldRect,
		dip : Geometry.WorldRect,
		mods : KeyMods,
	}.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## Decoding error for `brush-change` payloads.
	BrushDecodeError : [
		WrongFieldCount(U64),
		InvalidPhase(Str),
		InvalidAxis(Str),
		InvalidCoord(FloatError),
		InvalidMods(KeyDecodeError),
	]

	## One 2D point in a decoded lasso polygon.
	LassoPoint := { x : F64, y : F64 }.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## Decoded `lasso-change` payload (`phase|world_points|dip_points|mods`).
	LassoEvent := {
		phase : ViewportPhase,
		world_points : List(LassoPoint),
		dip_points : List(LassoPoint),
		mods : KeyMods,
	}.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## Decoding error for `lasso-change` payloads.
	LassoDecodeError : [
		WrongFieldCount(U64),
		InvalidPhase(Str),
		InvalidPoint(Str),
		InvalidMods(KeyDecodeError),
	]

	## Pointer device behind a mark event.
	PointerKind : [Mouse, Pen, Touch]

	## Which `mark-*` event fired on a canvas.
	MarkEventKind : [Enter, Leave, Press, Click, Context, Focus]

	## Decoded `mark-*` payload
	## (`layer|id|world_x|world_y|dip_x|dip_y|button|mods|pointer`).
	MarkEvent := {
		layer : Str,
		id : U32,
		kind : MarkEventKind,
		world_x : F64,
		world_y : F64,
		dip_x : F64,
		dip_y : F64,
		button : U8,
		mods : KeyMods,
		pointer : PointerKind,
	}.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## Decoding error for `mark-*` payloads.
	MarkDecodeError : [
		WrongFieldCount(U64),
		EmptyLayer,
		InvalidMarkId(Str),
		InvalidCoord(FloatError),
		InvalidButton(Str),
		InvalidMods(KeyDecodeError),
		InvalidPointerKind(Str),
	]

	## Why the host refused a buffer slot update (`buffer-error` word).
	BufferError : [TooLarge, InvalidBytes, UnknownSlot, Unsupported, NonFinite, Unreadable]

	## Decoded `buffer-error` payload (`<slot>:<word>`).
	BufferErrorEvent := { slot : U16, error : BufferError }.{
		is_eq : _
	}

	## Decoding error for `buffer-error` payloads.
	BufferErrorDecodeError : [InvalidFormat(Str), InvalidSlot(Str), UnknownError(Str)]

	## Colour of one mark: `NoColor` paints nothing (`#00000000`), `Color`
	## paints a literal straight-alpha RGBA colour, and `Token` resolves a
	## host theme token (e.g. `"@viz.1"`, `"@viz.5*0.35"`).
	MarkColor : [NoColor, Color(Rgba), Token(Str)]

	## A layer column that is constant across marks or given per mark.
	##
	## A per-mark column travels as a string attribute while it has at most
	## 256 entries and encodes to at most 16 KiB, and otherwise as a binary
	## buffer slot. A one-entry float or colour list always uses its slot,
	## because the host reads a lone value without a separator as a constant.
	Channel(ctx, a) : [Default, Same(Signal(ctx, a)), PerMark(Signal(ctx, List(a)))]

	## Geometry for a `Shapes` layer or the symbol of a `Symbols` layer,
	## always sent through buffer slot 0. `AssetGeometry` names a packaged
	## file; `FileGeometry` reads RGEO v1 bytes from a file the user gave.
	GeometrySource : [NoGeometry, InlineGeometry(Geometry), AssetGeometry(Str), FileGeometry(FileInternal.File)]

	## Contents of one `prim-layer` buffer slot (service kind `121`).
	## `PackagedAsset` names a file under `<exe_dir>/assets/`; `FileBytes`
	## reads a file (or slice) the user gave.
	BufferData : [ClearSlot, InlineBytes(List(U8)), PackagedAsset(Str), FileBytes(FileInternal.File)]

	## Which side of the wire carries a per-mark column.
	Transport : [ViaAttr, ViaSlot]

	## A column's attribute value and slot contents; exactly one side is used
	## and the other is cleared so stale data never wins.
	ColumnPlan : { attr : [Absent, Present(Str)], slot : BufferData }

	## The marks a layer draws and their geometric columns. `Rects` draws one
	## rectangle per `x` entry; `Lines` draws one polyline per `runs` entry
	## (cumulative end vertex offsets into `x` and `y`); `Symbols` stamps one
	## symbol per `x` entry; `Labels` places one text per `x` entry; `Images`
	## places up to 128 raster quads positioned by `(x, y, w, h)`.
	LayerKind(ctx) : [
		Shapes(Signal(ctx, GeometrySource)),
		Rects({ x : Signal(ctx, List(F32)), y : Channel(ctx, F32), w : Channel(ctx, F32), h : Channel(ctx, F32) }),
		Lines({ x : Signal(ctx, List(F32)), y : Signal(ctx, List(F32)), runs : Signal(ctx, List(U32)) }),
		Symbols(SymbolMarks(ctx)),
		Labels(LabelMarks(ctx)),
		Images(ImageMarks(ctx)),
	]

	## Sampling filter for a `LayerKind.Images` raster quad layer (`layer-image-sampling`).
	ImageSampling : [Nearest, Linear]

	## Source of one raster image attached to a `LayerKind.Images` layer.
	LayerImageSource : [
		NoImage,
		PackagedImage(Str),
		RawRgba({ width : U32, height : U32, rgba : List(U8) }),
		FileRaster(FileInternal.File),
	]

	## One keyed raster image entry bound to a `LayerKind.Images` layer.
	LayerImageEntry := { id : U32, source : LayerImageSource }.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## Optional raster image list for an `Images` layer.
	LayerImages(ctx) : [NoImages, ImageEntries(Signal(ctx, List(LayerImageEntry)))]

	## An `Images` layer: up to 128 textured quads positioned by `(x, y, w, h)`
	## (in world or screen space), selecting rasters by `image_ids` from `images`.
	ImageMarks(ctx) := {
		x : Signal(ctx, List(F32)),
		y : Channel(ctx, F32),
		w : Channel(ctx, F32),
		h : Channel(ctx, F32),
		image_ids : Signal(ctx, List(U32)),
		images : LayerImages(ctx) ?? NoImages,
		sampling : ImageSampling ?? Linear,
	}

	## Units of a symbol's `size` (`layer-size-space`): DIPs on screen, or
	## world units that grow with zoom.
	SizeSpace : [Screen, World]

	## A `Symbols` layer: stamps features from `symbol` (selecting per mark via
	## `symbol_index`, slot 17), centred on each (`x`, `y`), scaled so its unit
	## box spans `size` and rotated by `rotation` radians.
	SymbolMarks(ctx) := {
		symbol : Signal(ctx, GeometrySource),
		x : Signal(ctx, List(F32)),
		y : Signal(ctx, List(F32)),
		size : Channel(ctx, F32),
		rotation : Channel(ctx, F32) ?? Default,
		symbol_index : Channel(ctx, U32) ?? Default,
		size_space : SizeSpace ?? Screen,
	}

	## Which point of a label's box sits on its anchor point
	## (`layer-label-anchor`); `Bottom` puts the text above the point.
	LabelAnchor : [Center, Top, Bottom, Left, Right, TopLeft, TopRight, BottomLeft, BottomRight]

	## Collision priority of labels (`layer-priority`): where labels
	## overlap, the higher value is drawn and the others are hidden; equal
	## values keep the earlier mark.
	LabelPriority(ctx) : [NaturalPriority, Priority(Signal(ctx, List(F32)))]

	## Label collision policy (`layer-label-collide`).
	LabelCollide : [GreedyCollide, NoCollide]

	## A `Labels` layer: one `text` per (`x`, `y`) world point, laid out in
	## DIPs, moved by (`offset_x`, `offset_y`) DIPs and coloured by the
	## layer's `fill`. Its text doubles as the marks' accessible labels.
	LabelMarks(ctx) := {
		x : Signal(ctx, List(F32)),
		y : Signal(ctx, List(F32)),
		text : Signal(ctx, List(Str)),
		font_family : Str ?? "",
		font_size : Channel(ctx, F32) ?? Default,
		font_weight : U16 ?? 400,
		numerals : Numerals ?? Proportional,
		rotation : Channel(ctx, F32) ?? Default,
		priority : LabelPriority(ctx) ?? NaturalPriority,
		anchor : LabelAnchor ?? Center,
		offset_x : F32 ?? 0.0,
		offset_y : F32 ?? 0.0,
		padding : F32 ?? 2.0,
		collide : LabelCollide ?? GreedyCollide,
	}

	## Host-side hover preview colours (`layer-hover-fill`, `layer-hover-stroke`).
	HoverStyle := {
		fill : [Keep, Color(Rgba), Token(Str)] ?? Keep,
		stroke : [Keep, Color(Rgba), Token(Str)] ?? Keep,
	}.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## Whether a layer follows the world transform (`layer-space`).
	LayerSpace : [WorldSpace, ScreenSpace]

	## Which marks are drawn. `VisibleMask` has one flag per mark (sent as an
	## LSB-first bitset in slot 11); `OnlyIds` lists visible mark ids.
	Visibility : [AllVisible, VisibleMask(List(Bool)), OnlyIds(List(U32))]

	## Draw order: natural, or a list of mark indices drawn back to front.
	MarkOrder : [NaturalOrder, DrawOrder(List(U32))]

	## Mark ids echoed in mark events: the default (geometry feature ids, else
	## indices) or one id per mark.
	MarkIds(ctx) : [DefaultIds, Ids(Signal(ctx, List(U32)))]

	## Accessibility of a layer: hidden from assistive technology, or a
	## `graphics-object` whose marks carry one label each.
	LayerA11y(ctx) : [Unlabelled, Labelled({ name : Str, role_description : Str, labels : Signal(ctx, List(Str)) })]

	## Optional gradient fill for a layer.
	LayerGradient(ctx) : [NoFillGradient, FillGradient(Signal(ctx, [NoGradient, Gradient(Gradient)]))]

	## Optional clip rectangle signal for a layer.
	LayerClipSignal(ctx) : [Unclipped, Clip(Signal(ctx, LayerClip))]

	## Optional hover preview style signal for a layer.
	LayerHover(ctx) : [DefaultHover, Hover(Signal(ctx, HoverStyle))]

	## Optional mark visibility signal for a layer.
	LayerVisibility(ctx) : [AllMarksVisible, Visible(Signal(ctx, Visibility))]

	## Optional draw order signal for a layer.
	LayerOrder(ctx) : [DefaultOrder, Order(Signal(ctx, MarkOrder))]

	## Props for `Primitive.layer` (`prim-layer`).
	LayerProps(ctx) := {
		key : Str,
		kind : LayerKind(ctx),
		fill : Channel(ctx, MarkColor) ?? Default,

		## A gradient replaces `fill` for every mark while it is set.
		fill_gradient : LayerGradient(ctx) ?? NoFillGradient,
		stroke : Channel(ctx, MarkColor) ?? Default,
		opacity : Channel(ctx, F32) ?? Default,

		## Constant or per-mark stroke width (slot 15 when > 256 marks).
		stroke_width : Channel(ctx, F32) ?? Default,
		stroke_scaling : StrokeScaling ?? Screen,
		join : StrokeJoin ?? Miter,
		cap : StrokeCap ?? Butt,
		dash : List(F32) ?? [],
		dash_offset : F32 ?? 0.0,

		## Optional per-layer dash palette (`layer-stroke-dash-palette`) indexed
		## per mark by `dash_index` (slot 16). Empty entry = solid.
		dash_palette : List(List(F32)) ?? [],
		dash_index : Channel(ctx, U32) ?? Default,
		fill_rule : FillRule ?? NonZero,

		## Corner radius of `Rects` marks, in DIPs.
		rect_radius : F32 ?? 0.0,

		## Optional clip rectangle (`layer-clip`) in the layer's coordinate space.
		clip : LayerClipSignal(ctx) ?? Unclipped,
		hover : LayerHover(ctx) ?? DefaultHover,
		pick : PickMode ?? NotPickable,
		visible : LayerVisibility(ctx) ?? AllMarksVisible,
		order : LayerOrder(ctx) ?? DefaultOrder,
		ids : MarkIds(ctx) ?? DefaultIds,
		a11y : LayerA11y(ctx) ?? Unlabelled,
		space : LayerSpace ?? WorldSpace,

		## Keep the layer's colours under High Contrast, where colour
		## encodes data (`layer-hc-preserve-color`).
		preserve_color_in_high_contrast : Bool ?? Bool.False,
		on_buffer_error : [NoHandler, Handle(HandlerOf(ctx, Try(BufferErrorEvent, BufferErrorDecodeError)))] ?? NoHandler,
	}

	## Structural RGBA payload for `Wire.Sendable` TEA island props.
	TeaRgba : { r : U8, g : U8, b : U8, a : U8 }

	## Structural mark color for [TeaLayerProps] and [TeaBrushStyle].
	TeaMarkColor : [NoColor, Color(TeaRgba), Token(Str)]

	## Structural gradient stop for [TeaGradient].
	TeaGradientStop : { color : TeaMarkColor, offset : F32 }

	## Structural gradient fill for [TeaLayerProps].
	TeaGradient : [
		Linear({ angle_deg : F32, stops : List(TeaGradientStop) }),
		Radial({ cx : F32, cy : F32, r : F32, stops : List(TeaGradientStop) }),
	]

	## `Wire.Sendable` hover style for [TeaLayerProps].
	TeaHoverStyle := {
		fill : [Keep, Color(TeaRgba), Token(Str)] ?? Keep,
		stroke : [Keep, Color(TeaRgba), Token(Str)] ?? Keep,
	}.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## `Wire.Sendable` brush preview style for TEA canvas islands.
	TeaBrushStyle : [HostBrushStyle, BrushStyle({ fill : TeaMarkColor, stroke : TeaMarkColor })]

	## Channel values accepted by a declarative TEA layer (`TeaLayerProps`), where
	## constant vs per-mark choice may update dynamically without remounting.
	TeaChannel(a) : [Default, Same(a), PerMark(List(a))]

	## Accessibility descriptor for a declarative TEA layer.
	TeaLayerA11y : [
		Unlabelled,
		Labelled({ name : Str, role_description : Str, labels : List(Str) }),
	]

	## Columnar data for a declarative TEA `Labels` layer.
	TeaLabelMarks := {
		x : List(F32),
		y : List(F32),
		text : List(Str),
		font_family : Str ?? "",
		font_size : TeaChannel(F32) ?? Default,
		font_weight : U16 ?? 400,
		numerals : Numerals ?? Proportional,
		rotation : TeaChannel(F32) ?? Default,
		priority : [NaturalPriority, Priority(List(F32))] ?? NaturalPriority,
		anchor : LabelAnchor ?? Center,
		offset_x : F32 ?? 0.0,
		offset_y : F32 ?? 0.0,
		padding : F32 ?? 2.0,
		collide : LabelCollide ?? GreedyCollide,
	}.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## Layer kind and columnar data for a declarative TEA layer.
	TeaLayerKind : [
		Shapes(GeometrySource),
		Rects({ x : List(F32), y : TeaChannel(F32), w : TeaChannel(F32), h : TeaChannel(F32) }),
		Lines({ x : List(F32), y : List(F32), runs : List(U32) }),
		Symbols(
			{
				symbol : GeometrySource,
				x : List(F32),
				y : List(F32),
				size : TeaChannel(F32),
				rotation : TeaChannel(F32),
				symbol_index : TeaChannel(U32),
				size_space : SizeSpace,
			},
		),
		Labels(TeaLabelMarks),
		Images(
			{
				x : List(F32),
				y : TeaChannel(F32),
				w : TeaChannel(F32),
				h : TeaChannel(F32),
				image_ids : List(U32),
				images : [NoImages, ImageEntries(List(LayerImageEntry))],
				sampling : ImageSampling,
			},
		),
	]

	## Declarative `Wire.Sendable` layer specification mounted by [Primitive.mount_tea_layer].
	TeaLayerProps := {
		key : Str,
		kind : TeaLayerKind,
		fill : TeaChannel(TeaMarkColor) ?? Default,
		fill_gradient : [NoGradient, Gradient(TeaGradient)] ?? NoGradient,
		stroke : TeaChannel(TeaMarkColor) ?? Default,
		opacity : TeaChannel(F32) ?? Default,
		stroke_width : TeaChannel(F32) ?? Default,
		stroke_scaling : StrokeScaling ?? Screen,
		join : StrokeJoin ?? Miter,
		cap : StrokeCap ?? Butt,
		dash : List(F32) ?? [],
		dash_offset : F32 ?? 0.0,
		dash_palette : List(List(F32)) ?? [],
		dash_index : TeaChannel(U32) ?? Default,
		fill_rule : FillRule ?? NonZero,
		rect_radius : F32 ?? 0.0,
		clip : LayerClip ?? NoClip,
		hover : TeaHoverStyle ?? TeaHoverStyle.{},
		pick : PickMode ?? NotPickable,
		visible : Visibility ?? AllVisible,
		order : MarkOrder ?? NaturalOrder,
		ids : [DefaultIds, Ids(List(U32))] ?? DefaultIds,
		a11y : TeaLayerA11y ?? Unlabelled,
		space : LayerSpace ?? WorldSpace,
		preserve_color_in_high_contrast : Bool ?? Bool.False,
	}.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## Props for `Primitive.canvas` (`prim-canvas`).
	CanvasProps(ctx) := {
		world : Signal(ctx, Geometry.WorldRect),
		fit : CanvasFit ?? Contain,
		y_axis : CanvasYAxis ?? YDown,

		## The committed viewport. Gestures preview a viewport on the host and
		## report it through `on_viewport`; the app commits by setting this.
		viewport : Signal(ctx, Viewport) ?? Signals.const(Viewport.rest),
		viewport_motion : ViewportMotion ?? Instant,
		interaction : Interaction ?? Interaction.{},
		cache : CanvasCache ?? AutoCache,

		## Optional world-space clamping rectangle for brush / lasso gestures (`canvas-brush-bounds`).
		brush_bounds : Signal(ctx, LayerClip) ?? Signals.const(NoClip),

		## Optional override colours for the brush / lasso overlay (`canvas-brush-style`).
		brush_style : Signal(ctx, BrushStyle) ?? Signals.const(HostBrushStyle),

		## Optional host-rendered zero-turn scale bar (`canvas-scale-bar`).
		scale_bar : Signal(ctx, ScaleBarConfig) ?? Signals.const(NoScaleBar),

		## Optional element reference name (for `Canvas.export_png` / `Clipboard.copy_canvas`).
		reference : Str ?? "",

		## Most marks of a labelled layer exposed to assistive technology at
		## once (`canvas-a11y-threshold`, at most 2000).
		a11y_threshold : U32 ?? 500,
		focus_ring : Signal(ctx, FocusRingColors) ?? Signals.const(HostFocusRing),
		layout : Signal(ctx, Layout) ?? Signals.const({}),
		paint : Signal(ctx, Paint) ?? Signals.const({}),
		a11y : Signal(ctx, A11y) ?? Signals.const({}),
		input : Input(ctx) ?? {},

		## Receives `mark-enter`, `mark-leave`, `mark-press`, `mark-click`,
		## `mark-context` and `mark-focus`.
		on_mark : [NoHandler, Handle(HandlerOf(ctx, Try(MarkEvent, MarkDecodeError))), Activate(HandlerOf(ctx, Try(MarkEvent, MarkDecodeError)))] ?? NoHandler,

		## Receives `viewport-change`.
		on_viewport : [NoHandler, Handle(HandlerOf(ctx, Try(ViewportChange, ViewportDecodeError)))] ?? NoHandler,

		## Receives `brush-change`.
		on_brush : [NoHandler, Handle(HandlerOf(ctx, Try(BrushEvent, BrushDecodeError)))] ?? NoHandler,

		## Receives `lasso-change`.
		on_lasso : [NoHandler, Handle(HandlerOf(ctx, Try(LassoEvent, LassoDecodeError)))] ?? NoHandler,
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Emit a `prim-canvas` world-space drawing surface whose children are
	## `Primitive.layer` elements.
	canvas : CanvasProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	canvas = |props, layers| {
		interaction_word = Primitive.encode_interaction(props.interaction)
		mark_count = match props.on_mark {
			NoHandler => 0
			Activate(_) => 1
			Handle(_) => 6
		}
		viewport_count = match props.on_viewport {
			NoHandler => 0
			Handle(_) => 1
		}
		brush_count = match props.on_brush {
			NoHandler => 0
			Handle(_) => 1
		}
		lasso_count = match props.on_lasso {
			NoHandler => 0
			Handle(_) => 1
		}
		ref_count = if (props.reference.is_empty()) 0 else 2
		paint = match props.viewport_motion {
			Instant => props.paint
			Animate({ duration_ms, ease }) => props.paint.map(|p| { ..p, transitions: p.transitions.append(Transition.{ prop: "viewport", duration_ms, ease }) })
		}
		cap = 11 + ref_count + 21 + 10 + 21 + input_attr_count(props.input) + mark_count + viewport_count + brush_count + lasso_count + props.extra_attrs.len()
		var $attrs = List.with_capacity(cap)
		if !props.reference.is_empty() {
			$attrs = $attrs.append(Signals.ref(props.reference))
			$attrs = $attrs.append(Signals.attr("canvas-ref", props.reference))
		}
		$attrs = $attrs.append(Signals.attr_presence("canvas-world", props.world.map(|w| if (w == default_world) Absent else Present(Primitive.encode_world_rect(w)))))
		$attrs = $attrs.append(Signals.attr_presence("canvas-viewport", props.viewport.map(|v| if (v == Viewport.rest) Absent else Present(Primitive.encode_viewport(v)))))
		$attrs = $attrs.append(Signals.attr_presence("canvas-focus-ring", props.focus_ring.map(Primitive.encode_focus_ring)))
		$attrs = $attrs.append(Signals.attr_presence("canvas-brush-bounds", props.brush_bounds.map(Primitive.encode_layer_clip)))
		$attrs = $attrs.append(Signals.attr_presence("canvas-brush-style", props.brush_style.map(Primitive.encode_brush_style)))
		$attrs = $attrs.append(Signals.attr_presence("canvas-scale-bar", props.scale_bar.map(Primitive.encode_scale_bar)))
		if props.fit != Contain {
			$attrs = $attrs.append(Signals.attr("canvas-fit", Primitive.encode_canvas_fit(props.fit)))
		}
		if props.y_axis == YUp {
			$attrs = $attrs.append(Signals.attr("canvas-y", "up"))
		}
		if interaction_word != "none" {
			$attrs = $attrs.append(Signals.attr("canvas-interaction", interaction_word))
		}
		if props.cache == NoCache {
			$attrs = $attrs.append(Signals.attr("canvas-cache", "off"))
		}
		if props.a11y_threshold != 500 {
			$attrs = $attrs.append(Signals.attr("canvas-a11y-threshold", props.a11y_threshold.min(2000).to_str()))
		}
		$attrs = append_layout_attrs($attrs, props.layout)
		$attrs = append_paint_attrs($attrs, paint)
		$attrs = append_a11y_attrs($attrs, props.a11y)
		$attrs = append_input_attrs($attrs, props.input)
		match props.on_mark {
			NoHandler => {}
			Activate(handler) => {
				$attrs = $attrs.append(Signals.on("mark-click", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_mark(Click, p))))
			}
			Handle(handler) => {
				$attrs = $attrs.append(Signals.on("mark-enter", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_mark(Enter, p))))
				$attrs = $attrs.append(Signals.on("mark-leave", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_mark(Leave, p))))
				$attrs = $attrs.append(Signals.on("mark-press", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_mark(Press, p))))
				$attrs = $attrs.append(Signals.on("mark-click", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_mark(Click, p))))
				$attrs = $attrs.append(Signals.on("mark-context", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_mark(Context, p))))
				$attrs = $attrs.append(Signals.on("mark-focus", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_mark(Focus, p))))
			}
		}
		match props.on_viewport {
			NoHandler => {}
			Handle(handler) => {
				$attrs = $attrs.append(Signals.on("viewport-change", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_viewport_change(p))))
			}
		}
		match props.on_brush {
			NoHandler => {}
			Handle(handler) => {
				$attrs = $attrs.append(Signals.on("brush-change", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_brush_change(p))))
			}
		}
		match props.on_lasso {
			NoHandler => {}
			Handle(handler) => {
				$attrs = $attrs.append(Signals.on("lasso-change", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_lasso_change(p))))
			}
		}
		$attrs = append_all($attrs, props.extra_attrs)
		Signals.element("prim-canvas", $attrs, layers)
	}

	## A `prim-layer` described in one context and mountable in a nested
	## one: lift it with `lift_layer` and mount it with `mount_layer`.
	LayerSpec(ctx) := {
		wires : List(ColumnWire(ctx)),
		statics : List((Signals.AttrName, Str)),
		hover : Signal(ctx, HoverStyle),
		clip : Signal(ctx, LayerClip),
		images : [NoImages, Images(Signal(ctx, List(LayerImageEntry)))],
		a11y : A11y,
		on_buffer_error : [NoHandler, Handle(HandlerOf(ctx, Try(BufferErrorEvent, BufferErrorDecodeError)))],
	}

	## How one layer column reaches the host: a constant attribute, a
	## per-mark column on either side, or a slot-only resource.
	ColumnWire(ctx) : [
		AttrOnly(Signals.AttrName, Signal(ctx, [Absent, Present(Str)])),
		AttrOrSlot(Signals.AttrName, U16, Signal(ctx, ColumnPlan)),
		SlotOnly(U16, Signal(ctx, BufferData)),
	]

	## Describe a layer's attributes, columns and listener.
	layer_spec : LayerProps(ctx) -> LayerSpec(ctx)
	layer_spec = |props| {
		a11y = match props.a11y {
			Unlabelled => A11y.{}
			Labelled({ name, role_description, .. }) => A11y.{ role: Role(GraphicsObject), name, role_description }
		}
		images = match props.kind {
			Images(marks) => match marks.images {
				NoImages => NoImages
				ImageEntries(entries) => Images(entries)
			}
			_ => NoImages
		}
		hover = match props.hover {
			DefaultHover => Signals.const(HoverStyle.{})
			Hover(sig) => sig
		}
		clip = match props.clip {
			Unclipped => Signals.const(NoClip)
			Clip(sig) => sig
		}
		{
			wires: layer_columns(props),
			statics: layer_static_pairs(props),
			hover,
			clip,
			images,
			a11y,
			on_buffer_error: props.on_buffer_error,
		}
	}

	## Use a layer described in the enclosing context inside a `state` or
	## `derive` body nested in it.
	lift_layer : LayerSpec(ctx) -> LayerSpec(Signals.In(ctx, s))
	lift_layer = |spec| {
		wires: spec.wires.map(lift_wire),
		statics: spec.statics,
		hover: spec.hover.lift(),
		clip: spec.clip.lift(),
		images: match spec.images {
			NoImages => NoImages
			Images(entries) => Images(entries.lift())
		},
		a11y: spec.a11y,
		on_buffer_error: match spec.on_buffer_error {
			NoHandler => NoHandler
			Handle(handler) => Handle(handler.lift())
		},
	}

	## Emit the `prim-layer` a [LayerSpec] describes. Large columns and
	## geometry travel as binary buffer slots bound through
	## `with_buffer_binding`.
	mount_layer : LayerSpec(ctx) -> Elem(ctx)
	mount_layer = |spec| {
		statics = spec.statics
		a11y = spec.a11y
		wires = spec.wires
		hover = spec.hover
		clip = spec.clip
		images = spec.images
		on_buffer_error = spec.on_buffer_error
		match images {
			NoImages =>
				Primitive.with_buffer_binding(
					|bind, binding| {
						on_err_1 = match on_buffer_error {
							NoHandler => NoHandler
							Handle(handler) => Handle(handler.lift())
						}
						mount_layer_inner(
							bind,
							binding,
							statics,
							a11y,
							wires.map(lift_wire),
							hover.lift(),
							clip.lift(),
							on_err_1,
							[],
						)
					},
				)
			Images(entries) =>
				Signals.state(
					Dict.empty(),
					|img_bindings| {
						entries_1 = entries.lift()
						wires_1 = wires.map(lift_wire)
						hover_1 = hover.lift()
						clip_1 = clip.lift()
						on_err_1 = match on_buffer_error {
							NoHandler => NoHandler
							Handle(handler) => Handle(handler.lift())
						}
						Primitive.with_buffer_binding(
							|bind, binding| {
								entries_2 = entries_1.lift()
								img_bindings_l = img_bindings.lift()
								attachment = Signals.watch(
									{ bindings: img_bindings_l.signal(), entries: entries_2 }.Signals.Signal,
									|{ bindings: map, entries: list }| list.fold(
										[],
										|cmds, entry| match entry.source {
											PackagedImage(_) => cmds
											_ => match map.get(entry.id) {
												Ok(key) if key != 0 => cmds.append(Effect.command(bind_layer_image_command(key, entry.source)))
												_ => cmds
											}
										},
									),
									Signals.ignore({}),
								)
								img_rows = Signals.each(
									entries_2.map(|items| Signals.Rows.distinct(items, |entry| entry.id.to_str())),
									|row| {
										item = row.item()
										img_bind = Signals.on(
											"roc-raster-bind",
											img_bindings_l.lift_row().set_value_by(
												item.map(|e| e.id),
												|map, id, token| map.insert(id, U64.from_str(token) ?? 0),
											),
										)
										asset_attr = Signals.attr_presence(
											"asset",
											item.map(
												|e| match e.source {
													PackagedImage(name) => Present(name)
													_ => Absent
												},
											),
										)
										Signals.element(
											"prim-image",
											[
												Signals.attr("spec-kind", "image"),
												Signals.attr_s("image-id", item.map(|e| e.id.to_str())),
												asset_attr,
												img_bind,
											],
											[],
										)
									},
								)
								on_err_2 = match on_err_1 {
									NoHandler => NoHandler
									Handle(handler) => Handle(handler.lift())
								}
								mount_layer_inner(
									bind,
									binding,
									statics,
									a11y,
									wires_1.map(lift_wire),
									hover_1.lift(),
									clip_1.lift(),
									on_err_2,
									[img_rows, attachment],
								)
							},
						)
					},
				)
		}
	}

	## Emit a `prim-layer` drawing N marks of one kind from columnar data.
	layer : LayerProps(ctx) -> Elem(ctx)
	layer = |props| Primitive.mount_layer(Primitive.layer_spec(props))

	## Mount a reactive `TeaLayerProps` signal inside a Signals island as a single
	## `prim-layer` element (safe as a `Signals.each` row template).
	mount_tea_layer : Signals.Signal(ctx, TeaLayerProps) -> Elem(ctx)
	mount_tea_layer = |l_sig| {
		common_wires = [
			AttrOnly("layer-key", l_sig.map(|l| Present(l.key))),
			AttrOrSlot(
				"layer-fill",
				1,
				l_sig.map(
					|l| match l.fill_gradient {
						Gradient(g) => { attr: Present(Primitive.encode_gradient(tea_gradient_to_gradient(g))), slot: ClearSlot }
						NoGradient => tea_color_plan(l.fill)
					},
				),
			),
			AttrOrSlot("layer-stroke", 2, l_sig.map(|l| tea_color_plan(l.stroke))),
			AttrOrSlot("layer-opacity", 10, l_sig.map(|l| tea_f32_plan(l.opacity, OmitAt(1.0)))),
			AttrOrSlot("layer-stroke-width", 15, l_sig.map(|l| tea_f32_plan(l.stroke_width, OmitAt(1.0)))),
			AttrOrSlot("layer-stroke-dash-index", 16, l_sig.map(|l| tea_u32_plan(l.dash_index, OmitAt(0)))),
			AttrOrSlot("layer-visible", 11, l_sig.map(|l| Primitive.visibility_plan(l.visible))),
			AttrOrSlot(
				"layer-order",
				12,
				l_sig.map(
					|l| match l.order {
						NaturalOrder => { attr: Absent, slot: ClearSlot }
						DrawOrder(_) => Primitive.order_plan(l.order)
					},
				),
			),
			AttrOrSlot(
				"layer-ids",
				13,
				l_sig.map(
					|l| match l.ids {
						DefaultIds => { attr: Absent, slot: ClearSlot }
						Ids(values) => Primitive.u32_column_plan(values)
					},
				),
			),
			AttrOnly("layer-stroke-scaling", l_sig.map(|l| if (l.stroke_scaling != Screen) Present(Primitive.encode_stroke_scaling(l.stroke_scaling)) else Absent)),
			AttrOnly("layer-stroke-join", l_sig.map(|l| if (l.join != Miter) Present(Primitive.encode_stroke_join(l.join)) else Absent)),
			AttrOnly("layer-stroke-cap", l_sig.map(|l| if (l.cap != Butt) Present(Primitive.encode_stroke_cap(l.cap)) else Absent)),
			AttrOnly("layer-stroke-dash", l_sig.map(|l| if (!l.dash.is_empty()) Present(Primitive.encode_dash(l.dash, l.dash_offset)) else Absent)),
			AttrOnly("layer-stroke-dash-palette", l_sig.map(|l| if (!l.dash_palette.is_empty()) Present(Primitive.encode_dash_palette(l.dash_palette)) else Absent)),
			AttrOnly("layer-fill-rule", l_sig.map(|l| if (l.fill_rule != NonZero) Present(Primitive.encode_fill_rule(l.fill_rule)) else Absent)),
			AttrOnly("layer-rect-radius", l_sig.map(|l| if (l.rect_radius > 0.0) Present(l.rect_radius.to_str()) else Absent)),
			AttrOnly("layer-space", l_sig.map(|l| if (l.space != WorldSpace) Present(Primitive.encode_layer_space(l.space)) else Absent)),
			AttrOnly("layer-pick", l_sig.map(|l| if (l.pick != NotPickable) Present(Primitive.encode_pick(l.pick)) else Absent)),
			AttrOnly("layer-hc-preserve-color", l_sig.map(|l| if (l.preserve_color_in_high_contrast) Present("true") else Absent)),
			AttrOnly(
				"a11y-role",
				l_sig.map(
					|l| match l.a11y {
						Unlabelled => Absent
						Labelled(_) => Present("graphics-object")
					},
				),
			),
			AttrOnly(
				"a11y-name",
				l_sig.map(
					|l| match l.a11y {
						Labelled({ name, .. }) if !name.is_empty() => Present(name)
						_ => Absent
					},
				),
			),
			AttrOnly(
				"a11y-role-description",
				l_sig.map(
					|l| match l.a11y {
						Labelled({ role_description, .. }) if !role_description.is_empty() => Present(role_description)
						_ => Absent
					},
				),
			),
		]
		kind_wires = [
			AttrOnly(
				"layer-kind",
				l_sig.map(
					|l| match l.kind {
						Shapes(_) => Present("shapes")
						Rects(_) => Present("rects")
						Lines(_) => Present("lines")
						Symbols(_) => Present("symbols")
						Labels(_) => Present("labels")
						Images(_) => Present("images")
					},
				),
			),
			SlotOnly(
				0,
				l_sig.map(
					|l| match l.kind {
						Shapes(src) | Symbols({ symbol: src, .. }) => Primitive.geometry_data(src)
						_ => ClearSlot
					},
				),
			),
			AttrOrSlot(
				"layer-x",
				3,
				l_sig.map(
					|l| match l.kind {
						Rects({ x, .. }) | Lines({ x, .. }) | Symbols({ x, .. }) | Labels({ x, .. }) | Images({ x, .. }) => Primitive.f32_column_plan(x)
						Shapes(_) => { attr: Absent, slot: ClearSlot }
					},
				),
			),
			AttrOrSlot(
				"layer-y",
				4,
				l_sig.map(
					|l| match l.kind {
						Rects({ y, .. }) | Images({ y, .. }) => tea_f32_plan(y, Always)
						Lines({ y, .. }) | Symbols({ y, .. }) | Labels({ y, .. }) => Primitive.f32_column_plan(y)
						Shapes(_) => { attr: Absent, slot: ClearSlot }
					},
				),
			),
			AttrOrSlot(
				"layer-w",
				5,
				l_sig.map(
					|l| match l.kind {
						Rects({ w, .. }) | Images({ w, .. }) => tea_f32_plan(w, Always)
						_ => { attr: Absent, slot: ClearSlot }
					},
				),
			),
			AttrOrSlot(
				"layer-h",
				6,
				l_sig.map(
					|l| match l.kind {
						Rects({ h, .. }) | Images({ h, .. }) => tea_f32_plan(h, Always)
						_ => { attr: Absent, slot: ClearSlot }
					},
				),
			),
			AttrOrSlot(
				"layer-runs",
				7,
				l_sig.map(
					|l| match l.kind {
						Lines({ runs, .. }) => Primitive.u32_column_plan(runs)
						_ => { attr: Absent, slot: ClearSlot }
					},
				),
			),
			AttrOrSlot(
				"layer-size",
				8,
				l_sig.map(
					|l| match l.kind {
						Symbols({ size, .. }) => tea_f32_plan(size, Always)
						_ => { attr: Absent, slot: ClearSlot }
					},
				),
			),
			AttrOrSlot(
				"layer-rotation",
				9,
				l_sig.map(
					|l| match l.kind {
						Symbols({ rotation, .. }) | Labels({ rotation, .. }) => tea_f32_plan(rotation, OmitAt(0.0))
						_ => { attr: Absent, slot: ClearSlot }
					},
				),
			),
			AttrOrSlot(
				"layer-symbol-index",
				17,
				l_sig.map(
					|l| match l.kind {
						Symbols({ symbol_index, .. }) => tea_u32_plan(symbol_index, OmitAt(0))
						_ => { attr: Absent, slot: ClearSlot }
					},
				),
			),
			AttrOrSlot(
				"layer-text",
				14,
				l_sig.map(
					|l| match l.kind {
						Labels({ text: label_strs, .. }) => Primitive.label_column_plan(label_strs)
						_ => match l.a11y {
							Unlabelled => { attr: Absent, slot: ClearSlot }
							Labelled({ labels, .. }) => Primitive.label_column_plan(labels)
						}
					},
				),
			),
			AttrOnly(
				"layer-size-space",
				l_sig.map(
					|l| match l.kind {
						Symbols({ size_space, .. }) if size_space != Screen => Present(Primitive.encode_size_space(size_space))
						_ => Absent
					},
				),
			),
			AttrOnly(
				"layer-label-anchor",
				l_sig.map(
					|l| match l.kind {
						Labels({ anchor, .. }) if anchor != Center => Present(Primitive.encode_label_anchor(anchor))
						_ => Absent
					},
				),
			),
			AttrOnly(
				"layer-label-offset",
				l_sig.map(
					|l| match l.kind {
						Labels({ offset_x, offset_y, .. }) if offset_x != 0.0 or offset_y != 0.0 => Present("${offset_x.to_str()},${offset_y.to_str()}")
						_ => Absent
					},
				),
			),
			AttrOnly(
				"layer-font-family",
				l_sig.map(
					|l| match l.kind {
						Labels(marks) if !marks.font_family.is_empty() => Present(marks.font_family)
						_ => Absent
					},
				),
			),
			AttrOnly(
				"layer-font-weight",
				l_sig.map(
					|l| match l.kind {
						Labels(marks) if marks.font_weight != 400 => Present(marks.font_weight.to_str())
						_ => Absent
					},
				),
			),
			AttrOnly(
				"layer-text-tabular",
				l_sig.map(
					|l| match l.kind {
						Labels({ numerals: Tabular, .. }) => Present("true")
						_ => Absent
					},
				),
			),
			AttrOnly(
				"layer-label-padding",
				l_sig.map(
					|l| match l.kind {
						Labels({ padding, .. }) if padding != 2.0 => Present(padding.to_str())
						_ => Absent
					},
				),
			),
			AttrOnly(
				"layer-label-collide",
				l_sig.map(
					|l| match l.kind {
						Labels({ collide: NoCollide, .. }) => Present("none")
						_ => Absent
					},
				),
			),
			AttrOnly(
				"layer-font-size",
				l_sig.map(
					|l| match l.kind {
						Labels({ font_size, .. }) => tea_f32_attr_value(font_size, 12.0)
						_ => Absent
					},
				),
			),
			AttrOnly(
				"layer-priority",
				l_sig.map(
					|l| match l.kind {
						Labels({ priority: Priority(values), .. }) if !values.is_empty() => Present(Primitive.encode_f32_list(values))
						_ => Absent
					},
				),
			),
			AttrOnly(
				"layer-image-sampling",
				l_sig.map(
					|l| match l.kind {
						Images({ sampling, .. }) if sampling != Linear => Present(Primitive.encode_image_sampling(sampling))
						_ => Absent
					},
				),
			),
			AttrOnly(
				"layer-image-ids",
				l_sig.map(
					|l| match l.kind {
						Images({ image_ids, .. }) if !image_ids.is_empty() => Present(Primitive.encode_u32_list(image_ids))
						_ => Absent
					},
				),
			),
		]
		images_opt = Images(
			l_sig.map(
				|l| match l.kind {
					Images({ images: ImageEntries(entries), .. }) => entries
					_ => []
				},
			),
		)
		Primitive.mount_layer({
			wires: kind_wires.concat(common_wires),
			statics: [],
			hover: l_sig.map(|l| tea_hover_to_hover(l.hover)),
			clip: l_sig.map(|l| l.clip),
			images: images_opt,
			a11y: default_a11y,
			on_buffer_error: NoHandler,
		})
	}

	## Bind an element to buffer slots (service kind `121`). `build` receives
	## the `roc-buffer-bind` listener to put on the element and the element's
	## binding (`0` until the host delivers its key); pass the binding to
	## `buffer_slot` once per slot the element drives.
	with_buffer_binding : (Attr(Signals.In(ctx, U64)), Signal(Signals.In(ctx, U64), U64) -> Elem(Signals.In(ctx, U64))) -> Elem(ctx)
	with_buffer_binding = |build| Signals.state(
		0.U64,
		|local| build(Signals.on("roc-buffer-bind", local.set_value(|_, token| U64.from_str(token) ?? 0)), local.signal()),
	)

	## Keep one buffer slot of a bound element in step with `data`: send it
	## when it holds bytes or an asset, and clear the slot when `data` becomes
	## `ClearSlot` after holding something. A slot that was never filled sends
	## nothing. Every update carries revision `0`; the host applies updates for
	## one slot in arrival order.
	buffer_slot : Signal(ctx, U64), U16, Signal(ctx, BufferData) -> List(Elem(ctx))
	buffer_slot = |binding, slot, data| [
		Signals.watch(
			{ binding, data }.Signals.Signal,
			|{ binding: key, data: current }| if (key == 0 or current == ClearSlot) [] else [Effect.command(Primitive.buffer_command(key, slot, current))],
			Signals.ignore({}),
		),
		Signals.when(
			data.map(|current| current != ClearSlot),
			|| Signals.on_cleanup("buffer-slot-clear", binding, |key| if (key == 0) [] else [Primitive.buffer_command(key, slot, ClearSlot)]),
			|| Signals.cleanup("buffer-slot-idle"),
		),
	]

	## Service kind `121` command updating one slot of a bound element.
	buffer_command : U64, U16, BufferData -> Effect.Command
	buffer_command = |binding, slot, data| Effect.service_command({
		kind: bind_buffer_kind,
		payload: Primitive.buffer_payload(binding, slot, data),
		handles: match data {
			FileBytes(file) => [FileInternal.blob_handle(file)]
			_ => []
		},
	})

	## `u64 binding, u16 slot, u32 revision, u8 encoding` then the encoding's
	## operands: `0` clear, `1` inline (`u32 len` + bytes), `2` file
	## (`u64 start, u64 len` of the command's one file handle), `3` packaged
	## asset (`u32 len` + UTF-8 name). The revision is always `0`.
	buffer_payload : U64, U16, BufferData -> List(U8)
	buffer_payload = |binding, slot, data| {
		header = ServiceWire.put_u32(put_u16(ServiceWire.put_u64([], binding), slot), 0)
		match data {
			ClearSlot => header.append(0)
			InlineBytes(bytes) => ServiceWire.put_u32(header.append(1), bytes.len().to_u32_wrap()).concat(bytes)
			FileBytes(file) => {
				{ start, len, .. } = FileInternal.file_ref(file)
				ServiceWire.put_u64(ServiceWire.put_u64(header.append(2), start), len)
			}
			PackagedAsset(name) => ServiceWire.put_str(header.append(3), name)
		}
	}

	## Nominal props for `ServiceCommand(122)` mode 0 (`ToIndex`).
	ScrollToIndexProps := {
		target : Str,
		index : U64,
		align : ScrollAlign ?? Nearest,
		behavior : ScrollBehavior ?? Instant,
	}

	## Nominal props for `ServiceCommand(122)` mode 1 (`ToOffset`).
	ScrollToOffsetProps := {
		target : Str,
		x : [KeepOffset, Offset(F64)] ?? KeepOffset,
		y : [KeepOffset, Offset(F64)] ?? KeepOffset,
		behavior : ScrollBehavior ?? Instant,
	}

	## Nominal props for `ServiceCommand(122)` mode 2 (`ByDelta`).
	ScrollByDeltaProps := {
		target : Str,
		dx : F64 ?? 0.0,
		dy : F64 ?? 0.0,
		behavior : ScrollBehavior ?? Instant,
	}

	## Encode `ServiceCommand(122)` (`scene_scroll`) mode 0 (`ToIndex`) binary payload.
	scene_scroll_to_index_payload : ScrollToIndexProps -> List(U8)
	scene_scroll_to_index_payload = |props| {
		align_byte = match props.align {
			Nearest => 0
			Start => 1
			Center => 2
			End => 3
		}
		behavior_byte = encode_scroll_behavior_byte(props.behavior)
		ServiceWire.put_u64(ServiceWire.put_str([0], props.target), props.index)
			.append(align_byte)
			.append(behavior_byte)
	}

	## Encode `ServiceCommand(122)` (`scene_scroll`) mode 1 (`ToOffset`) binary payload.
	scene_scroll_to_offset_payload : ScrollToOffsetProps -> List(U8)
	scene_scroll_to_offset_payload = |props| {
		(x_bit, x_val) = match props.x {
			KeepOffset => (0.U8, 0.0.F64)
			Offset(v) => (1.U8, v)
		}
		(y_bit, y_val) = match props.y {
			KeepOffset => (0.U8, 0.0.F64)
			Offset(v) => (2.U8, v)
		}
		mask = x_bit + y_bit
		base = ServiceWire.put_str([1], props.target).append(mask)
		with_x = ServiceWire.put_u64(base, x_val.to_bits())
		with_y = ServiceWire.put_u64(with_x, y_val.to_bits())
		with_y.append(encode_scroll_behavior_byte(props.behavior))
	}

	## Encode `ServiceCommand(122)` (`scene_scroll`) mode 2 (`ByDelta`) binary payload.
	scene_scroll_by_delta_payload : ScrollByDeltaProps -> List(U8)
	scene_scroll_by_delta_payload = |props| {
		base = ServiceWire.put_str([2], props.target)
		with_dx = ServiceWire.put_u64(base, props.dx.to_bits())
		with_dy = ServiceWire.put_u64(with_dx, props.dy.to_bits())
		with_dy.append(encode_scroll_behavior_byte(props.behavior))
	}

	## Service kind `122` command scrolling a virtual `prim-scroll` to row `index`.
	scroll_to_index_command : ScrollToIndexProps -> Effect.Command
	scroll_to_index_command = |props| Effect.service_command({
		kind: scene_scroll_kind,
		payload: Primitive.scene_scroll_to_index_payload(props),
		handles: [],
	})

	## Service kind `122` command scrolling a `prim-scroll` to exact `F64` DIP offsets.
	scroll_to_offset_command : ScrollToOffsetProps -> Effect.Command
	scroll_to_offset_command = |props| Effect.service_command({
		kind: scene_scroll_kind,
		payload: Primitive.scene_scroll_to_offset_payload(props),
		handles: [],
	})

	## Service kind `122` command scrolling a `prim-scroll` by `(dx, dy)` DIPs.
	scroll_by_delta_command : ScrollByDeltaProps -> Effect.Command
	scroll_by_delta_command = |props| Effect.service_command({
		kind: scene_scroll_kind,
		payload: Primitive.scene_scroll_by_delta_payload(props),
		handles: [],
	})

	## Attribute when a per-mark column has at most 256 entries and encodes to
	## at most 16 KiB, otherwise the binary slot.
	column_transport : U64, U64 -> Transport
	column_transport = |count, text_len| if (count <= 256 and text_len <= 16384) ViaAttr else ViaSlot

	## Plan a per-mark `f32` column (`a,b,c` or `[f32]` LE).
	f32_column_plan : List(F32) -> ColumnPlan
	f32_column_plan = |values| plan_column(values.len(), values.len() != 1, || Primitive.encode_f32_list(values), || Primitive.f32_bytes(values))

	## Plan a per-mark colour column (`#RRGGBBAA;...` or `[u32 0xRRGGBBAA]` LE).
	## Any list containing a host-resolved `Token(_)` always travels as the
	## attribute so the host resolves tokens across theme changes with 0 turns.
	color_column_plan : List(MarkColor) -> ColumnPlan
	color_column_plan = |colors| {
		if colors.is_empty() {
			return { attr: Absent, slot: ClearSlot }
		}
		has_token = colors.any(
			|c| match c {
				Token(_) => Bool.True
				_ => Bool.False
			},
		)
		if has_token {
			{ attr: Present(Primitive.encode_color_list(colors)), slot: ClearSlot }
		} else {
			plan_column(colors.len(), colors.len() != 1, || Primitive.encode_color_list(colors), || Primitive.color_bytes(colors))
		}
	}

	## Plan a `u32` list column (`runs`, `ids`): `a,b,c` or `[u32]` LE.
	u32_column_plan : List(U32) -> ColumnPlan
	u32_column_plan = |values| plan_column(values.len(), Bool.True, || Primitive.encode_u32_list(values), || Primitive.u32_bytes(values))

	## Plan the per-mark label column (`\n`-separated or the slot 14 arena).
	## Labels holding a newline, or a single empty label, need the arena.
	label_column_plan : List(Str) -> ColumnPlan
	label_column_plan = |labels| {
		fits_attr = !labels.any(|label| label.contains("\n")) and labels != [""]
		plan_column(labels.len(), fits_attr, || Primitive.encode_label_list(labels), || Primitive.label_bytes(labels))
	}

	## Plan `layer-visible` / slot 11. Ids always travel as the attribute
	## (`none` for an empty list); a mask always travels as the bitset slot.
	visibility_plan : Visibility -> ColumnPlan
	visibility_plan = |visibility| match visibility {
		AllVisible => { attr: Absent, slot: ClearSlot }
		OnlyIds([]) => { attr: Present("none"), slot: ClearSlot }
		OnlyIds(ids) => { attr: Present(Primitive.encode_u32_list(ids)), slot: ClearSlot }
		VisibleMask(flags) => { attr: Absent, slot: InlineBytes(Primitive.visible_bits(flags)) }
	}

	## Plan `layer-order` / slot 12. An empty order draws nothing, which only
	## the slot can say.
	order_plan : MarkOrder -> ColumnPlan
	order_plan = |order| match order {
		NaturalOrder => { attr: Absent, slot: ClearSlot }
		DrawOrder([]) => { attr: Absent, slot: InlineBytes([]) }
		DrawOrder(indices) => Primitive.u32_column_plan(indices)
	}

	## Slot 0 contents for a geometry source.
	geometry_data : GeometrySource -> BufferData
	geometry_data = |source| match source {
		NoGeometry => ClearSlot
		InlineGeometry(geometry) => InlineBytes(Geometry.to_bytes(geometry))
		AssetGeometry(name) => PackagedAsset(name)
		FileGeometry(file) => FileBytes(file)
	}

	# --- Pure wire encoders (exported for testing & introspection) ---

	encode_dir : Direction -> Str
	encode_dir = |dir| match dir {
		Row => "row"
		Column => "column"
		Stack => "stack"
	}

	encode_align : Align -> Str
	encode_align = |align| match align {
		Start => "start"
		Center => "center"
		End => "end"
		Stretch => "stretch"
	}

	encode_align_self : AlignSelf -> Str
	encode_align_self = |align| match align {
		Auto => "auto"
		Start => "start"
		Center => "center"
		End => "end"
		Stretch => "stretch"
	}

	encode_justify : Justify -> Str
	encode_justify = |justify| match justify {
		Start => "start"
		Center => "center"
		End => "end"
		Between => "between"
	}

	encode_dim : Dim -> Str
	encode_dim = |dim| match dim {
		Auto => "auto"
		Px(px) => px.to_str()
		Pct(pct) => "${pct.to_str()}%"
	}

	encode_inset_dim : Dim -> Str
	encode_inset_dim = |dim| match dim {
		Auto => ""
		Px(px) => px.to_str()
		Pct(pct) => "${pct.to_str()}%"
	}

	encode_edges : Edges -> Str
	encode_edges = |e| "${e.top.to_str()},${e.right.to_str()},${e.bottom.to_str()},${e.left.to_str()}"

	encode_insets : Insets -> Str
	encode_insets = |i| "${encode_inset_dim(i.top)},${encode_inset_dim(i.right)},${encode_inset_dim(i.bottom)},${encode_inset_dim(i.left)}"

	encode_position : Position -> Str
	encode_position = |pos| match pos {
		Relative => "relative"
		Absolute => "absolute"
	}

	## Encode a list of typed CSS Grid tracks into the `layout-grid-tracks` grammar.
	encode_grid_tracks : List(GridTrack) -> Str
	encode_grid_tracks = |tracks| Str.join_with(tracks.map(encode_one_grid_track), " ")

	## Encode a list of CSS Grid tracks as an optional attribute presence.
	encode_grid_tracks_presence : List(GridTrack) -> [Absent, Present(Str)]
	encode_grid_tracks_presence = |tracks| if (tracks.is_empty()) Absent else Present(Primitive.encode_grid_tracks(tracks))

	## Encode `StickyEdge` to its `layout-sticky` wire word (or `Absent` when `NotSticky`).
	encode_sticky_edge : StickyEdge -> [Absent, Present(Str)]
	encode_sticky_edge = |edge| match edge {
		NotSticky => Absent
		StickyTop => Present("top")
		StickyBottom => Present("bottom")
		StickyLeft => Present("left")
		StickyRight => Present("right")
		StickyTopLeft => Present("top-left")
		StickyTopRight => Present("top-right")
		StickyBottomLeft => Present("bottom-left")
		StickyBottomRight => Present("bottom-right")
	}

	## Encode `ScrollbarMode` to its `scrollbar-mode` wire word.
	encode_scrollbar_mode : ScrollbarMode -> Str
	encode_scrollbar_mode = |mode| match mode {
		Overlay => "overlay"
		Gutter => "gutter"
		Hidden => "hidden"
	}

	## Encode `DragAxis` to its `drag-axis` wire word.
	encode_drag_axis : DragAxis -> Str
	encode_drag_axis = |axis| match axis {
		BothAxes => "both"
		HorizontalOnly => "x"
		VerticalOnly => "y"
	}

	## Encode `DragGhost` to its `drag-ghost` wire word.
	encode_drag_ghost : DragGhost -> Str
	encode_drag_ghost = |ghost| match ghost {
		CloneNode => "clone"
		CompactPill(label) => "pill:${label}"
		NoGhost => "none"
	}

	## Encode `DropModes` to its `drop-modes` wire word.
	encode_drop_modes : DropModes -> Str
	encode_drop_modes = |modes| match modes {
		BeforeAfter => "before,after"
		InsideOnly => "inside"
		BeforeAfterInside => "before,after,inside"
	}

	## Encode `DropAxis` to its `drop-axis` wire word.
	encode_drop_axis : DropAxis -> Str
	encode_drop_axis = |axis| match axis {
		AutoAxis => "auto"
		VerticalSplit => "y"
		HorizontalSplit => "x"
	}

	encode_border_width : BorderWidth -> Str
	encode_border_width = |bw| match bw {
		Uniform(w) => w.to_str()
		PerEdge(e) => encode_edges(e)
	}

	encode_cursor : Cursor -> Str
	encode_cursor = |cursor| match cursor {
		Default => "default"
		Pointer => "pointer"
		Text => "text"
		EwResize => "ew-resize"
		NsResize => "ns-resize"
	}

	## True when the transform moves no point (the origin is then irrelevant).
	is_identity_transform : Transform2D -> Bool
	is_identity_transform = |t| t.tx == 0.0 and t.ty == 0.0 and t.rotate_deg == 0.0 and t.sx == 1.0 and t.sy == 1.0

	encode_transform : Transform2D -> Str
	encode_transform = |t| "translate(${t.tx.to_str()},${t.ty.to_str()}) rotate(${t.rotate_deg.to_str()}) scale(${t.sx.to_str()},${t.sy.to_str()}) origin(${t.origin_x_pct.to_str()}%,${t.origin_y_pct.to_str()}%)"

	encode_stroke_join : StrokeJoin -> Str
	encode_stroke_join = |join| match join {
		Miter => "miter"
		Round => "round"
		Bevel => "bevel"
	}

	encode_stroke_cap : StrokeCap -> Str
	encode_stroke_cap = |cap| match cap {
		Butt => "butt"
		Round => "round"
		Square => "square"
	}

	encode_fill_rule : FillRule -> Str
	encode_fill_rule = |rule| match rule {
		NonZero => "nonzero"
		EvenOdd => "evenodd"
	}

	encode_stroke_scaling : StrokeScaling -> Str
	encode_stroke_scaling = |scaling| match scaling {
		World => "world"
		Screen => "screen"
	}

	encode_pick : PickMode -> Str
	encode_pick = |mode| match mode {
		NotPickable => "none"
		PickFill => "fill"
		PickStroke => "stroke"
		PickBounds => "bounds"
		PickVisiblePainted => "visible-painted"
	}

	## `a,b,...[@offset]`; an empty pattern is a solid stroke.
	encode_dash : List(F32), F32 -> Str
	encode_dash = |pattern, offset| {
		lengths = Str.join_with(pattern.map(|len| len.to_str()), ",")
		if (offset == 0.0) lengths else "${lengths}@${offset.to_str()}"
	}

	encode_ease : Ease -> Str
	encode_ease = |ease| match ease {
		Linear => "linear"
		EaseIn => "ease-in"
		EaseOut => "ease-out"
		EaseInOut => "ease-in-out"
	}

	encode_transitions : List(Transition) -> Str
	encode_transitions = |items| Str.join_with(
		items.map(
			|t| {
				base = "${t.prop}:${t.duration_ms.to_str()}:${encode_ease(t.ease)}"
				match t.repeat {
					Once => base
					Loop => "${base}:loop"
				}
			},
		),
		",",
	)

	encode_text_align : TextAlign -> Str
	encode_text_align = |align| match align {
		Start => "start"
		Center => "center"
		End => "end"
	}

	encode_text_wrap : TextWrap -> Str
	encode_text_wrap = |wrap| match wrap {
		Wrap => "wrap"
		NoWrap => "nowrap"
		Ellipsis => "ellipsis"
	}

	encode_shape_bars : List(ShapeBar) -> Str
	encode_shape_bars = |bars| Str.join_with(
		bars.map(
			|bar|
				"${bar.x.to_str()},${bar.y.to_str()},${bar.w.to_str()},${bar.h.to_str()},${bar.r.to_str()},${SystemFacts.format_rgba(bar.color)}",
		),
		";",
	)

	encode_scroll_axis : ScrollAxis -> Str
	encode_scroll_axis = |axis| match axis {
		Y => "y"
		X => "x"
		Both => "both"
	}

	encode_text_edit_mode : TextEditMode -> Str
	encode_text_edit_mode = |mode| match mode {
		Plain => "plain"
		Password => "password"
	}

	encode_wheel_policy : WheelPolicy -> Str
	encode_wheel_policy = |policy| match policy {
		Default => "default"
		CaptureWhenFocused => "capture-when-focused"
	}

	encode_selection_range : SelectionRange -> Str
	encode_selection_range = |range| "${range.anchor.to_str()},${range.focus.to_str()}"

	encode_role : Role -> Str
	encode_role = |role| match role {
		Status => "status"
		Button => "button"
		Link => "link"
		CheckBox => "checkbox"
		Radio => "radio"
		Slider => "slider"
		TextInput => "text-input"
		Group => "group"
		Region => "region"
		Heading => "heading"
		Progress => "progress"
		Disclosure => "disclosure"
		Label => "label"
		Generic => "generic"
		Image => "image"
		TabList => "tab-list"
		Tab => "tab"
		ComboBox => "combo-box"
		ListBox => "list-box"
		ListBoxOption => "list-box-option"
		Toolbar => "toolbar"
		Table => "table"
		Grid => "grid"
		TreeGrid => "tree-grid"
		Header => "header"
		Row => "row"
		Cell => "cell"
		ColumnHeader => "column-header"
		RowHeader => "row-header"
		Tree => "tree"
		TreeItem => "tree-item"
		Menu => "menu"
		MenuItem => "menu-item"
		Dialog => "dialog"
		Tooltip => "tooltip"
		Splitter => "splitter"
		GraphicsDocument => "graphics-document"
		GraphicsObject => "graphics-object"
		GraphicsSymbol => "graphics-symbol"
		Figure => "figure"
		List => "list"
		ListItem => "list-item"
		RowGroup => "row-group"
		MenuBar => "menu-bar"
		Navigation => "navigation"
		TabPanel => "tab-panel"
		Alert => "alert"
		SpinButton => "spin-button"
	}

	encode_live : Live -> Str
	encode_live = |live| match live {
		Off => "off"
		Polite => "polite"
		Assertive => "assertive"
	}

	encode_checked : CheckedState -> Str
	encode_checked = |state| match state {
		Unchecked => "false"
		Checked => "true"
		Mixed => "mixed"
	}

	encode_a11y_actions : List(A11yActionKind) -> Str
	encode_a11y_actions = |actions| Str.join_with(
		actions.map(
			|action| match action {
				Click => "click"
				Focus => "focus"
				SetValue => "set-value"
				Increment => "increment"
				Decrement => "decrement"
				Expand => "expand"
				Collapse => "collapse"
				Select => "select"
				AddToSelection => "add-to-selection"
				RemoveFromSelection => "remove-from-selection"
			},
		),
		",",
	)

	encode_capture : CapturePointer -> Str
	encode_capture = |capture| match capture {
		NoCapture => "none"
		CaptureOnPress => "on-press"
	}

	encode_image_fit : ImageFit -> Str
	encode_image_fit = |fit| match fit {
		Contain => "contain"
		Cover => "cover"
		Fill => "fill"
	}

	encode_canvas_fit : CanvasFit -> Str
	encode_canvas_fit = |fit| match fit {
		Contain => "contain"
		Cover => "cover"
		Fill => "fill"
		NoFit => "none"
	}

	## `x,y,w,h`.
	encode_world_rect : Geometry.WorldRect -> Str
	encode_world_rect = |r| "${r.x.to_str()},${r.y.to_str()},${r.w.to_str()},${r.h.to_str()}"

	## `tx,ty,scale_x,scale_y` (canonical 4-float wire format).
	encode_viewport : Viewport -> Str
	encode_viewport = |v| "${v.tx.to_str()},${v.ty.to_str()},${v.scale_x.to_str()},${v.scale_y.to_str()}"

	encode_layer_space : LayerSpace -> Str
	encode_layer_space = |space| match space {
		WorldSpace => "world"
		ScreenSpace => "screen"
	}

	encode_axis_lock : AxisLock -> Str
	encode_axis_lock = |axis| match axis {
		Both => "both"
		X => "x"
		Y => "y"
	}

	encode_brush_axis : BrushAxis -> Str
	encode_brush_axis = |axis| match axis {
		BrushX => "x"
		BrushY => "y"
		BrushXY => "xy"
	}

	encode_drag_mode : DragMode -> Str
	encode_drag_mode = |mode| match mode {
		DragPan => "pan"
		DragBrush(BrushX) => "brush-x"
		DragBrush(BrushY) => "brush-y"
		DragBrush(BrushXY) => "brush-xy"
		DragLasso => "lasso"
	}

	encode_layer_clip : LayerClip -> [Absent, Present(Str)]
	encode_layer_clip = |clip| match clip {
		NoClip => Absent
		ClipRect(rect) => Present(Primitive.encode_world_rect(rect))
	}

	encode_brush_style : BrushStyle -> [Absent, Present(Str)]
	encode_brush_style = |style| match style {
		HostBrushStyle => Absent
		BrushStyle({ fill, stroke }) => Present("${Primitive.encode_mark_color(fill)};${Primitive.encode_mark_color(stroke)}")
	}

	encode_scale_bar : ScaleBarConfig -> [Absent, Present(Str)]
	encode_scale_bar = |config| match config {
		NoScaleBar => Absent
		ScaleBar(sb) =>
			if sb.meters_per_world_unit <= 0.0 {
				Absent
			} else {
				units_w = match sb.units {
					Metric => "metric"
					Imperial => "imperial"
					Dual => "dual"
				}
				anchor_w = match sb.anchor {
					BottomRight => "bottom-right"
					BottomLeft => "bottom-left"
				}
				var $parts = ["units:${units_w}", "meters:${sb.meters_per_world_unit.to_str()}"]
				if sb.anchor != BottomRight {
					$parts = $parts.append("anchor:${anchor_w}")
				}
				if sb.margin_x != 12.0 or sb.margin_y != 12.0 {
					$parts = $parts.append("margin:${sb.margin_x.to_str()},${sb.margin_y.to_str()}")
				}
				if sb.max_width_dip != 140.0 {
					$parts = $parts.append("max-width:${sb.max_width_dip.to_str()}")
				}
				Present(Str.join_with($parts, ";"))
			}
	}

	encode_image_sampling : ImageSampling -> Str
	encode_image_sampling = |sampling| match sampling {
		Nearest => "nearest"
		Linear => "linear"
	}

	encode_dash_palette : List(List(F32)) -> Str
	encode_dash_palette = |palette| Str.join_with(
		palette.map(|pattern| if (pattern.is_empty()) "solid" else Primitive.encode_dash(pattern, 0.0)),
		"|",
	)

	## `none`, or `;`-separated interaction tokens (`pan`, `bounds:*`,
	## `pan-axis:*`, `zoom:*`, `zoom-y:*`, `zoom-axis:*`, `wheel:*`, `inertia`,
	## `drag:*`, `shift-brush:*`, `alt-lasso:*`, `lasso-step:*`).
	encode_interaction : Interaction -> Str
	encode_interaction = |policy| {
		pan = match policy.pan {
			NoPan => []
			Pan(ClampToWorld) => ["pan", "bounds:clamp"]
			Pan(Unbounded) => ["pan", "bounds:unbounded"]
		}
		pan_axis = if (policy.pan != NoPan and policy.pan_axis != Both) ["pan-axis:${Primitive.encode_axis_lock(policy.pan_axis)}"] else []
		zoom = match policy.zoom {
			NoZoom => []
			Zoom({ min, max }) => ["zoom:${min.to_str()}..${max.to_str()}"]
		}
		zoom_y = match policy.zoom_y {
			SameAsX => []
			ZoomY({ min, max }) => ["zoom-y:${min.to_str()}..${max.to_str()}"]
		}
		zoom_axis = if (policy.zoom != NoZoom and policy.zoom_axis != Both) ["zoom-axis:${Primitive.encode_axis_lock(policy.zoom_axis)}"] else []
		drag = if (policy.drag != DragPan) ["drag:${Primitive.encode_drag_mode(policy.drag)}"] else []
		shift_brush = match policy.shift_brush {
			NoShiftBrush => []
			ShiftBrush(axis) => ["shift-brush:${Primitive.encode_brush_axis(axis)}"]
		}
		alt_lasso = match policy.alt_lasso {
			NoAltLasso => []
			AltLassoPoly => ["alt-lasso:poly"]
		}
		lasso_step = if ((policy.drag == DragLasso or policy.alt_lasso == AltLassoPoly) and policy.lasso_step_dip != 4.0) ["lasso-step:${policy.lasso_step_dip.to_str()}"] else []
		if pan.is_empty() and zoom.is_empty() and drag.is_empty() and shift_brush.is_empty() and alt_lasso.is_empty() {
			return "none"
		}
		wheel = match policy.wheel {
			WheelScrollsPage => "wheel:scroll"
			WheelZooms => "wheel:zoom"
			CtrlWheelZooms => "wheel:ctrl-zoom"
		}
		inertia = if (policy.inertia) ["inertia"] else []
		Str.join_with(
			pan
				.concat(pan_axis)
				.concat(zoom)
				.concat(zoom_y)
				.concat(zoom_axis)
				.append(wheel)
				.concat(inertia)
				.concat(drag)
				.concat(shift_brush)
				.concat(alt_lasso)
				.concat(lasso_step),
			";",
		)
	}

	## `#RRGGBBAA;#RRGGBBAA` (outer then inner), or absent for the host's.
	encode_focus_ring : FocusRingColors -> [Absent, Present(Str)]
	encode_focus_ring = |ring| match ring {
		HostFocusRing => Absent
		FocusRing({ outer, inner }) => Present("${SystemFacts.format_rgba(outer)};${SystemFacts.format_rgba(inner)}")
	}

	## `linear(<angle_deg>,<color>@<offset>,...)` or
	## `radial(<cx>,<cy>,<r>,<color>@<offset>,...)`, offsets clamped to `0..1`.
	encode_gradient : Gradient -> Str
	encode_gradient = |gradient| {
		stops = |list| list.map(|stop| "${Primitive.encode_mark_color(stop.color)}@${clamp_unit(stop.offset).to_str()}")
		match gradient {
			Linear({ angle_deg, stops: list }) => "linear(${Str.join_with([angle_deg.to_str()].concat(stops(list)), ",")})"
			Radial({ cx, cy, r, stops: list }) => "radial(${Str.join_with([cx.to_str(), cy.to_str(), r.to_str()].concat(stops(list)), ",")})"
		}
	}

	encode_size_space : SizeSpace -> Str
	encode_size_space = |space| match space {
		Screen => "screen"
		World => "world"
	}

	encode_label_anchor : LabelAnchor -> Str
	encode_label_anchor = |anchor| match anchor {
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

	## Pack a colour as `0xRRGGBBAA`.
	pack_rgba : Rgba -> U32
	pack_rgba = |c| c.r.to_u32().shl_wrap(24).bitwise_or(c.g.to_u32().shl_wrap(16)).bitwise_or(c.b.to_u32().shl_wrap(8)).bitwise_or(c.a.to_u32())

	## `#RRGGBBAA` or `@token`; `NoColor` is `#00000000`.
	encode_mark_color : MarkColor -> Str
	encode_mark_color = |color| match color {
		NoColor => "#00000000"
		Color(c) => SystemFacts.format_rgba(c)
		Token(tok) => tok
	}

	## `;`-separated `#RRGGBBAA` or `@token` per mark.
	encode_color_list : List(MarkColor) -> Str
	encode_color_list = |colors| Str.join_with(colors.map(Primitive.encode_mark_color), ";")

	## `,`-separated `f32` values.
	encode_f32_list : List(F32) -> Str
	encode_f32_list = |values| Str.join_with(values.map(|v| v.to_str()), ",")

	## `,`-separated `u32` values.
	encode_u32_list : List(U32) -> Str
	encode_u32_list = |values| Str.join_with(values.map(|v| v.to_str()), ",")

	## `\n`-separated labels.
	encode_label_list : List(Str) -> Str
	encode_label_list = |labels| Str.join_with(labels, "\n")

	## `[u32 0xRRGGBBAA]` little-endian; `NoColor` is `0`.
	color_bytes : List(MarkColor) -> List(U8)
	color_bytes = |colors| colors.fold(
		List.with_capacity(colors.len() * 4),
		|bytes, color| match color {
			NoColor => ServiceWire.put_u32(bytes, 0)
			Color(c) => ServiceWire.put_u32(bytes, Primitive.pack_rgba(c))
			Token(_) => ServiceWire.put_u32(bytes, 0)
		},
	)

	## `[f32]` little-endian.
	f32_bytes : List(F32) -> List(U8)
	f32_bytes = |values| values.fold(List.with_capacity(values.len() * 4), |bytes, v| ServiceWire.put_u32(bytes, v.to_bits()))

	## `[u32]` little-endian.
	u32_bytes : List(U32) -> List(U8)
	u32_bytes = |values| values.fold(List.with_capacity(values.len() * 4), |bytes, v| ServiceWire.put_u32(bytes, v))

	## One bit per mark, LSB first, `ceil(N / 8)` bytes.
	visible_bits : List(Bool) -> List(U8)
	visible_bits = |flags| {
		var $out = List.with_capacity((flags.len() + 7) // 8)
		var $byte = 0.U8
		var $bit = 0.U8
		for flag in flags {
			if flag {
				$byte = $byte.bitwise_or((1.U8).shl_wrap($bit))
			}
			$bit = $bit + 1
			if $bit == 8 {
				$out = $out.append($byte)
				$byte = 0
				$bit = 0
			}
		}
		if ($bit > 0) $out.append($byte) else $out
	}

	## `u32 count`, `[u32 offset; count + 1]` (first `0`, last the arena
	## length), then the UTF-8 arena.
	label_bytes : List(Str) -> List(U8)
	label_bytes = |labels| {
		var $offsets = ServiceWire.put_u32(ServiceWire.put_u32([], labels.len().to_u32_wrap()), 0)
		var $arena = []
		for label in labels {
			$arena = $arena.concat(label.to_utf8())
			$offsets = ServiceWire.put_u32($offsets, $arena.len().to_u32_wrap())
		}
		$offsets.concat($arena)
	}

	# --- Event payload decoders ---

	## Decode `x_frac,y_frac,x_dip,y_dip,button` into a [PointerEvent].
	decode_pointer : Str -> Try(PointerEvent, PointerDecodeError)
	decode_pointer = |payload| {
		parts = payload.split_on(",")
		match parts {
			[xf_s, yf_s, xd_s, yd_s, btn_s] => {
				x_frac = parse_finite_f64(xf_s) ? |err| InvalidCoord(XFrac, err)
				y_frac = parse_finite_f64(yf_s) ? |err| InvalidCoord(YFrac, err)
				x_dip = parse_finite_f64(xd_s) ? |err| InvalidCoord(XDip, err)
				y_dip = parse_finite_f64(yd_s) ? |err| InvalidCoord(YDip, err)
				button = U8.from_str(btn_s) ? |_| InvalidButton(btn_s)
				Ok(PointerEvent.{ x_frac, y_frac, x_dip, y_dip, button })
			}
			_ => Err(WrongFieldCount(parts.len()))
		}
	}

	## Decode `<key>|<mods>` into a [KeyEvent].
	decode_key : Str -> Try(KeyEvent, KeyDecodeError)
	decode_key = |payload| {
		(key, mods_part) = if payload.starts_with("||") {
			("|", payload.drop_prefix("||"))
		} else {
			match payload.split_on("|") {
				[k, m] => (k, m)
				_ => return Err(InvalidFormat(payload))
			}
		}
		if key.is_empty() {
			return Err(EmptyKey)
		}
		mods = parse_key_mods(mods_part) ? |UnknownModifier(token)| UnknownModifier(token)
		Ok(KeyEvent.{ key, mods })
	}

	## Decode `click` | `increment` | `decrement` | `expand` | `collapse` |
	## `select` | `add-to-selection` | `remove-from-selection` |
	## `set-value:<f64>` | `mark:<layer>:<mark_id>:<click|focus>` into an
	## [A11yActionEvent]. A layer key may itself contain `:`.
	decode_a11y_action : Str -> Try(A11yActionEvent, A11yActionDecodeError)
	decode_a11y_action = |payload|
		if payload == "click" {
			Ok(Click)
		} else if payload == "increment" {
			Ok(Increment)
		} else if payload == "decrement" {
			Ok(Decrement)
		} else if payload == "expand" {
			Ok(Expand)
		} else if payload == "collapse" {
			Ok(Collapse)
		} else if payload == "select" {
			Ok(Select)
		} else if payload == "add-to-selection" {
			Ok(AddToSelection)
		} else if payload == "remove-from-selection" {
			Ok(RemoveFromSelection)
		} else if payload.starts_with("set-value:") {
			raw = payload.drop_prefix("set-value:")
			val = parse_finite_f64(raw) ? |err| InvalidSetValue(err)
			Ok(SetValue(val))
		} else if payload.starts_with("mark:") {
			decode_mark_action(payload)
		} else {
			Err(UnknownAction(payload))
		}

	## Decode `x,y,view_w,view_h,content_w,content_h` into a [ScrollEvent].
	decode_scroll : Str -> Try(ScrollEvent, ScrollDecodeError)
	decode_scroll = |payload| {
		parts = payload.split_on(",")
		match parts {
			[x_s, y_s, vw_s, vh_s, cw_s, ch_s] => {
				x = parse_finite_f64(x_s) ? |err| InvalidField(X, err)
				y = parse_finite_f64(y_s) ? |err| InvalidField(Y, err)
				view_w = parse_finite_f64(vw_s) ? |err| InvalidField(ViewW, err)
				view_h = parse_finite_f64(vh_s) ? |err| InvalidField(ViewH, err)
				content_w = parse_finite_f64(cw_s) ? |err| InvalidField(ContentW, err)
				content_h = parse_finite_f64(ch_s) ? |err| InvalidField(ContentH, err)
				Ok(ScrollEvent.{ x, y, view_w, view_h, content_w, content_h })
			}
			_ => Err(WrongFieldCount(parts.len()))
		}
	}

	## Decode `<anchor>,<focus>` into a [SelectionRange] (Unicode scalar indices).
	decode_selection_change : Str -> Try(SelectionRange, SelectionDecodeError)
	decode_selection_change = |payload| {
		parts = payload.split_on(",")
		match parts {
			[anchor_s, focus_s] => {
				anchor = U64.from_str(anchor_s.trim()) ? |_| InvalidAnchor(anchor_s)
				focus = U64.from_str(focus_s.trim()) ? |_| InvalidFocus(focus_s)
				Ok(SelectionRange.{ anchor, focus })
			}
			_ => Err(WrongFieldCount(parts.len()))
		}
	}

	## Decode `<dx>,<dy>,<mods>` into a [WheelEvent].
	decode_wheel : Str -> Try(WheelEvent, WheelDecodeError)
	decode_wheel = |payload| {
		parts = payload.split_on(",")
		match parts {
			[dx_s, dy_s, .. as mod_parts] if !mod_parts.is_empty() => {
				dx = parse_finite_f64(dx_s) ? |err| InvalidDelta(Dx, err)
				dy = parse_finite_f64(dy_s) ? |err| InvalidDelta(Dy, err)
				mods_raw = Str.join_with(mod_parts, ",")
				mods = parse_key_mods(mods_raw) ? |UnknownModifier(token)| InvalidMods(UnknownModifier(token))
				Ok(WheelEvent.{ dx, dy, mods })
			}
			_ => Err(WrongFieldCount(parts.len()))
		}
	}

	## Decode `start,count,total,scroll_y,view_height` into a [ViewportWindowEvent].
	decode_viewport_window : Str -> Try(ViewportWindowEvent, ViewportWindowError)
	decode_viewport_window = |payload| {
		parts = payload.split_on(",")
		match parts {
			[start_s, count_s, total_s, sy_s, vh_s] => {
				start = U64.from_str(start_s) ? |_| InvalidUnsigned(Start, start_s)
				count = U64.from_str(count_s) ? |_| InvalidUnsigned(Count, count_s)
				total = U64.from_str(total_s) ? |_| InvalidUnsigned(Total, total_s)
				scroll_y = parse_finite_f64(sy_s) ? |err| InvalidFloat(ScrollY, err)
				view_height = parse_finite_f64(vh_s) ? |err| InvalidFloat(ViewHeight, err)
				Ok(ViewportWindowEvent.{ start, count, total, scroll_y, view_height })
			}
			_ => Err(WrongFieldCount(parts.len()))
		}
	}

	## Decode NUL-delimited `drag-start` payload (`source_key\0channel`).
	decode_drag_start : Str -> Try(DragStartEvent, DragDropError)
	decode_drag_start = |payload| {
		parts = payload.split_on("\u(0000)")
		match parts {
			[source_key, channel] => {
				if source_key.is_empty() {
					return Err(EmptyField(SourceKey))
				}
				if channel.is_empty() {
					return Err(EmptyField(Channel))
				}
				Ok(DragStartEvent.{ source_key, channel })
			}
			_ => Err(WrongFieldCount(parts.len()))
		}
	}

	## Decode NUL-delimited `drag-over` payload (`source_key\0target_key\0channel\0placement`).
	decode_drag_over : Str -> Try(DragOverEvent, DragDropError)
	decode_drag_over = |payload| {
		parts = payload.split_on("\u(0000)")
		match parts {
			[source_key, target_key, channel, place_s] => {
				if source_key.is_empty() {
					return Err(EmptyField(SourceKey))
				}
				if target_key.is_empty() {
					return Err(EmptyField(TargetKey))
				}
				if channel.is_empty() {
					return Err(EmptyField(Channel))
				}
				placement = decode_drop_placement(place_s)?
				Ok(DragOverEvent.{ source_key, target_key, channel, placement })
			}
			_ => Err(WrongFieldCount(parts.len()))
		}
	}

	## Decode NUL-delimited `drop` payload (`source_key\0target_key\0channel\0placement`).
	decode_drop : Str -> Try(DropEvent, DragDropError)
	decode_drop = |payload| {
		parts = payload.split_on("\u(0000)")
		match parts {
			[source_key, target_key, channel, place_s] => {
				if source_key.is_empty() {
					return Err(EmptyField(SourceKey))
				}
				if target_key.is_empty() {
					return Err(EmptyField(TargetKey))
				}
				if channel.is_empty() {
					return Err(EmptyField(Channel))
				}
				placement = decode_drop_placement(place_s)?
				Ok(DropEvent.{ source_key, target_key, channel, placement })
			}
			_ => Err(WrongFieldCount(parts.len()))
		}
	}

	## Decode NUL-delimited `drag-end` payload (`source_key\0channel\0accepted|cancelled`).
	decode_drag_end : Str -> Try(DragEndEvent, DragDropError)
	decode_drag_end = |payload| {
		parts = payload.split_on("\u(0000)")
		match parts {
			[source_key, channel, outcome_s] => {
				if source_key.is_empty() {
					return Err(EmptyField(SourceKey))
				}
				if channel.is_empty() {
					return Err(EmptyField(Channel))
				}
				outcome = match outcome_s {
					"accepted" => Ok(Accepted)
					"cancelled" => Ok(Cancelled)
					_ => Err(UnknownOutcome(outcome_s))
				}?
				Ok(DragEndEvent.{ source_key, channel, outcome })
			}
			_ => Err(WrongFieldCount(parts.len()))
		}
	}

	## Decode a `mark-*` payload
	## (`layer|id|world_x|world_y|dip_x|dip_y|button|mods|pointer`).
	decode_mark : MarkEventKind, Str -> Try(MarkEvent, MarkDecodeError)
	decode_mark = |kind, payload| {
		parts = payload.split_on("|")
		match parts {
			[layer_key, id_s, wx_s, wy_s, dx_s, dy_s, btn_s, mods_s, pointer_s] => {
				if layer_key.is_empty() {
					return Err(EmptyLayer)
				}
				id = U32.from_str(id_s) ? |_| InvalidMarkId(id_s)
				world_x = parse_finite_f64(wx_s) ? |err| InvalidCoord(err)
				world_y = parse_finite_f64(wy_s) ? |err| InvalidCoord(err)
				dip_x = parse_finite_f64(dx_s) ? |err| InvalidCoord(err)
				dip_y = parse_finite_f64(dy_s) ? |err| InvalidCoord(err)
				button = U8.from_str(btn_s) ? |_| InvalidButton(btn_s)
				mods = parse_key_mods(mods_s) ? |UnknownModifier(token)| InvalidMods(UnknownModifier(token))
				pointer = if pointer_s == "mouse" {
					Mouse
				} else if pointer_s == "pen" {
					Pen
				} else if pointer_s == "touch" {
					Touch
				} else {
					return Err(InvalidPointerKind(pointer_s))
				}
				Ok(MarkEvent.{ layer: layer_key, id, kind, world_x, world_y, dip_x, dip_y, button, mods, pointer })
			}
			_ => Err(WrongFieldCount(parts.len()))
		}
	}

	## Decode a `buffer-error` payload (`<slot>:<word>`).
	decode_buffer_error : Str -> Try(BufferErrorEvent, BufferErrorDecodeError)
	decode_buffer_error = |payload| match payload.split_on(":") {
		[slot_s, word] => {
			slot = U16.from_str(slot_s) ? |_| InvalidSlot(slot_s)
			error = if word == "too-large" {
				TooLarge
			} else if word == "invalid-bytes" {
				InvalidBytes
			} else if word == "unknown-slot" {
				UnknownSlot
			} else if word == "unsupported" {
				Unsupported
			} else if word == "non-finite" {
				NonFinite
			} else if word == "unreadable" {
				Unreadable
			} else {
				return Err(UnknownError(word))
			}
			Ok(BufferErrorEvent.{ slot, error })
		}
		_ => Err(InvalidFormat(payload))
	}

	## Decode a `viewport-change` payload
	## (`<phase>,<tx>,<ty>,<scale_x>,<scale_y>,<source>,<momentum>`).
	decode_viewport_change : Str -> Try(ViewportChange, ViewportDecodeError)
	decode_viewport_change = |payload| {
		parts = payload.split_on(",")
		match parts {
			[phase_s, tx_s, ty_s, sx_s, sy_s, source_s, momentum_s] => {
				phase = parse_viewport_phase(phase_s) ? |p| InvalidPhase(p)
				tx = parse_f32(tx_s) ? |err| InvalidNumber(err)
				ty = parse_f32(ty_s) ? |err| InvalidNumber(err)
				scale_x = parse_f32(sx_s) ? |err| InvalidNumber(err)
				scale_y = parse_f32(sy_s) ? |err| InvalidNumber(err)
				source = if source_s == "pointer" {
					Pointer
				} else if source_s == "wheel" {
					Wheel
				} else if source_s == "touchpad" {
					Touchpad
				} else if source_s == "touch" {
					Touch
				} else if source_s == "keyboard" {
					Keyboard
				} else if source_s == "app" {
					App
				} else {
					return Err(InvalidSource(source_s))
				}
				momentum = if momentum_s == "true" {
					Bool.True
				} else if momentum_s == "false" {
					Bool.False
				} else {
					return Err(InvalidMomentum(momentum_s))
				}
				Ok(ViewportChange.{ phase, viewport: Geometry.Viewport.{ tx, ty, scale_x, scale_y }, source, momentum })
			}
			_ => Err(WrongFieldCount(parts.len()))
		}
	}

	## Decode a `brush-change` payload
	## (`phase|axis|x0|y0|x1|y1|dip_x0|dip_y0|dip_x1|dip_y1|mods`).
	decode_brush_change : Str -> Try(BrushEvent, BrushDecodeError)
	decode_brush_change = |payload| {
		parts = payload.split_on("|")
		match parts {
			[phase_s, axis_s, x0_s, y0_s, x1_s, y1_s, dx0_s, dy0_s, dx1_s, dy1_s, mods_s] => {
				phase = parse_viewport_phase(phase_s) ? |p| InvalidPhase(p)
				axis = if axis_s == "x" {
					BrushX
				} else if axis_s == "y" {
					BrushY
				} else if axis_s == "xy" {
					BrushXY
				} else {
					return Err(InvalidAxis(axis_s))
				}
				x0 = parse_f32(x0_s) ? |err| InvalidCoord(err)
				y0 = parse_f32(y0_s) ? |err| InvalidCoord(err)
				x1 = parse_f32(x1_s) ? |err| InvalidCoord(err)
				y1 = parse_f32(y1_s) ? |err| InvalidCoord(err)
				dx0 = parse_f32(dx0_s) ? |err| InvalidCoord(err)
				dy0 = parse_f32(dy0_s) ? |err| InvalidCoord(err)
				dx1 = parse_f32(dx1_s) ? |err| InvalidCoord(err)
				dy1 = parse_f32(dy1_s) ? |err| InvalidCoord(err)
				mods = parse_key_mods(mods_s) ? |UnknownModifier(token)| InvalidMods(UnknownModifier(token))
				Ok(
					BrushEvent.{
						phase,
						axis,
						world: Geometry.WorldRect.{ x: x0, y: y0, w: x1 - x0, h: y1 - y0 },
						dip: Geometry.WorldRect.{ x: dx0, y: dy0, w: dx1 - dx0, h: dy1 - dy0 },
						mods,
					},
				)
			}
			_ => Err(WrongFieldCount(parts.len()))
		}
	}

	## Decode a `lasso-change` payload (`phase|world_points|dip_points|mods`).
	decode_lasso_change : Str -> Try(LassoEvent, LassoDecodeError)
	decode_lasso_change = |payload| {
		parts = payload.split_on("|")
		match parts {
			[phase_s, world_s, dip_s, mods_s] => {
				phase = parse_viewport_phase(phase_s) ? |p| InvalidPhase(p)
				world_points = parse_lasso_points(world_s) ? |bad| InvalidPoint(bad)
				dip_points = parse_lasso_points(dip_s) ? |bad| InvalidPoint(bad)
				mods = parse_key_mods(mods_s) ? |UnknownModifier(token)| InvalidMods(UnknownModifier(token))
				Ok(LassoEvent.{ phase, world_points, dip_points, mods })
			}
			_ => Err(WrongFieldCount(parts.len()))
		}
	}

}

bool_word : Bool -> Str
bool_word = |value| if (value) "true" else "false"

parse_finite_f64 : Str -> Try(F64, Primitive.FloatError)
parse_finite_f64 = |text| {
	value = F64.from_str(text) ? |_| InvalidFloat(text)
	# NaN fails `value == value`; infinities fail bounded magnitude check.
	if !(value == value and value >= -1.0e300 and value <= 1.0e300) {
		return Err(NonFinite(text))
	}
	Ok(value)
}

## A finite float that fits in `F32`.
parse_f32 : Str -> Try(F32, Primitive.FloatError)
parse_f32 = |text| {
	value = parse_finite_f64(text)?
	if value < -3.4e38 or value > 3.4e38 {
		return Err(NonFinite(text))
	}
	Ok(value.to_f32_wrap())
}

## `mark:<layer>:<mark_id>:<click|focus>`; the layer key is everything
## between the prefix and the last two fields.
decode_mark_action : Str -> Try(Primitive.A11yActionEvent, Primitive.A11yActionDecodeError)
decode_mark_action = |payload| {
	fields = payload.drop_prefix("mark:").split_on(":")
	count = fields.len()
	if count < 3 {
		return Err(UnknownAction(payload))
	}
	layer = Str.join_with(fields.take_first(count - 2), ":")
	id_s = fields.get(count - 2) ?? ""
	verb = fields.get(count - 1) ?? ""
	if layer.is_empty() {
		return Err(UnknownAction(payload))
	}
	mark_id = U32.from_str(id_s) ? |_| InvalidMarkId(id_s)
	if verb == "click" {
		Ok(MarkClick({ layer, mark_id }))
	} else if verb == "focus" {
		Ok(MarkFocus({ layer, mark_id }))
	} else {
		Err(UnknownAction(payload))
	}
}

clamp_unit : F32 -> F32
clamp_unit = |value| if (value > 1.0) 1.0 else if (value >= 0.0) value else 0.0

parse_key_mods : Str -> Try(Primitive.KeyMods, [UnknownModifier(Str)])
parse_key_mods = |raw| {
	if raw.is_empty() {
		return Ok(Primitive.KeyMods.{})
	}
	var $ctrl = Bool.False
	var $alt = Bool.False
	var $shift = Bool.False
	var $meta = Bool.False
	normalized = raw.replace_each("+", ",")
	for part in normalized.split_on(",") {
		token = part.trim()
		if token == "ctrl" or token == "Ctrl" or token == "CTRL" {
			$ctrl = Bool.True
		} else if token == "alt" or token == "Alt" or token == "ALT" {
			$alt = Bool.True
		} else if token == "shift" or token == "Shift" or token == "SHIFT" {
			$shift = Bool.True
		} else if token == "meta" or token == "Meta" or token == "META" or token == "win" or token == "Win" {
			$meta = Bool.True
		} else {
			return Err(UnknownModifier(token))
		}
	}
	Ok(Primitive.KeyMods.{ ctrl: $ctrl, alt: $alt, shift: $shift, meta: $meta })
}

has_non_zero_edges : Primitive.Edges -> Bool
has_non_zero_edges = |e| e.top != 0.0 or e.right != 0.0 or e.bottom != 0.0 or e.left != 0.0

has_any_inset : Primitive.Insets -> Bool
has_any_inset = |i| i.top != Auto or i.right != Auto or i.bottom != Auto or i.left != Auto

has_border_width : Primitive.BorderWidth -> Bool
has_border_width = |bw| match bw {
	Uniform(w) => w > 0.0
	PerEdge(e) => has_non_zero_edges(e)
}

optional_str : Str -> [Absent, Present(Str)]
optional_str = |s| if (s.is_empty()) Absent else Present(s)

optional_transform : Primitive.Transform2D -> [Absent, Present(Str)]
optional_transform = |t| if (Primitive.is_identity_transform(t)) Absent else Present(Primitive.encode_transform(t))

optional_dim : Primitive.Dim -> [Absent, Present(Str)]
optional_dim = |d| match d {
	Auto => Absent
	_ => Present(Primitive.encode_dim(d))
}

default_layout : Primitive.Layout
default_layout = Primitive.Layout.{}

default_paint : Primitive.Paint
default_paint = Primitive.Paint.{}

default_a11y : Primitive.A11y
default_a11y = Primitive.A11y.{}

default_font_family : Str
default_font_family = "Segoe UI Variable Text"

default_text_color : Primitive.Rgba
default_text_color = SystemFacts.rgb(0x1A, 0x1A, 0x1A)

## `host-scene` `TextProps::default().color` / `TextEditProps::default().color` (`#FFFFFFFF`).
host_default_text_color : Primitive.Rgba
host_default_text_color = SystemFacts.rgb(0xFF, 0xFF, 0xFF)

## `host-scene` `TextEditProps::default().placeholder_color`.
host_default_placeholder_color : Primitive.Rgba
host_default_placeholder_color = SystemFacts.rgba(0xFF, 0xFF, 0xFF, 138)

## `host-scene` `TextEditProps::default().selection_color`.
host_default_selection_color : Primitive.Rgba
host_default_selection_color = SystemFacts.rgba(96, 205, 255, 110)

append_all : List(a), List(a) -> List(a)
append_all = |dst, src| {
	if src.is_empty() {
		return dst
	}
	var $out = dst
	for item in src {
		$out = $out.append(item)
	}
	$out
}

append_non_empty_with : List(a), name, Str, (name, Str -> a) -> List(a)
	where [name.from_quote : Str -> Try(name, _)]
append_non_empty_with = |attrs, name, value, mk|
	if (value.is_empty()) attrs else attrs.append(mk(name, value))

append_static_layout_attrs : List(Attr(ctx)), Primitive.Layout -> List(Attr(ctx))
append_static_layout_attrs = |attrs, l| encode_static_layout_attrs_with(attrs, l, Signals.attr)

encode_static_layout_attrs_with : List(a), Primitive.Layout, (name, Str -> a) -> List(a)
	where [name.from_quote : Str -> Try(name, _)]
encode_static_layout_attrs_with = |attrs, l, mk| {
	if l == default_layout {
		return attrs
	}
	var $out = attrs
	if l.dir != Column {
		$out = $out.append(mk("layout-dir", Primitive.encode_dir(l.dir)))
	}
	if !l.gap_token.is_empty() {
		$out = $out.append(mk("layout-gap", l.gap_token))
	} else if l.gap != 0.0 {
		$out = $out.append(mk("layout-gap", l.gap.to_str()))
	}
	if !l.pad_token.is_empty() {
		$out = $out.append(mk("layout-pad", l.pad_token))
	} else if has_non_zero_edges(l.pad) {
		$out = $out.append(mk("layout-pad", Primitive.encode_edges(l.pad)))
	}
	if has_non_zero_edges(l.layout_margin) {
		$out = $out.append(mk("layout-margin", Primitive.encode_edges(l.layout_margin)))
	}
	if l.align != Stretch {
		$out = $out.append(mk("layout-align", Primitive.encode_align(l.align)))
	}
	if l.align_self != Auto {
		$out = $out.append(mk("layout-align-self", Primitive.encode_align_self(l.align_self)))
	}
	if l.fill_w {
		$out = $out.append(mk("layout-fill-w", "true"))
	}
	if l.justify != Start {
		$out = $out.append(mk("layout-justify", Primitive.encode_justify(l.justify)))
	}
	if l.grow != 0.0 {
		$out = $out.append(mk("layout-grow", l.grow.to_str()))
	}
	if l.shrink != 1.0 {
		$out = $out.append(mk("layout-shrink", l.shrink.to_str()))
	}
	match l.w {
		Auto => {
			$out = append_non_empty_with($out, "layout-w", l.w_token, mk)
		}
		dim => {
			$out = $out.append(mk("layout-w", Primitive.encode_dim(dim)))
		}
	}
	match l.h {
		Auto => {
			$out = append_non_empty_with($out, "layout-h", l.h_token, mk)
		}
		dim => {
			$out = $out.append(mk("layout-h", Primitive.encode_dim(dim)))
		}
	}
	match l.min_w {
		Auto => {}
		dim => {
			$out = $out.append(mk("layout-min-w", Primitive.encode_dim(dim)))
		}
	}
	match l.min_h {
		Auto => {
			$out = append_non_empty_with($out, "layout-min-h", l.min_h_token, mk)
		}
		dim => {
			$out = $out.append(mk("layout-min-h", Primitive.encode_dim(dim)))
		}
	}
	match l.max_w {
		Auto => {}
		dim => {
			$out = $out.append(mk("layout-max-w", Primitive.encode_dim(dim)))
		}
	}
	match l.max_h {
		Auto => {}
		dim => {
			$out = $out.append(mk("layout-max-h", Primitive.encode_dim(dim)))
		}
	}
	if l.pos == Absolute {
		$out = $out.append(mk("layout-pos", "absolute"))
	}
	if has_any_inset(l.inset) {
		$out = $out.append(mk("layout-inset", Primitive.encode_insets(l.inset)))
	}
	if l.wrap {
		$out = $out.append(mk("layout-wrap", "wrap"))
	}
	if l.stack_below > 0.0 {
		$out = $out.append(mk("layout-stack-below", l.stack_below.to_str()))
	}
	match Primitive.encode_grid_tracks_presence(l.grid_tracks) {
		Absent => {}
		Present(tracks) => {
			$out = $out.append(mk("layout-grid-tracks", tracks))
		}
	}
	match Primitive.encode_grid_tracks_presence(l.grid_row_tracks) {
		Absent => {}
		Present(tracks) => {
			$out = $out.append(mk("layout-grid-row-tracks", tracks))
		}
	}
	match l.grid_col_start {
		AutoPlace => {}
		Line(n) => {
			if n >= 1 {
				$out = $out.append(mk("layout-grid-col-start", n.to_str()))
			}
		}
	}
	if l.grid_col_span > 1 {
		$out = $out.append(mk("layout-grid-col-span", l.grid_col_span.to_str()))
	}
	match l.grid_row_start {
		AutoPlace => {}
		Line(n) => {
			if n >= 1 {
				$out = $out.append(mk("layout-grid-row-start", n.to_str()))
			}
		}
	}
	if l.grid_row_span > 1 {
		$out = $out.append(mk("layout-grid-row-span", l.grid_row_span.to_str()))
	}
	match Primitive.encode_sticky_edge(l.sticky) {
		Absent => {}
		Present(edge) => {
			$out = $out.append(mk("layout-sticky", edge))
		}
	}
	if l.row_gap > 0.0 {
		$out = $out.append(mk("layout-row-gap", l.row_gap.to_str()))
	}
	if l.col_gap > 0.0 {
		$out = $out.append(mk("layout-col-gap", l.col_gap.to_str()))
	}
	$out
}

append_static_paint_attrs : List(Attr(ctx)), Primitive.Paint -> List(Attr(ctx))
append_static_paint_attrs = |attrs, p| encode_static_paint_attrs_with(attrs, p, Signals.attr)

encode_static_paint_attrs_with : List(a), Primitive.Paint, (name, Str -> a) -> List(a)
	where [name.from_quote : Str -> Try(name, _)]
encode_static_paint_attrs_with = |attrs, p, mk| {
	if p == default_paint {
		return attrs
	}
	var $out = attrs
	match (p.gradient, p.fill) {
		(Gradient(gradient), _) => {
			$out = $out.append(mk("fill", Primitive.encode_gradient(gradient)))
		}
		(NoGradient, Color(c)) => {
			$out = $out.append(mk("fill", SystemFacts.format_rgba(c)))
		}
		(NoGradient, NoFill) => {
			$out = append_non_empty_with($out, "fill", p.fill_token, mk)
		}
	}
	match p.border_color {
		Color(c) => {
			$out = $out.append(mk("border-color", SystemFacts.format_rgba(c)))
		}
		NoBorder => {
			$out = append_non_empty_with($out, "border-color", p.border_token, mk)
		}
	}
	if has_border_width(p.border_width) {
		$out = $out.append(mk("border-width", Primitive.encode_border_width(p.border_width)))
	}
	if p.radius > 0.0 {
		$out = $out.append(mk("radius", p.radius.to_str()))
	}
	if p.opacity != 1.0 {
		$out = $out.append(mk("opacity", p.opacity.to_str()))
	}
	if p.scale != 1.0 {
		$out = $out.append(mk("scale", p.scale.to_str()))
	}
	if p.clip {
		$out = $out.append(mk("clip", "true"))
	}
	if p.cursor != Default {
		$out = $out.append(mk("cursor", Primitive.encode_cursor(p.cursor)))
	}
	if !p.transitions.is_empty() {
		$out = $out.append(mk("transition", Primitive.encode_transitions(p.transitions)))
	}
	if !Primitive.is_identity_transform(p.transform) {
		$out = $out.append(mk("transform", Primitive.encode_transform(p.transform)))
	}
	$out = append_non_empty_with($out, "hover-fill", p.hover_fill, mk)
	$out = append_non_empty_with($out, "pressed-fill", p.pressed_fill, mk)
	$out = append_non_empty_with($out, "disabled-fill", p.disabled_fill, mk)
	$out = append_non_empty_with($out, "focus-fill", p.focus_fill, mk)
	$out = append_non_empty_with($out, "hover-border-color", p.hover_border, mk)
	$out = append_non_empty_with($out, "pressed-border-color", p.pressed_border, mk)
	$out = append_non_empty_with($out, "disabled-border-color", p.disabled_border, mk)
	$out = append_non_empty_with($out, "focus-border-color", p.focus_border, mk)
	$out = append_non_empty_with($out, "hover-color", p.hover_color, mk)
	$out = append_non_empty_with($out, "pressed-color", p.pressed_color, mk)
	$out = append_non_empty_with($out, "disabled-color", p.disabled_color, mk)
	$out = append_non_empty_with($out, "focus-color", p.focus_color, mk)
	$out
}

append_static_text_paint_attrs : List(Attr(ctx)), Primitive.TextPaint -> List(Attr(ctx))
append_static_text_paint_attrs = |attrs, s| encode_static_text_paint_attrs_with(attrs, s, Signals.attr)

encode_static_text_paint_attrs_with : List(a), Primitive.TextPaint, (name, Str -> a) -> List(a)
	where [name.from_quote : Str -> Try(name, _)]
encode_static_text_paint_attrs_with = |attrs, s, mk| {
	var $out = attrs
	$out = append_non_empty_with($out, "text-style", s.text_style, mk)
	$out = append_non_empty_with($out, "text-tone", s.text_tone, mk)
	if !s.font_family.is_empty() and s.font_family != default_font_family {
		$out = $out.append(mk("font-family", s.font_family))
	}
	if s.font_size != 14.0 {
		$out = $out.append(mk("font-size", s.font_size.to_str()))
	}
	if s.font_weight != 400 {
		$out = $out.append(mk("font-weight", s.font_weight.to_str()))
	}
	if !s.color_token.is_empty() {
		$out = $out.append(mk("color", s.color_token))
	} else if !s.text_tone.is_empty() {
		if s.color != default_text_color {
			$out = $out.append(mk("color", SystemFacts.format_rgba(s.color)))
		}
	} else if s.color != host_default_text_color {
		$out = $out.append(mk("color", SystemFacts.format_rgba(s.color)))
	}
	if s.align != Start {
		$out = $out.append(mk("text-align", Primitive.encode_text_align(s.align)))
	}
	if s.wrap != Wrap {
		$out = $out.append(mk("text-wrap", Primitive.encode_text_wrap(s.wrap)))
	}
	if s.line_height > 0.0 {
		$out = $out.append(mk("text-line-height", s.line_height.to_str()))
	}
	match s.slant {
		Normal => {}
		Italic => {
			$out = $out.append(mk("text-italic", "true"))
		}
	}
	match s.numerals {
		Proportional => {}
		Tabular => {
			$out = $out.append(mk("text-tabular", "true"))
		}
	}
	$out = append_non_empty_with($out, "hover-color", s.hover_color, mk)
	$out = append_non_empty_with($out, "pressed-color", s.pressed_color, mk)
	$out = append_non_empty_with($out, "disabled-color", s.disabled_color, mk)
	$out = append_non_empty_with($out, "focus-color", s.focus_color, mk)
	$out
}

append_static_shape_paint_attrs : List(Attr(ctx)), Primitive.ShapePaint -> List(Attr(ctx))
append_static_shape_paint_attrs = |attrs, s| encode_static_shape_paint_attrs_with(attrs, s, Signals.attr)

encode_static_shape_paint_attrs_with : List(a), Primitive.ShapePaint, (name, Str -> a) -> List(a)
	where [name.from_quote : Str -> Try(name, _)]
encode_static_shape_paint_attrs_with = |attrs, s, mk| {
	var $out = attrs
	match s.kind {
		Path(path) => {
			# `ShapeKind::Path` is host-scene's default; omit redundant `shape-kind="path"`.
			$out = append_non_empty_with($out, "shape-path", path, mk)
		}
		Bars(bars) => {
			$out = $out.append(mk("shape-kind", "bars"))
			if !bars.is_empty() {
				$out = $out.append(mk("shape-bars", Primitive.encode_shape_bars(bars)))
			}
		}
		Circle => {
			$out = $out.append(mk("shape-kind", "circle"))
		}
	}
	match s.fill {
		Color(c) => {
			$out = $out.append(mk("fill", SystemFacts.format_rgba(c)))
		}
		NoFill => {
			$out = append_non_empty_with($out, "fill", s.fill_token, mk)
		}
	}
	match s.stroke_color {
		Color(c) => {
			$out = $out.append(mk("stroke-color", SystemFacts.format_rgba(c)))
		}
		NoStroke => {
			$out = append_non_empty_with($out, "stroke-color", s.stroke_token, mk)
		}
	}
	if s.stroke_width > 0.0 {
		$out = $out.append(mk("stroke-width", s.stroke_width.to_str()))
	}
	if s.stroke_join != Round {
		$out = $out.append(mk("stroke-join", Primitive.encode_stroke_join(s.stroke_join)))
	}
	if s.stroke_cap != Round {
		$out = $out.append(mk("stroke-cap", Primitive.encode_stroke_cap(s.stroke_cap)))
	}
	if !s.dash.is_empty() {
		$out = $out.append(mk("stroke-dash", Primitive.encode_dash(s.dash, s.dash_offset)))
	}
	if s.fill_rule != NonZero {
		$out = $out.append(mk("fill-rule", Primitive.encode_fill_rule(s.fill_rule)))
	}
	if s.stroke_scaling != World {
		$out = $out.append(mk("stroke-scaling", Primitive.encode_stroke_scaling(s.stroke_scaling)))
	}
	if s.opacity != 1.0 {
		$out = $out.append(mk("opacity", s.opacity.to_str()))
	}
	if s.scale != 1.0 {
		$out = $out.append(mk("scale", s.scale.to_str()))
	}
	if s.cursor != Default {
		$out = $out.append(mk("cursor", Primitive.encode_cursor(s.cursor)))
	}
	if !s.transitions.is_empty() {
		$out = $out.append(mk("transition", Primitive.encode_transitions(s.transitions)))
	}
	if !Primitive.is_identity_transform(s.transform) {
		$out = $out.append(mk("transform", Primitive.encode_transform(s.transform)))
	}
	$out = append_non_empty_with($out, "hover-fill", s.hover_fill, mk)
	$out = append_non_empty_with($out, "pressed-fill", s.pressed_fill, mk)
	$out = append_non_empty_with($out, "disabled-fill", s.disabled_fill, mk)
	$out = append_non_empty_with($out, "focus-fill", s.focus_fill, mk)
	$out
}

append_static_text_edit_style_attrs : List(Attr(ctx)), Primitive.TextEditStyle -> List(Attr(ctx))
append_static_text_edit_style_attrs = |attrs, s| encode_static_text_edit_style_attrs_with(attrs, s, Signals.attr)

encode_static_text_edit_style_attrs_with : List(a), Primitive.TextEditStyle, (name, Str -> a) -> List(a)
	where [name.from_quote : Str -> Try(name, _)]
encode_static_text_edit_style_attrs_with = |attrs, s, mk| {
	var $out = attrs
	if !s.font_family.is_empty() and s.font_family != default_font_family {
		$out = $out.append(mk("font-family", s.font_family))
	}
	if s.font_size != 14.0 {
		$out = $out.append(mk("font-size", s.font_size.to_str()))
	}
	if s.text_align != Start {
		$out = $out.append(mk("text-align", Primitive.encode_text_align(s.text_align)))
	}
	if s.numerals == Tabular {
		$out = $out.append(mk("text-tabular", "true"))
	}
	if !s.color_token.is_empty() {
		$out = $out.append(mk("color", s.color_token))
	} else if s.color != host_default_text_color {
		$out = $out.append(mk("color", SystemFacts.format_rgba(s.color)))
	}
	if !s.placeholder_color_token.is_empty() {
		$out = $out.append(mk("placeholder-color", s.placeholder_color_token))
	} else if s.placeholder_color != host_default_placeholder_color {
		$out = $out.append(mk("placeholder-color", SystemFacts.format_rgba(s.placeholder_color)))
	}
	if !s.selection_color_token.is_empty() {
		$out = $out.append(mk("selection-color", s.selection_color_token))
	} else if s.selection_color != host_default_selection_color {
		$out = $out.append(mk("selection-color", SystemFacts.format_rgba(s.selection_color)))
	}
	if !s.caret_color_token.is_empty() {
		$out = $out.append(mk("caret-color", s.caret_color_token))
	} else if s.caret_color != host_default_text_color {
		$out = $out.append(mk("caret-color", SystemFacts.format_rgba(s.caret_color)))
	}
	$out
}

append_static_a11y_attrs : List(Attr(ctx)), Primitive.A11y -> List(Attr(ctx))
append_static_a11y_attrs = |attrs, a| encode_static_a11y_attrs_with(attrs, a, Signals.attr)

encode_static_a11y_attrs_with : List(a), Primitive.A11y, (name, Str -> a) -> List(a)
	where [name.from_quote : Str -> Try(name, _)]
encode_static_a11y_attrs_with = |attrs, a, mk| {
	if a == default_a11y {
		return attrs
	}
	var $out = attrs
	$out = append_non_empty_with($out, "a11y-id", a.id, mk)
	match a.role {
		NoRole => {}
		Role(role) => {
			$out = $out.append(mk("a11y-role", Primitive.encode_role(role)))
		}
	}
	$out = append_non_empty_with($out, "a11y-name", a.name, mk)
	$out = append_non_empty_with($out, "a11y-description", a.description, mk)
	if a.live != Off {
		$out = $out.append(mk("a11y-live", Primitive.encode_live(a.live)))
	}
	if a.disabled {
		$out = $out.append(mk("a11y-disabled", "true"))
	}
	match a.expanded {
		Unset => {}
		Expanded(open) => {
			$out = $out.append(mk("a11y-expanded", bool_word(open)))
		}
	}
	match a.checked {
		Unset => {}
		Checked(state) => {
			$out = $out.append(mk("a11y-checked", Primitive.encode_checked(state)))
		}
	}
	match a.selected {
		NotSelectable => {}
		Selected(sel) => {
			$out = $out.append(mk("a11y-selected", bool_word(sel)))
		}
	}
	if a.invalid {
		$out = $out.append(mk("a11y-invalid", "true"))
	}
	if a.read_only {
		$out = $out.append(mk("a11y-read-only", "true"))
	}
	match a.value_now {
		Unset => {}
		Val(v) => {
			$out = $out.append(mk("a11y-value-now", v.to_str()))
		}
	}
	match a.value_min {
		Unset => {}
		Val(v) => {
			$out = $out.append(mk("a11y-value-min", v.to_str()))
		}
	}
	match a.value_max {
		Unset => {}
		Val(v) => {
			$out = $out.append(mk("a11y-value-max", v.to_str()))
		}
	}
	match a.value_step {
		Unset => {}
		Val(v) => {
			$out = $out.append(mk("a11y-value-step", v.to_str()))
		}
	}
	$out = append_non_empty_with($out, "a11y-value-text", a.value_text, mk)
	$out = append_non_empty_with($out, "a11y-labelled-by", a.labelled_by, mk)
	$out = append_non_empty_with($out, "a11y-described-by", a.described_by, mk)
	if !a.actions.is_empty() {
		$out = $out.append(mk("a11y-actions", Primitive.encode_a11y_actions(a.actions)))
	}
	if a.hidden {
		$out = $out.append(mk("a11y-hidden", "true"))
	}
	$out = append_non_empty_with($out, "a11y-role-description", a.role_description, mk)
	match a.pos_in_set {
		Unset => {}
		Pos(n) => {
			$out = $out.append(mk("a11y-pos-in-set", n.to_str()))
		}
	}
	match a.set_size {
		Unset => {}
		Size(n) => {
			$out = $out.append(mk("a11y-set-size", n.to_str()))
		}
	}
	if a.landmark {
		$out = $out.append(mk("a11y-landmark", "true"))
	}
	if a.required {
		$out = $out.append(mk("a11y-required", "true"))
	}
	$out = append_non_empty_with($out, "a11y-active-descendant", a.active_descendant, mk)
	$out = append_non_empty_with($out, "a11y-controls", a.controls, mk)
	$out
}

static_input_attr_count : Primitive.StaticInput(ctx) -> U64
static_input_attr_count = |input| {
	var $n = 0.U64
	match input.focusable {
		NotFocusable => {}
		_ => {
			$n = $n + 1
		}
	}
	match input.capture_pointer {
		NoCapture => {}
		CaptureOnPress => {
			$n = $n + 1
		}
	}
	match input.pick {
		Auto => {}
		Pick(_) => {
			$n = $n + 1
		}
	}
	match input.wheel_policy {
		Default => {}
		CaptureWhenFocused => {
			$n = $n + 1
		}
	}
	match input.on_click {
		NoHandler => {}
		_ => {
			$n = $n + 1
		}
	}
	match input.on_pointer_down {
		NoHandler => {}
		Handle(_) => {
			$n = $n + 1
		}
	}
	match input.on_pointer_move {
		NoHandler => {}
		Handle(_) => {
			$n = $n + 1
		}
	}
	match input.on_pointer_up {
		NoHandler => {}
		Handle(_) => {
			$n = $n + 1
		}
	}
	match input.on_hover_change {
		NoHandler => {}
		Handle(_) => {
			$n = $n + 1
		}
	}
	match input.on_focus_change {
		NoHandler => {}
		Handle(_) => {
			$n = $n + 1
		}
	}
	match input.on_key_down {
		NoHandler => {}
		Handle(_) => {
			$n = $n + 1
		}
	}
	match input.on_key_up {
		NoHandler => {}
		Handle(_) => {
			$n = $n + 1
		}
	}
	match input.on_wheel {
		NoHandler => {}
		Handle(_) => {
			$n = $n + 1
		}
	}
	match input.on_a11y_action {
		NoHandler => {}
		Handle(_) => {
			$n = $n + 1
		}
	}
	$n
}

append_static_input_attrs : List(Attr(ctx)), Primitive.StaticInput(ctx) -> List(Attr(ctx))
append_static_input_attrs = |attrs, input| {
	var $out = attrs
	match input.focusable {
		NotFocusable => {}
		Focusable => {
			$out = $out.append(Signals.attr("focusable", "true"))
		}
		FocusableS(sig) => {
			$out = $out.append(Signals.attr_presence("focusable", sig.map(|f| if (f) Present("true") else Absent)))
		}
	}
	match input.capture_pointer {
		NoCapture => {}
		CaptureOnPress => {
			$out = $out.append(Signals.attr("capture-pointer", "on-press"))
		}
	}
	match input.pick {
		Auto => {}
		Pick(mode) => {
			$out = $out.append(Signals.attr("pick", Primitive.encode_pick(mode)))
		}
	}
	match input.wheel_policy {
		Default => {}
		CaptureWhenFocused => {
			$out = $out.append(Signals.attr("wheel-policy", Primitive.encode_wheel_policy(CaptureWhenFocused)))
		}
	}
	match input.on_click {
		NoHandler => {}
		OnClick(handler) => {
			$out = $out.append(Signals.on_click(handler))
		}
		OnClickRaw(handler) => {
			$out = $out.append(Signals.on("click", handler))
		}
	}
	match input.on_pointer_down {
		NoHandler => {}
		Handle(handler) => {
			$out = $out.append(Signals.on("pointer-down", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_pointer(p))))
		}
	}
	match input.on_pointer_move {
		NoHandler => {}
		Handle(handler) => {
			$out = $out.append(Signals.on("pointer-move", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_pointer(p))))
		}
	}
	match input.on_pointer_up {
		NoHandler => {}
		Handle(handler) => {
			$out = $out.append(Signals.on("pointer-up", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_pointer(p))))
		}
	}
	match input.on_hover_change {
		NoHandler => {}
		Handle(handler) => {
			$out = $out.append(Signals.on("hover-change", handler.from_payload_by(Signals.const({}), |_, p| p == "true")))
		}
	}
	match input.on_focus_change {
		NoHandler => {}
		Handle(handler) => {
			$out = $out.append(Signals.on("focus-change", handler.from_payload_by(Signals.const({}), |_, p| p == "true")))
		}
	}
	match input.on_key_down {
		NoHandler => {}
		Handle(handler) => {
			$out = $out.append(Signals.on("key-down", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_key(p))))
		}
	}
	match input.on_key_up {
		NoHandler => {}
		Handle(handler) => {
			$out = $out.append(Signals.on("key-up", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_key(p))))
		}
	}
	match input.on_wheel {
		NoHandler => {}
		Handle(handler) => {
			$out = $out.append(Signals.on("wheel", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_wheel(p))))
		}
	}
	match input.on_a11y_action {
		NoHandler => {}
		Handle(handler) => {
			$out = $out.append(Signals.on("a11y-action", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_a11y_action(p))))
		}
	}
	$out
}

append_layout_attrs : List(Attr(ctx)), Signal(ctx, Primitive.Layout) -> List(Attr(ctx))
append_layout_attrs = |attrs, sig| {
	var $out = attrs
	$out = $out.append(Signals.attr_s("layout-dir", sig.map(|l| Primitive.encode_dir(l.dir))))
	$out = $out.append(Signals.attr_presence("layout-gap", sig.map(|l| if (!l.gap_token.is_empty()) Present(l.gap_token) else if (l.gap != 0.0) Present(l.gap.to_str()) else Absent)))
	$out = $out.append(Signals.attr_presence("layout-pad", sig.map(|l| if (!l.pad_token.is_empty()) Present(l.pad_token) else if (has_non_zero_edges(l.pad)) Present(Primitive.encode_edges(l.pad)) else Absent)))
	$out = $out.append(Signals.attr_presence("layout-margin", sig.map(|l| if (has_non_zero_edges(l.layout_margin)) Present(Primitive.encode_edges(l.layout_margin)) else Absent)))
	$out = $out.append(Signals.attr_s("layout-align", sig.map(|l| Primitive.encode_align(l.align))))
	$out = $out.append(Signals.attr_presence("layout-align-self", sig.map(|l| if (l.align_self != Auto) Present(Primitive.encode_align_self(l.align_self)) else Absent)))
	$out = $out.append(Signals.attr_presence("layout-fill-w", sig.map(|l| if (l.fill_w) Present("true") else Absent)))
	$out = $out.append(Signals.attr_s("layout-justify", sig.map(|l| Primitive.encode_justify(l.justify))))
	$out = $out.append(Signals.attr_presence("layout-grow", sig.map(|l| if (l.grow != 0.0) Present(l.grow.to_str()) else Absent)))
	$out = $out.append(Signals.attr_presence("layout-shrink", sig.map(|l| if (l.shrink != 1.0) Present(l.shrink.to_str()) else Absent)))
	$out = $out.append(
		Signals.attr_presence(
			"layout-w",
			sig.map(
				|l| match l.w {
					Auto => optional_str(l.w_token)
					dim => Present(Primitive.encode_dim(dim))
				},
			),
		),
	)
	$out = $out.append(
		Signals.attr_presence(
			"layout-h",
			sig.map(
				|l| match l.h {
					Auto => optional_str(l.h_token)
					dim => Present(Primitive.encode_dim(dim))
				},
			),
		),
	)
	$out = $out.append(Signals.attr_presence("layout-min-w", sig.map(|l| optional_dim(l.min_w))))
	$out = $out.append(
		Signals.attr_presence(
			"layout-min-h",
			sig.map(
				|l| match l.min_h {
					Auto => optional_str(l.min_h_token)
					dim => Present(Primitive.encode_dim(dim))
				},
			),
		),
	)
	$out = $out.append(Signals.attr_presence("layout-max-w", sig.map(|l| optional_dim(l.max_w))))
	$out = $out.append(Signals.attr_presence("layout-max-h", sig.map(|l| optional_dim(l.max_h))))
	$out = $out.append(Signals.attr_presence("layout-pos", sig.map(|l| if (l.pos == Absolute) Present("absolute") else Absent)))
	$out = $out.append(Signals.attr_presence("layout-inset", sig.map(|l| if (has_any_inset(l.inset)) Present(Primitive.encode_insets(l.inset)) else Absent)))
	$out = $out.append(Signals.attr_presence("layout-wrap", sig.map(|l| if (l.wrap) Present("wrap") else Absent)))
	$out = $out.append(Signals.attr_presence("layout-stack-below", sig.map(|l| if (l.stack_below > 0.0) Present(l.stack_below.to_str()) else Absent)))
	$out = $out.append(Signals.attr_presence("layout-grid-tracks", sig.map(|l| Primitive.encode_grid_tracks_presence(l.grid_tracks))))
	$out = $out.append(Signals.attr_presence("layout-grid-row-tracks", sig.map(|l| Primitive.encode_grid_tracks_presence(l.grid_row_tracks))))
	$out = $out.append(
		Signals.attr_presence(
			"layout-grid-col-start",
			sig.map(
				|l| match l.grid_col_start {
					AutoPlace => Absent
					Line(n) => if (n >= 1) Present(n.to_str()) else Absent
				},
			),
		),
	)
	$out = $out.append(Signals.attr_presence("layout-grid-col-span", sig.map(|l| if (l.grid_col_span > 1) Present(l.grid_col_span.to_str()) else Absent)))
	$out = $out.append(
		Signals.attr_presence(
			"layout-grid-row-start",
			sig.map(
				|l| match l.grid_row_start {
					AutoPlace => Absent
					Line(n) => if (n >= 1) Present(n.to_str()) else Absent
				},
			),
		),
	)
	$out = $out.append(Signals.attr_presence("layout-grid-row-span", sig.map(|l| if (l.grid_row_span > 1) Present(l.grid_row_span.to_str()) else Absent)))
	$out = $out.append(Signals.attr_presence("layout-sticky", sig.map(|l| Primitive.encode_sticky_edge(l.sticky))))
	$out = $out.append(Signals.attr_presence("layout-row-gap", sig.map(|l| if (l.row_gap > 0.0) Present(l.row_gap.to_str()) else Absent)))
	$out = $out.append(Signals.attr_presence("layout-col-gap", sig.map(|l| if (l.col_gap > 0.0) Present(l.col_gap.to_str()) else Absent)))
	$out
}

append_paint_attrs : List(Attr(ctx)), Signal(ctx, Primitive.Paint) -> List(Attr(ctx))
append_paint_attrs = |attrs, sig| {
	var $out = attrs
	$out = $out.append(
		Signals.attr_presence(
			"fill",
			sig.map(
				|p| match (p.gradient, p.fill) {
					(Gradient(gradient), _) => Present(Primitive.encode_gradient(gradient))
					(NoGradient, NoFill) => optional_str(p.fill_token)
					(NoGradient, Color(c)) => Present(SystemFacts.format_rgba(c))
				},
			),
		),
	)
	$out = $out.append(
		Signals.attr_presence(
			"border-color",
			sig.map(
				|p| match p.border_color {
					NoBorder => optional_str(p.border_token)
					Color(c) => Present(SystemFacts.format_rgba(c))
				},
			),
		),
	)
	$out = $out.append(
		Signals.attr_presence(
			"border-width",
			sig.map(|p| if (has_border_width(p.border_width)) Present(Primitive.encode_border_width(p.border_width)) else Absent),
		),
	)
	$out = $out.append(Signals.attr_presence("radius", sig.map(|p| if (p.radius > 0.0) Present(p.radius.to_str()) else Absent)))
	$out = $out.append(Signals.attr_presence("opacity", sig.map(|p| if (p.opacity != 1.0) Present(p.opacity.to_str()) else Absent)))
	$out = $out.append(Signals.attr_presence("scale", sig.map(|p| if (p.scale != 1.0) Present(p.scale.to_str()) else Absent)))
	$out = $out.append(Signals.attr_presence("clip", sig.map(|p| if (p.clip) Present("true") else Absent)))
	$out = $out.append(Signals.attr_presence("cursor", sig.map(|p| if (p.cursor != Default) Present(Primitive.encode_cursor(p.cursor)) else Absent)))
	$out = $out.append(Signals.attr_presence("transition", sig.map(|p| if (p.transitions.is_empty()) Absent else Present(Primitive.encode_transitions(p.transitions)))))
	$out = $out.append(Signals.attr_presence("transform", sig.map(|p| optional_transform(p.transform))))
	$out
}

append_text_paint_attrs : List(Attr(ctx)), Signal(ctx, Primitive.TextPaint) -> List(Attr(ctx))
append_text_paint_attrs = |attrs, sig| {
	var $out = attrs
	$out = $out.append(Signals.attr_s("font-family", sig.map(|s| s.font_family)))
	$out = $out.append(Signals.attr_s("font-size", sig.map(|s| s.font_size.to_str())))
	$out = $out.append(Signals.attr_s("font-weight", sig.map(|s| s.font_weight.to_str())))
	$out = $out.append(Signals.attr_s("color", sig.map(|s| if (!s.color_token.is_empty()) s.color_token else SystemFacts.format_rgba(s.color))))
	$out = $out.append(Signals.attr_s("text-align", sig.map(|s| Primitive.encode_text_align(s.align))))
	$out = $out.append(Signals.attr_s("text-wrap", sig.map(|s| Primitive.encode_text_wrap(s.wrap))))
	$out = $out.append(Signals.attr_presence("text-line-height", sig.map(|s| if (s.line_height > 0.0) Present(s.line_height.to_str()) else Absent)))
	$out = $out.append(
		Signals.attr_presence(
			"text-italic",
			sig.map(
				|s| match s.slant {
					Normal => Absent
					Italic => Present("true")
				},
			),
		),
	)
	$out = $out.append(
		Signals.attr_presence(
			"text-tabular",
			sig.map(
				|s| match s.numerals {
					Proportional => Absent
					Tabular => Present("true")
				},
			),
		),
	)
	$out
}

append_shape_paint_attrs : List(Attr(ctx)), Signal(ctx, Primitive.ShapePaint) -> List(Attr(ctx))
append_shape_paint_attrs = |attrs, sig| {
	var $out = attrs
	$out = $out.append(
		Signals.attr_s(
			"shape-kind",
			sig.map(
				|s| match s.kind {
					Path(_) => "path"
					Bars(_) => "bars"
					Circle => "circle"
				},
			),
		),
	)
	$out = $out.append(
		Signals.attr_presence(
			"shape-path",
			sig.map(
				|s| match s.kind {
					Path(path) => Present(path)
					_ => Absent
				},
			),
		),
	)
	$out = $out.append(
		Signals.attr_presence(
			"shape-bars",
			sig.map(
				|s| match s.kind {
					Bars(bars) => Present(Primitive.encode_shape_bars(bars))
					_ => Absent
				},
			),
		),
	)
	$out = $out.append(
		Signals.attr_presence(
			"fill",
			sig.map(
				|s| match s.fill {
					NoFill => optional_str(s.fill_token)
					Color(c) => Present(SystemFacts.format_rgba(c))
				},
			),
		),
	)
	$out = $out.append(
		Signals.attr_presence(
			"stroke-color",
			sig.map(
				|s| match s.stroke_color {
					NoStroke => optional_str(s.stroke_token)
					Color(c) => Present(SystemFacts.format_rgba(c))
				},
			),
		),
	)
	$out = $out.append(Signals.attr_presence("stroke-width", sig.map(|s| if (s.stroke_width > 0.0) Present(s.stroke_width.to_str()) else Absent)))
	$out = $out.append(Signals.attr_presence("stroke-join", sig.map(|s| if (s.stroke_join == Round) Absent else Present(Primitive.encode_stroke_join(s.stroke_join)))))
	$out = $out.append(Signals.attr_presence("stroke-cap", sig.map(|s| if (s.stroke_cap == Round) Absent else Present(Primitive.encode_stroke_cap(s.stroke_cap)))))
	$out = $out.append(Signals.attr_presence("stroke-dash", sig.map(|s| if (s.dash.is_empty()) Absent else Present(Primitive.encode_dash(s.dash, s.dash_offset)))))
	$out = $out.append(Signals.attr_presence("fill-rule", sig.map(|s| if (s.fill_rule == NonZero) Absent else Present(Primitive.encode_fill_rule(s.fill_rule)))))
	$out = $out.append(Signals.attr_presence("stroke-scaling", sig.map(|s| if (s.stroke_scaling == World) Absent else Present(Primitive.encode_stroke_scaling(s.stroke_scaling)))))
	$out = $out.append(Signals.attr_presence("opacity", sig.map(|s| if (s.opacity != 1.0) Present(s.opacity.to_str()) else Absent)))
	$out = $out.append(Signals.attr_presence("scale", sig.map(|s| if (s.scale != 1.0) Present(s.scale.to_str()) else Absent)))
	$out = $out.append(Signals.attr_presence("cursor", sig.map(|s| if (s.cursor != Default) Present(Primitive.encode_cursor(s.cursor)) else Absent)))
	$out = $out.append(Signals.attr_presence("transition", sig.map(|s| if (s.transitions.is_empty()) Absent else Present(Primitive.encode_transitions(s.transitions)))))
	$out = $out.append(Signals.attr_presence("transform", sig.map(|s| optional_transform(s.transform))))
	$out
}

append_a11y_attrs : List(Attr(ctx)), Signal(ctx, Primitive.A11y) -> List(Attr(ctx))
append_a11y_attrs = |attrs, sig| {
	var $out = attrs
	$out = $out.append(Signals.attr_presence("a11y-id", sig.map(|a| optional_str(a.id))))
	$out = $out.append(
		Signals.attr_presence(
			"a11y-role",
			sig.map(
				|a| match a.role {
					NoRole => Absent
					Role(role) => Present(Primitive.encode_role(role))
				},
			),
		),
	)
	$out = $out.append(Signals.attr_presence("a11y-name", sig.map(|a| optional_str(a.name))))
	$out = $out.append(Signals.attr_presence("a11y-description", sig.map(|a| optional_str(a.description))))
	$out = $out.append(Signals.attr_presence("a11y-live", sig.map(|a| if (a.live == Off) Absent else Present(Primitive.encode_live(a.live)))))
	$out = $out.append(Signals.attr_presence("a11y-disabled", sig.map(|a| if (a.disabled) Present("true") else Absent)))
	$out = $out.append(
		Signals.attr_presence(
			"a11y-expanded",
			sig.map(
				|a| match a.expanded {
					Unset => Absent
					Expanded(open) => Present(bool_word(open))
				},
			),
		),
	)
	$out = $out.append(
		Signals.attr_presence(
			"a11y-checked",
			sig.map(
				|a| match a.checked {
					Unset => Absent
					Checked(state) => Present(Primitive.encode_checked(state))
				},
			),
		),
	)
	$out = $out.append(
		Signals.attr_presence(
			"a11y-selected",
			sig.map(
				|a| match a.selected {
					NotSelectable => Absent
					Selected(sel) => Present(bool_word(sel))
				},
			),
		),
	)
	$out = $out.append(Signals.attr_presence("a11y-invalid", sig.map(|a| if (a.invalid) Present("true") else Absent)))
	$out = $out.append(Signals.attr_presence("a11y-read-only", sig.map(|a| if (a.read_only) Present("true") else Absent)))
	$out = $out.append(
		Signals.attr_presence(
			"a11y-value-now",
			sig.map(
				|a| match a.value_now {
					Unset => Absent
					Val(v) => Present(v.to_str())
				},
			),
		),
	)
	$out = $out.append(
		Signals.attr_presence(
			"a11y-value-min",
			sig.map(
				|a| match a.value_min {
					Unset => Absent
					Val(v) => Present(v.to_str())
				},
			),
		),
	)
	$out = $out.append(
		Signals.attr_presence(
			"a11y-value-max",
			sig.map(
				|a| match a.value_max {
					Unset => Absent
					Val(v) => Present(v.to_str())
				},
			),
		),
	)
	$out = $out.append(
		Signals.attr_presence(
			"a11y-value-step",
			sig.map(
				|a| match a.value_step {
					Unset => Absent
					Val(v) => Present(v.to_str())
				},
			),
		),
	)
	$out = $out.append(Signals.attr_presence("a11y-value-text", sig.map(|a| optional_str(a.value_text))))
	$out = $out.append(Signals.attr_presence("a11y-labelled-by", sig.map(|a| optional_str(a.labelled_by))))
	$out = $out.append(Signals.attr_presence("a11y-described-by", sig.map(|a| optional_str(a.described_by))))
	$out = $out.append(
		Signals.attr_presence(
			"a11y-actions",
			sig.map(|a| if (a.actions.is_empty()) Absent else Present(Primitive.encode_a11y_actions(a.actions))),
		),
	)
	$out = $out.append(Signals.attr_presence("a11y-hidden", sig.map(|a| if (a.hidden) Present("true") else Absent)))
	$out = $out.append(Signals.attr_presence("a11y-role-description", sig.map(|a| optional_str(a.role_description))))
	$out = $out.append(
		Signals.attr_presence(
			"a11y-pos-in-set",
			sig.map(
				|a| match a.pos_in_set {
					Unset => Absent
					Pos(n) => Present(n.to_str())
				},
			),
		),
	)
	$out = $out.append(
		Signals.attr_presence(
			"a11y-set-size",
			sig.map(
				|a| match a.set_size {
					Unset => Absent
					Size(n) => Present(n.to_str())
				},
			),
		),
	)
	$out = $out.append(Signals.attr_presence("a11y-landmark", sig.map(|a| if (a.landmark) Present("true") else Absent)))
	$out = $out.append(Signals.attr_presence("a11y-required", sig.map(|a| if (a.required) Present("true") else Absent)))
	$out = $out.append(Signals.attr_presence("a11y-active-descendant", sig.map(|a| optional_str(a.active_descendant))))
	$out = $out.append(Signals.attr_presence("a11y-controls", sig.map(|a| optional_str(a.controls))))
	$out
}

input_attr_count : Primitive.Input(ctx) -> U64
input_attr_count = |input| {
	var $n = 1.U64
	match input.capture_pointer {
		NoCapture => {}
		CaptureOnPress => {
			$n = $n + 1
		}
	}
	match input.pick {
		Auto => {}
		Pick(_) => {
			$n = $n + 1
		}
	}
	match input.wheel_policy {
		Default => {}
		CaptureWhenFocused => {
			$n = $n + 1
		}
	}
	match input.on_click {
		NoHandler => {}
		_ => {
			$n = $n + 1
		}
	}
	match input.on_pointer_down {
		NoHandler => {}
		Handle(_) => {
			$n = $n + 1
		}
	}
	match input.on_pointer_move {
		NoHandler => {}
		Handle(_) => {
			$n = $n + 1
		}
	}
	match input.on_pointer_up {
		NoHandler => {}
		Handle(_) => {
			$n = $n + 1
		}
	}
	match input.on_hover_change {
		NoHandler => {}
		Handle(_) => {
			$n = $n + 1
		}
	}
	match input.on_focus_change {
		NoHandler => {}
		Handle(_) => {
			$n = $n + 1
		}
	}
	match input.on_key_down {
		NoHandler => {}
		Handle(_) => {
			$n = $n + 1
		}
	}
	match input.on_key_up {
		NoHandler => {}
		Handle(_) => {
			$n = $n + 1
		}
	}
	match input.on_wheel {
		NoHandler => {}
		Handle(_) => {
			$n = $n + 1
		}
	}
	match input.on_a11y_action {
		NoHandler => {}
		Handle(_) => {
			$n = $n + 1
		}
	}
	$n
}

append_input_attrs : List(Attr(ctx)), Primitive.Input(ctx) -> List(Attr(ctx))
append_input_attrs = |attrs, input| {
	var $out = attrs.append(Signals.attr_presence("focusable", input.focusable.map(|f| if (f) Present("true") else Absent)))
	match input.capture_pointer {
		NoCapture => {}
		CaptureOnPress => {
			$out = $out.append(Signals.attr("capture-pointer", "on-press"))
		}
	}
	match input.pick {
		Auto => {}
		Pick(mode) => {
			$out = $out.append(Signals.attr("pick", Primitive.encode_pick(mode)))
		}
	}
	match input.wheel_policy {
		Default => {}
		CaptureWhenFocused => {
			$out = $out.append(Signals.attr("wheel-policy", Primitive.encode_wheel_policy(CaptureWhenFocused)))
		}
	}
	match input.on_click {
		NoHandler => {}
		OnClick(handler) => {
			$out = $out.append(Signals.on_click(handler))
		}
		OnClickRaw(handler) => {
			$out = $out.append(Signals.on("click", handler))
		}
	}
	match input.on_pointer_down {
		NoHandler => {}
		Handle(handler) => {
			$out = $out.append(Signals.on("pointer-down", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_pointer(p))))
		}
	}
	match input.on_pointer_move {
		NoHandler => {}
		Handle(handler) => {
			$out = $out.append(Signals.on("pointer-move", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_pointer(p))))
		}
	}
	match input.on_pointer_up {
		NoHandler => {}
		Handle(handler) => {
			$out = $out.append(Signals.on("pointer-up", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_pointer(p))))
		}
	}
	match input.on_hover_change {
		NoHandler => {}
		Handle(handler) => {
			$out = $out.append(Signals.on("hover-change", handler.from_payload_by(Signals.const({}), |_, p| p == "true")))
		}
	}
	match input.on_focus_change {
		NoHandler => {}
		Handle(handler) => {
			$out = $out.append(Signals.on("focus-change", handler.from_payload_by(Signals.const({}), |_, p| p == "true")))
		}
	}
	match input.on_key_down {
		NoHandler => {}
		Handle(handler) => {
			$out = $out.append(Signals.on("key-down", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_key(p))))
		}
	}
	match input.on_key_up {
		NoHandler => {}
		Handle(handler) => {
			$out = $out.append(Signals.on("key-up", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_key(p))))
		}
	}
	match input.on_wheel {
		NoHandler => {}
		Handle(handler) => {
			$out = $out.append(Signals.on("wheel", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_wheel(p))))
		}
	}
	match input.on_a11y_action {
		NoHandler => {}
		Handle(handler) => {
			$out = $out.append(Signals.on("a11y-action", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_a11y_action(p))))
		}
	}
	$out
}

## Service kind of `prim-layer` buffer slot updates.
bind_buffer_kind : U16
bind_buffer_kind = 121

scene_scroll_kind : U16
scene_scroll_kind = 122

encode_scroll_behavior_byte : Primitive.ScrollBehavior -> U8
encode_scroll_behavior_byte = |b| match b {
	Instant => 0
	Smooth => 1
}

encode_grid_track_min : Primitive.GridTrackMin -> Str
encode_grid_track_min = |t| match t {
	MinPx(v) => "${v.to_str()}px"
	MinPct(p) => "${p.to_str()}%"
	MinAuto => "auto"
	MinContent => "min-content"
	MaxContent => "max-content"
}

encode_grid_track_max : Primitive.GridTrackMax -> Str
encode_grid_track_max = |t| match t {
	MaxPx(v) => "${v.to_str()}px"
	MaxPct(p) => "${p.to_str()}%"
	MaxFr(v) => "${v.to_str()}fr"
	MaxAuto => "auto"
	MinContent => "min-content"
	MaxContent => "max-content"
	FitContentPx(v) => "fit-content(${v.to_str()}px)"
}

encode_grid_track_simple : Primitive.GridTrackSimple -> Str
encode_grid_track_simple = |t| match t {
	SimplePx(v) => "${v.to_str()}px"
	SimplePct(p) => "${p.to_str()}%"
	SimpleFr(v) => "${v.to_str()}fr"
	SimpleAuto => "auto"
	SimpleMinMax(mn, mx) => "minmax(${encode_grid_track_min(mn)},${encode_grid_track_max(mx)})"
}

encode_one_grid_track : Primitive.GridTrack -> Str
encode_one_grid_track = |t| match t {
	Px(v) => "${v.to_str()}px"
	Pct(p) => "${p.to_str()}%"
	Fr(v) => "${v.to_str()}fr"
	Auto => "auto"
	MinContent => "min-content"
	MaxContent => "max-content"
	MinMax(mn, mx) => "minmax(${encode_grid_track_min(mn)},${encode_grid_track_max(mx)})"
	RepeatFixed(n, inner) => "repeat(${n.max(1).to_str()},${encode_grid_track_simple(inner)})"
	RepeatAutoFill(inner) => "repeat(auto-fill,${encode_grid_track_simple(inner)})"
	RepeatAutoFit(inner) => "repeat(auto-fit,${encode_grid_track_simple(inner)})"
}

decode_drop_placement : Str -> Try(Primitive.DropPlacement, Primitive.DragDropError)
decode_drop_placement = |word| match word {
	"before" => Ok(Before)
	"after" => Ok(After)
	"inside" => Ok(Inside)
	_ => Err(UnknownPlacement(word))
}

## `canvas-world` when the attribute is absent.
default_world : Geometry.WorldRect
default_world = Geometry.WorldRect.{ x: 0.0, y: 0.0, w: 1.0, h: 1.0 }

bind_raster_kind : U16
bind_raster_kind = 120

parse_viewport_phase : Str -> Try(Primitive.ViewportPhase, Str)
parse_viewport_phase = |phase_s|
	if phase_s == "begin" {
		Ok(Begin)
	} else if phase_s == "update" {
		Ok(Update)
	} else if phase_s == "end" {
		Ok(End)
	} else if phase_s == "cancel" {
		Ok(Cancel)
	} else {
		Err(phase_s)
	}

parse_lasso_points : Str -> Try(List(Primitive.LassoPoint), Str)
parse_lasso_points = |text| {
	if text.is_empty() {
		return Ok([])
	}
	pairs = text.split_on(";")
	var $out = List.with_capacity(pairs.len())
	for pair in pairs {
		match pair.split_on(",") {
			[x_s, y_s] => {
				x = parse_finite_f64(x_s) ? |_| pair
				y = parse_finite_f64(y_s) ? |_| pair
				$out = $out.append(Primitive.LassoPoint.{ x, y })
			}
			_ => return Err(pair)
		}
	}
	Ok($out)
}

bind_layer_image_command : U64, Primitive.LayerImageSource -> Effect.Command
bind_layer_image_command = |binding, source| match source {
	NoImage | PackagedImage(_) => Effect.service_command({
		kind: bind_raster_kind,
		payload: ServiceWire.put_u64([], binding).append(0),
		handles: [],
	})
	RawRgba({ width, height, rgba }) => Effect.service_command({
		kind: bind_raster_kind,
		payload: ServiceWire.put_u32(ServiceWire.put_u32(ServiceWire.put_u32(ServiceWire.put_u64([], binding).append(1), width), height), rgba.len().to_u32_wrap()).concat(rgba),
		handles: [],
	})
	FileRaster(file) => {
		{ start, len, .. } = FileInternal.file_ref(file)
		Effect.service_command({
			kind: bind_raster_kind,
			payload: ServiceWire.put_u64(ServiceWire.put_u64(ServiceWire.put_u64([], binding).append(2), start), len),
			handles: [FileInternal.blob_handle(file)],
		})
	}
}

mount_layer_inner :
	Attr(ctx), Signal(ctx, U64), List((Signals.AttrName, Str)), Primitive.A11y, List(Primitive.ColumnWire(ctx)), Signal(ctx, Primitive.HoverStyle), Signal(ctx, Primitive.LayerClip), [NoHandler, Handle(HandlerOf(ctx, Try(Primitive.BufferErrorEvent, Primitive.BufferErrorDecodeError)))], List(Elem(ctx)) -> Elem(ctx)
mount_layer_inner = |bind, binding, statics, a11y, wires, hover, clip, on_buffer_error, extra_children| {
	parts = wires.map(|wire| column_parts(binding, wire))
	err_count = match on_buffer_error {
		NoHandler => 0
		Handle(_) => 1
	}
	a11y_cap = if (a11y == default_a11y) 0 else 4
	var $attrs = List.with_capacity(4 + statics.len() + a11y_cap + parts.len() + err_count)
	$attrs = $attrs.append(bind)
	$attrs = $attrs.append(Signals.attr_presence("layer-hover-fill", hover.map(|h| optional_color(h.fill))))
	$attrs = $attrs.append(Signals.attr_presence("layer-hover-stroke", hover.map(|h| optional_color(h.stroke))))
	$attrs = $attrs.append(Signals.attr_presence("layer-clip", clip.map(Primitive.encode_layer_clip)))
	for (name, value) in statics {
		$attrs = $attrs.append(Signals.attr(name, value))
	}
	$attrs = append_static_a11y_attrs($attrs, a11y)
	var $slots = List.with_capacity(parts.len() * 2 + extra_children.len())
	for part in parts {
		$attrs = append_all($attrs, part.attrs)
		$slots = append_all($slots, part.slots)
	}
	$slots = append_all($slots, extra_children)
	match on_buffer_error {
		NoHandler => {}
		Handle(handler) => {
			$attrs = $attrs.append(Signals.on("buffer-error", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_buffer_error(p))))
		}
	}
	Signals.element("prim-layer", $attrs, $slots)
}

put_u16 : List(U8), U16 -> List(U8)
put_u16 = |bytes, value| bytes.append(value.to_u8_wrap()).append(value.shr_zf_wrap(8).to_u8_wrap())

optional_color : [Keep, Color(Primitive.Rgba), Token(Str)] -> [Absent, Present(Str)]
optional_color = |color| match color {
	Keep => Absent
	Color(c) => Present(SystemFacts.format_rgba(c))
	Token(tok) => Present(tok)
}

## Choose the attribute or the slot for a per-mark column of `count`
## entries. `attr_ok` is false when the attribute cannot represent the
## values; `text` and `bytes` are built only for the side that is used.
plan_column : U64, Bool, (() -> Str), (() -> List(U8)) -> Primitive.ColumnPlan
plan_column = |count, attr_ok, text, bytes| {
	if count == 0 {
		return { attr: Absent, slot: ClearSlot }
	}
	if !attr_ok or Primitive.column_transport(count, 0) == ViaSlot {
		return { attr: Absent, slot: InlineBytes(bytes()) }
	}
	encoded = text()
	match Primitive.column_transport(count, encoded.count_utf8_bytes()) {
		ViaAttr => { attr: Present(encoded), slot: ClearSlot }
		ViaSlot => { attr: Absent, slot: InlineBytes(bytes()) }
	}
}

lift_wire : Primitive.ColumnWire(ctx) -> Primitive.ColumnWire(Signals.In(ctx, s))
lift_wire = |wire| match wire {
	AttrOnly(name, value) => AttrOnly(name, value.lift())
	AttrOrSlot(name, slot, plan) => AttrOrSlot(name, slot, plan.lift())
	SlotOnly(slot, data) => SlotOnly(slot, data.lift())
}

column_parts : Signal(ctx, U64), Primitive.ColumnWire(ctx) -> { attrs : List(Attr(ctx)), slots : List(Elem(ctx)) }
column_parts = |binding, wire| match wire {
	AttrOnly(name, value) => { attrs: [Signals.attr_presence(name, value)], slots: [] }
	AttrOrSlot(name, slot, plan) => { attrs: [Signals.attr_presence(name, plan.map(|p| p.attr))], slots: Primitive.buffer_slot(binding, slot, plan.map(|p| p.slot)) }
	SlotOnly(slot, data) => { attrs: [], slots: Primitive.buffer_slot(binding, slot, data) }
}

## A float channel; a constant equal to `omit` is left to the host default.
f32_channel : Signals.AttrName, U16, Primitive.Channel(ctx, F32), [Always, OmitAt(F32)] -> Primitive.ColumnWire(ctx)
f32_channel = |name, slot, channel, omit| match channel {
	Default => AttrOnly(name, Signals.const(Absent))
	Same(value) =>
		AttrOnly(
			name,
			value.map(
				|v| match omit {
					OmitAt(default) if v == default => Absent
					_ => Present(v.to_str())
				},
			),
		)
	PerMark(values) => AttrOrSlot(name, slot, values.map(Primitive.f32_column_plan))
}

## A u32 channel; a constant equal to `omit` is left to the host default.
u32_channel : Signals.AttrName, U16, Primitive.Channel(ctx, U32), [Always, OmitAt(U32)] -> Primitive.ColumnWire(ctx)
u32_channel = |name, slot, channel, omit| match channel {
	Default => AttrOnly(name, Signals.const(Absent))
	Same(value) =>
		AttrOnly(
			name,
			value.map(
				|v| match omit {
					OmitAt(default) if v == default => Absent
					_ => Present(v.to_str())
				},
			),
		)
	PerMark(values) => AttrOrSlot(name, slot, values.map(Primitive.u32_column_plan))
}

color_channel : Signals.AttrName, U16, Primitive.Channel(ctx, Primitive.MarkColor) -> Primitive.ColumnWire(ctx)
color_channel = |name, slot, channel| match channel {
	Default => AttrOnly(name, Signals.const(Absent))
	Same(value) => AttrOnly(name, value.map(color_attr))
	PerMark(values) => AttrOrSlot(name, slot, values.map(Primitive.color_column_plan))
}

color_attr : Primitive.MarkColor -> [Absent, Present(Str)]
color_attr = |color| match color {
	NoColor => Absent
	Color(rgba) => Present(SystemFacts.format_rgba(rgba))
	Token(tok) => Present(tok)
}

tea_mark_color_to_mark_color : Primitive.TeaMarkColor -> Primitive.MarkColor
tea_mark_color_to_mark_color = |color| match color {
	NoColor => NoColor
	Color({ r, g, b, a }) => Color(SystemFacts.rgba(r, g, b, a))
	Token(tok) => Token(tok)
}

tea_gradient_to_gradient : Primitive.TeaGradient -> Primitive.Gradient
tea_gradient_to_gradient = |g| match g {
	Linear({ angle_deg, stops }) =>
		Linear({ angle_deg, stops: stops.map(|s| { color: tea_mark_color_to_mark_color(s.color), offset: s.offset }) })
	Radial({ cx, cy, r, stops }) =>
		Radial({ cx, cy, r, stops: stops.map(|s| { color: tea_mark_color_to_mark_color(s.color), offset: s.offset }) })
}

tea_hover_to_hover : Primitive.TeaHoverStyle -> Primitive.HoverStyle
tea_hover_to_hover = |TeaHoverStyle.({ fill, stroke })| Primitive.HoverStyle.{
	fill: match fill {
		Keep => Keep
		Color({ r, g, b, a }) => Color(SystemFacts.rgba(r, g, b, a))
		Token(tok) => Token(tok)
	},
	stroke: match stroke {
		Keep => Keep
		Color({ r, g, b, a }) => Color(SystemFacts.rgba(r, g, b, a))
		Token(tok) => Token(tok)
	},
}

tea_color_plan : Primitive.TeaChannel(Primitive.TeaMarkColor) -> Primitive.ColumnPlan
tea_color_plan = |channel| match channel {
	Default => { attr: Absent, slot: ClearSlot }
	Same(c) => { attr: color_attr(tea_mark_color_to_mark_color(c)), slot: ClearSlot }
	PerMark(cs) => Primitive.color_column_plan(cs.map(tea_mark_color_to_mark_color))
}

tea_f32_plan : Primitive.TeaChannel(F32), [Always, OmitAt(F32)] -> Primitive.ColumnPlan
tea_f32_plan = |channel, omit| match channel {
	Default => { attr: Absent, slot: ClearSlot }
	Same(v) =>
		match omit {
			OmitAt(default) if v == default => { attr: Absent, slot: ClearSlot }
			_ => { attr: Present(v.to_str()), slot: ClearSlot }
		}
	PerMark(vs) => Primitive.f32_column_plan(vs)
}

tea_f32_attr_value : Primitive.TeaChannel(F32), F32 -> [Absent, Present(Str)]
tea_f32_attr_value = |channel, default| match channel {
	Default => Absent
	Same(v) => if (v == default) Absent else Present(v.to_str())
	PerMark(vs) => if (vs.is_empty()) Absent else Present(Primitive.encode_f32_list(vs))
}

tea_u32_plan : Primitive.TeaChannel(U32), [Always, OmitAt(U32)] -> Primitive.ColumnPlan
tea_u32_plan = |channel, omit| match channel {
	Default => { attr: Absent, slot: ClearSlot }
	Same(v) =>
		match omit {
			OmitAt(default) if v == default => { attr: Absent, slot: ClearSlot }
			_ => { attr: Present(v.to_str()), slot: ClearSlot }
		}
	PerMark(vs) => Primitive.u32_column_plan(vs)
}

## `layer-fill` / slot 1; a set gradient takes the attribute and clears the slot.
fill_wire : Primitive.Channel(ctx, Primitive.MarkColor), Primitive.LayerGradient(ctx) -> Primitive.ColumnWire(ctx)
fill_wire = |channel, gradient_opt| match gradient_opt {
	NoFillGradient => color_channel("layer-fill", 1, channel)
	FillGradient(gradient) => match channel {
		Default =>
			AttrOnly(
				"layer-fill",
				gradient.map(
					|current| match current {
						Gradient(g) => Present(Primitive.encode_gradient(g))
						NoGradient => Absent
					},
				),
			)
		Same(value) =>
			AttrOnly(
				"layer-fill",
				{ value, gradient }.Signals.Signal.map(
					|{ value: color, gradient: current }| match current {
						Gradient(g) => Present(Primitive.encode_gradient(g))
						NoGradient => color_attr(color)
					},
				),
			)
		PerMark(values) =>
			AttrOrSlot(
				"layer-fill",
				1,
				{ values, gradient }.Signals.Signal.map(
					|{ values: colors, gradient: current }| match current {
						Gradient(g) => { attr: Present(Primitive.encode_gradient(g)), slot: ClearSlot }
						NoGradient => Primitive.color_column_plan(colors)
					},
				),
			)
	}
}

## A per-mark float column that only travels as an attribute (`a` is a
## constant, `a,b,...` one value per mark).
f32_attr_channel : Signals.AttrName, Primitive.Channel(ctx, F32), F32 -> Primitive.ColumnWire(ctx)
f32_attr_channel = |name, channel, default| match channel {
	Default => AttrOnly(name, Signals.const(Absent))
	Same(value) => AttrOnly(name, value.map(|v| if (v == default) Absent else Present(v.to_str())))
	PerMark(values) => AttrOnly(name, values.map(|list| if (list.is_empty()) Absent else Present(Primitive.encode_f32_list(list))))
}

## Every column of a layer with its attribute name and slot id.
layer_columns : Primitive.LayerProps(ctx) -> List(Primitive.ColumnWire(ctx))
layer_columns = |props| {
	geometric = match props.kind {
		Shapes(source) => [SlotOnly(0, source.map(Primitive.geometry_data))]
		Rects({ x, y, w, h }) => [
			AttrOrSlot("layer-x", 3, x.map(Primitive.f32_column_plan)),
			f32_channel("layer-y", 4, y, Always),
			f32_channel("layer-w", 5, w, Always),
			f32_channel("layer-h", 6, h, Always),
		]
		Lines({ x, y, runs }) => [
			AttrOrSlot("layer-x", 3, x.map(Primitive.f32_column_plan)),
			AttrOrSlot("layer-y", 4, y.map(Primitive.f32_column_plan)),
			AttrOrSlot("layer-runs", 7, runs.map(Primitive.u32_column_plan)),
		]
		Symbols(marks) => [
			SlotOnly(0, marks.symbol.map(Primitive.geometry_data)),
			AttrOrSlot("layer-x", 3, marks.x.map(Primitive.f32_column_plan)),
			AttrOrSlot("layer-y", 4, marks.y.map(Primitive.f32_column_plan)),
			f32_channel("layer-size", 8, marks.size, Always),
			f32_channel("layer-rotation", 9, marks.rotation, OmitAt(0.0)),
			u32_channel("layer-symbol-index", 17, marks.symbol_index, OmitAt(0)),
		]
		Labels(marks) => {
			priority = match marks.priority {
				NaturalPriority => []
				Priority(values) => [AttrOnly("layer-priority", values.map(|list| if (list.is_empty()) Absent else Present(Primitive.encode_f32_list(list))))]
			}
			[
				AttrOrSlot("layer-x", 3, marks.x.map(Primitive.f32_column_plan)),
				AttrOrSlot("layer-y", 4, marks.y.map(Primitive.f32_column_plan)),
				AttrOrSlot("layer-text", 14, marks.text.map(Primitive.label_column_plan)),
				f32_attr_channel("layer-font-size", marks.font_size, 12.0),
				f32_channel("layer-label-rotation", 9, marks.rotation, OmitAt(0.0)),
			].concat(priority)
		}
		Images(marks) => [
			AttrOrSlot("layer-x", 3, marks.x.map(Primitive.f32_column_plan)),
			f32_channel("layer-y", 4, marks.y, Always),
			f32_channel("layer-w", 5, marks.w, Always),
			f32_channel("layer-h", 6, marks.h, Always),
			AttrOnly("layer-image-ids", marks.image_ids.map(|list| if (list.is_empty()) Absent else Present(Primitive.encode_u32_list(list)))),
		]
	}
	ids = match props.ids {
		DefaultIds => []
		Ids(values) => [AttrOrSlot("layer-ids", 13, values.map(Primitive.u32_column_plan))]
	}
	# A `Labels` layer's text is slot 14, which also serves as its labels.
	labels = match (props.kind, props.a11y) {
		(Labels(_), _) => []
		(_, Unlabelled) => []
		(_, Labelled({ labels: values, .. })) => [AttrOrSlot("layer-a11y-labels", 14, values.map(Primitive.label_column_plan))]
	}
	visible = match props.visible {
		AllMarksVisible => []
		Visible(sig) => [AttrOrSlot("layer-visible", 11, sig.map(Primitive.visibility_plan))]
	}
	order = match props.order {
		DefaultOrder => []
		Order(sig) => [AttrOrSlot("layer-order", 12, sig.map(Primitive.order_plan))]
	}
	geometric
		.concat([
			fill_wire(props.fill, props.fill_gradient),
			color_channel("layer-stroke", 2, props.stroke),
			f32_channel("layer-opacity", 10, props.opacity, OmitAt(1.0)),
			f32_channel("layer-stroke-width", 15, props.stroke_width, OmitAt(1.0)),
			u32_channel("layer-stroke-dash-index", 16, props.dash_index, OmitAt(0)),
		])
		.concat(visible)
		.concat(order)
		.concat(ids)
		.concat(labels)
}

pair_when : Bool, Signals.AttrName, Str -> List((Signals.AttrName, Str))
pair_when = |cond, name, value| if (cond) [(name, value)] else []

## Constant `prim-layer` attributes, omitted at their host defaults.
layer_static_pairs : Primitive.LayerProps(ctx) -> List((Signals.AttrName, Str))
layer_static_pairs = |props| {
	kind_pairs = match props.kind {
		Shapes(_) => [("layer-kind", "shapes")]
		Rects(_) => [("layer-kind", "rects")]
		Lines(_) => [("layer-kind", "lines")]
		Symbols(marks) =>
			[("layer-kind", "symbols")]
				.concat(pair_when(marks.size_space != Screen, "layer-size-space", Primitive.encode_size_space(marks.size_space)))
		Labels(marks) =>
			[("layer-kind", "labels")]
				.concat(pair_when(marks.anchor != Center, "layer-label-anchor", Primitive.encode_label_anchor(marks.anchor)))
				.concat(pair_when(marks.offset_x != 0.0 or marks.offset_y != 0.0, "layer-label-offset", "${marks.offset_x.to_str()},${marks.offset_y.to_str()}"))
				.concat(pair_when(!marks.font_family.is_empty(), "layer-font-family", marks.font_family))
				.concat(pair_when(marks.font_weight != 400, "layer-font-weight", marks.font_weight.to_str()))
				.concat(pair_when(marks.numerals == Tabular, "layer-text-tabular", "true"))
				.concat(pair_when(marks.padding != 2.0, "layer-label-padding", marks.padding.to_str()))
				.concat(pair_when(marks.collide == NoCollide, "layer-label-collide", "none"))
		Images(marks) =>
			[("layer-kind", "images")]
				.concat(pair_when(marks.sampling != Linear, "layer-image-sampling", Primitive.encode_image_sampling(marks.sampling)))
	}
	[("layer-key", props.key)]
		.concat(kind_pairs)
		.concat(pair_when(props.stroke_scaling != Screen, "layer-stroke-scaling", Primitive.encode_stroke_scaling(props.stroke_scaling)))
		.concat(pair_when(props.join != Miter, "layer-stroke-join", Primitive.encode_stroke_join(props.join)))
		.concat(pair_when(props.cap != Butt, "layer-stroke-cap", Primitive.encode_stroke_cap(props.cap)))
		.concat(pair_when(!props.dash.is_empty(), "layer-stroke-dash", Primitive.encode_dash(props.dash, props.dash_offset)))
		.concat(pair_when(!props.dash_palette.is_empty(), "layer-stroke-dash-palette", Primitive.encode_dash_palette(props.dash_palette)))
		.concat(pair_when(props.fill_rule != NonZero, "layer-fill-rule", Primitive.encode_fill_rule(props.fill_rule)))
		.concat(pair_when(props.rect_radius > 0.0, "layer-rect-radius", props.rect_radius.to_str()))
		.concat(pair_when(props.space != WorldSpace, "layer-space", Primitive.encode_layer_space(props.space)))
		.concat(pair_when(props.pick != NotPickable, "layer-pick", Primitive.encode_pick(props.pick)))
		.concat(pair_when(props.preserve_color_in_high_contrast, "layer-hc-preserve-color", "true"))
}

## Layout attribute encoders match the shared host-scene wire contract.
expect {
	dirs = [Row, Column, Stack].map(Primitive.encode_dir)
	aligns = [Start, Center, End, Stretch].map(Primitive.encode_align)
	justifies = [Start, Center, End, Between].map(Primitive.encode_justify)
	dims = [Auto, Px(24.0), Pct(50.0)].map(Primitive.encode_dim)
	edges = Primitive.encode_edges({ top: 4.0, right: 8.0, bottom: 12.0, left: 16.0 })
	insets = Primitive.encode_insets({ top: Px(0.0), right: Auto, bottom: Px(2.0), left: Pct(25.0) })
	positions = [Relative, Absolute].map(Primitive.encode_position)
	dirs == ["row", "column", "stack"]
		and aligns == ["start", "center", "end", "stretch"]
		and justifies == ["start", "center", "end", "between"]
		and dims == ["auto", "24", "50%"]
		and edges == "4,8,12,16"
		and insets == "0,,2,25%"
		and positions == ["relative", "absolute"]
}

## Paint, transition, text, shape-bars, scroll, and a11y encoders match the shared wire contract.
expect {
	borders = [Uniform(1.0), PerEdge({ top: 1.0, right: 1.0, bottom: 2.0, left: 1.0 })].map(Primitive.encode_border_width)
	cursors = [Default, Pointer, Text, EwResize, NsResize].map(Primitive.encode_cursor)
	transitions = Primitive.encode_transitions([
		{ prop: "fill", duration_ms: 120, ease: EaseOut },
		{ prop: "scale", duration_ms: 100, ease: EaseOut },
		{ prop: "transform", duration_ms: 1600, ease: Linear, repeat: Loop },
	])
	bars = Primitive.encode_shape_bars([
		{ x: 0.0, y: 0.5, w: 0.4, h: 0.5, r: 2.0, color: SystemFacts.rgb(0, 103, 192) },
		{ x: 0.5, y: 0.25, w: 0.4, h: 0.75, r: 2.0, color: SystemFacts.rgba(255, 255, 255, 128) },
	])
	roles = [
		Status,
		Button,
		Link,
		CheckBox,
		Radio,
		Slider,
		TextInput,
		Group,
		Region,
		Heading,
		Progress,
		Disclosure,
		Label,
		Generic,
		Image,
		TabList,
		Tab,
		ComboBox,
		ListBox,
		ListBoxOption,
		Toolbar,
		Table,
		Grid,
		TreeGrid,
		Header,
		Row,
		Cell,
		ColumnHeader,
		RowHeader,
		Tree,
		TreeItem,
		Menu,
		MenuItem,
		Dialog,
		Tooltip,
		Splitter,
		GraphicsDocument,
		GraphicsObject,
		GraphicsSymbol,
		Figure,
		List,
		ListItem,
		RowGroup,
		MenuBar,
		Navigation,
		TabPanel,
		Alert,
		SpinButton,
	].map(Primitive.encode_role)
	actions = Primitive.encode_a11y_actions([
		Click,
		Focus,
		SetValue,
		Increment,
		Decrement,
		Expand,
		Collapse,
		Select,
		AddToSelection,
		RemoveFromSelection,
	])
	axes = [Y, X, Both].map(Primitive.encode_scroll_axis)
	captures = [NoCapture, CaptureOnPress].map(Primitive.encode_capture)
	borders == ["1", "1,1,2,1"]
		and cursors == ["default", "pointer", "text", "ew-resize", "ns-resize"]
		and transitions == "fill:120:ease-out,scale:100:ease-out,transform:1600:linear:loop"
		and bars == "0,0.5,0.4,0.5,2,#0067C0FF;0.5,0.25,0.4,0.75,2,#FFFFFF80"
		and roles == [
			"status",
			"button",
			"link",
			"checkbox",
			"radio",
			"slider",
			"text-input",
			"group",
			"region",
			"heading",
			"progress",
			"disclosure",
			"label",
			"generic",
			"image",
			"tab-list",
			"tab",
			"combo-box",
			"list-box",
			"list-box-option",
			"toolbar",
			"table",
			"grid",
			"tree-grid",
			"header",
			"row",
			"cell",
			"column-header",
			"row-header",
			"tree",
			"tree-item",
			"menu",
			"menu-item",
			"dialog",
			"tooltip",
			"splitter",
			"graphics-document",
			"graphics-object",
			"graphics-symbol",
			"figure",
			"list",
			"list-item",
			"row-group",
			"menu-bar",
			"navigation",
			"tab-panel",
			"alert",
			"spin-button",
		]
		and actions == "click,focus,set-value,increment,decrement,expand,collapse,select,add-to-selection,remove-from-selection"
		and axes == ["y", "x", "both"]
		and captures == ["none", "on-press"]
}

## Transforms encode every component in host `parse_transform` syntax and identity is omitted.
expect {
	rotated = Primitive.Transform2D.{ rotate_deg: 90.0 }
	moved = Primitive.Transform2D.{ tx: 4.0, ty: -2.5, sx: 2.0, sy: 3.0, origin_x_pct: 0.0, origin_y_pct: 100.0 }
	Primitive.encode_transform(rotated) == "translate(0,0) rotate(90) scale(1,1) origin(50%,50%)"
		and Primitive.encode_transform(moved) == "translate(4,-2.5) rotate(0) scale(2,3) origin(0%,100%)"
		and Primitive.is_identity_transform(Primitive.Transform2D.{})
		and Primitive.is_identity_transform(Primitive.Transform2D.{ origin_x_pct: 0.0 })
		and !Primitive.is_identity_transform(rotated)
}

## Stroke style, fill rule, scaling and pick encoders match host-scene's parsers.
expect {
	joins = [Miter, Round, Bevel].map(Primitive.encode_stroke_join)
	caps = [Butt, Round, Square].map(Primitive.encode_stroke_cap)
	rules = [NonZero, EvenOdd].map(Primitive.encode_fill_rule)
	scalings = [World, Screen].map(Primitive.encode_stroke_scaling)
	picks = [NotPickable, PickFill, PickStroke, PickBounds, PickVisiblePainted].map(Primitive.encode_pick)
	joins == ["miter", "round", "bevel"]
		and caps == ["butt", "round", "square"]
		and rules == ["nonzero", "evenodd"]
		and scalings == ["world", "screen"]
		and picks == ["none", "fill", "stroke", "bounds", "visible-painted"]
		and Primitive.encode_dash([4.0, 2.5], 0.0) == "4,2.5"
		and Primitive.encode_dash([4.0, 2.0], 1.0) == "4,2@1"
}

## Pointer event decoder parses fractional/DIP coordinates and button index and rejects malformed payloads.
expect {
	ok = Primitive.decode_pointer("0.25,0.5,120.5,18,0")
	bad = [
		"",
		"0.25,0.5,120.5,18",
		"0.25,0.5,120.5,18,0,extra",
		"abc,0.5,120.5,18,0",
		"0.25,0.5,120.5,18,-1",
		"0.25,0.5,120.5,18,999",
	]
	ok == Ok(Primitive.PointerEvent.{ x_frac: 0.25, y_frac: 0.5, x_dip: 120.5, y_dip: 18.0, button: 0 })
		and bad.all(|p| Primitive.decode_pointer(p).is_err())
}

## Key-down decoder parses bare keys, modifier lists, and pipe key, and rejects invalid inputs.
expect {
	plain = Primitive.decode_key("ArrowRight|")
	modded = Primitive.decode_key("Home|ctrl,shift")
	plus_mod = Primitive.decode_key("Enter|alt+meta")
	pipe_key = Primitive.decode_key("||shift")
	bad = ["", "ArrowRight", "|ctrl", "Enter|bogus", "a|b|c"]
	plain == Ok(Primitive.KeyEvent.{ key: "ArrowRight", mods: Primitive.KeyMods.{} })
		and modded == Ok(Primitive.KeyEvent.{ key: "Home", mods: Primitive.KeyMods.{ ctrl: Bool.True, shift: Bool.True } })
		and plus_mod == Ok(Primitive.KeyEvent.{ key: "Enter", mods: Primitive.KeyMods.{ alt: Bool.True, meta: Bool.True } })
		and pipe_key == Ok(Primitive.KeyEvent.{ key: "|", mods: Primitive.KeyMods.{ shift: Bool.True } })
		and bad.all(|p| Primitive.decode_key(p).is_err())
}

## A11y-action and scroll decoders parse every valid wire payload and reject malformed ones.
expect {
	a11y_ok = [
		Primitive.decode_a11y_action("click"),
		Primitive.decode_a11y_action("increment"),
		Primitive.decode_a11y_action("decrement"),
		Primitive.decode_a11y_action("expand"),
		Primitive.decode_a11y_action("collapse"),
		Primitive.decode_a11y_action("select"),
		Primitive.decode_a11y_action("add-to-selection"),
		Primitive.decode_a11y_action("remove-from-selection"),
		Primitive.decode_a11y_action("set-value:42.5"),
	]
	a11y_bad = ["", "focus", "set-value:", "set-value:nan", "unknown"]
	scroll_ok = Primitive.decode_scroll("0,120.5,800,600,800,2400")
	scroll_bad = ["", "0,120,800,600,800", "0,abc,800,600,800,2400"]
	a11y_ok == [
		Ok(Click),
		Ok(Increment),
		Ok(Decrement),
		Ok(Expand),
		Ok(Collapse),
		Ok(Select),
		Ok(AddToSelection),
		Ok(RemoveFromSelection),
		Ok(SetValue(42.5)),
	]
		and a11y_bad.all(|p| Primitive.decode_a11y_action(p).is_err())
		and scroll_ok == Ok(Primitive.ScrollEvent.{ x: 0.0, y: 120.5, view_w: 800.0, view_h: 600.0, content_w: 800.0, content_h: 2400.0 })
		and scroll_bad.all(|p| Primitive.decode_scroll(p).is_err())
}

## Layout defaults and responsive `wrap` + `stack_below` fields preserve zero defaults and mount cleanly.
expect {
	defaults = Primitive.Layout.{}
	responsive = Primitive.Layout.{ dir: Row, wrap: Bool.True, stack_below: 640.0 }
	bytes = Program.mounts(
		Signals.program(
			|| Primitive.box({ layout: Signals.const(responsive) }, []),
		),
	)
	defaults.wrap == Bool.False
		and defaults.stack_below == 0.0
		and responsive.wrap == Bool.True
		and responsive.stack_below == 640.0
		and bytes > 0
}

## All five primitive builders compose, type-check, and mount cleanly in an Engine program.
expect {
	bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				"",
				|local| {
					on_input = local.set_value(|_, v| v)
					on_focus = local.set_value(|s, _| s)
					on_scroll = local.set_value(|s, _| s)
					on_ptr = local.set_value(|s, _| s)
					on_key = local.set_value(|s, _| s)
					on_a11y = local.set_value(|s, _| s)
					Primitive.box(
						{
							layout: Signals.const({ dir: Column, gap: 8.0, pad: Primitive.edges_all(12.0), layout_margin: { top: 5.0, right: 0.0, bottom: 0.0, left: -11.0 } }),
							paint: Signals.const({
								fill: Color(SystemFacts.rgb(255, 255, 255)),
								border_color: Color(SystemFacts.rgb(220, 220, 220)),
								border_width: Uniform(1.0),
								radius: 6.0,
								transitions: [{ prop: "fill", duration_ms: 83, ease: EaseOut }],
							}),
							a11y: Signals.const({ role: Role(Tab), name: "Demo", selected: Selected(Bool.True), read_only: Bool.True }),
							input: {
								focusable: Signals.const(Bool.True),
								capture_pointer: CaptureOnPress,
								on_pointer_down: Handle(on_ptr),
								on_key_down: Handle(on_key),
								on_key_up: Handle(on_key),
								on_a11y_action: Handle(on_a11y),
							},
							extra_attrs: [Signals.attr("spec-kind", "demo")],
						},
						[
							Primitive.text(Signals.const("Hello"), { style: Signals.const({ font_size: 16.0, font_weight: 600 }) }),
							Primitive.shape({ shape: Signals.const({ kind: Path("M0 0 L10 10 Z"), fill: Color(SystemFacts.rgb(0, 103, 192)) }) }),
							Primitive.text_edit({ value: local.signal(), placeholder: "Type...", on_input, on_focus_change: Handle(on_focus), on_key_down: Handle(on_key) }),
							Primitive.text_edit({ value: local.signal(), multiline: Bool.True, read_only: Bool.True, on_input }),
							Primitive.scroll({ axis: Y, on_scroll: Handle(on_scroll) }, [Primitive.text(Signals.const("Scrollable"), {})]),
						],
					)
				},
			),
		),
	)
	bytes > 0
}

## Canvas encoders spell `canvas-fit`, `canvas-world`, `canvas-viewport` and `layer-space` as host-scene parses them.
expect {
	fits = [Contain, Cover, Fill, NoFit].map(Primitive.encode_canvas_fit)
	spaces = [WorldSpace, ScreenSpace].map(Primitive.encode_layer_space)
	world = Primitive.encode_world_rect(Geometry.WorldRect.{ x: -1.5, y: 0.0, w: 12.0, h: 40.0 })
	viewport = Primitive.encode_viewport(Geometry.Viewport.{ tx: 4.0, ty: -2.5, scale_x: 2.0, scale_y: 3.0 })
	fits == ["contain", "cover", "fill", "none"]
		and spaces == ["world", "screen"]
		and world == "-1.5,0,12,40"
		and viewport == "4,-2.5,2,3"
		and Primitive.Viewport.rest == Geometry.Viewport.{}
}

## Per-mark attribute strings join colours with `;` (no colour is `#00000000`) and numbers and ids with `,`.
expect {
	c = SystemFacts.rgba(0x12, 0x34, 0x56, 0x78)
	Primitive.pack_rgba(c) == 0x12345678
		and Primitive.encode_mark_color(NoColor) == "#00000000"
		and Primitive.encode_color_list([Color(c), NoColor]) == "#12345678;#00000000"
		and Primitive.encode_f32_list([0.0, 1.5, -2.0]) == "0,1.5,-2"
		and Primitive.encode_u32_list([3, 0, 4000000000]) == "3,0,4000000000"
		and Primitive.encode_label_list(["Tasmania", "", "Victoria"]) == "Tasmania\n\nVictoria"
}

## Slot byte layouts: packed colours, f32 and u32 words little-endian, an LSB-first bitset and the label arena.
expect {
	colors = Primitive.color_bytes([Color(SystemFacts.rgba(0x12, 0x34, 0x56, 0x78)), NoColor])
	floats = Primitive.f32_bytes([1.0, -2.0])
	words = Primitive.u32_bytes([1, 0x01020304])
	bits = Primitive.visible_bits([Bool.True, Bool.False, Bool.True, Bool.False, Bool.False, Bool.False, Bool.False, Bool.False, Bool.True])
	labels = Primitive.label_bytes(["a", "", "\u(6771)"])
	colors == [0x78, 0x56, 0x34, 0x12, 0, 0, 0, 0]
		and floats == [0, 0, 0x80, 0x3F, 0, 0, 0, 0xC0]
		and words == [1, 0, 0, 0, 4, 3, 2, 1]
		and bits == [5, 1]
		and Primitive.visible_bits([]) == []
		and Primitive.visible_bits(List.repeat(Bool.True, 8)) == [0xFF]
		and labels == [3, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 4, 0, 0, 0, 'a', 0xE6, 0x9D, 0xB1]
		and Primitive.label_bytes([]) == [0, 0, 0, 0, 0, 0, 0, 0]
}

## Service kind 121 payloads: binding, slot, revision 0, then clear, inline bytes or a packaged asset name.
expect {
	header = [8, 7, 6, 5, 4, 3, 2, 1, 14, 0, 0, 0, 0, 0]
	binding = 0x0102030405060708
	clear = Primitive.buffer_payload(binding, 14, ClearSlot)
	inline = Primitive.buffer_payload(binding, 14, InlineBytes([9, 8]))
	asset = Primitive.buffer_payload(binding, 14, PackagedAsset("map.rgeo"))
	clear == header.append(0)
		and inline == header.concat([1, 2, 0, 0, 0, 9, 8])
		and asset == header.concat([3, 8, 0, 0, 0]).concat("map.rgeo".to_utf8())
		and Primitive.buffer_payload(1, 0, InlineBytes([])) == [1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0]
}

## Columns use the attribute up to 256 marks and 16 KiB of text, and the slot past either limit.
expect {
	label = |len| Str.repeat("x", len)
	attr_labels = Primitive.label_column_plan(List.repeat(label(63), 256))
	slot_labels = Primitive.label_column_plan(List.repeat(label(64), 256))
	max_floats = Primitive.f32_column_plan(List.repeat(1.0, 256))
	many_floats = Primitive.f32_column_plan(List.repeat(1.0, 257))
	Primitive.column_transport(256, 16384) == ViaAttr
		and Primitive.column_transport(257, 0) == ViaSlot
		and Primitive.column_transport(256, 16385) == ViaSlot
		and attr_labels.slot == ClearSlot
		and attr_labels.attr == Present(Primitive.encode_label_list(List.repeat(label(63), 256)))
		and slot_labels.attr == Absent
		and slot_labels.slot == InlineBytes(Primitive.label_bytes(List.repeat(label(64), 256)))
		and max_floats.slot == ClearSlot
		and many_floats == { attr: Absent, slot: InlineBytes(Primitive.f32_bytes(List.repeat(1.0, 257))) }
}

## Column plans clear the unused side, send one-entry float and colour lists and unrepresentable labels through the slot, and keep empty columns unset.
expect {
	c = SystemFacts.rgb(0, 103, 192)
	Primitive.f32_column_plan([]) == { attr: Absent, slot: ClearSlot }
		and Primitive.f32_column_plan([5.0]) == { attr: Absent, slot: InlineBytes(Primitive.f32_bytes([5.0])) }
		and Primitive.f32_column_plan([1.0, 2.5]) == { attr: Present("1,2.5"), slot: ClearSlot }
		and Primitive.color_column_plan([Color(c)]) == { attr: Absent, slot: InlineBytes(Primitive.color_bytes([Color(c)])) }
		and Primitive.color_column_plan([NoColor, Color(c)]) == { attr: Present("#00000000;#0067C0FF"), slot: ClearSlot }
		and Primitive.u32_column_plan([7]) == { attr: Present("7"), slot: ClearSlot }
		and Primitive.u32_column_plan([]) == { attr: Absent, slot: ClearSlot }
		and Primitive.label_column_plan(["a\nb"]) == { attr: Absent, slot: InlineBytes(Primitive.label_bytes(["a\nb"])) }
		and Primitive.label_column_plan([""]) == { attr: Absent, slot: InlineBytes(Primitive.label_bytes([""])) }
		and Primitive.label_column_plan(["x", ""]) == { attr: Present("x\n"), slot: ClearSlot }
}

## Visibility, draw order and geometry map onto their attribute or slot as the host reads them.
expect {
	Primitive.visibility_plan(AllVisible) == { attr: Absent, slot: ClearSlot }
		and Primitive.visibility_plan(OnlyIds([3, 4])) == { attr: Present("3,4"), slot: ClearSlot }
		and Primitive.visibility_plan(OnlyIds([])) == { attr: Present("none"), slot: ClearSlot }
		and Primitive.visibility_plan(VisibleMask([Bool.True, Bool.False])) == { attr: Absent, slot: InlineBytes([1]) }
		and Primitive.order_plan(NaturalOrder) == { attr: Absent, slot: ClearSlot }
		and Primitive.order_plan(DrawOrder([])) == { attr: Absent, slot: InlineBytes([]) }
		and Primitive.order_plan(DrawOrder([1, 0])) == { attr: Present("1,0"), slot: ClearSlot }
		and Primitive.geometry_data(NoGeometry) == ClearSlot
		and Primitive.geometry_data(InlineGeometry(Geometry.unit_square)) == InlineBytes(Geometry.to_bytes(Geometry.unit_square))
		and Primitive.geometry_data(AssetGeometry("regions.rgeo")) == PackagedAsset("regions.rgeo")
}

## Mark event decoder parses every field and reports each malformed one.
expect {
	click = Primitive.decode_mark(Click, "regions|42|10.5|-3|120|48.25|2|ctrl,shift|pen")
	enter = Primitive.decode_mark(Enter, "bars|0|0|0|1|2|0||mouse")
	click
		== Ok(
			Primitive.MarkEvent.{
				layer: "regions",
				id: 42,
				kind: Click,
				world_x: 10.5,
				world_y: -3.0,
				dip_x: 120.0,
				dip_y: 48.25,
				button: 2,
				mods: Primitive.KeyMods.{ ctrl: Bool.True, shift: Bool.True },
				pointer: Pen,
			},
		)
		and enter.map_ok(|e| (e.kind, e.pointer, e.mods)) == Ok((Enter, Mouse, Primitive.KeyMods.{}))
		and Primitive.decode_mark(Leave, "bars|0|0|0|0|0|0||touch").map_ok(|e| e.pointer) == Ok(Touch)
		and Primitive.decode_mark(Press, "a|b") == Err(WrongFieldCount(2))
		and Primitive.decode_mark(Press, "|1|0|0|0|0|0||mouse") == Err(EmptyLayer)
		and Primitive.decode_mark(Press, "l|x|0|0|0|0|0||mouse") == Err(InvalidMarkId("x"))
		and Primitive.decode_mark(Press, "l|1|abc|0|0|0|0||mouse") == Err(InvalidCoord(InvalidFloat("abc")))
		and Primitive.decode_mark(Press, "l|1|0|0|0|1e301|0||mouse") == Err(InvalidCoord(NonFinite("1e301")))
		and Primitive.decode_mark(Press, "l|1|0|0|0|0|300||mouse") == Err(InvalidButton("300"))
		and Primitive.decode_mark(Press, "l|1|0|0|0|0|0|hyper|mouse") == Err(InvalidMods(UnknownModifier("hyper")))
		and Primitive.decode_mark(Context, "l|1|0|0|0|0|2||trackball") == Err(InvalidPointerKind("trackball"))
}

## Buffer error decoder maps every host word and reports malformed payloads.
expect {
	words = ["too-large", "invalid-bytes", "unknown-slot", "unsupported", "non-finite", "unreadable"]
	decoded = words.map(|word| Primitive.decode_buffer_error("11:${word}").map_ok(|e| e.error))
	decoded == [Ok(TooLarge), Ok(InvalidBytes), Ok(UnknownSlot), Ok(Unsupported), Ok(NonFinite), Ok(Unreadable)]
		and Primitive.decode_buffer_error("3:non-finite") == Ok(Primitive.BufferErrorEvent.{ slot: 3, error: NonFinite })
		and Primitive.decode_buffer_error("nope") == Err(InvalidFormat("nope"))
		and Primitive.decode_buffer_error("x:too-large") == Err(InvalidSlot("x"))
		and Primitive.decode_buffer_error("70000:too-large") == Err(InvalidSlot("70000"))
		and Primitive.decode_buffer_error("3:bogus") == Err(UnknownError("bogus"))
}

## A canvas with shapes, rects and lines layers, mark and buffer-error handlers composes and mounts.
expect {
	bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				"",
				|local| {
					on_mark = local.set_value(|s, _| s)
					on_buffer_error = local.set_value(|s, _| s)
					Primitive.canvas(
						{
							world: Signals.const(Geometry.WorldRect.{ x: 0.0, y: 0.0, w: 10.0, h: 10.0 }),
							fit: Fill,
							y_axis: YUp,
							viewport: Signals.const(Geometry.Viewport.{ scale_x: 2.0, scale_y: 2.0 }),
							layout: Signals.const({ h: Px(120.0) }),
							a11y: Signals.const({ role: Role(GraphicsDocument), name: "Chart" }),
							on_mark: Handle(on_mark),
						},
						[
							Primitive.layer({
								key: "regions",
								kind: Shapes(Signals.const(InlineGeometry(Geometry.unit_square))),
								fill: Same(Signals.const(Color(SystemFacts.rgb(0, 103, 192)))),
								hover: Hover(Signals.const({ fill: Color(SystemFacts.rgb(0, 0, 0)) })),
								pick: PickFill,
								a11y: Labelled({ name: "Regions", role_description: "region", labels: Signals.const(["Square"]) }),
								on_buffer_error: Handle(on_buffer_error),
							}),
							Primitive.layer({
								key: "bars",
								kind: Rects({ x: Signals.const([0.0, 1.0, 2.0]), y: Same(Signals.const(0.0)), w: Same(Signals.const(0.8)), h: PerMark(Signals.const([1.0, 3.0, 2.0])) }),
								fill: PerMark(Signals.const([NoColor, Color(SystemFacts.rgb(1, 2, 3)), NoColor])),
								rect_radius: 0.1,
								visible: Visible(Signals.const(VisibleMask([Bool.True, Bool.False, Bool.True]))),
								order: Order(Signals.const(DrawOrder([2, 1, 0]))),
							}),
							Primitive.layer({
								key: "series",
								kind: Lines({ x: Signals.const([0.0, 5.0, 10.0]), y: Signals.const([0.0, 8.0, 4.0]), runs: Signals.const([3]) }),
								stroke: Same(Signals.const(Color(SystemFacts.rgb(200, 0, 0)))),
								stroke_width: Same(Signals.const(2.0)),
								join: Round,
								cap: Round,
								dash: [4.0, 2.0],
								ids: Ids(Signals.const([7])),
								space: ScreenSpace,
							}),
						],
					)
				},
			),
		),
	)
	bytes > 0
}

## `canvas-interaction` lists pan, bounds, zoom range, wheel mode and inertia as host-scene's `Interaction::parse` reads them, and `none` without pan or zoom.
expect {
	full = Primitive.Interaction.{ pan: Pan(ClampToWorld), zoom: Zoom({ min: 1.0, max: 64.0 }), inertia: Bool.True }
	zoom_only = Primitive.Interaction.{ zoom: Zoom({ min: 0.5, max: 8.0 }), wheel: WheelZooms }
	pan_only = Primitive.Interaction.{ pan: Pan(Unbounded), wheel: WheelScrollsPage }
	Primitive.encode_interaction(Primitive.Interaction.{}) == "none"
		and Primitive.encode_interaction(Primitive.Interaction.{ inertia: Bool.True }) == "none"
		and Primitive.encode_interaction(full) == "pan;bounds:clamp;zoom:1..64;wheel:ctrl-zoom;inertia"
		and Primitive.encode_interaction(zoom_only) == "zoom:0.5..8;wheel:zoom"
		and Primitive.encode_interaction(pan_only) == "pan;bounds:unbounded;wheel:scroll"
}

## Focus ring colours, gradients, symbol size space and label anchors spell their wire words.
expect {
	ring = Primitive.encode_focus_ring(FocusRing({ outer: SystemFacts.rgb(0, 0, 0), inner: SystemFacts.rgb(255, 255, 255) }))
	linear = Primitive.encode_gradient(
		Linear({
			angle_deg: 90.0,
			stops: [Primitive.color_stop(SystemFacts.rgb(255, 0, 0), 0.0), Primitive.color_stop(SystemFacts.rgba(0, 0, 255, 128), 1.5)],
		}),
	)
	radial = Primitive.encode_gradient(Radial({ cx: 0.5, cy: 0.25, r: 0.75, stops: [Primitive.color_stop(SystemFacts.rgb(1, 2, 3), -1.0)] }))
	token_grad = Primitive.encode_gradient(Linear({ angle_deg: 180.0, stops: [Primitive.token_stop("@viz.1*0.35", 0.0), Primitive.token_stop("@viz.1*0.0", 1.0)] }))
	anchors = [Center, Top, Bottom, Left, Right, TopLeft, TopRight, BottomLeft, BottomRight].map(Primitive.encode_label_anchor)
	Primitive.encode_focus_ring(HostFocusRing) == Absent
		and ring == Present("#000000FF;#FFFFFFFF")
		and linear == "linear(90,#FF0000FF@0,#0000FF80@1)"
		and radial == "radial(0.5,0.25,0.75,#010203FF@0)"
		and token_grad == "linear(180,@viz.1*0.35@0,@viz.1*0.0@1)"
		and [Screen, World].map(Primitive.encode_size_space) == ["screen", "world"]
		and anchors == ["center", "top", "bottom", "left", "right", "top-left", "top-right", "bottom-left", "bottom-right"]
}

## `viewport-change` decodes canonical 7-field payloads (`scale_x`, `scale_y`) and reports each malformed field.
expect {
	begin = Primitive.decode_viewport_change("begin,4,-2.5,2,3.5,pointer,false")
	phases = ["begin", "update", "end", "cancel"].map(|p| Primitive.decode_viewport_change("${p},0,0,1,1,app,false").map_ok(|c| c.phase))
	sources = ["pointer", "wheel", "touchpad", "touch", "keyboard", "app"].map(|s| Primitive.decode_viewport_change("update,0,0,1,1,${s},true").map_ok(|c| c.source))
	begin == Ok(Primitive.ViewportChange.{ phase: Begin, viewport: Geometry.Viewport.{ tx: 4.0, ty: -2.5, scale_x: 2.0, scale_y: 3.5 }, source: Pointer, momentum: Bool.False })
		and phases == [Ok(Begin), Ok(Update), Ok(End), Ok(Cancel)]
		and sources == [Ok(Pointer), Ok(Wheel), Ok(Touchpad), Ok(Touch), Ok(Keyboard), Ok(App)]
		and Primitive.decode_viewport_change("end,0,0,1,1,touchpad,true").map_ok(|c| c.momentum) == Ok(Bool.True)
		and Primitive.decode_viewport_change("a,b") == Err(WrongFieldCount(2))
		and Primitive.decode_viewport_change("go,0,0,1,1,app,false") == Err(InvalidPhase("go"))
		and Primitive.decode_viewport_change("end,x,0,1,1,app,false") == Err(InvalidNumber(InvalidFloat("x")))
		and Primitive.decode_viewport_change("end,0,0,1e39,1,app,false") == Err(InvalidNumber(NonFinite("1e39")))
		and Primitive.decode_viewport_change("end,0,0,1,1,pen,false") == Err(InvalidSource("pen"))
		and Primitive.decode_viewport_change("end,0,0,1,1,app,yes") == Err(InvalidMomentum("yes"))
}

## Mark UIA actions decode `mark:<layer>:<id>:click|focus`, keeping `:` inside the layer key, and `mark-focus` decodes as a mark event.
expect {
	Primitive.decode_a11y_action("mark:regions:42:click") == Ok(MarkClick({ layer: "regions", mark_id: 42 }))
		and Primitive.decode_a11y_action("mark:a:b:7:focus") == Ok(MarkFocus({ layer: "a:b", mark_id: 7 }))
		and Primitive.decode_a11y_action("mark:l:x:click") == Err(InvalidMarkId("x"))
		and Primitive.decode_a11y_action("mark:l:-1:click") == Err(InvalidMarkId("-1"))
		and Primitive.decode_a11y_action("mark::7:click") == Err(UnknownAction("mark::7:click"))
		and Primitive.decode_a11y_action("mark:l:7:hover") == Err(UnknownAction("mark:l:7:hover"))
		and Primitive.decode_a11y_action("mark:7:click") == Err(UnknownAction("mark:7:click"))
		and Primitive.decode_mark(Focus, "bars|3|0|0|1|2|0||mouse").map_ok(|e| (e.kind, e.id)) == Ok((Focus, 3))
}

## Symbols and labels layers send their kind, size space, anchor and offset, and high-contrast colour keeping, as constant attributes.
expect {
	symbols = layer_static_pairs({
		key: "sites",
		kind: Symbols({ symbol: Signals.const(InlineGeometry(Geometry.unit_circle)), x: Signals.const([1.0]), y: Signals.const([2.0]), size: Same(Signals.const(6.0)), size_space: World }),
		preserve_color_in_high_contrast: Bool.True,
	})
	labels = layer_static_pairs({
		key: "ticks",
		kind: Labels({ x: Signals.const([0.0]), y: Signals.const([0.0]), text: Signals.const(["0"]), anchor: TopLeft, offset_x: 2.0, offset_y: -4.0 }),
	})
	plain = layer_static_pairs({ key: "dots", kind: Symbols({ symbol: Signals.const(NoGeometry), x: Signals.const([]), y: Signals.const([]), size: Same(Signals.const(4.0)) }) })
	symbols.map(|(_, value)| value) == ["sites", "symbols", "world", "true"]
		and labels.map(|(_, value)| value) == ["ticks", "labels", "top-left", "2,-4"]
		and plain.len() == 2
}

## A canvas with interaction, animated viewport, cache and threshold policy, a focus ring, a gradient and symbols and labels layers composes and mounts.
expect {
	bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				"",
				|local| {
					on_mark = local.set_value(|s, _| s)
					on_viewport = local.set_value(|s, _| s)
					Primitive.canvas(
						{
							world: Signals.const(Geometry.WorldRect.{ x: 0.0, y: 0.0, w: 100.0, h: 50.0 }),
							y_axis: YUp,
							viewport_motion: Animate({ duration_ms: 200, ease: EaseOut }),
							interaction: { pan: Pan(ClampToWorld), zoom: Zoom({ min: 1.0, max: 16.0 }), inertia: Bool.True },
							cache: NoCache,
							a11y_threshold: 1000,
							focus_ring: Signals.const(FocusRing({ outer: SystemFacts.rgb(0, 0, 0), inner: SystemFacts.rgb(255, 255, 255) })),
							a11y: Signals.const({ role: Role(GraphicsDocument), name: "Scatter" }),
							input: { focusable: Signals.const(Bool.True) },
							paint: Signals.const({ gradient: Gradient(Linear({ angle_deg: 0.0, stops: [Primitive.color_stop(SystemFacts.rgb(255, 255, 255), 0.0), Primitive.color_stop(SystemFacts.rgb(0, 0, 0), 1.0)] })) }),
							on_mark: Handle(on_mark),
							on_viewport: Handle(on_viewport),
						},
						[
							Primitive.layer({
								key: "sites",
								kind: Symbols({
									symbol: Signals.const(InlineGeometry(Geometry.unit_circle)),
									x: Signals.const([10.0, 20.0, 30.0]),
									y: Signals.const([5.0, 25.0, 45.0]),
									size: PerMark(Signals.const([4.0, 8.0, 12.0])),
									rotation: Same(Signals.const(0.5)),
								}),
								fill_gradient: FillGradient(Signals.const(Gradient(Radial({ cx: 0.5, cy: 0.5, r: 0.5, stops: [Primitive.color_stop(SystemFacts.rgb(0, 114, 178), 1.0)] })))),
								pick: PickFill,
								preserve_color_in_high_contrast: Bool.True,
								a11y: Labelled({ name: "Sites", role_description: "site", labels: Signals.const(["A", "B", "C"]) }),
							}),
							Primitive.layer({
								key: "names",
								kind: Labels({
									x: Signals.const([10.0, 20.0]),
									y: Signals.const([5.0, 25.0]),
									text: Signals.const(["Alpha", "Beta"]),
									font_size: PerMark(Signals.const([12.0, 14.0])),
									priority: Priority(Signals.const([1.0, 2.0])),
									anchor: Bottom,
									offset_y: -6.0,
								}),
								fill: Same(Signals.const(Color(SystemFacts.rgb(32, 32, 32)))),
								space: ScreenSpace,
							}),
						],
					)
				},
			),
		),
	)
	bytes > 0
}

## `TextPaint` typography fields (`line_height`, `slant`, `numerals`) and `ScrollProps.extra_attrs` preserve defaults and mount cleanly.
expect {
	defaults = Primitive.TextPaint.{}
	styled = Primitive.TextPaint.{ line_height: 24.0, slant: Italic, numerals: Tabular }
	bytes = Program.mounts(
		Signals.program(
			|| Primitive.scroll(
				{
					axis: Y,
					extra_attrs: [Signals.attr("spec-kind", "scroll-view"), Signals.attr("sv-bar", "12")],
				},
				[
					Primitive.text(Signals.const("12345"), { style: Signals.const(styled) }),
				],
			),
		),
	)
	defaults.line_height == 0.0
		and defaults.slant == Normal
		and defaults.numerals == Proportional
		and styled.line_height == 24.0
		and styled.slant == Italic
		and styled.numerals == Tabular
		and bytes > 0
}

## CSS Grid track templates, sticky edges, and dual-axis gap fields preserve defaults, encode cleanly, and mount.
expect {
	defaults = Primitive.Layout.{}
	fixed = Primitive.Layout.{
		grid_tracks: [RepeatFixed(3, SimpleMinMax(MinPx(0.0), MaxFr(1.0)))],
		col_gap: 12.0,
		row_gap: 8.0,
	}
	auto_fill = Primitive.Layout.{
		grid_tracks: [RepeatAutoFill(SimpleMinMax(MinPx(120.0), MaxFr(1.0)))],
		col_gap: 16.0,
		row_gap: 10.0,
		sticky: StickyTopLeft,
	}
	bytes = Program.mounts(
		Signals.program(
			|| Primitive.box(
				{ layout: Signals.const(fixed) },
				[Primitive.box({ layout: Signals.const(auto_fill) }, [])],
			),
		),
	)
	defaults.grid_tracks == []
		and defaults.sticky == NotSticky
		and defaults.row_gap == 0.0
		and defaults.col_gap == 0.0
		and Primitive.encode_grid_tracks_presence([]) == Absent
		and Primitive.encode_grid_tracks([Px(36.0), MinMax(MinPx(120.0), MaxFr(1.0)), Auto, Pct(25.0), MinContent, MaxContent]) == "36px minmax(120px,1fr) auto 25% min-content max-content"
		and Primitive.encode_grid_tracks([RepeatFixed(3, SimpleFr(1.0)), RepeatAutoFill(SimpleMinMax(MinPx(120.0), MaxFr(1.0))), RepeatAutoFit(SimplePx(80.0))]) == "repeat(3,1fr) repeat(auto-fill,minmax(120px,1fr)) repeat(auto-fit,80px)"
		and Primitive.encode_sticky_edge(NotSticky) == Absent
		and Primitive.encode_sticky_edge(StickyTopLeft) == Present("top-left")
		and fixed.col_gap == 12.0
		and fixed.row_gap == 8.0
		and bytes > 0
}

## Virtual scroll viewport-window, NUL-delimited DnD codecs, and ServiceCommand(122) binary framing round-trip cleanly.
expect {
	win_ok = Primitive.decode_viewport_window("49994,22,100000,1600000.5,640")
	win_bad_count = Primitive.decode_viewport_window("0,10,20")
	win_bad_u64 = Primitive.decode_viewport_window("-1,10,20,0,640")
	win_bad_f64 = Primitive.decode_viewport_window("0,10,20,nan,640")

	ds_ok = Primitive.decode_drag_start("row,1\u(0000)dg-row")
	ds_empty = Primitive.decode_drag_start("\u(0000)dg-row")
	do_ok = Primitive.decode_drag_over("row-1\u(0000)row-2\u(0000)dg-row\u(0000)before")
	drop_ok = Primitive.decode_drop("row-1\u(0000)row-2\u(0000)dg-row\u(0000)inside")
	drop_bad = Primitive.decode_drop("row-1\u(0000)row-2\u(0000)dg-row\u(0000)diagonal")
	de_acc = Primitive.decode_drag_end("row-1\u(0000)dg-row\u(0000)accepted")
	de_can = Primitive.decode_drag_end("row-1\u(0000)dg-row\u(0000)cancelled")
	de_bad = Primitive.decode_drag_end("row-1\u(0000)dg-row\u(0000)maybe")

	idx_payload = Primitive.scene_scroll_to_index_payload({ target: "g", index: 500, align: Center, behavior: Smooth })
	off_payload = Primitive.scene_scroll_to_offset_payload({ target: "g", x: KeepOffset, y: Offset(128.0), behavior: Instant })
	delta_payload = Primitive.scene_scroll_by_delta_payload({ target: "g", dx: 0.0, dy: 48.0, behavior: Instant })

	win_ok == Ok(Primitive.ViewportWindowEvent.{ start: 49994, count: 22, total: 100000, scroll_y: 1600000.5, view_height: 640.0 })
		and win_bad_count == Err(WrongFieldCount(3))
		and win_bad_u64 == Err(InvalidUnsigned(Start, "-1"))
		and win_bad_f64.is_err()
		and ds_ok == Ok(Primitive.DragStartEvent.{ source_key: "row,1", channel: "dg-row" })
		and ds_empty == Err(EmptyField(SourceKey))
		and do_ok == Ok(Primitive.DragOverEvent.{ source_key: "row-1", target_key: "row-2", channel: "dg-row", placement: Before })
		and drop_ok == Ok(Primitive.DropEvent.{ source_key: "row-1", target_key: "row-2", channel: "dg-row", placement: Inside })
		and drop_bad == Err(UnknownPlacement("diagonal"))
		and de_acc == Ok(Primitive.DragEndEvent.{ source_key: "row-1", channel: "dg-row", outcome: Accepted })
		and de_can == Ok(Primitive.DragEndEvent.{ source_key: "row-1", channel: "dg-row", outcome: Cancelled })
		and de_bad == Err(UnknownOutcome("maybe"))
		and idx_payload.len() == 16
		and off_payload.len() == 24
		and delta_payload.len() == 23
}

## `Primitive.image` encodes `image-fit` words and mounts cleanly with layout, paint, a11y, input, reference, and extra attrs.
expect {
	fits = [Contain, Cover, Fill].map(Primitive.encode_image_fit)
	bytes = Program.mounts(
		Signals.program(
			|| Primitive.box(
				{},
				[
					Primitive.image({}),
					Primitive.image({
						fit: Cover,
						layout: Signals.const({ w: Px(64.0), h: Px(64.0) }),
						paint: Signals.const({ radius: 8.0, opacity: 0.9 }),
						a11y: Signals.const({ name: "Avatar" }),
						reference: "avatar-ref",
						extra_attrs: [Signals.attr("img-src", "logo.png")],
					}),
					Primitive.image({
						fit: Fill,
						a11y: Signals.const({ hidden: Bool.True }),
					}),
				],
			),
		),
	)
	fits == ["contain", "cover", "fill"] and bytes > 0
}

mount_wire_bytes : (() -> Elem(Signals.Root)) -> List(U8)
mount_wire_bytes = |view| {
	(_, commands, _) = (Program.driver(Signals.program(view)).init)([], [])
	commands
}

## `static_box({}, [])` emits 0 attributes, 0 signal holes, and matches a bare `prim-box` byte-for-byte.
expect {
	static_bytes = mount_wire_bytes(|| Primitive.static_box({}, []))
	bare_bytes = mount_wire_bytes(|| Signals.element("prim-box", [], []))
	reactive_bytes = mount_wire_bytes(|| Primitive.box({}, []))
	static_bytes == bare_bytes
		and static_bytes.len() < reactive_bytes.len()
		and Primitive.static_layout_attrs(Primitive.Layout.{}).is_empty()
		and Primitive.static_paint_attrs(Primitive.Paint.{}).is_empty()
		and Primitive.static_a11y_attrs(Primitive.A11y.{}).is_empty()
		and Primitive.static_input_attrs(Primitive.StaticInput.{}).is_empty()
}

## `static_text` and `static_text_literal` with `text_style` + `text_tone` emit ONLY those two static attrs and the text node.
expect {
	sig = Signals.const("Status ready")
	static_sig_bytes = mount_wire_bytes(
		|| Primitive.static_text(
			sig,
			{
				style: { text_style: "body", text_tone: "secondary" },
				extra_attrs: [Signals.attr("spec-kind", "text")],
			},
		),
	)
	expected_sig_bytes = mount_wire_bytes(
		|| Signals.element(
			"prim-text",
			[
				Signals.attr("text-style", "body"),
				Signals.attr("text-tone", "secondary"),
				Signals.attr("spec-kind", "text"),
			],
			[Signals.text_s(sig)],
		),
	)
	static_lit_bytes = mount_wire_bytes(
		|| Primitive.static_text_literal(
			"Caption",
			{ style: { text_style: "caption", text_tone: "primary" } },
		),
	)
	expected_lit_bytes = mount_wire_bytes(
		|| Signals.element(
			"prim-text",
			[
				Signals.attr("text-style", "caption"),
				Signals.attr("text-tone", "primary"),
			],
			[Signals.text("Caption")],
		),
	)
	reactive_text_bytes = mount_wire_bytes(|| Primitive.text(sig, {}))
	static_sig_bytes == expected_sig_bytes
		and static_lit_bytes == expected_lit_bytes
		and static_lit_bytes.len() < reactive_text_bytes.len()
}

## `static_layout_attrs` omits all defaults and emits exact wire attributes for every non-default field.
expect {
	full_layout = Primitive.Layout.{
		dir: Row,
		gap: 8.0,
		pad: Primitive.edges_xy(12.0, 6.0),
		layout_margin: Primitive.Edges.{ top: 2.0, right: 0.0, bottom: 4.0, left: -1.0 },
		align: Center,
		justify: Between,
		grow: 1.0,
		shrink: 0.0,
		w: Pct(100.0),
		h: Px(32.0),
		min_w: Px(120.0),
		min_h: Px(24.0),
		max_w: Px(400.0),
		max_h: Pct(80.0),
		pos: Absolute,
		inset: Primitive.Insets.{ top: Px(4.0), right: Auto, bottom: Px(8.0), left: Pct(10.0) },
		wrap: Bool.True,
		stack_below: 640.0,
		grid_tracks: [RepeatFixed(3, SimpleMinMax(MinPx(0.0), MaxFr(1.0)))],
		row_gap: 10.0,
		col_gap: 14.0,
	}
	actual = mount_wire_bytes(|| Signals.element("prim-box", Primitive.static_layout_attrs(full_layout), []))
	expected = mount_wire_bytes(
		|| Signals.element(
			"prim-box",
			[
				Signals.attr("layout-dir", "row"),
				Signals.attr("layout-gap", "8"),
				Signals.attr("layout-pad", "6,12,6,12"),
				Signals.attr("layout-margin", "2,0,4,-1"),
				Signals.attr("layout-align", "center"),
				Signals.attr("layout-justify", "between"),
				Signals.attr("layout-grow", "1"),
				Signals.attr("layout-shrink", "0"),
				Signals.attr("layout-w", "100%"),
				Signals.attr("layout-h", "32"),
				Signals.attr("layout-min-w", "120"),
				Signals.attr("layout-min-h", "24"),
				Signals.attr("layout-max-w", "400"),
				Signals.attr("layout-max-h", "80%"),
				Signals.attr("layout-pos", "absolute"),
				Signals.attr("layout-inset", "4,,8,10%"),
				Signals.attr("layout-wrap", "wrap"),
				Signals.attr("layout-stack-below", "640"),
				Signals.attr("layout-grid-tracks", "repeat(3,minmax(0px,1fr))"),
				Signals.attr("layout-row-gap", "10"),
				Signals.attr("layout-col-gap", "14"),
			],
			[],
		),
	)
	Primitive.static_layout_attrs(full_layout).len() == 21 and actual == expected
}

## `static_paint_attrs` encodes semantic `@token` and host-driven state-paint fields alongside non-default paint properties.
expect {
	token_paint = Primitive.Paint.{
		fill_token: "@control.fill.default",
		border_token: "@control.stroke.default",
		border_width: Uniform(1.0),
		radius: 4.0,
		opacity: 0.9,
		scale: 0.98,
		clip: Bool.True,
		cursor: Pointer,
		transitions: [{ prop: "fill", duration_ms: 83, ease: EaseOut }],
		transform: Primitive.Transform2D.{ tx: 2.0 },
		hover_fill: "@control.fill.secondary",
		pressed_fill: "@control.fill.tertiary",
		disabled_fill: "@control.fill.disabled",
		focus_fill: "#112233FF",
		hover_border: "@control.stroke.secondary",
		pressed_border: "@control.stroke.default",
		disabled_border: "@control.stroke.disabled",
		focus_border: "@focus.stroke.outer",
		hover_color: "@text.primary",
		pressed_color: "@text.secondary",
		disabled_color: "@text.disabled",
		focus_color: "@text.accent",
	}
	actual = mount_wire_bytes(|| Signals.element("prim-box", Primitive.static_paint_attrs(token_paint), []))
	expected = mount_wire_bytes(
		|| Signals.element(
			"prim-box",
			[
				Signals.attr("fill", "@control.fill.default"),
				Signals.attr("border-color", "@control.stroke.default"),
				Signals.attr("border-width", "1"),
				Signals.attr("radius", "4"),
				Signals.attr("opacity", "0.9"),
				Signals.attr("scale", "0.98"),
				Signals.attr("clip", "true"),
				Signals.attr("cursor", "pointer"),
				Signals.attr("transition", "fill:83:ease-out"),
				Signals.attr("transform", "translate(2,0) rotate(0) scale(1,1) origin(50%,50%)"),
				Signals.attr("hover-fill", "@control.fill.secondary"),
				Signals.attr("pressed-fill", "@control.fill.tertiary"),
				Signals.attr("disabled-fill", "@control.fill.disabled"),
				Signals.attr("focus-fill", "#112233FF"),
				Signals.attr("hover-border-color", "@control.stroke.secondary"),
				Signals.attr("pressed-border-color", "@control.stroke.default"),
				Signals.attr("disabled-border-color", "@control.stroke.disabled"),
				Signals.attr("focus-border-color", "@focus.stroke.outer"),
				Signals.attr("hover-color", "@text.primary"),
				Signals.attr("pressed-color", "@text.secondary"),
				Signals.attr("disabled-color", "@text.disabled"),
				Signals.attr("focus-color", "@text.accent"),
			],
			[],
		),
	)
	# Explicit Color/Gradient takes precedence over `fill_token` / `border_token`.
	explicit_paint = Primitive.Paint.{
		fill: Color(SystemFacts.rgb(0, 103, 192)),
		fill_token: "@ignored",
		border_color: Color(SystemFacts.rgb(16, 32, 48)),
		border_token: "@ignored",
	}
	explicit_actual = mount_wire_bytes(|| Signals.element("prim-box", Primitive.static_paint_attrs(explicit_paint), []))
	explicit_expected = mount_wire_bytes(
		|| Signals.element(
			"prim-box",
			[
				Signals.attr("fill", "#0067C0FF"),
				Signals.attr("border-color", "#102030FF"),
			],
			[],
		),
	)
	Primitive.static_paint_attrs(token_paint).len() == 22
		and actual == expected
		and explicit_actual == explicit_expected
}

## `static_text_paint_attrs` preserves default dark text color when untoned, skips default color when `text_tone` is set, and emits overrides cleanly.
expect {
	default_actual = mount_wire_bytes(|| Signals.element("prim-text", Primitive.static_text_paint_attrs(Primitive.TextPaint.{}), []))
	default_expected = mount_wire_bytes(|| Signals.element("prim-text", [Signals.attr("color", "#1A1A1AFF")], []))

	token_style = Primitive.TextPaint.{
		text_style: "heading",
		text_tone: "accent",
		font_family: "Cascadia Mono",
		font_size: 20.0,
		font_weight: 600,
		color_token: "@text.accent",
		align: Center,
		wrap: Ellipsis,
		line_height: 28.0,
		slant: Italic,
		numerals: Tabular,
		hover_color: "@text.primary",
		pressed_color: "@text.secondary",
		disabled_color: "@text.disabled",
		focus_color: "@text.accent",
	}
	token_actual = mount_wire_bytes(|| Signals.element("prim-text", Primitive.static_text_paint_attrs(token_style), []))
	token_expected = mount_wire_bytes(
		|| Signals.element(
			"prim-text",
			[
				Signals.attr("text-style", "heading"),
				Signals.attr("text-tone", "accent"),
				Signals.attr("font-family", "Cascadia Mono"),
				Signals.attr("font-size", "20"),
				Signals.attr("font-weight", "600"),
				Signals.attr("color", "@text.accent"),
				Signals.attr("text-align", "center"),
				Signals.attr("text-wrap", "ellipsis"),
				Signals.attr("text-line-height", "28"),
				Signals.attr("text-italic", "true"),
				Signals.attr("text-tabular", "true"),
				Signals.attr("hover-color", "@text.primary"),
				Signals.attr("pressed-color", "@text.secondary"),
				Signals.attr("disabled-color", "@text.disabled"),
				Signals.attr("focus-color", "@text.accent"),
			],
			[],
		),
	)

	toned_override = Primitive.TextPaint.{ text_tone: "secondary", color: SystemFacts.rgb(255, 0, 0) }
	override_actual = mount_wire_bytes(|| Signals.element("prim-text", Primitive.static_text_paint_attrs(toned_override), []))
	override_expected = mount_wire_bytes(
		|| Signals.element(
			"prim-text",
			[
				Signals.attr("text-tone", "secondary"),
				Signals.attr("color", "#FF0000FF"),
			],
			[],
		),
	)

	default_actual == default_expected
		and token_actual == token_expected
		and override_actual == override_expected
}

## `static_a11y_attrs` emits exact wire attributes for every non-default accessibility field.
expect {
	full_a11y = Primitive.A11y.{
		id: "slider-1",
		role: Role(Slider),
		name: "Volume",
		description: "Master volume",
		live: Polite,
		disabled: Bool.True,
		expanded: Expanded(Bool.True),
		checked: Checked(Mixed),
		selected: Selected(Bool.False),
		invalid: Bool.True,
		read_only: Bool.True,
		value_now: Val(50.0),
		value_min: Val(0.0),
		value_max: Val(100.0),
		value_step: Val(5.0),
		value_text: "50%",
		labelled_by: "lbl-1",
		described_by: "desc-1",
		actions: [Increment, Decrement],
		hidden: Bool.True,
		role_description: "volume slider",
	}
	actual = mount_wire_bytes(|| Signals.element("prim-box", Primitive.static_a11y_attrs(full_a11y), []))
	expected = mount_wire_bytes(
		|| Signals.element(
			"prim-box",
			[
				Signals.attr("a11y-id", "slider-1"),
				Signals.attr("a11y-role", "slider"),
				Signals.attr("a11y-name", "Volume"),
				Signals.attr("a11y-description", "Master volume"),
				Signals.attr("a11y-live", "polite"),
				Signals.attr("a11y-disabled", "true"),
				Signals.attr("a11y-expanded", "true"),
				Signals.attr("a11y-checked", "mixed"),
				Signals.attr("a11y-selected", "false"),
				Signals.attr("a11y-invalid", "true"),
				Signals.attr("a11y-read-only", "true"),
				Signals.attr("a11y-value-now", "50"),
				Signals.attr("a11y-value-min", "0"),
				Signals.attr("a11y-value-max", "100"),
				Signals.attr("a11y-value-step", "5"),
				Signals.attr("a11y-value-text", "50%"),
				Signals.attr("a11y-labelled-by", "lbl-1"),
				Signals.attr("a11y-described-by", "desc-1"),
				Signals.attr("a11y-actions", "increment,decrement"),
				Signals.attr("a11y-hidden", "true"),
				Signals.attr("a11y-role-description", "volume slider"),
			],
			[],
		),
	)
	Primitive.static_a11y_attrs(full_a11y).len() == 21 and actual == expected
}

## `static_shape`, `static_scroll`, `static_image`, and `static_text_edit` omit host defaults and encode tokens cleanly.
expect {
	default_scroll = mount_wire_bytes(|| Primitive.static_scroll({}, []))
	bare_scroll = mount_wire_bytes(|| Signals.element("prim-scroll", [], []))

	default_image = mount_wire_bytes(|| Primitive.static_image({}))
	bare_image = mount_wire_bytes(|| Signals.element("prim-image", [], []))

	icon_shape = mount_wire_bytes(
		|| Primitive.static_shape({
			layout: { w: Px(16.0), h: Px(16.0) },
			shape: {
				kind: Path("M0 0 L8 8"),
				stroke_token: "@text.primary",
				stroke_width: 1.5,
				hover_fill: "@accent.fill.default",
			},
		}),
	)
	expected_shape = mount_wire_bytes(
		|| Signals.element(
			"prim-shape",
			[
				Signals.attr("layout-w", "16"),
				Signals.attr("layout-h", "16"),
				Signals.attr("shape-path", "M0 0 L8 8"),
				Signals.attr("stroke-color", "@text.primary"),
				Signals.attr("stroke-width", "1.5"),
				Signals.attr("hover-fill", "@accent.fill.default"),
			],
			[],
		),
	)

	composed_bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				"hello",
				|local| {
					on_input = local.set_value(|_, v| v)
					on_scroll = local.set_value(|s, _| s)
					on_click = local.set_value(|s, _| s)
					Primitive.static_box(
						{
							layout: { dir: Column, gap: 8.0 },
							paint: { fill_token: "@surface.layer.default", radius: 6.0 },
							input: { focusable: Focusable, on_click: OnClick(on_click) },
							reference: "root-box",
						},
						[
							Primitive.static_text_literal("Title", { style: { text_style: "title", text_tone: "primary" } }),
							Primitive.static_text(local.signal(), { style: { text_style: "body", text_tone: "secondary" } }),
							Primitive.static_scroll({ axis: Both, on_scroll: Handle(on_scroll) }, []),
							Primitive.static_image({ fit: Cover, layout: { w: Px(32.0), h: Px(32.0) } }),
							Primitive.static_shape({ shape: { kind: Circle, fill_token: "@accent.fill.default" } }),
							Primitive.static_text_edit({
								value: local.signal(),
								placeholder: "Search",
								read_only: Bool.True,
								enabled: Disabled,
								style: {
									color_token: "@text.primary",
									placeholder_color_token: "@text.secondary",
									selection_color_token: "@accent.fill.default",
									caret_color_token: "@text.primary",
								},
								on_input,
							}),
						],
					)
				},
			),
		),
	)

	default_scroll == bare_scroll
		and default_image == bare_image
		and icon_shape == expected_shape
		and composed_bytes > 0
}

## Static Layout metric token overrides, density_attr, and 0.4.0 A11y fields emit exact wire attributes with zero signal holes.
expect {
	actual = mount_wire_bytes(
		|| Primitive.static_box(
			{
				layout: {
					dir: Row,
					gap_token: "@space.gap",
					pad_token: "@space.pad-y,@space.pad-x",
					w_token: "@size.icon",
					h_token: "@size.control-h",
					min_h_token: "@size.control-sm-h",
				},
				a11y: {
					role: Role(Navigation),
					landmark: Bool.True,
					required: Bool.True,
					pos_in_set: Pos(2),
					set_size: Size(5),
					active_descendant: "opt-2",
					controls: "panel-1 panel-2",
				},
				extra_attrs: [Primitive.density_attr(Compact)],
			},
			[],
		),
	)
	expected = mount_wire_bytes(
		|| Signals.element(
			"prim-box",
			[
				Signals.attr("layout-dir", "row"),
				Signals.attr("layout-gap", "@space.gap"),
				Signals.attr("layout-pad", "@space.pad-y,@space.pad-x"),
				Signals.attr("layout-w", "@size.icon"),
				Signals.attr("layout-h", "@size.control-h"),
				Signals.attr("layout-min-h", "@size.control-sm-h"),
				Signals.attr("a11y-role", "navigation"),
				Signals.attr("a11y-pos-in-set", "2"),
				Signals.attr("a11y-set-size", "5"),
				Signals.attr("a11y-landmark", "true"),
				Signals.attr("a11y-required", "true"),
				Signals.attr("a11y-active-descendant", "opt-2"),
				Signals.attr("a11y-controls", "panel-1 panel-2"),
				Signals.attr("density", "compact"),
			],
			[],
		),
	)
	actual == expected
}

## SelectionChange and Wheel decoders parse valid wire payloads and reject malformed ones.
expect {
	sel_ok = Primitive.decode_selection_change("2,7")
	sel_rev = Primitive.decode_selection_change("5,1")
	sel_bad = ["", "2", "2,3,4", "-1,2", "a,2", "2,b"]
	wheel_plain = Primitive.decode_wheel("0,-48,")
	wheel_plus = Primitive.decode_wheel("12.5,-24,ctrl+shift")
	wheel_comma = Primitive.decode_wheel("-6,18,alt,meta")
	wheel_bad = ["", "0,-48", "nan,0,", "0,1e301,", "0,-48,hyper"]
	sel_ok == Ok(Primitive.SelectionRange.{ anchor: 2, focus: 7 })
		and sel_rev == Ok(Primitive.SelectionRange.{ anchor: 5, focus: 1 })
		and sel_bad.all(|p| Primitive.decode_selection_change(p).is_err())
		and wheel_plain == Ok(Primitive.WheelEvent.{ dx: 0.0, dy: -48.0, mods: Primitive.KeyMods.{} })
		and wheel_plus == Ok(Primitive.WheelEvent.{ dx: 12.5, dy: -24.0, mods: Primitive.KeyMods.{ ctrl: Bool.True, shift: Bool.True } })
		and wheel_comma == Ok(Primitive.WheelEvent.{ dx: -6.0, dy: 18.0, mods: Primitive.KeyMods.{ alt: Bool.True, meta: Bool.True } })
		and wheel_bad.all(|p| Primitive.decode_wheel(p).is_err())
		and Primitive.encode_selection_range(Primitive.SelectionRange.{ anchor: 3, focus: 9 }) == "3,9"
		and Primitive.encode_wheel_policy(Default) == "default"
		and Primitive.encode_wheel_policy(CaptureWhenFocused) == "capture-when-focused"
}

## `static_text_edit` and `static_box` emit `text-align`, `text-tabular`, `max-length`, `selection-range`, `wheel-policy`, `selection-change`, and `wheel` accurately with zero extra holes when defaulted.
expect {
	actual_edit = mount_wire_bytes(
		|| Signals.state(
			"123.45",
			|local| Primitive.static_text_edit({
				value: local.signal(),
				on_input: local.set_value(|_, next| next),
				style: { text_align: End, numerals: Tabular },
				max_length: MaxChars(12),
				selection_range: SelectionRange(Primitive.SelectionRange.{ anchor: 0, focus: 6 }),
				wheel_policy: CaptureWhenFocused,
			}),
		),
	)
	expected_edit = mount_wire_bytes(
		|| Signals.state(
			"123.45",
			|local| Signals.element(
				"prim-text-edit",
				[
					Signals.attr_s("value", local.signal()),
					Signals.attr("max-length", "12"),
					Signals.attr("selection-range", "0,6"),
					Signals.attr("wheel-policy", "capture-when-focused"),
					Signals.attr("text-align", "end"),
					Signals.attr("text-tabular", "true"),
					Signals.attr("color", "#1A1A1AFF"),
					Signals.attr("placeholder-color", "#666666FF"),
					Signals.attr("selection-color", "#0067C060"),
					Signals.attr("caret-color", "#1A1A1AFF"),
					Signals.on("input", local.set_value(|_, next| next)),
				],
				[],
			),
		),
	)
	actual_box = mount_wire_bytes(
		|| Primitive.static_box({ input: { focusable: Focusable, wheel_policy: CaptureWhenFocused } }, []),
	)
	expected_box = mount_wire_bytes(
		|| Signals.element(
			"prim-box",
			[
				Signals.attr("focusable", "true"),
				Signals.attr("wheel-policy", "capture-when-focused"),
			],
			[],
		),
	)
	actual_edit == expected_edit
		and actual_box == expected_box
		and Primitive.static_input_attrs(Primitive.StaticInput.{}).is_empty()
}

## Tier 1 canvas encoders and decoders cover axis locks, brush/lasso events, scale bar, token colors, dash palette, and Images layers.
expect {
	inter = Primitive.encode_interaction(
		Primitive.Interaction.{
			pan: Pan(ClampToWorld),
			pan_axis: X,
			zoom: Zoom({ min: 1.0, max: 16.0 }),
			zoom_y: ZoomY({ min: 0.5, max: 4.0 }),
			zoom_axis: X,
			drag: DragBrush(BrushXY),
			shift_brush: ShiftBrush(BrushX),
			alt_lasso: AltLassoPoly,
			lasso_step_dip: 6.0,
		},
	)
	brush_only = Primitive.encode_interaction(Primitive.Interaction.{ drag: DragLasso })
	scale_bar = Primitive.encode_scale_bar(
		ScaleBar({
			meters_per_world_unit: 100.0,
			units: Dual,
			anchor: BottomLeft,
			margin_x: 16.0,
			margin_y: 8.0,
			max_width_dip: 160.0,
		}),
	)
	brush_ok = Primitive.decode_brush_change("end|xy|10|20|50|80|100|200|140|260|shift")
	lasso_ok = Primitive.decode_lasso_change("end|0,0;10,0;10,10|0,0;20,0;20,20|alt")
	token_plan = Primitive.color_column_plan([Token("@viz.1"), Token("@viz.2*0.5")])
	dash_pal = Primitive.encode_dash_palette([[], [6.0, 4.0], [2.0, 3.0]])
	inter == "pan;bounds:clamp;pan-axis:x;zoom:1..16;zoom-y:0.5..4;zoom-axis:x;wheel:ctrl-zoom;drag:brush-xy;shift-brush:x;alt-lasso:poly;lasso-step:6"
		and brush_only == "wheel:ctrl-zoom;drag:lasso"
		and scale_bar == Present("units:dual;meters:100;anchor:bottom-left;margin:16,8;max-width:160")
		and Primitive.encode_scale_bar(NoScaleBar) == Absent
		and brush_ok
			== Ok(
				Primitive.BrushEvent.{
					phase: End,
					axis: BrushXY,
					world: Geometry.WorldRect.{ x: 10.0, y: 20.0, w: 40.0, h: 60.0 },
					dip: Geometry.WorldRect.{ x: 100.0, y: 200.0, w: 40.0, h: 60.0 },
					mods: Primitive.KeyMods.{ shift: Bool.True },
				},
			)
		and Primitive.decode_brush_change("bad") == Err(WrongFieldCount(1))
		and lasso_ok
			== Ok(
				Primitive.LassoEvent.{
					phase: End,
					world_points: [Primitive.LassoPoint.{ x: 0.0, y: 0.0 }, Primitive.LassoPoint.{ x: 10.0, y: 0.0 }, Primitive.LassoPoint.{ x: 10.0, y: 10.0 }],
					dip_points: [Primitive.LassoPoint.{ x: 0.0, y: 0.0 }, Primitive.LassoPoint.{ x: 20.0, y: 0.0 }, Primitive.LassoPoint.{ x: 20.0, y: 20.0 }],
					mods: Primitive.KeyMods.{ alt: Bool.True },
				},
			)
		and Primitive.decode_lasso_change("end|bad||") == Err(InvalidPoint("bad"))
		and token_plan == { attr: Present("@viz.1;@viz.2*0.5"), slot: ClearSlot }
		and dash_pal == "solid|6,4|2,3"
}

## `Images` layer, label typography/rotation/collision, and slots 15..=17 mount cleanly.
expect {
	bytes = mount_wire_bytes(
		|| Primitive.canvas(
			{
				world: Signals.const(Geometry.WorldRect.{ x: 0.0, y: 0.0, w: 100.0, h: 100.0 }),
				reference: "geo-canvas",
				scale_bar: Signals.const(ScaleBar({ meters_per_world_unit: 1.0 })),
				brush_bounds: Signals.const(ClipRect(Geometry.WorldRect.{ x: 10.0, y: 10.0, w: 80.0, h: 80.0 })),
				brush_style: Signals.const(BrushStyle({ fill: Token("@viz.brush.fill"), stroke: Token("@viz.brush.stroke") })),
			},
			[
				Primitive.layer({
					key: "tiles",
					kind: Images({
						x: Signals.const([0.0]),
						y: Same(Signals.const(0.0)),
						w: Same(Signals.const(50.0)),
						h: Same(Signals.const(50.0)),
						image_ids: Signals.const([1]),
						images: ImageEntries(Signals.const([{ id: 1, source: PackagedImage("tile.png") }])),
						sampling: Nearest,
					}),
					clip: Clip(Signals.const(ClipRect(Geometry.WorldRect.{ x: 0.0, y: 0.0, w: 100.0, h: 100.0 }))),
				}),
				Primitive.layer({
					key: "ticks",
					kind: Labels({
						x: Signals.const([10.0, 50.0]),
						y: Signals.const([90.0, 90.0]),
						text: Signals.const(["2025", "2026"]),
						font_family: "Cascadia Mono",
						font_weight: 600,
						numerals: Tabular,
						rotation: Same(Signals.const(-0.785)),
						padding: 4.0,
						collide: NoCollide,
					}),
					fill: Same(Signals.const(Token("@text.secondary"))),
				}),
				Primitive.layer({
					key: "atlas",
					kind: Symbols({
						symbol: Signals.const(InlineGeometry(Geometry.unit_square)),
						x: Signals.const([20.0, 60.0]),
						y: Signals.const([20.0, 60.0]),
						size: Same(Signals.const(12.0)),
						symbol_index: PerMark(Signals.const([0, 1])),
					}),
					stroke: Same(Signals.const(Token("@viz.1"))),
					stroke_width: PerMark(Signals.const([1.0, 3.0])),
					dash_palette: [[], [4.0, 2.0]],
					dash_index: PerMark(Signals.const([0, 1])),
				}),
			],
		),
	)
	text = Str.from_utf8_lossy(bytes)
	text.contains("canvas-ref")
		and text.contains("geo-canvas")
		and text.contains("canvas-scale-bar")
		and text.contains("layer-clip")
		and text.contains("layer-image-sampling")
		and text.contains("nearest")
		and text.contains("layer-font-family")
		and text.contains("Cascadia Mono")
		and text.contains("layer-font-weight")
		and text.contains("layer-text-tabular")
		and text.contains("layer-label-collide")
		and text.contains("layer-stroke-dash-palette")
		and text.contains("layer-symbol-index")
}

## `TeaLabelMarks` emits `layer-font-family` when `font_family` is non-empty and omits it at default.
expect {
	bytes = mount_wire_bytes(
		|| Primitive.mount_tea_layer(
			Signals.const(
				Primitive.TeaLayerProps.{
					key: "term",
					kind: Labels({
						x: [0.0],
						y: [0.0],
						text: ["$ ls"],
						font_family: "Cascadia Mono",
					}),
				},
			),
		),
	)
	text = Str.from_utf8_lossy(bytes)
	text.contains("layer-font-family") and text.contains("Cascadia Mono")
}
