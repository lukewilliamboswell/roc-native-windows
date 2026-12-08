import Engine exposing [Attr, Elem, HandlerOf, Signal]
import FluentControls
import FluentTokens
import Primitive
import SystemFacts

## Pure-Roc Fluent 2 collection controls: the report-style ListView
## (`docs/design/fluent/list-view.md` + `data-grid.md` headers) and the
## TreeView (`docs/design/fluent/tree-view.md`). Every colour is resolved here
## from [FluentTokens] and handed to the host as `#RRGGBBAA` wire attributes;
## the pure selection, keyboard, tree-flattening and column-width helpers are
## exported so models and tests can verify the seams. Decoupled from `Ui` to
## avoid circular imports.
FluentCollections := [].{

	## Selected key of a single-select collection.
	Selection : FluentControls.Selection

	## Row-counted, fixed-DIP, or available-height-filling collection height.
	ControlHeight : FluentControls.ControlHeight

	## Straight-alpha sRGB color (`#RRGGBBAA` on the wire).
	Rgba : FluentTokens.Rgba

	## How a report column chooses its width: `Auto` is the WinUI TableView
	## default of 120 DIP, `Fixed` is in DIPs, and `Fill` / `Weighted` share
	## the space left after fixed columns by weight (`Fill` weighs 1).
	ColumnWidth : [Auto, Fixed(U32), Fill, Weighted(U32)]

	## A report column. Widths and `min_width` are in DIPs; a column never
	## shrinks below `min_width` (`data-grid.md` §5, default 20).
	Column := {
		key : Str,
		heading : Str,
		width : ColumnWidth ?? Auto,
		min_width : U32 ?? 20,
		align : [Start, Center, End] ?? Start,
		numerals : [Proportional, Tabular] ?? Proportional,
	}

	## A width the user chose by dragging a column's resize gripper.
	ColumnOverride : { key : Str, width : U32 }

	## The column whose header shows a sort chevron, and its direction. The
	## app sorts the rows; the chevron only shows the order it chose.
	ColumnSort : [Unsorted, Ascending(Str), Descending(Str)]

	## Vertical spacing for report rows (`data-grid.md` §1).
	RowDensity : [Compact, Standard, Comfortable]

	## ListView selection modes (`list-view.md` §3).
	ListSelectionMode : [Single, Multiple, Extended]

	## A row key the keyboard cursor or range anchor rests on, if any.
	ListCursor : [Nowhere, At(Str)]

	## Keyboard focus, range anchor, and selected keys (in list order) of a list.
	ListSelection : { focus : ListCursor, anchor : ListCursor, selected : List(Str) }

	## Whether a tree branch shows its children.
	Expansion : [Expanded, Collapsed]

	## A request to expand or collapse one tree node.
	TreeExpansion : { key : Str, expansion : Expansion }

	## A tree node's parent: the tree root or another node's key.
	TreeParent : [Root, ChildOf(Str)]

	## One node of a flat tree description: siblings keep list order.
	TreeEntry : { key : Str, parent : TreeParent, expanded : Bool }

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

	## What a key press on a focused tree row asks for (`tree-view.md` §3).
	## `Focus` moves keyboard focus; in Single mode the caller also selects.
	TreeKeyAction : [Focus(Str), Expand(Str), Collapse(Str), ExpandSubtree(Str), Select(Str)]

	## Resolved ListView colours (`list-view.md` §2/§4, `data-grid.md` §2/§4).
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

	## Resolved TreeView colours (`tree-view.md` §2/§4).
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

	## Props for `FluentCollections.list_view` and `FluentCollections.hosted_list_view`.
	ListViewProps(ctx) := {
		label : Signal(ctx, Str),
		columns : List(Column),
		selected : Signal(ctx, Selection),
		on_select : HandlerOf(ctx, Selection),
		on_activate : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		sort : Signal(ctx, ColumnSort) ?? Engine.const(Unsorted),
		on_sort : [Ignore, Handle(HandlerOf(ctx, Str))] ?? Ignore,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		visible_rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		density : RowDensity ?? Standard,
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Props for `FluentCollections.tree_view` and `FluentCollections.hosted_tree_view`.
	TreeViewProps(ctx) := {
		label : Signal(ctx, Str),
		selected : Signal(ctx, Selection),
		on_select : HandlerOf(ctx, Selection),
		on_toggle : HandlerOf(ctx, TreeExpansion),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		visible_rows : U32 ?? 8,
		height : ControlHeight ?? AutoRows,
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	# --- Pure token resolution & serialization ---

	## Resolve ListView colours from Fluent tokens: Light/Dark use the
	## `list-view.md` state matrix with `data-grid.md` headers and gridlines;
	## high contrast maps every part onto the 8 contrast-theme slots.
	list_view_theme : FluentTokens.Tokens -> ListViewTheme
	list_view_theme = |t|
		if t.high_contrast {
			hc = contrast_slots(t)
			{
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
				focus_outer: t.focus_outer,
				focus_inner: t.focus_inner,
				high_contrast: Bool.True,
				font_family: t.typography.body.font_family,
			}
		} else {
			subtle_secondary = t.choice_list.hover_fill
			subtle_tertiary = t.choice_list.pressed_fill
			{
				bg: t.card,
				border: t.divider,
				header_bg: subtle_transparent,
				header_text: t.text_secondary,
				header_sortable_bg: subtle_transparent,
				header_sortable_text: t.text_secondary,
				header_hover: subtle_secondary,
				header_pressed: subtle_tertiary,
				header_hover_text: t.text_secondary,
				header_border: t.divider,
				row_bg: subtle_transparent,
				row_hover: subtle_secondary,
				row_pressed: subtle_tertiary,
				row_selected: subtle_secondary,
				row_selected_hover: subtle_tertiary,
				row_selected_pressed: subtle_secondary,
				pill: t.accent_fill,
				pill_disabled: t.tab.disabled_indicator,
				text: t.text_primary,
				hover_text: t.text_primary,
				selected_text: t.text_primary,
				secondary_text: t.text_secondary,
				disabled_text: t.text_disabled,
				group_header_bg: subtle_transparent,
				group_header_text: t.text_primary,
				divider: t.divider,
				sort_glyph: t.text_primary,
				focus_outer: t.focus_outer,
				focus_inner: t.focus_inner,
				high_contrast: Bool.False,
				font_family: t.typography.body.font_family,
			}
		}

	## Resolve TreeView colours from Fluent tokens (`tree-view.md` §2 for
	## Light/Dark, §4 for the 8-slot high-contrast state matrix).
	tree_view_theme : FluentTokens.Tokens -> TreeViewTheme
	tree_view_theme = |t|
		if t.high_contrast {
			hc = contrast_slots(t)
			{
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
				focus_outer: t.focus_outer,
				focus_inner: t.focus_inner,
				high_contrast: Bool.True,
				font_family: t.typography.body.font_family,
			}
		} else {
			subtle_secondary = t.choice_list.hover_fill
			subtle_tertiary = t.choice_list.pressed_fill
			{
				bg: subtle_transparent,
				border: subtle_transparent,
				hover_border: subtle_transparent,
				pressed_border: subtle_transparent,
				selected_border: subtle_transparent,
				selected_hover_border: subtle_transparent,
				selected_pressed_border: subtle_transparent,
				disabled_border: subtle_transparent,
				selected_disabled_border: subtle_transparent,
				item_hover: subtle_secondary,
				item_pressed: subtle_tertiary,
				item_selected: subtle_secondary,
				item_selected_hover: subtle_tertiary,
				item_selected_pressed: subtle_secondary,
				item_disabled: subtle_disabled,
				pill: t.accent_fill,
				pill_disabled: t.text_disabled,
				text: t.text_primary,
				hover_text: t.text_primary,
				pressed_text: t.text_secondary,
				selected_text: t.text_primary,
				selected_hover_text: t.text_primary,
				selected_pressed_text: t.text_secondary,
				chevron: t.text_primary,
				disabled_text: t.text_disabled,
				focus_outer: t.focus_outer,
				focus_inner: t.focus_inner,
				high_contrast: Bool.False,
				font_family: t.typography.body.font_family,
			}
		}

	## Static `lv-*` wire attributes for one token snapshot (the default-light
	## fallback a hosted list view's root carries before live facts arrive).
	list_view_theme_attrs : FluentTokens.Tokens -> List(Attr(ctx))
	list_view_theme_attrs = |tokens| FluentCollections.live_list_view_theme_attrs(Engine.const(tokens))

	## Reactive `lv-*` wire attributes (`#RRGGBBAA` colours, `lv-hc`, `lv-font-family`).
	live_list_view_theme_attrs : Signal(ctx, FluentTokens.Tokens) -> List(Attr(ctx))
	live_list_view_theme_attrs = |tokens| {
		th = tokens.map(FluentCollections.list_view_theme)
		[
			Engine.attr_s("lv-bg", th.map(|v| FluentTokens.format_rgba(v.bg))),
			Engine.attr_s("lv-border", th.map(|v| FluentTokens.format_rgba(v.border))),
			Engine.attr_s("lv-header-bg", th.map(|v| FluentTokens.format_rgba(v.header_bg))),
			Engine.attr_s("lv-header-text", th.map(|v| FluentTokens.format_rgba(v.header_text))),
			Engine.attr_s("lv-header-sortable-bg", th.map(|v| FluentTokens.format_rgba(v.header_sortable_bg))),
			Engine.attr_s("lv-header-sortable-text", th.map(|v| FluentTokens.format_rgba(v.header_sortable_text))),
			Engine.attr_s("lv-header-hover", th.map(|v| FluentTokens.format_rgba(v.header_hover))),
			Engine.attr_s("lv-header-pressed", th.map(|v| FluentTokens.format_rgba(v.header_pressed))),
			Engine.attr_s("lv-header-hover-text", th.map(|v| FluentTokens.format_rgba(v.header_hover_text))),
			Engine.attr_s("lv-header-border", th.map(|v| FluentTokens.format_rgba(v.header_border))),
			Engine.attr_s("lv-row-bg", th.map(|v| FluentTokens.format_rgba(v.row_bg))),
			Engine.attr_s("lv-row-hover", th.map(|v| FluentTokens.format_rgba(v.row_hover))),
			Engine.attr_s("lv-row-pressed", th.map(|v| FluentTokens.format_rgba(v.row_pressed))),
			Engine.attr_s("lv-row-selected", th.map(|v| FluentTokens.format_rgba(v.row_selected))),
			Engine.attr_s("lv-row-selected-hover", th.map(|v| FluentTokens.format_rgba(v.row_selected_hover))),
			Engine.attr_s("lv-row-selected-pressed", th.map(|v| FluentTokens.format_rgba(v.row_selected_pressed))),
			Engine.attr_s("lv-pill-color", th.map(|v| FluentTokens.format_rgba(v.pill))),
			Engine.attr_s("lv-pill-disabled", th.map(|v| FluentTokens.format_rgba(v.pill_disabled))),
			Engine.attr_s("lv-text", th.map(|v| FluentTokens.format_rgba(v.text))),
			Engine.attr_s("lv-hover-text", th.map(|v| FluentTokens.format_rgba(v.hover_text))),
			Engine.attr_s("lv-selected-text", th.map(|v| FluentTokens.format_rgba(v.selected_text))),
			Engine.attr_s("lv-secondary-text", th.map(|v| FluentTokens.format_rgba(v.secondary_text))),
			Engine.attr_s("lv-disabled-text", th.map(|v| FluentTokens.format_rgba(v.disabled_text))),
			Engine.attr_s("lv-group-header-bg", th.map(|v| FluentTokens.format_rgba(v.group_header_bg))),
			Engine.attr_s("lv-group-header-text", th.map(|v| FluentTokens.format_rgba(v.group_header_text))),
			Engine.attr_s("lv-divider", th.map(|v| FluentTokens.format_rgba(v.divider))),
			Engine.attr_s("lv-sort-glyph", th.map(|v| FluentTokens.format_rgba(v.sort_glyph))),
			Engine.attr_s("lv-focus-outer", th.map(|v| FluentTokens.format_rgba(v.focus_outer))),
			Engine.attr_s("lv-focus-inner", th.map(|v| FluentTokens.format_rgba(v.focus_inner))),
			Engine.attr_s("lv-hc", th.map(|v| bool_word(v.high_contrast))),
			Engine.attr_s("lv-font-family", th.map(|v| v.font_family)),
		]
	}

	## Static `tv-*` wire attributes for one token snapshot.
	tree_view_theme_attrs : FluentTokens.Tokens -> List(Attr(ctx))
	tree_view_theme_attrs = |tokens| FluentCollections.live_tree_view_theme_attrs(Engine.const(tokens))

	## Reactive `tv-*` wire attributes (`#RRGGBBAA` colours, `tv-hc`, `tv-font-family`).
	live_tree_view_theme_attrs : Signal(ctx, FluentTokens.Tokens) -> List(Attr(ctx))
	live_tree_view_theme_attrs = |tokens| {
		th = tokens.map(FluentCollections.tree_view_theme)
		[
			Engine.attr_s("tv-bg", th.map(|v| FluentTokens.format_rgba(v.bg))),
			Engine.attr_s("tv-border", th.map(|v| FluentTokens.format_rgba(v.border))),
			Engine.attr_s("tv-hover-border", th.map(|v| FluentTokens.format_rgba(v.hover_border))),
			Engine.attr_s("tv-pressed-border", th.map(|v| FluentTokens.format_rgba(v.pressed_border))),
			Engine.attr_s("tv-selected-border", th.map(|v| FluentTokens.format_rgba(v.selected_border))),
			Engine.attr_s("tv-selected-hover-border", th.map(|v| FluentTokens.format_rgba(v.selected_hover_border))),
			Engine.attr_s("tv-selected-pressed-border", th.map(|v| FluentTokens.format_rgba(v.selected_pressed_border))),
			Engine.attr_s("tv-disabled-border", th.map(|v| FluentTokens.format_rgba(v.disabled_border))),
			Engine.attr_s("tv-selected-disabled-border", th.map(|v| FluentTokens.format_rgba(v.selected_disabled_border))),
			Engine.attr_s("tv-item-hover", th.map(|v| FluentTokens.format_rgba(v.item_hover))),
			Engine.attr_s("tv-item-pressed", th.map(|v| FluentTokens.format_rgba(v.item_pressed))),
			Engine.attr_s("tv-item-selected", th.map(|v| FluentTokens.format_rgba(v.item_selected))),
			Engine.attr_s("tv-item-selected-hover", th.map(|v| FluentTokens.format_rgba(v.item_selected_hover))),
			Engine.attr_s("tv-item-selected-pressed", th.map(|v| FluentTokens.format_rgba(v.item_selected_pressed))),
			Engine.attr_s("tv-item-disabled", th.map(|v| FluentTokens.format_rgba(v.item_disabled))),
			Engine.attr_s("tv-pill-color", th.map(|v| FluentTokens.format_rgba(v.pill))),
			Engine.attr_s("tv-pill-disabled", th.map(|v| FluentTokens.format_rgba(v.pill_disabled))),
			Engine.attr_s("tv-text", th.map(|v| FluentTokens.format_rgba(v.text))),
			Engine.attr_s("tv-hover-text", th.map(|v| FluentTokens.format_rgba(v.hover_text))),
			Engine.attr_s("tv-pressed-text", th.map(|v| FluentTokens.format_rgba(v.pressed_text))),
			Engine.attr_s("tv-selected-text", th.map(|v| FluentTokens.format_rgba(v.selected_text))),
			Engine.attr_s("tv-selected-hover-text", th.map(|v| FluentTokens.format_rgba(v.selected_hover_text))),
			Engine.attr_s("tv-selected-pressed-text", th.map(|v| FluentTokens.format_rgba(v.selected_pressed_text))),
			Engine.attr_s("tv-chevron-color", th.map(|v| FluentTokens.format_rgba(v.chevron))),
			Engine.attr_s("tv-disabled-text", th.map(|v| FluentTokens.format_rgba(v.disabled_text))),
			Engine.attr_s("tv-focus-outer", th.map(|v| FluentTokens.format_rgba(v.focus_outer))),
			Engine.attr_s("tv-focus-inner", th.map(|v| FluentTokens.format_rgba(v.focus_inner))),
			Engine.attr_s("tv-hc", th.map(|v| bool_word(v.high_contrast))),
			Engine.attr_s("tv-font-family", th.map(|v| v.font_family)),
		]
	}

	# --- Controls ---

	## Pure-Roc Fluent 2 report ListView (`list-view.md`, headers per
	## `data-grid.md`) with explicit tokens: a 32 DIP column header row with
	## sort chevrons and divider hairlines, followed by the app's rows. The
	## root is a `list-box` for one column and a `table` for several.
	list_view : ListViewProps(ctx), List(Elem(ctx)), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	list_view = |props, rows, tokens| {
		header = list_header_bar(props.columns, props.sort, props.on_sort, props.enabled, tokens, [])
		role = if (props.columns.len() > 1) Table else ListBox
		Primitive.box(
			{
				layout: Engine.const(Primitive.Layout.{ dir: Column, w: Pct(100.0) }),
				a11y: collection_a11y(role, props.label, props.enabled),
				extra_attrs: list_view_root_attrs(props)
					.concat(FluentCollections.live_list_view_theme_attrs(tokens))
					.concat(props.extra_attrs),
			},
			[header].concat(rows),
		)
	}

	## Self-hosted Fluent 2 ListView for `Ui.list_view`. Rows stay direct
	## children of the root in the caller's context; live `roc-system-facts`
	## colours ride on a zero-sized `spec-kind="collection-theme"` carrier, and
	## the header row subscribes to the same facts for its own paint.
	hosted_list_view : ListViewProps(ctx), List(Elem(ctx)) -> Elem(ctx)
	hosted_list_view = |props, rows| {
		theme_carrier = FluentControls.with_system_facts(
			|facts, facts_attr| collection_theme_carrier(
				facts_attr,
				FluentCollections.live_list_view_theme_attrs(facts.map(FluentTokens.derive)),
			),
		)
		header = FluentControls.with_system_facts(
			|facts, facts_attr| list_header_bar(
				props.columns,
				props.sort.lift(),
				lift_sort_handler(props.on_sort),
				props.enabled.lift(),
				facts.map(FluentTokens.derive),
				[facts_attr],
			),
		)
		role = if (props.columns.len() > 1) Table else ListBox
		Primitive.box(
			{
				layout: Engine.const(Primitive.Layout.{ dir: Column, w: Pct(100.0) }),
				a11y: collection_a11y(role, props.label, props.enabled),
				extra_attrs: list_view_root_attrs(props)
					.concat(FluentCollections.list_view_theme_attrs(FluentTokens.default_light))
					.concat(props.extra_attrs),
			},
			[theme_carrier, header].concat(rows),
		)
	}

	## Pure-Roc Fluent 2 TreeView (`tree-view.md`) with explicit tokens:
	## 32 DIP rows, 16 DIP indent per level, 12 DIP chevron column glyphs
	## (`U+E76C` / `U+E70D`), 3 DIP accent pill, `a11y-role="tree"`.
	tree_view : TreeViewProps(ctx), Elem(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	tree_view = |props, nodes, tokens|
		Primitive.box(
			{
				layout: Engine.const(Primitive.Layout.{ dir: Column, w: Pct(100.0) }),
				a11y: collection_a11y(Tree, props.label, props.enabled),
				extra_attrs: tree_view_root_attrs(props)
					.concat(FluentCollections.live_tree_view_theme_attrs(tokens))
					.concat(props.extra_attrs),
			},
			[nodes],
		)

	## Self-hosted Fluent 2 TreeView for `Ui.tree_view`. Keeps `nodes : Elem(ctx)`
	## directly under the root while carrying live `roc-system-facts` tokens
	## via a zero-sized `spec-kind="collection-theme"` child.
	hosted_tree_view : TreeViewProps(ctx), Elem(ctx) -> Elem(ctx)
	hosted_tree_view = |props, nodes| {
		theme_carrier = FluentControls.with_system_facts(
			|facts, facts_attr| collection_theme_carrier(
				facts_attr,
				FluentCollections.live_tree_view_theme_attrs(facts.map(FluentTokens.derive)),
			),
		)
		Primitive.box(
			{
				layout: Engine.const(Primitive.Layout.{ dir: Column, w: Pct(100.0) }),
				a11y: collection_a11y(Tree, props.label, props.enabled),
				extra_attrs: tree_view_root_attrs(props)
					.concat(FluentCollections.tree_view_theme_attrs(FluentTokens.default_light))
					.concat(props.extra_attrs),
			},
			[theme_carrier, nodes],
		)
	}

	# --- Pure helpers (exported for unit testing) ---

	## Resolve column widths in DIPs for `available` DIPs of width. Fixed,
	## auto (120 DIP) and user-resized columns keep their width (never below
	## `min_width`); `Fill` / `Weighted` columns start at their `min_width`
	## and share what is left by weight, the last of them taking the rounding
	## remainder so the columns fill `available` exactly when they can.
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
						# U128 keeps a U32 spare times a U32 weight from overflowing.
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

	## Flatten a flat tree description into its visible rows: roots and
	## siblings in list order, children only under expanded branches. Keys
	## must be unique and nonempty, every parent must name a node, and every
	## node must reach the root.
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

		# Every parent exists, so a node that no walk from a root reaches sits on a cycle.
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

	## Apply a ListView key press (`list-view.md` §3): Up/Down/Home/End/PageUp/
	## PageDown move focus (`page_size` rows per page), selecting per `mode`;
	## Ctrl moves focus only; Shift extends a range from the anchor (Extended
	## and Multiple); Space/Enter is the primary gesture, Ctrl+Space toggles,
	## and Ctrl+A selects all or clears all.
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

	## Apply a TreeView key press to the focused row of the visible rows
	## (`tree-view.md` §3): Up/Down/Home/End move focus; Right expands a
	## collapsed branch or moves to its first child; Left collapses an
	## expanded branch or moves to the parent; Enter/Space selects; numpad
	## `*` expands the whole subtree. Ctrl moves focus only.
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

	## Segoe Fluent Icons sort chevron for a column header: `U+E70E`
	## (ChevronUp) when sorted ascending, `U+E70D` (ChevronDown) when
	## descending, empty when another column (or none) is sorted.
	header_sort_glyph : Str, ColumnSort -> Str
	header_sort_glyph = |key, sort| match sort {
		Ascending(sorted) if sorted == key => "\u(E70E)"
		Descending(sorted) if sorted == key => "\u(E70D)"
		_ => ""
	}

	## Spoken sort state for a column header's UIA HelpText (`data-grid.md` §4).
	header_sort_status : Str, ColumnSort -> Str
	header_sort_status = |key, sort| match sort {
		Ascending(sorted) if sorted == key => "Sorted ascending"
		Descending(sorted) if sorted == key => "Sorted descending"
		_ => ""
	}

	## Segoe Fluent Icons tree chevron: `U+E70D` (ChevronDown) for an expanded
	## branch, `U+E76C` (ChevronRight) for a collapsed one, empty for a leaf.
	tree_chevron_glyph : VisibleTreeRow -> Str
	tree_chevron_glyph = |row|
		if !row.has_children {
			""
		} else if row.is_expanded {
			"\u(E70D)"
		} else {
			"\u(E76C)"
		}

	## Left offset in DIPs of a tree row's content: 4 DIP backplate inset,
	## 16 DIP per depth level, and the 40 DIP chevron column (`tree-view.md` §1).
	tree_content_offset : U32 -> U32
	tree_content_offset = |depth| 4 + 16 * depth + 40

	## The `lv-sort` wire value: empty, or `+` / `-` before the column key.
	sort_word : ColumnSort -> Str
	sort_word = |sort| match sort {
		Unsorted => ""
		Ascending(key) => "+${key}"
		Descending(key) => "-${key}"
	}

	## The `lv-columns` wire value: one `key,width,min,align,numerals,heading`
	## record per column joined by `;`, with `%`, `,` and `;` in keys and
	## headings escaped as `%25`, `%2C` and `%3B`. Width is `auto`, a DIP
	## count, `fill`, or `fill:<weight>`.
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

	## Decode a `toggle` event payload: `1<key>` expands, `0<key>` collapses.
	decode_tree_toggle : Str -> TreeExpansion
	decode_tree_toggle = |payload|
		if payload.starts_with("1") {
			{ key: payload.drop_prefix("1"), expansion: Expanded }
		} else {
			{ key: payload.drop_prefix("0"), expansion: Collapsed }
		}

	## Encode a toggle request as its `toggle` event payload.
	encode_tree_toggle : TreeExpansion -> Str
	encode_tree_toggle = |request| match request.expansion {
		Expanded => "1${request.key}"
		Collapsed => "0${request.key}"
	}
}

# --- Private constants ---

subtle_transparent : SystemFacts.Rgba
subtle_transparent = SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x00)

subtle_disabled : SystemFacts.Rgba
subtle_disabled = SystemFacts.rgba(0xFF, 0xFF, 0xFF, 0x00)

default_column_width : U64
default_column_width = 120

max_u32 : U64
max_u32 = 4294967295

header_height : F32
header_height = 32.0

# --- Token helpers ---

## The 8 contrast-theme slots behind a high-contrast token set. FluentTokens
## keeps no raw palette, so each slot is read from a token that
## `derive_high_contrast` fills with exactly that slot (pinned by the tests).
contrast_slots : FluentTokens.Tokens -> SystemFacts.ContrastPalette
contrast_slots = |t| SystemFacts.ContrastPalette.{
	window: t.window,
	window_text: t.text_primary,
	highlight: t.accent_fill,
	highlight_text: t.choice_list.selected_text,
	button: t.choice_list.combo_bg,
	button_text: t.choice_list.text,
	hotlight: t.accent_text,
	gray_text: t.text_disabled,
}

bool_word : Bool -> Str
bool_word = |value| if (value) "true" else "false"

## One value per item, built into a new list. As in `Ui` and `FluentControls`,
## this avoids `List.map`'s in-place reuse path, which corrupts the heap when
## the output element is larger than the input (Roc nightly-2026-11-26-890d6c8).
fresh_map : List(item), (item -> out) -> List(out)
fresh_map = |items, make| items.fold(List.with_capacity(items.len()), |built, item| built.append(make(item)))

is_activation_key : Str -> Bool
is_activation_key = |key| key == "Enter" or key == " " or key == "Space"

# --- Selection & tree helpers ---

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

## Stack frames for a sibling list, pushed so the first sibling pops first.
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

## The anchor of a range: the recorded anchor if it is still a row, else the
## focused row, else the range's target.
range_anchor : List(Str), FluentCollections.ListSelection, Str -> Str
range_anchor = |keys, state, target| match state.anchor {
	At(anchor) if keys.contains(anchor) => anchor
	_ =>
		match state.focus {
			At(focus) if keys.contains(focus) => focus
			_ => target
		}
}

## The keys from `from` to `to`, inclusive, in list order.
key_range : List(Str), Str, Str -> List(Str)
key_range = |keys, from, to| match (key_index(keys, from), key_index(keys, to)) {
	(Found(a), Found(b)) => {
		lo = a.min(b)
		hi = a.max(b)
		keys.sublist({ start: lo, len: hi - lo + 1 })
	}
	_ => [to]
}

## Selected keys in list order, dropping keys that are no longer rows.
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
				Fill => Grow({ weight: 1, min })
				Weighted(weight) => Grow({ weight: weight.to_u64().max(1), min })
			}
	}
}

