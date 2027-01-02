import Trace

## Register model-specific encodings here. Trace checks ordering and renders
## the same Quint capture interface for every registered model.
CaptureModels := [].{
	schemas : List(Trace.Schema)
	schemas = [
		CaptureModels.handle_table,
		CaptureModels.service_requests,
		CaptureModels.effect_records,
		CaptureModels.frame_records,
		CaptureModels.worker_pool,
		CaptureModels.worker_turns,
		CaptureModels.worker_scheduler,
		CaptureModels.stream_delivery,
		CaptureModels.tcp_connection,
	]

	worker_scheduler : Trace.Schema
	worker_scheduler = {
		model: "worker_scheduler",
		constants: [],
		valid_snapshot: List.is_empty,
		check_action: CaptureModels.scheduler_action,
	}

	scheduler_action : Str, List(I64) -> [Valid, Malformed, Unknown]
	scheduler_action = |action, args| match action {
		"request" | "requestRefused" => match args {
			[id, declared] if id > 0 and declared >= 0 => Valid
			_ => Malformed
		}
		"gate" => match args {
			[id, want, code] if id > 0 and want >= 0 and code >= 0 and code <= 3 => Valid
			_ => Malformed
		}
		"finish" => match args {
			[id, reserved, outcome] if id > 0 and reserved >= 0 and outcome >= 0 and outcome <= 6 => Valid
			_ => Malformed
		}
		_ => Unknown
	}

	stream_delivery : Trace.Schema
	stream_delivery = {
		model: "stream_delivery",
		constants: ["MOST", "MOST_BYTES"],
		valid_snapshot: CaptureModels.stream_snapshot,
		check_action: CaptureModels.stream_action,
	}

	## Both limits, what is queued as updates and bytes, the size of the update
	## that waits or -1, and whether the stream is closed. Then the updates and
	## bytes of each frame that the page is reading, oldest first.
	stream_snapshot : List(I64) -> Bool
	stream_snapshot = |args| match args {
		[most, most_bytes, updates, bytes, wanted, closed, .. as frames] =>
			most > 0 and most_bytes > 0 and updates >= 0 and bytes >= 0 and wanted >= -1 and [0, 1].contains(closed) and frames.len() % 2 == 0 and frames.all(|count| count >= 0)
		_ => Bool.False
	}

	stream_action : Str, List(I64) -> [Valid, Malformed, Unknown]
	stream_action = |action, args| {
		arity = match action {
			"full" | "finishReading" => 3
			"take" => 2
			"close" => 0
			_ => return Unknown
		}
		if (args.len() == arity and args.all(|arg| arg >= 0)) Valid else Malformed
	}

	tcp_connection : Trace.Schema
	tcp_connection = {
		model: "tcp_connection",
		constants: ["PIECE", "LINE"],
		valid_snapshot: CaptureModels.tcp_snapshot,
		check_action: CaptureModels.tcp_action,
	}

	## Both limits, what is kept of a receive, held for a line and searched, whether
	## a receive is out, what is being sent, and whether the peer has no more bytes, the
	## connection failed, it is closed, and whether a piece could not be sent.
	tcp_snapshot : List(I64) -> Bool
	tcp_snapshot = |args| match args {
		[piece, line, kept, held, searched, receiving, sending, drained, failed, closed, unsent] =>
			piece > 0 and line > 0 and [kept, held, searched, sending].all(|count| count >= 0) and [receiving, drained, failed, closed, unsent].all(|flag| [0, 1].contains(flag))
		_ => Bool.False
	}

	tcp_action : Str, List(I64) -> [Valid, Malformed, Unknown]
	tcp_action = |action, args| {
		arity = match action {
			"read" | "write" | "received" => 3
			"lines" | "line" | "sent" => 1
			"fails" | "stalls" | "close" => 0
			_ => return Unknown
		}
		if (args.len() == arity and args.all(|arg| arg >= 0)) Valid else Malformed
	}

	worker_pool : Trace.Schema
	worker_pool = {
		model: "worker_pool",
		constants: ["LIMIT"],
		valid_snapshot: CaptureModels.pool_snapshot,
		check_action: CaptureModels.pool_action,
	}

	## The limit, whether jobs give way, seven counters and the workers that are
	## leaving come first. Then seven integers a job, six a worker, and three lists,
	## each part with its count before it.
	pool_snapshot : List(I64) -> Bool
	pool_snapshot = |args| match args {
		[limit, slices, started, answered, lost, stopped, timed_out, dropped, retired, leaving, .. as parts] =>
			limit > 0 and [0, 1].contains(slices) and started >= stopped and [answered, lost, stopped, timed_out, dropped, retired, leaving].all(|count| count >= 0) and [7, 6, 1, 1, 1].fold(
				Ok(parts),
				|rest, width| match rest {
					Ok([count, .. as items]) if count >= 0 and count.to_u64_wrap() <= items.len() // width =>
						Ok(items.drop_first(count.to_u64_wrap() * width))
					_ => Err({})
				},
			) == Ok([])
		_ => Bool.False
	}

	pool_action : Str, List(I64) -> [Valid, Malformed, Unknown]
	pool_action = |action, args| {
		arity = match action {
			"submit" | "answered" => 4
			"resumed" | "past" | "goFirst" => 2
			"forgot" | "parked" | "cancel" | "timedOut" | "overran" | "quit" | "release" => 1
			"pump" | "left" | "teardown" => 0
			_ => return Unknown
		}
		if (args.len() == arity) Valid else Malformed
	}

	worker_turns : Trace.Schema
	worker_turns = {
		model: "worker_turns",
		constants: ["LIMIT", "SLICES"],
		valid_snapshot: CaptureModels.turns_snapshot,
		check_action: CaptureModels.turns_action,
	}

	## The limit, whether jobs give way and the number of jobs. Then six integers
	## for each: its number, where it is, its place in line, its age, whether its
	## thread is lent, and whether it is to give way.
	turns_snapshot : List(I64) -> Bool
	turns_snapshot = |args| match args {
		[limit, slices, count, .. as jobs] => limit > 0 and [0, 1].contains(slices) and count >= 0 and jobs.len() == count.to_u64_wrap() * 6 and jobs.all(|value| value >= 0)
		_ => Bool.False
	}

	turns_action : Str, List(I64) -> [Valid, Malformed, Unknown]
	turns_action = |action, args| {
		arity = match action {
			"enter" | "first" => 3
			"given" => 2
			"leave" | "over" | "gave" | "lend" | "stop" | "asked" => 1
			"dealt" => 0
			_ => return Unknown
		}
		if (args.len() == arity and args.all(|arg| arg >= 0)) Valid else Malformed
	}

	frame_records : Trace.Schema
	frame_records = {
		model: "frame_records",
		constants: ["FRAMES"],
		valid_snapshot: CaptureModels.frame_snapshot,
		check_action: CaptureModels.frame_action,
	}

	frame_snapshot : List(I64) -> Bool
	frame_snapshot = |args| match args {
		[1, id, surface] => id > 0 and surface > 0
		_ => Bool.False
	}

	frame_action : Str, List(I64) -> [Valid, Malformed, Unknown]
	frame_action = |action, args| match action {
		"frame"
		| "skippedFrame"
		| "noDrawable"
		| "presentedPosted"
		| "gpuPosted"
		| "presented"
		| "gpu"
		| "retire"
		| "stop" =>
			match args {
				[id, surface] if id > 0 and surface > 0 => Valid
				_ => Malformed
			}
		_ => Unknown
	}

	effect_records : Trace.Schema
	effect_records = {
		model: "effect_records",
		constants: ["IDS"],
		valid_snapshot: CaptureModels.effect_snapshot,
		check_action: CaptureModels.effect_action,
	}

	effect_identity : I64, I64 -> Bool
	effect_identity = |id, kind| id <= 9007199254740991 and kind >= 0 and kind <= 65535

	effect_snapshot : List(I64) -> Bool
	effect_snapshot = |args| match args {
		[1, id, kind] => CaptureModels.effect_identity(id, kind)
		_ => Bool.False
	}

	effect_action : Str, List(I64) -> [Valid, Malformed, Unknown]
	effect_action = |action, args| match action {
		"effect"
		| "wait"
		| "startWork"
		| "post"
		| "progress"
		| "finishHttp"
		| "complete"
		| "workerReplied"
		| "timedOut"
		| "cancelEffect"
		| "send"
		| "teardownEffects"
		| "resultPosted"
		| "resultDelivered" =>
			match args {
				[id, kind, outcome] if CaptureModels.effect_identity(id, kind) and outcome >= 0 and outcome <= 5 => Valid
				_ => Malformed
			}
		_ => Unknown
	}

	service_requests : Trace.Schema
	service_requests = {
		model: "service_requests",
		constants: ["SITES", "POSTED_BOUND"],
		valid_snapshot: CaptureModels.request_snapshot,
		check_action: CaptureModels.request_action,
	}

	## The engine counts requests from 1, and a JavaScript number holds the last.
	request_id : I64 -> Bool
	request_id = |id| id > 0 and id <= 9007199254740991

	denial_snapshot : List(I64) -> Bool
	denial_snapshot = |args| match args {
		[1, 1, id, before] => CaptureModels.request_id(id) and before >= -1
		_ => Bool.False
	}

	denial_action : Str, List(I64) -> [Valid, Malformed, Unknown]
	denial_action = |action, args| {
		arity = match action {
			"deny" => 3
			"denialDelivered" => 2
			"turn" | "cancelEffect" => 1
			_ => return Unknown
		}
		if (args.len() == arity) Valid else Malformed
	}

	request_snapshot : List(I64) -> Bool
	request_snapshot = |args| match args {
		[1, 1, id, kind, updates, phase, posted, progress] =>
			CaptureModels.request_id(id) and kind >= 0 and kind <= 65535 and
				[0, 1].contains(updates) and phase >= 0 and phase <= 5 and [0, 1].contains(posted) and [0, 1].contains(progress)
		_ => CaptureModels.denial_snapshot(args)
	}

	request_action : Str, List(I64) -> [Valid, Malformed, Unknown]
	request_action = |action, args| match action {
		"effect" | "teardownEffects" | "progressPosted" | "finishHttpPosted" | "deliverWorkPosted" | "fileAnswerPosted" | "storageAnswerPosted" =>
			match args {
				[id] if CaptureModels.request_id(id) => Valid
				_ => Malformed
			}
		"progress" | "finishHttp" | "expireHttp" | "deliverWork" | "fileAnswer" | "storageAnswer" | "fire" | "answer" =>
			match args {
				[id, tag, last, handles, delivered_id]
				if CaptureModels.request_id(id) and tag >= 0 and tag <= 65535 and [0, 1].contains(last) and handles >= 0 and CaptureModels.request_id(delivered_id) => Valid
				_ => Malformed
			}
		_ => CaptureModels.denial_action(action, args)
	}

	handle_table : Trace.Schema
	handle_table = {
		model: "handle_table",
		constants: ["CAPACITY"],
		valid_snapshot: CaptureModels.handle_snapshot,
		check_action: CaptureModels.handle_action,
	}

	handle_snapshot : List(I64) -> Bool
	handle_snapshot = |args| match args {
		[capacity, used, .. as rest] if capacity > 0 and capacity <= 4096 and used >= 0 and used <= capacity => {
			slots = 4 * used.to_u64_wrap()
			match (rest.get(slots), rest.get(slots + 1)) {
				(Ok(fresh), Ok(free)) if fresh >= 0 and fresh <= used and free >= 0 and free <= fresh => {
					queued = rest.len() - slots - 2
					queued >= free.to_u64_wrap() and queued <= fresh.to_u64_wrap()
				}
				_ => Bool.False
			}
		}
		_ => Bool.False
	}

	handle_action : Str, List(I64) -> [Valid, Malformed, Unknown]
	handle_action = |action, args| {
		arity = match action {
			"mint" | "receive" | "releaseUnsent" => 3
			"unpin" => 4
			"mintRefused" => 1
			"held" | "pin" => 5
			"update" => 6
			"discard" => 0
			"receiveRefused" => return Valid
			"route" => return if (!args.is_empty() and args.len() % 3 == 0) Valid else Malformed
			"send" | "sendRefused" | "drainReleased" | "closeDropped" => return if (args.len() % 3 == 0) Valid else Malformed
			_ => return Unknown
		}
		if (args.len() == arity) Valid else Malformed
	}
}

