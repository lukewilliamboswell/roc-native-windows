import pf.Program
import pf.Signals
import pf.SignalsUi as SigUi
import pf.Tea
import pf.TeaUi
import "../../../platform/SignalsUi.roc" as sig_ui_source : Str
import "../../../platform/TeaUi.roc" as tea_ui_source : Str

## Differential Protocol 28 mount-parity oracle comparing `TeaUi` against
## `SignalsUi`.
##
## Every shared view and child-item builder in `TeaUi.roc` and `SignalsUi.roc`
## is mounted in both runtimes from a default-props case and a customized
## non-default case (plus open/expanded states where relevant). Both raw
## Protocol 28 mount batches are decoded into canonical preorder node summaries
## and compared strictly, applying only verified intentional runtime
## normalizations:
##
## 1. Ignore `ATTR` `expanded_name` namespace/prefix hints; compare `local`.
## 2. Sort `attrs`, `props`, and `listeners` on each node.
## 3. Drop empty `Text("")` anchor leaves (`COMMENT` opcode `26` and empty
##    `TEXTNODE("")` anchors emitted by `Signals.when` / `Signals.each`
##    branches); non-empty text nodes are preserved verbatim.
## 4. Mask only bit 6 (`64`) on `LISTEN` `policies`.
## 5. Normalize unit-action listener payload kind `0` (`TeaRuntime.Tap`) and `1`
##    (`Signals.on`) for payload-free events (`activate`, `submit`, `select`,
##    `click`, `cancel`, `dismiss`, `overlay-dismiss`, `close-request`,
##    `minimize-request`) only; keep typed kinds (`4`, `5`, `10`, etc.) strictly
##    compared.
## 6. Apply mount-time patch opcodes (`MOVE`, `REMOVE`, `SETTEXT`, `RELEASE`,
##    `UNLISTEN`) emitted when `TeaRuntime.island` merges its initial `init` and
##    props `ingress` batches so the final mounted tree is compared.
## 7. Expand `TEMPLATE` (opcode `7`), `INST` (opcode `1`), `TEXT` (opcode `2`),
##    `HATTR` (opcode `3`), and `HPROP` (opcode `22`) into the same canonical
##    node tree as `host/src/wire.rs`, and unwrap `TeaRuntime.island_carrier`
##    empty-tag (`""`) transparent carrier nodes.
## 8. Drop empty zero-size `<prim-box>` inactive-branch placeholders emitted by
##    `Signals.when` ONLY when tag is `"prim-box"`, with 0 children, 0 props,
##    0 listeners, 0 refs, and attributes consisting solely of `layout-h="0"`
##    and `layout-w="0"`. Zero-size elements carrying any other attribute (such
##    as `a11y-announce` or `spec-kind="announce"`) or any child are preserved.
## 9. Strip `Primitive.Layout`'s three default layout attributes
##    (`layout-dir="column"`, `layout-align="stretch"`, `layout-justify="start"`)
##    on `<prim-box>` elements only. `Primitive.static_box` / `TeaUi` omit these
##    defaults while reactive `Primitive.box` (used by `controlled_split_pane`)
##    emits them via `Signals.attr_s`; non-default values and non-`<prim-box>`
##    elements are preserved verbatim.
## 10. Unwrap verified single-child `Signals.each` slot wrapper `<prim-box>`
##    nodes that wrap a `Signals.when` branch with zero props/listeners/refs:
##    (a) in `list_view` under `spec-kind="collection-viewport"`, a `<prim-box>`
##    with only `layout-h`, `layout-min-w`, and `layout-w="100%"` wrapping a
##    single `<prim-box>` (`spec-kind="list-group"` or `"list-row"`) that
##    carries identical `layout-h`, `layout-min-w`, and `layout-w="100%"`;
##    (b) in `tree_view` under `spec-kind="tree-item"`, a `<prim-box>` with only
##    `layout-align="center"`, `layout-dir="row"`, `layout-shrink="0"` (and
##    optionally `a11y-hidden="true"` when its single child is also
##    `a11y-hidden="true"`).
UiParity := [].{

	Msg : [Noop, Next]

	Attr : { name : Str, value : Str }

	Prop : { prop : U8, value : Str }

	Listener : { event : Str, kind : U8, policies : U32 }

	NodeKind : [Elem(Str), Text(Str)]

	NodeSummary : {
		parent : U32,
		kind : NodeKind,
		attrs : List(Attr),
		props : List(Prop),
		listeners : List(Listener),
		refs : List(U8),
	}

	DecodeError : [
		BadBatchFlags(U8),
		Truncated(U64),
		BadUtf8(U64),
		BadPresenceTag(U8),
		UnknownOpcode(U8),
		UnknownTemplate(U32),
		UnknownTemplateNode(U8),
		UnknownHoleKind(U8),
		BadTemplatePath,
		BadHoleIndex(U8),
		TemplateLengthMismatch,
		MissingNode(U32),
	]

	Case : {
		name : Str,
		tea : () -> List(U8),
		signals : () -> List(U8),
	}

	## All shared builder parity cases (default + customized for every shared
	## view and child-item builder in `TeaUi.roc` and `SignalsUi.roc`).
	cases : List(Case)
	cases = [
		case("window default", || TeaUi.window({}, TeaUi.empty()), || SigUi.window({}, SigUi.empty())),
		case(
			"window customized",
			|| TeaUi.window(
				{
					appearance: { scheme: Dark, density: Compact, backdrop: Mica },
					status_bar: StatusBar(TeaUi.text("Ready")),
					toast_layer: ToastLayer(TeaUi.empty()),
					taskbar_progress: Determinate({ completed: 40, total: 100 }),
					title: Title("Inspector"),
					close: Handle(Noop),
					startup: { position: Centered, size: Size({ width: 900, height: 640 }), state: Normal },
					min_size: Constrained({ width: Dip(480), height: Dip(320) }),
					max_size: Constrained({ width: Dip(1600), height: Dip(1200) }),
					visibility: Hidden,
					on_minimize: Handle(Noop),
					on_system_facts: Handle(|_| Noop),
					on_placement_change: Handle(|_| Noop),
				},
				TeaUi.empty(),
			),
			|| SigUi.window(
				{
					appearance: Signals.const({ scheme: Dark, density: Compact, backdrop: Mica }),
					status_bar: StatusBar(SigUi.text(Signals.const("Ready"))),
					toast_layer: ToastLayer(SigUi.empty()),
					taskbar_progress: Signals.const(Determinate({ completed: 40, total: 100 })),
					title: Signals.const(Title("Inspector")),
					close: Handle(Signals.handle(|_| [])),
					startup: { position: Centered, size: Size({ width: 900, height: 640 }), state: Normal },
					min_size: Signals.const(Constrained({ width: Dip(480), height: Dip(320) })),
					max_size: Signals.const(Constrained({ width: Dip(1600), height: Dip(1200) })),
					visibility: Signals.const(Hidden),
					on_minimize: Handle(Signals.handle(|_| [])),
					on_system_facts: Handle(Signals.handle(|_| [])),
					on_placement_change: Handle(Signals.handle(|_| [])),
				},
				SigUi.empty(),
			),
		),
		case("windows default", || TeaUi.windows(TeaUi.empty()), || SigUi.windows(SigUi.empty())),
		case("windows customized", || TeaUi.windows(TeaUi.window({}, TeaUi.empty())), || SigUi.windows(SigUi.window({}, SigUi.empty()))),
		case("empty default", || TeaUi.empty(), || SigUi.empty()),
		case("empty customized", || TeaUi.empty(), || SigUi.empty()),
		case("spacer default", || TeaUi.spacer(), || SigUi.spacer()),
		case("spacer customized", || TeaUi.spacer(), || SigUi.spacer()),
		case("flex default", || TeaUi.flex(1, TeaUi.empty()), || SigUi.flex(1, SigUi.empty())),
		case("flex customized", || TeaUi.flex(3, TeaUi.text("Flex")), || SigUi.flex(3, SigUi.text(Signals.const("Flex")))),
		case("divider default", || TeaUi.divider({}), || SigUi.divider({})),
		case("divider customized", || TeaUi.divider({ orientation: Vertical }), || SigUi.divider({ orientation: Vertical })),
		case("vstack default", || TeaUi.vstack({}, []), || SigUi.vstack({}, [])),
		case(
			"vstack customized",
			|| TeaUi.vstack({ spacing: 12, padding: Axes({ x: 8, y: 4 }), stack_below: 640, align: Center, justify: SpaceBetween, test_id: "vs" }, [TeaUi.empty()]),
			|| SigUi.vstack({ spacing: 12, padding: Axes({ x: 8, y: 4 }), stack_below: 640, align: Center, justify: SpaceBetween, test_id: "vs" }, [SigUi.empty()]),
		),
		case("hstack default", || TeaUi.hstack({}, []), || SigUi.hstack({}, [])),
		case(
			"hstack customized",
			|| TeaUi.hstack({ spacing: 10, padding: Uniform(6), stack_below: 480, align: Stretch, justify: Center, test_id: "hs" }, [TeaUi.empty()]),
			|| SigUi.hstack({ spacing: 10, padding: Uniform(6), stack_below: 480, align: Stretch, justify: Center, test_id: "hs" }, [SigUi.empty()]),
		),
		case("test_id default", || TeaUi.test_id("", TeaUi.empty()), || SigUi.test_id("", SigUi.empty())),
		case("test_id customized", || TeaUi.test_id("tag", TeaUi.empty()), || SigUi.test_id("tag", SigUi.empty())),
		case("wrap default", || TeaUi.wrap({}, []), || SigUi.wrap({}, [])),
		case(
			"wrap customized",
			|| TeaUi.wrap({ spacing_x: 6, spacing_y: 10, padding: Uniform(4) }, [TeaUi.empty()]),
			|| SigUi.wrap({ spacing_x: 6, spacing_y: 10, padding: Uniform(4) }, [SigUi.empty()]),
		),
		case("grid default", || TeaUi.grid({}, []), || SigUi.grid({}, [])),
		case(
			"grid customized",
			|| TeaUi.grid({ columns: FixedColumns(3), column_gap: 8, row_gap: 12, padding: Uniform(10) }, [TeaUi.empty()]),
			|| SigUi.grid({ columns: FixedColumns(3), column_gap: 8, row_gap: 12, padding: Uniform(10) }, [SigUi.empty()]),
		),
		case("panel default", || TeaUi.panel({}, TeaUi.empty()), || SigUi.panel({}, SigUi.empty())),
		case(
			"panel customized",
			|| TeaUi.panel(
				{
					surface: Elevated,
					border: Subtle,
					padding: Uniform(16),
					width: Fill,
					min_width: 100,
					max_width: 400,
					height: Fixed(120),
					min_height: 80,
					radius: 8,
					test_id: "card",
				},
				TeaUi.empty(),
			),
			|| SigUi.panel(
				{
					surface: Elevated,
					border: Subtle,
					padding: Uniform(16),
					width: Fill,
					min_width: 100,
					max_width: 400,
					height: Fixed(120),
					min_height: 80,
					radius: 8,
					test_id: "card",
				},
				SigUi.empty(),
			),
		),
		case("scroll_view default", || TeaUi.scroll_view({}, TeaUi.empty()), || SigUi.scroll_view({}, SigUi.empty())),
		case(
			"scroll_view customized",
			|| TeaUi.scroll_view({ axis: Both, height: Fixed(300), width: Fixed(400), padding: Uniform(8), min_height: 100, max_height: 500 }, TeaUi.empty()),
			|| SigUi.scroll_view({ axis: Both, height: Fixed(300), width: Fixed(400), padding: Uniform(8), min_height: 100, max_height: 500 }, SigUi.empty()),
		),
		case("split_pane default", || TeaUi.split_pane({}, TeaUi.empty(), TeaUi.empty()), || SigUi.split_pane({}, SigUi.empty(), SigUi.empty())),
		case(
			"split_pane customized",
			|| TeaUi.split_pane({ orientation: Vertical, initial_primary: 200, min_primary: 100, min_secondary: 120, height: Fixed(300) }, TeaUi.empty(), TeaUi.empty()),
			|| SigUi.split_pane({ orientation: Vertical, initial_primary: 200, min_primary: 100, min_secondary: 120, height: Fixed(300) }, SigUi.empty(), SigUi.empty()),
		),
		case(
			"controlled_split_pane default",
			|| TeaUi.controlled_split_pane({ value: TeaUi.split_value(Primary(200)), on_change: Handled(|_| Noop) }, TeaUi.empty(), TeaUi.empty()),
			|| SigUi.controlled_split_pane({ value: Signals.const(SigUi.split_value(Primary(200))), on_change: Signals.handle(|_| []) }, SigUi.empty(), SigUi.empty()),
		),
		case(
			"controlled_split_pane customized",
			|| TeaUi.controlled_split_pane(
				{
					value: TeaUi.split_value(Ratio(0.35)),
					on_change: Handled(|_| Noop),
					orientation: Vertical,
					min_primary: 100,
					min_secondary: 120,
					collapsed: SecondCollapsed,
					enabled: Bool.False,
					label: "Editor split",
					height: Fixed(320),
				},
				TeaUi.empty(),
				TeaUi.empty(),
			),
			|| SigUi.controlled_split_pane(
				{
					value: Signals.const(SigUi.split_value(Ratio(0.35))),
					on_change: Signals.handle(|_| []),
					orientation: Vertical,
					min_primary: 100,
					min_secondary: 120,
					collapsed: Signals.const(SecondCollapsed),
					enabled: Signals.const(Bool.False),
					label: Signals.const("Editor split"),
					height: Fixed(320),
				},
				SigUi.empty(),
				SigUi.empty(),
			),
		),
		case("text default", || TeaUi.text("Text"), || SigUi.text(Signals.const("Text"))),
		case("text customized", || TeaUi.text("Hello world"), || SigUi.text(Signals.const("Hello world"))),
		case("text_with default", || TeaUi.text_with("Text", {}), || SigUi.text_with(Signals.const("Text"), {})),
		case(
			"text_with customized",
			|| TeaUi.text_with("Title", { overflow: EllipsizeEnd, style: Title, tone: AccentText, align: Center, numerals: Tabular, width: Fill }),
			|| SigUi.text_with(Signals.const("Title"), { overflow: EllipsizeEnd, style: Title, tone: AccentText, align: Center, numerals: Tabular, width: Fill }),
		),
		case("status_text default", || TeaUi.status_text("Saved", {}), || SigUi.status_text(Signals.const("Saved"), {})),
		case(
			"status_text customized",
			|| TeaUi.status_text("Offline", { announcement: Assertive, text: { style: Caption, tone: SecondaryText, align: End, width: Fill } }),
			|| SigUi.status_text(Signals.const("Offline"), { announcement: Assertive, text: { style: Caption, tone: SecondaryText, align: End, width: Fill } }),
		),
		case("icon default", || TeaUi.icon({ glyph: Add }), || SigUi.icon({ glyph: Signals.const(Add) })),
		case(
			"icon customized",
			|| TeaUi.icon({ glyph: Warning, size: 24, tone: Warning, description: Described({ label: "Alert", details: Details("Check input") }) }),
			|| SigUi.icon({ glyph: Signals.const(Warning), size: 24, tone: Signals.const(Warning), description: Described({ label: Signals.const("Alert"), details: Signals.const(Details("Check input")) }) }),
		),
		case("badge default", || TeaUi.badge("New", {}), || SigUi.badge(Signals.const("New"), {})),
		case("badge customized", || TeaUi.badge("Beta", { tone: Warning }), || SigUi.badge(Signals.const("Beta"), { tone: Signals.const(Warning) })),
		case("info_bar default", || TeaUi.info_bar({ title: "Note" }), || SigUi.info_bar({ title: Signals.const("Note") })),
		case(
			"info_bar customized",
			|| TeaUi.info_bar({
				severity: Warning,
				title: "Disk low",
				message: "Free up space",
				dismiss: Dismissible(Noop),
				action: Action({ label: "Clean", on_press: Handled(|_| Noop) }),
			}),
			|| SigUi.info_bar({
				severity: Signals.const(Warning),
				title: Signals.const("Disk low"),
				message: Signals.const("Free up space"),
				dismiss: Dismissible(Signals.handle(|_| [])),
				action: Action({ label: Signals.const("Clean"), on_press: Signals.handle(|_| []) }),
			}),
		),
		case("progress_bar default", || TeaUi.progress_bar(Idle, { label: "Bar" }), || SigUi.progress_bar(Signals.const(Idle), { label: Signals.const("Bar") })),
		case(
			"progress_bar customized",
			|| TeaUi.progress_bar(Determinate({ completed: 40, total: 100 }), { label: "Upload", height: 8, tone: Positive }),
			|| SigUi.progress_bar(Signals.const(Determinate({ completed: 40, total: 100 })), { label: Signals.const("Upload"), height: 8, tone: Signals.const(Positive) }),
		),
		case("progress_ring default", || TeaUi.progress_ring(Indeterminate, { label: "Ring" }), || SigUi.progress_ring(Signals.const(Indeterminate), { label: Signals.const("Ring") })),
		case(
			"progress_ring customized",
			|| TeaUi.progress_ring(Determinate({ completed: 65, total: 100 }), { label: "Sync", size: 48, tone: Warning }),
			|| SigUi.progress_ring(Signals.const(Determinate({ completed: 65, total: 100 })), { label: Signals.const("Sync"), size: 48, tone: Signals.const(Warning) }),
		),
		case(
			"button default",
			|| TeaUi.button("Button", { on_press: Handled(|_| Noop) }),
			|| SigUi.button(Signals.const("Button"), { on_press: Signals.handle(|_| []) }),
		),
		case(
			"button customized",
			|| TeaUi.button("Save", { on_press: Handled(|_| Noop), enabled: Bool.False, enter_action: WindowDefault, icon: IconGlyph(Save), emphasis: Accent, tooltip: "Save document" }),
			|| SigUi.button(Signals.const("Save"), { on_press: Signals.handle(|_| []), enabled: Signals.const(Bool.False), enter_action: WindowDefault, icon: Signals.const(IconGlyph(Save)), emphasis: Accent, tooltip: Signals.const("Save document") }),
		),
		case(
			"link default",
			|| TeaUi.link("Link", { on_press: Handled(|_| Noop) }),
			|| SigUi.link(Signals.const("Link"), { on_press: Signals.handle(|_| []) }),
		),
		case(
			"link customized",
			|| TeaUi.link("Docs", { on_press: Handled(|_| Noop), enabled: Bool.False, tooltip: "Open docs" }),
			|| SigUi.link(Signals.const("Docs"), { on_press: Signals.handle(|_| []), enabled: Signals.const(Bool.False), tooltip: Signals.const("Open docs") }),
		),
		case(
			"copy_button default",
			|| TeaUi.copy_button("Copy", { text: "hello", on_result: Handled(|_| Noop) }),
			|| SigUi.copy_button(Signals.const("Copy"), { text: Signals.const("hello"), on_result: Signals.handle(|_| []) }),
		),
		case(
			"copy_button customized",
			|| TeaUi.copy_button("Copy Code", { text: "abc", on_result: Handled(|_| Noop), shortcut: CtrlShiftC, enabled: Bool.False, icon: IconGlyph(Copy), emphasis: Subtle, tooltip: "Copy to clipboard" }),
			|| SigUi.copy_button(Signals.const("Copy Code"), { text: Signals.const("abc"), on_result: Signals.handle(|_| []), shortcut: CtrlShiftC, enabled: Signals.const(Bool.False), icon: Signals.const(IconGlyph(Copy)), emphasis: Subtle, tooltip: Signals.const("Copy to clipboard") }),
		),
		case(
			"copy_html_button default",
			|| TeaUi.copy_html_button("Copy", { html: "<b>hi</b>", text: "hi", on_result: Handled(|_| Noop) }),
			|| SigUi.copy_html_button(Signals.const("Copy"), { html: Signals.const("<b>hi</b>"), text: Signals.const("hi"), on_result: Signals.handle(|_| []) }),
		),
		case(
			"copy_html_button customized",
			|| TeaUi.copy_html_button("Copy Table", { html: "<table></table>", text: "T", on_result: Handled(|_| Noop), enabled: Bool.False, icon: IconGlyph(Copy), emphasis: Accent, tooltip: "Copy rich" }),
			|| SigUi.copy_html_button(Signals.const("Copy Table"), { html: Signals.const("<table></table>"), text: Signals.const("T"), on_result: Signals.handle(|_| []), enabled: Signals.const(Bool.False), icon: Signals.const(IconGlyph(Copy)), emphasis: Accent, tooltip: Signals.const("Copy rich") }),
		),
		case(
			"text_field default",
			|| TeaUi.text_field("", { label: "Field", on_input: Handled(|_| Noop) }),
			|| SigUi.text_field(Signals.const(""), { label: Signals.const("Field"), on_input: Signals.handle(|_| []) }),
		),
		case(
			"text_field customized",
			|| TeaUi.text_field(
				"Alice",
				{
					label: "Name",
					on_input: Handled(|_| Noop),
					placeholder: "Full name",
					label_visibility: AccessibleOnly,
					enabled: Bool.False,
					read_only: Bool.True,
					input_mode: Password,
					password_reveal: ToggleReveal,
					clearable: Bool.False,
					max_length: MaxChars(40),
					show_counter: Bool.True,
					text_align: Center,
					numerals: Tabular,
					required: Bool.True,
					feedback: Invalid("Required"),
					tooltip: "Enter name",
					width: Fixed(240),
					reference: "name-ref",
					on_blur: Handle(Noop),
					on_focus: Handle(Noop),
					on_focus_change: Handle(|_| Noop),
					on_submit: Handle(|_| Noop),
				},
			),
			|| SigUi.text_field(
				Signals.const("Alice"),
				{
					label: Signals.const("Name"),
					on_input: Signals.handle(|_| []),
					placeholder: "Full name",
					label_visibility: AccessibleOnly,
					enabled: Signals.const(Bool.False),
					read_only: Bool.True,
					input_mode: Password,
					password_reveal: ToggleReveal,
					clearable: Bool.False,
					max_length: MaxChars(40),
					show_counter: Bool.True,
					text_align: Center,
					numerals: Tabular,
					required: Bool.True,
					feedback: Signals.const(Invalid("Required")),
					tooltip: Signals.const("Enter name"),
					width: Fixed(240),
					reference: "name-ref",
					on_blur: Handle(Signals.handle(|_| [])),
					on_focus: Handle(Signals.handle(|_| [])),
					on_focus_change: Handle(Signals.handle(|_| [])),
					on_submit: Handle(Signals.handle(|_| [])),
				},
			),
		),
		case(
			"text_area default",
			|| TeaUi.text_area("", { label: "Area" }),
			|| SigUi.text_area(Signals.const(""), { label: Signals.const("Area") }),
		),
		case(
			"text_area customized",
			|| TeaUi.text_area("Body", { label: "Notes", rows: 8, height: Fixed(200), enabled: Bool.False, mode: Editable(|_| Noop), reference: "notes-ref", feedback: Warning("Long") }),
			|| SigUi.text_area(Signals.const("Body"), { label: Signals.const("Notes"), rows: 8, height: Fixed(200), enabled: Signals.const(Bool.False), mode: Editable(Signals.handle(|_| [])), reference: "notes-ref", feedback: Signals.const(Warning("Long")) }),
		),
		case(
			"code_area default",
			|| TeaUi.code_area("", { label: "Code" }),
			|| SigUi.code_area(Signals.const(""), { label: Signals.const("Code") }),
		),
		case(
			"code_area customized",
			|| TeaUi.code_area(
				"let x = 1",
				{
					label: "Expr",
					rows: 10,
					height: Fixed(240),
					enabled: Bool.False,
					mode: Editable(|_| Noop),
					reference: "code-ref",
					feedback: Info("Roc"),
					highlight: |_| [{ start: 0, len: 3, token: Keyword }],
					line_numbers: Bool.False,
				},
			),
			|| SigUi.code_area(
				Signals.const("let x = 1"),
				{
					label: Signals.const("Expr"),
					rows: 10,
					height: Fixed(240),
					enabled: Signals.const(Bool.False),
					mode: Editable(Signals.handle(|_| [])),
					reference: "code-ref",
					feedback: Signals.const(Info("Roc")),
					highlight: |_| [{ start: 0, len: 3, token: Keyword }],
					line_numbers: Bool.False,
				},
			),
		),
		case(
			"search_box default",
			|| TeaUi.search_box("", { label: "Search", on_input: Handled(|_| Noop) }),
			|| SigUi.search_box(Signals.const(""), { label: Signals.const("Search"), on_input: Signals.handle(|_| []) }),
		),
		case(
			"search_box customized",
			|| TeaUi.search_box("roc", { label: "Filter", placeholder: "Find", on_input: Handled(|_| Noop), on_submit: Handled(|_| Noop), enabled: Bool.False }),
			|| SigUi.search_box(Signals.const("roc"), { label: Signals.const("Filter"), placeholder: "Find", on_input: Signals.handle(|_| []), on_submit: Handle(Signals.handle(|_| [])), enabled: Signals.const(Bool.False) }),
		),
		case(
			"checkbox default",
			|| TeaUi.checkbox("Check", { checked: Bool.False, on_change: Handled(|_| Noop) }),
			|| SigUi.checkbox(Signals.const("Check"), { checked: Signals.const(Bool.False), on_change: Signals.handle(|_| []) }),
		),
		case(
			"checkbox customized",
			|| TeaUi.checkbox("Enable", { checked: Bool.True, on_change: Handled(|_| Noop), enabled: Bool.False }),
			|| SigUi.checkbox(Signals.const("Enable"), { checked: Signals.const(Bool.True), on_change: Signals.handle(|_| []), enabled: Signals.const(Bool.False) }),
		),
		case(
			"toggle_switch default",
			|| TeaUi.toggle_switch("Switch", { checked: Bool.False, on_change: Handled(|_| Noop) }),
			|| SigUi.toggle_switch(Signals.const("Switch"), { checked: Signals.const(Bool.False), on_change: Signals.handle(|_| []) }),
		),
		case(
			"toggle_switch customized",
			|| TeaUi.toggle_switch("Sync", { checked: Bool.True, on_change: Handled(|_| Noop), enabled: Bool.False }),
			|| SigUi.toggle_switch(Signals.const("Sync"), { checked: Signals.const(Bool.True), on_change: Signals.handle(|_| []), enabled: Signals.const(Bool.False) }),
		),
		case(
			"aggregate_checkbox default",
			|| TeaUi.aggregate_checkbox("All", { state: Mixed, on_change: Handled(|_| Noop) }),
			|| SigUi.aggregate_checkbox(Signals.const("All"), { state: Signals.const(Mixed), on_change: Signals.handle(|_| []) }),
		),
		case(
			"aggregate_checkbox customized",
			|| TeaUi.aggregate_checkbox("Select All", { state: Checked, on_change: Handled(|_| Noop), enabled: Bool.False }),
			|| SigUi.aggregate_checkbox(Signals.const("Select All"), { state: Signals.const(Checked), on_change: Signals.handle(|_| []), enabled: Signals.const(Bool.False) }),
		),
		case(
			"slider default",
			|| TeaUi.slider(0, { label: "Slider", on_change: Handled(|_| Noop) }),
			|| SigUi.slider(Signals.const(0), { label: Signals.const("Slider"), on_change: Signals.handle(|_| []) }),
		),
		case(
			"slider customized",
			|| TeaUi.slider(40, { label: "Volume", label_visibility: AccessibleOnly, on_change: Handled(|_| Noop), range: { min: 10, max: 90 }, step: 5, enabled: Bool.False, reference: "vol-ref" }),
			|| SigUi.slider(Signals.const(40), { label: Signals.const("Volume"), label_visibility: AccessibleOnly, on_change: Signals.handle(|_| []), range: { min: 10, max: 90 }, step: 5, enabled: Signals.const(Bool.False), reference: "vol-ref" }),
		),
		case(
			"range_slider default",
			|| TeaUi.range_slider({ low: 0, high: 50 }, { label: "Range", on_change: Handled(|_| Noop) }),
			|| SigUi.range_slider(Signals.const({ low: 0, high: 50 }), { label: Signals.const("Range"), on_change: Signals.handle(|_| []) }),
		),
		case(
			"range_slider customized",
			|| TeaUi.range_slider(
				{ low: 20, high: 80 },
				{
					reference: "rs-ref",
					label: "Price",
					range: { min: 10, max: 200 },
					step: 5,
					large_step: LargeStep(25),
					bins: [1, 4, 2],
					ticks: BottomRight,
					tick_frequency: 20,
					show_value_tooltip: Bool.True,
					enabled: Bool.False,
					on_change: Handled(|_| Noop),
					on_change_committed: Handle(|_| Noop),
				},
			),
			|| SigUi.range_slider(
				Signals.const({ low: 20, high: 80 }),
				{
					reference: "rs-ref",
					label: Signals.const("Price"),
					range: { min: 10, max: 200 },
					step: 5,
					large_step: LargeStep(25),
					bins: Signals.const([1, 4, 2]),
					ticks: BottomRight,
					tick_frequency: 20,
					show_value_tooltip: Bool.True,
					enabled: Signals.const(Bool.False),
					on_change: Signals.handle(|_| []),
					on_change_committed: Handle(Signals.handle(|_| [])),
				},
			),
		),
		case(
			"range_slider_f64 default",
			|| TeaUi.range_slider_f64({ low: 0.0, high: 50.0 }, { label: "Range", on_change: Handled(|_| Noop) }),
			|| SigUi.range_slider_f64(Signals.const({ low: 0.0, high: 50.0 }), { label: Signals.const("Range"), on_change: Signals.handle(|_| []) }),
		),
		case(
			"range_slider_f64 customized",
			|| TeaUi.range_slider_f64(
				{ low: 12.5, high: 75.5 },
				{
					reference: "rsf-ref",
					label: "Band",
					range: { min: 0.0, max: 100.0 },
					step: 0.5,
					precision: 1,
					large_step: LargeStep(10.0),
					bins: [2, 5],
					ticks: TopLeft,
					tick_frequency: 10.0,
					show_value_tooltip: Bool.True,
					enabled: Bool.False,
					on_change: Handled(|_| Noop),
					on_change_committed: Handle(|_| Noop),
				},
			),
			|| SigUi.range_slider_f64(
				Signals.const({ low: 12.5, high: 75.5 }),
				{
					reference: "rsf-ref",
					label: Signals.const("Band"),
					range: { min: 0.0, max: 100.0 },
					step: 0.5,
					precision: 1,
					large_step: LargeStep(10.0),
					bins: Signals.const([2, 5]),
					ticks: TopLeft,
					tick_frequency: 10.0,
					show_value_tooltip: Bool.True,
					enabled: Signals.const(Bool.False),
					on_change: Signals.handle(|_| []),
					on_change_committed: Handle(Signals.handle(|_| [])),
				},
			),
		),
		case("option default", || TeaUi.option("One", { key: "1" }), || SigUi.option(Signals.const("One"), { key: Signals.const("1") })),
		case(
			"option customized",
			|| TeaUi.combo_box({ label: "Pick", selected: Selected("2"), on_select: Handled(|_| Noop) }, TeaUi.option("Two", { key: "2" })),
			|| SigUi.combo_box({ label: Signals.const("Pick"), selected: Signals.const(Selected("2")), on_select: Signals.handle(|_| []) }, SigUi.option(Signals.const("Two"), { key: Signals.const("2") })),
		),
		case("options default", || TeaUi.options([{ key: "1", label: "One" }]), || SigUi.options([{ key: "1", label: "One" }])),
		case(
			"options customized",
			|| TeaUi.list_box({ label: "Choices", selected: Selected("b"), on_select: Handled(|_| Noop) }, TeaUi.options([{ key: "a", label: "Alpha" }, { key: "b", label: "Beta" }])),
			|| SigUi.list_box({ label: Signals.const("Choices"), selected: Signals.const(Selected("b")), on_select: Signals.handle(|_| []) }, SigUi.options([{ key: "a", label: "Alpha" }, { key: "b", label: "Beta" }])),
		),
		case(
			"combo_box default",
			|| TeaUi.combo_box({ label: "Combo", selected: NoSelection, on_select: Handled(|_| Noop) }, TeaUi.empty()),
			|| SigUi.combo_box({ label: Signals.const("Combo"), selected: Signals.const(NoSelection), on_select: Signals.handle(|_| []) }, SigUi.empty()),
		),
		case(
			"combo_box customized",
			|| TeaUi.combo_box(
				{
					label: "Mode",
					selected: Selected("a"),
					on_select: Handled(|_| Noop),
					enabled: Bool.False,
					width: Fixed(220),
					placeholder: "Pick",
					feedback: Warning("Check"),
					tooltip: "Choose mode",
					label_visibility: AccessibleOnly,
				},
				TeaUi.option("Alpha", { key: "a" }),
			),
			|| SigUi.combo_box(
				{
					label: Signals.const("Mode"),
					selected: Signals.const(Selected("a")),
					on_select: Signals.handle(|_| []),
					enabled: Signals.const(Bool.False),
					width: Fixed(220),
					placeholder: "Pick",
					feedback: Signals.const(Warning("Check")),
					tooltip: Signals.const("Choose mode"),
					label_visibility: AccessibleOnly,
				},
				SigUi.option(Signals.const("Alpha"), { key: Signals.const("a") }),
			),
		),
		case(
			"list_box default",
			|| TeaUi.list_box({ label: "List", selected: NoSelection, on_select: Handled(|_| Noop) }, TeaUi.empty()),
			|| SigUi.list_box({ label: Signals.const("List"), selected: Signals.const(NoSelection), on_select: Signals.handle(|_| []) }, SigUi.empty()),
		),
		case(
			"list_box customized",
			|| TeaUi.list_box({ label: "Items", selected: Selected("a"), on_select: Handled(|_| Noop), enabled: Bool.False, visible_rows: 4, height: Fixed(180) }, TeaUi.option("Alpha", { key: "a" })),
			|| SigUi.list_box({ label: Signals.const("Items"), selected: Signals.const(Selected("a")), on_select: Signals.handle(|_| []), enabled: Signals.const(Bool.False), visible_rows: 4, height: Fixed(180) }, SigUi.option(Signals.const("Alpha"), { key: Signals.const("a") })),
		),
		case(
			"radio_group default",
			|| TeaUi.radio_group({ label: "Choice", selected: "", on_select: Handled(|_| Noop) }, []),
			|| SigUi.radio_group({ label: Signals.const("Choice"), selected: Signals.const(""), on_select: Signals.handle(|_| []) }, []),
		),
		case(
			"radio_group customized",
			|| TeaUi.radio_group({ label: "Plan", selected: "pro", on_select: Handled(|_| Noop), enabled: Bool.False }, [TeaUi.radio("free", "Free", {}), TeaUi.radio("pro", "Pro", {})]),
			|| SigUi.radio_group({ label: Signals.const("Plan"), selected: Signals.const("pro"), on_select: Signals.handle(|_| []), enabled: Signals.const(Bool.False) }, [SigUi.radio("free", Signals.const("Free"), {}), SigUi.radio("pro", Signals.const("Pro"), {})]),
		),
		case(
			"radio default",
			|| TeaUi.radio_group({ label: "Choice", selected: "", on_select: Handled(|_| Noop) }, [TeaUi.radio("1", "One", {})]),
			|| SigUi.radio_group({ label: Signals.const("Choice"), selected: Signals.const(""), on_select: Signals.handle(|_| []) }, [SigUi.radio("1", Signals.const("One"), {})]),
		),
		case(
			"radio customized",
			|| TeaUi.radio_group({ label: "Choice", selected: "1", on_select: Handled(|_| Noop) }, [TeaUi.radio("1", "One", { enabled: Bool.False })]),
			|| SigUi.radio_group({ label: Signals.const("Choice"), selected: Signals.const("1"), on_select: Signals.handle(|_| []) }, [SigUi.radio("1", Signals.const("One"), { enabled: Signals.const(Bool.False) })]),
		),
		case(
			"date_picker default",
			|| TeaUi.date_picker(sample_date, { label: "Date", on_change: Handled(|_| Noop) }),
			|| SigUi.date_picker(Signals.const(sample_date), { label: Signals.const("Date"), on_change: Signals.handle(|_| []) }),
		),
		case(
			"date_picker customized",
			|| TeaUi.date_picker(
				NoDate,
				{
					label: "Due",
					on_change: Handled(|_| Noop),
					enabled: Bool.False,
					first_day_of_week: Monday,
					show_today: Bool.False,
					show_clear: Bool.False,
					feedback: Invalid("Required"),
					placeholder: "Select date",
					reference: "due-ref",
				},
			),
			|| SigUi.date_picker(
				Signals.const(NoDate),
				{
					label: Signals.const("Due"),
					on_change: Signals.handle(|_| []),
					enabled: Signals.const(Bool.False),
					first_day_of_week: Monday,
					show_today: Bool.False,
					show_clear: Bool.False,
					feedback: Signals.const(Invalid("Required")),
					placeholder: "Select date",
					reference: "due-ref",
				},
			),
		),
		case(
			"date_field default",
			|| TeaUi.date_field(sample_date, { label: "Date", on_change: Handled(|_| Noop) }),
			|| SigUi.date_field(Signals.const(sample_date), { label: Signals.const("Date"), on_change: Signals.handle(|_| []) }),
		),
		case(
			"date_field customized",
			|| TeaUi.date_field(sample_date, { label: "Start", on_change: Handled(|_| Noop), enabled: Bool.False, first_day_of_week: Monday, show_today: Bool.False, show_clear: Bool.False, placeholder: "YYYY/MM/DD" }),
			|| SigUi.date_field(Signals.const(sample_date), { label: Signals.const("Start"), on_change: Signals.handle(|_| []), enabled: Signals.const(Bool.False), first_day_of_week: Monday, show_today: Bool.False, show_clear: Bool.False, placeholder: "YYYY/MM/DD" }),
		),
		case(
			"time_picker default",
			|| TeaUi.time_picker(sample_time, { label: "Time", on_change: Handled(|_| Noop) }),
			|| SigUi.time_picker(Signals.const(sample_time), { label: Signals.const("Time"), on_change: Signals.handle(|_| []) }),
		),
		case(
			"time_picker customized",
			|| TeaUi.time_picker(
				NoTime,
				{
					label: "Alarm",
					on_change: Handled(|_| Noop),
					enabled: Bool.False,
					minute_increment: 5,
					second_increment: 10,
					precision: Seconds,
					use_24_hour: Bool.False,
					placeholder: "hh:mm:ss",
					reference: "alarm-ref",
				},
			),
			|| SigUi.time_picker(
				Signals.const(NoTime),
				{
					label: Signals.const("Alarm"),
					on_change: Signals.handle(|_| []),
					enabled: Signals.const(Bool.False),
					minute_increment: 5,
					second_increment: 10,
					precision: Seconds,
					use_24_hour: Bool.False,
					placeholder: "hh:mm:ss",
					reference: "alarm-ref",
				},
			),
		),
		case(
			"time_field default",
			|| TeaUi.time_field(sample_time, { label: "Time", on_change: Handled(|_| Noop) }),
			|| SigUi.time_field(Signals.const(sample_time), { label: Signals.const("Time"), on_change: Signals.handle(|_| []) }),
		),
		case(
			"time_field customized",
			|| TeaUi.time_field(sample_time, { label: "End", on_change: Handled(|_| Noop), enabled: Bool.False, precision: Seconds, use_24_hour: Bool.False }),
			|| SigUi.time_field(Signals.const(sample_time), { label: Signals.const("End"), on_change: Signals.handle(|_| []), enabled: Signals.const(Bool.False), precision: Seconds, use_24_hour: Bool.False }),
		),
		case(
			"tabs default",
			|| TeaUi.tabs({ label: "Tabs", selected: "", on_select: Handled(|_| Noop) }, [], TeaUi.empty()),
			|| SigUi.tabs({ label: Signals.const("Tabs"), selected: Signals.const(""), on_select: Signals.handle(|_| []) }, [], SigUi.empty()),
		),
		case(
			"tabs customized",
			|| TeaUi.tabs(
				{
					label: "Views",
					selected: "a",
					on_select: Handled(|_| Noop),
					style: Segmented,
					label_visibility: AccessibleOnly,
					on_add: OnAdd(Noop),
					add_tooltip: "Add view",
					overflow_picker: Bool.True,
					trailing: TeaUi.text("End"),
				},
				[TeaUi.tab("a", "Alpha")],
				TeaUi.text("Body"),
			),
			|| SigUi.tabs(
				{
					label: Signals.const("Views"),
					selected: Signals.const("a"),
					on_select: Signals.handle(|_| []),
					style: Segmented,
					label_visibility: AccessibleOnly,
					on_add: OnAdd(Signals.handle(|_| [])),
					add_tooltip: "Add view",
					overflow_picker: Bool.True,
					trailing: SigUi.text(Signals.const("End")),
				},
				[SigUi.tab("a", Signals.const("Alpha"))],
				SigUi.text(Signals.const("Body")),
			),
		),
		case(
			"tab default",
			|| TeaUi.tabs({ label: "Tabs", selected: "", on_select: Handled(|_| Noop) }, [TeaUi.tab("1", "One")], TeaUi.empty()),
			|| SigUi.tabs({ label: Signals.const("Tabs"), selected: Signals.const(""), on_select: Signals.handle(|_| []) }, [SigUi.tab("1", Signals.const("One"))], SigUi.empty()),
		),
		case(
			"tab customized",
			|| TeaUi.tabs({ label: "Tabs", selected: "1", on_select: Handled(|_| Noop) }, [TeaUi.tab("1", "One"), TeaUi.tab("2", "Two")], TeaUi.empty()),
			|| SigUi.tabs({ label: Signals.const("Tabs"), selected: Signals.const("1"), on_select: Signals.handle(|_| []) }, [SigUi.tab("1", Signals.const("One")), SigUi.tab("2", Signals.const("Two"))], SigUi.empty()),
		),
		case(
			"tab_with default",
			|| TeaUi.tabs({ label: "Tabs", selected: "", on_select: Handled(|_| Noop) }, [TeaUi.tab_with("1", "One", {})], TeaUi.empty()),
			|| SigUi.tabs({ label: Signals.const("Tabs"), selected: Signals.const(""), on_select: Signals.handle(|_| []) }, [SigUi.tab_with("1", Signals.const("One"), {})], SigUi.empty()),
		),
		case(
			"tab_with customized",
			|| TeaUi.tabs(
				{ label: "Tabs", selected: "1", on_select: Handled(|_| Noop) },
				[TeaUi.tab_with("1", "Doc", { badge: Badge("3"), icon: IconGlyph(File), closable: Bool.True, on_close: OnClose(Noop), dirty: Bool.True })],
				TeaUi.empty(),
			),
			|| SigUi.tabs(
				{ label: Signals.const("Tabs"), selected: Signals.const("1"), on_select: Signals.handle(|_| []) },
				[SigUi.tab_with("1", Signals.const("Doc"), { badge: Signals.const(Badge("3")), icon: Signals.const(IconGlyph(File)), closable: Bool.True, on_close: OnClose(Signals.handle(|_| [])), dirty: Signals.const(Bool.True) })],
				SigUi.empty(),
			),
		),
		case(
			"list_view default",
			|| TeaUi.list_view({ label: "List", columns: [], on_select: Handled(|_| Noop) }, []),
			|| SigUi.list_view({ label: Signals.const("List"), columns: [], on_select: Signals.handle(|_| []) }, Signals.const([])),
		),
		case(
			"list_view customized",
			|| TeaUi.list_view(
				{
					label: "Files",
					columns: [{ key: "name", heading: "Name", width: Fill, align: Start }],
					selected: Selected("r1"),
					on_select: Handled(|_| Noop),
					on_activate: Handle(|_| Noop),
					on_row_hover: Handle(|_| Noop),
					on_column_press: Handle(|_| Noop),
					sort: Ascending("name"),
					enabled: Bool.False,
					visible_rows: 5,
					height: Fixed(200),
					density: Compact,
					cell_font: Monospace,
					label_visibility: AccessibleOnly,
				},
				[
					TeaUi.list_group("Docs", { key: "g1" }),
					TeaUi.list_row({ key: "r1", icon: IconGlyph(File) }, [TeaUi.list_cell("main.roc", { tone: Accent, presentation: Pill, tooltip: "Source" })]),
				],
			),
			|| SigUi.list_view(
				{
					label: Signals.const("Files"),
					columns: [{ key: "name", heading: "Name", width: Fill, align: Start }],
					selected: Signals.const(Selected("r1")),
					on_select: Signals.handle(|_| []),
					on_activate: Handle(Signals.handle(|_| [])),
					on_row_hover: Handle(Signals.handle(|_| [])),
					on_column_press: Handle(Signals.handle(|_| [])),
					sort: Signals.const(Ascending("name")),
					enabled: Signals.const(Bool.False),
					visible_rows: 5,
					height: Fixed(200),
					density: Compact,
					cell_font: Monospace,
					label_visibility: AccessibleOnly,
				},
				Signals.const([
					SigUi.list_group("Docs", { key: "g1" }),
					SigUi.list_row({ key: "r1", icon: IconGlyph(File) }, [SigUi.list_cell("main.roc", { tone: Accent, presentation: Pill, tooltip: "Source" })]),
				]),
			),
		),
		case(
			"tree_view default",
			|| TeaUi.tree_view({ label: "Tree", selected: NoSelection, on_select: Handled(|_| Noop), on_expand: Handled(|_| Noop) }, []),
			|| SigUi.tree_view({ label: Signals.const("Tree"), selected: Signals.const(NoSelection), on_select: Signals.handle(|_| []), on_expand: Signals.handle(|_| []) }, Signals.const([])),
		),
		case(
			"tree_view customized",
			|| TeaUi.tree_view(
				{
					label: "Files",
					selected: Selected("leaf"),
					on_select: Handled(|_| Noop),
					on_expand: Handled(|_| Noop),
					enabled: Bool.False,
					visible_rows: 6,
					height: Fixed(220),
					density: Compact,
					label_visibility: AccessibleOnly,
				},
				TeaUi.tree_nodes(
					[
						TeaUi.TreeNode.{ key: "root", label: "Root", parent: Root, icon: IconGlyph(Folder) },
						TeaUi.TreeNode.{
							key: "leaf",
							label: "a.roc",
							parent: ChildOf("root"),
							icon: IconGlyph(File),
							icon_tone: Accent,
							metadata: "10 B",
							badge: Badge({ label: "New" }),
							status: Status({ icon: IconGlyph(Warning), tone: Warning, tooltip: "Warn" }),
							tooltip: "a.roc",
						},
					],
					Set.single("root"),
				),
			),
			|| SigUi.tree_view(
				{
					label: Signals.const("Files"),
					selected: Signals.const(Selected("leaf")),
					on_select: Signals.handle(|_| []),
					on_expand: Signals.handle(|_| []),
					enabled: Signals.const(Bool.False),
					visible_rows: 6,
					height: Fixed(220),
					density: Compact,
					label_visibility: AccessibleOnly,
				},
				SigUi.tree_nodes(
					Signals.const([
						SigUi.TreeNode.{ key: "root", label: "Root", parent: Root, icon: IconGlyph(Folder) },
						SigUi.TreeNode.{
							key: "leaf",
							label: "a.roc",
							parent: ChildOf("root"),
							icon: IconGlyph(File),
							icon_tone: Accent,
							metadata: "10 B",
							badge: Badge({ label: "New" }),
							status: Status({ icon: IconGlyph(Warning), tone: Warning, tooltip: "Warn" }),
							tooltip: "a.roc",
						},
					]),
					Signals.const(Set.single("root")),
				),
			),
		),
		case(
			"tree_grid default",
			|| TeaUi.tree_grid({ label: "Grid", columns: [], selected: NoSelection, on_select: Handled(|_| Noop), on_expand: Handled(|_| Noop) }, []),
			|| SigUi.tree_grid({ label: Signals.const("Grid"), columns: [], selected: Signals.const(NoSelection), on_select: Signals.handle(|_| []), on_expand: Signals.handle(|_| []) }, Signals.const([])),
		),
		case(
			"tree_grid customized",
			|| TeaUi.tree_grid(
				{
					label: "Hierarchy",
					columns: [{ key: "name", heading: "Name", width: Fill }],
					selected: Selected("n1"),
					on_select: Handled(|_| Noop),
					on_expand: Handled(|_| Noop),
					on_activate: Handle(|_| Noop),
					on_column_press: Handle(|_| Noop),
					sort: Descending("name"),
					enabled: Bool.False,
					visible_rows: 5,
					height: Fixed(200),
					density: Compact,
					cell_font: Monospace,
					label_visibility: AccessibleOnly,
				},
				[{ key: "n1", parent: Root, expanded: Bool.True, cells: [TeaUi.list_cell("Node", {})] }],
			),
			|| SigUi.tree_grid(
				{
					label: Signals.const("Hierarchy"),
					columns: [{ key: "name", heading: "Name", width: Fill }],
					selected: Signals.const(Selected("n1")),
					on_select: Signals.handle(|_| []),
					on_expand: Signals.handle(|_| []),
					on_activate: Handle(Signals.handle(|_| [])),
					on_column_press: Handle(Signals.handle(|_| [])),
					sort: Signals.const(Descending("name")),
					enabled: Signals.const(Bool.False),
					visible_rows: 5,
					height: Fixed(200),
					density: Compact,
					cell_font: Monospace,
					label_visibility: AccessibleOnly,
				},
				Signals.const([{ key: "n1", parent: Root, expanded: Bool.True, cells: [SigUi.list_cell("Node", {})] }]),
			),
		),
		case("menu_button default", || TeaUi.menu_button("Menu", {}, []), || SigUi.menu_button(Signals.const("Menu"), {}, [])),
		case(
			"menu_button customized",
			|| TeaUi.menu_button("Actions", { enabled: Bool.False, emphasis: Accent, tooltip: "More" }, [MenuAction({ key: "open", label: "Open", shortcut: "Ctrl+O", on_select: Handled(Noop) }), MenuSeparator]),
			|| SigUi.menu_button(Signals.const("Actions"), { enabled: Signals.const(Bool.False), emphasis: Accent, tooltip: Signals.const("More") }, [MenuAction({ key: "open", label: Signals.const("Open"), shortcut: "Ctrl+O", on_select: Signals.handle(|_| []) }), MenuSeparator]),
		),
		case("context_menu default", || TeaUi.context_menu([], TeaUi.empty()), || SigUi.context_menu([], SigUi.empty())),
		case(
			"context_menu customized",
			|| TeaUi.context_menu([MenuAction({ key: "copy", label: "Copy", on_select: Handled(Noop) }), MenuSeparator], TeaUi.text("Target")),
			|| SigUi.context_menu([MenuAction({ key: "copy", label: Signals.const("Copy"), on_select: Signals.handle(|_| []) }), MenuSeparator], SigUi.text(Signals.const("Target"))),
		),
		case("toolbar default", || TeaUi.toolbar({ label: "Toolbar" }, []), || SigUi.toolbar({ label: Signals.const("Toolbar") }, [])),
		case(
			"toolbar customized",
			|| TeaUi.toolbar({ label: "Main" }, [TeaUi.toolbar_button("Open", { key: "open", on_press: Handled(|_| Noop) }), TeaUi.toolbar_separator()]),
			|| SigUi.toolbar({ label: Signals.const("Main") }, [SigUi.toolbar_button(Signals.const("Open"), { key: "open", on_press: Signals.handle(|_| []) }), SigUi.toolbar_separator()]),
		),
		case(
			"toolbar_button default",
			|| TeaUi.toolbar({ label: "Toolbar" }, [TeaUi.toolbar_button("Open", { key: "open", on_press: Handled(|_| Noop) })]),
			|| SigUi.toolbar({ label: Signals.const("Toolbar") }, [SigUi.toolbar_button(Signals.const("Open"), { key: "open", on_press: Signals.handle(|_| []) })]),
		),
		case(
			"toolbar_button customized",
			|| TeaUi.toolbar({ label: "Toolbar" }, [TeaUi.toolbar_button("Save", { key: "save", on_press: Handled(|_| Noop), enabled: Bool.False, icon: IconGlyph(Save), tooltip: "Save file" })]),
			|| SigUi.toolbar({ label: Signals.const("Toolbar") }, [SigUi.toolbar_button(Signals.const("Save"), { key: "save", on_press: Signals.handle(|_| []), enabled: Signals.const(Bool.False), icon: Signals.const(IconGlyph(Save)), tooltip: Signals.const("Save file") })]),
		),
		case(
			"toolbar_separator default",
			|| TeaUi.toolbar({ label: "Toolbar" }, [TeaUi.toolbar_separator()]),
			|| SigUi.toolbar({ label: Signals.const("Toolbar") }, [SigUi.toolbar_separator()]),
		),
		case(
			"toolbar_separator customized",
			|| TeaUi.toolbar({ label: "Main" }, [TeaUi.toolbar_button("A", { key: "a", on_press: Handled(|_| Noop) }), TeaUi.toolbar_separator(), TeaUi.toolbar_button("B", { key: "b", on_press: Handled(|_| Noop) })]),
			|| SigUi.toolbar({ label: Signals.const("Main") }, [SigUi.toolbar_button(Signals.const("A"), { key: "a", on_press: Signals.handle(|_| []) }), SigUi.toolbar_separator(), SigUi.toolbar_button(Signals.const("B"), { key: "b", on_press: Signals.handle(|_| []) })]),
		),
		case(
			"expander default",
			|| TeaUi.expander({ title: "More", expanded: Bool.False, on_toggle: Handled(|_| Noop) }, TeaUi.empty()),
			|| SigUi.expander({ title: Signals.const("More"), expanded: Signals.const(Bool.False), on_toggle: Signals.handle(|_| []) }, SigUi.empty()),
		),
		case(
			"expander expanded",
			|| TeaUi.expander({ title: "Advanced", subtitle: "Extra options", expanded: Bool.True, on_toggle: Handled(|_| Noop), enabled: Bool.False }, TeaUi.text("Inner")),
			|| SigUi.expander({ title: Signals.const("Advanced"), subtitle: Signals.const("Extra options"), expanded: Signals.const(Bool.True), on_toggle: Signals.handle(|_| []), enabled: Signals.const(Bool.False) }, SigUi.text(Signals.const("Inner"))),
		),
		case(
			"dialog default",
			|| TeaUi.dialog({ title: "Dialog", open: Bool.False, on_close_request: Handled(Noop) }, TeaUi.empty()),
			|| SigUi.dialog({ title: Signals.const("Dialog"), open: Signals.const(Bool.False), on_close_request: Signals.handle(|_| []) }, SigUi.empty()),
		),
		case(
			"dialog open",
			|| TeaUi.dialog(
				{
					title: "Confirm",
					open: Bool.True,
					on_close_request: Handled(Noop),
					subtitle: "Are you sure?",
					footer: Footer(TeaUi.text("Footer")),
					size: Wide,
					dismiss_on_outside: Bool.True,
					initial_focus: "ok",
					return_focus: "trigger",
				},
				TeaUi.text("Body"),
			),
			|| SigUi.dialog(
				{
					title: Signals.const("Confirm"),
					open: Signals.const(Bool.True),
					on_close_request: Signals.handle(|_| []),
					subtitle: Signals.const("Are you sure?"),
					footer: Footer(SigUi.text(Signals.const("Footer"))),
					size: Wide,
					dismiss_on_outside: Bool.True,
					initial_focus: "ok",
					return_focus: "trigger",
				},
				SigUi.text(Signals.const("Body")),
			),
		),
		case(
			"flyout default",
			|| TeaUi.flyout({ trigger: TeaUi.empty(), content: TeaUi.empty(), open: Bool.False, on_open_change: Handled(|_| Noop) }),
			|| SigUi.flyout({ trigger: SigUi.empty(), content: SigUi.empty(), open: Signals.const(Bool.False), on_open_change: Signals.handle(|_| []) }),
		),
		case(
			"flyout open",
			|| TeaUi.flyout({ trigger: TeaUi.text("Open"), content: TeaUi.text("Details"), open: Bool.True, on_open_change: Handled(|_| Noop), label: "Info", placement: Bottom }),
			|| SigUi.flyout({ trigger: SigUi.text(Signals.const("Open")), content: SigUi.text(Signals.const("Details")), open: Signals.const(Bool.True), on_open_change: Signals.handle(|_| []), label: Signals.const("Info"), placement: Bottom }),
		),
		case(
			"tooltip default",
			|| TeaUi.tooltip({ text: "Help" }, TeaUi.empty()),
			|| SigUi.tooltip({ text: Signals.const("Help") }, SigUi.empty()),
		),
		case(
			"tooltip customized",
			|| TeaUi.tooltip({ text: "Details", open: Bool.True, placement: Bottom, show_delay_ms: 400, reshow_delay_ms: 200 }, TeaUi.text("Hover")),
			|| SigUi.tooltip({ text: Signals.const("Details"), visibility: Controlled(Signals.const(Bool.True)), placement: Bottom, show_delay_ms: 400, reshow_delay_ms: 200 }, SigUi.text(Signals.const("Hover"))),
		),
		case(
			"anchored_tooltip default",
			|| TeaUi.anchored_tooltip({ open: Bool.False, anchor: { x: 0.0, y: 0.0, w: 10.0, h: 10.0 } }, TeaUi.empty()),
			|| SigUi.anchored_tooltip({ open: Signals.const(Bool.False), anchor: Signals.const({ x: 0.0, y: 0.0, w: 10.0, h: 10.0 }) }, SigUi.empty()),
		),
		case(
			"anchored_tooltip customized",
			|| TeaUi.anchored_tooltip({ open: Bool.True, anchor: { x: 12.0, y: 24.0, w: 80.0, h: 30.0 }, placement: Bottom, space: WindowSpace, gap_dip: 12, label: "Hint" }, TeaUi.text("Tip")),
			|| SigUi.anchored_tooltip({ open: Signals.const(Bool.True), anchor: Signals.const({ x: 12.0, y: 24.0, w: 80.0, h: 30.0 }), placement: Bottom, space: WindowSpace, gap_dip: 12, label: Signals.const("Hint") }, SigUi.text(Signals.const("Tip"))),
		),
		case(
			"anchored_flyout default",
			|| TeaUi.anchored_flyout({ open: Bool.False, anchor: { x: 0.0, y: 0.0, w: 10.0, h: 10.0 }, on_dismiss: Handled(Noop) }, TeaUi.empty()),
			|| SigUi.anchored_flyout({ open: Signals.const(Bool.False), anchor: Signals.const({ x: 0.0, y: 0.0, w: 10.0, h: 10.0 }), on_dismiss: Signals.handle(|_| []) }, SigUi.empty()),
		),
		case(
			"anchored_flyout customized",
			|| TeaUi.anchored_flyout({ open: Bool.True, anchor: { x: 10.0, y: 20.0, w: 60.0, h: 24.0 }, on_dismiss: Handled(Noop), placement: Top, space: WindowSpace, gap_dip: 6, label: "Popup" }, TeaUi.text("Body")),
			|| SigUi.anchored_flyout({ open: Signals.const(Bool.True), anchor: Signals.const({ x: 10.0, y: 20.0, w: 60.0, h: 24.0 }), on_dismiss: Signals.handle(|_| []), placement: Top, space: WindowSpace, gap_dip: 6, label: Signals.const("Popup") }, SigUi.text(Signals.const("Body"))),
		),
		case(
			"file_button default",
			|| TeaUi.file_button("Open", { on_files: Handled(|_| Noop) }),
			|| SigUi.file_button(Signals.const("Open"), { on_files: Signals.handle(|_| []) }),
		),
		case(
			"file_button customized",
			|| TeaUi.file_button("Import", { on_files: Handled(|_| Noop), selection: MultipleFiles, filters: [{ label: "Text", extensions: ["txt"] }], enabled: Bool.False, icon: IconGlyph(Folder), emphasis: Accent, tooltip: "Pick files" }),
			|| SigUi.file_button(Signals.const("Import"), { on_files: Signals.handle(|_| []), selection: MultipleFiles, filters: [{ label: "Text", extensions: ["txt"] }], enabled: Signals.const(Bool.False), icon: Signals.const(IconGlyph(Folder)), emphasis: Accent, tooltip: Signals.const("Pick files") }),
		),
		case(
			"folder_button default",
			|| TeaUi.folder_button("Folder", { on_folder: Handled(|_| Noop) }),
			|| SigUi.folder_button(Signals.const("Folder"), { on_folder: Signals.handle(|_| []) }),
		),
		case(
			"folder_button customized",
			|| TeaUi.folder_button("Choose", { on_folder: Handled(|_| Noop), enabled: Bool.False, icon: IconGlyph(Folder), emphasis: Subtle, tooltip: "Pick folder" }),
			|| SigUi.folder_button(Signals.const("Choose"), { on_folder: Signals.handle(|_| []), enabled: Signals.const(Bool.False), icon: Signals.const(IconGlyph(Folder)), emphasis: Subtle, tooltip: Signals.const("Pick folder") }),
		),
		case(
			"save_file_button default",
			|| TeaUi.save_file_button("Save", { on_save: Handled(|_| Noop) }),
			|| SigUi.save_file_button(Signals.const("Save"), { on_save: Signals.handle(|_| []) }),
		),
		case(
			"save_file_button customized",
			|| TeaUi.save_file_button(
				"Export",
				{
					on_save: Handled(|_| Noop),
					suggested_name: "out.txt",
					filters: [{ label: "Text", extensions: ["txt"] }],
					default_extension: Extension("txt"),
					enabled: Bool.False,
					icon: IconGlyph(Save),
					emphasis: Accent,
					tooltip: "Save as",
				},
			),
			|| SigUi.save_file_button(
				Signals.const("Export"),
				{
					on_save: Signals.handle(|_| []),
					suggested_name: Signals.const("out.txt"),
					filters: [{ label: "Text", extensions: ["txt"] }],
					default_extension: Extension("txt"),
					enabled: Signals.const(Bool.False),
					icon: Signals.const(IconGlyph(Save)),
					emphasis: Accent,
					tooltip: Signals.const("Save as"),
				},
			),
		),
		case(
			"file_drop_target default",
			|| TeaUi.file_drop_target({ label: "Drop", on_files: Handled(|_| Noop) }, TeaUi.empty()),
			|| SigUi.file_drop_target({ label: Signals.const("Drop"), on_files: Signals.handle(|_| []) }, SigUi.empty()),
		),
		case(
			"file_drop_target customized",
			|| TeaUi.file_drop_target({ label: "Drop files", on_files: Handled(|_| Noop), style: Borderless, label_visibility: AccessibleOnly, radius: 12 }, TeaUi.text("Here")),
			|| SigUi.file_drop_target({ label: Signals.const("Drop files"), on_files: Signals.handle(|_| []), style: Borderless, label_visibility: AccessibleOnly, radius: 12 }, SigUi.text(Signals.const("Here"))),
		),
		case(
			"asset_image default",
			|| TeaUi.asset_image("a.png", { description: Decorative, width: 32, height: 32 }),
			|| SigUi.asset_image(Signals.const("a.png"), { description: Decorative, width: 32, height: 32 }),
		),
		case(
			"asset_image customized",
			|| TeaUi.asset_image(TeaUi.asset("hero.png"), { description: Described({ label: "Hero", details: Details("Banner") }), width: 120, height: 80, fit: Contain }),
			|| SigUi.asset_image(Signals.const(SigUi.asset("hero.png")), { description: Described({ label: Signals.const("Hero"), details: Signals.const(Details("Banner")) }), width: 120, height: 80, fit: Contain }),
		),
		case(
			"image default",
			|| TeaUi.image(NoImage, { description: Decorative, width: 32, height: 32 }),
			|| SigUi.image(Signals.const(NoImage), { description: Decorative, width: 32, height: 32 }),
		),
		case(
			"image customized",
			|| TeaUi.image(
				NoImage,
				{
					description: Described({ label: "Canvas", details: Details("Live") }),
					width: 120,
					height: 90,
					fit: Contain,
					input: Interactive({
						pointer: Pointer({
							zone: "img",
							down: Handle(|_| Noop),
							move: Handle(|_| Noop),
							capture: CaptureOnPress,
							move_policy: LatestMove,
						}),
					}),
				},
			),
			|| SigUi.image(
				Signals.const(NoImage),
				{
					description: Described({ label: Signals.const("Canvas"), details: Signals.const(Details("Live")) }),
					width: 120,
					height: 90,
					fit: Contain,
					input: Interactive({
						pointer: Pointer({
							zone: "img",
							down: Handle(Signals.handle(|_| [])),
							move: Handle(Signals.handle(|_| [])),
							capture: CaptureOnPress,
							move_policy: LatestMove,
						}),
					}),
				},
			),
		),
		case(
			"shader_view default",
			|| TeaUi.shader_view({ description: Decorative, shader: "fx.cso", width: Fill, height: 100 }),
			|| SigUi.shader_view({ description: Decorative, shader: "fx.cso", width: Fill, height: 100 }),
		),
		case(
			"shader_view customized",
			|| TeaUi.shader_view({
				clock: Animated({ playback: Running, max_fps: Cap(30) }),
				pointer_uniforms: Enabled,
				on_stats: Handle(|_| Noop),
				description: Described({ label: "Glow" }),
				shader: TeaUi.asset("glow.cso"),
				width: Fixed(240),
				height: 120,
				texture: AssetTexture(TeaUi.asset("tex.png")),
				parameters: [{ name: "hue", value: 0.5 }],
				sampling: Nearest,
			}),
			|| SigUi.shader_view({
				clock: Animated({ playback: Signals.const(Running), max_fps: Cap(30) }),
				pointer_uniforms: Enabled,
				on_stats: Handle(Signals.handle(|_| [])),
				description: Described({ label: Signals.const("Glow") }),
				shader: SigUi.asset("glow.cso"),
				width: Fixed(240),
				height: 120,
				texture: Signals.const(AssetTexture(SigUi.asset("tex.png"))),
				parameters: Signals.const([{ name: "hue", value: 0.5 }]),
				sampling: Nearest,
			}),
		),
	]

	## Shared view and child-item builder names declared in both `TeaUi.roc` and
	## `SignalsUi.roc`.
	shared_builders : () -> List(Str)
	shared_builders = || {
		tea_names = tea_ui_source.split_on("\n").keep_oks(|line| builder_name(line, tea_return_suffixes))
		sig_names = sig_ui_source.split_on("\n").keep_oks(|line| builder_name(line, sig_return_suffixes))
		tea_names.keep_if(|name| sig_names.contains(name))
	}

	## Shared builders missing from `cases`.
	missing : List(Case) -> List(Str)
	missing = |judged| {
		first_word = |name| name.split_on(" ").first() ?? name
		covered = judged.map(|{ name, .. }| first_word(name))
		shared_builders().drop_if(|name| covered.contains(name))
	}

	## Shared builders lacking at least two distinct cases (default + customized).
	single_case : List(Case) -> List(Str)
	single_case = |judged| {
		first_word = |name| name.split_on(" ").first() ?? name
		covered = judged.map(|{ name, .. }| first_word(name))
		shared_builders().keep_if(|name| covered.keep_if(|found| found == name).len() < 2)
	}

	## Run every parity case and return one formatted diff report per mismatch.
	mismatches : List(Case) -> List(Str)
	mismatches = |judged| {
		var $out = []
		for { name, tea, signals } in judged {
			tea_bytes = tea()
			sig_bytes = signals()
			match (decode_mount(tea_bytes), decode_mount(sig_bytes)) {
				(Ok(tea_nodes), Ok(sig_nodes)) => {
					if tea_nodes != sig_nodes {
						$out = $out.append(format_diff(name, tea_nodes, sig_nodes))
					}
				}
				(Err(err), _) => {
					$out = $out.append("${name}: failed to decode TEA mount batch: ${Str.inspect(err)}")
				}
				(_, Err(err)) => {
					$out = $out.append("${name}: failed to decode Signals mount batch: ${Str.inspect(err)}")
				}
			}
		}
		$out
	}

	## Decode a raw Protocol 28 mount command batch into canonical preorder nodes.
	decode_mount : List(U8) -> Try(List(NodeSummary), DecodeError)
	decode_mount = |batch| {
		if batch.is_empty() {
			return Ok([])
		}
		flags = read_u8(batch, 0)?
		if flags > 1 {
			return Err(BadBatchFlags(flags))
		}
		var $at = 1.U64
		var $next_key = 1.U32
		var $id_to_key = Dict.empty().insert(0.U32, 0.U32)
		var $ref_to_key = Dict.empty()
		var $nodes = Dict.empty()
		var $children = Dict.empty()
		var $parents = Dict.empty()
		var $templates = Dict.empty()
		var $row_holes = Dict.empty()

		# Match `host/src/wire.rs`'s `adopt`: when `before != 0`, insert under
		# the sibling's parent rather than the raw `parent` field.
		insert_child = |kids, parents, parent_key, before_key, key| {
			effective_parent = if (before_key == 0) parent_key else (parents.get(before_key) ?? parent_key)
			existing = kids.get(effective_parent) ?? []
			next = if before_key == 0 {
				existing.append(key)
			} else {
				insert_before(existing, before_key, key)
			}
			(kids.insert(effective_parent, next), parents.insert(key, effective_parent))
		}

		unlink_child = |kids, parents, key| match parents.get(key) {
			Ok(parent_key) => {
				existing = kids.get(parent_key) ?? []
				kids.insert(parent_key, existing.drop_if(|id| id == key))
			}
			Err(_) => kids
		}

		while $at < batch.len() {
			op = read_u8(batch, $at)?
			$at = $at + 1
			match op {
				1 => {
					# INST node parent before tpl holes...
					wire_id = read_u32(batch, $at)?
					parent_wire = read_u32(batch, $at + 4)?
					before_wire = read_u32(batch, $at + 8)?
					raw_tpl = read_u32(batch, $at + 12)?
					$at = $at + 16
					tpl = $templates.get(raw_tpl) ? |_| UnknownTemplate(raw_tpl)
					parent_key = resolve_wire_id($id_to_key, parent_wire)?
					before_key = if (before_wire == 0) 0 else resolve_wire_id($id_to_key, before_wire)?
					(row_key, nk, n_nodes, n_kids, n_parents) = clone_tpl_node(tpl.root, $next_key, $nodes, $children, $parents)
					$next_key = nk
					$nodes = n_nodes
					$children = n_kids
					$parents = n_parents
					$id_to_key = $id_to_key.insert(wire_id, row_key)
					(attached_kids, attached_parents) = insert_child($children, $parents, parent_key, before_key, row_key)
					$children = attached_kids
					$parents = attached_parents
					var $bound_holes = List.with_capacity(tpl.holes.len())
					for hole in tpl.holes {
						target_key = follow_tpl_path($children, row_key, hole.path)?
						match hole.kind {
							HoleText => {
								(next_at, text) = read_str(batch, $at)?
								$at = next_at
								$nodes = update_node($nodes, target_key, |n| { ..n, kind: Text(text) })?
							}
							HoleAttr(local) => {
								presence = read_u8(batch, $at)?
								match presence {
									0 => {
										$at = $at + 1
										$nodes = update_node($nodes, target_key, |n| { ..n, attrs: remove_attr(n.attrs, local) })?
									}
									1 => {
										(next_at, val) = read_str(batch, $at + 1)?
										$at = next_at
										$nodes = update_node($nodes, target_key, |n| { ..n, attrs: set_attr(n.attrs, local, val) })?
									}
									_ => return Err(BadPresenceTag(presence))
								}
							}
							HoleEvent(event, raw_kind, raw_policies) => {
								kind = normalize_listener_kind(event, raw_kind)
								policies = normalize_listener_policies(raw_policies)
								$nodes = update_node($nodes, target_key, |n| { ..n, listeners: n.listeners.append({ event, kind, policies }) })?
							}
							HoleId => {
								hole_wire_id = read_u32(batch, $at)?
								$at = $at + 4
								$id_to_key = $id_to_key.insert(hole_wire_id, target_key)
							}
							HoleRef => {
								ref_id = read_u32(batch, $at)?
								$at = $at + 4
								$ref_to_key = $ref_to_key.insert(ref_id, target_key)
							}
							HoleProp(prop) => {
								(next_at, val) = read_str(batch, $at)?
								$at = next_at
								$nodes = update_node($nodes, target_key, |n| { ..n, props: set_prop(n.props, prop, val) })?
							}
						}
						$bound_holes = $bound_holes.append({ key: target_key, kind: hole.kind })
					}
					$row_holes = $row_holes.insert(row_key, $bound_holes)
				}
				2 => {
					# TEXT node hole:u8 str
					row_wire = read_u32(batch, $at)?
					hole_idx = read_u8(batch, $at + 4)?
					(next_at, text) = read_str(batch, $at + 5)?
					$at = next_at
					row_key = resolve_wire_id($id_to_key, row_wire)?
					hole = lookup_row_hole($row_holes, row_key, hole_idx)?
					$nodes = update_node($nodes, hole.key, |n| { ..n, kind: Text(text) })?
				}
				3 => {
					# HATTR node hole:u8 presence
					row_wire = read_u32(batch, $at)?
					hole_idx = read_u8(batch, $at + 4)?
					row_key = resolve_wire_id($id_to_key, row_wire)?
					hole = lookup_row_hole($row_holes, row_key, hole_idx)?
					local = match hole.kind {
						HoleAttr(name) => name
						_ => return Err(BadHoleIndex(hole_idx))
					}
					presence = read_u8(batch, $at + 5)?
					match presence {
						0 => {
							$at = $at + 6
							$nodes = update_node($nodes, hole.key, |n| { ..n, attrs: remove_attr(n.attrs, local) })?
						}
						1 => {
							(next_at, val) = read_str(batch, $at + 6)?
							$at = next_at
							$nodes = update_node($nodes, hole.key, |n| { ..n, attrs: set_attr(n.attrs, local, val) })?
						}
						_ => return Err(BadPresenceTag(presence))
					}
				}
				4 => {
					# MOVE node before
					wire_id = read_u32(batch, $at)?
					before_wire = read_u32(batch, $at + 4)?
					$at = $at + 8
					key = resolve_wire_id($id_to_key, wire_id)?
					before_key = if (before_wire == 0) 0 else resolve_wire_id($id_to_key, before_wire)?
					parent_key = $parents.get(key) ?? 0
					unlinked = unlink_child($children, $parents, key)
					(next_kids, next_parents) = insert_child(unlinked, $parents, parent_key, before_key, key)
					$children = next_kids
					$parents = next_parents
				}
				5 => {
					# REMOVE node
					wire_id = read_u32(batch, $at)?
					$at = $at + 4
					key = resolve_wire_id($id_to_key, wire_id)?
					$children = unlink_child($children, $parents, key)
					$parents = $parents.remove(key)
					$nodes = $nodes.remove(key)
					$id_to_key = $id_to_key.remove(wire_id)
				}
				7 => {
					# TEMPLATE tpl len bytes (full tree + holes, per host/src/wire.rs)
					raw_tpl = read_u32(batch, $at)?
					len = read_u32(batch, $at + 4)?.to_u64()
					payload_start = $at + 8
					if payload_start > batch.len() or len > batch.len() - payload_start {
						return Err(Truncated($at))
					}
					payload = batch.sublist({ start: payload_start, len })
					tpl = parse_template(payload)?
					$templates = $templates.insert(raw_tpl, tpl)
					$at = payload_start + len
				}
				8 => {
					# ELEM node parent before expanded_name container:u8
					wire_id = read_u32(batch, $at)?
					parent_wire = read_u32(batch, $at + 4)?
					before_wire = read_u32(batch, $at + 8)?
					(after_name, tag) = read_expanded_name(batch, $at + 12)?
					_container = read_u8(batch, after_name)?
					$at = after_name + 1
					parent_key = resolve_wire_id($id_to_key, parent_wire)?
					before_key = if (before_wire == 0) 0 else resolve_wire_id($id_to_key, before_wire)?
					key = $next_key
					$next_key = $next_key + 1
					$id_to_key = $id_to_key.insert(wire_id, key)
					$nodes = $nodes.insert(key, { kind: Elem(tag), attrs: [], props: [], listeners: [], refs: [] })
					(next_kids, next_parents) = insert_child($children, $parents, parent_key, before_key, key)
					$children = next_kids
					$parents = next_parents
				}
				9 => {
					# ATTR node expanded_name presence:u8 [val:str if presence==1]
					wire_id = read_u32(batch, $at)?
					key = resolve_wire_id($id_to_key, wire_id)?
					(after_name, local) = read_expanded_name(batch, $at + 4)?
					presence = read_u8(batch, after_name)?
					match presence {
						0 => {
							$at = after_name + 1
							$nodes = update_node($nodes, key, |n| { ..n, attrs: remove_attr(n.attrs, local) })?
						}
						1 => {
							(after_val, value) = read_str(batch, after_name + 1)?
							$at = after_val
							$nodes = update_node($nodes, key, |n| { ..n, attrs: set_attr(n.attrs, local, value) })?
						}
						_ => return Err(BadPresenceTag(presence))
					}
				}
				10 => {
					# TEXTNODE node parent before content:str
					wire_id = read_u32(batch, $at)?
					parent_wire = read_u32(batch, $at + 4)?
					before_wire = read_u32(batch, $at + 8)?
					(after_text, text) = read_str(batch, $at + 12)?
					$at = after_text
					parent_key = resolve_wire_id($id_to_key, parent_wire)?
					before_key = if (before_wire == 0) 0 else resolve_wire_id($id_to_key, before_wire)?
					key = $next_key
					$next_key = $next_key + 1
					$id_to_key = $id_to_key.insert(wire_id, key)
					$nodes = $nodes.insert(key, { kind: Text(text), attrs: [], props: [], listeners: [], refs: [] })
					(next_kids, next_parents) = insert_child($children, $parents, parent_key, before_key, key)
					$children = next_kids
					$parents = next_parents
				}
				11 => {
					# LISTEN node handler:u32 event:str kind:u8 policies:u32
					wire_id = read_u32(batch, $at)?
					key = resolve_wire_id($id_to_key, wire_id)?
					_handler = read_u32(batch, $at + 4)?
					(after_event, event) = read_str(batch, $at + 8)?
					raw_kind = read_u8(batch, after_event)?
					raw_policies = read_u32(batch, after_event + 1)?
					kind = normalize_listener_kind(event, raw_kind)
					policies = normalize_listener_policies(raw_policies)
					$at = after_event + 5
					$nodes = update_node($nodes, key, |n| { ..n, listeners: n.listeners.append({ event, kind, policies }) })?
				}
				12 => {
					# SETTEXT node text:str
					wire_id = read_u32(batch, $at)?
					key = resolve_wire_id($id_to_key, wire_id)?
					(after_text, text) = read_str(batch, $at + 4)?
					$at = after_text
					$nodes = update_node($nodes, key, |n| { ..n, kind: Text(text) })?
				}
				18 => {
					# REF op:u8 id:u32 [extra]
					ref_op = read_u8(batch, $at)?
					wire_id = read_u32(batch, $at + 1)?
					key = match $ref_to_key.get(wire_id) {
						Ok(found) => found
						Err(_) => resolve_wire_id($id_to_key, wire_id)?
					}
					var $next_at = $at + 5
					match ref_op {
						6 => {
							$next_at = $next_at + 3
						}
						7 => {
							var $edge = 0.U8
							while $edge < 2 {
								tag = read_u8(batch, $next_at)?
								$next_at = $next_at + 1
								if tag == 3 {
									$next_at = $next_at + 4
								}
								$edge = $edge + 1
							}
							$next_at = $next_at + 1
						}
						_ => {}
					}
					$at = $next_at
					$nodes = update_node($nodes, key, |n| { ..n, refs: n.refs.append(ref_op) })?
				}
				21 => {
					# PROP node prop:u8 value:str
					wire_id = read_u32(batch, $at)?
					key = resolve_wire_id($id_to_key, wire_id)?
					prop = read_u8(batch, $at + 4)?
					(after_val, value) = read_str(batch, $at + 5)?
					$at = after_val
					$nodes = update_node($nodes, key, |n| { ..n, props: set_prop(n.props, prop, value) })?
				}
				22 => {
					# HPROP node hole:u8 value:str
					row_wire = read_u32(batch, $at)?
					hole_idx = read_u8(batch, $at + 4)?
					(next_at, val) = read_str(batch, $at + 5)?
					$at = next_at
					row_key = resolve_wire_id($id_to_key, row_wire)?
					hole = lookup_row_hole($row_holes, row_key, hole_idx)?
					prop = match hole.kind {
						HoleProp(p) => p
						_ => return Err(BadHoleIndex(hole_idx))
					}
					$nodes = update_node($nodes, hole.key, |n| { ..n, props: set_prop(n.props, prop, val) })?
				}
				23 => {
					# RELEASE node
					_wire_id = read_u32(batch, $at)?
					$at = $at + 4
				}
				26 => {
					# COMMENT node parent before data:str (normalized to Text(""))
					wire_id = read_u32(batch, $at)?
					parent_wire = read_u32(batch, $at + 4)?
					before_wire = read_u32(batch, $at + 8)?
					(after_data, _data) = read_str(batch, $at + 12)?
					$at = after_data
					parent_key = resolve_wire_id($id_to_key, parent_wire)?
					before_key = if (before_wire == 0) 0 else resolve_wire_id($id_to_key, before_wire)?
					key = $next_key
					$next_key = $next_key + 1
					$id_to_key = $id_to_key.insert(wire_id, key)
					$nodes = $nodes.insert(key, { kind: Text(""), attrs: [], props: [], listeners: [], refs: [] })
					(next_kids, next_parents) = insert_child($children, $parents, parent_key, before_key, key)
					$children = next_kids
					$parents = next_parents
				}
				38 => {
					# UNLISTEN node event:str
					wire_id = read_u32(batch, $at)?
					key = resolve_wire_id($id_to_key, wire_id)?
					(after_event, event) = read_str(batch, $at + 4)?
					$at = after_event
					$nodes = update_node($nodes, key, |n| { ..n, listeners: n.listeners.drop_if(|l| l.event == event) })?
				}
				_ => return Err(UnknownOpcode(op))
			}
		}

		canonicalize($nodes, $children, 0)
	}
}

