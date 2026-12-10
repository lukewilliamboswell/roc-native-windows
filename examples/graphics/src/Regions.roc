import pf.Canvas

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
	rainfall_min : I32
	rainfall_min = 400

	rainfall_max : I32
	rainfall_max = 1300

	rainfall_step : I32
	rainfall_step = 50

	## Whether a region's annual rainfall lies within the inclusive filter bounds.
	in_range : Region, I32, I32 -> Bool
	in_range = |region, low, high| {
		mm = region.rainfall.to_i64()
		mm >= low.to_i64() and mm <= high.to_i64()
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
