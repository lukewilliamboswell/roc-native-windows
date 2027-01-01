import Clock
import Effect
import FluentControls
import FluentOverlays
import IconInternal
import Primitive
import Program
import Signals exposing [Elem, HandlerOf, Signal]

## Platform-private searchable lookup & multi-select token controls:
## `LookupOption`, local prefix/substring/fuzzy matcher, `Signals.watch_latest`
## debounced async lookup, `auto_suggest_box`, `searchable_combo_box`, and
## `tag_picker` with inline chips, Backspace removal, and delimiter paste splitting.
FormsChoice := [].{

	## One selectable item for `auto_suggest_box`, `searchable_combo_box`, and `tag_picker`.
	LookupOption(k) := {
		key : k,
		label : Str,
		subtitle : Str ?? "",
		group : Str ?? "",
		icon : IconInternal.CommandIcon ?? NoIcon,
		enabled : Bool ?? Bool.True,
		keywords : List(Str) ?? [],
	}

	## Local filtering strategy for in-memory option lists.
	LocalFilter(k) : [
		Contains,
		StartsWith,
		Fuzzy,
		Custom((Str, LookupOption(k) -> Bool)),
	]

	## Configuration for a synchronous local suggestion source.
	LocalSource(ctx, k) := {
		options : Signal(ctx, List(LookupOption(k))),
		filter : LocalFilter(k) ?? Fuzzy,
		max_results : U64 ?? 100,
	}

	## Configuration for a debounced async Worker/HTTP suggestion source.
	AsyncSource(k) := {
		debounce_ms : U32 ?? 150,
		min_chars : U32 ?? 1,
		fetch : Str -> Effect.Ask(List(LookupOption(k)), Str),
		empty_prompt : Str ?? "Type to search...",
	}

	## Local synchronous options or async debounced lookup via `Signals.watch_latest`.
	SuggestionSource(ctx, k) : [
		Local(LocalSource(ctx, k)),
		Async(AsyncSource(k)),
	]

	## Submission payload emitted by `auto_suggest_box`.
	QuerySubmission(k) : [
		SubmittedText(Str),
		ChosenOption(LookupOption(k)),
	]

	## Selected key for `searchable_combo_box`.
	ComboSelection(k) : [NoSelection, Selected(k)]

	## One selected token chip in `tag_picker`.
	TagItem(k) := {
		key : k,
		label : Str,
		icon : IconInternal.CommandIcon ?? NoIcon,
		tone : FluentControls.SemanticTone ?? Secondary,
		removable : Bool ?? Bool.True,
	}.{
		is_eq : TagItem(k), TagItem(k) -> Bool
			where [k.is_eq : k, k -> Bool]
		is_eq = |a, b| a.key == b.key and a.label == b.label and a.removable == b.removable
	}

	## How `Backspace` at an empty input / caret 0 removes chips in `tag_picker`.
	BackspaceTagMode : [
		## First Backspace highlights the last removable chip; second removes it.
		SelectThenDelete,

		## Single Backspace removes the last removable chip immediately.
		ImmediateDelete,
	]

	## Active highlight index in a lookup suggestion list.
	ActiveIndex : [NoActive, Active(U64)]

	## Highlighted chip index in `tag_picker`.
	ChipFocus : [NoChipFocus, ChipFocused(U64)]

	## Props for `FormsChoice.auto_suggest_box`.
	AutoSuggestBoxProps(ctx, k) := {
		label : Signal(ctx, Str),
		label_visibility : FluentControls.LabelVisibility ?? Visible,
		value : Signal(ctx, Str),
		source : SuggestionSource(ctx, k),
		placeholder : Str ?? "Search...",
		query_icon : [NoQueryIcon, QueryGlyph(IconInternal.Glyph)] ?? QueryGlyph(Search),
		update_text_on_select : Bool ?? Bool.True,
		clearable : Bool ?? Bool.True,
		no_results_text : Str ?? "No results found",
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		required : Bool ?? Bool.False,
		feedback : Signal(ctx, FluentControls.Feedback) ?? Signals.const(Clear),
		width : FluentControls.SizeSpec ?? Fill,
		reference : Str ?? "",
		a11y_labelled_by : Str ?? "",
		a11y_described_by : Str ?? "",
		on_input : HandlerOf(ctx, Str),
		on_suggestion_chosen : [NoHandler, Handle(HandlerOf(ctx, LookupOption(k)))] ?? NoHandler,
		on_submit : HandlerOf(ctx, QuerySubmission(k)),
	}

	## Props for `FormsChoice.searchable_combo_box`.
	SearchableComboBoxProps(ctx, k) := {
		label : Signal(ctx, Str),
		label_visibility : FluentControls.LabelVisibility ?? Visible,
		selected : Signal(ctx, ComboSelection(k)),
		selected_label : Signal(ctx, Str) ?? Signals.const(""),
		source : SuggestionSource(ctx, k),
		placeholder : Str ?? "Select...",
		clearable : Bool ?? Bool.True,
		open_on_focus : Bool ?? Bool.False,
		no_results_text : Str ?? "No matching options",
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		required : Bool ?? Bool.False,
		feedback : Signal(ctx, FluentControls.Feedback) ?? Signals.const(Clear),
		width : FluentControls.SizeSpec ?? Fill,
		reference : Str ?? "",
		a11y_labelled_by : Str ?? "",
		a11y_described_by : Str ?? "",
		on_select : HandlerOf(ctx, ComboSelection(k)),
		on_blur : [NoHandler, Handle(HandlerOf(ctx, {}))] ?? NoHandler,
	}

	## Props for `FormsChoice.tag_picker`.
	TagPickerProps(ctx, k) := {
		label : Signal(ctx, Str),
		label_visibility : FluentControls.LabelVisibility ?? Visible,
		selected : Signal(ctx, List(TagItem(k))),
		source : SuggestionSource(ctx, k),
		placeholder : Str ?? "Add tags...",
		delimiters : List(Str) ?? [",", ";"],
		freeform : [Restricted, AllowFreeform(Str -> Try(TagItem(k), Str))] ?? Restricted,
		max_tags : [Unlimited, Max(U32)] ?? Unlimited,
		backspace_mode : BackspaceTagMode ?? SelectThenDelete,
		collapse_unfocused : Bool ?? Bool.False,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		required : Bool ?? Bool.False,
		feedback : Signal(ctx, FluentControls.Feedback) ?? Signals.const(Clear),
		width : FluentControls.SizeSpec ?? Fill,
		reference : Str ?? "",
		a11y_labelled_by : Str ?? "",
		a11y_described_by : Str ?? "",
		on_change : HandlerOf(ctx, List(TagItem(k))),
		on_blur : [NoHandler, Handle(HandlerOf(ctx, {}))] ?? NoHandler,
	}

	# --- Pure matching, ranking, keyboard wrap & tokenization ---

	## Deterministic ASCII case-insensitive fuzzy score ranking:
	## exact (1000) > prefix (800) > word-boundary (600) > substring (400) > subsequence (100+).
	fuzzy_score : Str, Str -> [NoMatch, Score(U64)]
	fuzzy_score = |query, candidate| {
		q = ascii_lower(query.trim())
		if q.is_empty() {
			return Score(1)
		}
		c = ascii_lower(candidate)
		if c.is_empty() {
			return NoMatch
		}
		if c == q {
			return Score(1000)
		}
		if c.starts_with(q) {
			bonus = (200.U64 - c.count_utf8_bytes().min(199))
			return Score(800 + bonus)
		}
		if has_word_boundary_prefix(c, q) {
			return Score(650)
		}
		if c.contains(q) {
			return Score(450)
		}
		subsequence_score(q, c)
	}

	## Filter and deterministically rank a local list of `LookupOption(k)`.
	filter_options : Str, List(LookupOption(k)), LocalFilter(k), U64 -> List(LookupOption(k))
	filter_options = |query, options, strategy, max_results| {
		cap = max_results.max(1)
		trimmed = query.trim()
		if trimmed.is_empty() {
			return options.take_first(cap)
		}
		q_low = ascii_lower(trimmed)
		var $scored = List.with_capacity(options.len().min(cap))
		var $idx = 0.U64
		for opt in options {
			maybe_score = match strategy {
				StartsWith =>
					if option_matches_prefix(q_low, opt) {
						Score(800)
					} else {
						NoMatch
					}
				Contains =>
					if option_matches_contains(q_low, opt) {
						Score(450)
					} else {
						NoMatch
					}
				Fuzzy => best_option_fuzzy_score(q_low, opt)
				Custom(pred) => if (pred(trimmed, opt)) Score(500) else NoMatch
			}
			match maybe_score {
				NoMatch => {}
				Score(s) => {
					$scored = $scored.append({ score: s, order: $idx, opt })
				}
			}
			$idx = $idx + 1
		}
		sorted = sort_scored_desc($scored)
		sorted.take_first(cap).map(|entry| entry.opt)
	}

	## Advance or retreat `active` highlight over `options`, wrapping cleanly and skipping disabled options.
	next_enabled_index : List(LookupOption(k)), ActiveIndex, I64 -> ActiveIndex
	next_enabled_index = |options, current, delta| {
		len = options.len()
		if len == 0 or delta == 0 {
			return NoActive
		}
		any_enabled = options.any(|o| o.enabled)
		if !any_enabled {
			return NoActive
		}
		step_dir = if (delta > 0) 1.I64 else -1.I64
		start_idx = match current {
			NoActive => if (step_dir > 0) 0.I64 else len.to_i64_wrap() - 1
			Active(i) => mod_i64(i.to_i64_wrap() + step_dir, len.to_i64_wrap())
		}
		var $probe = start_idx
		var $tries = 0.U64
		while $tries < len {
			u = $probe.to_u64_wrap()
			match options.get(u) {
				Ok(opt) if opt.enabled => return Active(u)
				_ => {
					$probe = mod_i64($probe + step_dir, len.to_i64_wrap())
					$tries = $tries + 1
				}
			}
		}
		NoActive
	}

	## Split a pasted or typed string on any configured delimiter plus `\r\n` / `\n`.
	split_tokens : Str, List(Str) -> List(Str)
	split_tokens = |raw, delimiters| {
		normalized = raw.replace_each("\r\n", "\n")
		var $parts = [normalized]
		all_delims = delimiters.append("\n")
		for delim in all_delims {
			if !delim.is_empty() {
				var $next = []
				for part in $parts {
					$next = $next.concat(part.split_on(delim))
				}
				$parts = $next
			}
		}
		var $cleaned = List.with_capacity($parts.len())
		for part in $parts {
			t = part.trim()
			if !t.is_empty() {
				$cleaned = $cleaned.append(t)
			}
		}
		$cleaned
	}

	## Resolve delimited paste/entry tokens against `options` (and optional `freeform`),
	## deduplicating against `current` and enforcing `max_tags`.
	resolve_pasted_tags : Str, List(Str), List(TagItem(k)), List(LookupOption(k)), [Restricted, AllowFreeform(Str -> Try(TagItem(k), Str))], [Unlimited, Max(U32)] -> { next : List(TagItem(k)), added : U64, skipped : U64 }
		where [k.is_eq : k, k -> Bool]
	resolve_pasted_tags = |raw, delimiters, current, options, freeform, max_tags| {
		tokens = FormsChoice.split_tokens(raw, delimiters)
		var $items = current
		var $added = 0.U64
		var $skipped = 0.U64
		for tok in tokens {
			at_cap = match max_tags {
				Unlimited => Bool.False
				Max(limit) => $items.len() >= limit.to_u64()
			}
			if at_cap {
				$skipped = $skipped + 1
			} else {
				tok_low = ascii_lower(tok)
				matched_opt = options.find_first(|o| o.enabled and ascii_lower(o.label) == tok_low)
				candidate = match matched_opt {
					Ok(opt) => Ok(TagItem.{ key: opt.key, label: opt.label, icon: opt.icon })
					Err(_) =>
						match freeform {
							Restricted => Err("unknown")
							AllowFreeform(parse_fn) => parse_fn(tok)
						}
				}
				match candidate {
					Err(_) => {
						$skipped = $skipped + 1
					}
					Ok(tag) =>
						if $items.any(|existing| existing.key == tag.key) {
							$skipped = $skipped + 1
						} else {
							$items = $items.append(tag)
							$added = $added + 1
						}
				}
			}
		}
		{ next: $items, added: $added, skipped: $skipped }
	}

	## Pure `Backspace` chip state machine for `tag_picker` (`SelectThenDelete` vs `ImmediateDelete`).
	backspace_tag_step : List(TagItem(k)), ChipFocus, BackspaceTagMode -> { items : List(TagItem(k)), chip_focus : ChipFocus, removed_label : Str }
	backspace_tag_step = |items, chip_focus, mode| {
		if items.is_empty() {
			return { items, chip_focus: NoChipFocus, removed_label: "" }
		}
		match chip_focus {
			ChipFocused(idx) =>
				match items.get(idx) {
					Ok(item) if item.removable => {
						next = remove_at(items, idx)
						{ items: next, chip_focus: NoChipFocus, removed_label: item.label }
					}
					_ => { items, chip_focus: NoChipFocus, removed_label: "" }
				}
			NoChipFocus =>
				match last_removable_index(items) {
					Err(_) => { items, chip_focus: NoChipFocus, removed_label: "" }
					Ok(last_idx) =>
						match mode {
							SelectThenDelete => { items, chip_focus: ChipFocused(last_idx), removed_label: "" }
							ImmediateDelete => {
								label = (items.get(last_idx)).map_ok(|i| i.label) ?? ""
								{ items: remove_at(items, last_idx), chip_focus: NoChipFocus, removed_label: label }
							}
						}
				}
		}
	}

	# --- Interactive Controls ---

	## Fluent 2 `AutoSuggestBox` with local fuzzy/prefix/substring filtering or
	## `Signals.watch_latest` debounced async lookup, a floating flyout popup,
	## `a11y-controls`/`a11y-active-descendant`, and `Up`/`Down`/`Enter`/`Escape`
	## keyboard navigation.
	auto_suggest_box : AutoSuggestBoxProps(ctx, k) -> Elem(ctx)
	auto_suggest_box = |props| Signals.state(
		{
			open: Bool.False,
			focused: Bool.False,
			active: NoActive,
			debounced_query: "",
			async_loading: Bool.False,
			async_options: [],
		},
		|local| {
			value_l = props.value.lift()
			label_l = props.label.lift()
			enabled_l = props.enabled.lift()
			feedback_l = props.feedback.lift()
			on_input_l = props.on_input.lift()
			on_submit_l = props.on_submit.lift()
			on_chosen_l = match props.on_suggestion_chosen {
				NoHandler => NoHandler
				Handle(h) => Handle(h.lift())
			}
			state = local.signal()

			(options_sig, async_watchers, loading_sig) = wire_suggestion_source({
				source: props.source,
				query: value_l,
				debounced_query: state.map(|s| s.debounced_query),
				async_options: state.map(|s| s.async_options),
				async_loading: state.map(|s| s.async_loading),
				on_debounced: local.on_result(|s, q, _| { ..s, debounced_query: q, async_loading: Bool.True }),
				on_fetched: local.on_result(
					|s, _, res| match res {
						Ok(items) => { ..s, async_options: items, async_loading: Bool.False }
						Err(_) => { ..s, async_options: [], async_loading: Bool.False }
					},
				),
				lift_options: |sig| sig.lift(),
			})

			open_sig = { s: state, en: enabled_l }.Signals.Signal.map(|{ s, en }| s.open and en)
			reading = {
				s: state,
				val: value_l,
				opts: options_sig,
				en: enabled_l,
			}.Signals.Signal

			on_edit_input =
				on_input_l
					.also(
						local.set_value(
							|s, text| {
								..s,
								open: !text.trim().is_empty(),
								active: NoActive,
							},
						),
					)

			on_focus_change = local.set_value(
				|s, focused|
					if focused {
						{ ..s, focused: Bool.True }
					} else {
						{ ..s, focused: Bool.False, open: Bool.False, active: NoActive }
					},
			)

			on_key_down = {
				submit_h = on_submit_l.from_payload_by(
					reading,
					|r, ev| match ev {
						Ok(key_ev) if r.en and key_ev.key == "Enter" =>
							match r.s.active {
								Active(idx) =>
									match r.opts.get(idx) {
										Ok(opt) => ChosenOption(opt)
										Err(_) => SubmittedText(r.val)
									}
								NoActive => SubmittedText(r.val)
							}
						_ => SubmittedText(r.val)
					},
				)
				text_h = on_input_l.from_payload_by(
					reading,
					|r, ev| match ev {
						Ok(key_ev) if r.en and key_ev.key == "Enter" and props.update_text_on_select =>
							match r.s.active {
								Active(idx) => (r.opts.get(idx)).map_ok(|o| o.label) ?? r.val
								NoActive => r.val
							}
						Ok(key_ev) if r.en and key_ev.key == "Escape" and !r.s.open and props.clearable => ""
						_ => r.val
					},
				)
				state_h = local.set_value_by(
					reading,
					|s, r, ev| match ev {
						Ok(key_ev) if r.en =>
							match key_ev.key {
								"ArrowDown" => { ..s, open: Bool.True, active: FormsChoice.next_enabled_index(r.opts, s.active, 1) }
								"ArrowUp" => { ..s, open: Bool.True, active: FormsChoice.next_enabled_index(r.opts, s.active, -1) }
								"Enter" | "Escape" => { ..s, open: Bool.False, active: NoActive }
								_ => s
							}
						_ => s
					},
				)
				base = text_h.also(state_h)
				match on_chosen_l {
					NoHandler => base.also(submit_h)
					Handle(ch) =>
						base
							.also(submit_h)
							.also(
								ch.from_payload_by(
									reading,
									|r, ev| match ev {
										Ok(key_ev) if r.en and key_ev.key == "Enter" =>
											match r.s.active {
												Active(idx) => r.opts.get(idx) ?? LookupOption.{ key: placeholder_key_or_first(r.opts), label: r.val }
												NoActive => r.opts.first() ?? LookupOption.{ key: placeholder_key_or_first(r.opts), label: r.val }
											}
										_ => r.opts.first() ?? LookupOption.{ key: placeholder_key_or_first(r.opts), label: r.val }
									},
								),
							)
				}
			}

			on_pick = {
				pick_submit = on_submit_l.from_payload_by(
					reading,
					|r, idx| match r.opts.get(idx) {
						Ok(opt) => ChosenOption(opt)
						Err(_) => SubmittedText(r.val)
					},
				)
				pick_text = on_input_l.from_payload_by(
					reading,
					|r, idx|
						if props.update_text_on_select {
							(r.opts.get(idx)).map_ok(|o| o.label) ?? r.val
						} else {
							r.val
						},
				)
				pick_close = local.set_value(|s, _| { ..s, open: Bool.False, active: NoActive })
				pick_text.also(pick_submit).also(pick_close)
			}

			on_clear =
				on_input_l
					.from_payload_by(Signals.const({}), |_, _| "")
					.also(local.update(|s| { ..s, open: Bool.False, active: NoActive }))
			on_dismiss = local.update(|s| { ..s, open: Bool.False, active: NoActive })

			list_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "suggest-list"))
			active_desc = { list_id, s: state }.Signals.Signal.map(
				|{ list_id: lid, s }| match s.active {
					NoActive => Absent
					Active(idx) => Present("${lid}-opt-${idx.to_str()}")
				},
			)
			controls_attr = { list_id, open: open_sig }.Signals.Signal.map(
				|{ list_id: lid, open }| if (open) Present(lid) else Absent,
			)

			is_invalid = feedback_l.map(|fb| FluentControls.is_feedback_invalid(fb))
			has_fb = feedback_l.map(|fb| FluentControls.has_feedback(fb))
			fb_msg = feedback_l.map(|fb| FluentControls.feedback_message(fb))
			label_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "suggest-label"))
			fb_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "suggest-feedback"))
			has_visible_label = match props.label_visibility {
				AccessibleOnly => Signals.const(Bool.False)
				Visible => label_l.map(|l| !l.is_empty())
			}

			query_glyph_elem = match props.query_icon {
				NoQueryIcon => empty_box()
				QueryGlyph(g) => Primitive.static_text_literal(
					FluentControls.glyph_to_str(g),
					{
						layout: { pad: Primitive.Edges.{ right: 10.0, left: 4.0 }, shrink: 0.0 },
						style: { font_family: "Segoe Fluent Icons", font_size: 12.0, color_token: "@text.secondary", wrap: NoWrap },
						a11y: { hidden: Bool.True },
					},
				)
			}

			show_clear = { v: value_l, en: enabled_l }.Signals.Signal.map(|{ v, en }| props.clearable and en and !v.is_empty())
			clear_btn = Signals.when(
				show_clear,
				|| icon_button("\u(E894)", "Clear", on_clear),
				|| empty_box(),
			)

			popup_content = suggestion_popup_list({
				options: options_sig,
				active: state.map(|s| s.active),
				loading: loading_sig,
				list_id,
				no_results_text: props.no_results_text,
				on_pick,
			})

			Primitive.static_box(
				{
					layout: FluentControls.control_width_layout(props.width),
					extra_attrs: [Signals.attr("spec-kind", "auto-suggest-box")],
				},
				[
					Signals.when(
						has_visible_label,
						|| Primitive.static_text(
							label_l,
							{
								layout: { layout_margin: Primitive.Edges.{ bottom: 4.0 } },
								style: { text_style: "body", text_tone: "primary", disabled_color: "@text.disabled", wrap: Wrap },
								extra_attrs: [Signals.attr_s("a11y-id", label_id)],
							},
						),
						|| empty_box(),
					),
					Primitive.static_box(
						{
							layout: { dir: Row, align: Center, w: Pct(100.0), h: Px(32.0), min_h: Px(32.0) },
							paint: {
								fill_token: "@field.rest.fill",
								hover_fill: "@field.hover.fill",
								disabled_fill: "@field.disabled.fill",
								border_token: "@field.rest.border",
								focus_border: "@field.focused.border",
								border_width: Uniform(1.0),
								radius: 4.0,
								clip: Bool.True,
							},
						},
						[
							Primitive.static_text_edit({
								value: value_l,
								placeholder: props.placeholder,
								enabled: EnabledS(enabled_l),
								layout: { pad: Primitive.Edges.{ top: 5.0, right: 6.0, bottom: 6.0, left: 10.0 }, grow: 1.0, shrink: 1.0, min_h: Px(30.0) },
								style: {
									color_token: "@text.primary",
									placeholder_color_token: "@field.placeholder",
									selection_color_token: "@field.selection",
									caret_color_token: "@field.caret",
								},
								a11y: { role: Role(ComboBox), required: props.required },
								on_input: on_edit_input,
								on_focus_change: Handle(on_focus_change),
								on_key_down: Handle(on_key_down),
								reference: props.reference,
								extra_attrs: [
									Signals.attr_presence("a11y-name", label_l.map(|l| if (l.is_empty()) Absent else Present(l))),
									Signals.attr_presence("a11y-disabled", enabled_l.map(|en| if (en) Absent else Present("true"))),
									Signals.attr_presence("a11y-invalid", is_invalid.map(|bad| if (bad) Present("true") else Absent)),
									Signals.attr_s("a11y-expanded", open_sig.map(|o| if (o) "true" else "false")),
									Signals.attr_presence("a11y-controls", controls_attr),
									Signals.attr_presence("a11y-active-descendant", active_desc),
								],
							}),
							clear_btn,
							query_glyph_elem,
						],
					),
					FluentOverlays.hosted_flyout(
						{
							open: open_sig,
							on_dismiss,
							label: Signals.const("Suggestions"),
							placement: BottomStart,
						},
						popup_content,
					),
					feedback_caption(has_fb, fb_msg, feedback_l, fb_id),
				].concat(async_watchers),
			)
		},
	)

	## Fluent 2 searchable combo box supporting local or async `SuggestionSource`,
	## option subtitles and group headers, clear button, `Alt+Down`/`F4` toggle,
	## and revert on `Escape` or blur.
	searchable_combo_box : SearchableComboBoxProps(ctx, k) -> Elem(ctx)
		where [k.is_eq : k, k -> Bool]
	searchable_combo_box = |props| Signals.state(
		{
			open: Bool.False,
			focused: Bool.False,
			filtering: Bool.False,
			query: "",
			active: NoActive,
			debounced_query: "",
			async_loading: Bool.False,
			async_options: [],
		},
		|local| {
			selected_l = props.selected.lift()
			selected_label_l = props.selected_label.lift()
			label_l = props.label.lift()
			enabled_l = props.enabled.lift()
			feedback_l = props.feedback.lift()
			on_select_l = props.on_select.lift()
			state = local.signal()

			query_sig = state.map(|s| s.query)
			(options_sig, async_watchers, loading_sig) = wire_suggestion_source({
				source: props.source,
				query: query_sig,
				debounced_query: state.map(|s| s.debounced_query),
				async_options: state.map(|s| s.async_options),
				async_loading: state.map(|s| s.async_loading),
				on_debounced: local.on_result(|s, q, _| { ..s, debounced_query: q, async_loading: Bool.True }),
				on_fetched: local.on_result(
					|s, _, res| match res {
						Ok(items) => { ..s, async_options: items, async_loading: Bool.False }
						Err(_) => { ..s, async_options: [], async_loading: Bool.False }
					},
				),
				lift_options: |sig| sig.lift(),
			})

			resolved_label = { sel: selected_l, fallback: selected_label_l, opts: options_sig }.Signals.Signal.map(
				|{ sel, fallback, opts }| match sel {
					NoSelection => ""
					Selected(key) =>
						match opts.find_first(|o| o.key == key) {
							Ok(opt) => opt.label
							Err(_) => fallback
						}
				},
			)
			display = { s: state, resolved: resolved_label }.Signals.Signal.map(
				|{ s, resolved }| if (s.filtering) s.query else resolved,
			)
			open_sig = { s: state, en: enabled_l }.Signals.Signal.map(|{ s, en }| s.open and en)
			reading = { s: state, sel: selected_l, opts: options_sig, en: enabled_l }.Signals.Signal

			on_edit_input = local.set_value(|s, text| { ..s, open: Bool.True, filtering: Bool.True, query: text, active: NoActive })
			on_focus_change = local.set_value(
				|s, focused|
					if focused {
						{ ..s, focused: Bool.True, open: if (props.open_on_focus) Bool.True else s.open }
					} else {
						{ ..s, focused: Bool.False, open: Bool.False, filtering: Bool.False, query: "", active: NoActive }
					},
			)
			on_key_down = {
				sel_h = on_select_l.from_payload_by(
					reading,
					|r, ev| match ev {
						Ok(key_ev) if r.en and key_ev.key == "Enter" and r.s.open =>
							match r.s.active {
								Active(idx) =>
									match r.opts.get(idx) {
										Ok(opt) if opt.enabled => Selected(opt.key)
										_ => r.sel
									}
								NoActive => r.sel
							}
						_ => r.sel
					},
				)
				st_h = local.set_value_by(
					reading,
					|s, r, ev| match ev {
						Ok(key_ev) if r.en =>
							if key_ev.key == "F4" or (key_ev.mods.alt and (key_ev.key == "ArrowDown" or key_ev.key == "ArrowUp")) {
								{ ..s, open: !s.open, active: NoActive }
							} else if key_ev.key == "ArrowDown" {
								{ ..s, open: Bool.True, active: FormsChoice.next_enabled_index(r.opts, s.active, 1) }
							} else if key_ev.key == "ArrowUp" {
								{ ..s, open: Bool.True, active: FormsChoice.next_enabled_index(r.opts, s.active, -1) }
							} else if key_ev.key == "Home" and s.open {
								{ ..s, active: FormsChoice.next_enabled_index(r.opts, NoActive, 1) }
							} else if key_ev.key == "End" and s.open {
								{ ..s, active: FormsChoice.next_enabled_index(r.opts, NoActive, -1) }
							} else if key_ev.key == "Enter" or key_ev.key == "Escape" {
								{ ..s, open: Bool.False, filtering: Bool.False, query: "", active: NoActive }
							} else {
								s
							}
						_ => s
					},
				)
				sel_h.also(st_h)
			}
			on_pick =
				on_select_l
					.from_payload_by(
						reading,
						|r, idx| match r.opts.get(idx) {
							Ok(opt) if opt.enabled => Selected(opt.key)
							_ => r.sel
						},
					)
					.also(local.set_value(|s, _| { ..s, open: Bool.False, filtering: Bool.False, query: "", active: NoActive }))

			on_clear =
				on_select_l
					.from_payload_by(Signals.const({}), |_, _| NoSelection)
					.also(local.update(|s| { ..s, open: Bool.False, filtering: Bool.False, query: "", active: NoActive }))
			on_toggle = local.set_value_by(enabled_l, |s, en, _| if (en) { ..s, open: !s.open, active: NoActive } else s)
			on_dismiss = local.update(|s| { ..s, open: Bool.False, filtering: Bool.False, query: "", active: NoActive })

			list_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "scombo-list"))
			active_desc = { list_id, s: state }.Signals.Signal.map(
				|{ list_id: lid, s }| match s.active {
					NoActive => Absent
					Active(idx) => Present("${lid}-opt-${idx.to_str()}")
				},
			)
			controls_attr = { list_id, open: open_sig }.Signals.Signal.map(|{ list_id: lid, open }| if (open) Present(lid) else Absent)
			is_invalid = feedback_l.map(|fb| FluentControls.is_feedback_invalid(fb))
			has_fb = feedback_l.map(|fb| FluentControls.has_feedback(fb))
			fb_msg = feedback_l.map(|fb| FluentControls.feedback_message(fb))
			label_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "scombo-label"))
			fb_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "scombo-feedback"))
			has_visible_label = match props.label_visibility {
				AccessibleOnly => Signals.const(Bool.False)
				Visible => label_l.map(|l| !l.is_empty())
			}
			blur_attrs = match props.on_blur {
				NoHandler => []
				Handle(h) => [Signals.on("blur", h.lift().from_payload_by(Signals.const({}), |_, _| {}))]
			}

			show_clear = { sel: selected_l, en: enabled_l }.Signals.Signal.map(|{ sel, en }| props.clearable and en and sel != NoSelection)

			Primitive.static_box(
				{
					layout: FluentControls.control_width_layout(props.width),
					extra_attrs: [Signals.attr("spec-kind", "searchable-combo-box")],
				},
				[
					Signals.when(
						has_visible_label,
						|| Primitive.static_text(
							label_l,
							{
								layout: { layout_margin: Primitive.Edges.{ bottom: 4.0 } },
								style: { text_style: "body", text_tone: "primary", disabled_color: "@text.disabled", wrap: Wrap },
								extra_attrs: [Signals.attr_s("a11y-id", label_id)],
							},
						),
						|| empty_box(),
					),
					Primitive.static_box(
						{
							layout: { dir: Row, align: Center, w: Pct(100.0), h: Px(32.0), min_h: Px(32.0) },
							paint: {
								fill_token: "@field.rest.fill",
								hover_fill: "@field.hover.fill",
								disabled_fill: "@field.disabled.fill",
								border_token: "@field.rest.border",
								focus_border: "@field.focused.border",
								border_width: Uniform(1.0),
								radius: 4.0,
								clip: Bool.True,
							},
						},
						[
							Primitive.static_text_edit({
								value: display,
								placeholder: props.placeholder,
								enabled: EnabledS(enabled_l),
								layout: { pad: Primitive.Edges.{ top: 5.0, right: 6.0, bottom: 6.0, left: 10.0 }, grow: 1.0, shrink: 1.0, min_h: Px(30.0) },
								style: {
									color_token: "@text.primary",
									placeholder_color_token: "@field.placeholder",
									selection_color_token: "@field.selection",
									caret_color_token: "@field.caret",
								},
								a11y: { role: Role(ComboBox), required: props.required },
								on_input: on_edit_input,
								on_focus_change: Handle(on_focus_change),
								on_key_down: Handle(on_key_down),
								reference: props.reference,
								extra_attrs: [
									Signals.attr_presence("a11y-name", label_l.map(|l| if (l.is_empty()) Absent else Present(l))),
									Signals.attr_presence("a11y-disabled", enabled_l.map(|en| if (en) Absent else Present("true"))),
									Signals.attr_presence("a11y-invalid", is_invalid.map(|bad| if (bad) Present("true") else Absent)),
									Signals.attr_s("a11y-expanded", open_sig.map(|o| if (o) "true" else "false")),
									Signals.attr_presence("a11y-controls", controls_attr),
									Signals.attr_presence("a11y-active-descendant", active_desc),
								].concat(blur_attrs),
							}),
							Signals.when(show_clear, || icon_button("\u(E894)", "Clear selection", on_clear), || empty_box()),
							icon_button("\u(E70D)", "Open options", on_toggle),
						],
					),
					FluentOverlays.hosted_flyout(
						{
							open: open_sig,
							on_dismiss,
							label: Signals.const("Options"),
							placement: BottomStart,
						},
						suggestion_popup_list({
							options: options_sig,
							active: state.map(|s| s.active),
							loading: loading_sig,
							list_id,
							no_results_text: props.no_results_text,
							on_pick,
						}),
					),
					feedback_caption(has_fb, fb_msg, feedback_l, fb_id),
				].concat(async_watchers),
			)
		},
	)

	## Fluent 2 multi-select `TagPicker` (`TokenizingTextBox`): inline
	## dismissible chips, `Backspace` chip highlight/removal, delimiter paste
	## splitting, `max_tags`, allowlist or freeform creation, and a searchable
	## popup list.
	tag_picker : TagPickerProps(ctx, k) -> Elem(ctx)
		where [k.is_eq : k, k -> Bool]
	tag_picker = |props| Signals.state(
		{
			open: Bool.False,
			focused: Bool.False,
			query: "",
			active: NoActive,
			chip_focus: NoChipFocus,
			debounced_query: "",
			async_loading: Bool.False,
			async_options: [],
		},
		|local| {
			selected_l = props.selected.lift()
			label_l = props.label.lift()
			enabled_l = props.enabled.lift()
			feedback_l = props.feedback.lift()
			on_change_l = props.on_change.lift()
			state = local.signal()

			query_sig = state.map(|s| s.query)
			(raw_options_sig, async_watchers, loading_sig) = wire_suggestion_source({
				source: props.source,
				query: query_sig,
				debounced_query: state.map(|s| s.debounced_query),
				async_options: state.map(|s| s.async_options),
				async_loading: state.map(|s| s.async_loading),
				on_debounced: local.on_result(|s, q, _| { ..s, debounced_query: q, async_loading: Bool.True }),
				on_fetched: local.on_result(
					|s, _, res| match res {
						Ok(items) => { ..s, async_options: items, async_loading: Bool.False }
						Err(_) => { ..s, async_options: [], async_loading: Bool.False }
					},
				),
				lift_options: |sig| sig.lift(),
			})
			# Exclude already-selected keys from the suggestion popup.
			options_sig = { opts: raw_options_sig, sel: selected_l }.Signals.Signal.map(
				|{ opts, sel }| opts.drop_if(|o| sel.any(|tag| tag.key == o.key)),
			)
			open_sig = { s: state, en: enabled_l }.Signals.Signal.map(|{ s, en }| s.open and en)
			reading = { s: state, sel: selected_l, opts: options_sig, en: enabled_l }.Signals.Signal

			add_option = |cur_tags, opt| {
				at_cap = match props.max_tags {
					Unlimited => Bool.False
					Max(lim) => cur_tags.len() >= lim.to_u64()
				}
				if at_cap or !opt.enabled or cur_tags.any(|t| t.key == opt.key) {
					cur_tags
				} else {
					cur_tags.append(TagItem.{ key: opt.key, label: opt.label, icon: opt.icon })
				}
			}

			on_edit_input = {
				has_delim = |text| props.delimiters.any(|d| !d.is_empty() and text.contains(d))
				tags_h = on_change_l.from_payload_by(
					reading,
					|r, text|
						if r.en and has_delim(text) {
							FormsChoice.resolve_pasted_tags(text, props.delimiters, r.sel, r.opts, props.freeform, props.max_tags).next
						} else {
							r.sel
						},
				)
				st_h = local.set_value(
					|s, text|
						if has_delim(text) {
							{ ..s, query: "", open: Bool.False, active: NoActive, chip_focus: NoChipFocus }
						} else {
							{ ..s, query: text, open: !text.trim().is_empty(), active: NoActive, chip_focus: NoChipFocus }
						},
				)
				tags_h.also(st_h)
			}

			on_key_down = {
				tags_h = on_change_l.from_payload_by(
					reading,
					|r, ev| match ev {
						Ok(key_ev) if r.en and key_ev.key == "Backspace" and r.s.query.is_empty() =>
							FormsChoice.backspace_tag_step(r.sel, r.s.chip_focus, props.backspace_mode).items
						Ok(key_ev) if r.en and key_ev.key == "Enter" =>
							match r.s.active {
								Active(idx) =>
									match r.opts.get(idx) {
										Ok(opt) => add_option(r.sel, opt)
										Err(_) => r.sel
									}
								NoActive =>
									if !r.s.query.trim().is_empty() {
										FormsChoice.resolve_pasted_tags(r.s.query, props.delimiters, r.sel, r.opts, props.freeform, props.max_tags).next
									} else {
										r.sel
									}
							}
						_ => r.sel
					},
				)
				st_h = local.set_value_by(
					reading,
					|s, r, ev| match ev {
						Ok(key_ev) if r.en =>
							match key_ev.key {
								"ArrowDown" => { ..s, open: Bool.True, active: FormsChoice.next_enabled_index(r.opts, s.active, 1), chip_focus: NoChipFocus }
								"ArrowUp" => { ..s, open: Bool.True, active: FormsChoice.next_enabled_index(r.opts, s.active, -1), chip_focus: NoChipFocus }
								"Backspace" if s.query.is_empty() => {
									step = FormsChoice.backspace_tag_step(r.sel, s.chip_focus, props.backspace_mode)
									{ ..s, chip_focus: step.chip_focus }
								}
								"Enter" => { ..s, query: "", open: Bool.False, active: NoActive, chip_focus: NoChipFocus }
								"Escape" => { ..s, open: Bool.False, active: NoActive, chip_focus: NoChipFocus }
								_ => s
							}
						_ => s
					},
				)
				tags_h.also(st_h)
			}

			on_paste = on_change_l
				.from_payload_by(
					reading,
					|r, paste_ev| match paste_ev {
						Text(raw) if r.en =>
							FormsChoice.resolve_pasted_tags(raw, props.delimiters, r.sel, r.opts, props.freeform, props.max_tags).next
						_ => r.sel
					},
				)
				.also(local.set_value(|s, _| { ..s, query: "", open: Bool.False, active: NoActive, chip_focus: NoChipFocus }))

			on_pick =
				on_change_l
					.from_payload_by(
						reading,
						|r, idx| match r.opts.get(idx) {
							Ok(opt) => add_option(r.sel, opt)
							Err(_) => r.sel
						},
					)
					.also(local.set_value(|s, _| { ..s, query: "", open: Bool.False, active: NoActive, chip_focus: NoChipFocus }))

			on_dismiss = local.update(|s| { ..s, open: Bool.False, active: NoActive })
			on_focus_change = local.set_value(|s, focused| { ..s, focused, open: if (focused) s.open else Bool.False, chip_focus: NoChipFocus })

			list_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "tag-list"))
			active_desc = { list_id, s: state }.Signals.Signal.map(
				|{ list_id: lid, s }| match s.active {
					NoActive => Absent
					Active(idx) => Present("${lid}-opt-${idx.to_str()}")
				},
			)
			controls_attr = { list_id, open: open_sig }.Signals.Signal.map(|{ list_id: lid, open }| if (open) Present(lid) else Absent)
			is_invalid = feedback_l.map(|fb| FluentControls.is_feedback_invalid(fb))
			has_fb = feedback_l.map(|fb| FluentControls.has_feedback(fb))
			fb_msg = feedback_l.map(|fb| FluentControls.feedback_message(fb))
			label_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "tag-label"))
			fb_id = label_l.map(|l| FluentControls.text_field_a11y_id(l, "tag-feedback"))
			has_visible_label = match props.label_visibility {
				AccessibleOnly => Signals.const(Bool.False)
				Visible => label_l.map(|l| !l.is_empty())
			}

			indexed_tags = { tags: selected_l, focus: state.map(|s| s.chip_focus) }.Signals.Signal.map(
				|{ tags, focus }| {
					var $out = List.with_capacity(tags.len())
					var $i = 0.U64
					for tag in tags {
						$out = $out.append({ idx: $i, tag, highlighted: focus == ChipFocused($i) })
						$i = $i + 1
					}
					$out
				},
			)

			chips_list = Signals.each(
				indexed_tags.map(|items| Signals.Rows.distinct(items, |entry| "${entry.idx.to_str()}-${entry.tag.label}")),
				|row| {
					item = row.item()
					on_remove = on_change_l.lift_row().from_payload_by(
						{ sel: selected_l.lift_row(), item }.Signals.Signal,
						|{ sel, item: it }, _| remove_at(sel, it.idx),
					)
					Primitive.static_box(
						{
							layout: {
								dir: Row,
								align: Center,
								gap: 4.0,
								h: Px(24.0),
								pad: Primitive.Edges.{ top: 2.0, right: 4.0, bottom: 2.0, left: 6.0 },
								shrink: 0.0,
							},
							paint: {
								fill_token: "@control.default",
								border_width: Uniform(1.0),
								radius: 4.0,
							},
							a11y: { role: Role(ListItem) },
							extra_attrs: [
								Signals.attr_s("border-color", item.map(|it| if (it.highlighted) "@accent.default" else "@stroke.control.default")),
							],
						},
						[
							Primitive.static_text(
								item.map(|it| it.tag.label),
								{ style: { text_style: "caption", text_tone: "primary", wrap: NoWrap } },
							),
							Signals.when(
								item.map(|it| it.tag.removable),
								|| Primitive.static_box(
									{
										layout: { dir: Stack, align: Center, justify: Center, w: Px(16.0), h: Px(16.0), shrink: 0.0 },
										paint: { fill_token: "@subtle.transparent", hover_fill: "@subtle.secondary", radius: 3.0, cursor: Pointer },
										a11y: { role: Role(Button) },
										input: { capture_pointer: CaptureOnPress, on_click: OnClick(on_remove) },
										extra_attrs: [Signals.attr_s("a11y-name", item.map(|it| "Remove ${it.tag.label}"))],
									},
									[
										Primitive.static_text_literal(
											"\u(E711)",
											{ style: { font_family: "Segoe Fluent Icons", font_size: 8.0, color_token: "@text.secondary", align: Center, wrap: NoWrap } },
										),
									],
								),
								|| empty_box(),
							),
						],
					)
				},
			)

			blur_attrs = match props.on_blur {
				NoHandler => []
				Handle(h) => [Signals.on("blur", h.lift().from_payload_by(Signals.const({}), |_, _| {}))]
			}

			Primitive.static_box(
				{
					layout: FluentControls.control_width_layout(props.width),
					a11y: { role: Role(Group) },
					extra_attrs: [
						Signals.attr("spec-kind", "tag-picker"),
						Signals.attr_presence("a11y-name", label_l.map(|l| if (l.is_empty()) Absent else Present(l))),
					],
				},
				[
					Signals.when(
						has_visible_label,
						|| Primitive.static_text(
							label_l,
							{
								layout: { layout_margin: Primitive.Edges.{ bottom: 4.0 } },
								style: { text_style: "body", text_tone: "primary", disabled_color: "@text.disabled", wrap: Wrap },
								extra_attrs: [Signals.attr_s("a11y-id", label_id)],
							},
						),
						|| empty_box(),
					),
					Primitive.static_box(
						{
							layout: {
								dir: Row,
								wrap: Bool.True,
								align: Center,
								gap: 4.0,
								pad: Primitive.Edges.{ top: 3.0, right: 6.0, bottom: 3.0, left: 6.0 },
								w: Pct(100.0),
								min_h: Px(32.0),
							},
							paint: {
								fill_token: "@field.rest.fill",
								hover_fill: "@field.hover.fill",
								disabled_fill: "@field.disabled.fill",
								border_token: "@field.rest.border",
								focus_border: "@field.focused.border",
								border_width: Uniform(1.0),
								radius: 4.0,
							},
						},
						[
							chips_list,
							Primitive.static_text_edit({
								value: query_sig,
								placeholder: props.placeholder,
								enabled: EnabledS(enabled_l),
								layout: { pad: Primitive.Edges.{ top: 2.0, right: 4.0, bottom: 2.0, left: 4.0 }, grow: 1.0, shrink: 1.0, min_w: Px(80.0), min_h: Px(24.0) },
								style: {
									color_token: "@text.primary",
									placeholder_color_token: "@field.placeholder",
									selection_color_token: "@field.selection",
									caret_color_token: "@field.caret",
								},
								a11y: { role: Role(TextInput), required: props.required },
								on_input: on_edit_input,
								on_focus_change: Handle(on_focus_change),
								on_key_down: Handle(on_key_down),
								reference: props.reference,
								extra_attrs: [
									Signals.on_paste_text(on_paste),
									Signals.attr_presence("a11y-name", label_l.map(|l| if (l.is_empty()) Absent else Present(l))),
									Signals.attr_presence("a11y-disabled", enabled_l.map(|en| if (en) Absent else Present("true"))),
									Signals.attr_presence("a11y-invalid", is_invalid.map(|bad| if (bad) Present("true") else Absent)),
									Signals.attr_presence("a11y-controls", controls_attr),
									Signals.attr_presence("a11y-active-descendant", active_desc),
								].concat(blur_attrs),
							}),
						],
					),
					FluentOverlays.hosted_flyout(
						{
							open: open_sig,
							on_dismiss,
							label: Signals.const("Tag suggestions"),
							placement: BottomStart,
						},
						suggestion_popup_list({
							options: options_sig,
							active: state.map(|s| s.active),
							loading: loading_sig,
							list_id,
							no_results_text: "No matching tags",
							on_pick,
						}),
					),
					feedback_caption(has_fb, fb_msg, feedback_l, fb_id),
				].concat(async_watchers),
			)
		},
	)
}