column_width_word : FluentCollections.ColumnWidth -> Str
column_width_word = |width| match width {
	Auto => "auto"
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

density_word : FluentCollections.RowDensity -> Str
density_word = |density| match density {
	Compact => "compact"
	Standard => "standard"
	Comfortable => "comfortable"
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
	# Only ASCII bytes replace ASCII bytes, so the result stays valid UTF-8.
	Str.from_utf8($out) ?? text
}

# --- View helpers ---

collection_a11y : Primitive.Role, Signal(ctx, Str), Signal(ctx, Bool) -> Signal(ctx, Primitive.A11y)
collection_a11y = |role, label, enabled| { label, enabled }.Engine.Signal.map(
	|{ label: name, enabled: on }| Primitive.A11y.{ role: Role(role), name, disabled: !on },
)

collection_theme_carrier : Attr(ctx), List(Attr(ctx)) -> Elem(ctx)
collection_theme_carrier = |facts_attr, theme_attrs|
	Primitive.box(
		{
			layout: Engine.const(Primitive.Layout.{ w: Px(0.0), h: Px(0.0) }),
			extra_attrs: [Engine.attr("spec-kind", "collection-theme"), facts_attr].concat(theme_attrs),
		},
		[],
	)

list_view_root_attrs : FluentCollections.ListViewProps(ctx) -> List(Attr(ctx))
list_view_root_attrs = |props| {
	activate = match props.on_activate {
		Ignore => []
		Handle(handler) => [Engine.on("activate", handler)]
	}
	sort = match props.on_sort {
		Ignore => []
		Handle(handler) => [Engine.on("sort", handler)]
	}
	[
		Engine.attr("spec-kind", "list-view"),
		Engine.attr_s("spec-selected", props.selected.map(FluentControls.selection_word)),
		Engine.attr("lv-columns", FluentCollections.encode_columns(props.columns)),
		Engine.attr_s("lv-sort", props.sort.map(FluentCollections.sort_word)),
		Engine.attr("height", FluentControls.control_height_word(props.height)),
		Engine.attr("visible-rows", props.visible_rows.to_str()),
		Engine.attr("row-density", density_word(props.density)),
		Engine.on("select", props.on_select.from_payload_by(Engine.const({}), |_, key| FluentControls.selection_from_key(key))),
	]
		.concat(activate)
		.concat(sort)
}

tree_view_root_attrs : FluentCollections.TreeViewProps(ctx) -> List(Attr(ctx))
tree_view_root_attrs = |props| [
	Engine.attr("spec-kind", "tree-view"),
	Engine.attr_s("spec-selected", props.selected.map(FluentControls.selection_word)),
	Engine.attr("height", FluentControls.control_height_word(props.height)),
	Engine.attr("visible-rows", props.visible_rows.to_str()),
	Engine.on("select", props.on_select.from_payload_by(Engine.const({}), |_, key| FluentControls.selection_from_key(key))),
	Engine.on("toggle", props.on_toggle.from_payload_by(Engine.const({}), |_, payload| FluentCollections.decode_tree_toggle(payload))),
]

lift_sort_handler : [Ignore, Handle(HandlerOf(ctx, Str))] -> [Ignore, Handle(HandlerOf(Engine.In(ctx, s), Str))]
lift_sort_handler = |on_sort| match on_sort {
	Ignore => Ignore
	Handle(handler) => Handle(handler.lift())
}

## The 32 DIP column header row (`data-grid.md` §1): one header per column,
## sized like `compute_column_widths`, with a 1 DIP header separator.
list_header_bar : List(FluentCollections.Column), Signal(ctx, FluentCollections.ColumnSort), [Ignore, Handle(HandlerOf(ctx, Str))], Signal(ctx, Bool), Signal(ctx, FluentTokens.Tokens), List(Attr(ctx)) -> Elem(ctx)
list_header_bar = |columns, sort, on_sort, enabled, tokens, extra_attrs| {
	theme = tokens.map(FluentCollections.list_view_theme)
	count = columns.len()
	var $cells = List.with_capacity(count)
	var $at = 0.U64
	for column in columns {
		edge = { first: $at == 0, last: $at + 1 == count }
		$cells = $cells.append(header_cell(column, edge, sort, on_sort, enabled, theme))
		$at = $at + 1
	}
	Primitive.box(
		{
			layout: Engine.const(
				Primitive.Layout.{
					dir: Row,
					align: Stretch,
					w: Pct(100.0),
					h: Px(header_height),
					min_h: Px(header_height),
					shrink: 0.0,
				},
			),
			paint: theme.map(
				|th| Primitive.Paint.{
					fill: fill_of(th.header_bg),
					border_color: Color(th.header_border),
					border_width: PerEdge(Primitive.Edges.{ bottom: 1.0 }),
				},
			),
			extra_attrs: [Engine.attr("spec-kind", "list-view-header")].concat(extra_attrs),
		},
		$cells,
	)
}

header_cell : FluentCollections.Column, { first : Bool, last : Bool }, Signal(ctx, FluentCollections.ColumnSort), [Ignore, Handle(HandlerOf(ctx, Str))], Signal(ctx, Bool), Signal(ctx, FluentCollections.ListViewTheme) -> Elem(ctx)
header_cell = |column, edge, sort, on_sort, enabled, theme| match on_sort {
	Ignore => static_header_cell(column, edge, sort, enabled, theme)
	Handle(handler) =>
		Engine.when(
			enabled,
			|| sortable_header_cell(column, edge, sort, handler, theme),
			|| static_header_cell(column, edge, sort, enabled, theme),
		)
}

## A header that cannot sort (or a disabled list's header): Rest colours only.
static_header_cell : FluentCollections.Column, { first : Bool, last : Bool }, Signal(ctx, FluentCollections.ColumnSort), Signal(ctx, Bool), Signal(ctx, FluentCollections.ListViewTheme) -> Elem(ctx)
static_header_cell = |column, edge, sort, enabled, theme| {
	inks = { enabled, theme }.Engine.Signal.map(
		|{ enabled: on, theme: th }|
			if on {
				{ text: th.header_text, glyph: th.sort_glyph }
			} else {
				{ text: th.disabled_text, glyph: th.disabled_text }
			},
	)
	a11y = { enabled, sort }.Engine.Signal.map(
		|{ enabled: on, sort: s }| Primitive.A11y.{
			role: Role(ColumnHeader),
			name: column.heading,
			description: FluentCollections.header_sort_status(column.key, s),
			disabled: !on,
		},
	)
	Primitive.box(
		{
			layout: Engine.const(header_cell_layout(column, edge)),
			paint: theme.map(|th| header_paint(th, th.header_bg, edge, Default)),
			a11y,
			extra_attrs: header_cell_attrs(column),
		},
		header_content(column, sort, inks, theme),
	)
}

## A sortable header (`data-grid.md` §2): hover `subtle.secondary`, pressed
## `subtle.tertiary`; a click or UIA Invoke reports the column key. Keyboard
## sorting arrives through the list's `sort` event, since the list is one
## tab stop.
sortable_header_cell : FluentCollections.Column, { first : Bool, last : Bool }, Signal(ctx, FluentCollections.ColumnSort), HandlerOf(ctx, Str), Signal(ctx, FluentCollections.ListViewTheme) -> Elem(ctx)
sortable_header_cell = |column, edge, sort, on_sort, theme| Engine.state(
	{ hovered: Bool.False, pressed: Bool.False },
	|local| {
		sort_l = sort.lift()
		theme_l = theme.lift()
		on_sort_l = on_sort.lift()

		on_hover = local.set_value(|s, hovered| { ..s, hovered, pressed: if (hovered) s.pressed else Bool.False })
		on_down = local.set_value(
			|s, ev| match ev {
				Ok(ptr) if ptr.button == 0 => { ..s, pressed: Bool.True }
				_ => s
			},
		)
		on_up = local.set_value(|s, _| { ..s, pressed: Bool.False })
		on_click = on_sort_l.from_payload_by(Engine.const({}), |_, _| column.key)
		on_a11y = on_sort_l.from_payload_by(Engine.const({}), |_, _| column.key)

		visual = { local: local.signal(), theme: theme_l }.Engine.Signal
		inks = visual.map(
			|{ local: s, theme: th }|
				if s.pressed or s.hovered {
					{ text: th.header_hover_text, glyph: th.header_hover_text }
				} else {
					{ text: th.header_sortable_text, glyph: th.sort_glyph }
				},
		)
		paint = visual.map(
			|{ local: s, theme: th }| {
				fill = if s.pressed {
					th.header_pressed
				} else if s.hovered {
					th.header_hover
				} else {
					th.header_sortable_bg
				}
				header_paint(th, fill, edge, Pointer)
			},
		)
		a11y = sort_l.map(
			|s| Primitive.A11y.{
				role: Role(ColumnHeader),
				name: column.heading,
				description: FluentCollections.header_sort_status(column.key, s),
				actions: [Click],
			},
		)
		Primitive.box(
			{
				layout: Engine.const(header_cell_layout(column, edge)),
				paint,
				a11y,
				input: {
					capture_pointer: CaptureOnPress,
					on_click: OnClickRaw(on_click),
					on_hover_change: Handle(on_hover),
					on_pointer_down: Handle(on_down),
					on_pointer_up: Handle(on_up),
					on_a11y_action: Handle(on_a11y),
				},
				extra_attrs: header_cell_attrs(column),
			},
			header_content(column, sort_l, inks, theme_l),
		)
	},
)

header_cell_attrs : FluentCollections.Column -> List(Attr(ctx))
header_cell_attrs = |column| [
	Engine.attr("spec-kind", "list-view-column-header"),
	Engine.attr("list-key", column.key),
]

## Header width per `column_plan`: sized columns are fixed, growing columns
## start at their minimum and share the rest by weight. Cell padding is 16
## before the first column and 12 per side otherwise (`list-view.md` §5).
header_cell_layout : FluentCollections.Column, { first : Bool, last : Bool } -> Primitive.Layout
header_cell_layout = |column, edge| {
	pad = Primitive.Edges.{ top: 0.0, right: 12.0, bottom: 0.0, left: if (edge.first) 16.0 else 12.0 }
	match column_plan(column, []) {
		Sized(width) => Primitive.Layout.{
			dir: Row,
			align: Center,
			pad,
			w: Px(width.to_f32()),
			min_w: Px(width.to_f32()),
			shrink: 0.0,
		}
		Grow(grow) => Primitive.Layout.{
			dir: Row,
			align: Center,
			pad,
			grow: grow.weight.to_f32(),
			shrink: 0.0,
			w: Px(grow.min.to_f32()),
			min_w: Px(grow.min.to_f32()),
		}
	}
}

## Header fill plus the 1 DIP trailing column gridline, suppressed on the last header.
header_paint : FluentCollections.ListViewTheme, SystemFacts.Rgba, { first : Bool, last : Bool }, Primitive.Cursor -> Primitive.Paint
header_paint = |th, fill, edge, cursor| Primitive.Paint.{
	fill: fill_of(fill),
	border_color: if (edge.last) NoBorder else Color(th.divider),
	border_width: if (edge.last) Uniform(0.0) else PerEdge(Primitive.Edges.{ right: 1.0 }),
	cursor,
}

## Heading text (body 14/20, single line with ellipsis) and the 16 x 16 sort
## chevron at the trailing edge with 4 DIP before it (`data-grid.md` §1).
header_content : FluentCollections.Column, Signal(ctx, FluentCollections.ColumnSort), Signal(ctx, { text : SystemFacts.Rgba, glyph : SystemFacts.Rgba }), Signal(ctx, FluentCollections.ListViewTheme) -> List(Elem(ctx))
header_content = |column, sort, inks, theme| {
	glyph = sort.map(|s| FluentCollections.header_sort_glyph(column.key, s))
	label_style = { inks, theme }.Engine.Signal.map(
		|{ inks: ink, theme: th }| Primitive.TextPaint.{
			font_family: th.font_family,
			font_size: 14.0,
			font_weight: 400,
			color: ink.text,
			align: column.align,
			wrap: Ellipsis,
		},
	)
	glyph_style = inks.map(
		|ink| Primitive.TextPaint.{
			font_family: "Segoe Fluent Icons",
			font_size: 12.0,
			font_weight: 400,
			color: ink.glyph,
			align: Center,
			wrap: NoWrap,
		},
	)
	glyph_layout = glyph.map(
		|g|
			if g.is_empty() {
				Primitive.Layout.{ w: Px(0.0), min_w: Px(0.0), shrink: 0.0 }
			} else {
				Primitive.Layout.{
					layout_margin: Primitive.Edges.{ left: 4.0 },
					w: Px(16.0),
					min_w: Px(16.0),
					h: Px(16.0),
					shrink: 0.0,
				}
			},
	)
	[
		Primitive.text(
			Engine.const(column.heading),
			{
				layout: Engine.const(Primitive.Layout.{ grow: 1.0, shrink: 1.0, min_w: Px(0.0) }),
				style: label_style,
			},
		),
		Primitive.text(glyph, { layout: glyph_layout, style: glyph_style }),
	]
}

fill_of : SystemFacts.Rgba -> [NoFill, Color(SystemFacts.Rgba)]
fill_of = |color| if (color.a == 0) NoFill else Color(color)

# --- Tests ---

aquatic_palette : SystemFacts.ContrastPalette
aquatic_palette = SystemFacts.ContrastPalette.{
	window: SystemFacts.rgb(0x20, 0x20, 0x20),
	window_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
	highlight: SystemFacts.rgb(0x8E, 0xE3, 0xF0),
	highlight_text: SystemFacts.rgb(0x26, 0x3B, 0x50),
	button: SystemFacts.rgb(0x20, 0x20, 0x20),
	button_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
	hotlight: SystemFacts.rgb(0x75, 0xE9, 0xFC),
	gray_text: SystemFacts.rgb(0xA6, 0xA6, 0xA6),
}

night_sky_palette : SystemFacts.ContrastPalette
night_sky_palette = SystemFacts.ContrastPalette.{
	window: SystemFacts.rgb(0x00, 0x00, 0x00),
	window_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
	highlight: SystemFacts.rgb(0xD6, 0xB4, 0xFD),
	highlight_text: SystemFacts.rgb(0x2B, 0x2B, 0x2B),
	button: SystemFacts.rgb(0x00, 0x00, 0x00),
	button_text: SystemFacts.rgb(0xFF, 0xEE, 0x32),
	hotlight: SystemFacts.rgb(0x80, 0x80, 0xFF),
	gray_text: SystemFacts.rgb(0xA6, 0xA6, 0xA6),
}

desert_palette : SystemFacts.ContrastPalette
desert_palette = SystemFacts.ContrastPalette.{
	window: SystemFacts.rgb(0xFF, 0xFA, 0xEF),
	window_text: SystemFacts.rgb(0x3D, 0x3D, 0x3D),
	highlight: SystemFacts.rgb(0x90, 0x39, 0x09),
	highlight_text: SystemFacts.rgb(0xFF, 0xF5, 0xE3),
	button: SystemFacts.rgb(0xFF, 0xFA, 0xEF),
	button_text: SystemFacts.rgb(0x20, 0x20, 0x20),
	hotlight: SystemFacts.rgb(0x1C, 0x5E, 0x75),
	gray_text: SystemFacts.rgb(0x67, 0x67, 0x67),
}

hc_tokens : SystemFacts.ContrastPalette -> FluentTokens.Tokens
hc_tokens = |palette| FluentTokens.derive({ ..SystemFacts.default_dark, high_contrast: HighContrast(palette) })

## The contrast-slot recovery returns every one of the 8 palette slots unchanged.
expect {
	contrast_slots(hc_tokens(aquatic_palette)) == aquatic_palette
		and contrast_slots(hc_tokens(night_sky_palette)) == night_sky_palette
		and contrast_slots(hc_tokens(desert_palette)) == desert_palette
}

## Light ListView tokens serialize to the exact `tokens.json` `color.light` values.
expect {
	fmt = FluentTokens.format_rgba
	lv = FluentCollections.list_view_theme(FluentTokens.default_light)
	fmt(lv.bg) == "#FFFFFFB3"
		and fmt(lv.border) == "#0000000F"
		and fmt(lv.header_bg) == "#FFFFFF00"
		and fmt(lv.header_text) == "#0000009E"
		and fmt(lv.header_hover) == "#00000009"
		and fmt(lv.header_pressed) == "#00000006"
		and fmt(lv.header_border) == "#0000000F"
		and fmt(lv.row_bg) == "#FFFFFF00"
		and fmt(lv.row_hover) == "#00000009"
		and fmt(lv.row_pressed) == "#00000006"
		and fmt(lv.row_selected) == "#00000009"
		and fmt(lv.row_selected_hover) == "#00000006"
		and fmt(lv.row_selected_pressed) == "#00000009"
		and fmt(lv.pill) == "#005FB8FF"
		and fmt(lv.pill_disabled) == "#00000037"
		and fmt(lv.text) == "#000000E4"
		and fmt(lv.selected_text) == "#000000E4"
		and fmt(lv.secondary_text) == "#0000009E"
		and fmt(lv.disabled_text) == "#0000005C"
		and fmt(lv.group_header_text) == "#000000E4"
		and fmt(lv.divider) == "#0000000F"
		and fmt(lv.sort_glyph) == "#000000E4"
		and fmt(lv.focus_outer) == "#000000E4"
		and fmt(lv.focus_inner) == "#FFFFFFB3"
		and !lv.high_contrast
		and lv.font_family == "Segoe UI Variable Text"
}

## Dark ListView tokens serialize to the exact `tokens.json` `color.dark` values.
expect {
	fmt = FluentTokens.format_rgba
	lv = FluentCollections.list_view_theme(FluentTokens.default_dark)
	fmt(lv.bg) == "#FFFFFF0D"
		and fmt(lv.border) == "#FFFFFF15"
		and fmt(lv.header_text) == "#FFFFFFC5"
		and fmt(lv.row_hover) == "#FFFFFF0F"
		and fmt(lv.row_pressed) == "#FFFFFF0A"
		and fmt(lv.row_selected) == "#FFFFFF0F"
		and fmt(lv.pill) == "#60CDFFFF"
		and fmt(lv.pill_disabled) == "#FFFFFF28"
		and fmt(lv.text) == "#FFFFFFFF"
		and fmt(lv.disabled_text) == "#FFFFFF5D"
		and fmt(lv.divider) == "#FFFFFF15"
		and fmt(lv.focus_outer) == "#FFFFFFFF"
		and fmt(lv.focus_inner) == "#000000B3"
}

## Aquatic and Night Sky high-contrast ListView tokens use the contrast slots from `tokens.json`.
expect {
	fmt = FluentTokens.format_rgba
	lv = FluentCollections.list_view_theme(hc_tokens(aquatic_palette))
	night = FluentCollections.list_view_theme(hc_tokens(night_sky_palette))
	lv.high_contrast
		and fmt(lv.bg) == "#202020FF"
		and fmt(lv.border) == "#A6A6A6FF"
		and fmt(lv.header_bg) == "#202020FF"
		and fmt(lv.header_text) == "#FFFFFFFF"
		and fmt(lv.header_hover) == "#8EE3F0FF"
		and fmt(lv.header_hover_text) == "#263B50FF"
		and fmt(lv.row_bg) == "#202020FF"
		and fmt(lv.row_hover) == "#8EE3F0FF"
		and fmt(lv.row_selected) == "#8EE3F0FF"
		and fmt(lv.pill) == "#263B50FF"
		and fmt(lv.pill_disabled) == "#A6A6A6FF"
		and fmt(lv.text) == "#FFFFFFFF"
		and fmt(lv.selected_text) == "#263B50FF"
		and fmt(lv.disabled_text) == "#A6A6A6FF"
		and fmt(lv.divider) == "#A6A6A6FF"
		and fmt(lv.focus_outer) == "#FFFFFFFF"
		and fmt(lv.focus_inner) == "#202020FF"
		and fmt(night.header_sortable_bg) == "#000000FF"
		and fmt(night.header_sortable_text) == "#FFEE32FF"
		and fmt(night.group_header_text) == "#FFEE32FF"
		and fmt(night.text) == "#FFFFFFFF"
}

## Light and Dark TreeView tokens follow the `tree-view.md` §2 state matrix exactly.
expect {
	fmt = FluentTokens.format_rgba
	tv = FluentCollections.tree_view_theme(FluentTokens.default_light)
	dark = FluentCollections.tree_view_theme(FluentTokens.default_dark)
	fmt(tv.bg) == "#FFFFFF00"
		and fmt(tv.border) == "#FFFFFF00"
		and fmt(tv.item_hover) == "#00000009"
		and fmt(tv.item_pressed) == "#00000006"
		and fmt(tv.item_selected) == "#00000009"
		and fmt(tv.item_selected_hover) == "#00000006"
		and fmt(tv.item_selected_pressed) == "#00000009"
		and fmt(tv.item_disabled) == "#FFFFFF00"
		and fmt(tv.pill) == "#005FB8FF"
		and fmt(tv.pill_disabled) == "#0000005C"
		and fmt(tv.text) == "#000000E4"
		and fmt(tv.pressed_text) == "#0000009E"
		and fmt(tv.selected_text) == "#000000E4"
		and fmt(tv.selected_pressed_text) == "#0000009E"
		and fmt(tv.chevron) == "#000000E4"
		and fmt(tv.disabled_text) == "#0000005C"
		and fmt(tv.focus_outer) == "#000000E4"
		and fmt(tv.focus_inner) == "#FFFFFFB3"
		and !tv.high_contrast
		and fmt(dark.item_hover) == "#FFFFFF0F"
		and fmt(dark.item_pressed) == "#FFFFFF0A"
		and fmt(dark.pill) == "#60CDFFFF"
		and fmt(dark.text) == "#FFFFFFFF"
		and fmt(dark.pressed_text) == "#FFFFFFC5"
		and fmt(dark.disabled_text) == "#FFFFFF5D"
		and fmt(dark.focus_inner) == "#000000B3"
}

## Aquatic and Night Sky TreeView tokens follow the `tree-view.md` §4 high-contrast matrix.
expect {
	fmt = FluentTokens.format_rgba
	tv = FluentCollections.tree_view_theme(hc_tokens(aquatic_palette))
	night = FluentCollections.tree_view_theme(hc_tokens(night_sky_palette))
	tv.high_contrast
		and fmt(tv.bg) == "#202020FF"
		and fmt(tv.border) == "#202020FF"
		and fmt(tv.item_hover) == "#202020FF"
		and fmt(tv.hover_text) == "#8EE3F0FF"
		and fmt(tv.hover_border) == "#8EE3F0FF"
		and fmt(tv.item_selected) == "#202020FF"
		and fmt(tv.selected_text) == "#8EE3F0FF"
		and fmt(tv.selected_border) == "#8EE3F0FF"
		and fmt(tv.pill) == "#8EE3F0FF"
		and fmt(tv.text) == "#FFFFFFFF"
		and fmt(tv.chevron) == "#FFFFFFFF"
		and fmt(tv.disabled_text) == "#A6A6A6FF"
		and fmt(tv.pill_disabled) == "#A6A6A6FF"
		and fmt(tv.selected_disabled_border) == "#A6A6A6FF"
		and fmt(night.text) == "#FFEE32FF"
		and fmt(night.item_selected_hover) == "#000000FF"
		and fmt(night.selected_hover_text) == "#FFEE32FF"
		and fmt(night.selected_hover_border) == "#FFEE32FF"
		and fmt(night.hover_text) == "#D6B4FDFF"
}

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
		and [0, 1, 2].map(FluentCollections.tree_content_offset) == [44, 60, 76]
}

