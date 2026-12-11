import Canvas
import Engine exposing [Signal]
import FluentOverlays
import FluentTokens
import Format
import Geometry
import Primitive
import SystemFacts

## Analytical math, scales, nice ticks, binning, decimation, plot-frame layout,
## vector geometry builders, reactive crosshair/brush state machines, and pure
## `VectorScene` / SVG export shared by all `Charts` components and external
## packages such as `roc-graph-layout` and `roc-pdf`.
ChartCore := [].{

	# --- Scales & Nice Ticks ---

	## Domain or range validation failure when constructing a [Scale].
	ScaleError : [InvalidDomain, NonPositiveLogDomain, EmptyCategories, DegenerateRange]

	## Parameters for a linear [Scale].
	LinearScaleProps := { min : F64, max : F64, clamp : Bool ?? Bool.False }.{
		is_eq : _
	}

	## Parameters for a logarithmic [Scale] (strictly positive domain).
	LogScaleProps := { min : F64, max : F64, base : F64 ?? 10.0, clamp : Bool ?? Bool.False }.{
		is_eq : _
	}

	## Parameters for a symmetric log [Scale] (linear near zero within `linear_threshold`).
	SymLogScaleProps := { min : F64, max : F64, linear_threshold : F64 ?? 1.0, clamp : Bool ?? Bool.False }.{
		is_eq : _
	}

	## Parameters for a signed power [Scale].
	PowScaleProps := { min : F64, max : F64, exponent : F64 ?? 1.0, clamp : Bool ?? Bool.False }.{
		is_eq : _
	}

	## Parameters for a signed square-root [Scale].
	SqrtScaleProps := { min : F64, max : F64, clamp : Bool ?? Bool.False }.{
		is_eq : _
	}

	## Parameters for a UTC / fixed-offset millisecond [Scale].
	TimeScaleProps := { start_ms : I64, end_ms : I64, offset_minutes : I32 ?? 0, clamp : Bool ?? Bool.False }.{
		is_eq : _
	}

	## Parameters for a categorical band [Scale].
	BandScaleProps := { categories : List(Str), padding_inner : F64 ?? 0.2, padding_outer : F64 ?? 0.1, align : F64 ?? 0.5 }.{
		is_eq : _
	}

	## Parameters for a categorical point [Scale].
	PointScaleProps := { categories : List(Str), padding : F64 ?? 0.5, align : F64 ?? 0.5 }.{
		is_eq : _
	}

	## Configuration for constructing a validated [Scale].
	ScaleSpec : [
		LinearScale(LinearScaleProps),
		LogScale(LogScaleProps),
		SymLogScale(SymLogScaleProps),
		PowScale(PowScaleProps),
		SqrtScale(SqrtScaleProps),
		TimeScale(TimeScaleProps),
		BandScale(BandScaleProps),
		PointScale(PointScaleProps),
		QuantizeScale({ min : F64, max : F64, bins : U64 }),
		ThresholdScale({ thresholds : List(F64) }),
		DivergingScale({ min : F64, mid : F64, max : F64 }),
	]

	## One generated axis tick with its domain value, range position, and formatted label.
	Tick := {
		value : F64,
		position : F32,
		label : Str,
		is_major : Bool ?? Bool.True,
	}.{
		is_eq : _
	}

	## Opaque validated scale mapping a data domain onto an output range `(r0, r1)`.
	Scale :: ScaleInternal.{
		is_eq : _

		## Validate `spec` and output range `(r0, r1)` and construct a [Scale].
		build : ScaleSpec, (F64, F64) -> Try(Scale, ScaleError)
		build = |spec, (r0, r1)| {
			if !r0.is_finite() or !r1.is_finite() or r0 == r1 {
				return Err(DegenerateRange)
			}
			match spec {
				LinearScale({ min, max, clamp }) => {
					if !min.is_finite() or !max.is_finite() {
						return Err(InvalidDomain)
					}
					Ok(Scale.(LinearInner({ min, max, clamp, r0, r1 })))
				}
				LogScale({ min, max, base, clamp }) => {
					if !min.is_finite() or !max.is_finite() or !base.is_finite() or base <= 1.0 {
						return Err(InvalidDomain)
					}
					if min <= 0.0 or max <= 0.0 {
						return Err(NonPositiveLogDomain)
					}
					Ok(Scale.(LogInner({ min, max, base, clamp, r0, r1 })))
				}
				SymLogScale({ min, max, linear_threshold, clamp }) => {
					if !min.is_finite() or !max.is_finite() or !linear_threshold.is_finite() or linear_threshold <= 0.0 {
						return Err(InvalidDomain)
					}
					Ok(Scale.(SymLogInner({ min, max, threshold: linear_threshold, clamp, r0, r1 })))
				}
				PowScale({ min, max, exponent, clamp }) => {
					if !min.is_finite() or !max.is_finite() or !exponent.is_finite() or exponent <= 0.0 {
						return Err(InvalidDomain)
					}
					Ok(Scale.(PowInner({ min, max, exponent, clamp, r0, r1 })))
				}
				SqrtScale({ min, max, clamp }) => {
					if !min.is_finite() or !max.is_finite() {
						return Err(InvalidDomain)
					}
					Ok(Scale.(PowInner({ min, max, exponent: 0.5, clamp, r0, r1 })))
				}
				TimeScale({ start_ms, end_ms, offset_minutes, clamp }) =>
					Ok(Scale.(TimeInner({ start_ms, end_ms, offset_minutes, clamp, r0, r1 })))
				BandScale({ categories, padding_inner, padding_outer, align }) => {
					if categories.is_empty() {
						return Err(EmptyCategories)
					}
					pi = padding_inner.max(0.0).min(0.99)
					po = padding_outer.max(0.0)
					al = align.max(0.0).min(1.0)
					Ok(Scale.(BandInner({ categories, padding_inner: pi, padding_outer: po, align: al, is_point: Bool.False, r0, r1 })))
				}
				PointScale({ categories, padding, align }) => {
					if categories.is_empty() {
						return Err(EmptyCategories)
					}
					po = padding.max(0.0)
					al = align.max(0.0).min(1.0)
					Ok(Scale.(BandInner({ categories, padding_inner: 1.0, padding_outer: po, align: al, is_point: Bool.True, r0, r1 })))
				}
				QuantizeScale({ min, max, bins }) => {
					if !min.is_finite() or !max.is_finite() or bins == 0 {
						return Err(InvalidDomain)
					}
					Ok(Scale.(QuantizeInner({ min, max, bins, r0, r1 })))
				}
				ThresholdScale({ thresholds }) => {
					for t in thresholds {
						if !t.is_finite() {
							return Err(InvalidDomain)
						}
					}
					Ok(Scale.(ThresholdInner({ thresholds: sort_f64(thresholds), r0, r1 })))
				}
				DivergingScale({ min, mid, max }) => {
					if !min.is_finite() or !mid.is_finite() or !max.is_finite() {
						return Err(InvalidDomain)
					}
					if min == mid or mid == max {
						return Err(InvalidDomain)
					}
					Ok(Scale.(DivergingInner({ min, mid, max, r0, r1 })))
				}
			}
		}

		## Map a numeric domain value into the output range.
		forward : Scale, F64 -> F64
		forward = |Scale.(inner), value|
			match inner {
				LinearInner({ min, max, clamp, r0, r1 }) => {
					t = safe_norm(value, min, max)
					u = if (clamp) clamp_unit(t) else t
					lerp(r0, r1, u)
				}
				LogInner({ min, max, base, clamp, r0, r1 }) => {
					v = value.max(1.0e-300)
					t = safe_norm(log_base_f64(v, base), log_base_f64(min, base), log_base_f64(max, base))
					u = if (clamp) clamp_unit(t) else t
					lerp(r0, r1, u)
				}
				SymLogInner({ min, max, threshold, clamp, r0, r1 }) => {
					t = safe_norm(symlog_fwd(value, threshold), symlog_fwd(min, threshold), symlog_fwd(max, threshold))
					u = if (clamp) clamp_unit(t) else t
					lerp(r0, r1, u)
				}
				PowInner({ min, max, exponent, clamp, r0, r1 }) => {
					t = safe_norm(signed_pow(value, exponent), signed_pow(min, exponent), signed_pow(max, exponent))
					u = if (clamp) clamp_unit(t) else t
					lerp(r0, r1, u)
				}
				TimeInner({ start_ms, end_ms, clamp, r0, r1, .. }) => {
					t = safe_norm(value, start_ms.to_f64(), end_ms.to_f64())
					u = if (clamp) clamp_unit(t) else t
					lerp(r0, r1, u)
				}
				BandInner(b) => {
					idx = value.round_to_i64_try() ?? 0
					clamped_idx = idx.max(0).min(b.categories.len().to_i64_wrap() - 1).to_u64_wrap()
					band_pos(b, clamped_idx)
				}
				QuantizeInner({ min, max, bins, r0, r1 }) => {
					idx = quantize_bucket(value, min, max, bins)
					u = if (bins <= 1) 0.5 else idx.to_f64() / (bins - 1).to_f64()
					lerp(r0, r1, u)
				}
				ThresholdInner({ thresholds, r0, r1 }) => {
					idx = threshold_bucket(value, thresholds)
					count = thresholds.len() + 1
					u = if (count <= 1) 0.5 else idx.to_f64() / (count - 1).to_f64()
					lerp(r0, r1, u)
				}
				DivergingInner({ min, mid, max, r0, r1 }) => {
					u = diverging_norm(value, min, mid, max)
					lerp(r0, r1, clamp_unit(u))
				}
			}

		## Map a category key onto its band start (for `BandScale`) or center (for `PointScale`).
		forward_category : Scale, Str -> Try(F64, [UnknownCategory])
		forward_category = |Scale.(inner), category|
			match inner {
				BandInner(b) => {
					var $idx = 0.U64
					for item in b.categories {
						if item == category {
							return Ok(band_pos(b, $idx))
						}
						$idx = $idx + 1
					}
					Err(UnknownCategory)
				}
				_ => Err(UnknownCategory)
			}

		## Invert an output range position back into the data domain.
		invert : Scale, F64 -> Try(F64, [NotInvertible])
		invert = |Scale.(inner), pos|
			match inner {
				LinearInner({ min, max, clamp, r0, r1 }) => {
					t = safe_norm(pos, r0, r1)
					u = if (clamp) clamp_unit(t) else t
					Ok(lerp(min, max, u))
				}
				LogInner({ min, max, base, clamp, r0, r1 }) => {
					t = safe_norm(pos, r0, r1)
					u = if (clamp) clamp_unit(t) else t
					lp = lerp(log_base_f64(min, base), log_base_f64(max, base), u)
					Ok(exp_f64(lp * ln_f64(base)))
				}
				SymLogInner({ min, max, threshold, clamp, r0, r1 }) => {
					t = safe_norm(pos, r0, r1)
					u = if (clamp) clamp_unit(t) else t
					sp = lerp(symlog_fwd(min, threshold), symlog_fwd(max, threshold), u)
					Ok(symlog_inv(sp, threshold))
				}
				PowInner({ min, max, exponent, clamp, r0, r1 }) => {
					t = safe_norm(pos, r0, r1)
					u = if (clamp) clamp_unit(t) else t
					pp = lerp(signed_pow(min, exponent), signed_pow(max, exponent), u)
					Ok(signed_pow(pp, 1.0 / exponent))
				}
				TimeInner({ start_ms, end_ms, clamp, r0, r1, .. }) => {
					t = safe_norm(pos, r0, r1)
					u = if (clamp) clamp_unit(t) else t
					Ok(lerp(start_ms.to_f64(), end_ms.to_f64(), u))
				}
				DivergingInner({ min, mid, max, r0, r1 }) => {
					u = clamp_unit(safe_norm(pos, r0, r1))
					if u <= 0.5 {
						Ok(lerp(min, mid, u * 2.0))
					} else {
						Ok(lerp(mid, max, (u - 0.5) * 2.0))
					}
				}
				BandInner(_) | QuantizeInner(_) | ThresholdInner(_) => Err(NotInvertible)
			}

		## Width of each categorical band (`0.0` for non-band and point scales).
		bandwidth : Scale -> F64
		bandwidth = |Scale.(inner)| match inner {
			BandInner(b) => if (b.is_point) 0.0 else band_metrics(b).bw
			_ => 0.0
		}

		## Distance between adjacent band or point centers (`0.0` for continuous scales).
		step : Scale -> F64
		step = |Scale.(inner)| match inner {
			BandInner(b) => band_metrics(b).step
			_ => 0.0
		}

		## Extend continuous domain bounds outward to clean Wilkinson or decade
		## boundaries (using at least 2 target ticks).
		nice : Scale, U64 -> Scale
		nice = |Scale.(inner), target_ticks| {
			count = target_ticks.max(2)
			match inner {
				LinearInner(s) => {
					(nmin, nmax) = nice_linear_bounds(s.min, s.max, count)
					Scale.(LinearInner({ ..s, min: nmin, max: nmax }))
				}
				LogInner(s) => {
					lo_exp = floor_f64(log_base_f64(s.min.min(s.max), s.base))
					hi_exp = ceil_f64(log_base_f64(s.min.max(s.max), s.base))
					lo_val = exp_f64(lo_exp * ln_f64(s.base))
					hi_val = exp_f64(hi_exp * ln_f64(s.base))
					if s.min <= s.max {
						Scale.(LogInner({ ..s, min: lo_val, max: hi_val }))
					} else {
						Scale.(LogInner({ ..s, min: hi_val, max: lo_val }))
					}
				}
				SymLogInner(s) => {
					(nmin, nmax) = nice_linear_bounds(s.min, s.max, count)
					Scale.(SymLogInner({ ..s, min: nmin, max: nmax }))
				}
				PowInner(s) => {
					(nmin, nmax) = nice_linear_bounds(s.min, s.max, count)
					Scale.(PowInner({ ..s, min: nmin, max: nmax }))
				}
				TimeInner(s) => {
					(lo, hi) = if (s.start_ms <= s.end_ms) (s.start_ms, s.end_ms) else (s.end_ms, s.start_ms)
					(step_ms, _) = select_time_step(hi - lo, count)
					nlo = floor_div_i64(lo, step_ms) * step_ms
					nhi = if (hi.rem_by(step_ms) == 0) hi else (floor_div_i64(hi, step_ms) + 1) * step_ms
					if s.start_ms <= s.end_ms {
						Scale.(TimeInner({ ..s, start_ms: nlo, end_ms: nhi }))
					} else {
						Scale.(TimeInner({ ..s, start_ms: nhi, end_ms: nlo }))
					}
				}
				_ => Scale.(inner)
			}
		}

		## Numeric domain bounds `(min, max)` of this scale.
		domain_bounds : Scale -> (F64, F64)
		domain_bounds = |Scale.(inner)| match inner {
			LinearInner({ min, max, .. }) => (min, max)
			LogInner({ min, max, .. }) => (min, max)
			SymLogInner({ min, max, .. }) => (min, max)
			PowInner({ min, max, .. }) => (min, max)
			TimeInner({ start_ms, end_ms, .. }) => (start_ms.to_f64(), end_ms.to_f64())
			BandInner({ categories, .. }) => (0.0, categories.len().to_f64())
			QuantizeInner({ min, max, .. }) => (min, max)
			ThresholdInner({ thresholds, .. }) => (thresholds.first() ?? 0.0, thresholds.last() ?? 0.0)
			DivergingInner({ min, max, .. }) => (min, max)
		}

		## Output range bounds `(r0, r1)` of this scale.
		range_bounds : Scale -> (F64, F64)
		range_bounds = |Scale.(inner)| match inner {
			LinearInner({ r0, r1, .. }) => (r0, r1)
			LogInner({ r0, r1, .. }) => (r0, r1)
			SymLogInner({ r0, r1, .. }) => (r0, r1)
			PowInner({ r0, r1, .. }) => (r0, r1)
			TimeInner({ r0, r1, .. }) => (r0, r1)
			BandInner({ r0, r1, .. }) => (r0, r1)
			QuantizeInner({ r0, r1, .. }) => (r0, r1)
			ThresholdInner({ r0, r1, .. }) => (r0, r1)
			DivergingInner({ r0, r1, .. }) => (r0, r1)
		}

		## Generate clean, human-readable axis ticks for this scale.
		ticks : Scale, U64 -> List(Tick)
		ticks = |scale, target_count| {
			Scale.(inner) = scale
			count = target_count.max(2)
			match inner {
				LinearInner({ min, max, .. }) | SymLogInner({ min, max, .. }) | PowInner({ min, max, .. }) | QuantizeInner({ min, max, .. }) =>
					generate_linear_ticks(scale, min, max, count)
				LogInner({ min, max, base, .. }) =>
					generate_log_ticks(scale, min, max, base)
				TimeInner({ start_ms, end_ms, offset_minutes, .. }) =>
					generate_time_ticks(scale, start_ms, end_ms, offset_minutes, count)
				BandInner(b) =>
					generate_band_ticks(b, count)
				ThresholdInner({ thresholds, .. }) =>
					thresholds.map(
						|t| Tick.{
							value: t,
							position: Scale.forward(scale, t).to_f32_wrap(),
							label: format_tick_number(t, 1.0),
							is_major: Bool.True,
						},
					)
				DivergingInner({ min, mid, max, .. }) => {
					vals = [min, (min + mid) / 2.0, mid, (mid + max) / 2.0, max]
					step_hint = ((max - min).abs() / 4.0).max(1.0e-9)
					vals.map(
						|v| Tick.{
							value: v,
							position: Scale.forward(scale, v).to_f32_wrap(),
							label: format_tick_number(v, step_hint),
							is_major: Bool.True,
						},
					)
				}
			}
		}

		## Map a value to a discrete bucket index (for `Quantize`, `Threshold`, or `Diverging` color ramps).
		bucket_index : Scale, F64 -> U64
		bucket_index = |Scale.(inner), value| match inner {
			QuantizeInner({ min, max, bins, .. }) => quantize_bucket(value, min, max, bins)
			ThresholdInner({ thresholds, .. }) => threshold_bucket(value, thresholds)
			DivergingInner({ min, mid, max, .. }) => {
				u = clamp_unit(diverging_norm(value, min, mid, max))
				(u * 4.9999).round_to_i64_try().map_ok(|i| i.max(0).min(4).to_u64_wrap()) ?? 2
			}
			LinearInner({ min, max, .. }) => quantize_bucket(value, min, max, 5)
			_ => 0
		}
	}

	# --- Binning & Decimation ---

	## A 2D data point in domain coordinates.
	Point2 := { x : F64, y : F64 }.{
		is_eq : _
	}

	## Rule for choosing histogram bin count/width.
	BinRule : [FreedmanDiaconis, Scott, Sturges, FixedCount(U64), FixedWidth(F64)]

	## One histogram bin `[x0, x1)` (closed on the final bin) with frequency and probability density.
	Bin := {
		x0 : F64,
		x1 : F64,
		count : U64,
		density : F64,
	}.{
		is_eq : _
	}

	## Options for [Core.histogram_bins].
	BinProps := {
		rule : BinRule ?? FreedmanDiaconis,
		domain : [AutoDomain, Domain(F64, F64)] ?? AutoDomain,
		max_bins : U64 ?? 200,
	}.{
		is_eq : _
	}

	## Auto-bin finite values using Freedman-Diaconis, Scott, Sturges, or fixed
	## bin count/width rules. Falls back cleanly to Sturges when IQR or sigma is 0.
	histogram_bins : List(F64), BinProps -> List(Bin)
	histogram_bins = |raw_values, props| {
		finite = raw_values.keep_if(|v| v.is_finite())
		if finite.is_empty() {
			return []
		}
		sorted = sort_f64(finite)
		(d_min, d_max) = match props.domain {
			AutoDomain => (sorted.first() ?? 0.0, sorted.last() ?? 0.0)
			Domain(a, b) => if (a <= b) (a, b) else (b, a)
		}
		in_domain = sorted.keep_if(|v| v >= d_min and v <= d_max)
		n = in_domain.len()
		if n == 0 {
			return []
		}
		span = d_max - d_min
		max_b = props.max_bins.max(1)
		if span <= 0.0 {
			return [Bin.{ x0: d_min - 0.5, x1: d_min + 0.5, count: n, density: 1.0 }]
		}
		bin_count = choose_bin_count(in_domain, d_min, d_max, props.rule, max_b)
		width = span / bin_count.to_f64()
		var $counts = repeat_u64(0, bin_count)
		for v in in_domain {
			raw_idx = floor_non_neg_i64((v - d_min) / width)
			idx = raw_idx.max(0).min(bin_count.to_i64_wrap() - 1).to_u64_wrap()
			prev = $counts.get(idx) ?? 0
			$counts = list_set_u64($counts, idx, prev + 1)
		}
		total_f = n.to_f64()
		var $bins = List.with_capacity(bin_count)
		var $i = 0.U64
		while $i < bin_count {
			x0 = d_min + $i.to_f64() * width
			x1 = if ($i + 1 == bin_count) d_max else d_min + ($i + 1).to_f64() * width
			c = $counts.get($i) ?? 0
			density = c.to_f64() / (total_f * width)
			$bins = $bins.append(Bin.{ x0, x1, count: c, density })
			$i = $i + 1
		}
		$bins
	}

	## Downsampling algorithm for large time-series or line datasets.
	DecimateMode : [Lttb, MinMax]

	## Largest-Triangle-Three-Buckets (LTTB) decimation preserving visual curve
	## shape. Always preserves first and last points; returns input unchanged when
	## `points.len() <= target`.
	decimate_lttb : List(Point2), U64 -> List(Point2)
	decimate_lttb = |points, target| {
		n = points.len()
		if target == 0 {
			return []
		}
		if n <= target {
			return points
		}
		if target == 1 {
			return match points.first() {
				Ok(p) => [p]
				Err(_) => []
			}
		}
		if target == 2 {
			first = points.first() ?? Point2.{ x: 0.0, y: 0.0 }
			last = points.last() ?? first
			return [first, last]
		}
		every = (n - 2).to_f64() / (target - 2).to_f64()
		var $out = List.with_capacity(target)
		first_pt = points.get(0) ?? Point2.{ x: 0.0, y: 0.0 }
		$out = $out.append(first_pt)
		var $a_idx = 0.U64
		var $bucket = 0.U64
		while $bucket < target - 2 {
			# Average point of next bucket for triangle base.
			next_start = (floor_non_neg_i64(($bucket + 1).to_f64() * every) + 1).to_u64_wrap().min(n - 1)
			next_end_raw = (floor_non_neg_i64(($bucket + 2).to_f64() * every) + 1).to_u64_wrap()
			next_end = if ($bucket + 2 == target - 2) n else next_end_raw.min(n)
			var $avg_x = 0.0
			var $avg_y = 0.0
			var $avg_count = 0.U64
			var $j = next_start
			while $j < next_end {
				p = points.get($j) ?? first_pt
				$avg_x = $avg_x + p.x
				$avg_y = $avg_y + p.y
				$avg_count = $avg_count + 1
				$j = $j + 1
			}
			avg_x = if ($avg_count > 0) $avg_x / $avg_count.to_f64() else first_pt.x
			avg_y = if ($avg_count > 0) $avg_y / $avg_count.to_f64() else first_pt.y

			# Range of current bucket.
			range_start = (floor_non_neg_i64($bucket.to_f64() * every) + 1).to_u64_wrap().min(n - 1)
			range_end = next_start.max(range_start + 1).min(n - 1)
			a_pt = points.get($a_idx) ?? first_pt
			var $max_area = -1.0
			var $best_idx = range_start
			var $k = range_start
			while $k < range_end {
				c_pt = points.get($k) ?? a_pt
				area = ((a_pt.x - avg_x) * (c_pt.y - a_pt.y) - (a_pt.x - c_pt.x) * (avg_y - a_pt.y)).abs() * 0.5
				if area > $max_area {
					$max_area = area
					$best_idx = $k
				}
				$k = $k + 1
			}
			$out = $out.append(points.get($best_idx) ?? a_pt)
			$a_idx = $best_idx
			$bucket = $bucket + 1
		}
		last_pt = points.last() ?? first_pt
		$out.append(last_pt)
	}

	## Min-Max decimation emitting up to 2 points per bucket (min-Y and max-Y in
	## original X order) so narrow spikes and outliers never vanish at any zoom level.
	decimate_min_max : List(Point2), U64 -> List(Point2)
	decimate_min_max = |points, target| {
		n = points.len()
		if target == 0 {
			return []
		}
		if n <= target {
			return points
		}
		if target <= 2 {
			return ChartCore.decimate_lttb(points, target)
		}
		buckets = ((target - 2) // 2).max(1)
		interior = n - 2
		first_pt = points.get(0) ?? Point2.{ x: 0.0, y: 0.0 }
		var $out = List.with_capacity(target)
		$out = $out.append(first_pt)
		var $b = 0.U64
		while $b < buckets {
			start = 1 + ($b * interior) // buckets
			end = 1 + (($b + 1) * interior) // buckets
			if start < end {
				p0 = points.get(start) ?? first_pt
				var $min_i = start
				var $max_i = start
				var $min_y = p0.y
				var $max_y = p0.y
				var $i = start + 1
				while $i < end {
					p = points.get($i) ?? p0
					if p.y < $min_y {
						$min_y = p.y
						$min_i = $i
					}
					if p.y > $max_y {
						$max_y = p.y
						$max_i = $i
					}
					$i = $i + 1
				}
				if $min_i == $max_i {
					$out = $out.append(points.get($min_i) ?? p0)
				} else if $min_i < $max_i {
					$out = $out.append(points.get($min_i) ?? p0).append(points.get($max_i) ?? p0)
				} else {
					$out = $out.append(points.get($max_i) ?? p0).append(points.get($min_i) ?? p0)
				}
			}
			$b = $b + 1
		}
		last_pt = points.last() ?? first_pt
		$out.append(last_pt)
	}

	## Slice a sorted-by-X series to `[x_min, x_max]` (retaining 1 guard sample on
	## each side so clipped segments enter/exit cleanly) and decimate to `target`.
	decimate_visible : List(Point2), F64, F64, U64, DecimateMode -> List(Point2)
	decimate_visible = |points, x_min, x_max, target, mode| {
		n = points.len()
		if n == 0 {
			return []
		}
		lo_x = x_min.min(x_max)
		hi_x = x_min.max(x_max)
		first_ge = lower_bound_x(points, lo_x)
		first_gt = upper_bound_x(points, hi_x)
		start = if (first_ge > 0) first_ge - 1 else 0
		end = (first_gt + 1).min(n)
		if start >= end {
			return []
		}
		visible = points.sublist({ start, len: end - start })
		match mode {
			Lttb => ChartCore.decimate_lttb(visible, target)
			MinMax => ChartCore.decimate_min_max(visible, target)
		}
	}

	# --- PlotFrame, Margins & Axis Layer Builders ---

	## Outer gutter margins around a chart's inner plot rectangle (in DIPs).
	Margins := {
		top : F32 ?? 16.0,
		right : F32 ?? 16.0,
		bottom : F32 ?? 36.0,
		left : F32 ?? 52.0,
	}.{
		is_eq : _
	}

	## Inner plot rectangle inside a canvas (DIPs relative to top-left `(0, 0)`).
	PlotRect := {
		x : F32,
		y : F32,
		w : F32,
		h : F32,
	}.{
		is_eq : _
	}

	## Edge of the plot rectangle where an axis sits.
	AxisPlacement : [BottomAxis, TopAxis, LeftAxis, RightAxis]

	## Styling and formatting configuration for a screen-space chart axis.
	AxisSpec := {
		placement : AxisPlacement,
		title : Str ?? "",
		tick_count : U64 ?? 6,
		show_gridlines : Bool ?? Bool.True,
		show_domain_line : Bool ?? Bool.True,
		show_tick_marks : Bool ?? Bool.True,
		label_rotation_deg : F32 ?? 0.0,
		format_value : [AutoFormat, CustomFormat(F64 -> Str)] ?? AutoFormat,
	}

	## Input parameters for [PlotFrame.compute].
	PlotFrameProps := {
		width : F32,
		height : F32,
		margins : Margins ?? {},
		y_tick_labels : List(Str) ?? [],
		x_angle_deg : F32 ?? 0.0,
		has_x_title : Bool ?? Bool.False,
		has_y_title : Bool ?? Bool.False,
	}.{
		is_eq : _
	}

	## Computed outer canvas box, adjusted gutter margins, and inner plot rectangle.
	PlotFrame := {
		width : F32,
		height : F32,
		margins : Margins,
		plot : PlotRect,
	}.{
		is_eq : _

		## Compute a [PlotFrame], automatically expanding left/bottom gutters when
		## long Y tick strings, angled X labels, or axis titles need extra room.
		compute : PlotFrameProps -> PlotFrame
		compute = |props| {
			max_y_chars = props.y_tick_labels.fold(0.U64, |acc, s| acc.max(s.to_utf8().len()))
			est_y_width = max_y_chars.to_f32() * 7.0 + 16.0
			y_title_pad = if (props.has_y_title) 18.0.F32 else 0.0.F32
			left = props.margins.left.max(est_y_width + y_title_pad)
			angle_extra = if (props.x_angle_deg.abs() > 5.0) 18.0.F32 else 0.0.F32
			x_title_pad = if (props.has_x_title) 18.0.F32 else 0.0.F32
			bottom = props.margins.bottom.max(26.0 + angle_extra + x_title_pad)
			top = props.margins.top.max(4.0)
			right = props.margins.right.max(4.0)
			adjusted = Margins.{ top, right, bottom, left }
			plot_w = (props.width - left - right).max(1.0)
			plot_h = (props.height - top - bottom).max(1.0)
			PlotFrame.{
				width: props.width,
				height: props.height,
				margins: adjusted,
				plot: PlotRect.{ x: left, y: top, w: plot_w, h: plot_h },
			}
		}

		## Convert the inner plot rectangle into a [Canvas.LayerClip] for data layers.
		clip : PlotFrame -> Canvas.LayerClip
		clip = |frame| ClipRect(Geometry.WorldRect.{ x: frame.plot.x, y: frame.plot.y, w: frame.plot.w, h: frame.plot.h })

		## Build screen-space gridlines, axis baseline and ticks, tabular tick
		## labels, and optional axis title layers styled with `@viz.*` tokens so
		## theme changes update on the host without a Roc turn.
		## Build screen-space axis layers (`grid`, `rule`, `labels`, and optional
		## `title`) for a static [PlotFrame].
		axis_layers : PlotFrame, AxisSpec, Signal(ctx, List(Tick)) -> List(Canvas.Layer(ctx))
		axis_layers = |frame, spec, ticks_sig|
			PlotFrame.axis_layers_s(Engine.const(frame), spec, ticks_sig)

		## Build screen-space axis layers (`grid`, `rule`, `labels`, and optional
		## `title`) for a reactive [PlotFrame] signal (used by responsive `Fill` charts).
		axis_layers_s : Signal(ctx, PlotFrame), AxisSpec, Signal(ctx, List(Tick)) -> List(Canvas.Layer(ctx))
		axis_layers_s = |frame_sig, spec, ticks_sig| {
			key_prefix = match spec.placement {
				BottomAxis => "axis-bottom"
				TopAxis => "axis-top"
				LeftAxis => "axis-left"
				RightAxis => "axis-right"
			}
			var $layers = []

			# Gridlines
			if spec.show_gridlines {
				grid_geom = { f: frame_sig, ts: ticks_sig }.Engine.Signal.map(
					|{ f, ts }| build_gridline_columns(f.plot, spec.placement, ts),
				)
				$layers = $layers.append(
					Primitive.LayerProps.{
						key: "${key_prefix}-grid",
						kind: Lines({
							x: grid_geom.map(|g| g.x),
							y: grid_geom.map(|g| g.y),
							runs: grid_geom.map(|g| g.runs),
						}),
						stroke: Same(Engine.const(Token("@viz.gridline"))),
						stroke_width: Same(Engine.const(1.0)),
						space: ScreenSpace,
					},
				)
			}

			# Domain line + tick marks
			if spec.show_domain_line or spec.show_tick_marks {
				axis_geom = { f: frame_sig, ts: ticks_sig }.Engine.Signal.map(
					|{ f, ts }| build_axis_rule_columns(f.plot, spec.placement, spec.show_domain_line, spec.show_tick_marks, ts),
				)
				$layers = $layers.append(
					Primitive.LayerProps.{
						key: "${key_prefix}-rule",
						kind: Lines({
							x: axis_geom.map(|g| g.x),
							y: axis_geom.map(|g| g.y),
							runs: axis_geom.map(|g| g.runs),
						}),
						stroke: Same(Engine.const(Token("@viz.axis"))),
						stroke_width: Same(Engine.const(1.0)),
						space: ScreenSpace,
					},
				)
			}

			# Tick labels
			label_cols = { f: frame_sig, ts: ticks_sig }.Engine.Signal.map(
				|{ f, ts }| build_axis_label_columns(f.plot, spec.placement, spec.format_value, ts),
			)
			anchor = match spec.placement {
				BottomAxis => if (spec.label_rotation_deg.abs() > 5.0) TopRight else Top
				TopAxis => Bottom
				LeftAxis => Right
				RightAxis => Left
			}
			rot_rad = (spec.label_rotation_deg.to_f64() * F64.tau / 360.0).to_f32_wrap()
			$layers = $layers.append(
				Primitive.LayerProps.{
					key: "${key_prefix}-labels",
					kind: Labels({
						x: label_cols.map(|c| c.x),
						y: label_cols.map(|c| c.y),
						text: label_cols.map(|c| c.text),
						font_size: Same(Engine.const(11.0)),
						numerals: Tabular,
						rotation: Same(Engine.const(rot_rad)),
						anchor,
						padding: 2.0,
						collide: NoCollide,
					}),
					fill: Same(Engine.const(Token("@viz.label"))),
					space: ScreenSpace,
				},
			)

			# Optional axis title
			if !spec.title.is_empty() {
				trot = match spec.placement {
					BottomAxis | TopAxis => 0.0.F32
					LeftAxis => -1.5707963.F32
					RightAxis => 1.5707963.F32
				}
				title_pos = frame_sig.map(
					|f| match spec.placement {
						BottomAxis => (f.plot.x + f.plot.w / 2.0, f.height - 6.0)
						TopAxis => (f.plot.x + f.plot.w / 2.0, 10.0)
						LeftAxis => (12.0, f.plot.y + f.plot.h / 2.0)
						RightAxis => (f.width - 12.0, f.plot.y + f.plot.h / 2.0)
					},
				)
				$layers = $layers.append(
					Primitive.LayerProps.{
						key: "${key_prefix}-title",
						kind: Labels({
							x: title_pos.map(|p| [p.0]),
							y: title_pos.map(|p| [p.1]),
							text: Engine.const([spec.title]),
							font_size: Same(Engine.const(11.5)),
							font_weight: 600,
							rotation: Same(Engine.const(trot)),
							anchor: Center,
							collide: NoCollide,
						}),
						fill: Same(Engine.const(Token("@viz.title"))),
						space: ScreenSpace,
					},
				)
			}

			$layers
		}
	}

	# --- Analytical Geometry Builders ---

	## Line/area interpolation curve mode.
	CurveKind : [LinearCurve, MonotoneX, StepBefore, StepAfter, StepMiddle]

	## Parameters for [Core.pie_wedge].
	PieWedgeProps := {
		cx : F32,
		cy : F32,
		r : F32,
		start_rad : F32,
		end_rad : F32,
	}.{
		is_eq : _
	}

	## Parameters for [Core.donut_arc].
	DonutArcProps := {
		cx : F32,
		cy : F32,
		inner_r : F32,
		outer_r : F32,
		start_rad : F32,
		end_rad : F32,
		pad_angle : F32 ?? 0.0,
		corner_radius : F32 ?? 0.0,
	}.{
		is_eq : _
	}

	## Parameters for [Core.arrow_head].
	ArrowHeadProps := {
		tip_x : F32,
		tip_y : F32,
		angle_rad : F32,
		length : F32 ?? 8.0,
		half_width : F32 ?? 4.0,
	}.{
		is_eq : _
	}

	## Closed circular sector (pie slice) centered at `(cx, cy)`, angles in
	## radians clockwise from 12 o'clock.
	pie_wedge : PieWedgeProps -> List(Geometry.PathEl)
	pie_wedge = |{ cx, cy, r, start_rad, end_rad }| {
		ChartCore.donut_arc({
			cx,
			cy,
			inner_r: 0.0,
			outer_r: r,
			start_rad,
			end_rad,
			pad_angle: 0.0,
			corner_radius: 0.0,
		})
	}

	## Closed annular sector (donut slice) centered at `(cx, cy)`, angles in
	## radians clockwise from 12 o'clock, with optional `pad_angle` and `corner_radius`.
	donut_arc : DonutArcProps -> List(Geometry.PathEl)
	donut_arc = |props| {
		r_out = props.outer_r.to_f64()
		r_in = props.inner_r.to_f64().max(0.0).min(r_out)
		if !(r_out.is_finite() and r_out > 0.0) {
			return []
		}
		raw_sweep = (props.end_rad.to_f64() - props.start_rad.to_f64()).abs()
		if raw_sweep <= 1.0e-6 {
			return []
		}
		pad = if (raw_sweep >= F64.tau - 1.0e-4) 0.0 else props.pad_angle.to_f64().max(0.0).min(raw_sweep * 0.45)
		dir = if (props.end_rad >= props.start_rad) 1.0 else -1.0
		a0 = props.start_rad.to_f64() + dir * pad * 0.5
		a1 = props.end_rad.to_f64() - dir * pad * 0.5
		sweep = (a1 - a0).abs()
		if sweep <= 1.0e-6 {
			return []
		}
		# Clamp full circle slightly below tau when inner_r == 0 so arc endpoints stay well-defined.
		eff_a1 = if (sweep >= F64.tau - 1.0e-4) a0 + dir * (F64.tau - 1.0e-4) else a1
		cx = props.cx.to_f64()
		cy = props.cy.to_f64()
		# Clockwise from 12 o'clock -> standard math angle (from 3 o'clock, y-down) = a - pi/2.
		t0 = a0 - F64.tau * 0.25
		t1 = eff_a1 - F64.tau * 0.25
		cr = props.corner_radius.to_f64().max(0.0).min((r_out - r_in) * 0.45).min(r_out * sweep * 0.25)
		outer_inset = if (cr > 0.0 and r_out > 0.0) cr / r_out else 0.0
		inner_inset = if (cr > 0.0 and r_in > 0.0) (cr / r_in).min(sweep * 0.25) else 0.0
		ot0 = t0 + dir * outer_inset
		ot1 = t1 - dir * outer_inset
		(ox0, oy0) = circle_pt(cx, cy, r_out, ot0)
		outer_cubics = circle_arc_cubics(cx, cy, r_out, ot0, ot1)
		if r_in <= 1.0e-5 {
			# Solid pie wedge.
			[MoveTo(cx.to_f32_wrap(), cy.to_f32_wrap()), LineTo(ox0.to_f32_wrap(), oy0.to_f32_wrap())]
				.concat(outer_cubics)
				.append(Close)
		} else {
			it0 = t0 + dir * inner_inset
			it1 = t1 - dir * inner_inset
			(ix1, iy1) = circle_pt(cx, cy, r_in, it1)
			inner_cubics = circle_arc_cubics(cx, cy, r_in, it1, it0)
			if cr > 0.0 {
				(o_corner1_x, o_corner1_y) = circle_pt(cx, cy, r_out, t1)
				(i_corner1_x, i_corner1_y) = circle_pt(cx, cy, r_in, t1)
				(i_corner0_x, i_corner0_y) = circle_pt(cx, cy, r_in, t0)
				(o_corner0_x, o_corner0_y) = circle_pt(cx, cy, r_out, t0)
				(r_o1_x, r_o1_y) = circle_pt(cx, cy, r_out - cr, t1)
				(r_i1_x, r_i1_y) = circle_pt(cx, cy, r_in + cr, t1)
				(r_i0_x, r_i0_y) = circle_pt(cx, cy, r_in + cr, t0)
				(r_o0_x, r_o0_y) = circle_pt(cx, cy, r_out - cr, t0)
				[MoveTo(ox0.to_f32_wrap(), oy0.to_f32_wrap())]
					.concat(outer_cubics)
					.append(QuadTo(o_corner1_x.to_f32_wrap(), o_corner1_y.to_f32_wrap(), r_o1_x.to_f32_wrap(), r_o1_y.to_f32_wrap()))
					.append(LineTo(r_i1_x.to_f32_wrap(), r_i1_y.to_f32_wrap()))
					.append(QuadTo(i_corner1_x.to_f32_wrap(), i_corner1_y.to_f32_wrap(), ix1.to_f32_wrap(), iy1.to_f32_wrap()))
					.concat(inner_cubics)
					.append(QuadTo(i_corner0_x.to_f32_wrap(), i_corner0_y.to_f32_wrap(), r_i0_x.to_f32_wrap(), r_i0_y.to_f32_wrap()))
					.append(LineTo(r_o0_x.to_f32_wrap(), r_o0_y.to_f32_wrap()))
					.append(QuadTo(o_corner0_x.to_f32_wrap(), o_corner0_y.to_f32_wrap(), ox0.to_f32_wrap(), oy0.to_f32_wrap()))
					.append(Close)
			} else {
				[MoveTo(ox0.to_f32_wrap(), oy0.to_f32_wrap())]
					.concat(outer_cubics)
					.append(LineTo(ix1.to_f32_wrap(), iy1.to_f32_wrap()))
					.concat(inner_cubics)
					.append(Close)
			}
		}
	}

	## Closed polygon between top `(x, y1)` and baseline `(x, y0)`, automatically
	## splitting into separate subpaths wherever `x`, `y0`, or `y1` is non-finite.
	area_polygon : List({ x : F32, y0 : F32, y1 : F32 }), CurveKind -> List(Geometry.PathEl)
	area_polygon = |samples, curve| {
		var $runs = []
		var $current = []
		for s in samples {
			if s.x.is_finite() and s.y0.is_finite() and s.y1.is_finite() {
				$current = $current.append(s)
			} else if !$current.is_empty() {
				$runs = $runs.append($current)
				$current = []
			}
		}
		if !$current.is_empty() {
			$runs = $runs.append($current)
		}
		var $out = []
		for run in $runs {
			if run.len() >= 2 {
				top_pts = run.map(|s| { x: s.x, y: s.y1 })
				bot_pts = reverse_list(run).map(|s| { x: s.x, y: s.y0 })
				top_els = curve_path(top_pts, curve)
				bot_els = curve_path_continue(bot_pts, reverse_curve(curve))
				$out = $out.concat(top_els).concat(bot_els).append(Close)
			}
		}
		$out
	}

	## Fritsch-Carlson monotone cubic Hermite spline through sorted-by-X points.
	## Guarantees zero overshoot past local minima or maxima.
	monotone_curve : List({ x : F32, y : F32 }) -> List(Geometry.PathEl)
	monotone_curve = |points| {
		n = points.len()
		if n == 0 {
			return []
		}
		p0 = points.get(0) ?? { x: 0.0, y: 0.0 }
		if n == 1 {
			return [MoveTo(p0.x, p0.y)]
		}
		if n == 2 {
			p1 = points.get(1) ?? p0
			return [MoveTo(p0.x, p0.y), LineTo(p1.x, p1.y)]
		}
		# Secant slopes delta_k = (y_{k+1} - y_k) / (x_{k+1} - x_k)
		var $dx = List.with_capacity(n - 1)
		var $slopes = List.with_capacity(n - 1)
		var $i = 0.U64
		while $i + 1 < n {
			a = points.get($i) ?? p0
			b = points.get($i + 1) ?? a
			h = b.x.to_f64() - a.x.to_f64()
			d = if (h.abs() > 1.0e-12) (b.y.to_f64() - a.y.to_f64()) / h else 0.0
			$dx = $dx.append(h)
			$slopes = $slopes.append(d)
			$i = $i + 1
		}
		dx_list = $dx
		s_list = $slopes
		# Tangents m_k via Fritsch-Carlson harmonic mean with zero-clamping at extrema.
		var $tangents = List.with_capacity(n)
		$tangents = $tangents.append(s_list.get(0) ?? 0.0)
		var $k = 1.U64
		while $k + 1 < n {
			s0 = s_list.get($k - 1) ?? 0.0
			s1 = s_list.get($k) ?? 0.0
			m =
				if s0 * s1 <= 0.0 {
					0.0
				} else {
					h0 = dx_list.get($k - 1) ?? 1.0
					h1 = dx_list.get($k) ?? 1.0
					w1 = 2.0 * h1 + h0
					w2 = h1 + 2.0 * h0
					(w1 + w2) / (w1 / s0 + w2 / s1)
				}
			$tangents = $tangents.append(m)
			$k = $k + 1
		}
		$tangents = $tangents.append(s_list.last() ?? 0.0)
		m_list = $tangents

		var $els = List.with_capacity(n)
		$els = $els.append(MoveTo(p0.x, p0.y))
		var $seg = 0.U64
		while $seg + 1 < n {
			a = points.get($seg) ?? p0
			b = points.get($seg + 1) ?? a
			h = dx_list.get($seg) ?? 0.0
			m0 = m_list.get($seg) ?? 0.0
			m1 = m_list.get($seg + 1) ?? 0.0
			c1x = a.x.to_f64() + h / 3.0
			c1y = a.y.to_f64() + m0 * h / 3.0
			c2x = b.x.to_f64() - h / 3.0
			c2y = b.y.to_f64() - m1 * h / 3.0
			$els = $els.append(CubicTo(c1x.to_f32_wrap(), c1y.to_f32_wrap(), c2x.to_f32_wrap(), c2y.to_f32_wrap(), b.x, b.y))
			$seg = $seg + 1
		}
		$els
	}

	## Open polyline with step interpolation (`Before`, `After`, or `Middle`).
	step_curve : List({ x : F32, y : F32 }), [Before, After, Middle] -> List(Geometry.PathEl)
	step_curve = |points, mode| {
		n = points.len()
		if n == 0 {
			return []
		}
		p0 = points.get(0) ?? { x: 0.0, y: 0.0 }
		var $els = [MoveTo(p0.x, p0.y)]
		var $i = 0.U64
		while $i + 1 < n {
			a = points.get($i) ?? p0
			b = points.get($i + 1) ?? a
			match mode {
				Before => {
					$els = $els.append(LineTo(a.x, b.y)).append(LineTo(b.x, b.y))
				}
				After => {
					$els = $els.append(LineTo(b.x, a.y)).append(LineTo(b.x, b.y))
				}
				Middle => {
					mid_x = (a.x + b.x) * 0.5
					$els = $els.append(LineTo(mid_x, a.y)).append(LineTo(mid_x, b.y)).append(LineTo(b.x, b.y))
				}
			}
			$i = $i + 1
		}
		$els
	}

	## Filled triangular arrowhead with apex at `(tip_x, tip_y)` pointing along `angle_rad`.
	arrow_head : ArrowHeadProps -> List(Geometry.PathEl)
	arrow_head = |{ tip_x, tip_y, angle_rad, length, half_width }| {
		c = angle_rad.to_f64().cos()
		s = angle_rad.to_f64().sin()
		l = length.to_f64()
		hw = half_width.to_f64()
		bx = tip_x.to_f64() - c * l
		by = tip_y.to_f64() - s * l
		lx = bx - s * hw
		ly = by + c * hw
		rx = bx + s * hw
		ry = by - c * hw
		[
			MoveTo(tip_x, tip_y),
			LineTo(lx.to_f32_wrap(), ly.to_f32_wrap()),
			LineTo(rx.to_f32_wrap(), ry.to_f32_wrap()),
			Close,
		]
	}

	## Distinct marker shapes for scatter plots, legends, and WCAG 1.4.1 redundant encoding.
	MarkerShape : [CircleMarker, SquareMarker, DiamondMarker, TriangleUpMarker, TriangleDownMarker, CrossMarker]

	## Prebuilt unit-box (`[-0.5..0.5]`) marker geometry for `Canvas` `Symbols` layers.
	marker_geometry : MarkerShape -> Geometry
	marker_geometry = |shape| match shape {
		CircleMarker => Geometry.unit_circle
		SquareMarker => Geometry.unit_square
		DiamondMarker =>
			Geometry.build([
				{
					id: 0,
					path: [MoveTo(0.0, -0.5), LineTo(0.5, 0.0), LineTo(0.0, 0.5), LineTo(-0.5, 0.0), Close],
				},
			]) ?? Geometry.unit_square
		TriangleUpMarker =>
			Geometry.build([
				{
					id: 0,
					path: [MoveTo(0.0, -0.5), LineTo(0.5, 0.45), LineTo(-0.5, 0.45), Close],
				},
			]) ?? Geometry.unit_square
		TriangleDownMarker =>
			Geometry.build([
				{
					id: 0,
					path: [MoveTo(-0.5, -0.45), LineTo(0.5, -0.45), LineTo(0.0, 0.5), Close],
				},
			]) ?? Geometry.unit_square
		CrossMarker =>
			Geometry.build([
				{
					id: 0,
					path: [
						MoveTo(-0.18, -0.5),
						LineTo(0.18, -0.5),
						LineTo(0.18, -0.18),
						LineTo(0.5, -0.18),
						LineTo(0.5, 0.18),
						LineTo(0.18, 0.18),
						LineTo(0.18, 0.5),
						LineTo(-0.18, 0.5),
						LineTo(-0.18, 0.18),
						LineTo(-0.5, 0.18),
						LineTo(-0.5, -0.18),
						LineTo(-0.18, -0.18),
						Close,
					],
				},
			]) ?? Geometry.unit_square
	}

	# --- Reactive Interaction State Machines ---

	## Snapped crosshair coordinates shared across synchronized panels.
	CrosshairPoint := {
		x_world : F64,
		y_world : F64,
		x_dip : F32,
		y_dip : F32,
		snapped_x : F64,
		snapped_index : U64,
	}.{
		is_eq : _
	}

	## Reactive crosshair state: inactive or tracking a [CrosshairPoint].
	CrosshairState : [NoCrosshair, ActiveCrosshair(CrosshairPoint)]

	## O(log N) binary search snapping a hovered world X value to the nearest sorted datum.
	snap_nearest_x : List(F64), F64 -> Try({ index : U64, x : F64 }, [Empty])
	snap_nearest_x = |xs, target| {
		n = xs.len()
		if n == 0 {
			return Err(Empty)
		}
		if n == 1 {
			return Ok({ index: 0, x: xs.get(0) ?? target })
		}
		var $lo = 0.U64
		var $hi = n
		while $lo < $hi {
			mid = $lo + ($hi - $lo) // 2
			val = xs.get(mid) ?? target
			if val < target {
				$lo = mid + 1
			} else {
				$hi = mid
			}
		}
		if $lo == 0 {
			Ok({ index: 0, x: xs.get(0) ?? target })
		} else if $lo >= n {
			Ok({ index: n - 1, x: xs.get(n - 1) ?? target })
		} else {
			prev = xs.get($lo - 1) ?? target
			curr = xs.get($lo) ?? target
			if (target - prev).abs() <= (curr - target).abs() {
				Ok({ index: $lo - 1, x: prev })
			} else {
				Ok({ index: $lo, x: curr })
			}
		}
	}

	## Screen-space crosshair hairline and snapped series-point highlight rings.
	## Paints uncached above world layers so cached world layers stay valid.
	crosshair_layers : PlotFrame, Signal(ctx, CrosshairState), Signal(ctx, List({ y_dip : F32, token : Str })) -> List(Canvas.Layer(ctx))
	crosshair_layers = |frame, state_sig, markers_sig|
		ChartCore.crosshair_layers_s(Engine.const(frame), state_sig, markers_sig)

	## Reactive screen-space crosshair line and marker layers tracking a `PlotFrame` signal.
	crosshair_layers_s : Signal(ctx, PlotFrame), Signal(ctx, CrosshairState), Signal(ctx, List({ y_dip : F32, token : Str })) -> List(Canvas.Layer(ctx))
	crosshair_layers_s = |frame_sig, state_sig, markers_sig| {
		line_cols = { f: frame_sig, st: state_sig }.Engine.Signal.map(
			|{ f, st }| match st {
				NoCrosshair => { x: [], y: [], runs: [] }
				ActiveCrosshair(pt) => { x: [pt.x_dip, pt.x_dip], y: [f.plot.y, f.plot.y + f.plot.h], runs: [2.U32] }
			},
		)
		ring_cols = { state: state_sig, markers: markers_sig }.Engine.Signal.map(
			|{ state, markers }| match state {
				NoCrosshair => { x: [], y: [], fills: [] }
				ActiveCrosshair(pt) => {
					x: markers.map(|_| pt.x_dip),
					y: markers.map(|m| m.y_dip),
					fills: markers.map(|m| Token(m.token)),
				}
			},
		)
		[
			Primitive.LayerProps.{
				key: "crosshair-line",
				kind: Lines({
					x: line_cols.map(|c| c.x),
					y: line_cols.map(|c| c.y),
					runs: line_cols.map(|c| c.runs),
				}),
				stroke: Same(Engine.const(Token("@viz.crosshair"))),
				stroke_width: Same(Engine.const(1.0)),
				dash: [4.0, 3.0],
				space: ScreenSpace,
			},
			Primitive.LayerProps.{
				key: "crosshair-dots",
				kind: Symbols({
					symbol: Engine.const(InlineGeometry(Geometry.unit_circle)),
					x: ring_cols.map(|c| c.x),
					y: ring_cols.map(|c| c.y),
					size: Same(Engine.const(8.0)),
					size_space: Screen,
				}),
				fill: PerMark(ring_cols.map(|c| c.fills)),
				stroke: Same(Engine.const(Token("@card.default"))),
				stroke_width: Same(Engine.const(2.0)),
				space: ScreenSpace,
			},
		]
	}

	## Compute a coordinate `Ui.AnchorRect` for a click-through Fluent Acrylic
	## tooltip tracking the active crosshair.
	crosshair_anchor : PlotFrame, CrosshairState -> [NoAnchor, Anchor(FluentOverlays.AnchorRect)]
	crosshair_anchor = |frame, state| match state {
		NoCrosshair => NoAnchor
		ActiveCrosshair(pt) => {
			clamped_x = pt.x_dip.max(frame.plot.x).min(frame.plot.x + frame.plot.w)
			clamped_y = pt.y_dip.max(frame.plot.y).min(frame.plot.y + frame.plot.h)
			Anchor(FluentOverlays.AnchorRect.{ x: clamped_x, y: clamped_y, w: 0.0, h: 0.0 })
		}
	}

	## World-space range selected by a rectangular brush drag.
	BrushRange := {
		axis : Canvas.BrushAxis,
		x0 : F64,
		x1 : F64,
		y0 : F64,
		y1 : F64,
	}.{
		is_eq : _
	}

	## State machine for interactive rectangular brush selection.
	BrushSelection : [NoBrush, Brushing(BrushRange), Brushed(BrushRange)]

	## Advance a [BrushSelection] state machine from a host [Canvas.BrushEvent].
	step_brush : BrushSelection, Canvas.BrushEvent -> BrushSelection
	step_brush = |_current, ev| {
		range = BrushRange.{
			axis: ev.axis,
			x0: ev.world.x.to_f64(),
			x1: (ev.world.x + ev.world.w).to_f64(),
			y0: ev.world.y.to_f64(),
			y1: (ev.world.y + ev.world.h).to_f64(),
		}
		match ev.phase {
			Begin | Update => Brushing(range)
			End => Brushed(range)
			Cancel => NoBrush
		}
	}

	## Convert a committed [BrushRange] inside `home` world bounds into a target
	## [Canvas.Viewport] honoring `lock` (`Both`, `X`, or `Y`) for brush-to-zoom.
	## Zoom clamps to `1.0..=256.0`; non-positive `home` bounds return
	## `Canvas.viewport_rest`. Use `ChartCore.viewport_for_brush_clamped` when the canvas
	## enforces a tighter zoom range (e.g., `max_zoom: 16.0`).
	viewport_for_brush : BrushRange, Geometry.WorldRect, Canvas.AxisLock -> Canvas.Viewport
	viewport_for_brush = |range, home, lock|
		ChartCore.viewport_for_brush_clamped(range, home, lock, { min_zoom: 1.0, max_zoom: 256.0 })

	## Convert a committed [BrushRange] inside `home` world bounds into a target
	## [Canvas.Viewport] honoring `lock` (`Both`, `X`, or `Y`) and explicit
	## `{ min_zoom, max_zoom }` bounds. Non-positive `home` bounds return
	## `Canvas.viewport_rest`.
	viewport_for_brush_clamped : BrushRange, Geometry.WorldRect, Canvas.AxisLock, { min_zoom : F64, max_zoom : F64 } -> Canvas.Viewport
	viewport_for_brush_clamped = |range, home, lock, bounds| {
		hw = home.w.to_f64()
		hh = home.h.to_f64()
		if hw <= 0.0 or hh <= 0.0 {
			return Canvas.viewport_rest
		}
		lo = if (bounds.min_zoom.is_finite() and bounds.min_zoom > 0.0) bounds.min_zoom else 1.0
		hi = if (bounds.max_zoom.is_finite() and bounds.max_zoom >= lo) bounds.max_zoom else lo
		bw = (range.x1 - range.x0).abs()
		bh = (range.y1 - range.y0).abs()
		home_cx = home.x.to_f64() + hw * 0.5
		home_cy = home.y.to_f64() + hh * 0.5
		(sx, tx) =
			if lock == Y or bw <= 1.0e-9 {
				(1.0, 0.0)
			} else {
				s = (hw / bw).max(lo).min(hi)
				cx = (range.x0 + range.x1) * 0.5
				(s, home_cx - cx * s)
			}
		(sy, ty) =
			if lock == X or bh <= 1.0e-9 {
				(1.0, 0.0)
			} else {
				s = (hh / bh).max(lo).min(hi)
				cy = (range.y0 + range.y1) * 0.5
				(s, home_cy - cy * s)
			}
		Geometry.Viewport.{
			tx: tx.to_f32_wrap(),
			ty: ty.to_f32_wrap(),
			scale_x: sx.to_f32_wrap(),
			scale_y: sy.to_f32_wrap(),
		}
	}

	## Clamp an existing [Canvas.Viewport]'s `scale_x` and `scale_y` to
	## `{ min_zoom, max_zoom }` while preserving the focal world center of `home`.
	clamp_viewport_zoom : Canvas.Viewport, Geometry.WorldRect, { min_zoom : F64, max_zoom : F64 } -> Canvas.Viewport
	clamp_viewport_zoom = |vp, home, bounds| {
		hw = home.w.to_f64()
		hh = home.h.to_f64()
		if hw <= 0.0 or hh <= 0.0 {
			return Canvas.viewport_rest
		}
		lo = if (bounds.min_zoom.is_finite() and bounds.min_zoom > 0.0) bounds.min_zoom else 1.0
		hi = if (bounds.max_zoom.is_finite() and bounds.max_zoom >= lo) bounds.max_zoom else lo
		home_cx = home.x.to_f64() + hw * 0.5
		home_cy = home.y.to_f64() + hh * 0.5
		old_sx = vp.scale_x.to_f64()
		old_sy = vp.scale_y.to_f64()
		new_sx = (if (old_sx.is_finite() and old_sx > 0.0) old_sx else 1.0).max(lo).min(hi)
		new_sy = (if (old_sy.is_finite() and old_sy > 0.0) old_sy else 1.0).max(lo).min(hi)
		new_tx =
			if old_sx > 0.0 and (new_sx - old_sx).abs() > 1.0e-9 {
				cx = (home_cx - vp.tx.to_f64()) / old_sx
				home_cx - cx * new_sx
			} else {
				vp.tx.to_f64()
			}
		new_ty =
			if old_sy > 0.0 and (new_sy - old_sy).abs() > 1.0e-9 {
				cy = (home_cy - vp.ty.to_f64()) / old_sy
				home_cy - cy * new_sy
			} else {
				vp.ty.to_f64()
			}
		Geometry.Viewport.{
			tx: new_tx.to_f32_wrap(),
			ty: new_ty.to_f32_wrap(),
			scale_x: new_sx.to_f32_wrap(),
			scale_y: new_sy.to_f32_wrap(),
		}
	}

	## Interactive legend series visibility state (toggle individual series or solo one).
	SeriesVisibility := {
		hidden : Set(Str),
	}.{
		is_eq : _

		## Initial state where every series is visible.
		all_visible : SeriesVisibility
		all_visible = SeriesVisibility.{ hidden: Set.empty() }

		## True if `key` is currently visible.
		is_visible : SeriesVisibility, Str -> Bool
		is_visible = |vis, key| !vis.hidden.contains(key)

		## Toggle `key` between visible and hidden.
		toggle : SeriesVisibility, Str -> SeriesVisibility
		toggle = |vis, key|
			if vis.hidden.contains(key) {
				SeriesVisibility.{ hidden: set_remove(vis.hidden, key) }
			} else {
				SeriesVisibility.{ hidden: vis.hidden.insert(key) }
			}

		## Isolate `key` (hiding every other key in `all_keys`), or restore all if
		## `key` is already the only visible series.
		solo : SeriesVisibility, Str, List(Str) -> SeriesVisibility
		solo = |vis, key, all_keys| {
			others = all_keys.keep_if(|k| k != key)
			already_solo = vis.is_visible(key) and others.all(|k| !vis.is_visible(k))
			if already_solo {
				SeriesVisibility.all_visible
			} else {
				SeriesVisibility.{ hidden: Set.from_list(others) }
			}
		}
	}

	# --- Theme-Aware Palette & Redundant Encodings ---

	## Series visual channel binding: host `@viz.*` token, light/dark fallback RGBA
	## colors (for pure SVG/PDF export), stroke dash pattern, and marker shape.
	SeriesChannel := {
		token : Str,
		fallback_light : Canvas.Rgba,
		fallback_dark : Canvas.Rgba,
		dash : List(F32) ?? [],
		marker : MarkerShape ?? CircleMarker,
	}.{
		is_eq : _
	}

	## Okabe-Ito color-blind-safe visual channel for series `index` (`@viz.1`..`@viz.8`),
	## cycling cleanly past 8 with redundant dash and marker shape variation (WCAG 1.4.1).
	series_channel : U64 -> SeriesChannel
	series_channel = |index| {
		hue_idx = index.rem_by(8)
		cycle = index // 8
		light_viz = FluentTokens.default_light.data_viz
		dark_viz = FluentTokens.default_dark.data_viz
		token = "@viz.${(hue_idx + 1).to_str()}"
		fallback_light = FluentTokens.categorical(light_viz, hue_idx)
		fallback_dark = FluentTokens.categorical(dark_viz, hue_idx)
		dash = match cycle.rem_by(4) {
			0 => []
			1 => [6.0, 3.0]
			2 => [2.0, 2.0]
			_ => [8.0, 3.0, 2.0, 3.0]
		}
		marker = match index.rem_by(6) {
			0 => CircleMarker
			1 => SquareMarker
			2 => DiamondMarker
			3 => TriangleUpMarker
			4 => TriangleDownMarker
			_ => CrossMarker
		}
		SeriesChannel.{ token, fallback_light, fallback_dark, dash, marker }
	}

	# --- VectorScene IR & Deterministic SVG Export ---

	## Stroke style for a pure [VectorPaint].
	VectorStroke := {
		color : Canvas.Rgba,
		width : F32,
		dash : List(F32) ?? [],
		cap : Canvas.StrokeCap ?? Butt,
		join : Canvas.StrokeJoin ?? Miter,
	}.{
		is_eq : _
	}

	## Fill, stroke, and opacity styling for a pure [VectorItem].
	VectorPaint := {
		fill : [NoFill, SolidFill(Canvas.Rgba), GradientFill(Canvas.Gradient)] ?? NoFill,
		stroke : [NoStroke, SolidStroke(VectorStroke)] ?? NoStroke,
		opacity : F32 ?? 1.0,
	}.{
		is_eq : _
	}

	## Rectangle geometry for `VRect` in [VectorItem].
	VRectProps := { x : F32, y : F32, w : F32, h : F32, radius : F32 ?? 0.0, paint : VectorPaint }.{
		is_eq : _
	}

	## Path geometry for `VPath` in [VectorItem].
	VPathProps := { elements : List(Geometry.PathEl), fill_rule : Canvas.FillRule ?? NonZero, paint : VectorPaint }.{
		is_eq : _
	}

	## Text geometry for `VText` in [VectorItem].
	VTextProps := {
		x : F32,
		y : F32,
		text : Str,
		font_family : Str,
		font_size : F32,
		font_weight : U16 ?? 400,
		color : Canvas.Rgba,
		anchor : Canvas.LabelAnchor ?? Center,
		rotation_rad : F32 ?? 0.0,
	}.{
		is_eq : _
	}

	## Pure vector drawing primitive with zero `Engine` or Win32 coupling.
	VectorItem := [
		VRect(VRectProps),
		VPolyline({ points : List({ x : F32, y : F32 }), paint : VectorPaint }),
		VPath(VPathProps),
		VCircle({ cx : F32, cy : F32, r : F32, paint : VectorPaint }),
		VText(VTextProps),
		VClipGroup({ clip : PlotRect, children : List(VectorItem) }),
	].{
		is_eq : _
	}

	## Signal-free geometric scene IR consumed by [Core.emit_svg] and
	## external PDF emitters such as `roc-pdf`.
	VectorScene := {
		width : F32,
		height : F32,
		title : Str,
		description : Str,
		background : [NoBg, SolidBg(Canvas.Rgba)] ?? NoBg,
		items : List(VectorItem),

		## Optional semantic table. Only include values intended for export.
		columns : List(Str) ?? [],
		metadata : List({ key : Str, label : Str, cells : List(Str) }) ?? [],
	}.{
		is_eq : _
	}

	## Options controlling deterministic SVG 1.1/2.0 serialization.
	SvgOptions := {
		xml_declaration : Bool ?? Bool.True,
		include_aria : Bool ?? Bool.True,
		precision : U8 ?? 2,

		## Scale the SVG viewport, leaving the geometry, typography and viewBox unchanged.
		output_scale : F32 ?? 1.0,
	}.{
		is_eq : _
	}

	## Emit standalone, deterministic, XML-escaped SVG markup from a
	## [VectorScene]. `precision` clamps to `6` decimal places; when
	## `include_aria` is `True`, adds `role="img"`, `aria-label`, `<title>`, and
	## `<desc>`.
	emit_svg : VectorScene, SvgOptions -> Str
	emit_svg = |scene, opts| {
		prec = opts.precision.min(6)
		w_str = svg_num(scene.width, prec)
		h_str = svg_num(scene.height, prec)
		w = scene.width * opts.output_scale
		h = scene.height * opts.output_scale
		valid = w > 0 and h > 0 and w.is_finite() and h.is_finite()
		viewport_width = if (valid) svg_num(w, prec) else w_str
		viewport_height = if (valid) svg_num(h, prec) else h_str
		header = if (opts.xml_declaration) "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" else ""
		aria_attrs =
			if opts.include_aria {
				label_attr = if (scene.title.is_empty()) "" else " aria-label=\"${xml_escape(scene.title)}\""
				" role=\"img\"${label_attr}"
			} else {
				""
			}
		open_svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"${viewport_width}\" height=\"${viewport_height}\" viewBox=\"0 0 ${w_str} ${h_str}\"${aria_attrs}>"
		var $defs = []
		var $next_id = 1.U64
		var $body = []
		if opts.include_aria and !scene.title.is_empty() {
			$body = $body.append("  <title>${xml_escape(scene.title)}</title>")
		}
		if opts.include_aria and !scene.description.is_empty() {
			$body = $body.append("  <desc>${xml_escape(scene.description)}</desc>")
		}
		if !scene.metadata.is_empty() {
			$body = $body.append("  <metadata><table xmlns=\"urn:roc:chart-table:1\">")
			for name in scene.columns {
				$body = $body.append("    <column>${xml_escape(name)}</column>")
			}
			for row in scene.metadata {
				cells = Str.join_with(row.cells.map(|cell| "<cell>${xml_escape(cell)}</cell>"), "")
				$body = $body.append("    <row key=\"${xml_escape(row.key)}\" label=\"${xml_escape(row.label)}\">${cells}</row>")
			}
			$body = $body.append("  </table></metadata>")
		}
		match scene.background {
			NoBg => {}
			SolidBg(c) => {
				$body = $body.append("  <rect x=\"0\" y=\"0\" width=\"${w_str}\" height=\"${h_str}\" fill=\"${svg_color(c)}\"${svg_opacity_attr("fill-opacity", c.a)}/>")
			}
		}
		rendered = render_svg_items(scene.items, prec, $defs, $next_id, "  ")
		$defs = rendered.defs
		$body = $body.concat(rendered.lines)
		defs_block =
			if $defs.is_empty() {
				""
			} else {
				"  <defs>\n${Str.join_with($defs, "\n")}\n  </defs>\n"
			}
		body_block = if ($body.is_empty()) "" else "${Str.join_with($body, "\n")}\n"
		"${header}${open_svg}\n${defs_block}${body_block}</svg>"
	}
}

# ---------------------------------------------------------------------------
# Internal scale representation

BandData : {
	categories : List(Str),
	padding_inner : F64,
	padding_outer : F64,
	align : F64,
	is_point : Bool,
	r0 : F64,
	r1 : F64,
}

ScaleInternal : [
	LinearInner({ min : F64, max : F64, clamp : Bool, r0 : F64, r1 : F64 }),
	LogInner({ min : F64, max : F64, base : F64, clamp : Bool, r0 : F64, r1 : F64 }),
	SymLogInner({ min : F64, max : F64, threshold : F64, clamp : Bool, r0 : F64, r1 : F64 }),
	PowInner({ min : F64, max : F64, exponent : F64, clamp : Bool, r0 : F64, r1 : F64 }),
	TimeInner({ start_ms : I64, end_ms : I64, offset_minutes : I32, clamp : Bool, r0 : F64, r1 : F64 }),
	BandInner(BandData),
	QuantizeInner({ min : F64, max : F64, bins : U64, r0 : F64, r1 : F64 }),
	ThresholdInner({ thresholds : List(F64), r0 : F64, r1 : F64 }),
	DivergingInner({ min : F64, mid : F64, max : F64, r0 : F64, r1 : F64 }),
]

# ---------------------------------------------------------------------------
# Pure IEEE-754 math helpers

ln2 : F64
ln2 = 0.6931471805599453

ln10 : F64
ln10 = 2.302585092994046

sqrt_half : F64
sqrt_half = 0.7071067811865476

sqrt_two : F64
sqrt_two = 1.4142135623730951

floor_f64 : F64 -> F64
floor_f64 = |x| {
	if !x.is_finite() or x.abs() >= 4_503_599_627_370_496.0 {
		return x
	}
	r = x.round_to_i64_try() ?? 0
	if (r.to_f64() > x) (r - 1).to_f64() else r.to_f64()
}

ceil_f64 : F64 -> F64
ceil_f64 = |x| {
	if !x.is_finite() or x.abs() >= 4_503_599_627_370_496.0 {
		return x
	}
	r = x.round_to_i64_try() ?? 0
	if (r.to_f64() < x) (r + 1).to_f64() else r.to_f64()
}

floor_non_neg_i64 : F64 -> I64
floor_non_neg_i64 = |x| {
	if !x.is_finite() or x <= 0.0 {
		return 0
	}
	r = x.round_to_i64_try() ?? 0
	if (r.to_f64() > x) r - 1 else r
}

## Natural logarithm for positive finite F64 with full 53-bit precision.
ln_f64 : F64 -> F64
ln_f64 = |x| {
	if x <= 0.0 or !x.is_finite() {
		return 0.0 / 0.0
	}
	var $m = x
	var $k = 0.I64
	while $m >= sqrt_two {
		$m = $m * 0.5
		$k = $k + 1
	}
	while $m < sqrt_half {
		$m = $m * 2.0
		$k = $k - 1
	}
	y = ($m - 1.0) / ($m + 1.0)
	y2 = y * y
	# 2 * y * (1 + y^2/3 + y^4/5 + ... + y^14/15)
	var $term = y
	var $sum = y
	var $denom = 3.0
	var $i = 0.U8
	while $i < 8 {
		$term = $term * y2
		$sum = $sum + $term / $denom
		$denom = $denom + 2.0
		$i = $i + 1
	}
	$k.to_f64() * ln2 + 2.0 * $sum
}

## Exponential e^x for finite F64 with full 53-bit precision.
exp_f64 : F64 -> F64
exp_f64 = |x| {
	if !x.is_finite() {
		return if (x > 0.0) 1.0 / 0.0 else 0.0
	}
	if x > 709.0 {
		return 1.0 / 0.0
	}
	if x < -709.0 {
		return 0.0
	}
	k = (x / ln2).round_to_i64_try() ?? 0
	r = x - k.to_f64() * ln2
	var $term = 1.0
	var $sum = 1.0
	var $i = 1.U8
	while $i <= 14 {
		$term = $term * r / $i.to_f64()
		$sum = $sum + $term
		$i = $i + 1
	}
	scale_pow2($sum, k)
}

scale_pow2 : F64, I64 -> F64
scale_pow2 = |val, k| {
	var $acc = val
	var $rem = k
	while $rem >= 32 {
		$acc = $acc * 4_294_967_296.0
		$rem = $rem - 32
	}
	while $rem > 0 {
		$acc = $acc * 2.0
		$rem = $rem - 1
	}
	while $rem <= -32 {
		$acc = $acc / 4_294_967_296.0
		$rem = $rem + 32
	}
	while $rem < 0 {
		$acc = $acc * 0.5
		$rem = $rem + 1
	}
	$acc
}

log10_f64 : F64 -> F64
log10_f64 = |x| ln_f64(x) / ln10

log_base_f64 : F64, F64 -> F64
log_base_f64 = |x, base| ln_f64(x) / ln_f64(base)

pow10_i64 : I64 -> F64
pow10_i64 = |exp| {
	if exp == 0 {
		return 1.0
	}
	neg = exp < 0
	var $n = if (neg) (0 - exp).min(300) else exp.min(300)
	var $base = 10.0
	var $acc = 1.0
	while $n > 0 {
		if $n.rem_by(2) == 1 {
			$acc = $acc * $base
		}
		$base = $base * $base
		$n = $n // 2
	}
	if (neg) 1.0 / $acc else $acc
}

signed_pow : F64, F64 -> F64
signed_pow = |x, p|
	if x == 0.0 {
		0.0
	} else if x < 0.0 {
		0.0 - exp_f64(p * ln_f64(0.0 - x))
	} else {
		exp_f64(p * ln_f64(x))
	}

symlog_fwd : F64, F64 -> F64
symlog_fwd = |x, c| {
	a = (x / c).abs()
	s = if (x < 0.0) -1.0 else 1.0
	s * ln_f64(a + (a * a + 1.0).sqrt())
}

symlog_inv : F64, F64 -> F64
symlog_inv = |y, c| c * (exp_f64(y) - exp_f64(0.0 - y)) * 0.5

safe_norm : F64, F64, F64 -> F64
safe_norm = |v, a, b| {
	span = b - a
	if (span.abs() <= 1.0e-300) 0.5 else (v - a) / span
}

clamp_unit : F64 -> F64
clamp_unit = |t| t.max(0.0).min(1.0)

lerp : F64, F64, F64 -> F64
lerp = |a, b, t| a + (b - a) * t

diverging_norm : F64, F64, F64, F64 -> F64
diverging_norm = |value, min, mid, max|
	if (max >= min and value <= mid) or (max < min and value >= mid) {
		safe_norm(value, min, mid) * 0.5
	} else {
		0.5 + safe_norm(value, mid, max) * 0.5
	}

quantize_bucket : F64, F64, F64, U64 -> U64
quantize_bucket = |value, min, max, bins| {
	if bins <= 1 {
		return 0
	}
	u = clamp_unit(safe_norm(value, min, max))
	idx = floor_non_neg_i64(u * bins.to_f64())
	idx.max(0).min(bins.to_i64_wrap() - 1).to_u64_wrap()
}

threshold_bucket : F64, List(F64) -> U64
threshold_bucket = |value, thresholds| {
	var $idx = 0.U64
	for t in thresholds {
		if value < t {
			return $idx
		}
		$idx = $idx + 1
	}
	$idx
}

band_metrics : BandData -> { start : F64, step : F64, bw : F64 }
band_metrics = |b| {
	n = b.categories.len().to_f64()
	span = b.r1 - b.r0
	if b.is_point {
		denom = (n - 1.0 + 2.0 * b.padding_outer).max(1.0)
		step = span / denom
		start = b.r0 + b.padding_outer * step
		{ start, step, bw: 0.0 }
	} else {
		denom = (n - b.padding_inner + 2.0 * b.padding_outer).max(1.0e-9)
		step = span / denom
		bw = step * (1.0 - b.padding_inner)
		leftover = span - step * (n - b.padding_inner)
		start = b.r0 + leftover * b.align
		{ start, step, bw }
	}
}

band_pos : BandData, U64 -> F64
band_pos = |b, idx| {
	m = band_metrics(b)
	m.start + idx.to_f64() * m.step
}

# ---------------------------------------------------------------------------
# Nice ticks & time ticks

nice_step_for_span : F64, U64 -> F64
nice_step_for_span = |span, target_count| {
	safe_span = if (span.abs() <= 1.0e-12) 2.0 else span.abs()
	raw = safe_span / (target_count.max(2) - 1).to_f64()
	exp = floor_f64(log10_f64(raw)).round_to_i64_try() ?? 0
	mag = pow10_i64(exp)
	candidates = [1.0, 2.0, 2.5, 5.0, 10.0]
	var $best_step = mag
	var $best_err = F64.highest
	for q in candidates {
		step = q * mag
		ticks_est = safe_span / step + 1.0
		err = (ticks_est - target_count.to_f64()).abs()
		if err < $best_err {
			$best_err = err
			$best_step = step
		}
	}
	$best_step
}

nice_linear_bounds : F64, F64, U64 -> (F64, F64)
nice_linear_bounds = |a, b, target_count| {
	reversed = a > b
	lo0 = if (reversed) b else a
	hi0 = if (reversed) a else b
	(lo, hi) =
		if (hi0 - lo0).abs() <= 1.0e-12 {
			if (lo0 == 0.0) (0.0, 1.0) else (lo0 - 1.0, lo0 + 1.0)
		} else {
			(lo0, hi0)
		}
	step = nice_step_for_span(hi - lo, target_count)
	nlo = floor_f64(lo / step) * step
	nhi = ceil_f64(hi / step) * step
	if (reversed) (nhi, nlo) else (nlo, nhi)
}

generate_linear_ticks : ChartCore.Scale, F64, F64, U64 -> List(ChartCore.Tick)
generate_linear_ticks = |scale, a, b, target_count| {
	lo0 = a.min(b)
	hi0 = a.max(b)
	(lo, hi) =
		if (hi0 - lo0).abs() <= 1.0e-12 {
			if (lo0 == 0.0) (0.0, 1.0) else (lo0 - 1.0, lo0 + 1.0)
		} else {
			(lo0, hi0)
		}
	step = nice_step_for_span(hi - lo, target_count)
	start = ceil_f64(lo / step - 1.0e-9) * step
	var $ticks = []
	var $v = start
	var $guard = 0.U64
	while $v <= hi + step * 1.0e-6 and $guard < 64 {
		clean_v = if ($v.abs() < step * 1.0e-9) 0.0 else $v
		$ticks = $ticks.append(
			ChartCore.Tick.{
				value: clean_v,
				position: ChartCore.Scale.forward(scale, clean_v).to_f32_wrap(),
				label: format_tick_number(clean_v, step),
				is_major: Bool.True,
			},
		)
		$v = $v + step
		$guard = $guard + 1
	}
	$ticks
}

generate_log_ticks : ChartCore.Scale, F64, F64, F64 -> List(ChartCore.Tick)
generate_log_ticks = |scale, a, b, base| {
	lo = a.min(b).max(1.0e-300)
	hi = a.max(b).max(lo)
	e_lo = floor_f64(log_base_f64(lo, base)).round_to_i64_try() ?? 0
	e_hi = ceil_f64(log_base_f64(hi, base)).round_to_i64_try() ?? e_lo
	include_subs = (e_hi - e_lo) <= 2 and (base - 10.0).abs() < 1.0e-6
	var $ticks = []
	var $e = e_lo
	var $guard = 0.U64
	while $e <= e_hi and $guard < 64 {
		decade = exp_f64($e.to_f64() * ln_f64(base))
		if decade >= lo * 0.9999 and decade <= hi * 1.0001 {
			$ticks = $ticks.append(
				ChartCore.Tick.{
					value: decade,
					position: ChartCore.Scale.forward(scale, decade).to_f32_wrap(),
					label: format_tick_number(decade, decade),
					is_major: Bool.True,
				},
			)
		}
		if include_subs {
			for mult in [2.0, 5.0] {
				sub = decade * mult
				if sub >= lo * 0.9999 and sub <= hi * 1.0001 {
					$ticks = $ticks.append(
						ChartCore.Tick.{
							value: sub,
							position: ChartCore.Scale.forward(scale, sub).to_f32_wrap(),
							label: format_tick_number(sub, sub),
							is_major: Bool.False,
						},
					)
				}
			}
		}
		$e = $e + 1
		$guard = $guard + 1
	}
	$ticks
}

select_time_step : I64, U64 -> (I64, Format.TimeTickUnit)
select_time_step = |span_ms, target_count| {
	abs_span = if (span_ms < 0) 0 - span_ms else span_ms
	candidates = [
		(1_000.I64, Second),
		(5_000.I64, Second),
		(15_000.I64, Second),
		(30_000.I64, Second),
		(60_000.I64, Minute),
		(300_000.I64, Minute),
		(900_000.I64, Minute),
		(1_800_000.I64, Minute),
		(3_600_000.I64, Hour),
		(10_800_000.I64, Hour),
		(21_600_000.I64, Hour),
		(43_200_000.I64, Hour),
		(86_400_000.I64, Day),
		(604_800_000.I64, Day),
		(2_592_000_000.I64, Month),
		(7_776_000_000.I64, Quarter),
		(31_536_000_000.I64, Year),
		(157_680_000_000.I64, Year),
		(315_360_000_000.I64, Year),
	]
	max_t = target_count.max(2).to_i64_wrap()
	for (step, unit) in candidates {
		if abs_span // step <= max_t {
			return (step, unit)
		}
	}
	(315_360_000_000.I64, Year)
}

