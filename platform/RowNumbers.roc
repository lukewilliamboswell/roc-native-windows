## A set of row numbers, for `RowSet`.
##
## Numbers are cut into blocks of 4,096. A block with more than 16 of them has a bit
## for each. The others are in `few`, all in one list of eight bytes for each number,
## in ascending order. So a set costs at most a bit for each number in the blocks
## that it uses, or eight bytes for each row, and both parts cross to a worker and
## back as they are. Nothing here is generic, so that a block is changed in place in
## every lowering.
RowNumbers :: { blocks : List(Block), few : List(U8), count : U64 }.{

	is_eq : _

	none : () -> RowNumbers
	none = || { blocks: [], few: [], count: 0 }

	## Rows in any order.
	of : List(U64) -> RowNumbers
	of = |rows| RowNumbers.none().with_rows(rows)

	count : RowNumbers -> U64
	count = |set| set.count

	contains : RowNumbers, U64 -> Bool
	contains = |set, row| match find(set.blocks, row // block_size) {
		Here(index) => match set.blocks.get(index) {
			Ok({ held, .. }) => holds(held, row % block_size)
			Err(_) => Bool.False
		}
		Before(_) => {
			index = first_from(set.few, 0, |number| number >= row)
			index < length_of(set.few) and number_at(set.few, index) == row
		}
	}

	## The rows in ascending order, as runs of numbers that follow each other.
	runs : RowNumbers -> List({ first : U64, count : U64 })
	runs = |set| {
		var $runs = []
		var $open = { first: 0, count: 0 }
		for { at, held, .. } in parts(set) {
			for { first: offset, count: length } in pieces(held) {
				first = at * block_size + offset
				if $open.count > 0 and first == $open.first + $open.count {
					$open = { first: $open.first, count: $open.count + length }
				} else {
					if $open.count > 0 {
						$runs = $runs.append($open)
					}
					$open = { first, count: length }
				}
			}
		}
		if ($open.count > 0) $runs.append($open) else $runs
	}

	## With these rows too, in any order.
	with_rows : RowNumbers, List(U64) -> RowNumbers
	with_rows = |set, rows| changed(set, spans_of(rows), Bool.True)

	## Without these rows, in any order.
	without_rows : RowNumbers, List(U64) -> RowNumbers
	without_rows = |set, rows| changed(set, spans_of(rows), Bool.False)

	## Without the rows of another set.
	minus : RowNumbers, RowNumbers -> RowNumbers
	minus = |set, gone| if set == gone {
		RowNumbers.none()
	} else {
		merged(set, parts(gone), |{ at, .. }| at, |part, { held, .. }| cut(part, held))
	}

	## The bytes that the set takes on its way to a worker.
	size : RowNumbers -> U64
	size = |set| packed(set).len()

	## The set crosses to a worker as one piece of bytes.
	encoder_for : encoding -> (RowNumbers, state -> Try(state, err))
		where [encoding.encode_bytes : encoding, List(U8), state -> Try(state, err)]
	encoder_for = |encoding| {
		Encoding : encoding
		|set, state| Encoding.encode_bytes(encoding, packed(set), state)
	}

	parser_for : encoding -> (state -> Try({ value : RowNumbers, rest : state }, err))
		where [encoding.parse_bytes : encoding, state -> Try({ value : List(U8), rest : state }, err), encoding.invalid_value : encoding, state -> err]
	parser_for = |encoding| {
		Encoding : encoding
		|state| {
			{ value, rest } = Encoding.parse_bytes(encoding, state)?
			set = unpacked(value) ? |_| Encoding.invalid_value(encoding, rest)
			Ok({ value: set, rest })
		}
	}
}

## The numbers from `at * 4096` on. `Few` has their offsets in ascending order. It
## is only here while a block is changed or read, and never in `blocks`.
Block : { at : U64, count : U64, held : Held }

Held : [All, Few(List(U64)), Bits(List(U8))]

Piece : { first : U64, count : U64 }

block_size : U64
block_size = 4096

most_few : U64
most_few = 16

bit : U64 -> U8
bit = |offset| (1.U8).shl_wrap((offset % 8).to_u8_wrap())