# --- Private Helpers ---

empty_box : () -> Elem(ctx)
empty_box = || Primitive.static_box({ layout: { w: Px(0.0), h: Px(0.0) } }, [])

icon_button : Str, Str, HandlerOf(ctx, Signals.Click) -> Elem(ctx)
icon_button = |glyph, name, on_press| Primitive.static_box(
	{
		layout: { dir: Stack, align: Center, justify: Center, w: Px(28.0), h: Px(24.0), layout_margin: Primitive.Edges.{ right: 2.0 }, shrink: 0.0 },
		paint: { fill_token: "@subtle.transparent", hover_fill: "@subtle.secondary", pressed_fill: "@subtle.tertiary", radius: 4.0, cursor: Pointer },
		a11y: { role: Role(Button), name },
		input: { capture_pointer: CaptureOnPress, on_click: OnClick(on_press) },
	},
	[
		Primitive.static_text_literal(
			glyph,
			{ style: { font_family: "Segoe Fluent Icons", font_size: 11.0, color_token: "@text.secondary", align: Center, wrap: NoWrap } },
		),
	],
)

feedback_caption : Signal(ctx, Bool), Signal(ctx, Str), Signal(ctx, FluentControls.Feedback), Signal(ctx, Str) -> Elem(ctx)
feedback_caption = |has_fb, msg, fb_sig, fb_id| Signals.when(
	has_fb,
	|| Primitive.static_text(
		msg,
		{
			layout: { layout_margin: Primitive.Edges.{ top: 4.0 } },
			style: { text_style: "caption", align: Start, wrap: Wrap },
			extra_attrs: [
				Signals.attr_s("color", fb_sig.map(|fb| FluentControls.feedback_color_token(fb))),
				Signals.attr_s("a11y-role", fb_sig.map(|fb| Primitive.encode_role(FluentControls.feedback_a11y_role(fb)))),
				Signals.attr_s("a11y-live", fb_sig.map(|fb| Primitive.encode_live(FluentControls.feedback_a11y_live(fb)))),
				Signals.attr_s("a11y-id", fb_id),
			],
		},
	),
	|| empty_box(),
)

