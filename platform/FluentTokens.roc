import SystemFacts

## Pure Fluent 2 design token derivation from reactive [SystemFacts],
## aligned 1:1 with `docs/design/fluent/tokens.json` and WinUI 3 control specs.
FluentTokens := [].{

	## Straight-alpha sRGB color (`#RRGGBBAA` on the wire).
	Rgba : SystemFacts.Rgba

	## Visual density scale for controls, spacing, rows, and typography.
	Density : [Compact, Standard, Comfortable]

	## Density-scaled DIP metrics matching `host/src/scene/tokens.rs::DensityMetrics`
	## and Proposal 03 §2.2.2.
	DensityMetrics : {
		size_control_h : F32,
		size_control_sm_h : F32,
		size_row_h : F32,
		size_nav_item_h : F32,
		size_header_h : F32,
		size_toolbar_h : F32,
		size_tab_h : F32,
		size_status_bar_h : F32,
		size_icon : F32,
		space_pad_x : F32,
		space_pad_y : F32,
		space_card_pad : F32,
		space_page_pad : F32,
		space_gap : F32,
		space_gap_sm : F32,
		space_gap_lg : F32,
		text_body_size : F32,
		text_body_lh : F32,
		text_caption_size : F32,
		text_caption_lh : F32,
	}

	## Constant DIP metric table for a [Density] preset.
	density_metrics : Density -> DensityMetrics
	density_metrics = |density| match density {
		Compact => {
			size_control_h: 24.0,
			size_control_sm_h: 22.0,
			size_row_h: 28.0,
			size_nav_item_h: 32.0,
			size_header_h: 36.0,
			size_toolbar_h: 36.0,
			size_tab_h: 32.0,
			size_status_bar_h: 24.0,
			size_icon: 14.0,
			space_pad_x: 8.0,
			space_pad_y: 3.0,
			space_card_pad: 12.0,
			space_page_pad: 12.0,
			space_gap: 6.0,
			space_gap_sm: 4.0,
			space_gap_lg: 10.0,
			text_body_size: 13.0,
			text_body_lh: 18.0,
			text_caption_size: 11.0,
			text_caption_lh: 14.0,
		}
		Standard => {
			size_control_h: 32.0,
			size_control_sm_h: 28.0,
			size_row_h: 32.0,
			size_nav_item_h: 40.0,
			size_header_h: 44.0,
			size_toolbar_h: 44.0,
			size_tab_h: 40.0,
			size_status_bar_h: 28.0,
			size_icon: 16.0,
			space_pad_x: 12.0,
			space_pad_y: 5.0,
			space_card_pad: 16.0,
			space_page_pad: 20.0,
			space_gap: 8.0,
			space_gap_sm: 6.0,
			space_gap_lg: 16.0,
			text_body_size: 14.0,
			text_body_lh: 20.0,
			text_caption_size: 12.0,
			text_caption_lh: 16.0,
		}
		Comfortable => {
			size_control_h: 38.0,
			size_control_sm_h: 34.0,
			size_row_h: 40.0,
			size_nav_item_h: 44.0,
			size_header_h: 52.0,
			size_toolbar_h: 52.0,
			size_tab_h: 44.0,
			size_status_bar_h: 32.0,
			size_icon: 18.0,
			space_pad_x: 16.0,
			space_pad_y: 8.0,
			space_card_pad: 20.0,
			space_page_pad: 24.0,
			space_gap: 12.0,
			space_gap_sm: 8.0,
			space_gap_lg: 20.0,
			text_body_size: 14.0,
			text_body_lh: 22.0,
			text_caption_size: 12.0,
			text_caption_lh: 16.0,
		}
	}

	## WinUI 3 motion durations (milliseconds) from `docs/design/fluent/tokens.json`.
	control_faster_ms : U32
	control_faster_ms = 83

	control_fast_ms : U32
	control_fast_ms = 167

	control_normal_ms : U32
	control_normal_ms = 250

	brush_transition_ms : U32
	brush_transition_ms = 83

	## Construct an opaque sRGB color (`a = 255`).
	rgb : U8, U8, U8 -> Rgba
	rgb = SystemFacts.rgb

	## Construct an sRGB color with explicit alpha (`0..=255`).
	rgba : U8, U8, U8, U8 -> Rgba
	rgba = SystemFacts.rgba

	## Format an [Rgba] color as uppercase `#RRGGBBAA`.
	format_rgba : Rgba -> Str
	format_rgba = SystemFacts.format_rgba

	## Replace the alpha channel of an [Rgba] color.
	with_alpha : Rgba, U8 -> Rgba
	with_alpha = |color, a| SystemFacts.Rgba.{ r: color.r, g: color.g, b: color.b, a }

	## Porter-Duff source-over alpha composite of `src` over `dst`.
	blend_over : Rgba, Rgba -> Rgba
	blend_over = |src, dst| {
		if src.a == 255 {
			return src
		}
		if src.a == 0 {
			return dst
		}
		sa = src.a.to_u32()
		da = dst.a.to_u32()
		sa255 = sa * 255
		inv = da * (255 - sa)
		out_a_num = sa255 + inv
		if out_a_num == 0 {
			return SystemFacts.Rgba.{ r: 0, g: 0, b: 0, a: 0 }
		}
		half = out_a_num // 2
		r = ((src.r.to_u32() * sa255 + dst.r.to_u32() * inv + half) // out_a_num).min(255).to_u8_wrap()
		g = ((src.g.to_u32() * sa255 + dst.g.to_u32() * inv + half) // out_a_num).min(255).to_u8_wrap()
		b = ((src.b.to_u32() * sa255 + dst.b.to_u32() * inv + half) // out_a_num).min(255).to_u8_wrap()
		a = ((out_a_num + 127) // 255).min(255).to_u8_wrap()
		SystemFacts.Rgba.{ r, g, b, a }
	}

	## Linearly mix `from` toward `toward` by `percent` (`0..=100`).
	mix : Rgba, Rgba, U8 -> Rgba
	mix = |from, toward, percent| {
		p = percent.min(100).to_u16()
		inv = 100 - p
		SystemFacts.Rgba.{
			r: ((from.r.to_u16() * inv + toward.r.to_u16() * p) // 100).to_u8_wrap(),
			g: ((from.g.to_u16() * inv + toward.g.to_u16() * p) // 100).to_u8_wrap(),
			b: ((from.b.to_u16() * inv + toward.b.to_u16() * p) // 100).to_u8_wrap(),
			a: ((from.a.to_u16() * inv + toward.a.to_u16() * p) // 100).to_u8_wrap(),
		}
	}

	## WCAG 2.1 relative luminance (`0.0` black to `1.0` white) of the color's sRGB channels.
	luminance : Rgba -> F64
	luminance = |color|
		0.2126 * linearize_channel(color.r)
			+ 0.7152 * linearize_channel(color.g)
			+ 0.0722 * linearize_channel(color.b)

	## WCAG 2.1 contrast ratio (`1.0` to `21.0`) between two opaque colors.
	contrast_ratio : Rgba, Rgba -> F64
	contrast_ratio = |first, second| {
		l1 = luminance(first)
		l2 = luminance(second)
		hi = if (l1 >= l2) l1 else l2
		lo = if (l1 <= l2) l1 else l2
		(hi + 0.05) / (lo + 0.05)
	}

	## Effective WCAG contrast ratio of `fg` (composited over `bg`) against `bg`.
	contrast_on : Rgba, Rgba -> F64
	contrast_on = |fg, bg| contrast_ratio(blend_over(fg, bg), bg)

	## Black or white, whichever achieves higher contrast against `fill` (always >= 4.58:1).
	ink : Rgba -> Rgba
	ink = |fill|
		if contrast_ratio(white, fill) >= contrast_ratio(black, fill) {
			white
		} else {
			black
		}

	## Step `preferred` toward `foreground` until `contrast_ratio(candidate, background) >= minimum`,
	## falling back to `foreground`, black, or white.
	readable : Rgba, Rgba, Rgba, F64 -> Rgba
	readable = |preferred, foreground, background, minimum| {
		var $pct = 0.U8
		while $pct <= 90 {
			candidate = mix(preferred, foreground, $pct)
			if contrast_ratio(candidate, background) >= minimum {
				return candidate
			}
			$pct = $pct + 10
		}
		if contrast_ratio(foreground, background) >= minimum {
			foreground
		} else if contrast_ratio(black, background) >= minimum {
			black
		} else {
			white
		}
	}

	## WinUI 3 7-shade system accent palette (`Dark3..Dark1`, `Accent`, `Light1..Light3`).
	AccentPalette : {
		dark3 : Rgba,
		dark2 : Rgba,
		dark1 : Rgba,
		accent : Rgba,
		light1 : Rgba,
		light2 : Rgba,
		light3 : Rgba,
	}

	## Derive the WinUI 7-shade accent palette from a base system accent color.
	## When `accent` is the Windows 11 default blue (`#0078D4FF`), returns the exact
	## WinUI default blue shades from `docs/design/fluent/tokens.json`.
	derive_accent_palette : Rgba -> AccentPalette
	derive_accent_palette = |accent| {
		base = with_alpha(accent, 255)
		if base == default_winui_accent {
			{
				dark3: SystemFacts.rgb(0x00, 0x1A, 0x68),
				dark2: SystemFacts.rgb(0x00, 0x3E, 0x92),
				dark1: SystemFacts.rgb(0x00, 0x5F, 0xB8),
				accent: default_winui_accent,
				light1: SystemFacts.rgb(0x4C, 0xC2, 0xFF),
				light2: SystemFacts.rgb(0x60, 0xCD, 0xFF),
				light3: SystemFacts.rgb(0x99, 0xEB, 0xFF),
			}
		} else {
			{
				dark3: mix(base, black, 58),
				dark2: mix(base, black, 38),
				dark1: mix(base, black, 18),
				accent: base,
				light1: mix(base, white, 4),
				light2: mix(base, white, 8),
				light3: mix(base, white, 42),
			}
		}
	}

	## DirectWrite optical typography preset.
	TextStyle : {
		font_family : Str,
		font_size : F32,
		font_weight : U16,
	}

	## Fluent 2 optical typography ramp (`docs/design/fluent/tokens.json`).
	Typography : {
		badge : TextStyle,
		caption : TextStyle,
		body : TextStyle,
		body_strong : TextStyle,
		subtitle : TextStyle,
		title : TextStyle,
	}

	## Colors for one InfoBar severity level.
	InfoBarSeverityTokens : {
		fill : Rgba,
		border : Rgba,
		icon_bg : Rgba,
		icon_fg : Rgba,
		title : Rgba,
		message : Rgba,
	}

	## Resolved InfoBar tokens across all four Fluent severities plus its close button.
	InfoBarTokens : {
		informational : InfoBarSeverityTokens,
		success : InfoBarSeverityTokens,
		warning : InfoBarSeverityTokens,
		error : InfoBarSeverityTokens,
		close : ButtonVariantTokens,
	}

	## Visual tokens for one interactive button state.
	ButtonStateTokens : {
		fill : Rgba,
		border : Rgba,
		bottom_border : Rgba,
		text : Rgba,
	}

	## Rest, hover, pressed, and disabled states for one button variant.
	ButtonVariantTokens : {
		rest : ButtonStateTokens,
		hover : ButtonStateTokens,
		pressed : ButtonStateTokens,
		disabled : ButtonStateTokens,
	}

	## Resolved Fluent 2 button tokens for Standard, Accent, Subtle, and Critical variants.
	ButtonTokens : {
		standard : ButtonVariantTokens,
		accent : ButtonVariantTokens,
		subtle : ButtonVariantTokens,
		critical : ButtonVariantTokens,
	}

	## Visual tokens for one text-field interaction state.
	FieldStateTokens : {
		fill : Rgba,
		border : Rgba,
		bottom_border : Rgba,
		text : Rgba,
		placeholder : Rgba,
		selection : Rgba,
		caret : Rgba,
	}

	## Resolved Fluent 2 text-field tokens across all interaction states.
	FieldTokens : {
		rest : FieldStateTokens,
		hover : FieldStateTokens,
		focused : FieldStateTokens,
		error : FieldStateTokens,
		disabled : FieldStateTokens,
		label_text : Rgba,
		error_text : Rgba,
	}

	## Resolved Fluent 2 slider and histogram tokens (`range-slider.md`).
	SliderTokens : {
		track : Rgba,
		active : Rgba,
		active_hover : Rgba,
		active_pressed : Rgba,
		thumb_outer : Rgba,
		thumb_inner : Rgba,
		thumb_inner_hover : Rgba,
		thumb_inner_pressed : Rgba,
		thumb_border : Rgba,
		label : Rgba,
		disabled_label : Rgba,
		histogram_active : Rgba,
		histogram_muted : Rgba,
		disabled_track : Rgba,
		disabled_active : Rgba,
		disabled_thumb : Rgba,
	}

	## Resolved Fluent 2 expander card tokens (`expander.md`).
	ExpanderTokens : {
		fill : Rgba,
		content_fill : Rgba,
		border : Rgba,
		hover_border : Rgba,
		pressed_border : Rgba,
		disabled_border : Rgba,
		content_border : Rgba,
		divider : Rgba,
		chevron_fill : Rgba,
		chevron_hover_fill : Rgba,
		chevron_pressed_fill : Rgba,
		chevron_border : Rgba,
		chevron_hover_border : Rgba,
		title : Rgba,
		hover_title : Rgba,
		subtitle : Rgba,
		chevron : Rgba,
		hover_chevron : Rgba,
		disabled_text : Rgba,
	}

	## Resolved Fluent 2 hyperlink tokens (`link.md`).
	LinkTokens : {
		text : Rgba,
		hover : Rgba,
		pressed : Rgba,
		disabled : Rgba,
		hover_fill : Rgba,
		pressed_fill : Rgba,
	}

	## Resolved Fluent 2 progress bar tokens (`progress.md`).
	ProgressTokens : {
		track : Rgba,
		border : Rgba,
		accent : Rgba,
		primary : Rgba,
		secondary : Rgba,
		positive : Rgba,
		warning : Rgba,
		critical : Rgba,
	}

	## Fill and foreground pair for one Badge tone (`badge.md`).
	BadgeToneTokens : {
		fill : Rgba,
		text : Rgba,
	}

	## Resolved Fluent 2 InfoBadge tokens across semantic tones (`badge.md`).
	BadgeTokens : {
		accent : BadgeToneTokens,
		primary : BadgeToneTokens,
		secondary : BadgeToneTokens,
		positive : BadgeToneTokens,
		warning : BadgeToneTokens,
		critical : BadgeToneTokens,
	}

	## Visual tokens for one CheckBox interaction state (`checkbox.md`).
	CheckBoxStateTokens : {
		fill : Rgba,
		border : Rgba,
		glyph : Rgba,
		label : Rgba,
	}

	## Rest, hover, pressed, and disabled states for one CheckBox checked variant.
	CheckBoxVariantTokens : {
		rest : CheckBoxStateTokens,
		hover : CheckBoxStateTokens,
		pressed : CheckBoxStateTokens,
		disabled : CheckBoxStateTokens,
	}

	## Resolved Fluent 2 CheckBox tokens across Unchecked, Checked, and Indeterminate (`checkbox.md`).
	CheckBoxTokens : {
		unchecked : CheckBoxVariantTokens,
		checked : CheckBoxVariantTokens,
		indeterminate : CheckBoxVariantTokens,
	}

	## Visual tokens for one ToggleSwitch interaction state (`toggle-switch.md`).
	ToggleSwitchStateTokens : {
		track_fill : Rgba,
		track_border : Rgba,
		knob : Rgba,
		label : Rgba,
	}

	## Rest, hover, pressed, and disabled states for one ToggleSwitch on/off variant.
	ToggleSwitchVariantTokens : {
		rest : ToggleSwitchStateTokens,
		hover : ToggleSwitchStateTokens,
		pressed : ToggleSwitchStateTokens,
		disabled : ToggleSwitchStateTokens,
	}

	## Resolved Fluent 2 ToggleSwitch tokens for Off and On states (`toggle-switch.md`).
	ToggleSwitchTokens : {
		off : ToggleSwitchVariantTokens,
		on : ToggleSwitchVariantTokens,
	}

	## Visual tokens for one RadioButton interaction state (`radio-group.md`).
	RadioStateTokens : {
		outer_fill : Rgba,
		outer_border : Rgba,
		dot_fill : Rgba,
		dot_border : Rgba,
		label : Rgba,
	}

	## Rest, hover, pressed, and disabled states for one RadioButton checked variant.
	RadioVariantTokens : {
		rest : RadioStateTokens,
		hover : RadioStateTokens,
		pressed : RadioStateTokens,
		disabled : RadioStateTokens,
	}

	## Resolved Fluent 2 RadioButton and RadioButtons tokens (`radio-group.md`).
	RadioTokens : {
		unchecked : RadioVariantTokens,
		checked : RadioVariantTokens,
		header : Rgba,
		header_disabled : Rgba,
	}

	## Resolved Fluent 2 tab strip tokens (`tabs.md` SelectorBar + Segmented track).
	TabTokens : {
		text : Rgba,
		hover_text : Rgba,
		pressed_text : Rgba,
		selected_text : Rgba,
		selected_hover_text : Rgba,
		selected_pressed_text : Rgba,
		disabled_text : Rgba,
		hover_fill : Rgba,
		pressed_fill : Rgba,
		indicator : Rgba,
		disabled_indicator : Rgba,
		track_fill : Rgba,
		track_border : Rgba,
		pill_fill : Rgba,
		pill_border : Rgba,
		pill_text : Rgba,
		header : Rgba,
	}

	## Resolved Fluent 2 ListBox and ComboBox tokens (`list-view.md`, `combo-box.md`).
	ChoiceListTokens : {
		list_bg : Rgba,
		list_border : Rgba,
		combo_bg : Rgba,
		combo_hover_bg : Rgba,
		combo_pressed_bg : Rgba,
		combo_disabled_bg : Rgba,
		combo_border : Rgba,
		combo_hover_border : Rgba,
		combo_focus_border : Rgba,
		chevron : Rgba,
		popup_bg : Rgba,
		popup_border : Rgba,
		hover_fill : Rgba,
		pressed_fill : Rgba,
		selected_fill : Rgba,
		selected_hover_fill : Rgba,
		pill : Rgba,
		text : Rgba,
		selected_text : Rgba,
		disabled_text : Rgba,
		label : Rgba,
	}

	## Colours for data drawn on a canvas. The eight categorical hues are
	## Okabe-Ito's colour-blind-safe set (grey in place of black), tuned per
	## scheme to reach 3:1 non-text contrast on the window and card
	## surfaces. `sequential` runs from the weakest to the strongest value
	## and `diverging` from one extreme through a neutral midpoint to the
	## other; both have five steps. Under High Contrast every entry is a
	## system colour readable on the window colour.
	DataVizTokens : {
		categorical_1 : Rgba,
		categorical_2 : Rgba,
		categorical_3 : Rgba,
		categorical_4 : Rgba,
		categorical_5 : Rgba,
		categorical_6 : Rgba,
		categorical_7 : Rgba,
		categorical_8 : Rgba,
		sequential : List(Rgba),
		diverging : List(Rgba),
		paper : Rgba,
		gridline : Rgba,
		axis : Rgba,
		label : Rgba,
		title : Rgba,
		crosshair : Rgba,
		positive : Rgba,
		negative : Rgba,
		brush_fill : Rgba,
		brush_stroke : Rgba,
	}

	## Resolved virtual grid scene tokens (`@grid.*`).
	GridSceneTokens : {
		bg : Rgba,
		border : Rgba,
		header_bg : Rgba,
		header_text : Rgba,
		header_hover : Rgba,
		header_pressed : Rgba,
		line : Rgba,
		row_bg : Rgba,
		row_alt : Rgba,
		row_hover : Rgba,
		row_selected : Rgba,
		cell_selected : Rgba,
		cell_focus : Rgba,
		sticky_shadow : Rgba,
	}

	## Resolved drag-and-drop indicator tokens (`@dnd.*`).
	DndTokens : {
		indicator : Rgba,
		target_fill : Rgba,
		ghost_border : Rgba,
	}

	## Resolved scrollbar thumb and track tokens (`@scroll.*`).
	ScrollBarTokens : {
		thumb : Rgba,
		thumb_hover : Rgba,
		thumb_pressed : Rgba,
		track : Rgba,
	}

	## Resolved geographic map canvas chrome tokens (`@map.*`).
	MapTokens : {
		water : Rgba,
		land : Rgba,
		land_stroke : Rgba,
		separator : Rgba,
		label : Rgba,
		label_halo : Rgba,
		selection : Rgba,
		scalebar_bg : Rgba,
		scalebar_ink : Rgba,
	}

	## The eight categorical hues in order.
	categorical_hues : DataVizTokens -> List(Rgba)
	categorical_hues = |dv| [
		dv.categorical_1,
		dv.categorical_2,
		dv.categorical_3,
		dv.categorical_4,
		dv.categorical_5,
		dv.categorical_6,
		dv.categorical_7,
		dv.categorical_8,
	]

	## The categorical hue for series `index`, repeating after eight.
	categorical : DataVizTokens, U64 -> Rgba
	categorical = |dv, index| categorical_hues(dv).get(index % 8) ?? dv.categorical_1

	## Resolved Fluent 2 ListView tokens (`list-view.md`, `data-grid.md` headers).
	ListViewTokens : {
		bg : Rgba,
		border : Rgba,
		header_bg : Rgba,
		header_text : Rgba,
		header_sortable_bg : Rgba,
		header_sortable_text : Rgba,
		header_hover : Rgba,
		header_pressed : Rgba,
		header_hover_text : Rgba,
		header_border : Rgba,
		row_bg : Rgba,
		row_hover : Rgba,
		row_pressed : Rgba,
		row_selected : Rgba,
		row_selected_hover : Rgba,
		row_selected_pressed : Rgba,
		pill : Rgba,
		pill_disabled : Rgba,
		text : Rgba,
		hover_text : Rgba,
		selected_text : Rgba,
		secondary_text : Rgba,
		disabled_text : Rgba,
		group_header_bg : Rgba,
		group_header_text : Rgba,
		divider : Rgba,
		sort_glyph : Rgba,
	}

	## Resolved Fluent 2 TreeView tokens (`tree-view.md`).
	TreeViewTokens : {
		bg : Rgba,
		border : Rgba,
		hover_border : Rgba,
		pressed_border : Rgba,
		selected_border : Rgba,
		selected_hover_border : Rgba,
		selected_pressed_border : Rgba,
		disabled_border : Rgba,
		selected_disabled_border : Rgba,
		item_hover : Rgba,
		item_pressed : Rgba,
		item_selected : Rgba,
		item_selected_hover : Rgba,
		item_selected_pressed : Rgba,
		item_disabled : Rgba,
		pill : Rgba,
		pill_disabled : Rgba,
		text : Rgba,
		hover_text : Rgba,
		pressed_text : Rgba,
		selected_text : Rgba,
		selected_hover_text : Rgba,
		selected_pressed_text : Rgba,
		chevron : Rgba,
		disabled_text : Rgba,
	}

	## Resolved Fluent 2 DataGrid tokens (`data-grid.md`).
	DataGridTokens : {
		bg : Rgba,
		border : Rgba,
		header_bg : Rgba,
		header_text : Rgba,
		header_hover : Rgba,
		header_hover_text : Rgba,
		header_pressed : Rgba,
		gridline : Rgba,
		row_bg : Rgba,
		row_alt_bg : Rgba,
		row_hover : Rgba,
		cell_selected_bg : Rgba,
		cell_selected_text : Rgba,
		cell_focus_border : Rgba,
		editor_bg : Rgba,
		editor_border : Rgba,
		editor_accent : Rgba,
		invalid_border : Rgba,
		invalid_bg : Rgba,
		invalid_text : Rgba,
		text : Rgba,
		disabled_text : Rgba,
	}

	## Colors for one menu item interaction state (`menu.md` §2).
	MenuItemStateTokens : {
		fill : Rgba,
		label : Rgba,
		accelerator : Rgba,
		glyph : Rgba,
		chevron : Rgba,
	}

	## Chevron colors of a menu (drop-down) button (`menu.md` §2 DropDownButton chevron).
	MenuButtonChevronTokens : {
		rest : Rgba,
		hover : Rgba,
		pressed : Rgba,
		disabled : Rgba,
	}

	## Resolved MenuFlyout presenter, item, separator and menu-button chevron tokens (`menu.md`).
	MenuTokens : {
		fill : Rgba,
		border : Rgba,
		border_width : F32,
		separator : Rgba,
		rest : MenuItemStateTokens,
		hover : MenuItemStateTokens,
		pressed : MenuItemStateTokens,
		submenu_open : MenuItemStateTokens,
		disabled : MenuItemStateTokens,
		button_chevron : MenuButtonChevronTokens,
	}

	## Resolved FlyoutPresenter surface tokens (`flyout.md`).
	FlyoutTokens : {
		fill : Rgba,
		border : Rgba,
		border_width : F32,
	}

	## Resolved ToolTip surface and text tokens (`tooltip.md`).
	TooltipTokens : {
		fill : Rgba,
		border : Rgba,
		border_width : F32,
		text : Rgba,
	}

	## Resolved ContentDialog smoke, surface, area and text tokens (`dialog.md`).
	DialogTokens : {
		smoke : Rgba,
		fill : Rgba,
		border : Rgba,
		border_width : F32,
		content_fill : Rgba,
		separator : Rgba,
		title : Rgba,
		subtitle : Rgba,
	}

	## Resolved Fluent 2 overlay surface tokens (`menu.md`, `flyout.md`, `tooltip.md`, `dialog.md`).
	OverlayTokens : {
		menu : MenuTokens,
		flyout : FlyoutTokens,
		tooltip : TooltipTokens,
		dialog : DialogTokens,
	}

	## Resolved Fluent 2 overlay scroll bar tokens (`scroll-view.md`).
	ScrollViewTokens : {
		thumb : Rgba,
		thumb_hover : Rgba,
		thumb_pressed : Rgba,
		thumb_disabled : Rgba,
		track : Rgba,
		arrow : Rgba,
		arrow_hover : Rgba,
		arrow_pressed : Rgba,
		arrow_disabled : Rgba,
	}

	## Resolved Fluent 2 split-pane splitter tokens (`split-pane.md`).
	SplitPaneTokens : {
		rest : Rgba,
		hover : Rgba,
		pressed : Rgba,
		dragging : Rgba,
		disabled : Rgba,
		grip : Rgba,
	}

	## Day-cell colors (`date-picker.md` §2 "Day cell", §4 high contrast).
	PickerDayTokens : {
		text : Rgba,
		pressed_text : Rgba,
		hover_fill : Rgba,
		pressed_fill : Rgba,
		hover_ring : Rgba,
		selected_ring : Rgba,
		selected_hover_ring : Rgba,
		selected_text : Rgba,
		today_fill : Rgba,
		today_hover_fill : Rgba,
		today_pressed_fill : Rgba,
		today_text : Rgba,
		out_of_scope_text : Rgba,
		out_of_scope_pressed_text : Rgba,
		disabled_text : Rgba,
	}

	## Looping-selector item colors (`date-picker.md` §2 "DatePicker spinner", `time-picker.md` §2).
	PickerItemTokens : {
		text : Rgba,
		pressed_text : Rgba,
		hover_fill : Rgba,
		pressed_fill : Rgba,
		highlight_fill : Rgba,
		highlight_text : Rgba,
	}

	## Flat surface colors for picker popups (fill, border, text, divider).
	PickerSurfaceTokens : {
		fill : Rgba,
		border : Rgba,
		text : Rgba,
		divider : Rgba,
	}

	## Resolved Fluent 2 DatePicker and TimePicker tokens (`date-picker.md`, `time-picker.md`).
	PickerTokens : {
		calendar : PickerSurfaceTokens,
		nav : ButtonVariantTokens,
		weekday_text : Rgba,
		day : PickerDayTokens,
		flyout : PickerSurfaceTokens,
		item : PickerItemTokens,
		spinner_arrow : ButtonVariantTokens,
		command : ButtonVariantTokens,
	}

	## Complete Fluent 2 design token set derived from [SystemFacts].
	Tokens : {
		dark : Bool,
		high_contrast : Bool,
		reduced_motion : Bool,
		window : Rgba,
		card : Rgba,
		card_alt : Rgba,
		stroke : Rgba,
		stroke_strong : Rgba,
		divider : Rgba,
		text_primary : Rgba,
		text_secondary : Rgba,
		text_tertiary : Rgba,
		text_disabled : Rgba,
		text_inverse : Rgba,
		accent_fill : Rgba,
		accent_text : Rgba,
		focus_outer : Rgba,
		focus_inner : Rgba,
		info_bar : InfoBarTokens,
		button : ButtonTokens,
		inline_button : ButtonVariantTokens,
		toolbar_button : ButtonVariantTokens,
		field : FieldTokens,
		checkbox : CheckBoxTokens,
		toggle_switch : ToggleSwitchTokens,
		radio : RadioTokens,
		tab : TabTokens,
		choice_list : ChoiceListTokens,
		slider : SliderTokens,
		expander : ExpanderTokens,
		link : LinkTokens,
		progress : ProgressTokens,
		badge : BadgeTokens,
		typography : Typography,
		data_viz : DataVizTokens,
		control_alt_secondary : Rgba,
		control_alt_tertiary : Rgba,
		control_strong_default : Rgba,
		control_strong_disabled : Rgba,
		layer_default : Rgba,
		layer_alt : Rgba,
		surface_stroke_default : Rgba,
		surface_stroke_flyout : Rgba,
		smoke_default : Rgba,
		solid_base : Rgba,
		solid_tertiary : Rgba,
		list_view : ListViewTokens,
		tree_view : TreeViewTokens,
		data_grid : DataGridTokens,
		overlay : OverlayTokens,
		scroll_view : ScrollViewTokens,
		split_pane : SplitPaneTokens,
		picker : PickerTokens,
		grid_scene : GridSceneTokens,
		dnd : DndTokens,
		scrollbar : ScrollBarTokens,
		map : MapTokens,
	}

	## Derive the full Fluent 2 token set from a [SystemFacts] snapshot.
	## Standard Windows 11 Light/Dark/reduced-motion configurations with the
	## default accent and Segoe UI Variable font return pre-baked top-level
	## constants without recomputing WCAG contrast loops.
	derive : SystemFacts -> Tokens
	derive = |facts| {
		is_default_font = facts.ui_font == "Segoe UI Variable Text" or facts.ui_font == "Segoe UI Variable"
		if facts.high_contrast == Off and is_default_font and with_alpha(facts.accent, 255) == default_winui_accent {
			if facts.reduced_motion {
				if (facts.scheme == Dark) baked_dark_reduced else baked_light_reduced
			} else {
				if (facts.scheme == Dark) baked_dark_standard else baked_light_standard
			}
		} else {
			derive_uncached(facts)
		}
	}

	## Convenience default Light Fluent 2 tokens.
	default_light : Tokens
	default_light = baked_light_standard

	## Convenience default Dark Fluent 2 tokens.
	default_dark : Tokens
	default_dark = baked_dark_standard
}

derive_uncached : SystemFacts -> FluentTokens.Tokens
derive_uncached = |facts| {
	typography = derive_typography(facts.ui_font)
	match facts.high_contrast {
		HighContrast(hc) => derive_high_contrast(hc, facts.reduced_motion, typography)
		Off => derive_standard(facts.scheme == Dark, facts.accent, facts.reduced_motion, typography)
	}
}

baked_light_standard : FluentTokens.Tokens
baked_light_standard = derive_uncached(SystemFacts.default_light)

baked_dark_standard : FluentTokens.Tokens
baked_dark_standard = derive_uncached(SystemFacts.default_dark)

baked_light_reduced : FluentTokens.Tokens
baked_light_reduced = derive_uncached({ ..SystemFacts.default_light, reduced_motion: Bool.True })

baked_dark_reduced : FluentTokens.Tokens
baked_dark_reduced = derive_uncached({ ..SystemFacts.default_dark, reduced_motion: Bool.True })

white : SystemFacts.Rgba
white = SystemFacts.rgb(255, 255, 255)

black : SystemFacts.Rgba
black = SystemFacts.rgb(0, 0, 0)

transparent_white : SystemFacts.Rgba
transparent_white = SystemFacts.rgba(255, 255, 255, 0)

transparent : SystemFacts.Rgba
transparent = SystemFacts.rgba(0, 0, 0, 0)

default_winui_accent : SystemFacts.Rgba
default_winui_accent = SystemFacts.rgb(0x00, 0x78, 0xD4)

## Exact sRGB electro-optical transfer function (`x^2.4` via `x^2 * (x^(1/5))^2`).
linearize_channel : U8 -> F64
linearize_channel = |channel| {
	v = channel.to_f64() / 255.0
	if v <= 0.04045 {
		v / 12.92
	} else {
		t = (v + 0.055) / 1.055
		# Solve y^5 = t with Newton's method (converges to full F64 precision in <= 8 steps).
		var $y = 0.5 + 0.5 * t
		var $step = 0.U8
		while $step < 8 {
			y2 = $y * $y
			y4 = y2 * y2
			$y = (4.0 * $y + t / y4) / 5.0
			$step = $step + 1
		}
		t * t * $y * $y
	}
}

derive_typography : Str -> FluentTokens.Typography
derive_typography = |ui_font| {
	is_segoe = ui_font == "Segoe UI Variable Text" or ui_font == "Segoe UI Variable"
	small_family = if (is_segoe) "Segoe UI Variable Small" else ui_font
	text_family = if (is_segoe) "Segoe UI Variable Text" else ui_font
	display_family = if (is_segoe) "Segoe UI Variable Display" else ui_font
	{
		badge: { font_family: small_family, font_size: 11.0, font_weight: 400 },
		caption: { font_family: small_family, font_size: 12.0, font_weight: 400 },
		body: { font_family: text_family, font_size: 14.0, font_weight: 400 },
		body_strong: { font_family: text_family, font_size: 14.0, font_weight: 600 },
		subtitle: { font_family: display_family, font_size: 20.0, font_weight: 600 },
		title: { font_family: display_family, font_size: 28.0, font_weight: 600 },
	}
}

## Okabe-Ito hues darkened (light) or lightened (dark) just enough to reach
## 3:1 on the scheme's window and card surfaces, with ColorBrewer-style
## Blues and RdBu ramps ordered by distance from the surface.
data_viz_standard : Bool, SystemFacts.Rgba, SystemFacts.Rgba, SystemFacts.Rgba, SystemFacts.Rgba, SystemFacts.Rgba -> FluentTokens.DataVizTokens
data_viz_standard = |dark, accent_default, text_primary, text_secondary, system_success, system_critical|
	if dark {
		{
			categorical_1: SystemFacts.rgb(0xE6, 0x9F, 0x00),
			categorical_2: SystemFacts.rgb(0x56, 0xB4, 0xE9),
			categorical_3: SystemFacts.rgb(0x00, 0x9E, 0x73),
			categorical_4: SystemFacts.rgb(0xF0, 0xE4, 0x42),
			categorical_5: SystemFacts.rgb(0x26, 0x87, 0xBD),
			categorical_6: SystemFacts.rgb(0xD5, 0x5E, 0x00),
			categorical_7: SystemFacts.rgb(0xCC, 0x79, 0xA7),
			categorical_8: SystemFacts.rgb(0x99, 0x99, 0x99),
			sequential: [
				SystemFacts.rgb(0x1B, 0x3A, 0x57),
				SystemFacts.rgb(0x24, 0x60, 0x9A),
				SystemFacts.rgb(0x31, 0x82, 0xBD),
				SystemFacts.rgb(0x6B, 0xAE, 0xD6),
				SystemFacts.rgb(0xC6, 0xDB, 0xEF),
			],
			diverging: [
				SystemFacts.rgb(0xF4, 0xA5, 0x82),
				SystemFacts.rgb(0xB6, 0x5A, 0x3E),
				SystemFacts.rgb(0x4A, 0x4A, 0x4A),
				SystemFacts.rgb(0x3F, 0x7F, 0xAF),
				SystemFacts.rgb(0x92, 0xC5, 0xDE),
			],
			paper: transparent_white,
			gridline: SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x14),
			axis: SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x38),
			label: text_secondary,
			title: text_primary,
			crosshair: SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x59),
			positive: system_success,
			negative: system_critical,
			brush_fill: FluentTokens.with_alpha(accent_default, 0x38),
			brush_stroke: accent_default,
		}
	} else {
		{
			categorical_1: SystemFacts.rgb(0xB5, 0x7D, 0x00),
			categorical_2: SystemFacts.rgb(0x43, 0x8E, 0xB8),
			categorical_3: SystemFacts.rgb(0x00, 0x9A, 0x70),
			categorical_4: SystemFacts.rgb(0x90, 0x88, 0x27),
			categorical_5: SystemFacts.rgb(0x00, 0x72, 0xB2),
			categorical_6: SystemFacts.rgb(0xD5, 0x5E, 0x00),
			categorical_7: SystemFacts.rgb(0xBB, 0x6F, 0x99),
			categorical_8: SystemFacts.rgb(0x86, 0x86, 0x86),
			sequential: [
				SystemFacts.rgb(0xDE, 0xEB, 0xF7),
				SystemFacts.rgb(0x9E, 0xCA, 0xE1),
				SystemFacts.rgb(0x6B, 0xAE, 0xD6),
				SystemFacts.rgb(0x31, 0x82, 0xBD),
				SystemFacts.rgb(0x08, 0x51, 0x9C),
			],
			diverging: [
				SystemFacts.rgb(0xCA, 0x00, 0x20),
				SystemFacts.rgb(0xF4, 0xA5, 0x82),
				SystemFacts.rgb(0xD4, 0xD4, 0xD4),
				SystemFacts.rgb(0x92, 0xC5, 0xDE),
				SystemFacts.rgb(0x05, 0x71, 0xB0),
			],
			paper: transparent_white,
			gridline: SystemFacts.rgba(0x00, 0x00, 0x00, 0x14),
			axis: SystemFacts.rgba(0x00, 0x00, 0x00, 0x38),
			label: text_secondary,
			title: text_primary,
			crosshair: SystemFacts.rgba(0x00, 0x00, 0x00, 0x4D),
			positive: system_success,
			negative: system_critical,
			brush_fill: FluentTokens.with_alpha(accent_default, 0x2E),
			brush_stroke: accent_default,
		}
	}

## High Contrast data colours: the system pairs, each stepped toward
## `window_text` until it reads at 3:1 on `window`; ramps blend from the
## window colour toward the text and highlight colours.
data_viz_high_contrast : SystemFacts.ContrastPalette -> FluentTokens.DataVizTokens
data_viz_high_contrast = |hc| {
	on_window = |color| FluentTokens.readable(color, hc.window_text, hc.window, 3.0)
	toward = |color, pct| FluentTokens.mix(hc.window, color, pct)
	{
		categorical_1: on_window(hc.highlight),
		categorical_2: on_window(hc.hotlight),
		categorical_3: on_window(hc.window_text),
		categorical_4: on_window(hc.gray_text),
		categorical_5: on_window(hc.button_text),
		categorical_6: on_window(hc.highlight_text),
		categorical_7: on_window(hc.highlight),
		categorical_8: on_window(hc.hotlight),
		sequential: [20, 40, 60, 80, 100].map(|pct| toward(hc.window_text, pct)),
		diverging: [
			on_window(hc.highlight),
			toward(hc.highlight, 50),
			toward(hc.window_text, 15),
			toward(hc.hotlight, 50),
			on_window(hc.hotlight),
		],
		paper: hc.window,
		gridline: hc.gray_text,
		axis: hc.window_text,
		label: hc.window_text,
		title: hc.window_text,
		crosshair: hc.highlight,
		positive: hc.hotlight,
		negative: hc.highlight,
		brush_fill: FluentTokens.with_alpha(hc.highlight, 0x40),
		brush_stroke: hc.highlight,
	}
}

derive_high_contrast : SystemFacts.ContrastPalette, Bool, FluentTokens.Typography -> FluentTokens.Tokens
derive_high_contrast = |hc, reduced_motion, typography| {
	# InfoBar HC (`info-bar.md` §4): window fill, 2 DIP buttonText border, highlight circle + highlightText glyph, windowText copy.
	hc_info : FluentTokens.InfoBarSeverityTokens
	hc_info = {
		fill: hc.window,
		border: hc.button_text,
		icon_bg: hc.highlight,
		icon_fg: hc.highlight_text,
		title: hc.window_text,
		message: hc.window_text,
	}
	# InfoBar close button HC (`info-bar.md` §4): rest transparent/buttonText, hover & pressed highlight/highlightText, disabled grayText.
	hc_info_close : FluentTokens.ButtonVariantTokens
	hc_info_close = {
		rest: { fill: transparent, border: transparent, bottom_border: transparent, text: hc.button_text },
		hover: { fill: hc.highlight, border: transparent, bottom_border: transparent, text: hc.highlight_text },
		pressed: { fill: hc.highlight, border: transparent, bottom_border: transparent, text: hc.highlight_text },
		disabled: { fill: transparent, border: transparent, bottom_border: transparent, text: hc.gray_text },
	}

	# Button HC (`button.md` §4 exact WinUI HighContrast table — inverted Hover/Pressed!).
	btn_disabled : FluentTokens.ButtonStateTokens
	btn_disabled = {
		fill: hc.button,
		border: hc.gray_text,
		bottom_border: hc.gray_text,
		text: hc.gray_text,
	}
	std_btn : FluentTokens.ButtonVariantTokens
	std_btn = {
		rest: { fill: hc.button, border: hc.button_text, bottom_border: hc.button_text, text: hc.button_text },
		hover: { fill: hc.highlight_text, border: hc.highlight, bottom_border: hc.highlight, text: hc.highlight },
		pressed: { fill: hc.highlight_text, border: hc.highlight_text, bottom_border: hc.highlight_text, text: hc.highlight },
		disabled: btn_disabled,
	}
	acc_btn : FluentTokens.ButtonVariantTokens
	acc_btn = {
		rest: { fill: hc.highlight, border: hc.highlight, bottom_border: hc.highlight, text: hc.highlight_text },
		hover: { fill: hc.button_text, border: hc.highlight, bottom_border: hc.highlight, text: hc.button },
		pressed: { fill: hc.button, border: hc.highlight, bottom_border: hc.highlight, text: hc.highlight },
		disabled: btn_disabled,
	}

	# TextField HC (`text-field.md` §4): button fill, 1 DIP rest/hover, 2 DIP all sides highlight focused, windowText placeholder.
	field_rest : FluentTokens.FieldStateTokens
	field_rest = {
		fill: hc.button,
		border: hc.button_text,
		bottom_border: hc.button_text,
		text: hc.button_text,
		placeholder: hc.window_text,
		selection: hc.highlight,
		caret: hc.button_text,
	}
	field_hover : FluentTokens.FieldStateTokens
	field_hover = {
		fill: hc.button,
		border: hc.highlight,
		bottom_border: hc.highlight,
		text: hc.button_text,
		placeholder: hc.window_text,
		selection: hc.highlight,
		caret: hc.button_text,
	}
	field_focused : FluentTokens.FieldStateTokens
	field_focused = {
		fill: hc.button,
		border: hc.highlight,
		bottom_border: hc.highlight,
		text: hc.button_text,
		placeholder: hc.button_text,
		selection: hc.highlight,
		caret: hc.button_text,
	}
	field_disabled : FluentTokens.FieldStateTokens
	field_disabled = {
		fill: hc.button,
		border: hc.gray_text,
		bottom_border: hc.gray_text,
		text: hc.gray_text,
		placeholder: hc.gray_text,
		selection: hc.highlight,
		caret: hc.gray_text,
	}

	# SearchBox / TextField inline Delete & Query button HC (`search-box.md` §4).
	hc_inline_btn : FluentTokens.ButtonVariantTokens
	hc_inline_btn = {
		rest: { fill: transparent, border: transparent, bottom_border: transparent, text: hc.button_text },
		hover: { fill: transparent, border: transparent, bottom_border: transparent, text: hc.highlight },
		pressed: { fill: hc.highlight, border: transparent, bottom_border: transparent, text: hc.highlight_text },
		disabled: { fill: transparent, border: transparent, bottom_border: transparent, text: hc.gray_text },
	}

	# CheckBox HC (`checkbox.md` §4 exact WinUI HighContrast table).
	hc_checkbox : FluentTokens.CheckBoxTokens
	hc_checkbox = {
		unchecked: {
			rest: { fill: hc.button, border: hc.button_text, glyph: transparent, label: hc.button_text },
			hover: { fill: hc.highlight_text, border: hc.highlight, glyph: transparent, label: hc.button_text },
			pressed: { fill: hc.highlight, border: hc.highlight, glyph: transparent, label: hc.button_text },
			disabled: { fill: hc.window, border: hc.gray_text, glyph: transparent, label: hc.gray_text },
		},
		checked: {
			rest: { fill: hc.highlight, border: hc.highlight, glyph: hc.highlight_text, label: hc.button_text },
			hover: { fill: hc.button_text, border: hc.button_text, glyph: hc.button, label: hc.button_text },
			pressed: { fill: hc.button, border: hc.button, glyph: hc.button_text, label: hc.button_text },
			disabled: { fill: hc.gray_text, border: hc.gray_text, glyph: hc.window, label: hc.gray_text },
		},
		indeterminate: {
			rest: { fill: hc.highlight, border: hc.highlight, glyph: hc.highlight_text, label: hc.window_text },
			hover: { fill: hc.highlight_text, border: hc.highlight, glyph: hc.highlight, label: hc.window_text },
			pressed: { fill: hc.highlight, border: hc.highlight, glyph: hc.highlight_text, label: hc.window_text },
			disabled: { fill: hc.gray_text, border: hc.gray_text, glyph: hc.window, label: hc.gray_text },
		},
	}

	# ToggleSwitch HC (`toggle-switch.md` §4 exact WinUI HighContrast table).
	hc_toggle_switch : FluentTokens.ToggleSwitchTokens
	hc_toggle_switch = {
		off: {
			rest: { track_fill: hc.button, track_border: hc.button_text, knob: hc.button_text, label: hc.window_text },
			hover: { track_fill: hc.highlight_text, track_border: hc.highlight, knob: hc.highlight, label: hc.window_text },
			pressed: { track_fill: hc.highlight_text, track_border: hc.highlight, knob: hc.highlight, label: hc.window_text },
			disabled: { track_fill: hc.window, track_border: hc.gray_text, knob: hc.gray_text, label: hc.gray_text },
		},
		on: {
			rest: { track_fill: hc.highlight, track_border: hc.highlight, knob: hc.highlight_text, label: hc.window_text },
			hover: { track_fill: hc.button, track_border: hc.button_text, knob: hc.button_text, label: hc.window_text },
			pressed: { track_fill: hc.button, track_border: hc.button_text, knob: hc.button_text, label: hc.window_text },
			disabled: { track_fill: hc.window, track_border: hc.gray_text, knob: hc.gray_text, label: hc.gray_text },
		},
	}

	# RadioButton HC (`radio-group.md` §4 exact WinUI HighContrast table).
	hc_radio : FluentTokens.RadioTokens
	hc_radio = {
		unchecked: {
			rest: { outer_fill: hc.button, outer_border: hc.button_text, dot_fill: transparent, dot_border: transparent, label: hc.button_text },
			hover: { outer_fill: hc.highlight_text, outer_border: hc.highlight, dot_fill: transparent, dot_border: transparent, label: hc.button_text },
			pressed: { outer_fill: hc.highlight_text, outer_border: hc.highlight_text, dot_fill: hc.highlight, dot_border: transparent, label: hc.button_text },
			disabled: { outer_fill: hc.window, outer_border: hc.gray_text, dot_fill: transparent, dot_border: transparent, label: hc.gray_text },
		},
		checked: {
			rest: { outer_fill: hc.highlight_text, outer_border: hc.highlight, dot_fill: hc.highlight, dot_border: transparent, label: hc.button_text },
			hover: { outer_fill: hc.button, outer_border: hc.button_text, dot_fill: hc.button_text, dot_border: hc.button_text, label: hc.button_text },
			pressed: { outer_fill: hc.button, outer_border: hc.button, dot_fill: hc.button_text, dot_border: hc.highlight_text, label: hc.button_text },
			disabled: { outer_fill: hc.window, outer_border: hc.gray_text, dot_fill: hc.gray_text, dot_border: hc.gray_text, label: hc.gray_text },
		},
		header: hc.button_text,
		header_disabled: hc.gray_text,
	}

	# Badge HC (`badge.md` §4): default highlight/highlightText; severity windowText with contrast-checked highlightText/window text.
	badge_sev_text = if (FluentTokens.contrast_ratio(hc.highlight_text, hc.window_text) >= 4.5) hc.highlight_text else hc.window
	badge_sev : FluentTokens.BadgeToneTokens
	badge_sev = { fill: hc.window_text, text: badge_sev_text }

	# Tabs HC (`tabs.md` §4): transparent fill, buttonText rest, grayText hover/pressed/disabled, highlight indicator; segmented track button/buttonText + highlight pill.
	hc_tab : FluentTokens.TabTokens
	hc_tab = {
		text: hc.button_text,
		hover_text: hc.gray_text,
		pressed_text: hc.gray_text,
		selected_text: hc.button_text,
		selected_hover_text: hc.gray_text,
		selected_pressed_text: hc.gray_text,
		disabled_text: hc.gray_text,
		hover_fill: transparent,
		pressed_fill: transparent,
		indicator: hc.highlight,
		disabled_indicator: hc.gray_text,
		track_fill: hc.button,
		track_border: hc.button_text,
		pill_fill: hc.highlight,
		pill_border: hc.highlight,
		pill_text: hc.highlight_text,
		header: hc.window_text,
	}

	# ListBox & ComboBox HC (`list-view.md` §4, `combo-box.md` §4): solid button/window surfaces, buttonText/highlight borders, highlight/highlightText selection.
	hc_choice_list : FluentTokens.ChoiceListTokens
	hc_choice_list = {
		list_bg: hc.window,
		list_border: hc.button_text,
		combo_bg: hc.button,
		combo_hover_bg: hc.window,
		combo_pressed_bg: hc.button,
		combo_disabled_bg: hc.button,
		combo_border: hc.button_text,
		combo_hover_border: hc.highlight,
		combo_focus_border: hc.highlight,
		chevron: hc.button_text,
		popup_bg: hc.button,
		popup_border: hc.button_text,
		hover_fill: hc.highlight,
		pressed_fill: hc.highlight,
		selected_fill: hc.highlight,
		selected_hover_fill: hc.highlight,
		pill: hc.highlight_text,
		text: hc.button_text,
		selected_text: hc.highlight_text,
		disabled_text: hc.gray_text,
		label: hc.window_text,
	}

	{
		dark: FluentTokens.luminance(hc.window) < 0.2,
		high_contrast: Bool.True,
		reduced_motion,
		window: hc.window,
		card: hc.window,
		card_alt: hc.window,
		stroke: hc.window_text,
		stroke_strong: hc.button_text,
		divider: hc.window_text,
		text_primary: hc.window_text,
		text_secondary: hc.window_text,
		text_tertiary: hc.window_text,
		text_disabled: hc.gray_text,
		text_inverse: hc.window_text,
		accent_fill: hc.highlight,
		accent_text: hc.hotlight,
		focus_outer: hc.window_text,
		focus_inner: hc.window,
		info_bar: {
			informational: hc_info,
			success: hc_info,
			warning: hc_info,
			error: hc_info,
			close: hc_info_close,
		},
		button: {
			standard: std_btn,
			accent: acc_btn,
			subtle: std_btn,
			critical: acc_btn,
		},
		inline_button: hc_inline_btn,
		# Toolbar AppBarButton HC (`toolbar.md` §4): rest transparent/buttonText, hover & pressed highlight/highlightText, disabled grayText.
		toolbar_button: hc_info_close,
		field: {
			rest: field_rest,
			hover: field_hover,
			focused: field_focused,
			error: field_focused,
			disabled: field_disabled,
			label_text: hc.button_text,
			error_text: hc.window_text,
		},
		checkbox: hc_checkbox,
		toggle_switch: hc_toggle_switch,
		radio: hc_radio,
		tab: hc_tab,
		choice_list: hc_choice_list,
		# Slider HC (`range-slider.md` §4): 2 DIP buttonText rail, highlight track, buttonText outer/rest thumb, highlight hover, hotlight pressed.
		slider: {
			track: hc.button_text,
			active: hc.highlight,
			active_hover: hc.highlight,
			active_pressed: hc.highlight,
			thumb_outer: hc.button_text,
			thumb_inner: hc.button_text,
			thumb_inner_hover: hc.highlight,
			thumb_inner_pressed: hc.hotlight,
			thumb_border: hc.button_text,
			label: hc.button_text,
			disabled_label: hc.gray_text,
			histogram_active: hc.highlight,
			histogram_muted: hc.gray_text,
			disabled_track: hc.gray_text,
			disabled_active: hc.gray_text,
			disabled_thumb: hc.gray_text,
		},
		# Expander HC (`expander.md` §4): button header + window content, 2 DIP buttonText/highlight borders.
		expander: {
			fill: hc.button,
			content_fill: hc.window,
			border: hc.button_text,
			hover_border: hc.highlight,
			pressed_border: hc.highlight,
			disabled_border: hc.gray_text,
			content_border: hc.window_text,
			divider: hc.button_text,
			chevron_fill: hc.button,
			chevron_hover_fill: transparent,
			chevron_pressed_fill: transparent,
			chevron_border: hc.button_text,
			chevron_hover_border: hc.highlight,
			title: hc.button_text,
			hover_title: hc.highlight,
			subtitle: hc.button_text,
			chevron: hc.button_text,
			hover_chevron: hc.highlight,
			disabled_text: hc.gray_text,
		},
		# Link HC (`link.md` §4): hotlight / windowText / highlight / grayText, transparent fills.
		link: {
			text: hc.hotlight,
			hover: hc.window_text,
			pressed: hc.highlight,
			disabled: hc.gray_text,
			hover_fill: transparent,
			pressed_fill: transparent,
		},
		# ProgressBar HC (`progress.md` §4): highlight indicator, window track, 1 DIP windowText border, windowText paused, hotlight error.
		progress: {
			track: hc.window,
			border: hc.window_text,
			accent: hc.highlight,
			primary: hc.highlight,
			secondary: hc.highlight,
			positive: hc.highlight,
			warning: hc.window_text,
			critical: hc.hotlight,
		},
		badge: {
			accent: { fill: hc.highlight, text: hc.highlight_text },
			primary: badge_sev,
			secondary: badge_sev,
			positive: badge_sev,
			warning: badge_sev,
			critical: badge_sev,
		},
		typography,
		data_viz: data_viz_high_contrast(hc),
		control_alt_secondary: hc.button,
		control_alt_tertiary: hc.button,
		control_strong_default: hc.button,
		control_strong_disabled: hc.button,
		layer_default: hc.window,
		layer_alt: hc.window,
		surface_stroke_default: hc.window_text,
		surface_stroke_flyout: hc.window_text,
		smoke_default: hc.window,
		solid_base: hc.window,
		solid_tertiary: hc.window,
		# ListView HC (`list-view.md` §4, `data-grid.md` §4): window rows/headers, button sortable/group headers, highlight hover/selected, grayText gridlines/borders.
		list_view: {
			bg: hc.window,
			border: hc.gray_text,
			header_bg: hc.window,
			header_text: hc.window_text,
			header_sortable_bg: hc.button,
			header_sortable_text: hc.button_text,
			header_hover: hc.highlight,
			header_pressed: hc.highlight,
			header_hover_text: hc.highlight_text,
			header_border: hc.gray_text,
			row_bg: hc.window,
			row_hover: hc.highlight,
			row_pressed: hc.highlight,
			row_selected: hc.highlight,
			row_selected_hover: hc.highlight,
			row_selected_pressed: hc.highlight,
			pill: hc.highlight_text,
			pill_disabled: hc.gray_text,
			text: hc.window_text,
			hover_text: hc.highlight_text,
			selected_text: hc.highlight_text,
			secondary_text: hc.window_text,
			disabled_text: hc.gray_text,
			group_header_bg: hc.button,
			group_header_text: hc.button_text,
			divider: hc.gray_text,
			sort_glyph: hc.window_text,
		},
		# TreeView HC (`tree-view.md` §4): window/button surfaces, highlight border/text/pill, buttonText rest & selected-hover.
		tree_view: {
			bg: hc.window,
			border: hc.window,
			hover_border: hc.highlight,
			pressed_border: hc.window,
			selected_border: hc.highlight,
			selected_hover_border: hc.button_text,
			selected_pressed_border: hc.button,
			disabled_border: hc.window,
			selected_disabled_border: hc.gray_text,
			item_hover: hc.window,
			item_pressed: hc.window,
			item_selected: hc.window,
			item_selected_hover: hc.button,
			item_selected_pressed: hc.button,
			item_disabled: hc.window,
			pill: hc.highlight,
			pill_disabled: hc.gray_text,
			text: hc.button_text,
			hover_text: hc.highlight,
			pressed_text: hc.highlight,
			selected_text: hc.highlight,
			selected_hover_text: hc.button_text,
			selected_pressed_text: hc.button_text,
			chevron: hc.button_text,
			disabled_text: hc.gray_text,
		},
		# DataGrid HC (`data-grid.md` §4): window rows/headers, grayText gridlines, highlight selection, button/highlight focused editor, windowText validation.
		data_grid: {
			bg: hc.window,
			border: hc.gray_text,
			header_bg: hc.window,
			header_text: hc.window_text,
			header_hover: hc.highlight,
			header_hover_text: hc.highlight_text,
			header_pressed: hc.highlight,
			gridline: hc.gray_text,
			row_bg: hc.window,
			row_alt_bg: hc.window,
			row_hover: hc.highlight,
			cell_selected_bg: hc.highlight,
			cell_selected_text: hc.highlight_text,
			cell_focus_border: hc.highlight_text,
			editor_bg: hc.button,
			editor_border: hc.highlight,
			editor_accent: hc.highlight,
			invalid_border: hc.window_text,
			invalid_bg: hc.window,
			invalid_text: hc.window_text,
			text: hc.window_text,
			disabled_text: hc.gray_text,
		},
		# Overlay surfaces HC (`menu.md` §4, `flyout.md` §2, `tooltip.md` §2, `dialog.md` §4).
		overlay: {
			menu: {
				fill: hc.window,
				border: hc.window_text,
				border_width: 2.0,
				separator: hc.window_text,
				rest: { fill: transparent, label: hc.button_text, accelerator: hc.window_text, glyph: hc.button_text, chevron: hc.button_text },
				hover: { fill: hc.highlight, label: hc.highlight_text, accelerator: hc.highlight_text, glyph: hc.highlight_text, chevron: hc.highlight_text },
				pressed: { fill: hc.highlight, label: hc.highlight_text, accelerator: hc.highlight_text, glyph: hc.highlight_text, chevron: hc.highlight_text },
				submenu_open: { fill: transparent, label: hc.highlight, accelerator: hc.window_text, glyph: hc.highlight, chevron: hc.highlight },
				disabled: { fill: transparent, label: hc.gray_text, accelerator: hc.gray_text, glyph: hc.gray_text, chevron: hc.gray_text },
				button_chevron: { rest: hc.button_text, hover: hc.highlight, pressed: hc.highlight, disabled: hc.gray_text },
			},
			flyout: { fill: hc.window, border: hc.window_text, border_width: 2.0 },
			tooltip: { fill: hc.window, border: hc.window_text, border_width: 1.0, text: hc.window_text },
			dialog: {
				smoke: FluentTokens.with_alpha(hc.window, 0xCC),
				fill: hc.window,
				border: hc.window_text,
				border_width: 2.0,
				content_fill: hc.window,
				separator: hc.window_text,
				title: hc.window_text,
				subtitle: hc.window_text,
			},
		},
		# ScrollBar HC (`scroll-view.md` §4): buttonText thumb/arrows, highlight hovered/pressed, grayText disabled, window track.
		scroll_view: {
			thumb: hc.button_text,
			thumb_hover: hc.highlight,
			thumb_pressed: hc.highlight,
			thumb_disabled: hc.gray_text,
			track: hc.window,
			arrow: hc.button_text,
			arrow_hover: hc.highlight,
			arrow_pressed: hc.highlight,
			arrow_disabled: hc.gray_text,
		},
		# SplitPane HC (`split-pane.md` §4): transparent rest, highlightText hover, highlight pressed/dragging, window disabled, buttonText grip.
		split_pane: {
			rest: transparent_white,
			hover: hc.highlight_text,
			pressed: hc.highlight,
			dragging: hc.highlight,
			disabled: hc.window,
			grip: hc.button_text,
		},
		# DatePicker & TimePicker HC (`date-picker.md` §4, `time-picker.md` §4).
		picker: {
			calendar: { fill: hc.button, border: hc.button_text, text: hc.hotlight, divider: hc.button_text },
			nav: std_btn,
			weekday_text: hc.button_text,
			day: {
				text: hc.button_text,
				pressed_text: hc.highlight,
				hover_fill: hc.window,
				pressed_fill: hc.window,
				hover_ring: hc.highlight,
				selected_ring: hc.highlight,
				selected_hover_ring: hc.highlight,
				selected_text: hc.highlight,
				today_fill: hc.highlight,
				today_hover_fill: hc.highlight,
				today_pressed_fill: hc.highlight,
				today_text: hc.highlight_text,
				out_of_scope_text: hc.hotlight,
				out_of_scope_pressed_text: hc.highlight,
				disabled_text: hc.gray_text,
			},
			flyout: { fill: hc.window, border: hc.window_text, text: hc.button_text, divider: hc.window_text },
			item: {
				text: hc.button_text,
				pressed_text: hc.highlight,
				hover_fill: hc.highlight,
				pressed_fill: hc.window,
				highlight_fill: hc.highlight,
				highlight_text: hc.highlight_text,
			},
			spinner_arrow: {
				rest: { fill: hc.window, border: hc.window, bottom_border: hc.window, text: hc.button_text },
				hover: { fill: hc.highlight, border: hc.highlight, bottom_border: hc.highlight, text: hc.highlight_text },
				pressed: { fill: hc.highlight, border: hc.highlight, bottom_border: hc.highlight, text: hc.highlight_text },
				disabled: { fill: hc.window, border: hc.window, bottom_border: hc.window, text: hc.gray_text },
			},
			command: {
				rest: { fill: hc.window, border: hc.button_text, bottom_border: hc.button_text, text: hc.button_text },
				hover: { fill: hc.highlight_text, border: hc.highlight, bottom_border: hc.highlight, text: hc.highlight },
				pressed: { fill: hc.highlight_text, border: hc.highlight, bottom_border: hc.highlight, text: hc.highlight },
				disabled: { fill: hc.window, border: hc.gray_text, bottom_border: hc.gray_text, text: hc.gray_text },
			},
		},
		grid_scene: {
			bg: hc.window,
			border: hc.button_text,
			header_bg: hc.window,
			header_text: hc.window_text,
			header_hover: hc.highlight,
			header_pressed: hc.highlight,
			line: hc.button_text,
			row_bg: hc.window,
			row_alt: hc.window,
			row_hover: hc.highlight,
			row_selected: hc.highlight,
			cell_selected: hc.highlight,
			cell_focus: hc.window_text,
			sticky_shadow: hc.button_text,
		},
		dnd: {
			indicator: hc.highlight,
			target_fill: hc.highlight,
			ghost_border: hc.window_text,
		},
		scrollbar: {
			thumb: hc.button_text,
			thumb_hover: hc.highlight,
			thumb_pressed: hc.highlight,
			track: hc.window,
		},
		map: {
			water: hc.window,
			land: hc.button,
			land_stroke: hc.window_text,
			separator: hc.window,
			label: hc.window_text,
			label_halo: hc.window,
			selection: hc.highlight,
			scalebar_bg: hc.window,
			scalebar_ink: hc.window_text,
		},
	}
}

derive_standard : Bool, SystemFacts.Rgba, Bool, FluentTokens.Typography -> FluentTokens.Tokens
derive_standard = |dark, accent, reduced_motion, typography| {
	# Static WinUI 3 colors from `docs/design/fluent/tokens.json` (`color.light` / `color.dark`).
	window = if (dark) SystemFacts.rgb(0x20, 0x20, 0x20) else SystemFacts.rgb(0xF3, 0xF3, 0xF3)
	card_default = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x0D) else SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0xB3)
	card_secondary = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x08) else SystemFacts.rgba(0xF6, 0xF6, 0xF6, 0x80)

	text_primary = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0xFF) else SystemFacts.rgba(0x00, 0x00, 0x00, 0xE4)
	text_secondary = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0xC5) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x9E)
	text_tertiary = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x87) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x72)
	text_disabled = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x5D) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x5C)
	text_inverse = if (dark) SystemFacts.rgba(0x00, 0x00, 0x00, 0xE4) else SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0xFF)
	text_primary_opaque = FluentTokens.blend_over(text_primary, window)

	control_default = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x0F) else SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0xB3)
	control_secondary = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x15) else SystemFacts.rgba(0xF9, 0xF9, 0xF9, 0x80)
	control_tertiary = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x08) else SystemFacts.rgba(0xF9, 0xF9, 0xF9, 0x4D)
	control_input_active = if (dark) SystemFacts.rgba(0x1E, 0x1E, 0x1E, 0xB3) else SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0xFF)
	control_disabled = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x0B) else SystemFacts.rgba(0xF9, 0xF9, 0xF9, 0x4D)
	control_strong_default = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x8B) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x72)
	control_strong_disabled = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x3F) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x51)
	control_solid_default = if (dark) SystemFacts.rgb(0x45, 0x45, 0x45) else SystemFacts.rgb(0xFF, 0xFF, 0xFF)
	control_alt_secondary = if (dark) SystemFacts.rgba(0x00, 0x00, 0x00, 0x19) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x06)
	control_alt_tertiary = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x0B) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x0F)
	control_alt_quaternary = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x12) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x18)
	control_alt_disabled = transparent_white

	subtle_secondary = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x0F) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x09)
	subtle_tertiary = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x0A) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x06)

	stroke_control_default = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x12) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x0F)
	stroke_control_secondary = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x18) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x29)
	stroke_on_accent_default = SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x14)
	stroke_on_accent_secondary = if (dark) SystemFacts.rgba(0x00, 0x00, 0x00, 0x23) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x66)
	stroke_control_strong_default = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x8B) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x72)
	stroke_control_strong_disabled = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x28) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x37)
	stroke_card_default = if (dark) SystemFacts.rgba(0x00, 0x00, 0x00, 0x19) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x0F)
	stroke_divider_default = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x15) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x0F)
	stroke_surface_default = SystemFacts.rgba(0x75, 0x75, 0x75, 0x66)
	stroke_surface_flyout = if (dark) SystemFacts.rgba(0x00, 0x00, 0x00, 0x33) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x0F)
	smoke_default = SystemFacts.rgba(0x00, 0x00, 0x00, 0x4D)
	layer_default = if (dark) SystemFacts.rgba(0x3A, 0x3A, 0x3A, 0x4C) else SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x80)
	layer_alt = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x0D) else SystemFacts.rgb(0xFF, 0xFF, 0xFF)
	solid_base = window
	solid_tertiary = if (dark) SystemFacts.rgb(0x28, 0x28, 0x28) else SystemFacts.rgb(0xF9, 0xF9, 0xF9)
	acrylic_default_fallback = if (dark) SystemFacts.rgb(0x2C, 0x2C, 0x2C) else SystemFacts.rgb(0xF9, 0xF9, 0xF9)
	focus_outer = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0xFF) else SystemFacts.rgba(0x00, 0x00, 0x00, 0xE4)
	focus_inner = if (dark) SystemFacts.rgba(0x00, 0x00, 0x00, 0xB3) else SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0xB3)

	# WinUI 7-shade accent palette derivation (`tokens.json` `color.$accent`).
	pal = FluentTokens.derive_accent_palette(accent)
	is_default_accent = FluentTokens.with_alpha(accent, 255) == default_winui_accent

	accent_default = if is_default_accent {
		if (dark) pal.light2 else pal.dark1
	} else {
		FluentTokens.readable(if (dark) pal.light2 else pal.dark1, text_primary_opaque, window, 3.0)
	}
	accent_secondary = FluentTokens.with_alpha(accent_default, 0xE5)
	accent_tertiary = FluentTokens.with_alpha(accent_default, 0xCC)
	accent_disabled = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x28) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x37)
	accent_selected_text_bg = pal.accent

	accent_text_primary = if is_default_accent {
		if (dark) pal.light3 else pal.dark2
	} else {
		FluentTokens.readable(if (dark) pal.light3 else pal.dark2, text_primary_opaque, window, 4.5)
	}
	accent_text_secondary = if is_default_accent {
		if (dark) pal.light3 else pal.dark3
	} else {
		FluentTokens.readable(if (dark) pal.light3 else pal.dark3, text_primary_opaque, window, 4.5)
	}
	accent_text_tertiary = if is_default_accent {
		if (dark) pal.light2 else pal.dark1
	} else {
		FluentTokens.readable(if (dark) pal.light2 else pal.dark1, text_primary_opaque, window, 4.5)
	}

	text_on_accent_primary = if is_default_accent {
		if (dark) black else white
	} else {
		FluentTokens.ink(accent_default)
	}
	text_on_accent_secondary = if text_on_accent_primary == white {
		SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0xB3)
	} else {
		SystemFacts.rgba(0x00, 0x00, 0x00, 0x80)
	}
	text_on_accent_disabled = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x87) else white

	# Static semantic system colors (`tokens.json`).
	system_critical = if (dark) SystemFacts.rgb(0xFF, 0x99, 0xA4) else SystemFacts.rgb(0xC4, 0x2B, 0x1C)
	system_success = if (dark) SystemFacts.rgb(0x6C, 0xCB, 0x5F) else SystemFacts.rgb(0x0F, 0x7B, 0x0F)
	system_caution = if (dark) SystemFacts.rgb(0xFC, 0xE1, 0x00) else SystemFacts.rgb(0x9D, 0x5D, 0x00)
	system_attention = if is_default_accent {
		if (dark) pal.light2 else pal.accent
	} else {
		FluentTokens.readable(if (dark) pal.light2 else pal.accent, text_primary_opaque, window, 3.0)
	}
	system_critical_bg = if (dark) SystemFacts.rgb(0x44, 0x27, 0x26) else SystemFacts.rgb(0xFD, 0xE7, 0xE9)
	system_success_bg = if (dark) SystemFacts.rgb(0x39, 0x3D, 0x1B) else SystemFacts.rgb(0xDF, 0xF6, 0xDD)
	system_attention_bg = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x08) else SystemFacts.rgba(0xF6, 0xF6, 0xF6, 0x80)
	system_caution_bg = if (dark) SystemFacts.rgb(0x43, 0x35, 0x19) else SystemFacts.rgb(0xFF, 0xF4, 0xCE)

	# Button tokens (`button.md` §2).
	subtle_btn : FluentTokens.ButtonVariantTokens
	subtle_btn = {
		rest: { fill: transparent_white, border: transparent_white, bottom_border: transparent_white, text: text_primary },
		hover: { fill: subtle_secondary, border: subtle_secondary, bottom_border: subtle_secondary, text: text_primary },
		pressed: { fill: subtle_tertiary, border: subtle_tertiary, bottom_border: subtle_tertiary, text: text_secondary },
		disabled: { fill: transparent_white, border: transparent_white, bottom_border: transparent_white, text: text_disabled },
	}
	crit_text_primary = if (dark) black else white
	crit_text_secondary = if (dark) SystemFacts.rgba(0x00, 0x00, 0x00, 0x80) else SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0xB3)
	button : FluentTokens.ButtonTokens
	button = {
		standard: {
			rest: { fill: control_default, border: stroke_control_default, bottom_border: stroke_control_secondary, text: text_primary },
			hover: { fill: control_secondary, border: stroke_control_default, bottom_border: stroke_control_secondary, text: text_primary },
			pressed: { fill: control_tertiary, border: stroke_control_default, bottom_border: stroke_control_default, text: text_secondary },
			disabled: { fill: control_disabled, border: stroke_control_default, bottom_border: stroke_control_default, text: text_disabled },
		},
		accent: {
			rest: { fill: accent_default, border: stroke_on_accent_default, bottom_border: stroke_on_accent_secondary, text: text_on_accent_primary },
			hover: { fill: accent_secondary, border: stroke_on_accent_default, bottom_border: stroke_on_accent_secondary, text: text_on_accent_primary },
			pressed: { fill: accent_tertiary, border: transparent_white, bottom_border: transparent_white, text: text_on_accent_secondary },
			disabled: { fill: accent_disabled, border: transparent_white, bottom_border: transparent_white, text: text_on_accent_disabled },
		},
		subtle: subtle_btn,
		critical: {
			rest: { fill: system_critical, border: stroke_on_accent_default, bottom_border: stroke_on_accent_secondary, text: crit_text_primary },
			hover: { fill: FluentTokens.with_alpha(system_critical, 0xE5), border: stroke_on_accent_default, bottom_border: stroke_on_accent_secondary, text: crit_text_primary },
			pressed: { fill: FluentTokens.with_alpha(system_critical, 0xCC), border: transparent_white, bottom_border: transparent_white, text: crit_text_secondary },
			disabled: { fill: accent_disabled, border: transparent_white, bottom_border: transparent_white, text: text_on_accent_disabled },
		},
	}

	# InfoBar tokens (`info-bar.md` §2).
	make_info = |fill, icon_bg| {
		fill,
		border: stroke_card_default,
		icon_bg,
		icon_fg: text_inverse,
		title: text_primary,
		message: text_primary,
	}
	info_bar : FluentTokens.InfoBarTokens
	info_bar = {
		informational: make_info(system_attention_bg, system_attention),
		success: make_info(system_success_bg, system_success),
		warning: make_info(system_caution_bg, system_caution),
		error: make_info(system_critical_bg, system_critical),
		close: subtle_btn,
	}

	# Field tokens (`text-field.md` §2).
	field : FluentTokens.FieldTokens
	field = {
		rest: {
			fill: control_default,
			border: stroke_control_default,
			bottom_border: stroke_control_strong_default,
			text: text_primary,
			placeholder: text_secondary,
			selection: accent_selected_text_bg,
			caret: text_primary,
		},
		hover: {
			fill: control_secondary,
			border: stroke_control_default,
			bottom_border: stroke_control_strong_default,
			text: text_primary,
			placeholder: text_secondary,
			selection: accent_selected_text_bg,
			caret: text_primary,
		},
		focused: {
			fill: control_input_active,
			border: stroke_control_default,
			bottom_border: accent_default,
			text: text_primary,
			placeholder: text_secondary,
			selection: accent_selected_text_bg,
			caret: text_primary,
		},
		error: {
			fill: control_default,
			border: system_critical,
			bottom_border: system_critical,
			text: text_primary,
			placeholder: text_secondary,
			selection: accent_selected_text_bg,
			caret: text_primary,
		},
		disabled: {
			fill: control_disabled,
			border: stroke_control_default,
			bottom_border: stroke_control_default,
			text: text_disabled,
			placeholder: text_disabled,
			selection: accent_selected_text_bg,
			caret: text_disabled,
		},
		label_text: text_primary,
		error_text: system_critical,
	}

	# SearchBox / TextField inline Delete & Query button tokens (`search-box.md` §2).
	inline_button : FluentTokens.ButtonVariantTokens
	inline_button = {
		rest: { fill: transparent_white, border: transparent, bottom_border: transparent, text: text_secondary },
		hover: { fill: subtle_secondary, border: transparent, bottom_border: transparent, text: text_secondary },
		pressed: { fill: subtle_tertiary, border: transparent, bottom_border: transparent, text: text_tertiary },
		disabled: { fill: transparent_white, border: transparent, bottom_border: transparent, text: text_disabled },
	}

	# CheckBox tokens (`checkbox.md` §2).
	checkbox_checked : FluentTokens.CheckBoxVariantTokens
	checkbox_checked = {
		rest: { fill: accent_default, border: accent_default, glyph: text_on_accent_primary, label: text_primary },
		hover: { fill: accent_secondary, border: accent_secondary, glyph: text_on_accent_primary, label: text_primary },
		pressed: { fill: accent_tertiary, border: accent_tertiary, glyph: text_on_accent_secondary, label: text_primary },
		disabled: { fill: accent_disabled, border: stroke_control_strong_disabled, glyph: text_on_accent_disabled, label: text_disabled },
	}
	checkbox : FluentTokens.CheckBoxTokens
	checkbox = {
		unchecked: {
			rest: { fill: control_alt_secondary, border: stroke_control_strong_default, glyph: transparent, label: text_primary },
			hover: { fill: control_alt_tertiary, border: stroke_control_strong_default, glyph: transparent, label: text_primary },
			pressed: { fill: control_alt_quaternary, border: stroke_control_strong_disabled, glyph: transparent, label: text_primary },
			disabled: { fill: control_alt_disabled, border: stroke_control_strong_disabled, glyph: transparent, label: text_disabled },
		},
		checked: checkbox_checked,
		indeterminate: checkbox_checked,
	}

	# ToggleSwitch tokens (`toggle-switch.md` §2).
	toggle_switch : FluentTokens.ToggleSwitchTokens
	toggle_switch = {
		off: {
			rest: { track_fill: control_alt_secondary, track_border: stroke_control_strong_default, knob: text_secondary, label: text_primary },
			hover: { track_fill: control_alt_tertiary, track_border: stroke_control_strong_default, knob: text_secondary, label: text_primary },
			pressed: { track_fill: control_alt_quaternary, track_border: stroke_control_strong_default, knob: text_secondary, label: text_primary },
			disabled: { track_fill: control_alt_disabled, track_border: stroke_control_strong_disabled, knob: text_disabled, label: text_disabled },
		},
		on: {
			rest: { track_fill: accent_default, track_border: accent_default, knob: text_on_accent_primary, label: text_primary },
			hover: { track_fill: accent_secondary, track_border: accent_secondary, knob: text_on_accent_primary, label: text_primary },
			pressed: { track_fill: accent_tertiary, track_border: accent_tertiary, knob: text_on_accent_primary, label: text_primary },
			disabled: { track_fill: accent_disabled, track_border: accent_disabled, knob: text_on_accent_disabled, label: text_disabled },
		},
	}

	# RadioButton / RadioButtons tokens (`radio-group.md` §2).
	radio : FluentTokens.RadioTokens
	radio = {
		unchecked: {
			rest: { outer_fill: control_alt_secondary, outer_border: stroke_control_strong_default, dot_fill: transparent, dot_border: transparent, label: text_primary },
			hover: { outer_fill: control_alt_tertiary, outer_border: stroke_control_strong_default, dot_fill: transparent, dot_border: transparent, label: text_primary },
			pressed: { outer_fill: control_alt_quaternary, outer_border: stroke_control_strong_disabled, dot_fill: text_on_accent_primary, dot_border: transparent, label: text_primary },
			disabled: { outer_fill: control_alt_disabled, outer_border: stroke_control_strong_disabled, dot_fill: transparent, dot_border: transparent, label: text_disabled },
		},
		checked: {
			rest: { outer_fill: accent_default, outer_border: accent_default, dot_fill: text_on_accent_primary, dot_border: stroke_control_secondary, label: text_primary },
			hover: { outer_fill: accent_secondary, outer_border: accent_secondary, dot_fill: text_on_accent_primary, dot_border: stroke_control_secondary, label: text_primary },
			pressed: { outer_fill: accent_tertiary, outer_border: accent_tertiary, dot_fill: text_on_accent_primary, dot_border: stroke_control_secondary, label: text_primary },
			disabled: { outer_fill: accent_disabled, outer_border: accent_disabled, dot_fill: text_on_accent_primary, dot_border: stroke_control_default, label: text_disabled },
		},
		header: text_primary,
		header_disabled: text_disabled,
	}

	# Tab strip tokens (`tabs.md` §2 SelectorBar + Segmented track).
	tab : FluentTokens.TabTokens
	tab = {
		text: text_secondary,
		hover_text: text_primary,
		pressed_text: text_tertiary,
		selected_text: text_primary,
		selected_hover_text: text_primary,
		selected_pressed_text: text_secondary,
		disabled_text: text_disabled,
		hover_fill: subtle_secondary,
		pressed_fill: subtle_tertiary,
		indicator: accent_default,
		disabled_indicator: accent_disabled,
		track_fill: control_alt_secondary,
		track_border: stroke_control_default,
		pill_fill: control_default,
		pill_border: stroke_control_default,
		pill_text: text_primary,
		header: text_primary,
	}

	# ListBox & ComboBox tokens (`list-view.md` §2, `combo-box.md` §2, `tokens.json`).
	choice_list : FluentTokens.ChoiceListTokens
	choice_list = {
		list_bg: card_default,
		list_border: stroke_control_default,
		combo_bg: control_default,
		combo_hover_bg: control_secondary,
		combo_pressed_bg: control_tertiary,
		combo_disabled_bg: control_disabled,
		combo_border: stroke_control_default,
		combo_hover_border: stroke_control_secondary,
		combo_focus_border: focus_outer,
		chevron: text_secondary,
		popup_bg: acrylic_default_fallback,
		popup_border: stroke_surface_flyout,
		hover_fill: subtle_secondary,
		pressed_fill: subtle_tertiary,
		selected_fill: subtle_secondary,
		selected_hover_fill: subtle_tertiary,
		pill: accent_default,
		text: text_primary,
		selected_text: text_primary,
		disabled_text: text_disabled,
		label: text_primary,
	}

	# Slider tokens (`range-slider.md` §2).
	slider : FluentTokens.SliderTokens
	slider = {
		track: control_strong_default,
		active: accent_default,
		active_hover: accent_secondary,
		active_pressed: accent_tertiary,
		thumb_outer: control_solid_default,
		thumb_inner: accent_default,
		thumb_inner_hover: accent_secondary,
		thumb_inner_pressed: accent_tertiary,
		thumb_border: stroke_control_secondary,
		label: text_primary,
		disabled_label: text_disabled,
		histogram_active: accent_default,
		histogram_muted: control_strong_disabled,
		disabled_track: control_strong_disabled,
		disabled_active: accent_disabled,
		disabled_thumb: control_solid_default,
	}

	# Expander tokens (`expander.md` §2).
	expander : FluentTokens.ExpanderTokens
	expander = {
		fill: card_default,
		content_fill: card_secondary,
		border: stroke_card_default,
		hover_border: stroke_card_default,
		pressed_border: stroke_card_default,
		disabled_border: stroke_card_default,
		content_border: stroke_card_default,
		divider: stroke_card_default,
		chevron_fill: transparent_white,
		chevron_hover_fill: subtle_secondary,
		chevron_pressed_fill: subtle_tertiary,
		chevron_border: transparent,
		chevron_hover_border: transparent,
		title: text_primary,
		hover_title: text_primary,
		subtitle: text_secondary,
		chevron: text_primary,
		hover_chevron: text_primary,
		disabled_text: text_disabled,
	}

	# Link tokens (`link.md` §2 HyperlinkButton).
	link : FluentTokens.LinkTokens
	link = {
		text: accent_text_primary,
		hover: accent_text_secondary,
		pressed: accent_text_tertiary,
		disabled: text_disabled,
		hover_fill: subtle_secondary,
		pressed_fill: subtle_tertiary,
	}

	# ProgressBar tokens (`progress.md` §2).
	progress : FluentTokens.ProgressTokens
	progress = {
		track: stroke_control_strong_default,
		border: transparent,
		accent: accent_default,
		primary: text_primary,
		secondary: text_secondary,
		positive: system_success,
		warning: system_caution,
		critical: system_critical,
	}

	# Badge tokens (soft semantic tint fills + crisp semantic ink text in Light & Dark).
	badge_accent_fill = if dark {
		FluentTokens.blend_over(FluentTokens.with_alpha(accent_default, 0x38), window)
	} else {
		FluentTokens.blend_over(FluentTokens.with_alpha(accent_default, 0x24), white)
	}
	badge_accent_text = FluentTokens.readable(accent_text_primary, text_primary_opaque, badge_accent_fill, 4.5)
	badge_neutral_fill = if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x14) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x0F)
	badge : FluentTokens.BadgeTokens
	badge = {
		accent: { fill: badge_accent_fill, text: badge_accent_text },
		primary: { fill: badge_neutral_fill, text: text_primary },
		secondary: { fill: badge_neutral_fill, text: text_secondary },
		positive: { fill: system_success_bg, text: system_success },
		warning: { fill: system_caution_bg, text: system_caution },
		critical: { fill: system_critical_bg, text: system_critical },
	}

	{
		dark,
		high_contrast: Bool.False,
		reduced_motion,
		window,
		card: card_default,
		card_alt: card_secondary,
		stroke: stroke_card_default,
		stroke_strong: stroke_control_strong_default,
		divider: stroke_divider_default,
		text_primary,
		text_secondary,
		text_tertiary,
		text_disabled,
		text_inverse,
		accent_fill: accent_default,
		accent_text: accent_text_primary,
		focus_outer,
		focus_inner,
		info_bar,
		button,
		inline_button,
		toolbar_button: subtle_btn,
		field,
		checkbox,
		toggle_switch,
		radio,
		tab,
		choice_list,
		slider,
		expander,
		link,
		progress,
		badge,
		typography,
		data_viz: data_viz_standard(dark, accent_default, text_primary, text_secondary, system_success, system_critical),
		control_alt_secondary,
		control_alt_tertiary,
		control_strong_default,
		control_strong_disabled,
		layer_default,
		layer_alt,
		surface_stroke_default: stroke_surface_default,
		surface_stroke_flyout: stroke_surface_flyout,
		smoke_default,
		solid_base,
		solid_tertiary,
		# ListView tokens (`list-view.md` §2, `data-grid.md` §2 headers).
		list_view: {
			bg: card_default,
			border: stroke_divider_default,
			header_bg: transparent_white,
			header_text: text_secondary,
			header_sortable_bg: transparent_white,
			header_sortable_text: text_secondary,
			header_hover: subtle_secondary,
			header_pressed: subtle_tertiary,
			header_hover_text: text_secondary,
			header_border: stroke_divider_default,
			row_bg: transparent_white,
			row_hover: subtle_secondary,
			row_pressed: subtle_tertiary,
			row_selected: subtle_secondary,
			row_selected_hover: subtle_tertiary,
			row_selected_pressed: subtle_secondary,
			pill: accent_default,
			pill_disabled: accent_disabled,
			text: text_primary,
			hover_text: text_primary,
			selected_text: text_primary,
			secondary_text: text_secondary,
			disabled_text: text_disabled,
			group_header_bg: transparent_white,
			group_header_text: text_primary,
			divider: stroke_divider_default,
			sort_glyph: text_primary,
		},
		# TreeView tokens (`tree-view.md` §2).
		tree_view: {
			bg: transparent_white,
			border: transparent_white,
			hover_border: transparent_white,
			pressed_border: transparent_white,
			selected_border: transparent_white,
			selected_hover_border: transparent_white,
			selected_pressed_border: transparent_white,
			disabled_border: transparent_white,
			selected_disabled_border: transparent_white,
			item_hover: subtle_secondary,
			item_pressed: subtle_tertiary,
			item_selected: subtle_secondary,
			item_selected_hover: subtle_tertiary,
			item_selected_pressed: subtle_secondary,
			item_disabled: transparent_white,
			pill: accent_default,
			pill_disabled: text_disabled,
			text: text_primary,
			hover_text: text_primary,
			pressed_text: text_secondary,
			selected_text: text_primary,
			selected_hover_text: text_primary,
			selected_pressed_text: text_secondary,
			chevron: text_primary,
			disabled_text: text_disabled,
		},
		# DataGrid tokens (`data-grid.md` §2).
		data_grid: {
			bg: transparent_white,
			border: stroke_divider_default,
			header_bg: transparent_white,
			header_text: text_secondary,
			header_hover: subtle_secondary,
			header_hover_text: text_secondary,
			header_pressed: subtle_tertiary,
			gridline: stroke_divider_default,
			row_bg: transparent_white,
			row_alt_bg: subtle_tertiary,
			row_hover: subtle_secondary,
			cell_selected_bg: subtle_secondary,
			cell_selected_text: text_primary,
			cell_focus_border: accent_default,
			editor_bg: control_input_active,
			editor_border: stroke_control_default,
			editor_accent: accent_default,
			invalid_border: system_critical,
			invalid_bg: system_critical_bg,
			invalid_text: system_critical,
			text: text_primary,
			disabled_text: text_disabled,
		},
		# Overlay tokens (`menu.md` §2, `flyout.md` §2, `tooltip.md` §2, `dialog.md` §2).
		overlay: {
			menu: {
				fill: acrylic_default_fallback,
				border: stroke_surface_flyout,
				border_width: 1.0,
				separator: stroke_divider_default,
				rest: { fill: transparent_white, label: text_primary, accelerator: text_secondary, glyph: text_secondary, chevron: text_secondary },
				hover: { fill: subtle_secondary, label: text_primary, accelerator: text_secondary, glyph: text_primary, chevron: text_secondary },
				pressed: { fill: subtle_tertiary, label: text_primary, accelerator: text_secondary, glyph: text_primary, chevron: text_tertiary },
				submenu_open: { fill: subtle_secondary, label: text_primary, accelerator: text_secondary, glyph: text_secondary, chevron: text_secondary },
				disabled: { fill: transparent_white, label: text_disabled, accelerator: text_disabled, glyph: text_disabled, chevron: text_disabled },
				button_chevron: { rest: text_secondary, hover: text_tertiary, pressed: text_tertiary, disabled: text_disabled },
			},
			flyout: { fill: acrylic_default_fallback, border: stroke_surface_flyout, border_width: 1.0 },
			tooltip: { fill: acrylic_default_fallback, border: stroke_surface_flyout, border_width: 1.0, text: text_primary },
			dialog: {
				smoke: smoke_default,
				fill: solid_base,
				border: stroke_surface_default,
				border_width: 1.0,
				content_fill: layer_alt,
				separator: stroke_card_default,
				title: text_primary,
				subtitle: text_secondary,
			},
		},
		# ScrollBar tokens (`scroll-view.md` §2).
		scroll_view: {
			thumb: control_strong_default,
			thumb_hover: control_strong_default,
			thumb_pressed: control_strong_default,
			thumb_disabled: control_strong_disabled,
			track: acrylic_default_fallback,
			arrow: control_strong_default,
			arrow_hover: text_secondary,
			arrow_pressed: text_secondary,
			arrow_disabled: control_strong_disabled,
		},
		# SplitPane tokens (`split-pane.md` §2).
		split_pane: {
			rest: transparent_white,
			hover: control_alt_tertiary,
			pressed: control_alt_tertiary,
			dragging: control_alt_quaternary,
			disabled: transparent_white,
			grip: control_strong_default,
		},
		# DatePicker & TimePicker tokens (`date-picker.md` §2, `time-picker.md` §2).
		picker: {
			calendar: { fill: control_input_active, border: stroke_control_default, text: text_primary, divider: stroke_control_default },
			nav: {
				rest: { ..subtle_btn.rest, text: control_strong_default },
				hover: { ..subtle_btn.hover, text: control_strong_default },
				pressed: { ..subtle_btn.pressed, text: control_strong_default },
				disabled: { ..subtle_btn.disabled, text: control_strong_disabled },
			},
			weekday_text: text_primary,
			day: {
				text: text_primary,
				pressed_text: text_secondary,
				hover_fill: subtle_secondary,
				pressed_fill: subtle_tertiary,
				hover_ring: subtle_secondary,
				selected_ring: accent_default,
				selected_hover_ring: accent_secondary,
				selected_text: accent_text_primary,
				today_fill: accent_default,
				today_hover_fill: accent_secondary,
				today_pressed_fill: accent_tertiary,
				today_text: text_on_accent_primary,
				out_of_scope_text: text_secondary,
				out_of_scope_pressed_text: text_tertiary,
				disabled_text: text_disabled,
			},
			flyout: { fill: acrylic_default_fallback, border: stroke_surface_flyout, text: text_primary, divider: stroke_divider_default },
			item: {
				text: text_primary,
				pressed_text: text_secondary,
				hover_fill: subtle_secondary,
				pressed_fill: subtle_tertiary,
				highlight_fill: accent_default,
				highlight_text: text_on_accent_primary,
			},
			spinner_arrow: {
				rest: { fill: transparent_white, border: transparent_white, bottom_border: transparent_white, text: text_secondary },
				hover: { fill: transparent_white, border: transparent_white, bottom_border: transparent_white, text: text_primary },
				pressed: { fill: transparent_white, border: transparent_white, bottom_border: transparent_white, text: text_primary },
				disabled: { fill: transparent_white, border: transparent_white, bottom_border: transparent_white, text: text_disabled },
			},
			command: subtle_btn,
		},
		grid_scene: {
			bg: card_default,
			border: stroke_divider_default,
			header_bg: if (dark) SystemFacts.rgb(0x2D, 0x2D, 0x2D) else transparent_white,
			header_text: text_secondary,
			header_hover: subtle_secondary,
			header_pressed: subtle_tertiary,
			line: stroke_divider_default,
			row_bg: transparent_white,
			row_alt: subtle_tertiary,
			row_hover: subtle_secondary,
			row_selected: subtle_secondary,
			cell_selected: FluentTokens.with_alpha(accent_default, if (dark) 0x2E else 0x1F),
			cell_focus: focus_outer,
			sticky_shadow: if (dark) SystemFacts.rgba(0x00, 0x00, 0x00, 0x40) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x18),
		},
		dnd: {
			indicator: accent_default,
			target_fill: FluentTokens.with_alpha(accent_default, if (dark) 0x29 else 0x1A),
			ghost_border: stroke_surface_flyout,
		},
		scrollbar: {
			thumb: control_strong_default,
			thumb_hover: if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0xB3) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x99),
			thumb_pressed: if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0xD9) else SystemFacts.rgba(0x00, 0x00, 0x00, 0xBD),
			track: if (dark) SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x0D) else SystemFacts.rgba(0x00, 0x00, 0x00, 0x0A),
		},
		map: {
			water: if (dark) SystemFacts.rgb(0x14, 0x19, 0x23) else SystemFacts.rgb(0xF4, 0xF7, 0xFB),
			land: if (dark) SystemFacts.rgb(0x23, 0x2A, 0x38) else SystemFacts.rgb(0xE8, 0xED, 0xF5),
			land_stroke: if (dark) SystemFacts.rgb(0x46, 0x53, 0x68) else SystemFacts.rgb(0xB4, 0xC0, 0xD2),
			separator: if (dark) SystemFacts.rgba(0x18, 0x1A, 0x1F, 0xB3) else SystemFacts.rgba(0xF8, 0xF9, 0xFB, 0xB3),
			label: if (dark) SystemFacts.rgb(0xE2, 0xE8, 0xF0) else SystemFacts.rgb(0x1E, 0x29, 0x3B),
			label_halo: if (dark) SystemFacts.rgba(0x18, 0x1A, 0x1F, 0xE6) else SystemFacts.rgba(0xF8, 0xF9, 0xFB, 0xE6),
			selection: accent_default,
			scalebar_bg: if (dark) SystemFacts.rgba(0x1E, 0x24, 0x30, 0xCC) else SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0xCC),
			scalebar_ink: if (dark) SystemFacts.rgb(0xE2, 0xE8, 0xF0) else SystemFacts.rgb(0x1E, 0x29, 0x3B),
		},
	}
}

