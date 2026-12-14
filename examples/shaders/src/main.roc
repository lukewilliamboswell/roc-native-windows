app [grants, main] {
	logic: "../logic/main.roc",
	pf: platform "../../../platform/main.roc",
}

import logic.Studio
import pf.Engine exposing [Elem]
import pf.Format
import pf.Grants
import pf.Ui

grants = Grants.use([Grants.direct3d])

main : Engine.Program(_)
main = Engine.program_store({}, |_| store, |_| view())

store = Engine.store(
	ShaderStudio,
	{
		gallery: Engine.cell("field"),
		paused: Engine.cell(Bool.False),
		reduced: Engine.cell(Bool.False),
		pointer: Engine.cell(Bool.True),
		pacing: Engine.cell(DisplaySync),
		stats: Engine.cell(measuring),
		speed: Engine.cell(50.I32),
		gloss: Engine.cell(45.I32),
		hue: Engine.cell(58.I32),
	}.Engine.Cells,
)

cells = store.cells()

measuring = "Measuring…"

pacing_options : List(Studio.Pacing)
pacing_options = [DisplaySync, Cap(30), Cap(60), Uncapped]

pacing_button : Studio.Pacing -> Elem(Engine.StoreRoot(_))
pacing_button = |option| {
	pacing = cells.pacing.signal()
	Ui.button(
		Engine.const(Studio.pacing_label(option)),
		{
			icon: pacing.map(|current| if (option == current) IconGlyph(Check) else NoIcon),
			tooltip: Engine.const(Studio.pacing_hint(option)),
			on_press: Engine.handle_by(pacing, |current, _| if (option == current) [] else [cells.pacing.set(option), cells.stats.set(measuring)]),
		},
	)
}

