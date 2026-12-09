import engine.EngineHost
import Engine exposing [Attr, Elem, Handler, HandlerOf, Signal]
import FluentOverlays
import FluentTokens
import Geometry
import IconInternal
import Primitive
import SystemFacts

## Curated, type-safe low-level authoring seam for building custom native
## DirectComposition / Fluent-tokenized UI controls, viewers, charts, and
## pure-Roc packages without waiting on host releases.
##
## Prefer `Ui` for standard application screens. Reach for `Advanced` when
## you need direct access to zero-waste scene primitives (`prim-box`,
## `prim-text`, `prim-scroll`, `prim-shape`, `prim-image`, `prim-text-edit`,
## `prim-canvas`, `prim-layer`) and Fluent overlay presenters while keeping:
## - Host-driven Light, Dark, custom-accent, and High Contrast theming via
##   closed `Token`, `TextStyle`, and `TextTone` unions (0 Roc turns on theme
##   or hover/press changes; raw `SystemFacts` is intentionally not exposed).
## - Zero-hole static builders by default (avoiding per-field `Signal` storms).
## - Unskippable accessibility (`a11y : InteractiveA11y`) on every interactive
##   or graphical primitive.
## - Zero raw `extra_attrs` or stringly-typed token escape hatches.
Advanced := [].{

	# --- Colors & Data Visualization Palettes ---

	## Straight-alpha sRGB color (`#RRGGBBAA` on the wire).
	Rgba : SystemFacts.Rgba

	## Construct an opaque sRGB color (`a = 255`).
	rgb : U8, U8, U8 -> Rgba
	rgb = SystemFacts.rgb

	## Construct an sRGB color with explicit alpha (`0..=255`).
	rgba : U8, U8, U8, U8 -> Rgba
	rgba = SystemFacts.rgba

	## Colour-blind-safe Okabe-Ito categorical hues and five-step sequential
	## and diverging ramps for custom charts and vector canvases.
	DataVizPalette : FluentTokens.DataVizTokens

	## The data visualization palette for the light or dark Fluent scheme.
	data_viz_palette : [Light, Dark] -> DataVizPalette
	data_viz_palette = |scheme| match scheme {
		Light => FluentTokens.default_light.data_viz
		Dark => FluentTokens.default_dark.data_viz
	}

	## The eight categorical hues of a [DataVizPalette] in order.
	data_viz_hues : DataVizPalette -> List(Rgba)
	data_viz_hues = FluentTokens.categorical_hues

	## The categorical hue for series `index`, cycling after eight.
	data_viz_hue : DataVizPalette, U64 -> Rgba
	data_viz_hue = FluentTokens.categorical

	# --- Semantic Tokens, Typography, and Transitions ---

	## Every host-resolved Fluent 2 semantic `@token` supported by `SceneTokens`.
	## Resolved on the host per Light, Dark, custom-accent, and Windows High
	## Contrast change with zero Roc turns.
	Token : [
		# Text
		TextPrimary,
		TextSecondary,
		TextTertiary,
		TextDisabled,
		TextInverse,
		TextAccent,
		TextAccentSecondary,
		TextAccentTertiary,
		TextOnAccent,
		TextOnAccentSecondary,
		TextOnAccentDisabled,
		TextCritical,
		TextSuccess,
		TextWarning,
		# Control fills
		ControlDefault,
		ControlSecondary,
		ControlTertiary,
		ControlDisabled,
		ControlInputActive,
		ControlSolid,
		ControlAltSecondary,
		ControlAltTertiary,
		ControlAltQuaternary,
		ControlStrongDefault,
		ControlStrongDisabled,
		SubtleTransparent,
		SubtleSecondary,
		SubtleTertiary,
		SubtleDisabled,
		# Accent & critical controls
		AccentDefault,
		AccentSecondary,
		AccentTertiary,
		AccentDisabled,
		AccentSelectedTextBg,
		CriticalDefault,
		CriticalSecondary,
		CriticalTertiary,
		CriticalDisabled,
		CriticalText,
		CriticalTextSecondary,
		# Strokes
		StrokeControlDefault,
		StrokeControlSecondary,
		StrokeControlBottom,
		StrokeControlDisabled,
		StrokeControlStrong,
		StrokeControlStrongDisabled,
		StrokeControlOnAccentDefault,
		StrokeControlOnAccentSecondary,
		StrokeCardDefault,
		StrokeDivider,
		StrokeSurface,
		StrokeSurfaceFlyout,
		StrokeFocusOuter,
		StrokeFocusInner,
		# Surfaces, cards, and layers
		BgSolid,
		BgMicaFallback,
		BgAcrylicFallback,
		CardDefault,
		CardSecondary,
		CardElevated,
		LayerDefault,
		LayerAlt,
		Smoke,
		# Input fields
		FieldRestFill,
		FieldHoverFill,
		FieldFocusedFill,
		FieldDisabledFill,
		FieldRestBorder,
		FieldRestBottom,
		FieldHoverBorder,
		FieldFocusedBorder,
		FieldFocusedBottom,
		FieldDisabledBorder,
		FieldErrorBorder,
		FieldSelection,
		FieldCaret,
		FieldPlaceholder,
		# Badges
		BadgeNeutralFill,
		BadgeNeutralBorder,
		BadgeNeutralText,
		BadgeSecondaryText,
		BadgeAccentFill,
		BadgeAccentBorder,
		BadgeAccentText,
		BadgeSuccessFill,
		BadgeSuccessBorder,
		BadgeSuccessText,
		BadgeWarningFill,
		BadgeWarningBorder,
		BadgeWarningText,
		BadgeCriticalFill,
		BadgeCriticalBorder,
		BadgeCriticalText,
		# InfoBar
		InfoBarInfoFill,
		InfoBarInfoBorder,
		InfoBarInfoIconBg,
		InfoBarInfoIconFg,
		InfoBarInfoTitle,
		InfoBarInfoMessage,
		InfoBarSuccessFill,
		InfoBarSuccessBorder,
		InfoBarSuccessIconBg,
		InfoBarSuccessIconFg,
		InfoBarSuccessTitle,
		InfoBarSuccessMessage,
		InfoBarWarningFill,
		InfoBarWarningBorder,
		InfoBarWarningIconBg,
		InfoBarWarningIconFg,
		InfoBarWarningTitle,
		InfoBarWarningMessage,
		InfoBarErrorFill,
		InfoBarErrorBorder,
		InfoBarErrorIconBg,
		InfoBarErrorIconFg,
		InfoBarErrorTitle,
		InfoBarErrorMessage,
		# Slider
		SliderTrack,
		SliderTrackHover,
		SliderFill,
		SliderFillHover,
		SliderFillPressed,
		SliderThumbFill,
		SliderThumbInner,
		SliderThumbInnerHover,
		SliderThumbInnerPressed,
		SliderThumbBorder,
		SliderDisabledTrack,
		SliderDisabledFill,
		# Progress
		ProgressTrack,
		ProgressBorder,
		ProgressFill,
		# Toggle
		ToggleOffFill,
		ToggleOffBorder,
		ToggleOffKnob,
		ToggleOnFill,
		ToggleOnKnob,
		# Checkbox
		CheckboxUncheckedFill,
		CheckboxUncheckedBorder,
		CheckboxCheckedFill,
		CheckboxCheckedFg,
		# Tab
		TabText,
		TabSelectedText,
		TabSelectedFill,
		TabSelectedIndicator,
		TabHoverFill,
		TabPressedFill,
		TabTrackFill,
		TabTrackBorder,
		# Menu, tooltip, and dialog
		MenuFill,
		MenuBorder,
		MenuSeparator,
		MenuItemHover,
		MenuItemPressed,
		TooltipFill,
		TooltipBorder,
		TooltipText,
		DialogFill,
		DialogBorder,
		DialogContent,
		DialogFooter,
		DialogSeparator,
	]

	## Host-resolved Fluent 2 optical typography ramp (`text-style`).
	TextStyle : [
		Badge,
		Caption,
		Body,
		BodyStrong,
		BodyLarge,
		Heading,
		Subtitle,
		Title,
		TitleLarge,
		Display,
		Monospace,
	]

	## Host-resolved semantic text foreground tone (`text-tone`).
	TextTone : [
		Primary,
		Secondary,
		Tertiary,
		Disabled,
		Accent,
		Critical,
		Success,
		Warning,
		OnAccent,
	]

	## Animatable property name supported by the `host-scene` transition engine.
	TransitionProp : [
		Fill,
		BorderColor,
		Color,
		Opacity,
		Scale,
		Radius,
		BorderWidth,
		Transform,
		Viewport,
	]

	## Transition easing curve.
	Ease : Primitive.Ease

	## Property animation transition (`<prop>:<ms>:<ease>[:loop]`).
	## `Loop` (`Transform` only) repeats seamlessly from the identity transform
	## to the node's `transform`.
	Transition := {
		prop : TransitionProp,
		duration_ms : U32,
		ease : Ease ?? EaseOut,
		repeat : [Once, Loop] ?? Once,
	}.{
		is_eq : _
	}

	# --- Layout Types ---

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

	## CSS Grid column track specification (`NoGrid`, `FixedColumns`, `AutoFill`).
	GridColumns : Primitive.GridColumns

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
	PaintBrush : [Transparent, Color(Rgba), Token(Token), Gradient(Gradient)]

	## Solid paint source for borders, strokes, text colors, and host-driven
	## interactive state overrides.
	SolidBrush : [Unset, Color(Rgba), Token(Token)]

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
		transitions : List(Transition) ?? [],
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
	TextColor : [Tone(TextTone), Token(Token), Color(Rgba)]

	## Font slant for `text` and `text_literal`.
	FontSlant : [Normal, Italic]

	## Numeral glyph width for `text` and `text_literal`.
	Numerals : [Proportional, Tabular]

	## Optional packaged `.ttf`/`.otf` font asset (`Win.asset(...)`).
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
		style : TextStyle ?? Body,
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
		transitions : List(Transition) ?? [],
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
	}.{
		is_eq : _
	}

	## Bitmap scaling mode for `image` (`Contain`, `Cover`, `Fill`).
	ImageFit : Primitive.ImageFit

	## Image source for `image`: a packaged asset (`Win.asset(...)`) or an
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

	## Focusability without an unconditional signal hole (`NotFocusable`, `Focusable`, `FocusableS`).
	Focusable(ctx) : Primitive.StaticFocusable(ctx)

	## Input attributes and event listeners for interactive primitives (0 signal holes by default).
	Input(ctx) : Primitive.StaticInput(ctx)

	# --- Zero-Waste Primitive Builders ---

	## Zero-hole empty placeholder element with no layout footprint, suited to
	## the false branch of `Engine.when`.
	empty : () -> Elem(ctx)
	empty = || Engine.text("")

	## Props for `Advanced.box` (non-interactive layout/paint container).
	BoxProps := {
		layout : Layout ?? {},
		paint : Paint ?? {},
		a11y : A11y ?? {},
		reference : Str ?? "",
		test_id : Str ?? "",
	}

	## Emit a non-interactive `prim-box` layout/paint container with zero signal
	## holes. Use `interactive_box` when the box handles focus, clicks, pointer,
	## or keyboard input.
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

	## Props for `Advanced.interactive_box` (interactive `prim-box`).
	## Requires an explicit `a11y` declaration so custom interactive controls
	## always expose screen-reader roles and names (or explicitly opt out via
	## `Decorative`).
	InteractiveBoxProps(ctx) := {
		a11y : InteractiveA11y,
		layout : Layout ?? {},
		paint : Paint ?? {},
		input : Input(ctx) ?? {},
		reference : Str ?? "",
		test_id : Str ?? "",
	}

	## Emit an interactive `prim-box` with zero signal holes by default and
	## unskippable accessibility metadata.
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

	## Props for `Advanced.text` and `Advanced.text_literal` (`prim-text`).
	TextProps := {
		layout : Layout ?? {},
		style : TextPaint ?? {},
		a11y : A11y ?? {},
		test_id : Str ?? "",
	}

	## Emit a `prim-text` element with static non-default attributes and a
	## reactive text content signal.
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

	## Emit a `prim-text` element with static non-default attributes and a
	## literal text string (0 signal holes).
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

	## Props for `Advanced.scroll` (`prim-scroll`).
	ScrollProps(ctx) := {
		axis : ScrollAxis ?? Y,
		layout : Layout ?? {},
		paint : Paint ?? {},
		a11y : A11y ?? {},
		on_scroll : [NoHandler, Handle(HandlerOf(ctx, Try(ScrollEvent, ScrollDecodeError)))] ?? NoHandler,
		test_id : Str ?? "",
	}

	## Emit a `prim-scroll` scrollable viewport with static non-default
	## attributes (0 signal holes by default).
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

	## Props for `Advanced.shape` (`prim-shape`).
	## Requires an explicit `a11y` declaration (`Decorative` or `Described(A11y)`).
	ShapeProps(ctx) := {
		shape : ShapePaint,
		a11y : InteractiveA11y,
		layout : Layout ?? {},
		input : Input(ctx) ?? {},
		test_id : Str ?? "",
	}

	## Emit a `prim-shape` vector geometry element with static non-default
	## attributes (0 signal holes by default).
	shape : ShapeProps(ctx) -> Elem(ctx)
	shape = |props| Primitive.static_shape({
		layout: props.layout,
		shape: to_prim_shape_paint(props.shape),
		a11y: resolve_interactive_a11y(props.a11y),
		input: props.input,
		extra_attrs: box_extra_attrs(props.shape.state_inherit, props.test_id),
	})

	## Props for `Advanced.image` (`prim-image`).
	## Requires an explicit `a11y` declaration (`Decorative` or `Described(A11y)`).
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

	## Emit a `prim-image` retained bitmap element with static non-default
	## attributes (0 signal holes by default).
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

	## Props for `Advanced.text_edit` (`prim-text-edit`).
	## Requires an explicit `a11y` declaration so every input is named for
	## assistive technology.
	TextEditProps(ctx) := {
		value : Signal(ctx, Str),
		on_input : Handler(ctx),
		a11y : InteractiveA11y,
		placeholder : Str ?? "",
		input_mode : TextEditMode ?? Plain,
		lines : TextEditLines ?? SingleLine,
		editability : Editability ?? Editable,
		enabled : EnabledState(ctx) ?? Enabled,
		layout : Layout ?? {},
		style : TextEditStyle ?? {},
		on_focus_change : [NoHandler, Handle(HandlerOf(ctx, Bool))] ?? NoHandler,
		on_key_down : [NoHandler, Handle(HandlerOf(ctx, Try(KeyEvent, KeyDecodeError)))] ?? NoHandler,
		reference : Str ?? "",
		test_id : Str ?? "",
	}

	## Emit a `prim-text-edit` native text-editing surface with static
	## non-default attributes (only `value` and optional `EnabledS` allocate
	## signal holes).
	text_edit : TextEditProps(ctx) -> Elem(ctx)
	text_edit = |props| Primitive.static_text_edit({
		value: props.value,
		placeholder: props.placeholder,
		input_mode: props.input_mode,
		multiline: props.lines == MultiLine,
		read_only: props.editability == ReadOnly,
		enabled: props.enabled,
		layout: props.layout,
		style: to_prim_text_edit_style(props.style),
		a11y: resolve_interactive_a11y(props.a11y),
		on_input: props.on_input,
		on_focus_change: props.on_focus_change,
		on_key_down: props.on_key_down,
		reference: props.reference,
		extra_attrs: text_edit_extra_attrs(props.style, props.test_id),
	})

	# --- Vector Canvas & Layers (`prim-canvas`, `prim-layer`) ---

	## How `world` maps into the canvas content box (`Contain`, `Cover`, `Fill`, `NoFit`).
	CanvasFit : Primitive.CanvasFit

	## Direction of world +Y (`YDown` or `YUp`).
	CanvasYAxis : Primitive.CanvasYAxis

	## Committed viewport relative to the fitted rest view (`tx`, `ty`, `scale`).
	Viewport : Primitive.Viewport

	## The fitted rest view (`tx: 0, ty: 0, scale: 1`).
	viewport_rest : Viewport
	viewport_rest = Primitive.Viewport.rest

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

	## Colour of one canvas mark (`NoColor` or `Color(Rgba)`).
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

	## Props for `Advanced.layer` (`prim-layer`).
	LayerProps(ctx) : Primitive.LayerProps(ctx)

	## A `prim-layer` described in one context and mountable in a nested one.
	LayerSpec(ctx) : Primitive.LayerSpec(ctx)

	## Describe a layer's attributes, columns, and listener.
	layer_spec : LayerProps(ctx) -> LayerSpec(ctx)
	layer_spec = Primitive.layer_spec

	## Lift a [LayerSpec] into a nested `Engine.state` or `Engine.derive` context.
	lift_layer : LayerSpec(ctx) -> LayerSpec(Engine.In(ctx, s))
	lift_layer = Primitive.lift_layer

	## Mount a [LayerSpec] as a `prim-layer` element.
	mount_layer : LayerSpec(ctx) -> Elem(ctx)
	mount_layer = Primitive.mount_layer

	## Emit a `prim-layer` drawing N marks of one kind from columnar data.
	layer : LayerProps(ctx) -> Elem(ctx)
	layer = Primitive.layer

	## Props for `Advanced.canvas` (`prim-canvas`).
	## Requires an explicit `a11y` declaration (`Decorative` or `Described(A11y)`).
	CanvasProps(ctx) := {
		world : Signal(ctx, Geometry.WorldRect),
		a11y : InteractiveA11y,
		fit : CanvasFit ?? Contain,
		y_axis : CanvasYAxis ?? YDown,
		viewport : Signal(ctx, Viewport) ?? Engine.const(Primitive.Viewport.rest),
		viewport_motion : ViewportMotion ?? Instant,
		interaction : Interaction ?? Primitive.Interaction.{},
		cache : CanvasCache ?? AutoCache,
		a11y_threshold : U32 ?? 500,
		focus_ring : FocusRingColors ?? HostFocusRing,
		layout : Layout ?? {},
		paint : Paint ?? {},
		input : Input(ctx) ?? {},
		on_mark : [NoHandler, Handle(HandlerOf(ctx, Try(MarkEvent, MarkDecodeError)))] ?? NoHandler,
		on_viewport : [NoHandler, Handle(HandlerOf(ctx, Try(ViewportChange, ViewportDecodeError)))] ?? NoHandler,
		test_id : Str ?? "",
	}

	## Emit a `prim-canvas` world-space drawing surface whose children are
	## `Advanced.layer` elements. Composes directly with `Geometry`.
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
			a11y_threshold: props.a11y_threshold,
			focus_ring: Engine.const(props.focus_ring),
			layout: Engine.const(props.layout),
			paint: Engine.const(to_prim_paint(props.paint)),
			a11y: Engine.const(resolve_interactive_a11y(props.a11y)),
			input: to_prim_input(props.input),
			on_mark: props.on_mark,
			on_viewport: props.on_viewport,
			extra_attrs: canvas_extra_attrs(props.paint, props.test_id),
		},
		layers,
	)

	# --- Fluent 2 Host-Tokenized Overlays ---

	## A Windows 11 Segoe Fluent Icons glyph or explicit Unicode codepoint.
	Glyph : IconInternal.Glyph

	## An optional ICO asset or Segoe Fluent vector glyph for menu items.
	CommandIcon : IconInternal.CommandIcon

	## Where the host places an overlay relative to its anchor (`overlay-placement`).
	Placement : FluentOverlays.Placement

	## Whether a tooltip opens automatically on hover/focus or is controlled by a signal.
	TooltipVisibility(ctx) : FluentOverlays.TooltipVisibility(ctx)

	## One command inside a `menu_surface`.
	MenuActionProps(ctx) : FluentOverlays.MenuActionProps(ctx)

	## One checkable item inside a `menu_surface`.
	MenuToggleProps(ctx) : FluentOverlays.MenuToggleProps(ctx)

	## One item that opens a cascading submenu inside a `menu_surface`.
	MenuSubmenuProps(ctx) : FluentOverlays.MenuSubmenuProps(ctx)

	## An action, toggle, submenu, or separator inside a `menu_surface`.
	MenuItem(ctx) : FluentOverlays.MenuItem(ctx)

	## Props for `Advanced.menu_surface` (host-tokenized Fluent 2 MenuFlyout).
	MenuSurfaceProps(ctx) := {
		reference : Str,
		open : Signal(ctx, Bool),
		on_dismiss : HandlerOf(ctx, {}),
		label : Signal(ctx, Str) ?? Engine.const(""),
		placement : Placement ?? BottomStart,
	}

	## Emit a Fluent 2 MenuFlyout presenter styled with host-resolved `@menu.*`
	## tokens (zero `SystemFacts` subscriptions).
	menu_surface : MenuSurfaceProps(ctx), List(MenuItem(ctx)) -> Elem(ctx)
	menu_surface = |props, items| FluentOverlays.hosted_menu_surface(
		{
			reference: props.reference,
			open: props.open,
			on_dismiss: props.on_dismiss,
			label: props.label,
			placement: props.placement,
		},
		items,
	)

	## Props for `Advanced.flyout` (host-tokenized Fluent 2 Flyout).
	FlyoutProps(ctx) := {
		open : Signal(ctx, Bool),
		on_dismiss : HandlerOf(ctx, {}),
		label : Signal(ctx, Str) ?? Engine.const(""),
		placement : Placement ?? Top,
	}

	## Emit a Fluent 2 Flyout presenter styled with host-resolved `@menu.*`
	## tokens (zero `SystemFacts` subscriptions).
	flyout : FlyoutProps(ctx), Elem(ctx) -> Elem(ctx)
	flyout = |props, content| FluentOverlays.hosted_flyout(
		{
			open: props.open,
			on_dismiss: props.on_dismiss,
			label: props.label,
			placement: props.placement,
		},
		content,
	)

	## Props for `Advanced.tooltip` (host-tokenized Fluent 2 ToolTip).
	TooltipProps(ctx) := {
		text : Signal(ctx, Str),
		visibility : TooltipVisibility(ctx) ?? Automatic,
		placement : Placement ?? Top,
		show_delay_ms : U32 ?? 800,
		reshow_delay_ms : U32 ?? 600,
	}

	## Attach a Fluent 2 ToolTip to `owner`, styled with host-resolved
	## `@tooltip.*` tokens (zero `SystemFacts` subscriptions).
	tooltip : TooltipProps(ctx), Elem(ctx) -> Elem(ctx)
	tooltip = |props, owner| FluentOverlays.hosted_tooltip(
		{
			text: props.text,
			visibility: props.visibility,
			placement: props.placement,
			show_delay_ms: props.show_delay_ms,
			reshow_delay_ms: props.reshow_delay_ms,
		},
		owner,
	)

	## Props for `Advanced.dialog` (host-tokenized Fluent 2 ContentDialog).
	DialogProps(ctx) := {
		title : Signal(ctx, Str),
		open : Signal(ctx, Bool),
		on_close_request : HandlerOf(ctx, {}),
		subtitle : Signal(ctx, Str) ?? Engine.const(""),
		footer : [NoFooter, Footer(Elem(ctx))] ?? NoFooter,
	}

	## Emit a Fluent 2 ContentDialog styled with host-resolved `@dialog.*` and
	## `@smoke` tokens (zero `SystemFacts` subscriptions).
	dialog : DialogProps(ctx), Elem(ctx) -> Elem(ctx)
	dialog = |props, content| FluentOverlays.hosted_dialog(
		{
			title: props.title,
			open: props.open,
			on_close_request: props.on_close_request,
			subtitle: props.subtitle,
			footer: props.footer,
		},
		content,
	)
}

