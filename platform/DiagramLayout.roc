## Pure geometry for hierarchy, dependency and process diagrams. Coordinates
## are device-independent pixels, measured from the top left. Logical keys
## survive every change of order, position and expansion.
DiagramLayout := [].{
	Point : { x : F64, y : F64 }
	Rect : { x : F64, y : F64, w : F64, h : F64 }
	Size : { width : F64, height : F64 }

	## Supply text extents in DIPs when the host has measured the text.
	## The default reserves a conservative cell per UTF-8 byte.
	Metrics : [Auto, Measured(Size)]
	Direction : [LeftToRight, TopDown]
	Parent : [Root, Parent(Str)]
	Relation : [Topic, Add, Subtract, Multiply, Divide, ReportsTo]
	Node := {
		key : Str,
		label : Str,
		parent : Parent ?? Root,
		detail : Str ?? "",
		relation : Relation ?? Topic,
		metrics : Metrics ?? Auto,
	}.{
		is_eq : _
	}

	## Branch relationships remain semantic even in a folded outline.
	TreeProps := {
		root : Str,
		nodes : List(Node),
		direction : Direction ?? LeftToRight,
		collapsed : List(Str) ?? [],
	}

	Error : [
		EmptyKey,
		DuplicateKey(Str),
		MissingNode(Str),
		BadRoot(Str),
		Cycle(List(Str)),
		BadMetrics(Str),
		TooLarge,
		InvalidAxis(Str),
		OutOfRange(Str),
	]

	Card : { key : Str, label : Str, detail : Str, rect : Rect }
	Branch : { node : Node, rect : Rect, depth : U64, disclosure : [Leaf, Open, Closed] }
	Connector : { key : Str, source : Str, target : Str, points : List(Point) }
	Tree : { width : F64, height : F64, branches : List(Branch), connectors : List(Connector) }

	## Validate the whole hierarchy before folding it. A hidden parent cycle
	## still returns a closed walk. A parent field rules out two primary
	## reporting lines per employee.
	tree : TreeProps -> Try(Tree, Error)
	tree = |props| {
		if props.nodes.len() > 16384 {
			return Err(TooLarge)
		}
		var $by_key = Dict.empty()
		var $children = Dict.empty()
		var $sizes = Dict.empty()
		for node in props.nodes {
			if node.key.is_empty() {
				return Err(EmptyKey)
			}
			if $by_key.get(node.key).is_ok() {
				return Err(DuplicateKey(node.key))
			}
			$by_key = $by_key.insert(node.key, node)
			$sizes = $sizes.insert(node.key, measured_card({ key: node.key, label: node.label, detail: node.detail, metrics: node.metrics })?)
			match node.parent {
				Root => if node.key != props.root {
					return Err(BadRoot(node.key))
				}
				Parent(key) => {
					$children = $children.insert(key, ($children.get(key) ?? []).append(node.key))
				}
			}
		}
		if $by_key.get(props.root).is_err() {
			return Err(MissingNode(props.root))
		}
		for node in props.nodes {
			match node.parent {
				Parent(key) if $by_key.get(key).is_err() => return Err(MissingNode(key))
				_ => {}
			}
		}
		var $complete = Set.empty()
		for node in props.nodes {
			if !$complete.contains(node.key) {
				var $current = node.key
				var $path = []
				var $seen = Dict.empty()
				while !$complete.contains($current) {
					match $seen.get($current) {
						Ok(i) => return Err(Cycle($path.drop_first(i).append($current)))
						Err(_) => {}
					}
					$seen = $seen.insert($current, $path.len())
					$path = $path.append($current)
					ancestor = $by_key.get($current) ? |_| MissingNode($current)
					match ancestor.parent {
						Root => break
						Parent(key) => {
							$current = key
						}
					}
				}
				for key in $path {
					$complete = $complete.insert(key)
				}
			}
		}
		folded = props.collapsed.fold(Set.empty(), |s, k| s.insert(k))
		# A depth-first outline doubles as the semantic reading order. Traverse
		# iteratively so a long reporting chain cannot consume the stack.
		var $stack = [{ key: props.root, depth: 0.U64 }]
		var $outline = []
		var $breadths = Dict.empty()
		var $levels = Dict.empty()
		var $last_depth = 0.U64
		while !$stack.is_empty() {
			frame = $stack.last() ? |_| BadRoot(props.root)
			$stack = $stack.drop_last(1)
			node = $by_key.get(frame.key) ? |_| MissingNode(frame.key)
			size = $sizes.get(frame.key) ? |_| MissingNode(frame.key)
			depth = frame.depth
			children = $children.get(frame.key) ?? []
			disclosure = if children.is_empty() {
				Leaf
			} else if folded.contains(frame.key) {
				Closed
			} else {
				Open
			}
			vertical = props.direction == TopDown
			$breadths = $breadths.insert(frame.key, if (vertical) size.width else size.height)
			rank_size = if vertical {
				size.height
			} else {
				size.width
			}
			$levels = $levels.insert(depth, ($levels.get(depth) ?? 0.0).max(rank_size))
			$outline = $outline.append({ node, depth, disclosure })
			$last_depth = $last_depth.max(depth)
			if disclosure == Open {
				var $remaining = children.len()
				while $remaining > 0 {
					$remaining = $remaining - 1
					child = children.get($remaining) ? |_| MissingNode(frame.key)
					$stack = $stack.append({ key: child, depth: depth + 1 })
				}
			}
		}
		# Each subtree owns a disjoint strip. Its width is the larger of the
		# parent's own width and the space needed by all of its children.
		var $groups = Dict.empty()
		var $end = $outline.len()
		while $end > 0 {
			$end = $end - 1
			row = $outline.get($end) ? |_| BadRoot(props.root)
			key = row.node.key
			if row.disclosure == Open {
				children = $children.get(key) ?? []
				var $span = 0.F64
				for child in children {
					if $span > 0 {
						$span = $span + sibling_gap
					}
					$span = $span + ($breadths.get(child) ?? 0.0)
				}
				$groups = $groups.insert(key, $span)
				$breadths = $breadths.insert(key, ($breadths.get(key) ?? 0.0).max($span))
			}
		}
		var $starts = Dict.empty()
		var $length = inset
		var $level = 0.U64
		while $level <= $last_depth {
			$starts = $starts.insert($level, $length)
			$length = $length + ($levels.get($level) ?? 0.0) + corridor
			$level = $level + 1
		}
		var $strips = Dict.empty().insert(props.root, inset)
		var $rectangles = Dict.empty()
		var $branches = List.with_capacity($outline.len())
		var $connectors = []
		for row in $outline {
			node = row.node
			start = $starts.get(row.depth) ?? inset
			size = $sizes.get(node.key) ? |_| MissingNode(node.key)
			center = ($strips.get(node.key) ?? inset) + ($breadths.get(node.key) ?? 0.0) * 0.5
			rect = when_positioned({ direction: props.direction, start, center, size })
			$branches = $branches.append({ node, depth: row.depth, disclosure: row.disclosure, rect })
			$rectangles = $rectangles.insert(node.key, rect)
			match node.parent {
				Root => {}
				Parent(owner) => {
					parent = $rectangles.get(owner) ? |_| MissingNode(owner)
					points = elbows({ direction: props.direction, parent, child: rect })
					$connectors = $connectors.append({ key: node.key, source: owner, target: node.key, points })
				}
			}
			if row.disclosure == Open {
				var $next = center - ($groups.get(node.key) ?? 0.0) * 0.5
				for child in ($children.get(node.key) ?? []) {
					$strips = $strips.insert(child, $next)
					$next = $next + ($breadths.get(child) ?? 0.0) + sibling_gap
				}
			}
		}
		depth_extent = $length - corridor + inset
		cross_extent = ($breadths.get(props.root) ?? 0.0) + 2.0 * inset
		{ width, height } = if props.direction == TopDown {
			{ width: cross_extent, height: depth_extent }
		} else {
			{ width: depth_extent, height: cross_extent }
		}
		Ok({ width, height, branches: $branches, connectors: $connectors })
	}

	## Logical focus does not depend on the direction of the layout.
	navigate : Tree, { key : Str, move : [Parent, FirstChild, PreviousSibling, NextSibling] } -> Try(Str, [Boundary, MissingNode(Str)])
	navigate = |layout, { key, move }| {
		current = layout.branches.find_first(|branch| branch.node.key == key) ? |_| MissingNode(key)
		match move {
			Parent => match current.node.parent {
				Root => Err(Boundary)
				Parent(parent) => Ok(parent)
			}
			FirstChild => layout.branches.find_first(|branch| branch.node.parent == Parent(key)).map_ok(|branch| branch.node.key).map_err(|_| Boundary)
			PreviousSibling | NextSibling => {
				var $previous = Err(Boundary)
				var $after = Bool.False
				for row in layout.branches {
					if row.node.parent == current.node.parent {
						if row.node.key == key {
							if move == PreviousSibling {
								return $previous
							}
							$after = Bool.True
						} else if $after {
							return Ok(row.node.key)
						}
						$previous = Ok(row.node.key)
					}
				}
				Err(Boundary)
			}
		}
	}

	## Add this world-space delta, multiplied by zoom, to the translation
	## of the new viewport to keep an expanded card under the same pixel.
	anchor_delta : { before : Tree, after : Tree, key : Str } -> Try(Point, [MissingNode(Str)])
	anchor_delta = |{ before, after, key }| {
		old = before.branches.find_first(|row| row.node.key == key) ? |_| MissingNode(key)
		new = after.branches.find_first(|row| row.node.key == key) ? |_| MissingNode(key)
		Ok({ x: old.rect.x - new.rect.x, y: old.rect.y - new.rect.y })
	}
}

