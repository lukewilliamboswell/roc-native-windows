import pf.Canvas
import pf.Format
import pf.GeoMap

## Twelve made-up regions tiled four by three. Their outlines share a lattice
## of points whose inner points are nudged by a fixed hash, so neighbours
## meet exactly and the map does not look like a grid.
Regions := [].{

	## The map canvas's size in DIPs, which is also its world. The regions
	## leave a margin where a drag pans the map.
	width : F32
	width = 520.0

	height : F32
	height = 400.0

	Region : { id : U32, name : Str, rainfall : U32 }

	## Regions in feature order, row by row from the top left.
	all : List(Region)
	all = [
		{ id: 101, name: "Ashby", rainfall: 612 },
		{ id: 102, name: "Brightwater", rainfall: 748 },
		{ id: 103, name: "Calder", rainfall: 905 },
		{ id: 104, name: "Dunmore", rainfall: 1120 },
		{ id: 105, name: "Elmstead", rainfall: 540 },
		{ id: 106, name: "Fairholme", rainfall: 688 },
		{ id: 107, name: "Glenrock", rainfall: 830 },
		{ id: 108, name: "Harwick", rainfall: 1010 },
		{ id: 109, name: "Ironbridge", rainfall: 470 },
		{ id: 110, name: "Juniper Vale", rainfall: 590 },
		{ id: 111, name: "Kestrel Bay", rainfall: 1240 },
		{ id: 112, name: "Longmarsh", rainfall: 760 },
	]

	ids : List(U32)
	ids = Regions.all.map(|region| region.id)

	names : List(Str)
	names = Regions.all.map(|region| region.name)

	## The region with feature id `id`.
	find : U32 -> Try(Region, [UnknownRegion(U32)])
	find = |id| Regions.all.find_first(|region| region.id == id).map_err(|_| UnknownRegion(id))

	## The rainfall band of a region, from 0 (driest) to 4 (wettest).
	band : U32 -> U64
	band = |rainfall| [600, 700, 850, 1000].count_if(|limit| rainfall >= limit)

	band_name : U32 -> Str
	band_name = |rainfall| match Regions.band(rainfall) {
		0 => "Dry"
		1 => "Moderate"
		2 => "Damp"
		3 => "Wet"
		_ => "Very wet"
	}

	## Rainfall range bounds (mm) for the interactive filter slider.
	rainfall_min : I64
	rainfall_min = 400

	rainfall_max : I64
	rainfall_max = 1300

	rainfall_step : I64
	rainfall_step = 50

	## Whether a region's annual rainfall lies within the inclusive filter bounds.
	in_range : Region, I64, I64 -> Bool
	in_range = |region, low, high| {
		mm = region.rainfall.to_i64()
		mm >= low and mm <= high
	}

	## Nine 100 mm histogram bins across `rainfall_min..rainfall_max` for the
	## range slider's inline distribution preview.
	histogram_bins : List(U32)
	histogram_bins = [400, 500, 600, 700, 800, 900, 1000, 1100, 1200].map(
		|start|
			Regions.all
				.count_if(|r| r.rainfall >= start and r.rainfall < start + 100)
				.to_u32_wrap(),
	)

	## One outline per region, as typed path features.
	features : List(Canvas.Geometry.Feature)
	features = Regions.all.map_with_index(
		|region, index| {
			ring = outline(index)
			start = ring.first() ?? (0.0, 0.0)
			{
				id: region.id,
				path: [MoveTo(start.0, start.1)].concat(ring.drop_first(1).map(|(x, y)| LineTo(x, y))).append(Close),
			}
		},
	)

	## The regions' validated geometry.
	geometry : Try(Canvas.Geometry, Canvas.Geometry.GeometryError)
	geometry = Canvas.Geometry.build(Regions.features)

	## Where each region's label and marker sit: the mean of its outline.
	centres : List((F32, F32))
	centres = Regions.all.map_with_index(
		|_, index| {
			ring = outline(index)
			n = ring.len().to_f32()
			(ring.map(|p| p.0).sum() / n, ring.map(|p| p.1).sum() / n)
		},
	)

	## World bounding box for each region keyed by its stringified id (for `Enter`-to-zoom).
	bounds_by_id : Dict(Str, Canvas.Geometry.WorldRect)
	bounds_by_id = Regions.all.map_with_index(
		|region, index| {
			ring = outline(index)
			var $min_x = F32.highest
			var $min_y = F32.highest
			var $max_x = F32.lowest
			var $max_y = F32.lowest
			for (x, y) in ring {
				$min_x = $min_x.min(x)
				$min_y = $min_y.min(y)
				$max_x = $max_x.max(x)
				$max_y = $max_y.max(y)
			}
			(region.id.to_str(), Canvas.world_rect($min_x, $min_y, ($max_x - $min_x).max(1.0), ($max_y - $min_y).max(1.0)))
		},
	).fold(Dict.empty(), |acc, (k, rect)| acc.insert(k, rect))

	## Centre point of a region by id.
	centre_of : U32 -> Try((F32, F32), [UnknownRegion(U32)])
	centre_of = |id| {
		idx = Regions.all.find_first_index(|r| r.id == id) ? |_| UnknownRegion(id)
		Regions.centres.get(idx).map_err(|_| UnknownRegion(id))
	}

	## Watershed runoff flow corridors between high-rainfall uplands and downstream basins.
	flows : List(GeoMap.FlowRecord)
	flows = [
		flow_between(1, 111, 108, 420.0, Solid),
		flow_between(2, 104, 103, 340.0, Solid),
		flow_between(3, 103, 107, 260.0, Dashed),
		flow_between(4, 108, 112, 210.0, Dashed),
		flow_between(5, 107, 106, 150.0, Dotted),
	]

	## Named camera presets rendered in `GeoMap.map`'s top-left HUD bar.
	jumps : List(GeoMap.JumpPreset)
	jumps = [
		GeoMap.JumpPreset.{
			id: "all",
			label: "All regions",
			bounds: Canvas.world_rect(0.0, 0.0, Regions.width, Regions.height),
			tooltip: "Fit all 12 watershed regions",
		},
		GeoMap.JumpPreset.{
			id: "uplands",
			label: "Northern uplands",
			bounds: Canvas.world_rect(140.0, 10.0, 360.0, 150.0),
			tooltip: "Zoom to Brightwater, Calder, and Dunmore",
		},
		GeoMap.JumpPreset.{
			id: "coast",
			label: "Wet coast",
			bounds: Canvas.world_rect(250.0, 130.0, 260.0, 260.0),
			tooltip: "Zoom to Glenrock, Harwick, Kestrel Bay, and Longmarsh",
		},
	]

	## Built-in HUD legend specification built from the `ViridisLight` choropleth stops.
	legend_spec : GeoMap.LegendSpec
	legend_spec = {
		classified = GeoMap.classify_values(Regions.all.map(|r| r.rainfall.to_f64()), Quantile(5), ViridisLight)
		swatches = classified.stops.map(
			|stop| {
				lo = Format.integer((stop.min.round_to_i64_try() ?? 0), {})
				hi = Format.integer((stop.max.round_to_i64_try() ?? 0), {})
				GeoMap.LegendSwatch.{
					label: "${lo}–${hi} mm",
					color: stop.color,
				}
			},
		)
		GeoMap.LegendSpec.{
			title: "Annual rainfall",
			subtitle: "5 quantiles (Viridis Light)",
			swatches,
			size_refs: [
				GeoMap.LegendSizeRef.{ label: "500 mm", diameter_dip: 8.0 },
				GeoMap.LegendSizeRef.{ label: "1,240 mm", diameter_dip: 18.0 },
			],
		}
	}

	## Return ids of every region whose centre lies inside world rectangle `rect`.
	ids_in_rect : Canvas.Geometry.WorldRect -> List(U32)
	ids_in_rect = |rect| {
		x0 = rect.x.min(rect.x + rect.w)
		x1 = rect.x.max(rect.x + rect.w)
		y0 = rect.y.min(rect.y + rect.h)
		y1 = rect.y.max(rect.y + rect.h)
		var $hits = []
		var $i = 0.U64
		while $i < Regions.all.len() {
			match (Regions.all.get($i), Regions.centres.get($i)) {
				(Ok(region), Ok((cx, cy))) => {
					if cx >= x0 and cx <= x1 and cy >= y0 and cy <= y1 {
						$hits = $hits.append(region.id)
					}
				}
				_ => {}
			}
			$i = $i + 1
		}
		$hits
	}

	## Return ids of every region whose centre lies inside the closed polygon `poly`
	## (even-odd ray casting for `Alt+drag` lasso selection).
	ids_in_polygon : List(Canvas.LassoPoint) -> List(U32)
	ids_in_polygon = |poly| {
		if poly.len() < 3 {
			return []
		}
		var $hits = []
		var $i = 0.U64
		while $i < Regions.all.len() {
			match (Regions.all.get($i), Regions.centres.get($i)) {
				(Ok(region), Ok((cx, cy))) => {
					if point_in_polygon(cx, cy, poly) {
						$hits = $hits.append(region.id)
					}
				}
				_ => {}
			}
			$i = $i + 1
		}
		$hits
	}
}