generate_time_ticks : ChartCore.Scale, I64, I64, I32, U64 -> List(ChartCore.Tick)
generate_time_ticks = |scale, start_ms, end_ms, offset_minutes, target_count| {
	lo = start_ms.min(end_ms)
	hi = start_ms.max(end_ms)
	if lo == hi {
		return [
			ChartCore.Tick.{
				value: lo.to_f64(),
				position: ChartCore.Scale.forward(scale, lo.to_f64()).to_f32_wrap(),
				label: Format.time_tick(lo, Hour, { offset_minutes: offset_minutes }),
				is_major: Bool.True,
			},
		]
	}
	(step_ms, unit) = select_time_step(hi - lo, target_count)
	offset_ms = offset_minutes.to_i64() * 60_000
	shifted_lo = lo + offset_ms
	first_shifted =
		if shifted_lo.rem_by(step_ms) == 0 {
			shifted_lo
		} else {
			(floor_div_i64(shifted_lo, step_ms) + 1) * step_ms
		}
	var $t = first_shifted - offset_ms
	var $ticks = []
	var $guard = 0.U64
	while $t <= hi and $guard < 64 {
		$ticks = $ticks.append(
			ChartCore.Tick.{
				value: $t.to_f64(),
				position: ChartCore.Scale.forward(scale, $t.to_f64()).to_f32_wrap(),
				label: Format.time_tick($t, unit, { offset_minutes: offset_minutes }),
				is_major: Bool.True,
			},
		)
		$t = $t + step_ms
		$guard = $guard + 1
	}
	$ticks
}

