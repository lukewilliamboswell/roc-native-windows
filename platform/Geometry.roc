## Validated immutable planar vector geometry encoded in RGEO v1 binary format.
##
## Every constructor validates its input, so a [Geometry] always wraps a
## well-formed RGEO v1 buffer. [Geometry.build], [Geometry.from_svg] and
## [Geometry.arc] encode raw `f32` coordinate pairs (`coord_kind` 0) with a
## single level of detail and no spatial index; [Geometry.from_bytes] also
## accepts the zigzag-delta-varint encoding (`coord_kind` 1), coarser levels of
## detail and a trailing packed R-tree written by offline tooling.
Geometry := {
	bytes : List(U8),
	feature_count : U32,
	vertex_count : U32,
	bounds : WorldRect,
}.{
	is_eq : _
	encoder_for : _
	parser_for : _

	## Axis-aligned rectangle in world units (`w >= 0`, `h >= 0`).
	WorldRect := { x : F32, y : F32, w : F32, h : F32 }.{
		is_eq : _
		encoder_for : _
		parser_for : _

		## A square with its top-left corner at (`x`, `y`) and side `size`.
		square : F32, F32, F32 -> WorldRect
		square = |x, y, size| WorldRect.{ x, y, w: size, h: size }
	}

	## One path verb with its coordinate pairs (control points first, end
	## point last).
	PathEl : [
		MoveTo(F32, F32),
		LineTo(F32, F32),
		QuadTo(F32, F32, F32, F32),
		CubicTo(F32, F32, F32, F32, F32, F32),
		Close,
	]

	## A feature: a stable id and its path, which starts with `MoveTo` and
	## starts every subpath after a `Close` with `MoveTo`.
	Feature : { id : U32, path : List(PathEl) }

	## A feature whose path is SVG path data (the `d` attribute grammar).
	SvgFeature : { id : U32, d : Str }

	## Why SVG path data did not parse.
	SvgParseError : [
		UnexpectedChar(U8),
		UnexpectedEnd,
		InvalidNumber(Str),
		MissingMoveTo,
	]

	## Why a geometry was refused. Payloads name the offending feature id.
	GeometryError : [
		TooLarge,
		NonFinite(U32),
		EmptyFeature(U32),
		MissingMoveTo(U32),
		DuplicateId(U32),
		InvalidBytes,
		UnsupportedVersion(U8),
		InvalidSvg(U32, SvgParseError),
		InvalidArcParams,
	]

	## The geometry with no features (bounds `{ x: 0, y: 0, w: 0, h: 0 }`).
	empty : Geometry
	empty = assemble({ count: 0, table: [], verbs: [], coords: [], pairs: 0, bounds: zero_rect })

	## The RGEO v1 bytes this geometry wraps.
	to_bytes : Geometry -> List(U8)
	to_bytes = |geometry| geometry.bytes

	## Build an immutable RGEO v1 Geometry from typed features.
	##
	## Features keep their input order; each feature's box spans all of its
	## points, control points included. Rejects inputs above 1,000,000 features,
	## 4,000,000 verbs or coordinate pairs, or 32 MiB encoded with `TooLarge`.
	build : List(Feature) -> Try(Geometry, GeometryError)
	build = |features| {
		check_limits({ features: features.len(), verbs: 0, pairs: 0 })?
		var $ids = Set.empty()
		var $table = []
		var $verbs = []
		var $coords = []
		var $pairs = 0.U64
		var $min_x = F32.highest
		var $min_y = F32.highest
		var $max_x = F32.lowest
		var $max_y = F32.lowest
		for feature in features {
			id = feature.id
			if feature.path.is_empty() {
				return Err(EmptyFeature(id))
			}
			verb_start = $verbs.len()
			coord_start = $pairs
			var $expect_move = Bool.True
			var $box_min_x = F32.highest
			var $box_min_y = F32.highest
			var $box_max_x = F32.lowest
			var $box_max_y = F32.lowest
			for element in feature.path {
				verb = verb_of(element)
				if $expect_move and verb != verb_move {
					return Err(MissingMoveTo(id))
				}
				$expect_move = verb == verb_close
				for point in points_of(element) {
					(x, y) = point
					if !(x.is_finite() and y.is_finite()) {
						return Err(NonFinite(id))
					}
					$box_min_x = $box_min_x.min(x)
					$box_min_y = $box_min_y.min(y)
					$box_max_x = $box_max_x.max(x)
					$box_max_y = $box_max_y.max(y)
					$coords = put_f32(put_f32($coords, x), y)
					$pairs = $pairs + 1
				}
				$verbs = $verbs.append(verb)
			}
			if $ids.contains(id) {
				return Err(DuplicateId(id))
			}
			$ids = $ids.insert(id)
			check_limits({ features: features.len(), verbs: $verbs.len(), pairs: $pairs })?
			$table = put_f32(put_f32(put_f32(put_f32(put_u32(put_u32(put_u32(put_u32($table, id), verb_start.to_u32_wrap()), ($verbs.len() - verb_start).to_u32_wrap()), coord_start.to_u32_wrap()), $box_min_x), $box_min_y), $box_max_x), $box_max_y)
			$min_x = $min_x.min($box_min_x)
			$min_y = $min_y.min($box_min_y)
			$max_x = $max_x.max($box_max_x)
			$max_y = $max_y.max($box_max_y)
		}
		bounds = if (features.is_empty()) zero_rect else box_rect($min_x, $min_y, $max_x, $max_y)
		Ok(assemble({ count: features.len().to_u32_wrap(), table: $table, verbs: $verbs, coords: $coords, pairs: $pairs.to_u32_wrap(), bounds }))
	}

	## Parse SVG path strings into an immutable RGEO v1 Geometry.
	##
	## Accepts every path command (`M L H V C S Q T A Z`, absolute and
	## relative) with implicit repeats; elliptical arcs become cubic segments
	## of at most a quarter turn.
	from_svg : List(SvgFeature) -> Try(Geometry, GeometryError)
	from_svg = |features| {
		var $parsed = []
		for feature in features {
			path = parse_path(feature.d) ? |err| InvalidSvg(feature.id, err)
			$parsed = $parsed.append({ id: feature.id, path })
		}
		Geometry.build($parsed)
	}

	## Validate prebuilt RGEO v1 bytes (for example, produced by offline asset
	## tooling). Rejects buffers over 32 MiB, more than 8 LODs, more than
	## 1,000,000 features, or more than 4,000,000 verbs or coordinate pairs
	## with `TooLarge`.
	from_bytes : List(U8) -> Try(Geometry, GeometryError)
	from_bytes = |bytes| {
		if bytes.take_first(4) != magic {
			return Err(InvalidBytes)
		}
		version = read_u8(bytes, 4)?
		if version != 1 {
			return Err(UnsupportedVersion(version))
		}
		if bytes.len() < header_len {
			return Err(InvalidBytes)
		}
		kind = read_u8(bytes, 5)?
		lod_count = read_u8(bytes, 6)?
		flags = read_u8(bytes, 7)?
		reserved = read_u32(bytes, 56)?
		if kind > 1 or flags.bitwise_and(0xFE) != 0 or reserved != 0 {
			return Err(InvalidBytes)
		}
		if bytes.len() > max_bytes {
			return Err(TooLarge)
		}
		if lod_count == 0 {
			return Err(InvalidBytes)
		}
		if lod_count > max_lods {
			return Err(TooLarge)
		}
		scale_x = read_f64(bytes, 8)?
		scale_y = read_f64(bytes, 16)?
		offset_x = read_f64(bytes, 24)?
		offset_y = read_f64(bytes, 32)?
		if !(scale_x.is_finite() and scale_x > 0.0 and scale_y.is_finite() and scale_y > 0.0 and offset_x.is_finite() and offset_y.is_finite()) {
			return Err(InvalidBytes)
		}
		feature_count = read_u32(bytes, 40)?
		verb_count = read_u32(bytes, 44)?
		coord_count = read_u32(bytes, 48)?
		index_len = read_u32(bytes, 52)?
		check_counts({ features: feature_count.to_u64(), verbs: verb_count.to_u64(), pairs: coord_count.to_u64() }) ? |_| TooLarge
		if (flags.bitwise_and(1) == 1) != (index_len > 0) {
			return Err(InvalidBytes)
		}
		lods = read_lods(bytes, lod_count.to_u64(), feature_count.to_u64())?
		table_start = header_len + lod_count.to_u64() * lod_entry_len
		total_features = lods.fold(0, |sum, lod| sum + lod.len)
		verbs_start = table_start + total_features * feature_entry_len
		coords_start = verbs_start + verb_count.to_u64()
		if index_len.to_u64() > bytes.len() or coords_start > bytes.len() - index_len.to_u64() {
			return Err(InvalidBytes)
		}
		coords_len = bytes.len() - index_len.to_u64() - coords_start
		if kind == 0 and coords_len != coord_count.to_u64() * 8 {
			return Err(InvalidBytes)
		}
		sections = { bytes, kind, table_start, verbs_start, verb_count: verb_count.to_u64(), coords_start, coords_len, coord_count: coord_count.to_u64() }
		var $lod0_ids = Set.empty()
		var $consumed = 0.U64
		var $level = 0.U64
		var $min_x = F32.highest
		var $min_y = F32.highest
		var $max_x = F32.lowest
		var $max_y = F32.lowest
		for lod in lods {
			var $ids = Set.empty()
			var $index = lod.start
			while $index < lod.start + lod.len {
				feature = check_feature(sections, $index)?
				$consumed = $consumed + feature.pairs
				if kind == 1 and $consumed > coord_count.to_u64() {
					return Err(InvalidBytes)
				}
				if $ids.contains(feature.id) {
					return Err(DuplicateId(feature.id))
				}
				$ids = $ids.insert(feature.id)
				if $level == 0 {
					$min_x = $min_x.min(feature.min_x)
					$min_y = $min_y.min(feature.min_y)
					$max_x = $max_x.max(feature.max_x)
					$max_y = $max_y.max(feature.max_y)
				} else if !$lod0_ids.contains(feature.id) {
					return Err(InvalidBytes)
				}
				$index = $index + 1
			}
			if $level == 0 {
				$lod0_ids = $ids
			}
			$level = $level + 1
		}
		bounds = if (feature_count == 0) zero_rect else box_rect($min_x, $min_y, $max_x, $max_y)
		Ok(Geometry.{ bytes, feature_count, vertex_count: coord_count, bounds })
	}

	## Build a single-feature circular arc (`sweep` in turns 0.0..=1.0, clockwise from 12 o'clock).
	##
	## `start` is in turns from 12 o'clock too; screen space is y-down, so a
	## quarter turn from (`cx`, `cy - r`) ends at (`cx + r`, `cy`). The arc is
	## open (no `Close`) and is split into cubic segments of at most a quarter
	## turn; a zero sweep is a single point (`MoveTo` then `LineTo` there).
	arc : { cx : F32, cy : F32, r : F32, start : F32, sweep : F32 } -> Try(Geometry, GeometryError)
	arc = |{ cx, cy, r, start, sweep }| {
		finite = cx.is_finite() and cy.is_finite() and r.is_finite() and start.is_finite() and sweep.is_finite()
		if !finite or r <= 0.0 or sweep < 0.0 or sweep > 1.0 {
			return Err(InvalidArcParams)
		}
		# Turn `t` clockwise from 12 o'clock is turn `t - 1/4` from 3 o'clock.
		theta = start.to_f64() - 0.25
		ellipse = { cx: cx.to_f64(), cy: cy.to_f64(), rx: r.to_f64(), ry: r.to_f64(), cos_phi: 1.0, sin_phi: 0.0 }
		(sx, sy) = ellipse_point(ellipse, theta)
		first = MoveTo(sx.to_f32_wrap(), sy.to_f32_wrap())
		path =
			if sweep == 0.0 {
				[first, LineTo(sx.to_f32_wrap(), sy.to_f32_wrap())]
			} else {
				[first].concat(ellipse_cubics(ellipse, theta, sweep.to_f64(), ellipse_point(ellipse, theta + sweep.to_f64())))
			}
		Geometry.build([{ id: 0, path }])
	}

	## Prebuilt unit circle centered at (0, 0) with radius 0.5 (diameter 1.0) for `Symbols` layers.
	unit_circle : Geometry
	unit_circle = Geometry.build([{ id: 0, path: unit_circle_path }]) ?? Geometry.empty

	## How `canvas-world` maps into the content box (`canvas-fit`).
	CanvasFit : [Contain, Cover, Fill, NoFit]

	## Direction of world +Y (`canvas-y`); `YUp` suits charts and maps.
	CanvasYAxis : [YDown, YUp]

	## Parameters for [Geometry.viewport_for_bounds]. `padding_frac` defaults to
	## `0.08` and clamps to `0.0..=0.45`; zoom clamps to `[min_zoom, max_zoom]`.
	ViewportBoundsProps := {
		home : WorldRect,
		target : WorldRect,
		canvas_w : F32,
		canvas_h : F32,
		fit : CanvasFit ?? Contain,
		y_axis : CanvasYAxis ?? YUp,
		padding_frac : F32 ?? 0.08,
		min_zoom : F32 ?? 1.0,
		max_zoom : F32 ?? 256.0,
	}

	## Committed viewport relative to the fitted rest view (`canvas-viewport`).
	## A world point `(x, y)` is drawn where the rest view draws
	## `(x * scale_x + tx, y * scale_y + ty)`.
	Viewport := {
		tx : F32 ?? 0.0,
		ty : F32 ?? 0.0,
		scale_x : F32 ?? 1.0,
		scale_y : F32 ?? 1.0,
	}.{
		is_eq : _
		encoder_for : _
		parser_for : _

		## The fitted rest view (`0,0,1,1`).
		rest : Viewport
		rest = Viewport.{ tx: 0.0, ty: 0.0, scale_x: 1.0, scale_y: 1.0 }

		## Construct an isotropic viewport with equal `scale_x` and `scale_y`.
		uniform : F32, F32, F32 -> Viewport
		uniform = |tx, ty, scale| Viewport.{ tx, ty, scale_x: scale, scale_y: scale }
	}

	## Compute the [Viewport] that centers and fits `target` inside a canvas
	## whose rest world is `home` at logical DIP size `(canvas_w, canvas_h)`.
	## Clamps uniform zoom to `[min_zoom, max_zoom]` and `padding_frac` to
	## `0.0..=0.45`, supporting `Contain`, `Cover`, `Fill`, `NoFit`, `YUp`, and
	## `YDown`. Returns `Viewport.rest` if `home` or canvas dimensions are
	## non-positive or non-finite.
	viewport_for_bounds : ViewportBoundsProps -> Viewport
	viewport_for_bounds = |props| {
		{ home, target, canvas_w, canvas_h, fit, y_axis, padding_frac, min_zoom, max_zoom } = props
		cw = canvas_w.to_f64()
		ch = canvas_h.to_f64()
		ww = home.w.to_f64()
		wh = home.h.to_f64()
		if !(is_finite_f64(cw) and is_finite_f64(ch) and cw > 0.0 and ch > 0.0 and is_finite_f64(ww) and is_finite_f64(wh) and ww > 0.0 and wh > 0.0) {
			return Viewport.rest
		}
		(sx, sy) = match fit {
			Fill => (cw / ww, ch / wh)
			Contain => {
				s = (cw / ww).min(ch / wh)
				(s, s)
			}
			Cover => {
				s = (cw / ww).max(ch / wh)
				(s, s)
			}
			NoFit => (1.0, 1.0)
		}
		if sx <= 0.0 or sy <= 0.0 {
			return Viewport.rest
		}
		(off_x, off_y) = if (fit == NoFit) (0.0, 0.0) else ((cw - ww * sx) / 2.0, (ch - wh * sy) / 2.0)
		rest_cx = home.x.to_f64() + (cw / 2.0 - off_x) / sx
		rest_cy = home.y.to_f64() + (ch / 2.0 - off_y) / sy
		pad_raw = padding_frac.to_f64()
		pad = if (is_finite_f64(pad_raw)) pad_raw.max(0.0).min(0.45) else 0.08
		usable_w = cw * (1.0 - 2.0 * pad)
		usable_h = ch * (1.0 - 2.0 * pad)
		tw = target.w.to_f64().max(0.0)
		th = target.h.to_f64().max(0.0)
		min_z_raw = min_zoom.to_f64()
		max_z_raw = max_zoom.to_f64()
		lo = if (is_finite_f64(min_z_raw) and min_z_raw > 0.0) min_z_raw else 1.0
		hi = if (is_finite_f64(max_z_raw) and max_z_raw >= lo) max_z_raw else lo
		raw_scale =
			if tw > 0.0 and th > 0.0 {
				(usable_w / (tw * sx)).min(usable_h / (th * sy))
			} else if tw > 0.0 {
				usable_w / (tw * sx)
			} else if th > 0.0 {
				usable_h / (th * sy)
			} else {
				hi
			}
		scale = if (is_finite_f64(raw_scale)) raw_scale.max(lo).min(hi) else lo
		rx_center = target.x.to_f64() + tw / 2.0
		world_cy = target.y.to_f64() + th / 2.0
		ry_center = match y_axis {
			YDown => world_cy
			YUp => 2.0 * home.y.to_f64() + wh - world_cy
		}
		tx = rest_cx - rx_center * scale
		ty = rest_cy - ry_center * scale
		if !(is_finite_f64(tx) and is_finite_f64(ty) and is_finite_f64(scale)) {
			return Viewport.rest
		}
		Viewport.{
			tx: tx.to_f32_wrap(),
			ty: ty.to_f32_wrap(),
			scale_x: scale.to_f32_wrap(),
			scale_y: scale.to_f32_wrap(),
		}
	}

	## Prebuilt unit square centered at (0, 0) with side 1.0 for `Symbols` layers.
	unit_square : Geometry
	unit_square = Geometry.build([{ id: 0, path: [MoveTo(-0.5, -0.5), LineTo(0.5, -0.5), LineTo(0.5, 0.5), LineTo(-0.5, 0.5), Close] }]) ?? Geometry.empty
}