TplNode :: [
	TplElem({ tag : Str, attrs : List(UiParity.Attr), children : List(TplNode) }),
	TplText(Str),
	TplComment,
]

TplHoleKind : [
	HoleText,
	HoleAttr(Str),
	HoleEvent(Str, U8, U32),
	HoleId,
	HoleRef,
	HoleProp(U8),
]

TplHole : { kind : TplHoleKind, path : List(U64) }

Template : { root : TplNode, holes : List(TplHole) }

RowHole : { key : U32, kind : TplHoleKind }

RawNode : {
	kind : UiParity.NodeKind,
	attrs : List(UiParity.Attr),
	props : List(UiParity.Prop),
	listeners : List(UiParity.Listener),
	refs : List(U8),
}

case = |name, tea, signals| {
	name,
	tea: || mount_tea(tea),
	signals: || mount_signals(signals),
}

tea_return_suffixes : List(Str)
tea_return_suffixes = ["-> View(msg)", "-> Radio(msg)", "-> Tab(msg)", "-> ToolbarItem(msg)"]

sig_return_suffixes : List(Str)
sig_return_suffixes = ["-> Elem(ctx)", "-> Radio(ctx)", "-> Tab(ctx)", "-> ToolbarItem(ctx)"]

builder_name : Str, List(Str) -> Try(Str, [NotABuilder])
builder_name = |line, suffixes| match line.split_first(" : ") {
	Ok({ before, after }) if before.starts_with("\t") and !before.starts_with("\t\t") and after.contains("-> ") and suffixes.any(|suffix| after.ends_with(suffix)) =>
		Ok(before.drop_prefix("\t"))
	_ => Err(NotABuilder)
}