# --- Private Wire Encoders & Conversion Helpers ---

## Encode a semantic [Advanced.Token] to its exact `SceneTokens::resolve_rgba`
## `@token` wire name (`host/src/scene/tokens.rs`).
encode_token : Advanced.Token -> Str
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
}

## Encode an [Advanced.TextStyle] to its exact `SceneTokens::resolve_text_style`
## wire name (`host/src/scene/tokens.rs`).
encode_text_style : Advanced.TextStyle -> Str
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

## Encode an [Advanced.TextTone] to its exact `SceneTokens::resolve_text_tone`
## wire name (`host/src/scene/tokens.rs`).
encode_text_tone : Advanced.TextTone -> Str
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

## Encode an [Advanced.TransitionProp] to its exact `TransitionProp::parse`
## wire name (`host/crates/host-scene/src/transition.rs`).
encode_transition_prop : Advanced.TransitionProp -> Str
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

encode_solid_brush : Advanced.SolidBrush -> Str
encode_solid_brush = |brush| match brush {
	Unset => ""
	Color(c) => SystemFacts.format_rgba(c)
	Token(tok) => encode_token(tok)
}

to_prim_transition : Advanced.Transition -> Primitive.Transition
to_prim_transition = |t| Primitive.Transition.{
	prop: encode_transition_prop(t.prop),
	duration_ms: t.duration_ms,
	ease: t.ease,
	repeat: t.repeat,
}