## Hex formatting produces uppercase #RRGGBBAA strings.
expect FluentTokens.format_rgba(FluentTokens.rgb(0, 120, 212)) == "#0078D4FF"
	and FluentTokens.format_rgba(FluentTokens.rgba(255, 0, 128, 16)) == "#FF008010"
	and FluentTokens.format_rgba(FluentTokens.rgba(0, 0, 0, 0)) == "#00000000"

## Porter-Duff source-over blending handles opaque, transparent, and translucent overlays accurately.
expect {
	bg = FluentTokens.rgb(255, 255, 255)
	fg_half = FluentTokens.rgba(0, 0, 0, 128)
	blended = FluentTokens.blend_over(fg_half, bg)
	FluentTokens.blend_over(FluentTokens.rgb(10, 20, 30), bg) == FluentTokens.rgb(10, 20, 30)
		and FluentTokens.blend_over(FluentTokens.rgba(10, 20, 30, 0), bg) == bg
		and blended.r >= 126
		and blended.r <= 128
		and blended.a == 255
}

## WCAG 2.1 luminance and contrast ratio match reference values (black/white = 21:1, mid-gray sRGB linearization).
expect {
	bw = FluentTokens.contrast_ratio(FluentTokens.rgb(0, 0, 0), FluentTokens.rgb(255, 255, 255))
	same = FluentTokens.contrast_ratio(FluentTokens.rgb(120, 120, 120), FluentTokens.rgb(120, 120, 120))
	mid_lum = FluentTokens.luminance(FluentTokens.rgb(128, 128, 128))
	bw > 20.99 and bw < 21.01
		and same > 0.99 and same < 1.01
		and mid_lum > 0.215 and mid_lum < 0.217
}