sample_date : TeaUi.DateSelection
sample_date = Date(TeaUi.CivilDate.{ year: 2026, month: 1, day: 1 })

sample_time : TeaUi.TimeSelection
sample_time = Time(TeaUi.CivilTime.{ hour: 9, minute: 0 })

mount_tea : (() -> TeaUi.View(UiParity.Msg)) -> List(U8)
mount_tea = |view| {
	prog = Tea.program({
		init: || ({}, Tea.none()),
		update: |model, _| (model, Tea.none()),
		view: |_| view(),
	})
	(_, commands, _) = (Program.driver(prog).init)([], [])
	commands
}

mount_signals : (() -> Signals.Elem(Signals.Root)) -> List(U8)
mount_signals = |view| {
	prog = Signals.program(|| view())
	(_, commands, _) = (Program.driver(prog).init)([], [])
	commands
}

update_node : Dict(U32, RawNode), U32, (RawNode -> RawNode) -> Try(Dict(U32, RawNode), UiParity.DecodeError)
update_node = |nodes, id, fn| match nodes.get(id) {
	Ok(found) => Ok(nodes.insert(id, fn(found)))
	Err(_) => Err(MissingNode(id))
}

insert_before : List(U32), U32, U32 -> List(U32)
insert_before = |existing, before, node_id| {
	var $out = List.with_capacity(existing.len() + 1)
	var $inserted = Bool.False
	for cur in existing {
		if !$inserted and cur == before {
			$out = $out.append(node_id)
			$inserted = Bool.True
		}
		$out = $out.append(cur)
	}
	if ($inserted) $out else $out.append(node_id)
}

