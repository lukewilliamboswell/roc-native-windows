import DiagramGraph
import DiagramLayout

## A state machine has one initial state. Its event history contains keys
## of accepted transitions, including repeated occurrences of the same key.
## Guards describe the business conditions. The caller decides which event
## the system accepted before adding its key to the history.
DiagramState := [].{

	## The `terminal` flag ends a path. A terminal state cannot have outgoing transitions.
	State := { key : Str, label : Str, owner : Str ?? "", terminal : Bool ?? Bool.False }

	## Name the event and both state keys. `guard` labels a condition the app checks before recording the transition.
	Transition := { key : Str, source : Str, target : Str, event : Str, guard : Str ?? "", feedback : Bool ?? Bool.False }

	## Set `initial` to a state key. The order of transitions determines the order of available actions.
	Model := { initial : Str, states : List(State), transitions : List(Transition) }

	## The path includes the initial state and any revisits. `available` lists outgoing transition keys at `current`.
	Replay : { graph : DiagramGraph.Input, current : Str, visited : List(Str), available : List(Str), unreachable : List(Str) }

	## `InvalidTransition` identifies the rejected transition and the state where it failed.
	Error : DiagramLayout.Error

	## Return the exact state path, possible outgoing transition keys and
	## unreachable states. A retry can revisit the same state more than once.
	replay : Model, List(Str) -> Try(Replay, Error)
	replay = |model, history| {
		graph : DiagramGraph.Input
		graph = {
			nodes: model.states.map(
				|state| DiagramGraph.Vertex.{
					key: state.key,
					label: state.label,
					owner: state.owner,
					role: if (state.terminal) End else if (state.key == model.initial) Start else State,
				},
			),
			edges: model.transitions.map(
				|step| DiagramGraph.Edge.{
					key: step.key,
					source: step.source,
					target: step.target,
					label: if (step.guard.is_empty()) step.event else "${step.event} [${step.guard}]",
					kind: if (step.feedback or step.source == step.target) Feedback else Flow,
				},
			),
		}
		reachable = DiagramGraph.trace(graph, { key: model.initial, direction: Downstream })?
		visited = reachable.fold(Set.empty(), |keys, key| keys.insert(key))
		unreachable = model.states.keep_if(|state| !visited.contains(state.key)).map(|state| state.key)
		finals = model.states.keep_if(|state| state.terminal).fold(Set.empty(), |keys, state| keys.insert(state.key))
		var $by_key = Dict.empty()
		for step in model.transitions {
			if step.event.is_empty() or finals.contains(step.source) {
				return Err(InvalidTransition({ key: step.key, current: step.source }))
			}
			$by_key = $by_key.insert(step.key, step)
		}
		var $path = [model.initial]
		var $current = model.initial
		for key in history {
			step = $by_key.get(key) ? |_| InvalidTransition({ key, current: $current })
			if step.source != $current {
				return Err(InvalidTransition({ key, current: $current }))
			}
			$current = step.target
			$path = $path.append($current)
		}
		current = $current
		available = model.transitions.keep_if(|step| step.source == current).map(|step| step.key)
		Ok({ graph, current, visited: $path, available, unreachable })
	}
}

order : DiagramState.Model
order = {
	initial: "held",
	states: [
		{ key: "held", label: "Held", owner: "Orders" },
		{ key: "ready", label: "Ready", owner: "Picking" },
		{ key: "sent", label: "Dispatched", owner: "Delivery", terminal: Bool.True },
		{ key: "archived", label: "Archived", terminal: Bool.True },
	],
	transitions: [
		{ key: "again", source: "held", target: "held", event: "Recount" },
		{ key: "release", source: "held", target: "ready", event: "Release", guard: "Count matches" },
		{ key: "ship", source: "ready", target: "sent", event: "Collect" },
		{ key: "return", source: "ready", target: "held", event: "Hold", feedback: Bool.True },
	],
}

## Preserve event order and all retries. The archived state is unreachable.
expect {
	match DiagramState.replay(order, ["again", "release", "return", "release"]) {
		Ok(run) => run.current == "ready" and run.visited == ["held", "held", "ready", "held", "ready"] and run.available == ["ship", "return"] and run.unreachable == ["archived"]
		Err(_) => Bool.False
	}
}

## Reject skipped states and outbound transitions on a final state.
expect {
	illegal = { ..order, transitions: order.transitions.append({ key: "retry", source: "sent", target: "ready", event: "Retry" }) }
	DiagramState.replay(order, ["ship"]) == Err(InvalidTransition({ key: "ship", current: "held" }))
		and DiagramState.replay(order, ["missing"]) == Err(InvalidTransition({ key: "missing", current: "held" }))
		and DiagramState.replay(illegal, []) == Err(InvalidTransition({ key: "retry", current: "sent" }))
		and match DiagramState.replay(order, ["release", "ship"]) {
			Ok(run) => run.current == "sent" and run.available.is_empty()
			Err(_) => Bool.False
		}
}
