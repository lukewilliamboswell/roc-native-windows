// The three column keys stand for Product, Expected and Counted. A drag
// changes their visual positions while the active editor follows its key.
module grid_columns {
  pure val slots = Set(0, 1, 2)
  var order: List[int]
  var editorSlot: int
  var editorKey: int

  action init = all {
    order' = List(0, 1, 2),
    editorSlot' = 2,
    editorKey' = 2,
  }

  /// The first two distinct keys determine the third. A one-step check
  /// with --init=allOrdersInit covers all six orders and three editor slots.
  action allOrdersInit = {
    nondet i = slots.oneOf()
    nondet j = slots.exclude(Set(i)).oneOf()
    nondet e = slots.oneOf()
    val permutation = List(i, j, 3 - i - j)
    all {
      order' = permutation,
      editorSlot' = e,
      editorKey' = permutation[e],
    }
  }

  action edit(i: int): bool = all {
    editorSlot' = i,
    editorKey' = order[i],
    order' = order,
  }

  // Remove the source before locating the destination. A forward move
  // shifts the destination one position to the left.
  action drop(source: int, target: int, after: bool): bool = {
    val dest = target - (if (source < target) 1 else 0) + (if (after) 1 else 0)
    val rest = order.slice(0, source).concat(order.slice(source + 1, 3))
    val moved = rest.slice(0, dest).append(order[source]).concat(rest.slice(dest, 2))
    all {
      source != target,
      order' = moved,
      editorSlot' = slots.fold(-1, (pos, i) => if (moved[i] == order[editorSlot]) i else pos),
      editorKey' = editorKey,
    }
  }

  action step = {
    nondet source = slots.oneOf()
    nondet target = slots.exclude(Set(source)).oneOf()
    nondet after = Set(true, false).oneOf()
    any { edit(source), drop(source, target, after) }
  }

  val allInvariants = and {
    order.length() == 3,
    slots.map(i => order[i]) == slots,
    slots.contains(editorSlot),
    order[editorSlot] == editorKey,
  }

  run editWhileReorderingTest =
    init
      .then(drop(2, 0, false))
      .expect(order == List(2, 0, 1) and editorSlot == 0 and allInvariants)
      .then(edit(1))
      .then(drop(0, 2, true))
      .expect(order == List(0, 1, 2) and editorSlot == 0 and allInvariants)
}