## Expanded nested branches show grandchildren, and a child listed before its parent still nests under it.
expect {
	opened = tree_fixture.map(|entry| if (entry.key == "b") { ..entry, expanded: Bool.True } else entry)
	nested = FluentCollections.flatten_tree_visible(opened) ?? []
	early = FluentCollections.flatten_tree_visible([
		{ key: "leaf", parent: ChildOf("top"), expanded: Bool.False },
		{ key: "top", parent: Root, expanded: Bool.True },
	])
		?? []
	nested.map(|row| (row.key, row.depth)) == [("docs", 0), ("a", 1), ("b", 1), ("c", 2), ("music", 0)]
		and nested.map(|row| row.is_expanded) == [Bool.True, Bool.False, Bool.True, Bool.False, Bool.False]
		and early.map(|row| (row.key, row.depth, row.parent)) == [("top", 0, Root), ("leaf", 1, ChildOf("top"))]
		and FluentCollections.flatten_tree_visible([]) == Ok([])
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
	self_parent = FluentCollections.flatten_tree_visible([{ key: "me", parent: ChildOf("me"), expanded: Bool.True }])
	empty == Err(EmptyKey)
		and duplicate == Err(DuplicateKey("a"))
		and orphan == Err(MissingParent({ key: "x", parent: "ghost" }))
		and cycle == Err(Cycle("p"))
		and self_parent == Err(Cycle("me"))
}

