import engine.EngineHost
import AdvancedTokens
import Effect
import FluentLayout
import Geometry
import Primitive
import Program
import Signals exposing [Attr, Elem, Handler, HandlerOf, Signal]
import SystemFacts

## Zero-waste DirectComposition scene primitives, canvas layers, and low-level
## accessibility attributes for custom native controls.
AdvancedPrimitives := [].{

	## Flex/stack child flow direction (`layout-dir`).
	Direction : Primitive.Direction

	## Cross-axis alignment (`layout-align`).
	Align : Primitive.Align

	## Per-child cross-axis alignment override (`layout-align-self`).
	AlignSelf : Primitive.AlignSelf

	## Main-axis distribution (`layout-justify`).
	Justify : Primitive.Justify

	## Dimension sizing token (`Auto`, `Px(F32)`, or `Pct(F32)`).
	Dim : Primitive.Dim

	## Four-edge DIP scalar values (`top`, `right`, `bottom`, `left`).
	Edges : Primitive.Edges

	## Four-edge inset dimensions (`Auto`, `Px`, or `Pct` per edge).
	Insets : Primitive.Insets

	## Positioning mode (`Relative` or `Absolute`).
	Position : Primitive.Position

	## Minimum track sizing function inside `MinMax`.
	GridTrackMin : Primitive.GridTrackMin

	## Maximum track sizing function inside `MinMax`.
	GridTrackMax : Primitive.GridTrackMax

	## Track sizing function valid inside `repeat(...)`.
	GridTrackSimple : Primitive.GridTrackSimple

	## Size a grid row or column by length, content or a share of the available space.
	GridTrack : Primitive.GridTrack

	## Optional 1-based explicit grid line placement (`AutoPlace` or `Line(U16)`).
	GridLine : Primitive.GridLine

	## Sticky pinning edges within the nearest enclosing `prim-scroll` (`layout-sticky`).
	StickyEdge : Primitive.StickyEdge

	## Encode a list of typed `GridTrack`s into the `layout-grid-tracks` wire grammar.
	encode_grid_tracks : List(GridTrack) -> Str
	encode_grid_tracks = Primitive.encode_grid_tracks

	## Layout properties shared by primitive elements.
	Layout : Primitive.Layout

	## Uniform four-edge DIP spacing or border thickness.
	edges_all : F32 -> Edges
	edges_all = Primitive.edges_all

	## Symmetric horizontal (`x`) and vertical (`y`) DIP spacing or border thickness.
	edges_xy : F32, F32 -> Edges
	edges_xy = Primitive.edges_xy

	# --- Typed Paint, Text, Shape, and TextEdit Styles ---

	## Uniform or per-edge border thickness (`border-width`).
	BorderWidth : Primitive.BorderWidth

	## Pointer cursor shape (`cursor`).
	Cursor : Primitive.Cursor

	## Post-layout 2D transform (`translate`, `rotate`, `scale`, `origin`).
	Transform2D : Primitive.Transform2D

	## One colour stop of a [Gradient]; `offset` runs from `0` to `1`.
	GradientStop : Primitive.GradientStop

	## Linear or radial gradient fill over painted bounds.
	Gradient : Primitive.Gradient

	## Fill brush for containers: transparent, literal [Rgba], host-resolved
	## semantic [Token], or [Gradient].
	PaintBrush : [Transparent, Color(AdvancedTokens.Rgba), Token(AdvancedTokens.Token), Gradient(Gradient)]

	## Solid paint source for borders, strokes, text colors, and host-driven
	## interactive state overrides.
	SolidBrush : [Unset, Color(AdvancedTokens.Rgba), Token(AdvancedTokens.Token)]

	## Whether a box clips overflowing descendants to its rounded border box.
	Overflow : [Visible, Clip]

	## Whether a child node inherits interactive hover/pressed/disabled/focus
	## visual state from its parent interactive container (`state-inherit`).
	StateInherit : [Auto, InheritParent, OwnState]

	## Host-driven interactive state paint overrides (`disabled > pressed >
	## hovered > focused > rest`). Evaluated on the host with zero Roc turns.
	StatePaint := {
		hover_fill : SolidBrush ?? Unset,
		pressed_fill : SolidBrush ?? Unset,
		disabled_fill : SolidBrush ?? Unset,
		focus_fill : SolidBrush ?? Unset,
		hover_border : SolidBrush ?? Unset,
		pressed_border : SolidBrush ?? Unset,
		disabled_border : SolidBrush ?? Unset,
		focus_border : SolidBrush ?? Unset,
		hover_color : SolidBrush ?? Unset,
		pressed_color : SolidBrush ?? Unset,
		disabled_color : SolidBrush ?? Unset,
		focus_color : SolidBrush ?? Unset,
	}.{
		is_eq : _
	}

	## Typed visual paint properties for `box`, `interactive_box`, `scroll`,
	## `image`, and `canvas`.
	Paint := {
		fill : PaintBrush ?? Transparent,
		border : SolidBrush ?? Unset,
		border_width : BorderWidth ?? Uniform(0.0),
		radius : F32 ?? 0.0,
		opacity : F32 ?? 1.0,
		scale : F32 ?? 1.0,
		overflow : Overflow ?? Visible,
		cursor : Cursor ?? Default,
		transitions : List(AdvancedTokens.Transition) ?? [],
		transform : Transform2D ?? Primitive.Transform2D.{},
		states : StatePaint ?? StatePaint.{},
		state_inherit : StateInherit ?? Auto,
	}.{
		is_eq : _
	}

	## Horizontal text alignment (`text-align`).
	TextAlign : Primitive.TextAlign

	## Line wrapping and truncation policy (`text-wrap`).
	TextWrap : Primitive.TextWrap

	## Foreground color for `text` and `text_literal`: a host-resolved semantic
	## [TextTone], a semantic [Token], or an explicit [Rgba] color.
	TextColor : [Tone(AdvancedTokens.TextTone), Token(AdvancedTokens.Token), Color(AdvancedTokens.Rgba)]

	## Font slant for `text` and `text_literal`.
	FontSlant : Primitive.FontSlant

	## Numeral glyph width for `text` and `text_literal`.
	Numerals : Primitive.Numerals

	## Optional packaged `.ttf`/`.otf` font asset (`Ui.asset(...)`).
	FontAsset : [SystemFont, PackagedFont(Str)]

	## Optional override for the preset typography's font family.
	FontFamilyOverride : [PresetFont, FontFamily(Str)]

	## Optional override for the preset typography's font size in DIPs.
	FontSizeOverride : [PresetSize, FontSize(F32)]

	## Optional override for the preset typography's weight (`100..=900`).
	FontWeightOverride : [PresetWeight, FontWeight(U16)]

	## Host-driven interactive state foreground color overrides for text.
	TextStateColors := {
		hover : SolidBrush ?? Unset,
		pressed : SolidBrush ?? Unset,
		disabled : SolidBrush ?? Unset,
		focus : SolidBrush ?? Unset,
	}.{
		is_eq : _
	}

	## Typography and foreground styling for `text` and `text_literal`.
	## Defaults to Fluent `Body` typography and `Tone(Primary)` foreground
	## resolved on the host across Light, Dark, and High Contrast themes.
	TextPaint := {
		style : AdvancedTokens.TextStyle ?? Body,
		color : TextColor ?? Tone(Primary),
		font_asset : FontAsset ?? SystemFont,
		font_family : FontFamilyOverride ?? PresetFont,
		font_size : FontSizeOverride ?? PresetSize,
		font_weight : FontWeightOverride ?? PresetWeight,
		align : TextAlign ?? Start,
		wrap : TextWrap ?? Wrap,
		line_height : F32 ?? 0.0,
		slant : FontSlant ?? Normal,
		numerals : Numerals ?? Proportional,
		states : TextStateColors ?? TextStateColors.{},
		state_inherit : StateInherit ?? Auto,
	}.{
		is_eq : _
	}

	## One normalized bar (`0..1` coordinates) in a `Bars` vector shape.
	ShapeBar : Primitive.ShapeBar

	## Vector geometry rendered by `shape` (`Path`, `Bars`, or `Circle`).
	ShapeKind : Primitive.ShapeKind

	## Stroke corner join (`Miter`, `Round`, `Bevel`).
	StrokeJoin : Primitive.StrokeJoin

	## Stroke end cap (`Butt`, `Round`, `Square`).
	StrokeCap : Primitive.StrokeCap

	## Path fill rule (`NonZero`, `EvenOdd`).
	FillRule : Primitive.FillRule

	## Whether stroke width follows transforms (`World`) or stays constant in DIPs (`Screen`).
	StrokeScaling : Primitive.StrokeScaling

	## Explicit pointer hit policy (`pick`).
	PickMode : Primitive.PickMode

	## Host-driven interactive state fill overrides for `shape`.
	ShapeStateFills := {
		hover_fill : SolidBrush ?? Unset,
		pressed_fill : SolidBrush ?? Unset,
		disabled_fill : SolidBrush ?? Unset,
		focus_fill : SolidBrush ?? Unset,
	}.{
		is_eq : _
	}

	## Vector geometry and typed stroke/fill paint properties for `shape`.
	ShapePaint := {
		kind : ShapeKind,
		fill : SolidBrush ?? Unset,
		stroke : SolidBrush ?? Unset,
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
		transitions : List(AdvancedTokens.Transition) ?? [],
		transform : Transform2D ?? Primitive.Transform2D.{},
		states : ShapeStateFills ?? ShapeStateFills.{},
		state_inherit : StateInherit ?? Auto,
	}.{
		is_eq : _
	}

	## Scrollable axis for `scroll` (`Y`, `X`, or `Both`).
	ScrollAxis : Primitive.ScrollAxis

	## Input masking mode for `text_edit` (`Plain` or `Password`).
	TextEditMode : Primitive.TextEditMode

	## Single-line or multi-line editing mode for `text_edit`.
	TextEditLines : [SingleLine, MultiLine]

	## Whether a `text_edit` accepts edits or only selection and copy.
	Editability : [Editable, ReadOnly]

	## Enabled state for `text_edit` without an unconditional signal hole.
	EnabledState(ctx) : Primitive.StaticEnabled(ctx)

	## Typed visual styling for `text_edit`, defaulting to host-resolved Fluent
	## field tokens across Light, Dark, and High Contrast themes.
	TextEditStyle := {
		font_family : FontFamilyOverride ?? PresetFont,
		font_size : F32 ?? 14.0,
		color : SolidBrush ?? Token(TextPrimary),
		placeholder_color : SolidBrush ?? Token(FieldPlaceholder),
		selection_color : SolidBrush ?? Token(FieldSelection),
		caret_color : SolidBrush ?? Token(FieldCaret),
		text_align : TextAlign ?? Start,
		numerals : Numerals ?? Proportional,
	}.{
		is_eq : _
	}

	## Bitmap scaling mode for `image` (`Contain`, `Cover`, `Fill`).
	ImageFit : Primitive.ImageFit

	## Image source for `image`: a packaged asset (`Ui.asset(...)`) or an
	## unbound `prim-image` placeholder.
	ImageSource(ctx) : [Unbound, Asset(Str), AssetS(Signal(ctx, Str))]

	# --- Accessibility & Input Types ---

	## Accessibility role (`a11y-role`).
	Role : Primitive.Role

	## Live-region announcement politeness (`Off`, `Polite`, `Assertive`).
	Live : Primitive.Live

	## Tri-state checked value (`Unchecked`, `Checked`, `Mixed`).
	CheckedState : Primitive.CheckedState

	## Supported UI Automation actions (`Click`, `Focus`, `SetValue`, `Increment`,
	## `Decrement`, `Expand`, `Collapse`, `Select`, `AddToSelection`, `RemoveFromSelection`).
	A11yActionKind : Primitive.A11yActionKind

	## Accessibility properties for primitive elements.
	A11y : Primitive.A11y

	## Required accessibility declaration for interactive and graphical primitives.
	## Choose `Decorative` to hide purely ornamental visuals from assistive
	## technology (`a11y-hidden="true"`), or `Described(A11y)` to provide an
	## explicit role, name, and state.
	InteractiveA11y : [Decorative, Described(A11y)]

	## Pointer capture policy (`NoCapture` or `CaptureOnPress`).
	CapturePointer : Primitive.CapturePointer

	## Wheel routing policy (`Default` or `CaptureWhenFocused`).
	WheelPolicy : Primitive.WheelPolicy

	## Unicode scalar maximum length cap for `text_edit` (`Unlimited` or `MaxChars(U32)`).
	MaxLength : Primitive.MaxLength

	## Unicode scalar `(anchor, focus)` selection range inside `text_edit`.
	SelectionRange : Primitive.SelectionRange

	## Controlled selection range for `text_edit` without an unconditional signal hole.
	StaticSelectionRange(ctx) : Primitive.StaticSelectionRange(ctx)

	## Decoded `wheel` event payload (`dx`, `dy`, `mods`).
	WheelEvent : Primitive.WheelEvent

	## Decoded `pointer-down` / `pointer-move` / `pointer-up` event payload.
	PointerEvent : Primitive.PointerEvent

	## Keyboard modifier flags decoded from `key-down` / `key-up`.
	KeyMods : Primitive.KeyMods

	## Decoded `key-down` / `key-up` event payload.
	KeyEvent : Primitive.KeyEvent

	## Decoded `a11y-action` event payload.
	A11yActionEvent : Primitive.A11yActionEvent

	## Decoded `scroll` event payload.
	ScrollEvent : Primitive.ScrollEvent

	## Finite float parsing error for event wire payloads.
	FloatError : Primitive.FloatError

	## Coordinate field within a [PointerEvent] wire payload.
	PointerField : Primitive.PointerField

	## Decoding error for pointer event payloads.
	PointerDecodeError : Primitive.PointerDecodeError

	## Decoding error for keyboard event payloads.
	KeyDecodeError : Primitive.KeyDecodeError

	## Decoding error for `a11y-action` event payloads.
	A11yActionDecodeError : Primitive.A11yActionDecodeError

	## Numeric field within a [ScrollEvent] wire payload.
	ScrollField : Primitive.ScrollField

	## Decoding error for `scroll` event payloads.
	ScrollDecodeError : Primitive.ScrollDecodeError

	## Decoding error for `selection-change` event payloads.
	SelectionDecodeError : Primitive.SelectionDecodeError

	## Delta field within a [WheelEvent] wire payload.
	WheelField : Primitive.WheelField

	## Decoding error for `wheel` event payloads.
	WheelDecodeError : Primitive.WheelDecodeError

	## Decode `<anchor>,<focus>` into a [SelectionRange].
	decode_selection_change : Str -> Try(SelectionRange, SelectionDecodeError)
	decode_selection_change = Primitive.decode_selection_change

	## Decode `<dx>,<dy>,<mods>` into a [WheelEvent].
	decode_wheel : Str -> Try(WheelEvent, WheelDecodeError)
	decode_wheel = Primitive.decode_wheel

	## Focusability without an unconditional signal hole (`NotFocusable`, `Focusable`, `FocusableS`).
	Focusable(ctx) : Primitive.StaticFocusable(ctx)

	## Configure focus, pointer and keyboard handling for a custom control.
	Input(ctx) : Primitive.StaticInput(ctx)

	# --- Zero-Waste Primitive Builders ---

	## Leave no space in the layout when a branch has nothing to show.
	empty : () -> Elem(ctx)
	empty = || Signals.text("")

	## Props for `Advanced.Primitives.box` (non-interactive layout/paint container).
	BoxProps := {
		layout : Layout ?? {},
		paint : Paint ?? {},
		a11y : A11y ?? {},
		reference : Str ?? "",
		test_id : Str ?? "",
	}

	## Group children under one layout and paint style. Use `interactive_box`
	## if the container needs focus, pointer or keyboard input.
	box : BoxProps, List(Elem(ctx)) -> Elem(ctx)
	box = |props, children| Primitive.static_box(
		{
			layout: props.layout,
			paint: to_prim_paint(props.paint),
			a11y: props.a11y,
			reference: props.reference,
			extra_attrs: box_extra_attrs(props.paint.state_inherit, props.test_id),
		},
		children,
	)

	## Supply accessibility metadata in `a11y`. Add handlers in `input`
	## and a `reference` if the app needs to move focus to this control.
	InteractiveBoxProps(ctx) := {
		a11y : InteractiveA11y,
		layout : Layout ?? {},
		paint : Paint ?? {},
		input : Input(ctx) ?? {},
		reference : Str ?? "",
		test_id : Str ?? "",
	}

	## Group children in a control that handles input. Specify the control's
	## accessible role and name or mark it `Decorative`.
	interactive_box : InteractiveBoxProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	interactive_box = |props, children| Primitive.static_box(
		{
			layout: props.layout,
			paint: to_prim_paint(props.paint),
			a11y: resolve_interactive_a11y(props.a11y),
			input: props.input,
			reference: props.reference,
			extra_attrs: box_extra_attrs(props.paint.state_inherit, props.test_id),
		},
		children,
	)

	## Layout, typography and accessibility settings shared by `text` and `text_literal`.
	TextProps := {
		layout : Layout ?? {},
		style : TextPaint ?? {},
		a11y : A11y ?? {},
		test_id : Str ?? "",
	}

	## Show the current text and refresh it when the signal changes.
	text : Signal(ctx, Str), TextProps -> Elem(ctx)
	text = |content, props| Primitive.static_text(
		content,
		{
			layout: props.layout,
			style: to_prim_text_paint(props.style),
			a11y: props.a11y,
			extra_attrs: text_extra_attrs(props.style, props.test_id),
		},
	)

	## Show a fixed string without subscribing to a signal.
	text_literal : Str, TextProps -> Elem(ctx)
	text_literal = |content, props| Primitive.static_text_literal(
		content,
		{
			layout: props.layout,
			style: to_prim_text_paint(props.style),
			a11y: props.a11y,
			extra_attrs: text_extra_attrs(props.style, props.test_id),
		},
	)

	## Set the scroll axis, layout, appearance and optional scroll handler.
	ScrollProps(ctx) := {
		axis : ScrollAxis ?? Y,
		layout : Layout ?? {},
		paint : Paint ?? {},
		a11y : A11y ?? {},
		on_scroll : [NoHandler, Handle(HandlerOf(ctx, Try(ScrollEvent, ScrollDecodeError)))] ?? NoHandler,
		test_id : Str ?? "",
	}

	## Scroll the children vertically by default. Set `axis` for horizontal
	## scrolling or scrolling in both directions.
	scroll : ScrollProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	scroll = |props, children| Primitive.static_scroll(
		{
			axis: props.axis,
			layout: props.layout,
			paint: to_prim_paint(props.paint),
			a11y: props.a11y,
			on_scroll: props.on_scroll,
			extra_attrs: box_extra_attrs(props.paint.state_inherit, props.test_id),
		},
		children,
	)

	## Set the shape's geometry, appearance and input handlers. Choose
	## `Decorative` or `Described(A11y)` for accessibility.
	ShapeProps(ctx) := {
		shape : ShapePaint,
		a11y : InteractiveA11y,
		layout : Layout ?? {},
		input : Input(ctx) ?? {},
		test_id : Str ?? "",
	}

	## Draw a vector shape that can respond to input.
	shape : ShapeProps(ctx) -> Elem(ctx)
	shape = |props| Primitive.static_shape({
		layout: props.layout,
		shape: to_prim_shape_paint(props.shape),
		a11y: resolve_interactive_a11y(props.a11y),
		input: props.input,
		extra_attrs: box_extra_attrs(props.shape.state_inherit, props.test_id),
	})

	## Choose an image source, fit and input handlers. Choose `Decorative`
	## or `Described(A11y)` for accessibility.
	ImageProps(ctx) := {
		a11y : InteractiveA11y,
		source : ImageSource(ctx) ?? Unbound,
		fit : ImageFit ?? Contain,
		layout : Layout ?? {},
		paint : Paint ?? {},
		input : Input(ctx) ?? {},
		reference : Str ?? "",
		test_id : Str ?? "",
	}

	## Show a bitmap. The default `Contain` fit preserves the image's aspect ratio.
	image : ImageProps(ctx) -> Elem(ctx)
	image = |props| Primitive.static_image({
		fit: props.fit,
		layout: props.layout,
		paint: to_prim_paint(props.paint),
		a11y: resolve_interactive_a11y(props.a11y),
		input: props.input,
		reference: props.reference,
		extra_attrs: image_extra_attrs(props.source, props.paint.state_inherit, props.test_id),
	})

	## Configure editing, selection and input handlers. Supply an accessible
	## name for the field.
	TextEditProps(ctx) := {
		value : Signal(ctx, Str),
		on_input : Handler(ctx),
		a11y : InteractiveA11y,
		placeholder : Str ?? "",
		input_mode : TextEditMode ?? Plain,
		lines : TextEditLines ?? SingleLine,
		editability : Editability ?? Editable,
		max_length : MaxLength ?? Unlimited,
		selection_range : StaticSelectionRange(ctx) ?? Uncontrolled,
		wheel_policy : WheelPolicy ?? Default,
		enabled : EnabledState(ctx) ?? Enabled,
		layout : Layout ?? {},
		style : TextEditStyle ?? {},
		on_focus_change : [NoHandler, Handle(HandlerOf(ctx, Bool))] ?? NoHandler,
		on_key_down : [NoHandler, Handle(HandlerOf(ctx, Try(KeyEvent, KeyDecodeError)))] ?? NoHandler,
		on_selection_change : [NoHandler, Handle(HandlerOf(ctx, Try(SelectionRange, SelectionDecodeError)))] ?? NoHandler,
		on_wheel : [NoHandler, Handle(HandlerOf(ctx, Try(WheelEvent, WheelDecodeError)))] ?? NoHandler,
		reference : Str ?? "",
		test_id : Str ?? "",
	}

	## Edit text in a native single-line field by default. Use `EnabledS`
	## to enable or disable it from a signal and `SelectionRangeS` to
	## update the selection.
	text_edit : TextEditProps(ctx) -> Elem(ctx)
	text_edit = |props| Primitive.static_text_edit({
		value: props.value,
		placeholder: props.placeholder,
		input_mode: props.input_mode,
		multiline: props.lines == MultiLine,
		read_only: props.editability == ReadOnly,
		max_length: props.max_length,
		selection_range: props.selection_range,
		wheel_policy: props.wheel_policy,
		enabled: props.enabled,
		layout: props.layout,
		style: to_prim_text_edit_style(props.style),
		a11y: resolve_interactive_a11y(props.a11y),
		on_input: props.on_input,
		on_focus_change: props.on_focus_change,
		on_key_down: props.on_key_down,
		on_selection_change: props.on_selection_change,
		on_wheel: props.on_wheel,
		reference: props.reference,
		extra_attrs: text_edit_extra_attrs(props.style, props.test_id),
	})

	# --- Vector Canvas & Layers (`prim-canvas`, `prim-layer`) ---

	## How `world` maps into the canvas content box (`Contain`, `Cover`, `Fill`, `NoFit`).
	CanvasFit : Primitive.CanvasFit

	## Direction of world +Y (`YDown` or `YUp`).
	CanvasYAxis : Primitive.CanvasYAxis

	## Committed viewport relative to the fitted rest view (`tx`, `ty`, `scale_x`, `scale_y`).
	Viewport : Primitive.Viewport

	## The fitted rest view (`tx: 0, ty: 0, scale_x: 1, scale_y: 1`).
	viewport_rest : Viewport
	viewport_rest = Primitive.Viewport.rest

	## Axis constraint for canvas pan or zoom (`Both`, `X`, `Y`).
	AxisLock : Primitive.AxisLock

	## Axis mode for rectangular brush selection (`BrushX`, `BrushY`, `BrushXY`).
	BrushAxis : Primitive.BrushAxis

	## Primary-button pointer drag mode (`DragPan`, `DragBrush`, `DragLasso`).
	DragMode : Primitive.DragMode

	## Alt+drag freehand polygon lasso mode (`NoAltLasso`, `AltLassoPoly`).
	AltLassoMode : Primitive.AltLassoMode

	## Optional clip rectangle for a canvas layer (`NoClip` or `ClipRect`).
	LayerClip : Primitive.LayerClip

	## Distance units for the host-painted zero-turn scale bar.
	ScaleBarUnits : Primitive.ScaleBarUnits

	## Corner anchor for the host-painted zero-turn scale bar.
	ScaleBarAnchor : Primitive.ScaleBarAnchor

	## Zero-turn host-rendered scale bar configuration.
	ScaleBarConfig : Primitive.ScaleBarConfig

	## Override colours for the host brush / lasso preview overlay.
	BrushStyle : Primitive.BrushStyle

	## Decoded `brush-change` payload.
	BrushEvent : Primitive.BrushEvent

	## Decoding error for `brush-change` payloads.
	BrushDecodeError : Primitive.BrushDecodeError

	## One 2D point in a decoded lasso polygon.
	LassoPoint : Primitive.LassoPoint

	## Decoded `lasso-change` payload.
	LassoEvent : Primitive.LassoEvent

	## Decoding error for `lasso-change` payloads.
	LassoDecodeError : Primitive.LassoDecodeError

	## Sampling filter for an `Images` raster quad layer.
	ImageSampling : Primitive.ImageSampling

	## Raster source for an `Images` layer entry.
	LayerImageSource : Primitive.LayerImageSource

	## Keyed raster image entry bound to an `Images` layer.
	LayerImageEntry : Primitive.LayerImageEntry

	## Columns of an `Images` layer.
	ImageMarks(ctx) : Primitive.ImageMarks(ctx)

	## Label collision policy (`GreedyCollide` or `NoCollide`).
	LabelCollide : Primitive.LabelCollide

	## Construct a literal RGBA [GradientStop].
	color_stop : AdvancedTokens.Rgba, F32 -> GradientStop
	color_stop = Primitive.color_stop

	## Construct a host-resolved token [GradientStop].
	token_stop : Str, F32 -> GradientStop
	token_stop = Primitive.token_stop

	## Where pointer-drag pan may take the view (`Unbounded` or `ClampToWorld`).
	PanBounds : Primitive.PanBounds

	## What the mouse wheel does over a canvas (`WheelScrollsPage`, `WheelZooms`, `CtrlWheelZooms`).
	WheelMode : Primitive.WheelMode

	## Gestures that move the live viewport (`pan`, `zoom`, `wheel`, `inertia`).
	Interaction : Primitive.Interaction

	## How a committed viewport change reaches the screen (`Instant` or `Animate`).
	ViewportMotion : Primitive.ViewportMotion

	## Whether the host may cache world layers as pixels (`AutoCache` or `NoCache`).
	CanvasCache : Primitive.CanvasCache

	## Colours of the ring drawn around a focused canvas mark.
	FocusRingColors : Primitive.FocusRingColors

	## Stage of a viewport gesture (`Begin`, `Update`, `End`, `Cancel`).
	ViewportPhase : Primitive.ViewportPhase

	## Input that moved the viewport.
	ViewportSource : Primitive.ViewportSource

	## Decoded `viewport-change` payload.
	ViewportChange : Primitive.ViewportChange

	## Decoding error for `viewport-change` payloads.
	ViewportDecodeError : Primitive.ViewportDecodeError

	## Pointer device behind a mark event (`Mouse`, `Pen`, `Touch`).
	PointerKind : Primitive.PointerKind

	## Which `mark-*` event fired on a canvas.
	MarkEventKind : Primitive.MarkEventKind

	## Decoded `mark-*` payload.
	MarkEvent : Primitive.MarkEvent

	## Decoding error for `mark-*` payloads.
	MarkDecodeError : Primitive.MarkDecodeError

	## Why the host refused a layer's binary buffer slot update.
	BufferError : Primitive.BufferError

	## Decoded `buffer-error` payload.
	BufferErrorEvent : Primitive.BufferErrorEvent

	## Decoding error for `buffer-error` payloads.
	BufferErrorDecodeError : Primitive.BufferErrorDecodeError

	## Colour of one canvas mark (`NoColor` or `Color(AdvancedTokens.Rgba)`).
	MarkColor : Primitive.MarkColor

	## A layer column that is constant across marks or given per mark.
	Channel(ctx, a) : Primitive.Channel(ctx, a)

	## Geometry source for `Shapes` or `Symbols` layers (`Geometry` module).
	GeometrySource : Primitive.GeometrySource

	## The marks a layer draws (`Shapes`, `Rects`, `Lines`, `Symbols`, `Labels`).
	LayerKind(ctx) : Primitive.LayerKind(ctx)

	## Units of a symbol's `size` (`Screen` DIPs or `World` units).
	SizeSpace : Primitive.SizeSpace

	## Columns of a `Symbols` layer.
	SymbolMarks(ctx) : Primitive.SymbolMarks(ctx)

	## Which point of a label's box sits on its anchor point.
	LabelAnchor : Primitive.LabelAnchor

	## Collision priority of labels on a `Labels` layer.
	LabelPriority(ctx) : Primitive.LabelPriority(ctx)

	## Columns of a `Labels` layer.
	LabelMarks(ctx) : Primitive.LabelMarks(ctx)

	## Host-side hover preview colours for a layer.
	HoverStyle : Primitive.HoverStyle

	## Whether a layer follows the world transform (`WorldSpace`) or stays fixed (`ScreenSpace`).
	LayerSpace : Primitive.LayerSpace

	## Which marks of a layer are drawn.
	Visibility : Primitive.Visibility

	## Draw order of marks within a layer.
	MarkOrder : Primitive.MarkOrder

	## Mark ids echoed in mark events.
	MarkIds(ctx) : Primitive.MarkIds(ctx)

	## Accessibility of a layer (`Unlabelled` or `Labelled`).
	LayerA11y(ctx) : Primitive.LayerA11y(ctx)

	## Optional raster image list for an `Images` layer.
	LayerImages(ctx) : Primitive.LayerImages(ctx)

	## Optional gradient fill for a layer.
	LayerGradient(ctx) : Primitive.LayerGradient(ctx)

	## Optional clip rectangle signal for a layer.
	LayerClipSignal(ctx) : Primitive.LayerClipSignal(ctx)

	## Optional hover preview style signal for a layer.
	LayerHover(ctx) : Primitive.LayerHover(ctx)

	## Optional mark visibility signal for a layer.
	LayerVisibility(ctx) : Primitive.LayerVisibility(ctx)

	## Optional draw order signal for a layer.
	LayerOrder(ctx) : Primitive.LayerOrder(ctx)

	## Props for `Advanced.Primitives.layer` (`prim-layer`).
	LayerProps(ctx) : Primitive.LayerProps(ctx)

	## A `prim-layer` described in one context and mountable in a nested one.
	LayerSpec(ctx) : Primitive.LayerSpec(ctx)

	## Describe a layer's attributes, columns, and listener.
	layer_spec : LayerProps(ctx) -> LayerSpec(ctx)
	layer_spec = Primitive.layer_spec

	## Lift a [LayerSpec] into a nested `Signals.state` or `Signals.derive` context.
	lift_layer : LayerSpec(ctx) -> LayerSpec(Signals.In(ctx, s))
	lift_layer = Primitive.lift_layer

	## Mount a [LayerSpec] as a `prim-layer` element.
	mount_layer : LayerSpec(ctx) -> Elem(ctx)
	mount_layer = Primitive.mount_layer

	## Emit a `prim-layer` drawing N marks of one kind from columnar data.
	layer : LayerProps(ctx) -> Elem(ctx)
	layer = Primitive.layer

	## Props for `Advanced.Primitives.canvas` (`prim-canvas`).
	## Requires an explicit `a11y` declaration (`Decorative` or `Described(A11y)`).
	CanvasProps(ctx) := {
		world : Signal(ctx, Geometry.WorldRect),
		a11y : InteractiveA11y,
		fit : CanvasFit ?? Contain,
		y_axis : CanvasYAxis ?? YDown,
		viewport : Signal(ctx, Viewport) ?? Signals.const(Primitive.Viewport.rest),
		viewport_motion : ViewportMotion ?? Instant,
		interaction : Interaction ?? Primitive.Interaction.{},
		cache : CanvasCache ?? AutoCache,
		brush_bounds : Signal(ctx, LayerClip) ?? Signals.const(NoClip),
		brush_style : Signal(ctx, BrushStyle) ?? Signals.const(HostBrushStyle),
		scale_bar : Signal(ctx, ScaleBarConfig) ?? Signals.const(NoScaleBar),
		reference : Str ?? "",
		a11y_threshold : U32 ?? 500,
		focus_ring : FocusRingColors ?? HostFocusRing,
		layout : Layout ?? {},
		paint : Paint ?? {},
		input : Input(ctx) ?? {},
		on_mark : [NoHandler, Handle(HandlerOf(ctx, Try(MarkEvent, MarkDecodeError))), Activate(HandlerOf(ctx, Try(MarkEvent, MarkDecodeError)))] ?? NoHandler,
		on_viewport : [NoHandler, Handle(HandlerOf(ctx, Try(ViewportChange, ViewportDecodeError)))] ?? NoHandler,
		on_brush : [NoHandler, Handle(HandlerOf(ctx, Try(BrushEvent, BrushDecodeError)))] ?? NoHandler,
		on_lasso : [NoHandler, Handle(HandlerOf(ctx, Try(LassoEvent, LassoDecodeError)))] ?? NoHandler,
		test_id : Str ?? "",
	}

	## Emit a `prim-canvas` world-space drawing surface whose children are
	## `Advanced.Primitives.layer` elements. Composes directly with `Geometry`.
	canvas : CanvasProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	canvas = |props, layers| Primitive.canvas(
		{
			world: props.world,
			fit: props.fit,
			y_axis: props.y_axis,
			viewport: props.viewport,
			viewport_motion: props.viewport_motion,
			interaction: props.interaction,
			cache: props.cache,
			brush_bounds: props.brush_bounds,
			brush_style: props.brush_style,
			scale_bar: props.scale_bar,
			reference: props.reference,
			a11y_threshold: props.a11y_threshold,
			focus_ring: Signals.const(props.focus_ring),
			layout: Signals.const(props.layout),
			paint: Signals.const(to_prim_paint(props.paint)),
			a11y: Signals.const(resolve_interactive_a11y(props.a11y)),
			input: to_prim_input(props.input),
			on_mark: props.on_mark,
			on_viewport: props.on_viewport,
			on_brush: props.on_brush,
			on_lasso: props.on_lasso,
			extra_attrs: canvas_extra_attrs(props.paint, props.test_id),
		},
		layers,
	)

	# --- Custom Accessibility Announcements ---

	## Live-region politeness for imperative announcements.
	AnnouncementPoliteness : FluentLayout.AnnouncementPoliteness

	## Semantic kind of an imperative announcement.
	AnnouncementKind : FluentLayout.AnnouncementKind

	## Structured payload for a custom control's `a11y-announce` attribute.
	AnnouncementEvent : FluentLayout.AnnouncementEvent

	## Attach an `a11y-announce` live-region attribute to a custom primitive.
	announce_attr : Signal(ctx, AnnouncementEvent) -> Attr(ctx)
	announce_attr = FluentLayout.announce_attr

	# --- Virtual Scroll Viewport, CSS Grid Containers, Sticky & In-Scene DnD ---

	## Visual policy for native Fluent 2 scrollbars on `prim-scroll`.
	ScrollbarMode : Primitive.ScrollbarMode

	## Vertical alignment when jumping to a row index via `scroll_to_index`.
	ScrollAlign : Primitive.ScrollAlign

	## Motion policy for programmatic scroll commands.
	ScrollBehavior : Primitive.ScrollBehavior

	## Discrete window update emitted by `prim-scroll` only when the visible
	## band crosses the overscan hysteresis threshold (0 turns during sub-row scroll).
	ViewportWindowEvent : Primitive.ViewportWindowEvent

	## Field within a `viewport-window` payload that failed to decode.
	ViewportWindowField : Primitive.ViewportWindowField

	## Structured decode error for `viewport-window` wire payloads.
	ViewportWindowError : Primitive.ViewportWindowError

	## Initial configuration for `VirtualViewport.init`.
	VirtualViewportInit := { initial_count : U64 ?? 32 }

	## Opaque virtual viewport state storing the active `Signals.Window` slice
	## and last observed viewport metrics.
	VirtualViewport :: {
		start : U64,
		count : U64,
		total : U64,
		scroll_y : F64,
		view_height : F64,
	}.{

		## Initial viewport before first host measurement (`initial_count` rows
		## mounted at offset 0 so first paint is never blank).
		init : VirtualViewportInit -> VirtualViewport
		init = |{ initial_count }| VirtualViewport.(
			{
				start: 0,
				count: initial_count,
				total: 0,
				scroll_y: 0.0,
				view_height: 0.0,
			},
		)

		## Active window to pass directly to `Signals.table_view` or
		## `Signals.ordered_view` (with `count: Counted("virtual-count")`).
		window : VirtualViewport -> Signals.Window
		window = |VirtualViewport.(state)| { start: state.start, count: state.count }

		## Mounted window start index to pass as `virtual_window_start`.
		window_start : VirtualViewport -> U64
		window_start = |VirtualViewport.(state)| state.start

		## Total row count last reported by the viewport.
		total_rows : VirtualViewport -> U64
		total_rows = |VirtualViewport.(state)| state.total

		## Apply a decoded `ViewportWindowEvent`.
		apply_event : VirtualViewport, ViewportWindowEvent -> VirtualViewport
		apply_event = |VirtualViewport.(_), ev| VirtualViewport.(
			{
				start: ev.start,
				count: ev.count,
				total: ev.total,
				scroll_y: ev.scroll_y,
				view_height: ev.view_height,
			},
		)

		## Structural equality for signal pruning.
		is_eq : VirtualViewport, VirtualViewport -> Bool
		is_eq = |VirtualViewport.(a), VirtualViewport.(b)|
			a.start == b.start
				and a.count == b.count
				and a.total == b.total
				and a.scroll_y == b.scroll_y
				and a.view_height == b.view_height
	}

	## Props for `Advanced.Primitives.virtual_scroll`.
	VirtualScrollProps(ctx) := {
		## Unique target name for `scroll_to_index` / `scroll_to_offset` commands.
		target : Str ?? "",
		axis : ScrollAxis ?? Both,
		scrollbar : ScrollbarMode ?? Gutter,

		## Fixed row height in logical DIPs (`>= 1.0`).
		row_height : Signal(ctx, F32),

		## Current mounted window start (matches the `Signals.Window.start` passed
		## to `Signals.table_view`).
		window_start : Signal(ctx, U64),

		## Rows materialized above and below the visible band (default 6;
		## hysteresis trigger margin = `overscan // 2`).
		overscan : U32 ?? 6,

		## Optional explicit count override when NOT using a counted view
		## (`count: Counted("virtual-count")`) as a direct child. Default
		## `FromCountedChild` lets the counted view write `virtual-count`
		## directly onto this element.
		total_count : [FromCountedChild, ExplicitCount(Signal(ctx, U64))] ?? FromCountedChild,
		layout : Layout ?? { grow: 1.0, min_h: Px(0.0), fill_w: Bool.True },
		paint : Paint ?? {},
		a11y : Signal(ctx, A11y) ?? Signals.const({}),
		on_window : HandlerOf(ctx, Try(ViewportWindowEvent, ViewportWindowError)),
		extra_attrs : List(Attr(ctx)) ?? [],
		test_id : Str ?? "",
	}

	## Mount only the rows in the current window. With `FromCountedChild`,
	## put `Signals.table_view` (with `count: Counted("virtual-count")`)
	## directly inside this viewport. Sticky headers and footers can be siblings.
	virtual_scroll : VirtualScrollProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	virtual_scroll = |props, children| {
		var $attrs = Primitive.static_layout_attrs(props.layout)
		$attrs = $attrs.concat(Primitive.static_paint_attrs(to_prim_paint(props.paint)))
		if props.axis != Y {
			$attrs = $attrs.append(Signals.attr("scroll-axis", Primitive.encode_scroll_axis(props.axis)))
		}
		if props.scrollbar != Overlay {
			$attrs = $attrs.append(Signals.attr("scrollbar-mode", Primitive.encode_scrollbar_mode(props.scrollbar)))
		}
		if !props.target.is_empty() {
			$attrs = $attrs.append(Signals.attr("scroll-target", props.target))
		}
		$attrs = $attrs.append(Signals.attr_s("virtual-row-height", props.row_height.map(|h| h.to_str())))
		$attrs = $attrs.append(Signals.attr_s("virtual-window-start", props.window_start.map(|s| s.to_str())))
		if props.overscan != 6 {
			$attrs = $attrs.append(Signals.attr("virtual-overscan", props.overscan.min(64).to_str()))
		}
		match props.total_count {
			FromCountedChild => {}
			ExplicitCount(sig) => {
				$attrs = $attrs.append(Signals.attr_s("virtual-count", sig.map(|c| c.to_str())))
			}
		}
		$attrs = $attrs.append(Signals.on("viewport-window", props.on_window.from_payload_by(Signals.const({}), |_, p| Primitive.decode_viewport_window(p))))
		$attrs = $attrs.concat(Primitive.a11y_attrs(props.a11y))
		$attrs = $attrs.concat(box_extra_attrs(props.paint.state_inherit, props.test_id))
		$attrs = $attrs.concat(props.extra_attrs)
		Signals.element("prim-scroll", $attrs, children)
	}

	## Name the viewport and a zero-based row. Alignment defaults to `Nearest` and motion to `Instant`.
	ScrollToIndexProps : Primitive.ScrollToIndexProps

	## Bring a row into view in the virtual scroller named by `target`.
	scroll_to_index : ScrollToIndexProps -> Effect.Command
	scroll_to_index = Primitive.scroll_to_index_command

	## Set `x` or `y` to an offset in DIPs. Omitted axes keep their current position.
	ScrollToOffsetProps : Primitive.ScrollToOffsetProps

	## Move the named viewport to an absolute scroll position.
	scroll_to_offset : ScrollToOffsetProps -> Effect.Command
	scroll_to_offset = Primitive.scroll_to_offset_command

	## Supply signed distances in DIPs. Each axis defaults to zero.
	ScrollByDeltaProps : Primitive.ScrollByDeltaProps

	## Move the named viewport relative to its current scroll position.
	scroll_by_delta : ScrollByDeltaProps -> Effect.Command
	scroll_by_delta = Primitive.scroll_by_delta_command

	## Set column and row sizes, gaps and sticky edges. Only `columns` is required.
	GridContainerProps(ctx) := {
		columns : Signal(ctx, List(GridTrack)),
		rows : Signal(ctx, List(GridTrack)) ?? Signals.const([]),
		column_gap : F32 ?? 0.0,
		row_gap : F32 ?? 0.0,
		sticky : StickyEdge ?? NotSticky,
		sticky_inset : Signal(ctx, Insets) ?? Signals.const({}),
		fill_token : Str ?? "",
		border_token : Str ?? "",
		a11y : Signal(ctx, A11y) ?? Signals.const({}),
		extra_attrs : List(Attr(ctx)) ?? [],
		test_id : Str ?? "",
	}

	## Lay out children on a grid. Update the track signals to resize rows or columns.
	grid_container : GridContainerProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	grid_container = |props, children| {
		var $attrs = [
			Signals.attr_presence("layout-grid-tracks", props.columns.map(Primitive.encode_grid_tracks_presence)),
			Signals.attr_presence("layout-grid-row-tracks", props.rows.map(Primitive.encode_grid_tracks_presence)),
		]
		if props.column_gap > 0.0 {
			$attrs = $attrs.append(Signals.attr("layout-col-gap", props.column_gap.to_str()))
		}
		if props.row_gap > 0.0 {
			$attrs = $attrs.append(Signals.attr("layout-row-gap", props.row_gap.to_str()))
		}
		match Primitive.encode_sticky_edge(props.sticky) {
			Absent => {}
			Present(edge) => {
				$attrs = $attrs.append(Signals.attr("layout-sticky", edge))
				$attrs = $attrs.append(Signals.attr_presence("layout-inset", props.sticky_inset.map(optional_insets)))
			}
		}
		if !props.fill_token.is_empty() {
			$attrs = $attrs.append(Signals.attr("fill", props.fill_token))
		}
		if !props.border_token.is_empty() {
			$attrs = $attrs.append(Signals.attr("border-color", props.border_token))
		}
		$attrs = $attrs.concat(Primitive.a11y_attrs(props.a11y))
		$attrs = append_test_id($attrs, props.test_id)
		$attrs = $attrs.concat(props.extra_attrs)
		Signals.element("prim-box", $attrs, children)
	}

	## Placement and sticky pinning for a child inside a `grid_container`.
	GridItemProps(ctx) := {
		col_start : GridLine ?? AutoPlace,
		col_span : U16 ?? 1,
		row_start : GridLine ?? AutoPlace,
		row_span : U16 ?? 1,
		sticky : Signal(ctx, StickyEdge) ?? Signals.const(NotSticky),
		sticky_inset : Signal(ctx, Insets) ?? Signals.const({}),
		fill_token : Str ?? "",
		a11y : Signal(ctx, A11y) ?? Signals.const({}),
		extra_attrs : List(Attr(ctx)) ?? [],
		test_id : Str ?? "",
	}

	## Place a child across grid rows and columns and optionally pin it to an edge.
	grid_item : GridItemProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	grid_item = |props, children| {
		var $attrs = []
		match props.col_start {
			AutoPlace => {}
			Line(n) => {
				if n >= 1 {
					$attrs = $attrs.append(Signals.attr("layout-grid-col-start", n.to_str()))
				}
			}
		}
		if props.col_span > 1 {
			$attrs = $attrs.append(Signals.attr("layout-grid-col-span", props.col_span.to_str()))
		}
		match props.row_start {
			AutoPlace => {}
			Line(n) => {
				if n >= 1 {
					$attrs = $attrs.append(Signals.attr("layout-grid-row-start", n.to_str()))
				}
			}
		}
		if props.row_span > 1 {
			$attrs = $attrs.append(Signals.attr("layout-grid-row-span", props.row_span.to_str()))
		}
		$attrs = $attrs.append(Signals.attr_presence("layout-sticky", props.sticky.map(Primitive.encode_sticky_edge)))
		$attrs = $attrs.append(Signals.attr_presence("layout-inset", props.sticky_inset.map(optional_insets)))
		if !props.fill_token.is_empty() {
			$attrs = $attrs.append(Signals.attr("fill", props.fill_token))
		}
		$attrs = $attrs.concat(Primitive.a11y_attrs(props.a11y))
		$attrs = append_test_id($attrs, props.test_id)
		$attrs = $attrs.concat(props.extra_attrs)
		Signals.element("prim-box", $attrs, children)
	}

	## Props for `Advanced.Primitives.sticky_box` (a sticky-pinned `prim-box`).
	StickyBoxProps(ctx) := {
		sticky : StickyEdge,
		inset : Insets ?? {},
		layout : Layout ?? {},
		paint : Paint ?? {},
		a11y : A11y ?? {},
		extra_attrs : List(Attr(ctx)) ?? [],
		test_id : Str ?? "",
	}

	## Pin a box to an edge of its nearest scrolling ancestor.
	sticky_box : StickyBoxProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	sticky_box = |props, children| {
		base_layout = props.layout
		merged_layout = { ..base_layout, sticky: props.sticky, inset: props.inset }
		Primitive.static_box(
			{
				layout: merged_layout,
				paint: to_prim_paint(props.paint),
				a11y: props.a11y,
				extra_attrs: box_extra_attrs(props.paint.state_inherit, props.test_id).concat(props.extra_attrs),
			},
			children,
		)
	}

	## Movement constraint for the floating drag ghost.
	DragAxis : Primitive.DragAxis

	## Visual representation drawn by `host-scene` while dragging.
	DragGhost : Primitive.DragGhost

	## Discrete drop slot relative to the hovered `drop_zone`.
	DropPlacement : Primitive.DropPlacement

	## Allowed drop placements on a `drop_zone`.
	DropModes : Primitive.DropModes

	## Axis used to split a `drop_zone` into `Before` / `Inside` / `After`.
	DropAxis : Primitive.DropAxis

	## Payload emitted on `drag-start`.
	DragStartEvent : Primitive.DragStartEvent

	## Payload emitted on `drag-over` (discrete — only when target or placement changes).
	DragOverEvent : Primitive.DragOverEvent

	## Payload emitted on `drop`.
	DropEvent : Primitive.DropEvent

	## Payload emitted on `drag-end`.
	DragEndEvent : Primitive.DragEndEvent

	## Structured decode error for drag-and-drop wire payloads.
	DragDropError : Primitive.DragDropError

	## Drag source capability attached to any `prim-box` via `extra_attrs` or `draggable`.
	DragSourceProps(ctx) := {
		key : Signal(ctx, Str),
		channel : Str,
		threshold_dip : F32 ?? 4.0,
		axis : DragAxis ?? BothAxes,
		ghost : DragGhost ?? CloneNode,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		on_drag_start : [Ignore, Handle(HandlerOf(ctx, Try(DragStartEvent, DragDropError)))] ?? Ignore,
		on_drag_end : [Ignore, Handle(HandlerOf(ctx, Try(DragEndEvent, DragDropError)))] ?? Ignore,
	}

	## Drop zone capability attached to any `prim-box` via `extra_attrs` or `drop_zone`.
	DropZoneProps(ctx) := {
		key : Signal(ctx, Str),
		accepts : List(Str),
		modes : DropModes ?? BeforeAfter,
		axis : DropAxis ?? AutoAxis,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		on_drag_over : [Ignore, Handle(HandlerOf(ctx, Try(DragOverEvent, DragDropError)))] ?? Ignore,
		on_drop : HandlerOf(ctx, Try(DropEvent, DragDropError)),
	}

	## Produce `Attr(ctx)` entries to make any primitive box a drag source.
	drag_source_attrs : DragSourceProps(ctx) -> List(Attr(ctx))
	drag_source_attrs = |props| {
		var $attrs = [
			Signals.attr_presence(
				"drag-source",
				{ key: props.key, enabled: props.enabled }.Signals.Signal.map(|{ key, enabled }| if (enabled and !key.is_empty()) Present(key) else Absent),
			),
		]
		if !props.channel.is_empty() and props.channel != "default" {
			$attrs = $attrs.append(Signals.attr("drag-channel", props.channel))
		}
		if props.threshold_dip != 4.0 {
			$attrs = $attrs.append(Signals.attr("drag-threshold", props.threshold_dip.max(0.0).to_str()))
		}
		if props.axis != BothAxes {
			$attrs = $attrs.append(Signals.attr("drag-axis", Primitive.encode_drag_axis(props.axis)))
		}
		if props.ghost != CloneNode {
			$attrs = $attrs.append(Signals.attr("drag-ghost", Primitive.encode_drag_ghost(props.ghost)))
		}
		match props.on_drag_start {
			Ignore => {}
			Handle(handler) => {
				$attrs = $attrs.append(Signals.on("drag-start", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_drag_start(p))))
			}
		}
		match props.on_drag_end {
			Ignore => {}
			Handle(handler) => {
				$attrs = $attrs.append(Signals.on("drag-end", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_drag_end(p))))
			}
		}
		$attrs
	}

	## Produce `Attr(ctx)` entries to make any primitive box a drop zone.
	drop_zone_attrs : DropZoneProps(ctx) -> List(Attr(ctx))
	drop_zone_attrs = |props| {
		var $attrs = [
			Signals.attr_presence(
				"drop-zone",
				{ key: props.key, enabled: props.enabled }.Signals.Signal.map(|{ key, enabled }| if (enabled and !key.is_empty()) Present(key) else Absent),
			),
			Signals.attr("drop-accepts", Str.join_with(props.accepts, ",")),
		]
		if props.modes != BeforeAfter {
			$attrs = $attrs.append(Signals.attr("drop-modes", Primitive.encode_drop_modes(props.modes)))
		}
		if props.axis != AutoAxis {
			$attrs = $attrs.append(Signals.attr("drop-axis", Primitive.encode_drop_axis(props.axis)))
		}
		match props.on_drag_over {
			Ignore => {}
			Handle(handler) => {
				$attrs = $attrs.append(Signals.on("drag-over", handler.from_payload_by(Signals.const({}), |_, p| Primitive.decode_drag_over(p))))
			}
		}
		$attrs = $attrs.append(Signals.on("drop", props.on_drop.from_payload_by(Signals.const({}), |_, p| Primitive.decode_drop(p))))
		$attrs
	}

	## Wrap `children` in a draggable `prim-box`.
	draggable : DragSourceProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	draggable = |props, children| Signals.element("prim-box", AdvancedPrimitives.drag_source_attrs(props), children)

	## Wrap `children` in a `drop-zone` `prim-box`.
	drop_zone : DropZoneProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	drop_zone = |props, children| Signals.element("prim-box", AdvancedPrimitives.drop_zone_attrs(props), children)
}