remove_attr : List(UiParity.Attr), Str -> List(UiParity.Attr)
remove_attr = |attrs, name| attrs.drop_if(|attr| attr.name == name)

set_attr : List(UiParity.Attr), Str, Str -> List(UiParity.Attr)
set_attr = |attrs, name, value| remove_attr(attrs, name).append({ name, value })

set_prop : List(UiParity.Prop), U8, Str -> List(UiParity.Prop)
set_prop = |props, prop, value| props.drop_if(|p| p.prop == prop).append({ prop, value })

reverse_u32 : List(U32) -> List(U32)
reverse_u32 = |items| {
	var $out = List.with_capacity(items.len())
	var $i = items.len()
	while $i > 0 {
		$i = $i - 1
		match items.get($i) {
			Ok(item) => {
				$out = $out.append(item)
			}
			Err(_) => {}
		}
	}
	$out
}

is_transparent_carrier : RawNode -> Bool
is_transparent_carrier = |raw|
	raw.kind == Elem("") and raw.attrs.is_empty() and raw.props.is_empty() and raw.listeners.is_empty() and raw.refs.is_empty()

is_default_box_layout_attr : UiParity.Attr -> Bool
is_default_box_layout_attr = |attr|
	(attr.name == "layout-dir" and attr.value == "column")
		or (attr.name == "layout-align" and attr.value == "stretch")
		or (attr.name == "layout-justify" and attr.value == "start")

