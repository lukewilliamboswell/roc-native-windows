import FluentTokens
import IconInternal
import Look
import Primitive
import SystemFacts

## Shared pure-Roc Fluent 2 paint, layout, typography, accessibility, and
## polymorphic wire-attribute recipes for `SignalsUi`, `Fluent*`, and `TeaUi`.
##
## Attribute names stay polymorphic over `from_quote`, so `SignalsUi` / `Fluent*`
## pass `Signals.attr` (compile-time `Signals.AttrName` validation) while `TeaUi`
## passes its zero-overhead `(Str, Str)` attribute constructor and both append
## directly into their own attribute lists without intermediate allocations.
UiAttrs := [].{

	# --- Core attribute primitives & shared constants ---

	## Append `mk(name, value)` unless `value` is empty.
	add_non_empty : List(a), (name, Str -> a), name, Str -> List(a)
	add_non_empty = |attrs, mk, name, value|
		if (value.is_empty()) attrs else attrs.append(mk(name, value))

	## Append `mk(name, value)` when `cond` is `Bool.True`.
	add_if : List(a), (name, Str -> a), Bool, name, Str -> List(a)
	add_if = |attrs, mk, cond, name, value|
		if (cond) attrs.append(mk(name, value)) else attrs

	## Append `mk(name, word)` unless `word` equals the host's usual default.
	add_set : List(a), (name, Str -> a), name, Str, Str -> List(a)
	add_set = |attrs, mk, name, word, usual_word|
		if (word == usual_word) attrs else attrs.append(mk(name, word))

	## Encode a `Bool` as `"true"` or `"false"`.
	bool_word : Bool -> Str
	bool_word = |value| if (value) "true" else "false"

	## Convert a string to `Absent` when empty, or `Present(s)`.
	optional_str : Str -> [Absent, Present(Str)]
	optional_str = |s| if (s.is_empty()) Absent else Present(s)

	## Hosted `@token` controls re-resolve fills directly on Light/Dark/accent
	## theme changes; skipping `fill` transitions prevents stale cross-theme mismatches.
	brush_fill_transitions : List(Primitive.Transition)
	brush_fill_transitions = []

	## Faster-tier transition list for hosted `@token` subtle buttons.
	faster_fill_transitions : List(Primitive.Transition)
	faster_fill_transitions = []

	## `host-scene` default text color (`#FFFFFFFF`), used to suppress redundant literal `color`.
	host_default_text_color : SystemFacts.Rgba
	host_default_text_color = SystemFacts.rgb(0xFF, 0xFF, 0xFF)

	## `host-scene` default placeholder color (`#FFFFFF8A`), used to suppress redundant literal `placeholder-color`.
	host_default_placeholder_color : SystemFacts.Rgba
	host_default_placeholder_color = SystemFacts.rgba(0xFF, 0xFF, 0xFF, 138)

	## Convert integer per-edge padding into `Primitive.Edges`.
	edges_from_u32 : { top : U32, right : U32, bottom : U32, left : U32 } -> Primitive.Edges
	edges_from_u32 = |e| Primitive.Edges.{
		top: e.top.to_f32(),
		right: e.right.to_f32(),
		bottom: e.bottom.to_f32(),
		left: e.left.to_f32(),
	}

	## Expand `Look.Padding` into `Primitive.Edges`.
	padding_dips : Look.Padding -> Primitive.Edges
	padding_dips = |padding| edges_from_u32(Look.padding_edges(padding))

	## Encode an optional DIP constraint (`0` => `Auto`, else `Px`).
	optional_px : U32 -> Primitive.Dim
	optional_px = |dip| if (dip == 0) Auto else Px(dip.to_f32())

	## Encode `Look.SizeSpec` as `"natural"`, `"<dip>"`, or `"fill"` (used by split pane).
	size_spec_word : Look.SizeSpec -> Str
	size_spec_word = |spec| match spec {
		Natural => "natural"
		Fixed(dip) => dip.to_str()
		Fill => "fill"
	}

	## Encode `Look.ControlHeight` as `"auto"`, `"<dip>"`, or `"fill"`.
	control_height_word : Look.ControlHeight -> Str
	control_height_word = |height| match height {
		AutoRows => "auto"
		Fixed(dip) => dip.to_str()
		Fill => "fill"
	}

	## Map a horizontal `Look.SizeSpec` onto an outer control `prim-box` column layout.
	control_width_layout : Look.SizeSpec -> Primitive.Layout
	control_width_layout = |width| match width {
		Natural => Primitive.Layout.{ dir: Column, w: Auto }
		Fixed(px) => Primitive.Layout.{ dir: Column, w: Px(px.to_f32()), shrink: 0.0 }
		Fill => Primitive.Layout.{ dir: Column, w: Pct(100.0) }
	}

	## Format a packaged-font optical size scale percentage (`50..=200`) as `"0.92"` / `"1.00"`.
	format_size_scale_pct : U16 -> Str
	format_size_scale_pct = |pct| {
		clamped = pct.max(50).min(200)
		whole = clamped // 100
		rem = clamped % 100
		rem_str = if (rem < 10) "0${rem.to_str()}" else rem.to_str()
		"${whole.to_str()}.${rem_str}"
	}

	## Convert a Segoe Fluent Icons `Glyph` into its single-character UTF-8 string.
	glyph_to_str : IconInternal.Glyph -> Str
	glyph_to_str = |glyph|
		hex_to_u32(IconInternal.glyph_code_hex(glyph))
			.map_ok(codepoint_to_utf8)
			?? ""

	## Encode a Unicode scalar value (`0..=0x10FFFF`, excluding UTF-16 surrogates) as UTF-8.
	codepoint_to_utf8 : U32 -> Str
	codepoint_to_utf8 = |cp|
		if cp == 0 or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) {
			""
		} else if cp <= 0x7F {
			Str.from_utf8([cp.to_u8_wrap()]) ?? ""
		} else if cp <= 0x7FF {
			b0 = (0xC0 + (cp // 64)).to_u8_wrap()
			b1 = (0x80 + (cp % 64)).to_u8_wrap()
			Str.from_utf8([b0, b1]) ?? ""
		} else if cp <= 0xFFFF {
			b0 = (0xE0 + (cp // 4096)).to_u8_wrap()
			b1 = (0x80 + ((cp // 64) % 64)).to_u8_wrap()
			b2 = (0x80 + (cp % 64)).to_u8_wrap()
			Str.from_utf8([b0, b1, b2]) ?? ""
		} else {
			b0 = (0xF0 + (cp // 262144)).to_u8_wrap()
			b1 = (0x80 + ((cp // 4096) % 64)).to_u8_wrap()
			b2 = (0x80 + ((cp // 64) % 64)).to_u8_wrap()
			b3 = (0x80 + (cp % 64)).to_u8_wrap()
			Str.from_utf8([b0, b1, b2, b3]) ?? ""
		}

	## Count Unicode scalar characters in a UTF-8 string (for `max_length` counters).
	count_unicode_scalars : Str -> U64
	count_unicode_scalars = |text| {
		var $count = 0.U64
		for b in text.to_utf8() {
			if (b < 0x80) or (b >= 0xC0) {
				$count = $count + 1
			}
		}
		$count
	}

	## Slugify an arbitrary label to lowercase ASCII kebab-case for stable IDs.
	slugify_id : Str -> Str
	slugify_id = |text| {
		var $out = List.with_capacity(text.count_utf8_bytes())
		var $last_dash = Bool.True
		for byte in text.to_utf8() {
			if (byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9') {
				$out = $out.append(byte)
				$last_dash = Bool.False
			} else if byte >= 'A' and byte <= 'Z' {
				$out = $out.append(byte + 32)
				$last_dash = Bool.False
			} else if !$last_dash {
				$out = $out.append('-')
				$last_dash = Bool.True
			}
		}
		raw = Str.from_utf8($out) ?? ""
		raw.drop_suffix("-")
	}

	## Derive deterministic `a11y-id` values for text field label and feedback linkage.
	text_field_a11y_id : Str, Str -> Str
	text_field_a11y_id = |label, suffix| {
		slug = slugify_id(label)
		if (slug.is_empty()) "field-${suffix}" else "field-${slug}-${suffix}"
	}

	# --- Layout & Window Recipes ---

	## Scroll bar overlay constants matching `FluentLayout` (`ScrollBarSize`, thumb, line).
	scroll_bar_dip : U32
	scroll_bar_dip = 12

	scroll_thumb_rest_dip : U32
	scroll_thumb_rest_dip = 2

	scroll_thumb_expanded_dip : U32
	scroll_thumb_expanded_dip = 6

	scroll_thumb_min_dip : U32
	scroll_thumb_min_dip = 30

	scroll_line_dip : U32
	scroll_line_dip = 16

	## Splitter strip thickness in DIPs.
	splitter_strip_dip : F64
	splitter_strip_dip = 16.0

	## Map stack fields onto a `prim-box` flex layout in the given direction (`Column` or `Row`).
	stack_layout : Primitive.Direction, { spacing : U32, pad : Primitive.Edges, stack_below : U32, align : Look.StackAlign, justify : Look.StackJustify } -> Primitive.Layout
	stack_layout = |dir, props| Primitive.Layout.{
		dir,
		gap: props.spacing.to_f32(),
		pad: props.pad,
		align: props.align,
		fill_w: Bool.True,
		justify: match props.justify {
			Start => Start
			Center => Center
			End => End
			SpaceBetween => Between
		},
		stack_below: if (dir == Row) props.stack_below.to_f32() else 0.0,
	}

	## Convenience overload accepting `Look.StackProps` directly.
	stack_layout_props : Primitive.Direction, Look.StackProps -> Primitive.Layout
	stack_layout_props = |dir, props| stack_layout(
		dir,
		{
			spacing: props.spacing,
			pad: padding_dips(props.padding),
			stack_below: props.stack_below,
			align: props.align,
			justify: props.justify,
		},
	)

	## Weighted flexible child wrapper layout (`flex`).
	flex_layout : U32 -> Primitive.Layout
	flex_layout = |weight| Primitive.Layout.{
		dir: Column,
		align: Stretch,
		fill_w: Bool.True,
		grow: weight.max(1).to_f32(),
		min_w: Px(0.0),
		min_h: Px(0.0),
	}

	## Flow-wrapping row container layout (`wrap`).
	wrap_layout : { spacing_x : U32, spacing_y : U32, pad : Primitive.Edges } -> Primitive.Layout
	wrap_layout = |props| Primitive.Layout.{
		dir: Row,
		col_gap: props.spacing_x.to_f32(),
		row_gap: props.spacing_y.to_f32(),
		pad: props.pad,
		align: Start,
		fill_w: Bool.True,
		wrap: Bool.True,
	}

	## Convenience overload accepting `Look.WinWrapProps` directly.
	wrap_layout_props : Look.WinWrapProps -> Primitive.Layout
	wrap_layout_props = |props| wrap_layout({
		spacing_x: props.spacing_x,
		spacing_y: props.spacing_y,
		pad: padding_dips(props.padding),
	})

	## Responsive equal-column CSS Grid container layout (`grid`).
	grid_layout : { columns : Look.GridColumns, column_gap : U32, row_gap : U32, pad : Primitive.Edges } -> Primitive.Layout
	grid_layout = |props| Primitive.Layout.{
		grid_tracks: match props.columns {
			FixedColumns(count) => [RepeatFixed(count.max(1).min(128).to_u16_wrap(), SimpleMinMax(MinPx(0.0), MaxFr(1.0)))]
			AutoFill({ min_width }) => [RepeatAutoFill(SimpleMinMax(MinPx(min_width.max(1).to_f32()), MaxFr(1.0)))]
		},
		col_gap: props.column_gap.to_f32(),
		row_gap: props.row_gap.to_f32(),
		pad: props.pad,
		align: Stretch,
		fill_w: Bool.True,
	}

	## Convenience overload accepting `Look.WinGridProps` directly.
	grid_layout_props : Look.WinGridProps -> Primitive.Layout
	grid_layout_props = |props| grid_layout({
		columns: props.columns,
		column_gap: props.column_gap,
		row_gap: props.row_gap,
		pad: padding_dips(props.padding),
	})

	## Extra wire attributes for `grid` (`spec-kind="grid"`).
	grid_extra_attrs : List(a), (name, Str -> a) -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	grid_extra_attrs = |attrs, mk| attrs.append(mk("spec-kind", "grid"))

	## Map panel sizing and padding onto a `prim-box` column layout.
	panel_layout : { pad : Primitive.Edges, width : Look.SizeSpec, min_width : U32, max_width : U32, height : Look.SizeSpec, min_height : U32 } -> Primitive.Layout
	panel_layout = |props| {
		base = Primitive.Layout.{
			dir: Column,
			align: Stretch,
			pad: props.pad,
			min_w: optional_px(props.min_width),
			max_w: optional_px(props.max_width),
			min_h: optional_px(props.min_height),
		}
		with_width = match props.width {
			Natural => base
			Fixed(dip) => { ..base, w: Px(dip.to_f32()), shrink: 0.0 }
			Fill => { ..base, w: Pct(100.0) }
		}
		match props.height {
			Natural => with_width
			Fixed(dip) => { ..with_width, h: Px(dip.to_f32()) }
			Fill => { ..with_width, grow: 1.0, min_h: Px(props.min_height.to_f32()) }
		}
	}

	## Convenience overload accepting `Look.PanelProps` directly.
	panel_layout_props : Look.PanelProps -> Primitive.Layout
	panel_layout_props = |props| panel_layout({
		pad: padding_dips(props.padding),
		width: props.width,
		min_width: props.min_width,
		max_width: props.max_width,
		height: props.height,
		min_height: props.min_height,
	})

	## Resolve a hosted panel's paint using host-resolved `@token` fills and strokes.
	panel_paint : [Inset, Elevated, AccentTint, Transparent, ShaderSurface(_)], Look.PanelBorder, U32 -> Primitive.Paint
	panel_paint = |surface, border, radius| {
		fill_token = match surface {
			Transparent => ""
			Inset => "@layer.default"
			Elevated | ShaderSurface(_) => "@card.default"
			AccentTint => "@badge.accent.fill"
		}
		(border_token, border_width) = match border {
			NoBorder => ("", 0.0)
			Subtle => ("@stroke.card.default", 1.0)
			Outline => ("@stroke.surface", 1.0)
		}
		Primitive.Paint.{
			fill_token,
			border_token,
			border_width: Uniform(border_width),
			radius: radius.to_f32(),
		}
	}

	## Encode shader scalar parameters as newline-separated `name=value` lines.
	encode_shader_parameters : List(Look.ShaderParameter) -> Str
	encode_shader_parameters = |parameters| Str.join_with(
		parameters.map(
			|parameter|
				if parameter.name.contains("=") or parameter.name.contains("\n") or parameter.name.contains("\r") {
					"invalid shader parameter"
				} else {
					"${parameter.name}=${parameter.value.to_str()}"
				},
		),
		"\n",
	)

	## Encode a shader panel backdrop as `shader\n<asset>[\n<params>]`.
	encode_shader_backdrop : { shader : Str, parameters : List(Look.ShaderParameter) } -> Str
	encode_shader_backdrop = |props|
		if props.parameters.is_empty() {
			"shader\n${props.shader}"
		} else {
			"shader\n${props.shader}\n${encode_shader_parameters(props.parameters)}"
		}

	## Extra wire attributes for `panel` (`spec-kind="panel"`, optional `backdrop` and `data-testid`).
	panel_extra_attrs : List(a), (name, Str -> a), [Inset, Elevated, AccentTint, Transparent, ShaderSurface({ shader : Str, parameters : List(Look.ShaderParameter) })], Str -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	panel_extra_attrs = |attrs, mk, surface, tid| {
		with_kind = attrs.append(mk("spec-kind", "panel"))
		with_backdrop = match surface {
			ShaderSurface(shader) => with_kind.append(mk("backdrop", encode_shader_backdrop(shader)))
			_ => with_kind
		}
		add_non_empty(with_backdrop, mk, "data-testid", tid)
	}

	## Convenience overload accepting `Look.PanelProps` directly.
	panel_extra_attrs_props : List(a), (name, Str -> a), Look.PanelProps -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	panel_extra_attrs_props = |attrs, mk, props| {
		surface = match props.surface {
			Inset => Inset
			Elevated => Elevated
			AccentTint => AccentTint
			Transparent => Transparent
			ShaderSurface(s) => ShaderSurface({ shader: s.shader, parameters: s.parameters })
		}
		panel_extra_attrs(attrs, mk, surface, props.test_id)
	}

	## Map `Look.ScrollAxis` onto `Primitive.ScrollAxis`.
	scroll_axis : Look.ScrollAxis -> Primitive.ScrollAxis
	scroll_axis = |axis| match axis {
		Vertical => Y
		Horizontal => X
		Both => Both
	}

	## Map scroll view sizing and padding onto its `prim-scroll` viewport layout.
	scroll_view_layout : { height : Look.SizeSpec, width : Look.SizeSpec, pad : Primitive.Edges, min_height : U32, max_height : U32 } -> Primitive.Layout
	scroll_view_layout = |props| {
		base = Primitive.Layout.{
			dir: Column,
			align: Stretch,
			pad: props.pad,
			min_w: Px(0.0),
			min_h: Px(props.min_height.to_f32()),
			max_h: optional_px(props.max_height),
		}
		with_height = match props.height {
			Natural => base
			Fixed(dip) => { ..base, h: Px(dip.to_f32()) }
			Fill => { ..base, grow: 1.0 }
		}
		match props.width {
			Natural => with_height
			Fixed(dip) => { ..with_height, w: Px(dip.to_f32()) }
			Fill => { ..with_height, w: Pct(100.0) }
		}
	}

	## Convenience overload accepting `Look.WinScrollProps` directly.
	scroll_view_layout_props : Look.WinScrollProps -> Primitive.Layout
	scroll_view_layout_props = |props| scroll_view_layout({
		height: props.height,
		width: props.width,
		pad: padding_dips(props.padding),
		min_height: props.min_height,
		max_height: props.max_height,
	})

	## Canonical `spec-kind="scroll-view"` and Fluent 2 overlay scrollbar `sv-*` wire attributes.
	scroll_view_extra_attrs : List(a), (name, Str -> a) -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	scroll_view_extra_attrs = |attrs, mk| {
		base = if (attrs.is_empty()) List.with_capacity(12) else attrs
		base
			.append(mk("spec-kind", "scroll-view"))
			.append(mk("sv-bar", "12"))
			.append(mk("sv-margin", "1"))
			.append(mk("sv-thumb-rest", "2"))
			.append(mk("sv-thumb-expanded", "6"))
			.append(mk("sv-thumb-min", "30"))
			.append(mk("sv-line", "16"))
			.append(mk("sv-expand-delay", "400"))
			.append(mk("sv-contract-delay", "500"))
			.append(mk("sv-expand-ms", "167"))
			.append(mk("sv-fade-ms", "83"))
			.append(mk("sv-hide-delay", "2000"))
	}

	## Outer container layout for a Fluent `split_pane`.
	split_pane_layout : Look.SplitOrientation, Look.SizeSpec -> Primitive.Layout
	split_pane_layout = |orientation, height| {
		base = Primitive.Layout.{
			dir: if (orientation == Horizontal) Row else Column,
			align: Stretch,
			fill_w: Bool.True,
			min_w: Px(0.0),
			min_h: Px(0.0),
		}
		match height {
			Natural => base
			Fixed(dip) => { ..base, h: Px(dip.to_f32()) }
			Fill => { ..base, grow: 1.0 }
		}
	}

	## Extra wire attributes for an uncontrolled `split_pane` matching `FluentLayout.hosted_uncontrolled_split_pane`.
	split_pane_extra_attrs : List(a), (name, Str -> a), { orientation : Look.SplitOrientation, initial_primary : U32, min_primary : U32, min_secondary : U32, height : Look.SizeSpec } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	split_pane_extra_attrs = |attrs, mk, props|
		attrs
			.append(mk("spec-kind", "split-pane"))
			.append(mk("split-orientation", if (props.orientation == Horizontal) "horizontal" else "vertical"))
			.append(mk("split-initial-primary", props.initial_primary.to_str()))
			.append(mk("split-min-primary", props.min_primary.to_str()))
			.append(mk("split-min-secondary", props.min_secondary.to_str()))
			.append(mk("split-height", size_spec_word(props.height)))

	## Convenience overload accepting `Look.SplitPaneProps` directly.
	split_pane_extra_attrs_props : List(a), (name, Str -> a), Look.SplitPaneProps -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	split_pane_extra_attrs_props = |attrs, mk, props| split_pane_extra_attrs(
		attrs,
		mk,
		{
			orientation: props.orientation,
			initial_primary: props.initial_primary,
			min_primary: props.min_primary,
			min_secondary: props.min_secondary,
			height: props.height,
		},
	)

	## Flex layouts of both pane slots inside a `split_pane`.
	split_pane_child_layout : Look.SplitValue, [Expanded, FirstCollapsed, SecondCollapsed], Look.SplitOrientation, U32, U32 -> { first : Primitive.Layout, second : Primitive.Layout }
	split_pane_child_layout = |value, collapse, orientation, min_first, min_second| {
		slot = |basis, grow, minimum| {
			base = Primitive.Layout.{ dir: Column, align: Stretch, grow: grow.to_f32_wrap(), shrink: 1.0 }
			match orientation {
				Horizontal => { ..base, w: Px(basis.to_f32_wrap()), min_w: Px(minimum.to_f32_wrap()) }
				Vertical => { ..base, h: Px(basis.to_f32_wrap()), min_h: Px(minimum.to_f32_wrap()) }
			}
		}
		filling = slot(0.0, 1.0, 0.0)
		match collapse {
			FirstCollapsed => { first: filling, second: filling }
			SecondCollapsed => { first: filling, second: filling }
			Expanded => {
				ratio = unit_clamp(value.ratio)
				offset = value.offset
				(first_basis, second_basis) =
					if offset >= 0.0 {
						(if (ratio < 1.0) offset / (1.0 - ratio) else offset, 0.0)
					} else {
						(0.0, if (ratio > 0.0) -offset / ratio else -offset)
					}
				{
					first: slot(first_basis, ratio, min_first.to_f64()),
					second: slot(second_basis, 1.0 - ratio, min_second.to_f64()),
				}
			}
		}
	}

	## Build an initial `Look.SplitValue` from a `Look.SplitInitial`.
	split_value : Look.SplitInitial -> Look.SplitValue
	split_value = |initial| match initial {
		Ratio(ratio) => { ratio: unit_clamp(ratio), offset: 0.0, extent: Unmeasured }
		Primary(dip) => { ratio: 0.0, offset: dip.to_f64(), extent: Unmeasured }
	}

	## Clamp a `Look.SplitValue` against pane minimums (and measured extent when known).
	clamp_split_value : Look.SplitValue, U32, U32 -> Look.SplitValue
	clamp_split_value = |value, min_first, min_second| {
		low = min_first.to_f64()
		ratio = unit_clamp(value.ratio)
		normalized = { ..value, ratio }
		first_len =
			if normalized.ratio == 0.0 {
				Length(normalized.offset)
			} else {
				match normalized.extent {
					Measured(total) => Length(normalized.ratio * (total - splitter_strip_dip).max(0.0) + normalized.offset)
					Unmeasured => Unknown
				}
			}
		match first_len {
			Length(length) => {
				high = match normalized.extent {
					Measured(total) => (total - splitter_strip_dip - min_second.to_f64()).max(low)
					Unmeasured => length.max(low)
				}
				{ ..normalized, ratio: 0.0, offset: length.max(low).min(high) }
			}
			Unknown =>
				if ratio == 1.0 {
					{ ..normalized, offset: normalized.offset.min(-min_second.to_f64()) }
				} else {
					normalized
				}
		}
	}

	## Hairline 1 DIP divider layout (`Horizontal` or `Vertical`).
	divider_layout : Look.DividerOrientation -> Primitive.Layout
	divider_layout = |orientation| match orientation {
		Horizontal => Primitive.Layout.{ w: Pct(100.0), h: Px(1.0), min_h: Px(1.0) }
		Vertical => Primitive.Layout.{ w: Px(1.0), min_w: Px(1.0), h: Pct(100.0) }
	}

	## Hairline divider paint (`@stroke.divider`).
	divider_paint : Primitive.Paint
	divider_paint = Primitive.Paint.{ fill_token: "@stroke.divider" }

	## Map a Fluent text style to its host `text-style` shortcut word.
	text_style_word : Look.FluentTextStyle -> Str
	text_style_word = |style| match style {
		Body => "body"
		BodyStrong => "body-strong"
		Caption => "caption"
		Heading => "heading"
		Subtitle => "subtitle"
		Title => "title"
		Display => "display"
		Monospace => "monospace"
	}

	## Map a Fluent text tone to its host `text-tone` shortcut word (`PositiveText` => `"success"`).
	text_tone_word : Look.TextTone -> Str
	text_tone_word = |tone| match tone {
		PrimaryText => "primary"
		SecondaryText => "secondary"
		AccentText => "accent"
		PositiveText => "success"
		WarningText => "warning"
		CriticalText => "critical"
	}

	## Layout of a hosted Fluent `text` node (`Natural` => default, `Fill` => `100%`).
	text_layout : [Natural, Fill] -> Primitive.Layout
	text_layout = |width| match width {
		Natural => Primitive.Layout.{}
		Fill => Primitive.Layout.{ w: Pct(100.0) }
	}

	## Resolve a hosted label's static `Primitive.TextPaint` matching `FluentLayout.static_text_paint`.
	text_paint : Look.FluentTextProps -> Primitive.TextPaint
	text_paint = |props| {
		(weight, slant) = match props.font {
			SystemFont => (400, Normal)
			PackagedFont(font) =>
				match font.face {
					Regular => (400, Normal)
					Bold => (700, Normal)
					Italic => (400, Italic)
					BoldItalic => (700, Italic)
				}
		}
		Primitive.TextPaint.{
			text_style: text_style_word(props.style),
			text_tone: text_tone_word(props.tone),
			font_weight: weight,
			align: props.align,
			wrap: match props.overflow {
				Wrap => Wrap
				EllipsizeEnd => Ellipsis
			},
			slant,
			numerals: props.numerals,
		}
	}

	## Append packaged-font wire attributes (`font-asset`, `font-family`, `font-face`, optional `font-size-scale`).
	text_font_attrs : List(a), (name, Str -> a), [SystemFont, PackagedFont({ asset : Str, family : Str, face : [Regular, Bold, Italic, BoldItalic], size_scale_pct : U16 })] -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	text_font_attrs = |attrs, mk, font| match font {
		SystemFont => attrs
		PackagedFont(packaged) => {
			face_word = match packaged.face {
				Regular => "regular"
				Bold => "bold"
				Italic => "italic"
				BoldItalic => "bold-italic"
			}
			base = attrs
				.append(mk("font-asset", packaged.asset))
				.append(mk("font-family", packaged.family))
				.append(mk("font-face", face_word))
			add_if(base, mk, packaged.size_scale_pct != 100, "font-size-scale", format_size_scale_pct(packaged.size_scale_pct))
		}
	}

	## Append extra wire attributes for `hosted_text_with` (`spec-kind="text"`, optional `fill="true"`, packaged font attrs).
	text_extra_attrs : List(a), (name, Str -> a), Look.FluentTextProps -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	text_extra_attrs = |attrs, mk, props| {
		font = match props.font {
			SystemFont => SystemFont
			PackagedFont(p) => PackagedFont({ asset: p.asset, family: p.family, face: p.face, size_scale_pct: p.size_scale_pct })
		}
		attrs
			.append(mk("spec-kind", "text"))
			|> add_if(mk, props.width == Fill, "fill", "true")
			|> text_font_attrs(mk, font)
	}

	## Encode `Look.WinAnnouncement` as its spec attribute word.
	announcement_word : Look.WinAnnouncement -> Str
	announcement_word = |announcement| match announcement {
		Quiet => "quiet"
		Polite => "polite"
		Assertive => "assertive"
	}

	## Accessibility of a status label: `Role::Status` with quiet, polite, or assertive live politeness.
	status_a11y : Look.WinAnnouncement -> Primitive.A11y
	status_a11y = |announcement| Primitive.A11y.{
		role: Role(Status),
		live: match announcement {
			Quiet => Off
			Polite => Polite
			Assertive => Assertive
		},
	}

	## Append full static wire attributes for `status_text` (layout, text paint, a11y, `spec-kind`, `announcement`, fill & font).
	status_text_attrs : List(a), (name, Str -> a), Look.WinStatusTextProps -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	status_text_attrs = |attrs, mk, props| {
		font = match props.text.font {
			SystemFont => SystemFont
			PackagedFont(p) => PackagedFont({ asset: p.asset, family: p.family, face: p.face, size_scale_pct: p.size_scale_pct })
		}
		attrs
			|> Primitive.append_static_layout_attrs_with(text_layout(props.text.width), mk)
			|> Primitive.append_static_text_paint_attrs_with(text_paint(props.text), mk)
			|> Primitive.append_static_a11y_attrs_with(status_a11y(props.announcement), mk)
			.append(mk("spec-kind", "status-text"))
			.append(mk("announcement", announcement_word(props.announcement)))
			|> add_if(mk, props.text.width == Fill, "fill", "true")
			|> text_font_attrs(mk, font)
	}

	## Flexible spacer layout (`grow: 1.0`).
	spacer_layout : Primitive.Layout
	spacer_layout = Primitive.Layout.{ grow: 1.0 }

	## Wrapper box layout for `test_id`.
	test_id_layout : Primitive.Layout
	test_id_layout = Primitive.Layout.{ dir: Column, align: Stretch }

	## Append `data-testid` when `id` is non-empty.
	test_id_attrs : List(a), (name, Str -> a), Str -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	test_id_attrs = |attrs, mk, id| add_non_empty(attrs, mk, "data-testid", id)

	## Map media image fit (`Stretch` | `Contain`) onto `Primitive.ImageFit`.
	image_fit_prim : [Stretch, Contain] -> Primitive.ImageFit
	image_fit_prim = |fit| match fit {
		Stretch => Fill
		Contain => Contain
	}

	## Map media image fit (`Stretch` | `Contain`) onto its spec attribute word.
	image_fit_word : [Stretch, Contain] -> Str
	image_fit_word = |fit| match fit {
		Stretch => "stretch"
		Contain => "contain"
	}

	## Fixed-size `prim-image` layout.
	image_layout : U32, U32 -> Primitive.Layout
	image_layout = |width, height| Primitive.Layout.{
		w: Px(width.to_f32()),
		h: Px(height.to_f32()),
		shrink: 0.0,
	}

	## Append static graphic accessibility attributes for `image`, `asset_image`, and `shader_view`.
	graphic_description_attrs : List(a), (name, Str -> a), [Decorative, Described({ label : Str, details : Str })] -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	graphic_description_attrs = |attrs, mk, description| match description {
		Decorative =>
			attrs
				|> Primitive.append_static_a11y_attrs_with(Primitive.A11y.{ hidden: Bool.True }, mk)
				.append(mk("graphic-kind", "decorative"))
		Described({ label, details }) =>
			attrs
				|> Primitive.append_static_a11y_attrs_with(Primitive.A11y.{ role: Role(Image) }, mk)
				.append(mk("graphic-kind", "described"))
				.append(mk("label", label))
				.append(mk("a11y-name", label))
				.append(mk("graphic-details", details))
				|> add_non_empty(mk, "a11y-description", details)
	}

	## Full static wire attributes for `hosted_asset_image` (`prim-image` with `spec-kind="asset-image"`).
	asset_image_attrs : List(a), (name, Str -> a), { asset : Str, width : U32, height : U32, fit : [Stretch, Contain], description : [Decorative, Described({ label : Str, details : Str })] } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	asset_image_attrs = |attrs, mk, props| {
		prim_fit = image_fit_prim(props.fit)
		attrs
			|> add_if(mk, prim_fit != Contain, "image-fit", Primitive.encode_image_fit(prim_fit))
			|> Primitive.append_static_layout_attrs_with(image_layout(props.width, props.height), mk)
			.append(mk("spec-kind", "asset-image"))
			.append(mk("asset", props.asset))
			.append(mk("graphic-present", bool_word(!props.asset.is_empty())))
			.append(mk("width", props.width.to_str()))
			.append(mk("height", props.height.to_str()))
			.append(mk("fit", image_fit_word(props.fit)))
			|> graphic_description_attrs(mk, props.description)
	}

	## Full static wire attributes for `hosted_image` (`prim-image` with `spec-kind="image"`).
	image_attrs : List(a), (name, Str -> a), { width : U32, height : U32, fit : [Stretch, Contain], present : Bool, description : [Decorative, Described({ label : Str, details : Str })] } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	image_attrs = |attrs, mk, props| {
		prim_fit = image_fit_prim(props.fit)
		attrs
			|> add_if(mk, prim_fit != Contain, "image-fit", Primitive.encode_image_fit(prim_fit))
			|> Primitive.append_static_layout_attrs_with(image_layout(props.width, props.height), mk)
			.append(mk("spec-kind", "image"))
			.append(mk("width", props.width.to_str()))
			.append(mk("height", props.height.to_str()))
			.append(mk("fit", image_fit_word(props.fit)))
			.append(mk("graphic-present", bool_word(props.present)))
			|> graphic_description_attrs(mk, props.description)
	}

	## Full static wire attributes for `hosted_shader_view` (`prim-image` with `spec-kind="shader-view"`).
	shader_view_attrs : List(a), (name, Str -> a), { shader : Str, width : [Fixed(U32), Fill], height : U32, texture : Str, second_texture : Str, parameters : List(Look.ShaderParameter), sampling : [Nearest, Linear], description : [Decorative, Described({ label : Str, details : Str })] } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	shader_view_attrs = |attrs, mk, props| {
		layout = Primitive.Layout.{
			w: match props.width {
				Fixed(dip) => Px(dip.to_f32())
				Fill => Pct(100.0)
			},
			h: Px(props.height.to_f32()),
		}
		width_word = match props.width {
			Fixed(dip) => dip.to_str()
			Fill => "fill"
		}
		attrs
			.append(mk("image-fit", "fill"))
			|> Primitive.append_static_layout_attrs_with(layout, mk)
			.append(mk("spec-kind", "shader-view"))
			.append(mk("shader", props.shader))
			.append(mk("width", width_word))
			.append(mk("height", props.height.to_str()))
			.append(mk("texture", props.texture))
			.append(mk("second-texture", props.second_texture))
			.append(mk("parameters", encode_shader_parameters(props.parameters)))
			.append(mk("sampling", if (props.sampling == Nearest) "nearest" else "linear"))
			|> graphic_description_attrs(mk, props.description)
	}

	## Layout for `hosted_file_drop_target`.
	file_drop_target_layout : Look.DropTargetStyle -> Primitive.Layout
	file_drop_target_layout = |style| match style {
		DropZone => Primitive.Layout.{
			dir: Column,
			gap: 6.0,
			pad: Primitive.edges_all(12.0),
			align: Stretch,
			w: Pct(100.0),
			min_w: Px(0.0),
			min_h: Px(0.0),
		}
		Borderless => Primitive.Layout.{
			dir: Column,
			align: Stretch,
			w: Pct(100.0),
			min_w: Px(0.0),
			min_h: Px(0.0),
		}
	}

	## Paint for `hosted_file_drop_target`.
	file_drop_target_paint : Look.DropTargetStyle, U32 -> Primitive.Paint
	file_drop_target_paint = |style, radius| match style {
		DropZone => Primitive.Paint.{
			fill_token: "@layer.default",
			border_token: "@stroke.control.default",
			border_width: Uniform(1.0),
			radius: radius.to_f32(),
			hover_fill: "@card.secondary",
			hover_border: "@accent.default",
			focus_border: "@stroke.focus.outer",
		}
		Borderless => Primitive.Paint.{
			radius: radius.to_f32(),
			hover_border: "@accent.default",
			focus_border: "@stroke.focus.outer",
		}
	}

	## Static accessibility of `hosted_file_drop_target` (`Role::Region`).
	file_drop_target_a11y : Primitive.A11y
	file_drop_target_a11y = Primitive.A11y.{ role: Role(Region) }

	## Extra wire attributes for `file_drop_target`.
	file_drop_target_extra_attrs : List(a), (name, Str -> a), Look.DropTargetStyle, Look.LabelVisibility -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	file_drop_target_extra_attrs = |attrs, mk, style, label_visibility|
		attrs
			.append(mk("spec-kind", "file-drop-target"))
			.append(mk("drop-style", if (style == Borderless) "borderless" else "drop-zone"))
			.append(mk("label-visibility", if (label_visibility == AccessibleOnly) "accessible-only" else "visible"))

	## Window scroll body layout matching `SignalsUi.window`.
	window_scroll_layout : Primitive.Layout
	window_scroll_layout = Primitive.Layout.{
		dir: Column,
		align: Stretch,
		w: Pct(100.0),
		grow: 1.0,
		shrink: 1.0,
		min_h: Px(0.0),
	}

	## Window main column layout matching `SignalsUi.window`.
	window_main_column_layout : Primitive.Layout
	window_main_column_layout = Primitive.Layout.{
		dir: Column,
		align: Stretch,
		w: Pct(100.0),
		h: Pct(100.0),
		min_w: Px(0.0),
		min_h: Px(0.0),
	}

	## Window toast overlay layer layout matching `SignalsUi.window`.
	window_toast_layer_layout : Primitive.Layout
	window_toast_layer_layout = Primitive.Layout.{
		dir: Stack,
		pos: Absolute,
		inset: Primitive.Insets.{ top: Px(0.0), right: Px(0.0), bottom: Px(0.0), left: Px(0.0) },
		align: Stretch,
		justify: Start,
	}

	## Window root frame stack layout matching `SignalsUi.window`.
	window_frame_layout : Primitive.Layout
	window_frame_layout = Primitive.Layout.{
		dir: Stack,
		align: Stretch,
		w: Pct(100.0),
		h: Pct(100.0),
		min_w: Px(0.0),
		min_h: Px(0.0),
	}

	## Append `appearance` and `backdrop` wire attributes for `ui-window`.
	window_appearance_attrs : List(a), (name, Str -> a), Look.AppearanceProps -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	window_appearance_attrs = |attrs, mk, appearance|
		attrs
			.append(mk("appearance", Look.appearance_word(appearance)))
			.append(mk("backdrop", Look.backdrop_word(appearance.backdrop)))

	## Append `min-size` and `max-size` wire attributes for `ui-window`.
	window_bounds_attrs : List(a), (name, Str -> a), Look.WinWindowBounds, Look.WinWindowBounds -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	window_bounds_attrs = |attrs, mk, min_size, max_size|
		attrs
			.append(mk("min-size", Look.win_window_bounds_word(min_size)))
			.append(mk("max-size", Look.win_window_bounds_word(max_size)))

	## Append `startup-position`, `startup-state`, and `startup-size` wire attributes for `ui-window`.
	window_startup_attrs : List(a), (name, Str -> a), Look.WinWindowStartup -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	window_startup_attrs = |attrs, mk, startup|
		attrs
			.append(mk("startup-position", Look.win_startup_position_word(startup.position)))
			.append(mk("startup-state", Look.win_startup_state_word(startup.state)))
			.append(mk("startup-size", Look.win_startup_size_word(startup.size)))

	## Append `window-title` wire attribute for `ui-window`.
	window_title_attrs : List(a), (name, Str -> a), Look.WinWindowTitle -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	window_title_attrs = |attrs, mk, title|
		attrs.append(mk("window-title", Look.win_window_title_word(title)))

	## Append all static wire attributes for `ui-window` (exact parity with `SignalsUi.window`).
	window_attrs : List(a), (name, Str -> a), { appearance : Look.AppearanceProps, taskbar_progress : Look.Progress, title : Look.WinWindowTitle, visibility : Look.WinWindowVisibility, min_size : Look.WinWindowBounds, max_size : Look.WinWindowBounds, startup : Look.WinWindowStartup } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	window_attrs = |attrs, mk, props|
		attrs
			|> window_appearance_attrs(mk, props.appearance)
			.append(mk("taskbar-progress", Look.win_progress_word(props.taskbar_progress)))
			|> window_title_attrs(mk, props.title)
			.append(mk("window-visibility", Look.win_window_visibility_word(props.visibility)))
			|> window_bounds_attrs(mk, props.min_size, props.max_size)
			|> window_startup_attrs(mk, props.startup)

	# --- Fluent 2 Control Recipes ---

	## Canonical token recipe for a Fluent 2 push button.
	ButtonRecipe : {
		paint : Primitive.Paint,
		fg_rest : Str,
		fg_hover : Str,
		fg_pressed : Str,
		fg_disabled : Str,
	}

	## Resolve Fluent 2 hosted push button paint and foreground tokens (`Standard`, `Accent`, `Subtle`, `Critical`).
	button_recipe : Look.ButtonEmphasis, [Standard, WindowDefault] -> ButtonRecipe
	button_recipe = |emphasis, enter_action| match emphasis {
		Standard => {
			rest_border = if (enter_action == WindowDefault) "@accent.default" else "@stroke.control.default"
			{
				paint: Primitive.Paint.{
					fill_token: "@control.default",
					hover_fill: "@control.secondary",
					pressed_fill: "@control.tertiary",
					disabled_fill: "@control.disabled",
					border_token: rest_border,
					hover_border: rest_border,
					pressed_border: "@stroke.control.default",
					disabled_border: "@stroke.control.disabled",
					focus_border: "@stroke.focus.outer",
					border_width: Uniform(1.0),
					radius: 4.0,
					clip: Bool.True,
					transitions: brush_fill_transitions,
				},
				fg_rest: "@text.primary",
				fg_hover: "@text.primary",
				fg_pressed: "@text.secondary",
				fg_disabled: "@text.disabled",
			}
		}
		Accent => {
			paint: Primitive.Paint.{
				fill_token: "@accent.default",
				hover_fill: "@accent.secondary",
				pressed_fill: "@accent.tertiary",
				disabled_fill: "@accent.disabled",
				border_token: "@stroke.control.on-accent.default",
				hover_border: "@stroke.control.on-accent.default",
				pressed_border: "@subtle.transparent",
				disabled_border: "@subtle.transparent",
				focus_border: "@stroke.focus.outer",
				border_width: Uniform(1.0),
				radius: 4.0,
				clip: Bool.True,
				transitions: brush_fill_transitions,
			},
			fg_rest: "@text.on-accent",
			fg_hover: "@text.on-accent",
			fg_pressed: "@text.on-accent.secondary",
			fg_disabled: "@text.on-accent.disabled",
		}
		Subtle => {
			paint: Primitive.Paint.{
				fill_token: "@subtle.transparent",
				hover_fill: "@subtle.secondary",
				pressed_fill: "@subtle.tertiary",
				disabled_fill: "@subtle.disabled",
				border_token: "@subtle.transparent",
				hover_border: "@subtle.secondary",
				pressed_border: "@subtle.tertiary",
				disabled_border: "@subtle.disabled",
				focus_border: "@stroke.focus.outer",
				border_width: Uniform(1.0),
				radius: 4.0,
				clip: Bool.True,
				transitions: brush_fill_transitions,
			},
			fg_rest: "@text.primary",
			fg_hover: "@text.primary",
			fg_pressed: "@text.secondary",
			fg_disabled: "@text.disabled",
		}
		Critical => {
			paint: Primitive.Paint.{
				fill_token: "@critical.default",
				hover_fill: "@critical.secondary",
				pressed_fill: "@critical.tertiary",
				disabled_fill: "@critical.disabled",
				border_token: "@stroke.control.on-accent.default",
				hover_border: "@stroke.control.on-accent.default",
				pressed_border: "@subtle.transparent",
				disabled_border: "@subtle.transparent",
				focus_border: "@stroke.focus.outer",
				border_width: Uniform(1.0),
				radius: 4.0,
				clip: Bool.True,
				transitions: brush_fill_transitions,
			},
			fg_rest: "@critical.text",
			fg_hover: "@critical.text",
			fg_pressed: "@critical.text.secondary",
			fg_disabled: "@text.on-accent.disabled",
		}
	}

	## Base layout for a hosted Fluent 2 push button.
	button_layout : Primitive.Layout
	button_layout = Primitive.Layout.{
		dir: Row,
		align: Center,
		justify: Center,
		shrink: 0.0,
		min_h_token: "@size.control-h",
	}

	## Dynamic `layout-pad` token string for a button (square for icon-only, padded for labeled).
	button_pad_str : Bool, Bool -> Str
	button_pad_str = |has_glyph, has_title|
		if (has_glyph and !has_title) "@space.pad-y,@space.pad-y,@space.pad-y,@space.pad-y" else "@space.pad-y,@space.pad-x,@space.pad-y,@space.pad-x"

	## Glyph `Primitive.TextPaint` inside a hosted push button.
	button_glyph_text_paint : ButtonRecipe -> Primitive.TextPaint
	button_glyph_text_paint = |r| Primitive.TextPaint.{
		font_family: "Segoe Fluent Icons",
		font_size: 16.0,
		color_token: r.fg_rest,
		hover_color: r.fg_hover,
		pressed_color: r.fg_pressed,
		disabled_color: r.fg_disabled,
		align: Center,
		wrap: NoWrap,
	}

	## Label `Primitive.TextPaint` inside a hosted push button.
	button_label_text_paint : ButtonRecipe -> Primitive.TextPaint
	button_label_text_paint = |r| Primitive.TextPaint.{
		text_style: "body",
		color_token: r.fg_rest,
		hover_color: r.fg_hover,
		pressed_color: r.fg_pressed,
		disabled_color: r.fg_disabled,
		align: Center,
		wrap: Ellipsis,
	}

	## Hosted Fluent 2 HyperlinkButton layout.
	link_layout : Primitive.Layout
	link_layout = Primitive.Layout.{
		dir: Row,
		pad: Primitive.Edges.{ top: 6.0, right: 12.0, bottom: 7.0, left: 12.0 },
		align: Center,
		justify: Center,
		shrink: 0.0,
		min_h: Px(32.0),
	}

	## Hosted Fluent 2 HyperlinkButton paint.
	link_paint : Primitive.Paint
	link_paint = Primitive.Paint.{
		fill_token: "@subtle.transparent",
		hover_fill: "@subtle.secondary",
		pressed_fill: "@subtle.tertiary",
		disabled_fill: "@subtle.disabled",
		border_token: "@subtle.transparent",
		focus_border: "@stroke.focus.outer",
		border_width: Uniform(1.0),
		radius: 4.0,
		transitions: brush_fill_transitions,
	}

	## Hosted Fluent 2 HyperlinkButton label text paint.
	link_text_paint : Primitive.TextPaint
	link_text_paint = Primitive.TextPaint.{
		text_style: "body",
		color_token: "@text.accent",
		hover_color: "@text.accent.secondary",
		pressed_color: "@text.accent.tertiary",
		disabled_color: "@text.disabled",
		align: Start,
		wrap: Ellipsis,
	}

	## Semantic foreground `@text.*` token for icons, cells, and statuses.
	semantic_text_token : Look.SemanticTone -> Str
	semantic_text_token = |tone| match tone {
		Primary => "@text.primary"
		Secondary => "@text.secondary"
		Accent => "@text.accent"
		Positive => "@text.success"
		Warning => "@text.warning"
		Critical => "@text.critical"
	}

	## Badge fill `@badge.*.fill` token.
	badge_fill_token : Look.SemanticTone -> Str
	badge_fill_token = |tone| match tone {
		Accent => "@badge.accent.fill"
		Primary => "@badge.primary.fill"
		Secondary => "@badge.secondary.fill"
		Positive => "@badge.success.fill"
		Warning => "@badge.warning.fill"
		Critical => "@badge.critical.fill"
	}

	## Badge border `@badge.*.border` token.
	badge_border_token : Look.SemanticTone -> Str
	badge_border_token = |tone| match tone {
		Accent => "@badge.accent.border"
		Primary => "@badge.primary.border"
		Secondary => "@badge.secondary.border"
		Positive => "@badge.success.border"
		Warning => "@badge.warning.border"
		Critical => "@badge.critical.border"
	}

	## Badge text `@badge.*.text` token.
	badge_text_token : Look.SemanticTone -> Str
	badge_text_token = |tone| match tone {
		Accent => "@badge.accent.text"
		Primary => "@badge.primary.text"
		Secondary => "@badge.secondary.text"
		Positive => "@badge.success.text"
		Warning => "@badge.warning.text"
		Critical => "@badge.critical.text"
	}

	## Hosted Fluent 2 pill InfoBadge layout.
	badge_layout : Primitive.Layout
	badge_layout = Primitive.Layout.{
		dir: Row,
		pad: Primitive.Edges.{ top: 2.0, right: 7.0, bottom: 2.0, left: 7.0 },
		align: Center,
		justify: Center,
		shrink: 0.0,
		min_w: Px(18.0),
		min_h: Px(20.0),
	}

	## Hosted Fluent 2 pill InfoBadge surface paint for a static `Look.SemanticTone`.
	badge_paint : Look.SemanticTone -> Primitive.Paint
	badge_paint = |tone| Primitive.Paint.{
		fill_token: badge_fill_token(tone),
		border_token: badge_border_token(tone),
		border_width: Uniform(1.0),
		radius: 999.0,
	}

	## Hosted Fluent 2 pill InfoBadge text paint for a static `Look.SemanticTone`.
	badge_text_paint : Look.SemanticTone -> Primitive.TextPaint
	badge_text_paint = |tone| Primitive.TextPaint.{
		text_style: "badge",
		color_token: badge_text_token(tone),
		align: Center,
		wrap: NoWrap,
	}

	## Resolved host token names, live politeness, and 12x12 glyph SVG path for an `InfoBarSeverity`.
	InfoBarTokens : {
		fill : Str,
		border : Str,
		icon_bg : Str,
		icon_fg : Str,
		title : Str,
		message : Str,
		live : Str,
		glyph_path : Str,
	}

	## Scalar `@infobar.*` token accessors (zero record allocation inside `Signal.map`).
	infobar_fill_token : Look.InfoBarSeverity -> Str
	infobar_fill_token = |severity| match severity {
		Informational => "@infobar.info.fill"
		Positive => "@infobar.success.fill"
		Warning => "@infobar.warning.fill"
		Critical => "@infobar.error.fill"
	}

	infobar_border_token : Look.InfoBarSeverity -> Str
	infobar_border_token = |severity| match severity {
		Informational => "@infobar.info.border"
		Positive => "@infobar.success.border"
		Warning => "@infobar.warning.border"
		Critical => "@infobar.error.border"
	}

	infobar_icon_bg_token : Look.InfoBarSeverity -> Str
	infobar_icon_bg_token = |severity| match severity {
		Informational => "@infobar.info.icon-bg"
		Positive => "@infobar.success.icon-bg"
		Warning => "@infobar.warning.icon-bg"
		Critical => "@infobar.error.icon-bg"
	}

	infobar_icon_fg_token : Look.InfoBarSeverity -> Str
	infobar_icon_fg_token = |severity| match severity {
		Informational => "@infobar.info.icon-fg"
		Positive => "@infobar.success.icon-fg"
		Warning => "@infobar.warning.icon-fg"
		Critical => "@infobar.error.icon-fg"
	}

	infobar_title_token : Look.InfoBarSeverity -> Str
	infobar_title_token = |severity| match severity {
		Informational => "@infobar.info.title"
		Positive => "@infobar.success.title"
		Warning => "@infobar.warning.title"
		Critical => "@infobar.error.title"
	}

	infobar_message_token : Look.InfoBarSeverity -> Str
	infobar_message_token = |severity| match severity {
		Informational => "@infobar.info.message"
		Positive => "@infobar.success.message"
		Warning => "@infobar.warning.message"
		Critical => "@infobar.error.message"
	}

	infobar_live_word : Look.InfoBarSeverity -> Str
	infobar_live_word = |severity| match severity {
		Critical => "assertive"
		_ => "polite"
	}

	infobar_glyph_path : Look.InfoBarSeverity -> Str
	infobar_glyph_path = |severity| match severity {
		Informational => "M6 2.5 L6 3.5 M6 5.5 L6 9.5"
		Positive => "M2.5 6.2 L5.0 8.8 L9.5 3.5"
		Warning => "M6 2.5 L6 6.8 M6 8.8 L6 9.6"
		Critical => "M3.2 3.2 L8.8 8.8 M8.8 3.2 L3.2 8.8"
	}

	## Resolve all `@infobar.*` tokens and severity metadata for `Look.InfoBarSeverity`.
	infobar_tokens : Look.InfoBarSeverity -> InfoBarTokens
	infobar_tokens = |severity| {
		fill: infobar_fill_token(severity),
		border: infobar_border_token(severity),
		icon_bg: infobar_icon_bg_token(severity),
		icon_fg: infobar_icon_fg_token(severity),
		title: infobar_title_token(severity),
		message: infobar_message_token(severity),
		live: infobar_live_word(severity),
		glyph_path: infobar_glyph_path(severity),
	}

	## Combine InfoBar `title` and `message` into the `a11y-name` contract string.
	infobar_a11y_name : Str, Str -> Str
	infobar_a11y_name = |title, message|
		if !title.is_empty() and !message.is_empty() {
			"${title}: ${message}"
		} else if !title.is_empty() {
			title
		} else {
			message
		}

	## Hosted Fluent 2 InfoBar outer row layout.
	infobar_layout : Primitive.Layout
	infobar_layout = Primitive.Layout.{
		dir: Row,
		gap: 10.0,
		pad: Primitive.Edges.{ top: 10.0, right: 12.0, bottom: 10.0, left: 12.0 },
		align: Center,
		w: Pct(100.0),
		min_h: Px(44.0),
	}

	## Hosted Fluent 2 InfoBar outer surface paint for a static `Look.InfoBarSeverity`.
	infobar_paint : Look.InfoBarSeverity -> Primitive.Paint
	infobar_paint = |severity| {
		tok = infobar_tokens(severity)
		Primitive.Paint.{
			fill_token: tok.fill,
			border_token: tok.border,
			border_width: Uniform(1.0),
			radius: 4.0,
		}
	}

	## Hosted Fluent 2 InfoBar accessibility (`Role::Status`, `Assertive` for `Critical` else `Polite`).
	infobar_a11y : Look.InfoBarSeverity, Str, Str -> Primitive.A11y
	infobar_a11y = |severity, title, message| Primitive.A11y.{
		role: Role(Status),
		name: infobar_a11y_name(title, message),
		live: if (severity == Critical) Assertive else Polite,
	}

	## InfoBar 16x16 circular severity icon badge layout.
	infobar_icon_badge_layout : Primitive.Layout
	infobar_icon_badge_layout = Primitive.Layout.{
		dir: Stack,
		align: Center,
		justify: Center,
		w: Px(16.0),
		h: Px(16.0),
		shrink: 0.0,
	}

	## InfoBar 38x38 dismiss button layout and paint.
	infobar_dismiss_layout : Primitive.Layout
	infobar_dismiss_layout = Primitive.Layout.{
		dir: Stack,
		align: Center,
		justify: Center,
		w: Px(38.0),
		h: Px(38.0),
		shrink: 0.0,
	}

	infobar_dismiss_paint : Primitive.Paint
	infobar_dismiss_paint = Primitive.Paint.{
		fill_token: "@subtle.transparent",
		hover_fill: "@subtle.secondary",
		pressed_fill: "@subtle.tertiary",
		border_token: "@subtle.transparent",
		focus_border: "@stroke.focus.outer",
		border_width: Uniform(1.0),
		radius: 4.0,
		cursor: Pointer,
		transitions: brush_fill_transitions,
	}

	## Progress fill token for a `Look.SemanticTone`.
	progress_tone_token : Look.SemanticTone -> Str
	progress_tone_token = |tone| match tone {
		Accent => "@progress.fill"
		Primary => "@text.primary"
		Secondary => "@text.secondary"
		Positive => "@text.success"
		Warning => "@text.warning"
		Critical => "@text.critical"
	}

	## Convert `Look.Progress` into `Hidden`, `Indeterminate`, or clamped `Fraction(0.0..=1.0)`.
	progress_fraction : Look.Progress -> [Hidden, Indeterminate, Fraction(F32)]
	progress_fraction = |p| match p {
		Idle => Hidden
		Indeterminate => Indeterminate
		Determinate({ total: 0, .. }) => Hidden
		Determinate({ completed, total }) => {
			clamped = completed.min(total)
			Fraction(clamped.to_f32() / total.to_f32())
		}
	}

	## Encode `Look.Progress` to its spec introspection word (`idle`, `indeterminate`, or `<completed>/<total>`).
	progress_word : Look.Progress -> Str
	progress_word = |state| match state {
		Idle => "idle"
		Indeterminate => "indeterminate"
		Determinate({ total: 0, .. }) => "idle"
		Determinate({ completed, total }) => "${completed.min(total).to_str()}/${total.to_str()}"
	}

	## Progress bar outer slot layout preserving height when `Idle`.
	progress_bar_root_layout : U32 -> Primitive.Layout
	progress_bar_root_layout = |height| Primitive.Layout.{
		dir: Row,
		align: Center,
		w: Pct(100.0),
		min_h: Px(height.max(3).to_f32()),
	}

	## Progress bar 3 DIP clip container layout and paint.
	progress_bar_box_layout : Primitive.Layout
	progress_bar_box_layout = Primitive.Layout.{
		dir: Stack,
		align: Center,
		w: Pct(100.0),
		h: Px(3.0),
	}

	progress_bar_box_paint : Bool -> Primitive.Paint
	progress_bar_box_paint = |visible| Primitive.Paint.{
		radius: 1.5,
		clip: Bool.True,
		opacity: if (visible) 1.0 else 0.0,
	}

	## Progress bar 1 DIP hairline track layout and paint.
	progress_bar_track_layout : Primitive.Layout
	progress_bar_track_layout = Primitive.Layout.{
		pos: Absolute,
		inset: Primitive.Insets.{ top: Px(1.0), right: Px(0.0), left: Px(0.0) },
		h: Px(1.0),
	}

	progress_bar_track_paint : Bool -> Primitive.Paint
	progress_bar_track_paint = |visible| Primitive.Paint.{
		fill_token: "@progress.track",
		radius: 0.5,
		opacity: if (visible) 1.0 else 0.0,
	}

	## Progress bar determinate fill bar layout (`fraction` in `0.0..=1.0`) and paint.
	progress_bar_fill_layout : F32 -> Primitive.Layout
	progress_bar_fill_layout = |fraction| Primitive.Layout.{
		pos: Absolute,
		inset: Primitive.Insets.{ top: Px(0.0), left: Px(0.0) },
		w: Pct(fraction * 100.0),
		h: Pct(100.0),
	}

	progress_bar_fill_paint : Look.SemanticTone -> Primitive.Paint
	progress_bar_fill_paint = |tone| Primitive.Paint.{
		fill_token: progress_tone_token(tone),
		radius: 1.5,
		transitions: [{ prop: "width", duration_ms: FluentTokens.control_fast_ms, ease: EaseOut }],
	}

	## Indeterminate progress ring spin loop duration in milliseconds (two turns per 1.6 s).
	ring_spin_ms : U32
	ring_spin_ms = 1600

	## Geometry metrics (`size`, `stroke_w`, `radius`) for a `progress_ring` diameter in DIPs.
	progress_ring_metrics : U32 -> { size : F32, stroke_w : F32, radius : F32 }
	progress_ring_metrics = |diameter| {
		size = diameter.max(16).to_f32()
		stroke_w = (size * 0.09375).max(3.0)
		radius = (size - stroke_w) / 2.0
		{ size, stroke_w, radius }
	}

	## SVG path of a ring arc in a `size` box: radius `radius`, starting at 12 o'clock
	## and sweeping `fraction` of a turn clockwise.
	progress_ring_arc : F32, F32, F32 -> Str
	progress_ring_arc = |size, radius, fraction| {
		c = size.to_f64() / 2.0
		r = radius.to_f64()
		start = "M ${c.to_str()} ${(c - r).to_str()}"
		arc = |large, x, y| "A ${r.to_str()} ${r.to_str()} 0 ${large} 1 ${x.to_str()} ${y.to_str()}"
		if fraction <= 0.0 {
			""
		} else if fraction >= 1.0 {
			"${start} ${arc("1", c, c + r)} ${arc("1", c, c - r)}"
		} else {
			radians = fraction.to_f64() * F64.tau
			"${start} ${arc(if (fraction > 0.5) "1" else "0", c + r * radians.sin(), c - r * radians.cos())}"
		}
	}

	## Pre-encoded indeterminate ring looping transform and transition strings.
	progress_ring_spin_transform : Str
	progress_ring_spin_transform = Primitive.encode_transform(Primitive.Transform2D.{ rotate_deg: 720.0 })

	progress_ring_spin_transition : Str
	progress_ring_spin_transition = Primitive.encode_transitions([{ prop: "transform", duration_ms: ring_spin_ms, ease: Linear, repeat: Loop }])

	## Append static UIA accessibility attributes for a `progress_bar` or `progress_ring`.
	progress_a11y_attrs : List(a), (name, Str -> a), Look.Progress, Str -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	progress_a11y_attrs = |attrs, mk, state, label| {
		with_name = add_non_empty(attrs, mk, "a11y-name", label)
		match state {
			Idle | Determinate({ total: 0, .. }) => with_name
			Indeterminate => with_name.append(mk("a11y-role", "progress"))
			Determinate({ completed, total }) =>
				with_name
					.append(mk("a11y-role", "progress"))
					.append(mk("a11y-value-now", completed.min(total).to_str()))
					.append(mk("a11y-value-min", "0"))
					.append(mk("a11y-value-max", total.to_str()))
					.append(mk("a11y-read-only", "true"))
		}
	}

	# --- CheckBox & ToggleSwitch ---

	## Next requested Boolean when toggling a checkbox or aggregate checkbox.
	next_check_value : Look.CheckState -> Bool
	next_check_value = |state| match state {
		Checked => Bool.False
		Unchecked | Mixed => Bool.True
	}

	## SVG glyph path for checkbox checked/mixed states (12x12 viewBox coordinates).
	checkbox_glyph_path : Look.CheckState -> Str
	checkbox_glyph_path = |state| match state {
		Checked => "M1.8 6.4 L4.8 9.4 L10.2 3.2"
		Mixed => "M2.2 6.0 L9.8 6.0"
		Unchecked => ""
	}

	## Hosted Fluent 2 checkbox root layout and paint.
	checkbox_root_layout : Primitive.Layout
	checkbox_root_layout = Primitive.Layout.{
		dir: Row,
		gap: 8.0,
		pad: Primitive.Edges.{ top: 0.0, right: 6.0, bottom: 0.0, left: 6.0 },
		align: Center,
		shrink: 1.0,
		min_w: Px(0.0),
		min_h: Px(32.0),
	}

	checkbox_root_paint : Primitive.Paint
	checkbox_root_paint = Primitive.Paint.{
		border_token: "@subtle.transparent",
		focus_border: "@stroke.focus.outer",
		border_width: Uniform(1.0),
		radius: 7.0,
	}

	## Hosted Fluent 2 checkbox 20x20 indicator box layout and paint (`checked_or_mixed` == True for Checked/Mixed).
	checkbox_box_layout : Primitive.Layout
	checkbox_box_layout = Primitive.Layout.{
		dir: Stack,
		align: Center,
		justify: Center,
		w: Px(20.0),
		h: Px(20.0),
		shrink: 0.0,
	}

	checkbox_box_paint : Bool -> Primitive.Paint
	checkbox_box_paint = |checked_or_mixed|
		if checked_or_mixed {
			Primitive.Paint.{
				fill_token: "@checkbox.checked.fill",
				hover_fill: "@accent.secondary",
				pressed_fill: "@accent.tertiary",
				disabled_fill: "@accent.disabled",
				border_token: "@checkbox.checked.fill",
				hover_border: "@accent.secondary",
				pressed_border: "@accent.tertiary",
				disabled_border: "@stroke.control.strong.disabled",
				border_width: Uniform(1.0),
				radius: 4.0,
			}
		} else {
			Primitive.Paint.{
				fill_token: "@checkbox.unchecked.fill",
				hover_fill: "@control.alt.tertiary",
				pressed_fill: "@control.alt.quaternary",
				disabled_fill: "@subtle.disabled",
				border_token: "@checkbox.unchecked.border",
				hover_border: "@stroke.control.strong",
				pressed_border: "@stroke.control.strong.disabled",
				disabled_border: "@stroke.control.strong.disabled",
				border_width: Uniform(1.0),
				radius: 4.0,
			}
		}

	## Hosted Fluent 2 checkbox/toggle/radio label text paint.
	control_label_text_paint : Primitive.TextPaint
	control_label_text_paint = Primitive.TextPaint.{
		text_style: "body",
		color_token: "@text.primary",
		disabled_color: "@text.disabled",
		align: Start,
		wrap: Wrap,
	}

	## Hosted Fluent 2 toggle switch root layout and paint.
	toggle_root_layout : Primitive.Layout
	toggle_root_layout = Primitive.Layout.{
		dir: Row,
		gap: 12.0,
		pad: Primitive.Edges.{ top: 0.0, right: 6.0, bottom: 0.0, left: 6.0 },
		align: Center,
		shrink: 0.0,
		min_h: Px(32.0),
	}

	toggle_root_paint : Primitive.Paint
	toggle_root_paint = Primitive.Paint.{
		border_token: "@subtle.transparent",
		focus_border: "@stroke.focus.outer",
		border_width: Uniform(1.0),
		radius: 7.0,
	}

	## Hosted Fluent 2 toggle switch 40x20 pill track layout (`on` == True aligns knob right).
	toggle_track_layout : Bool -> Primitive.Layout
	toggle_track_layout = |on| Primitive.Layout.{
		dir: Row,
		align: Center,
		justify: if (on) End else Start,
		pad: if (on) Primitive.Edges.{ top: 0.0, right: 4.0, bottom: 0.0, left: 4.0 } else Primitive.Edges.{ top: 0.0, right: 3.0, bottom: 0.0, left: 3.0 },
		w: Px(40.0),
		h: Px(20.0),
		shrink: 0.0,
	}

	## Hosted Fluent 2 toggle switch 40x20 pill track paint.
	toggle_track_paint : Bool -> Primitive.Paint
	toggle_track_paint = |on|
		if on {
			Primitive.Paint.{
				fill_token: "@toggle.on.fill",
				hover_fill: "@accent.secondary",
				pressed_fill: "@accent.tertiary",
				disabled_fill: "@accent.disabled",
				border_token: "@toggle.on.fill",
				hover_border: "@accent.secondary",
				pressed_border: "@accent.tertiary",
				disabled_border: "@accent.disabled",
				border_width: Uniform(1.0),
				radius: 10.0,
			}
		} else {
			Primitive.Paint.{
				fill_token: "@toggle.off.fill",
				hover_fill: "@control.alt.tertiary",
				pressed_fill: "@control.alt.quaternary",
				disabled_fill: "@subtle.disabled",
				border_token: "@toggle.off.border",
				hover_border: "@toggle.off.border",
				pressed_border: "@toggle.off.border",
				disabled_border: "@stroke.control.strong.disabled",
				border_width: Uniform(1.0),
				radius: 10.0,
			}
		}

	## Hosted Fluent 2 toggle switch 12x12 circular knob layout and paint.
	toggle_knob_layout : Primitive.Layout
	toggle_knob_layout = Primitive.Layout.{ w: Px(12.0), h: Px(12.0), shrink: 0.0 }

	toggle_knob_paint : Bool -> Primitive.Paint
	toggle_knob_paint = |on|
		if on {
			Primitive.Paint.{
				fill_token: "@toggle.on.knob",
				disabled_fill: "@text.on-accent.disabled",
				radius: 6.0,
			}
		} else {
			Primitive.Paint.{
				fill_token: "@toggle.off.knob",
				disabled_fill: "@text.disabled",
				radius: 6.0,
			}
		}

	# --- Slider & RangeSlider Math + Chrome ---

	## Normalized 32-bit slider domain (`min <= max`, `step >= 1`).
	SliderDomainI32 : { min : I32, max : I32, step : I32 }

	## Normalized 64-bit integer range-slider domain (`min <= max`, `step >= 1`).
	RangeDomainI64 : { min : I64, max : I64, step : I64, large_step : I64 }

	## Normalized 64-bit floating-point range-slider domain (`min <= max`, `step > 0.0`).
	RangeDomainF64 : { min : F64, max : F64, step : F64, large_step : F64, precision : U8 }

	## Active handle of a dual-thumb range slider.
	SliderThumb : [LowThumb, HighThumb]

	## Normalize an `I32` slider's `{ min, max }` and `step` so `min <= max` and `step >= 1`.
	normalize_i32_domain : { min : I32, max : I32 }, I32 -> SliderDomainI32
	normalize_i32_domain = |range, step| {
		min_v = range.min.min(range.max)
		max_v = range.min.max(range.max)
		{ min: min_v, max: max_v, step: step.max(1) }
	}

	## Snap an `I32` value to `min + k * step` and clamp to `[min, max]`.
	clamp_and_snap_i32 : I32, SliderDomainI32 -> I32
	clamp_and_snap_i32 = |raw, domain| {
		if domain.max <= domain.min {
			return domain.min
		}
		clamped = raw.max(domain.min).min(domain.max)
		offset = clamped.to_i64() - domain.min.to_i64()
		step = domain.step.to_i64()
		snapped_steps = (offset + step // 2) // step
		snapped = domain.min.to_i64() + snapped_steps * step
		snapped.max(domain.min.to_i64()).min(domain.max.to_i64()).to_i32_wrap()
	}

	## Map a normalized track fraction (`0.0..=1.0`) to a snapped `I32` value in `domain`.
	i32_from_frac : F64, SliderDomainI32 -> I32
	i32_from_frac = |x_frac, domain| {
		if domain.max <= domain.min {
			return domain.min
		}
		f = x_frac.max(0.0).min(1.0)
		span = (domain.max.to_i64() - domain.min.to_i64()).to_f64()
		raw = (domain.min.to_f64() + f * span).round_to_i64_try() ?? domain.min.to_i64()
		clamped = raw.max(domain.min.to_i64()).min(domain.max.to_i64()).to_i32_wrap()
		clamp_and_snap_i32(clamped, domain)
	}

	## Map an `I32` value in `domain` to a normalized `0.0..=1.0` track fraction.
	frac_from_i32 : I32, SliderDomainI32 -> F32
	frac_from_i32 = |v, domain| {
		span = domain.max.to_i64() - domain.min.to_i64()
		if span <= 0 {
			return 0.0
		}
		clamped = v.max(domain.min).min(domain.max)
		(clamped.to_i64() - domain.min.to_i64()).to_f32() / span.to_f32()
	}

	## Step a single-thumb `I32` slider on keyboard events.
	step_i32_slider_key : I32, Primitive.KeyEvent, SliderDomainI32 -> Try(I32, [Ignored])
	step_i32_slider_key = |current, key_ev, domain| {
		base = current.max(domain.min).min(domain.max).to_i64()
		span = (domain.max.to_i64() - domain.min.to_i64()).max(0)
		raw_page = (span // 10).max(domain.step.to_i64())
		page_steps = ((raw_page + domain.step.to_i64() - 1) // domain.step.to_i64()) * domain.step.to_i64()
		target = match key_ev.key {
			"ArrowLeft" | "ArrowDown" => base - domain.step.to_i64()
			"ArrowRight" | "ArrowUp" => base + domain.step.to_i64()
			"PageDown" => base - page_steps
			"PageUp" => base + page_steps
			"Home" => domain.min.to_i64()
			"End" => domain.max.to_i64()
			_ => return Err(Ignored)
		}
		Ok(target.max(domain.min.to_i64()).min(domain.max.to_i64()).to_i32_wrap())
	}

	## Apply a UIA `a11y-action` to a single-thumb `I32` slider.
	apply_i32_a11y_slider_action : I32, Primitive.A11yActionEvent, SliderDomainI32 -> Try(I32, [Ignored])
	apply_i32_a11y_slider_action = |current, action, domain| {
		base = current.max(domain.min).min(domain.max).to_i64()
		match action {
			Increment => Ok((base + domain.step.to_i64()).max(domain.min.to_i64()).min(domain.max.to_i64()).to_i32_wrap())
			Decrement => Ok((base - domain.step.to_i64()).max(domain.min.to_i64()).min(domain.max.to_i64()).to_i32_wrap())
			SetValue(val) => {
				rounded = val.round_to_i64_try() ?? base
				Ok(rounded.max(domain.min.to_i64()).min(domain.max.to_i64()).to_i32_wrap())
			}
			Click | Expand | Collapse | Select | AddToSelection | RemoveFromSelection | MarkClick(_) | MarkFocus(_) => Err(Ignored)
		}
	}

	## Normalize a 64-bit integer range slider's `{ min, max }`, `step`, and `large_step`.
	normalize_i64_domain : { min : I64, max : I64 }, I64, [AutoTenPercent, LargeStep(I64)] -> RangeDomainI64
	normalize_i64_domain = |range, step, large_spec| {
		min_v = range.min.min(range.max)
		max_v = range.min.max(range.max)
		s = step.max(1)
		span = (max_v - min_v).max(0)
		large = match large_spec {
			LargeStep(n) => n.max(s)
			AutoTenPercent => {
				raw = (span // 10).max(s)
				((raw + s - 1) // s) * s
			}
		}
		{ min: min_v, max: max_v, step: s, large_step: large }
	}

	## Snap an `I64` value to `min + k * step` and clamp to `[min, max]`.
	clamp_and_snap_i64 : I64, RangeDomainI64 -> I64
	clamp_and_snap_i64 = |raw, domain| {
		if domain.max <= domain.min {
			return domain.min
		}
		clamped = raw.max(domain.min).min(domain.max)
		offset = clamped - domain.min
		step = domain.step
		snapped_steps = (offset + step // 2) // step
		snapped = domain.min + snapped_steps * step
		snapped.max(domain.min).min(domain.max)
	}

	## Map a normalized track fraction (`0.0..=1.0`) to a snapped `I64` value in `domain`.
	i64_from_frac : F64, RangeDomainI64 -> I64
	i64_from_frac = |x_frac, domain| {
		if domain.max <= domain.min {
			return domain.min
		}
		f = x_frac.max(0.0).min(1.0)
		span = (domain.max - domain.min).to_f64()
		raw = (domain.min.to_f64() + f * span).round_to_i64_try() ?? domain.min
		clamp_and_snap_i64(raw, domain)
	}

	## Map an `I64` value in `domain` to a normalized `0.0..=1.0` track fraction.
	frac_from_i64 : I64, RangeDomainI64 -> F64
	frac_from_i64 = |v, domain| {
		span = domain.max - domain.min
		if span <= 0 {
			return 0.0
		}
		clamped = v.max(domain.min).min(domain.max)
		(clamped - domain.min).to_f64() / span.to_f64()
	}

	## Clamp and snap an `I64` range so `min <= low <= high <= max`.
	clamp_i64_range : { low : I64, high : I64 }, RangeDomainI64 -> { low : I64, high : I64 }
	clamp_i64_range = |value, domain| {
		low = clamp_and_snap_i64(value.low, domain)
		high = clamp_and_snap_i64(value.high, domain).max(low)
		{ low, high }
	}

	## Choose which thumb a pointer press at `x_frac` should grab (`I64` domain).
	choose_i64_drag_thumb : F64, { low : I64, high : I64 }, RangeDomainI64 -> SliderThumb
	choose_i64_drag_thumb = |x_frac, value, domain| {
		f = x_frac.max(0.0).min(1.0)
		low_f = frac_from_i64(value.low, domain)
		high_f = frac_from_i64(value.high, domain)
		dist_low = (f - low_f).abs()
		dist_high = (f - high_f).abs()
		if dist_low < dist_high {
			LowThumb
		} else if dist_high < dist_low {
			HighThumb
		} else if f >= high_f {
			HighThumb
		} else {
			LowThumb
		}
	}

	## Move one thumb of an `I64` range to `target`, preserving `low <= high`.
	apply_i64_range : { low : I64, high : I64 }, SliderThumb, I64, RangeDomainI64 -> { low : I64, high : I64 }
	apply_i64_range = |current, thumb, target, domain| {
		base = clamp_i64_range(current, domain)
		snapped = clamp_and_snap_i64(target, domain)
		match thumb {
			LowThumb => { low: snapped.min(base.high), high: base.high }
			HighThumb => { low: base.low, high: snapped.max(base.low) }
		}
	}

	## Apply keyboard stepping to one thumb of an `I64` range.
	step_i64_range : { low : I64, high : I64 }, SliderThumb, Primitive.KeyEvent, RangeDomainI64 -> Try({ low : I64, high : I64 }, [Ignored])
	step_i64_range = |current, thumb, key_ev, domain| {
		base = clamp_i64_range(current, domain)
		cur = match thumb {
			LowThumb => base.low
			HighThumb => base.high
		}
		target = match key_ev.key {
			"ArrowLeft" | "ArrowDown" => cur - domain.step
			"ArrowRight" | "ArrowUp" => cur + domain.step
			"PageDown" => cur - domain.large_step
			"PageUp" => cur + domain.large_step
			"Home" =>
				match thumb {
					LowThumb => domain.min
					HighThumb => base.low
				}
			"End" =>
				match thumb {
					LowThumb => base.high
					HighThumb => domain.max
				}
			_ => return Err(Ignored)
		}
		Ok(apply_i64_range(base, thumb, target, domain))
	}

	## Apply a UIA `a11y-action` to one thumb of an `I64` range.
	apply_i64_a11y_range : { low : I64, high : I64 }, SliderThumb, Primitive.A11yActionEvent, RangeDomainI64 -> Try({ low : I64, high : I64 }, [Ignored])
	apply_i64_a11y_range = |current, thumb, action, domain| {
		base = clamp_i64_range(current, domain)
		cur = match thumb {
			LowThumb => base.low
			HighThumb => base.high
		}
		match action {
			Increment => Ok(apply_i64_range(base, thumb, cur + domain.step, domain))
			Decrement => Ok(apply_i64_range(base, thumb, cur - domain.step, domain))
			SetValue(val) => {
				rounded = val.round_to_i64_try() ?? cur
				Ok(apply_i64_range(base, thumb, rounded, domain))
			}
			Click | Expand | Collapse | Select | AddToSelection | RemoveFromSelection | MarkClick(_) | MarkFocus(_) => Err(Ignored)
		}
	}

	## Quantize an `F64` to `precision` decimal places (preventing IEEE-754 step drift).
	quantize_f64 : F64, U8 -> F64
	quantize_f64 = |value, precision| {
		if !is_finite_f64(value) {
			return 0.0
		}
		p = precision.min(9)
		scale = pow10_f64(p)
		rounded = (value * scale).round_to_i64_try()
		match rounded {
			Ok(n) => n.to_f64() / scale
			Err(_) => value
		}
	}

	## Format an `F64` with fixed decimal places (e.g. `format_fixed_f64(12.5, 2) == "12.50"`).
	format_fixed_f64 : F64, U8 -> Str
	format_fixed_f64 = |value, precision| {
		if !is_finite_f64(value) {
			return "0"
		}
		p = precision.min(9)
		scale = pow10_f64(p)
		scaled = (value * scale).round_to_i64_try() ?? 0
		if p == 0 {
			return scaled.to_str()
		}
		neg = scaled < 0
		abs_scaled = if (neg) 0 - scaled else scaled
		divisor = pow10_i64(p)
		whole = abs_scaled // divisor
		frac = abs_scaled % divisor
		frac_raw = frac.to_str()
		pad_count = p.to_u64() - frac_raw.count_utf8_bytes().min(p.to_u64())
		sign = if (neg) "-" else ""
		"${sign}${whole.to_str()}.${Str.repeat("0", pad_count)}${frac_raw}"
	}

	## Normalize an `F64` range slider's `{ min, max }`, `step`, `large_step`, and `precision`.
	normalize_f64_domain : { min : F64, max : F64 }, F64, [AutoTenPercent, LargeStep(F64)], U8 -> RangeDomainF64
	normalize_f64_domain = |range, step, large_spec, precision| {
		a = if (is_finite_f64(range.min)) range.min else 0.0
		b = if (is_finite_f64(range.max)) range.max else 100.0
		min_v = a.min(b)
		max_v = a.max(b)
		s = if (is_finite_f64(step) and step > 0.0) step else 1.0
		span = (max_v - min_v).max(0.0)
		large = match large_spec {
			LargeStep(n) if is_finite_f64(n) and n > 0.0 => n.max(s)
			_ => (span / 10.0).max(s)
		}
		{ min: min_v, max: max_v, step: s, large_step: large, precision: precision.min(9) }
	}

	## Snap an `F64` value to `min + k * step`, quantize to `precision`, and clamp to `[min, max]`.
	clamp_and_snap_f64 : F64, RangeDomainF64 -> F64
	clamp_and_snap_f64 = |raw, domain| {
		if domain.max <= domain.min or !is_finite_f64(raw) {
			return domain.min
		}
		clamped = raw.max(domain.min).min(domain.max)
		steps = ((clamped - domain.min) / domain.step).round_to_i64_try() ?? 0
		snapped = quantize_f64(domain.min + steps.to_f64() * domain.step, domain.precision)
		snapped.max(domain.min).min(domain.max)
	}

	## Map a normalized track fraction (`0.0..=1.0`) to a snapped `F64` value in `domain`.
	f64_from_frac : F64, RangeDomainF64 -> F64
	f64_from_frac = |x_frac, domain| {
		if domain.max <= domain.min {
			return domain.min
		}
		f = x_frac.max(0.0).min(1.0)
		clamp_and_snap_f64(domain.min + f * (domain.max - domain.min), domain)
	}

	## Map an `F64` value in `domain` to a normalized `0.0..=1.0` track fraction.
	frac_from_f64 : F64, RangeDomainF64 -> F64
	frac_from_f64 = |v, domain| {
		span = domain.max - domain.min
		if span <= 0.0 or !is_finite_f64(v) {
			return 0.0
		}
		clamped = v.max(domain.min).min(domain.max)
		(clamped - domain.min) / span
	}

	## Clamp and snap an `F64` range so `min <= low <= high <= max`.
	clamp_f64_range : { low : F64, high : F64 }, RangeDomainF64 -> { low : F64, high : F64 }
	clamp_f64_range = |value, domain| {
		low = clamp_and_snap_f64(value.low, domain)
		high = clamp_and_snap_f64(value.high, domain).max(low)
		{ low, high }
	}

	## Choose which thumb a pointer press at `x_frac` should grab (`F64` domain).
	choose_f64_drag_thumb : F64, { low : F64, high : F64 }, RangeDomainF64 -> SliderThumb
	choose_f64_drag_thumb = |x_frac, value, domain| {
		f = x_frac.max(0.0).min(1.0)
		low_f = frac_from_f64(value.low, domain)
		high_f = frac_from_f64(value.high, domain)
		dist_low = (f - low_f).abs()
		dist_high = (f - high_f).abs()
		if dist_low < dist_high {
			LowThumb
		} else if dist_high < dist_low {
			HighThumb
		} else if f >= high_f {
			HighThumb
		} else {
			LowThumb
		}
	}

	## Move one thumb of an `F64` range to `target`, preserving `low <= high`.
	apply_f64_range : { low : F64, high : F64 }, SliderThumb, F64, RangeDomainF64 -> { low : F64, high : F64 }
	apply_f64_range = |current, thumb, target, domain| {
		base = clamp_f64_range(current, domain)
		snapped = clamp_and_snap_f64(target, domain)
		match thumb {
			LowThumb => { low: snapped.min(base.high), high: base.high }
			HighThumb => { low: base.low, high: snapped.max(base.low) }
		}
	}

	## Apply keyboard stepping to one thumb of an `F64` range.
	step_f64_range : { low : F64, high : F64 }, SliderThumb, Primitive.KeyEvent, RangeDomainF64 -> Try({ low : F64, high : F64 }, [Ignored])
	step_f64_range = |current, thumb, key_ev, domain| {
		base = clamp_f64_range(current, domain)
		cur = match thumb {
			LowThumb => base.low
			HighThumb => base.high
		}
		target = match key_ev.key {
			"ArrowLeft" | "ArrowDown" => cur - domain.step
			"ArrowRight" | "ArrowUp" => cur + domain.step
			"PageDown" => cur - domain.large_step
			"PageUp" => cur + domain.large_step
			"Home" =>
				match thumb {
					LowThumb => domain.min
					HighThumb => base.low
				}
			"End" =>
				match thumb {
					LowThumb => base.high
					HighThumb => domain.max
				}
			_ => return Err(Ignored)
		}
		Ok(apply_f64_range(base, thumb, target, domain))
	}

	## Apply a UIA `a11y-action` to one thumb of an `F64` range.
	apply_f64_a11y_range : { low : F64, high : F64 }, SliderThumb, Primitive.A11yActionEvent, RangeDomainF64 -> Try({ low : F64, high : F64 }, [Ignored])
	apply_f64_a11y_range = |current, thumb, action, domain| {
		base = clamp_f64_range(current, domain)
		cur = match thumb {
			LowThumb => base.low
			HighThumb => base.high
		}
		match action {
			Increment => Ok(apply_f64_range(base, thumb, cur + domain.step, domain))
			Decrement => Ok(apply_f64_range(base, thumb, cur - domain.step, domain))
			SetValue(val) => Ok(apply_f64_range(base, thumb, val, domain))
			Click | Expand | Collapse | Select | AddToSelection | RemoveFromSelection | MarkClick(_) | MarkFocus(_) => Err(Ignored)
		}
	}

	## Generate a single SVG path string (`M x0 0 V 4 ...`, capped at 200 ticks) for `prim-shape` tick marks.
	build_tick_path : F64, F64, F64 -> Str
	build_tick_path = |min_v, max_v, frequency| {
		span = max_v - min_v
		if frequency <= 0.0 or span <= 0.0 or min_v.is_nan() or max_v.is_nan() or frequency.is_nan() {
			return ""
		}
		raw_steps = (span / frequency).floor_to_i64_try() ?? 0
		if raw_steps <= 0 {
			return "M 0 0 V 4 M 100 0 V 4"
		}
		count = (raw_steps + 1).min(200)
		var $parts = List.with_capacity(count.to_u64_wrap())
		var $i = 0.I64
		while $i < count {
			frac = if (count <= 1) 0.0 else ($i.to_f64() / (count - 1).to_f64())
			x = format_fixed_f64(frac * 100.0, 2)
			$parts = $parts.append("M ${x} 0 V 4")
			$i = $i + 1
		}
		Str.join_with($parts, " ")
	}

	## Hosted Fluent 2 slider track, rail, fill, thumb, inner dot, and value tooltip recipes.
	slider_track_layout : Primitive.Layout
	slider_track_layout = Primitive.Layout.{ dir: Stack, w: Pct(100.0), h: Px(32.0) }

	slider_rail_layout : Primitive.Layout
	slider_rail_layout = Primitive.Layout.{
		pos: Absolute,
		inset: Primitive.Insets.{ top: Px(14.0), right: Px(6.0), left: Px(6.0) },
		h: Px(4.0),
	}

	slider_rail_paint : Primitive.Paint
	slider_rail_paint = Primitive.Paint.{
		fill_token: "@slider.track",
		hover_fill: "@slider.track.hover",
		disabled_fill: "@slider.disabled.track",
		radius: 2.0,
	}

	slider_travel_layout : Primitive.Layout
	slider_travel_layout = Primitive.Layout.{
		dir: Stack,
		pos: Absolute,
		inset: Primitive.Insets.{ top: Px(0.0), right: Px(9.0), bottom: Px(0.0), left: Px(9.0) },
	}

	slider_fill_paint : Primitive.Paint
	slider_fill_paint = Primitive.Paint.{
		fill_token: "@slider.fill",
		hover_fill: "@slider.fill.hover",
		pressed_fill: "@slider.fill.pressed",
		disabled_fill: "@slider.disabled.fill",
		radius: 2.0,
	}

	slider_thumb_layout : Primitive.Layout
	slider_thumb_layout = Primitive.Layout.{
		dir: Stack,
		align: Center,
		justify: Center,
		pos: Absolute,
		layout_margin: Primitive.Edges.{ top: 5.0, right: 0.0, bottom: 0.0, left: -11.0 },
		w: Px(22.0),
		h: Px(22.0),
	}

	slider_thumb_paint : Primitive.Paint
	slider_thumb_paint = Primitive.Paint.{
		fill_token: "@slider.thumb.fill",
		disabled_fill: "@slider.thumb.fill",
		border_token: "@slider.thumb.border",
		disabled_border: "@slider.thumb.fill",
		focus_border: "@stroke.focus.outer",
		border_width: Uniform(1.0),
		radius: 11.0,
	}

	slider_thumb_dot_paint : Primitive.ShapePaint
	slider_thumb_dot_paint = Primitive.ShapePaint.{
		kind: Circle,
		fill_token: "@slider.thumb.inner",
		hover_fill: "@slider.thumb.inner.hover",
		pressed_fill: "@slider.thumb.inner.pressed",
		disabled_fill: "@slider.disabled.fill",
		transitions: [{ prop: "scale", duration_ms: FluentTokens.control_fast_ms, ease: EaseOut }],
	}

	slider_tooltip_layout : Primitive.Layout
	slider_tooltip_layout = Primitive.Layout.{
		dir: Stack,
		align: Center,
		justify: Center,
		pos: Absolute,
		inset: Primitive.Insets.{ top: Px(-34.0) },
		pad: Primitive.Edges.{ top: 3.0, right: 8.0, bottom: 5.0, left: 8.0 },
		min_h: Px(28.0),
	}

	slider_tooltip_paint : Primitive.Paint
	slider_tooltip_paint = Primitive.Paint.{
		fill_token: "@tooltip.fill",
		border_token: "@tooltip.border",
		border_width: Uniform(1.0),
		radius: 4.0,
	}

	# --- TextField / TextArea / CodeArea / SearchBox Chrome ---

	## Whether a validation `Look.Feedback` carries a visible message.
	has_feedback : Look.Feedback -> Bool
	has_feedback = |fb| match fb {
		Clear => Bool.False
		Info(_) | Warning(_) | Invalid(_) | Success(_) => Bool.True
	}

	## Whether a validation `Look.Feedback` is `Invalid(_)`.
	is_feedback_invalid : Look.Feedback -> Bool
	is_feedback_invalid = |fb| match fb {
		Invalid(_) => Bool.True
		Clear | Info(_) | Warning(_) | Success(_) => Bool.False
	}

	## Extract message text from a `Look.Feedback` (`""` when `Clear`).
	feedback_message : Look.Feedback -> Str
	feedback_message = |fb| match fb {
		Clear => ""
		Info(msg) | Warning(msg) | Invalid(msg) | Success(msg) => msg
	}

	## Semantic foreground `@token` for a `Look.Feedback` tone.
	feedback_color_token : Look.Feedback -> Str
	feedback_color_token = |fb| match fb {
		Invalid(_) => "@text.critical"
		Warning(_) => "@text.warning"
		Success(_) => "@text.success"
		Info(_) | Clear => "@text.secondary"
	}

	## Optional control border `@token` override for a `Look.Feedback` tone.
	feedback_border_token : Look.Feedback -> [DefaultBorder, OverrideBorder(Str)]
	feedback_border_token = |fb| match fb {
		Invalid(_) => OverrideBorder("@field.error.border")
		Warning(_) => OverrideBorder("@text.warning")
		Success(_) => OverrideBorder("@text.success")
		Info(_) | Clear => DefaultBorder
	}

	## Segoe Fluent Icons glyph paired with a `Look.Feedback` tone (`""` for `Clear`).
	feedback_glyph : Look.Feedback -> Str
	feedback_glyph = |fb| match fb {
		Clear => ""
		Info(_) => "\u(E946)"
		Warning(_) => "\u(E7BA)"
		Invalid(_) => "\u(E783)"
		Success(_) => "\u(E73E)"
	}

	## UIA role for a feedback row (`Alert` for `Invalid`, `Status` otherwise).
	feedback_a11y_role : Look.Feedback -> Primitive.Role
	feedback_a11y_role = |fb| match fb {
		Invalid(_) => Alert
		Clear | Info(_) | Warning(_) | Success(_) => Status
	}

	## UIA live-region politeness for a feedback row.
	feedback_a11y_live : Look.Feedback -> Primitive.Live
	feedback_a11y_live = |fb| match fb {
		Clear => Off
		Invalid(_) => Assertive
		Info(_) | Warning(_) | Success(_) => Polite
	}

	## Feedback row text layout (`top: 4`).
	feedback_layout : Primitive.Layout
	feedback_layout = Primitive.Layout.{
		layout_margin: Primitive.Edges.{ top: 4.0, right: 0.0, bottom: 0.0, left: 0.0 },
		grow: 1.0,
	}

	## Feedback row text paint for a static `Look.Feedback`.
	feedback_text_paint : Look.Feedback -> Primitive.TextPaint
	feedback_text_paint = |fb| Primitive.TextPaint.{
		text_style: "caption",
		color_token: feedback_color_token(fb),
		align: Start,
		wrap: Wrap,
	}

	## Header label layout (`bottom: 4`) and paint for text fields, areas, and search boxes.
	field_label_layout : Primitive.Layout
	field_label_layout = Primitive.Layout.{
		layout_margin: Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 4.0, left: 0.0 },
	}

	field_label_text_paint : Bool -> Primitive.TextPaint
	field_label_text_paint = |enabled| Primitive.TextPaint.{
		text_style: "body",
		color_token: if (enabled) "@text.primary" else "@text.disabled",
		align: Start,
		wrap: Wrap,
	}

	## Single-line `text_field` input box layout (`32 DIP`).
	field_box_layout : Primitive.Layout
	field_box_layout = Primitive.Layout.{
		dir: Stack,
		w: Pct(100.0),
		min_w: Px(64.0),
		h: Px(32.0),
		min_h: Px(32.0),
	}

	## Single-line `search_box` input box layout (`@size.control-h`).
	search_box_field_layout : Primitive.Layout
	search_box_field_layout = Primitive.Layout.{
		dir: Stack,
		w: Pct(100.0),
		min_w: Px(64.0),
		h_token: "@size.control-h",
		min_h_token: "@size.control-h",
	}

	## Resolved `fill`, `hover-fill`, and `border-color` tokens for a text input box.
	field_box_paint : Bool, Bool, Look.Feedback -> Primitive.Paint
	field_box_paint = |focused, enabled, feedback| {
		fill_token =
			if !enabled {
				"@field.disabled.fill"
			} else if is_feedback_invalid(feedback) {
				"@field.rest.fill"
			} else if focused {
				"@field.focused.fill"
			} else {
				"@field.rest.fill"
			}
		hover_fill =
			if !enabled {
				"@field.disabled.fill"
			} else if focused {
				"@field.focused.fill"
			} else {
				"@field.hover.fill"
			}
		border_token =
			if !enabled {
				"@field.disabled.border"
			} else {
				match feedback_border_token(feedback) {
					OverrideBorder(tok) => tok
					DefaultBorder => if (focused) "@field.focused.border" else "@field.rest.border"
				}
			}
		Primitive.Paint.{
			fill_token,
			hover_fill,
			disabled_fill: "@field.disabled.fill",
			border_token,
			hover_border: "@field.hover.border",
			disabled_border: "@field.disabled.border",
			border_width: Uniform(1.0),
			radius: 4.0,
			clip: Bool.True,
		}
	}

	## Bottom accent/error indicator bar layout for a text input box (`2 DIP` when focused or feedback-overridden, else `1 DIP`).
	field_bottom_bar_layout : Bool, Look.Feedback -> Primitive.Layout
	field_bottom_bar_layout = |focused, feedback| Primitive.Layout.{
		pos: Absolute,
		inset: Primitive.Insets.{ bottom: Px(0.0), left: Px(0.0), right: Px(0.0) },
		h: Px(if (focused or feedback_border_token(feedback) != DefaultBorder) 2.0 else 1.0),
	}

	## Bottom accent/error indicator bar paint for a text input box.
	field_bottom_bar_paint : Bool, Bool, Look.Feedback -> Primitive.Paint
	field_bottom_bar_paint = |focused, enabled, feedback| {
		fill_token =
			if !enabled {
				"@field.disabled.border"
			} else {
				match feedback_border_token(feedback) {
					OverrideBorder(tok) => tok
					DefaultBorder => if (focused) "@field.focused.bottom" else "@field.rest.bottom"
				}
			}
		Primitive.Paint.{ fill_token }
	}

	## Inner `prim-text-edit` layout for single-line `text_field`.
	field_edit_layout : Primitive.Layout
	field_edit_layout = Primitive.Layout.{
		pad: Primitive.Edges.{ top: 5.0, right: 6.0, bottom: 6.0, left: 10.0 },
		grow: 1.0,
		shrink: 1.0,
		min_h: Px(30.0),
	}

	## Inner `prim-text-edit` layout for `search_box`.
	search_edit_layout : Primitive.Layout
	search_edit_layout = Primitive.Layout.{
		pad: Primitive.Edges.{ top: 5.0, right: 6.0, bottom: 6.0, left: 4.0 },
		grow: 1.0,
		shrink: 1.0,
		min_h: Px(30.0),
	}

	## Inner `prim-text-edit` style tokens for `text_field`, `text_area`, and `search_box`.
	field_edit_style : Bool, Primitive.TextAlign, Primitive.Numerals -> Primitive.TextEditStyle
	field_edit_style = |enabled, text_align, numerals| Primitive.TextEditStyle.{
		color_token: if (enabled) "@text.primary" else "@text.disabled",
		placeholder_color_token: if (enabled) "@field.placeholder" else "@text.disabled",
		selection_color_token: "@field.selection",
		caret_color_token: if (enabled) "@field.caret" else "@text.disabled",
		text_align,
		numerals,
	}

	## Outer, input-box, and inner edit layouts for `text_area` and `code_area`.
	text_area_layouts : Look.ControlHeight, U32 -> { outer : Primitive.Layout, box : Primitive.Layout, edit : Primitive.Layout }
	text_area_layouts = |height, rows| {
		auto_min_h = (rows.max(1).to_f32() * 20.0) + 14.0
		match height {
			AutoRows => {
				outer: Primitive.Layout.{ dir: Column, w: Pct(100.0) },
				box: Primitive.Layout.{ dir: Stack, w: Pct(100.0), min_w: Px(64.0), min_h: Px(auto_min_h) },
				edit: Primitive.Layout.{ pad: Primitive.Edges.{ top: 6.0, right: 10.0, bottom: 6.0, left: 10.0 }, w: Pct(100.0), min_h: Px(auto_min_h) },
			}
			Fixed(h) => {
				fixed_h = h.max(1).to_f32()
				{
					outer: Primitive.Layout.{ dir: Column, w: Pct(100.0) },
					box: Primitive.Layout.{ dir: Stack, w: Pct(100.0), min_w: Px(64.0), h: Px(fixed_h) },
					edit: Primitive.Layout.{ pad: Primitive.Edges.{ top: 6.0, right: 10.0, bottom: 6.0, left: 10.0 }, w: Pct(100.0), h: Pct(100.0) },
				}
			}
			Fill => {
				outer: Primitive.Layout.{ dir: Column, w: Pct(100.0), h: Pct(100.0), grow: 1.0, min_h: Px(60.0) },
				box: Primitive.Layout.{ dir: Stack, w: Pct(100.0), min_w: Px(64.0), grow: 1.0, min_h: Px(60.0) },
				edit: Primitive.Layout.{ pad: Primitive.Edges.{ top: 6.0, right: 10.0, bottom: 6.0, left: 10.0 }, w: Pct(100.0), h: Pct(100.0), min_h: Px(60.0) },
			}
		}
	}

	## Text-field leading/trailing affix padding and typography recipes.
	adornment_affix_layout : Bool -> Primitive.Layout
	adornment_affix_layout = |is_leading| Primitive.Layout.{
		pad: if (is_leading) Primitive.Edges.{ left: 10.0, right: 2.0 } else Primitive.Edges.{ left: 2.0, right: 10.0 },
		shrink: 0.0,
	}

	adornment_text_paint : Primitive.TextPaint
	adornment_text_paint = Primitive.TextPaint.{
		text_style: "body",
		color_token: "@text.secondary",
		disabled_color: "@text.disabled",
		wrap: NoWrap,
	}

	adornment_glyph_paint : Primitive.TextPaint
	adornment_glyph_paint = Primitive.TextPaint.{
		font_family: "Segoe Fluent Icons",
		font_size: 12.0,
		color_token: "@text.secondary",
		disabled_color: "@text.disabled",
		align: Center,
		wrap: NoWrap,
	}

	adornment_button_layout : Bool -> Primitive.Layout
	adornment_button_layout = |is_leading| Primitive.Layout.{
		dir: Stack,
		align: Center,
		justify: Center,
		w: Px(28.0),
		h: Px(24.0),
		layout_margin: if (is_leading) Primitive.Edges.{ left: 3.0 } else Primitive.Edges.{ right: 3.0 },
		shrink: 0.0,
	}

	adornment_button_paint : Primitive.Paint
	adornment_button_paint = Primitive.Paint.{
		fill_token: "@subtle.transparent",
		hover_fill: "@subtle.secondary",
		pressed_fill: "@subtle.tertiary",
		radius: 4.0,
		cursor: Pointer,
		transitions: faster_fill_transitions,
	}

	field_clear_button_layout : Primitive.Layout
	field_clear_button_layout = Primitive.Layout.{
		dir: Stack,
		align: Center,
		justify: Center,
		w: Px(28.0),
		h: Px(24.0),
		shrink: 0.0,
	}

	# --- Icon ---

	## Standalone Fluent 2 icon container layout (clamped to `8..=256` DIP).
	icon_layout : U32 -> Primitive.Layout
	icon_layout = |size| {
		clamped = size.max(8).min(256).to_f32()
		Primitive.Layout.{
			dir: Stack,
			align: Center,
			justify: Center,
			w: Px(clamped),
			h: Px(clamped),
			shrink: 0.0,
		}
	}

	## Standalone Fluent 2 icon glyph text paint.
	icon_text_paint : U32, Look.SemanticTone -> Primitive.TextPaint
	icon_text_paint = |size, tone| Primitive.TextPaint.{
		font_family: "Segoe Fluent Icons",
		font_size: size.max(8).min(256).to_f32(),
		color_token: semantic_text_token(tone),
		align: Center,
		wrap: NoWrap,
	}

	# --- Expander ---

	## SVG chevron path for `expander` (`expanded == True` points up; `False` points down).
	expander_chevron_path : Bool -> Str
	expander_chevron_path = |expanded|
		if (expanded) "M2.5 7.5 L6 4 L9.5 7.5" else "M2.5 4.5 L6 8 L9.5 4.5"

	## Hosted Fluent 2 expander header row layout and paint.
	expander_header_layout : Primitive.Layout
	expander_header_layout = Primitive.Layout.{
		dir: Row,
		gap: 20.0,
		pad: Primitive.Edges.{ top: 5.0, right: 8.0, bottom: 5.0, left: 16.0 },
		align: Center,
		justify: Between,
		w: Pct(100.0),
		min_h: Px(42.0),
	}

	expander_header_paint : Primitive.Paint
	expander_header_paint = Primitive.Paint.{
		fill_token: "@card.default",
		border_token: "@stroke.card.default",
		hover_border: "@stroke.card.default",
		pressed_border: "@stroke.card.default",
		disabled_border: "@stroke.card.default",
		focus_border: "@stroke.focus.outer",
		border_width: Uniform(1.0),
		radius: 4.0,
	}

	expander_chevron_box_layout : Primitive.Layout
	expander_chevron_box_layout = Primitive.Layout.{
		dir: Stack,
		align: Center,
		justify: Center,
		w: Px(32.0),
		h: Px(32.0),
		shrink: 0.0,
	}

	expander_chevron_box_paint : Primitive.Paint
	expander_chevron_box_paint = Primitive.Paint.{
		fill_token: "@subtle.transparent",
		hover_fill: "@subtle.secondary",
		pressed_fill: "@subtle.tertiary",
		disabled_fill: "@subtle.disabled",
		radius: 4.0,
		transitions: brush_fill_transitions,
	}

	expander_content_layout : Primitive.Layout
	expander_content_layout = Primitive.Layout.{
		dir: Column,
		pad: Primitive.Edges.{ top: 12.0, right: 16.0, bottom: 12.0, left: 16.0 },
		w: Pct(100.0),
		min_h: Px(42.0),
	}

	expander_content_paint : Primitive.Paint
	expander_content_paint = Primitive.Paint.{
		fill_token: "@card.secondary",
		border_token: "@stroke.card.default",
		border_width: PerEdge(Primitive.Edges.{ top: 0.0, right: 1.0, bottom: 1.0, left: 1.0 }),
		radius: 4.0,
	}

	# --- Tabs, Toolbar, RadioGroup, ListBox, ComboBox ---

	## Tab strip outer root layout (`Document` stretches full width, `Underline`/`Segmented` auto-size).
	tab_strip_root_layout : Look.TabStyle -> Primitive.Layout
	tab_strip_root_layout = |style| match style {
		Document => Primitive.Layout.{
			dir: Column,
			gap: 0.0,
			align: Stretch,
			justify: Start,
			w: Pct(100.0),
			min_w: Px(0.0),
		}
		Underline | Segmented => Primitive.Layout.{
			dir: Column,
			gap: 0.0,
			align: Start,
			justify: Start,
			w: Auto,
		}
	}

	## Tab strip inner row layout (`Underline`, `Segmented`, `Document`).
	tab_strip_row_layout : Look.TabStyle -> Primitive.Layout
	tab_strip_row_layout = |style| match style {
		Underline => Primitive.Layout.{
			dir: Row,
			gap: 0.0,
			pad: Primitive.Edges.{ top: 4.0, right: 0.0, bottom: 4.0, left: 0.0 },
			align: Center,
			justify: Start,
			w: Auto,
		}
		Segmented => Primitive.Layout.{
			dir: Row,
			gap: 2.0,
			pad: Primitive.edges_all(3.0),
			align: Center,
			justify: Start,
			w: Auto,
		}
		Document => Primitive.Layout.{
			dir: Row,
			gap: 2.0,
			align: End,
			w: Pct(100.0),
			min_w: Px(0.0),
			min_h_token: "@size.tab-h",
		}
	}

	## Tab strip row surface paint (`Segmented` track, `Document` bottom divider, `Underline` transparent).
	tab_strip_row_paint : Look.TabStyle -> Primitive.Paint
	tab_strip_row_paint = |style| match style {
		Underline => Primitive.Paint.{}
		Segmented => Primitive.Paint.{
			fill_token: "@tab.track.fill",
			border_token: "@tab.track.border",
			border_width: Uniform(1.0),
			radius: 6.0,
		}
		Document => Primitive.Paint.{
			border_token: "@stroke.divider",
			border_width: PerEdge(Primitive.Edges.{ top: 0.0, right: 0.0, bottom: 1.0, left: 0.0 }),
		}
	}

	## Individual tab item outer layout.
	tab_item_layout : Look.TabStyle -> Primitive.Layout
	tab_item_layout = |style| match style {
		Document => Primitive.Layout.{
			dir: Stack,
			align: Stretch,
			justify: Center,
			shrink: 0.0,
			min_w: Px(100.0),
			max_w: Px(240.0),
			min_h_token: "@size.tab-h",
		}
		Segmented => Primitive.Layout.{
			dir: Stack,
			align: Stretch,
			justify: Center,
			shrink: 0.0,
			min_h_token: "@size.control-sm-h",
		}
		Underline => Primitive.Layout.{
			dir: Stack,
			align: Stretch,
			justify: Center,
			shrink: 0.0,
			min_h_token: "@size.tab-h",
		}
	}

	## Individual tab item surface paint for a static `selected` state.
	tab_item_paint : Look.TabStyle, Bool -> Primitive.Paint
	tab_item_paint = |style, selected| match style {
		Underline => Primitive.Paint.{
			fill_token: "@subtle.transparent",
			hover_fill: "@tab.hover.fill",
			pressed_fill: "@tab.pressed.fill",
			border_token: "@subtle.transparent",
			focus_border: "@stroke.focus.outer",
			border_width: Uniform(1.0),
			radius: 4.0,
			cursor: Pointer,
			transitions: brush_fill_transitions,
		}
		Segmented => Primitive.Paint.{
			fill_token: if (selected) "@tab.selected.fill" else "@subtle.transparent",
			hover_fill: if (selected) "@tab.selected.fill" else "@tab.hover.fill",
			pressed_fill: if (selected) "@tab.selected.fill" else "@tab.pressed.fill",
			border_token: if (selected) "@stroke.control.default" else "@subtle.transparent",
			focus_border: "@stroke.focus.outer",
			border_width: Uniform(1.0),
			radius: 4.0,
			cursor: Pointer,
			transitions: brush_fill_transitions,
		}
		Document => Primitive.Paint.{
			fill_token: if (selected) "@card.default" else "@subtle.transparent",
			hover_fill: if (selected) "@card.default" else "@tab.hover.fill",
			pressed_fill: if (selected) "@card.default" else "@tab.pressed.fill",
			border_token: if (selected) "@stroke.card.default" else "@subtle.transparent",
			focus_border: "@stroke.focus.outer",
			border_width: PerEdge(Primitive.Edges.{ top: 1.0, right: 1.0, bottom: 0.0, left: 1.0 }),
			radius: 6.0,
			cursor: Pointer,
			transitions: brush_fill_transitions,
		}
	}

	## Individual tab item label text paint for a static `selected` state.
	tab_item_text_paint : Look.TabStyle, Bool -> Primitive.TextPaint
	tab_item_text_paint = |style, selected| Primitive.TextPaint.{
		text_style: if (style == Document) "caption" else "body",
		color_token: if (selected) "@tab.selected.text" else "@tab.text",
		hover_color: if (selected) "@tab.selected.text" else "@text.primary",
		pressed_color: match style {
			Segmented | Document => if (selected) "@tab.selected.text" else "@text.tertiary"
			Underline => if (selected) "@text.secondary" else "@text.tertiary"
		},
		align: if (style == Document) Start else Center,
		wrap: if (style == Document) Ellipsis else NoWrap,
	}

	## Underline tab active indicator bar layout and paint.
	tab_underline_indicator_layout : Primitive.Layout
	tab_underline_indicator_layout = Primitive.Layout.{
		pos: Absolute,
		inset: Primitive.Insets.{ bottom: Px(0.0), right: Px(12.0), left: Px(12.0) },
		h: Px(3.0),
	}

	tab_underline_indicator_paint : Bool -> Primitive.Paint
	tab_underline_indicator_paint = |selected| Primitive.Paint.{
		fill_token: "@tab.selected.indicator",
		radius: 1.5,
		opacity: if (selected) 1.0 else 0.0,
		transitions: [{ prop: "opacity", duration_ms: FluentTokens.control_fast_ms, ease: EaseOut }],
	}

	## Hosted Fluent 2 horizontal command toolbar layout.
	toolbar_layout : Primitive.Layout
	toolbar_layout = Primitive.Layout.{
		dir: Row,
		gap_token: "@space.gap-sm",
		pad: Primitive.edges_all(4.0),
		align: Center,
		fill_w: Bool.True,
		min_w: Px(0.0),
		min_h_token: "@size.toolbar-h",
		wrap: Bool.True,
	}

	## Hosted Fluent 2 toolbar button paint.
	toolbar_button_paint : Primitive.Paint
	toolbar_button_paint = Primitive.Paint.{
		fill_token: "@subtle.transparent",
		hover_fill: "@subtle.secondary",
		pressed_fill: "@subtle.tertiary",
		disabled_fill: "@subtle.disabled",
		border_token: "@subtle.transparent",
		focus_border: "@stroke.focus.outer",
		border_width: Uniform(1.0),
		radius: 4.0,
		clip: Bool.True,
		transitions: brush_fill_transitions,
	}

	## Hosted Fluent 2 toolbar vertical hairline separator layout and paint.
	toolbar_separator_layout : Primitive.Layout
	toolbar_separator_layout = Primitive.Layout.{
		layout_margin: Primitive.Edges.{ top: 0.0, right: 4.0, bottom: 0.0, left: 4.0 },
		w: Px(1.0),
		min_w: Px(1.0),
		h: Px(20.0),
		shrink: 0.0,
	}

	toolbar_separator_paint : Primitive.Paint
	toolbar_separator_paint = Primitive.Paint.{
		fill_token: "@stroke.divider",
		radius: 0.5,
	}

	## Hosted Fluent 2 radio group and radio item layouts and paints.
	radio_group_layout : Primitive.Layout
	radio_group_layout = Primitive.Layout.{ dir: Column, gap: 8.0, fill_w: Bool.True }

	radio_item_layout : Primitive.Layout
	radio_item_layout = Primitive.Layout.{
		dir: Row,
		gap: 8.0,
		pad: Primitive.Edges.{ top: 0.0, right: 6.0, bottom: 0.0, left: 6.0 },
		align: Center,
		min_h: Px(32.0),
	}

	radio_item_paint : Primitive.Paint
	radio_item_paint = Primitive.Paint.{
		border_token: "@subtle.transparent",
		focus_border: "@stroke.focus.outer",
		border_width: Uniform(1.0),
		radius: 7.0,
	}

	radio_circle_layout : Primitive.Layout
	radio_circle_layout = Primitive.Layout.{
		dir: Stack,
		align: Center,
		justify: Center,
		w: Px(20.0),
		h: Px(20.0),
		shrink: 0.0,
	}

	radio_circle_paint : Bool -> Primitive.Paint
	radio_circle_paint = |selected|
		if selected {
			Primitive.Paint.{
				fill_token: "@accent.default",
				hover_fill: "@accent.secondary",
				pressed_fill: "@accent.tertiary",
				disabled_fill: "@accent.disabled",
				border_token: "@accent.default",
				hover_border: "@accent.secondary",
				pressed_border: "@accent.tertiary",
				disabled_border: "@accent.disabled",
				border_width: Uniform(1.0),
				radius: 10.0,
			}
		} else {
			Primitive.Paint.{
				fill_token: "@control.alt.secondary",
				hover_fill: "@control.alt.tertiary",
				pressed_fill: "@control.alt.quaternary",
				disabled_fill: "@subtle.disabled",
				border_token: "@stroke.control.strong",
				hover_border: "@stroke.control.strong",
				pressed_border: "@stroke.control.strong.disabled",
				disabled_border: "@stroke.control.strong.disabled",
				border_width: Uniform(1.0),
				radius: 10.0,
			}
		}

	radio_dot_layout : Primitive.Layout
	radio_dot_layout = Primitive.Layout.{ w: Px(10.0), h: Px(10.0), shrink: 0.0 }

	radio_dot_paint : Primitive.Paint
	radio_dot_paint = Primitive.Paint.{
		fill_token: "@text.on-accent",
		border_token: "@stroke.control.secondary",
		disabled_border: "@stroke.control.default",
		border_width: Uniform(1.0),
		radius: 5.0,
	}

	## Encode `Look.WinSelection` to its wire string (`""` or key).
	selection_word : Look.WinSelection -> Str
	selection_word = |selection| match selection {
		NoSelection => ""
		Selected(key) => key
	}

	## Hosted `list_box` root layout and static wire attributes.
	list_box_layout : Primitive.Layout
	list_box_layout = Primitive.Layout.{ dir: Column, w: Pct(100.0) }

	list_box_extra_attrs : List(a), (name, Str -> a), { selected : Look.WinSelection, visible_rows : U32, height : Look.ControlHeight, label : Str, enabled : Bool } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	list_box_extra_attrs = |attrs, mk, props|
		attrs
			.append(mk("spec-kind", "list-box"))
			.append(mk("spec-selected", selection_word(props.selected)))
			.append(mk("visible-rows", props.visible_rows.to_str()))
			.append(mk("height", control_height_word(props.height)))
			.append(mk("a11y-role", "list-box"))
			|> add_non_empty(mk, "a11y-name", props.label)
			|> add_if(mk, !props.enabled, "a11y-disabled", "true")

	## Hosted `combo_box` outer layout and static wire attributes.
	combo_box_layout : Look.SizeSpec -> Primitive.Layout
	combo_box_layout = control_width_layout

	combo_box_extra_attrs : List(a), (name, Str -> a), { selected : Look.WinSelection, label : Str, enabled : Bool, placeholder : Str, tooltip : Str, feedback : Look.Feedback, label_visibility : Look.LabelVisibility } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	combo_box_extra_attrs = |attrs, mk, props| {
		fb_msg = feedback_message(props.feedback)
		fb_id = text_field_a11y_id(props.label, "combo-feedback")
		attrs
			.append(mk("spec-kind", "combo-box"))
			.append(mk("spec-selected", selection_word(props.selected)))
			.append(mk("a11y-role", "combo-box"))
			|> add_non_empty(mk, "a11y-name", props.label)
			|> add_if(mk, !props.enabled, "a11y-disabled", "true")
			|> add_if(mk, is_feedback_invalid(props.feedback), "a11y-invalid", "true")
			|> add_non_empty(mk, "a11y-description", props.tooltip)
			|> add_if(mk, has_feedback(props.feedback), "a11y-described-by", fb_id)
			|> add_non_empty(mk, "tooltip", props.tooltip)
			|> add_non_empty(mk, "feedback", fb_msg)
			|> add_non_empty(mk, "placeholder", props.placeholder)
			|> add_if(mk, props.label_visibility == AccessibleOnly, "label-visibility", "accessible-only")
	}

	# --- Fluent 2 Overlay Recipes ---

	## Overlay surface kind (`overlay-kind`).
	OverlayKind : [Menu, Flyout, Tooltip, Dialog]

	## Encode `OverlayKind` as its `overlay-kind` wire word.
	overlay_kind_word : OverlayKind -> Str
	overlay_kind_word = |kind| match kind {
		Menu => "menu"
		Flyout => "flyout"
		Tooltip => "tooltip"
		Dialog => "dialog"
	}

	## Whether the host light-dismisses an overlay kind on outside clicks.
	overlay_dismisses_on_outside : OverlayKind -> Bool
	overlay_dismisses_on_outside = |kind| match kind {
		Menu | Flyout => Bool.True
		Tooltip | Dialog => Bool.False
	}

	## In-scene fallback inset of an overlay root relative to its anchor parent.
	overlay_placement_inset : Look.OverlayPlacement -> Primitive.Insets
	overlay_placement_inset = |placement| match placement {
		BottomStart | Bottom | BottomEnd => Primitive.Insets.{ top: Pct(100.0), left: Px(0.0) }
		TopStart | Top | TopEnd => Primitive.Insets.{ bottom: Pct(100.0), left: Px(0.0) }
		RightStart | Right => Primitive.Insets.{ top: Px(0.0), left: Pct(100.0) }
		LeftStart | Left => Primitive.Insets.{ top: Px(0.0), right: Pct(100.0) }
		Auto | Cursor | Center => Primitive.Insets.{ top: Px(0.0), left: Px(0.0) }
	}

	## Append static overlay root wire markers matching `FluentOverlays.hosted_overlay_root_attrs`.
	overlay_root_attrs : List(a), (name, Str -> a), OverlayKind, Bool, Look.OverlayPlacement -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	overlay_root_attrs = |attrs, mk, kind, open, placement|
		attrs
			.append(mk("overlay-kind", overlay_kind_word(kind)))
			.append(mk("overlay-open", bool_word(open)))
			.append(mk("overlay-placement", Look.overlay_placement_word(placement)))
			.append(mk("overlay-backdrop", if (kind == Dialog) "smoke" else "acrylic"))
			.append(mk("overlay-dismiss-on-outside", bool_word(overlay_dismisses_on_outside(kind))))
			.append(mk("overlay-modal", bool_word(kind == Dialog)))

	## Append coordinate-anchor wire markers (`overlay-anchor-rect`, `overlay-anchor-space`, `overlay-gap-dip`).
	anchored_overlay_extra_attrs : List(a), (name, Str -> a), Look.AnchorRect, Look.AnchorSpace, U32 -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	anchored_overlay_extra_attrs = |attrs, mk, anchor, space, gap_dip|
		attrs
			.append(mk("overlay-anchor-rect", Look.anchor_rect_word(anchor)))
			.append(mk("overlay-anchor-space", Look.anchor_space_word(space)))
			.append(mk("overlay-gap-dip", gap_dip.to_str()))

	## MenuFlyoutPresenter layout and paint.
	menu_surface_layout : Look.OverlayPlacement -> Primitive.Layout
	menu_surface_layout = |placement| Primitive.Layout.{
		dir: Column,
		pos: Absolute,
		inset: overlay_placement_inset(placement),
		pad: Primitive.Edges.{ top: 2.0, bottom: 2.0 },
		min_w: Px(96.0),
		min_h: Px(32.0),
	}

	menu_surface_paint : Primitive.Paint
	menu_surface_paint = Primitive.Paint.{
		fill_token: "@menu.fill",
		border_token: "@menu.border",
		border_width: Uniform(1.0),
		radius: 8.0,
	}

	## FlyoutPresenter layout with custom sizing bounds.
	flyout_layout_sized : Look.OverlayPlacement, { pad : Primitive.Edges, min_w : Primitive.Dim, min_h : Primitive.Dim, max_w : Primitive.Dim, max_h : Primitive.Dim } -> Primitive.Layout
	flyout_layout_sized = |placement, sizing| Primitive.Layout.{
		dir: Column,
		pos: Absolute,
		inset: overlay_placement_inset(placement),
		pad: sizing.pad,
		min_w: sizing.min_w,
		min_h: sizing.min_h,
		max_w: sizing.max_w,
		max_h: sizing.max_h,
	}

	## Default FlyoutPresenter layout (WinUI 15/16/17/16 padding, 96x40..456x758) and paint.
	flyout_layout : Look.OverlayPlacement -> Primitive.Layout
	flyout_layout = |placement| flyout_layout_sized(
		placement,
		{
			pad: Primitive.Edges.{ top: 15.0, right: 16.0, bottom: 17.0, left: 16.0 },
			min_w: Px(96.0),
			min_h: Px(40.0),
			max_w: Px(456.0),
			max_h: Px(758.0),
		},
	)

	flyout_paint : Primitive.Paint
	flyout_paint = Primitive.Paint.{
		fill_token: "@menu.fill",
		border_token: "@menu.border",
		border_width: Uniform(1.0),
		radius: 8.0,
		clip: Bool.True,
	}

	## Hosted ToolTip / AnchoredTooltip layout, surface paint, text paint, and wire attrs.
	tooltip_layout : Look.OverlayPlacement -> Primitive.Layout
	tooltip_layout = |placement| Primitive.Layout.{
		dir: Column,
		pos: Absolute,
		inset: overlay_placement_inset(placement),
		pad: Primitive.Edges.{ top: 6.0, right: 9.0, bottom: 8.0, left: 9.0 },
		max_w: Px(320.0),
	}

	tooltip_paint : Primitive.Paint
	tooltip_paint = Primitive.Paint.{
		fill_token: "@tooltip.fill",
		border_token: "@tooltip.border",
		border_width: Uniform(1.0),
		radius: 4.0,
	}

	tooltip_text_paint : Primitive.TextPaint
	tooltip_text_paint = Primitive.TextPaint.{
		text_style: "caption",
		color_token: "@tooltip.text",
	}

	tooltip_extra_attrs : List(a), (name, Str -> a), [Automatic, Controlled], U32, U32 -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	tooltip_extra_attrs = |attrs, mk, trigger, show_delay_ms, reshow_delay_ms|
		attrs
			.append(mk("spec-kind", "tooltip"))
			.append(mk("tooltip-trigger", if (trigger == Automatic) "automatic" else "controlled"))
			.append(mk("tooltip-delay-ms", show_delay_ms.to_str()))
			.append(mk("tooltip-reshow-ms", reshow_delay_ms.to_str()))
			.append(mk("tooltip-hide-ms", FluentTokens.control_faster_ms.to_str()))

	## Minimum and maximum width bounds in DIPs for a `Look.DialogSize` preset.
	dialog_size_bounds : Look.DialogSize -> { min_w : U32, max_w : U32 }
	dialog_size_bounds = |size| match size {
		Compact => { min_w: 320, max_w: 360 }
		Standard => { min_w: 320, max_w: 548 }
		Wide => { min_w: 480, max_w: 760 }
		Max => { min_w: 480, max_w: 1200 }
		Custom(w) => {
			clamped = if (w < 320) 320 else if (w > 1200) 1200 else w
			{ min_w: 320, max_w: clamped }
		}
	}

	## Hosted Fluent 2 ContentDialog root layout, surface paint, and region layouts/paints.
	dialog_layout : Look.DialogSize -> Primitive.Layout
	dialog_layout = |size| {
		bounds = dialog_size_bounds(size)
		Primitive.Layout.{
			dir: Column,
			pos: Absolute,
			inset: overlay_placement_inset(Center),
			min_w: Px(bounds.min_w.to_f32()),
			max_w: Px(bounds.max_w.to_f32()),
			min_h: Px(184.0),
			max_h: Px(756.0),
		}
	}

	dialog_paint : Primitive.Paint
	dialog_paint = Primitive.Paint.{
		fill_token: "@dialog.fill",
		border_token: "@dialog.border",
		border_width: Uniform(1.0),
		radius: 8.0,
		clip: Bool.True,
	}

	dialog_header_layout : Primitive.Layout
	dialog_header_layout = Primitive.Layout.{
		dir: Column,
		gap: 4.0,
		shrink: 0.0,
		pad: Primitive.Edges.{ top: 24.0, right: 24.0, bottom: 12.0, left: 24.0 },
	}

	dialog_header_paint : Primitive.Paint
	dialog_header_paint = Primitive.Paint.{ fill_token: "@dialog.content" }

	dialog_body_layout : Primitive.Layout
	dialog_body_layout = Primitive.Layout.{
		dir: Column,
		grow: 1.0,
		min_h: Px(0.0),
		pad: Primitive.Edges.{ top: 0.0, right: 24.0, bottom: 24.0, left: 24.0 },
	}

	dialog_body_paint : Primitive.Paint
	dialog_body_paint = Primitive.Paint.{ fill_token: "@dialog.content" }

	dialog_footer_layout : Primitive.Layout
	dialog_footer_layout = Primitive.Layout.{
		dir: Row,
		gap: 8.0,
		shrink: 0.0,
		pad: Primitive.edges_all(24.0),
		align: Center,
		justify: End,
	}

	dialog_footer_paint : Primitive.Paint
	dialog_footer_paint = Primitive.Paint.{
		fill_token: "@dialog.footer",
		border_token: "@dialog.separator",
		border_width: PerEdge(Primitive.Edges.{ top: 1.0 }),
	}

	## Append wire attributes for a hosted ContentDialog matching `FluentOverlays.hosted_dialog_view`.
	dialog_extra_attrs : List(a), (name, Str -> a), { open : Bool, size : Look.DialogSize, dismiss_on_outside : Bool, title : Str, subtitle : Str } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	dialog_extra_attrs = |attrs, mk, props| {
		bounds = dialog_size_bounds(props.size)
		attrs
			.append(mk("overlay-kind", "dialog"))
			.append(mk("overlay-open", bool_word(props.open)))
			.append(mk("overlay-placement", "center"))
			.append(mk("overlay-backdrop", "smoke"))
			.append(mk("overlay-dismiss-on-outside", bool_word(props.dismiss_on_outside)))
			.append(mk("overlay-modal", "true"))
			.append(mk("overlay-min-w", bounds.min_w.to_str()))
			.append(mk("overlay-max-w", bounds.max_w.to_str()))
			.append(mk("spec-kind", "dialog"))
			.append(mk("a11y-modal", "true"))
			.append(mk("a11y-name", props.title))
			.append(mk("dialog-title", props.title))
			.append(mk("dialog-subtitle", props.subtitle))
			.append(mk("overlay-smoke", "@smoke"))
	}

	# --- Fluent 2 Collection Recipes ---

	## Horizontal padding for a collection column header cell (`top,right,bottom,left`).
	## Col 0 uses `left: 13` to align with row col 0 text start (`pad 4 + pill 3 + gap 6`);
	## the final column uses `right: 8` for clearance next to the scrollbar gutter.
	collection_header_pad : U64, U64 -> Str
	collection_header_pad = |col_idx, col_count|
		if col_idx == 0 {
			"0,8,0,13"
		} else if col_idx + 1 == col_count {
			"0,8,0,4"
		} else {
			"0,4"
		}

	## Horizontal padding for a collection row cell (`top,right,bottom,left`).
	## Col 0 uses `left: 4` (before the 3 DIP selection pill + 6 DIP margin);
	## the final column uses `right: 8` for clearance next to the scrollbar gutter.
	collection_cell_pad : U64, U64 -> Str
	collection_cell_pad = |col_idx, col_count|
		if col_idx == 0 or col_idx + 1 == col_count {
			"0,8,0,4"
		} else {
			"0,4"
		}

	## Standard column header bar height in DIPs.
	collection_header_height : F32
	collection_header_height = 32.0

	## Height in DIPs reserved for the horizontal scrollbar gutter.
	collection_horizontal_gutter : F32
	collection_horizontal_gutter = 12.0

	## Minimum width floor (DIPs) applied to column 0 in a `tree_grid`.
	tree_grid_first_col_min_dip : F32
	tree_grid_first_col_min_dip = 100.0

	## Row height in DIPs for a collection `Look.Density`.
	collection_row_height : Look.Density -> F32
	collection_row_height = |density| match density {
		Compact => 28.0
		Standard => 32.0
		Comfortable => 40.0
	}

	## Wire density word for collections (`"compact"`, `"standard"`, `"comfortable"`).
	collection_density_word : Look.Density -> Str
	collection_density_word = |density| match density {
		Compact => "compact"
		Standard => "standard"
		Comfortable => "comfortable"
	}

	## Root layout of a `list_view`, `tree_view`, or `tree_grid`.
	collection_root_layout : Look.ControlHeight -> Primitive.Layout
	collection_root_layout = |height| match height {
		Fill => Primitive.Layout.{ dir: Column, w: Pct(100.0), grow: 1.0, min_w: Px(0.0), min_h: Px(0.0) }
		AutoRows | Fixed(_) => Primitive.Layout.{ dir: Column, w: Pct(100.0), min_w: Px(0.0) }
	}

	## Virtual scroll viewport layout of a `list_view`, `tree_view`, or `tree_grid`.
	collection_scroll_layout : Look.ControlHeight, U32, F32, F32 -> Primitive.Layout
	collection_scroll_layout = |height, visible_rows, row_h, extra_h| match height {
		Fill => Primitive.Layout.{ grow: 1.0, min_h: Px(0.0), w: Pct(100.0) }
		Fixed(px) => Primitive.Layout.{ h: Px(px.max(48).to_f32()), w: Pct(100.0) }
		AutoRows => Primitive.Layout.{ h: Px(visible_rows.max(1).to_f32() * row_h + extra_h + 2.0), w: Pct(100.0) }
	}

	## Minimum width (DIPs) of one column specification.
	column_min_width : { width : Look.WinColumnWidth, min_width : U32 }, F32 -> F32
	column_min_width = |col, floor_dip| {
		min_w = col.min_width.max(20).to_f32().max(floor_dip)
		match col.width {
			Fixed(dip) => dip.to_f32().max(min_w)
			Auto => min_w.max(80.0)
			FitContent => min_w
			Fill => min_w
			Weighted(_) => min_w
		}
	}

	## Sum of minimum column widths (DIPs), enforcing the 100 DIP floor on col 0 when `is_tree_grid` is `True`.
	columns_min_width : List({ width : Look.WinColumnWidth, min_width : U32 }), Bool -> F32
	columns_min_width = |columns, is_tree_grid| {
		var $sum = 0.0.F32
		var $idx = 0.U64
		for col in columns {
			floor_dip = if (is_tree_grid and $idx == 0) tree_grid_first_col_min_dip else 20.0
			$sum = $sum + column_min_width(col, floor_dip)
			$idx = $idx + 1
		}
		$sum
	}

	## Convenience overload accepting `List(Look.WinColumn)` directly.
	win_columns_min_width : List(Look.WinColumn), Bool -> F32
	win_columns_min_width = |columns, is_tree_grid| {
		var $sum = 0.0.F32
		var $idx = 0.U64
		for col in columns {
			floor_dip = if (is_tree_grid and $idx == 0) tree_grid_first_col_min_dip else 20.0
			$sum = $sum + column_min_width({ width: col.width, min_width: col.min_width }, floor_dip)
			$idx = $idx + 1
		}
		$sum
	}

	## Encode column tracks as a CSS Grid `layout-grid-tracks` string.
	encode_column_tracks : List({ width : Look.WinColumnWidth, min_width : U32, max_width : U32 }), Bool -> Str
	encode_column_tracks = |columns, is_tree_grid| {
		if columns.is_empty() {
			return "minmax(0,1fr)"
		}
		var $tracks = List.with_capacity(columns.len())
		var $idx = 0.U64
		for col in columns {
			floor_dip = if (is_tree_grid and $idx == 0) tree_grid_first_col_min_dip else 20.0
			min_w = col.min_width.max(20).to_f32().max(floor_dip)
			track : Primitive.GridTrack
			track = match col.width {
				Fixed(dip) => Px(dip.to_f32().max(min_w))
				Auto => MinMax(MinPx(min_w.max(80.0)), MaxFr(1.0))
				FitContent =>
					if col.max_width > 0 {
						MinMax(MinPx(min_w), FitContentPx(col.max_width.to_f32().max(min_w)))
					} else {
						MinMax(MinPx(min_w), MaxContent)
					}
				Fill => MinMax(MinPx(min_w), MaxFr(1.0))
				Weighted(w) => MinMax(MinPx(min_w), MaxFr(w.max(1).to_f32()))
			}
			$tracks = $tracks.append(track)
			$idx = $idx + 1
		}
		Primitive.encode_grid_tracks($tracks)
	}

	## Convenience overload accepting `List(Look.WinColumn)` directly.
	encode_win_column_tracks : List(Look.WinColumn), Bool -> Str
	encode_win_column_tracks = |columns, is_tree_grid|
		encode_column_tracks(
			columns.map(|c| { width: c.width, min_width: c.min_width, max_width: c.max_width }),
			is_tree_grid,
		)

	## Append root layout, spec, and accessibility attributes for a collection (`list-view`, `tree-view`, `tree-grid`).
	collection_root_attrs_with : List(a), (name, Str -> a), { spec_kind : Str, height : Look.ControlHeight, density : Look.Density, label : Str, selected : Str, sort : Str, a11y_role : Str, enabled : Bool, row_count : U64, col_count : U64, multiselectable : Bool } -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	collection_root_attrs_with = |attrs, mk, props|
		attrs
			|> Primitive.append_static_layout_attrs_with(collection_root_layout(props.height), mk)
			.append(mk("spec-kind", props.spec_kind))
			.append(mk("density", collection_density_word(props.density)))
			.append(mk("spec-label", props.label))
			.append(mk("spec-selected", props.selected))
			|> add_non_empty(mk, "spec-sort", props.sort)
			.append(mk("a11y-role", props.a11y_role))
			|> add_non_empty(mk, "a11y-name", props.label)
			|> add_if(mk, !props.enabled, "a11y-disabled", "true")
			.append(mk("a11y-row-count", props.row_count.to_str()))
			|> add_if(mk, props.col_count > 0, "a11y-col-count", props.col_count.to_str())
			|> add_if(mk, props.multiselectable, "a11y-multiselectable", "true")

	## Cell alignment wire word (`"start"`, `"center"`, `"end"`).
	cell_align_word : Look.FluentTextAlign -> Str
	cell_align_word = |align| match align {
		Start => "start"
		Center => "center"
		End => "end"
	}

	## Cell numeral metric wire word (`"proportional"`, `"tabular"`).
	cell_numerals_word : Look.NumeralStyle -> Str
	cell_numerals_word = |numerals| match numerals {
		Proportional => "proportional"
		Tabular => "tabular"
	}

	## Whether a `Look.CellPresentation` is a 6-step heatmap fill (`Heat1..Heat6`).
	is_heat_presentation : Look.CellPresentation -> Bool
	is_heat_presentation = |pres| match pres {
		Heat1 | Heat2 | Heat3 | Heat4 | Heat5 | Heat6 => Bool.True
		Plain | Pill => Bool.False
	}

	## Outer cell background fill for `Look.CellPresentation` (edge-to-edge tint for `Heat1..Heat6`).
	cell_bg_fill_token : Look.CellPresentation -> Str
	cell_bg_fill_token = |pres| match pres {
		Heat1 => "#0078D414"
		Heat2 => "#0078D426"
		Heat3 => "#0078D43D"
		Heat4 => "#0078D459"
		Heat5 => "#0078D475"
		Heat6 => "#0078D494"
		Plain | Pill => "#00000000"
	}

	## Inner pill badge fill token for a cell (`Pill` presentation only).
	cell_pill_fill_token : Look.SemanticTone, Look.CellPresentation -> Str
	cell_pill_fill_token = |tone, pres| match pres {
		Pill =>
			match tone {
				Positive => "@badge.success.fill"
				Warning => "@badge.warning.fill"
				Critical => "@badge.critical.fill"
				Accent | Primary | Secondary => "@subtle.secondary"
			}
		Plain | Heat1 | Heat2 | Heat3 | Heat4 | Heat5 | Heat6 => "#00000000"
	}

	## Append typography attributes for a collection cell font (`Default`, `Monospace`, or `PackagedFont`).
	cell_font_attrs_with : List(a), (name, Str -> a), [Default, Monospace, PackagedFont({ asset : Str, family : Str, face : [Regular, Bold, Italic, BoldItalic], size_scale_pct : U16 })] -> List(a)
		where [name.from_quote : Str -> Try(name, _)]
	cell_font_attrs_with = |attrs, mk, font| match font {
		Default => attrs.append(mk("text-style", "body"))
		Monospace => attrs.append(mk("text-style", "monospace"))
		PackagedFont(pf) => {
			base = attrs
				.append(mk("text-style", "body"))
				|> add_non_empty(mk, "font-asset", pf.asset)
				|> add_non_empty(mk, "font-family", pf.family)
				|> add_if(mk, pf.size_scale_pct != 100, "font-size-scale", format_size_scale_pct(pf.size_scale_pct))
			match pf.face {
				Regular => base
				Bold => base.append(mk("font-weight", "700"))
				Italic => base.append(mk("text-italic", "true"))
				BoldItalic => base.append(mk("font-weight", "700")).append(mk("text-italic", "true"))
			}
		}
	}

	## Subtle pill fill token for a tree item badge (`@subtle.secondary` for `Secondary`).
	tree_badge_fill_token : Look.SemanticTone -> Str
	tree_badge_fill_token = |tone| match tone {
		Primary => "@badge.primary.fill"
		Secondary => "@subtle.secondary"
		Accent => "@badge.accent.fill"
		Positive => "@badge.success.fill"
		Warning => "@badge.warning.fill"
		Critical => "@badge.critical.fill"
	}

	## Readable text token for a tree item badge (`@text.secondary` for `Secondary`).
	tree_badge_text_token : Look.SemanticTone -> Str
	tree_badge_text_token = |tone| match tone {
		Primary => "@badge.primary.text"
		Secondary => "@text.secondary"
		Accent => "@badge.accent.text"
		Positive => "@badge.success.text"
		Warning => "@badge.warning.text"
		Critical => "@badge.critical.text"
	}
}

# --- Private math & parsing helpers ---

unit_clamp : F64 -> F64
unit_clamp = |value| if (value >= 0.0) value.min(1.0) else 0.0

is_finite_f64 : F64 -> Bool
is_finite_f64 = |v| !v.is_nan() and (v - v) == 0.0

pow10_f64 : U8 -> F64
pow10_f64 = |exp| {
	var $acc = 1.0
	var $i = 0.U8
	while $i < exp {
		$acc = $acc * 10.0
		$i = $i + 1
	}
	$acc
}

pow10_i64 : U8 -> I64
pow10_i64 = |exp| {
	var $acc = 1.I64
	var $i = 0.U8
	while $i < exp {
		$acc = $acc * 10
		$i = $i + 1
	}
	$acc
}

hex_to_u32 : Str -> Try(U32, [InvalidHex])
hex_to_u32 = |raw| {
	bytes = raw.to_utf8()
	if bytes.is_empty() or bytes.len() > 8 {
		return Err(InvalidHex)
	}
	var $acc = 0.U32
	for byte in bytes {
		digit =
			if byte >= '0' and byte <= '9' {
				(byte - '0').to_u32()
			} else if byte >= 'A' and byte <= 'F' {
				(byte - 'A' + 10).to_u32()
			} else if byte >= 'a' and byte <= 'f' {
				(byte - 'a' + 10).to_u32()
			} else {
				return Err(InvalidHex)
			}
		$acc = ($acc * 16) + digit
	}
	Ok($acc)
}

# --- Pure expect tests ---

pair_attr : Str, Str -> (Str, Str)
pair_attr = |name, value| (name, value)

## All 6 polymorphic `Primitive.append_static_*_attrs_with` encoders work with a plain `(Str, Str)` sink.
expect {
	layout_pairs = Primitive.append_static_layout_attrs_with(
		[],
		Primitive.Layout.{ dir: Row, gap_token: "@space.gap", align: Center, w: Pct(100.0) },
		pair_attr,
	)
	paint_pairs = Primitive.append_static_paint_attrs_with(
		[],
		Primitive.Paint.{ fill_token: "@card.default", border_token: "@stroke.card.default", border_width: Uniform(1.0), radius: 8.0, hover_fill: "@card.secondary" },
		pair_attr,
	)
	text_pairs = Primitive.append_static_text_paint_attrs_with(
		[],
		Primitive.TextPaint.{ text_style: "subtitle", text_tone: "accent", align: Center, wrap: Ellipsis, numerals: Tabular },
		pair_attr,
	)
	shape_pairs = Primitive.append_static_shape_paint_attrs_with(
		[],
		Primitive.ShapePaint.{ kind: Circle, fill_token: "@slider.thumb.inner", stroke_width: 2.0 },
		pair_attr,
	)
	edit_pairs = Primitive.append_static_text_edit_style_attrs_with(
		[],
		Primitive.TextEditStyle.{
			color_token: "@text.primary",
			placeholder_color_token: "@field.placeholder",
			selection_color_token: "@field.selection",
			caret_color_token: "@field.caret",
			numerals: Tabular,
		},
		pair_attr,
	)
	a11y_pairs = Primitive.append_static_a11y_attrs_with(
		[],
		Primitive.A11y.{ role: Role(Button), name: "Save", disabled: Bool.True, actions: [Click, Focus] },
		pair_attr,
	)
	layout_pairs == [("layout-dir", "row"), ("layout-gap", "@space.gap"), ("layout-align", "center"), ("layout-w", "100%")]
		and paint_pairs == [("fill", "@card.default"), ("border-color", "@stroke.card.default"), ("border-width", "1"), ("radius", "8"), ("hover-fill", "@card.secondary")]
		and text_pairs == [("text-style", "subtitle"), ("text-tone", "accent"), ("text-align", "center"), ("text-wrap", "ellipsis"), ("text-tabular", "true")]
		and shape_pairs == [("shape-kind", "circle"), ("fill", "@slider.thumb.inner"), ("stroke-width", "2")]
		and edit_pairs == [("text-tabular", "true"), ("color", "@text.primary"), ("placeholder-color", "@field.placeholder"), ("selection-color", "@field.selection"), ("caret-color", "@field.caret")]
		and a11y_pairs == [("a11y-role", "button"), ("a11y-name", "Save"), ("a11y-disabled", "true"), ("a11y-actions", "click,focus")]
}

## Layout, panel, scroll_view, split_pane, status_text, media, and window polymorphic encoders match canonical wire output.
expect {
	scroll_pairs = UiAttrs.scroll_view_extra_attrs([], pair_attr)
	panel_pairs = UiAttrs.panel_extra_attrs_props(
		[],
		pair_attr,
		Look.PanelProps.{
			surface: ShaderSurface({ shader: "glow.cso", parameters: [{ name: "hue", value: 0.5 }] }),
			test_id: "hero",
		},
	)
	split_pairs = UiAttrs.split_pane_extra_attrs_props([], pair_attr, Look.SplitPaneProps.{ orientation: Vertical, initial_primary: 200, min_primary: 100, min_secondary: 120, height: Fixed(480) })
	status_pairs = UiAttrs.status_text_attrs([], pair_attr, Look.WinStatusTextProps.{ announcement: Assertive, text: Look.FluentTextProps.{ tone: PositiveText, width: Fill } })
	asset_pairs = UiAttrs.asset_image_attrs([], pair_attr, { asset: "asset-ref:logo.png", width: 64, height: 32, fit: Stretch, description: Described({ label: "Logo", details: "Brand mark" }) })
	win_pairs = UiAttrs.window_attrs(
		[],
		pair_attr,
		{
			appearance: Look.AppearanceProps.{ backdrop: Mica },
			taskbar_progress: Determinate({ completed: 3, total: 10 }),
			title: Title("Demo"),
			visibility: Visible,
			min_size: Constrained({ width: Dip(640), height: Dip(480) }),
			max_size: Unbounded,
			startup: Look.WinWindowStartup.{ position: Centered, state: Normal, size: Size({ width: 1024, height: 720 }) },
		},
	)
	scroll_pairs.contains(("spec-kind", "scroll-view"))
		and scroll_pairs.contains(("sv-bar", "12"))
		and scroll_pairs.contains(("sv-thumb-min", "30"))
		and scroll_pairs.contains(("sv-hide-delay", "2000"))
		and panel_pairs == [("spec-kind", "panel"), ("backdrop", "shader\nglow.cso\nhue=0.5"), ("data-testid", "hero")]
		and split_pairs == [("spec-kind", "split-pane"), ("split-orientation", "vertical"), ("split-initial-primary", "200"), ("split-min-primary", "100"), ("split-min-secondary", "120"), ("split-height", "480")]
		and status_pairs.contains(("spec-kind", "status-text"))
		and status_pairs.contains(("announcement", "assertive"))
		and status_pairs.contains(("text-tone", "success"))
		and status_pairs.contains(("a11y-role", "status"))
		and status_pairs.contains(("a11y-live", "assertive"))
		and status_pairs.contains(("fill", "true"))
		and asset_pairs.contains(("spec-kind", "asset-image"))
		and asset_pairs.contains(("image-fit", "fill"))
		and asset_pairs.contains(("graphic-kind", "described"))
		and asset_pairs.contains(("a11y-description", "Brand mark"))
		and win_pairs.contains(("backdrop", "mica"))
		and win_pairs.contains(("window-title", "text:Demo"))
		and win_pairs.contains(("min-size", "640,480"))
		and win_pairs.contains(("startup-position", "centered"))
		and win_pairs.contains(("startup-size", "1024,720"))
}

## Fluent 2 button, badge, infobar, progress, checkbox, and toggle recipes match FluentControls ground truth.
expect {
	btn_std = UiAttrs.button_recipe(Standard, Standard)
	btn_def = UiAttrs.button_recipe(Standard, WindowDefault)
	btn_acc = UiAttrs.button_recipe(Accent, Standard)
	btn_crit = UiAttrs.button_recipe(Critical, Standard)
	ib_err = UiAttrs.infobar_tokens(Critical)
	prog_pairs = UiAttrs.progress_a11y_attrs([], pair_attr, Determinate({ completed: 4, total: 10 }), "Syncing")
	ring_m = UiAttrs.progress_ring_metrics(32)
	btn_std.paint.fill_token == "@control.default"
		and btn_std.paint.border_token == "@stroke.control.default"
		and btn_def.paint.border_token == "@accent.default"
		and btn_acc.fg_rest == "@text.on-accent"
		and btn_crit.paint.fill_token == "@critical.default"
		and UiAttrs.button_pad_str(Bool.True, Bool.False) == "@space.pad-y,@space.pad-y,@space.pad-y,@space.pad-y"
		and UiAttrs.button_pad_str(Bool.True, Bool.True) == "@space.pad-y,@space.pad-x,@space.pad-y,@space.pad-x"
		and UiAttrs.badge_paint(Positive).fill_token == "@badge.success.fill"
		and UiAttrs.badge_text_paint(Positive).color_token == "@badge.success.text"
		and ib_err.fill == "@infobar.error.fill"
		and ib_err.live == "assertive"
		and prog_pairs == [("a11y-name", "Syncing"), ("a11y-role", "progress"), ("a11y-value-now", "4"), ("a11y-value-min", "0"), ("a11y-value-max", "10"), ("a11y-read-only", "true")]
		and ring_m.stroke_w == 3.0
		and !UiAttrs.progress_ring_arc(ring_m.size, ring_m.radius, 0.25).is_empty()
		and UiAttrs.checkbox_box_paint(Bool.True).fill_token == "@checkbox.checked.fill"
		and UiAttrs.toggle_track_layout(Bool.True).justify == End
		and UiAttrs.toggle_track_paint(Bool.False).fill_token == "@toggle.off.fill"
}

## Slider & RangeSlider I32, I64, and F64 domain normalization, stepping, and tick generation.
expect {
	d32 = UiAttrs.normalize_i32_domain({ min: 50, max: 10 }, 0)
	d64 = UiAttrs.normalize_i64_domain({ min: 0, max: 100 }, 5, AutoTenPercent)
	df64 = UiAttrs.normalize_f64_domain({ min: 0.0, max: 1.0 }, 0.1, AutoTenPercent, 2)
	key_right = Primitive.KeyEvent.{ key: "ArrowRight", mods: Primitive.KeyMods.{} }
	r64_next = UiAttrs.step_i64_range({ low: 20, high: 80 }, LowThumb, key_right, d64)
	r64_clamped = UiAttrs.apply_i64_range({ low: 20, high: 80 }, LowThumb, 95, d64)
	rf64_next = UiAttrs.step_f64_range({ low: 0.2, high: 0.8 }, LowThumb, key_right, df64)
	rf64_clamped = UiAttrs.apply_f64_range({ low: 0.2, high: 0.8 }, HighThumb, 0.1, df64)
	d32 == { min: 10, max: 50, step: 1 }
		and UiAttrs.i32_from_frac(0.5, d32) == 30
		and d64 == { min: 0, max: 100, step: 5, large_step: 10 }
		and r64_next == Ok({ low: 25, high: 80 })
		and r64_clamped == { low: 80, high: 80 }
		and rf64_next == Ok({ low: 0.3, high: 0.8 })
		and rf64_clamped == { low: 0.2, high: 0.2 }
		and UiAttrs.format_fixed_f64(12.5, 2) == "12.50"
		and UiAttrs.build_tick_path(0.0, 100.0, 50.0) == "M 0.00 0 V 4 M 50.00 0 V 4 M 100.00 0 V 4"
}

## Overlay and collection recipes emit canonical wire markers and track strings.
expect {
	dlg_pairs = UiAttrs.dialog_extra_attrs([], pair_attr, { open: Bool.True, size: Wide, dismiss_on_outside: Bool.True, title: "Confirm", subtitle: "Proceed?" })
	anc_pairs = UiAttrs.overlay_root_attrs([], pair_attr, Tooltip, Bool.True, Top)
		|> UiAttrs.anchored_overlay_extra_attrs(pair_attr, Look.AnchorRect.{ x: 10.0, y: 20.0, w: 0.0, h: 0.0 }, ParentSpace, 8)
	cols : List(Look.WinColumn)
	cols = [
		{ key: "name", heading: "Name", width: Fill },
		{ key: "kind", heading: "Kind", width: FitContent, min_width: 48, max_width: 200 },
		{ key: "size", heading: "Size", width: Fixed(96) },
	]
	lv_tracks = UiAttrs.encode_win_column_tracks(cols, Bool.False)
	tg_tracks = UiAttrs.encode_win_column_tracks(cols, Bool.True)
	col_root_pairs = UiAttrs.collection_root_attrs_with(
		[],
		pair_attr,
		{
			spec_kind: "list-view",
			height: Fill,
			density: Compact,
			label: "Files",
			selected: "a",
			sort: "+name",
			a11y_role: "table",
			enabled: Bool.True,
			row_count: 10,
			col_count: 3,
			multiselectable: Bool.True,
		},
	)
	font_pairs = UiAttrs.cell_font_attrs_with([], pair_attr, PackagedFont({ asset: "fonts/JetBrainsMono.ttf", family: "JetBrains Mono", face: BoldItalic, size_scale_pct: 92 }))
	dlg_pairs.contains(("overlay-kind", "dialog"))
		and dlg_pairs.contains(("overlay-min-w", "480"))
		and dlg_pairs.contains(("overlay-max-w", "760"))
		and dlg_pairs.contains(("overlay-smoke", "@smoke"))
		and anc_pairs.contains(("overlay-anchor-rect", "10,20,0,0"))
		and anc_pairs.contains(("overlay-anchor-space", "parent"))
		and anc_pairs.contains(("overlay-gap-dip", "8"))
		and UiAttrs.collection_header_pad(0, 1) == "0,8,0,13"
		and UiAttrs.collection_header_pad(0, 3) == "0,8,0,13"
		and UiAttrs.collection_header_pad(1, 3) == "0,4"
		and UiAttrs.collection_header_pad(2, 3) == "0,8,0,4"
		and UiAttrs.collection_cell_pad(0, 1) == "0,8,0,4"
		and UiAttrs.collection_cell_pad(0, 3) == "0,8,0,4"
		and UiAttrs.collection_cell_pad(1, 3) == "0,4"
		and UiAttrs.collection_cell_pad(2, 3) == "0,8,0,4"
		and UiAttrs.collection_row_height(Compact) == 28.0
		and UiAttrs.collection_row_height(Standard) == 32.0
		and UiAttrs.collection_row_height(Comfortable) == 40.0
		and lv_tracks == "minmax(20px,1fr) minmax(48px,fit-content(200px)) 96px"
		and tg_tracks == "minmax(100px,1fr) minmax(48px,fit-content(200px)) 96px"
		and UiAttrs.win_columns_min_width(cols, Bool.False) == 164.0
		and UiAttrs.win_columns_min_width(cols, Bool.True) == 244.0
		and col_root_pairs.contains(("spec-kind", "list-view"))
		and col_root_pairs.contains(("density", "compact"))
		and col_root_pairs.contains(("a11y-multiselectable", "true"))
		and font_pairs.contains(("font-size-scale", "0.92"))
		and font_pairs.contains(("font-weight", "700"))
		and font_pairs.contains(("text-italic", "true"))
		and UiAttrs.cell_bg_fill_token(Heat4) == "#0078D459"
		and UiAttrs.cell_pill_fill_token(Positive, Pill) == "@badge.success.fill"
}
