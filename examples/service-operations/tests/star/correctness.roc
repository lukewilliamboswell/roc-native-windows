app [target] {
	logic: "../../../../platform/DiagramTests.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.9.0/H3eSzfPVYWLuu72sYBELu47Au5orUA34FBPBfeW88qaX.tar.zst",
}

import logic.DiagramLayout as Tree
import logic.DiagramGraph as Graph
import star.Fuzz

## Grow an ordered hierarchy from arbitrary bytes. Repeated zeroes make a
## star, ascending bytes a chain. Vary orientation and measured extents.
hierarchy : List(U8) -> Bool
hierarchy = |bytes| {
	var $nodes = [Tree.Node.{ key: "0", label: "Total" }]
	for byte in bytes.take_first(15) {
		i = $nodes.len()
		key = i.to_str()
		parent = Parent((byte.to_u64() % i).to_str())
		label = if (byte > 200) "مبيعات الشركة للسنة الحالية" else "Region"
		$nodes = $nodes.append({ key, parent, label, metrics: Measured({ width: byte.to_f64() + 70, height: (byte % 40).to_f64() + 12 }) })
	}
	direction = if ((bytes.first() ?? 0) % 2 == 0) LeftToRight else TopDown
	props = Tree.TreeProps.{ root: "0", direction, nodes: $nodes }
	match Tree.tree(props) {
		Err(_) => crash "an acyclic hierarchy did not fit"
		Ok(plan) => {
			if plan.branches.len() != $nodes.len() or plan.connectors.len() + 1 != $nodes.len() or Tree.tree(props) != Ok(plan) {
				crash "missing node, missing branch or unstable placement"
			}
			for branch in plan.branches {
				a = branch.rect
				if !a.x.is_finite() or !a.y.is_finite() or a.x < 0 or a.y < 0 or a.x + a.w > plan.width or a.y + a.h > plan.height {
					crash "non-finite or clipped card"
				}
				for other in plan.branches {
					if branch.node.key != other.node.key and overlaps(a, other.rect) {
						crash "overlapping cards"
					}
				}
				match branch.node.parent {
					Root => {}
					Parent(key) => if Tree.navigate(plan, { key: branch.node.key, move: Parent }) != Ok(key) {
						crash "parent navigation changed the key"
					}
				}
			}
			match Tree.tree({ ..props, collapsed: ["0"] }) {
				Err(_) => crash "could not collapse the root"
				Ok(folded) => folded.branches.len() == 1 and folded.branches.first().map_ok(|r| r.node) == $nodes.first() and Tree.navigate(folded, { key: "0", move: FirstChild }) == Err(Boundary)
			}
		}
	}
}

overlaps : Tree.Rect, Tree.Rect -> Bool
overlaps = |a, b| a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h

## A diamond has two routes from intake to dispatch. The optional return
## link makes one component. Extra isolated cards form a second component.
diamond : U8 -> Bool
diamond = |seed| {
	links = [
		Graph.Edge.{ key: "ab", source: "a", target: "b" },
		{ key: "ac", source: "a", target: "c" },
		{ key: "bd", source: "b", target: "d" },
		{ key: "cd", source: "c", target: "d" },
	]
	cycle = seed % 2 == 1
	graph : Graph.Input
	graph = {
		nodes: [
			{ key: "a", label: "A" },
			{ key: "b", label: "B", metrics: Measured({ width: seed.to_f64() + 12, height: 24 }) },
			{ key: "c", label: "B" },
			{ key: "d", label: "D" },
			{ key: "e", label: "E" },
		],
		edges: if (cycle) links.append({ key: "da", source: "d", target: "a", kind: Feedback }) else links,
	}
	direction = if (seed > 127) TopDown else LeftToRight
	if Graph.trace(graph, { key: "a", direction: Downstream }) != Ok(["a", "b", "c", "d"]) or Graph.loops(graph).map_ok(List.len) != Ok(if (cycle) 1 else 0) {
		crash "inconsistent trace or loop"
	}
	match Graph.directed(graph, direction) {
		Err(_) => crash "diamond placement failed"
		Ok(plan) => {
			for link in plan.links {
				if link.points.len() < 2 and !plan.warnings.contains(Reroute(link.edge.key)) {
					crash "missing link without diagnostic"
				}
				var $before = link.points.first()
				for b in link.points.drop_first(1) {
					a = $before ?? b
					if !b.x.is_finite() or !b.y.is_finite() or (a.x != b.x and a.y != b.y) {
						crash "invalid orthogonal route"
					}
					for card in plan.cards {
						k = card.vertex.key
						if k != link.edge.source and k != link.edge.target and overlaps(card.rect, { x: a.x.min(b.x), y: a.y.min(b.y), w: (a.x - b.x).abs(), h: (a.y - b.y).abs() }) {
							crash "unreported route through unrelated card"
						}
					}
					$before = Ok(b)
				}
			}
			Graph.directed(graph, direction) == Ok(plan)
		}
	}
}

reject : U8 -> Bool
reject = |seed| {
	x = seed.to_f64()
	pin = Pinned({ x, y: 8.F64 })
	conflict = Graph.directed({ nodes: [{ key: "a", label: "A", position: pin }, { key: "b", label: "B", position: pin }], edges: [] }, TopDown)
	broken = Tree.tree({ root: "z", nodes: [{ key: "z", label: "Z" }, { key: "a", label: "A", parent: Parent("b") }, { key: "b", label: "B", parent: Parent("a") }] })
	conflict.is_err() and broken == Err(Cycle(["a", "b", "a"]))
}

test : List(U8) -> Fuzz.Outcome
test = |bytes| {
	seed = bytes.last() ?? 0
	if !hierarchy(bytes) or !diamond(seed) or !reject(seed) {
		crash "fold, diamond, cycle or impossible pin failed"
	}
	Fuzz.keep
}

target = Fuzz.target_with({
	name: "service-diagrams",
	examples: [
		Fuzz.example({ name: "chain", revision: "1", make: || [0, 1, 2, 3, 4, 5, 6, 7] }),
		Fuzz.example({ name: "star", revision: "1", make: || List.repeat(0, 15) }),
		Fuzz.example({ name: "mixed metrics", revision: "1", make: || [211, 55, 39, 0, 255, 160] }),
	],
	generator: Fuzz.bytes,
	test,
	show: Str.inspect,
})

expect hierarchy([]) and hierarchy([0, 1, 2, 3, 4, 5, 6, 7]) and hierarchy(List.repeat(0, 15)) and hierarchy([211, 55, 39, 0, 255, 160])
expect diamond(0) and diamond(255)
expect reject(0) and reject(255)