# --- Private Wire Encoders & Conversion Helpers ---

## Encode a semantic [AdvancedTokens.Token] to its exact `SceneTokens::resolve_rgba`
## `@token` wire name (`host/src/scene/tokens.rs`).
encode_token : AdvancedTokens.Token -> Str
encode_token = |token| match token {
	# Text
	TextPrimary => "@text.primary"
	TextSecondary => "@text.secondary"
	TextTertiary => "@text.tertiary"
	TextDisabled => "@text.disabled"
	TextInverse => "@text.inverse"
	TextAccent => "@text.accent"
	TextAccentSecondary => "@text.accent.secondary"
	TextAccentTertiary => "@text.accent.tertiary"
	TextOnAccent => "@text.on-accent"
	TextOnAccentSecondary => "@text.on-accent.secondary"
	TextOnAccentDisabled => "@text.on-accent.disabled"
	TextCritical => "@text.critical"
	TextSuccess => "@text.success"
	TextWarning => "@text.warning"
	# Control fills
	ControlDefault => "@control.default"
	ControlSecondary => "@control.secondary"
	ControlTertiary => "@control.tertiary"
	ControlDisabled => "@control.disabled"
	ControlInputActive => "@control.input-active"
	ControlSolid => "@control.solid"
	ControlAltSecondary => "@control.alt.secondary"
	ControlAltTertiary => "@control.alt.tertiary"
	ControlAltQuaternary => "@control.alt.quaternary"
	ControlStrongDefault => "@control.strong.default"
	ControlStrongDisabled => "@control.strong.disabled"
	SubtleTransparent => "@subtle.transparent"
	SubtleSecondary => "@subtle.secondary"
	SubtleTertiary => "@subtle.tertiary"
	SubtleDisabled => "@subtle.disabled"
	# Accent & critical controls
	AccentDefault => "@accent.default"
	AccentSecondary => "@accent.secondary"
	AccentTertiary => "@accent.tertiary"
	AccentDisabled => "@accent.disabled"
	AccentSelectedTextBg => "@accent.selected-text-bg"
	CriticalDefault => "@critical.default"
	CriticalSecondary => "@critical.secondary"
	CriticalTertiary => "@critical.tertiary"
	CriticalDisabled => "@critical.disabled"
	CriticalText => "@critical.text"
	CriticalTextSecondary => "@critical.text.secondary"
	# Strokes
	StrokeControlDefault => "@stroke.control.default"
	StrokeControlSecondary => "@stroke.control.secondary"
	StrokeControlBottom => "@stroke.control.bottom"
	StrokeControlDisabled => "@stroke.control.disabled"
	StrokeControlStrong => "@stroke.control.strong"
	StrokeControlStrongDisabled => "@stroke.control.strong.disabled"
	StrokeControlOnAccentDefault => "@stroke.control.on-accent.default"
	StrokeControlOnAccentSecondary => "@stroke.control.on-accent.secondary"
	StrokeCardDefault => "@stroke.card.default"
	StrokeDivider => "@stroke.divider"
	StrokeSurface => "@stroke.surface"
	StrokeSurfaceFlyout => "@stroke.surface.flyout"
	StrokeFocusOuter => "@stroke.focus.outer"
	StrokeFocusInner => "@stroke.focus.inner"
	# Surfaces, cards, and layers
	BgSolid => "@bg.solid"
	BgMicaFallback => "@bg.mica-fallback"
	BgAcrylicFallback => "@bg.acrylic-fallback"
	CardDefault => "@card.default"
	CardSecondary => "@card.secondary"
	CardElevated => "@card.elevated"
	LayerDefault => "@layer.default"
	LayerAlt => "@layer.alt"
	Smoke => "@smoke"
	# Input fields
	FieldRestFill => "@field.rest.fill"
	FieldHoverFill => "@field.hover.fill"
	FieldFocusedFill => "@field.focused.fill"
	FieldDisabledFill => "@field.disabled.fill"
	FieldRestBorder => "@field.rest.border"
	FieldRestBottom => "@field.rest.bottom"
	FieldHoverBorder => "@field.hover.border"
	FieldFocusedBorder => "@field.focused.border"
	FieldFocusedBottom => "@field.focused.bottom"
	FieldDisabledBorder => "@field.disabled.border"
	FieldErrorBorder => "@field.error.border"
	FieldSelection => "@field.selection"
	FieldCaret => "@field.caret"
	FieldPlaceholder => "@field.placeholder"
	# Badges
	BadgeNeutralFill => "@badge.neutral.fill"
	BadgeNeutralBorder => "@badge.neutral.border"
	BadgeNeutralText => "@badge.neutral.text"
	BadgeSecondaryText => "@badge.secondary.text"
	BadgeAccentFill => "@badge.accent.fill"
	BadgeAccentBorder => "@badge.accent.border"
	BadgeAccentText => "@badge.accent.text"
	BadgeSuccessFill => "@badge.success.fill"
	BadgeSuccessBorder => "@badge.success.border"
	BadgeSuccessText => "@badge.success.text"
	BadgeWarningFill => "@badge.warning.fill"
	BadgeWarningBorder => "@badge.warning.border"
	BadgeWarningText => "@badge.warning.text"
	BadgeCriticalFill => "@badge.critical.fill"
	BadgeCriticalBorder => "@badge.critical.border"
	BadgeCriticalText => "@badge.critical.text"
	# InfoBar
	InfoBarInfoFill => "@infobar.info.fill"
	InfoBarInfoBorder => "@infobar.info.border"
	InfoBarInfoIconBg => "@infobar.info.icon-bg"
	InfoBarInfoIconFg => "@infobar.info.icon-fg"
	InfoBarInfoTitle => "@infobar.info.title"
	InfoBarInfoMessage => "@infobar.info.message"
	InfoBarSuccessFill => "@infobar.success.fill"
	InfoBarSuccessBorder => "@infobar.success.border"
	InfoBarSuccessIconBg => "@infobar.success.icon-bg"
	InfoBarSuccessIconFg => "@infobar.success.icon-fg"
	InfoBarSuccessTitle => "@infobar.success.title"
	InfoBarSuccessMessage => "@infobar.success.message"
	InfoBarWarningFill => "@infobar.warning.fill"
	InfoBarWarningBorder => "@infobar.warning.border"
	InfoBarWarningIconBg => "@infobar.warning.icon-bg"
	InfoBarWarningIconFg => "@infobar.warning.icon-fg"
	InfoBarWarningTitle => "@infobar.warning.title"
	InfoBarWarningMessage => "@infobar.warning.message"
	InfoBarErrorFill => "@infobar.error.fill"
	InfoBarErrorBorder => "@infobar.error.border"
	InfoBarErrorIconBg => "@infobar.error.icon-bg"
	InfoBarErrorIconFg => "@infobar.error.icon-fg"
	InfoBarErrorTitle => "@infobar.error.title"
	InfoBarErrorMessage => "@infobar.error.message"
	# Slider
	SliderTrack => "@slider.track"
	SliderTrackHover => "@slider.track.hover"
	SliderFill => "@slider.fill"
	SliderFillHover => "@slider.fill.hover"
	SliderFillPressed => "@slider.fill.pressed"
	SliderThumbFill => "@slider.thumb.fill"
	SliderThumbInner => "@slider.thumb.inner"
	SliderThumbInnerHover => "@slider.thumb.inner.hover"
	SliderThumbInnerPressed => "@slider.thumb.inner.pressed"
	SliderThumbBorder => "@slider.thumb.border"
	SliderDisabledTrack => "@slider.disabled.track"
	SliderDisabledFill => "@slider.disabled.fill"
	# Progress
	ProgressTrack => "@progress.track"
	ProgressBorder => "@progress.border"
	ProgressFill => "@progress.fill"
	# Toggle
	ToggleOffFill => "@toggle.off.fill"
	ToggleOffBorder => "@toggle.off.border"
	ToggleOffKnob => "@toggle.off.knob"
	ToggleOnFill => "@toggle.on.fill"
	ToggleOnKnob => "@toggle.on.knob"
	# Checkbox
	CheckboxUncheckedFill => "@checkbox.unchecked.fill"
	CheckboxUncheckedBorder => "@checkbox.unchecked.border"
	CheckboxCheckedFill => "@checkbox.checked.fill"
	CheckboxCheckedFg => "@checkbox.checked.fg"
	# Tab
	TabText => "@tab.text"
	TabSelectedText => "@tab.selected.text"
	TabSelectedFill => "@tab.selected.fill"
	TabSelectedIndicator => "@tab.selected.indicator"
	TabHoverFill => "@tab.hover.fill"
	TabPressedFill => "@tab.pressed.fill"
	TabTrackFill => "@tab.track.fill"
	TabTrackBorder => "@tab.track.border"
	# Menu, tooltip, and dialog
	MenuFill => "@menu.fill"
	MenuBorder => "@menu.border"
	MenuSeparator => "@menu.separator"
	MenuItemHover => "@menu.item.hover"
	MenuItemPressed => "@menu.item.pressed"
	TooltipFill => "@tooltip.fill"
	TooltipBorder => "@tooltip.border"
	TooltipText => "@tooltip.text"
	DialogFill => "@dialog.fill"
	DialogBorder => "@dialog.border"
	DialogContent => "@dialog.content"
	DialogFooter => "@dialog.footer"
	DialogSeparator => "@dialog.separator"
	# Grid, drag-and-drop, and scrollbars
	GridBg => "@grid.bg"
	GridBorder => "@grid.border"
	GridHeaderBg => "@grid.header.bg"
	GridHeaderText => "@grid.header.text"
	GridHeaderHover => "@grid.header.hover"
	GridHeaderPressed => "@grid.header.pressed"
	GridLine => "@grid.line"
	GridRowBg => "@grid.row.bg"
	GridRowAlt => "@grid.row.alt"
	GridRowHover => "@grid.row.hover"
	GridRowSelected => "@grid.row.selected"
	GridCellSelected => "@grid.cell.selected"
	GridCellFocus => "@grid.cell.focus"
	GridStickyShadow => "@grid.sticky.shadow"
	DndIndicator => "@dnd.indicator"
	DndTargetFill => "@dnd.target.fill"
	DndGhostBorder => "@dnd.ghost.border"
	ScrollThumb => "@scroll.thumb"
	ScrollThumbHover => "@scroll.thumb.hover"
	ScrollThumbPressed => "@scroll.thumb.pressed"
	ScrollTrack => "@scroll.track"
	# Data visualization
	Viz1 => "@viz.1"
	Viz2 => "@viz.2"
	Viz3 => "@viz.3"
	Viz4 => "@viz.4"
	Viz5 => "@viz.5"
	Viz6 => "@viz.6"
	Viz7 => "@viz.7"
	Viz8 => "@viz.8"
	VizSeq1 => "@viz.seq.1"
	VizSeq2 => "@viz.seq.2"
	VizSeq3 => "@viz.seq.3"
	VizSeq4 => "@viz.seq.4"
	VizSeq5 => "@viz.seq.5"
	VizDiv1 => "@viz.div.1"
	VizDiv2 => "@viz.div.2"
	VizDiv3 => "@viz.div.3"
	VizDiv4 => "@viz.div.4"
	VizDiv5 => "@viz.div.5"
	VizPaper => "@viz.paper"
	VizGridline => "@viz.gridline"
	VizAxis => "@viz.axis"
	VizLabel => "@viz.label"
	VizTitle => "@viz.title"
	VizCrosshair => "@viz.crosshair"
	VizPositive => "@viz.positive"
	VizNegative => "@viz.negative"
	VizBrushFill => "@viz.brush.fill"
	VizBrushStroke => "@viz.brush.stroke"
	# Geographic map chrome
	MapWater => "@map.water"
	MapLand => "@map.land"
	MapLandStroke => "@map.land.stroke"
	MapSeparator => "@map.separator"
	MapLabel => "@map.label"
	MapLabelHalo => "@map.label.halo"
	MapSelection => "@map.selection"
	MapScalebarBg => "@map.scalebar.bg"
	MapScalebarInk => "@map.scalebar.ink"
}