## Tree keys: Right expands, Right descends, Left ascends, Left collapses; Up/Down/Home/End move; Enter selects.
expect {
	key = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{} }
	ctrl = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{ ctrl: Bool.True } }
	collapsed = FluentCollections.flatten_tree_visible(tree_fixture.map(|entry| { ..entry, expanded: Bool.False })) ?? []
	expanded = FluentCollections.flatten_tree_visible(tree_fixture) ?? []
	step = FluentCollections.step_tree_key
	step(collapsed, "docs", key("ArrowRight")) == Ok(Expand("docs"))
		and step(expanded, "docs", key("ArrowRight")) == Ok(Focus("a"))
		and step(expanded, "a", key("ArrowRight")) == Err(Ignored)
		and step(expanded, "a", key("ArrowLeft")) == Ok(Focus("docs"))
		and step(expanded, "docs", key("ArrowLeft")) == Ok(Collapse("docs"))
		and step(collapsed, "docs", key("ArrowLeft")) == Err(Ignored)
		and step(expanded, "b", key("ArrowLeft")) == Ok(Focus("docs"))
		and step(expanded, "a", key("ArrowDown")) == Ok(Focus("b"))
		and step(expanded, "a", key("ArrowUp")) == Ok(Focus("docs"))
		and step(expanded, "docs", key("ArrowUp")) == Err(Ignored)
		and step(expanded, "music", key("ArrowDown")) == Err(Ignored)
		and step(expanded, "b", key("Home")) == Ok(Focus("docs"))
		and step(expanded, "docs", key("End")) == Ok(Focus("music"))
		and step(expanded, "missing", key("ArrowDown")) == Ok(Focus("docs"))
		and step(expanded, "b", key("Enter")) == Ok(Select("b"))
		and step(expanded, "b", key("Space")) == Ok(Select("b"))
		and step(expanded, "music", key("*")) == Ok(ExpandSubtree("music"))
		and step(expanded, "a", key("*")) == Err(Ignored)
		and step(expanded, "a", ctrl("ArrowDown")) == Ok(Focus("b"))
		and step(expanded, "docs", ctrl("ArrowRight")) == Err(Ignored)
		and step(expanded, "a", key("Tab")) == Err(Ignored)
		and step([], "a", key("ArrowDown")) == Err(Ignored)
}