byte_with : List(U8), U64 -> U8
byte_with = |bytes, offset| bytes.get(offset // 8) ?? 0

holds : Held, U64 -> Bool
holds = |held, offset| match held {
	All => Bool.True
	Few(offsets) => offsets.contains(offset)
	Bits(bytes) => byte_with(bytes, offset).bitwise_and(bit(offset)) != 0
}

## Where the block is, or before which one it goes.
find : List(Block), U64 -> [Here(U64), Before(U64)]
find = |blocks, at| {
	var $low = 0.U64
	var $high = blocks.len()
	while $low < $high {
		middle = $low + ($high - $low) // 2
		here = (blocks.get(middle) ?? crash "internal: RowNumbers.find").at
		if here == at {
			return Here(middle)
		} else if here < at {
			$low = middle + 1
		} else {
			$high = middle
		}
	}
	Before($low)
}

## The offsets that a block has, as runs. A whole byte counts at once.
pieces : Held -> List(Piece)
pieces = |held| match held {
	All => [{ first: 0, count: block_size }]
	Few(offsets) => offsets.map(|first| { first, count: 1 })
	Bits(bytes) => {
		var $pieces = []
		var $base = 0.U64
		for byte in bytes {
			if byte == 255 {
				$pieces = $pieces.append({ first: $base, count: 8 })
			} else if byte != 0 {
				for offset in $base..<($base + 8) {
					if byte.bitwise_and(bit(offset)) != 0 {
						$pieces = $pieces.append({ first: offset, count: 1 })
					}
				}
			}
			$base = $base + 8
		}
		$pieces
	}
}

## The numbers in `few`.
length_of : List(U8) -> U64
length_of = |few| few.len() // 8

number_at : List(U8), U64 -> U64
number_at = |few, index| {
	var $number = 0.U64
	var $at = index * 8 + 8
	while $at > index * 8 {
		$at = $at - 1
		$number = $number.shl_wrap(8).bitwise_or((few.get($at) ?? 0).to_u64())
	}
	$number
}

with_number : List(U8), U64 -> List(U8)
with_number = |few, number| {
	var $few = few
	var $rest = number
	for _ in 0.U64..<8 {
		$few = $few.append($rest.to_u8_wrap())
		$rest = $rest.shr_zf_wrap(8)
	}
	$few
}

## The first index from `low` on whose number is right. All after it are too.
first_from : List(U8), U64, (U64 -> Bool) -> U64
first_from = |few, low, is_right| {
	var $low = low
	var $high = length_of(few)
	while $low < $high {
		middle = $low + ($high - $low) // 2
		if is_right(number_at(few, middle)) {
			$high = middle
		} else {
			$low = middle + 1
		}
	}
	$low
}

few_between : List(U8), U64, U64 -> List(U8)
few_between = |few, from, to| few.sublist({ start: from * 8, len: (to - from) * 8 })

## The block at `at` of those in `few`, between two indexes.
few_part : List(U8), U64, U64, U64 -> Block
few_part = |few, at, from, to| {
	var $offsets = List.with_capacity(to - from)
	for index in from..<to {
		$offsets = $offsets.append(number_at(few, index) % block_size)
	}
	{ at, count: to - from, held: Few($offsets) }
}

with_part : List(U8), U64, List(U64) -> List(U8)
with_part = |few, at, offsets| offsets.fold(few, |all, offset| with_number(all, at * block_size + offset))

## Every block, in ascending order.
parts : RowNumbers -> List(Block)
parts = |{ blocks, few, .. }| {
	var $parts = []
	var $next = 0.U64
	var $index = 0.U64
	total = length_of(few)
	while $index < total or $next < blocks.len() {
		at = if ($index < total) number_at(few, $index) // block_size else U64.highest
		match blocks.get($next) {
			Ok(block) if block.at < at => {
				$parts = $parts.append(block)
				$next = $next + 1
			}
			_ => {
				var $end = $index + 1
				while $end < total and number_at(few, $end) // block_size == at {
					$end = $end + 1
				}
				$parts = $parts.append(few_part(few, at, $index, $end))
				$index = $end
			}
		}
	}
	$parts
}

## Rows in any order. Neighbours that go up or down by one make one piece.
pieces_of : List(U64) -> List(Piece)
pieces_of = |rows| {
	var $pieces = []
	var $open = { first: 0, count: 0 }
	for row in rows {
		# The highest number has none after it.
		if $open.count > 0 and row > $open.first and row - $open.first == $open.count {
			$open = { first: $open.first, count: $open.count + 1 }
		} else if $open.count > 0 and row < $open.first and row + 1 == $open.first {
			$open = { first: row, count: $open.count + 1 }
		} else {
			if $open.count > 0 {
				$pieces = $pieces.append($open)
			}
			$open = { first: row, count: 1 }
		}
	}
	if ($open.count > 0) $pieces.append($open) else $pieces
}

Span : { at : U64, from : U64, length : U64 }