expect CaptureModels.handle_snapshot([4096, 0, 0, 0])
expect CaptureModels.handle_snapshot([4096, 1, 1, 0, 0, 0, 1, 1, 0])
expect !CaptureModels.handle_snapshot([1, 1, 1, 0, 0, 0, 1, 1])
expect !CaptureModels.handle_snapshot([4096, 1, 1, 0, 0, 0])
expect !CaptureModels.handle_snapshot([1, 2, 1, 0, 0, 0, 1, 0, 0, 0, 2, 0])
expect CaptureModels.handle_action("route", [0, 1, 1, 4, 2, 1]) == Valid
expect CaptureModels.handle_action("route", []) == Malformed
expect CaptureModels.handle_action("drainReleased", [0, 1]) == Malformed
expect CaptureModels.handle_action("invented", []) == Unknown

expect CaptureModels.denial_snapshot([1, 1, 9007199254740991, -1])
expect !CaptureModels.denial_snapshot([1, 1, 9007199254740992, 0])
expect !CaptureModels.denial_snapshot([1, 1, 0, 0])
expect !CaptureModels.denial_snapshot([1, 1, 1, -2])
expect !CaptureModels.denial_snapshot([2, 1, 1, -1])
expect !CaptureModels.denial_snapshot([1, 2, 1, -1])
expect CaptureModels.denial_action("deny", [1, 1, 1]) == Valid
expect CaptureModels.denial_action("denialDelivered", [1, 253]) == Valid
expect CaptureModels.denial_action("turn", [1]) == Valid
expect CaptureModels.denial_action("cancelEffect", []) == Malformed
expect CaptureModels.denial_action("send", []) == Unknown

