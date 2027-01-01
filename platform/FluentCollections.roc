import engine.EngineHost
import AdvancedPrimitives
import FluentControls
import FluentLayout
import FluentTokens
import Primitive
import Program
import Signals exposing [Attr, Elem, HandlerOf, Signal]
import SystemFacts

## Pure-Roc Fluent 2 virtualized collection controls: report-style `list_view`,
## hierarchical `tree_view`, and multi-column `tree_grid`, built directly on
## `AdvancedPrimitives.virtual_scroll`, `layout-grid-tracks`, `layout-sticky`,
## and host-resolved semantic `@grid.*` / `@subtle.*` / `@accent.*` tokens.
FluentCollections := [].{

	## Selected key of a single-select collection.
	Selection : FluentControls.Selection

	## Row-counted, fixed-DIP, or available-height-filling collection height.
	ControlHeight : FluentControls.ControlHeight

	## Straight-alpha sRGB color (`#RRGGBBAA` on the wire).
	Rgba : FluentTokens.Rgba

	## Semantic text/accent tone for report and tree-grid cells.
	SemanticTone : [Primary, Secondary, Accent, Positive, Warning, Critical]

	## Presentation style for text cells (plain, tinted pill, or 6-step heat tint).
	CellPresentation : [Plain, Pill, Heat1, Heat2, Heat3, Heat4, Heat5, Heat6]

	## How a report column chooses its width: `Auto` shares space with a
	## minimum of 80 DIP, `FitContent` measures the heading and mounted cells
	## (synchronized across header and rows, optionally capped by `max_width`),
	## `Fixed` is in DIPs, and `Fill` / `Weighted` share the space left after
	## fixed and content-fitting columns by weight (`Fill` weighs 1).
	ColumnWidth : [Auto, FitContent, Fixed(U32), Fill, Weighted(U32)]

	## Font choice for table cells (`Default` body UI font, system `Monospace`, or
	## a packaged `.ttf`/`.otf` face from the app's assets directory).
	CellFont : [Default, Monospace, PackagedFont(FluentLayout.PackagedFontProps)]

	## Per-column font override (`Inherit` uses the table's `cell_font`).
	ColumnFont : [Inherit, Default, Monospace, PackagedFont(FluentLayout.PackagedFontProps)]

	## A report column. Widths, `min_width` (default 20 DIP), and optional
	## `max_width` (`0` = uncapped, used with `FitContent`) are in DIPs.
	## Set `font` to override the table's `cell_font` for this column while
	## keeping column headers in the standard UI font.
	Column := {
		key : Str,
		heading : Str,
		width : ColumnWidth ?? Auto,
		min_width : U32 ?? 20,
		max_width : U32 ?? 0,
		align : [Start, Center, End] ?? Start,
		numerals : [Proportional, Tabular] ?? Proportional,
		font : ColumnFont ?? Inherit,
	}

	## A width the user chose by dragging a column's resize gripper.
	ColumnOverride : { key : Str, width : U32 }

	## The column whose header shows a sort chevron, and its direction.
	ColumnSort : [Unsorted, Ascending(Str), Descending(Str)]

	## Visual density scale for rows (`Compact` 28 DIP, `Standard` 32 DIP, `Comfortable` 40 DIP).
	Density : [Compact, Standard, Comfortable]

	## ListView keyboard selection modes (`Single`, `Multiple`, `Extended`).
	ListSelectionMode : [Single, Multiple, Extended]

	## A row key the keyboard cursor or range anchor rests on, if any.
	ListCursor : [Nowhere, At(Str)]

	## Keyboard focus, range anchor, and selected keys (in list order) of a list.
	ListSelection : { focus : ListCursor, anchor : ListCursor, selected : List(Str) }

	## One cell in a `ListRow` or `TreeGridNode`.
	ListCell := {
		text : Str,
		tone : SemanticTone ?? Primary,
		presentation : CellPresentation ?? Plain,
		tooltip : Str ?? "",
	}.{
		is_eq : _
	}

	## One selectable data row in a `ListView`. `icon` is either `""`, `"glyph:<ch>"`,
	## or a packaged `.ico`/`.png` asset path.
	ListRow := {
		key : Str,
		cells : List(ListCell),
		icon : Str ?? "",
	}.{
		is_eq : _
	}

	## One non-selectable section header row inside a `ListView`.
	ListGroup := {
		key : Str,
		label : Str,
	}.{
		is_eq : _
	}

	## One entry in a `ListView` (`ListRow` or non-selectable `ListGroup`).
	ListItem : [ListRow(ListRow), ListGroup(ListGroup)]

	## Selection model for `list_view` (`SingleSelect` or `MultiSelect`).
	ListSelectionProps(ctx) : [
		SingleSelect({ selected : Signal(ctx, Selection), on_select : HandlerOf(ctx, Selection) }),
		MultiSelect({ selected : Signal(ctx, Set(Str)), on_select : HandlerOf(ctx, Set(Str)) }),
	]

	## Whether a tree branch shows its children.
	Expansion : [Expanded, Collapsed]

	## A request to expand or collapse one tree node.
	TreeExpansion : { key : Str, expansion : Expansion }

	## A tree node's parent: the tree root or another node's key.
	TreeParent : [Root, ChildOf(Str)]

	## One node of a flat tree description: siblings keep list order.
	TreeEntry : { key : Str, parent : TreeParent, expanded : Bool }

	## Payload for a subtle pill badge displayed on a `TreeItem`.
	TreeItemBadgeProps := { label : Str, tone : SemanticTone ?? Secondary }.{
		is_eq : _
	}

	## Optional subtle pill badge displayed on a `TreeItem`.
	TreeItemBadge := [NoBadge, Badge(TreeItemBadgeProps)].{
		is_eq : _
	}

	## Payload for a trailing status indicator displayed on a `TreeItem`.
	## `icon` is either `""`, `"glyph:<ch>"`, or a packaged `.ico`/`.png` asset path.
	TreeItemStatusProps := { icon : Str, tone : SemanticTone, tooltip : Str ?? "" }.{
		is_eq : _
	}

	## Optional trailing status indicator displayed on a `TreeItem`.
	TreeItemStatus := [NoStatus, Status(TreeItemStatusProps)].{
		is_eq : _
	}

	## One item rendered by `tree_view`: flat key/parent/expanded plus label, optional icon,
	## icon tone, label tone, trailing metadata, subtle pill badge, trailing status icon, and tooltip.
	TreeItem := {
		key : Str,
		label : Str,
		parent : TreeParent,
		expanded : Bool ?? Bool.False,
		icon : Str ?? "",
		icon_tone : SemanticTone ?? Secondary,
		tone : SemanticTone ?? Primary,
		metadata : Str ?? "",
		badge : TreeItemBadge ?? NoBadge,
		status : TreeItemStatus ?? NoStatus,
		tooltip : Str ?? "",
	}.{
		is_eq : _
	}

	## One row rendered by `tree_grid`: flat hierarchy metadata plus one cell per column.
	TreeGridNode := {
		key : Str,
		parent : TreeParent,
		expanded : Bool ?? Bool.False,
		icon : Str ?? "",
		cells : List(ListCell),
	}.{
		is_eq : _
	}

	## One visible (expanded-path) tree row with its UIA `Level` (`depth + 1`),
	## `PositionInSet` (1-based `position`) and `SizeOfSet` (`set_size`).
	VisibleTreeRow : {
		key : Str,
		parent : TreeParent,
		depth : U32,
		has_children : Bool,
		is_expanded : Bool,
		position : U32,
		set_size : U32,
	}

	## Why a flat tree description cannot be shown.
	TreeError : [EmptyKey, DuplicateKey(Str), MissingParent({ key : Str, parent : Str }), Cycle(Str)]

	## Action requested by a key press on a focused tree row.
	TreeKeyAction : [Focus(Str), Expand(Str), Collapse(Str), ExpandSubtree(Str), Select(Str)]

	## Resolved ListView colors for Light, Dark, and High Contrast themes.
	ListViewTheme : {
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
		focus_outer : Rgba,
		focus_inner : Rgba,
		high_contrast : Bool,
		font_family : Str,
	}

	## Resolved TreeView colors for Light, Dark, and High Contrast themes.
	TreeViewTheme : {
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
		focus_outer : Rgba,
		focus_inner : Rgba,
		high_contrast : Bool,
		font_family : Str,
	}

	## Props for the pure-Roc virtualized `FluentCollections.list_view`.
	ListViewProps(ctx) := {
		label : Signal(ctx, Str),
		columns : List(Column),
		selection : ListSelectionProps(ctx),
		on_activate : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		on_row_hover : [Ignore, Handle(HandlerOf(ctx, [NoHover, Hovered(Str)]))] ?? Ignore,
		sort : Signal(ctx, ColumnSort) ?? Signals.const(Unsorted),
		on_sort : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		visible_rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		density : Density ?? Standard,
		cell_font : CellFont ?? Default,
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Props for the pure-Roc virtualized `FluentCollections.tree_view`.
	TreeViewProps(ctx) := {
		label : Signal(ctx, Str),
		selected : Signal(ctx, Selection),
		on_select : HandlerOf(ctx, Selection),
		on_toggle : HandlerOf(ctx, TreeExpansion),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		visible_rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		density : Density ?? Standard,
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Props for the pure-Roc virtualized multi-column `FluentCollections.tree_grid`.
	TreeGridProps(ctx) := {
		label : Signal(ctx, Str),
		columns : List(Column),
		selected : Signal(ctx, Selection),
		on_select : HandlerOf(ctx, Selection),
		on_toggle : HandlerOf(ctx, TreeExpansion),
		on_activate : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		sort : Signal(ctx, ColumnSort) ?? Signals.const(Unsorted),
		on_sort : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		visible_rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		density : Density ?? Standard,
		cell_font : CellFont ?? Default,
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	# --- Pure token resolution ---

	## Resolve ListView colours from [FluentTokens.Tokens] (`t.list_view`).
	list_view_theme : FluentTokens.Tokens -> ListViewTheme
	list_view_theme = |t| {
		lv = t.list_view
		{
			bg: lv.bg,
			border: lv.border,
			header_bg: lv.header_bg,
			header_text: lv.header_text,
			header_sortable_bg: lv.header_sortable_bg,
			header_sortable_text: lv.header_sortable_text,
			header_hover: lv.header_hover,
			header_pressed: lv.header_pressed,
			header_hover_text: lv.header_hover_text,
			header_border: lv.header_border,
			row_bg: lv.row_bg,
			row_hover: lv.row_hover,
			row_pressed: lv.row_pressed,
			row_selected: lv.row_selected,
			row_selected_hover: lv.row_selected_hover,
			row_selected_pressed: lv.row_selected_pressed,
			pill: lv.pill,
			pill_disabled: lv.pill_disabled,
			text: lv.text,
			hover_text: lv.hover_text,
			selected_text: lv.selected_text,
			secondary_text: lv.secondary_text,
			disabled_text: lv.disabled_text,
			group_header_bg: lv.group_header_bg,
			group_header_text: lv.group_header_text,
			divider: lv.divider,
			sort_glyph: lv.sort_glyph,
			focus_outer: t.focus_outer,
			focus_inner: t.focus_inner,
			high_contrast: t.high_contrast,
			font_family: t.typography.body.font_family,
		}
	}

	## Resolve TreeView colours from [FluentTokens.Tokens] (`t.tree_view`).
	tree_view_theme : FluentTokens.Tokens -> TreeViewTheme
	tree_view_theme = |t| {
		tv = t.tree_view
		{
			bg: tv.bg,
			border: tv.border,
			hover_border: tv.hover_border,
			pressed_border: tv.pressed_border,
			selected_border: tv.selected_border,
			selected_hover_border: tv.selected_hover_border,
			selected_pressed_border: tv.selected_pressed_border,
			disabled_border: tv.disabled_border,
			selected_disabled_border: tv.selected_disabled_border,
			item_hover: tv.item_hover,
			item_pressed: tv.item_pressed,
			item_selected: tv.item_selected,
			item_selected_hover: tv.item_selected_hover,
			item_selected_pressed: tv.item_selected_pressed,
			item_disabled: tv.item_disabled,
			pill: tv.pill,
			pill_disabled: tv.pill_disabled,
			text: tv.text,
			hover_text: tv.hover_text,
			pressed_text: tv.pressed_text,
			selected_text: tv.selected_text,
			selected_hover_text: tv.selected_hover_text,
			selected_pressed_text: tv.selected_pressed_text,
			chevron: tv.chevron,
			disabled_text: tv.disabled_text,
			focus_outer: t.focus_outer,
			focus_inner: t.focus_inner,
			high_contrast: t.high_contrast,
			font_family: t.typography.body.font_family,
		}
	}

	# --- Pure-Roc Virtualized Controls ---

	## Pure-Roc virtualized Fluent 2 report `list_view` built on
	## `AdvancedPrimitives.virtual_scroll`, `layout-grid-tracks`, and
	## `layout-sticky`. Supports 100,000+ rows, single & multi-select,
	## grouping (`ListGroup`), row icons, `SemanticTone`/`CellPresentation`,
	## `on_row_hover`, `on_activate`, and keyboard navigation.
	list_view : ListViewProps(ctx), Signal(ctx, List(ListItem)) -> Elem(ctx)
	list_view = |props, items| {
		row_h = row_height_dip(props.density)
		tracks = encode_column_tracks(props.columns)
		total_min_w = columns_min_width_dip(props.columns, Bool.False)
		is_multi = match props.selection {
			MultiSelect(_) => Bool.True
			SingleSelect(_) => Bool.False
		}
		is_table = props.columns.len() > 1
		row_keys_sig = items.map(extract_list_row_keys)
		spec_selected_sig = match props.selection {
			SingleSelect({ selected, .. }) =>
				{ sel: selected, keys: row_keys_sig }.Signals.Signal.map(
					|{ sel, keys }| match sel {
						Selected(k) if keys.contains(k) => k
						_ => ""
					},
				)
			MultiSelect({ selected, .. }) =>
				{ sel: selected, keys: row_keys_sig }.Signals.Signal.map(
					|{ sel, keys }| Str.join_with(keys.keep_if(|k| sel.contains(k)), ","),
				)
		}
		clear_attr = match props.selection {
			SingleSelect({ on_select, .. }) =>
				Signals.on("spec-select-clear", on_select.from_payload_by(Signals.const({}), |_, _| NoSelection))
			MultiSelect({ on_select, .. }) =>
				Signals.on("spec-select-clear", on_select.from_payload_by(Signals.const({}), |_, _| Set.empty()))
		}
		root_layout = collection_root_layout(props.height)

		viewport = Signals.state(
			AdvancedPrimitives.VirtualViewport.init({ initial_count: 48 }),
			|vp| {
				items_l = items.lift()
				sort_l = props.sort.lift()
				enabled_l = props.enabled.lift()
				row_keys_l = row_keys_sig.lift()
				spec_selected_l = spec_selected_sig.lift()

				header_elems =
					if props.columns.is_empty() {
						[]
					} else {
						[build_column_header_bar(props.columns, tracks, total_min_w, sort_l, props.on_sort, enabled_l)]
					}

				window_slice = { items: items_l, v: vp.signal() }.Signals.Signal.map(
					|{ items: all_items, v }| {
						win = v.window()
						all_items.sublist({ start: win.start, len: win.count })
					},
				)

				rows_elem = Signals.each(
					window_slice.map(|slice| Signals.Rows.distinct(slice, list_item_key)),
					|row_ref| {
						item_sig = row_ref.item()
						is_group_sig = item_sig.map(
							|it| match it {
								ListGroup(_) => Bool.True
								ListRow(_) => Bool.False
							},
						)
						Signals.element(
							"prim-box",
							[
								Signals.attr("layout-w", "100%"),
								Signals.attr("layout-min-w", total_min_w.to_str()),
								Signals.attr("layout-h", row_h.to_str()),
							],
							[
								Signals.when(
									is_group_sig,
									|| {
										g_key = item_sig.map(list_item_key)
										g_label = item_sig.map(
											|it| match it {
												ListGroup(g) => g.label
												ListRow(_) => ""
											},
										)
										Signals.element(
											"prim-box",
											[
												Signals.attr("spec-kind", "list-group"),
												Signals.attr_s("spec-row-key", g_key),
												Signals.attr("layout-dir", "row"),
												Signals.attr("layout-align", "center"),
												Signals.attr("layout-pad", "0,12"),
												Signals.attr("layout-h", row_h.to_str()),
												Signals.attr("layout-w", "100%"),
												Signals.attr("layout-min-w", total_min_w.to_str()),
												Signals.attr("fill", "@grid.header.bg"),
												Signals.attr("border-color", "@grid.line"),
												Signals.attr("border-width", "0,0,1,0"),
												Signals.attr("a11y-role", "group"),
												Signals.attr_s("a11y-name", g_label),
											],
											[
												Signals.element(
													"prim-text",
													[
														Signals.attr("text-style", "caption-strong"),
														Signals.attr("color", "@grid.header.text"),
														Signals.attr("text-wrap", "ellipsis"),
													],
													[Signals.text_s(g_label)],
												),
											],
										)
									},
									|| {
										r_key = item_sig.map(list_item_key)
										r_name = item_sig.map(
											|it| match it {
												ListRow(r) =>
													match r.cells.first() {
														Ok(c) => c.text
														Err(_) => r.key
													}
												ListGroup(_) => ""
											},
										)
										r_selected = match props.selection {
											SingleSelect({ selected, .. }) =>
												{ rk: r_key, sel: selected.lift().lift_row() }.Signals.Signal.map(
													|{ rk, sel }| match sel {
														Selected(s) => s == rk
														NoSelection => Bool.False
													},
												)
											MultiSelect({ selected, .. }) =>
												{ rk: r_key, sel: selected.lift().lift_row() }.Signals.Signal.map(
													|{ rk, sel }| sel.contains(rk),
												)
										}
										make_sel_handler = || match props.selection {
											SingleSelect({ on_select, .. }) =>
												on_select.lift().lift_row().from_payload_by(
													{ rk: r_key, on: enabled_l.lift_row() }.Signals.Signal,
													|{ rk, on }, _| if (on) Selected(rk) else NoSelection,
												)
											MultiSelect({ selected, on_select }) =>
												on_select.lift().lift_row().from_payload_by(
													{ rk: r_key, cur: selected.lift().lift_row(), on: enabled_l.lift_row() }.Signals.Signal,
													|{ rk, cur, on }, _|
														if !on {
															cur
														} else if cur.contains(rk) {
															cur.remove(rk)
														} else {
															cur.insert(rk)
														},
												)
										}
										r_dblclick_attrs = match props.on_activate {
											Ignore => []
											Handle(act) => [
												Signals.on(
													"double-click",
													act.lift().lift_row().from_payload_by(r_key, |rk, _| rk),
												),
											]
										}
										r_hover_attrs = match props.on_row_hover {
											Ignore => []
											Handle(hov) => [
												Signals.on(
													"hover-change",
													hov.lift().lift_row().from_payload_by(
														r_key,
														|rk, payload| if (payload == "true") Hovered(rk) else NoHover,
													),
												),
											]
										}
										r_cells = build_list_row_cells(props.columns, props.cell_font, item_sig, r_selected, is_table)
										Signals.element(
											"prim-box",
											[
												Signals.attr("spec-kind", "list-row"),
												Signals.attr_s("spec-row-key", r_key),
												Signals.attr("layout-display", "grid"),
												Signals.attr("layout-grid-tracks", tracks),
												Signals.attr("layout-h", row_h.to_str()),
												Signals.attr("layout-w", "100%"),
												Signals.attr("layout-min-w", total_min_w.to_str()),
												Signals.attr_s("fill", r_selected.map(|on| if (on) "@grid.row.selected" else "@grid.row.bg")),
												Signals.attr("hover-fill", "@grid.row.hover"),
												Signals.attr("cursor", "pointer"),
												Signals.attr("a11y-role", if (is_table) "row" else "list-item"),
												Signals.attr_s("a11y-name", r_name),
												Signals.attr_s("a11y-selected", r_selected.map(bool_word)),
												Signals.attr("a11y-actions", "select,click"),
												Signals.on_click(make_sel_handler()),
												Signals.on("a11y-select", make_sel_handler()),
											]
												.concat(r_dblclick_attrs)
												.concat(r_hover_attrs),
											r_cells,
										)
									},
								),
							],
						)
					},
				)

				vp_key_attrs = {
					nav_attr = match props.selection {
						SingleSelect({ selected, on_select }) =>
							Signals.on(
								"key-down",
								on_select.lift().from_payload_by(
									{ keys: row_keys_l, sel: selected.lift(), on: enabled_l }.Signals.Signal,
									|{ keys, sel, on }, payload| {
										if !on {
											return sel
										}
										ev = match Primitive.decode_key(payload) {
											Ok(k) => k
											Err(_) => return sel
										}
										cur_state = match sel {
											NoSelection => { focus: Nowhere, anchor: Nowhere, selected: [] }
											Selected(k) => { focus: At(k), anchor: At(k), selected: [k] }
										}
										match FluentCollections.step_list_selection(keys, cur_state, Single, props.visible_rows.max(1).to_u64(), ev) {
											Ok(next) =>
												match next.selected.first() {
													Ok(k) => Selected(k)
													Err(_) => NoSelection
												}
											Err(_) => sel
										}
									},
								),
							)
						MultiSelect({ selected, on_select }) =>
							Signals.on(
								"key-down",
								on_select.lift().from_payload_by(
									{ keys: row_keys_l, sel: selected.lift(), on: enabled_l }.Signals.Signal,
									|{ keys, sel, on }, payload| {
										if !on {
											return sel
										}
										ev = match Primitive.decode_key(payload) {
											Ok(k) => k
											Err(_) => return sel
										}
										cur_list = keys.keep_if(|k| sel.contains(k))
										cur_focus = match cur_list.first() {
											Ok(k) => At(k)
											Err(_) => Nowhere
										}
										cur_state = { focus: cur_focus, anchor: cur_focus, selected: cur_list }
										match FluentCollections.step_list_selection(keys, cur_state, Extended, props.visible_rows.max(1).to_u64(), ev) {
											Ok(next) => Set.from_list(next.selected)
											Err(_) => sel
										}
									},
								),
							)
					}
					act_attrs = match props.on_activate {
						Ignore => []
						Handle(act) => [
							Signals.on(
								"collection-activate",
								act.lift().from_payload_by(spec_selected_l, |sel_key, _| sel_key),
							),
						]
					}
					[nav_attr].concat(act_attrs)
				}

				header_h = if (props.columns.is_empty()) 0.0 else header_height
				scroll_layout = collection_scroll_layout(props.height, props.visible_rows, row_h, header_h + horizontal_scrollbar_gutter_dip)

				AdvancedPrimitives.virtual_scroll(
					{
						axis: Both,
						scrollbar: Gutter,
						row_height: Signals.const(row_h),
						window_start: vp.signal().map(|v| v.window_start()),
						overscan: 6,
						total_count: ExplicitCount(items_l.map(List.len)),
						layout: scroll_layout,
						paint: {
							fill: Token(GridBg),
							border: Token(GridBorder),
							border_width: Uniform(1.0),
							radius: 6.0,
							overflow: Clip,
						},
						on_window: vp.set_value(
							|cur, res| match res {
								Ok(ev) => cur.apply_event(ev)
								Err(_) => cur
							},
						),
						extra_attrs: [
							Signals.attr("spec-kind", "collection-viewport"),
							Signals.attr("focusable", "true"),
							Signals.attr("layout-grid-sync", "true"),
						].concat(vp_key_attrs),
					},
					header_elems.append(rows_elem),
				)
			},
		)

		var $root_attrs = Primitive.static_layout_attrs(root_layout)
		$root_attrs = $root_attrs.concat([
			Signals.attr("spec-kind", "list-view"),
			Signals.attr("density", collection_density_word(props.density)),
			Signals.attr_s("spec-label", props.label),
			Signals.attr_s("spec-selected", spec_selected_sig),
			Signals.attr_s("spec-sort", props.sort.map(FluentCollections.sort_word)),
			Signals.attr("a11y-role", if (is_table) "table" else "list"),
			Signals.attr_presence("a11y-name", props.label.map(non_empty_presence)),
			Signals.attr_presence("a11y-disabled", props.enabled.map(disabled_presence)),
			Signals.attr_s("a11y-row-count", row_keys_sig.map(|keys| keys.len().to_str())),
			Signals.attr("a11y-col-count", props.columns.len().max(1).to_str()),
			clear_attr,
		])
		if is_multi {
			$root_attrs = $root_attrs.append(Signals.attr("a11y-multiselectable", "true"))
		}
		$root_attrs = $root_attrs.concat(props.extra_attrs)

		Signals.element("prim-box", $root_attrs, [viewport])
	}

	## Pure-Roc virtualized Fluent 2 `tree_view` built on
	## `AdvancedPrimitives.virtual_scroll`. Flattens visible rows via
	## `flatten_tree_visible`, renders 24 DIP/level indentation + 24 DIP chevron
	## (`U+E70D`/`U+E76C`) + optional icon + label + optional badge/metadata/status,
	## emits full UIA `tree` / `tree-item` hierarchy attributes (`a11y-level`,
	## `a11y-expanded`, `a11y-pos-in-set`, `a11y-set-size`), and supports full
	## keyboard navigation (`step_tree_key`).
	tree_view : TreeViewProps(ctx), Signal(ctx, List(TreeItem)) -> Elem(ctx)
	tree_view = |props, items| {
		row_h = row_height_dip(props.density)
		flat_sig = items.map(flatten_tree_items)
		visible_rows_sig = flat_sig.map(|f| f.visible)
		spec_expanded_keys_sig = flat_sig.map(|f| f.expanded_keys)
		spec_all_keys_sig = flat_sig.map(|f| f.all_keys)
		spec_selected_sig = { sel: props.selected, rows: visible_rows_sig }.Signals.Signal.map(
			|{ sel, rows }| match sel {
				Selected(k) if rows.any(|r| r.row.key == k) => k
				_ => ""
			},
		)
		root_layout = collection_root_layout(props.height)
		clear_attr = Signals.on(
			"spec-select-clear",
			props.on_select.from_payload_by(Signals.const({}), |_, _| NoSelection),
		)

		viewport = Signals.state(
			AdvancedPrimitives.VirtualViewport.init({ initial_count: 48 }),
			|vp| {
				selected_l = props.selected.lift()
				enabled_l = props.enabled.lift()
				visible_rows_l = visible_rows_sig.lift()

				window_slice = { rows: visible_rows_l, v: vp.signal() }.Signals.Signal.map(
					|{ rows, v }| {
						win = v.window()
						rows.sublist({ start: win.start, len: win.count })
					},
				)

				rows_elem = Signals.each(
					window_slice.map(|slice| Signals.Rows.distinct(slice, |entry| entry.row.key)),
					|row_ref| {
						entry_sig = row_ref.item()
						r_key = entry_sig.map(|e| e.row.key)
						r_label = entry_sig.map(|e| e.label)
						r_selected = { rk: r_key, sel: selected_l.lift_row() }.Signals.Signal.map(
							|{ rk, sel }| match sel {
								Selected(s) => s == rk
								NoSelection => Bool.False
							},
						)
						make_r_sel = || props.on_select.lift().lift_row().from_payload_by(
							{ rk: r_key, on: enabled_l.lift_row() }.Signals.Signal,
							|{ rk, on }, _| if (on) Selected(rk) else NoSelection,
						)
						r_toggle_click = props.on_toggle.lift().lift_row().from_payload_by(
							entry_sig,
							|e, _| {
								key: e.row.key,
								expansion: if (e.row.is_expanded) Collapsed else Expanded,
							},
						)
						r_expand_h = props.on_toggle.lift().lift_row().from_payload_by(
							r_key,
							|rk, _| { key: rk, expansion: Expanded },
						)
						r_collapse_h = props.on_toggle.lift().lift_row().from_payload_by(
							r_key,
							|rk, _| { key: rk, expansion: Collapsed },
						)

						indent_elem = Signals.element(
							"prim-box",
							[
								Signals.attr_s("layout-w", entry_sig.map(|e| (e.row.depth * 24).to_str())),
								Signals.attr("layout-shrink", "0"),
							],
							[],
						)
						chevron_elem = Signals.when(
							entry_sig.map(|e| e.row.has_children),
							|| Signals.element(
								"prim-box",
								[
									Signals.attr("layout-w", "24"),
									Signals.attr("layout-h", "24"),
									Signals.attr("layout-align", "center"),
									Signals.attr("layout-justify", "center"),
									Signals.attr("layout-shrink", "0"),
									Signals.attr("radius", "4"),
									Signals.attr("hover-fill", "@subtle.secondary"),
									Signals.attr("cursor", "pointer"),
									Signals.attr("a11y-hidden", "true"),
									Signals.on_click(r_toggle_click),
								],
								[
									Signals.element(
										"prim-text",
										[
											Signals.attr("font-family", "Segoe Fluent Icons"),
											Signals.attr("font-size", "12"),
											Signals.attr("color", "@text.secondary"),
										],
										[Signals.text_s(entry_sig.map(|e| FluentCollections.tree_chevron_glyph(e.row)))],
									),
								],
							),
							|| Signals.element(
								"prim-box",
								[
									Signals.attr("layout-w", "24"),
									Signals.attr("layout-h", "24"),
									Signals.attr("layout-shrink", "0"),
									Signals.attr("pick", "none"),
									Signals.attr("a11y-hidden", "true"),
								],
								[],
							),
						)
						icon_elem = Signals.each(
							entry_sig.map(|e| Signals.Rows.distinct(tree_leading_slots(e), tree_leading_key)),
							|slot_ref| {
								slot_sig = slot_ref.item()
								Signals.element(
									"prim-box",
									[
										Signals.attr("layout-dir", "row"),
										Signals.attr("layout-align", "center"),
										Signals.attr("layout-shrink", "0"),
										Signals.attr("a11y-hidden", "true"),
									],
									[
										Signals.when(
											slot_sig.map(is_glyph_leading_slot),
											|| Signals.element(
												"prim-text",
												[
													Signals.attr("font-family", "Segoe Fluent Icons"),
													Signals.attr("font-size", "16"),
													Signals.attr_s("color", slot_sig.map(leading_slot_color)),
													Signals.attr("layout-shrink", "0"),
													Signals.attr("a11y-hidden", "true"),
												],
												[Signals.text_s(slot_sig.map(leading_slot_text))],
											),
											|| Signals.element(
												"prim-image",
												[
													Signals.attr_s("src", slot_sig.map(leading_slot_text)),
													Signals.attr("layout-w", "16"),
													Signals.attr("layout-h", "16"),
													Signals.attr("layout-shrink", "0"),
													Signals.attr("a11y-hidden", "true"),
												],
												[],
											),
										),
									],
								)
							},
						)
						pill_elem = Signals.element(
							"prim-box",
							[
								Signals.attr("layout-w", "3"),
								Signals.attr("layout-h", "16"),
								Signals.attr("radius", "1.5"),
								Signals.attr("layout-shrink", "0"),
								Signals.attr_s("fill", r_selected.map(|on| if (on) "@accent.default" else "#00000000")),
							],
							[],
						)
						label_elem = Signals.element(
							"prim-text",
							[
								Signals.attr("text-style", "body"),
								Signals.attr_s("color", entry_sig.map(|e| tone_token(e.tone))),
								Signals.attr("text-wrap", "ellipsis"),
								Signals.attr("layout-grow", "1"),
								Signals.attr("layout-min-w", "0"),
							],
							[Signals.text_s(r_label)],
						)
						trailing_elem = Signals.each(
							entry_sig.map(|e| Signals.Rows.distinct(tree_trailing_slots(e), tree_trailing_key)),
							|slot_ref| {
								slot_sig = slot_ref.item()
								Signals.element(
									"prim-box",
									[
										Signals.attr("layout-dir", "row"),
										Signals.attr("layout-align", "center"),
										Signals.attr("layout-shrink", "0"),
									],
									[
										Signals.when(
											slot_sig.map(is_badge_trailing_slot),
											|| Signals.element(
												"prim-box",
												[
													Signals.attr("layout-dir", "row"),
													Signals.attr("layout-align", "center"),
													Signals.attr("layout-justify", "center"),
													Signals.attr("layout-h", "19"),
													Signals.attr("layout-pad", "0,6"),
													Signals.attr("radius", "4"),
													Signals.attr("layout-shrink", "0"),
													Signals.attr_s("fill", slot_sig.map(trailing_badge_fill)),
												],
												[
													Signals.element(
														"prim-text",
														[
															Signals.attr("text-style", "caption"),
															Signals.attr_s("color", slot_sig.map(trailing_badge_text_color)),
														],
														[Signals.text_s(slot_sig.map(trailing_slot_text))],
													),
												],
											),
											|| Signals.when(
												slot_sig.map(is_meta_trailing_slot),
												|| Signals.element(
													"prim-text",
													[
														Signals.attr("text-style", "caption"),
														Signals.attr("color", "@text.secondary"),
														Signals.attr("text-tabular", "true"),
														Signals.attr("layout-shrink", "0"),
													],
													[Signals.text_s(slot_sig.map(trailing_slot_text))],
												),
												|| Signals.when(
													slot_sig.map(is_glyph_status_slot),
													|| Signals.element(
														"prim-text",
														[
															Signals.attr("font-family", "Segoe Fluent Icons"),
															Signals.attr("font-size", "14"),
															Signals.attr_s("color", slot_sig.map(trailing_status_color)),
															Signals.attr("layout-shrink", "0"),
															Signals.attr("a11y-hidden", "true"),
															Signals.attr_presence("tooltip", slot_sig.map(trailing_status_tooltip)),
														],
														[Signals.text_s(slot_sig.map(trailing_status_glyph))],
													),
													|| Signals.element(
														"prim-image",
														[
															Signals.attr_s("src", slot_sig.map(trailing_slot_text)),
															Signals.attr("layout-w", "14"),
															Signals.attr("layout-h", "14"),
															Signals.attr("layout-shrink", "0"),
															Signals.attr("a11y-hidden", "true"),
															Signals.attr_presence("tooltip", slot_sig.map(trailing_status_tooltip)),
														],
														[],
													),
												),
											),
										),
									],
								)
							},
						)
						a11y_name_sig = entry_sig.map(|e| FluentCollections.tree_row_a11y_name(e.label, e.badge, e.metadata))

						Signals.element(
							"prim-box",
							[
								Signals.attr("spec-kind", "tree-item"),
								Signals.attr_s("spec-row-key", r_key),
								Signals.attr_s(
									"spec-expanded",
									entry_sig.map(
										|e|
											if !e.row.has_children {
												"leaf"
											} else if e.row.is_expanded {
												"true"
											} else {
												"false"
											},
									),
								),
								Signals.attr("layout-dir", "row"),
								Signals.attr("layout-align", "center"),
								Signals.attr("layout-pad", "0,8,0,4"),
								Signals.attr("layout-gap", "8"),
								Signals.attr("layout-h", row_h.to_str()),
								Signals.attr("layout-w", "100%"),
								Signals.attr("radius", "4"),
								Signals.attr_s("fill", r_selected.map(|on| if (on) "@grid.row.selected" else "@grid.row.bg")),
								Signals.attr("hover-fill", "@grid.row.hover"),
								Signals.attr("cursor", "pointer"),
								Signals.attr_presence("tooltip", entry_sig.map(|e| non_empty_presence(e.tooltip))),
								Signals.attr("a11y-role", "tree-item"),
								Signals.attr_s("a11y-name", a11y_name_sig),
								Signals.attr_s("a11y-level", entry_sig.map(|e| (e.row.depth + 1).to_str())),
								Signals.attr_s("a11y-pos-in-set", entry_sig.map(|e| e.row.position.to_str())),
								Signals.attr_s("a11y-set-size", entry_sig.map(|e| e.row.set_size.to_str())),
								Signals.attr_presence(
									"a11y-expanded",
									entry_sig.map(|e| if (e.row.has_children) Present(bool_word(e.row.is_expanded)) else Absent),
								),
								Signals.attr_s("a11y-selected", r_selected.map(bool_word)),
								Signals.attr_s(
									"a11y-actions",
									entry_sig.map(|e| if (e.row.has_children) "select,click,expand,collapse" else "select,click"),
								),
								Signals.on_click(make_r_sel()),
								Signals.on("a11y-select", make_r_sel()),
								Signals.on("a11y-expand", r_expand_h),
								Signals.on("a11y-collapse", r_collapse_h),
							],
							[pill_elem, indent_elem, chevron_elem, icon_elem, label_elem, trailing_elem],
						)
					},
				)

				tree_nav_ctx = { rows: visible_rows_l, sel: selected_l, on: enabled_l }.Signals.Signal
				key_select_h = props.on_select.lift().from_payload_by(
					tree_nav_ctx,
					|{ rows, sel, on }, payload| {
						if !on {
							return sel
						}
						ev = match Primitive.decode_key(payload) {
							Ok(k) => k
							Err(_) => return sel
						}
						cur_key = match sel {
							Selected(k) => k
							NoSelection => ""
						}
						vrows = fresh_map(rows, |e| e.row)
						match FluentCollections.step_tree_key(vrows, cur_key, ev) {
							Ok(Focus(next_k)) | Ok(Select(next_k)) => Selected(next_k)
							_ => sel
						}
					},
				)
				key_expand_h = props.on_toggle.lift().from_payload_by(
					tree_nav_ctx,
					|{ sel, on, .. }, _| {
						cur_key = match sel {
							Selected(k) => k
							NoSelection => ""
						}
						if !on or cur_key.is_empty() {
							{ key: "", expansion: Expanded }
						} else {
							{ key: cur_key, expansion: Expanded }
						}
					},
				)
				key_collapse_h = props.on_toggle.lift().from_payload_by(
					tree_nav_ctx,
					|{ sel, on, .. }, _| {
						cur_key = match sel {
							Selected(k) => k
							NoSelection => ""
						}
						if !on or cur_key.is_empty() {
							{ key: "", expansion: Collapsed }
						} else {
							{ key: cur_key, expansion: Collapsed }
						}
					},
				)

				scroll_layout = collection_scroll_layout(props.height, props.visible_rows, row_h, 0.0)

				AdvancedPrimitives.virtual_scroll(
					{
						axis: Y,
						scrollbar: Gutter,
						row_height: Signals.const(row_h),
						window_start: vp.signal().map(|v| v.window_start()),
						overscan: 6,
						total_count: ExplicitCount(visible_rows_l.map(List.len)),
						layout: scroll_layout,
						paint: {
							fill: Token(GridBg),
							border: Token(GridBorder),
							border_width: Uniform(1.0),
							radius: 6.0,
							overflow: Clip,
						},
						on_window: vp.set_value(
							|cur, res| match res {
								Ok(ev) => cur.apply_event(ev)
								Err(_) => cur
							},
						),
						extra_attrs: [
							Signals.attr("spec-kind", "collection-viewport"),
							Signals.attr("focusable", "true"),
							Signals.on("key-down", key_select_h),
							Signals.on("collection-expand", key_expand_h),
							Signals.on("collection-collapse", key_collapse_h),
						],
					},
					[rows_elem],
				)
			},
		)

		root_attrs = Primitive.static_layout_attrs(root_layout)
			.concat([
				Signals.attr("spec-kind", "tree-view"),
				Signals.attr("density", collection_density_word(props.density)),
				Signals.attr_s("spec-label", props.label),
				Signals.attr_s("spec-selected", spec_selected_sig),
				Signals.attr_s("spec-expanded-keys", spec_expanded_keys_sig),
				Signals.attr_s("spec-all-keys", spec_all_keys_sig),
				Signals.attr("a11y-role", "tree"),
				Signals.attr_presence("a11y-name", props.label.map(non_empty_presence)),
				Signals.attr_presence("a11y-disabled", props.enabled.map(disabled_presence)),
				clear_attr,
			])
			.concat(props.extra_attrs)

		Signals.element("prim-box", root_attrs, [viewport])
	}

	## Pure-Roc virtualized multi-column hierarchical `tree_grid` built on
	## `AdvancedPrimitives.virtual_scroll`, `layout-grid-tracks`, and
	## `layout-sticky`. Emits `a11y-role="tree-grid"` with 1-based `a11y-level`,
	## `a11y-expanded`, sticky sortable column headers, indentation + chevrons
	## in the leading column, and typed `ListCell` presentation in every column.
	tree_grid : TreeGridProps(ctx), Signal(ctx, List(TreeGridNode)) -> Elem(ctx)
	tree_grid = |props, nodes| {
		row_h = row_height_dip(props.density)
		tracks = encode_column_tracks_with(props.columns, Bool.True)
		total_min_w = columns_min_width_dip(props.columns, Bool.True)
		flat_sig = nodes.map(flatten_tree_grid_nodes)
		visible_rows_sig = flat_sig.map(|f| f.visible)
		spec_expanded_keys_sig = flat_sig.map(|f| f.expanded_keys)
		spec_all_keys_sig = flat_sig.map(|f| f.all_keys)
		spec_selected_sig = { sel: props.selected, rows: visible_rows_sig }.Signals.Signal.map(
			|{ sel, rows }| match sel {
				Selected(k) if rows.any(|r| r.row.key == k) => k
				_ => ""
			},
		)
		root_layout = collection_root_layout(props.height)
		clear_attr = Signals.on(
			"spec-select-clear",
			props.on_select.from_payload_by(Signals.const({}), |_, _| NoSelection),
		)

		viewport = Signals.state(
			AdvancedPrimitives.VirtualViewport.init({ initial_count: 48 }),
			|vp| {
				selected_l = props.selected.lift()
				sort_l = props.sort.lift()
				enabled_l = props.enabled.lift()
				visible_rows_l = visible_rows_sig.lift()
				spec_selected_l = spec_selected_sig.lift()

				header_elems =
					if props.columns.is_empty() {
						[]
					} else {
						[build_column_header_bar(props.columns, tracks, total_min_w, sort_l, props.on_sort, enabled_l)]
					}

				window_slice = { rows: visible_rows_l, v: vp.signal() }.Signals.Signal.map(
					|{ rows, v }| {
						win = v.window()
						rows.sublist({ start: win.start, len: win.count })
					},
				)

				rows_elem = Signals.each(
					window_slice.map(|slice| Signals.Rows.distinct(slice, |entry| entry.row.key)),
					|row_ref| {
						entry_sig = row_ref.item()
						r_key = entry_sig.map(|e| e.row.key)
						r_name = entry_sig.map(
							|e| match e.cells.first() {
								Ok(c) => c.text
								Err(_) => e.row.key
							},
						)
						r_selected = { rk: r_key, sel: selected_l.lift_row() }.Signals.Signal.map(
							|{ rk, sel }| match sel {
								Selected(s) => s == rk
								NoSelection => Bool.False
							},
						)
						make_r_sel = || props.on_select.lift().lift_row().from_payload_by(
							{ rk: r_key, on: enabled_l.lift_row() }.Signals.Signal,
							|{ rk, on }, _| if (on) Selected(rk) else NoSelection,
						)
						r_toggle_click = props.on_toggle.lift().lift_row().from_payload_by(
							entry_sig,
							|e, _| {
								key: e.row.key,
								expansion: if (e.row.is_expanded) Collapsed else Expanded,
							},
						)
						r_expand_h = props.on_toggle.lift().lift_row().from_payload_by(
							r_key,
							|rk, _| { key: rk, expansion: Expanded },
						)
						r_collapse_h = props.on_toggle.lift().lift_row().from_payload_by(
							r_key,
							|rk, _| { key: rk, expansion: Collapsed },
						)
						r_dblclick_attrs = match props.on_activate {
							Ignore => []
							Handle(act) => [
								Signals.on("double-click", act.lift().lift_row().from_payload_by(r_key, |rk, _| rk)),
							]
						}
						r_cells = build_tree_grid_cells(props.columns, props.cell_font, entry_sig, r_selected, r_toggle_click)

						Signals.element(
							"prim-box",
							[
								Signals.attr("spec-kind", "tree-item"),
								Signals.attr_s("spec-row-key", r_key),
								Signals.attr_s(
									"spec-expanded",
									entry_sig.map(
										|e|
											if !e.row.has_children {
												"leaf"
											} else if e.row.is_expanded {
												"true"
											} else {
												"false"
											},
									),
								),
								Signals.attr("layout-display", "grid"),
								Signals.attr("layout-grid-tracks", tracks),
								Signals.attr("layout-h", row_h.to_str()),
								Signals.attr("layout-w", "100%"),
								Signals.attr("layout-min-w", total_min_w.to_str()),
								Signals.attr_s("fill", r_selected.map(|on| if (on) "@grid.row.selected" else "@grid.row.bg")),
								Signals.attr("hover-fill", "@grid.row.hover"),
								Signals.attr("cursor", "pointer"),
								Signals.attr("a11y-role", "row"),
								Signals.attr_s("a11y-name", r_name),
								Signals.attr_s("a11y-level", entry_sig.map(|e| (e.row.depth + 1).to_str())),
								Signals.attr_s("a11y-pos-in-set", entry_sig.map(|e| e.row.position.to_str())),
								Signals.attr_s("a11y-set-size", entry_sig.map(|e| e.row.set_size.to_str())),
								Signals.attr_presence(
									"a11y-expanded",
									entry_sig.map(|e| if (e.row.has_children) Present(bool_word(e.row.is_expanded)) else Absent),
								),
								Signals.attr_s("a11y-selected", r_selected.map(bool_word)),
								Signals.attr_s(
									"a11y-actions",
									entry_sig.map(|e| if (e.row.has_children) "select,click,expand,collapse" else "select,click"),
								),
								Signals.on_click(make_r_sel()),
								Signals.on("a11y-select", make_r_sel()),
								Signals.on("a11y-expand", r_expand_h),
								Signals.on("a11y-collapse", r_collapse_h),
							].concat(r_dblclick_attrs),
							r_cells,
						)
					},
				)

				tree_nav_ctx = { rows: visible_rows_l, sel: selected_l, on: enabled_l }.Signals.Signal
				key_select_h = props.on_select.lift().from_payload_by(
					tree_nav_ctx,
					|{ rows, sel, on }, payload| {
						if !on {
							return sel
						}
						ev = match Primitive.decode_key(payload) {
							Ok(k) => k
							Err(_) => return sel
						}
						cur_key = match sel {
							Selected(k) => k
							NoSelection => ""
						}
						vrows = fresh_map(rows, |e| e.row)
						match FluentCollections.step_tree_key(vrows, cur_key, ev) {
							Ok(Focus(next_k)) | Ok(Select(next_k)) => Selected(next_k)
							_ => sel
						}
					},
				)
				act_attrs = match props.on_activate {
					Ignore => []
					Handle(act) => [
						Signals.on("collection-activate", act.lift().from_payload_by(spec_selected_l, |k, _| k)),
					]
				}

				header_h = if (props.columns.is_empty()) 0.0 else header_height
				scroll_layout = collection_scroll_layout(props.height, props.visible_rows, row_h, header_h + horizontal_scrollbar_gutter_dip)

				AdvancedPrimitives.virtual_scroll(
					{
						axis: Both,
						scrollbar: Gutter,
						row_height: Signals.const(row_h),
						window_start: vp.signal().map(|v| v.window_start()),
						overscan: 6,
						total_count: ExplicitCount(visible_rows_l.map(List.len)),
						layout: scroll_layout,
						paint: {
							fill: Token(GridBg),
							border: Token(GridBorder),
							border_width: Uniform(1.0),
							radius: 6.0,
							overflow: Clip,
						},
						on_window: vp.set_value(
							|cur, res| match res {
								Ok(ev) => cur.apply_event(ev)
								Err(_) => cur
							},
						),
						extra_attrs: [
							Signals.attr("spec-kind", "collection-viewport"),
							Signals.attr("focusable", "true"),
							Signals.attr("layout-grid-sync", "true"),
							Signals.on("key-down", key_select_h),
						].concat(act_attrs),
					},
					header_elems.append(rows_elem),
				)
			},
		)

		root_attrs = Primitive.static_layout_attrs(root_layout)
			.concat([
				Signals.attr("spec-kind", "tree-grid"),
				Signals.attr("density", collection_density_word(props.density)),
				Signals.attr_s("spec-label", props.label),
				Signals.attr_s("spec-selected", spec_selected_sig),
				Signals.attr_s("spec-sort", props.sort.map(FluentCollections.sort_word)),
				Signals.attr_s("spec-expanded-keys", spec_expanded_keys_sig),
				Signals.attr_s("spec-all-keys", spec_all_keys_sig),
				Signals.attr("a11y-role", "tree-grid"),
				Signals.attr_presence("a11y-name", props.label.map(non_empty_presence)),
				Signals.attr_presence("a11y-disabled", props.enabled.map(disabled_presence)),
				Signals.attr_s("a11y-row-count", visible_rows_sig.map(|rows| rows.len().to_str())),
				Signals.attr("a11y-col-count", props.columns.len().max(1).to_str()),
				clear_attr,
			])
			.concat(props.extra_attrs)

		Signals.element("prim-box", root_attrs, [viewport])
	}

	# --- Pure helpers (exported for unit testing) ---

	## Resolve column widths in DIPs for `available` DIPs of width.
	compute_column_widths : List(Column), List(ColumnOverride), U32 -> List(U32)
	compute_column_widths = |columns, overrides, available| {
		plans = fresh_map(columns, |column| column_plan(column, overrides))
		var $reserved = 0.U64
		var $total_weight = 0.U64
		var $last_grow = NoGrow
		var $index = 0.U64
		for plan in plans {
			match plan {
				Sized(width) => {
					$reserved = $reserved + width
				}
				Grow(grow) => {
					$reserved = $reserved + grow.min
					$total_weight = $total_weight + grow.weight
					$last_grow = GrowAt($index)
				}
			}
			$index = $index + 1
		}
		room = available.to_u64()
		spare = if (room > $reserved) room - $reserved else 0
		var $given = 0.U64
		var $widths = List.with_capacity(plans.len())
		$index = 0
		for plan in plans {
			width = match plan {
				Sized(fixed) => fixed
				Grow(grow) => {
					share = if $last_grow == GrowAt($index) {
						spare - $given
					} else {
						((spare.to_u128() * grow.weight.to_u128()) // $total_weight.to_u128()).to_u64_wrap()
					}
					$given = $given + share
					grow.min + share
				}
			}
			$widths = $widths.append(width.min(max_u32).to_u32_wrap())
			$index = $index + 1
		}
		$widths
	}

	## Flatten a flat tree description into its visible rows.
	flatten_tree_visible : List(TreeEntry) -> Try(List(VisibleTreeRow), TreeError)
	flatten_tree_visible = |entries| {
		var $known = Set.empty()
		for entry in entries {
			if entry.key.is_empty() {
				return Err(EmptyKey)
			}
			if $known.contains(entry.key) {
				return Err(DuplicateKey(entry.key))
			}
			$known = $known.insert(entry.key)
		}
		var $roots = []
		var $children = Dict.empty()
		for entry in entries {
			match entry.parent {
				Root => {
					$roots = $roots.append(entry)
				}
				ChildOf(owner) => {
					if !$known.contains(owner) {
						return Err(MissingParent({ key: entry.key, parent: owner }))
					}
					$children = $children.insert(owner, ($children.get(owner) ?? []).append(entry))
				}
			}
		}
		children_of = |key| $children.get(key) ?? []

		var $reached = Set.empty()
		var $pending = $roots
		while !$pending.is_empty() {
			match $pending.last() {
				Ok(entry) => {
					$pending = $pending.drop_last(1).concat(children_of(entry.key))
					$reached = $reached.insert(entry.key)
				}
				Err(_) => {
					$pending = []
				}
			}
		}
		for entry in entries {
			if !$reached.contains(entry.key) {
				return Err(Cycle(entry.key))
			}
		}

		var $rows = List.with_capacity(entries.len())
		var $stack = sibling_frames($roots, 0)
		while !$stack.is_empty() {
			match $stack.last() {
				Ok(frame) => {
					entry = frame.entry
					kids = children_of(entry.key)
					has_children = !kids.is_empty()
					is_expanded = has_children and entry.expanded
					$rows = $rows.append({
						key: entry.key,
						parent: entry.parent,
						depth: frame.depth,
						has_children,
						is_expanded,
						position: frame.position,
						set_size: frame.set_size,
					})
					$stack = $stack.drop_last(1)
					if is_expanded {
						$stack = $stack.concat(sibling_frames(kids, frame.depth + 1))
					}
				}
				Err(_) => {
					$stack = []
				}
			}
		}
		Ok($rows)
	}

	## Apply a ListView keyboard navigation or selection key press.
	step_list_selection : List(Str), ListSelection, ListSelectionMode, U64, Primitive.KeyEvent -> Try(ListSelection, [Ignored])
	step_list_selection = |keys, state, mode, page_size, key_ev| {
		count = keys.len()
		if count == 0 or key_ev.mods.alt or key_ev.mods.meta {
			return Err(Ignored)
		}
		ctrl = key_ev.mods.ctrl
		shift = key_ev.mods.shift
		last = count - 1
		page = page_size.max(1)
		current = match state.focus {
			At(key) => key_index(keys, key)
			Nowhere => Missing
		}
		gesture = match (key_ev.key, current) {
			("Home", _) => MoveTo(0)
			("End", _) => MoveTo(last)
			("ArrowDown", Found(i)) => MoveTo((i + 1).min(last))
			("ArrowUp", Found(i)) => MoveTo(if (i == 0) 0 else i - 1)
			("PageDown", Found(i)) => MoveTo((i + page).min(last))
			("PageUp", Found(i)) => MoveTo(if (i > page) i - page else 0)
			("ArrowDown", Missing) | ("ArrowUp", Missing) | ("PageDown", Missing) | ("PageUp", Missing) => MoveTo(0)
			("a", _) | ("A", _) if ctrl => SelectAll
			(name, _) if is_activation_key(name) => Primary
			_ => return Err(Ignored)
		}
		match gesture {
			MoveTo(target_at) => {
				target = keys.get(target_at) ? |_| Ignored
				Ok(move_list_focus(keys, state, mode, target, ctrl, shift))
			}
			Primary =>
				match state.focus {
					At(target) if keys.contains(target) => Ok(primary_list_gesture(keys, state, mode, target, ctrl, shift))
					_ => Err(Ignored)
				}
			SelectAll =>
				match mode {
					Single => Err(Ignored)
					Multiple | Extended => {
						all_selected = keys.all(|key| state.selected.contains(key))
						Ok({ ..state, selected: if (all_selected) [] else keys })
					}
				}
		}
	}

	## Apply a TreeView or TreeGrid key press to the focused visible row.
	step_tree_key : List(VisibleTreeRow), Str, Primitive.KeyEvent -> Try(TreeKeyAction, [Ignored])
	step_tree_key = |rows, focused, key_ev| {
		if key_ev.mods.alt or key_ev.mods.meta or key_ev.mods.shift {
			return Err(Ignored)
		}
		count = rows.len()
		if count == 0 {
			return Err(Ignored)
		}
		last = count - 1
		current = tree_row_index(rows, focused)
		ctrl = key_ev.mods.ctrl
		match (key_ev.key, current) {
			("Home", _) => focus_tree_row(rows, 0)
			("End", _) => focus_tree_row(rows, last)
			("ArrowDown", Missing) | ("ArrowUp", Missing) => focus_tree_row(rows, 0)
			("ArrowDown", Found(i)) => if (i < last) focus_tree_row(rows, i + 1) else Err(Ignored)
			("ArrowUp", Found(i)) => if (i > 0) focus_tree_row(rows, i - 1) else Err(Ignored)
			(_, Found(_)) if ctrl => Err(Ignored)
			("ArrowRight", Found(i)) => {
				row = rows.get(i) ? |_| Ignored
				if !row.has_children {
					Err(Ignored)
				} else if !row.is_expanded {
					Ok(Expand(row.key))
				} else {
					child = rows.get(i + 1) ? |_| Ignored
					if (child.depth == row.depth + 1) Ok(Focus(child.key)) else Err(Ignored)
				}
			}
			("ArrowLeft", Found(i)) => {
				row = rows.get(i) ? |_| Ignored
				if row.has_children and row.is_expanded {
					Ok(Collapse(row.key))
				} else {
					match row.parent {
						Root => Err(Ignored)
						ChildOf(owner) => Ok(Focus(owner))
					}
				}
			}
			("*", Found(i)) => {
				row = rows.get(i) ? |_| Ignored
				if (row.has_children) Ok(ExpandSubtree(row.key)) else Err(Ignored)
			}
			(name, Found(i)) if is_activation_key(name) => {
				row = rows.get(i) ? |_| Ignored
				Ok(Select(row.key))
			}
			_ => Err(Ignored)
		}
	}

	## Segoe Fluent Icons sort chevron (`U+E70E` ascending, `U+E70D` descending).
	header_sort_glyph : Str, ColumnSort -> Str
	header_sort_glyph = |key, sort| match sort {
		Ascending(sorted) if sorted == key => "\u(E70E)"
		Descending(sorted) if sorted == key => "\u(E70D)"
		_ => ""
	}

	## Spoken sort state for a column header's UIA HelpText.
	header_sort_status : Str, ColumnSort -> Str
	header_sort_status = |key, sort| match sort {
		Ascending(sorted) if sorted == key => "Sorted ascending"
		Descending(sorted) if sorted == key => "Sorted descending"
		_ => ""
	}

	## Segoe Fluent Icons tree chevron (`U+E70D` expanded, `U+E76C` collapsed).
	tree_chevron_glyph : VisibleTreeRow -> Str
	tree_chevron_glyph = |row|
		if !row.has_children {
			""
		} else if row.is_expanded {
			"\u(E70D)"
		} else {
			"\u(E76C)"
		}

	## Left offset in DIPs of a tree row's content (`4 + 24 * depth + 40`).
	tree_content_offset : U32 -> U32
	tree_content_offset = |depth| 4 + 24 * depth + 40

	## Compose the accessible name of a tree row from its label, optional badge label, and optional metadata.
	tree_row_a11y_name : Str, TreeItemBadge, Str -> Str
	tree_row_a11y_name = |label, badge, metadata| {
		var $parts = [label]
		match badge {
			Badge({ label: badge_label, .. }) if !badge_label.is_empty() => {
				$parts = $parts.append(badge_label)
			}
			_ => {}
		}
		if !metadata.is_empty() {
			$parts = $parts.append(metadata)
		}
		Str.join_with($parts, ", ")
	}

	## Subtle pill fill token for a tree item badge (`@subtle.secondary` for `Secondary`).
	tree_badge_fill_token : SemanticTone -> Str
	tree_badge_fill_token = |tone| match tone {
		Primary => "@badge.primary.fill"
		Secondary => "@subtle.secondary"
		Accent => "@badge.accent.fill"
		Positive => "@badge.success.fill"
		Warning => "@badge.warning.fill"
		Critical => "@badge.critical.fill"
	}

	## Readable text token for a tree item badge (`@text.secondary` for `Secondary`).
	tree_badge_text_token : SemanticTone -> Str
	tree_badge_text_token = |tone| match tone {
		Primary => "@badge.primary.text"
		Secondary => "@text.secondary"
		Accent => "@badge.accent.text"
		Positive => "@badge.success.text"
		Warning => "@badge.warning.text"
		Critical => "@badge.critical.text"
	}

	## Sort indicator string (`""`, `+key`, `-key`).
	sort_word : ColumnSort -> Str
	sort_word = |sort| match sort {
		Unsorted => ""
		Ascending(key) => "+${key}"
		Descending(key) => "-${key}"
	}

	## Encode column declarations into a diagnostic string.
	encode_columns : List(Column) -> Str
	encode_columns = |columns|
		Str.join_with(
			fresh_map(
				columns,
				|column| Str.join_with(
					[
						escape_field(column.key),
						column_width_word(column.width),
						column.min_width.to_str(),
						align_word(column.align),
						numerals_word(column.numerals),
						escape_field(column.heading),
					],
					",",
				),
			),
			";",
		)

	## Decode a toggle payload: `1<key>` expands, `0<key>` collapses.
	decode_tree_toggle : Str -> TreeExpansion
	decode_tree_toggle = |payload|
		if payload.starts_with("1") {
			{ key: payload.drop_prefix("1"), expansion: Expanded }
		} else {
			{ key: payload.drop_prefix("0"), expansion: Collapsed }
		}

	## Encode a toggle request as `1<key>` or `0<key>`.
	encode_tree_toggle : TreeExpansion -> Str
	encode_tree_toggle = |request| match request.expansion {
		Expanded => "1${request.key}"
		Collapsed => "0${request.key}"
	}
}

# --- Private constants & pure-Roc rendering helpers ---

default_column_width : U64
default_column_width = 120

max_u32 : U64
max_u32 = 4294967295

header_height : F32
header_height = 32.0

## Height (DIPs) reserved for the horizontal scrollbar gutter when `axis: Both, scrollbar: Gutter`.
horizontal_scrollbar_gutter_dip : F32
horizontal_scrollbar_gutter_dip = 12.0

row_height_dip : FluentCollections.Density -> F32
row_height_dip = |density| match density {
	Compact => 28.0
	Standard => 32.0
	Comfortable => 40.0
}

bool_word : Bool -> Str
bool_word = |value| if (value) "true" else "false"

non_empty_presence : Str -> [Absent, Present(Str)]
non_empty_presence = |s| if (s.is_empty()) Absent else Present(s)

disabled_presence : Bool -> [Absent, Present(Str)]
disabled_presence = |on| if (on) Absent else Present("true")

fresh_map : List(item), (item -> out) -> List(out)
fresh_map = |items, make| items.fold(List.with_capacity(items.len()), |built, item| built.append(make(item)))

is_activation_key : Str -> Bool
is_activation_key = |key| key == "Enter" or key == " " or key == "Space"

collection_root_layout : FluentCollections.ControlHeight -> Primitive.Layout
collection_root_layout = |height| match height {
	Fill => Primitive.Layout.{ dir: Column, w: Pct(100.0), grow: 1.0, min_w: Px(0.0), min_h: Px(0.0) }
	AutoRows | Fixed(_) => Primitive.Layout.{ dir: Column, w: Pct(100.0), min_w: Px(0.0) }
}

collection_scroll_layout : FluentCollections.ControlHeight, U32, F32, F32 -> Primitive.Layout
collection_scroll_layout = |height, visible_rows, row_h, extra_h| match height {
	Fill => Primitive.Layout.{ grow: 1.0, min_h: Px(0.0), w: Pct(100.0) }
	Fixed(px) => Primitive.Layout.{ h: Px(px.max(48).to_f32()), w: Pct(100.0) }
	AutoRows => Primitive.Layout.{ h: Px(visible_rows.max(1).to_f32() * row_h + extra_h + 2.0), w: Pct(100.0) }
}

tree_grid_first_col_min_dip : F32
tree_grid_first_col_min_dip = 100.0

column_min_width_dip : FluentCollections.Column, F32 -> F32
column_min_width_dip = |col, floor_dip| {
	min_w = col.min_width.max(20).to_f32().max(floor_dip)
	match col.width {
		Fixed(dip) => dip.to_f32().max(min_w)
		Auto => min_w.max(80.0)
		FitContent => min_w
		Fill => min_w
		Weighted(_) => min_w
	}
}

columns_min_width_dip : List(FluentCollections.Column), Bool -> F32
columns_min_width_dip = |columns, is_tree_grid| {
	var $sum = 0.0.F32
	var $idx = 0.U64
	for col in columns {
		floor_dip = if (is_tree_grid and $idx == 0) tree_grid_first_col_min_dip else 20.0
		$sum = $sum + column_min_width_dip(col, floor_dip)
		$idx = $idx + 1
	}
	$sum
}

encode_column_tracks_with : List(FluentCollections.Column), Bool -> Str
encode_column_tracks_with = |columns, is_tree_grid| {
	if columns.is_empty() {
		return "minmax(0,1fr)"
	}
	var $tracks = List.with_capacity(columns.len())
	var $idx = 0.U64
	for col in columns {
		floor_dip = if (is_tree_grid and $idx == 0) tree_grid_first_col_min_dip else 20.0
		min_w = col.min_width.max(20).to_f32().max(floor_dip)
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

encode_column_tracks : List(FluentCollections.Column) -> Str
encode_column_tracks = |columns| encode_column_tracks_with(columns, Bool.False)

build_column_header_bar :
	List(FluentCollections.Column), Str, F32, Signal(Signals.In(ctx, s), FluentCollections.ColumnSort), [Ignore, Handle(HandlerOf(ctx, Str))], Signal(Signals.In(ctx, s), Bool) -> Elem(Signals.In(ctx, s))
build_column_header_bar = |columns, tracks, total_min_w, sort_l, on_sort, enabled_l| {
	sortable = match on_sort {
		Handle(_) => Bool.True
		Ignore => Bool.False
	}
	var $cells = List.with_capacity(columns.len())
	var $idx = 0.U64
	for col in columns {
		col_key = col.key
		col_idx = $idx
		click_attrs = match on_sort {
			Ignore => []
			Handle(handler) => [
				Signals.on_click(
					handler.lift().from_payload_by(
						enabled_l,
						|on, _| if (on) col_key else "",
					),
				),
				Signals.attr("cursor", "pointer"),
				Signals.attr("hover-fill", "@grid.header.hover"),
				Signals.attr("pressed-fill", "@grid.header.pressed"),
			]
		}
		a11y_sort = sort_l.map(
			|s| match s {
				Ascending(k) if k == col_key => "ascending"
				Descending(k) if k == col_key => "descending"
				_ => "none"
			},
		)
		glyph_sig = sort_l.map(|s| FluentCollections.header_sort_glyph(col_key, s))
		is_start_align = col.align == Start
		header_cell = Signals.element(
			"prim-box",
			[
				Signals.attr("spec-kind", "collection-column-header"),
				Signals.attr("spec-col-key", col_key),
				Signals.attr("layout-dir", "row"),
				Signals.attr("layout-align", "center"),
				Signals.attr("layout-justify", align_word(col.align)),
				Signals.attr("layout-pad", if (col_idx == 0) "0,8" else "0,4"),
				Signals.attr("layout-h", "100%"),
				Signals.attr("layout-min-w", "0"),
				Signals.attr("clip", "true"),
				Signals.attr("fill", "@grid.header.bg"),
				Signals.attr("a11y-role", "column-header"),
				Signals.attr("a11y-name", col.heading),
				Signals.attr("a11y-col-index", col_idx.to_str()),
				Signals.attr_s("a11y-sort", a11y_sort),
			].concat(if (sortable) click_attrs else []),
			[
				Signals.element(
					"prim-text",
					[
						Signals.attr("text-style", "caption-strong"),
						Signals.attr("color", "@grid.header.text"),
						Signals.attr("text-align", align_word(col.align)),
						Signals.attr("text-numerals", numerals_word(col.numerals)),
						Signals.attr("text-wrap", "ellipsis"),
						Signals.attr(if (is_start_align) "layout-grow" else "layout-shrink", "1"),
						Signals.attr("layout-min-w", "0"),
					],
					[Signals.text(col.heading)],
				),
				Signals.when(
					glyph_sig.map(|g| !g.is_empty()),
					|| Signals.element(
						"prim-box",
						[
							Signals.attr("layout-pad", "0,0,0,4"),
							Signals.attr("layout-shrink", "0"),
						],
						[
							Signals.element(
								"prim-text",
								[
									Signals.attr("font-family", "Segoe Fluent Icons"),
									Signals.attr("font-size", "10"),
									Signals.attr("color", "@grid.header.text"),
									Signals.attr("a11y-hidden", "true"),
								],
								[Signals.text_s(glyph_sig)],
							),
						],
					),
					|| Signals.element("prim-box", [Signals.attr("layout-w", "0"), Signals.attr("layout-h", "0")], []),
				),
			],
		)
		$cells = $cells.append(header_cell)
		$idx = $idx + 1
	}
	Signals.element(
		"prim-box",
		[
			Signals.attr("layout-display", "grid"),
			Signals.attr("layout-grid-tracks", tracks),
			Signals.attr("layout-h", header_height.to_str()),
			Signals.attr("layout-w", "100%"),
			Signals.attr("layout-min-w", total_min_w.to_str()),
			Signals.attr("layout-sticky", "top"),
			Signals.attr("fill", "@grid.header.bg"),
			Signals.attr("border-color", "@grid.line"),
			Signals.attr("border-width", "0,0,1,0"),
			Signals.attr("a11y-role", "header"),
		],
		$cells,
	)
}

list_item_key : FluentCollections.ListItem -> Str
list_item_key = |it| match it {
	ListRow(r) => r.key
	ListGroup(g) => "group:${g.key}"
}

extract_list_row_keys : List(FluentCollections.ListItem) -> List(Str)
extract_list_row_keys = |items| {
	var $keys = List.with_capacity(items.len())
	for it in items {
		match it {
			ListRow(r) => {
				$keys = $keys.append(r.key)
			}
			ListGroup(_) => {}
		}
	}
	$keys
}

build_list_row_cells :
	List(FluentCollections.Column), FluentCollections.CellFont, Signal(ctx, FluentCollections.ListItem), Signal(ctx, Bool), Bool -> List(Elem(ctx))
build_list_row_cells = |columns, table_font, item_sig, selected_sig, is_table| {
	col_list = if (columns.is_empty()) [FluentCollections.Column.{ key: "value", heading: "" }] else columns
	var $cells = List.with_capacity(col_list.len())
	var $idx = 0.U64
	for col in col_list {
		c_idx = $idx
		cell_sig = item_sig.map(
			|it| match it {
				ListRow(r) => r.cells.get(c_idx) ?? FluentCollections.ListCell.{ text: "" }
				ListGroup(_) => FluentCollections.ListCell.{ text: "" }
			},
		)
		leading_elems =
			if c_idx == 0 {
				pill = Signals.element(
					"prim-box",
					[
						Signals.attr("layout-w", "3"),
						Signals.attr("layout-h", "16"),
						Signals.attr("radius", "1.5"),
						Signals.attr("layout-shrink", "0"),
						Signals.attr_s("fill", selected_sig.map(|on| if (on) "@accent.default" else "#00000000")),
					],
					[],
				)
				icon_sig = item_sig.map(
					|it| match it {
						ListRow(r) => r.icon
						ListGroup(_) => ""
					},
				)
				[pill, render_optional_icon(icon_sig)]
			} else {
				[]
			}
		cell_text_elem = render_styled_cell(cell_sig, col.align, col.numerals, resolve_cell_font(col.font, table_font))
		a11y_attrs =
			if is_table {
				[
					Signals.attr("a11y-role", "cell"),
					Signals.attr("a11y-col-index", c_idx.to_str()),
					Signals.attr_s("a11y-value-text", cell_sig.map(|c| c.text)),
				]
			} else {
				[]
			}
		$cells = $cells.append(
			Signals.element(
				"prim-box",
				[
					Signals.attr("layout-dir", "row"),
					Signals.attr("layout-align", "center"),
					Signals.attr("layout-pad", if (c_idx == 0) "0,8,0,4" else "0,4"),
					Signals.attr("layout-gap", "6"),
					Signals.attr("layout-w", "100%"),
					Signals.attr("layout-h", "100%"),
					Signals.attr("layout-min-w", "0"),
					Signals.attr("clip", "true"),
					Signals.attr_s("fill", cell_sig.map(|c| cell_bg_fill_token(c.presentation))),
					Signals.attr("border-color", "@grid.line"),
					Signals.attr_s("border-width", cell_sig.map(|c| if (is_heat_presentation(c.presentation)) "0" else "0,0,1,0")),
					Signals.attr_presence("tooltip", cell_sig.map(|c| non_empty_presence(c.tooltip))),
					Signals.attr_presence("a11y-description", cell_sig.map(|c| non_empty_presence(c.tooltip))),
				].concat(a11y_attrs),
				leading_elems.append(cell_text_elem),
			),
		)
		$idx = $idx + 1
	}
	$cells
}

build_tree_grid_cells :
	List(FluentCollections.Column), FluentCollections.CellFont, Signal(ctx, FlatTreeGridRow), Signal(ctx, Bool), HandlerOf(ctx, Signals.Click) -> List(Elem(ctx))
build_tree_grid_cells = |columns, table_font, entry_sig, selected_sig, toggle_click| {
	col_list = if (columns.is_empty()) [FluentCollections.Column.{ key: "name", heading: "" }] else columns
	var $cells = List.with_capacity(col_list.len())
	var $idx = 0.U64
	for col in col_list {
		c_idx = $idx
		cell_sig = entry_sig.map(|e| e.cells.get(c_idx) ?? FluentCollections.ListCell.{ text: "" })
		leading =
			if c_idx == 0 {
				pill = Signals.element(
					"prim-box",
					[
						Signals.attr("layout-w", "3"),
						Signals.attr("layout-h", "16"),
						Signals.attr("radius", "1.5"),
						Signals.attr("layout-shrink", "0"),
						Signals.attr_s("fill", selected_sig.map(|on| if (on) "@accent.default" else "#00000000")),
					],
					[],
				)
				indent = Signals.element(
					"prim-box",
					[
						Signals.attr_s("layout-w", entry_sig.map(|e| (e.row.depth * 16).to_str())),
						Signals.attr("layout-shrink", "0"),
					],
					[],
				)
				chevron = Signals.when(
					entry_sig.map(|e| e.row.has_children),
					|| Signals.element(
						"prim-box",
						[
							Signals.attr("layout-w", "22"),
							Signals.attr("layout-h", "22"),
							Signals.attr("layout-align", "center"),
							Signals.attr("layout-justify", "center"),
							Signals.attr("layout-shrink", "0"),
							Signals.attr("radius", "4"),
							Signals.attr("hover-fill", "@subtle.secondary"),
							Signals.attr("cursor", "pointer"),
							Signals.attr("a11y-hidden", "true"),
							Signals.on_click(toggle_click),
						],
						[
							Signals.element(
								"prim-text",
								[
									Signals.attr("font-family", "Segoe Fluent Icons"),
									Signals.attr("font-size", "10"),
									Signals.attr("color", "@text.secondary"),
								],
								[Signals.text_s(entry_sig.map(|e| FluentCollections.tree_chevron_glyph(e.row)))],
							),
						],
					),
					|| Signals.element(
						"prim-box",
						[
							Signals.attr("layout-w", "22"),
							Signals.attr("layout-h", "22"),
							Signals.attr("layout-shrink", "0"),
							Signals.attr("pick", "none"),
							Signals.attr("a11y-hidden", "true"),
						],
						[],
					),
				)
				[pill, indent, chevron, render_optional_icon(entry_sig.map(|e| e.icon))]
			} else {
				[]
			}
		$cells = $cells.append(
			Signals.element(
				"prim-box",
				[
					Signals.attr("layout-dir", "row"),
					Signals.attr("layout-align", "center"),
					Signals.attr("layout-pad", if (c_idx == 0) "0,8,0,4" else "0,4"),
					Signals.attr("layout-gap", "4"),
					Signals.attr("layout-w", "100%"),
					Signals.attr("layout-h", "100%"),
					Signals.attr("layout-min-w", "0"),
					Signals.attr("clip", "true"),
					Signals.attr_s("fill", cell_sig.map(|c| cell_bg_fill_token(c.presentation))),
					Signals.attr("border-color", "@grid.line"),
					Signals.attr_s("border-width", cell_sig.map(|c| if (is_heat_presentation(c.presentation)) "0" else "0,0,1,0")),
					Signals.attr_presence("tooltip", cell_sig.map(|c| non_empty_presence(c.tooltip))),
					Signals.attr_presence("a11y-description", cell_sig.map(|c| non_empty_presence(c.tooltip))),
					Signals.attr("a11y-role", "cell"),
					Signals.attr("a11y-col-index", c_idx.to_str()),
					Signals.attr_s("a11y-value-text", cell_sig.map(|c| c.text)),
				],
				leading.append(render_styled_cell(cell_sig, col.align, col.numerals, resolve_cell_font(col.font, table_font))),
			),
		)
		$idx = $idx + 1
	}
	$cells
}

render_optional_icon : Signal(ctx, Str) -> Elem(ctx)
render_optional_icon = |icon_sig|
	Signals.when(
		icon_sig.map(|s| !s.is_empty()),
		|| Signals.when(
			icon_sig.map(|s| s.starts_with("glyph:")),
			|| Signals.element(
				"prim-text",
				[
					Signals.attr("font-family", "Segoe Fluent Icons"),
					Signals.attr("font-size", "14"),
					Signals.attr("color", "@text.secondary"),
					Signals.attr("a11y-hidden", "true"),
				],
				[Signals.text_s(icon_sig.map(|s| s.drop_prefix("glyph:")))],
			),
			|| Signals.element(
				"prim-image",
				[
					Signals.attr_s("src", icon_sig),
					Signals.attr("layout-w", "16"),
					Signals.attr("layout-h", "16"),
					Signals.attr("layout-shrink", "0"),
					Signals.attr("a11y-hidden", "true"),
				],
				[],
			),
		),
		|| Signals.element("prim-box", [Signals.attr("layout-w", "0"), Signals.attr("layout-h", "0")], []),
	)

resolve_cell_font : FluentCollections.ColumnFont, FluentCollections.CellFont -> FluentCollections.CellFont
resolve_cell_font = |col_font, table_font| match col_font {
	Inherit => table_font
	Default => Default
	Monospace => Monospace
	PackagedFont(pf) => PackagedFont(pf)
}

collection_density_word : FluentCollections.Density -> Str
collection_density_word = |density| match density {
	Compact => "compact"
	Standard => "standard"
	Comfortable => "comfortable"
}

cell_font_attrs : FluentCollections.CellFont -> List(Attr(ctx))
cell_font_attrs = |font| match font {
	Default => [Signals.attr("text-style", "body")]
	Monospace => [Signals.attr("text-style", "monospace")]
	PackagedFont(pf) => {
		var $attrs = [Signals.attr("text-style", "body")]
		if !pf.asset.is_empty() {
			$attrs = $attrs.append(Signals.attr("font-asset", pf.asset))
		}
		if !pf.family.is_empty() {
			$attrs = $attrs.append(Signals.attr("font-family", pf.family))
		}
		if pf.size_scale_pct != 100 {
			$attrs = $attrs.append(Signals.attr("font-size-scale", FluentLayout.format_size_scale_pct(pf.size_scale_pct)))
		}
		match pf.face {
			Regular => $attrs
			Bold => $attrs.append(Signals.attr("font-weight", "700"))
			Italic => $attrs.append(Signals.attr("text-italic", "true"))
			BoldItalic => $attrs.append(Signals.attr("font-weight", "700")).append(Signals.attr("text-italic", "true"))
		}
	}
}

render_styled_cell : Signal(ctx, FluentCollections.ListCell), [Start, Center, End], [Proportional, Tabular], FluentCollections.CellFont -> Elem(ctx)
render_styled_cell = |cell_sig, align, numerals, font| {
	justify = match align {
		Start => "start"
		Center => "center"
		End => "end"
	}
	Signals.element(
		"prim-box",
		[
			Signals.attr("layout-dir", "row"),
			Signals.attr("layout-align", "center"),
			Signals.attr("layout-justify", justify),
			Signals.attr("layout-grow", "1"),
			Signals.attr("layout-min-w", "0"),
		],
		[
			Signals.element(
				"prim-box",
				[
					Signals.attr_s("fill", cell_sig.map(|c| pill_fill_token(c.tone, c.presentation))),
					Signals.attr_s("layout-pad", cell_sig.map(|c| if (c.presentation == Pill) "2,8" else "0")),
					Signals.attr_s("radius", cell_sig.map(|c| if (c.presentation == Pill) "10" else "0")),
					Signals.attr("layout-min-w", "0"),
				],
				[
					Signals.element(
						"prim-text",
						cell_font_attrs(font).concat([
							Signals.attr_s("color", cell_sig.map(|c| tone_token(c.tone))),
							Signals.attr("text-align", align_word(align)),
							Signals.attr("text-numerals", numerals_word(numerals)),
							Signals.attr("text-wrap", "ellipsis"),
							Signals.attr("layout-min-w", "0"),
						]),
						[Signals.text_s(cell_sig.map(|c| c.text))],
					),
				],
			),
		],
	)
}

tone_token : FluentCollections.SemanticTone -> Str
tone_token = |tone| match tone {
	Primary => "@text.primary"
	Secondary => "@text.secondary"
	Accent => "@text.accent"
	Positive => "@text.success"
	Warning => "@text.warning"
	Critical => "@text.critical"
}

is_heat_presentation : FluentCollections.CellPresentation -> Bool
is_heat_presentation = |pres| match pres {
	Heat1 | Heat2 | Heat3 | Heat4 | Heat5 | Heat6 => Bool.True
	Plain | Pill => Bool.False
}

cell_bg_fill_token : FluentCollections.CellPresentation -> Str
cell_bg_fill_token = |pres| match pres {
	Heat1 => "#0078D414"
	Heat2 => "#0078D426"
	Heat3 => "#0078D43D"
	Heat4 => "#0078D459"
	Heat5 => "#0078D475"
	Heat6 => "#0078D494"
	Plain | Pill => "#00000000"
}

pill_fill_token : FluentCollections.SemanticTone, FluentCollections.CellPresentation -> Str
pill_fill_token = |tone, pres| match pres {
	Pill =>
		match tone {
			Positive => "@badge.success.fill"
			Warning => "@badge.warning.fill"
			Critical => "@badge.critical.fill"
			Accent | Primary | Secondary => "@subtle.secondary"
		}
	Plain | Heat1 | Heat2 | Heat3 | Heat4 | Heat5 | Heat6 => "#00000000"
}

TreeLeadingSlot : [GlyphIcon({ text : Str, color : Str }), AssetIcon(Str)]

tree_leading_slots : FlatTreeRow -> List(TreeLeadingSlot)
tree_leading_slots = |e|
	if e.icon.is_empty() {
		[]
	} else if e.icon.starts_with("glyph:") {
		[GlyphIcon({ text: e.icon.drop_prefix("glyph:"), color: tone_token(e.icon_tone) })]
	} else {
		[AssetIcon(e.icon)]
	}

tree_leading_key : TreeLeadingSlot -> Str
tree_leading_key = |slot| match slot {
	GlyphIcon(_) => "glyph"
	AssetIcon(_) => "asset"
}

is_glyph_leading_slot : TreeLeadingSlot -> Bool
is_glyph_leading_slot = |slot| match slot {
	GlyphIcon(_) => Bool.True
	AssetIcon(_) => Bool.False
}

leading_slot_text : TreeLeadingSlot -> Str
leading_slot_text = |slot| match slot {
	GlyphIcon({ text, .. }) => text
	AssetIcon(path) => path
}

leading_slot_color : TreeLeadingSlot -> Str
leading_slot_color = |slot| match slot {
	GlyphIcon({ color, .. }) => color
	AssetIcon(_) => "@text.secondary"
}

TreeTrailingSlot : [
	BadgeSlot({ label : Str, tone : FluentCollections.SemanticTone }),
	MetadataSlot(Str),
	StatusSlot({ icon : Str, tone : FluentCollections.SemanticTone, tooltip : Str }),
]

tree_trailing_slots : FlatTreeRow -> List(TreeTrailingSlot)
tree_trailing_slots = |e| {
	var $slots = []
	match e.badge {
		Badge({ label, tone }) if !label.is_empty() => {
			$slots = $slots.append(BadgeSlot({ label, tone }))
		}
		_ => {}
	}
	if !e.metadata.is_empty() {
		$slots = $slots.append(MetadataSlot(e.metadata))
	}
	match e.status {
		Status({ icon, tone, tooltip }) if !icon.is_empty() => {
			$slots = $slots.append(StatusSlot({ icon, tone, tooltip }))
		}
		_ => {}
	}
	$slots
}

tree_trailing_key : TreeTrailingSlot -> Str
tree_trailing_key = |slot| match slot {
	BadgeSlot(_) => "badge"
	MetadataSlot(_) => "meta"
	StatusSlot(_) => "status"
}

is_badge_trailing_slot : TreeTrailingSlot -> Bool
is_badge_trailing_slot = |slot| match slot {
	BadgeSlot(_) => Bool.True
	MetadataSlot(_) | StatusSlot(_) => Bool.False
}

is_meta_trailing_slot : TreeTrailingSlot -> Bool
is_meta_trailing_slot = |slot| match slot {
	MetadataSlot(_) => Bool.True
	BadgeSlot(_) | StatusSlot(_) => Bool.False
}

is_glyph_status_slot : TreeTrailingSlot -> Bool
is_glyph_status_slot = |slot| match slot {
	StatusSlot({ icon, .. }) => icon.starts_with("glyph:")
	BadgeSlot(_) | MetadataSlot(_) => Bool.False
}

trailing_slot_text : TreeTrailingSlot -> Str
trailing_slot_text = |slot| match slot {
	BadgeSlot({ label, .. }) => label
	MetadataSlot(text) => text
	StatusSlot({ icon, .. }) => icon
}

trailing_badge_fill : TreeTrailingSlot -> Str
trailing_badge_fill = |slot| match slot {
	BadgeSlot({ tone, .. }) => FluentCollections.tree_badge_fill_token(tone)
	MetadataSlot(_) | StatusSlot(_) => "#00000000"
}

trailing_badge_text_color : TreeTrailingSlot -> Str
trailing_badge_text_color = |slot| match slot {
	BadgeSlot({ tone, .. }) => FluentCollections.tree_badge_text_token(tone)
	MetadataSlot(_) | StatusSlot(_) => "@text.secondary"
}

trailing_status_color : TreeTrailingSlot -> Str
trailing_status_color = |slot| match slot {
	StatusSlot({ tone, .. }) => tone_token(tone)
	BadgeSlot(_) | MetadataSlot(_) => "@text.secondary"
}

trailing_status_glyph : TreeTrailingSlot -> Str
trailing_status_glyph = |slot| match slot {
	StatusSlot({ icon, .. }) => icon.drop_prefix("glyph:")
	BadgeSlot(_) | MetadataSlot(_) => ""
}

trailing_status_tooltip : TreeTrailingSlot -> [Absent, Present(Str)]
trailing_status_tooltip = |slot| match slot {
	StatusSlot({ tooltip, .. }) => non_empty_presence(tooltip)
	BadgeSlot(_) | MetadataSlot(_) => Absent
}

FlatTreeRow : {
	row : FluentCollections.VisibleTreeRow,
	label : Str,
	icon : Str,
	icon_tone : FluentCollections.SemanticTone,
	tone : FluentCollections.SemanticTone,
	metadata : Str,
	badge : FluentCollections.TreeItemBadge,
	status : FluentCollections.TreeItemStatus,
	tooltip : Str,
}

flatten_tree_items : List(FluentCollections.TreeItem) -> { visible : List(FlatTreeRow), expanded_keys : Str, all_keys : Str }
flatten_tree_items = |items| {
	var $entries = List.with_capacity(items.len())
	var $by_key = Dict.empty()
	var $expanded = []
	var $all = List.with_capacity(items.len())
	var $has_child = Set.empty()
	for it in items {
		$entries = $entries.append({ key: it.key, parent: it.parent, expanded: it.expanded })
		$by_key = $by_key.insert(it.key, it)
		$all = $all.append(it.key)
		match it.parent {
			ChildOf(p) => {
				$has_child = $has_child.insert(p)
			}
			Root => {}
		}
	}
	for it in items {
		if it.expanded and $has_child.contains(it.key) {
			$expanded = $expanded.append(it.key)
		}
	}
	visible_vrows = FluentCollections.flatten_tree_visible($entries) ?? []
	visible = fresh_map(
		visible_vrows,
		|vrow| match $by_key.get(vrow.key) {
			Ok(it) => {
				row: vrow,
				label: it.label,
				icon: it.icon,
				icon_tone: it.icon_tone,
				tone: it.tone,
				metadata: it.metadata,
				badge: it.badge,
				status: it.status,
				tooltip: it.tooltip,
			}
			Err(_) => {
				row: vrow,
				label: vrow.key,
				icon: "",
				icon_tone: Secondary,
				tone: Primary,
				metadata: "",
				badge: NoBadge,
				status: NoStatus,
				tooltip: "",
			}
		},
	)
	{
		visible,
		expanded_keys: Str.join_with($expanded, "\u(001F)"),
		all_keys: Str.join_with($all, "\u(001F)"),
	}
}

FlatTreeGridRow : { row : FluentCollections.VisibleTreeRow, icon : Str, cells : List(FluentCollections.ListCell) }

flatten_tree_grid_nodes : List(FluentCollections.TreeGridNode) -> { visible : List(FlatTreeGridRow), expanded_keys : Str, all_keys : Str }
flatten_tree_grid_nodes = |nodes| {
	var $entries = List.with_capacity(nodes.len())
	var $by_key = Dict.empty()
	var $expanded = []
	var $all = List.with_capacity(nodes.len())
	var $has_child = Set.empty()
	for n in nodes {
		$entries = $entries.append({ key: n.key, parent: n.parent, expanded: n.expanded })
		$by_key = $by_key.insert(n.key, n)
		$all = $all.append(n.key)
		match n.parent {
			ChildOf(p) => {
				$has_child = $has_child.insert(p)
			}
			Root => {}
		}
	}
	for n in nodes {
		if n.expanded and $has_child.contains(n.key) {
			$expanded = $expanded.append(n.key)
		}
	}
	visible_vrows = FluentCollections.flatten_tree_visible($entries) ?? []
	visible = fresh_map(
		visible_vrows,
		|vrow| match $by_key.get(vrow.key) {
			Ok(n) => { row: vrow, icon: n.icon, cells: n.cells }
			Err(_) => { row: vrow, icon: "", cells: [] }
		},
	)
	{
		visible,
		expanded_keys: Str.join_with($expanded, "\u(001F)"),
		all_keys: Str.join_with($all, "\u(001F)"),
	}
}

# --- Selection & tree pure helpers ---

key_index : List(Str), Str -> [Found(U64), Missing]
key_index = |keys, key| match keys.find_first_index(|candidate| candidate == key) {
	Ok(at) => Found(at)
	Err(_) => Missing
}

tree_row_index : List(FluentCollections.VisibleTreeRow), Str -> [Found(U64), Missing]
tree_row_index = |rows, key| match rows.find_first_index(|row| row.key == key) {
	Ok(at) => Found(at)
	Err(_) => Missing
}

focus_tree_row : List(FluentCollections.VisibleTreeRow), U64 -> Try(FluentCollections.TreeKeyAction, [Ignored])
focus_tree_row = |rows, at| {
	row = rows.get(at) ? |_| Ignored
	Ok(Focus(row.key))
}

sibling_frames : List(FluentCollections.TreeEntry), U32 -> List({ entry : FluentCollections.TreeEntry, depth : U32, position : U32, set_size : U32 })
sibling_frames = |siblings, depth| {
	set_size = siblings.len().to_u32_wrap()
	var $frames = List.with_capacity(siblings.len())
	var $position = 1.U32
	for entry in siblings {
		$frames = $frames.prepend({ entry, depth, position: $position, set_size })
		$position = $position + 1
	}
	$frames
}

range_anchor : List(Str), FluentCollections.ListSelection, Str -> Str
range_anchor = |keys, state, target| match state.anchor {
	At(anchor) if keys.contains(anchor) => anchor
	_ =>
		match state.focus {
			At(focus) if keys.contains(focus) => focus
			_ => target
		}
}

key_range : List(Str), Str, Str -> List(Str)
key_range = |keys, from, to| match (key_index(keys, from), key_index(keys, to)) {
	(Found(a), Found(b)) => {
		lo = a.min(b)
		hi = a.max(b)
		keys.sublist({ start: lo, len: hi - lo + 1 })
	}
	_ => [to]
}

in_list_order : List(Str), List(Str) -> List(Str)
in_list_order = |keys, chosen| {
	wanted = Set.from_list(chosen)
	keys.keep_if(|key| wanted.contains(key))
}

extend_range : List(Str), FluentCollections.ListSelection, FluentCollections.ListSelectionMode, Str, Bool -> FluentCollections.ListSelection
extend_range = |keys, state, mode, target, ctrl| {
	anchor = range_anchor(keys, state, target)
	range = key_range(keys, anchor, target)
	keep = ctrl or mode == Multiple
	selected = if (keep) in_list_order(keys, state.selected.concat(range)) else range
	{ focus: At(target), anchor: At(anchor), selected }
}

move_list_focus : List(Str), FluentCollections.ListSelection, FluentCollections.ListSelectionMode, Str, Bool, Bool -> FluentCollections.ListSelection
move_list_focus = |keys, state, mode, target, ctrl, shift|
	if shift and mode != Single {
		extend_range(keys, state, mode, target, ctrl)
	} else if ctrl {
		{ ..state, focus: At(target) }
	} else {
		match mode {
			Multiple => { ..state, focus: At(target), anchor: At(target) }
			Single | Extended => { focus: At(target), anchor: At(target), selected: [target] }
		}
	}

primary_list_gesture : List(Str), FluentCollections.ListSelection, FluentCollections.ListSelectionMode, Str, Bool, Bool -> FluentCollections.ListSelection
primary_list_gesture = |keys, state, mode, target, ctrl, shift|
	if shift and mode != Single {
		extend_range(keys, state, mode, target, ctrl)
	} else if ctrl or mode == Multiple {
		was_selected = state.selected.contains(target)
		selected = match mode {
			Single => if (was_selected) [] else [target]
			Multiple | Extended =>
				if was_selected {
					state.selected.keep_if(|key| key != target)
				} else {
					in_list_order(keys, state.selected.append(target))
				}
		}
		{ focus: At(target), anchor: At(target), selected }
	} else {
		{ focus: At(target), anchor: At(target), selected: [target] }
	}

# --- Column helpers ---

column_plan : FluentCollections.Column, List(FluentCollections.ColumnOverride) -> [Sized(U64), Grow({ weight : U64, min : U64 })]
column_plan = |column, overrides| {
	min = column.min_width.to_u64()
	match overrides.find_first(|chosen| chosen.key == column.key) {
		Ok(chosen) => Sized(chosen.width.to_u64().max(min))
		Err(_) =>
			match column.width {
				Fixed(dip) => Sized(dip.to_u64().max(min))
				Auto => Sized(default_column_width.max(min))
				FitContent => Sized(default_column_width.max(min))
				Fill => Grow({ weight: 1, min })
				Weighted(weight) => Grow({ weight: weight.to_u64().max(1), min })
			}
	}
}

column_width_word : FluentCollections.ColumnWidth -> Str
column_width_word = |width| match width {
	Auto => "auto"
	FitContent => "fit-content"
	Fixed(dip) => dip.to_str()
	Fill => "fill"
	Weighted(weight) => "fill:${weight.max(1).to_str()}"
}

align_word : [Start, Center, End] -> Str
align_word = |align| match align {
	Start => "start"
	Center => "center"
	End => "end"
}

numerals_word : [Proportional, Tabular] -> Str
numerals_word = |numerals| match numerals {
	Proportional => "proportional"
	Tabular => "tabular"
}

escape_field : Str -> Str
escape_field = |text| {
	var $out = List.with_capacity(text.count_utf8_bytes())
	for byte in text.to_utf8() {
		$out = if byte == '%' {
			$out.concat(['%', '2', '5'])
		} else if byte == ',' {
			$out.concat(['%', '2', 'C'])
		} else if byte == ';' {
			$out.concat(['%', '3', 'B'])
		} else {
			$out.append(byte)
		}
	}
	Str.from_utf8_lossy($out)
}

# --- Pure expect tests ---

tree_fixture : List(FluentCollections.TreeEntry)
tree_fixture = [
	{ key: "docs", parent: Root, expanded: Bool.True },
	{ key: "a", parent: ChildOf("docs"), expanded: Bool.False },
	{ key: "b", parent: ChildOf("docs"), expanded: Bool.False },
	{ key: "c", parent: ChildOf("b"), expanded: Bool.True },
	{ key: "music", parent: Root, expanded: Bool.False },
	{ key: "song", parent: ChildOf("music"), expanded: Bool.True },
]

## Flattening keeps root and sibling order, hides collapsed subtrees, and reports UIA level and set positions.
expect {
	rows = FluentCollections.flatten_tree_visible(tree_fixture) ?? []
	rows.map(|row| row.key) == ["docs", "a", "b", "music"]
		and rows.map(|row| row.depth) == [0, 1, 1, 0]
		and rows.map(|row| row.has_children) == [Bool.True, Bool.False, Bool.True, Bool.True]
		and rows.map(|row| row.is_expanded) == [Bool.True, Bool.False, Bool.False, Bool.False]
		and rows.map(|row| row.position) == [1, 1, 2, 2]
		and rows.map(|row| row.set_size) == [2, 2, 2, 2]
		and rows.map(FluentCollections.tree_chevron_glyph) == ["\u(E70D)", "", "\u(E76C)", "\u(E76C)"]
		and [0, 1, 2].map(FluentCollections.tree_content_offset) == [44, 68, 92]
}

## Malformed trees are rejected with structured errors: empty or duplicate keys, orphans, and cycles.
expect {
	empty = FluentCollections.flatten_tree_visible([{ key: "", parent: Root, expanded: Bool.False }])
	duplicate = FluentCollections.flatten_tree_visible([
		{ key: "a", parent: Root, expanded: Bool.False },
		{ key: "a", parent: Root, expanded: Bool.False },
	])
	orphan = FluentCollections.flatten_tree_visible([
		{ key: "a", parent: Root, expanded: Bool.False },
		{ key: "x", parent: ChildOf("ghost"), expanded: Bool.False },
	])
	cycle = FluentCollections.flatten_tree_visible([
		{ key: "r", parent: Root, expanded: Bool.True },
		{ key: "p", parent: ChildOf("q"), expanded: Bool.True },
		{ key: "q", parent: ChildOf("p"), expanded: Bool.True },
	])
	empty == Err(EmptyKey)
		and duplicate == Err(DuplicateKey("a"))
		and orphan == Err(MissingParent({ key: "x", parent: "ghost" }))
		and cycle == Err(Cycle("p"))
}

## Tree keys: Right expands, Right descends, Left ascends, Left collapses; Up/Down/Home/End move; Enter selects.
expect {
	key = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{} }
	collapsed = FluentCollections.flatten_tree_visible(tree_fixture.map(|entry| { ..entry, expanded: Bool.False })) ?? []
	expanded = FluentCollections.flatten_tree_visible(tree_fixture) ?? []
	step = FluentCollections.step_tree_key
	step(collapsed, "docs", key("ArrowRight")) == Ok(Expand("docs"))
		and step(expanded, "docs", key("ArrowRight")) == Ok(Focus("a"))
		and step(expanded, "a", key("ArrowLeft")) == Ok(Focus("docs"))
		and step(expanded, "docs", key("ArrowLeft")) == Ok(Collapse("docs"))
		and step(expanded, "a", key("ArrowDown")) == Ok(Focus("b"))
		and step(expanded, "b", key("Enter")) == Ok(Select("b"))
}

## Single, Extended, and Multiple list keyboard selection.
expect {
	keys = ["a", "b", "c", "d", "e"]
	key = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{} }
	shift = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{ shift: Bool.True } }
	ctrl = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{ ctrl: Bool.True } }
	step = FluentCollections.step_list_selection
	start = { focus: At("b"), anchor: At("b"), selected: ["b"] }
	step(keys, start, Single, 2, key("ArrowDown")) == Ok({ focus: At("c"), anchor: At("c"), selected: ["c"] })
		and step(keys, start, Extended, 2, shift("ArrowDown")) == Ok({ focus: At("c"), anchor: At("b"), selected: ["b", "c"] })
		and step(keys, start, Multiple, 2, ctrl("a")) == Ok({ ..start, selected: keys })
}

## Column widths and wire words.
expect {
	columns : List(FluentCollections.Column)
	columns = [
		{ key: "name", heading: "Name", width: Fill },
		{ key: "size", heading: "Size", width: Fixed(96), align: End },
		{ key: "kind", heading: "Kind" },
		{ key: "notes", heading: "Notes", width: Weighted(2), min_width: 50 },
	]
	FluentCollections.compute_column_widths(columns, [], 600) == [124, 96, 120, 260]
		and FluentCollections.sort_word(Ascending("name")) == "+name"
		and FluentCollections.header_sort_glyph("name", Descending("name")) == "\u(E70D)"
		and FluentCollections.decode_tree_toggle(FluentCollections.encode_tree_toggle({ key: "a", expansion: Expanded })) == { key: "a", expansion: Expanded }
}

## Pure-Roc virtualized `list_view`, `tree_view`, and `tree_grid` compose and mount cleanly via Signals.mounts.
expect {
	bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				{ selected: Selected("a"), multi: Set.single("a") },
				|local| {
					on_select = local.set_value(|s, selected| { ..s, selected })
					on_multi = local.set_value(|s, multi| { ..s, multi })
					on_activate = local.set_value(|s, _| s)
					on_sort = local.set_value(|s, _| s)
					on_toggle = local.set_value(|s, _| s)
					selected = local.signal().map(|s| s.selected)
					multi = local.signal().map(|s| s.multi)
					cols : List(FluentCollections.Column)
					cols = [
						{ key: "name", heading: "Name", width: Fill },
						{ key: "size", heading: "Size", width: Fixed(96), align: End, numerals: Tabular },
					]
					list_items : List(FluentCollections.ListItem)
					list_items = [
						ListGroup({ key: "g1", label: "Group 1" }),
						ListRow({ key: "a", cells: [{ text: "Alpha" }, { text: "1 KB", tone: Secondary, presentation: Pill }] }),
					]
					tree_items : List(FluentCollections.TreeItem)
					tree_items = [
						{ key: "docs", label: "Docs", parent: Root, expanded: Bool.True, icon: "glyph:\u(E8B7)" },
						{ key: "a", label: "Alpha.txt", parent: ChildOf("docs"), expanded: Bool.False },
					]
					tree_grid_nodes : List(FluentCollections.TreeGridNode)
					tree_grid_nodes = [
						{ key: "eng", parent: Root, expanded: Bool.True, cells: [{ text: "Engineering" }, { text: "42" }] },
						{ key: "core", parent: ChildOf("eng"), expanded: Bool.False, cells: [{ text: "Core" }, { text: "18" }] },
					]
					Primitive.box(
						{ layout: Signals.const(Primitive.Layout.{ dir: Column, gap: 12.0 }) },
						[
							FluentCollections.list_view(
								{
									label: Signals.const("Files"),
									columns: cols,
									selection: SingleSelect({ selected, on_select }),
									on_activate: Handle(on_activate),
									sort: Signals.const(Ascending("name")),
									on_sort: Handle(on_sort),
									visible_rows: 6,
								},
								Signals.const(list_items),
							),
							FluentCollections.list_view(
								{
									label: Signals.const("Multi files"),
									columns: cols,
									selection: MultiSelect({ selected: multi, on_select: on_multi }),
									height: Fixed(200),
									density: Compact,
								},
								Signals.const(list_items),
							),
							FluentCollections.tree_view(
								{ label: Signals.const("Folders"), selected, on_select, on_toggle },
								Signals.const(tree_items),
							),
							FluentCollections.tree_grid(
								{
									label: Signals.const("Departments"),
									columns: cols,
									selected,
									on_select,
									on_toggle,
									on_activate: Handle(on_activate),
									height: Fill,
								},
								Signals.const(tree_grid_nodes),
							),
						],
					)
				},
			),
		),
	)
	bytes > 0
}