placeholder_key_or_first : List(FormsChoice.LookupOption(k)) -> k
placeholder_key_or_first = |opts| match opts.first() {
	Ok(o) => o.key
	Err(_) => crash "unreachable: suggestion chosen with empty options"
}

wire_suggestion_source = |cfg| match cfg.source {
	Local(src) => {
		opts = { q: cfg.query, all: (cfg.lift_options)(src.options) }.Signals.Signal.map(
			|{ q, all }| FormsChoice.filter_options(q, all, src.filter, src.max_results),
		)
		(opts, [], Signals.const(Bool.False))
	}
	Async(src) => {
		debounce_site = Signals.watch_latest(
			cfg.query,
			|q|
				if FluentControls.count_unicode_scalars(q.trim()) < src.min_chars.to_u64() {
					[]
				} else {
					[Clock.timer(src.debounce_ms)]
				},
			cfg.on_debounced,
		)
		fetch_fn = src.fetch
		fetch_site = Signals.watch_latest(
			cfg.debounced_query,
			|q|
				if FluentControls.count_unicode_scalars(q.trim()) < src.min_chars.to_u64() {
					[]
				} else {
					[fetch_fn(q)]
				},
			cfg.on_fetched,
		)
		(cfg.async_options, [debounce_site, fetch_site], cfg.async_loading)
	}
}

