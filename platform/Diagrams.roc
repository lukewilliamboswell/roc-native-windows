import DiagramLayout
import Viz

## Diagrams turn business keys and relationships into a shared vector plan.
##
## **When to use:** Show how services, roles, phases or financial drivers relate.
## **Where to start:** Pass a root and an ordered list of nodes to `Diagrams.tree`.
## Mount the returned plan with `Viz.view` or export it with `Viz.svg`.
Diagrams := [].{

	## Pure placement, graph analysis and logical focus navigation.
	Layout : DiagramLayout

	## Invalid keys, relationships or constraints. A cycle includes its first
	## key again at the end so the offending link is explicit.
	Error : DiagramLayout.Error

	## Input to a driver, issue or organisation tree. Each node has one
	## stable key and at most one primary parent. Set `detail` to a formatted
	## amount, owner or observation. `relation` names its role in the parent.
	TreeProps := {
		title : Str,
		root : Str,
		nodes : List(DiagramLayout.Node),
		direction : DiagramLayout.Direction ?? LeftToRight,
		collapsed : List(Str) ?? [],
		revision : U64 ?? 0,
	}

	## Fold branches by key. Rows and selectable cards follow the same
	## depth-first reading order. The caller supplies amounts and totals
	## from the full model, independent of which branches are visible.
	tree : TreeProps -> Try(Viz.Plan, Error)
	tree = |props| {
		layout = DiagramLayout.tree({
			root: props.root,
			nodes: props.nodes,
			direction: props.direction,
			collapsed: props.collapsed,
		})?
		marks = layout.connectors.map(|edge| path_mark(edge.points, { token: "@viz.axis" }))
		var $marks = marks
		var $rows = []
		for branch in layout.branches {
			node = branch.node
			relation = match node.relation {
				Topic => ""
				Add => "+"
				Subtract => "−"
				Multiply => "×"
				Divide => "÷"
				ReportsTo => "Reports to"
			}
			owner = match node.parent {
				Root => ""
				Parent(key) => key
			}
			state = match branch.disclosure {
				Open => "Expanded"
				Closed => "Collapsed"
				Leaf => "Leaf"
			}
			label = if relation.is_empty() or node.relation == ReportsTo {
				node.label
			} else {
				"${relation} ${node.label}"
			}
			text = if branch.disclosure == Closed {
				"▸ ${label}"
			} else {
				label
			}
			description = Str.join_with([node.label, node.detail, relation, owner, state].drop_if(Str.is_empty), ", ")
			$marks = card_marks(
				$marks,
				{
					key: node.key,
					label: text,
					detail: node.detail,
					description,
					rect: branch.rect,
					token: if (branch.depth == 0) "@viz.1*0.28" else "@viz.1*0.11",
				},
			)
			$rows = $rows.append(Viz.Row.{ key: node.key, label: node.label, cells: [owner, relation, node.detail, state] })
		}
		Ok(
			Viz.Plan.{
				title: props.title,
				width: layout.width.to_f32_wrap(),
				height: layout.height.to_f32_wrap(),
				revision: props.revision,
				description: "Hierarchy in outline order",
				marks: $marks,
				rows: $rows,
				columns: ["Parent", "Relationship", "Detail", "Branch"],
			},
		)
	}
}

PathStyle := { token : Str, stroke : F32 ?? 1.5, dash : List(F32) ?? [] }

path_mark : List(DiagramLayout.Point), PathStyle -> Viz.Mark
path_mark = |points, style| Viz.Mark.{
	shape: Line(points.map(|pt| Viz.Point.{ x: pt.x.to_f32_wrap(), y: pt.y.to_f32_wrap() })),
	token: style.token,
	stroke: style.stroke,
	dash: style.dash,
}

CardStyle : { key : Str, label : Str, description : Str, detail : Str, rect : DiagramLayout.Rect, token : Str }

card_marks : List(Viz.Mark), CardStyle -> List(Viz.Mark)
card_marks = |marks, card| {
	rect = card.rect
	x = (rect.x + 0.5 * rect.w).to_f32_wrap()
	y = (rect.y + 0.5 * rect.h).to_f32_wrap()
	offset = if card.detail.is_empty() {
		0.F32
	} else {
		9.F32
	}
	labelled = marks.append(
		Viz.Mark.{
			key: card.key,
			label: card.description,
			shape: Box({ x: rect.x.to_f32_wrap(), y: rect.y.to_f32_wrap(), w: rect.w.to_f32_wrap(), h: rect.h.to_f32_wrap() }),
			token: card.token,
		},
	).append(Viz.Mark.{ shape: Text({ x, y: y - offset, text: card.label, size: 13.0 }), token: "@viz.label" })
	if card.detail.is_empty() {
		labelled
	} else {
		labelled.append(Viz.Mark.{ shape: Text({ x, y: y + 10.0, text: card.detail, size: 11.0 }), token: "@viz.label" })
	}
}

## Formatted values and subtraction signs survive folding.
expect {
	match Diagrams.tree({
		title: "Forecast",
		root: "profit",
		nodes: [
			{ key: "profit", label: "Profit", detail: "$10m" },
			{ key: "freight", label: "Freight", detail: "$7.5m", parent: Parent("profit"), relation: Subtract },
		],
	}) {
		Ok(plan) => plan.rows.map(|r| r.key) == ["profit", "freight"] and plan.rows.map(|r| r.cells) == [["", "", "$10m", "Expanded"], ["profit", "−", "$7.5m", "Leaf"]]
		Err(_) => Bool.False
	}
}