to_prim_paint : Advanced.Paint -> Primitive.Paint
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

to_prim_text_paint : Advanced.TextPaint -> Primitive.TextPaint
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
		italic: s.slant == Italic,
		tabular: s.numerals == Tabular,
		text_style: encode_text_style(s.style),
		text_tone,
		color_token,
		hover_color: encode_solid_brush(s.states.hover),
		pressed_color: encode_solid_brush(s.states.pressed),
		disabled_color: encode_solid_brush(s.states.disabled),
		focus_color: encode_solid_brush(s.states.focus),
	}
}

to_prim_shape_paint : Advanced.ShapePaint -> Primitive.ShapePaint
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

to_prim_text_edit_style : Advanced.TextEditStyle -> Primitive.TextEditStyle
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
		color_token,
		placeholder_color_token,
		selection_color_token,
		caret_color_token,
	}
}

resolve_interactive_a11y : Advanced.InteractiveA11y -> Primitive.A11y
resolve_interactive_a11y = |a11y| match a11y {
	Decorative => Primitive.A11y.{ hidden: Bool.True }
	Described(desc) => desc
}

to_prim_input : Advanced.Input(ctx) -> Primitive.Input(ctx)
to_prim_input = |input| {
	focusable = match input.focusable {
		NotFocusable => Engine.const(Bool.False)
		Focusable => Engine.const(Bool.True)
		FocusableS(sig) => sig
	}
	Primitive.Input.{
		focusable,
		capture_pointer: input.capture_pointer,
		pick: input.pick,
		on_click: input.on_click,
		on_pointer_down: input.on_pointer_down,
		on_pointer_move: input.on_pointer_move,
		on_pointer_up: input.on_pointer_up,
		on_hover_change: input.on_hover_change,
		on_focus_change: input.on_focus_change,
		on_key_down: input.on_key_down,
		on_key_up: input.on_key_up,
		on_a11y_action: input.on_a11y_action,
	}
}