generate_band_ticks : BandData, U64 -> List(ChartCore.Tick)
generate_band_ticks = |b, target_count| {
	n = b.categories.len()
	if n == 0 {
		return []
	}
	m = band_metrics(b)
	stride = if (n > target_count and target_count > 0) (n + target_count - 1) // target_count else 1
	var $ticks = []
	var $i = 0.U64
	while $i < n {
		if $i.rem_by(stride) == 0 {
			label = b.categories.get($i) ?? ""
			pos = m.start + $i.to_f64() * m.step + m.bw * 0.5
			$ticks = $ticks.append(ChartCore.Tick.{ value: $i.to_f64(), position: pos.to_f32_wrap(), label, is_major: Bool.True })
		}
		$i = $i + 1
	}
	$ticks
}

format_tick_number : F64, F64 -> Str
format_tick_number = |value, step| {
	if value.abs() >= 10_000.0 {
		return Format.compact(value, { max_decimals: 1 })
	}
	decimals =
		if step >= 1.0 {
			0.U8
		} else if step >= 0.1 {
			1.U8
		} else if step >= 0.01 {
			2.U8
		} else {
			3.U8
		}
	Format.number(value, { min_decimals: 0, max_decimals: decimals })
}

floor_div_i64 : I64, I64 -> I64
floor_div_i64 = |a, b| {
	q = a // b
	r = a - q * b
	if (r < 0) q - 1 else q
}