collections_mount_wire_bytes : (() -> Elem(Signals.Root)) -> List(U8)
collections_mount_wire_bytes = |view| {
	(_, commands, _) = (EngineHost.driver(EngineHost.program_raw({ max_inflight: 0 }, |_| view())).init)([])
	commands
}

## Issue #11 & #20: TreeGrid enforces >= 100 DIP floor on col 0, sums `total_min_w`, uses `clip="true"` (never dead `overflow="clip"`), and omits hover-fill/on_click on leaf chevrons (`pick="none"`).
expect {
	cols : List(FluentCollections.Column)
	cols = [
		{ key: "name", heading: "Name", width: Fill },
		{ key: "kind", heading: "Kind", width: Fixed(82) },
		{ key: "size", heading: "Size", width: Fixed(96) },
	]
	wide_col0 : List(FluentCollections.Column)
	wide_col0 = [
		{ key: "name", heading: "Name", width: Fill, min_width: 140 },
		{ key: "size", heading: "Size", width: Fixed(96) },
	]
	tg_tracks = encode_column_tracks_with(cols, Bool.True)
	lv_tracks = encode_column_tracks_with(cols, Bool.False)
	tg_min_w = columns_min_width_dip(cols, Bool.True)
	lv_min_w = columns_min_width_dip(cols, Bool.False)
	wide_min_w = columns_min_width_dip(wide_col0, Bool.True)

	leaf_only_tree = collections_mount_wire_bytes(
		|| Signals.state(
			Selected("leaf"),
			|sel| FluentCollections.tree_view(
				{
					label: Signals.const("Leaves"),
					selected: sel.signal(),
					on_select: sel.set_value(|_, next| next),
					on_toggle: sel.set_value(|cur, _| cur),
				},
				Signals.const([{ key: "leaf", label: "Only Leaf", parent: Root, expanded: Bool.False }]),
			),
		),
	)
	leaf_only_text = Str.from_utf8_lossy(leaf_only_tree)

	branch_and_leaf_tg = collections_mount_wire_bytes(
		|| Signals.state(
			Selected("eng"),
			|sel| FluentCollections.tree_grid(
				{
					label: Signals.const("Hierarchy"),
					columns: cols,
					selected: sel.signal(),
					on_select: sel.set_value(|_, next| next),
					on_toggle: sel.set_value(|cur, _| cur),
				},
				Signals.const([
					{ key: "eng", parent: Root, expanded: Bool.True, cells: [{ text: "Engineering" }, { text: "Dept" }, { text: "42" }] },
					{ key: "core", parent: ChildOf("eng"), expanded: Bool.False, cells: [{ text: "Core" }, { text: "Team" }, { text: "18" }] },
				]),
			),
		),
	)
	tg_text = Str.from_utf8_lossy(branch_and_leaf_tg)

	leaf_only_tg = collections_mount_wire_bytes(
		|| Signals.state(
			Selected("core"),
			|sel| FluentCollections.tree_grid(
				{
					label: Signals.const("Leaf grid"),
					columns: cols,
					selected: sel.signal(),
					on_select: sel.set_value(|_, next| next),
					on_toggle: sel.set_value(|cur, _| cur),
				},
				Signals.const([
					{ key: "core", parent: Root, expanded: Bool.False, cells: [{ text: "Core" }, { text: "Team" }, { text: "18" }] },
				]),
			),
		),
	)
	leaf_only_tg_text = Str.from_utf8_lossy(leaf_only_tg)

	tg_tracks.starts_with("minmax(100px,1fr)")
		and lv_tracks.starts_with("minmax(20px,1fr)")
		and tg_min_w == 278.0
		and lv_min_w == 198.0
		and wide_min_w == 236.0
		and !leaf_only_text.contains("@subtle.secondary")
		and leaf_only_text.contains("pick")
		and leaf_only_text.contains("none")
		and !leaf_only_tg_text.contains("@subtle.secondary")
		and leaf_only_tg_text.contains("pick")
		and tg_text.contains("@subtle.secondary")
		and tg_text.contains("clip")
		and !tg_text.contains("overflow")
		and tg_text.contains("278")
}