append_state_inherit : List(Attr(ctx)), Advanced.StateInherit -> List(Attr(ctx))
append_state_inherit = |attrs, inherit| match inherit {
	Auto => attrs
	InheritParent => attrs.append(Engine.attr("state-inherit", "parent"))
	OwnState => attrs.append(Engine.attr("state-inherit", "none"))
}

append_test_id : List(Attr(ctx)), Str -> List(Attr(ctx))
append_test_id = |attrs, id| if (id.is_empty()) attrs else attrs.append(Engine.test_id(id))

box_extra_attrs : Advanced.StateInherit, Str -> List(Attr(ctx))
box_extra_attrs = |inherit, test_id| append_test_id(append_state_inherit([], inherit), test_id)

text_extra_attrs : Advanced.TextPaint, Str -> List(Attr(ctx))
text_extra_attrs = |s, test_id| {
	var $out = []
	match s.font_asset {
		SystemFont => {}
		PackagedFont(asset) => if !asset.is_empty() {
			$out = $out.append(Engine.attr("font-asset", asset))
		}
	}
	# `Primitive.static_text` omits `font-family`/`font-size`/`font-weight`
	# when they equal its defaults; emit explicitly if the caller overrode a
	# non-Body typography preset back to those values.
	match s.font_family {
		FontFamily(name) if name == default_prim_font_family => {
			$out = $out.append(Engine.attr("font-family", name))
		}
		_ => {}
	}
	match s.font_size {
		FontSize(sz) if sz == 14.0 => {
			$out = $out.append(Engine.attr("font-size", "14"))
		}
		_ => {}
	}
	match s.font_weight {
		FontWeight(w) if w == 400 => {
			$out = $out.append(Engine.attr("font-weight", "400"))
		}
		_ => {}
	}
	$out = append_state_inherit($out, s.state_inherit)
	append_test_id($out, test_id)
}