# ---------------------------------------------------------------------------
# Sorting, binning & decimation helpers

sort_f64 : List(F64) -> List(F64)
sort_f64 = |items| {
	n = items.len()
	if n <= 1 {
		return items
	}
	mid = n // 2
	left = sort_f64(items.take_first(mid))
	right = sort_f64(items.drop_first(mid))
	merge_f64(left, right)
}

merge_f64 : List(F64), List(F64) -> List(F64)
merge_f64 = |a, b| {
	na = a.len()
	nb = b.len()
	var $out = List.with_capacity(na + nb)
	var $i = 0.U64
	var $j = 0.U64
	while $i < na and $j < nb {
		va = a.get($i) ?? 0.0
		vb = b.get($j) ?? 0.0
		if va <= vb {
			$out = $out.append(va)
			$i = $i + 1
		} else {
			$out = $out.append(vb)
			$j = $j + 1
		}
	}
	while $i < na {
		$out = $out.append(a.get($i) ?? 0.0)
		$i = $i + 1
	}
	while $j < nb {
		$out = $out.append(b.get($j) ?? 0.0)
		$j = $j + 1
	}
	$out
}

quantile_sorted : List(F64), F64 -> F64
quantile_sorted = |sorted, q| {
	n = sorted.len()
	if n == 0 {
		return 0.0
	}
	if n == 1 {
		return sorted.get(0) ?? 0.0
	}
	pos = q.max(0.0).min(1.0) * (n - 1).to_f64()
	lo = floor_non_neg_i64(pos).to_u64_wrap().min(n - 1)
	hi = (lo + 1).min(n - 1)
	frac = pos - lo.to_f64()
	a = sorted.get(lo) ?? 0.0
	b = sorted.get(hi) ?? a
	a + (b - a) * frac
}