flow_between : U32, U32, U32, F64, GeoMap.DashStyle -> GeoMap.FlowRecord
flow_between = |id, from_id, to_id, value, dash| {
	(x0, y0) = Regions.centre_of(from_id) ?? (0.0, 0.0)
	(x1, y1) = Regions.centre_of(to_id) ?? (0.0, 0.0)
	GeoMap.FlowRecord.{ id, x0, y0, x1, y1, value, dash }
}

point_in_polygon : F32, F32, List(Canvas.LassoPoint) -> Bool
point_in_polygon = |px, py, poly| {
	n = poly.len()
	if n < 3 {
		return Bool.False
	}
	px64 = px.to_f64()
	py64 = py.to_f64()
	var $inside = Bool.False
	var $i = 0.U64
	var $j = n - 1
	while $i < n {
		pi = poly.get($i) ?? Canvas.LassoPoint.{ x: 0.0, y: 0.0 }
		pj = poly.get($j) ?? Canvas.LassoPoint.{ x: 0.0, y: 0.0 }
		straddles = (pi.y > py64) != (pj.y > py64)
		if straddles {
			dy = pj.y - pi.y
			if dy.abs() > 1.0e-9 {
				x_cross = pi.x + (py64 - pi.y) * (pj.x - pi.x) / dy
				if px64 < x_cross {
					$inside = !$inside
				}
			}
		}
		$j = $i
		$i = $i + 1
	}
	$inside
}

