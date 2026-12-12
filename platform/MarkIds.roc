## Assign opaque Canvas identifiers. Duplicate marks keep their own IDs.
## Allocation is linear unless two different identities collide. In that case
## reserve IDs in canonical order, independent of paint order.
MarkIds := [].{
	assign : List(a), { bucket : a -> U32, same : (a, a -> Bool), identity : a -> Str } -> List(U32)
	assign = |items, { bucket, same, identity }| {
		var $ids = List.with_capacity(items.len())
		var $cursor = Dict.empty()
		var $owners = Dict.empty()
		for item in items {
			base = bucket(item)
			match $owners.get(base) {
				Ok(pos) if !same(items.get(pos) ?? crash "mark owner exists", item) => return ordered(items, bucket, identity)
				_ => {}
			}
			id = $cursor.get(base) ?? base
			if $owners.contains(id) {
				return ordered(items, bucket, identity)
			}
			$owners = $owners.insert(id, $ids.len())
			$cursor = $cursor.insert(base, step(id))
			$ids = $ids.append(id)
		}
		$ids
	}
}

step : U32 -> U32
step = |n| (n.to_u64() + 2654435761).to_u32_wrap()

ordered : List(a), (a -> U32), (a -> Str) -> List(U32)
ordered = |items, bucket, identity| {
	sorted = items.map_with_index(|item, i| { i, base: bucket(item), bytes: identity(item).to_utf8() }).sort_with(|a, b| if (a.base == b.base) compare_bytes(a.bytes, b.bytes) else a.base.order_relative_to(b.base))
	var $ids = items.map(|_| 0.U32)
	var $used = Set.empty()
	var $cursor = Dict.empty()
	for item in sorted {
		var $id = $cursor.get(item.base) ?? item.base
		while $used.contains($id) {
			$id = step($id)
		}
		$used = $used.insert($id)
		$cursor = $cursor.insert(item.base, step($id))
		$ids = $ids.set(item.i, $id) ?? crash "mark index within original list"
	}
	$ids
}

compare_bytes : List(U8), List(U8) -> [Before, Same, After]
compare_bytes = |a, b| {
	for i in 0.U64..<a.len().min(b.len()) {
		left = a.get(i) ?? 0
		right = b.get(i) ?? 0
		if left != right {
			return left.order_relative_to(right)
		}
	}
	a.len().order_relative_to(b.len())
}

## The third identity collides with a probe from the first bucket.
expect {
	ids = |items| MarkIds.assign(items, { bucket: |s| if (s == "z") step(1) else 1, same: |a, b| a == b, identity: |s| s })
	first = ids(["a", "z", "a", "b"])
	second = ids(["b", "a", "z", "a"])
	Set.from_list(first).len() == 4 and first.get(3) == second.get(0) and first.get(1) == second.get(2)
}
