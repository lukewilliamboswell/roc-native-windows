import SystemFacts

## Pure Fluent 2 design token derivation from reactive [SystemFacts],
## implementing sRGB luminance, WCAG 2.1 contrast ratio enforcement, alpha
## blending, typography optical-size presets, and High Contrast overrides.
FluentTokens := [].{

	## Straight-alpha sRGB color (`#RRGGBBAA` on the wire).
	Rgba : SystemFacts.Rgba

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

	## DirectWrite optical typography preset.
	TextStyle : {
		font_family : Str,
		font_size : F32,
		font_weight : U16,
	}

	## Fluent 2 optical typography ramp.
	Typography : {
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

	## Resolved InfoBar tokens across all four Fluent severities.
	InfoBarTokens : {
		informational : InfoBarSeverityTokens,
		success : InfoBarSeverityTokens,
		warning : InfoBarSeverityTokens,
		error : InfoBarSeverityTokens,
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

	## Resolved Fluent 2 slider and histogram tokens.
	SliderTokens : {
		track : Rgba,
		active : Rgba,
		thumb_outer : Rgba,
		thumb_inner : Rgba,
		thumb_border : Rgba,
		histogram_active : Rgba,
		histogram_muted : Rgba,
		disabled_track : Rgba,
		disabled_active : Rgba,
		disabled_thumb : Rgba,
	}

	## Resolved Fluent 2 expander card tokens.
	ExpanderTokens : {
		fill : Rgba,
		hover : Rgba,
		pressed : Rgba,
		border : Rgba,
		divider : Rgba,
		title : Rgba,
		subtitle : Rgba,
		chevron : Rgba,
		disabled_text : Rgba,
	}

	## Resolved Fluent 2 hyperlink tokens.
	LinkTokens : {
		text : Rgba,
		hover : Rgba,
		pressed : Rgba,
		disabled : Rgba,
		hover_fill : Rgba,
		pressed_fill : Rgba,
	}

	## Resolved Fluent 2 progress bar tokens.
	ProgressTokens : {
		track : Rgba,
		accent : Rgba,
		primary : Rgba,
		secondary : Rgba,
		positive : Rgba,
		warning : Rgba,
		critical : Rgba,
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
		text_disabled : Rgba,
		accent_fill : Rgba,
		accent_text : Rgba,
		focus_outer : Rgba,
		focus_inner : Rgba,
		info_bar : InfoBarTokens,
		button : ButtonTokens,
		field : FieldTokens,
		slider : SliderTokens,
		expander : ExpanderTokens,
		link : LinkTokens,
		progress : ProgressTokens,
		typography : Typography,
	}

	## Derive the full Fluent 2 token set from a [SystemFacts] snapshot.
	derive : SystemFacts -> Tokens
	derive = |facts| {
		typography = derive_typography(facts.ui_font)
		match facts.high_contrast {
			HighContrast(hc) => derive_high_contrast(hc, facts.reduced_motion, typography)
			Off => derive_standard(facts.scheme == Dark, facts.accent, facts.reduced_motion, typography)
		}
	}

	## Convenience default Light Fluent 2 tokens.
	default_light : Tokens
	default_light = derive(SystemFacts.default_light)

	## Convenience default Dark Fluent 2 tokens.
	default_dark : Tokens
	default_dark = derive(SystemFacts.default_dark)
}

white : SystemFacts.Rgba
white = SystemFacts.rgb(255, 255, 255)

black : SystemFacts.Rgba
black = SystemFacts.rgb(0, 0, 0)

transparent : SystemFacts.Rgba
transparent = SystemFacts.rgba(0, 0, 0, 0)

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
	is_segoe = ui_font == "Segoe UI Variable Text"
	small_family = if (is_segoe) "Segoe UI Variable Small" else ui_font
	display_family = if (is_segoe) "Segoe UI Variable Display" else ui_font
	{
		caption: { font_family: small_family, font_size: 12.0, font_weight: 400 },
		body: { font_family: ui_font, font_size: 14.0, font_weight: 400 },
		body_strong: { font_family: ui_font, font_size: 14.0, font_weight: 600 },
		subtitle: { font_family: display_family, font_size: 20.0, font_weight: 600 },
		title: { font_family: display_family, font_size: 28.0, font_weight: 600 },
	}
}

button_text_across : SystemFacts.Rgba, SystemFacts.Rgba, SystemFacts.Rgba, SystemFacts.Rgba -> SystemFacts.Rgba
button_text_across = |preferred, f0, f1, f2| {
	candidate = FluentTokens.readable(preferred, preferred, f0, 4.5)
	if FluentTokens.contrast_ratio(candidate, f0) >= 4.5 and FluentTokens.contrast_ratio(candidate, f1) >= 4.5 and FluentTokens.contrast_ratio(candidate, f2) >= 4.5 {
		candidate
	} else if FluentTokens.contrast_ratio(black, f0) >= 4.5 and FluentTokens.contrast_ratio(black, f1) >= 4.5 and FluentTokens.contrast_ratio(black, f2) >= 4.5 {
		black
	} else if FluentTokens.contrast_ratio(white, f0) >= 4.5 and FluentTokens.contrast_ratio(white, f1) >= 4.5 and FluentTokens.contrast_ratio(white, f2) >= 4.5 {
		white
	} else {
		FluentTokens.ink(f0)
	}
}

accent_state_fill : SystemFacts.Rgba, SystemFacts.Rgba, SystemFacts.Rgba, U8 -> SystemFacts.Rgba
accent_state_fill = |fill, background, text, max_percent| {
	var $pct = max_percent
	while $pct > 0 {
		candidate = FluentTokens.mix(fill, background, $pct)
		if FluentTokens.contrast_ratio(text, candidate) >= 4.5 {
			return candidate
		}
		$pct = if ($pct >= 2) $pct - 2 else 0
	}
	fill
}

derive_high_contrast : SystemFacts.ContrastPalette, Bool, FluentTokens.Typography -> FluentTokens.Tokens
derive_high_contrast = |hc, reduced_motion, typography| {
	accent_ink = FluentTokens.ink(hc.accent)
	hc_info : FluentTokens.InfoBarSeverityTokens
	hc_info = {
		fill: hc.window,
		border: hc.border,
		icon_bg: hc.text,
		icon_fg: hc.window,
		title: hc.text,
		message: hc.text,
	}
	disabled_btn : FluentTokens.ButtonStateTokens
	disabled_btn = {
		fill: hc.window,
		border: hc.disabled,
		bottom_border: hc.disabled,
		text: hc.disabled,
	}
	std_btn : FluentTokens.ButtonVariantTokens
	std_btn = {
		rest: { fill: hc.surface, border: hc.border, bottom_border: hc.border, text: hc.text },
		hover: { fill: hc.accent, border: hc.border, bottom_border: hc.border, text: accent_ink },
		pressed: { fill: hc.accent, border: hc.text, bottom_border: hc.text, text: accent_ink },
		disabled: disabled_btn,
	}
	acc_btn : FluentTokens.ButtonVariantTokens
	acc_btn = {
		rest: { fill: hc.accent, border: hc.border, bottom_border: hc.border, text: accent_ink },
		hover: { fill: hc.surface, border: hc.accent, bottom_border: hc.accent, text: hc.text },
		pressed: { fill: hc.accent, border: hc.text, bottom_border: hc.text, text: accent_ink },
		disabled: disabled_btn,
	}
	subtle_btn : FluentTokens.ButtonVariantTokens
	subtle_btn = {
		rest: { fill: hc.window, border: hc.border, bottom_border: hc.border, text: hc.text },
		hover: { fill: hc.accent, border: hc.border, bottom_border: hc.border, text: accent_ink },
		pressed: { fill: hc.accent, border: hc.text, bottom_border: hc.text, text: accent_ink },
		disabled: disabled_btn,
	}
	field_rest : FluentTokens.FieldStateTokens
	field_rest = {
		fill: hc.surface,
		border: hc.border,
		bottom_border: hc.border,
		text: hc.text,
		placeholder: hc.disabled,
		selection: hc.accent,
		caret: hc.text,
	}
	field_focused : FluentTokens.FieldStateTokens
	field_focused = {
		fill: hc.surface,
		border: hc.accent,
		bottom_border: hc.accent,
		text: hc.text,
		placeholder: hc.disabled,
		selection: hc.accent,
		caret: hc.text,
	}
	field_disabled : FluentTokens.FieldStateTokens
	field_disabled = {
		fill: hc.window,
		border: hc.disabled,
		bottom_border: hc.disabled,
		text: hc.disabled,
		placeholder: hc.disabled,
		selection: hc.disabled,
		caret: hc.disabled,
	}
	{
		dark: FluentTokens.luminance(hc.window) < 0.2,
		high_contrast: Bool.True,
		reduced_motion,
		window: hc.window,
		card: hc.surface,
		card_alt: hc.window,
		stroke: hc.border,
		stroke_strong: hc.border,
		divider: hc.border,
		text_primary: hc.text,
		text_secondary: hc.text,
		text_disabled: hc.disabled,
		accent_fill: hc.accent,
		accent_text: hc.accent,
		focus_outer: hc.text,
		focus_inner: hc.window,
		info_bar: {
			informational: hc_info,
			success: hc_info,
			warning: hc_info,
			error: hc_info,
		},
		button: {
			standard: std_btn,
			accent: acc_btn,
			subtle: subtle_btn,
			critical: acc_btn,
		},
		field: {
			rest: field_rest,
			hover: field_focused,
			focused: field_focused,
			error: field_focused,
			disabled: field_disabled,
			label_text: hc.text,
			error_text: hc.text,
		},
		slider: {
			track: hc.text,
			active: hc.accent,
			thumb_outer: hc.window,
			thumb_inner: hc.accent,
			thumb_border: hc.border,
			histogram_active: hc.accent,
			histogram_muted: hc.disabled,
			disabled_track: hc.disabled,
			disabled_active: hc.disabled,
			disabled_thumb: hc.disabled,
		},
		expander: {
			fill: hc.surface,
			hover: hc.accent,
			pressed: hc.accent,
			border: hc.border,
			divider: hc.border,
			title: hc.text,
			subtitle: hc.text,
			chevron: hc.text,
			disabled_text: hc.disabled,
		},
		link: {
			text: hc.accent,
			hover: hc.accent,
			pressed: hc.accent,
			disabled: hc.disabled,
			hover_fill: hc.surface,
			pressed_fill: hc.surface,
		},
		progress: {
			track: hc.border,
			accent: hc.accent,
			primary: hc.text,
			secondary: hc.text,
			positive: hc.accent,
			warning: hc.accent,
			critical: hc.accent,
		},
		typography,
	}
}

derive_standard : Bool, SystemFacts.Rgba, Bool, FluentTokens.Typography -> FluentTokens.Tokens
derive_standard = |dark, accent, reduced_motion, typography| {
	window = if (dark) SystemFacts.rgb(0x20, 0x20, 0x20) else SystemFacts.rgb(0xF3, 0xF3, 0xF3)
	card = if (dark) SystemFacts.rgb(0x2B, 0x2B, 0x2B) else white
	card_alt = if (dark) FluentTokens.mix(card, white, 6) else SystemFacts.rgb(0xFB, 0xFB, 0xFB)
	text_primary = if (dark) white else SystemFacts.rgb(0x1A, 0x1A, 0x1A)
	text_secondary = FluentTokens.readable(FluentTokens.mix(text_primary, window, 34), text_primary, window, 4.5)
	text_disabled = FluentTokens.mix(text_primary, window, if (dark) 55 else 58)
	stroke = if (dark) FluentTokens.mix(card, white, 10) else FluentTokens.mix(card, black, 12)
	stroke_strong = if (dark) FluentTokens.mix(card, white, 20) else FluentTokens.mix(card, black, 22)
	divider = if (dark) FluentTokens.mix(window, white, 10) else FluentTokens.mix(window, black, 12)
	accent_fill = FluentTokens.readable(accent, text_primary, window, 3.0)
	accent_text = FluentTokens.readable(accent, text_primary, window, 4.5)
	focus_outer = if (dark) white else black
	focus_inner = if (dark) black else white

	# Semantic hues
	positive_base = if (dark) SystemFacts.rgb(0x6C, 0xCB, 0x5F) else SystemFacts.rgb(0x0F, 0x7B, 0x0F)
	warning_base = if (dark) SystemFacts.rgb(0xFC, 0xE1, 0x00) else SystemFacts.rgb(0x9D, 0x5D, 0x00)
	critical_base = if (dark) SystemFacts.rgb(0xFF, 0x99, 0xA4) else SystemFacts.rgb(0xC4, 0x2B, 0x1C)
	critical_fill_base = if (dark) SystemFacts.rgb(0xE0, 0x43, 0x43) else SystemFacts.rgb(0xC4, 0x2B, 0x1C)

	# InfoBar severity tokens
	make_info = |fill, icon_bg| {
		border = FluentTokens.mix(fill, text_primary, if (dark) 16 else 14)
		title = FluentTokens.readable(text_primary, text_primary, fill, 4.5)
		message = FluentTokens.readable(FluentTokens.mix(text_primary, fill, 22), text_primary, fill, 4.5)
		{ fill, border, icon_bg, icon_fg: FluentTokens.ink(icon_bg), title, message }
	}
	info_fill = if (dark) FluentTokens.mix(card, white, 4) else FluentTokens.mix(window, accent_fill, 8)
	info_bar : FluentTokens.InfoBarTokens
	info_bar = {
		informational: make_info(info_fill, FluentTokens.readable(accent, text_primary, info_fill, 3.0)),
		success: make_info(
			if (dark) SystemFacts.rgb(0x1C, 0x3B, 0x1E) else SystemFacts.rgb(0xDF, 0xF6, 0xDD),
			positive_base,
		),
		warning: make_info(
			if (dark) SystemFacts.rgb(0x43, 0x35, 0x19) else SystemFacts.rgb(0xFF, 0xF4, 0xCE),
			warning_base,
		),
		error: make_info(
			if (dark) SystemFacts.rgb(0x44, 0x27, 0x26) else SystemFacts.rgb(0xFD, 0xE7, 0xE9),
			critical_base,
		),
	}

	# Button tokens
	disabled_btn : FluentTokens.ButtonStateTokens
	disabled_btn = {
		fill: FluentTokens.mix(window, text_primary, 5),
		border: FluentTokens.mix(window, text_primary, 16),
		bottom_border: FluentTokens.mix(window, text_primary, 16),
		text: FluentTokens.mix(text_primary, window, 58),
	}
	std_rest_fill = if (dark) FluentTokens.mix(window, white, 7) else FluentTokens.mix(window, white, 70)
	std_hover_fill = if (dark) FluentTokens.mix(window, white, 11) else FluentTokens.mix(std_rest_fill, text_primary, 4)
	std_press_fill = if (dark) FluentTokens.mix(window, white, 4) else FluentTokens.mix(std_rest_fill, text_primary, 8)
	std_border = if (dark) FluentTokens.mix(window, white, 14) else FluentTokens.mix(window, text_primary, 14)
	std_bottom = if (dark) std_border else FluentTokens.mix(window, text_primary, 22)
	std_text = button_text_across(text_primary, std_rest_fill, std_hover_fill, std_press_fill)

	acc_text = FluentTokens.ink(accent_fill)
	acc_hover_fill = accent_state_fill(accent_fill, window, acc_text, 10)
	acc_press_fill = accent_state_fill(accent_fill, window, acc_text, 20)

	subtle_hover_fill = FluentTokens.mix(window, text_primary, 6)
	subtle_press_fill = FluentTokens.mix(window, text_primary, 11)
	subtle_text = button_text_across(text_primary, window, subtle_hover_fill, subtle_press_fill)

	crit_fill = FluentTokens.readable(critical_fill_base, text_primary, window, 3.0)
	crit_text = FluentTokens.ink(crit_fill)
	crit_hover_fill = accent_state_fill(crit_fill, window, crit_text, 10)
	crit_press_fill = accent_state_fill(crit_fill, window, crit_text, 20)

	button : FluentTokens.ButtonTokens
	button = {
		standard: {
			rest: { fill: std_rest_fill, border: std_border, bottom_border: std_bottom, text: std_text },
			hover: { fill: std_hover_fill, border: std_border, bottom_border: std_bottom, text: std_text },
			pressed: { fill: std_press_fill, border: std_border, bottom_border: std_border, text: std_text },
			disabled: disabled_btn,
		},
		accent: {
			rest: { fill: accent_fill, border: transparent, bottom_border: transparent, text: acc_text },
			hover: { fill: acc_hover_fill, border: transparent, bottom_border: transparent, text: acc_text },
			pressed: { fill: acc_press_fill, border: transparent, bottom_border: transparent, text: acc_text },
			disabled: disabled_btn,
		},
		subtle: {
			rest: { fill: transparent, border: transparent, bottom_border: transparent, text: subtle_text },
			hover: { fill: subtle_hover_fill, border: transparent, bottom_border: transparent, text: subtle_text },
			pressed: { fill: subtle_press_fill, border: transparent, bottom_border: transparent, text: subtle_text },
			disabled: { fill: transparent, border: transparent, bottom_border: transparent, text: text_disabled },
		},
		critical: {
			rest: { fill: crit_fill, border: transparent, bottom_border: transparent, text: crit_text },
			hover: { fill: crit_hover_fill, border: transparent, bottom_border: transparent, text: crit_text },
			pressed: { fill: crit_press_fill, border: transparent, bottom_border: transparent, text: crit_text },
			disabled: disabled_btn,
		},
	}

	# Field tokens
	field_fill = if (dark) card else white
	field_hover_fill = if (dark) FluentTokens.mix(field_fill, white, 6) else FluentTokens.mix(field_fill, text_primary, 3)
	field_focus_fill = if (dark) SystemFacts.rgb(0x1E, 0x1E, 0x1E) else white
	field_border = FluentTokens.mix(field_fill, text_primary, if (dark) 16 else 18)
	field_border_hover = FluentTokens.mix(field_fill, text_primary, if (dark) 28 else 30)
	field_bottom = FluentTokens.mix(field_fill, text_primary, if (dark) 44 else 46)
	field_accent = FluentTokens.readable(accent, text_primary, field_focus_fill, 3.0)
	field_critical = FluentTokens.readable(critical_base, text_primary, field_fill, 4.5)
	field_text = FluentTokens.readable(text_primary, text_primary, field_fill, 4.5)
	field_placeholder = FluentTokens.readable(FluentTokens.mix(text_primary, field_fill, 34), text_primary, field_fill, 4.5)
	field_selection = FluentTokens.with_alpha(field_accent, 96)
	field_disabled_fill = FluentTokens.mix(window, text_primary, 4)

	field : FluentTokens.FieldTokens
	field = {
		rest: {
			fill: field_fill,
			border: field_border,
			bottom_border: field_bottom,
			text: field_text,
			placeholder: field_placeholder,
			selection: field_selection,
			caret: field_text,
		},
		hover: {
			fill: field_hover_fill,
			border: field_border_hover,
			bottom_border: field_bottom,
			text: field_text,
			placeholder: field_placeholder,
			selection: field_selection,
			caret: field_text,
		},
		focused: {
			fill: field_focus_fill,
			border: field_border,
			bottom_border: field_accent,
			text: FluentTokens.readable(text_primary, text_primary, field_focus_fill, 4.5),
			placeholder: field_placeholder,
			selection: field_selection,
			caret: field_text,
		},
		error: {
			fill: field_fill,
			border: field_critical,
			bottom_border: field_critical,
			text: field_text,
			placeholder: field_placeholder,
			selection: field_selection,
			caret: field_text,
		},
		disabled: {
			fill: field_disabled_fill,
			border: FluentTokens.mix(window, text_primary, 12),
			bottom_border: FluentTokens.mix(window, text_primary, 12),
			text: text_disabled,
			placeholder: text_disabled,
			selection: field_selection,
			caret: text_disabled,
		},
		label_text: text_primary,
		error_text: FluentTokens.readable(critical_base, text_primary, window, 4.5),
	}

	# Slider tokens
	slider_track = FluentTokens.readable(FluentTokens.mix(window, text_primary, 40), text_primary, window, 3.0)
	slider_thumb_outer = if (dark) FluentTokens.mix(window, white, 18) else white
	slider_thumb_border = if (dark) FluentTokens.mix(slider_thumb_outer, white, 18) else FluentTokens.mix(window, text_primary, 26)
	slider : FluentTokens.SliderTokens
	slider = {
		track: slider_track,
		active: accent_fill,
		thumb_outer: slider_thumb_outer,
		thumb_inner: accent_fill,
		thumb_border: slider_thumb_border,
		histogram_active: FluentTokens.mix(window, accent_fill, if (dark) 78 else 72),
		histogram_muted: FluentTokens.mix(window, text_primary, if (dark) 20 else 16),
		disabled_track: FluentTokens.mix(slider_track, window, 48),
		disabled_active: FluentTokens.mix(accent_fill, window, 52),
		disabled_thumb: FluentTokens.mix(slider_track, window, 40),
	}

	# Expander tokens
	exp_fill = card
	exp_hover = if (dark) FluentTokens.mix(exp_fill, white, 6) else FluentTokens.mix(exp_fill, text_primary, 4)
	exp_press = if (dark) FluentTokens.mix(exp_fill, white, 3) else FluentTokens.mix(exp_fill, text_primary, 8)
	exp_title = FluentTokens.readable(text_primary, text_primary, exp_fill, 4.5)
	exp_sub = FluentTokens.readable(FluentTokens.mix(text_primary, exp_fill, 34), text_primary, exp_fill, 4.5)
	expander : FluentTokens.ExpanderTokens
	expander = {
		fill: exp_fill,
		hover: exp_hover,
		pressed: exp_press,
		border: stroke,
		divider: stroke,
		title: exp_title,
		subtitle: exp_sub,
		chevron: exp_title,
		disabled_text: FluentTokens.mix(text_primary, exp_fill, 55),
	}

	# Link tokens
	link_rest = accent_text
	link_hover = FluentTokens.readable(FluentTokens.mix(link_rest, text_primary, 18), text_primary, window, 4.5)
	link_pressed = FluentTokens.readable(FluentTokens.mix(link_rest, window, 18), text_primary, window, 4.5)
	link : FluentTokens.LinkTokens
	link = {
		text: link_rest,
		hover: link_hover,
		pressed: link_pressed,
		disabled: text_disabled,
		hover_fill: subtle_hover_fill,
		pressed_fill: subtle_press_fill,
	}

	# Progress bar tokens
	progress : FluentTokens.ProgressTokens
	progress = {
		track: slider_track,
		accent: accent_fill,
		primary: text_primary,
		secondary: FluentTokens.readable(FluentTokens.mix(text_primary, window, 34), text_primary, window, 3.0),
		positive: FluentTokens.readable(positive_base, text_primary, window, 3.0),
		warning: FluentTokens.readable(warning_base, text_primary, window, 3.0),
		critical: FluentTokens.readable(critical_fill_base, text_primary, window, 3.0),
	}

	{
		dark,
		high_contrast: Bool.False,
		reduced_motion,
		window,
		card,
		card_alt,
		stroke,
		stroke_strong,
		divider,
		text_primary,
		text_secondary,
		text_disabled,
		accent_fill,
		accent_text,
		focus_outer,
		focus_inner,
		info_bar,
		button,
		field,
		slider,
		expander,
		link,
		progress,
		typography,
	}
}

## Hex formatting produces uppercase #RRGGBBAA strings.
expect FluentTokens.format_rgba(FluentTokens.rgb(0, 103, 192)) == "#0067C0FF"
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

## Light and Dark derived tokens satisfy WCAG AA contrast invariants for text (>= 4.5:1) and controls (>= 3.0:1).
expect {
	check_tokens = |t| {
		primary_ok = FluentTokens.contrast_ratio(t.text_primary, t.window) >= 4.5
		secondary_ok = FluentTokens.contrast_ratio(t.text_secondary, t.window) >= 4.5
		accent_text_ok = FluentTokens.contrast_ratio(t.accent_text, t.window) >= 4.5
		accent_fill_ok = FluentTokens.contrast_ratio(t.accent_fill, t.window) >= 3.0
		slider_track_ok = FluentTokens.contrast_ratio(t.slider.track, t.window) >= 3.0
		slider_active_ok = FluentTokens.contrast_ratio(t.slider.active, t.window) >= 3.0

		btn_std_ok =
			FluentTokens.contrast_ratio(t.button.standard.rest.text, t.button.standard.rest.fill) >= 4.5
				and FluentTokens.contrast_ratio(t.button.standard.hover.text, t.button.standard.hover.fill) >= 4.5
				and FluentTokens.contrast_ratio(t.button.standard.pressed.text, t.button.standard.pressed.fill) >= 4.5
		btn_acc_ok =
			FluentTokens.contrast_ratio(t.button.accent.rest.text, t.button.accent.rest.fill) >= 4.5
				and FluentTokens.contrast_ratio(t.button.accent.hover.text, t.button.accent.hover.fill) >= 4.5
				and FluentTokens.contrast_ratio(t.button.accent.pressed.text, t.button.accent.pressed.fill) >= 4.5
		btn_crit_ok =
			FluentTokens.contrast_ratio(t.button.critical.rest.text, t.button.critical.rest.fill) >= 4.5
				and FluentTokens.contrast_ratio(t.button.critical.hover.text, t.button.critical.hover.fill) >= 4.5
				and FluentTokens.contrast_ratio(t.button.critical.pressed.text, t.button.critical.pressed.fill) >= 4.5

		info_ok =
			[t.info_bar.informational, t.info_bar.success, t.info_bar.warning, t.info_bar.error].all(
				|ib|
					FluentTokens.contrast_ratio(ib.title, ib.fill) >= 4.5
						and FluentTokens.contrast_ratio(ib.message, ib.fill) >= 4.5
						and FluentTokens.contrast_ratio(ib.icon_fg, ib.icon_bg) >= 4.5,
			)

		field_ok =
			FluentTokens.contrast_ratio(t.field.rest.text, t.field.rest.fill) >= 4.5
				and FluentTokens.contrast_ratio(t.field.focused.text, t.field.focused.fill) >= 4.5
				and FluentTokens.contrast_ratio(t.field.error_text, t.window) >= 4.5

		link_ok =
			FluentTokens.contrast_ratio(t.link.text, t.window) >= 4.5
				and FluentTokens.contrast_ratio(t.link.hover, t.window) >= 4.5
				and FluentTokens.contrast_ratio(t.link.pressed, t.window) >= 4.5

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
	}

	light = FluentTokens.default_light
	dark = FluentTokens.default_dark
	# Also verify adversarial low-contrast custom accents still get lifted to pass WCAG!
	pale_accent_light = FluentTokens.derive({ ..SystemFacts.default_light, accent: SystemFacts.rgb(245, 245, 245) })
	dark_accent_dark = FluentTokens.derive({ ..SystemFacts.default_dark, accent: SystemFacts.rgb(30, 30, 30) })

	!light.dark
		and dark.dark
		and check_tokens(light)
		and check_tokens(dark)
		and check_tokens(pale_accent_light)
		and check_tokens(dark_accent_dark)
}

## High Contrast overrides every surface, text, border, and severity token with the paired system palette.
expect {
	hc = SystemFacts.ContrastPalette.{
		window: SystemFacts.rgb(0, 0, 0),
		surface: SystemFacts.rgb(16, 16, 16),
		text: SystemFacts.rgb(255, 255, 255),
		accent: SystemFacts.rgb(0x1A, 0xEB, 0xFF),
		disabled: SystemFacts.rgb(0x3F, 0xF2, 0x3F),
		border: SystemFacts.rgb(255, 255, 0),
	}
	t = FluentTokens.derive({ ..SystemFacts.default_light, high_contrast: HighContrast(hc) })
	t.high_contrast
		and t.window == hc.window
		and t.card == hc.surface
		and t.text_primary == hc.text
		and t.text_disabled == hc.disabled
		and t.stroke == hc.border
		and t.accent_fill == hc.accent
		and t.info_bar.error.fill == hc.window
		and t.info_bar.error.border == hc.border
		and t.info_bar.error.title == hc.text
		and t.button.standard.rest.border == hc.border
		and t.field.focused.bottom_border == hc.accent
		and t.slider.active == hc.accent
		and t.slider.disabled_track == hc.disabled
}

## Typography presets use DirectWrite's split Segoe UI Variable optical families by default, and respect custom fonts.
expect {
	segoe = FluentTokens.default_light.typography
	custom = FluentTokens.derive({ ..SystemFacts.default_light, ui_font: "Inter" }).typography
	segoe.caption.font_family == "Segoe UI Variable Small"
		and segoe.body.font_family == "Segoe UI Variable Text"
		and segoe.body_strong.font_family == "Segoe UI Variable Text"
		and segoe.body_strong.font_weight == 600
		and segoe.subtitle.font_family == "Segoe UI Variable Display"
		and segoe.title.font_family == "Segoe UI Variable Display"
		and custom.caption.font_family == "Inter"
		and custom.body.font_family == "Inter"
		and custom.title.font_family == "Inter"
}
