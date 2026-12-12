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
		cap: Engine.cell("display"),
		stats: Engine.cell("Measuring"),
		speed: Engine.cell(50.I32),
		gloss: Engine.cell(45.I32),
		hue: Engine.cell(58.I32),
	}.Engine.Cells,
)

cells = store.cells()

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	gallery = cells.gallery.signal()
	paused = cells.paused.signal()
	playback = { gallery, paused, reduced: cells.reduced.signal() }.Engine.Signal.map(Studio.playback)
	Ui.window(
		{
			startup: { size: Size({ width: 1000, height: 756 }), position: Centered },
			min_size: Engine.const(Constrained({ width: Dip(790), height: Dip(710) })),
			appearance: Engine.const({ backdrop: Mica }),
			on_system_facts: Handle(Engine.handle(|facts| [cells.reduced.set(facts.reduced_motion)])),
		},
		Ui.vstack(
			{ padding: 24, spacing: 16 },
			[
				Ui.hstack(
					{ spacing: 16, align: Center },
					[
						Ui.text_with("Shader Studio", { style: Title }),
						Ui.panel({ padding: 6, radius: 12, surface: Elevated }, Ui.text_with({ playback, stats: cells.stats.signal() }.Engine.Signal.map(|v| if (v.playback == Paused) "Paused" else v.stats), { style: Caption, numerals: Tabular })),
					],
				),
				Ui.tabs(
					{
						label: "Gallery",
						selected: gallery,
						style: Segmented,
						on_select: Engine.handle(|id| [cells.gallery.set(id), cells.stats.set("Measuring")]),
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
								cells.cap.signal(),
								["display", "30", "60"],
								|cap|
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
													max_fps: match cap {
														"30" => Cap(30)
														"60" => Cap(60)
														_ => DisplaySync
													},
												}),
												pointer_uniforms: if (pointer) Enabled else Disabled,
												parameters: { speed: cells.speed.signal(), hue: cells.hue.signal(), gloss: cells.gloss.signal() }.Engine.Signal.map(Studio.uniforms).map(
													|v| [
														{ name: "speed", value: v.speed },
														{ name: "hue", value: v.hue },
														{ name: "gloss", value: v.gloss },
													],
												),
												on_stats: Handle(Engine.handle(|sample| [cells.stats.set("${Format.number(sample.frames_per_sec.to_f64(), { max_decimals: 1 })} fps · ${Format.number(sample.frame_duration_ms.to_f64(), { max_decimals: 1 })} ms")])),
											}),
									),
							),
					),
				),
				Ui.hstack(
					{ spacing: 12, align: Center },
					[
						Ui.button(paused.map(|stopped| if (stopped) "Play" else "Pause"), { emphasis: Accent, on_press: Engine.handle(|_| [cells.paused.update(|old| !old)]) }),
						Ui.toggle_switch("Pointer", { checked: cells.pointer.signal(), on_change: Engine.handle(|active| [cells.pointer.set(active)]) }),
						Ui.text("Frame cap"),
						Ui.button("Display sync", { on_press: Engine.handle(|_| [cells.cap.set("display")]) }),
						Ui.button("30 fps", { on_press: Engine.handle(|_| [cells.cap.set("30")]) }),
						Ui.button("60 fps", { on_press: Engine.handle(|_| [cells.cap.set("60")]) }),
					],
				),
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
				Ui.slider(cells.speed.signal(), { label: "Speed", on_change: Engine.handle(|v| [cells.speed.set(v)]) }),
				Ui.slider(cells.gloss.signal(), { label: "Gloss", on_change: Engine.handle(|v| [cells.gloss.set(v)]) }),
				Ui.slider(cells.hue.signal(), { label: "Hue", on_change: Engine.handle(|v| [cells.hue.set(v)]) }),
			],
		),
	)
}