inset = 12.F64

sibling_gap = 16.F64

corridor = 44.F64

measured_card : { key : Str, label : Str, detail : Str, metrics : DiagramLayout.Metrics } -> Try(DiagramLayout.Size, [BadMetrics(Str)])
measured_card = |card| {
	metrics = match card.metrics {
		Auto => {
			width = (card.label.to_utf8().len().max(card.detail.to_utf8().len())).to_f64() * 9.0
			{ width, height: if (card.detail.is_empty()) 20.0 else 38.0 }
		}
		Measured(size) => size
	}
	if !metrics.width.is_finite() or !metrics.height.is_finite() or metrics.width < 0 or metrics.height <= 0 or metrics.width > 8192 or metrics.height > 8192 {
		return Err(BadMetrics(card.key))
	}
	Ok({ width: (metrics.width + 36.0).max(92.0), height: metrics.height + 20.0 })
}

when_positioned : { direction : DiagramLayout.Direction, start : F64, center : F64, size : DiagramLayout.Size } -> DiagramLayout.Rect
when_positioned = |{ direction, start, center, size }| {
	{ width, height } = size
	match direction {
		LeftToRight => { x: start, y: center - height * 0.5, w: width, h: height }
		TopDown => { x: center - width * 0.5, y: start, w: width, h: height }
	}
}