## Single and Extended lists select on arrow keys; Ctrl moves focus only; PageUp/PageDown/Home/End jump.
expect {
	keys = ["a", "b", "c", "d", "e"]
	key = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{} }
	ctrl = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{ ctrl: Bool.True } }
	start = { focus: At("b"), anchor: At("b"), selected: ["b"] }
	blank = { focus: Nowhere, anchor: Nowhere, selected: [] }
	step = FluentCollections.step_list_selection
	step(keys, start, Single, 2, key("ArrowDown")) == Ok({ focus: At("c"), anchor: At("c"), selected: ["c"] })
		and step(keys, start, Single, 2, key("ArrowUp")) == Ok({ focus: At("a"), anchor: At("a"), selected: ["a"] })
		and step(keys, start, Extended, 2, key("PageDown")) == Ok({ focus: At("d"), anchor: At("d"), selected: ["d"] })
		and step(keys, start, Single, 10, key("PageDown")) == Ok({ focus: At("e"), anchor: At("e"), selected: ["e"] })
		and step(keys, start, Single, 2, key("PageUp")) == Ok({ focus: At("a"), anchor: At("a"), selected: ["a"] })
		and step(keys, start, Single, 2, key("End")) == Ok({ focus: At("e"), anchor: At("e"), selected: ["e"] })
		and step(keys, start, Single, 2, key("Home")) == Ok({ focus: At("a"), anchor: At("a"), selected: ["a"] })
		and step(keys, start, Single, 2, ctrl("ArrowDown")) == Ok({ focus: At("c"), anchor: At("b"), selected: ["b"] })
		and step(keys, blank, Single, 2, key("ArrowDown")) == Ok({ focus: At("a"), anchor: At("a"), selected: ["a"] })
		and step(keys, start, Single, 2, key("Space")) == Ok(start)
		and step(keys, start, Single, 2, ctrl("Space")) == Ok({ focus: At("b"), anchor: At("b"), selected: [] })
		and step(keys, start, Single, 2, ctrl("a")) == Err(Ignored)
		and step(keys, blank, Single, 2, key("Enter")) == Err(Ignored)
		and step(keys, start, Single, 2, key("Tab")) == Err(Ignored)
		and step([], blank, Single, 2, key("ArrowDown")) == Err(Ignored)
}