## Exact #RRGGBBAA Light tokens match docs/design/fluent/tokens.json 1:1.
expect {
	l = FluentTokens.default_light
	fmt = FluentTokens.format_rgba
	fmt(l.window) == "#F3F3F3FF"
		and fmt(l.card) == "#FFFFFFB3"
		and fmt(l.card_alt) == "#F6F6F680"
		and fmt(l.stroke) == "#0000000F"
		and fmt(l.stroke_strong) == "#00000072"
		and fmt(l.divider) == "#0000000F"
		and fmt(l.text_primary) == "#000000E4"
		and fmt(l.text_secondary) == "#0000009E"
		and fmt(l.text_tertiary) == "#00000072"
		and fmt(l.text_disabled) == "#0000005C"
		and fmt(l.text_inverse) == "#FFFFFFFF"
		and fmt(l.accent_fill) == "#005FB8FF"
		and fmt(l.accent_text) == "#003E92FF"
		and fmt(l.focus_outer) == "#000000E4"
		and fmt(l.focus_inner) == "#FFFFFFB3"
		and fmt(l.button.standard.rest.fill) == "#FFFFFFB3"
		and fmt(l.button.standard.hover.fill) == "#F9F9F980"
		and fmt(l.button.standard.pressed.fill) == "#F9F9F94D"
		and fmt(l.button.standard.disabled.fill) == "#F9F9F94D"
		and fmt(l.button.accent.rest.fill) == "#005FB8FF"
		and fmt(l.button.accent.hover.fill) == "#005FB8E5"
		and fmt(l.button.accent.pressed.fill) == "#005FB8CC"
		and fmt(l.button.accent.disabled.fill) == "#00000037"
		and fmt(l.button.accent.rest.text) == "#FFFFFFFF"
		and fmt(l.button.accent.pressed.text) == "#FFFFFFB3"
		and fmt(l.button.subtle.hover.fill) == "#00000009"
		and fmt(l.button.subtle.pressed.fill) == "#00000006"
		and fmt(l.link.text) == "#003E92FF"
		and fmt(l.link.hover) == "#001A68FF"
		and fmt(l.link.pressed) == "#005FB8FF"
		and fmt(l.info_bar.informational.fill) == "#F6F6F680"
		and fmt(l.info_bar.informational.icon_bg) == "#0078D4FF"
		and fmt(l.info_bar.success.fill) == "#DFF6DDFF"
		and fmt(l.info_bar.success.icon_bg) == "#0F7B0FFF"
		and fmt(l.info_bar.warning.fill) == "#FFF4CEFF"
		and fmt(l.info_bar.warning.icon_bg) == "#9D5D00FF"
		and fmt(l.info_bar.error.fill) == "#FDE7E9FF"
		and fmt(l.info_bar.error.icon_bg) == "#C42B1CFF"
		and fmt(l.progress.track) == "#00000072"
		and fmt(l.slider.thumb_outer) == "#FFFFFFFF"
		and fmt(l.badge.accent.fill) == "#DBE8F5FF"
		and fmt(l.badge.accent.text) == "#003E92FF"
		and fmt(l.badge.primary.fill) == "#0000000F"
		and fmt(l.badge.primary.text) == "#000000E4"
		and fmt(l.badge.secondary.fill) == "#0000000F"
		and fmt(l.badge.secondary.text) == "#0000009E"
		and fmt(l.badge.positive.fill) == "#DFF6DDFF"
		and fmt(l.badge.positive.text) == "#0F7B0FFF"
		and fmt(l.badge.warning.fill) == "#FFF4CEFF"
		and fmt(l.badge.warning.text) == "#9D5D00FF"
		and fmt(l.badge.critical.fill) == "#FDE7E9FF"
		and fmt(l.badge.critical.text) == "#C42B1CFF"
		and fmt(l.checkbox.unchecked.rest.fill) == "#00000006"
		and fmt(l.checkbox.unchecked.rest.border) == "#00000072"
		and fmt(l.checkbox.unchecked.hover.fill) == "#0000000F"
		and fmt(l.checkbox.unchecked.pressed.fill) == "#00000018"
		and fmt(l.checkbox.unchecked.disabled.border) == "#00000037"
		and fmt(l.checkbox.checked.rest.fill) == "#005FB8FF"
		and fmt(l.checkbox.checked.rest.glyph) == "#FFFFFFFF"
		and fmt(l.checkbox.checked.pressed.glyph) == "#FFFFFFB3"
		and fmt(l.toggle_switch.off.rest.track_fill) == "#00000006"
		and fmt(l.toggle_switch.off.rest.knob) == "#0000009E"
		and fmt(l.toggle_switch.on.rest.track_fill) == "#005FB8FF"
		and fmt(l.toggle_switch.on.rest.knob) == "#FFFFFFFF"
		and fmt(l.radio.unchecked.rest.outer_fill) == "#00000006"
		and fmt(l.radio.unchecked.rest.outer_border) == "#00000072"
		and fmt(l.radio.checked.rest.outer_fill) == "#005FB8FF"
		and fmt(l.radio.checked.rest.dot_fill) == "#FFFFFFFF"
		and fmt(l.inline_button.hover.fill) == "#00000009"
		and fmt(l.inline_button.pressed.text) == "#00000072"
		and fmt(l.toolbar_button.hover.fill) == "#00000009"
		and fmt(l.toolbar_button.pressed.fill) == "#00000006"
		and fmt(l.tab.text) == "#0000009E"
		and fmt(l.tab.selected_text) == "#000000E4"
		and fmt(l.tab.indicator) == "#005FB8FF"
		and fmt(l.tab.hover_fill) == "#00000009"
		and fmt(l.tab.pressed_fill) == "#00000006"
		and fmt(l.tab.track_fill) == "#00000006"
		and fmt(l.tab.pill_fill) == "#FFFFFFB3"
		and fmt(l.choice_list.list_bg) == "#FFFFFFB3"
		and fmt(l.choice_list.combo_bg) == "#FFFFFFB3"
		and fmt(l.choice_list.combo_hover_bg) == "#F9F9F980"
		and fmt(l.choice_list.combo_pressed_bg) == "#F9F9F94D"
		and fmt(l.choice_list.popup_bg) == "#F9F9F9FF"
		and fmt(l.choice_list.popup_border) == "#0000000F"
		and fmt(l.choice_list.pill) == "#005FB8FF"
}

