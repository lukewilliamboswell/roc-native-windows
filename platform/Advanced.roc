import AdvancedOverlay
import AdvancedPrimitives
import AdvancedTokens
import Geometry
import Layout as LayoutMod
import Program
import Signals
import Wire as WireMod

## Build custom controls and define how workers exchange data.
##
## **When to use:** You need to draw a control, track its size or position,
## or describe how a custom type crosses a worker boundary.
## **Where to start:** Compose a control with `Advanced.Primitives.box` and
## theme tokens from `Advanced.Tokens`. Use `Advanced.Overlay.flyout` for a popup.
Advanced := [].{

	## Draw a control with scene primitives and canvas layers, and set its accessibility attributes.
	Primitives : AdvancedPrimitives

	## Use theme tokens for colors, chart palettes and transitions.
	Tokens : AdvancedTokens

	## Show a menu, flyout, tooltip or dialog over the window.
	Overlay : AdvancedOverlay

	## Read scroll, size and visibility changes from `Signals.on_scroll`, `Signals.on_size` and `Signals.on_seen`.
	Layout : LayoutMod

	## Define a worker codec for a custom type or send a block of bytes with `Bytes`.
	Wire : WireMod
}

## All Advanced primitive, canvas, and host-tokenized overlay builders compose and mount cleanly in one program.
expect {
	geom = Geometry.build([{ id: 1, path: [MoveTo(0.0, 0.0), LineTo(10.0, 0.0), LineTo(10.0, 10.0), Close] }]) ?? Geometry.empty
	mounted = Program.mounts(
		Signals.program(
			|| Signals.state(
				{ text: "query", open: Bool.False },
				|local| {
					text_sig = local.signal().map(|s| s.text)
					open_sig = local.signal().map(|s| s.open)
					on_input = local.set_value(|s, v| { ..s, text: v })
					on_click = local.set_value(|s, _| { ..s, open: !s.open })
					on_dismiss = local.set_value(|s, _| { ..s, open: Bool.False })
					on_scroll = local.set_value(|s, _| s)
					items : List(AdvancedOverlay.MenuItem(_))
					items = [
						MenuAction({ key: "save", label: Signals.const("Save"), on_select: on_dismiss, icon: IconGlyph(Save) }),
						MenuSeparator,
					]
					AdvancedPrimitives.scroll(
						{ axis: Y, on_scroll: Handle(on_scroll) },
						[
							AdvancedPrimitives.interactive_box(
								{
									a11y: Described({ role: Role(Button), name: "Toggle" }),
									paint: {
										fill: Token(ControlDefault),
										states: { hover_fill: Token(ControlSecondary) },
									},
									input: { focusable: Focusable, on_click: OnClick(on_click) },
								},
								[AdvancedPrimitives.text(text_sig, { style: { style: BodyStrong, color: Tone(Primary) } })],
							),
							AdvancedPrimitives.shape({
								a11y: Decorative,
								shape: { kind: Circle, fill: Token(AccentDefault), stroke: Token(StrokeControlDefault), stroke_width: 1.0 },
								layout: { w: Px(16.0), h: Px(16.0) },
							}),
							AdvancedPrimitives.image({
								a11y: Described({ role: Role(Image), name: "Preview" }),
								source: Asset("asset-ref:preview.png"),
								fit: Cover,
								layout: { w: Px(64.0), h: Px(64.0) },
							}),
							AdvancedPrimitives.text_edit({
								value: text_sig,
								on_input,
								a11y: Described({ role: Role(TextInput), name: "Search" }),
								placeholder: "Filter...",
								lines: SingleLine,
								editability: Editable,
							}),
							AdvancedPrimitives.canvas(
								{
									world: Signals.const(Geometry.WorldRect.{ x: 0.0, y: 0.0, w: 10.0, h: 10.0 }),
									a11y: Described({ role: Role(GraphicsDocument), name: "Diagram" }),
									viewport: Signals.const(AdvancedPrimitives.viewport_rest),
								},
								[
									AdvancedPrimitives.layer({
										key: "shapes",
										kind: Shapes(Signals.const(InlineGeometry(geom))),
										fill: Same(Signals.const(Color(AdvancedTokens.data_viz_hue(AdvancedTokens.data_viz_palette(Light), 0)))),
									}),
								],
							),
							AdvancedOverlay.tooltip(
								{ text: Signals.const("Helpful tip") },
								AdvancedPrimitives.text_literal("Hover target", {}),
							),
							AdvancedOverlay.flyout(
								{ open: open_sig, on_dismiss, label: Signals.const("Details") },
								AdvancedPrimitives.text_literal("Flyout body", {}),
							),
							AdvancedOverlay.menu_surface(
								{ reference: "adv-menu", open: open_sig, on_dismiss, label: Signals.const("Actions") },
								items,
							),
							AdvancedOverlay.dialog(
								{ title: Signals.const("Confirm"), open: open_sig, on_close_request: on_dismiss },
								AdvancedPrimitives.empty(),
							),
						],
					)
				},
			),
		),
	)
	mounted > 0
}