image_extra_attrs : Advanced.ImageSource(ctx), Advanced.StateInherit, Str -> List(Attr(ctx))
image_extra_attrs = |source, inherit, test_id| {
	var $out = match source {
		Unbound => []
		Asset(path) => if (path.is_empty()) [] else [Engine.attr("asset", path)]
		AssetS(sig) => [Engine.attr_s("asset", sig)]
	}
	$out = append_state_inherit($out, inherit)
	append_test_id($out, test_id)
}

text_edit_extra_attrs : Advanced.TextEditStyle, Str -> List(Attr(ctx))
text_edit_extra_attrs = |s, test_id| {
	var $out = []
	match s.font_family {
		FontFamily(name) if name == default_prim_font_family => {
			$out = $out.append(Engine.attr("font-family", name))
		}
		_ => {}
	}
	append_test_id($out, test_id)
}

append_solid_attr : List(Attr(ctx)), Engine.AttrName, Advanced.SolidBrush -> List(Attr(ctx))
append_solid_attr = |attrs, name, brush| {
	encoded = encode_solid_brush(brush)
	if (encoded.is_empty()) attrs else attrs.append(Engine.attr(name, encoded))
}

canvas_extra_attrs : Advanced.Paint, Str -> List(Attr(ctx))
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

# --- Tests ---