# ---------------------------------------------------------------------------
# RGEO v1 layout and limits

magic : List(U8)
magic = ['R', 'G', 'E', 'O']

header_len : U64
header_len = 60

lod_entry_len : U64
lod_entry_len = 12

feature_entry_len : U64
feature_entry_len = 32

max_bytes : U64
max_bytes = 33554432

max_features : U64
max_features = 1000000

max_verbs : U64
max_verbs = 4000000

max_pairs : U64
max_pairs = 4000000

max_lods : U8
max_lods = 8

verb_move : U8
verb_move = 0

verb_close : U8
verb_close = 4

zero_rect : Geometry.WorldRect
zero_rect = Geometry.WorldRect.{ x: 0.0, y: 0.0, w: 0.0, h: 0.0 }

box_rect : F32, F32, F32, F32 -> Geometry.WorldRect
box_rect = |min_x, min_y, max_x, max_y| Geometry.WorldRect.{ x: min_x, y: min_y, w: max_x - min_x, h: max_y - min_y }

## Refuse feature, verb or coordinate pair counts past the RGEO limits.
check_counts : { features : U64, verbs : U64, pairs : U64 } -> Try({}, [TooLarge])
check_counts = |{ features, verbs, pairs }|
	if features > max_features or verbs > max_verbs or pairs > max_pairs {
		Err(TooLarge)
	} else {
		Ok({})
	}