## Exact #RRGGBBAA Dark tokens match docs/design/fluent/tokens.json 1:1.
expect {
	d = FluentTokens.default_dark
	fmt = FluentTokens.format_rgba
	fmt(d.window) == "#202020FF"
		and fmt(d.card) == "#FFFFFF0D"
		and fmt(d.card_alt) == "#FFFFFF08"
		and fmt(d.stroke) == "#00000019"
		and fmt(d.stroke_strong) == "#FFFFFF8B"
		and fmt(d.divider) == "#FFFFFF15"
		and fmt(d.text_primary) == "#FFFFFFFF"
		and fmt(d.text_secondary) == "#FFFFFFC5"
		and fmt(d.text_tertiary) == "#FFFFFF87"
		and fmt(d.text_disabled) == "#FFFFFF5D"
		and fmt(d.text_inverse) == "#000000E4"
		and fmt(d.accent_fill) == "#60CDFFFF"
		and fmt(d.accent_text) == "#99EBFFFF"
		and fmt(d.focus_outer) == "#FFFFFFFF"
		and fmt(d.focus_inner) == "#000000B3"
		and fmt(d.button.standard.rest.fill) == "#FFFFFF0F"
		and fmt(d.button.standard.hover.fill) == "#FFFFFF15"
		and fmt(d.button.standard.pressed.fill) == "#FFFFFF08"
		and fmt(d.button.standard.disabled.fill) == "#FFFFFF0B"
		and fmt(d.button.accent.rest.fill) == "#60CDFFFF"
		and fmt(d.button.accent.hover.fill) == "#60CDFFE5"
		and fmt(d.button.accent.pressed.fill) == "#60CDFFCC"
		and fmt(d.button.accent.disabled.fill) == "#FFFFFF28"
		and fmt(d.button.accent.rest.text) == "#000000FF"
		and fmt(d.button.accent.pressed.text) == "#00000080"
		and fmt(d.button.subtle.hover.fill) == "#FFFFFF0F"
		and fmt(d.button.subtle.pressed.fill) == "#FFFFFF0A"
		and fmt(d.field.focused.fill) == "#1E1E1EB3"
		and fmt(d.link.text) == "#99EBFFFF"
		and fmt(d.link.hover) == "#99EBFFFF"
		and fmt(d.link.pressed) == "#60CDFFFF"
		and fmt(d.info_bar.informational.fill) == "#FFFFFF08"
		and fmt(d.info_bar.informational.icon_bg) == "#60CDFFFF"
		and fmt(d.info_bar.success.fill) == "#393D1BFF"
		and fmt(d.info_bar.success.icon_bg) == "#6CCB5FFF"
		and fmt(d.info_bar.warning.fill) == "#433519FF"
		and fmt(d.info_bar.warning.icon_bg) == "#FCE100FF"
		and fmt(d.info_bar.error.fill) == "#442726FF"
		and fmt(d.info_bar.error.icon_bg) == "#FF99A4FF"
		and fmt(d.progress.track) == "#FFFFFF8B"
		and fmt(d.slider.thumb_outer) == "#454545FF"
		and fmt(d.badge.accent.fill) == "#2E4651FF"
		and fmt(d.badge.accent.text) == "#99EBFFFF"
		and fmt(d.badge.primary.fill) == "#FFFFFF14"
		and fmt(d.badge.primary.text) == "#FFFFFFFF"
		and fmt(d.badge.secondary.fill) == "#FFFFFF14"
		and fmt(d.badge.secondary.text) == "#FFFFFFC5"
		and fmt(d.badge.positive.fill) == "#393D1BFF"
		and fmt(d.badge.positive.text) == "#6CCB5FFF"
		and fmt(d.badge.warning.fill) == "#433519FF"
		and fmt(d.badge.warning.text) == "#FCE100FF"
		and fmt(d.badge.critical.fill) == "#442726FF"
		and fmt(d.badge.critical.text) == "#FF99A4FF"
		and fmt(d.checkbox.unchecked.rest.fill) == "#00000019"
		and fmt(d.checkbox.unchecked.rest.border) == "#FFFFFF8B"
		and fmt(d.checkbox.unchecked.hover.fill) == "#FFFFFF0B"
		and fmt(d.checkbox.unchecked.pressed.fill) == "#FFFFFF12"
		and fmt(d.checkbox.unchecked.disabled.border) == "#FFFFFF28"
		and fmt(d.checkbox.checked.rest.fill) == "#60CDFFFF"
		and fmt(d.checkbox.checked.rest.glyph) == "#000000FF"
		and fmt(d.checkbox.checked.pressed.glyph) == "#00000080"
		and fmt(d.toggle_switch.off.rest.track_fill) == "#00000019"
		and fmt(d.toggle_switch.off.rest.knob) == "#FFFFFFC5"
		and fmt(d.toggle_switch.on.rest.track_fill) == "#60CDFFFF"
		and fmt(d.toggle_switch.on.rest.knob) == "#000000FF"
		and fmt(d.radio.unchecked.rest.outer_fill) == "#00000019"
		and fmt(d.radio.unchecked.rest.outer_border) == "#FFFFFF8B"
		and fmt(d.radio.checked.rest.outer_fill) == "#60CDFFFF"
		and fmt(d.radio.checked.rest.dot_fill) == "#000000FF"
		and fmt(d.inline_button.hover.fill) == "#FFFFFF0F"
		and fmt(d.inline_button.pressed.text) == "#FFFFFF87"
		and fmt(d.toolbar_button.hover.fill) == "#FFFFFF0F"
		and fmt(d.toolbar_button.pressed.fill) == "#FFFFFF0A"
		and fmt(d.tab.text) == "#FFFFFFC5"
		and fmt(d.tab.selected_text) == "#FFFFFFFF"
		and fmt(d.tab.indicator) == "#60CDFFFF"
		and fmt(d.tab.hover_fill) == "#FFFFFF0F"
		and fmt(d.tab.pressed_fill) == "#FFFFFF0A"
		and fmt(d.tab.track_fill) == "#00000019"
		and fmt(d.tab.pill_fill) == "#FFFFFF0F"
		and fmt(d.choice_list.list_bg) == "#FFFFFF0D"
		and fmt(d.choice_list.combo_bg) == "#FFFFFF0F"
		and fmt(d.choice_list.combo_hover_bg) == "#FFFFFF15"
		and fmt(d.choice_list.combo_pressed_bg) == "#FFFFFF08"
		and fmt(d.choice_list.popup_bg) == "#2C2C2CFF"
		and fmt(d.choice_list.popup_border) == "#00000033"
		and fmt(d.choice_list.pill) == "#60CDFFFF"
}