## Encode an [AdvancedTokens.TextStyle] to its exact `SceneTokens::resolve_text_style`
## wire name (`host/src/scene/tokens.rs`).
encode_text_style : AdvancedTokens.TextStyle -> Str
encode_text_style = |style| match style {
	Badge => "badge"
	Caption => "caption"
	Body => "body"
	BodyStrong => "body-strong"
	BodyLarge => "body-large"
	Heading => "heading"
	Subtitle => "subtitle"
	Title => "title"
	TitleLarge => "title-large"
	Display => "display"
	Monospace => "monospace"
}

## Encode an [AdvancedTokens.TextTone] to its exact `SceneTokens::resolve_text_tone`
## wire name (`host/src/scene/tokens.rs`).
encode_text_tone : AdvancedTokens.TextTone -> Str
encode_text_tone = |tone| match tone {
	Primary => "primary"
	Secondary => "secondary"
	Tertiary => "tertiary"
	Disabled => "disabled"
	Accent => "accent"
	Critical => "critical"
	Success => "success"
	Warning => "warning"
	OnAccent => "on-accent"
}

## Encode an [AdvancedTokens.TransitionProp] to its exact `TransitionProp::parse`
## wire name (`host/crates/host-scene/src/transition.rs`).
encode_transition_prop : AdvancedTokens.TransitionProp -> Str
encode_transition_prop = |prop| match prop {
	Fill => "fill"
	BorderColor => "border-color"
	Color => "color"
	Opacity => "opacity"
	Scale => "scale"
	Radius => "radius"
	BorderWidth => "border-width"
	Transform => "transform"
	Viewport => "viewport"
}