## Extended and Multiple lists extend ranges from the anchor, toggle with Ctrl+Space, and select or clear all with Ctrl+A.
expect {
	keys = ["a", "b", "c", "d", "e"]
	key = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{} }
	ctrl = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{ ctrl: Bool.True } }
	shift = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{ shift: Bool.True } }
	ctrl_shift = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{ ctrl: Bool.True, shift: Bool.True } }
	step = FluentCollections.step_list_selection
	start = { focus: At("b"), anchor: At("b"), selected: ["b"] }
	ranged = step(keys, start, Extended, 2, shift("ArrowDown")) ?? start
	ranged_twice = step(keys, ranged, Extended, 2, shift("ArrowDown")) ?? start
	back_up = step(keys, ranged_twice, Extended, 2, shift("Home")) ?? start
	held = { focus: At("e"), anchor: At("e"), selected: ["a", "e"] }
	multi = { focus: At("b"), anchor: At("b"), selected: ["d"] }
	ranged == { focus: At("c"), anchor: At("b"), selected: ["b", "c"] }
		and ranged_twice == { focus: At("d"), anchor: At("b"), selected: ["b", "c", "d"] }
		and back_up == { focus: At("a"), anchor: At("b"), selected: ["a", "b"] }
		and step(keys, held, Extended, 2, ctrl_shift("ArrowUp")) == Ok({ focus: At("d"), anchor: At("e"), selected: ["a", "d", "e"] })
		and step(keys, held, Extended, 2, ctrl("Space")) == Ok({ focus: At("e"), anchor: At("e"), selected: ["a"] })
		and step(keys, held, Extended, 2, key("Space")) == Ok({ focus: At("e"), anchor: At("e"), selected: ["e"] })
		and step(keys, multi, Multiple, 2, key("Space")) == Ok({ focus: At("b"), anchor: At("b"), selected: ["b", "d"] })
		and step(keys, multi, Multiple, 2, key("ArrowDown")) == Ok({ focus: At("c"), anchor: At("c"), selected: ["d"] })
		and step(keys, multi, Multiple, 2, key("End")) == Ok({ focus: At("e"), anchor: At("e"), selected: ["d"] })
		and step(keys, multi, Multiple, 2, shift("ArrowDown")) == Ok({ focus: At("c"), anchor: At("b"), selected: ["b", "c", "d"] })
		and step(keys, multi, Multiple, 2, ctrl("a")) == Ok({ ..multi, selected: keys })
		and step(keys, { ..multi, selected: keys }, Multiple, 2, ctrl("A")) == Ok({ ..multi, selected: [] })
		and step(keys, start, Single, 2, shift("ArrowDown")) == Ok({ focus: At("c"), anchor: At("c"), selected: ["c"] })
}