## Light, Dark, and adversarial custom-accent tokens satisfy WCAG AA contrast invariants via composited contrast_on.
expect {
	check_tokens = |t| {
		primary_ok = FluentTokens.contrast_on(t.text_primary, t.window) >= 4.5
		secondary_ok = FluentTokens.contrast_on(t.text_secondary, t.window) >= 4.5
		accent_text_ok = FluentTokens.contrast_on(t.accent_text, t.window) >= 4.5
		accent_fill_ok = FluentTokens.contrast_on(t.accent_fill, t.window) >= 3.0
		slider_track_ok = FluentTokens.contrast_on(t.slider.track, t.window) >= 3.0
		slider_active_ok = FluentTokens.contrast_on(t.slider.active, t.window) >= 3.0

		btn_std_bg = FluentTokens.blend_over(t.button.standard.rest.fill, t.window)
		btn_std_ok = FluentTokens.contrast_on(t.button.standard.rest.text, btn_std_bg) >= 4.5
		btn_acc_bg = FluentTokens.blend_over(t.button.accent.rest.fill, t.window)
		btn_acc_ok = FluentTokens.contrast_on(t.button.accent.rest.text, btn_acc_bg) >= 4.5
		btn_crit_bg = FluentTokens.blend_over(t.button.critical.rest.fill, t.window)
		btn_crit_ok = FluentTokens.contrast_on(t.button.critical.rest.text, btn_crit_bg) >= 4.5

		info_ok =
			[t.info_bar.informational, t.info_bar.success, t.info_bar.warning, t.info_bar.error].all(
				|ib| {
					bg = FluentTokens.blend_over(ib.fill, t.window)
					FluentTokens.contrast_on(ib.title, bg) >= 4.5
						and FluentTokens.contrast_on(ib.message, bg) >= 4.5
				},
			)

		field_rest_bg = FluentTokens.blend_over(t.field.rest.fill, t.window)
		field_focus_bg = FluentTokens.blend_over(t.field.focused.fill, t.window)
		field_ok =
			FluentTokens.contrast_on(t.field.rest.text, field_rest_bg) >= 4.5
				and FluentTokens.contrast_on(t.field.focused.text, field_focus_bg) >= 4.5
				and FluentTokens.contrast_on(t.field.error_text, t.window) >= 4.5

		link_ok =
			FluentTokens.contrast_on(t.link.text, t.window) >= 4.5
				and FluentTokens.contrast_on(t.link.hover, t.window) >= 4.5
				and FluentTokens.contrast_on(t.link.pressed, t.window) >= 4.5

		badge_ok =
			[
				t.badge.accent,
				t.badge.primary,
				t.badge.secondary,
				t.badge.positive,
				t.badge.warning,
				t.badge.critical,
			].all(
				|b| {
					bg = FluentTokens.blend_over(b.fill, t.window)
					FluentTokens.contrast_on(b.text, bg) >= 4.5
				},
			)

		primary_ok
			and secondary_ok
			and accent_text_ok
			and accent_fill_ok
			and slider_track_ok
			and slider_active_ok
			and btn_std_ok
			and btn_acc_ok
			and btn_crit_ok
			and info_ok
			and field_ok
			and link_ok
			and badge_ok
	}

	light = FluentTokens.default_light
	dark = FluentTokens.default_dark
	pale_accent_light = FluentTokens.derive({ ..SystemFacts.default_light, accent: SystemFacts.rgb(245, 245, 245) })
	dark_accent_dark = FluentTokens.derive({ ..SystemFacts.default_dark, accent: SystemFacts.rgb(30, 30, 30) })

	!light.dark
		and dark.dark
		and check_tokens(light)
		and check_tokens(dark)
		and check_tokens(pale_accent_light)
		and check_tokens(dark_accent_dark)
}

