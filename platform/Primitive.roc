import engine.EngineHost
import Engine exposing [Attr, Elem, Handler, HandlerOf, Signal]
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

	## CSS Grid column track specification (`layout-grid-columns`).
	GridColumns : [NoGrid, FixedColumns(U32), AutoFill(F32)]

	## Layout properties shared by all `prim-*` elements.
	Layout := {
		dir : Direction ?? Column,
		gap : F32 ?? 0.0,
		pad : Edges ?? Edges.{ top: 0.0, right: 0.0, bottom: 0.0, left: 0.0 },
		layout_margin : Edges ?? Edges.{ top: 0.0, right: 0.0, bottom: 0.0, left: 0.0 },
		align : Align ?? Stretch,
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
		grid_columns : GridColumns ?? NoGrid,
		row_gap : F32 ?? 0.0,
		col_gap : F32 ?? 0.0,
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
	}.{
		is_eq : _
	}

	## One colour stop of a [Gradient]; `offset` runs from `0` to `1`.
	GradientStop : { color : Rgba, offset : F32 }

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

	## Text rendering properties for `prim-text`.
	TextPaint := {
		font_family : Str ?? "Segoe UI Variable Text",
		font_size : F32 ?? 14.0,
		font_weight : U16 ?? 400,
		color : Rgba ?? SystemFacts.rgb(0x1A, 0x1A, 0x1A),
		align : TextAlign ?? Start,
		wrap : TextWrap ?? Wrap,
		line_height : F32 ?? 0.0,
		italic : Bool ?? Bool.False,
		tabular : Bool ?? Bool.False,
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
		Row,
		Cell,
		ColumnHeader,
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
	]

	## Live-region announcement politeness (`a11y-live`).
	Live : [Off, Polite, Assertive]

	## Tri-state checked value (`a11y-checked`).
	CheckedState : [Unchecked, Checked, Mixed]

	## Supported UIA/a11y actions (`a11y-actions`).
	A11yActionKind : [Click, Focus, SetValue, Increment, Decrement]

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
	}.{
		is_eq : _
	}

	## Pointer capture policy (`capture-pointer`).
	CapturePointer : [NoCapture, CaptureOnPress]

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
	}

	## Decoded `key-down` payload (`<key>|<mods>`).
	KeyEvent := {
		key : Str,
		mods : KeyMods,
	}.{
		is_eq : _
	}

	## Decoded `a11y-action` payload (`click` | `increment` | `decrement` |
	## `expand` | `collapse` | `set-value:<f64>`, or on a canvas
	## `mark:<layer>:<mark_id>:click` | `mark:<layer>:<mark_id>:focus`).
	A11yActionEvent : [
		Click,
		Increment,
		Decrement,
		SetValue(F64),
		Expand,
		Collapse,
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

	## Input attributes and event listeners shared by interactive primitives.
	Input(ctx) := {
		focusable : Signal(ctx, Bool) ?? Engine.const(Bool.False),
		capture_pointer : CapturePointer ?? NoCapture,

		## `Auto` hits painted geometry for shape paths and the layout box otherwise.
		pick : [Auto, Pick(PickMode)] ?? Auto,
		on_click : [NoHandler, OnClick(HandlerOf(ctx, Engine.Click)), OnClickRaw(Handler(ctx))] ?? NoHandler,
		on_pointer_down : [NoHandler, Handle(HandlerOf(ctx, Try(PointerEvent, PointerDecodeError)))] ?? NoHandler,
		on_pointer_move : [NoHandler, Handle(HandlerOf(ctx, Try(PointerEvent, PointerDecodeError)))] ?? NoHandler,
		on_pointer_up : [NoHandler, Handle(HandlerOf(ctx, Try(PointerEvent, PointerDecodeError)))] ?? NoHandler,
		on_hover_change : [NoHandler, Handle(HandlerOf(ctx, Bool))] ?? NoHandler,
		on_focus_change : [NoHandler, Handle(HandlerOf(ctx, Bool))] ?? NoHandler,
		on_key_down : [NoHandler, Handle(HandlerOf(ctx, Try(KeyEvent, KeyDecodeError)))] ?? NoHandler,
		on_key_up : [NoHandler, Handle(HandlerOf(ctx, Try(KeyEvent, KeyDecodeError)))] ?? NoHandler,
		on_a11y_action : [NoHandler, Handle(HandlerOf(ctx, Try(A11yActionEvent, A11yActionDecodeError)))] ?? NoHandler,
	}

	## Helper for uniform four-edge padding/border values.
	edges_all : F32 -> Edges
	edges_all = |v| Edges.{ top: v, right: v, bottom: v, left: v }

	## Helper for symmetric horizontal/vertical padding/border values.
	edges_xy : F32, F32 -> Edges
	edges_xy = |x, y| Edges.{ top: y, right: x, bottom: y, left: x }

	## Props for `Primitive.box` (`prim-box`).
	BoxProps(ctx) := {
		layout : Signal(ctx, Layout) ?? Engine.const({}),
		paint : Signal(ctx, Paint) ?? Engine.const({}),
		a11y : Signal(ctx, A11y) ?? Engine.const({}),
		input : Input(ctx) ?? {},
		reference : Str ?? "",
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Emit a `prim-box` layout/paint container element.
	box : BoxProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	box = |props, children| {
		ref_attr = if (props.reference.is_empty()) [] else [Engine.ref(props.reference)]
		attrs =
			ref_attr
				.concat(layout_attrs(props.layout))
				.concat(paint_attrs(props.paint))
				.concat(a11y_attrs(props.a11y))
				.concat(input_attrs(props.input))
				.concat(props.extra_attrs)
		Engine.element("prim-box", attrs, children)
	}

	## Props for `Primitive.text` (`prim-text`).
	TextProps(ctx) := {
		layout : Signal(ctx, Layout) ?? Engine.const({}),
		style : Signal(ctx, TextPaint) ?? Engine.const({}),
		a11y : Signal(ctx, A11y) ?? Engine.const({}),
	}

	## Emit a `prim-text` text rendering element.
	text : Signal(ctx, Str), TextProps(ctx) -> Elem(ctx)
	text = |content, props| {
		attrs =
			layout_attrs(props.layout)
				.concat(text_paint_attrs(props.style))
				.concat(a11y_attrs(props.a11y))
		Engine.element("prim-text", attrs, [Engine.text_s(content)])
	}

	## Props for `Primitive.shape` (`prim-shape`).
	ShapeProps(ctx) := {
		layout : Signal(ctx, Layout) ?? Engine.const({}),
		shape : Signal(ctx, ShapePaint),
		a11y : Signal(ctx, A11y) ?? Engine.const({}),
		input : Input(ctx) ?? {},
	}

	## Emit a `prim-shape` vector geometry element (`path`, `bars`, or `circle`).
	shape : ShapeProps(ctx) -> Elem(ctx)
	shape = |props| {
		attrs =
			layout_attrs(props.layout)
				.concat(shape_paint_attrs(props.shape))
				.concat(a11y_attrs(props.a11y))
				.concat(input_attrs(props.input))
		Engine.element("prim-shape", attrs, [])
	}

	## Props for `Primitive.scroll` (`prim-scroll`).
	ScrollProps(ctx) := {
		axis : ScrollAxis ?? Y,
		layout : Signal(ctx, Layout) ?? Engine.const({}),
		paint : Signal(ctx, Paint) ?? Engine.const({}),
		a11y : Signal(ctx, A11y) ?? Engine.const({}),
		on_scroll : [NoHandler, Handle(HandlerOf(ctx, Try(ScrollEvent, ScrollDecodeError)))] ?? NoHandler,
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Emit a `prim-scroll` scrollable viewport element.
	scroll : ScrollProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	scroll = |props, children| {
		scroll_listener = match props.on_scroll {
			NoHandler => []
			Handle(handler) => [Engine.on("scroll", handler.from_payload_by(Engine.const({}), |_, payload| decode_scroll(payload)))]
		}
		attrs =
			[Engine.attr("scroll-axis", encode_scroll_axis(props.axis))]
				.concat(layout_attrs(props.layout))
				.concat(paint_attrs(props.paint))
				.concat(a11y_attrs(props.a11y))
				.concat(scroll_listener)
				.concat(props.extra_attrs)
		Engine.element("prim-scroll", attrs, children)
	}

	## Visual styling for `prim-text-edit`.
	TextEditStyle := {
		font_family : Str ?? "Segoe UI Variable Text",
		font_size : F32 ?? 14.0,
		color : Rgba ?? SystemFacts.rgb(0x1A, 0x1A, 0x1A),
		placeholder_color : Rgba ?? SystemFacts.rgb(0x66, 0x66, 0x66),
		selection_color : Rgba ?? SystemFacts.rgba(0x00, 0x67, 0xC0, 96),
		caret_color : Rgba ?? SystemFacts.rgb(0x1A, 0x1A, 0x1A),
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
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		layout : Signal(ctx, Layout) ?? Engine.const({}),
		style : Signal(ctx, TextEditStyle) ?? Engine.const({}),
		a11y : Signal(ctx, A11y) ?? Engine.const({}),
		on_input : Handler(ctx),
		on_focus_change : [NoHandler, Handle(HandlerOf(ctx, Bool))] ?? NoHandler,
		on_key_down : [NoHandler, Handle(HandlerOf(ctx, Try(KeyEvent, KeyDecodeError)))] ?? NoHandler,
		reference : Str ?? "",
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Emit a `prim-text-edit` native text-editing surface.
	text_edit : TextEditProps(ctx) -> Elem(ctx)
	text_edit = |props| {
		ref_attr = if (props.reference.is_empty()) [] else [Engine.ref(props.reference)]
		read_only_attr = if (props.read_only) [Engine.attr("edit-read-only", "true")] else []
		effective_a11y = if props.read_only {
			props.a11y.map(|a| { ..a, read_only: Bool.True })
		} else {
			props.a11y
		}
		focus_listener = match props.on_focus_change {
			NoHandler => []
			Handle(handler) => [Engine.on("focus-change", handler.from_payload_by(Engine.const({}), |_, payload| payload == "true"))]
		}
		key_listener = match props.on_key_down {
			NoHandler => []
			Handle(handler) => [Engine.on("key-down", handler.from_payload_by(Engine.const({}), |_, payload| Primitive.decode_key(payload)))]
		}
		attrs =
			ref_attr
				.concat(read_only_attr)
				.concat([
					Engine.attr_s("value", props.value),
					Engine.attr("placeholder", props.placeholder),
					Engine.attr("input-mode", encode_text_edit_mode(props.input_mode)),
					Engine.attr("multiline", bool_word(props.multiline)),
					Engine.attr_s("enabled", props.enabled.map(bool_word)),
					Engine.attr_s("font-family", props.style.map(|s| s.font_family)),
					Engine.attr_s("font-size", props.style.map(|s| s.font_size.to_str())),
					Engine.attr_s("color", props.style.map(|s| SystemFacts.format_rgba(s.color))),
					Engine.attr_s("placeholder-color", props.style.map(|s| SystemFacts.format_rgba(s.placeholder_color))),
					Engine.attr_s("selection-color", props.style.map(|s| SystemFacts.format_rgba(s.selection_color))),
					Engine.attr_s("caret-color", props.style.map(|s| SystemFacts.format_rgba(s.caret_color))),
					Engine.on("input", props.on_input),
				])
				.concat(focus_listener)
				.concat(key_listener)
				.concat(layout_attrs(props.layout))
				.concat(a11y_attrs(effective_a11y))
				.concat(props.extra_attrs)
		Engine.element("prim-text-edit", attrs, [])
	}

	## Bitmap scaling mode for `prim-image` (`image-fit`).
	ImageFit : [Contain, Cover, Fill]

	## Props for `Primitive.image` (`prim-image`).
	ImageProps(ctx) := {
		fit : ImageFit ?? Contain,
		layout : Signal(ctx, Layout) ?? Engine.const({}),
		paint : Signal(ctx, Paint) ?? Engine.const({}),
		a11y : Signal(ctx, A11y) ?? Engine.const({}),
		input : Input(ctx) ?? {},
		reference : Str ?? "",
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Emit a `prim-image` retained bitmap element.
	image : ImageProps(ctx) -> Elem(ctx)
	image = |props| {
		ref_attr = if (props.reference.is_empty()) [] else [Engine.ref(props.reference)]
		attrs =
			ref_attr
				.concat([Engine.attr("image-fit", encode_image_fit(props.fit))])
				.concat(layout_attrs(props.layout))
				.concat(paint_attrs(props.paint))
				.concat(a11y_attrs(props.a11y))
				.concat(input_attrs(props.input))
				.concat(props.extra_attrs)
		Engine.element("prim-image", attrs, [])
	}

	# --- Vector canvas (`prim-canvas`, `prim-layer`) ---

	## How `canvas-world` maps into the content box (`canvas-fit`).
	CanvasFit : [Contain, Cover, Fill, NoFit]

	## Direction of world +Y (`canvas-y`); `YUp` suits charts and maps.
	CanvasYAxis : [YDown, YUp]

	## Committed viewport relative to the fitted rest view (`canvas-viewport`).
	Viewport := { tx : F32 ?? 0.0, ty : F32 ?? 0.0, scale : F32 ?? 1.0 }.{
		is_eq : _

		## The fitted rest view (`0,0,1`).
		rest : Viewport
		rest = Viewport.{ tx: 0.0, ty: 0.0, scale: 1.0 }
	}

	## Where pointer-drag pan may take the view (`bounds:*`).
	PanBounds : [Unbounded, ClampToWorld]

	## What the mouse wheel does over a canvas (`wheel:*`).
	WheelMode : [WheelScrollsPage, WheelZooms, CtrlWheelZooms]

	## Gestures that move the live viewport (`canvas-interaction`). With
	## neither `pan` nor `zoom` the canvas ignores gestures. `zoom` bounds
	## `scale` (`0 < min <= max`); `inertia` lets pans coast after release.
	Interaction := {
		pan : [NoPan, Pan(PanBounds)] ?? NoPan,
		zoom : [NoZoom, Zoom({ min : F32, max : F32 })] ?? NoZoom,
		wheel : WheelMode ?? CtrlWheelZooms,
		inertia : Bool ?? Bool.False,
	}.{
		is_eq : _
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
	## (`phase,tx,ty,scale,source,momentum`): the host's live preview. The
	## app commits it by setting `canvas-viewport`.
	ViewportChange := {
		phase : ViewportPhase,
		viewport : Viewport,
		source : ViewportSource,
		momentum : Bool,
	}.{
		is_eq : _
	}

	## Decoding error for `viewport-change` payloads.
	ViewportDecodeError : [
		WrongFieldCount(U64),
		InvalidPhase(Str),
		InvalidNumber(FloatError),
		InvalidSource(Str),
		InvalidMomentum(Str),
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

	## Colour of one mark; `NoColor` paints nothing (`#00000000`).
	MarkColor : [NoColor, Color(Rgba)]

	## A layer column that is constant across marks or given per mark.
	##
	## A per-mark column travels as a string attribute while it has at most
	## 256 entries and encodes to at most 16 KiB, and otherwise as a binary
	## buffer slot. A one-entry float or colour list always uses its slot,
	## because the host reads a lone value without a separator as a constant.
	Channel(ctx, a) : [Same(Signal(ctx, a)), PerMark(Signal(ctx, List(a)))]

	## Geometry for a `Shapes` layer or the symbol of a `Symbols` layer,
	## always sent through buffer slot 0. `AssetGeometry` names a packaged
	## file; `FileGeometry` reads RGEO v1 bytes from a file the user gave.
	GeometrySource : [NoGeometry, InlineGeometry(Geometry), AssetGeometry(Str), FileGeometry(Engine.File)]

	## Contents of one `prim-layer` buffer slot (service kind `121`).
	## `PackagedAsset` names a file under `<exe_dir>/assets/`; `FileBytes`
	## reads a file (or slice) the user gave.
	BufferData : [ClearSlot, InlineBytes(List(U8)), PackagedAsset(Str), FileBytes(Engine.File)]

	## Which side of the wire carries a per-mark column.
	Transport : [ViaAttr, ViaSlot]

	## A column's attribute value and slot contents; exactly one side is used
	## and the other is cleared so stale data never wins.
	ColumnPlan : { attr : [Absent, Present(Str)], slot : BufferData }

	## The marks a layer draws and their geometric columns. `Rects` draws one
	## rectangle per `x` entry; `Lines` draws one polyline per `runs` entry
	## (cumulative end vertex offsets into `x` and `y`); `Symbols` stamps one
	## symbol per `x` entry; `Labels` places one text per `x` entry.
	LayerKind(ctx) : [
		Shapes(Signal(ctx, GeometrySource)),
		Rects({ x : Signal(ctx, List(F32)), y : Channel(ctx, F32), w : Channel(ctx, F32), h : Channel(ctx, F32) }),
		Lines({ x : Signal(ctx, List(F32)), y : Signal(ctx, List(F32)), runs : Signal(ctx, List(U32)) }),
		Symbols(SymbolMarks(ctx)),
		Labels(LabelMarks(ctx)),
	]

	## Units of a symbol's `size` (`layer-size-space`): DIPs on screen, or
	## world units that grow with zoom.
	SizeSpace : [Screen, World]

	## A `Symbols` layer: the single-feature `symbol` geometry, centred on
	## each (`x`, `y`), scaled so its unit box spans `size` and rotated by
	## `rotation` radians.
	SymbolMarks(ctx) := {
		symbol : Signal(ctx, GeometrySource),
		x : Signal(ctx, List(F32)),
		y : Signal(ctx, List(F32)),
		size : Channel(ctx, F32),
		rotation : Channel(ctx, F32) ?? Same(Engine.const(0.0)),
		size_space : SizeSpace ?? Screen,
	}

	## Which point of a label's box sits on its anchor point
	## (`layer-label-anchor`); `Bottom` puts the text above the point.
	LabelAnchor : [Center, Top, Bottom, Left, Right, TopLeft, TopRight, BottomLeft, BottomRight]

	## Collision priority of labels (`layer-priority`): where labels
	## overlap, the higher value is drawn and the others are hidden; equal
	## values keep the earlier mark.
	LabelPriority(ctx) : [NaturalPriority, Priority(Signal(ctx, List(F32)))]

	## A `Labels` layer: one `text` per (`x`, `y`) world point, laid out in
	## DIPs, moved by (`offset_x`, `offset_y`) DIPs and coloured by the
	## layer's `fill`. Its text doubles as the marks' accessible labels.
	LabelMarks(ctx) := {
		x : Signal(ctx, List(F32)),
		y : Signal(ctx, List(F32)),
		text : Signal(ctx, List(Str)),
		font_size : Channel(ctx, F32) ?? Same(Engine.const(12.0)),
		priority : LabelPriority(ctx) ?? NaturalPriority,
		anchor : LabelAnchor ?? Center,
		offset_x : F32 ?? 0.0,
		offset_y : F32 ?? 0.0,
	}

	## Host-side hover preview colours (`layer-hover-fill`, `layer-hover-stroke`).
	HoverStyle := {
		fill : [Keep, Color(Rgba)] ?? Keep,
		stroke : [Keep, Color(Rgba)] ?? Keep,
	}.{
		is_eq : _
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

	## Props for `Primitive.layer` (`prim-layer`).
	LayerProps(ctx) := {
		key : Str,
		kind : LayerKind(ctx),
		fill : Channel(ctx, MarkColor) ?? Same(Engine.const(NoColor)),

		## A gradient replaces `fill` for every mark while it is set.
		fill_gradient : Signal(ctx, [NoGradient, Gradient(Gradient)]) ?? Engine.const(NoGradient),
		stroke : Channel(ctx, MarkColor) ?? Same(Engine.const(NoColor)),
		opacity : Channel(ctx, F32) ?? Same(Engine.const(1.0)),
		stroke_width : F32 ?? 1.0,
		stroke_scaling : StrokeScaling ?? Screen,
		join : StrokeJoin ?? Miter,
		cap : StrokeCap ?? Butt,
		dash : List(F32) ?? [],
		dash_offset : F32 ?? 0.0,
		fill_rule : FillRule ?? NonZero,

		## Corner radius of `Rects` marks, in DIPs.
		rect_radius : F32 ?? 0.0,
		hover : Signal(ctx, HoverStyle) ?? Engine.const(HoverStyle.{}),
		pick : PickMode ?? NotPickable,
		visible : Signal(ctx, Visibility) ?? Engine.const(AllVisible),
		order : Signal(ctx, MarkOrder) ?? Engine.const(NaturalOrder),
		ids : MarkIds(ctx) ?? DefaultIds,
		a11y : LayerA11y(ctx) ?? Unlabelled,
		space : LayerSpace ?? WorldSpace,

		## Keep the layer's colours under High Contrast, where colour
		## encodes data (`layer-hc-preserve-color`).
		preserve_color_in_high_contrast : Bool ?? Bool.False,
		on_buffer_error : [NoHandler, Handle(HandlerOf(ctx, Try(BufferErrorEvent, BufferErrorDecodeError)))] ?? NoHandler,
	}

	## Props for `Primitive.canvas` (`prim-canvas`).
	CanvasProps(ctx) := {
		world : Signal(ctx, Geometry.WorldRect),
		fit : CanvasFit ?? Contain,
		y_axis : CanvasYAxis ?? YDown,

		## The committed viewport. Gestures preview a viewport on the host and
		## report it through `on_viewport`; the app commits by setting this.
		viewport : Signal(ctx, Viewport) ?? Engine.const(Viewport.rest),
		viewport_motion : ViewportMotion ?? Instant,
		interaction : Interaction ?? Interaction.{},
		cache : CanvasCache ?? AutoCache,

		## Most marks of a labelled layer exposed to assistive technology at
		## once (`canvas-a11y-threshold`, at most 2000).
		a11y_threshold : U32 ?? 500,
		focus_ring : Signal(ctx, FocusRingColors) ?? Engine.const(HostFocusRing),
		layout : Signal(ctx, Layout) ?? Engine.const({}),
		paint : Signal(ctx, Paint) ?? Engine.const({}),
		a11y : Signal(ctx, A11y) ?? Engine.const({}),
		input : Input(ctx) ?? {},

		## Receives `mark-enter`, `mark-leave`, `mark-press`, `mark-click`,
		## `mark-context` and `mark-focus`.
		on_mark : [NoHandler, Handle(HandlerOf(ctx, Try(MarkEvent, MarkDecodeError)))] ?? NoHandler,

		## Receives `viewport-change`.
		on_viewport : [NoHandler, Handle(HandlerOf(ctx, Try(ViewportChange, ViewportDecodeError)))] ?? NoHandler,
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Emit a `prim-canvas` world-space drawing surface whose children are
	## `Primitive.layer` elements.
	canvas : CanvasProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	canvas = |props, layers| {
		fit_attr = if (props.fit == Contain) [] else [Engine.attr("canvas-fit", Primitive.encode_canvas_fit(props.fit))]
		y_attr = if (props.y_axis == YUp) [Engine.attr("canvas-y", "up")] else []
		interaction_word = Primitive.encode_interaction(props.interaction)
		policy_attrs =
			attr_when(interaction_word != "none", "canvas-interaction", interaction_word)
				.concat(attr_when(props.cache == NoCache, "canvas-cache", "off"))
				.concat(attr_when(props.a11y_threshold != 500, "canvas-a11y-threshold", props.a11y_threshold.min(2000).to_str()))
		mark_listeners = match props.on_mark {
			NoHandler => []
			Handle(handler) => [
				Engine.on("mark-enter", handler.from_payload_by(Engine.const({}), |_, p| Primitive.decode_mark(Enter, p))),
				Engine.on("mark-leave", handler.from_payload_by(Engine.const({}), |_, p| Primitive.decode_mark(Leave, p))),
				Engine.on("mark-press", handler.from_payload_by(Engine.const({}), |_, p| Primitive.decode_mark(Press, p))),
				Engine.on("mark-click", handler.from_payload_by(Engine.const({}), |_, p| Primitive.decode_mark(Click, p))),
				Engine.on("mark-context", handler.from_payload_by(Engine.const({}), |_, p| Primitive.decode_mark(Context, p))),
				Engine.on("mark-focus", handler.from_payload_by(Engine.const({}), |_, p| Primitive.decode_mark(Focus, p))),
			]
		}
		viewport_listener = match props.on_viewport {
			NoHandler => []
			Handle(handler) => [Engine.on("viewport-change", handler.from_payload_by(Engine.const({}), |_, p| Primitive.decode_viewport_change(p)))]
		}
		paint = match props.viewport_motion {
			Instant => props.paint
			Animate({ duration_ms, ease }) => props.paint.map(|p| { ..p, transitions: p.transitions.append(Transition.{ prop: "viewport", duration_ms, ease }) })
		}
		attrs =
			[
				Engine.attr_presence("canvas-world", props.world.map(|w| if (w == default_world) Absent else Present(Primitive.encode_world_rect(w)))),
				Engine.attr_presence("canvas-viewport", props.viewport.map(|v| if (v == Viewport.rest) Absent else Present(Primitive.encode_viewport(v)))),
				Engine.attr_presence("canvas-focus-ring", props.focus_ring.map(Primitive.encode_focus_ring)),
			]
				.concat(fit_attr)
				.concat(y_attr)
				.concat(policy_attrs)
				.concat(layout_attrs(props.layout))
				.concat(paint_attrs(paint))
				.concat(a11y_attrs(props.a11y))
				.concat(input_attrs(props.input))
				.concat(mark_listeners)
				.concat(viewport_listener)
				.concat(props.extra_attrs)
		Engine.element("prim-canvas", attrs, layers)
	}

	## A `prim-layer` described in one context and mountable in a nested
	## one: lift it with `lift_layer` and mount it with `mount_layer`.
	LayerSpec(ctx) := {
		wires : List(ColumnWire(ctx)),
		statics : List((Engine.AttrName, Str)),
		hover : Signal(ctx, HoverStyle),
		a11y : A11y,
		on_buffer_error : [NoHandler, Handle(HandlerOf(ctx, Try(BufferErrorEvent, BufferErrorDecodeError)))],
	}

	## How one layer column reaches the host: a constant attribute, a
	## per-mark column on either side, or a slot-only resource.
	ColumnWire(ctx) : [
		AttrOnly(Engine.AttrName, Signal(ctx, [Absent, Present(Str)])),
		AttrOrSlot(Engine.AttrName, U16, Signal(ctx, ColumnPlan)),
		SlotOnly(U16, Signal(ctx, BufferData)),
	]

	## Describe a layer's attributes, columns and listener.
	layer_spec : LayerProps(ctx) -> LayerSpec(ctx)
	layer_spec = |props| {
		a11y = match props.a11y {
			Unlabelled => A11y.{}
			Labelled({ name, role_description, .. }) => A11y.{ role: Role(GraphicsObject), name, role_description }
		}
		{
			wires: layer_columns(props),
			statics: layer_static_pairs(props),
			hover: props.hover,
			a11y,
			on_buffer_error: props.on_buffer_error,
		}
	}

	## Use a layer described in the enclosing context inside a `state` or
	## `derive` body nested in it.
	lift_layer : LayerSpec(ctx) -> LayerSpec(Engine.In(ctx, s))
	lift_layer = |spec| {
		wires: spec.wires.map(lift_wire),
		statics: spec.statics,
		hover: spec.hover.lift(),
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
		on_buffer_error = spec.on_buffer_error
		Primitive.with_buffer_binding(
			|bind, binding| {
				parts = wires.map(|wire| column_parts(binding, lift_wire(wire)))
				hover_l = hover.lift()
				error_listener = match on_buffer_error {
					NoHandler => []
					Handle(handler) => [Engine.on("buffer-error", handler.lift().from_payload_by(Engine.const({}), |_, p| Primitive.decode_buffer_error(p)))]
				}
				attrs =
					[
						bind,
						Engine.attr_presence("layer-hover-fill", hover_l.map(|h| optional_color(h.fill))),
						Engine.attr_presence("layer-hover-stroke", hover_l.map(|h| optional_color(h.stroke))),
					]
						.concat(statics.map(|(name, value)| Engine.attr(name, value)))
						.concat(a11y_attrs(Engine.const(a11y)))
						.concat(parts.fold([], |acc, part| acc.concat(part.attrs)))
						.concat(error_listener)
				Engine.element("prim-layer", attrs, parts.fold([], |acc, part| acc.concat(part.slots)))
			},
		)
	}

	## Emit a `prim-layer` drawing N marks of one kind from columnar data.
	layer : LayerProps(ctx) -> Elem(ctx)
	layer = |props| Primitive.mount_layer(Primitive.layer_spec(props))

	## Bind an element to buffer slots (service kind `121`). `build` receives
	## the `roc-buffer-bind` listener to put on the element and the element's
	## binding (`0` until the host delivers its key); pass the binding to
	## `buffer_slot` once per slot the element drives.
	with_buffer_binding : (Attr(Engine.In(ctx, U64)), Signal(Engine.In(ctx, U64), U64) -> Elem(Engine.In(ctx, U64))) -> Elem(ctx)
	with_buffer_binding = |build| Engine.state(
		0.U64,
		|local| build(Engine.on("roc-buffer-bind", local.set_value(|_, token| U64.from_str(token) ?? 0)), local.signal()),
	)

	## Keep one buffer slot of a bound element in step with `data`: send it
	## when it holds bytes or an asset, and clear the slot when `data` becomes
	## `ClearSlot` after holding something. A slot that was never filled sends
	## nothing. Every update carries revision `0`; the host applies updates for
	## one slot in arrival order.
	buffer_slot : Signal(ctx, U64), U16, Signal(ctx, BufferData) -> List(Elem(ctx))
	buffer_slot = |binding, slot, data| [
		Engine.watch(
			{ binding, data }.Engine.Signal,
			|{ binding: key, data: current }| if (key == 0 or current == ClearSlot) [] else [Engine.command(Primitive.buffer_command(key, slot, current))],
			Engine.ignore({}),
		),
		Engine.when(
			data.map(|current| current != ClearSlot),
			|| Engine.on_cleanup("buffer-slot-clear", binding, |key| if (key == 0) [] else [Primitive.buffer_command(key, slot, ClearSlot)]),
			|| Engine.cleanup("buffer-slot-idle"),
		),
	]

	## Service kind `121` command updating one slot of a bound element.
	buffer_command : U64, U16, BufferData -> Engine.Command
	buffer_command = |binding, slot, data| EngineHost.service_command({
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

	## Attribute when a per-mark column has at most 256 entries and encodes to
	## at most 16 KiB, otherwise the binary slot.
	column_transport : U64, U64 -> Transport
	column_transport = |count, text_len| if (count <= 256 and text_len <= 16384) ViaAttr else ViaSlot

	## Plan a per-mark `f32` column (`a,b,c` or `[f32]` LE).
	f32_column_plan : List(F32) -> ColumnPlan
	f32_column_plan = |values| plan_column(values.len(), values.len() != 1, || Primitive.encode_f32_list(values), || Primitive.f32_bytes(values))

	## Plan a per-mark colour column (`#RRGGBBAA;...` or `[u32 0xRRGGBBAA]` LE).
	color_column_plan : List(MarkColor) -> ColumnPlan
	color_column_plan = |colors| plan_column(colors.len(), colors.len() != 1, || Primitive.encode_color_list(colors), || Primitive.color_bytes(colors))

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

	## `fixed:<N>` or `auto-fill:<min_w>`, or absent when not a grid.
	encode_grid_columns : GridColumns -> [Absent, Present(Str)]
	encode_grid_columns = |cols| match cols {
		NoGrid => Absent
		FixedColumns(count) => if (count > 0) Present("fixed:${count.to_str()}") else Absent
		AutoFill(min_w) => if (min_w > 0.0) Present("auto-fill:${min_w.to_str()}") else Absent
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
		Row => "row"
		Cell => "cell"
		ColumnHeader => "column-header"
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

	## `tx,ty,scale`.
	encode_viewport : Viewport -> Str
	encode_viewport = |v| "${v.tx.to_str()},${v.ty.to_str()},${v.scale.to_str()}"

	encode_layer_space : LayerSpace -> Str
	encode_layer_space = |space| match space {
		WorldSpace => "world"
		ScreenSpace => "screen"
	}

	## `none`, or `;`-separated `pan`, `bounds:clamp|unbounded`,
	## `zoom:<min>..<max>`, `wheel:scroll|zoom|ctrl-zoom` and `inertia`.
	encode_interaction : Interaction -> Str
	encode_interaction = |policy| {
		pan = match policy.pan {
			NoPan => []
			Pan(ClampToWorld) => ["pan", "bounds:clamp"]
			Pan(Unbounded) => ["pan", "bounds:unbounded"]
		}
		zoom = match policy.zoom {
			NoZoom => []
			Zoom({ min, max }) => ["zoom:${min.to_str()}..${max.to_str()}"]
		}
		if pan.is_empty() and zoom.is_empty() {
			return "none"
		}
		wheel = match policy.wheel {
			WheelScrollsPage => "wheel:scroll"
			WheelZooms => "wheel:zoom"
			CtrlWheelZooms => "wheel:ctrl-zoom"
		}
		inertia = if (policy.inertia) ["inertia"] else []
		Str.join_with(pan.concat(zoom).append(wheel).concat(inertia), ";")
	}

	## `#RRGGBBAA;#RRGGBBAA` (outer then inner), or absent for the host's.
	encode_focus_ring : FocusRingColors -> [Absent, Present(Str)]
	encode_focus_ring = |ring| match ring {
		HostFocusRing => Absent
		FocusRing({ outer, inner }) => Present("${SystemFacts.format_rgba(outer)};${SystemFacts.format_rgba(inner)}")
	}

	## `linear(<angle_deg>,<#RRGGBBAA>@<offset>,...)` or
	## `radial(<cx>,<cy>,<r>,<#RRGGBBAA>@<offset>,...)`, offsets clamped to
	## `0..1`.
	encode_gradient : Gradient -> Str
	encode_gradient = |gradient| {
		stops = |list| list.map(|stop| "${SystemFacts.format_rgba(stop.color)}@${clamp_unit(stop.offset).to_str()}")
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

	## `#RRGGBBAA`; `NoColor` is `#00000000`.
	encode_mark_color : MarkColor -> Str
	encode_mark_color = |color| match color {
		NoColor => "#00000000"
		Color(c) => SystemFacts.format_rgba(c)
	}

	## `;`-separated `#RRGGBBAA` per mark.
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
	## (`<phase>,<tx>,<ty>,<scale>,<source>,<momentum>`).
	decode_viewport_change : Str -> Try(ViewportChange, ViewportDecodeError)
	decode_viewport_change = |payload| {
		parts = payload.split_on(",")
		match parts {
			[phase_s, tx_s, ty_s, scale_s, source_s, momentum_s] => {
				phase = if phase_s == "begin" {
					Begin
				} else if phase_s == "update" {
					Update
				} else if phase_s == "end" {
					End
				} else if phase_s == "cancel" {
					Cancel
				} else {
					return Err(InvalidPhase(phase_s))
				}
				tx = parse_f32(tx_s) ? |err| InvalidNumber(err)
				ty = parse_f32(ty_s) ? |err| InvalidNumber(err)
				scale = parse_f32(scale_s) ? |err| InvalidNumber(err)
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
				Ok(ViewportChange.{ phase, viewport: Viewport.{ tx, ty, scale }, source, momentum })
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

layout_attrs : Signal(ctx, Primitive.Layout) -> List(Attr(ctx))
layout_attrs = |sig| [
	Engine.attr_s("layout-dir", sig.map(|l| Primitive.encode_dir(l.dir))),
	Engine.attr_presence("layout-gap", sig.map(|l| if (l.gap != 0.0) Present(l.gap.to_str()) else Absent)),
	Engine.attr_presence("layout-pad", sig.map(|l| if (has_non_zero_edges(l.pad)) Present(Primitive.encode_edges(l.pad)) else Absent)),
	Engine.attr_presence("layout-margin", sig.map(|l| if (has_non_zero_edges(l.layout_margin)) Present(Primitive.encode_edges(l.layout_margin)) else Absent)),
	Engine.attr_s("layout-align", sig.map(|l| Primitive.encode_align(l.align))),
	Engine.attr_s("layout-justify", sig.map(|l| Primitive.encode_justify(l.justify))),
	Engine.attr_presence("layout-grow", sig.map(|l| if (l.grow != 0.0) Present(l.grow.to_str()) else Absent)),
	Engine.attr_presence("layout-shrink", sig.map(|l| if (l.shrink != 1.0) Present(l.shrink.to_str()) else Absent)),
	Engine.attr_presence("layout-w", sig.map(|l| optional_dim(l.w))),
	Engine.attr_presence("layout-h", sig.map(|l| optional_dim(l.h))),
	Engine.attr_presence("layout-min-w", sig.map(|l| optional_dim(l.min_w))),
	Engine.attr_presence("layout-min-h", sig.map(|l| optional_dim(l.min_h))),
	Engine.attr_presence("layout-max-w", sig.map(|l| optional_dim(l.max_w))),
	Engine.attr_presence("layout-max-h", sig.map(|l| optional_dim(l.max_h))),
	Engine.attr_presence("layout-pos", sig.map(|l| if (l.pos == Absolute) Present("absolute") else Absent)),
	Engine.attr_presence("layout-inset", sig.map(|l| if (has_any_inset(l.inset)) Present(Primitive.encode_insets(l.inset)) else Absent)),
	Engine.attr_presence("layout-wrap", sig.map(|l| if (l.wrap) Present("wrap") else Absent)),
	Engine.attr_presence("layout-stack-below", sig.map(|l| if (l.stack_below > 0.0) Present(l.stack_below.to_str()) else Absent)),
	Engine.attr_presence("layout-grid-columns", sig.map(|l| Primitive.encode_grid_columns(l.grid_columns))),
	Engine.attr_presence("layout-row-gap", sig.map(|l| if (l.row_gap > 0.0) Present(l.row_gap.to_str()) else Absent)),
	Engine.attr_presence("layout-col-gap", sig.map(|l| if (l.col_gap > 0.0) Present(l.col_gap.to_str()) else Absent)),
]

paint_attrs : Signal(ctx, Primitive.Paint) -> List(Attr(ctx))
paint_attrs = |sig| [
	Engine.attr_presence(
		"fill",
		sig.map(
			|p| match (p.gradient, p.fill) {
				(Gradient(gradient), _) => Present(Primitive.encode_gradient(gradient))
				(NoGradient, NoFill) => Absent
				(NoGradient, Color(c)) => Present(SystemFacts.format_rgba(c))
			},
		),
	),
	Engine.attr_presence(
		"border-color",
		sig.map(
			|p| match p.border_color {
				NoBorder => Absent
				Color(c) => Present(SystemFacts.format_rgba(c))
			},
		),
	),
	Engine.attr_presence(
		"border-width",
		sig.map(|p| if (has_border_width(p.border_width)) Present(Primitive.encode_border_width(p.border_width)) else Absent),
	),
	Engine.attr_presence("radius", sig.map(|p| if (p.radius > 0.0) Present(p.radius.to_str()) else Absent)),
	Engine.attr_presence("opacity", sig.map(|p| if (p.opacity != 1.0) Present(p.opacity.to_str()) else Absent)),
	Engine.attr_presence("scale", sig.map(|p| if (p.scale != 1.0) Present(p.scale.to_str()) else Absent)),
	Engine.attr_presence("clip", sig.map(|p| if (p.clip) Present("true") else Absent)),
	Engine.attr_presence("cursor", sig.map(|p| if (p.cursor != Default) Present(Primitive.encode_cursor(p.cursor)) else Absent)),
	Engine.attr_presence("transition", sig.map(|p| if (p.transitions.is_empty()) Absent else Present(Primitive.encode_transitions(p.transitions)))),
	Engine.attr_presence("transform", sig.map(|p| optional_transform(p.transform))),
]

text_paint_attrs : Signal(ctx, Primitive.TextPaint) -> List(Attr(ctx))
text_paint_attrs = |sig| [
	Engine.attr_s("font-family", sig.map(|s| s.font_family)),
	Engine.attr_s("font-size", sig.map(|s| s.font_size.to_str())),
	Engine.attr_s("font-weight", sig.map(|s| s.font_weight.to_str())),
	Engine.attr_s("color", sig.map(|s| SystemFacts.format_rgba(s.color))),
	Engine.attr_s("text-align", sig.map(|s| Primitive.encode_text_align(s.align))),
	Engine.attr_s("text-wrap", sig.map(|s| Primitive.encode_text_wrap(s.wrap))),
	Engine.attr_presence("text-line-height", sig.map(|s| if (s.line_height > 0.0) Present(s.line_height.to_str()) else Absent)),
	Engine.attr_presence("text-italic", sig.map(|s| if (s.italic) Present("true") else Absent)),
	Engine.attr_presence("text-tabular", sig.map(|s| if (s.tabular) Present("true") else Absent)),
]

shape_paint_attrs : Signal(ctx, Primitive.ShapePaint) -> List(Attr(ctx))
shape_paint_attrs = |sig| [
	Engine.attr_s(
		"shape-kind",
		sig.map(
			|s| match s.kind {
				Path(_) => "path"
				Bars(_) => "bars"
				Circle => "circle"
			},
		),
	),
	Engine.attr_presence(
		"shape-path",
		sig.map(
			|s| match s.kind {
				Path(path) => Present(path)
				_ => Absent
			},
		),
	),
	Engine.attr_presence(
		"shape-bars",
		sig.map(
			|s| match s.kind {
				Bars(bars) => Present(Primitive.encode_shape_bars(bars))
				_ => Absent
			},
		),
	),
	Engine.attr_presence(
		"fill",
		sig.map(
			|s| match s.fill {
				NoFill => Absent
				Color(c) => Present(SystemFacts.format_rgba(c))
			},
		),
	),
	Engine.attr_presence(
		"stroke-color",
		sig.map(
			|s| match s.stroke_color {
				NoStroke => Absent
				Color(c) => Present(SystemFacts.format_rgba(c))
			},
		),
	),
	Engine.attr_presence("stroke-width", sig.map(|s| if (s.stroke_width > 0.0) Present(s.stroke_width.to_str()) else Absent)),
	Engine.attr_presence("stroke-join", sig.map(|s| if (s.stroke_join == Round) Absent else Present(Primitive.encode_stroke_join(s.stroke_join)))),
	Engine.attr_presence("stroke-cap", sig.map(|s| if (s.stroke_cap == Round) Absent else Present(Primitive.encode_stroke_cap(s.stroke_cap)))),
	Engine.attr_presence("stroke-dash", sig.map(|s| if (s.dash.is_empty()) Absent else Present(Primitive.encode_dash(s.dash, s.dash_offset)))),
	Engine.attr_presence("fill-rule", sig.map(|s| if (s.fill_rule == NonZero) Absent else Present(Primitive.encode_fill_rule(s.fill_rule)))),
	Engine.attr_presence("stroke-scaling", sig.map(|s| if (s.stroke_scaling == World) Absent else Present(Primitive.encode_stroke_scaling(s.stroke_scaling)))),
	Engine.attr_presence("opacity", sig.map(|s| if (s.opacity != 1.0) Present(s.opacity.to_str()) else Absent)),
	Engine.attr_presence("scale", sig.map(|s| if (s.scale != 1.0) Present(s.scale.to_str()) else Absent)),
	Engine.attr_presence("cursor", sig.map(|s| if (s.cursor != Default) Present(Primitive.encode_cursor(s.cursor)) else Absent)),
	Engine.attr_presence("transition", sig.map(|s| if (s.transitions.is_empty()) Absent else Present(Primitive.encode_transitions(s.transitions)))),
	Engine.attr_presence("transform", sig.map(|s| optional_transform(s.transform))),
]

a11y_attrs : Signal(ctx, Primitive.A11y) -> List(Attr(ctx))
a11y_attrs = |sig| [
	Engine.attr_presence("a11y-id", sig.map(|a| optional_str(a.id))),
	Engine.attr_presence(
		"a11y-role",
		sig.map(
			|a| match a.role {
				NoRole => Absent
				Role(role) => Present(Primitive.encode_role(role))
			},
		),
	),
	Engine.attr_presence("a11y-name", sig.map(|a| optional_str(a.name))),
	Engine.attr_presence("a11y-description", sig.map(|a| optional_str(a.description))),
	Engine.attr_presence("a11y-live", sig.map(|a| if (a.live == Off) Absent else Present(Primitive.encode_live(a.live)))),
	Engine.attr_presence("a11y-disabled", sig.map(|a| if (a.disabled) Present("true") else Absent)),
	Engine.attr_presence(
		"a11y-expanded",
		sig.map(
			|a| match a.expanded {
				Unset => Absent
				Expanded(open) => Present(bool_word(open))
			},
		),
	),
	Engine.attr_presence(
		"a11y-checked",
		sig.map(
			|a| match a.checked {
				Unset => Absent
				Checked(state) => Present(Primitive.encode_checked(state))
			},
		),
	),
	Engine.attr_presence(
		"a11y-selected",
		sig.map(
			|a| match a.selected {
				NotSelectable => Absent
				Selected(sel) => Present(bool_word(sel))
			},
		),
	),
	Engine.attr_presence("a11y-invalid", sig.map(|a| if (a.invalid) Present("true") else Absent)),
	Engine.attr_presence("a11y-read-only", sig.map(|a| if (a.read_only) Present("true") else Absent)),
	Engine.attr_presence(
		"a11y-value-now",
		sig.map(
			|a| match a.value_now {
				Unset => Absent
				Val(v) => Present(v.to_str())
			},
		),
	),
	Engine.attr_presence(
		"a11y-value-min",
		sig.map(
			|a| match a.value_min {
				Unset => Absent
				Val(v) => Present(v.to_str())
			},
		),
	),
	Engine.attr_presence(
		"a11y-value-max",
		sig.map(
			|a| match a.value_max {
				Unset => Absent
				Val(v) => Present(v.to_str())
			},
		),
	),
	Engine.attr_presence(
		"a11y-value-step",
		sig.map(
			|a| match a.value_step {
				Unset => Absent
				Val(v) => Present(v.to_str())
			},
		),
	),
	Engine.attr_presence("a11y-value-text", sig.map(|a| optional_str(a.value_text))),
	Engine.attr_presence("a11y-labelled-by", sig.map(|a| optional_str(a.labelled_by))),
	Engine.attr_presence("a11y-described-by", sig.map(|a| optional_str(a.described_by))),
	Engine.attr_presence(
		"a11y-actions",
		sig.map(|a| if (a.actions.is_empty()) Absent else Present(Primitive.encode_a11y_actions(a.actions))),
	),
	Engine.attr_presence("a11y-hidden", sig.map(|a| if (a.hidden) Present("true") else Absent)),
	Engine.attr_presence("a11y-role-description", sig.map(|a| optional_str(a.role_description))),
]

input_attrs : Primitive.Input(ctx) -> List(Attr(ctx))
input_attrs = |input| {
	capture_attr = match input.capture_pointer {
		NoCapture => []
		CaptureOnPress => [Engine.attr("capture-pointer", "on-press")]
	}
	pick_attr = match input.pick {
		Auto => []
		Pick(mode) => [Engine.attr("pick", Primitive.encode_pick(mode))]
	}
	base = [
		Engine.attr_presence("focusable", input.focusable.map(|f| if (f) Present("true") else Absent)),
	]
		.concat(capture_attr)
		.concat(pick_attr)
	with_click = match input.on_click {
		NoHandler => base
		OnClick(handler) => base.append(Engine.on_click(handler))
		OnClickRaw(handler) => base.append(Engine.on("click", handler))
	}
	with_down = match input.on_pointer_down {
		NoHandler => with_click
		Handle(handler) => with_click.append(Engine.on("pointer-down", handler.from_payload_by(Engine.const({}), |_, p| Primitive.decode_pointer(p))))
	}
	with_move = match input.on_pointer_move {
		NoHandler => with_down
		Handle(handler) => with_down.append(Engine.on("pointer-move", handler.from_payload_by(Engine.const({}), |_, p| Primitive.decode_pointer(p))))
	}
	with_up = match input.on_pointer_up {
		NoHandler => with_move
		Handle(handler) => with_move.append(Engine.on("pointer-up", handler.from_payload_by(Engine.const({}), |_, p| Primitive.decode_pointer(p))))
	}
	with_hover = match input.on_hover_change {
		NoHandler => with_up
		Handle(handler) => with_up.append(Engine.on("hover-change", handler.from_payload_by(Engine.const({}), |_, p| p == "true")))
	}
	with_focus = match input.on_focus_change {
		NoHandler => with_hover
		Handle(handler) => with_hover.append(Engine.on("focus-change", handler.from_payload_by(Engine.const({}), |_, p| p == "true")))
	}
	with_key = match input.on_key_down {
		NoHandler => with_focus
		Handle(handler) => with_focus.append(Engine.on("key-down", handler.from_payload_by(Engine.const({}), |_, p| Primitive.decode_key(p))))
	}
	with_key_up = match input.on_key_up {
		NoHandler => with_key
		Handle(handler) => with_key.append(Engine.on("key-up", handler.from_payload_by(Engine.const({}), |_, p| Primitive.decode_key(p))))
	}
	match input.on_a11y_action {
		NoHandler => with_key_up
		Handle(handler) => with_key_up.append(Engine.on("a11y-action", handler.from_payload_by(Engine.const({}), |_, p| Primitive.decode_a11y_action(p))))
	}
}

## Service kind of `prim-layer` buffer slot updates.
bind_buffer_kind : U16
bind_buffer_kind = 121

## `canvas-world` when the attribute is absent.
default_world : Geometry.WorldRect
default_world = Geometry.WorldRect.{ x: 0.0, y: 0.0, w: 1.0, h: 1.0 }

put_u16 : List(U8), U16 -> List(U8)
put_u16 = |bytes, value| bytes.append(value.to_u8_wrap()).append(value.shr_zf_wrap(8).to_u8_wrap())

optional_color : [Keep, Color(Primitive.Rgba)] -> [Absent, Present(Str)]
optional_color = |color| match color {
	Keep => Absent
	Color(c) => Present(SystemFacts.format_rgba(c))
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

lift_wire : Primitive.ColumnWire(ctx) -> Primitive.ColumnWire(Engine.In(ctx, s))
lift_wire = |wire| match wire {
	AttrOnly(name, value) => AttrOnly(name, value.lift())
	AttrOrSlot(name, slot, plan) => AttrOrSlot(name, slot, plan.lift())
	SlotOnly(slot, data) => SlotOnly(slot, data.lift())
}

column_parts : Signal(ctx, U64), Primitive.ColumnWire(ctx) -> { attrs : List(Attr(ctx)), slots : List(Elem(ctx)) }
column_parts = |binding, wire| match wire {
	AttrOnly(name, value) => { attrs: [Engine.attr_presence(name, value)], slots: [] }
	AttrOrSlot(name, slot, plan) => { attrs: [Engine.attr_presence(name, plan.map(|p| p.attr))], slots: Primitive.buffer_slot(binding, slot, plan.map(|p| p.slot)) }
	SlotOnly(slot, data) => { attrs: [], slots: Primitive.buffer_slot(binding, slot, data) }
}

## A float channel; a constant equal to `omit` is left to the host default.
f32_channel : Engine.AttrName, U16, Primitive.Channel(ctx, F32), [Always, OmitAt(F32)] -> Primitive.ColumnWire(ctx)
f32_channel = |name, slot, channel, omit| match channel {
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

color_channel : Engine.AttrName, U16, Primitive.Channel(ctx, Primitive.MarkColor) -> Primitive.ColumnWire(ctx)
color_channel = |name, slot, channel| match channel {
	Same(value) => AttrOnly(name, value.map(color_attr))
	PerMark(values) => AttrOrSlot(name, slot, values.map(Primitive.color_column_plan))
}

color_attr : Primitive.MarkColor -> [Absent, Present(Str)]
color_attr = |color| match color {
	NoColor => Absent
	Color(rgba) => Present(SystemFacts.format_rgba(rgba))
}

## `layer-fill` / slot 1; a set gradient takes the attribute and clears the slot.
fill_wire : Primitive.Channel(ctx, Primitive.MarkColor), Signal(ctx, [NoGradient, Gradient(Primitive.Gradient)]) -> Primitive.ColumnWire(ctx)
fill_wire = |channel, gradient| match channel {
	Same(value) =>
		AttrOnly(
			"layer-fill",
			{ value, gradient }.Engine.Signal.map(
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
			{ values, gradient }.Engine.Signal.map(
				|{ values: colors, gradient: current }| match current {
					Gradient(g) => { attr: Present(Primitive.encode_gradient(g)), slot: ClearSlot }
					NoGradient => Primitive.color_column_plan(colors)
				},
			),
		)
}

## A per-mark float column that only travels as an attribute (`a` is a
## constant, `a,b,...` one value per mark).
f32_attr_channel : Engine.AttrName, Primitive.Channel(ctx, F32), F32 -> Primitive.ColumnWire(ctx)
f32_attr_channel = |name, channel, default| match channel {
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
			].concat(priority)
		}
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
	geometric
		.concat([
			fill_wire(props.fill, props.fill_gradient),
			color_channel("layer-stroke", 2, props.stroke),
			f32_channel("layer-opacity", 10, props.opacity, OmitAt(1.0)),
			AttrOrSlot("layer-visible", 11, props.visible.map(Primitive.visibility_plan)),
			AttrOrSlot("layer-order", 12, props.order.map(Primitive.order_plan)),
		])
		.concat(ids)
		.concat(labels)
}

pair_when : Bool, Engine.AttrName, Str -> List((Engine.AttrName, Str))
pair_when = |cond, name, value| if (cond) [(name, value)] else []

attr_when : Bool, Engine.AttrName, Str -> List(Attr(ctx))
attr_when = |cond, name, value| if (cond) [Engine.attr(name, value)] else []

## Constant `prim-layer` attributes, omitted at their host defaults.
layer_static_pairs : Primitive.LayerProps(ctx) -> List((Engine.AttrName, Str))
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
	}
	[("layer-key", props.key)]
		.concat(kind_pairs)
		.concat(pair_when(props.stroke_width != 1.0, "layer-stroke-width", props.stroke_width.to_str()))
		.concat(pair_when(props.stroke_scaling != Screen, "layer-stroke-scaling", Primitive.encode_stroke_scaling(props.stroke_scaling)))
		.concat(pair_when(props.join != Miter, "layer-stroke-join", Primitive.encode_stroke_join(props.join)))
		.concat(pair_when(props.cap != Butt, "layer-stroke-cap", Primitive.encode_stroke_cap(props.cap)))
		.concat(pair_when(!props.dash.is_empty(), "layer-stroke-dash", Primitive.encode_dash(props.dash, props.dash_offset)))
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
		Row,
		Cell,
		ColumnHeader,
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
	].map(Primitive.encode_role)
	actions = Primitive.encode_a11y_actions([Click, Focus, SetValue, Increment, Decrement])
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
			"row",
			"cell",
			"column-header",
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
		]
		and actions == "click,focus,set-value,increment,decrement"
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
		Primitive.decode_a11y_action("set-value:42.5"),
	]
	a11y_bad = ["", "focus", "set-value:", "set-value:nan", "unknown"]
	scroll_ok = Primitive.decode_scroll("0,120.5,800,600,800,2400")
	scroll_bad = ["", "0,120,800,600,800", "0,abc,800,600,800,2400"]
	a11y_ok == [Ok(Click), Ok(Increment), Ok(Decrement), Ok(Expand), Ok(Collapse), Ok(SetValue(42.5))]
		and a11y_bad.all(|p| Primitive.decode_a11y_action(p).is_err())
		and scroll_ok == Ok(Primitive.ScrollEvent.{ x: 0.0, y: 120.5, view_w: 800.0, view_h: 600.0, content_w: 800.0, content_h: 2400.0 })
		and scroll_bad.all(|p| Primitive.decode_scroll(p).is_err())
}

## Layout defaults and Wave 3/4 `wrap` + `stack_below` fields preserve zero defaults and mount cleanly.
expect {
	defaults = Primitive.Layout.{}
	responsive = Primitive.Layout.{ dir: Row, wrap: Bool.True, stack_below: 640.0 }
	bytes = Engine.mounts(
		Engine.program(
			|| Primitive.box({ layout: Engine.const(responsive) }, []),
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
	bytes = Engine.mounts(
		Engine.program(
			|| Engine.state(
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
							layout: Engine.const({ dir: Column, gap: 8.0, pad: Primitive.edges_all(12.0), layout_margin: { top: 5.0, right: 0.0, bottom: 0.0, left: -11.0 } }),
							paint: Engine.const({
								fill: Color(SystemFacts.rgb(255, 255, 255)),
								border_color: Color(SystemFacts.rgb(220, 220, 220)),
								border_width: Uniform(1.0),
								radius: 6.0,
								transitions: [{ prop: "fill", duration_ms: 83, ease: EaseOut }],
							}),
							a11y: Engine.const({ role: Role(Tab), name: "Demo", selected: Selected(Bool.True), read_only: Bool.True }),
							input: {
								focusable: Engine.const(Bool.True),
								capture_pointer: CaptureOnPress,
								on_pointer_down: Handle(on_ptr),
								on_key_down: Handle(on_key),
								on_key_up: Handle(on_key),
								on_a11y_action: Handle(on_a11y),
							},
							extra_attrs: [Engine.attr("spec-kind", "demo")],
						},
						[
							Primitive.text(Engine.const("Hello"), { style: Engine.const({ font_size: 16.0, font_weight: 600 }) }),
							Primitive.shape({ shape: Engine.const({ kind: Path("M0 0 L10 10 Z"), fill: Color(SystemFacts.rgb(0, 103, 192)) }) }),
							Primitive.text_edit({ value: local.signal(), placeholder: "Type...", on_input, on_focus_change: Handle(on_focus), on_key_down: Handle(on_key) }),
							Primitive.text_edit({ value: local.signal(), multiline: Bool.True, read_only: Bool.True, on_input }),
							Primitive.scroll({ axis: Y, on_scroll: Handle(on_scroll) }, [Primitive.text(Engine.const("Scrollable"), {})]),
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
	viewport = Primitive.encode_viewport(Primitive.Viewport.{ tx: 4.0, ty: -2.5, scale: 2.0 })
	fits == ["contain", "cover", "fill", "none"]
		and spaces == ["world", "screen"]
		and world == "-1.5,0,12,40"
		and viewport == "4,-2.5,2"
		and Primitive.Viewport.rest == Primitive.Viewport.{}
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
	labels = Primitive.label_bytes(["a", "", "東"])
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
	bytes = Engine.mounts(
		Engine.program(
			|| Engine.state(
				"",
				|local| {
					on_mark = local.set_value(|s, _| s)
					on_buffer_error = local.set_value(|s, _| s)
					Primitive.canvas(
						{
							world: Engine.const(Geometry.WorldRect.{ x: 0.0, y: 0.0, w: 10.0, h: 10.0 }),
							fit: Fill,
							y_axis: YUp,
							viewport: Engine.const(Primitive.Viewport.{ scale: 2.0 }),
							layout: Engine.const({ h: Px(120.0) }),
							a11y: Engine.const({ role: Role(GraphicsDocument), name: "Chart" }),
							on_mark: Handle(on_mark),
						},
						[
							Primitive.layer({
								key: "regions",
								kind: Shapes(Engine.const(InlineGeometry(Geometry.unit_square))),
								fill: Same(Engine.const(Color(SystemFacts.rgb(0, 103, 192)))),
								hover: Engine.const({ fill: Color(SystemFacts.rgb(0, 0, 0)) }),
								pick: PickFill,
								a11y: Labelled({ name: "Regions", role_description: "region", labels: Engine.const(["Square"]) }),
								on_buffer_error: Handle(on_buffer_error),
							}),
							Primitive.layer({
								key: "bars",
								kind: Rects({ x: Engine.const([0.0, 1.0, 2.0]), y: Same(Engine.const(0.0)), w: Same(Engine.const(0.8)), h: PerMark(Engine.const([1.0, 3.0, 2.0])) }),
								fill: PerMark(Engine.const([NoColor, Color(SystemFacts.rgb(1, 2, 3)), NoColor])),
								rect_radius: 0.1,
								visible: Engine.const(VisibleMask([Bool.True, Bool.False, Bool.True])),
								order: Engine.const(DrawOrder([2, 1, 0])),
							}),
							Primitive.layer({
								key: "series",
								kind: Lines({ x: Engine.const([0.0, 5.0, 10.0]), y: Engine.const([0.0, 8.0, 4.0]), runs: Engine.const([3]) }),
								stroke: Same(Engine.const(Color(SystemFacts.rgb(200, 0, 0)))),
								stroke_width: 2.0,
								join: Round,
								cap: Round,
								dash: [4.0, 2.0],
								ids: Ids(Engine.const([7])),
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
			stops: [{ color: SystemFacts.rgb(255, 0, 0), offset: 0.0 }, { color: SystemFacts.rgba(0, 0, 255, 128), offset: 1.5 }],
		}),
	)
	radial = Primitive.encode_gradient(Radial({ cx: 0.5, cy: 0.25, r: 0.75, stops: [{ color: SystemFacts.rgb(1, 2, 3), offset: -1.0 }] }))
	anchors = [Center, Top, Bottom, Left, Right, TopLeft, TopRight, BottomLeft, BottomRight].map(Primitive.encode_label_anchor)
	Primitive.encode_focus_ring(HostFocusRing) == Absent
		and ring == Present("#000000FF;#FFFFFFFF")
		and linear == "linear(90,#FF0000FF@0,#0000FF80@1)"
		and radial == "radial(0.5,0.25,0.75,#010203FF@0)"
		and [Screen, World].map(Primitive.encode_size_space) == ["screen", "world"]
		and anchors == ["center", "top", "bottom", "left", "right", "top-left", "top-right", "bottom-left", "bottom-right"]
}

## `viewport-change` decodes every phase and source and reports each malformed field.
expect {
	begin = Primitive.decode_viewport_change("begin,4,-2.5,2,pointer,false")
	phases = ["begin", "update", "end", "cancel"].map(|p| Primitive.decode_viewport_change("${p},0,0,1,app,false").map_ok(|c| c.phase))
	sources = ["pointer", "wheel", "touchpad", "touch", "keyboard", "app"].map(|s| Primitive.decode_viewport_change("update,0,0,1,${s},true").map_ok(|c| c.source))
	begin == Ok(Primitive.ViewportChange.{ phase: Begin, viewport: Primitive.Viewport.{ tx: 4.0, ty: -2.5, scale: 2.0 }, source: Pointer, momentum: Bool.False })
		and phases == [Ok(Begin), Ok(Update), Ok(End), Ok(Cancel)]
		and sources == [Ok(Pointer), Ok(Wheel), Ok(Touchpad), Ok(Touch), Ok(Keyboard), Ok(App)]
		and Primitive.decode_viewport_change("end,0,0,1,touchpad,true").map_ok(|c| c.momentum) == Ok(Bool.True)
		and Primitive.decode_viewport_change("a,b") == Err(WrongFieldCount(2))
		and Primitive.decode_viewport_change("go,0,0,1,app,false") == Err(InvalidPhase("go"))
		and Primitive.decode_viewport_change("end,x,0,1,app,false") == Err(InvalidNumber(InvalidFloat("x")))
		and Primitive.decode_viewport_change("end,0,0,1e39,app,false") == Err(InvalidNumber(NonFinite("1e39")))
		and Primitive.decode_viewport_change("end,0,0,1,pen,false") == Err(InvalidSource("pen"))
		and Primitive.decode_viewport_change("end,0,0,1,app,yes") == Err(InvalidMomentum("yes"))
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
		kind: Symbols({ symbol: Engine.const(InlineGeometry(Geometry.unit_circle)), x: Engine.const([1.0]), y: Engine.const([2.0]), size: Same(Engine.const(6.0)), size_space: World }),
		preserve_color_in_high_contrast: Bool.True,
	})
	labels = layer_static_pairs({
		key: "ticks",
		kind: Labels({ x: Engine.const([0.0]), y: Engine.const([0.0]), text: Engine.const(["0"]), anchor: TopLeft, offset_x: 2.0, offset_y: -4.0 }),
	})
	plain = layer_static_pairs({ key: "dots", kind: Symbols({ symbol: Engine.const(NoGeometry), x: Engine.const([]), y: Engine.const([]), size: Same(Engine.const(4.0)) }) })
	symbols.map(|(_, value)| value) == ["sites", "symbols", "world", "true"]
		and labels.map(|(_, value)| value) == ["ticks", "labels", "top-left", "2,-4"]
		and plain.len() == 2
}

## A canvas with interaction, animated viewport, cache and threshold policy, a focus ring, a gradient and symbols and labels layers composes and mounts.
expect {
	bytes = Engine.mounts(
		Engine.program(
			|| Engine.state(
				"",
				|local| {
					on_mark = local.set_value(|s, _| s)
					on_viewport = local.set_value(|s, _| s)
					Primitive.canvas(
						{
							world: Engine.const(Geometry.WorldRect.{ x: 0.0, y: 0.0, w: 100.0, h: 50.0 }),
							y_axis: YUp,
							viewport_motion: Animate({ duration_ms: 200, ease: EaseOut }),
							interaction: { pan: Pan(ClampToWorld), zoom: Zoom({ min: 1.0, max: 16.0 }), inertia: Bool.True },
							cache: NoCache,
							a11y_threshold: 1000,
							focus_ring: Engine.const(FocusRing({ outer: SystemFacts.rgb(0, 0, 0), inner: SystemFacts.rgb(255, 255, 255) })),
							a11y: Engine.const({ role: Role(GraphicsDocument), name: "Scatter" }),
							input: { focusable: Engine.const(Bool.True) },
							paint: Engine.const({ gradient: Gradient(Linear({ angle_deg: 0.0, stops: [{ color: SystemFacts.rgb(255, 255, 255), offset: 0.0 }, { color: SystemFacts.rgb(0, 0, 0), offset: 1.0 }] })) }),
							on_mark: Handle(on_mark),
							on_viewport: Handle(on_viewport),
						},
						[
							Primitive.layer({
								key: "sites",
								kind: Symbols({
									symbol: Engine.const(InlineGeometry(Geometry.unit_circle)),
									x: Engine.const([10.0, 20.0, 30.0]),
									y: Engine.const([5.0, 25.0, 45.0]),
									size: PerMark(Engine.const([4.0, 8.0, 12.0])),
									rotation: Same(Engine.const(0.5)),
								}),
								fill_gradient: Engine.const(Gradient(Radial({ cx: 0.5, cy: 0.5, r: 0.5, stops: [{ color: SystemFacts.rgb(0, 114, 178), offset: 1.0 }] }))),
								pick: PickFill,
								preserve_color_in_high_contrast: Bool.True,
								a11y: Labelled({ name: "Sites", role_description: "site", labels: Engine.const(["A", "B", "C"]) }),
							}),
							Primitive.layer({
								key: "names",
								kind: Labels({
									x: Engine.const([10.0, 20.0]),
									y: Engine.const([5.0, 25.0]),
									text: Engine.const(["Alpha", "Beta"]),
									font_size: PerMark(Engine.const([12.0, 14.0])),
									priority: Priority(Engine.const([1.0, 2.0])),
									anchor: Bottom,
									offset_y: -6.0,
								}),
								fill: Same(Engine.const(Color(SystemFacts.rgb(32, 32, 32)))),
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

## `TextPaint` typography fields (`line_height`, `italic`, `tabular`) and `ScrollProps.extra_attrs` preserve defaults and mount cleanly.
expect {
	defaults = Primitive.TextPaint.{}
	styled = Primitive.TextPaint.{ line_height: 24.0, italic: Bool.True, tabular: Bool.True }
	bytes = Engine.mounts(
		Engine.program(
			|| Primitive.scroll(
				{
					axis: Y,
					extra_attrs: [Engine.attr("spec-kind", "scroll-view"), Engine.attr("sv-bar", "12")],
				},
				[
					Primitive.text(Engine.const("12345"), { style: Engine.const(styled) }),
				],
			),
		),
	)
	defaults.line_height == 0.0
		and defaults.italic == Bool.False
		and defaults.tabular == Bool.False
		and styled.line_height == 24.0
		and styled.italic == Bool.True
		and styled.tabular == Bool.True
		and bytes > 0
}

## CSS Grid columns and dual-axis gap fields preserve defaults, encode cleanly, and mount.
expect {
	defaults = Primitive.Layout.{}
	fixed = Primitive.Layout.{ grid_columns: FixedColumns(3), col_gap: 12.0, row_gap: 8.0 }
	auto_fill = Primitive.Layout.{ grid_columns: AutoFill(120.0), col_gap: 16.0, row_gap: 10.0 }
	bytes = Engine.mounts(
		Engine.program(
			|| Primitive.box(
				{ layout: Engine.const(fixed) },
				[Primitive.box({ layout: Engine.const(auto_fill) }, [])],
			),
		),
	)
	defaults.grid_columns == NoGrid
		and defaults.row_gap == 0.0
		and defaults.col_gap == 0.0
		and Primitive.encode_grid_columns(NoGrid) == Absent
		and Primitive.encode_grid_columns(FixedColumns(3)) == Present("fixed:3")
		and Primitive.encode_grid_columns(FixedColumns(0)) == Absent
		and Primitive.encode_grid_columns(AutoFill(120.0)) == Present("auto-fill:120")
		and Primitive.encode_grid_columns(AutoFill(0.0)) == Absent
		and fixed.col_gap == 12.0
		and fixed.row_gap == 8.0
		and bytes > 0
}

## `Primitive.image` encodes `image-fit` words and mounts cleanly with layout, paint, a11y, input, reference, and extra attrs.
expect {
	fits = [Contain, Cover, Fill].map(Primitive.encode_image_fit)
	bytes = Engine.mounts(
		Engine.program(
			|| Primitive.box(
				{},
				[
					Primitive.image({}),
					Primitive.image({
						fit: Cover,
						layout: Engine.const({ w: Px(64.0), h: Px(64.0) }),
						paint: Engine.const({ radius: 8.0, opacity: 0.9 }),
						a11y: Engine.const({ name: "Avatar" }),
						reference: "avatar-ref",
						extra_attrs: [Engine.attr("img-src", "logo.png")],
					}),
					Primitive.image({
						fit: Fill,
						a11y: Engine.const({ hidden: Bool.True }),
					}),
				],
			),
		),
	)
	fits == ["contain", "cover", "fill"] and bytes > 0
}
