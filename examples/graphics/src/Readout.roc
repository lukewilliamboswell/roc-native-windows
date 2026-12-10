import pf.Canvas

## Text for the readouts beside each canvas.
Readout := [].{

	## A viewport as its zoom and its pan in whole DIPs.
	viewport : Canvas.Viewport -> Str
	viewport = |v| "Zoom ${Readout.fixed2(v.scale_x.to_f64())}x, pan ${whole(v.tx.to_f64())}, ${whole(v.ty.to_f64())}"

	## A number with two decimal places.
	fixed2 : F64 -> Str
	fixed2 = |x| {
		hundredths = (x * 100.0).round_to_i64_try() ?? 0
		sign = if (hundredths < 0) "-" else ""
		magnitude = hundredths.abs()
		fraction = magnitude % 100
		pad = if (fraction < 10) "0" else ""
		"${sign}${(magnitude // 100).to_str()}.${pad}${fraction.to_str()}"
	}
}

## A number rounded to a whole, never `-0`.
whole : F64 -> Str
whole = |x| {
	rounded = x.round_to_i64_try() ?? 0
	rounded.to_str()
}

expect Readout.fixed2(1.0) == "1.00" and Readout.fixed2(1.2214) == "1.22" and Readout.fixed2(-0.05) == "-0.05" and Readout.fixed2(0.004) == "0.00"

expect whole(-0.2) == "0" and whole(-119.6) == "-120" and whole(48.0) == "48"

expect Readout.viewport(Canvas.viewport_rest) == "Zoom 1.00x, pan 0, 0"