sturges_count : U64 -> U64
sturges_count = |n| {
	if n <= 1 {
		return 1
	}
	log2_n = ln_f64(n.to_f64()) / ln2
	(ceil_f64(log2_n).round_to_i64_try() ?? 1).max(0).to_u64_wrap() + 1
}

choose_bin_count : List(F64), F64, F64, ChartCore.BinRule, U64 -> U64
choose_bin_count = |sorted, d_min, d_max, rule, max_b| {
	n = sorted.len()
	span = d_max - d_min
	raw = match rule {
		FixedCount(k) => k.max(1)
		FixedWidth(w) =>
			if w.is_finite() and w > 0.0 {
				(ceil_f64(span / w).round_to_i64_try() ?? 1).max(1).to_u64_wrap()
			} else {
				sturges_count(n)
			}
		Sturges => sturges_count(n)
		FreedmanDiaconis => {
			q1 = quantile_sorted(sorted, 0.25)
			q3 = quantile_sorted(sorted, 0.75)
			iqr = q3 - q1
			if iqr > 0.0 and n > 1 {
				cube_root_n = exp_f64(ln_f64(n.to_f64()) / 3.0)
				h = 2.0 * iqr / cube_root_n
				if (h > 0.0) (ceil_f64(span / h).round_to_i64_try() ?? 1).max(1).to_u64_wrap() else sturges_count(n)
			} else {
				sturges_count(n)
			}
		}
		Scott => {
			mean = sorted.fold(0.0, |acc, v| acc + v) / n.to_f64()
			var_sum = sorted.fold(0.0, |acc, v| acc + (v - mean) * (v - mean))
			sigma = (var_sum / n.to_f64()).sqrt()
			if sigma > 0.0 and n > 1 {
				cube_root_n = exp_f64(ln_f64(n.to_f64()) / 3.0)
				h = 3.49 * sigma / cube_root_n
				if (h > 0.0) (ceil_f64(span / h).round_to_i64_try() ?? 1).max(1).to_u64_wrap() else sturges_count(n)
			} else {
				sturges_count(n)
			}
		}
	}
	raw.max(1).min(max_b)
}