encode_solid_brush : AdvancedPrimitives.SolidBrush -> Str
encode_solid_brush = |brush| match brush {
	Unset => ""
	Color(c) => SystemFacts.format_rgba(c)
	Token(tok) => encode_token(tok)
}

to_prim_transition : AdvancedTokens.Transition -> Primitive.Transition
to_prim_transition = |t| Primitive.Transition.{
	prop: encode_transition_prop(t.prop),
	duration_ms: t.duration_ms,
	ease: t.ease,
	repeat: t.repeat,
}

to_prim_paint : AdvancedPrimitives.Paint -> Primitive.Paint
to_prim_paint = |p| {
	(fill, gradient, fill_token) = match p.fill {
		Transparent => (NoFill, NoGradient, "")
		Color(c) => (Color(c), NoGradient, "")
		Token(tok) => (NoFill, NoGradient, encode_token(tok))
		Gradient(g) => (NoFill, Gradient(g), "")
	}
	(border_color, border_token) = match p.border {
		Unset => (NoBorder, "")
		Color(c) => (Color(c), "")
		Token(tok) => (NoBorder, encode_token(tok))
	}
	Primitive.Paint.{
		fill,
		border_color,
		border_width: p.border_width,
		radius: p.radius,
		opacity: p.opacity,
		scale: p.scale,
		clip: p.overflow == Clip,
		cursor: p.cursor,
		transitions: p.transitions.map(to_prim_transition),
		transform: p.transform,
		gradient,
		fill_token,
		border_token,
		hover_fill: encode_solid_brush(p.states.hover_fill),
		pressed_fill: encode_solid_brush(p.states.pressed_fill),
		disabled_fill: encode_solid_brush(p.states.disabled_fill),
		focus_fill: encode_solid_brush(p.states.focus_fill),
		hover_border: encode_solid_brush(p.states.hover_border),
		pressed_border: encode_solid_brush(p.states.pressed_border),
		disabled_border: encode_solid_brush(p.states.disabled_border),
		focus_border: encode_solid_brush(p.states.focus_border),
		hover_color: encode_solid_brush(p.states.hover_color),
		pressed_color: encode_solid_brush(p.states.pressed_color),
		disabled_color: encode_solid_brush(p.states.disabled_color),
		focus_color: encode_solid_brush(p.states.focus_color),
	}
}

