import Engine exposing [Attr, Elem, Handler, HandlerOf, Signal]
import SystemFacts

## Platform-private typed builders and wire codecs for the composable UI
## primitive elements (`prim-box`, `prim-text`, `prim-shape`, `prim-scroll`,
## `prim-text-edit`).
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
	}.{
		is_eq : _
	}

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

	## Decoded `a11y-action` payload (`click` | `increment` | `decrement` | `expand` | `collapse` | `set-value:<f64>`).
	A11yActionEvent : [Click, Increment, Decrement, SetValue(F64), Expand, Collapse]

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
	A11yActionDecodeError : [UnknownAction(Str), InvalidSetValue(FloatError)]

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

	## Decode `click` | `increment` | `decrement` | `expand` | `collapse` | `set-value:<f64>` into an [A11yActionEvent].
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
]

paint_attrs : Signal(ctx, Primitive.Paint) -> List(Attr(ctx))
paint_attrs = |sig| [
	Engine.attr_presence(
		"fill",
		sig.map(
			|p| match p.fill {
				NoFill => Absent
				Color(c) => Present(SystemFacts.format_rgba(c))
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
