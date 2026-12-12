import DiagramLayout

## A sparse grid for diagram cards, connectors and annotations. Each
## occupied cell links into a shared list of obstacles. Appending to a
## crowded cell leaves the existing entries in place. A cell match only
## narrows the search. Final comparisons use the original coordinates.
DiagramBounds := [].{
	Index : { size : F64, cells : Dict((I64, I64), U64), items : List(Entry) }
	Entry : { box : DiagramLayout.Rect, key : Str, prior : U64 }

	empty : F64 -> Index
	empty = |size| { size, cells: Dict.empty(), items: [] }

	with_capacity : F64, U64 -> Index
	with_capacity = |size, count| { size, cells: Dict.with_capacity(count), items: List.with_capacity(count) }

	insert : Index, DiagramLayout.Rect, Str -> Index
	insert = |{ size, cells, items }, box, key| {
		var $cells = cells
		var $items = items
		span = extent(size, box)
		var $y = span.top
		while $y <= span.bottom {
			var $x = span.left
			while $x <= span.right {
				cell = ($x, $y)
				prior = $cells.get(cell) ?? 0
				$items = $items.append({ box, key, prior })
				$cells = $cells.insert(cell, $items.len())
				$x = $x + 1
			}
			$y = $y + 1
		}
		{ size, cells: $cells, items: $items }
	}

	## Ignore only the two cards that own the ports of this route.
	blocked : Index, DiagramLayout.Rect, [All, Except(Str, Str)] -> Bool
	blocked = |index, box, scope| {
		span = extent(index.size, box)
		var $y = span.top
		while $y <= span.bottom {
			var $x = span.left
			while $x <= span.right {
				var $at = index.cells.get(($x, $y)) ?? 0
				while $at > 0 {
					entry = index.items.get($at - 1) ?? crash "Missing diagram obstacle"
					include = match scope {
						All => Bool.True
						Except(from, to) => entry.key != from and entry.key != to
					}
					other = entry.box
					if include and box.x < other.x + other.w and other.x < box.x + box.w and box.y < other.y + other.h and other.y < box.y + box.h {
						return Bool.True
					}
					$at = entry.prior
				}
				$x = $x + 1
			}
			$y = $y + 1
		}
		Bool.False
	}
}

extent : F64, DiagramLayout.Rect -> { left : I64, right : I64, top : I64, bottom : I64 }
extent = |size, box| {
	left: (box.x / size).floor_to_i64_try() ?? 0,
	top: (box.y / size).floor_to_i64_try() ?? 0,
	right: ((box.x + box.w) / size).floor_to_i64_try() ?? 0,
	bottom: ((box.y + box.h) / size).floor_to_i64_try() ?? 0,
}

## Compare sparse queries to a full scan at negative origins, exact cell
## boundaries, touching edges and across several cells. Exclude both ports.
expect {
	boxes = List.repeat("", 64).map_with_index(|_, i| { x: (i % 8).to_f64() * 16 - 32, y: (i // 8).to_f64() * 16 - 32, w: 12.F64, h: 12.F64 })
	var $index = DiagramBounds.empty(16)
	for (box, key) in boxes.map_with_index(|b, i| (b, i.to_str())) {
		$index = DiagramBounds.insert($index, box, key)
	}
	index = $index
	for i in 0.U64..<150 {
		x = i.to_f64() - 56
		y = (i % 33).to_f64() - 27
		w = (i % 59).to_f64() + 1
		h = (i % 13).to_f64() + 1
		expected = boxes.drop_first(2).any(|b| b.x < x + w and x < b.x + b.w and b.y < y + h and y < b.y + b.h)
		if DiagramBounds.blocked(index, { x, y, w, h }, Except("0", "1")) != expected {
			crash "Incorrect obstacle query"
		}
	}
	Bool.True
}