## Heatmap cells (`Heat1..Heat6`) fill the outer cell box edge-to-edge with zero bottom hairline and no pill padding/radius, while `Pill` keeps its rounded badge styling.
expect {
	heat_only_wire = collections_mount_wire_bytes(
		|| Signals.state(
			NoSelection,
			|sel| FluentCollections.list_view(
				{
					label: Signals.const("Heatmap"),
					columns: [
						{ key: "slice", heading: "Slice", width: Weighted(2), min_width: 120 },
						{ key: "wb", heading: "1", width: Weighted(1), min_width: 50, align: End, numerals: Tabular },
					],
					selection: SingleSelect({ selected: sel.signal(), on_select: sel.set_value(|_, next| next) }),
				},
				Signals.const([
					ListRow({
						key: "r0",
						cells: [
							{ text: "SYD -> SYD", tone: Primary, presentation: Plain },
							{ text: "$1.44k", tone: Primary, presentation: Heat4, tooltip: "SYD -> SYD · 3 kg: $1,432.10" },
						],
					}),
				]),
			),
		),
	)
	heat_wire_text = Str.from_utf8_lossy(heat_only_wire)

	is_heat_presentation(Heat1)
		and is_heat_presentation(Heat6)
		and !is_heat_presentation(Plain)
		and !is_heat_presentation(Pill)
		and cell_bg_fill_token(Heat4) == "#0078D459"
		and cell_bg_fill_token(Pill) == "#00000000"
		and pill_fill_token(Accent, Pill) == "@subtle.secondary"
		and pill_fill_token(Primary, Heat4) == "#00000000"
		and heat_wire_text.contains("#0078D459")
		and heat_wire_text.contains("SYD -> SYD · 3 kg: $1,432.10")
		and !heat_wire_text.contains("2,8")
}