repeat_u64 : U64, U64 -> List(U64)
repeat_u64 = |val, count| {
	var $out = List.with_capacity(count)
	var $i = 0.U64
	while $i < count {
		$out = $out.append(val)
		$i = $i + 1
	}
	$out
}

list_set_u64 : List(U64), U64, U64 -> List(U64)
list_set_u64 = |items, target_idx, value|
	items.map_with_index(|cur, i| if (i == target_idx) value else cur)

lower_bound_x : List(ChartCore.Point2), F64 -> U64
lower_bound_x = |points, target| {
	var $lo = 0.U64
	var $hi = points.len()
	while $lo < $hi {
		mid = $lo + ($hi - $lo) // 2
		px = (points.get(mid) ?? ChartCore.Point2.{ x: target, y: 0.0 }).x
		if px < target {
			$lo = mid + 1
		} else {
			$hi = mid
		}
	}
	$lo
}

upper_bound_x : List(ChartCore.Point2), F64 -> U64
upper_bound_x = |points, target| {
	var $lo = 0.U64
	var $hi = points.len()
	while $lo < $hi {
		mid = $lo + ($hi - $lo) // 2
		px = (points.get(mid) ?? ChartCore.Point2.{ x: target, y: 0.0 }).x
		if px <= target {
			$lo = mid + 1
		} else {
			$hi = mid
		}
	}
	$lo
}

# ---------------------------------------------------------------------------
# Axis column builders

LineColumns : { x : List(F32), y : List(F32), runs : List(U32) }

build_gridline_columns : ChartCore.PlotRect, ChartCore.AxisPlacement, List(ChartCore.Tick) -> LineColumns
build_gridline_columns = |plot, placement, ticks| {
	var $xs = List.with_capacity(ticks.len() * 2)
	var $ys = List.with_capacity(ticks.len() * 2)
	var $runs = List.with_capacity(ticks.len())
	var $count = 0.U32
	for tick in ticks {
		match placement {
			BottomAxis | TopAxis => {
				$xs = $xs.append(tick.position).append(tick.position)
				$ys = $ys.append(plot.y).append(plot.y + plot.h)
			}
			LeftAxis | RightAxis => {
				$xs = $xs.append(plot.x).append(plot.x + plot.w)
				$ys = $ys.append(tick.position).append(tick.position)
			}
		}
		$count = $count + 2
		$runs = $runs.append($count)
	}
	{ x: $xs, y: $ys, runs: $runs }
}

build_axis_rule_columns : ChartCore.PlotRect, ChartCore.AxisPlacement, Bool, Bool, List(ChartCore.Tick) -> LineColumns
build_axis_rule_columns = |plot, placement, show_domain, show_ticks, ticks| {
	var $xs = []
	var $ys = []
	var $runs = []
	var $count = 0.U32
	if show_domain {
		match placement {
			BottomAxis => {
				$xs = $xs.append(plot.x).append(plot.x + plot.w)
				$ys = $ys.append(plot.y + plot.h).append(plot.y + plot.h)
			}
			TopAxis => {
				$xs = $xs.append(plot.x).append(plot.x + plot.w)
				$ys = $ys.append(plot.y).append(plot.y)
			}
			LeftAxis => {
				$xs = $xs.append(plot.x).append(plot.x)
				$ys = $ys.append(plot.y).append(plot.y + plot.h)
			}
			RightAxis => {
				$xs = $xs.append(plot.x + plot.w).append(plot.x + plot.w)
				$ys = $ys.append(plot.y).append(plot.y + plot.h)
			}
		}
		$count = $count + 2
		$runs = $runs.append($count)
	}
	if show_ticks {
		tick_len = 5.0.F32
		for tick in ticks {
			match placement {
				BottomAxis => {
					$xs = $xs.append(tick.position).append(tick.position)
					$ys = $ys.append(plot.y + plot.h).append(plot.y + plot.h + tick_len)
				}
				TopAxis => {
					$xs = $xs.append(tick.position).append(tick.position)
					$ys = $ys.append(plot.y).append(plot.y - tick_len)
				}
				LeftAxis => {
					$xs = $xs.append(plot.x - tick_len).append(plot.x)
					$ys = $ys.append(tick.position).append(tick.position)
				}
				RightAxis => {
					$xs = $xs.append(plot.x + plot.w).append(plot.x + plot.w + tick_len)
					$ys = $ys.append(tick.position).append(tick.position)
				}
			}
			$count = $count + 2
			$runs = $runs.append($count)
		}
	}
	{ x: $xs, y: $ys, runs: $runs }
}

build_axis_label_columns : ChartCore.PlotRect, ChartCore.AxisPlacement, [AutoFormat, CustomFormat(F64 -> Str)], List(ChartCore.Tick) -> { x : List(F32), y : List(F32), text : List(Str) }
build_axis_label_columns = |plot, placement, fmt, ticks| {
	var $xs = List.with_capacity(ticks.len())
	var $ys = List.with_capacity(ticks.len())
	var $texts = List.with_capacity(ticks.len())
	for tick in ticks {
		(lx, ly) = match placement {
			BottomAxis => (tick.position, plot.y + plot.h + 8.0)
			TopAxis => (tick.position, plot.y - 8.0)
			LeftAxis => (plot.x - 8.0, tick.position)
			RightAxis => (plot.x + plot.w + 8.0, tick.position)
		}
		label = match fmt {
			AutoFormat => tick.label
			CustomFormat(f) => f(tick.value)
		}
		$xs = $xs.append(lx)
		$ys = $ys.append(ly)
		$texts = $texts.append(label)
	}
	{ x: $xs, y: $ys, text: $texts }
}

# ---------------------------------------------------------------------------
# Geometry & arc helpers