columns : U64
columns = 4

## Lattice point (`i`, `j`), on a 60-DIP half-cell grid inset by the margin.
## Points inside the map move by up to 14 DIPs on each axis.
lattice : U64, U64 -> (F32, F32)
lattice = |i, j| {
	base_x = 20.0 + 60.0 * i.to_f32()
	base_y = 20.0 + 60.0 * j.to_f32()
	inside = i > 0 and i < 2 * columns and j > 0 and j < 6
	if inside {
		hash = ((i * 73 + j * 151 + i * j * 37) * 2_654_435_761) % 4_294_967_296
		dx = (hash % 29).to_f32() - 14.0
		dy = ((hash // 29) % 29).to_f32() - 14.0
		(base_x + dx, base_y + dy)
	} else {
		(base_x, base_y)
	}
}

## The eight outline points of region `index`, clockwise from its top left.
outline : U64 -> List((F32, F32))
outline = |index| {
	i = 2 * (index % columns)
	j = 2 * (index // columns)
	[
		lattice(i, j),
		lattice(i + 1, j),
		lattice(i + 2, j),
		lattice(i + 2, j + 1),
		lattice(i + 2, j + 2),
		lattice(i + 1, j + 2),
		lattice(i, j + 2),
		lattice(i, j + 1),
	]
}

## The outlines validate as geometry with one feature per region.
expect match Regions.geometry {
	Ok(_) => Regions.features.len() == 12
	Err(_) => Bool.False
}

## Neighbours share their edge points exactly.
expect outline(0).get(2) == outline(1).get(0) and outline(0).get(4) == outline(5).get(0)

## The margin stays clear, and the top-left corner of the first region is not
## nudged.
expect outline(0).first() == Ok((20.0, 20.0)) and Regions.all.len() == 12

## Rainfall bands split at 600, 700, 850 and 1000 mm.
expect Regions.band(470) == 0 and Regions.band(700) == 2 and Regions.band(1240) == 4 and Regions.band_name(905) == "Wet"

## Ids find their regions.
expect Regions.find(103).map_ok(|r| r.name) == Ok("Calder") and Regions.find(7) == Err(UnknownRegion(7))

## Histogram bins partition all twelve regions and range checks stay inclusive.
expect Regions.histogram_bins.len() == 9
	and Regions.histogram_bins.sum() == 12
	and Regions.all.all(|r| Regions.in_range(r, Regions.rainfall_min, Regions.rainfall_max))
	and !Regions.in_range({ id: 109, name: "Ironbridge", rainfall: 470 }, 600, 1000)

## Spatial selection helpers (rect + polygon lasso), watershed flows, and jump presets stay consistent.
expect {
	all_in_rect = Regions.ids_in_rect(Canvas.world_rect(0.0, 0.0, Regions.width, Regions.height))
	top_left_poly = [
		Canvas.LassoPoint.{ x: 10.0, y: 10.0 },
		Canvas.LassoPoint.{ x: 150.0, y: 10.0 },
		Canvas.LassoPoint.{ x: 150.0, y: 150.0 },
		Canvas.LassoPoint.{ x: 10.0, y: 150.0 },
	]
	in_poly = Regions.ids_in_polygon(top_left_poly)
	all_in_rect.len() == 12
		and in_poly.contains(101)
		and !in_poly.contains(111)
		and Regions.flows.len() == 5
		and Regions.jumps.len() == 3
		and Regions.bounds_by_id.get("107").is_ok()
		and !Regions.legend_spec.swatches.is_empty()
}