## FitContent columns encode synchronized `max-content` / `fit-content(max)` tracks
## and `list_view` / `tree_grid` emit `layout-grid-sync="true"` on their scroll viewport.
expect {
	cols : List(FluentCollections.Column)
	cols = [
		{ key: "file", heading: "File", width: Fill, min_width: 120 },
		{ key: "kind", heading: "Template", width: FitContent, min_width: 48 },
		{ key: "note", heading: "Note", width: FitContent, min_width: 40, max_width: 220 },
	]
	tracks = encode_column_tracks(cols)
	lv_wire = collections_mount_wire_bytes(
		|| Signals.state(
			NoSelection,
			|sel| FluentCollections.list_view(
				{
					label: Signals.const("Files"),
					columns: cols,
					selection: SingleSelect({ selected: sel.signal(), on_select: sel.set_value(|_, next| next) }),
				},
				Signals.const([
					ListRow({
						key: "r0",
						cells: [
							{ text: "orders.csv" },
							{ text: "Manifest", tone: Positive, presentation: Pill },
							{ text: "OK" },
						],
					}),
				]),
			),
		),
	)
	lv_text = Str.from_utf8_lossy(lv_wire)
	tg_wire = collections_mount_wire_bytes(
		|| Signals.state(
			NoSelection,
			|sel| FluentCollections.tree_grid(
				{
					label: Signals.const("Files tree"),
					columns: cols,
					selected: sel.signal(),
					on_select: sel.set_value(|_, next| next),
					on_toggle: sel.set_value(|cur, _| cur),
					height: AutoRows,
					visible_rows: 4,
				},
				Signals.const([
					{ key: "r0", parent: Root, expanded: Bool.False, cells: [{ text: "orders.csv" }, { text: "Manifest" }, { text: "OK" }] },
				]),
			),
		),
	)
	tg_text = Str.from_utf8_lossy(tg_wire)
	expected_auto_h = collection_scroll_layout(AutoRows, 4, row_height_dip(Standard), header_height + horizontal_scrollbar_gutter_dip)
	tracks == "minmax(120px,1fr) minmax(48px,max-content) minmax(40px,fit-content(220px))"
		and column_width_word(FitContent) == "fit-content"
		and lv_text.contains("layout-grid-sync")
		and lv_text.contains("scroll-axis")
		and lv_text.contains("both")
		and tg_text.contains("scroll-axis")
		and tg_text.contains("both")
		and expected_auto_h.h == Px(4.0 * 32.0 + 32.0 + 12.0 + 2.0)
}