## High Contrast maps all 8 GetSysColor slots per the WinUI 3 per-control HC tables.
expect {
	aquatic = SystemFacts.ContrastPalette.{
		window: SystemFacts.rgb(0x20, 0x20, 0x20),
		window_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
		highlight: SystemFacts.rgb(0x8E, 0xE3, 0xF0),
		highlight_text: SystemFacts.rgb(0x26, 0x3B, 0x50),
		button: SystemFacts.rgb(0x20, 0x20, 0x20),
		button_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
		hotlight: SystemFacts.rgb(0x75, 0xE9, 0xFC),
		gray_text: SystemFacts.rgb(0xA6, 0xA6, 0xA6),
	}
	t = FluentTokens.derive({ ..SystemFacts.default_dark, high_contrast: HighContrast(aquatic) })
	t.high_contrast
		and t.window == aquatic.window
		and t.text_primary == aquatic.window_text
		and t.text_disabled == aquatic.gray_text
		and t.focus_outer == aquatic.window_text
		and t.focus_inner == aquatic.window
		and t.button.standard.rest.fill == aquatic.button
		and t.button.standard.rest.text == aquatic.button_text
		and t.button.standard.hover.fill == aquatic.highlight_text
		and t.button.standard.hover.text == aquatic.highlight
		and t.button.standard.pressed.fill == aquatic.highlight_text
		and t.button.standard.pressed.border == aquatic.highlight_text
		and t.button.accent.rest.fill == aquatic.highlight
		and t.button.accent.rest.text == aquatic.highlight_text
		and t.button.accent.hover.fill == aquatic.button_text
		and t.button.accent.hover.text == aquatic.button
		and t.link.text == aquatic.hotlight
		and t.link.hover == aquatic.window_text
		and t.link.pressed == aquatic.highlight
		and t.link.disabled == aquatic.gray_text
		and t.field.rest.fill == aquatic.button
		and t.field.rest.border == aquatic.button_text
		and t.field.focused.border == aquatic.highlight
		and t.info_bar.error.fill == aquatic.window
		and t.info_bar.error.border == aquatic.button_text
		and t.info_bar.error.icon_bg == aquatic.highlight
		and t.info_bar.error.icon_fg == aquatic.highlight_text
		and t.expander.fill == aquatic.button
		and t.expander.content_fill == aquatic.window
		and t.expander.border == aquatic.button_text
		and t.expander.hover_border == aquatic.highlight
		and t.progress.accent == aquatic.highlight
		and t.progress.track == aquatic.window
		and t.progress.border == aquatic.window_text
		and t.progress.critical == aquatic.hotlight
		and t.slider.track == aquatic.button_text
		and t.slider.active == aquatic.highlight
		and t.slider.thumb_inner == aquatic.button_text
		and t.slider.thumb_inner_hover == aquatic.highlight
		and t.slider.thumb_inner_pressed == aquatic.hotlight
		and t.badge.accent.fill == aquatic.highlight
		and t.badge.accent.text == aquatic.highlight_text
		and t.badge.positive.fill == aquatic.window_text
		and t.checkbox.unchecked.rest.fill == aquatic.button
		and t.checkbox.unchecked.rest.border == aquatic.button_text
		and t.checkbox.unchecked.hover.fill == aquatic.highlight_text
		and t.checkbox.unchecked.hover.border == aquatic.highlight
		and t.checkbox.checked.rest.fill == aquatic.highlight
		and t.checkbox.checked.rest.glyph == aquatic.highlight_text
		and t.checkbox.checked.hover.fill == aquatic.button_text
		and t.checkbox.checked.hover.glyph == aquatic.button
		and t.checkbox.indeterminate.rest.label == aquatic.window_text
		and t.checkbox.indeterminate.hover.fill == aquatic.highlight_text
		and t.checkbox.indeterminate.hover.glyph == aquatic.highlight
		and t.toggle_switch.off.rest.track_fill == aquatic.button
		and t.toggle_switch.off.rest.track_border == aquatic.button_text
		and t.toggle_switch.off.rest.knob == aquatic.button_text
		and t.toggle_switch.off.hover.track_fill == aquatic.highlight_text
		and t.toggle_switch.off.hover.knob == aquatic.highlight
		and t.toggle_switch.on.rest.track_fill == aquatic.highlight
		and t.toggle_switch.on.rest.knob == aquatic.highlight_text
		and t.toggle_switch.on.hover.track_fill == aquatic.button
		and t.toggle_switch.on.hover.knob == aquatic.button_text
		and t.radio.unchecked.rest.outer_fill == aquatic.button
		and t.radio.unchecked.rest.outer_border == aquatic.button_text
		and t.radio.unchecked.pressed.dot_fill == aquatic.highlight
		and t.radio.checked.rest.outer_fill == aquatic.highlight_text
		and t.radio.checked.rest.outer_border == aquatic.highlight
		and t.radio.checked.rest.dot_fill == aquatic.highlight
		and t.radio.checked.hover.outer_fill == aquatic.button
		and t.radio.checked.hover.dot_fill == aquatic.button_text
		and t.radio.header == aquatic.button_text
		and t.radio.header_disabled == aquatic.gray_text
		and t.inline_button.rest.text == aquatic.button_text
		and t.inline_button.hover.text == aquatic.highlight
		and t.inline_button.pressed.fill == aquatic.highlight
		and t.inline_button.pressed.text == aquatic.highlight_text
		and t.toolbar_button.rest.text == aquatic.button_text
		and t.toolbar_button.hover.fill == aquatic.highlight
		and t.toolbar_button.hover.text == aquatic.highlight_text
		and t.toolbar_button.pressed.fill == aquatic.highlight
		and t.toolbar_button.pressed.text == aquatic.highlight_text
		and t.toolbar_button.disabled.text == aquatic.gray_text
		and t.tab.text == aquatic.button_text
		and t.tab.hover_text == aquatic.gray_text
		and t.tab.indicator == aquatic.highlight
		and t.tab.disabled_indicator == aquatic.gray_text
		and t.tab.track_fill == aquatic.button
		and t.tab.pill_fill == aquatic.highlight
		and t.tab.pill_text == aquatic.highlight_text
		and t.choice_list.list_bg == aquatic.window
		and t.choice_list.list_border == aquatic.button_text
		and t.choice_list.combo_bg == aquatic.button
		and t.choice_list.combo_hover_bg == aquatic.window
		and t.choice_list.combo_border == aquatic.button_text
		and t.choice_list.combo_hover_border == aquatic.highlight
		and t.choice_list.combo_focus_border == aquatic.highlight
		and t.choice_list.popup_bg == aquatic.button
		and t.choice_list.popup_border == aquatic.button_text
		and t.choice_list.hover_fill == aquatic.highlight
		and t.choice_list.selected_fill == aquatic.highlight
		and t.choice_list.selected_text == aquatic.highlight_text
		and t.choice_list.pill == aquatic.highlight_text
		and t.choice_list.disabled_text == aquatic.gray_text
}