## Refuse counts past the RGEO limits, or a single-LOD raw-coordinate
## encoding of them past the buffer limit.
check_limits : { features : U64, verbs : U64, pairs : U64 } -> Try({}, [TooLarge])
check_limits = |counts| {
	check_counts(counts)?
	encoded = header_len + lod_entry_len + counts.features * feature_entry_len + counts.verbs + counts.pairs * 8
	if (encoded > max_bytes) Err(TooLarge) else Ok({})
}

## Lay out validated raw-coordinate sections behind a single-LOD header.
assemble : { count : U32, table : List(U8), verbs : List(U8), coords : List(U8), pairs : U32, bounds : Geometry.WorldRect } -> Geometry
assemble = |{ count, table, verbs, coords, pairs, bounds }| {
	# Header: magic, version 1, coord_kind 0, one LOD, no flags.
	start = magic.concat([1, 0, 1, 0])
	transform = put_f64(put_f64(put_f64(put_f64(start, 1.0), 1.0), 0.0), 0.0)
	counts = put_u32(put_u32(put_u32(put_u32(put_u32(transform, count), verbs.len().to_u32_wrap()), pairs), 0), 0)
	# LOD 0: threshold 0.0 covering every feature.
	lod = put_u32(put_u32(put_f32(counts, 0.0), 0), count)
	Geometry.{ bytes: lod.concat(table).concat(verbs).concat(coords), feature_count: count, vertex_count: pairs, bounds }
}

verb_of : Geometry.PathEl -> U8
verb_of = |element| match element {
	MoveTo(_, _) => 0
	LineTo(_, _) => 1
	QuadTo(_, _, _, _) => 2
	CubicTo(_, _, _, _, _, _) => 3
	Close => 4
}

points_of : Geometry.PathEl -> List((F32, F32))
points_of = |element| match element {
	MoveTo(x, y) => [(x, y)]
	LineTo(x, y) => [(x, y)]
	QuadTo(x1, y1, x, y) => [(x1, y1), (x, y)]
	CubicTo(x1, y1, x2, y2, x, y) => [(x1, y1), (x2, y2), (x, y)]
	Close => []
}

## Coordinate pairs a verb byte consumes, or `InvalidBytes` past `Close`.
verb_pairs : U8 -> Try(U64, Geometry.GeometryError)
verb_pairs = |verb| if verb == 0 or verb == 1 {
	Ok(1)
} else if verb == 2 {
	Ok(2)
} else if verb == 3 {
	Ok(3)
} else if verb == 4 {
	Ok(0)
} else {
	Err(InvalidBytes)
}

put_u32 : List(U8), U32 -> List(U8)
put_u32 = |bytes, value|
	bytes
		.append(value.to_u8_wrap())
		.append(value.shr_zf_wrap(8).to_u8_wrap())
		.append(value.shr_zf_wrap(16).to_u8_wrap())
		.append(value.shr_zf_wrap(24).to_u8_wrap())

put_u64 : List(U8), U64 -> List(U8)
put_u64 = |bytes, value| put_u32(put_u32(bytes, value.to_u32_wrap()), value.shr_zf_wrap(32).to_u32_wrap())

put_f32 : List(U8), F32 -> List(U8)
put_f32 = |bytes, value| put_u32(bytes, value.to_bits())

put_f64 : List(U8), F64 -> List(U8)
put_f64 = |bytes, value| put_u64(bytes, value.to_bits())

read_u8 : List(U8), U64 -> Try(U8, Geometry.GeometryError)
read_u8 = |bytes, at| bytes.get(at).map_err(|_| InvalidBytes)

read_u32 : List(U8), U64 -> Try(U32, Geometry.GeometryError)
read_u32 = |bytes, at| U32.from_le_bytes(bytes, at).map_err(|_| InvalidBytes)

read_f32 : List(U8), U64 -> Try(F32, Geometry.GeometryError)
read_f32 = |bytes, at| read_u32(bytes, at).map_ok(|bits| F32.from_bits(bits))

read_f64 : List(U8), U64 -> Try(F64, Geometry.GeometryError)
read_f64 = |bytes, at| U64.from_le_bytes(bytes, at).map_ok(|bits| F64.from_bits(bits)).map_err(|_| InvalidBytes)

# ---------------------------------------------------------------------------
# RGEO v1 decoding

## The LOD table: finite non-negative thresholds starting at 0.0 and strictly
## increasing, over contiguous feature ranges with LOD 0 covering
## `feature_count` features from the start.
read_lods : List(U8), U64, U64 -> Try(List({ start : U64, len : U64 }), Geometry.GeometryError)
read_lods = |bytes, lod_count, feature_count| {
	if header_len + lod_count * lod_entry_len > bytes.len() {
		return Err(InvalidBytes)
	}
	var $lods = []
	var $next = 0.U64
	var $previous = 0.0.F32
	var $level = 0.U64
	while $level < lod_count {
		at = header_len + $level * lod_entry_len
		threshold = read_f32(bytes, at)?
		start = read_u32(bytes, at + 4)?.to_u64()
		len = read_u32(bytes, at + 8)?.to_u64()
		if !threshold.is_finite() or threshold < 0.0 or start != $next {
			return Err(InvalidBytes)
		}
		if $level == 0 and (threshold != 0.0 or len != feature_count) {
			return Err(InvalidBytes)
		}
		if $level > 0 and threshold <= $previous {
			return Err(InvalidBytes)
		}
		$lods = $lods.append({ start, len })
		$next = start + len
		$previous = threshold
		$level = $level + 1
	}
	Ok($lods)
}

## Where each section of a decoded buffer starts, after the header checks.
Sections : {
	bytes : List(U8),
	kind : U8,
	table_start : U64,
	verbs_start : U64,
	verb_count : U64,
	coords_start : U64,
	coords_len : U64,
	coord_count : U64,
}

## Validate one feature table entry: its verbs, declared box and coordinates.
check_feature : Sections, U64 -> Try({ id : U32, pairs : U64, min_x : F32, min_y : F32, max_x : F32, max_y : F32 }, Geometry.GeometryError)
check_feature = |sections, index| {
	bytes = sections.bytes
	at = sections.table_start + index * feature_entry_len
	id = read_u32(bytes, at)?
	verb_start = read_u32(bytes, at + 4)?.to_u64()
	verb_len = read_u32(bytes, at + 8)?.to_u64()
	coord_start = read_u32(bytes, at + 12)?.to_u64()
	min_x = read_f32(bytes, at + 16)?
	min_y = read_f32(bytes, at + 20)?
	max_x = read_f32(bytes, at + 24)?
	max_y = read_f32(bytes, at + 28)?
	if verb_start > sections.verb_count or verb_len > sections.verb_count - verb_start {
		return Err(InvalidBytes)
	}
	if verb_len == 0 {
		return Err(EmptyFeature(id))
	}
	verbs = bytes.sublist({ start: sections.verbs_start + verb_start, len: verb_len })
	pairs = check_verbs(verbs, id)?
	if !(min_x.is_finite() and min_y.is_finite() and max_x.is_finite() and max_y.is_finite()) {
		return Err(NonFinite(id))
	}
	if min_x > max_x or min_y > max_y {
		return Err(InvalidBytes)
	}
	if sections.kind == 0 {
		if coord_start > sections.coord_count or pairs > sections.coord_count - coord_start {
			return Err(InvalidBytes)
		}
		var $pair = 0.U64
		while $pair < pairs {
			x = read_f32(bytes, sections.coords_start + (coord_start + $pair) * 8)?
			y = read_f32(bytes, sections.coords_start + (coord_start + $pair) * 8 + 4)?
			if !(x.is_finite() and y.is_finite()) {
				return Err(NonFinite(id))
			}
			$pair = $pair + 1
		}
	} else {
		if coord_start > sections.coords_len {
			return Err(InvalidBytes)
		}
		_points = decode_varint_points(bytes, { start: sections.coords_start + coord_start, end: sections.coords_start + sections.coords_len }, verbs)?
	}
	Ok({ id, pairs, min_x, min_y, max_x, max_y })
}

## Validate a feature's verb bytes and count the coordinate pairs they consume.
check_verbs : List(U8), U32 -> Try(U64, Geometry.GeometryError)
check_verbs = |verbs, id| {
	var $expect_move = Bool.True
	var $pairs = 0.U64
	for verb in verbs {
		$pairs = $pairs + verb_pairs(verb)?
		if $expect_move and verb != verb_move {
			return Err(MissingMoveTo(id))
		}
		$expect_move = verb == verb_close
	}
	Ok($pairs)
}