default_prim_font_family : Str
default_prim_font_family = "Segoe UI Variable Text"

default_prim_text_color : SystemFacts.Rgba
default_prim_text_color = SystemFacts.rgb(0x1A, 0x1A, 0x1A)

to_prim_text_paint : AdvancedPrimitives.TextPaint -> Primitive.TextPaint
to_prim_text_paint = |s| {
	font_family = match s.font_family {
		PresetFont => default_prim_font_family
		FontFamily(name) => name
	}
	font_size = match s.font_size {
		PresetSize => 14.0
		FontSize(sz) => sz
	}
	font_weight = match s.font_weight {
		PresetWeight => 400
		FontWeight(w) => w
	}
	(text_tone, color_token, color) = match s.color {
		Tone(tone) => (encode_text_tone(tone), "", default_prim_text_color)
		Token(tok) => ("", encode_token(tok), default_prim_text_color)
		Color(c) => ("", "", c)
	}
	Primitive.TextPaint.{
		font_family,
		font_size,
		font_weight,
		color,
		align: s.align,
		wrap: s.wrap,
		line_height: s.line_height,
		slant: s.slant,
		numerals: s.numerals,
		text_style: encode_text_style(s.style),
		text_tone,
		color_token,
		hover_color: encode_solid_brush(s.states.hover),
		pressed_color: encode_solid_brush(s.states.pressed),
		disabled_color: encode_solid_brush(s.states.disabled),
		focus_color: encode_solid_brush(s.states.focus),
	}
}