## Motion durations and typography presets match docs/design/fluent/tokens.json.
expect {
	segoe = FluentTokens.default_light.typography
	custom = FluentTokens.derive({ ..SystemFacts.default_light, ui_font: "Inter" }).typography
	FluentTokens.control_faster_ms == 83
		and FluentTokens.control_fast_ms == 167
		and FluentTokens.control_normal_ms == 250
		and FluentTokens.brush_transition_ms == 83
		and segoe.badge.font_family == "Segoe UI Variable Small"
		and segoe.badge.font_size == 11.0
		and segoe.caption.font_family == "Segoe UI Variable Small"
		and segoe.body.font_family == "Segoe UI Variable Text"
		and segoe.body_strong.font_family == "Segoe UI Variable Text"
		and segoe.body_strong.font_weight == 600
		and segoe.subtitle.font_family == "Segoe UI Variable Display"
		and segoe.title.font_family == "Segoe UI Variable Display"
		and custom.badge.font_family == "Inter"
		and custom.caption.font_family == "Inter"
		and custom.body.font_family == "Inter"
		and custom.title.font_family == "Inter"
}

## Categorical data colours reach 3:1 on the window and card surfaces of both schemes, and ramps keep their order.
expect {
	check = |t| {
		dv = t.data_viz
		surfaces = [t.window, FluentTokens.blend_over(t.card, t.window), FluentTokens.blend_over(t.card_alt, t.window)]
		contrast = |c| FluentTokens.contrast_ratio(c, t.window)
		seq = dv.sequential.map(contrast)
		div = dv.diverging.map(contrast)
		mid = div.get(2) ?? 0.0
		FluentTokens.categorical_hues(dv).all(|c| surfaces.all(|s| FluentTokens.contrast_ratio(c, s) >= 3.0))
			and dv.sequential.len() == 5
			and dv.diverging.len() == 5
			and (seq.get(4) ?? 0.0) >= 3.0
			and seq.map_with_index(|c, i| i == 0 or c > (seq.get(i - 1) ?? 0.0)).all(|ok| ok)
			and (div.first() ?? 0.0) >= 3.0
			and (div.last() ?? 0.0) >= 3.0
			and div.map_with_index(|c, i| i == 2 or c > mid).all(|ok| ok)
	}
	check(FluentTokens.default_light) and check(FluentTokens.default_dark)
}

## The categorical hues stay distinct and repeat after eight series.
expect {
	dv = FluentTokens.default_light.data_viz
	hues = FluentTokens.categorical_hues(dv)
	distinct = hues.map_with_index(|c, i| hues.map_with_index(|d, j| i == j or c != d).all(|ok| ok)).all(|ok| ok)
	distinct
		and FluentTokens.categorical(dv, 0) == dv.categorical_1
		and FluentTokens.categorical(dv, 9) == dv.categorical_2
		and FluentTokens.default_dark.data_viz.categorical_1 != dv.categorical_1
}

## Under High Contrast every data colour reads at 3:1 on the system window colour and ramps move away from it.
expect {
	aquatic = SystemFacts.ContrastPalette.{
		window: SystemFacts.rgb(0x20, 0x20, 0x20),
		window_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
		highlight: SystemFacts.rgb(0x8E, 0xE3, 0xF0),
		highlight_text: SystemFacts.rgb(0x26, 0x3B, 0x50),
		button: SystemFacts.rgb(0x20, 0x20, 0x20),
		button_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
		hotlight: SystemFacts.rgb(0x75, 0xE9, 0xFC),
		gray_text: SystemFacts.rgb(0xA6, 0xA6, 0xA6),
	}
	desert = SystemFacts.ContrastPalette.{
		window: SystemFacts.rgb(0xFF, 0xFA, 0xEF),
		window_text: SystemFacts.rgb(0x3D, 0x3D, 0x3D),
		highlight: SystemFacts.rgb(0x90, 0x39, 0x09),
		highlight_text: SystemFacts.rgb(0xFF, 0xFA, 0xEF),
		button: SystemFacts.rgb(0xFF, 0xFA, 0xEF),
		button_text: SystemFacts.rgb(0x3D, 0x3D, 0x3D),
		hotlight: SystemFacts.rgb(0x1C, 0x5E, 0x75),
		gray_text: SystemFacts.rgb(0x67, 0x67, 0x67),
	}
	check = |hc| {
		dv = FluentTokens.derive({ ..SystemFacts.default_dark, high_contrast: HighContrast(hc) }).data_viz
		seq = dv.sequential.map(|c| FluentTokens.contrast_ratio(c, hc.window))
		FluentTokens.categorical_hues(dv).all(|c| FluentTokens.contrast_ratio(c, hc.window) >= 3.0)
			and (dv.diverging.first().map_ok(|c| FluentTokens.contrast_ratio(c, hc.window)) ?? 0.0) >= 3.0
			and (dv.diverging.last().map_ok(|c| FluentTokens.contrast_ratio(c, hc.window)) ?? 0.0) >= 3.0
			and (seq.last() ?? 0.0) >= 3.0
			and seq.map_with_index(|c, i| i == 0 or c >= (seq.get(i - 1) ?? 0.0)).all(|ok| ok)
	}
	check(aquatic) and check(desert)
}

## Consolidated shared tokens and control groups match docs/design/fluent/tokens.json color.light 1:1.
expect {
	l = FluentTokens.default_light
	fmt = FluentTokens.format_rgba
	fmt(l.control_alt_secondary) == "#00000006"
		and fmt(l.control_alt_tertiary) == "#0000000F"
		and fmt(l.control_strong_default) == "#00000072"
		and fmt(l.control_strong_disabled) == "#00000051"
		and fmt(l.layer_default) == "#FFFFFF80"
		and fmt(l.layer_alt) == "#FFFFFFFF"
		and fmt(l.surface_stroke_default) == "#75757566"
		and fmt(l.surface_stroke_flyout) == "#0000000F"
		and fmt(l.smoke_default) == "#0000004D"
		and fmt(l.solid_base) == "#F3F3F3FF"
		and fmt(l.solid_tertiary) == "#F9F9F9FF"
		and fmt(l.list_view.bg) == "#FFFFFFB3"
		and fmt(l.list_view.border) == "#0000000F"
		and fmt(l.list_view.row_hover) == "#00000009"
		and fmt(l.list_view.row_pressed) == "#00000006"
		and fmt(l.list_view.pill) == "#005FB8FF"
		and fmt(l.list_view.pill_disabled) == "#00000037"
		and fmt(l.tree_view.bg) == "#FFFFFF00"
		and fmt(l.tree_view.item_hover) == "#00000009"
		and fmt(l.tree_view.item_pressed) == "#00000006"
		and fmt(l.tree_view.pill) == "#005FB8FF"
		and fmt(l.tree_view.pill_disabled) == "#0000005C"
		and fmt(l.data_grid.border) == "#0000000F"
		and fmt(l.data_grid.row_alt_bg) == "#00000006"
		and fmt(l.data_grid.cell_focus_border) == "#005FB8FF"
		and fmt(l.data_grid.editor_bg) == "#FFFFFFFF"
		and fmt(l.data_grid.invalid_border) == "#C42B1CFF"
		and fmt(l.data_grid.invalid_bg) == "#FDE7E9FF"
		and fmt(l.overlay.menu.fill) == "#F9F9F9FF"
		and fmt(l.overlay.menu.border) == "#0000000F"
		and l.overlay.menu.border_width == 1.0
		and fmt(l.overlay.menu.hover.fill) == "#00000009"
		and fmt(l.overlay.menu.pressed.chevron) == "#00000072"
		and fmt(l.overlay.flyout.fill) == "#F9F9F9FF"
		and fmt(l.overlay.tooltip.text) == "#000000E4"
		and fmt(l.overlay.dialog.smoke) == "#0000004D"
		and fmt(l.overlay.dialog.fill) == "#F3F3F3FF"
		and fmt(l.overlay.dialog.border) == "#75757566"
		and fmt(l.overlay.dialog.content_fill) == "#FFFFFFFF"
		and fmt(l.scroll_view.thumb) == "#00000072"
		and fmt(l.scroll_view.thumb_disabled) == "#00000051"
		and fmt(l.scroll_view.track) == "#F9F9F9FF"
		and fmt(l.scroll_view.arrow_hover) == "#0000009E"
		and fmt(l.split_pane.rest) == "#FFFFFF00"
		and fmt(l.split_pane.hover) == "#0000000F"
		and fmt(l.split_pane.dragging) == "#00000018"
		and fmt(l.split_pane.grip) == "#00000072"
		and fmt(l.picker.calendar.fill) == "#FFFFFFFF"
		and fmt(l.picker.calendar.border) == "#0000000F"
		and fmt(l.picker.nav.rest.text) == "#00000072"
		and fmt(l.picker.nav.disabled.text) == "#00000051"
		and fmt(l.picker.day.selected_ring) == "#005FB8FF"
		and fmt(l.picker.day.selected_text) == "#003E92FF"
		and fmt(l.picker.day.today_fill) == "#005FB8FF"
		and fmt(l.picker.day.today_text) == "#FFFFFFFF"
		and fmt(l.picker.flyout.fill) == "#F9F9F9FF"
		and fmt(l.picker.flyout.border) == "#0000000F"
		and fmt(l.picker.item.highlight_fill) == "#005FB8FF"
}