sample_label : Ui.ShaderStats -> Str
sample_label = |sample| {
	fps = Format.number(sample.frames_per_sec.to_f64(), { max_decimals: 1 })
	interval = Format.number(sample.frame_duration_ms.to_f64(), { max_decimals: 2 })
	"Render rate: ${fps} fps · ${interval} ms/frame"
}

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	gallery = cells.gallery.signal()
	paused = cells.paused.signal()
	pacing = cells.pacing.signal()
	reduced = cells.reduced.signal()
	playback = { gallery, paused, reduced }.Engine.Signal.map(Studio.playback)
	blocked = { gallery, reduced }.Engine.Signal.map(Studio.reduced_pause)
	meter = { playback, blocked, stats: cells.stats.signal() }.Engine.Signal.map(
		|state| if (state.blocked) "Reduced motion" else if (state.playback == Paused) "Paused" else state.stats,
	)
	Ui.window(
		{
			startup: { size: Size({ width: 1000, height: 660 }), position: Centered },
			min_size: Engine.const(Constrained({ width: Dip(560), height: Dip(450) })),
			appearance: Engine.const({ backdrop: Mica }),
			on_system_facts: Handle(
				Engine.handle_by(
					{ gallery, reduced }.Engine.Signal,
					|before, facts| {
						if (before.reduced == facts.reduced_motion) return []
						changed = cells.reduced.set(facts.reduced_motion)
						if (before.gallery == "mesh") [changed, cells.stats.set(measuring)] else [changed]
					},
				),
			),
		},
		Ui.scroll_view(
			{},
			Ui.vstack(
				{ padding: 24, spacing: 12, align: Stretch },
				[
					Ui.hstack(
						{ spacing: 8, align: Center, justify: SpaceBetween, stack_below: 650 },
						[
							Ui.hstack(
								{ spacing: 12, align: Center },
								[
									Ui.text_with("Shader Studio", { style: Title }),
									Ui.panel(
										{ padding: 6, radius: 12, surface: Elevated },
										Ui.text_with(pacing.map(|value| "Pacing: ${Studio.pacing_label(value)}"), { style: Caption, tone: AccentText }),
									),
								],
							),
							Ui.panel({ padding: 8, radius: 8, surface: Elevated }, Ui.text_with(meter, { style: BodyStrong, numerals: Tabular })),
						],
					),
					Ui.tabs(
						{
							label: "Gallery",
							selected: gallery,
							style: Segmented,
							on_select: Engine.handle_by(gallery, |current, id| if (current == id) [] else [cells.gallery.set(id), cells.stats.set(measuring)]),
						},
						[
							Ui.tab_with("field", "Cursor Field", {}),
							Ui.tab_with("torus", "Raymarched SDF", {}),
							Ui.tab_with("ripple", "Ripple Waves", {}),
							Ui.tab_with("mesh", "Ambient Mesh", {}),
						],
						Engine.switch(
							gallery,
							["field", "torus", "ripple", "mesh"],
							|asset|
								Engine.switch(
									pacing,
									pacing_options,
									|mode|
										Engine.switch(
											cells.pointer.signal(),
											[Bool.True, Bool.False],
											|pointer|
												Ui.shader_view({
													description: Described({ label: "Shader preview" }),
													shader: Ui.asset(asset),
													width: Fill,
													height: 290,
													clock: Animated({
														playback,
														max_fps: mode,
													}),
													pointer_uniforms: if (pointer) Enabled else Disabled,
													parameters: { speed: cells.speed.signal(), hue: cells.hue.signal(), gloss: cells.gloss.signal() }.Engine.Signal.map(Studio.uniforms).map(
														|v| [
															{ name: "speed", value: v.speed },
															{ name: "hue", value: v.hue },
															{ name: "gloss", value: v.gloss },
														],
													),
													on_stats: Handle(Engine.handle_by({ playback, pacing }.Engine.Signal, |now, sample|
														if (now.playback == Running and now.pacing == mode) [cells.stats.set(sample_label(sample))] else [])),
												}),
										),
								),
						),
					),
					Ui.hstack(
						{ spacing: 12, align: Center, justify: SpaceBetween, stack_below: 680 },
						[
							Ui.hstack(
								{ spacing: 14, align: Center },
								[
									Ui.button(
										playback.map(|state| if (state == Paused) "Play" else "Pause"),
										{
											emphasis: Accent,
											enabled: blocked.map(|off| !off),
											on_press: Engine.handle(|_| [cells.paused.update(|old| !old), cells.stats.set(measuring)]),
										},
									),
									Ui.toggle_switch("Pointer", { checked: cells.pointer.signal(), on_change: Engine.handle(|active| [cells.pointer.set(active), cells.stats.set(measuring)]) }),
								],
							),
							Ui.hstack({ spacing: 6, align: Center }, pacing_options.map(pacing_button)),
						],
					),
					Ui.text_with(pacing.map(Studio.pacing_hint), { tone: SecondaryText }),
					Ui.panel(
						{ padding: 14, radius: 8, surface: Elevated, width: Fill },
						Ui.vstack(
							{ spacing: 8, align: Stretch },
							[
								Ui.text(
									gallery.map(
										|id| match id {
											"torus" => "Adjust the speed of the morph and the gloss of the surface."
											"mesh" => "This gradient pauses when Windows animation effects are off."
											"ripple" => "Hold the mouse button to tighten the rings."
											_ => "Move the pointer through the field. Press to draw nearby lights together."
										},
									),
								),
								Ui.hstack(
									{ spacing: 24 },
									[
										Ui.flex(1, Ui.slider(cells.speed.signal(), { label: "Speed", on_change: Engine.handle(|v| [cells.speed.set(v)]) })),
										Ui.flex(1, Ui.slider(cells.gloss.signal(), { label: "Gloss", on_change: Engine.handle(|v| [cells.gloss.set(v)]) })),
										Ui.flex(1, Ui.slider(cells.hue.signal(), { label: "Hue", on_change: Engine.handle(|v| [cells.hue.set(v)]) })),
									],
								),
							],
						),
					),
				],
			),
		),
	)
}

expect sample_label({ frames_per_sec: 1250, frame_duration_ms: 0.8 }) == "Render rate: 1,250 fps · 0.8 ms/frame"