normalize_attrs : UiParity.NodeKind, List(UiParity.Attr) -> List(UiParity.Attr)
normalize_attrs = |kind, attrs| {
	filtered = match kind {
		Elem("prim-box") => attrs.drop_if(is_default_box_layout_attr)
		_ => attrs
	}
	filtered.sort_with(compare_attr)
}

is_empty_text_anchor : RawNode, List(U32) -> Bool
is_empty_text_anchor = |raw, node_kids|
	raw.kind == Text("") and node_kids.is_empty() and raw.attrs.is_empty() and raw.props.is_empty() and raw.listeners.is_empty() and raw.refs.is_empty()

is_zero_size_placeholder : RawNode, List(UiParity.Attr), List(U32) -> Bool
is_zero_size_placeholder = |raw, norm_attrs, node_kids|
	raw.kind == Elem("prim-box")
		and node_kids.is_empty()
		and raw.props.is_empty()
		and raw.listeners.is_empty()
		and raw.refs.is_empty()
		and norm_attrs == [{ name: "layout-h", value: "0" }, { name: "layout-w", value: "0" }]

attr_value : List(UiParity.Attr), Str -> Try(Str, [NotFound])
attr_value = |attrs, name| {
	for attr in attrs {
		if attr.name == name {
			return Ok(attr.value)
		}
	}
	Err(NotFound)
}

