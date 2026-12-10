import AdvancedOverlay
import AdvancedPrimitives
import AdvancedTokens
import Engine
import Geometry
import Layout as LayoutMod
import Wire as WireMod

## Low-level extensibility seam for custom DirectComposition controls, overlays,
## geometry observations, and handwritten worker codecs.
##
## **When to use:** Authoring reusable custom controls, overlays, layout observers,
## or custom worker wire codecs that go beyond `Ui` and `Canvas`.
## **Where to start:** Compose scene trees with `Advanced.Primitives.box` and
## `Advanced.Tokens.Token`, or present popups with `Advanced.Overlay.flyout`.
Advanced := [].{

	## Zero-waste DirectComposition scene primitives, canvas layers, and custom a11y attributes.
	Primitives : AdvancedPrimitives

	## Host-resolved Fluent 2 semantic `@token` unions, colors, data-viz palettes, and transitions.
	Tokens : AdvancedTokens

	## Borderless DirectComposition Fluent 2 overlay presenters (`menu_surface`, `flyout`, `tooltip`, `dialog`).
	Overlay : AdvancedOverlay

	## Geometry observation payloads (`Scroll`, `Size`, `Seen`) emitted by `Engine.on_scroll`, `Engine.on_size`, and `Engine.on_seen`.
	Layout : LayoutMod

	## Custom worker wire-codec protocol (`Sendable`, `Format`, `Enc`, `State`, `Bytes`).
	Wire : WireMod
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
					items : List(AdvancedOverlay.MenuItem(_))
					items = [
						MenuAction({ key: "save", label: Engine.const("Save"), on_select: on_dismiss, icon: IconGlyph(Save) }),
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
									world: Engine.const(Geometry.WorldRect.{ x: 0.0, y: 0.0, w: 10.0, h: 10.0 }),
									a11y: Described({ role: Role(GraphicsDocument), name: "Diagram" }),
									viewport: Engine.const(AdvancedPrimitives.viewport_rest),
								},
								[
									AdvancedPrimitives.layer({
										key: "shapes",
										kind: Shapes(Engine.const(InlineGeometry(geom))),
										fill: Same(Engine.const(Color(AdvancedTokens.data_viz_hue(AdvancedTokens.data_viz_palette(Light), 0)))),
									}),
								],
							),
							AdvancedOverlay.tooltip(
								{ text: Engine.const("Helpful tip") },
								AdvancedPrimitives.text_literal("Hover target", {}),
							),
							AdvancedOverlay.flyout(
								{ open: open_sig, on_dismiss, label: Engine.const("Details") },
								AdvancedPrimitives.text_literal("Flyout body", {}),
							),
							AdvancedOverlay.menu_surface(
								{ reference: "adv-menu", open: open_sig, on_dismiss, label: Engine.const("Actions") },
								items,
							),
							AdvancedOverlay.dialog(
								{ title: Engine.const("Confirm"), open: open_sig, on_close_request: on_dismiss },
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