## Consolidated shared tokens and control groups match docs/design/fluent/tokens.json color.dark 1:1.
expect {
	d = FluentTokens.default_dark
	fmt = FluentTokens.format_rgba
	fmt(d.control_alt_secondary) == "#00000019"
		and fmt(d.control_alt_tertiary) == "#FFFFFF0B"
		and fmt(d.control_strong_default) == "#FFFFFF8B"
		and fmt(d.control_strong_disabled) == "#FFFFFF3F"
		and fmt(d.layer_default) == "#3A3A3A4C"
		and fmt(d.layer_alt) == "#FFFFFF0D"
		and fmt(d.surface_stroke_default) == "#75757566"
		and fmt(d.surface_stroke_flyout) == "#00000033"
		and fmt(d.smoke_default) == "#0000004D"
		and fmt(d.solid_base) == "#202020FF"
		and fmt(d.solid_tertiary) == "#282828FF"
		and fmt(d.list_view.bg) == "#FFFFFF0D"
		and fmt(d.list_view.border) == "#FFFFFF15"
		and fmt(d.list_view.row_hover) == "#FFFFFF0F"
		and fmt(d.list_view.row_pressed) == "#FFFFFF0A"
		and fmt(d.list_view.pill) == "#60CDFFFF"
		and fmt(d.list_view.pill_disabled) == "#FFFFFF28"
		and fmt(d.tree_view.item_hover) == "#FFFFFF0F"
		and fmt(d.tree_view.item_pressed) == "#FFFFFF0A"
		and fmt(d.tree_view.pill) == "#60CDFFFF"
		and fmt(d.tree_view.disabled_text) == "#FFFFFF5D"
		and fmt(d.data_grid.border) == "#FFFFFF15"
		and fmt(d.data_grid.row_alt_bg) == "#FFFFFF0A"
		and fmt(d.data_grid.cell_focus_border) == "#60CDFFFF"
		and fmt(d.data_grid.editor_bg) == "#1E1E1EB3"
		and fmt(d.data_grid.editor_border) == "#FFFFFF12"
		and fmt(d.data_grid.invalid_border) == "#FF99A4FF"
		and fmt(d.data_grid.invalid_bg) == "#442726FF"
		and fmt(d.overlay.menu.fill) == "#2C2C2CFF"
		and fmt(d.overlay.menu.border) == "#00000033"
		and fmt(d.overlay.menu.separator) == "#FFFFFF15"
		and fmt(d.overlay.menu.button_chevron.hover) == "#FFFFFF87"
		and fmt(d.overlay.flyout.fill) == "#2C2C2CFF"
		and fmt(d.overlay.dialog.smoke) == "#0000004D"
		and fmt(d.overlay.dialog.fill) == "#202020FF"
		and fmt(d.overlay.dialog.content_fill) == "#FFFFFF0D"
		and fmt(d.overlay.dialog.separator) == "#00000019"
		and fmt(d.scroll_view.thumb) == "#FFFFFF8B"
		and fmt(d.scroll_view.thumb_disabled) == "#FFFFFF3F"
		and fmt(d.scroll_view.track) == "#2C2C2CFF"
		and fmt(d.scroll_view.arrow_hover) == "#FFFFFFC5"
		and fmt(d.split_pane.hover) == "#FFFFFF0B"
		and fmt(d.split_pane.dragging) == "#FFFFFF12"
		and fmt(d.split_pane.grip) == "#FFFFFF8B"
		and fmt(d.picker.calendar.fill) == "#1E1E1EB3"
		and fmt(d.picker.nav.rest.text) == "#FFFFFF8B"
		and fmt(d.picker.nav.disabled.text) == "#FFFFFF3F"
		and fmt(d.picker.day.selected_ring) == "#60CDFFFF"
		and fmt(d.picker.day.today_text) == "#000000FF"
		and fmt(d.picker.flyout.fill) == "#2C2C2CFF"
		and fmt(d.picker.flyout.border) == "#00000033"
}

## Consolidated shared tokens and control groups map every one of the 8 distinct GetSysColor HC slots cleanly.
expect {
	distinct = SystemFacts.ContrastPalette.{
		window: SystemFacts.rgb(0x10, 0x11, 0x12),
		window_text: SystemFacts.rgb(0xF1, 0xF2, 0xF3),
		highlight: SystemFacts.rgb(0x21, 0x82, 0xC3),
		highlight_text: SystemFacts.rgb(0x14, 0x25, 0x36),
		button: SystemFacts.rgb(0x20, 0x21, 0x22),
		button_text: SystemFacts.rgb(0xFF, 0xEE, 0x32),
		hotlight: SystemFacts.rgb(0x70, 0xEB, 0xDE),
		gray_text: SystemFacts.rgb(0xA6, 0xA7, 0xA8),
	}
	t = FluentTokens.derive({ ..SystemFacts.default_dark, high_contrast: HighContrast(distinct) })
	t.high_contrast
		and t.control_alt_secondary == distinct.button
		and t.control_alt_tertiary == distinct.button
		and t.control_strong_default == distinct.button
		and t.control_strong_disabled == distinct.button
		and t.layer_default == distinct.window
		and t.layer_alt == distinct.window
		and t.surface_stroke_default == distinct.window_text
		and t.surface_stroke_flyout == distinct.window_text
		and t.smoke_default == distinct.window
		and t.solid_base == distinct.window
		and t.solid_tertiary == distinct.window
		and t.list_view.bg == distinct.window
		and t.list_view.border == distinct.gray_text
		and t.list_view.header_sortable_bg == distinct.button
		and t.list_view.header_sortable_text == distinct.button_text
		and t.list_view.row_selected == distinct.highlight
		and t.list_view.selected_text == distinct.highlight_text
		and t.list_view.pill == distinct.highlight_text
		and t.tree_view.bg == distinct.window
		and t.tree_view.text == distinct.button_text
		and t.tree_view.selected_border == distinct.highlight
		and t.tree_view.selected_hover_border == distinct.button_text
		and t.tree_view.selected_pressed_border == distinct.button
		and t.tree_view.disabled_text == distinct.gray_text
		and t.data_grid.bg == distinct.window
		and t.data_grid.gridline == distinct.gray_text
		and t.data_grid.cell_selected_bg == distinct.highlight
		and t.data_grid.cell_selected_text == distinct.highlight_text
		and t.data_grid.editor_bg == distinct.button
		and t.data_grid.editor_border == distinct.highlight
		and t.data_grid.invalid_border == distinct.window_text
		and t.overlay.menu.fill == distinct.window
		and t.overlay.menu.border == distinct.window_text
		and t.overlay.menu.border_width == 2.0
		and t.overlay.menu.rest.label == distinct.button_text
		and t.overlay.menu.rest.accelerator == distinct.window_text
		and t.overlay.menu.hover.fill == distinct.highlight
		and t.overlay.menu.hover.label == distinct.highlight_text
		and t.overlay.menu.disabled.label == distinct.gray_text
		and t.overlay.flyout.border_width == 2.0
		and t.overlay.tooltip.border_width == 1.0
		and t.overlay.dialog.smoke == FluentTokens.with_alpha(distinct.window, 0xCC)
		and t.overlay.dialog.border_width == 2.0
		and t.scroll_view.thumb == distinct.button_text
		and t.scroll_view.thumb_hover == distinct.highlight
		and t.scroll_view.thumb_disabled == distinct.gray_text
		and t.scroll_view.track == distinct.window
		and t.split_pane.hover == distinct.highlight_text
		and t.split_pane.pressed == distinct.highlight
		and t.split_pane.disabled == distinct.window
		and t.split_pane.grip == distinct.button_text
		and t.picker.calendar.fill == distinct.button
		and t.picker.calendar.border == distinct.button_text
		and t.picker.calendar.text == distinct.hotlight
		and t.picker.day.today_fill == distinct.highlight
		and t.picker.day.today_text == distinct.highlight_text
		and t.picker.day.out_of_scope_text == distinct.hotlight
		and t.picker.day.disabled_text == distinct.gray_text
		and t.picker.flyout.fill == distinct.window
		and t.picker.flyout.border == distinct.window_text
		and t.picker.command.hover.fill == distinct.highlight_text
}

## Badges use soft light tints with dark semantic ink in Light Mode and muted dark fills with bright ink in Dark Mode,
## inactive tabs use muted secondary text, and custom iris accents stay rich with white button text in Dark Mode.
expect {
	iris_accent = SystemFacts.rgb(0x5B, 0x4A, 0xE0)
	indigo_accent = SystemFacts.rgb(0x4F, 0x46, 0xE5)
	light = FluentTokens.derive({ ..SystemFacts.default_light, accent: iris_accent })
	dark = FluentTokens.derive({ ..SystemFacts.default_dark, accent: iris_accent })
	dark_indigo = FluentTokens.derive({ ..SystemFacts.default_dark, accent: indigo_accent })
	iris_pal = FluentTokens.derive_accent_palette(iris_accent)

	light_tones = [
		light.badge.accent,
		light.badge.primary,
		light.badge.secondary,
		light.badge.positive,
		light.badge.warning,
		light.badge.critical,
	]
	dark_tones = [
		dark.badge.accent,
		dark.badge.primary,
		dark.badge.secondary,
		dark.badge.positive,
		dark.badge.warning,
		dark.badge.critical,
	]

	light_polarity_ok = light_tones.all(
		|b| {
			bg = FluentTokens.blend_over(b.fill, light.window)
			fg = FluentTokens.blend_over(b.text, bg)
			FluentTokens.luminance(bg) > 0.70
				and FluentTokens.luminance(fg) < 0.25
				and FluentTokens.contrast_on(b.text, bg) >= 4.5
		},
	)
	dark_polarity_ok = dark_tones.all(
		|b| {
			bg = FluentTokens.blend_over(b.fill, dark.window)
			fg = FluentTokens.blend_over(b.text, bg)
			FluentTokens.luminance(bg) < 0.12
				and FluentTokens.luminance(fg) > 0.35
				and FluentTokens.contrast_on(b.text, bg) >= 4.5
		},
	)
	tabs_ok = light.tab.text == light.text_secondary
		and light.tab.selected_text == light.text_primary
		and dark.tab.text == dark.text_secondary
		and dark.tab.selected_text == dark.text_primary
		and dark.tab.text != dark.tab.selected_text
	dark_iris_ok = dark.accent_fill == iris_pal.light2
		and dark.choice_list.pill == iris_pal.light2
		and dark.button.accent.rest.fill == iris_pal.light2
		and FluentTokens.luminance(dark.accent_fill) < 0.18
		and dark.button.accent.rest.text == SystemFacts.rgb(255, 255, 255)
		and FluentTokens.contrast_on(dark.button.accent.rest.text, dark.button.accent.rest.fill) >= 4.5
		and FluentTokens.contrast_on(dark.accent_fill, dark.window) >= 3.0
		and FluentTokens.luminance(dark_indigo.accent_fill) < 0.18
		and dark_indigo.button.accent.rest.text == SystemFacts.rgb(255, 255, 255)
		and FluentTokens.contrast_on(dark_indigo.button.accent.rest.text, dark_indigo.button.accent.rest.fill) >= 4.5
		and FluentTokens.contrast_on(dark_indigo.accent_fill, dark_indigo.window) >= 3.0

	light_polarity_ok and dark_polarity_ok and tabs_ok and dark_iris_ok
}

## Pre-baked fast path in `FluentTokens.derive` matches `derive_uncached` across Light/Dark, reduced motion, DPI scales, and Segoe font aliases.
expect {
	cases = [
		SystemFacts.default_light,
		SystemFacts.default_dark,
		{ ..SystemFacts.default_light, dpi_scale: 1.5, ui_font: "Segoe UI Variable" },
		{ ..SystemFacts.default_dark, dpi_scale: 2.0, reduced_motion: Bool.True },
		{ ..SystemFacts.default_light, reduced_motion: Bool.True },
		{ ..SystemFacts.default_light, accent: SystemFacts.rgb(0x63, 0x5B, 0xFF) },
	]
	cases.all(|facts| FluentTokens.derive(facts) == derive_uncached(facts))
		and FluentTokens.default_light == derive_uncached(SystemFacts.default_light)
		and FluentTokens.default_dark == derive_uncached(SystemFacts.default_dark)
}

## 0.4.0 density metrics, grid/dnd/scrollbar, chart chrome, and map tokens match host/src/scene/tokens.rs byte-for-byte.
expect {
	c = FluentTokens.density_metrics(Compact)
	s = FluentTokens.density_metrics(Standard)
	f = FluentTokens.density_metrics(Comfortable)
	l = FluentTokens.default_light
	d = FluentTokens.default_dark
	fmt = FluentTokens.format_rgba

	aquatic = SystemFacts.ContrastPalette.{
		window: SystemFacts.rgb(0x20, 0x20, 0x20),
		window_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
		highlight: SystemFacts.rgb(0x8E, 0xE3, 0xF0),
		highlight_text: SystemFacts.rgb(0x26, 0x3B, 0x50),
		button: SystemFacts.rgb(0x20, 0x20, 0x20),
		button_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
		hotlight: SystemFacts.rgb(0x75, 0xE9, 0xFC),
		gray_text: SystemFacts.rgb(0xA6, 0xA6, 0xA6),
	}
	hc = FluentTokens.derive({ ..SystemFacts.default_dark, high_contrast: HighContrast(aquatic) })

	density_ok =
		c.size_control_h == 24.0
			and s.size_control_h == 32.0
			and f.size_control_h == 38.0
			and c.size_row_h == 28.0
			and s.size_row_h == 32.0
			and f.size_row_h == 40.0
			and c.space_pad_x == 8.0
			and c.space_pad_y == 3.0
			and s.space_pad_x == 12.0
			and s.space_pad_y == 5.0
			and f.space_pad_x == 16.0
			and f.space_pad_y == 8.0
			and c.text_body_size == 13.0
			and s.text_body_size == 14.0
			and f.text_body_size == 14.0
			and c.text_body_lh == 18.0
			and s.text_body_lh == 20.0
			and f.text_body_lh == 22.0

	grid_ok =
		fmt(l.grid_scene.bg) == "#FFFFFFB3"
			and fmt(l.grid_scene.header_bg) == "#FFFFFF00"
			and fmt(l.grid_scene.cell_selected) == "#005FB81F"
			and fmt(l.grid_scene.sticky_shadow) == "#00000018"
			and fmt(d.grid_scene.header_bg) == "#2D2D2DFF"
			and fmt(d.grid_scene.cell_selected) == "#60CDFF2E"
			and fmt(d.grid_scene.sticky_shadow) == "#00000040"
			and fmt(l.dnd.target_fill) == "#005FB81A"
			and fmt(d.dnd.target_fill) == "#60CDFF29"
			and fmt(l.scrollbar.thumb_hover) == "#00000099"
			and fmt(d.scrollbar.thumb_hover) == "#FFFFFFB3"
			and hc.grid_scene.bg == aquatic.window
			and hc.grid_scene.cell_selected == aquatic.highlight

	viz_ok =
		fmt(l.data_viz.paper) == "#FFFFFF00"
			and fmt(l.data_viz.gridline) == "#00000014"
			and fmt(l.data_viz.axis) == "#00000038"
			and fmt(l.data_viz.crosshair) == "#0000004D"
			and fmt(l.data_viz.brush_fill) == "#005FB82E"
			and fmt(d.data_viz.gridline) == "#FFFFFF14"
			and fmt(d.data_viz.axis) == "#FFFFFF38"
			and fmt(d.data_viz.crosshair) == "#FFFFFF59"
			and fmt(d.data_viz.brush_fill) == "#60CDFF38"
			and hc.data_viz.paper == aquatic.window
			and hc.data_viz.gridline == aquatic.gray_text
			and hc.data_viz.brush_fill == FluentTokens.with_alpha(aquatic.highlight, 0x40)

	map_ok =
		fmt(l.map.water) == "#F4F7FBFF"
			and fmt(l.map.land) == "#E8EDF5FF"
			and fmt(l.map.land_stroke) == "#B4C0D2FF"
			and fmt(l.map.separator) == "#F8F9FBB3"
			and fmt(l.map.label) == "#1E293BFF"
			and fmt(l.map.label_halo) == "#F8F9FBE6"
			and fmt(l.map.selection) == "#005FB8FF"
			and fmt(l.map.scalebar_bg) == "#FFFFFFCC"
			and fmt(l.map.scalebar_ink) == "#1E293BFF"
			and fmt(d.map.water) == "#141923FF"
			and fmt(d.map.land) == "#232A38FF"
			and fmt(d.map.land_stroke) == "#465368FF"
			and fmt(d.map.separator) == "#181A1FB3"
			and fmt(d.map.label) == "#E2E8F0FF"
			and fmt(d.map.label_halo) == "#181A1FE6"
			and fmt(d.map.selection) == "#60CDFFFF"
			and fmt(d.map.scalebar_bg) == "#1E2430CC"
			and fmt(d.map.scalebar_ink) == "#E2E8F0FF"
			and hc.map.water == aquatic.window
			and hc.map.land == aquatic.button
			and hc.map.selection == aquatic.highlight

	density_ok and grid_ok and viz_ok and map_ok
}