tree_trailing_wrapper_attrs : List(UiParity.Attr)
tree_trailing_wrapper_attrs = [
	{ name: "layout-align", value: "center" },
	{ name: "layout-dir", value: "row" },
	{ name: "layout-shrink", value: "0" },
]

tree_icon_wrapper_attrs : List(UiParity.Attr)
tree_icon_wrapper_attrs = [
	{ name: "a11y-hidden", value: "true" },
	{ name: "layout-align", value: "center" },
	{ name: "layout-dir", value: "row" },
	{ name: "layout-shrink", value: "0" },
]

effective_children : Dict(U32, RawNode), Dict(U32, List(U32)), U32 -> Try(List(U32), UiParity.DecodeError)
effective_children = |nodes, children, parent_id| {
	direct : List(U32)
	direct = children.get(parent_id) ?? []
	var $stack = reverse_u32(direct)
	var $out = []
	while !$stack.is_empty() {
		cur = $stack.last() ? |_| MissingNode(0)
		$stack = $stack.drop_last(1)
		raw = nodes.get(cur) ? |_| MissingNode(cur)
		kids : List(U32)
		kids = children.get(cur) ?? []
		norm_attrs = normalize_attrs(raw.kind, raw.attrs)
		if is_transparent_carrier(raw) {
			$stack = $stack.concat(reverse_u32(kids))
		} else if is_empty_text_anchor(raw, kids) or is_zero_size_placeholder(raw, norm_attrs, kids) {
			{}
		} else {
			$out = $out.append(cur)
		}
	}
	Ok($out)
}