suggestion_popup_list : {
	options : Signal(ctx, List(FormsChoice.LookupOption(k))),
	active : Signal(ctx, FormsChoice.ActiveIndex),
	loading : Signal(ctx, Bool),
	list_id : Signal(ctx, Str),
	no_results_text : Str,
	on_pick : HandlerOf(ctx, U64),
} -> Elem(ctx)
suggestion_popup_list = |cfg| {
	indexed = { opts: cfg.options, active: cfg.active }.Signals.Signal.map(
		|{ opts, active }| {
			var $rows = List.with_capacity(opts.len())
			var $i = 0.U64
			var $last_group = ""
			for opt in opts {
				show_group = !opt.group.is_empty() and opt.group != $last_group
				if !opt.group.is_empty() {
					$last_group = opt.group
				}
				$rows = $rows.append({
					idx: $i,
					label: opt.label,
					subtitle: opt.subtitle,
					group: if (show_group) opt.group else "",
					enabled: opt.enabled,
					highlighted: active == Active($i),
				})
				$i = $i + 1
			}
			$rows
		},
	)
	has_rows = indexed.map(|r| !r.is_empty())
	shimmer_row = || Primitive.static_box(
		{
			layout: { h: Px(28.0), w: Pct(100.0), layout_margin: Primitive.edges_xy(8.0, 4.0) },
			paint: { fill_token: "@subtle.secondary", radius: 4.0 },
			a11y: { hidden: Bool.True },
		},
		[],
	)
	Primitive.static_scroll(
		{
			axis: Y,
			layout: { dir: Column, w: Px(320.0), max_h: Px(374.0), pad: Primitive.edges_all(4.0) },
			a11y: { role: Role(ListBox) },
			extra_attrs: [Signals.attr_s("a11y-id", cfg.list_id)],
		},
		[
			Signals.when(
				cfg.loading,
				|| Primitive.static_box({ layout: { dir: Column, w: Pct(100.0) } }, [shimmer_row(), shimmer_row(), shimmer_row()]),
				|| Signals.when(
					has_rows,
					|| Signals.each(
						indexed.map(|items| Signals.Rows.distinct(items, |r| "${r.idx.to_str()}-${r.label}")),
						|row| {
							entry = row.item()
							opt_id = { lid: cfg.list_id.lift_row(), e: entry }.Signals.Signal.map(|{ lid, e }| "${lid}-opt-${e.idx.to_str()}")
							on_row_click = cfg.on_pick.lift_row().from_payload_by(entry, |e, _| e.idx)
							Primitive.static_box(
								{ layout: { dir: Column, w: Pct(100.0) } },
								[
									Signals.when(
										entry.map(|e| !e.group.is_empty()),
										|| Primitive.static_text(
											entry.map(|e| e.group),
											{
												layout: { pad: Primitive.Edges.{ top: 6.0, right: 10.0, bottom: 2.0, left: 10.0 } },
												style: { text_style: "caption", text_tone: "secondary", wrap: NoWrap },
											},
										),
										|| empty_box(),
									),
									Primitive.static_box(
										{
											layout: {
												dir: Column,
												justify: Center,
												w: Pct(100.0),
												min_h: Px(36.0),
												pad: Primitive.Edges.{ top: 6.0, right: 10.0, bottom: 6.0, left: 10.0 },
											},
											paint: {
												hover_fill: "@subtle.secondary",
												pressed_fill: "@subtle.tertiary",
												radius: 4.0,
											},
											a11y: { role: Role(ListBoxOption) },
											input: {
												capture_pointer: CaptureOnPress,
												on_click: OnClick(on_row_click),
											},
											extra_attrs: [
												Signals.attr_s("a11y-id", opt_id),
												Signals.attr_s("a11y-name", entry.map(|e| e.label)),
												Signals.attr_s("a11y-selected", entry.map(|e| if (e.highlighted) "true" else "false")),
												Signals.attr_presence("a11y-disabled", entry.map(|e| if (e.enabled) Absent else Present("true"))),
												Signals.attr_s("fill", entry.map(|e| if (e.highlighted) "@subtle.secondary" else "@subtle.transparent")),
												Signals.attr_presence("cursor", entry.map(|e| if (e.enabled) Present("pointer") else Absent)),
											],
										},
										[
											Primitive.static_text(
												entry.map(|e| e.label),
												{
													style: { text_style: "body", wrap: NoWrap },
													extra_attrs: [Signals.attr_s("color", entry.map(|e| if (e.enabled) "@text.primary" else "@text.disabled"))],
												},
											),
											Signals.when(
												entry.map(|e| !e.subtitle.is_empty()),
												|| Primitive.static_text(
													entry.map(|e| e.subtitle),
													{ style: { text_style: "caption", text_tone: "secondary", wrap: NoWrap } },
												),
												|| empty_box(),
											),
										],
									),
								],
							)
						},
					),
					|| Primitive.static_text_literal(
						cfg.no_results_text,
						{
							layout: { pad: Primitive.Edges.{ top: 10.0, right: 12.0, bottom: 10.0, left: 12.0 } },
							style: { text_style: "caption", text_tone: "secondary", wrap: Wrap },
						},
					),
				),
			),
		],
	)
}