to_prim_shape_paint : AdvancedPrimitives.ShapePaint -> Primitive.ShapePaint
to_prim_shape_paint = |s| {
	(fill, fill_token) = match s.fill {
		Unset => (NoFill, "")
		Color(c) => (Color(c), "")
		Token(tok) => (NoFill, encode_token(tok))
	}
	(stroke_color, stroke_token) = match s.stroke {
		Unset => (NoStroke, "")
		Color(c) => (Color(c), "")
		Token(tok) => (NoStroke, encode_token(tok))
	}
	Primitive.ShapePaint.{
		kind: s.kind,
		fill,
		stroke_color,
		stroke_width: s.stroke_width,
		stroke_join: s.stroke_join,
		stroke_cap: s.stroke_cap,
		dash: s.dash,
		dash_offset: s.dash_offset,
		fill_rule: s.fill_rule,
		stroke_scaling: s.stroke_scaling,
		opacity: s.opacity,
		scale: s.scale,
		cursor: s.cursor,
		transitions: s.transitions.map(to_prim_transition),
		transform: s.transform,
		fill_token,
		stroke_token,
		hover_fill: encode_solid_brush(s.states.hover_fill),
		pressed_fill: encode_solid_brush(s.states.pressed_fill),
		disabled_fill: encode_solid_brush(s.states.disabled_fill),
		focus_fill: encode_solid_brush(s.states.focus_fill),
	}
}

to_prim_text_edit_style : AdvancedPrimitives.TextEditStyle -> Primitive.TextEditStyle
to_prim_text_edit_style = |s| {
	font_family = match s.font_family {
		PresetFont => default_prim_font_family
		FontFamily(name) => name
	}
	(color, color_token) = match s.color {
		Unset => (SystemFacts.rgb(0xFF, 0xFF, 0xFF), "")
		Color(c) => (c, "")
		Token(tok) => (default_prim_text_color, encode_token(tok))
	}
	(placeholder_color, placeholder_color_token) = match s.placeholder_color {
		Unset => (SystemFacts.rgba(0xFF, 0xFF, 0xFF, 138), "")
		Color(c) => (c, "")
		Token(tok) => (SystemFacts.rgb(0x66, 0x66, 0x66), encode_token(tok))
	}
	(selection_color, selection_color_token) = match s.selection_color {
		Unset => (SystemFacts.rgba(96, 205, 255, 110), "")
		Color(c) => (c, "")
		Token(tok) => (SystemFacts.rgba(0x00, 0x67, 0xC0, 96), encode_token(tok))
	}
	(caret_color, caret_color_token) = match s.caret_color {
		Unset => (SystemFacts.rgb(0xFF, 0xFF, 0xFF), "")
		Color(c) => (c, "")
		Token(tok) => (default_prim_text_color, encode_token(tok))
	}
	Primitive.TextEditStyle.{
		font_family,
		font_size: s.font_size,
		color,
		placeholder_color,
		selection_color,
		caret_color,
		text_align: s.text_align,
		numerals: s.numerals,
		color_token,
		placeholder_color_token,
		selection_color_token,
		caret_color_token,
	}
}

resolve_interactive_a11y : AdvancedPrimitives.InteractiveA11y -> Primitive.A11y
resolve_interactive_a11y = |a11y| match a11y {
	Decorative => Primitive.A11y.{ hidden: Bool.True }
	Described(desc) => desc
}

to_prim_input : AdvancedPrimitives.Input(ctx) -> Primitive.Input(ctx)
to_prim_input = |input| {
	focusable = match input.focusable {
		NotFocusable => Signals.const(Bool.False)
		Focusable => Signals.const(Bool.True)
		FocusableS(sig) => sig
	}
	Primitive.Input.{
		focusable,
		capture_pointer: input.capture_pointer,
		pick: input.pick,
		wheel_policy: input.wheel_policy,
		on_click: input.on_click,
		on_pointer_down: input.on_pointer_down,
		on_pointer_move: input.on_pointer_move,
		on_pointer_up: input.on_pointer_up,
		on_hover_change: input.on_hover_change,
		on_focus_change: input.on_focus_change,
		on_key_down: input.on_key_down,
		on_key_up: input.on_key_up,
		on_wheel: input.on_wheel,
		on_a11y_action: input.on_a11y_action,
	}
}

append_state_inherit : List(Attr(ctx)), AdvancedPrimitives.StateInherit -> List(Attr(ctx))
append_state_inherit = |attrs, inherit| match inherit {
	Auto => attrs
	InheritParent => attrs.append(Signals.attr("state-inherit", "parent"))
	OwnState => attrs.append(Signals.attr("state-inherit", "none"))
}

append_test_id : List(Attr(ctx)), Str -> List(Attr(ctx))
append_test_id = |attrs, id| if (id.is_empty()) attrs else attrs.append(Signals.test_id(id))

box_extra_attrs : AdvancedPrimitives.StateInherit, Str -> List(Attr(ctx))
box_extra_attrs = |inherit, test_id| append_test_id(append_state_inherit([], inherit), test_id)

text_extra_attrs : AdvancedPrimitives.TextPaint, Str -> List(Attr(ctx))
text_extra_attrs = |s, test_id| {
	var $out = []
	match s.font_asset {
		SystemFont => {}
		PackagedFont(asset) => if !asset.is_empty() {
			$out = $out.append(Signals.attr("font-asset", asset))
		}
	}
	# `Primitive.static_text` omits `font-family`/`font-size`/`font-weight`
	# when they equal its defaults; emit explicitly if the caller overrode a
	# non-Body typography preset back to those values.
	match s.font_family {
		FontFamily(name) if name == default_prim_font_family => {
			$out = $out.append(Signals.attr("font-family", name))
		}
		_ => {}
	}
	match s.font_size {
		FontSize(sz) if sz == 14.0 => {
			$out = $out.append(Signals.attr("font-size", "14"))
		}
		_ => {}
	}
	match s.font_weight {
		FontWeight(w) if w == 400 => {
			$out = $out.append(Signals.attr("font-weight", "400"))
		}
		_ => {}
	}
	$out = append_state_inherit($out, s.state_inherit)
	append_test_id($out, test_id)
}

image_extra_attrs : AdvancedPrimitives.ImageSource(ctx), AdvancedPrimitives.StateInherit, Str -> List(Attr(ctx))
image_extra_attrs = |source, inherit, test_id| {
	var $out = match source {
		Unbound => []
		Asset(path) => if (path.is_empty()) [] else [Signals.attr("asset", path)]
		AssetS(sig) => [Signals.attr_s("asset", sig)]
	}
	$out = append_state_inherit($out, inherit)
	append_test_id($out, test_id)
}

text_edit_extra_attrs : AdvancedPrimitives.TextEditStyle, Str -> List(Attr(ctx))
text_edit_extra_attrs = |s, test_id| {
	var $out = []
	match s.font_family {
		FontFamily(name) if name == default_prim_font_family => {
			$out = $out.append(Signals.attr("font-family", name))
		}
		_ => {}
	}
	append_test_id($out, test_id)
}

append_solid_attr : List(Attr(ctx)), Signals.AttrName, AdvancedPrimitives.SolidBrush -> List(Attr(ctx))
append_solid_attr = |attrs, name, brush| {
	encoded = encode_solid_brush(brush)
	if (encoded.is_empty()) attrs else attrs.append(Signals.attr(name, encoded))
}

canvas_extra_attrs : AdvancedPrimitives.Paint, Str -> List(Attr(ctx))
canvas_extra_attrs = |paint, test_id| {
	var $out = box_extra_attrs(paint.state_inherit, test_id)
	$out = append_solid_attr($out, "hover-fill", paint.states.hover_fill)
	$out = append_solid_attr($out, "pressed-fill", paint.states.pressed_fill)
	$out = append_solid_attr($out, "disabled-fill", paint.states.disabled_fill)
	$out = append_solid_attr($out, "focus-fill", paint.states.focus_fill)
	$out = append_solid_attr($out, "hover-border-color", paint.states.hover_border)
	$out = append_solid_attr($out, "pressed-border-color", paint.states.pressed_border)
	$out = append_solid_attr($out, "disabled-border-color", paint.states.disabled_border)
	$out = append_solid_attr($out, "focus-border-color", paint.states.focus_border)
	$out = append_solid_attr($out, "hover-color", paint.states.hover_color)
	$out = append_solid_attr($out, "pressed-color", paint.states.pressed_color)
	$out = append_solid_attr($out, "disabled-color", paint.states.disabled_color)
	append_solid_attr($out, "focus-color", paint.states.focus_color)
}

optional_insets : Primitive.Insets -> [Absent, Present(Str)]
optional_insets = |ins|
	if (ins.top == Auto and ins.right == Auto and ins.bottom == Auto and ins.left == Auto) Absent else Present(Primitive.encode_insets(ins))

# --- Tests ---

mount_wire_bytes : (() -> Elem(Signals.Root)) -> List(U8)
mount_wire_bytes = |view| {
	(_, commands, _) = (EngineHost.driver(EngineHost.program_raw({ max_inflight: 0 }, |_| view())).init)([])
	commands
}

## Every Text, Control, Accent, Critical, Stroke, and Surface Token encodes to the exact SceneTokens wire name in host/src/scene/tokens.rs.
expect {
	pairs : List((AdvancedTokens.Token, Str))
	pairs = [
		# Text (14)
		(TextPrimary, "@text.primary"),
		(TextSecondary, "@text.secondary"),
		(TextTertiary, "@text.tertiary"),
		(TextDisabled, "@text.disabled"),
		(TextInverse, "@text.inverse"),
		(TextAccent, "@text.accent"),
		(TextAccentSecondary, "@text.accent.secondary"),
		(TextAccentTertiary, "@text.accent.tertiary"),
		(TextOnAccent, "@text.on-accent"),
		(TextOnAccentSecondary, "@text.on-accent.secondary"),
		(TextOnAccentDisabled, "@text.on-accent.disabled"),
		(TextCritical, "@text.critical"),
		(TextSuccess, "@text.success"),
		(TextWarning, "@text.warning"),
		# Control fills (15)
		(ControlDefault, "@control.default"),
		(ControlSecondary, "@control.secondary"),
		(ControlTertiary, "@control.tertiary"),
		(ControlDisabled, "@control.disabled"),
		(ControlInputActive, "@control.input-active"),
		(ControlSolid, "@control.solid"),
		(ControlAltSecondary, "@control.alt.secondary"),
		(ControlAltTertiary, "@control.alt.tertiary"),
		(ControlAltQuaternary, "@control.alt.quaternary"),
		(ControlStrongDefault, "@control.strong.default"),
		(ControlStrongDisabled, "@control.strong.disabled"),
		(SubtleTransparent, "@subtle.transparent"),
		(SubtleSecondary, "@subtle.secondary"),
		(SubtleTertiary, "@subtle.tertiary"),
		(SubtleDisabled, "@subtle.disabled"),
		# Accent & critical controls (11)
		(AccentDefault, "@accent.default"),
		(AccentSecondary, "@accent.secondary"),
		(AccentTertiary, "@accent.tertiary"),
		(AccentDisabled, "@accent.disabled"),
		(AccentSelectedTextBg, "@accent.selected-text-bg"),
		(CriticalDefault, "@critical.default"),
		(CriticalSecondary, "@critical.secondary"),
		(CriticalTertiary, "@critical.tertiary"),
		(CriticalDisabled, "@critical.disabled"),
		(CriticalText, "@critical.text"),
		(CriticalTextSecondary, "@critical.text.secondary"),
		# Strokes (14)
		(StrokeControlDefault, "@stroke.control.default"),
		(StrokeControlSecondary, "@stroke.control.secondary"),
		(StrokeControlBottom, "@stroke.control.bottom"),
		(StrokeControlDisabled, "@stroke.control.disabled"),
		(StrokeControlStrong, "@stroke.control.strong"),
		(StrokeControlStrongDisabled, "@stroke.control.strong.disabled"),
		(StrokeControlOnAccentDefault, "@stroke.control.on-accent.default"),
		(StrokeControlOnAccentSecondary, "@stroke.control.on-accent.secondary"),
		(StrokeCardDefault, "@stroke.card.default"),
		(StrokeDivider, "@stroke.divider"),
		(StrokeSurface, "@stroke.surface"),
		(StrokeSurfaceFlyout, "@stroke.surface.flyout"),
		(StrokeFocusOuter, "@stroke.focus.outer"),
		(StrokeFocusInner, "@stroke.focus.inner"),
		# Surfaces, cards, and layers (9)
		(BgSolid, "@bg.solid"),
		(BgMicaFallback, "@bg.mica-fallback"),
		(BgAcrylicFallback, "@bg.acrylic-fallback"),
		(CardDefault, "@card.default"),
		(CardSecondary, "@card.secondary"),
		(CardElevated, "@card.elevated"),
		(LayerDefault, "@layer.default"),
		(LayerAlt, "@layer.alt"),
		(Smoke, "@smoke"),
	]
	pairs.len() == 63 and pairs.all(|(token, expected)| encode_token(token) == expected)
}

