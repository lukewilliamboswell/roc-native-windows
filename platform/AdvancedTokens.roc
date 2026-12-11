import FluentTokens
import Primitive
import SystemFacts

## Host-resolved Fluent 2 semantic `@token` unions, sRGB colors, data-viz
## palettes, and transition descriptors.
AdvancedTokens := [].{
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
		# Grid, drag-and-drop, and scrollbars
		GridBg,
		GridBorder,
		GridHeaderBg,
		GridHeaderText,
		GridHeaderHover,
		GridHeaderPressed,
		GridLine,
		GridRowBg,
		GridRowAlt,
		GridRowHover,
		GridRowSelected,
		GridCellSelected,
		GridCellFocus,
		GridStickyShadow,
		DndIndicator,
		DndTargetFill,
		DndGhostBorder,
		ScrollThumb,
		ScrollThumbHover,
		ScrollThumbPressed,
		ScrollTrack,
		# Data visualization
		Viz1,
		Viz2,
		Viz3,
		Viz4,
		Viz5,
		Viz6,
		Viz7,
		Viz8,
		VizSeq1,
		VizSeq2,
		VizSeq3,
		VizSeq4,
		VizSeq5,
		VizDiv1,
		VizDiv2,
		VizDiv3,
		VizDiv4,
		VizDiv5,
		VizPaper,
		VizGridline,
		VizAxis,
		VizLabel,
		VizTitle,
		VizCrosshair,
		VizPositive,
		VizNegative,
		VizBrushFill,
		VizBrushStroke,
		# Geographic map chrome
		MapWater,
		MapLand,
		MapLandStroke,
		MapSeparator,
		MapLabel,
		MapLabelHalo,
		MapSelection,
		MapScalebarBg,
		MapScalebarInk,
	]

	## Visual density scale for controls, spacing, rows, and typography.
	Density : FluentTokens.Density

	## Density-scaled DIP metrics matching `host/src/scene/tokens.rs::DensityMetrics`.
	DensityMetrics : FluentTokens.DensityMetrics

	## Constant DIP metric table for a [Density] preset.
	density_metrics : Density -> DensityMetrics
	density_metrics = FluentTokens.density_metrics

	## Host-resolved density-scaled DIP metric `@token` (`@size.*`, `@space.*`, `@text.*`).
	MetricToken : [
		SizeControlH,
		SizeControlSmH,
		SizeRowH,
		SizeNavItemH,
		SizeHeaderH,
		SizeToolbarH,
		SizeTabH,
		SizeStatusBarH,
		SizeIcon,
		SpacePadX,
		SpacePadY,
		SpaceCardPad,
		SpacePagePad,
		SpaceGap,
		SpaceGapSm,
		SpaceGapLg,
		TextBodySize,
		TextBodyLh,
		TextCaptionSize,
		TextCaptionLh,
	]

	## Encode a [MetricToken] to its exact `SceneTokens::resolve_metric_for` wire token string.
	encode_metric_token : MetricToken -> Str
	encode_metric_token = |metric| match metric {
		SizeControlH => "@size.control-h"
		SizeControlSmH => "@size.control-sm-h"
		SizeRowH => "@size.row-h"
		SizeNavItemH => "@size.nav-item-h"
		SizeHeaderH => "@size.header-h"
		SizeToolbarH => "@size.toolbar-h"
		SizeTabH => "@size.tab-h"
		SizeStatusBarH => "@size.status-bar-h"
		SizeIcon => "@size.icon"
		SpacePadX => "@space.pad-x"
		SpacePadY => "@space.pad-y"
		SpaceCardPad => "@space.card-pad"
		SpacePagePad => "@space.page-pad"
		SpaceGap => "@space.gap"
		SpaceGapSm => "@space.gap-sm"
		SpaceGapLg => "@space.gap-lg"
		TextBodySize => "@text.body-size"
		TextBodyLh => "@text.body-lh"
		TextCaptionSize => "@text.caption-size"
		TextCaptionLh => "@text.caption-lh"
	}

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
	## `Loop` (`Transform` only) repeats continuously from the identity transform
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
}

## DataVizPalette exposes eight distinct Okabe-Ito categorical hues and five-step sequential and diverging ramps for Light and Dark schemes.
expect {
	light = AdvancedTokens.data_viz_palette(Light)
	dark = AdvancedTokens.data_viz_palette(Dark)
	AdvancedTokens.data_viz_hues(light).len() == 8
		and AdvancedTokens.data_viz_hues(dark).len() == 8
		and light.sequential.len() == 5
		and light.diverging.len() == 5
		and AdvancedTokens.data_viz_hue(light, 0) == light.categorical_1
		and AdvancedTokens.data_viz_hue(light, 8) == light.categorical_1
		and light.categorical_1 != dark.categorical_1
}

## Every MetricToken encodes to its exact SceneTokens wire name and density_metrics scales across presets.
expect {
	pairs : List((AdvancedTokens.MetricToken, Str))
	pairs = [
		(SizeControlH, "@size.control-h"),
		(SizeControlSmH, "@size.control-sm-h"),
		(SizeRowH, "@size.row-h"),
		(SizeNavItemH, "@size.nav-item-h"),
		(SizeHeaderH, "@size.header-h"),
		(SizeToolbarH, "@size.toolbar-h"),
		(SizeTabH, "@size.tab-h"),
		(SizeStatusBarH, "@size.status-bar-h"),
		(SizeIcon, "@size.icon"),
		(SpacePadX, "@space.pad-x"),
		(SpacePadY, "@space.pad-y"),
		(SpaceCardPad, "@space.card-pad"),
		(SpacePagePad, "@space.page-pad"),
		(SpaceGap, "@space.gap"),
		(SpaceGapSm, "@space.gap-sm"),
		(SpaceGapLg, "@space.gap-lg"),
		(TextBodySize, "@text.body-size"),
		(TextBodyLh, "@text.body-lh"),
		(TextCaptionSize, "@text.caption-size"),
		(TextCaptionLh, "@text.caption-lh"),
	]
	pairs.len() == 20
		and pairs.all(|(m, expected)| AdvancedTokens.encode_metric_token(m) == expected)
		and AdvancedTokens.density_metrics(Compact).size_control_h == 24.0
		and AdvancedTokens.density_metrics(Standard).size_control_h == 32.0
		and AdvancedTokens.density_metrics(Comfortable).size_control_h == 38.0
}