## Column widths: fixed, auto, minimum, user-resized, and weighted fill columns share the rest exactly.
expect {
	columns : List(FluentCollections.Column)
	columns = [
		{ key: "name", heading: "Name", width: Fill },
		{ key: "size", heading: "Size", width: Fixed(96), align: End },
		{ key: "kind", heading: "Kind" },
		{ key: "notes", heading: "Notes", width: Weighted(2), min_width: 50 },
	]
	widths = FluentCollections.compute_column_widths
	huge = widths([{ key: "w", heading: "W", width: Weighted(4000000000) }, { key: "v", heading: "V", width: Fill }], [], 4000000000)
	widths(columns, [], 600) == [124, 96, 120, 260]
		and widths(columns, [], 100) == [20, 96, 120, 50]
		and widths(columns, [{ key: "kind", width: 4 }, { key: "ghost", width: 300 }], 600) == [158, 96, 20, 326]
		and widths(columns, [], 601) == [125, 96, 120, 260]
		and widths([{ key: "a", heading: "A", width: Fixed(5), min_width: 30 }], [], 10) == [30]
		and widths([], [], 400) == []
		and huge.len() == 2
		and huge.fold(0.U64, |total, width| total + width.to_u64()) == 4000000000
}

## Column, sort, and toggle wire encodings escape separators and round-trip toggle payloads.
expect {
	columns : List(FluentCollections.Column)
	columns = [
		{ key: "name", heading: "Name, first" },
		{ key: "size", heading: "Size", width: Fixed(96), align: End, numerals: Tabular },
		{ key: "x;y", heading: "50%", width: Weighted(0), min_width: 40, align: Center },
	]
	FluentCollections.encode_columns(columns) == "name,auto,20,start,proportional,Name%2C first;size,96,20,end,tabular,Size;x%3By,fill:1,40,center,proportional,50%25"
		and FluentCollections.encode_columns([]) == ""
		and [Unsorted, Ascending("name"), Descending("size")].map(FluentCollections.sort_word) == ["", "+name", "-size"]
		and FluentCollections.header_sort_glyph("name", Ascending("name")) == "\u(E70E)"
		and FluentCollections.header_sort_glyph("name", Descending("name")) == "\u(E70D)"
		and FluentCollections.header_sort_glyph("name", Ascending("size")) == ""
		and FluentCollections.header_sort_glyph("name", Unsorted) == ""
		and FluentCollections.header_sort_status("size", Descending("size")) == "Sorted descending"
		and FluentCollections.header_sort_status("size", Ascending("name")) == ""
		and FluentCollections.decode_tree_toggle("1docs") == { key: "docs", expansion: Expanded }
		and FluentCollections.decode_tree_toggle("0docs") == { key: "docs", expansion: Collapsed }
		and FluentCollections.decode_tree_toggle(FluentCollections.encode_tree_toggle({ key: "1st", expansion: Collapsed })) == { key: "1st", expansion: Collapsed }
		and FluentCollections.encode_tree_toggle({ key: "a", expansion: Expanded }) == "1a"
}