## Decode a feature's zigzag-delta-varint coordinates (`coord_kind` 1) from
## the bytes `start..end`. Deltas accumulate from (0, 0), and the accumulator
## resets at every `MoveTo`.
decode_varint_points : List(U8), { start : U64, end : U64 }, List(U8) -> Try(List((I64, I64)), Geometry.GeometryError)
decode_varint_points = |bytes, { start, end }, verbs| {
	var $at = start
	var $x = 0.I64
	var $y = 0.I64
	var $points = []
	for verb in verbs {
		if verb == verb_move {
			$x = 0
			$y = 0
		}
		var $left = verb_pairs(verb)?
		while $left > 0 {
			(dx, after_x) = read_varint(bytes, $at, end)?
			(dy, after_y) = read_varint(bytes, after_x, end)?
			$x = $x + unzigzag(dx)
			$y = $y + unzigzag(dy)
			$points = $points.append(($x, $y))
			$at = after_y
			$left = $left - 1
		}
	}
	Ok($points)
}

## Read an unsigned LEB128 varint of at most five bytes that fits a U32 and
## ends before `end`, returning it and the offset after it.
read_varint : List(U8), U64, U64 -> Try((U32, U64), Geometry.GeometryError)
read_varint = |bytes, at, end| {
	var $value = 0.U32
	var $index = 0.U64
	while $index < 5 {
		if at + $index >= end {
			return Err(InvalidBytes)
		}
		byte = read_u8(bytes, at + $index)?
		payload = byte.bitwise_and(0x7F)
		if $index == 4 and payload > 0x0F {
			return Err(InvalidBytes)
		}
		$value = $value.bitwise_or(payload.to_u32().shl_wrap(($index * 7).to_u8_wrap()))
		if byte.bitwise_and(0x80) == 0 {
			return Ok(($value, at + $index + 1))
		}
		$index = $index + 1
	}
	Err(InvalidBytes)
}

## Undo zigzag encoding: 0, 1, 2, 3, 4 -> 0, -1, 1, -2, 2.
unzigzag : U32 -> I64
unzigzag = |value| {
	half = value.shr_zf_wrap(1).to_i64()
	if (value.bitwise_and(1) == 0) half else -half - 1
}

# ---------------------------------------------------------------------------
# Arcs

## An ellipse: center, radii and the cosine and sine of its x-axis rotation.
Ellipse : { cx : F64, cy : F64, rx : F64, ry : F64, cos_phi : F64, sin_phi : F64 }

## Cosine and sine of an angle in turns, exact at multiples of a quarter turn
## so axis-aligned arcs land on exact coordinates.
turn_cos_sin : F64 -> (F64, F64)
turn_cos_sin = |turns| {
	quarters = turns * 4.0
	match quarters.round_to_i64_try() {
		Ok(whole) if whole.to_f64() == quarters => {
			phase = whole.rem_by(4)
			if phase == 0 {
				(1.0, 0.0)
			} else if phase == 1 or phase == -3 {
				(0.0, 1.0)
			} else if phase == 2 or phase == -2 {
				(-1.0, 0.0)
			} else {
				(0.0, -1.0)
			}
		}
		_ => {
			radians = turns * F64.tau
			(radians.cos(), radians.sin())
		}
	}
}

## The point at `turns` around the ellipse.
ellipse_point : Ellipse, F64 -> (F64, F64)
ellipse_point = |ellipse, turns| {
	(cos, sin) = turn_cos_sin(turns)
	map_unit(ellipse, cos, sin)
}

## Map a unit-circle point onto the ellipse.
map_unit : Ellipse, F64, F64 -> (F64, F64)
map_unit = |{ cx, cy, rx, ry, cos_phi, sin_phi }, ux, uy| {
	ex = rx * ux
	ey = ry * uy
	(cx + ex * cos_phi - ey * sin_phi, cy + ex * sin_phi + ey * cos_phi)
}

## Cubic segments of at most a quarter turn tracing the ellipse from turn
## `theta` through `delta` turns (negative runs backwards), ending exactly at
## `end`.
ellipse_cubics : Ellipse, F64, F64, (F64, F64) -> List(Geometry.PathEl)
ellipse_cubics = |ellipse, theta, delta, end| {
	var $count = 1.U64
	while delta.abs() > 0.25 * $count.to_f64() + 1.0e-9 {
		$count = $count + 1
	}
	step = delta / $count.to_f64()
	k = 4.0 / 3.0 * (step * F64.tau / 4.0).tan()
	var $segments = []
	var $index = 0.U64
	while $index < $count {
		t1 = theta + step * $index.to_f64()
		t2 = theta + step * ($index + 1).to_f64()
		(cos1, sin1) = turn_cos_sin(t1)
		(cos2, sin2) = turn_cos_sin(t2)
		(c1x, c1y) = map_unit(ellipse, cos1 - k * sin1, sin1 + k * cos1)
		(c2x, c2y) = map_unit(ellipse, cos2 + k * sin2, sin2 - k * cos2)
		(px, py) = if ($index + 1 == $count) end else map_unit(ellipse, cos2, sin2)
		$segments = $segments.append(CubicTo(c1x.to_f32_wrap(), c1y.to_f32_wrap(), c2x.to_f32_wrap(), c2y.to_f32_wrap(), px.to_f32_wrap(), py.to_f32_wrap()))
		$index = $index + 1
	}
	$segments
}

## SVG elliptical arc from (`x1`, `y1`) to (`x2`, `y2`) by endpoint-to-center
## conversion (SVG 1.1 F.6.5, radii scaled up when too small). Equal endpoints
## draw nothing; a zero radius draws a line.
svg_arc : { x1 : F64, y1 : F64, rx : F64, ry : F64, degrees : F64, large : Bool, sweep : Bool, x2 : F64, y2 : F64 } -> List(Geometry.PathEl)
svg_arc = |{ x1, y1, rx, ry, degrees, large, sweep, x2, y2 }| {
	if x1 == x2 and y1 == y2 {
		return []
	}
	if rx == 0.0 or ry == 0.0 {
		return [LineTo(x2.to_f32_wrap(), y2.to_f32_wrap())]
	}
	(cos_phi, sin_phi) = turn_cos_sin(degrees / 360.0)
	hx = (x1 - x2) / 2.0
	hy = (y1 - y2) / 2.0
	x1p = cos_phi * hx + sin_phi * hy
	y1p = cos_phi * hy - sin_phi * hx
	abs_rx = rx.abs()
	abs_ry = ry.abs()
	lambda = (x1p * x1p) / (abs_rx * abs_rx) + (y1p * y1p) / (abs_ry * abs_ry)
	grow = if (lambda > 1.0) lambda.sqrt() else 1.0
	rxs = abs_rx * grow
	rys = abs_ry * grow
	numerator = rxs * rxs * rys * rys - rxs * rxs * y1p * y1p - rys * rys * x1p * x1p
	denominator = rxs * rxs * y1p * y1p + rys * rys * x1p * x1p
	factor = (numerator / denominator).max(0.0).sqrt()
	coefficient = if (large == sweep) -factor else factor
	cxp = coefficient * rxs * y1p / rys
	cyp = 0.0 - coefficient * rys * x1p / rxs
	cx = cos_phi * cxp - sin_phi * cyp + (x1 + x2) / 2.0
	cy = sin_phi * cxp + cos_phi * cyp + (y1 + y2) / 2.0
	ux = (x1p - cxp) / rxs
	uy = (y1p - cyp) / rys
	vx = (0.0 - x1p - cxp) / rxs
	vy = (0.0 - y1p - cyp) / rys
	theta = F64.atan2({ x: ux, y: uy }) / F64.tau
	raw = F64.atan2({ x: ux * vx + uy * vy, y: ux * vy - uy * vx }) / F64.tau
	delta =
		if !sweep and raw > 0.0 {
			raw - 1.0
		} else if sweep and raw < 0.0 {
			raw + 1.0
		} else {
			raw
		}
	ellipse_cubics({ cx, cy, rx: rxs, ry: rys, cos_phi, sin_phi }, theta, delta, (x2, y2))
}

## The radius-0.5 circle as four cubic quarter-turn segments.
unit_circle_path : List(Geometry.PathEl)
unit_circle_path = {
	# 0.5 * 0.5522847498, the cubic circle constant at radius 0.5.
	k = 0.2761423749
	[
		MoveTo(0.5, 0.0),
		CubicTo(0.5, k, k, 0.5, 0.0, 0.5),
		CubicTo(-k, 0.5, -0.5, k, -0.5, 0.0),
		CubicTo(-0.5, -k, -k, -0.5, 0.0, -0.5),
		CubicTo(k, -0.5, 0.5, -k, 0.5, 0.0),
		Close,
	]
}

# ---------------------------------------------------------------------------
# SVG path data

## Parser state: the elements so far, the current point, the subpath start,
## the previous command's last control point and kind (`Cubic` or `Quad`
## allow `S`/`T` reflection), and whether a `Close` was just written.
SvgState : {
	out : List(Geometry.PathEl),
	x : F64,
	y : F64,
	start_x : F64,
	start_y : F64,
	control_x : F64,
	control_y : F64,
	last : [Cubic, Quad, Other],
	closed : Bool,
}