is_each_slot_wrapper : Str, RawNode, List(UiParity.Attr), List(U32), Dict(U32, RawNode) -> Bool
is_each_slot_wrapper = |parent_spec_kind, raw, norm_attrs, eff_kids, nodes| {
	if raw.kind != Elem("prim-box") or !raw.props.is_empty() or !raw.listeners.is_empty() or !raw.refs.is_empty() or eff_kids.len() != 1 {
		return Bool.False
	}
	child_id = match eff_kids.first() {
		Ok(id) => id
		Err(_) => return Bool.False
	}
	child_raw = match nodes.get(child_id) {
		Ok(found) => found
		Err(_) => return Bool.False
	}
	child_attrs = normalize_attrs(child_raw.kind, child_raw.attrs)
	if parent_spec_kind == "collection-viewport" {
		match (norm_attrs.len(), norm_attrs.get(0), norm_attrs.get(1), norm_attrs.get(2)) {
			(
				3,
				Ok({ name: "layout-h", value: h }),
				Ok({ name: "layout-min-w", value: mw }),
				Ok({ name: "layout-w", value: "100%" }),
			) => {
				child_spec = attr_value(child_attrs, "spec-kind") ?? ""
				child_raw.kind == Elem("prim-box")
					and (child_spec == "list-group" or child_spec == "list-row")
					and attr_value(child_attrs, "layout-h") == Ok(h)
					and attr_value(child_attrs, "layout-min-w") == Ok(mw)
					and attr_value(child_attrs, "layout-w") == Ok("100%")
			}
			_ => Bool.False
		}
	} else if parent_spec_kind == "tree-item" {
		if norm_attrs == tree_trailing_wrapper_attrs {
			Bool.True
		} else if norm_attrs == tree_icon_wrapper_attrs {
			attr_value(child_attrs, "a11y-hidden") == Ok("true")
		} else {
			Bool.False
		}
	} else {
		Bool.False
	}
}

canonicalize : Dict(U32, RawNode), Dict(U32, List(U32)), U32 -> Try(List(UiParity.NodeSummary), UiParity.DecodeError)
canonicalize = |nodes, children, root| {
	var $out = []
	root_kids = effective_children(nodes, children, root)?
	var $stack = reverse_u32(root_kids).map(|id| { id, parent: 0.U32, parent_spec_kind: "" })
	while !$stack.is_empty() {
		top = $stack.last() ? |_| MissingNode(0)
		$stack = $stack.drop_last(1)
		raw = nodes.get(top.id) ? |_| MissingNode(top.id)
		norm_attrs = normalize_attrs(raw.kind, raw.attrs)
		eff_kids = effective_children(nodes, children, top.id)?
		if is_each_slot_wrapper(top.parent_spec_kind, raw, norm_attrs, eff_kids, nodes) {
			kids = reverse_u32(eff_kids).map(|id| { id, parent: top.parent, parent_spec_kind: top.parent_spec_kind })
			$stack = $stack.concat(kids)
		} else {
			my_index = ($out.len() + 1).to_u32_wrap()
			my_spec_kind = attr_value(norm_attrs, "spec-kind") ?? ""
			$out = $out.append({
				parent: top.parent,
				kind: raw.kind,
				attrs: norm_attrs,
				props: raw.props.sort_with(compare_prop),
				listeners: raw.listeners.sort_with(compare_listener),
				refs: raw.refs,
			})
			kids = reverse_u32(eff_kids).map(|id| { id, parent: my_index, parent_spec_kind: my_spec_kind })
			$stack = $stack.concat(kids)
		}
	}
	Ok($out)
}

compare_str : Str, Str -> [Before, Same, After]
compare_str = |a, b| {
	a_bytes = a.to_utf8()
	b_bytes = b.to_utf8()
	limit = if (a_bytes.len() < b_bytes.len()) a_bytes.len() else b_bytes.len()
	var $i = 0.U64
	while $i < limit {
		ab = a_bytes.get($i) ?? 0
		bb = b_bytes.get($i) ?? 0
		if ab < bb {
			return Before
		}
		if ab > bb {
			return After
		}
		$i = $i + 1
	}
	if a_bytes.len() < b_bytes.len() {
		Before
	} else if a_bytes.len() > b_bytes.len() {
		After
	} else {
		Same
	}
}

compare_attr : UiParity.Attr, UiParity.Attr -> [Before, Same, After]
compare_attr = |a, b| match compare_str(a.name, b.name) {
	Same => compare_str(a.value, b.value)
	other => other
}

compare_prop : UiParity.Prop, UiParity.Prop -> [Before, Same, After]
compare_prop = |a, b|
	if a.prop < b.prop {
		Before
	} else if a.prop > b.prop {
		After
	} else {
		compare_str(a.value, b.value)
	}

compare_listener : UiParity.Listener, UiParity.Listener -> [Before, Same, After]
compare_listener = |a, b| match compare_str(a.event, b.event) {
	Same =>
		if a.kind < b.kind {
			Before
		} else if a.kind > b.kind {
			After
		} else if a.policies < b.policies {
			Before
		} else if a.policies > b.policies {
			After
		} else {
			Same
		}
	other => other
}

format_diff : Str, List(UiParity.NodeSummary), List(UiParity.NodeSummary) -> Str
format_diff = |name, tea, sig| {
	tea_lines = Str.join_with(tea.map(format_node), "\n  ")
	sig_lines = Str.join_with(sig.map(format_node), "\n  ")
	"${name}:\n  TEA (${tea.len().to_str()}):\n  ${tea_lines}\n  SIG (${sig.len().to_str()}):\n  ${sig_lines}"
}

format_node : UiParity.NodeSummary -> Str
format_node = |n| {
	kind_str = match n.kind {
		Elem(tag) => "<${tag}>"
		Text(txt) => "text(${Str.inspect(txt)})"
	}
	attrs_str = Str.join_with(n.attrs.map(|a| "${a.name}=${Str.inspect(a.value)}"), " ")
	props_str = Str.join_with(n.props.map(|p| "prop(${p.prop.to_str()})=${Str.inspect(p.value)}"), " ")
	listeners_str = Str.join_with(n.listeners.map(|l| "on:${l.event}/${l.kind.to_str()}/${l.policies.to_str()}"), " ")
	refs_str = if (n.refs.is_empty()) "" else "refs=${Str.inspect(n.refs)}"
	parts = Str.join_with([attrs_str, props_str, listeners_str, refs_str].drop_if(Str.is_empty), " ")
	if parts.is_empty() {
		"[p=${n.parent.to_str()}] ${kind_str}"
	} else {
		"[p=${n.parent.to_str()}] ${kind_str} ${parts}"
	}
}

# `TeaRuntime.Tap` may emit kind 0 while `Signals.on` emits kind 1 for
# unit-action events that carry no payload. Keep all typed event kinds
# (`4`, `5`, `10`, etc.) strictly compared.
is_unit_action_event : Str -> Bool
is_unit_action_event = |event| match event {
	"activate" | "submit" | "select" | "click" | "cancel" | "dismiss" | "overlay-dismiss" | "close-request" | "minimize-request" => Bool.True
	_ => Bool.False
}

# Normalize payload kind 1 -> 0 for unit-action events only.
normalize_listener_kind : Str, U8 -> U8
normalize_listener_kind = |event, raw_kind| if (raw_kind == 1 and is_unit_action_event(event)) 0 else raw_kind

# Mask only bit 6 (64), which `Signals.attr_edited` sets on edited fields.
normalize_listener_policies : U32 -> U32
normalize_listener_policies = |raw_policies| raw_policies.bitwise_and(U32.bitwise_not(64))

resolve_wire_id : Dict(U32, U32), U32 -> Try(U32, UiParity.DecodeError)
resolve_wire_id = |id_to_key, wire_id| id_to_key.get(wire_id).map_err(|_| MissingNode(wire_id))

lookup_row_hole : Dict(U32, List(RowHole)), U32, U8 -> Try(RowHole, UiParity.DecodeError)
lookup_row_hole = |row_holes, row_key, hole_idx| {
	holes = row_holes.get(row_key) ? |_| MissingNode(row_key)
	holes.get(hole_idx.to_u64()).map_err(|_| BadHoleIndex(hole_idx))
}

follow_tpl_path : Dict(U32, List(U32)), U32, List(U64) -> Try(U32, UiParity.DecodeError)
follow_tpl_path = |children, root_key, path| {
	var $cur = root_key
	for idx in path {
		kids = children.get($cur) ?? []
		next = kids.get(idx) ? |_| BadTemplatePath
		$cur = next
	}
	Ok($cur)
}

clone_tpl_node : TplNode, U32, Dict(U32, RawNode), Dict(U32, List(U32)), Dict(U32, U32) -> (U32, U32, Dict(U32, RawNode), Dict(U32, List(U32)), Dict(U32, U32))
clone_tpl_node = |tpl_node, next_key, nodes, children, parents| match tpl_node {
	TplNode.TplText(txt) => {
		key = next_key
		(key, key + 1, nodes.insert(key, { kind: Text(txt), attrs: [], props: [], listeners: [], refs: [] }), children, parents)
	}
	TplNode.TplComment => {
		key = next_key
		(key, key + 1, nodes.insert(key, { kind: Text(""), attrs: [], props: [], listeners: [], refs: [] }), children, parents)
	}
	TplNode.TplElem({ tag, attrs, children: tpl_kids }) => {
		key = next_key
		var $nk = key + 1
		var $ns = nodes.insert(key, { kind: Elem(tag), attrs, props: [], listeners: [], refs: [] })
		var $ch = children
		var $ps = parents
		var $kid_keys = List.with_capacity(tpl_kids.len())
		for child in tpl_kids {
			(ckey, nk2, ns2, ch2, ps2) = clone_tpl_node(child, $nk, $ns, $ch, $ps)
			$nk = nk2
			$ns = ns2
			$ch = ch2
			$ps = ps2.insert(ckey, key)
			$kid_keys = $kid_keys.append(ckey)
		}
		if !$kid_keys.is_empty() {
			$ch = $ch.insert(key, $kid_keys)
		}
		(key, $nk, $ns, $ch, $ps)
	}
}

parse_template : List(U8) -> Try(Template, UiParity.DecodeError)
parse_template = |bytes| {
	(after_tree, root) = parse_template_node(bytes, 0)?
	hole_count = read_u8(bytes, after_tree)?
	var $at = after_tree + 1
	var $holes = List.with_capacity(hole_count.to_u64())
	var $i = 0.U8
	while $i < hole_count {
		tag = read_u8(bytes, $at)?
		path_len = read_u8(bytes, $at + 1)?
		$at = $at + 2
		var $path = List.with_capacity(path_len.to_u64())
		var $p = 0.U8
		while $p < path_len {
			_step_kind = read_u8(bytes, $at)?
			child_idx = read_u8(bytes, $at + 1)?
			$at = $at + 2
			$path = $path.append(child_idx.to_u64())
			$p = $p + 1
		}
		(next_at, kind) = match tag {
			1 => ($at, HoleText)
			2 => {
				(a2, local) = read_expanded_name(bytes, $at)?
				(a2, HoleAttr(local))
			}
			3 => {
				_handler = read_u8(bytes, $at)?
				(after_ev, event) = read_str(bytes, $at + 1)?
				raw_kind = read_u8(bytes, after_ev)?
				raw_policies = read_u32(bytes, after_ev + 1)?
				(after_ev + 5, HoleEvent(event, raw_kind, raw_policies))
			}
			4 => ($at, HoleId)
			5 => ($at, HoleRef)
			6 => {
				prop = read_u8(bytes, $at)?
				($at + 1, HoleProp(prop))
			}
			_ => return Err(UnknownHoleKind(tag))
		}
		$at = next_at
		$holes = $holes.append({ kind, path: $path })
		$i = $i + 1
	}
	if $at != bytes.len() {
		return Err(TemplateLengthMismatch)
	}
	Ok({ root, holes: $holes })
}

parse_template_node : List(U8), U64 -> Try((U64, TplNode), UiParity.DecodeError)
parse_template_node = |bytes, at| {
	tag = read_u8(bytes, at)?
	match tag {
		1 => {
			(after_name, elem_tag) = read_expanded_name(bytes, at + 1)?
			_container = read_u8(bytes, after_name)?
			attr_count = read_u8(bytes, after_name + 1)?
			var $cur = after_name + 2
			var $attrs = List.with_capacity(attr_count.to_u64())
			var $a = 0.U8
			while $a < attr_count {
				(after_aname, local) = read_expanded_name(bytes, $cur)?
				(after_val, val) = read_str(bytes, after_aname)?
				$cur = after_val
				$attrs = set_attr($attrs, local, val)
				$a = $a + 1
			}
			child_count = read_u8(bytes, $cur)?
			$cur = $cur + 1
			var $kids = List.with_capacity(child_count.to_u64())
			var $c = 0.U8
			while $c < child_count {
				(next_cur, kid) = parse_template_node(bytes, $cur)?
				$cur = next_cur
				$kids = $kids.append(kid)
				$c = $c + 1
			}
			Ok(($cur, TplNode.TplElem({ tag: elem_tag, attrs: $attrs, children: $kids })))
		}
		2 => {
			(next_cur, txt) = read_str(bytes, at + 1)?
			Ok((next_cur, TplNode.TplText(txt)))
		}
		3 => {
			(next_cur, _data) = read_str(bytes, at + 1)?
			Ok((next_cur, TplNode.TplComment))
		}
		_ => Err(UnknownTemplateNode(tag))
	}
}

