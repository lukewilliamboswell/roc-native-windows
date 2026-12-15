## Playback decisions and uniform scales used by the studio controls.
Studio := [].{
	Playback : [Running, Paused]

	Pacing : [DisplaySync, Cap(U32), Uncapped]

	pacing_label : Pacing -> Str
	pacing_label = |mode| match mode {
		DisplaySync => "Display sync"
		Cap(fps) => "${fps.to_str()} fps"
		Uncapped => "Uncapped"
	}

	pacing_hint : Pacing -> Str
	pacing_hint = |mode| match mode {
		DisplaySync => "Wait for display refresh. The meter shows how often the shader renders a frame."
		Cap(fps) => "Limit rendering to ${fps.to_str()} fps. A demanding shader can run below that limit."
		Uncapped => "The meter includes frames the display skips. Uncapped rendering can use more GPU power."
	}

	reduced_pause : { gallery : Str, reduced : Bool } -> Bool
	reduced_pause = |state| state.reduced and state.gallery == "mesh"

	## Ambient motion follows the Windows animation preference. Explicit
	## pauses apply to every shader.
	playback : { paused : Bool, reduced : Bool, gallery : Str } -> Playback
	playback = |state| if (state.paused or reduced_pause({ gallery: state.gallery, reduced: state.reduced })) Paused else Running

	## Convert slider percentages to turns, gloss and a speed multiplier.
	uniforms : { speed : I32, gloss : I32, hue : I32 } -> { speed : F32, gloss : F32, hue : F32 }
	uniforms = |values| {
		speed: percent(values.speed) * 2.0,
		gloss: percent(values.gloss),
		hue: percent(values.hue),
	}
}

percent : I32 -> F32
percent = |value| if value < 0 {
	0
} else if value > 100 {
	1
} else {
	value.to_f32() / 100.0
}

## Reduced motion stops the ambient mesh.
expect Studio.playback({ paused: Bool.False, reduced: Bool.True, gallery: "mesh" }) == Paused

expect Studio.playback({ paused: Bool.False, reduced: Bool.True, gallery: "torus" }) == Running

expect Studio.playback({ paused: Bool.True, reduced: Bool.False, gallery: "mesh" }) == Paused

expect Studio.pacing_label(Uncapped) == "Uncapped" and Studio.pacing_label(Cap(30)) == "30 fps"

## A paused study stays paused when animations are enabled again.
expect Studio.playback({ paused: Bool.True, reduced: Bool.False, gallery: "field" }) == Paused

## Midpoint speed runs at real time.
expect Studio.uniforms({ speed: 50, gloss: 25, hue: 100 }) == { speed: 1.0, gloss: 0.25, hue: 1.0 }