## Parse SVG path data into path elements.
parse_path : Str -> Try(List(Geometry.PathEl), Geometry.SvgParseError)
parse_path = |d| {
	bytes = d.to_utf8()
	var $state = { out: [], x: 0.0, y: 0.0, start_x: 0.0, start_y: 0.0, control_x: 0.0, control_y: 0.0, last: Other, closed: Bool.False }
	var $command = 0.U8
	var $at = skip_separators(bytes, 0)
	while $at < bytes.len() {
		byte = bytes.get($at) ?? 0
		if is_command(byte) {
			if $command == 0 and byte != 'M' and byte != 'm' {
				return Err(MissingMoveTo)
			}
			$command = byte
			if byte == 'Z' or byte == 'z' {
				$state = close_subpath($state)
				$at = $at + 1
			} else {
				(next, after) = run_command($state, byte, bytes, $at + 1)?
				$state = next
				$at = after
			}
		} else if starts_number(byte) {
			if $command == 0 {
				return Err(MissingMoveTo)
			}
			if $command == 'Z' or $command == 'z' {
				return Err(UnexpectedChar(byte))
			}
			# Coordinates after a moveto's first pair are implicit linetos.
			repeat =
				if $command == 'M' {
					'L'
				} else if $command == 'm' {
					'l'
				} else {
					$command
				}
			(next, after) = run_command($state, repeat, bytes, $at)?
			$state = next
			$at = after
			$command = repeat
		} else {
			return Err(UnexpectedChar(byte))
		}
		$at = skip_separators(bytes, $at)
	}
	Ok($state.out)
}

is_command : U8 -> Bool
is_command = |byte| command_letters.contains(byte)

command_letters : List(U8)
command_letters = "MmLlHhVvCcSsQqTtAaZz".to_utf8()

starts_number : U8 -> Bool
starts_number = |byte| is_digit(byte) or byte == '+' or byte == '-' or byte == '.'

is_digit : U8 -> Bool
is_digit = |byte| byte >= '0' and byte <= '9'

is_separator : U8 -> Bool
is_separator = |byte| byte == ' ' or byte == '\t' or byte == '\n' or byte == '\r' or byte == 0x0C or byte == ','

skip_separators : List(U8), U64 -> U64
skip_separators = |bytes, at| {
	var $at = at
	while $at < bytes.len() and is_separator(bytes.get($at) ?? 0) {
		$at = $at + 1
	}
	$at
}

skip_digits : List(U8), U64 -> U64
skip_digits = |bytes, at| {
	var $at = at
	while $at < bytes.len() and is_digit(bytes.get($at) ?? 0) {
		$at = $at + 1
	}
	$at
}

## Read one SVG number after optional separators: a sign, digits with an
## optional fraction (`.5`, `5.`, and `1.2.3` reads `1.2` then `.3`), and an
## optional exponent.
read_number : List(U8), U64 -> Try((F64, U64), Geometry.SvgParseError)
read_number = |bytes, at| {
	start = skip_separators(bytes, at)
	first = bytes.get(start) ? |_| UnexpectedEnd
	if !starts_number(first) {
		return Err(UnexpectedChar(first))
	}
	signed = if (first == '+' or first == '-') start + 1 else start
	whole_end = skip_digits(bytes, signed)
	fraction_end = if (bytes.get(whole_end) == Ok('.')) skip_digits(bytes, whole_end + 1) else whole_end
	digits = (whole_end - signed) + (if (fraction_end > whole_end) fraction_end - whole_end - 1 else 0)
	end =
		match bytes.get(fraction_end) {
			Ok(e) if e == 'e' or e == 'E' => {
				exponent_sign = bytes.get(fraction_end + 1) ?? 0
				exponent_start = if (exponent_sign == '+' or exponent_sign == '-') fraction_end + 2 else fraction_end + 1
				exponent_end = skip_digits(bytes, exponent_start)
				if exponent_end == exponent_start {
					return Err(InvalidNumber(number_text(bytes, start, exponent_start)))
				}
				exponent_end
			}
			_ => fraction_end
		}
	text = number_text(bytes, start, end)
	if digits == 0 {
		return Err(InvalidNumber(text))
	}
	value = F64.from_str(text) ? |_| InvalidNumber(text)
	if !value.is_finite() {
		return Err(InvalidNumber(text))
	}
	Ok((value, end))
}

number_text : List(U8), U64, U64 -> Str
number_text = |bytes, start, end| Str.from_utf8_lossy(bytes.sublist({ start, len: end - start }))

## Read an arc flag: a single `0` or `1` after optional separators.
read_flag : List(U8), U64 -> Try((Bool, U64), Geometry.SvgParseError)
read_flag = |bytes, at| {
	start = skip_separators(bytes, at)
	byte = bytes.get(start) ? |_| UnexpectedEnd
	if byte == '0' {
		Ok((Bool.False, start + 1))
	} else if byte == '1' {
		Ok((Bool.True, start + 1))
	} else {
		Err(UnexpectedChar(byte))
	}
}

## Append a drawing element, first reopening the subpath at its start when
## the previous element closed it.
draw : SvgState, Geometry.PathEl -> SvgState
draw = |state, element| {
	opened = if (state.closed) state.out.append(MoveTo(state.start_x.to_f32_wrap(), state.start_y.to_f32_wrap())) else state.out
	{ ..state, out: opened.append(element), closed: Bool.False }
}

close_subpath : SvgState -> SvgState
close_subpath = |state|
	if state.closed {
		state
	} else {
		{ ..state, out: state.out.append(Close), x: state.start_x, y: state.start_y, last: Other, closed: Bool.True }
	}

line_to : SvgState, F64, F64 -> SvgState
line_to = |state, x, y| { ..draw(state, LineTo(x.to_f32_wrap(), y.to_f32_wrap())), x, y, last: Other }

## Run one command's argument group starting at `at`; relative commands
## (lower case) offset every coordinate by the current point.
run_command : SvgState, U8, List(U8), U64 -> Try((SvgState, U64), Geometry.SvgParseError)
run_command = |state, command, bytes, at| {
	relative = command >= 'a'
	letter = if (relative) command - 32 else command
	base_x = if (relative) state.x else 0.0
	base_y = if (relative) state.y else 0.0
	if letter == 'M' {
		(x, after_x) = read_number(bytes, at)?
		(y, after_y) = read_number(bytes, after_x)?
		px = base_x + x
		py = base_y + y
		Ok(({ ..state, out: state.out.append(MoveTo(px.to_f32_wrap(), py.to_f32_wrap())), x: px, y: py, start_x: px, start_y: py, last: Other, closed: Bool.False }, after_y))
	} else if letter == 'L' {
		(x, after_x) = read_number(bytes, at)?
		(y, after_y) = read_number(bytes, after_x)?
		Ok((line_to(state, base_x + x, base_y + y), after_y))
	} else if letter == 'H' {
		(x, after) = read_number(bytes, at)?
		Ok((line_to(state, base_x + x, state.y), after))
	} else if letter == 'V' {
		(y, after) = read_number(bytes, at)?
		Ok((line_to(state, state.x, base_y + y), after))
	} else if letter == 'C' or letter == 'S' {
		(x1, y1, after_first) =
			if letter == 'C' {
				(cx1, a1) = read_number(bytes, at)?
				(cy1, a2) = read_number(bytes, a1)?
				(base_x + cx1, base_y + cy1, a2)
			} else if state.last == Cubic {
				(2.0 * state.x - state.control_x, 2.0 * state.y - state.control_y, at)
			} else {
				(state.x, state.y, at)
			}
		(x2, a3) = read_number(bytes, after_first)?
		(y2, a4) = read_number(bytes, a3)?
		(x, a5) = read_number(bytes, a4)?
		(y, a6) = read_number(bytes, a5)?
		c2x = base_x + x2
		c2y = base_y + y2
		px = base_x + x
		py = base_y + y
		drawn = draw(state, CubicTo(x1.to_f32_wrap(), y1.to_f32_wrap(), c2x.to_f32_wrap(), c2y.to_f32_wrap(), px.to_f32_wrap(), py.to_f32_wrap()))
		Ok(({ ..drawn, x: px, y: py, control_x: c2x, control_y: c2y, last: Cubic }, a6))
	} else if letter == 'Q' or letter == 'T' {
		(qx, qy, after_control) =
			if letter == 'Q' {
				(cx, a1) = read_number(bytes, at)?
				(cy, a2) = read_number(bytes, a1)?
				(base_x + cx, base_y + cy, a2)
			} else if state.last == Quad {
				(2.0 * state.x - state.control_x, 2.0 * state.y - state.control_y, at)
			} else {
				(state.x, state.y, at)
			}
		(x, a3) = read_number(bytes, after_control)?
		(y, a4) = read_number(bytes, a3)?
		px = base_x + x
		py = base_y + y
		drawn = draw(state, QuadTo(qx.to_f32_wrap(), qy.to_f32_wrap(), px.to_f32_wrap(), py.to_f32_wrap()))
		Ok(({ ..drawn, x: px, y: py, control_x: qx, control_y: qy, last: Quad }, a4))
	} else if letter == 'A' {
		(rx, a1) = read_number(bytes, at)?
		(ry, a2) = read_number(bytes, a1)?
		(degrees, a3) = read_number(bytes, a2)?
		(large, a4) = read_flag(bytes, a3)?
		(sweep, a5) = read_flag(bytes, a4)?
		(x, a6) = read_number(bytes, a5)?
		(y, a7) = read_number(bytes, a6)?
		px = base_x + x
		py = base_y + y
		segments = svg_arc({ x1: state.x, y1: state.y, rx, ry, degrees, large, sweep, x2: px, y2: py })
		drawn = segments.fold(state, |acc, segment| draw(acc, segment))
		Ok(({ ..drawn, x: px, y: py, last: Other }, a7))
	} else {
		Err(UnexpectedChar(command))
	}
}

# ---------------------------------------------------------------------------
# Tests

## Replace bytes starting at `at` (test helper).
patch : List(U8), U64, List(U8) -> List(U8)
patch = |bytes, at, values| bytes.take_first(at).concat(values).concat(bytes.drop_first(at + values.len()))

