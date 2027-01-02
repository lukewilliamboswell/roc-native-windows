import layout.Tree as Tidy

## Pure geometry for hierarchy, dependency and process diagrams. Coordinates
## are device-independent pixels, measured from the top left. Logical keys
## survive every change of order, position and expansion.
DiagramLayout := [].{

	## Position in DIPs from the top-left corner. The y coordinate increases downwards.
	Point : { x : F64, y : F64 }

	## Top-left position and extent in DIPs, used to place cards and test hits.
	Rect : { x : F64, y : F64, w : F64, h : F64 }

	## Text width and height in DIPs, before the layout adds card padding.
	Size : { width : F64, height : F64 }

	## Supply text extents in DIPs when the host has measured the text.
	## The default reserves a conservative cell per UTF-8 byte.
	Metrics : [Auto, Measured(Size)]

	## Choose whether children appear to the right of their parent or below it.
	Direction : [LeftToRight, TopDown]

	## Use `Root` for the one node without a parent. Other nodes name a parent key.
	Parent : [Root, Parent(Str)]

	## Describe how the child contributes to its parent. Arithmetic tags label the link and leave the calculation to the caller.
	Relation : [Topic, Add, Subtract, Multiply, Divide, ReportsTo]

	## Give each node a unique, nonempty key. Use `detail` for a second line and `metrics` for measured text extents.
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

	## Layout failures identify the offending key where possible. A cycle lists the starting key again at the end.
	Error : [
		EmptyKey,
		DuplicateKey(Str),
		MissingNode(Str),
		BadRoot(Str),
		Cycle(List(Str)),
		BadMetrics(Str),
		TooLarge,
		InvalidAxis(Str),
		EmptyColumns,
		RowWidth(Str),
		SetCount,
		EmptySchedule,
		InvalidInterval(Str),
		DependencyLoop(List(Str)),
		InvalidTransition({ key : Str, current : Str }),
		OutOfRange(Str),
		InvalidPort(Str),
		MissingOwner(Str),
		Unsatisfiable(List(Str)),
		Collision(Str),
	]

	## A labelled rectangle with a stable key for linking the card to a row.
	Card : { key : Str, label : Str, detail : Str, rect : Rect }

	## Placement of a visible node. `Closed` means its children are hidden, while `Leaf` has none.
	Branch : { node : Node, rect : Rect, depth : U64, disclosure : [Leaf, Open, Closed] }

	## Follow `points` in order to draw a link between its source and target keys.
	Connector : { key : Str, source : Str, target : Str, points : List(Point) }

	## Bounds and visible branches after folding. Use the original keys for navigation when branches reopen.
	Tree : { width : F64, height : F64, branches : List(Branch), connectors : List(Connector) }

	## Measure a card before layout.
	measure : { key : Str, label : Str, detail : Str, metrics : DiagramLayout.Metrics } -> Try(DiagramLayout.Size, [BadMetrics(Str)])
	measure = |card| {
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
		Ok({ width: (metrics.width + 52.0).max(108.0), height: metrics.height + 20.0 })
	}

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
			$sizes = $sizes.insert(node.key, measure({ key: node.key, label: node.label, detail: node.detail, metrics: node.metrics })?)
			match node.parent {
				Root => if node.key != props.root {
					return Err(BadRoot(node.key))
				}
				Parent(key) => {
					prior = $children.get(key) ?? []
					$children = $children.remove(key)
					$children = $children.insert(key, prior.append(node.key))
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
		var $levels = Dict.empty()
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
			rank_size = if vertical {
				size.height
			} else {
				size.width
			}
			$levels = $levels.insert(depth, ($levels.get(depth) ?? 0.0).max(rank_size))
			$outline = $outline.append({ node, depth, disclosure })
			if disclosure == Open {
				var $remaining = children.len()
				while $remaining > 0 {
					$remaining = $remaining - 1
					child = children.get($remaining) ? |_| MissingNode(frame.key)
					$stack = $stack.append({ key: child, depth: depth + 1 })
				}
			}
		}
		# Reverse preorder builds child specs before their parents. Tidy
		# returns centres in the same order as the accessible outline.
		var $specs = Dict.empty()
		var $end = $outline.len()
		while $end > 0 {
			$end = $end - 1
			row = $outline.get($end) ? |_| BadRoot(props.root)
			key = row.node.key
			size = $sizes.get(key) ? |_| MissingNode(key)
			var $active = []
			if row.disclosure == Open {
				for child in ($children.get(key) ?? []) {
					spec = $specs.get(child) ? |_| MissingNode(child)
					$active = $active.append(spec)
					$specs = $specs.remove(child)
				}
			}
			$specs = $specs.insert(key, Tidy.Spec.{ width: size.width, height: size.height, children: $active })
		}
		root = $specs.get(props.root) ? |_| BadRoot(props.root)
		settings = { ..Tidy.default_settings, direction: if (props.direction == TopDown) Down else Right, level_gap: corridor, sibling_gap: 16.0 }
		result = match Tidy.layout(root, settings) {
			Ok(value) => value
			Err(_) => return Err(BadMetrics(props.root))
		}
		bounds = result.layout.bounds
		var $rectangles = Dict.empty()
		var $branches = List.with_capacity($outline.len())
		var $connectors = []
		for row in $outline {
			node = row.node
			size = $sizes.get(node.key) ? |_| MissingNode(node.key)
			pos = result.layout.positions.get($branches.len()) ? |_| MissingNode(node.key)
			rect = {
				x: inset + pos.x - bounds.x - size.width * 0.5,
				y: inset + pos.y - bounds.y - size.height * 0.5,
				w: size.width,
				h: size.height,
			}
			$branches = $branches.append({ node, depth: row.depth, disclosure: row.disclosure, rect })
			$rectangles = $rectangles.insert(node.key, rect)
			match node.parent {
				Root => {}
				Parent(owner) => {
					parent = $rectangles.get(owner) ? |_| MissingNode(owner)
					extent = $levels.get(row.depth) ? |_| MissingNode(node.key)
					points = elbows({ direction: props.direction, parent, child: rect, extent })
					$connectors = $connectors.append({ key: node.key, source: owner, target: node.key, points })
				}
			}
		}
		width = bounds.width + inset * 2.0
		height = bounds.height + inset * 2.0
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

corridor = 44.F64

elbows : { direction : DiagramLayout.Direction, parent : DiagramLayout.Rect, child : DiagramLayout.Rect, extent : F64 } -> List(DiagramLayout.Point)
elbows = |{ direction, parent, child, extent }| match direction {
	LeftToRight => {
		y = parent.y + parent.h * 0.5
		next = child.y + child.h * 0.5
		spine = child.x - (corridor + extent - child.w) * 0.5
		[{ x: parent.x + parent.w, y }, { x: spine, y }, { x: spine, y: next }, { x: child.x, y: next }]
	}
	TopDown => {
		x = parent.x + parent.w * 0.5
		next = child.x + child.w * 0.5
		spine = child.y - (corridor + extent - child.h) * 0.5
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