## The same rows in ascending order, cut where a block ends.
spans_of : List(U64) -> List(Span)
spans_of = |rows| {
	found = pieces_of(rows)
	var $sorted = Bool.True
	var $last = 0.U64
	for { first, .. } in found {
		if first < $last {
			$sorted = Bool.False
		}
		$last = first
	}
	in_order = if ($sorted) found else found.sort_with(|a, b| a.first.order_relative_to(b.first))
	var $spans = List.with_capacity(found.len())
	for { first, count } in in_order {
		var $row = first
		var $left = count
		while $left > 0 {
			from = $row % block_size
			length = U64.min($left, block_size - from)
			$spans = $spans.append({ at: $row // block_size, from, length })
			# The last block of all ends at the highest number.
			$left = $left - length
			if $left > 0 {
				$row = $row + length
			}
		}
	}
	$spans
}

## Add the rows of the spans, or take them out. A few change the set in place, and
## many are merged with it in one pass, so that the work grows with both and not with
## one times the other.
changed : RowNumbers, List(Span), Bool -> RowNumbers
changed = |set, spans, wants| if spans.len() <= 4 {
	spans.fold(set, |before, span| changed_once(before, span, wants))
} else {
	merged(set, spans, |{ at, .. }| at, |part, { from, length, .. }| written(part, from, length, wants))
}

changed_once : RowNumbers, Span, Bool -> RowNumbers
changed_once = |{ blocks, few, count }, { at, from, length }, wants| match find(blocks, at) {
	Here(index) => {
		# Take the block out of the list while it is written, so that it has one
		# owner and changes in place.
		{ list, prev } = blocks.replace(index, { at, count: 0, held: All }) ?? crash "internal: RowNumbers.changed_once"
		before = prev.count
		after = written(prev, from, length, wants)
		total = count + after.count - before
		match after.held {
			Few(offsets) => {
				low = first_from(few, 0, |number| number // block_size >= at)
				{ blocks: list.drop_at(index), few: with_part(few_between(few, 0, low), at, offsets).concat(few_between(few, low, length_of(few))), count: total }
			}
			_ => { blocks: list.set(index, after) ?? crash "internal: RowNumbers.changed_once", few, count: total }
		}
	}
	Before(index) => {
		low = first_from(few, 0, |number| number // block_size >= at)
		high = first_from(few, low, |number| number // block_size > at)
		if low == high and !wants {
			return { blocks, few, count }
		}
		after = written(few_part(few, at, low, high), from, length, wants)
		total = count + after.count - (high - low)
		rest = few_between(few, high, length_of(few))
		match after.held {
			Few(offsets) => { blocks, few: with_part(few_between(few, 0, low), at, offsets).concat(rest), count: total }
			_ => { blocks: blocks.insert(index, after) ?? crash "internal: RowNumbers.changed_once", few: few_between(few, 0, low).concat(rest), count: total }
		}
	}
}

## Change the block of each item, in one pass. The items are in ascending order of
## their blocks.
merged : RowNumbers, List(item), (item -> U64), (Block, item -> Block) -> RowNumbers
merged = |set, items, block_of, change| {
	var $blocks = List.with_capacity(set.blocks.len())
	var $few = List.with_capacity(set.few.len() + 8 * items.len())
	var $count = set.count
	# What of the set is not in the new lists yet.
	var $next = 0.U64
	var $index = 0.U64
	var $open = { at: 0, count: 0, held: Few([]) }
	var $before = 0.U64
	for item in items {
		at = block_of(item)
		if at != $open.at or $open.count == 0 and $before == 0 {
			match $open.held {
				Few(offsets) => {
					$few = with_part($few, $open.at, offsets)
				}
				_ => {
					$blocks = $blocks.append($open)
				}
			}
			$count = $count + $open.count - $before
			until = match find(set.blocks, at) {
				Here(index) => index
				Before(index) => index
			}
			$blocks = $blocks.concat(set.blocks.sublist({ start: $next, len: until - $next }))
			low = first_from(set.few, $index, |number| number // block_size >= at)
			if $index < low {
				$few = $few.concat(few_between(set.few, $index, low))
			}
			high = first_from(set.few, low, |number| number // block_size > at)
			$index = high
			match set.blocks.get(until) {
				Ok(block) if block.at == at => {
					$next = until + 1
					$open = block
				}
				_ => {
					$next = until
					$open = few_part(set.few, at, low, high)
				}
			}
			$before = $open.count
		}
		$open = change($open, item)
	}
	match $open.held {
		Few(offsets) => {
			$few = with_part($few, $open.at, offsets)
		}
		_ => {
			$blocks = $blocks.append($open)
		}
	}
	$count = $count + $open.count - $before
	{ blocks: $blocks.concat(set.blocks.drop_first($next)), few: $few.concat(few_between(set.few, $index, length_of(set.few))), count: $count }
}

written : Block, U64, U64, Bool -> Block
written = |{ at, count, held }, from, length, wants| {
	apart = |offsets| offsets.keep_if(|offset| offset < from or offset >= from + length)
	if length == block_size {
		return if (wants) { at, count: block_size, held: All } else { at, count: 0, held: Few([]) }
	}
	match held {
		All if wants => { at, count, held }
		Few(offsets) if !wants => {
			kept = apart(offsets)
			{ at, count: kept.len(), held: Few(kept) }
		}
		Few(offsets) if count + length <= most_few => {
			outside = apart(offsets)
			var $all = outside.keep_if(|offset| offset < from)
			for offset in from..<(from + length) {
				$all = $all.append(offset)
			}
			all = $all.concat(outside.keep_if(|offset| offset >= from))
			{ at, count: all.len(), held: Few(all) }
		}
		_ => in_bits({ at, count, bytes: as_bits(held) }, from, length, wants)
	}
}

as_bits : Held -> List(U8)
as_bits = |held| match held {
	All => List.repeat(255.U8, block_size // 8)
	Few(offsets) => offsets.fold(List.repeat(0.U8, block_size // 8), flipped)
	Bits(bytes) => bytes
}

flipped : List(U8), U64 -> List(U8)
flipped = |bytes, offset| {
	byte = byte_with(bytes, offset)
	bytes.set(offset // 8, byte.bitwise_xor(bit(offset))) ?? crash "internal: RowNumbers.flipped"
}

in_bits : { at : U64, count : U64, bytes : List(U8) }, U64, U64, Bool -> Block
in_bits = |{ at, count, bytes }, from, length, wants| {
	var $bytes = bytes
	var $count = count
	var $offset = from
	while $offset < from + length {
		byte = byte_with($bytes, $offset)
		if $offset % 8 == 0 and $offset + 8 <= from + length {
			ones = byte.count_one_bits().to_u64()
			$bytes = $bytes.set($offset // 8, if (wants) 255 else 0) ?? crash "internal: RowNumbers.in_bits"
			$count = if (wants) $count + 8 - ones else $count - ones
			$offset = $offset + 8
		} else {
			if (byte.bitwise_and(bit($offset)) != 0) != wants {
				$bytes = flipped($bytes, $offset)
				$count = if (wants) $count + 1 else $count - 1
			}
			$offset = $offset + 1
		}
	}
	smallest(at, $count, $bytes)
}

cut : Block, Held -> Block
cut = |{ at, count, held }, gone| match (held, gone) {
	(_, All) => { at, count: 0, held: Few([]) }
	(Few(offsets), _) => {
		kept = offsets.drop_if(|offset| holds(gone, offset))
		{ at, count: kept.len(), held: Few(kept) }
	}
	(_, Few(offsets)) => offsets.fold({ at, count, held }, |block, offset| written(block, offset, 1, Bool.False))
	(_, Bits(less)) => {
		bytes = as_bits(held).map2(less, |byte, out| byte.bitwise_and(out.bitwise_xor(255)))
		smallest(at, bytes.fold(0, |sum, byte| sum + byte.count_one_bits().to_u64()), bytes)
	}
}

## One form for each set of rows, so that two that are the same are equal.
smallest : U64, U64, List(U8) -> Block
smallest = |at, count, bytes| if count == block_size {
	{ at, count, held: All }
} else if count <= most_few {
	var $few = List.with_capacity(count)
	for { first, count: length } in pieces(Bits(bytes)) {
		for offset in first..<(first + length) {
			$few = $few.append(offset)
		}
	}
	{ at, count, held: Few($few) }
} else {
	{ at, count, held: Bits(bytes) }
}

## How many bytes `few` has, in eight bytes, and then those. Each block after them is
## its number in eight bytes, 1 if it has all rows, and otherwise 0 and its bits.
packed : RowNumbers -> List(U8)
packed = |{ blocks, few, .. }| {
	var $bytes = with_number(List.with_capacity(8 + few.len() + blocks.len() * (9 + block_size // 8)), few.len()).concat(few)
	for { at, held, .. } in blocks {
		$bytes = with_number($bytes, at)
		$bytes = match held {
			Bits(bits) => $bytes.append(0).concat(bits)
			_ => $bytes.append(1)
		}
	}
	$bytes
}

unpacked : List(U8) -> Try(RowNumbers, [NoRows])
unpacked = |bytes| {
	size = number_at(bytes, 0)
	if bytes.len() < 8 or size > bytes.len() - 8 or size % 8 != 0 {
		return Err(NoRows)
	}
	few = bytes.sublist({ start: 8, len: size })
	var $rest = bytes.drop_first(8 + size)
	var $blocks = []
	var $count = length_of(few)
	while !$rest.is_empty() {
		at = number_at($rest, 0)
		is_whole = $rest.get(8) ? |_| NoRows
		block = if is_whole == 1 {
			$rest = $rest.drop_first(9)
			{ at, count: block_size, held: All }
		} else {
			bits = $rest.sublist({ start: 9, len: block_size // 8 })
			if bits.len() < block_size // 8 {
				return Err(NoRows)
			}
			$rest = $rest.drop_first(9 + bits.len())
			{ at, count: bits.fold(0, |sum, byte| sum + byte.count_one_bits().to_u64()), held: Bits(bits) }
		}
		$count = $count + block.count
		$blocks = $blocks.append(block)
	}
	Ok({ blocks: $blocks, few, count: $count })
}

numbers : U64, U64 -> List(U64)
numbers = |first, count| {
	var $rows = List.with_capacity(count)
	for index in 0.U64..<count {
		$rows = $rows.append(first + index)
	}
	$rows
}

## Runs come back joined and in order, across blocks and in every form.
expect {
	set = RowNumbers.of(numbers(4000, 9000).concat([4, 3, 5]).concat(numbers(20000, 40)))
	set.count() == 9043 and set.runs() == [{ first: 3, count: 3 }, { first: 4000, count: 9000 }, { first: 20000, count: 40 }] and unpacked(packed(set)) == Ok(set)
}

## A row leaves a full block, and all rows of another one leave.
expect {
	set = RowNumbers.of(numbers(0, 8192)).without_rows([7]).without_rows(numbers(4096, 4096))
	set.count() == 4095 and !set.contains(7) and set.contains(8) and set.runs() == [{ first: 0, count: 7 }, { first: 8, count: 4088 }]
}

## The same rows are the same set, whatever way they came.
expect RowNumbers.of([9, 1, 5]) == RowNumbers.of([1, 5, 9, 5])
expect RowNumbers.of(numbers(0, 100)).without_rows(numbers(10, 90)) == RowNumbers.of(numbers(0, 10))

## Rows of another set leave in every form.
expect {
	odd = RowNumbers.of(numbers(0, 10000).keep_if(|row| row % 2 == 1))
	all = RowNumbers.of(numbers(0, 10000))
	even = all.minus(odd)
	even.count() == 5000 and even.contains(8192) and !even.contains(4097) and even.minus(all) == RowNumbers.none() and even.minus(RowNumbers.of([2, 9000])).count() == 4998
}

## Every other row costs a bit for each number, and rows far apart cost little.
expect RowNumbers.of(numbers(0, 8192).keep_if(|row| row % 2 == 0)).size() == 8 + 2 * (9 + 512)
expect RowNumbers.of([U64.highest, 3]).runs() == [{ first: 3, count: 1 }, { first: U64.highest, count: 1 }]
expect RowNumbers.of([0, (1.U64).shl_wrap(56), U64.highest]).size() == 8 + 3 * 8

## Rows far apart in any order, beside a full block and one with bits.
scattered : U64 -> List(U64)
scattered = |count| numbers(1, count).map(|row| row.times_wrap(0x9e37_79b9_7f4a_7c15))

expect {
	far = scattered(300)
	near = numbers(4096, 4096).concat(numbers(9000, 100))
	set = RowNumbers.of(far.concat(near))
	one_by_one = far.concat(near).fold(RowNumbers.none(), |before, row| before.with_rows([row]))
	(some, others) = (far.take_first(150), far.drop_first(150))
	set == one_by_one
		and set.count() == 4496
		and far.all(|row| set.contains(row))
		and !set.contains(1)
		and unpacked(packed(set)) == Ok(set)
		and set.runs().map(|{ count, .. }| count).sum() == 4496
		and set.without_rows(some) == RowNumbers.of(others.concat(near))
		and set.minus(RowNumbers.of(some.concat(numbers(9000, 80)))) == RowNumbers.of(others.concat(numbers(4096, 4096)).concat(numbers(9080, 20)))
}

## A block that gets smaller has the form of a small one.
expect RowNumbers.of(numbers(0, 100)).without_rows(numbers(50, 50).map(|row| row * 2 - 50)).count() == 75
expect RowNumbers.of(numbers(0, 100)).minus(RowNumbers.of(numbers(3, 97))) == RowNumbers.of([2, 0, 1])