## Every Field, Badge, InfoBar, Slider, Progress, Toggle, Checkbox, Tab, Menu, Tooltip, and Dialog Token encodes to the exact SceneTokens wire name in host/src/scene/tokens.rs.
expect {
	pairs : List((AdvancedTokens.Token, Str))
	pairs = [
		# Input fields (14)
		(FieldRestFill, "@field.rest.fill"),
		(FieldHoverFill, "@field.hover.fill"),
		(FieldFocusedFill, "@field.focused.fill"),
		(FieldDisabledFill, "@field.disabled.fill"),
		(FieldRestBorder, "@field.rest.border"),
		(FieldRestBottom, "@field.rest.bottom"),
		(FieldHoverBorder, "@field.hover.border"),
		(FieldFocusedBorder, "@field.focused.border"),
		(FieldFocusedBottom, "@field.focused.bottom"),
		(FieldDisabledBorder, "@field.disabled.border"),
		(FieldErrorBorder, "@field.error.border"),
		(FieldSelection, "@field.selection"),
		(FieldCaret, "@field.caret"),
		(FieldPlaceholder, "@field.placeholder"),
		# Badges (16)
		(BadgeNeutralFill, "@badge.neutral.fill"),
		(BadgeNeutralBorder, "@badge.neutral.border"),
		(BadgeNeutralText, "@badge.neutral.text"),
		(BadgeSecondaryText, "@badge.secondary.text"),
		(BadgeAccentFill, "@badge.accent.fill"),
		(BadgeAccentBorder, "@badge.accent.border"),
		(BadgeAccentText, "@badge.accent.text"),
		(BadgeSuccessFill, "@badge.success.fill"),
		(BadgeSuccessBorder, "@badge.success.border"),
		(BadgeSuccessText, "@badge.success.text"),
		(BadgeWarningFill, "@badge.warning.fill"),
		(BadgeWarningBorder, "@badge.warning.border"),
		(BadgeWarningText, "@badge.warning.text"),
		(BadgeCriticalFill, "@badge.critical.fill"),
		(BadgeCriticalBorder, "@badge.critical.border"),
		(BadgeCriticalText, "@badge.critical.text"),
		# InfoBar (24)
		(InfoBarInfoFill, "@infobar.info.fill"),
		(InfoBarInfoBorder, "@infobar.info.border"),
		(InfoBarInfoIconBg, "@infobar.info.icon-bg"),
		(InfoBarInfoIconFg, "@infobar.info.icon-fg"),
		(InfoBarInfoTitle, "@infobar.info.title"),
		(InfoBarInfoMessage, "@infobar.info.message"),
		(InfoBarSuccessFill, "@infobar.success.fill"),
		(InfoBarSuccessBorder, "@infobar.success.border"),
		(InfoBarSuccessIconBg, "@infobar.success.icon-bg"),
		(InfoBarSuccessIconFg, "@infobar.success.icon-fg"),
		(InfoBarSuccessTitle, "@infobar.success.title"),
		(InfoBarSuccessMessage, "@infobar.success.message"),
		(InfoBarWarningFill, "@infobar.warning.fill"),
		(InfoBarWarningBorder, "@infobar.warning.border"),
		(InfoBarWarningIconBg, "@infobar.warning.icon-bg"),
		(InfoBarWarningIconFg, "@infobar.warning.icon-fg"),
		(InfoBarWarningTitle, "@infobar.warning.title"),
		(InfoBarWarningMessage, "@infobar.warning.message"),
		(InfoBarErrorFill, "@infobar.error.fill"),
		(InfoBarErrorBorder, "@infobar.error.border"),
		(InfoBarErrorIconBg, "@infobar.error.icon-bg"),
		(InfoBarErrorIconFg, "@infobar.error.icon-fg"),
		(InfoBarErrorTitle, "@infobar.error.title"),
		(InfoBarErrorMessage, "@infobar.error.message"),
		# Slider (12)
		(SliderTrack, "@slider.track"),
		(SliderTrackHover, "@slider.track.hover"),
		(SliderFill, "@slider.fill"),
		(SliderFillHover, "@slider.fill.hover"),
		(SliderFillPressed, "@slider.fill.pressed"),
		(SliderThumbFill, "@slider.thumb.fill"),
		(SliderThumbInner, "@slider.thumb.inner"),
		(SliderThumbInnerHover, "@slider.thumb.inner.hover"),
		(SliderThumbInnerPressed, "@slider.thumb.inner.pressed"),
		(SliderThumbBorder, "@slider.thumb.border"),
		(SliderDisabledTrack, "@slider.disabled.track"),
		(SliderDisabledFill, "@slider.disabled.fill"),
		# Progress (3)
		(ProgressTrack, "@progress.track"),
		(ProgressBorder, "@progress.border"),
		(ProgressFill, "@progress.fill"),
		# Toggle (5)
		(ToggleOffFill, "@toggle.off.fill"),
		(ToggleOffBorder, "@toggle.off.border"),
		(ToggleOffKnob, "@toggle.off.knob"),
		(ToggleOnFill, "@toggle.on.fill"),
		(ToggleOnKnob, "@toggle.on.knob"),
		# Checkbox (4)
		(CheckboxUncheckedFill, "@checkbox.unchecked.fill"),
		(CheckboxUncheckedBorder, "@checkbox.unchecked.border"),
		(CheckboxCheckedFill, "@checkbox.checked.fill"),
		(CheckboxCheckedFg, "@checkbox.checked.fg"),
		# Tab (8)
		(TabText, "@tab.text"),
		(TabSelectedText, "@tab.selected.text"),
		(TabSelectedFill, "@tab.selected.fill"),
		(TabSelectedIndicator, "@tab.selected.indicator"),
		(TabHoverFill, "@tab.hover.fill"),
		(TabPressedFill, "@tab.pressed.fill"),
		(TabTrackFill, "@tab.track.fill"),
		(TabTrackBorder, "@tab.track.border"),
		# Menu, tooltip, and dialog (13)
		(MenuFill, "@menu.fill"),
		(MenuBorder, "@menu.border"),
		(MenuSeparator, "@menu.separator"),
		(MenuItemHover, "@menu.item.hover"),
		(MenuItemPressed, "@menu.item.pressed"),
		(TooltipFill, "@tooltip.fill"),
		(TooltipBorder, "@tooltip.border"),
		(TooltipText, "@tooltip.text"),
		(DialogFill, "@dialog.fill"),
		(DialogBorder, "@dialog.border"),
		(DialogContent, "@dialog.content"),
		(DialogFooter, "@dialog.footer"),
		(DialogSeparator, "@dialog.separator"),
	]
	pairs.len() == 99 and pairs.all(|(token, expected)| encode_token(token) == expected)
}

## Every 0.4.0 grid, drag-and-drop, scrollbar, data-viz, and map token encodes to its exact SceneTokens wire name.
expect {
	pairs : List((AdvancedTokens.Token, Str))
	pairs = [
		(GridBg, "@grid.bg"),
		(GridBorder, "@grid.border"),
		(GridHeaderBg, "@grid.header.bg"),
		(GridHeaderText, "@grid.header.text"),
		(GridHeaderHover, "@grid.header.hover"),
		(GridHeaderPressed, "@grid.header.pressed"),
		(GridLine, "@grid.line"),
		(GridRowBg, "@grid.row.bg"),
		(GridRowAlt, "@grid.row.alt"),
		(GridRowHover, "@grid.row.hover"),
		(GridRowSelected, "@grid.row.selected"),
		(GridCellSelected, "@grid.cell.selected"),
		(GridCellFocus, "@grid.cell.focus"),
		(GridStickyShadow, "@grid.sticky.shadow"),
		(DndIndicator, "@dnd.indicator"),
		(DndTargetFill, "@dnd.target.fill"),
		(DndGhostBorder, "@dnd.ghost.border"),
		(ScrollThumb, "@scroll.thumb"),
		(ScrollThumbHover, "@scroll.thumb.hover"),
		(ScrollThumbPressed, "@scroll.thumb.pressed"),
		(ScrollTrack, "@scroll.track"),
		(Viz1, "@viz.1"),
		(Viz2, "@viz.2"),
		(Viz3, "@viz.3"),
		(Viz4, "@viz.4"),
		(Viz5, "@viz.5"),
		(Viz6, "@viz.6"),
		(Viz7, "@viz.7"),
		(Viz8, "@viz.8"),
		(VizSeq1, "@viz.seq.1"),
		(VizSeq2, "@viz.seq.2"),
		(VizSeq3, "@viz.seq.3"),
		(VizSeq4, "@viz.seq.4"),
		(VizSeq5, "@viz.seq.5"),
		(VizDiv1, "@viz.div.1"),
		(VizDiv2, "@viz.div.2"),
		(VizDiv3, "@viz.div.3"),
		(VizDiv4, "@viz.div.4"),
		(VizDiv5, "@viz.div.5"),
		(VizPaper, "@viz.paper"),
		(VizGridline, "@viz.gridline"),
		(VizAxis, "@viz.axis"),
		(VizLabel, "@viz.label"),
		(VizTitle, "@viz.title"),
		(VizCrosshair, "@viz.crosshair"),
		(VizPositive, "@viz.positive"),
		(VizNegative, "@viz.negative"),
		(VizBrushFill, "@viz.brush.fill"),
		(VizBrushStroke, "@viz.brush.stroke"),
		(MapWater, "@map.water"),
		(MapLand, "@map.land"),
		(MapLandStroke, "@map.land.stroke"),
		(MapSeparator, "@map.separator"),
		(MapLabel, "@map.label"),
		(MapLabelHalo, "@map.label.halo"),
		(MapSelection, "@map.selection"),
		(MapScalebarBg, "@map.scalebar.bg"),
		(MapScalebarInk, "@map.scalebar.ink"),
	]
	pairs.len() == 58 and pairs.all(|(token, expected)| encode_token(token) == expected)
}

## Every TextStyle preset encodes to the exact SceneTokens::resolve_text_style wire name.
expect {
	pairs : List((AdvancedTokens.TextStyle, Str))
	pairs = [
		(Badge, "badge"),
		(Caption, "caption"),
		(Body, "body"),
		(BodyStrong, "body-strong"),
		(BodyLarge, "body-large"),
		(Heading, "heading"),
		(Subtitle, "subtitle"),
		(Title, "title"),
		(TitleLarge, "title-large"),
		(Display, "display"),
		(Monospace, "monospace"),
	]
	pairs.len() == 11 and pairs.all(|(style, expected)| encode_text_style(style) == expected)
}

## Every TextTone encodes to the exact SceneTokens::resolve_text_tone wire name.
expect {
	pairs : List((AdvancedTokens.TextTone, Str))
	pairs = [
		(Primary, "primary"),
		(Secondary, "secondary"),
		(Tertiary, "tertiary"),
		(Disabled, "disabled"),
		(Accent, "accent"),
		(Critical, "critical"),
		(Success, "success"),
		(Warning, "warning"),
		(OnAccent, "on-accent"),
	]
	pairs.len() == 9 and pairs.all(|(tone, expected)| encode_text_tone(tone) == expected)
}

## Every TransitionProp encodes to the exact host-scene TransitionProp::parse wire name.
expect {
	pairs : List((AdvancedTokens.TransitionProp, Str))
	pairs = [
		(Fill, "fill"),
		(BorderColor, "border-color"),
		(Color, "color"),
		(Opacity, "opacity"),
		(Scale, "scale"),
		(Radius, "radius"),
		(BorderWidth, "border-width"),
		(Transform, "transform"),
		(Viewport, "viewport"),
	]
	pairs.len() == 9 and pairs.all(|(prop, expected)| encode_transition_prop(prop) == expected)
}

## Default AdvancedPrimitives.box emits a bare zero-hole prim-box, while tokenized Paint, StatePaint, and Transitions encode cleanly.
expect {
	default_box = mount_wire_bytes(|| AdvancedPrimitives.box({}, []))
	bare_box = mount_wire_bytes(|| Signals.element("prim-box", [], []))

	styled_box = mount_wire_bytes(
		|| AdvancedPrimitives.box(
			{
				layout: { dir: Row, gap: 8.0, pad: AdvancedPrimitives.edges_xy(12.0, 6.0) },
				paint: {
					fill: Token(CardDefault),
					border: Token(StrokeCardDefault),
					border_width: Uniform(1.0),
					radius: 6.0,
					overflow: Clip,
					transitions: [AdvancedTokens.Transition.{ prop: Fill, duration_ms: 83, ease: EaseOut }],
					states: {
						hover_fill: Token(ControlSecondary),
						pressed_fill: Token(ControlTertiary),
						disabled_fill: Token(ControlDisabled),
						focus_border: Token(StrokeFocusOuter),
					},
					state_inherit: InheritParent,
				},
				test_id: "card-1",
			},
			[],
		),
	)
	expected_styled = mount_wire_bytes(
		|| Signals.element(
			"prim-box",
			[
				Signals.attr("layout-dir", "row"),
				Signals.attr("layout-gap", "8"),
				Signals.attr("layout-pad", "6,12,6,12"),
				Signals.attr("fill", "@card.default"),
				Signals.attr("border-color", "@stroke.card.default"),
				Signals.attr("border-width", "1"),
				Signals.attr("radius", "6"),
				Signals.attr("clip", "true"),
				Signals.attr("transition", "fill:83:ease-out"),
				Signals.attr("hover-fill", "@control.secondary"),
				Signals.attr("pressed-fill", "@control.tertiary"),
				Signals.attr("disabled-fill", "@control.disabled"),
				Signals.attr("focus-border-color", "@stroke.focus.outer"),
				Signals.attr("state-inherit", "parent"),
				Signals.test_id("card-1"),
			],
			[],
		),
	)

	default_box == bare_box and styled_box == expected_styled
}

