import Canvas
import Primitive
import Viz

## A separate id column for each activated layer. No table is installed
## on charts that only display data.
ChartPicks := [].{
	Error : [InvalidEvent, UnknownMark, MissingKey, StaleQuery]
	Layer : { layer : Str, picks : List(Viz.Pick) }
	Index : Dict(Str, { ids : List(U32), picks : Dict(U32, Viz.Pick), revision : U64 })

	## Index only the current visible marks. Reordering a layer changes its
	## column order but cannot turn a mark into a list offset.
	build : List(Layer), U64 -> Index
	build = |layers, revision| {
		var $out = Dict.empty()
		salt = mix(5381, revision.to_str())
		for layer in layers {
			var $ids = List.with_capacity(layer.picks.len())
			var $lookup = Dict.empty()
			var $next = Dict.empty()
			for target in layer.picks {
				key = Viz.key(target)
				hash = mix(salt, key)
				base = match target {
					Part(p) => mix(mix(hash, p.series), p.part)
					Group(g) => mix(hash, g.query)
					_ => hash
				}
				var $id = $next.get(base) ?? base
				while $lookup.contains($id) {
					$id = step($id)
				}
				$next = $next.insert(base, step($id))
				$ids = $ids.append($id)
				$lookup = $lookup.insert($id, target)
			}
			$out = $out.insert(layer.layer, { ids: $ids, picks: $lookup, revision })
		}
		$out
	}

	## Malformed, stale and unrelated events are errors. Callers can ignore
	## them without changing an existing selection.
	resolve : Index, Try(Canvas.MarkEvent, Canvas.MarkDecodeError) -> Try(Viz.Pick, Error)
	resolve = |index, result| {
		event = result ? |_| InvalidEvent
		if event.kind != Click {
			return Err(InvalidEvent)
		}
		layer = index.get(event.layer) ? |_| UnknownMark
		target = layer.picks.get(event.id) ? |_| UnknownMark
		if Viz.key(target).is_empty() {
			return Err(MissingKey)
		}
		match target {
			Group(g) if g.revision != layer.revision => Err(StaleQuery)
			_ => Ok(target)
		}
	}
}

mix : U32, Str -> U32
mix = |seed, text| text.to_utf8().fold(step(seed), |a, b| (a.to_u64() * 33 + b.to_u64()).to_u32_wrap())

step : U32 -> U32
step = |n| (n.to_u64() + 2654435761).to_u32_wrap()

## A delayed or malformed click must not select the first point in the new data.
expect {
	layer = |keys| { layer: "points", picks: keys.map(|key| Entity(key)) }
	original = ChartPicks.build([layer(["a", "b"])], 21)
	id = original.get("points").map_ok(|l| l.ids.first() ?? 0) ?? 0
	click = Primitive.decode_mark(Click, "points|${id.to_str()}|0|0|0|0|0||mouse")
	ChartPicks.resolve(ChartPicks.build([layer(["b", "a"])], 21), click) == Ok(Entity("a"))
		and ChartPicks.resolve(ChartPicks.build([layer(["b"])], 21), click) == Err(UnknownMark)
		and ChartPicks.resolve(ChartPicks.build([layer(["a", "b"])], 22), click) == Err(UnknownMark)
		and ChartPicks.resolve(original, Err(EmptyLayer)) == Err(InvalidEvent)
}