expect CaptureModels.request_snapshot([1, 1, 7, 8, 0, 1, 0, 0])
expect !CaptureModels.request_snapshot([1, 1, 7, 8, 2, 1, 0, 0])
expect CaptureModels.request_action("fileAnswerPosted", [7]) == Valid
expect CaptureModels.request_action("deliverWork", [7, 10, 1, 2, 7]) == Valid
expect CaptureModels.request_action("deliverWork", [7, 10, 2, 2, 7]) == Malformed

expect CaptureModels.effect_snapshot([1, -12, 107])
expect CaptureModels.effect_snapshot([1, 9007199254740991, 65535])
expect !CaptureModels.effect_snapshot([1, 9007199254740992, 65535])
expect !CaptureModels.effect_snapshot([1, 1, 65536])
expect !CaptureModels.effect_snapshot([2, 1, 8])
expect CaptureModels.effect_action("resultPosted", [1, 8, 5]) == Valid
expect CaptureModels.effect_action("resultDelivered", [1, 8, 6]) == Malformed
expect CaptureModels.effect_action("send", [0, 1]) == Malformed
expect CaptureModels.effect_action("invented", [1, 8, 0]) == Unknown

expect CaptureModels.frame_snapshot([1, 7, 4])
expect !CaptureModels.frame_snapshot([2, 7, 4])
expect !CaptureModels.frame_snapshot([1, 7, 0])
expect CaptureModels.frame_action("noDrawable", [7, 4]) == Valid
expect CaptureModels.frame_action("gpuPosted", [-7, 4]) == Malformed
expect CaptureModels.frame_action("gpu", [7, 4, 1]) == Malformed
expect CaptureModels.frame_action("invented", [7, 4]) == Unknown