## Table-level `cell_font` applies uniformly across columns (including packaged fonts), while per-column `font` can override it and headers stay `"caption-strong"`.
expect {
	default_wire = collections_mount_wire_bytes(
		|| Signals.state(
			NoSelection,
			|sel| FluentCollections.list_view(
				{
					label: Signals.const("Default font"),
					columns: [{ key: "amt", heading: "Amount", width: FitContent, align: End, numerals: Tabular }],
					selection: SingleSelect({ selected: sel.signal(), on_select: sel.set_value(|_, next| next) }),
				},
				Signals.const([ListRow({ key: "r0", cells: [{ text: "$12.50" }] })]),
			),
		),
	)
	mono_wire = collections_mount_wire_bytes(
		|| Signals.state(
			NoSelection,
			|sel| FluentCollections.list_view(
				{
					label: Signals.const("Monospace font"),
					columns: [{ key: "amt", heading: "Amount", width: FitContent, align: End, numerals: Tabular, font: Monospace }],
					selection: SingleSelect({ selected: sel.signal(), on_select: sel.set_value(|_, next| next) }),
				},
				Signals.const([ListRow({ key: "r0", cells: [{ text: "$12.50" }] })]),
			),
		),
	)
	pkg_wire = collections_mount_wire_bytes(
		|| Signals.state(
			NoSelection,
			|sel| FluentCollections.list_view(
				{
					label: Signals.const("Packaged table font"),
					cell_font: PackagedFont({ asset: "fonts/FiraCode-Regular.ttf", family: "Fira Code" }),
					columns: [
						{ key: "name", heading: "Name", width: Fill },
						{ key: "amt", heading: "Amount", width: FitContent, align: End, numerals: Tabular },
					],
					selection: SingleSelect({ selected: sel.signal(), on_select: sel.set_value(|_, next| next) }),
				},
				Signals.const([ListRow({ key: "r0", cells: [{ text: "Alpha" }, { text: "12.50" }] })]),
			),
		),
	)
	default_text = Str.from_utf8_lossy(default_wire)
	mono_text = Str.from_utf8_lossy(mono_wire)
	pkg_text = Str.from_utf8_lossy(pkg_wire)

	resolve_cell_font(Inherit, Monospace) == Monospace
		and resolve_cell_font(Default, Monospace) == Default
		and !default_text.contains("monospace")
		and default_text.contains("caption-strong")
		and mono_text.contains("monospace")
		and mono_text.contains("caption-strong")
		and pkg_text.contains("fonts/FiraCode-Regular.ttf")
		and pkg_text.contains("Fira Code")
		and pkg_text.contains("caption-strong")
}