## A unit-transform RGEO v1 header (test helper).
test_header : { kind : U8, lods : U8, flags : U8, features : U32, verbs : U32, coords : U32, index : U32 } -> List(U8)
test_header = |{ kind, lods, flags, features, verbs, coords, index }| {
	transform = put_f64(put_f64(put_f64(put_f64(magic.concat([1, kind, lods, flags]), 1.0), 1.0), 0.0), 0.0)
	put_u32(put_u32(put_u32(put_u32(put_u32(transform, features), verbs), coords), index), 0)
}

## A feature table entry (test helper).
test_entry : { id : U32, verb_start : U32, verb_len : U32, coord_start : U32 }, (F32, F32, F32, F32) -> List(U8)
test_entry = |{ id, verb_start, verb_len, coord_start }, (min_x, min_y, max_x, max_y)|
	put_f32(put_f32(put_f32(put_f32(put_u32(put_u32(put_u32(put_u32([], id), verb_start), verb_len), coord_start), min_x), min_y), max_x), max_y)

## Every raw coordinate of a single-LOD `coord_kind` 0 geometry (test helper).
test_coords : Geometry -> List(F32)
test_coords = |geometry| {
	bytes = Geometry.to_bytes(geometry)
	verbs = (U32.from_le_bytes(bytes, 44) ?? 0).to_u64()
	start = header_len + lod_entry_len + geometry.feature_count.to_u64() * feature_entry_len + verbs
	var $values = []
	var $at = start
	while $at + 4 <= bytes.len() {
		$values = $values.append(F32.from_bits(U32.from_le_bytes(bytes, $at) ?? 0))
		$at = $at + 4
	}
	$values
}

near : F32, F32 -> Bool
near = |a, b| (a - b).abs() < 0.0001

all_near : List(F32), List(F32) -> Bool
all_near = |actual, expected| actual.len() == expected.len() and actual.map_with_index(|value, index| near(value, expected.get(index) ?? F32.nan)).all(|ok| ok)

triangle : List(Geometry.Feature)
triangle = [{ id: 7, path: [MoveTo(0.0, 0.0), LineTo(10.0, 0.0), LineTo(0.0, 10.0), Close] }]