mount_wire_bytes : (() -> Elem(Engine.Root)) -> List(U8)
mount_wire_bytes = |view| {
	(_, commands, _) = (EngineHost.driver(EngineHost.program_raw({ max_inflight: 0 }, |_| view())).init)([])
	commands
}

## Every Text, Control, Accent, Critical, Stroke, and Surface Token encodes to the exact SceneTokens wire name in host/src/scene/tokens.rs.
expect {
	pairs : List((Advanced.Token, Str))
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
	pairs : List((Advanced.Token, Str))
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

## Every TextStyle preset encodes to the exact SceneTokens::resolve_text_style wire name.
expect {
	pairs : List((Advanced.TextStyle, Str))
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
	pairs : List((Advanced.TextTone, Str))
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
	pairs : List((Advanced.TransitionProp, Str))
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

## Default Advanced.box emits a bare zero-hole prim-box, while tokenized Paint, StatePaint, and Transitions encode cleanly.
expect {
	default_box = mount_wire_bytes(|| Advanced.box({}, []))
	bare_box = mount_wire_bytes(|| Engine.element("prim-box", [], []))

	styled_box = mount_wire_bytes(
		|| Advanced.box(
			{
				layout: { dir: Row, gap: 8.0, pad: Advanced.edges_xy(12.0, 6.0) },
				paint: {
					fill: Token(CardDefault),
					border: Token(StrokeCardDefault),
					border_width: Uniform(1.0),
					radius: 6.0,
					overflow: Clip,
					transitions: [Advanced.Transition.{ prop: Fill, duration_ms: 83, ease: EaseOut }],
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
		|| Engine.element(
			"prim-box",
			[
				Engine.attr("layout-dir", "row"),
				Engine.attr("layout-gap", "8"),
				Engine.attr("layout-pad", "6,12,6,12"),
				Engine.attr("fill", "@card.default"),
				Engine.attr("border-color", "@stroke.card.default"),
				Engine.attr("border-width", "1"),
				Engine.attr("radius", "6"),
				Engine.attr("clip", "true"),
				Engine.attr("transition", "fill:83:ease-out"),
				Engine.attr("hover-fill", "@control.secondary"),
				Engine.attr("pressed-fill", "@control.tertiary"),
				Engine.attr("disabled-fill", "@control.disabled"),
				Engine.attr("focus-border-color", "@stroke.focus.outer"),
				Engine.attr("state-inherit", "parent"),
				Engine.test_id("card-1"),
			],
			[],
		),
	)

	default_box == bare_box and styled_box == expected_styled
}

## PaintBrush supports Transparent, Color, Token, and Gradient fills on Advanced.box.
expect {
	grad = Linear({
		angle_deg: 90.0,
		stops: [
			{ color: Advanced.rgb(0x00, 0x78, 0xD4), offset: 0.0 },
			{ color: Advanced.rgba(0x00, 0x78, 0xD4, 0x00), offset: 1.0 },
		],
	})
	grad_box = mount_wire_bytes(|| Advanced.box({ paint: { fill: Gradient(grad) } }, []))
	expected_grad = mount_wire_bytes(
		|| Engine.element("prim-box", [Engine.attr("fill", "linear(90,#0078D4FF@0,#0078D400@1)")], []),
	)
	color_box = mount_wire_bytes(|| Advanced.box({ paint: { fill: Color(Advanced.rgb(0x10, 0x20, 0x30)) } }, []))
	expected_color = mount_wire_bytes(
		|| Engine.element("prim-box", [Engine.attr("fill", "#102030FF")], []),
	)
	grad_box == expected_grad and color_box == expected_color
}

## Interactive primitives encode Decorative as a11y-hidden and Described with full UIA roles and names.
expect {
	deco_box = mount_wire_bytes(|| Advanced.interactive_box({ a11y: Decorative }, []))
	expected_deco = mount_wire_bytes(
		|| Engine.element("prim-box", [Engine.attr("a11y-hidden", "true")], []),
	)

	described_box = mount_wire_bytes(
		|| Advanced.interactive_box(
			{
				a11y: Described({ role: Role(Button), name: "Zoom in" }),
				input: { focusable: Focusable },
			},
			[],
		),
	)
	expected_described = mount_wire_bytes(
		|| Engine.element(
			"prim-box",
			[
				Engine.attr("a11y-role", "button"),
				Engine.attr("a11y-name", "Zoom in"),
				Engine.attr("focusable", "true"),
			],
			[],
		),
	)

	deco_box == expected_deco and described_box == expected_described
}

## Advanced.text_literal defaults to host-resolved Body typography and Primary tone, and supports Token, Color, and FontAsset overrides.
expect {
	default_txt = mount_wire_bytes(|| Advanced.text_literal("Hello", {}))
	expected_default = mount_wire_bytes(
		|| Engine.element(
			"prim-text",
			[Engine.attr("text-style", "body"), Engine.attr("text-tone", "primary")],
			[Engine.text("Hello")],
		),
	)

	custom_txt = mount_wire_bytes(
		|| Advanced.text_literal(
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
		|| Engine.element(
			"prim-text",
			[
				Engine.attr("text-style", "title"),
				Engine.attr("color", "@text.accent"),
				Engine.attr("text-italic", "true"),
				Engine.attr("text-tabular", "true"),
				Engine.attr("hover-color", "@text.accent.secondary"),
				Engine.attr("font-asset", "asset-ref:mono.ttf"),
				Engine.attr("font-size", "14"),
				Engine.attr("font-weight", "400"),
				Engine.attr("state-inherit", "parent"),
			],
			[Engine.text("42.00")],
		),
	)

	default_txt == expected_default and custom_txt == expected_custom
}

## Advanced.shape, Advanced.image, Advanced.scroll, and Advanced.text_edit encode typed tokens, states, loop transitions, and required a11y cleanly.
expect {
	default_scroll = mount_wire_bytes(|| Advanced.scroll({}, []))
	bare_scroll = mount_wire_bytes(|| Engine.element("prim-scroll", [], []))

	spinning_shape = mount_wire_bytes(
		|| Advanced.shape({
			a11y: Decorative,
			layout: { w: Px(20.0), h: Px(20.0) },
			shape: {
				kind: Path("M2 10 A8 8 0 1 1 18 10"),
				stroke: Token(AccentDefault),
				stroke_width: 2.0,
				transitions: [Advanced.Transition.{ prop: Transform, duration_ms: 900, ease: Linear, repeat: Loop }],
				states: { hover_fill: Token(SubtleSecondary) },
				state_inherit: OwnState,
			},
			test_id: "spinner",
		}),
	)
	expected_shape = mount_wire_bytes(
		|| Engine.element(
			"prim-shape",
			[
				Engine.attr("layout-w", "20"),
				Engine.attr("layout-h", "20"),
				Engine.attr("shape-path", "M2 10 A8 8 0 1 1 18 10"),
				Engine.attr("stroke-color", "@accent.default"),
				Engine.attr("stroke-width", "2"),
				Engine.attr("transition", "transform:900:linear:loop"),
				Engine.attr("hover-fill", "@subtle.secondary"),
				Engine.attr("a11y-hidden", "true"),
				Engine.attr("state-inherit", "none"),
				Engine.test_id("spinner"),
			],
			[],
		),
	)

	asset_img = mount_wire_bytes(
		|| Advanced.image({
			a11y: Described({ role: Role(Image), name: "Diagram preview" }),
			source: Asset("asset-ref:diagram.png"),
			fit: Cover,
			layout: { w: Px(120.0), h: Px(80.0) },
		}),
	)
	expected_img = mount_wire_bytes(
		|| Engine.element(
			"prim-image",
			[
				Engine.attr("image-fit", "cover"),
				Engine.attr("layout-w", "120"),
				Engine.attr("layout-h", "80"),
				Engine.attr("a11y-role", "image"),
				Engine.attr("a11y-name", "Diagram preview"),
				Engine.attr("asset", "asset-ref:diagram.png"),
			],
			[],
		),
	)

	edit_bytes = mount_wire_bytes(
		|| Engine.state(
			"hello",
			|local| Advanced.text_edit({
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
		|| Engine.state(
			"hello",
			|local| Engine.element(
				"prim-text-edit",
				[
					Engine.attr("edit-read-only", "true"),
					Engine.attr_s("value", local.signal()),
					Engine.attr("placeholder", "Write a note"),
					Engine.attr("multiline", "true"),
					Engine.attr("enabled", "false"),
					Engine.attr("color", "@text.primary"),
					Engine.attr("placeholder-color", "@field.placeholder"),
					Engine.attr("selection-color", "@field.selection"),
					Engine.attr("caret-color", "@field.caret"),
					Engine.on("input", local.set_value(|_, next| next)),
					Engine.attr("a11y-role", "text-input"),
					Engine.attr("a11y-name", "Notes"),
					Engine.attr("a11y-read-only", "true"),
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

## DataVizPalette exposes eight distinct Okabe-Ito categorical hues and five-step sequential and diverging ramps for Light and Dark schemes.
expect {
	light = Advanced.data_viz_palette(Light)
	dark = Advanced.data_viz_palette(Dark)
	Advanced.data_viz_hues(light).len() == 8
		and Advanced.data_viz_hues(dark).len() == 8
		and light.sequential.len() == 5
		and light.diverging.len() == 5
		and Advanced.data_viz_hue(light, 0) == light.categorical_1
		and Advanced.data_viz_hue(light, 8) == light.categorical_1
		and light.categorical_1 != dark.categorical_1
}

## All Advanced primitive, canvas, and host-tokenized overlay builders compose and mount cleanly in one program.
expect {
	geom = Geometry.build([{ id: 1, path: [MoveTo(0.0, 0.0), LineTo(10.0, 0.0), LineTo(10.0, 10.0), Close] }]) ?? Geometry.empty
	mounted = Engine.mounts(
		Engine.program(
			|| Engine.state(
				{ text: "query", open: Bool.False },
				|local| {
					text_sig = local.signal().map(|s| s.text)
					open_sig = local.signal().map(|s| s.open)
					on_input = local.set_value(|s, v| { ..s, text: v })
					on_click = local.set_value(|s, _| { ..s, open: !s.open })
					on_dismiss = local.set_value(|s, _| { ..s, open: Bool.False })
					on_scroll = local.set_value(|s, _| s)
					items : List(Advanced.MenuItem(_))
					items = [
						MenuAction({ key: "save", label: Engine.const("Save"), on_select: on_dismiss, icon: IconGlyph(Save) }),
						MenuSeparator,
					]
					Advanced.scroll(
						{ axis: Y, on_scroll: Handle(on_scroll) },
						[
							Advanced.interactive_box(
								{
									a11y: Described({ role: Role(Button), name: "Toggle" }),
									paint: {
										fill: Token(ControlDefault),
										states: { hover_fill: Token(ControlSecondary) },
									},
									input: { focusable: Focusable, on_click: OnClick(on_click) },
								},
								[Advanced.text(text_sig, { style: { style: BodyStrong, color: Tone(Primary) } })],
							),
							Advanced.shape({
								a11y: Decorative,
								shape: { kind: Circle, fill: Token(AccentDefault), stroke: Token(StrokeControlDefault), stroke_width: 1.0 },
								layout: { w: Px(16.0), h: Px(16.0) },
							}),
							Advanced.image({
								a11y: Described({ role: Role(Image), name: "Preview" }),
								source: Asset("asset-ref:preview.png"),
								fit: Cover,
								layout: { w: Px(64.0), h: Px(64.0) },
							}),
							Advanced.text_edit({
								value: text_sig,
								on_input,
								a11y: Described({ role: Role(TextInput), name: "Search" }),
								placeholder: "Filter...",
								lines: SingleLine,
								editability: Editable,
							}),
							Advanced.canvas(
								{
									world: Engine.const(Geometry.WorldRect.{ x: 0.0, y: 0.0, w: 10.0, h: 10.0 }),
									a11y: Described({ role: Role(GraphicsDocument), name: "Diagram" }),
									viewport: Engine.const(Advanced.viewport_rest),
								},
								[
									Advanced.layer({
										key: "shapes",
										kind: Shapes(Engine.const(InlineGeometry(geom))),
										fill: Same(Engine.const(Color(Advanced.data_viz_hue(Advanced.data_viz_palette(Light), 0)))),
									}),
								],
							),
							Advanced.tooltip(
								{ text: Engine.const("Helpful tip") },
								Advanced.text_literal("Hover target", {}),
							),
							Advanced.flyout(
								{ open: open_sig, on_dismiss, label: Engine.const("Details") },
								Advanced.text_literal("Flyout body", {}),
							),
							Advanced.menu_surface(
								{ reference: "adv-menu", open: open_sig, on_dismiss, label: Engine.const("Actions") },
								items,
							),
							Advanced.dialog(
								{ title: Engine.const("Confirm"), open: open_sig, on_close_request: on_dismiss },
								Advanced.empty(),
							),
						],
					)
				},
			),
		),
	)
	mounted > 0
}