ascii_lower : Str -> Str
ascii_lower = |s| Str.from_utf8_lossy(s.to_utf8().map(|b| if (b >= 'A' and b <= 'Z') b + 32 else b))

has_word_boundary_prefix : Str, Str -> Bool
has_word_boundary_prefix = |cand, q| {
	c_bytes = cand.to_utf8()
	q_bytes = q.to_utf8()
	qlen = q_bytes.len()
	if qlen == 0 or qlen > c_bytes.len() {
		return Bool.False
	}
	var $i = 1.U64
	limit = c_bytes.len() - qlen + 1
	while $i < limit {
		prev = c_bytes.get($i - 1) ?? 0
		is_sep = prev == ' ' or prev == '-' or prev == '_' or prev == '/' or prev == '.'
		if is_sep and c_bytes.sublist({ start: $i, len: qlen }) == q_bytes {
			return Bool.True
		}
		$i = $i + 1
	}
	Bool.False
}

subsequence_score : Str, Str -> [NoMatch, Score(U64)]
subsequence_score = |q, cand| {
	qb = q.to_utf8()
	cb = cand.to_utf8()
	var $qi = 0.U64
	var $ci = 0.U64
	var $consec = 0.U64
	var $bonus = 0.U64
	while $qi < qb.len() and $ci < cb.len() {
		if (qb.get($qi) ?? 0) == (cb.get($ci) ?? 0) {
			$qi = $qi + 1
			$consec = $consec + 1
			$bonus = $bonus + $consec * 5
		} else {
			$consec = 0
		}
		$ci = $ci + 1
	}
	if $qi == qb.len() {
		Score(100 + $bonus.min(250))
	} else {
		NoMatch
	}
}