## The canonical interop vector: one triangle, 132 bytes.
canonical : List(U8)
canonical = [
	# magic, version 1, coord_kind 0, one LOD, no flags
	[82, 71, 69, 79, 1, 0, 1, 0],
	# scale_x 1.0, scale_y 1.0, offset_x 0.0, offset_y 0.0
	[0, 0, 0, 0, 0, 0, 0xF0, 0x3F],
	[0, 0, 0, 0, 0, 0, 0xF0, 0x3F],
	[0, 0, 0, 0, 0, 0, 0, 0],
	[0, 0, 0, 0, 0, 0, 0, 0],
	# feature_count 1, verb_count 4, coord_count 3, index_len 0, reserved 0
	[1, 0, 0, 0, 4, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
	# LOD 0: threshold 0.0, start 0, len 1
	[0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0],
	# feature: id 7, verbs 0..4, coords from 0, box (0, 0)-(10, 10)
	[7, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0],
	[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x20, 0x41, 0, 0, 0x20, 0x41],
	# verbs: MoveTo, LineTo, LineTo, Close
	[0, 1, 1, 4],
	# coords (0, 0), (10, 0), (0, 10)
	[0, 0, 0, 0, 0, 0, 0, 0],
	[0, 0, 0x20, 0x41, 0, 0, 0, 0],
	[0, 0, 0, 0, 0, 0, 0x20, 0x41],
].join()

## `build` of the canonical triangle produces exactly the interop bytes.
expect {
	geometry = Geometry.build(triangle)?
	bytes = Geometry.to_bytes(geometry)
	bytes.len() == 132 and bytes == canonical and geometry.feature_count == 1 and geometry.vertex_count == 3 and geometry.bounds == Geometry.WorldRect.{ x: 0.0, y: 0.0, w: 10.0, h: 10.0 }
}

## `from_bytes` round-trips the canonical bytes.
expect Geometry.from_bytes(canonical) == Geometry.build(triangle)

## The empty geometry is valid RGEO with zero bounds, and `build([])` is it.
expect {
	empty = Geometry.empty
	built = Geometry.build([])?
	empty.feature_count == 0 and empty.vertex_count == 0 and empty.bounds == Geometry.WorldRect.{ x: 0.0, y: 0.0, w: 0.0, h: 0.0 } and built == empty and Geometry.from_bytes(Geometry.to_bytes(empty)) == Ok(empty) and Geometry.to_bytes(empty).len() == 72
}

## `square` builds an equal-sided rectangle.
expect Geometry.WorldRect.square(1.0, 2.0, 3.0) == Geometry.WorldRect.{ x: 1.0, y: 2.0, w: 3.0, h: 3.0 }

## Feature boxes include control points; bounds are their union.
expect {
	geometry = Geometry.build([
		{ id: 1, path: [MoveTo(0.0, 0.0), CubicTo(-5.0, 20.0, 5.0, 20.0, 10.0, 0.0)] },
		{ id: 2, path: [MoveTo(30.0, -3.0), QuadTo(40.0, -8.0, 50.0, -3.0), Close, MoveTo(1.0, 1.0)] },
	])?
	entry_two = header_len + lod_entry_len + feature_entry_len
	box_two = [16, 20, 24, 28].map(|offset| F32.from_bits(U32.from_le_bytes(Geometry.to_bytes(geometry), entry_two + offset) ?? 0))
	geometry.bounds == Geometry.WorldRect.{ x: -5.0, y: -8.0, w: 55.0, h: 28.0 } and geometry.vertex_count == 8 and box_two == [1.0, -8.0, 50.0, 1.0] and Geometry.from_bytes(Geometry.to_bytes(geometry)) == Ok(geometry)
}

## `build` refuses empty features, missing movetos, non-finite points and duplicate ids.
expect {
	empty_feature = Geometry.build([{ id: 3, path: [] }])
	first_not_move = Geometry.build([{ id: 4, path: [LineTo(1.0, 1.0)] }])
	after_close = Geometry.build([{ id: 5, path: [MoveTo(0.0, 0.0), LineTo(1.0, 0.0), Close, LineTo(2.0, 2.0)] }])
	close_close = Geometry.build([{ id: 6, path: [MoveTo(0.0, 0.0), Close, Close] }])
	nan = Geometry.build([{ id: 7, path: [MoveTo(F32.nan, 0.0)] }])
	infinite = Geometry.build([{ id: 8, path: [MoveTo(0.0, 0.0), CubicTo(0.0, 0.0, F32.infinity, 0.0, 1.0, 1.0)] }])
	duplicate = Geometry.build([{ id: 9, path: [MoveTo(0.0, 0.0)] }, { id: 2, path: [MoveTo(0.0, 0.0)] }, { id: 9, path: [MoveTo(0.0, 0.0)] }])
	empty_feature == Err(EmptyFeature(3)) and first_not_move == Err(MissingMoveTo(4)) and after_close == Err(MissingMoveTo(5)) and close_close == Err(MissingMoveTo(6)) and nan == Err(NonFinite(7)) and infinite == Err(NonFinite(8)) and duplicate == Err(DuplicateId(9))
}

## Feature, verb, pair and byte limits refuse with `TooLarge`.
expect {
	at_limit = check_limits({ features: 1000000, verbs: 0, pairs: 0 }) == Ok({})
	features = check_limits({ features: 1000001, verbs: 0, pairs: 0 }) == Err(TooLarge)
	verbs = check_limits({ features: 1, verbs: 4000001, pairs: 0 }) == Err(TooLarge)
	pairs = check_limits({ features: 1, verbs: 0, pairs: 4000001 }) == Err(TooLarge)
	encoded = check_limits({ features: 1000000, verbs: 4000000, pairs: 0 }) == Err(TooLarge)
	# Compressed coordinates may reach the pair limit inside the byte limit.
	compressed = check_counts({ features: 1000000, verbs: 4000000, pairs: 4000000 }) == Ok({})
	at_limit and features and verbs and pairs and encoded and compressed
}

## `build` checks the feature limit before reading any feature.
expect Geometry.build(List.repeat({ id: 0, path: [] }, 1000001)) == Err(TooLarge)

## `from_bytes` refuses truncated buffers, bad magic and unknown versions.
expect {
	truncated = Geometry.from_bytes(canonical.take_first(131)) == Err(InvalidBytes)
	short_header = Geometry.from_bytes(canonical.take_first(40)) == Err(InvalidBytes)
	extra = Geometry.from_bytes(canonical.append(0)) == Err(InvalidBytes)
	nothing = Geometry.from_bytes([]) == Err(InvalidBytes)
	bad_magic = Geometry.from_bytes(patch(canonical, 0, ['X'])) == Err(InvalidBytes)
	version = Geometry.from_bytes(patch(canonical, 4, [2])) == Err(UnsupportedVersion(2))
	truncated and short_header and extra and nothing and bad_magic and version
}

## `from_bytes` refuses bad header fields.
expect {
	no_lods = Geometry.from_bytes(patch(canonical, 6, [0])) == Err(InvalidBytes)
	nine_lods = Geometry.from_bytes(patch(canonical, 6, [9])) == Err(TooLarge)
	kind = Geometry.from_bytes(patch(canonical, 5, [2])) == Err(InvalidBytes)
	flags = Geometry.from_bytes(patch(canonical, 7, [2])) == Err(InvalidBytes)
	index_flag = Geometry.from_bytes(patch(canonical, 7, [1])) == Err(InvalidBytes)
	reserved = Geometry.from_bytes(patch(canonical, 56, [1])) == Err(InvalidBytes)
	zero_scale = Geometry.from_bytes(patch(canonical, 8, put_f64([], 0.0))) == Err(InvalidBytes)
	nan_offset = Geometry.from_bytes(patch(canonical, 32, put_f64([], F64.nan))) == Err(InvalidBytes)
	features = Geometry.from_bytes(patch(canonical, 40, put_u32([], 1000001))) == Err(TooLarge)
	lod_threshold = Geometry.from_bytes(patch(canonical, 60, put_f32([], 1.0))) == Err(InvalidBytes)
	no_lods and nine_lods and kind and flags and index_flag and reserved and zero_scale and nan_offset and features and lod_threshold
}

## `from_bytes` refuses bad features: NaN points, bad verbs, bad boxes and duplicate ids.
expect {
	nan_coordinate = Geometry.from_bytes(patch(canonical, 108, put_f32([], F32.nan))) == Err(NonFinite(7))
	verb_nine = Geometry.from_bytes(patch(canonical, 104, [9])) == Err(InvalidBytes)
	first_line = Geometry.from_bytes(patch(canonical, 104, [1])) == Err(MissingMoveTo(7))
	empty_feature = Geometry.from_bytes(patch(canonical, 80, put_u32([], 0))) == Err(EmptyFeature(7))
	verb_range = Geometry.from_bytes(patch(canonical, 80, put_u32([], 5))) == Err(InvalidBytes)
	inverted_box = Geometry.from_bytes(patch(canonical, 88, put_f32([], 11.0))) == Err(InvalidBytes)
	infinite_box = Geometry.from_bytes(patch(canonical, 96, put_f32([], F32.infinity))) == Err(NonFinite(7))
	two = Geometry.to_bytes(Geometry.build([{ id: 1, path: [MoveTo(0.0, 0.0)] }, { id: 2, path: [MoveTo(1.0, 1.0)] }]) ?? Geometry.empty)
	duplicate = Geometry.from_bytes(patch(two, header_len + lod_entry_len + feature_entry_len, put_u32([], 1))) == Err(DuplicateId(1))
	nan_coordinate and verb_nine and first_line and empty_feature and verb_range and inverted_box and infinite_box and duplicate
}

## Coarser LODs must be contiguous, strictly coarser, and reuse LOD 0 ids.
expect {
	table = test_entry({ id: 3, verb_start: 0, verb_len: 1, coord_start: 0 }, (1.0, 2.0, 1.0, 2.0))
	coarse = |id| test_entry({ id, verb_start: 0, verb_len: 1, coord_start: 0 }, (1.0, 2.0, 1.0, 2.0))
	head = |threshold| test_header({ kind: 0, lods: 2, flags: 0, features: 1, verbs: 1, coords: 1, index: 0 }).concat(put_u32(put_u32(put_f32([], 0.0), 0), 1)).concat(put_u32(put_u32(put_f32([], threshold), 1), 1))
	tail = [0].concat(put_f32(put_f32([], 1.0), 2.0))
	good = head(2.0).concat(table).concat(coarse(3)).concat(tail)
	stranger = head(2.0).concat(table).concat(coarse(4)).concat(tail)
	flat = head(0.0).concat(table).concat(coarse(3)).concat(tail)
	decoded = Geometry.from_bytes(good)?
	decoded.feature_count == 1 and decoded.vertex_count == 1 and decoded.bounds == Geometry.WorldRect.{ x: 1.0, y: 2.0, w: 0.0, h: 0.0 } and Geometry.from_bytes(stranger) == Err(InvalidBytes) and Geometry.from_bytes(flat) == Err(InvalidBytes)
}

## A trailing index needs flag bit 0; its bytes are not coordinates.
expect {
	with_index = patch(canonical, 7, [1]).concat([0xAA, 0xBB])
	declared = patch(with_index, 52, put_u32([], 2))
	decoded = Geometry.from_bytes(declared)?
	decoded.vertex_count == 3 and Geometry.from_bytes(patch(declared, 7, [0])) == Err(InvalidBytes)
}

## Unsigned LEB128 varints are at most five bytes and fit a U32; zigzag maps back to signed.
expect {
	small = read_varint([0x05], 0, 1) == Ok((5, 1))
	two_bytes = read_varint([0xD8, 0x04], 0, 2) == Ok((600, 2))
	largest = read_varint([0xFF, 0xFF, 0xFF, 0xFF, 0x0F], 0, 5) == Ok((0xFFFFFFFF, 5))
	overflow = read_varint([0xFF, 0xFF, 0xFF, 0xFF, 0x1F], 0, 5) == Err(InvalidBytes)
	too_long = read_varint([0x80, 0x80, 0x80, 0x80, 0x80, 0x01], 0, 6) == Err(InvalidBytes)
	truncated = read_varint([0x80], 0, 1) == Err(InvalidBytes)
	past_end = read_varint([0x80, 0x01], 0, 1) == Err(InvalidBytes)
	zigzag = [0, 1, 2, 3, 4, 0xFFFFFFFE, 0xFFFFFFFF].map(unzigzag) == [0, -1, 1, -2, 2, 2147483647, -2147483648]
	small and two_bytes and largest and overflow and too_long and truncated and past_end and zigzag
}

## A `coord_kind` 1 buffer decodes zigzag deltas that reset at every MoveTo.
expect {
	verbs = [0, 1, 4, 0, 1]
	# (300, 5), +(10, 0), then reset: (1, 1), +(0, 1)
	coords = [0xD8, 0x04, 10, 20, 0, 2, 2, 0, 2]
	bytes = test_header({ kind: 1, lods: 1, flags: 0, features: 1, verbs: 5, coords: 4, index: 0 })
		.concat(put_u32(put_u32(put_f32([], 0.0), 0), 1))
		.concat(test_entry({ id: 3, verb_start: 0, verb_len: 5, coord_start: 0 }, (1.0, 1.0, 310.0, 5.0)))
		.concat(verbs)
		.concat(coords)
	decoded = Geometry.from_bytes(bytes)?
	points = decode_varint_points(coords, { start: 0, end: coords.len() }, verbs) == Ok([(300, 5), (310, 5), (1, 1), (1, 2)])
	short = Geometry.from_bytes(bytes.drop_last(1)) == Err(InvalidBytes)
	overcount = Geometry.from_bytes(patch(bytes, 48, put_u32([], 3))) == Err(InvalidBytes)
	points and short and overcount and decoded.feature_count == 1 and decoded.vertex_count == 4 and decoded.bounds == Geometry.WorldRect.{ x: 1.0, y: 1.0, w: 309.0, h: 4.0 }
}

## SVG absolute and relative commands, H/V, and implicit repeats.
expect {
	absolute = parse_path("M10 20 L30 40") == Ok([MoveTo(10.0, 20.0), LineTo(30.0, 40.0)])
	relative = parse_path("m10 20 l5 5 h10 v-5 z m1 1") == Ok([MoveTo(10.0, 20.0), LineTo(15.0, 25.0), LineTo(25.0, 25.0), LineTo(25.0, 20.0), Close, MoveTo(11.0, 21.0)])
	lines = parse_path("M0,0H5V7h-2v-3") == Ok([MoveTo(0.0, 0.0), LineTo(5.0, 0.0), LineTo(5.0, 7.0), LineTo(3.0, 7.0), LineTo(3.0, 4.0)])
	repeats = parse_path("M0 0 10 0 10 10 m1 1 2 2") == Ok([MoveTo(0.0, 0.0), LineTo(10.0, 0.0), LineTo(10.0, 10.0), MoveTo(11.0, 11.0), LineTo(13.0, 13.0)])
	numbers = parse_path(" M-1.5e-3.5 1.2.3 +2E1-.25 ") == Ok([MoveTo(-0.0015, 0.5), LineTo(1.2, 0.3), LineTo(20.0, -0.25)])
	reopen = parse_path("M1 1 L2 1 Z L3 3 z z") == Ok([MoveTo(1.0, 1.0), LineTo(2.0, 1.0), Close, MoveTo(1.0, 1.0), LineTo(3.0, 3.0), Close])
	absolute and relative and lines and repeats and numbers and reopen
}

## SVG `S` and `T` reflect the previous control point only after a curve of their kind.
expect {
	smooth = parse_path("M0 0 C1 2 3 4 5 6 S9 10 11 12 s2 2 4 0") == Ok([MoveTo(0.0, 0.0), CubicTo(1.0, 2.0, 3.0, 4.0, 5.0, 6.0), CubicTo(7.0, 8.0, 9.0, 10.0, 11.0, 12.0), CubicTo(13.0, 14.0, 13.0, 14.0, 15.0, 12.0)])
	smooth_alone = parse_path("M0 0 S1 1 2 2") == Ok([MoveTo(0.0, 0.0), CubicTo(0.0, 0.0, 1.0, 1.0, 2.0, 2.0)])
	quad = parse_path("M0 0 Q1 1 2 0 T4 0 t2 0") == Ok([MoveTo(0.0, 0.0), QuadTo(1.0, 1.0, 2.0, 0.0), QuadTo(3.0, -1.0, 4.0, 0.0), QuadTo(5.0, 1.0, 6.0, 0.0)])
	quad_after_cubic = parse_path("M0 0 C1 1 2 2 3 3 T5 5") == Ok([MoveTo(0.0, 0.0), CubicTo(1.0, 1.0, 2.0, 2.0, 3.0, 3.0), QuadTo(3.0, 3.0, 5.0, 5.0)])
	smooth and smooth_alone and quad and quad_after_cubic
}

## SVG arcs become quarter-turn cubics ending exactly at the endpoint.
expect {
	# A semicircle over the top (sweep 1 runs clockwise on screen).
	over = parse_path("M0 0 A10 10 0 0 1 20 0")?
	over_ok = match over {
		[MoveTo(0.0, 0.0), CubicTo(_, _, _, _, mx, my), CubicTo(_, _, _, _, 20.0, 0.0)] => near(mx, 10.0) and near(my, -10.0)
		_ => Bool.False
	}
	# Radii too small scale up; compact flags; sweep 0 runs under.
	under = parse_path("M0 0a5,5 0 1020,0")?
	under_ok = match under {
		[MoveTo(0.0, 0.0), CubicTo(_, _, _, _, mx, my), CubicTo(_, _, _, _, 20.0, 0.0)] => near(mx, 10.0) and near(my, 10.0)
		_ => Bool.False
	}
	# A rotated ellipse quarter: from the end of one axis to the end of the other.
	rotated = parse_path("M0 0 A2 1 90 0 1 1 2")?
	rotated_ok = match rotated {
		[MoveTo(0.0, 0.0), CubicTo(c1x, c1y, c2x, c2y, 1.0, 2.0)] => all_near([c1x, c1y, c2x, c2y], [0.5523, 0.0, 1.0, 0.8954])
		_ => Bool.False
	}
	zero_radius = parse_path("M0 0 A0 5 0 0 1 10 10") == Ok([MoveTo(0.0, 0.0), LineTo(10.0, 10.0)])
	same_point = parse_path("M5 5 A1 1 0 0 1 5 5") == Ok([MoveTo(5.0, 5.0)])
	over_ok and under_ok and rotated_ok and zero_radius and same_point
}

## SVG errors carry structured tags.
expect {
	no_move = parse_path("L 10 10") == Err(MissingMoveTo)
	bare_numbers = parse_path("10 10") == Err(MissingMoveTo)
	end = parse_path("M 10") == Err(UnexpectedEnd)
	letter = parse_path("M 10 L") == Err(UnexpectedChar('L'))
	symbol = parse_path("M 10 10 #") == Err(UnexpectedChar('#'))
	unknown = parse_path("M 0 0 X 1") == Err(UnexpectedChar('X'))
	exponent = parse_path("M 1e 2") == Err(InvalidNumber("1e"))
	sign = parse_path("M - 2") == Err(InvalidNumber("-"))
	after_close = parse_path("M0 0 Z 5 5") == Err(UnexpectedChar('5'))
	flag = parse_path("M0 0 A1 1 0 2 0 3 3") == Err(UnexpectedChar('2'))
	no_move and bare_numbers and end and letter and symbol and unknown and exponent and sign and after_close and flag
}

## `from_svg` builds every feature and tags parse errors with the feature id.
expect {
	built = Geometry.from_svg([{ id: 1, d: "M0 0 L10 0 L0 10 Z" }, { id: 2, d: "M20 20 h5" }])
	typed = Geometry.build([{ id: 1, path: [MoveTo(0.0, 0.0), LineTo(10.0, 0.0), LineTo(0.0, 10.0), Close] }, { id: 2, path: [MoveTo(20.0, 20.0), LineTo(25.0, 20.0)] }])
	bad = Geometry.from_svg([{ id: 1, d: "M0 0" }, { id: 9, d: "M 10" }]) == Err(InvalidSvg(9, UnexpectedEnd))
	empty = Geometry.from_svg([{ id: 4, d: "  " }]) == Err(EmptyFeature(4))
	built.is_ok() and built == typed and bad and empty
}

## A quarter arc runs clockwise from 12 o'clock to 3 o'clock as one cubic.
expect {
	quarter = Geometry.arc({ cx: 0.0, cy: 0.0, r: 1.0, start: 0.0, sweep: 0.25 })?
	k = 0.5522847
	quarter.feature_count == 1 and quarter.vertex_count == 4 and all_near(test_coords(quarter), [0.0, -1.0, k, -1.0, 1.0, -k, 1.0, 0.0]) and quarter.bounds == Geometry.WorldRect.{ x: 0.0, y: -1.0, w: 1.0, h: 1.0 }
}

## Half and full arcs split into two and four cubics; a zero sweep is a point.
expect {
	half = Geometry.arc({ cx: 10.0, cy: 10.0, r: 2.0, start: 0.25, sweep: 0.5 })?
	full = Geometry.arc({ cx: 0.0, cy: 0.0, r: 1.0, start: 0.0, sweep: 1.0 })?
	point = Geometry.arc({ cx: 3.0, cy: 4.0, r: 1.0, start: 0.5, sweep: 0.0 })?
	half_coords = test_coords(half)
	half_ok = half.vertex_count == 7 and all_near(half_coords.take_first(2), [12.0, 10.0]) and all_near(half_coords.drop_first(6).take_first(2), [10.0, 12.0]) and all_near(half_coords.take_last(2), [8.0, 10.0])
	full_ok = full.vertex_count == 13 and full.bounds == Geometry.WorldRect.{ x: -1.0, y: -1.0, w: 2.0, h: 2.0 } and all_near(test_coords(full).take_last(2), [0.0, -1.0])
	point_ok = point.vertex_count == 2 and test_coords(point) == [3.0, 5.0, 3.0, 5.0]
	half_ok and full_ok and point_ok
}

## `arc` refuses non-positive radii, sweeps outside one turn and non-finite inputs.
expect {
	zero = Geometry.arc({ cx: 0.0, cy: 0.0, r: 0.0, start: 0.0, sweep: 0.5 })
	over = Geometry.arc({ cx: 0.0, cy: 0.0, r: 1.0, start: 0.0, sweep: 1.5 })
	under = Geometry.arc({ cx: 0.0, cy: 0.0, r: 1.0, start: 0.0, sweep: -0.1 })
	nan = Geometry.arc({ cx: F32.nan, cy: 0.0, r: 1.0, start: 0.0, sweep: 0.5 })
	[zero, over, under, nan].all(|result| result == Err(InvalidArcParams))
}

## The unit symbols are single closed features spanning (-0.5, -0.5)-(0.5, 0.5).
expect {
	unit = Geometry.WorldRect.{ x: -0.5, y: -0.5, w: 1.0, h: 1.0 }
	circle = Geometry.unit_circle
	square = Geometry.unit_square
	circle.feature_count == 1 and circle.vertex_count == 13 and circle.bounds == unit and square.feature_count == 1 and square.vertex_count == 4 and square.bounds == unit and Geometry.from_bytes(Geometry.to_bytes(circle)) == Ok(circle)
}

is_finite_f64 : F64 -> Bool
is_finite_f64 = |v| v == v and v >= -1.0e300 and v <= 1.0e300

## `viewport_for_bounds` centres and fits target bounds across Contain, Cover, YUp, YDown, padding, and zoom clamping.
expect {
	home = Geometry.WorldRect.{ x: 0.0, y: 0.0, w: 100.0, h: 100.0 }
	# Exact full home with zero padding -> rest viewport.
	full = Geometry.viewport_for_bounds({ home, target: home, canvas_w: 400.0, canvas_h: 400.0, padding_frac: 0.0, y_axis: YDown })
	# Top-right quadrant (50..100, 0..50 in YDown) at 0 padding -> scale 2, centred -> tx = -100, ty = 0.
	q_down = Geometry.viewport_for_bounds({
		home,
		target: Geometry.WorldRect.{ x: 50.0, y: 0.0, w: 50.0, h: 50.0 },
		canvas_w: 400.0,
		canvas_h: 400.0,
		padding_frac: 0.0,
		y_axis: YDown,
	})
	# Same world target under YUp (y in 0..50 is the bottom half, ry_center = 75) -> ty = 50 - 75*2 = -100.
	q_up = Geometry.viewport_for_bounds({
		home,
		target: Geometry.WorldRect.{ x: 50.0, y: 0.0, w: 50.0, h: 50.0 },
		canvas_w: 400.0,
		canvas_h: 400.0,
		padding_frac: 0.0,
		y_axis: YUp,
	})
	# Clamping to max_zoom for a tiny target.
	clamped = Geometry.viewport_for_bounds({
		home,
		target: Geometry.WorldRect.{ x: 49.0, y: 49.0, w: 1.0, h: 1.0 },
		canvas_w: 400.0,
		canvas_h: 400.0,
		padding_frac: 0.0,
		max_zoom: 8.0,
	})
	degenerate = Geometry.viewport_for_bounds({ home, target: home, canvas_w: 0.0, canvas_h: 400.0 })
	full == Geometry.Viewport.rest
		and q_down == Geometry.Viewport.{ tx: -100.0, ty: 0.0, scale_x: 2.0, scale_y: 2.0 }
		and q_up == Geometry.Viewport.{ tx: -100.0, ty: -100.0, scale_x: 2.0, scale_y: 2.0 }
		and clamped.scale_x == 8.0
		and clamped.scale_y == 8.0
		and degenerate == Geometry.Viewport.rest
		and Geometry.Viewport.uniform(10.0, -5.0, 2.5) == Geometry.Viewport.{ tx: 10.0, ty: -5.0, scale_x: 2.5, scale_y: 2.5 }
}