elbows : { direction : DiagramLayout.Direction, parent : DiagramLayout.Rect, child : DiagramLayout.Rect } -> List(DiagramLayout.Point)
elbows = |{ direction, parent, child }| match direction {
	LeftToRight => {
		y = parent.y + parent.h * 0.5
		next = child.y + child.h * 0.5
		spine = child.x - corridor * 0.5
		[{ x: parent.x + parent.w, y }, { x: spine, y }, { x: spine, y: next }, { x: child.x, y: next }]
	}
	TopDown => {
		x = parent.x + parent.w * 0.5
		next = child.x + child.w * 0.5
		spine = child.y - corridor * 0.5
		[{ x, y: parent.y + parent.h }, { x, y: spine }, { x: next, y: spine }, { x: next, y: child.y }]
	}
}

## Measure the whole outline before allocating strips to siblings.
expect {
	tree = DiagramLayout.tree({
		root: "p",
		nodes: [
			{ key: "p", label: "Profit" },
			{ key: "costs", label: "Costs", parent: Parent("p") },
			{ key: "freight", label: "Freight", parent: Parent("costs") },
			{ key: "sales", label: "Sales", parent: Parent("p") },
		],
	})
	match tree {
		Ok(t) => t.branches.map(|row| row.node.key) == ["p", "costs", "freight", "sales"]
			and t.connectors.len() == 3
			and DiagramLayout.navigate(t, { key: "costs", move: NextSibling }) == Ok("sales")
			and DiagramLayout.navigate(t, { key: "freight", move: Parent }) == Ok("costs")
			and DiagramLayout.navigate(t, { key: "p", move: FirstChild }) == Ok("costs")
			and DiagramLayout.navigate(t, { key: "costs", move: PreviousSibling }) == Err(Boundary)
		Err(_) => Bool.False
	}
}

## Collapsing a valid branch removes its descendants from the visible outline only.
expect {
	props = DiagramLayout.TreeProps.{
		root: "p",
		direction: TopDown,
		nodes: [
			{ key: "p", label: "HQ" },
			{ key: "desk", label: "Desk", parent: Parent("p") },
			{ key: "agent", label: "Agent", parent: Parent("desk"), metrics: Measured({ width: 140, height: 16 }) },
			{ key: "clerk", label: "Clerk", parent: Parent("desk") },
		],
	}
	match (DiagramLayout.tree(props), DiagramLayout.tree({ ..props, collapsed: ["desk"] })) {
		(Ok(before), Ok(after)) =>
			before.width > after.width and after.branches.map(|row| row.disclosure) == [Open, Closed]
				and DiagramLayout.anchor_delta({ before, after, key: "desk" }).is_ok()
				and DiagramLayout.navigate(after, { key: "desk", move: FirstChild }) == Err(Boundary)
		_ => Bool.False
	}
}

## A folded component cannot hide an unreachable cycle.
expect {
	broken = DiagramLayout.tree({
		root: "p",
		collapsed: ["p"],
		nodes: [
			{ key: "p", label: "P" },
			{ key: "a", label: "A", parent: Parent("b") },
			{ key: "b", label: "B", parent: Parent("a") },
		],
	})
	broken == Err(Cycle(["a", "b", "a"]))
		and DiagramLayout.tree({ root: "p", nodes: [{ key: "p", label: "P" }, { key: "p", label: "Q" }] }) == Err(DuplicateKey("p"))
		and DiagramLayout.tree({ root: "p", nodes: [{ key: "p", label: "P" }, { key: "x", label: "X", parent: Parent("a") }] }) == Err(MissingNode("a"))
}
