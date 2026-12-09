## A small directed graph laid out by hand: the stages of a compiler, each a
## node at a world position, and the edges between them.
Graph := [].{

	## The graph canvas's size in DIPs, which is also its world.
	width : F32
	width = 720.0

	height : F32
	height = 300.0

	Node : { name : Str, group : U64, x : F32, y : F32 }

	## Nodes in mark order: a mark id is the node's index.
	nodes : List(Node)
	nodes = [
		{ name: "Source", group: 0, x: 60.0, y: 150.0 },
		{ name: "Lexer", group: 1, x: 160.0, y: 90.0 },
		{ name: "Parser", group: 1, x: 260.0, y: 90.0 },
		{ name: "Docs", group: 4, x: 260.0, y: 230.0 },
		{ name: "Canonicalize", group: 2, x: 360.0, y: 150.0 },
		{ name: "Type check", group: 2, x: 460.0, y: 90.0 },
		{ name: "Warnings", group: 4, x: 460.0, y: 230.0 },
		{ name: "Specialize", group: 3, x: 560.0, y: 90.0 },
		{ name: "Codegen", group: 3, x: 560.0, y: 190.0 },
		{ name: "Host", group: 0, x: 460.0, y: 40.0 },
		{ name: "Link", group: 5, x: 660.0, y: 150.0 },
		{ name: "Executable", group: 5, x: 660.0, y: 250.0 },
	]

	## Edges as node index pairs.
	edges : List((U64, U64))
	edges = [(0, 1), (1, 2), (2, 4), (2, 3), (4, 5), (4, 6), (5, 7), (5, 6), (7, 8), (8, 10), (9, 10), (10, 11)]

	## The node names, in mark order.
	names : List(Str)
	names = Graph.nodes.map(|node| node.name)

	## The name of mark `id`, if it names a node.
	name_of : U32 -> Try(Str, [UnknownNode(U32)])
	name_of = |id| Graph.nodes.get(id.to_u64()).map_ok(|node| node.name).map_err(|_| UnknownNode(id))

	## Edge endpoints as one two-point run each: `x`, `y` and the cumulative
	## run ends a `Lines` layer takes.
	edge_lines : { x : List(F32), y : List(F32), runs : List(U32) }
	edge_lines = {
		var $xs = []
		var $ys = []
		var $runs = []
		for (from, to) in Graph.edges {
			a = Graph.nodes.get(from) ?? { name: "", group: 0, x: 0.0, y: 0.0 }
			b = Graph.nodes.get(to) ?? { name: "", group: 0, x: 0.0, y: 0.0 }
			$xs = $xs.concat([a.x, b.x])
			$ys = $ys.concat([a.y, b.y])
			$runs = $runs.append($xs.len().to_u32_wrap())
		}
		{ x: $xs, y: $ys, runs: $runs }
	}
}

## Every edge joins two nodes and becomes one two-point run.
expect {
	lines = Graph.edge_lines
	Graph.edges.all(|(a, b)| a < Graph.nodes.len() and b < Graph.nodes.len())
		and lines.runs.len() == Graph.edges.len()
		and lines.x.len() == 2 * Graph.edges.len()
		and lines.runs.last() == Ok((2 * Graph.edges.len()).to_u32_wrap())
}

## Mark ids name nodes by index.
expect Graph.name_of(2) == Ok("Parser") and Graph.name_of(99) == Err(UnknownNode(99))