circle_pt : F64, F64, F64, F64 -> (F64, F64)
circle_pt = |cx, cy, r, theta| (cx + r * theta.cos(), cy + r * theta.sin())

circle_arc_cubics : F64, F64, F64, F64, F64 -> List(Geometry.PathEl)
circle_arc_cubics = |cx, cy, r, t0, t1| {
	delta = t1 - t0
	if delta.abs() <= 1.0e-7 {
		return []
	}
	max_seg = F64.tau * 0.25
	var $count = 1.U64
	while delta.abs() > max_seg * $count.to_f64() + 1.0e-9 {
		$count = $count + 1
	}
	step = delta / $count.to_f64()
	k = (4.0 / 3.0) * (step / 4.0).tan()
	var $segs = List.with_capacity($count)
	var $i = 0.U64
	while $i < $count {
		a1 = t0 + step * $i.to_f64()
		a2 = t0 + step * ($i + 1).to_f64()
		cos1 = a1.cos()
		sin1 = a1.sin()
		cos2 = a2.cos()
		sin2 = a2.sin()
		c1x = cx + r * (cos1 - k * sin1)
		c1y = cy + r * (sin1 + k * cos1)
		c2x = cx + r * (cos2 + k * sin2)
		c2y = cy + r * (sin2 - k * cos2)
		px = cx + r * cos2
		py = cy + r * sin2
		$segs = $segs.append(CubicTo(c1x.to_f32_wrap(), c1y.to_f32_wrap(), c2x.to_f32_wrap(), c2y.to_f32_wrap(), px.to_f32_wrap(), py.to_f32_wrap()))
		$i = $i + 1
	}
	$segs
}

curve_path : List({ x : F32, y : F32 }), ChartCore.CurveKind -> List(Geometry.PathEl)
curve_path = |pts, curve| match curve {
	LinearCurve => linear_path(pts)
	MonotoneX => ChartCore.monotone_curve(pts)
	StepBefore => ChartCore.step_curve(pts, Before)
	StepAfter => ChartCore.step_curve(pts, After)
	StepMiddle => ChartCore.step_curve(pts, Middle)
}

curve_path_continue : List({ x : F32, y : F32 }), ChartCore.CurveKind -> List(Geometry.PathEl)
curve_path_continue = |pts, curve|
	curve_path(pts, curve).map(
		|el| match el {
			MoveTo(x, y) => LineTo(x, y)
			other => other
		},
	)

reverse_curve : ChartCore.CurveKind -> ChartCore.CurveKind
reverse_curve = |curve| match curve {
	StepBefore => StepAfter
	StepAfter => StepBefore
	other => other
}

linear_path : List({ x : F32, y : F32 }) -> List(Geometry.PathEl)
linear_path = |pts| {
	var $els = List.with_capacity(pts.len())
	var $first = Bool.True
	for p in pts {
		if $first {
			$els = $els.append(MoveTo(p.x, p.y))
			$first = Bool.False
		} else {
			$els = $els.append(LineTo(p.x, p.y))
		}
	}
	$els
}