## PaintBrush supports Transparent, Color, Token, and Gradient fills on AdvancedPrimitives.box.
expect {
	grad = Linear({
		angle_deg: 90.0,
		stops: [
			Primitive.color_stop(AdvancedTokens.rgb(0x00, 0x78, 0xD4), 0.0),
			Primitive.color_stop(AdvancedTokens.rgba(0x00, 0x78, 0xD4, 0x00), 1.0),
		],
	})
	grad_box = mount_wire_bytes(|| AdvancedPrimitives.box({ paint: { fill: Gradient(grad) } }, []))
	expected_grad = mount_wire_bytes(
		|| Signals.element("prim-box", [Signals.attr("fill", "linear(90,#0078D4FF@0,#0078D400@1)")], []),
	)
	color_box = mount_wire_bytes(|| AdvancedPrimitives.box({ paint: { fill: Color(AdvancedTokens.rgb(0x10, 0x20, 0x30)) } }, []))
	expected_color = mount_wire_bytes(
		|| Signals.element("prim-box", [Signals.attr("fill", "#102030FF")], []),
	)
	grad_box == expected_grad and color_box == expected_color
}

## Interactive primitives encode Decorative as a11y-hidden and Described with full UIA roles and names.
expect {
	deco_box = mount_wire_bytes(|| AdvancedPrimitives.interactive_box({ a11y: Decorative }, []))
	expected_deco = mount_wire_bytes(
		|| Signals.element("prim-box", [Signals.attr("a11y-hidden", "true")], []),
	)

	described_box = mount_wire_bytes(
		|| AdvancedPrimitives.interactive_box(
			{
				a11y: Described({ role: Role(Button), name: "Zoom in" }),
				input: { focusable: Focusable },
			},
			[],
		),
	)
	expected_described = mount_wire_bytes(
		|| Signals.element(
			"prim-box",
			[
				Signals.attr("a11y-role", "button"),
				Signals.attr("a11y-name", "Zoom in"),
				Signals.attr("focusable", "true"),
			],
			[],
		),
	)

	deco_box == expected_deco and described_box == expected_described
}

## AdvancedPrimitives.text_literal defaults to host-resolved Body typography and Primary tone, and supports Token, Color, and FontAsset overrides.
expect {
	default_txt = mount_wire_bytes(|| AdvancedPrimitives.text_literal("Hello", {}))
	expected_default = mount_wire_bytes(
		|| Signals.element(
			"prim-text",
			[Signals.attr("text-style", "body"), Signals.attr("text-tone", "primary")],
			[Signals.text("Hello")],
		),
	)

	custom_txt = mount_wire_bytes(
		|| AdvancedPrimitives.text_literal(
			"42.00",
			{
				style: {
					style: Title,
					color: Token(TextAccent),
					font_asset: PackagedFont("asset-ref:mono.ttf"),
					font_size: FontSize(14.0),
					font_weight: FontWeight(400),
					slant: Italic,
					numerals: Tabular,
					states: { hover: Token(TextAccentSecondary) },
					state_inherit: InheritParent,
				},
			},
		),
	)
	expected_custom = mount_wire_bytes(
		|| Signals.element(
			"prim-text",
			[
				Signals.attr("text-style", "title"),
				Signals.attr("color", "@text.accent"),
				Signals.attr("text-italic", "true"),
				Signals.attr("text-tabular", "true"),
				Signals.attr("hover-color", "@text.accent.secondary"),
				Signals.attr("font-asset", "asset-ref:mono.ttf"),
				Signals.attr("font-size", "14"),
				Signals.attr("font-weight", "400"),
				Signals.attr("state-inherit", "parent"),
			],
			[Signals.text("42.00")],
		),
	)

	default_txt == expected_default and custom_txt == expected_custom
}

## AdvancedPrimitives.shape, AdvancedPrimitives.image, AdvancedPrimitives.scroll, and AdvancedPrimitives.text_edit encode typed tokens, states, loop transitions, and required a11y cleanly.
expect {
	default_scroll = mount_wire_bytes(|| AdvancedPrimitives.scroll({}, []))
	bare_scroll = mount_wire_bytes(|| Signals.element("prim-scroll", [], []))

	spinning_shape = mount_wire_bytes(
		|| AdvancedPrimitives.shape({
			a11y: Decorative,
			layout: { w: Px(20.0), h: Px(20.0) },
			shape: {
				kind: Path("M2 10 A8 8 0 1 1 18 10"),
				stroke: Token(AccentDefault),
				stroke_width: 2.0,
				transitions: [AdvancedTokens.Transition.{ prop: Transform, duration_ms: 900, ease: Linear, repeat: Loop }],
				states: { hover_fill: Token(SubtleSecondary) },
				state_inherit: OwnState,
			},
			test_id: "spinner",
		}),
	)
	expected_shape = mount_wire_bytes(
		|| Signals.element(
			"prim-shape",
			[
				Signals.attr("layout-w", "20"),
				Signals.attr("layout-h", "20"),
				Signals.attr("shape-path", "M2 10 A8 8 0 1 1 18 10"),
				Signals.attr("stroke-color", "@accent.default"),
				Signals.attr("stroke-width", "2"),
				Signals.attr("transition", "transform:900:linear:loop"),
				Signals.attr("hover-fill", "@subtle.secondary"),
				Signals.attr("a11y-hidden", "true"),
				Signals.attr("state-inherit", "none"),
				Signals.test_id("spinner"),
			],
			[],
		),
	)

	asset_img = mount_wire_bytes(
		|| AdvancedPrimitives.image({
			a11y: Described({ role: Role(Image), name: "Diagram preview" }),
			source: Asset("asset-ref:diagram.png"),
			fit: Cover,
			layout: { w: Px(120.0), h: Px(80.0) },
		}),
	)
	expected_img = mount_wire_bytes(
		|| Signals.element(
			"prim-image",
			[
				Signals.attr("image-fit", "cover"),
				Signals.attr("layout-w", "120"),
				Signals.attr("layout-h", "80"),
				Signals.attr("a11y-role", "image"),
				Signals.attr("a11y-name", "Diagram preview"),
				Signals.attr("asset", "asset-ref:diagram.png"),
			],
			[],
		),
	)

	edit_bytes = mount_wire_bytes(
		|| Signals.state(
			"hello",
			|local| AdvancedPrimitives.text_edit({
				value: local.signal(),
				on_input: local.set_value(|_, next| next),
				a11y: Described({ role: Role(TextInput), name: "Notes" }),
				placeholder: "Write a note",
				lines: MultiLine,
				editability: ReadOnly,
				enabled: Disabled,
			}),
		),
	)
	expected_edit = mount_wire_bytes(
		|| Signals.state(
			"hello",
			|local| Signals.element(
				"prim-text-edit",
				[
					Signals.attr("edit-read-only", "true"),
					Signals.attr_s("value", local.signal()),
					Signals.attr("placeholder", "Write a note"),
					Signals.attr("multiline", "true"),
					Signals.attr("enabled", "false"),
					Signals.attr("color", "@text.primary"),
					Signals.attr("placeholder-color", "@field.placeholder"),
					Signals.attr("selection-color", "@field.selection"),
					Signals.attr("caret-color", "@field.caret"),
					Signals.on("input", local.set_value(|_, next| next)),
					Signals.attr("a11y-role", "text-input"),
					Signals.attr("a11y-name", "Notes"),
					Signals.attr("a11y-read-only", "true"),
				],
				[],
			),
		),
	)

	default_scroll == bare_scroll
		and spinning_shape == expected_shape
		and asset_img == expected_img
		and edit_bytes == expected_edit
}

## `AdvancedPrimitives.text_edit` forwards `text_align`, `numerals`, `max_length`, `selection_range`, and `wheel_policy`, and re-exports selection/wheel decoders.
expect {
	numeric_edit = mount_wire_bytes(
		|| Signals.state(
			"42.00",
			|local| AdvancedPrimitives.text_edit({
				value: local.signal(),
				on_input: local.set_value(|_, next| next),
				a11y: Described({ role: Role(SpinButton), name: "Amount" }),
				max_length: MaxChars(16),
				selection_range: SelectionRange(Primitive.SelectionRange.{ anchor: 0, focus: 5 }),
				wheel_policy: CaptureWhenFocused,
				style: { text_align: End, numerals: Tabular },
			}),
		),
	)
	expected_numeric = mount_wire_bytes(
		|| Signals.state(
			"42.00",
			|local| Signals.element(
				"prim-text-edit",
				[
					Signals.attr_s("value", local.signal()),
					Signals.attr("max-length", "16"),
					Signals.attr("selection-range", "0,5"),
					Signals.attr("wheel-policy", "capture-when-focused"),
					Signals.attr("text-align", "end"),
					Signals.attr("text-tabular", "true"),
					Signals.attr("color", "@text.primary"),
					Signals.attr("placeholder-color", "@field.placeholder"),
					Signals.attr("selection-color", "@field.selection"),
					Signals.attr("caret-color", "@field.caret"),
					Signals.on("input", local.set_value(|_, next| next)),
					Signals.attr("a11y-role", "spin-button"),
					Signals.attr("a11y-name", "Amount"),
				],
				[],
			),
		),
	)
	sel = AdvancedPrimitives.decode_selection_change("1,4")
	whl = AdvancedPrimitives.decode_wheel("0,-48,ctrl")
	numeric_edit == expected_numeric
		and sel == Ok(Primitive.SelectionRange.{ anchor: 1, focus: 4 })
		and whl == Ok(Primitive.WheelEvent.{ dx: 0.0, dy: -48.0, mods: Primitive.KeyMods.{ ctrl: Bool.True } })
}

## Opaque VirtualViewport tracks initial window, apply_event updates, and equality pruning.
expect {
	vp0 = AdvancedPrimitives.VirtualViewport.init({})
	vp1 = AdvancedPrimitives.VirtualViewport.init({ initial_count: 16 })
	ev = Primitive.ViewportWindowEvent.{ start: 100, count: 24, total: 100000, scroll_y: 3200.5, view_height: 640.0 }
	vp2 = vp0.apply_event(ev)
	vp0.window() == { start: 0, count: 32 }
		and vp0.window_start() == 0
		and vp0.total_rows() == 0
		and vp1.window() == { start: 0, count: 16 }
		and vp2.window() == { start: 100, count: 24 }
		and vp2.window_start() == 100
		and vp2.total_rows() == 100000
		and vp2 == vp0.apply_event(ev)
		and vp2 != vp0
}

## Virtual scroll, CSS Grid container/item, sticky_box, draggable, and drop_zone compose and mount cleanly.
expect {
	mounted = Program.mounts(
		Signals.program(
			|| Signals.state(
				AdvancedPrimitives.VirtualViewport.init({ initial_count: 20 }),
				|vp| {
					on_win = vp.set_value(
						|cur, res| match res {
							Ok(ev) => cur.apply_event(ev)
							Err(_) => cur
						},
					)
					on_drop = vp.set_value(|cur, _| cur)
					_cmd1 = AdvancedPrimitives.scroll_to_index({ target: "grid-1", index: 5000, align: Center, behavior: Smooth })
					_cmd2 = AdvancedPrimitives.scroll_to_offset({ target: "grid-1", y: Offset(1024.5) })
					_cmd3 = AdvancedPrimitives.scroll_by_delta({ target: "grid-1", dy: 64.0 })
					AdvancedPrimitives.virtual_scroll(
						{
							target: "grid-1",
							axis: Both,
							scrollbar: Gutter,
							row_height: Signals.const(32.0),
							window_start: vp.signal().map(|s| s.window_start()),
							total_count: ExplicitCount(Signals.const(100000)),
							on_window: on_win,
							test_id: "vs-1",
						},
						[
							AdvancedPrimitives.sticky_box(
								{ sticky: StickyTop, inset: { top: Px(0.0) }, test_id: "hdr" },
								[
									AdvancedPrimitives.grid_container(
										{
											columns: Signals.const([Px(36.0), MinMax(MinPx(120.0), MaxFr(1.0)), Fr(1.0)]),
											column_gap: 8.0,
											fill_token: "@grid.header.bg",
										},
										[
											AdvancedPrimitives.grid_item(
												{ col_span: 2, sticky: Signals.const(StickyTopLeft) },
												[AdvancedPrimitives.text_literal("Header", {})],
											),
										],
									),
								],
							),
							AdvancedPrimitives.draggable(
								{ key: Signals.const("row-1"), channel: "rows", axis: VerticalOnly, ghost: CompactPill("Row 1") },
								[
									AdvancedPrimitives.drop_zone(
										{ key: Signals.const("row-1"), accepts: ["rows"], modes: BeforeAfterInside, axis: VerticalSplit, on_drop },
										[AdvancedPrimitives.text_literal("Row 1", {})],
									),
								],
							),
						],
					)
				},
			),
		),
	)
	mounted > 0
		and AdvancedPrimitives.encode_grid_tracks([Px(36.0), MinMax(MinPx(80.0), MaxFr(1.0))]) == "36px minmax(80px,1fr)"
}
