## Stable ordering for fixed-width numeric observations.
## Each pass groups one byte, so the number of passes is independent of the input length.
Radix := [].{

	## Return items in ascending key order. Equal keys retain their input order.
	## To reverse a scale, subtract each key from U64.highest.
	order : List(a), (a -> U64) -> List(a)
	order = |items, key| {
		if items.len() < 2 {
			return items
		}
		entries = items.map_with_index(|item, i| { key: key(item), i })
		order_indices(entries).map(|entry| items.get(entry.i) ?? crash "radix index from input")
	}

	## Turn a finite number into an ascending key. Both signed zeros tie.
	float : F64 -> U64
	float = |value| {
		if value < 0 {
			return U64.highest - value.to_bits()
		}
		if value == 0 {
			return 0x8000000000000000
		}
		0x8000000000000000 + value.to_bits()
	}
}

Entry : { key : U64, i : U64 }

## Move indices instead of copying observations during each pass.
order_indices : List(Entry) -> List(Entry)
order_indices = |entries| {
	var $ordered = entries
	var $place = 1.U64
	for pass in 0.U64..<8 {
		var $counts = List.repeat(0.U64, 256)
		var $previous = 0.U64
		var $sorted = Bool.True
		var $ascending = Bool.True
		var $digit = 0.U64
		for entry in $ordered {
			index = (entry.key // $place) % 256
			if entry.key < $previous {
				$sorted = Bool.False
			}
			if index < $digit {
				$ascending = Bool.False
			}
			$previous = entry.key
			$digit = index
			count = $counts.get(index) ?? 0
			$counts = $counts.set(index, count + 1) ?? crash "byte fits histogram"
		}
		if $sorted {
			return $ordered
		}
		if !$ascending {
			var $offset = 0.U64
			for index in 0.U64..<256 {
				count = $counts.get(index) ?? 0
				$counts = $counts.set(index, $offset) ?? crash "histogram prefix"
				$offset = $offset + count
			}
			var $next = List.repeat({ key: 0.U64, i: 0.U64 }, entries.len())
			for entry in $ordered {
				index = (entry.key // $place) % 256
				position = $counts.get(index) ?? crash "byte fits offsets"
				$next = $next.set(position, entry) ?? crash "offset within output"
				$counts = $counts.set(index, position + 1) ?? crash "offset increment"
			}
			$ordered = $next
		}
		if pass < 7 {
			$place = $place * 256
		}
	}
	$ordered
}

## Every byte can decide the result. Ties stay in arrival order.
expect {
	keys = [U64.highest, 256, 1, 0, 0x8000000000000000, 0xfffffffffffffff0, 256, 255, 257, 1]
	sorted = Radix.order(keys.map_with_index(|key, i| { key, i }), |entry| entry.key)
	sorted.map(|entry| entry.i) == [3, 2, 9, 7, 1, 6, 8, 4, 5, 0]
}

## Negatives reverse the order of the magnitude bits. Signed zeros tie.
expect {
	values = [1.0.F64, -0.0, 0.0, -1.5, -1.25, 0.25]
	Radix.float(-0.0) == Radix.float(0.0) and Radix.order(values, Radix.float) == [-1.5, -1.25, 0.0, 0.0, 0.25, 1.0]
}
