app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	logic: "../../../platform/test.roc",
}

import cli.Monotonic
import cli.Stdout
import logic.DiagramLayout as Tree
import logic.DiagramGraph as Graph

## A four-way reporting tree with fixed DIPs. Construct the fixture outside
## the timer so the measured work is validation, placement and routing.
hierarchy : U64 -> Tree.TreeProps
hierarchy = |count| {
	var $nodes = [Tree.Node.{ key: "0", label: "Operations" }]
	while $nodes.len() < count {
		i = $nodes.len()
		$nodes = $nodes.append({ key: i.to_str(), label: "Service ${i.to_str()}", parent: Parent(((i - 1) // 4).to_str()), metrics: Measured({ width: 96, height: 20 }) })
	}
	{ root: "0", nodes: $nodes }
}

services : U64 -> Graph.Input
services = |count| {
	nodes = hierarchy(count).nodes
	var $links = []
	for node in nodes {
		match node.parent {
			Root => {}
			Parent(parent) => {
				$links = $links.append(Graph.Edge.{ key: "link-${node.key}", source: parent, target: node.key })
			}
		}
	}
	{ nodes: nodes.map(|n| Graph.Vertex.{ key: n.key, label: n.label }), edges: $links }
}

## One cold measurement, five warmups, then nearest ranks 31 and 58 of 61.
## Consume every result and vary the selected entity on successive calls.
measure! : Str, (U64 -> U64) => {}
measure! = |name, run| {
	var $i = 0.U64
	var $first = 0.U64
	var $samples = []
	var $checksum = 0.U64
	while $i < 67 {
		before = Monotonic.now!()
		observed = run($i)
		elapsed = Monotonic.now!().since(before).to_nanos()
		if $i == 0 {
			$first = elapsed
		}
		if $i >= 6 {
			$samples = $samples.append(elapsed)
		}
		$checksum = $checksum + observed
		$i = $i + 1
	}
	sorted = $samples.sort_with(|a, b| a.order_relative_to(b))
	median = sorted.get(30) ?? 0
	p95 = sorted.get(57) ?? 0
	_ = Stdout.line!("${name},${$first.to_str()},${median.to_str()},${p95.to_str()},${$checksum.to_str()}")
}

card_count : Try(Graph.Drawing, Graph.Error) -> U64
card_count = |placed| match placed {
	Ok(layout) => layout.cards.len() + layout.links.len()
	Err(problem) => crash Str.inspect(problem)
}

main! = |_| {
	_ = Stdout.line!("workload,first_ns,median_ns,p95_ns,checksum")
	run_tree!(hierarchy(500))
	run_graph!(services(25))
	run_graph!(services(250))
	Ok({})
}

run_tree! : Tree.TreeProps => {}
run_tree! = |tree| {
	measure!(
		"tree-500",
		|i| match Tree.tree({ ..tree, direction: if (i % 2 == 0) LeftToRight else TopDown }) {
			Ok(layout) => layout.branches.len() + layout.connectors.len()
			Err(problem) => crash Str.inspect(problem)
		},
	)
	placed = Tree.tree(tree)
	match placed {
		Err(reason) => crash Str.inspect(reason)
		Ok(layout) => measure!(
			"parent-navigation-500",
			|i| match Tree.navigate(layout, { key: (499 - i).to_str(), move: Parent }) {
				Ok(key) => key.to_utf8().len()
				Err(problem) => crash Str.inspect(problem)
			},
		)
	}
}

run_graph! : Graph.Input => {}
run_graph! = |graph| {
	n = graph.nodes.len().to_str()
	measure!("directed-${n}", |i| card_count(Graph.directed(graph, if (i % 2 == 0) LeftToRight else TopDown)))
	measure!("network-${n}", |i| card_count(Graph.network(graph, { seed: 8 + (i % 2).to_u32_wrap(), iterations: 64 })))
	measure!(
		"upstream-${n}",
		|i| match Graph.trace(graph, { key: (graph.nodes.len() - 1 - (i % graph.nodes.len())).to_str(), direction: Upstream }) {
			Ok(keys) => keys.len()
			Err(problem) => crash Str.inspect(problem)
		},
	)
}

## Exercise the full tree and both directed graph sizes before timing.
expect hierarchy(500).nodes.len() == 500 and services(25).edges.len() == 24 and services(250).edges.len() == 249