read_u8 : List(U8), U64 -> Try(U8, UiParity.DecodeError)
read_u8 = |bytes, at| bytes.get(at).map_err(|_| Truncated(at))

read_u32 : List(U8), U64 -> Try(U32, UiParity.DecodeError)
read_u32 = |bytes, at| {
	b0 = read_u8(bytes, at)?.to_u32()
	b1 = read_u8(bytes, at + 1)?.to_u32()
	b2 = read_u8(bytes, at + 2)?.to_u32()
	b3 = read_u8(bytes, at + 3)?.to_u32()
	Ok(b0 + b1.shl_wrap(8) + b2.shl_wrap(16) + b3.shl_wrap(24))
}

read_str : List(U8), U64 -> Try((U64, Str), UiParity.DecodeError)
read_str = |bytes, at| {
	len = read_u32(bytes, at)?.to_u64()
	start = at + 4
	if start > bytes.len() or len > bytes.len() - start {
		return Err(Truncated(at))
	}
	text = Str.from_utf8(bytes.sublist({ start, len })) ? |_| BadUtf8(at)
	Ok((start + len, text))
}

read_expanded_name : List(U8), U64 -> Try((U64, Str), UiParity.DecodeError)
read_expanded_name = |bytes, at| {
	ns = read_u8(bytes, at)?
	var $cur = at + 1
	if ns == 4 {
		(after_uri, _uri) = read_str(bytes, $cur)?
		$cur = after_uri
	}
	(after_prefix, _prefix) = read_str(bytes, $cur)?
	read_str(bytes, after_prefix)
}

## Decoder drops empty comment/text anchor leaves, masks only policy bit 64,
## preserves non-empty text nodes, and keeps non-64 policy bits.
expect {
	put_u32 : List(U8), U32 -> List(U8)
	put_u32 = |bytes, v|
		bytes
			.append(v.to_u8_wrap())
			.append(v.shr_zf_wrap(8).to_u8_wrap())
			.append(v.shr_zf_wrap(16).to_u8_wrap())
			.append(v.shr_zf_wrap(24).to_u8_wrap())
	put_str : List(U8), Str -> List(U8)
	put_str = |bytes, s| {
		utf8 = s.to_utf8()
		put_u32(bytes, utf8.len().to_u32_wrap()).concat(utf8)
	}
	put_name : List(U8), Str -> List(U8)
	put_name = |bytes, local| put_str(bytes.append(0).append(0).append(0).append(0).append(0), local)
	batch = [0.U8]
		.append(8)
		|> put_u32(1)
		|> put_u32(0)
		|> put_u32(0)
		|> put_name("prim-text-edit")
		.append(0)
		.append(9)
		|> put_u32(1)
		|> put_name("z")
		.append(1)
		|> put_str("last")
		.append(9)
		|> put_u32(1)
		|> put_name("a")
		.append(1)
		|> put_str("first")
		.append(11)
		|> put_u32(1)
		|> put_u32(1)
		|> put_str("input")
		.append(1)
		|> put_u32(64 + 16)
		.append(26)
		|> put_u32(2)
		|> put_u32(1)
		|> put_u32(0)
		|> put_str("ignored")
		.append(10)
		|> put_u32(3)
		|> put_u32(1)
		|> put_u32(0)
		|> put_str("")
		.append(10)
		|> put_u32(4)
		|> put_u32(1)
		|> put_u32(0)
		|> put_str("kept")
	expected : List(UiParity.NodeSummary)
	expected = [
		{
			parent: 0,
			kind: Elem("prim-text-edit"),
			attrs: [{ name: "a", value: "first" }, { name: "z", value: "last" }],
			props: [],
			listeners: [{ event: "input", kind: 1, policies: 16 }],
			refs: [],
		},
		{
			parent: 1,
			kind: Text("kept"),
			attrs: [],
			props: [],
			listeners: [],
			refs: [],
		},
	]
	UiParity.decode_mount(batch) == Ok(expected)
}

## Decoder drops empty 0x0 `<prim-box>` placeholders and default layout attrs
## on `<prim-box>`, while preserving zero-size semantic nodes and non-default
## layout attrs.
expect {
	put_u32 : List(U8), U32 -> List(U8)
	put_u32 = |bytes, v|
		bytes
			.append(v.to_u8_wrap())
			.append(v.shr_zf_wrap(8).to_u8_wrap())
			.append(v.shr_zf_wrap(16).to_u8_wrap())
			.append(v.shr_zf_wrap(24).to_u8_wrap())
	put_str : List(U8), Str -> List(U8)
	put_str = |bytes, s| {
		utf8 = s.to_utf8()
		put_u32(bytes, utf8.len().to_u32_wrap()).concat(utf8)
	}
	put_name : List(U8), Str -> List(U8)
	put_name = |bytes, local| put_str(bytes.append(0).append(0).append(0).append(0).append(0), local)
	elem = |bytes, id, parent, tag|
		(bytes.append(8) |> put_u32(id) |> put_u32(parent) |> put_u32(0) |> put_name(tag)).append(0)
	attr = |bytes, id, name, val|
		(bytes.append(9) |> put_u32(id) |> put_name(name)).append(1) |> put_str(val)

	# Root <prim-box> with default layout attrs + non-default layout-dir="row",
	# one pure 0x0 placeholder child (dropped), and one 0x0 announce child (kept).
	batch = [0.U8]
		|> elem(1, 0, "prim-box")
		|> attr(1, "layout-dir", "row")
		|> attr(1, "layout-align", "stretch")
		|> attr(1, "layout-justify", "start")
		|> elem(2, 1, "prim-box")
		|> attr(2, "layout-h", "0")
		|> attr(2, "layout-w", "0")
		|> elem(3, 1, "prim-box")
		|> attr(3, "layout-h", "0")
		|> attr(3, "layout-w", "0")
		|> attr(3, "spec-kind", "announce")

	expected : List(UiParity.NodeSummary)
	expected = [
		{
			parent: 0,
			kind: Elem("prim-box"),
			attrs: [{ name: "layout-dir", value: "row" }],
			props: [],
			listeners: [],
			refs: [],
		},
		{
			parent: 1,
			kind: Elem("prim-box"),
			attrs: [
				{ name: "layout-h", value: "0" },
				{ name: "layout-w", value: "0" },
				{ name: "spec-kind", value: "announce" },
			],
			props: [],
			listeners: [],
			refs: [],
		},
	]
	UiParity.decode_mount(batch) == Ok(expected)
}

## Negative parity checks: real attribute, listener, prop, tag, and wrapper
## mismatches are never masked by normalizations.
expect {
	put_u32 : List(U8), U32 -> List(U8)
	put_u32 = |bytes, v|
		bytes
			.append(v.to_u8_wrap())
			.append(v.shr_zf_wrap(8).to_u8_wrap())
			.append(v.shr_zf_wrap(16).to_u8_wrap())
			.append(v.shr_zf_wrap(24).to_u8_wrap())
	put_str : List(U8), Str -> List(U8)
	put_str = |bytes, s| {
		utf8 = s.to_utf8()
		put_u32(bytes, utf8.len().to_u32_wrap()).concat(utf8)
	}
	put_name : List(U8), Str -> List(U8)
	put_name = |bytes, local| put_str(bytes.append(0).append(0).append(0).append(0).append(0), local)
	elem = |bytes, id, parent, tag|
		(bytes.append(8) |> put_u32(id) |> put_u32(parent) |> put_u32(0) |> put_name(tag)).append(0)
	attr = |bytes, id, name, val|
		(bytes.append(9) |> put_u32(id) |> put_name(name)).append(1) |> put_str(val)
	text = |bytes, id, parent, s|
		bytes.append(10) |> put_u32(id) |> put_u32(parent) |> put_u32(0) |> put_str(s)
	listen = |bytes, id, event, kind, policies|
		(bytes.append(11) |> put_u32(id) |> put_u32(1) |> put_str(event)).append(kind) |> put_u32(policies)
	prop = |bytes, id, p, val|
		(bytes.append(21) |> put_u32(id)).append(p) |> put_str(val)

	# 1. Attribute mismatch: non-default layout-dir="row" vs default "column", and distinct fill tokens.
	attr_row = [0.U8] |> elem(1, 0, "prim-box") |> attr(1, "layout-dir", "row")
	attr_col = [0.U8] |> elem(1, 0, "prim-box") |> attr(1, "layout-dir", "column")
	fill_a = [0.U8] |> elem(1, 0, "prim-box") |> attr(1, "fill", "@accent.default")
	fill_b = [0.U8] |> elem(1, 0, "prim-box") |> attr(1, "fill", "@control.default")
	# Default layout attrs are NOT stripped on non-prim-box elements.
	text_with_dir = [0.U8] |> elem(1, 0, "prim-text") |> attr(1, "layout-dir", "column")
	text_plain = [0.U8] |> elem(1, 0, "prim-text")

	# 2. Tag mismatch: prim-box vs prim-scroll.
	tag_box = [0.U8] |> elem(1, 0, "prim-box")
	tag_scroll = [0.U8] |> elem(1, 0, "prim-scroll")

	# 3. Prop mismatch: distinct prop values on same element.
	prop_a = [0.U8] |> elem(1, 0, "prim-text-edit") |> prop(1, 1, "alpha")
	prop_b = [0.U8] |> elem(1, 0, "prim-text-edit") |> prop(1, 1, "beta")

	# 4. Listener mismatch: different event, different typed payload kind, different policy bit.
	ev_click = [0.U8] |> elem(1, 0, "prim-box") |> listen(1, "click", 0, 0)
	ev_activate = [0.U8] |> elem(1, 0, "prim-box") |> listen(1, "activate", 0, 0)
	kind_0 = [0.U8] |> elem(1, 0, "prim-box") |> listen(1, "click", 0, 0)
	kind_10 = [0.U8] |> elem(1, 0, "prim-box") |> listen(1, "click", 10, 0)
	input_k1 = [0.U8] |> elem(1, 0, "prim-text-edit") |> listen(1, "input", 1, 0)
	input_k0 = [0.U8] |> elem(1, 0, "prim-text-edit") |> listen(1, "input", 0, 0)
	pol_0 = [0.U8] |> elem(1, 0, "prim-box") |> listen(1, "click", 0, 0)
	pol_16 = [0.U8] |> elem(1, 0, "prim-box") |> listen(1, "click", 0, 16)

	# 5. 0x0 box with a child is NOT dropped as a placeholder.
	zero_with_child = [0.U8]
		|> elem(1, 0, "prim-box")
		|> attr(1, "layout-h", "0")
		|> attr(1, "layout-w", "0")
		|> text(2, 1, "hi")
	bare_text = [0.U8] |> text(1, 0, "hi")

	# 6. Row wrapper box outside `spec-kind="tree-item"` is NOT unwrapped.
	unscoped_wrap = [0.U8]
		|> elem(1, 0, "prim-box")
		|> attr(1, "layout-align", "center")
		|> attr(1, "layout-dir", "row")
		|> attr(1, "layout-shrink", "0")
		|> elem(2, 1, "prim-text")
		|> text(3, 2, "x")
	bare_prim_text = [0.U8] |> elem(1, 0, "prim-text") |> text(2, 1, "x")

	UiParity.decode_mount(attr_row) != UiParity.decode_mount(attr_col)
		and UiParity.decode_mount(fill_a) != UiParity.decode_mount(fill_b)
		and UiParity.decode_mount(text_with_dir) != UiParity.decode_mount(text_plain)
		and UiParity.decode_mount(tag_box) != UiParity.decode_mount(tag_scroll)
		and UiParity.decode_mount(prop_a) != UiParity.decode_mount(prop_b)
		and UiParity.decode_mount(ev_click) != UiParity.decode_mount(ev_activate)
		and UiParity.decode_mount(kind_0) != UiParity.decode_mount(kind_10)
		and UiParity.decode_mount(input_k1) != UiParity.decode_mount(input_k0)
		and UiParity.decode_mount(pol_0) != UiParity.decode_mount(pol_16)
		and UiParity.decode_mount(zero_with_child) != UiParity.decode_mount(bare_text)
		and UiParity.decode_mount(unscoped_wrap) != UiParity.decode_mount(bare_prim_text)
}

## Decoder expands TEMPLATE + INST + HATTR into canonical nodes matching host/src/wire.rs.
expect {
	put_u32 : List(U8), U32 -> List(U8)
	put_u32 = |bytes, v|
		bytes
			.append(v.to_u8_wrap())
			.append(v.shr_zf_wrap(8).to_u8_wrap())
			.append(v.shr_zf_wrap(16).to_u8_wrap())
			.append(v.shr_zf_wrap(24).to_u8_wrap())
	put_str : List(U8), Str -> List(U8)
	put_str = |bytes, s| {
		utf8 = s.to_utf8()
		put_u32(bytes, utf8.len().to_u32_wrap()).concat(utf8)
	}
	put_name : List(U8), Str -> List(U8)
	put_name = |bytes, local| put_str(bytes.append(0).append(0).append(0).append(0).append(0), local)
	# Template: <ui-choice> with 2 attr holes: "key" and "label" at root path []
	tpl_payload = [1.U8]
		|> put_name("ui-choice")
		.append(0) # container
		.append(0) # 0 static attrs
		.append(0) # 0 children
		.append(2) # 2 holes
		.append(2) # HoleAttr
		.append(0) # path len 0
		|> put_name("key")
		.append(2) # HoleAttr
		.append(0) # path len 0
		|> put_name("label")
	batch = [0.U8]
		.append(7) # TEMPLATE
		|> put_u32(1)
		|> put_u32(tpl_payload.len().to_u32_wrap())
		.concat(tpl_payload)
		.append(1) # INST
		|> put_u32(10)
		|> put_u32(0)
		|> put_u32(0)
		|> put_u32(1)
		.append(1)
		|> put_str("a")
		.append(1)
		|> put_str("Alpha")
	UiParity.decode_mount(batch)
		== Ok([
			{
				parent: 0,
				kind: Elem("ui-choice"),
				attrs: [{ name: "key", value: "a" }, { name: "label", value: "Alpha" }],
				props: [],
				listeners: [],
				refs: [],
			},
		])
}

## Decoder rejects truncated batches and unknown opcodes instead of crashing.
expect {
	UiParity.decode_mount([0, 9, 1, 0]) == Err(Truncated(4))
		and UiParity.decode_mount([0, 99]) == Err(UnknownOpcode(99))
		and UiParity.decode_mount([2]) == Err(BadBatchFlags(2))
}

## Every shared builder in `TeaUi.roc` and `SignalsUi.roc` has at least two parity cases.
expect {
	UiParity.missing(UiParity.cases) == []
		and UiParity.single_case(UiParity.cases) == []
}

## Every shared builder mounts identically in `TeaUi` and `SignalsUi`.
expect {
	diffs = UiParity.mismatches(UiParity.cases)
	diffs == []
}