## Hosted and token-driven list and tree views compose and mount cleanly via Engine.mounts.
expect {
	bytes = Engine.mounts(
		Engine.program(
			|| Engine.state(
				{ selected: Selected("a") },
				|local| {
					light = Engine.const(FluentTokens.default_light)
					aquatic = Engine.const(hc_tokens(aquatic_palette))
					on_select = local.set_value(|s, selected| { ..s, selected })
					on_activate = local.set_value(|s, _| s)
					on_sort = local.set_value(|s, _| s)
					on_toggle = local.set_value(|s, _| s)
					selected = local.signal().map(|s| s.selected)
					report : List(FluentCollections.Column)
					report = [
						{ key: "name", heading: "Name", width: Fill },
						{ key: "size", heading: "Size", width: Fixed(96), align: End, numerals: Tabular },
					]
					single : List(FluentCollections.Column)
					single = [{ key: "name", heading: "Name" }]
					row = Engine.element(
						"ui-list-row",
						[Engine.attr("list-key", "a")],
						[
							Engine.element("ui-list-cell", [Engine.attr("list-key", "name")], [Engine.text("Alpha")]),
							Engine.element("ui-list-cell", [Engine.attr("list-key", "size")], [Engine.text("1 KB")]),
						],
					)
					node = Engine.element("ui-tree-node", [Engine.attr("key", "docs"), Engine.attr("label", "Docs"), Engine.attr("parent", ""), Engine.attr("expanded", "true")], [])
					Primitive.box(
						{ layout: Engine.const(Primitive.Layout.{ dir: Column, gap: 12.0 }) },
						[
							FluentCollections.hosted_list_view(
								{
									label: Engine.const("Files"),
									columns: report,
									selected,
									on_select,
									on_activate: Handle(on_activate),
									sort: Engine.const(Ascending("name")),
									on_sort: Handle(on_sort),
									visible_rows: 6,
								},
								[row],
							),
							FluentCollections.list_view(
								{
									label: Engine.const("Names"),
									columns: single,
									selected,
									on_select,
									enabled: Engine.const(Bool.False),
									height: Fixed(240),
									density: Compact,
								},
								[row],
								aquatic,
							),
							FluentCollections.hosted_tree_view(
								{ label: Engine.const("Folders"), selected, on_select, on_toggle },
								node,
							),
							FluentCollections.tree_view(
								{ label: Engine.const("Places"), selected, on_select, on_toggle, height: Fill },
								node,
								light,
							),
						],
					)
				},
			),
		),
	)
	bytes > 0
}