expect CaptureModels.pool_snapshot([2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
expect CaptureModels.pool_snapshot([2, 0, 3, 0, 0, 0, 1, 0, 0, 0, 1, 7, 0, 0, 1, 0, 0, 1, 1, 1, 7, 0, 0, 0, 1, 0, 0, 0])
expect !CaptureModels.pool_snapshot([2, 1, 0, 0, 0, 0, 0, 0, 0, 0, 2, 7, 0, 0, 0, 1, 0])
expect !CaptureModels.pool_snapshot([2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4])
expect !CaptureModels.pool_snapshot([2, 1, -1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
expect CaptureModels.turns_snapshot([1, 1, 1, 7, 2, 1, 1, 0, 0]) and !CaptureModels.turns_snapshot([1, 1, 2, 7, 2, 1, 1, 0, 0])
expect CaptureModels.turns_action("given", [7, 1]) == Valid and CaptureModels.turns_action("dealt", [1]) == Malformed
expect CaptureModels.pool_action("submit", [7, 0, 0, 1]) == Valid
expect CaptureModels.pool_action("goFirst", [7, 0]) == Valid and CaptureModels.pool_action("quit", [7]) == Valid and CaptureModels.turns_action("first", [7, 1, 1]) == Valid
expect CaptureModels.pool_action("pump", [1]) == Malformed
expect CaptureModels.pool_action("past", [1, 2]) == Valid and CaptureModels.pool_action("resumed", [1]) == Malformed
expect CaptureModels.pool_action("admit", [1]) == Unknown

expect CaptureModels.scheduler_action("request", [1, 1048576]) == Valid
expect CaptureModels.scheduler_action("requestRefused", [2, 1048576]) == Valid
expect CaptureModels.scheduler_action("gate", [1, 4096, 0]) == Valid
expect CaptureModels.scheduler_action("gate", [1, 4096, 4]) == Malformed
expect CaptureModels.scheduler_action("finish", [1, 1048576, 6]) == Valid
expect CaptureModels.scheduler_action("finish", [1, 1048576, 7]) == Malformed
expect CaptureModels.scheduler_action("unknown", [1]) == Unknown

expect CaptureModels.stream_snapshot([256, 65536, 0, 0, -1, 0])
expect CaptureModels.stream_snapshot([256, 65536, 0, 0, 40, 0, 2, 80, 1, 65400])
expect !CaptureModels.stream_snapshot([256, 65536, 0, 0, -2, 0])
expect !CaptureModels.stream_snapshot([256, 65536, 0, 0, -1, 0, 2])
expect CaptureModels.stream_action("full", [40, 1, 65500]) == Valid
expect CaptureModels.stream_action("take", [1]) == Malformed
expect CaptureModels.stream_action("offer", [1]) == Unknown

expect CaptureModels.tcp_snapshot([65536, 1048576, 0, 10, 10, 1, 0, 0, 0, 0, 0])
expect !CaptureModels.tcp_snapshot([65536, 1048576, 0, 10, 10, 2, 0, 0, 0, 0, 0])
expect !CaptureModels.tcp_snapshot([65536, 1048576, 0, 10, 10, 1, 0, 0, 0, 0])
expect CaptureModels.tcp_action("received", [40, 0, 0]) == Valid
expect CaptureModels.tcp_action("line", []) == Malformed
expect CaptureModels.tcp_action("open", []) == Unknown
