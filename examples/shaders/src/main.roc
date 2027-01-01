app [grants, main] {
	logic: "../logic/main.roc",
	pf: platform "../../../platform/main.roc",
}

import logic.Studio
import pf.Format
import pf.Grants
import pf.SystemFacts
import pf.Tea
import pf.TeaUi as Ui

grants : Grants.Config
grants = Grants.use([Grants.direct3d])

Model : {
	gallery : Str,
	paused : Bool,
	reduced : Bool,
	pointer : Bool,
	pacing : Studio.Pacing,
	stats : Str,
	speed : I32,
	gloss : I32,
	hue : I32,
}

Msg : [
	SelectGallery(Str),
	SelectPacing(Studio.Pacing),
	TogglePaused,
	SetPointer(Bool),
	SetSpeed(I32),
	SetGloss(I32),
	SetHue(I32),
	FactsChanged(SystemFacts),
	GotStats(Studio.Pacing, Ui.ShaderStats),
]

main : Tea.Program(Model, Msg)
main = Tea.program({ init, update, view })

measuring : Str
measuring = "Measuring…"

init : () -> (Model, Tea.Cmd(Msg))
init = || (
	{
		gallery: "field",
		paused: Bool.False,
		reduced: Bool.False,
		pointer: Bool.True,
		pacing: DisplaySync,
		stats: measuring,
		speed: 50,
		gloss: 45,
		hue: 58,
	},
	Tea.none(),
)

update : Model, Msg -> (Model, Tea.Cmd(Msg))
update = |model, msg| {
	next = match msg {
		SelectGallery(id) => if (model.gallery == id) model else { ..model, gallery: id, stats: measuring }
		SelectPacing(option) => if (model.pacing == option) model else { ..model, pacing: option, stats: measuring }
		TogglePaused => { ..model, paused: !model.paused, stats: measuring }
		SetPointer(active) => { ..model, pointer: active, stats: measuring }
		SetSpeed(v) => { ..model, speed: v }
		SetGloss(v) => { ..model, gloss: v }
		SetHue(v) => { ..model, hue: v }
		FactsChanged(facts) =>
			if model.reduced == facts.reduced_motion {
				model
			} else if model.gallery == "mesh" {
				{ ..model, reduced: facts.reduced_motion, stats: measuring }
			} else {
				{ ..model, reduced: facts.reduced_motion }
			}
		GotStats(mode, sample) => {
			playback = Studio.playback({ gallery: model.gallery, paused: model.paused, reduced: model.reduced })
			if playback == Running and model.pacing == mode {
				{ ..model, stats: sample_label(sample) }
			} else {
				model
			}
		}
	}
	(next, Tea.none())
}

pacing_options : List(Studio.Pacing)
pacing_options = [DisplaySync, Cap(30), Cap(60), Uncapped]

pacing_button : Studio.Pacing, Studio.Pacing -> Ui.View(Msg)
pacing_button = |current, option| Ui.button(
	Studio.pacing_label(option),
	{
		emphasis: if (option == current) Accent else Standard,
		icon: if (option == current) IconGlyph(Check) else NoIcon,
		tooltip: Studio.pacing_hint(option),
		on_press: Handled(|_| SelectPacing(option)),
	},
)

sample_label : Ui.ShaderStats -> Str
sample_label = |sample| {
	fps = Format.number(sample.frames_per_sec.to_f64(), { max_decimals: 1 })
	interval = Format.number(sample.frame_duration_ms.to_f64(), { max_decimals: 2 })
	"Render rate: ${fps} fps · ${interval} ms/frame"
}

view : Model -> Ui.View(Msg)
view = |model| {
	playback = Studio.playback({ gallery: model.gallery, paused: model.paused, reduced: model.reduced })
	blocked = Studio.reduced_pause({ gallery: model.gallery, reduced: model.reduced })
	meter = if (blocked) "Reduced motion" else if (playback == Paused) "Paused" else model.stats
	uniforms = Studio.uniforms({ speed: model.speed, hue: model.hue, gloss: model.gloss })
	preview_key = "${model.gallery}:${Studio.pacing_label(model.pacing)}:${if (model.pointer) "p" else "n"}"
	preview = Tea.keyed(
		preview_key,
		Ui.shader_view({
			description: Described({ label: "Shader preview" }),
			shader: Ui.asset(model.gallery),
			width: Fill,
			height: 290,
			clock: Animated({
				playback,
				max_fps: model.pacing,
			}),
			pointer_uniforms: if (model.pointer) Enabled else Disabled,
			parameters: [
				{ name: "speed", value: uniforms.speed },
				{ name: "hue", value: uniforms.hue },
				{ name: "gloss", value: uniforms.gloss },
			],
			on_stats: Handle(|sample| GotStats(model.pacing, sample)),
		}),
	)
	hint_text = match model.gallery {
		"torus" => "Adjust the speed of the morph and the gloss of the surface."
		"mesh" => "This gradient pauses when Windows animation effects are off."
		"ripple" => "Hold the mouse button to tighten the rings."
		_ => "Move the pointer through the field. Press to draw nearby lights together."
	}
	Ui.window(
		{
			startup: { size: Size({ width: 1000, height: 660 }), position: Centered },
			min_size: Constrained({ width: Dip(560), height: Dip(450) }),
			appearance: { backdrop: Mica },
			on_system_facts: Handle(|facts| FactsChanged(facts)),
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
									Ui.test_id("pacing-badge", Ui.badge("Pacing: ${Studio.pacing_label(model.pacing)}", { tone: Accent })),
								],
							),
							Ui.panel({ padding: 8, radius: 8, surface: Elevated, border: Subtle }, Ui.text_with(meter, { style: BodyStrong, numerals: Tabular })),
						],
					),
					Ui.tabs(
						{
							label: "Gallery",
							selected: model.gallery,
							style: Segmented,
							on_select: Handled(|id| SelectGallery(id)),
						},
						[
							Ui.tab_with("field", "Cursor Field", {}),
							Ui.tab_with("torus", "Raymarched SDF", {}),
							Ui.tab_with("ripple", "Ripple Waves", {}),
							Ui.tab_with("mesh", "Ambient Mesh", {}),
						],
						preview,
					),
					Ui.hstack(
						{ spacing: 12, align: Center, justify: SpaceBetween, stack_below: 680 },
						[
							Ui.hstack(
								{ spacing: 14, align: Center },
								[
									Ui.button(
										if (playback == Paused) "Play" else "Pause",
										{
											emphasis: Accent,
											enabled: !blocked,
											on_press: Handled(|_| TogglePaused),
										},
									),
									Ui.toggle_switch("Pointer", { checked: model.pointer, on_change: Handled(|active| SetPointer(active)) }),
								],
							),
							Ui.hstack({ spacing: 6, align: Center }, pacing_options.map(|opt| pacing_button(model.pacing, opt))),
						],
					),
					Ui.text_with(Studio.pacing_hint(model.pacing), { tone: SecondaryText }),
					Ui.panel(
						{ padding: 14, radius: 8, surface: Elevated, border: Subtle, width: Fill },
						Ui.vstack(
							{ spacing: 8, align: Stretch },
							[
								Ui.text(hint_text),
								Ui.hstack(
									{ spacing: 24 },
									[
										Ui.flex(1, Ui.slider(model.speed, { label: "Speed", on_change: Handled(|v| SetSpeed(v)) })),
										Ui.flex(1, Ui.slider(model.gloss, { label: "Gloss", on_change: Handled(|v| SetGloss(v)) })),
										Ui.flex(1, Ui.slider(model.hue, { label: "Hue", on_change: Handled(|v| SetHue(v)) })),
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