reverse_list : List(a) -> List(a)
reverse_list = |items| {
	n = items.len()
	var $out = List.with_capacity(n)
	var $i = n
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

set_remove : Set(Str), Str -> Set(Str)
set_remove = |s, key| {
	var $out = Set.empty()
	for item in s.to_list() {
		if item != key {
			$out = $out.insert(item)
		}
	}
	$out
}

# ---------------------------------------------------------------------------
# SVG emission helpers

xml_escape : Str -> Str
xml_escape = |raw|
	raw
		.replace_each("&", "&amp;")
		.replace_each("<", "&lt;")
		.replace_each(">", "&gt;")
		.replace_each("\"", "&quot;")
		.replace_each("'", "&apos;")

svg_num : F32, U8 -> Str
svg_num = |val, prec| Format.number(val.to_f64(), { locale: Format.iso, min_decimals: 0, max_decimals: prec, grouping: Bool.False })

svg_color : Canvas.Rgba -> Str
svg_color = |c| "rgb(${c.r.to_str()},${c.g.to_str()},${c.b.to_str()})"

svg_opacity_attr : Str, U8 -> Str
svg_opacity_attr = |attr_name, alpha|
	if alpha == 255 {
		""
	} else {
		op = Format.number(alpha.to_f64() / 255.0, { locale: Format.iso, min_decimals: 0, max_decimals: 3, grouping: Bool.False })
		" ${attr_name}=\"${op}\""
	}

render_svg_items : List(ChartCore.VectorItem), U8, List(Str), U64, Str -> { lines : List(Str), defs : List(Str), next_id : U64 }
render_svg_items = |items, prec, init_defs, init_id, indent| {
	var $defs = init_defs
	var $next_id = init_id
	var $lines = []
	for item in items {
		match item {
			VRect({ x, y, w, h, radius, paint }) => {
				p = encode_svg_paint(paint, prec, $defs, $next_id)
				$defs = p.defs
				$next_id = p.next_id
				r_attr = if (radius > 0.0) " rx=\"${svg_num(radius, prec)}\" ry=\"${svg_num(radius, prec)}\"" else ""
				$lines = $lines.append("${indent}<rect x=\"${svg_num(x, prec)}\" y=\"${svg_num(y, prec)}\" width=\"${svg_num(w, prec)}\" height=\"${svg_num(h, prec)}\"${r_attr}${p.attrs}/>")
			}
			VCircle({ cx, cy, r, paint }) => {
				p = encode_svg_paint(paint, prec, $defs, $next_id)
				$defs = p.defs
				$next_id = p.next_id
				$lines = $lines.append("${indent}<circle cx=\"${svg_num(cx, prec)}\" cy=\"${svg_num(cy, prec)}\" r=\"${svg_num(r, prec)}\"${p.attrs}/>")
			}
			VPolyline({ points, paint }) => {
				p = encode_svg_paint(paint, prec, $defs, $next_id)
				$defs = p.defs
				$next_id = p.next_id
				pts_str = Str.join_with(points.map(|pt| "${svg_num(pt.x, prec)},${svg_num(pt.y, prec)}"), " ")
				$lines = $lines.append("${indent}<polyline points=\"${pts_str}\"${p.attrs}/>")
			}
			VPath({ elements, fill_rule, paint }) => {
				p = encode_svg_paint(paint, prec, $defs, $next_id)
				$defs = p.defs
				$next_id = p.next_id
				d_str = encode_svg_path_d(elements, prec)
				fr_attr = if (fill_rule == EvenOdd) " fill-rule=\"evenodd\"" else ""
				$lines = $lines.append("${indent}<path d=\"${d_str}\"${fr_attr}${p.attrs}/>")
			}
			VText({ x, y, text, font_family, font_size, font_weight, color, anchor, rotation_rad }) => {
				xs = svg_num(x, prec)
				ys = svg_num(y, prec)
				(ta, db) = svg_text_anchor(anchor)
				rot_attr =
					if rotation_rad.abs() > 1.0e-5 {
						deg = (rotation_rad.to_f64() * 360.0 / F64.tau).to_f32_wrap()
						" transform=\"rotate(${svg_num(deg, prec)} ${xs} ${ys})\""
					} else {
						""
					}
				fw_attr = if (font_weight == 400) "" else " font-weight=\"${font_weight.to_str()}\""
				$lines = $lines.append("${indent}<text x=\"${xs}\" y=\"${ys}\" font-family=\"${xml_escape(font_family)}\" font-size=\"${svg_num(font_size, prec)}\"${fw_attr} fill=\"${svg_color(color)}\"${svg_opacity_attr("fill-opacity", color.a)} text-anchor=\"${ta}\" dominant-baseline=\"${db}\"${rot_attr}>${xml_escape(text)}</text>")
			}
			VClipGroup({ clip, children }) => {
				clip_id = "clip-${$next_id.to_str()}"
				$next_id = $next_id + 1
				$defs = $defs.append("    <clipPath id=\"${clip_id}\"><rect x=\"${svg_num(clip.x, prec)}\" y=\"${svg_num(clip.y, prec)}\" width=\"${svg_num(clip.w, prec)}\" height=\"${svg_num(clip.h, prec)}\"/></clipPath>")
				sub = render_svg_items(children, prec, $defs, $next_id, "${indent}  ")
				$defs = sub.defs
				$next_id = sub.next_id
				$lines = $lines.append("${indent}<g clip-path=\"url(#${clip_id})\">").concat(sub.lines).append("${indent}</g>")
			}
		}
	}
	{ lines: $lines, defs: $defs, next_id: $next_id }
}

encode_svg_paint : ChartCore.VectorPaint, U8, List(Str), U64 -> { attrs : Str, defs : List(Str), next_id : U64 }
encode_svg_paint = |paint, prec, init_defs, init_id| {
	var $defs = init_defs
	var $next_id = init_id
	fill_attr = match paint.fill {
		NoFill => " fill=\"none\""
		SolidFill(c) => " fill=\"${svg_color(c)}\"${svg_opacity_attr("fill-opacity", c.a)}"
		GradientFill(grad) => {
			gid = "grad-${$next_id.to_str()}"
			$next_id = $next_id + 1
			$defs = $defs.append(encode_svg_gradient(gid, grad, prec))
			" fill=\"url(#${gid})\""
		}
	}
	stroke_attr = match paint.stroke {
		NoStroke => ""
		SolidStroke({ color, width, dash, cap, join }) => {
			dash_a =
				if dash.is_empty() {
					""
				} else {
					" stroke-dasharray=\"${Str.join_with(dash.map(|d| svg_num(d, prec)), ",")}\""
				}
			cap_a = match cap {
				Butt => ""
				Round => " stroke-linecap=\"round\""
				Square => " stroke-linecap=\"square\""
			}
			join_a = match join {
				Miter => ""
				Round => " stroke-linejoin=\"round\""
				Bevel => " stroke-linejoin=\"bevel\""
			}
			" stroke=\"${svg_color(color)}\"${svg_opacity_attr("stroke-opacity", color.a)} stroke-width=\"${svg_num(width, prec)}\"${dash_a}${cap_a}${join_a}"
		}
	}
	op_attr = if ((paint.opacity - 1.0).abs() < 1.0e-4) "" else " opacity=\"${svg_num(paint.opacity, 3)}\""
	{ attrs: "${fill_attr}${stroke_attr}${op_attr}", defs: $defs, next_id: $next_id }
}

encode_svg_gradient : Str, Canvas.Gradient, U8 -> Str
encode_svg_gradient = |gid, grad, prec| {
	render_stop = |stop| {
		off = Format.number(stop.offset.to_f64().max(0.0).min(1.0) * 100.0, { locale: Format.iso, min_decimals: 0, max_decimals: 1, grouping: Bool.False })
		(col, op) = match stop.color {
			Color(c) => (svg_color(c), svg_opacity_attr("stop-opacity", c.a))
			Token(_) => ("rgb(0,114,178)", "")
			NoColor => ("rgb(0,0,0)", " stop-opacity=\"0\"")
		}
		"<stop offset=\"${off}%\" stop-color=\"${col}\"${op}/>"
	}
	match grad {
		Linear({ angle_deg, stops }) => {
			rad = angle_deg.to_f64() * F64.tau / 360.0
			dx = rad.cos() * 0.5
			dy = rad.sin() * 0.5
			x1 = svg_num((0.5 - dx).to_f32_wrap(), prec)
			y1 = svg_num((0.5 - dy).to_f32_wrap(), prec)
			x2 = svg_num((0.5 + dx).to_f32_wrap(), prec)
			y2 = svg_num((0.5 + dy).to_f32_wrap(), prec)
			inner = Str.join_with(stops.map(render_stop), "")
			"    <linearGradient id=\"${gid}\" x1=\"${x1}\" y1=\"${y1}\" x2=\"${x2}\" y2=\"${y2}\">${inner}</linearGradient>"
		}
		Radial({ cx, cy, r, stops }) => {
			inner = Str.join_with(stops.map(render_stop), "")
			"    <radialGradient id=\"${gid}\" cx=\"${svg_num(cx, prec)}\" cy=\"${svg_num(cy, prec)}\" r=\"${svg_num(r, prec)}\">${inner}</radialGradient>"
		}
	}
}

encode_svg_path_d : List(Geometry.PathEl), U8 -> Str
encode_svg_path_d = |elements, prec|
	Str.join_with(
		elements.map(
			|el| match el {
				MoveTo(x, y) => "M${svg_num(x, prec)} ${svg_num(y, prec)}"
				LineTo(x, y) => "L${svg_num(x, prec)} ${svg_num(y, prec)}"
				QuadTo(cx, cy, x, y) => "Q${svg_num(cx, prec)} ${svg_num(cy, prec)} ${svg_num(x, prec)} ${svg_num(y, prec)}"
				CubicTo(c1x, c1y, c2x, c2y, x, y) =>
					"C${svg_num(c1x, prec)} ${svg_num(c1y, prec)} ${svg_num(c2x, prec)} ${svg_num(c2y, prec)} ${svg_num(x, prec)} ${svg_num(y, prec)}"
				Close => "Z"
			},
		),
		" ",
	)

svg_text_anchor : Canvas.LabelAnchor -> (Str, Str)
svg_text_anchor = |anchor| match anchor {
	Center => ("middle", "central")
	Top => ("middle", "hanging")
	Bottom => ("middle", "auto")
	Left => ("start", "central")
	Right => ("end", "central")
	TopLeft => ("start", "hanging")
	TopRight => ("end", "hanging")
	BottomLeft => ("start", "auto")
	BottomRight => ("end", "auto")
}

# ---------------------------------------------------------------------------
# Expect tests

near_f64 : F64, F64 -> Bool
near_f64 = |a, b| (a - b).abs() < 1.0e-5

## Linear, Log, SymLog, Pow, Sqrt, and Diverging scales round-trip forward and invert accurately.
expect {
	lin = ChartCore.Scale.build(LinearScale({ min: 0.0, max: 100.0 }), (0.0, 400.0))
	log_s = ChartCore.Scale.build(LogScale({ min: 1.0, max: 1000.0 }), (0.0, 300.0))
	symlog_s = ChartCore.Scale.build(SymLogScale({ min: -100.0, max: 100.0, linear_threshold: 1.0 }), (0.0, 200.0))
	pow_s = ChartCore.Scale.build(PowScale({ min: 0.0, max: 10.0, exponent: 2.0 }), (0.0, 100.0))
	sqrt_s = ChartCore.Scale.build(SqrtScale({ min: 0.0, max: 16.0 }), (0.0, 40.0))
	div_s = ChartCore.Scale.build(DivergingScale({ min: -10.0, mid: 0.0, max: 20.0 }), (0.0, 100.0))
	match (lin, log_s, symlog_s, pow_s, sqrt_s, div_s) {
		(Ok(l), Ok(lg), Ok(sl), Ok(pw), Ok(sq), Ok(dv)) =>
			near_f64(ChartCore.Scale.forward(l, 25.0), 100.0)
				and near_f64(ChartCore.Scale.invert(l, 100.0) ?? -1.0, 25.0)
				and near_f64(ChartCore.Scale.forward(lg, 10.0), 100.0)
				and near_f64(ChartCore.Scale.invert(lg, 200.0) ?? -1.0, 100.0)
				and near_f64(ChartCore.Scale.forward(sl, 0.0), 100.0)
				and near_f64(ChartCore.Scale.invert(sl, ChartCore.Scale.forward(sl, -42.0)) ?? 0.0, -42.0)
				and near_f64(ChartCore.Scale.forward(pw, 5.0), 25.0)
				and near_f64(ChartCore.Scale.invert(pw, 25.0) ?? -1.0, 5.0)
				and near_f64(ChartCore.Scale.forward(sq, 9.0), 30.0)
				and near_f64(ChartCore.Scale.forward(dv, 0.0), 50.0)
				and near_f64(ChartCore.Scale.forward(dv, 10.0), 75.0)
		_ => Bool.False
	}
}

## Scale validation rejects degenerate ranges, non-positive log domains, and empty categories.
expect {
	ChartCore.Scale.build(LinearScale({ min: 0.0, max: 10.0 }), (5.0, 5.0)) == Err(DegenerateRange)
		and ChartCore.Scale.build(LogScale({ min: 0.0, max: 100.0 }), (0.0, 100.0)) == Err(NonPositiveLogDomain)
		and ChartCore.Scale.build(BandScale({ categories: [] }), (0.0, 100.0)) == Err(EmptyCategories)
		and ChartCore.Scale.build(PointScale({ categories: [] }), (0.0, 100.0)) == Err(EmptyCategories)
}

## Band, Point, Quantize, Threshold, and Time scales map categories, buckets, and UTC timestamps.
expect {
	band = ChartCore.Scale.build(BandScale({ categories: ["A", "B", "C"], padding_inner: 0.2, padding_outer: 0.0 }), (0.0, 280.0))
	point = ChartCore.Scale.build(PointScale({ categories: ["P1", "P2", "P3"], padding: 0.0 }), (0.0, 200.0))
	quant = ChartCore.Scale.build(QuantizeScale({ min: 0.0, max: 100.0, bins: 5 }), (0.0, 100.0))
	thresh = ChartCore.Scale.build(ThresholdScale({ thresholds: [10.0, 50.0, 90.0] }), (0.0, 100.0))
	t0 = Format.unix_ms_from_utc(Format.CivilDateTime.{ year: 2026, month: 1, day: 1, hour: 0, minute: 0, second: 0, millisecond: 0 })
	t1 = t0 + 86_400_000 * 10
	time = ChartCore.Scale.build(TimeScale({ start_ms: t0, end_ms: t1 }), (0.0, 500.0))
	match (band, point, quant, thresh, time) {
		(Ok(b), Ok(p), Ok(q), Ok(th), Ok(tm)) =>
			ChartCore.Scale.bandwidth(b) > 0.0
				and ChartCore.Scale.forward_category(b, "B").is_ok()
				and ChartCore.Scale.forward_category(b, "Z") == Err(UnknownCategory)
				and near_f64(ChartCore.Scale.forward_category(p, "P2") ?? -1.0, 100.0)
				and ChartCore.Scale.bucket_index(q, 5.0) == 0
				and ChartCore.Scale.bucket_index(q, 99.0) == 4
				and ChartCore.Scale.bucket_index(th, 5.0) == 0
				and ChartCore.Scale.bucket_index(th, 25.0) == 1
				and ChartCore.Scale.bucket_index(th, 95.0) == 3
				and ChartCore.Scale.ticks(tm, 5).len() >= 2
		_ => Bool.False
	}
}

## Nice linear domain rounding expands ragged domains and Wilkinson ticks handle zero-span cleanly.
expect {
	lin = ChartCore.Scale.build(LinearScale({ min: 3.1, max: 97.4 }), (0.0, 400.0))
	flat = ChartCore.Scale.build(LinearScale({ min: 5.0, max: 5.0 }), (0.0, 400.0))
	match (lin, flat) {
		(Ok(l), Ok(f)) => {
			niced = ChartCore.Scale.nice(l, 5)
			(lo, hi) = ChartCore.Scale.domain_bounds(niced)
			ticks = ChartCore.Scale.ticks(niced, 5)
			flat_ticks = ChartCore.Scale.ticks(f, 4)
			lo <= 3.1 and hi >= 97.4 and ticks.len() >= 3 and flat_ticks.len() >= 2
		}
		_ => Bool.False
	}
}

## Histogram binning conserves total sample count across Freedman-Diaconis, Scott, Sturges, and Fixed rules.
expect {
	samples = [1.0, 2.0, 2.5, 3.0, 4.0, 4.2, 5.0, 6.0, 7.5, 8.0, 9.0, 10.0]
	fd = ChartCore.histogram_bins(samples, { rule: FreedmanDiaconis })
	sc = ChartCore.histogram_bins(samples, { rule: Scott })
	st = ChartCore.histogram_bins(samples, { rule: Sturges })
	fx = ChartCore.histogram_bins(samples, { rule: FixedCount(4) })
	sum_counts = |bins| bins.fold(0.U64, |acc, b| acc + b.count)
	sum_counts(fd) == 12
		and sum_counts(sc) == 12
		and sum_counts(st) == 12
		and sum_counts(fx) == 12
		and fx.len() == 4
		and ChartCore.histogram_bins([], {}) == []
}

## LTTB preserves endpoints, MinMax preserves narrow spikes, and decimate_visible slices sorted series with guards.
expect {
	var $pts = []
	var $i = 0.U64
	while $i < 100 {
		y = if ($i == 50) 1000.0 else ($i.to_f64() * 0.1).sin()
		$pts = $pts.append(ChartCore.Point2.{ x: $i.to_f64(), y })
		$i = $i + 1
	}
	pts = $pts
	lttb = ChartCore.decimate_lttb(pts, 15)
	mm = ChartCore.decimate_min_max(pts, 20)
	vis = ChartCore.decimate_visible(pts, 40.0, 60.0, 10, MinMax)
	lttb.len() == 15
		and lttb.first() == pts.first()
		and lttb.last() == pts.last()
		and mm.any(|p| p.y == 1000.0)
		and vis.any(|p| p.y == 1000.0)
}

## Analytical geometry builders produce valid RGEO geometries and monotone spline never overshoots extrema.
expect {
	wedge = ChartCore.pie_wedge({ cx: 50.0, cy: 50.0, r: 40.0, start_rad: 0.0, end_rad: 1.57 })
	donut = ChartCore.donut_arc({ cx: 50.0, cy: 50.0, inner_r: 20.0, outer_r: 40.0, start_rad: 0.0, end_rad: 2.0, pad_angle: 0.04, corner_radius: 3.0 })
	arrow = ChartCore.arrow_head({ tip_x: 10.0, tip_y: 10.0, angle_rad: 0.0 })
	area = ChartCore.area_polygon(
		[
			{ x: 0.0, y0: 10.0, y1: 2.0 },
			{ x: 5.0, y0: 10.0, y1: 4.0 },
			{ x: 10.0, y0: 0.0 / 0.0, y1: 0.0 / 0.0 },
			{ x: 15.0, y0: 10.0, y1: 3.0 },
			{ x: 20.0, y0: 10.0, y1: 1.0 },
		],
		LinearCurve,
	)
	mono = ChartCore.monotone_curve([
		{ x: 0.0, y: 0.0 },
		{ x: 1.0, y: 10.0 },
		{ x: 2.0, y: 10.0 },
		{ x: 3.0, y: 0.0 },
	])
	# Flat top between (1, 10) and (2, 10) must not overshoot y > 10.0.
	no_overshoot = mono.all(
		|el| match el {
			CubicTo(_, c1y, _, c2y, _, py) => c1y <= 10.001 and c2y <= 10.001 and py <= 10.001
			_ => Bool.True
		},
	)
	Geometry.build([{ id: 1, path: wedge }]).is_ok()
		and Geometry.build([{ id: 2, path: donut }]).is_ok()
		and Geometry.build([{ id: 3, path: arrow }]).is_ok()
		and Geometry.build([{ id: 4, path: area }]).is_ok()
		and Geometry.build([{ id: 5, path: mono }]).is_ok()
		and no_overshoot
		and ChartCore.marker_geometry(DiamondMarker).feature_count == 1
		and ChartCore.marker_geometry(CrossMarker).feature_count == 1
}

## Crosshair snapping, brush-to-zoom viewport math, and SeriesVisibility toggle/solo work deterministically.
expect {
	snapped = ChartCore.snap_nearest_x([10.0, 20.0, 35.0, 50.0], 26.0)
	frame = ChartCore.PlotFrame.compute({ width: 400.0, height: 240.0, y_tick_labels: ["$100K", "$200K"] })
	anchor = ChartCore.crosshair_anchor(frame, ActiveCrosshair(ChartCore.CrosshairPoint.{ x_world: 20.0, y_world: 5.0, x_dip: 150.0, y_dip: 100.0, snapped_x: 20.0, snapped_index: 1 }))
	vp = ChartCore.viewport_for_brush(
		ChartCore.BrushRange.{ axis: BrushX, x0: 25.0, x1: 75.0, y0: 0.0, y1: 100.0 },
		Geometry.WorldRect.{ x: 0.0, y: 0.0, w: 100.0, h: 100.0 },
		X,
	)
	vis0 = ChartCore.SeriesVisibility.all_visible
	vis1 = vis0.toggle("rev")
	vis2 = vis0.solo("rev", ["rev", "cost", "margin"])
	vis3 = vis2.solo("rev", ["rev", "cost", "margin"])
	snapped == Ok({ index: 1, x: 20.0 })
		and anchor == Anchor(FluentOverlays.AnchorRect.{ x: 150.0, y: 100.0, w: 0.0, h: 0.0 })
		and (vp.scale_x - 2.0).abs() < 0.001
		and (vp.scale_y - 1.0).abs() < 0.001
		and !vis1.is_visible("rev")
		and vis2.is_visible("rev")
		and !vis2.is_visible("cost")
		and vis3.is_visible("cost")
}

## Issue #22: `viewport_for_brush_clamped` and `clamp_viewport_zoom` honor canvas `max_zoom` / `min_zoom` bounds and preserve the brush center.
expect {
	home = Geometry.WorldRect.{ x: 0.0, y: 0.0, w: 100.0, h: 100.0 }
	narrow_brush = ChartCore.BrushRange.{ axis: BrushX, x0: 20.0, x1: 22.0, y0: 0.0, y1: 100.0 }
	unclamped = ChartCore.viewport_for_brush(narrow_brush, home, X)
	clamped = ChartCore.viewport_for_brush_clamped(narrow_brush, home, X, { min_zoom: 1.0, max_zoom: 16.0 })
	reclamped = ChartCore.clamp_viewport_zoom(unclamped, home, { min_zoom: 1.0, max_zoom: 16.0 })
	both_brush = ChartCore.BrushRange.{ axis: BrushXY, x0: 49.0, x1: 51.0, y0: 10.0, y1: 12.0 }
	clamped_xy = ChartCore.viewport_for_brush_clamped(both_brush, home, Both, { min_zoom: 2.0, max_zoom: 8.0 })
	(unclamped.scale_x - 50.0).abs() < 0.001
		and (clamped.scale_x - 16.0).abs() < 0.001
		and (clamped.scale_y - 1.0).abs() < 0.001
		and (clamped.tx - reclamped.tx).abs() < 0.01
		and (clamped.scale_x - reclamped.scale_x).abs() < 0.001
		and (clamped_xy.scale_x - 8.0).abs() < 0.001
		and (clamped_xy.scale_y - 8.0).abs() < 0.001
}

## VectorScene SVG emitter escapes XML characters, emits ARIA metadata, gradients, and clip paths deterministically.
expect {
	scene = ChartCore.VectorScene.{
		width: 320.0,
		height: 180.0,
		title: "Q1 <Revenue> & Profit",
		description: "Sales \"2026\"",
		background: SolidBg(SystemFacts.rgb(255, 255, 255)),
		items: [
			VClipGroup({
				clip: ChartCore.PlotRect.{ x: 40.0, y: 10.0, w: 260.0, h: 140.0 },
				children: [
					VRect({
						x: 50.0,
						y: 40.0,
						w: 30.0,
						h: 100.0,
						radius: 3.0,
						paint: ChartCore.VectorPaint.{
							fill: GradientFill(Linear({ angle_deg: 90.0, stops: [Canvas.color_stop(SystemFacts.rgb(0, 114, 178), 0.0), Canvas.color_stop(SystemFacts.rgba(0, 114, 178, 0), 1.0)] })),
						},
					}),
					VPolyline({
						points: [{ x: 50.0, y: 90.0 }, { x: 120.0, y: 60.0 }],
						paint: ChartCore.VectorPaint.{
							stroke: SolidStroke(ChartCore.VectorStroke.{ color: SystemFacts.rgb(213, 94, 0), width: 2.0, dash: [4.0, 2.0] }),
						},
					}),
				],
			}),
			VText({
				x: 160.0,
				y: 170.0,
				text: "A & B < 5",
				font_family: "Segoe UI",
				font_size: 11.0,
				color: SystemFacts.rgb(30, 30, 30),
			}),
		],
	}
	svg = ChartCore.emit_svg(scene, {})
	svg.starts_with("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
		and svg.contains("role=\"img\"")
		and svg.contains("<title>Q1 &lt;Revenue&gt; &amp; Profit</title>")
		and svg.contains("<desc>Sales &quot;2026&quot;</desc>")
		and svg.contains("<clipPath id=\"clip-1\">")
		and svg.contains("<linearGradient id=\"grad-2\"")
		and svg.contains("stroke-dasharray=\"4,2\"")
		and svg.contains("A &amp; B &lt; 5")
		and svg.ends_with("</svg>")
}

## Clamped scales, log sub-ticks, band stride thinning, step curves, brush transitions, and WCAG series channels.
expect {
	clamped = ChartCore.Scale.build(LinearScale({ min: 0.0, max: 10.0, clamp: Bool.True }), (0.0, 100.0))
	log_small = ChartCore.Scale.build(LogScale({ min: 1.0, max: 100.0 }), (0.0, 200.0))
	many_cats = ["C0", "C1", "C2", "C3", "C4", "C5", "C6", "C7", "C8", "C9"]
	band_many = ChartCore.Scale.build(BandScale({ categories: many_cats }), (0.0, 400.0))
	step_b = ChartCore.step_curve([{ x: 0.0, y: 1.0 }, { x: 10.0, y: 5.0 }], Before)
	step_a = ChartCore.step_curve([{ x: 0.0, y: 1.0 }, { x: 10.0, y: 5.0 }], After)
	step_m = ChartCore.step_curve([{ x: 0.0, y: 1.0 }, { x: 10.0, y: 5.0 }], Middle)
	mk_ev = |phase|
		Primitive.BrushEvent.{
			phase,
			axis: BrushX,
			world: Geometry.WorldRect.{ x: 10.0, y: 0.0, w: 30.0, h: 100.0 },
			dip: Geometry.WorldRect.{ x: 10.0, y: 0.0, w: 30.0, h: 100.0 },
			mods: Primitive.KeyMods.{},
		}
	b1 = ChartCore.step_brush(NoBrush, mk_ev(Begin))
	b2 = ChartCore.step_brush(b1, mk_ev(End))
	b3 = ChartCore.step_brush(b2, mk_ev(Cancel))
	ch0 = ChartCore.series_channel(0)
	ch8 = ChartCore.series_channel(8)
	match (clamped, log_small, band_many) {
		(Ok(cs), Ok(ls), Ok(bm)) =>
			near_f64(ChartCore.Scale.forward(cs, 50.0), 100.0)
				and near_f64(ChartCore.Scale.forward(cs, -5.0), 0.0)
				and ChartCore.Scale.ticks(ls, 5).any(|t| !t.is_major)
				and ChartCore.Scale.ticks(bm, 5).len() == 5
				and step_b.len() == 3
				and step_a.len() == 3
				and step_m.len() == 4
				and (
					match (b1, b2, b3) {
						(Brushing(_), Brushed(_), NoBrush) => Bool.True
						_ => Bool.False
					}
				)
				and ch0.token == "@viz.1"
				and ch0.dash.is_empty()
				and ch8.token == "@viz.1"
				and !ch8.dash.is_empty()
		_ => Bool.False
	}
}

## A larger viewport preserves the logical frame and XML-escapes semantic rows.
expect {
	scene = ChartCore.VectorScene.{ width: 160, height: 90, title: "Plan", description: "", items: [], columns: ["A & B"], metadata: [{ key: "a<1", label: "A\"B", cells: ["<item>"] }] }
	svg = ChartCore.emit_svg(scene, { output_scale: 2 })
	svg.contains("width=\"320\" height=\"180\" viewBox=\"0 0 160 90\"") and svg.contains("<column>A &amp; B</column>") and svg.contains("<row key=\"a&lt;1\" label=\"A&quot;B\"><cell>&lt;item&gt;</cell></row>")
}