## Fluent 2 tree_view uses 24 DIP indentation, omits optional badge/metadata/status/tooltip on default items,
## and emits badge pill, tabular metadata, trailing status glyph, tooltip, and combined a11y-name when populated.
expect {
	default_wire = collections_mount_wire_bytes(
		|| Signals.state(
			NoSelection,
			|sel| FluentCollections.tree_view(
				{
					label: Signals.const("Files"),
					selected: sel.signal(),
					on_select: sel.set_value(|_, next| next),
					on_toggle: sel.set_value(|cur, _| cur),
				},
				Signals.const([
					{ key: "root", label: "Project", parent: Root, expanded: Bool.True },
					{ key: "child", label: "notes.txt", parent: ChildOf("root") },
				]),
			),
		),
	)
	rich_wire = collections_mount_wire_bytes(
		|| Signals.state(
			Selected("sell"),
			|sel| FluentCollections.tree_view(
				{
					label: Signals.const("Ratecards"),
					selected: sel.signal(),
					on_select: sel.set_value(|_, next| next),
					on_toggle: sel.set_value(|cur, _| cur),
				},
				Signals.const([
					{
						key: "group",
						label: "Rates",
						parent: Root,
						expanded: Bool.True,
						icon: "glyph:\u(E8B7)",
					},
					{
						key: "sell",
						label: "ratecard_sell.csv",
						parent: ChildOf("group"),
						icon: "glyph:\u(E8A5)",
						icon_tone: Accent,
						metadata: "18 rows",
						badge: Badge({ label: "Sell" }),
						status: Status({ icon: "glyph:\u(E7BA)", tone: Warning, tooltip: "2 warnings" }),
						tooltip: "rates/ratecard_sell.csv",
					},
				]),
			),
		),
	)
	default_leaf_wire = collections_mount_wire_bytes(
		|| Signals.state(
			NoSelection,
			|sel| FluentCollections.tree_view(
				{
					label: Signals.const("Leaves"),
					selected: sel.signal(),
					on_select: sel.set_value(|_, next| next),
					on_toggle: sel.set_value(|cur, _| cur),
				},
				Signals.const([{ key: "child", label: "notes.txt", parent: Root }]),
			),
		),
	)
	default_text = Str.from_utf8_lossy(default_wire)
	default_leaf_text = Str.from_utf8_lossy(default_leaf_wire)
	rich_text = Str.from_utf8_lossy(rich_wire)

	FluentCollections.tree_row_a11y_name("notes.txt", NoBadge, "") == "notes.txt"
		and FluentCollections.tree_row_a11y_name("ratecard_sell.csv", Badge({ label: "Sell" }), "18 rows") == "ratecard_sell.csv, Sell, 18 rows"
		and FluentCollections.tree_badge_fill_token(Secondary) == "@subtle.secondary"
		and FluentCollections.tree_badge_text_token(Secondary) == "@text.secondary"
		and FluentCollections.tree_badge_fill_token(Warning) == "@badge.warning.fill"
		and FluentCollections.tree_badge_text_token(Warning) == "@badge.warning.text"
		and default_text.contains("24")
		and default_text.contains("12")
		and !default_text.contains("rates/")
		and !default_text.contains("text-tabular")
		and !default_leaf_text.contains("@subtle.secondary")
		and rich_text.contains("24")
		and rich_text.contains("Sell")
		and rich_text.contains("@subtle.secondary")
		and rich_text.contains("18 rows")
		and rich_text.contains("text-tabular")
		and rich_text.contains("\u(E7BA)")
		and rich_text.contains("@text.warning")
		and rich_text.contains("2 warnings")
		and rich_text.contains("rates/ratecard_sell.csv")
		and rich_text.contains("ratecard_sell.csv, Sell, 18 rows")
}