option_matches_prefix : Str, FormsChoice.LookupOption(k) -> Bool
option_matches_prefix = |q_low, opt|
	ascii_lower(opt.label).starts_with(q_low)
		or ascii_lower(opt.subtitle).starts_with(q_low)
		or opt.keywords.any(|kw| ascii_lower(kw).starts_with(q_low))

option_matches_contains : Str, FormsChoice.LookupOption(k) -> Bool
option_matches_contains = |q_low, opt|
	ascii_lower(opt.label).contains(q_low)
		or ascii_lower(opt.subtitle).contains(q_low)
		or opt.keywords.any(|kw| ascii_lower(kw).contains(q_low))

best_option_fuzzy_score : Str, FormsChoice.LookupOption(k) -> [NoMatch, Score(U64)]
best_option_fuzzy_score = |q_low, opt| {
	s1 = FormsChoice.fuzzy_score(q_low, opt.label)
	s2 = FormsChoice.fuzzy_score(q_low, opt.subtitle)
	var $best = max_score(s1, scale_score(s2, 80))
	for kw in opt.keywords {
		$best = max_score($best, scale_score(FormsChoice.fuzzy_score(q_low, kw), 90))
	}
	$best
}

scale_score : [NoMatch, Score(U64)], U64 -> [NoMatch, Score(U64)]
scale_score = |s, pct| match s {
	NoMatch => NoMatch
	Score(v) => Score((v * pct) // 100)
}

max_score : [NoMatch, Score(U64)], [NoMatch, Score(U64)] -> [NoMatch, Score(U64)]
max_score = |a, b| match (a, b) {
	(NoMatch, other) => other
	(other, NoMatch) => other
	(Score(x), Score(y)) => Score(x.max(y))
}

sort_scored_desc : List({ score : U64, order : U64, opt : FormsChoice.LookupOption(k) }) -> List({ score : U64, order : U64, opt : FormsChoice.LookupOption(k) })
sort_scored_desc = |items| {
	var $sorted = List.with_capacity(items.len())
	for item in items {
		var $inserted = Bool.False
		var $next = List.with_capacity($sorted.len() + 1)
		for existing in $sorted {
			if !$inserted and (item.score > existing.score or (item.score == existing.score and item.order < existing.order)) {
				$next = $next.append(item)
				$inserted = Bool.True
			}
			$next = $next.append(existing)
		}
		if !$inserted {
			$next = $next.append(item)
		}
		$sorted = $next
	}
	$sorted
}

mod_i64 : I64, I64 -> I64
mod_i64 = |a, m| {
	r = a % m
	if (r < 0) r + m else r
}

remove_at : List(a), U64 -> List(a)
remove_at = |items, idx| {
	if idx >= items.len() {
		return items
	}
	items.sublist({ start: 0, len: idx }).concat(items.sublist({ start: idx + 1, len: items.len() - idx - 1 }))
}

last_removable_index : List(FormsChoice.TagItem(k)) -> Try(U64, [NoneRemovable])
last_removable_index = |items| {
	var $i = items.len()
	while $i > 0 {
		$i = $i - 1
		match items.get($i) {
			Ok(item) if item.removable => return Ok($i)
			_ => {}
		}
	}
	Err(NoneRemovable)
}

# --- Unit tests ---

## Fuzzy ranking orders exact > prefix > word-boundary > substring > subsequence deterministically,
## searches keywords/subtitles, and `next_enabled_index` skips disabled options cleanly.
expect {
	opts = [
		FormsChoice.LookupOption.{ key: "subseq", label: "A-x-c-x-m-x-e" },
		FormsChoice.LookupOption.{ key: "substr", label: "North Acme" },
		FormsChoice.LookupOption.{ key: "disabled", label: "Acme Disabled", enabled: Bool.False },
		FormsChoice.LookupOption.{ key: "prefix", label: "Acme Labs" },
		FormsChoice.LookupOption.{ key: "exact", label: "Acme" },
		FormsChoice.LookupOption.{ key: "kw", label: "Widget Co", keywords: ["acme-partner"] },
	]
	ranked = FormsChoice.filter_options("acme", opts, Fuzzy, 10)
	starts = FormsChoice.filter_options("acme", opts, StartsWith, 10)
	step1 = FormsChoice.next_enabled_index(opts, Active(1), 1)
	step_back = FormsChoice.next_enabled_index(opts, Active(3), -1)

	ranked.map(|o| o.key) == ["exact", "prefix", "disabled", "kw", "substr", "subseq"]
		and starts.len() == 4
		and step1 == Active(3)
		and step_back == Active(1)
}

## `split_tokens`, `resolve_pasted_tags`, and `backspace_tag_step` handle CSV/semicolon/newline paste,
## deduplication, `max_tags`, `SelectThenDelete`, and `ImmediateDelete`.
expect {
	opts = [
		FormsChoice.LookupOption.{ key: "fin", label: "Finance" },
		FormsChoice.LookupOption.{ key: "ops", label: "Operations" },
		FormsChoice.LookupOption.{ key: "hr", label: "People" },
	]
	tokens = FormsChoice.split_tokens("Finance; Operations, Unknown\r\nPeople", [",", ";"])
	pasted = FormsChoice.resolve_pasted_tags(
		"Finance; Operations; Finance; Unknown; People",
		[",", ";"],
		[],
		opts,
		Restricted,
		Max(2),
	)
	bs1 = FormsChoice.backspace_tag_step(pasted.next, NoChipFocus, SelectThenDelete)
	bs2 = FormsChoice.backspace_tag_step(bs1.items, bs1.chip_focus, SelectThenDelete)
	bs_imm = FormsChoice.backspace_tag_step(pasted.next, NoChipFocus, ImmediateDelete)

	tokens == ["Finance", "Operations", "Unknown", "People"]
		and pasted.added == 2
		and pasted.skipped == 3
		and pasted.next.map(|t| t.key) == ["fin", "ops"]
		and bs1.chip_focus == ChipFocused(1)
		and bs1.items.len() == 2
		and bs2.items.map(|t| t.key) == ["fin"]
		and bs2.removed_label == "Operations"
		and bs_imm.items.map(|t| t.key) == ["fin"]
}

## `auto_suggest_box`, `searchable_combo_box`, and `tag_picker` mount cleanly via `Signals.mounts`.
expect {
	opts = [
		FormsChoice.LookupOption.{ key: "a", label: "Alpha", subtitle: "First", group: "Greek" },
		FormsChoice.LookupOption.{ key: "b", label: "Beta", subtitle: "Second", group: "Greek" },
	]
	bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				{ q: "", sel: NoSelection, tags: [] },
				|local| Primitive.static_box(
					{ layout: { dir: Column, gap: 8.0 } },
					[
						FormsChoice.auto_suggest_box({
							label: Signals.const("Search"),
							value: local.signal().map(|s| s.q),
							source: Local({ options: Signals.const(opts) }),
							on_input: local.set_value(|s, q| { ..s, q }),
							on_submit: local.set_value(|s, _| s),
						}),
						FormsChoice.searchable_combo_box({
							label: Signals.const("Account"),
							selected: local.signal().map(|s| s.sel),
							source: Local({ options: Signals.const(opts) }),
							on_select: local.set_value(|s, sel| { ..s, sel }),
						}),
						FormsChoice.tag_picker({
							label: Signals.const("Tags"),
							selected: local.signal().map(|s| s.tags),
							source: Local({ options: Signals.const(opts) }),
							on_change: local.set_value(|s, tags| { ..s, tags }),
						}),
						FormsChoice.auto_suggest_box({
							label: Signals.const("Remote lookup"),
							value: local.signal().map(|s| s.q),
							source: Async({
								debounce_ms: 120,
								min_chars: 2,
								fetch: |_| Signals.again({}).map(|_| Ok(opts)),
							}),
							on_input: local.set_value(|s, q| { ..s, q }),
							on_submit: local.set_value(|s, _| s),
						}),
					],
				),
			),
		),
	)
	bytes > 0
}
