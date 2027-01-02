## The pure boundary between the recorder's ordered rows and the models.
Trace := [].{

	Row : {
		seq : U64,
		thread_id : I64,
		turn_id : U64,
		kind : [Step, Snapshot],
		model : Str,
		instance : Str,
		action : Str,
		args : List(I64),
	}

	Status : [Complete, Partial(U64), SummaryOnly, Missing]

	## Snapshot shape and the recorded argument contract are defined by each
	## model. Constants name the bindings encoded at the front of a snapshot.
	Schema : {
		model : Str,
		constants : List(Str),
		valid_snapshot : List(I64) -> Bool,
		check_action : Str, List(I64) -> [Valid, Malformed, Unknown],
	}

	TraceError : [
		EmptyCapture,
		IncompleteCapture({ status : Str, lost : U64 }),
		UnclosedCapture,
		MissingInitialSnapshot({ model : Str, instance : Str, seq : U64 }),
		NonMonotonicSeq({ prev : U64, got : U64 }),
		UnorderedInstance({ model : Str, instance : Str, seq : U64 }),
		MalformedRow(Str),
		MalformedArgs({ seq : U64, raw : Str }),
		UnknownModel({ model : Str, seq : U64 }),
		UnknownAction({ model : Str, action : Str, seq : U64 }),
		InvalidSnapshot({ model : Str, instance : Str, seq : U64 }),
		EmptyWindow({ model : Str, instance : Str, seq : U64 }),
		OversizedWindow({ model : Str, instance : Str, seq : U64 }),
	]

	Input : {
		rows : List(Trace.Row),
		status : Trace.Status,
		stopped_seq : [Unbounded, At(U64)],
		crash_mode : [Strict, AllowTruncated],
		window_size : U64,
	}

	Window : { start : Trace.Row, steps : List(Trace.Row), end : [Open, At(Trace.Row)], bindings : List((Str, I64)) }

	## One thing a capture driver asks of the rules, the recorded row it comes
	## from and the position of that row's window.
	Check : { name : Str, args : List(I64), row : Trace.Row, window : U64 }

	compare : Str, Str -> [Before, Same, After]
	compare = |left, right| compare_bytes(left.to_utf8(), right.to_utf8(), 0)

	parse_row : Str -> Try(Trace.Row, Trace.TraceError)
	parse_row = |line| match line.split_on("\t") {
		[seq_text, thread_text, turn_text, kind_text, model, instance, action, raw] => {
			bad = MalformedRow(line)
			seq = U64.from_str(seq_text) ? |_| bad
			thread_id = I64.from_str(thread_text) ? |_| bad
			turn_id = U64.from_str(turn_text) ? |_| bad
			kind = match kind_text {
				"step" if !action.is_empty() => Step
				"snapshot" if action.is_empty() => Snapshot
				_ => return Err(bad)
			}
			if seq == 0 or model.is_empty() or instance.is_empty() {
				return Err(bad)
			}
			var $args = []
			if !raw.is_empty() {
				for field in raw.split_on(" ") {
					n = I64.from_str(field) ? |_| MalformedArgs({ seq, raw })
					$args = $args.append(n)
				}
			}
			Ok({ seq, thread_id, turn_id, kind, model, instance, action, args: $args })
		}
		_ => Err(MalformedRow(line))
	}

	check_status : Trace.Status -> Try({}, Trace.TraceError)
	check_status = |status|
		match status {
			Complete => Ok({})
			Partial(lost) => Err(IncompleteCapture({ status: "partial", lost }))
			SummaryOnly => Err(IncompleteCapture({ status: "summary-only", lost: 0 }))
			Missing => Err(IncompleteCapture({ status: "missing", lost: 0 }))
		}

	## Rows are ordered by (model, instance, seq). A snapshot closes the
	## previous window and starts the next one. A clean capture can have a
	## last window without a closing comparison, such as a parked worker.
	## Models like `worker_scheduler` that emit steps without an opening
	## snapshot begin from an implicit empty snapshot.
	convert : List(Trace.Schema), Trace.Input -> Try(List(Trace.Window), Trace.TraceError)
	convert = |schemas, input| {
		Trace.check_status(input.status)?
		var $windows = []
		var $start = []
		var $steps = []
		var $bindings = []
		var $previous = 0
		for row in input.rows {
			if Trace.within(row.seq, input.stopped_seq) {
				prior = $start.first()
				same_instance = match prior {
					Ok(s) => row.model == s.model and row.instance == s.instance
					Err(_) => Bool.False
				}
				if same_instance and row.seq <= $previous {
					return Err(NonMonotonicSeq({ prev: $previous, got: row.seq }))
				}
				$previous = row.seq
				location = { model: row.model, instance: row.instance, seq: row.seq }
				if !same_instance {
					match prior {
						Ok(s) if Trace.compare(row.model, s.model) == Before or (row.model == s.model and Trace.compare(row.instance, s.instance) == Before) =>
							return Err(UnorderedInstance(location))
						Ok(s) => {
							if !$steps.is_empty() and input.crash_mode == Strict {
								$windows = $windows.append({ start: s, steps: $steps, end: Open, bindings: $bindings })
							}
						}
						Err(_) => {}
					}
					$start = []
					$steps = []
				}
				match row.kind {
					Snapshot => {
						schema = Trace.find_schema(schemas, row)?
						{ constants, valid_snapshot, .. } = schema
						count = constants.len()
						if row.args.len() < count or !valid_snapshot(row.args) {
							return Err(InvalidSnapshot(location))
						}
						if same_instance {
							s = prior ? |_| MissingInitialSnapshot(location)
							if $steps.is_empty() {
								return Err(EmptyWindow(location))
							}
							if row.args.take_first(count) != s.args.take_first(count) {
								return Err(InvalidSnapshot(location))
							}
							if input.crash_mode == AllowTruncated {
								var $count = 0.U64
								for step in $steps {
									Trace.check_step(schema, step, input.window_size, $count)?
									$count = $count + 1
								}
							}
							$windows = $windows.append({ start: s, steps: $steps, end: At(row), bindings: $bindings })
							$steps = []
						}
						$start = [row]
						$bindings = constants.map_with_index(|name, i| (name, row.args.get(i) ?? 0))
					}
					Step => {
						if $start.is_empty() {
							if row.model == "worker_scheduler" {
								$start = [{ seq: row.seq, thread_id: row.thread_id, turn_id: row.turn_id, kind: Snapshot, model: row.model, instance: row.instance, action: "", args: [] }]
								$bindings = []
							} else {
								return Err(MissingInitialSnapshot(location))
							}
						}
						if input.crash_mode == Strict {
							Trace.check_step(Trace.find_schema(schemas, row)?, row, input.window_size, $steps.len())?
						}
						$steps = $steps.append(row)
					}
				}
			}
		}
		match $start.first() {
			Ok(s) if !$steps.is_empty() and input.crash_mode == Strict => {
				$windows = $windows.append({ start: s, steps: $steps, end: Open, bindings: $bindings })
			}
			_ => {}
		}
		if $windows.is_empty() {
			if input.crash_mode == AllowTruncated and !$start.is_empty() {
				Err(UnclosedCapture)
			} else {
				Err(EmptyCapture)
			}
		} else {
			Ok($windows)
		}
	}

	within : U64, [Unbounded, At(U64)] -> Bool
	within = |seq, stop| match stop {
		Unbounded => Bool.True
		At(last) => seq <= last
	}

	find_schema : List(Trace.Schema), Trace.Row -> Try(Trace.Schema, Trace.TraceError)
	find_schema = |schemas, row| schemas.find_first(|candidate| candidate.model == row.model)
		.map_err(|_| UnknownModel({ model: row.model, seq: row.seq }))

	check_step : Trace.Schema, Trace.Row, U64, U64 -> Try({}, Trace.TraceError)
	check_step = |{ check_action, .. }, row, size, count| match check_action(row.action, row.args) {
		Valid if count < size => Ok({})
		Valid => Err(OversizedWindow({ model: row.model, instance: row.instance, seq: row.seq }))
		Malformed => Err(MalformedArgs({ seq: row.seq, raw: Trace.integers(row.args) }))
		Unknown => Err(UnknownAction({ model: row.model, action: row.action, seq: row.seq }))
	}

	integers : List(I64) -> Str
	integers = |args| Str.join_with(args.map(I64.to_str), ", ")

	## Each window restores its first snapshot, takes its steps, checks the
	## model's invariants and compares its last snapshot, if it has one.
	checks : List(Trace.Window) -> List(Trace.Check)
	checks = |windows|
		windows.map_with_index(
			|{ start, steps, end, .. }, window| {
				last = steps.last() ?? start
				closing = match end {
					At(row) => [{ name: "matches", args: row.args, row, window }]
					Open => []
				}
				[{ name: "restore", args: start.args, row: start, window }]
					.concat(steps.map(|row| { name: row.action, args: row.args, row, window }))
					.append({ name: "checkpoint", args: [], row: last, window })
					.concat(closing)
			},
		).join()

	explain : Trace.TraceError -> Str
	explain = |error| match error {
		EmptyCapture => "The capture has no transitions to validate."
		IncompleteCapture({ status, lost }) => {
			noun = if (lost == 1) "record" else "records"
			"The transitions family is ${status} with ${lost.to_str()} lost ${noun}."
		}
		UnclosedCapture => "The crashed capture has no complete snapshot-bounded windows."
		MissingInitialSnapshot({ model, instance, seq }) => "${model}/${instance} has no initial snapshot before seq ${seq.to_str()}."
		NonMonotonicSeq({ prev, got }) => "Transition seq ${got.to_str()} does not follow seq ${prev.to_str()}."
		UnorderedInstance({ model, instance, seq }) => "${model}/${instance} is out of order at seq ${seq.to_str()}."
		MalformedRow(line) => "The transitions query returned a malformed row ${Str.inspect(line)}."
		MalformedArgs({ seq, raw }) => "Transition seq ${seq.to_str()} has malformed arguments ${Str.inspect(raw)}."
		UnknownModel({ model, seq }) => "Capture model ${model} at seq ${seq.to_str()} has no registered schema."
		UnknownAction({ model, action, seq }) => "Model ${model} has no action ${action} at seq ${seq.to_str()}."
		InvalidSnapshot({ model, instance, seq }) => "${model}/${instance} has an invalid snapshot at seq ${seq.to_str()}."
		EmptyWindow({ model, instance, seq }) => "${model}/${instance} has two snapshots without a step at seq ${seq.to_str()}."
		OversizedWindow({ model, instance, seq }) => "${model}/${instance} exceeds the snapshot window at seq ${seq.to_str()}."
	}
}

compare_bytes : List(U8), List(U8), U64 -> [Before, Same, After]
compare_bytes = |left, right, index| match (left.get(index), right.get(index)) {
	(Ok(a), Ok(b)) if a < b => Before
	(Ok(a), Ok(b)) if a > b => After
	(Ok(_), Ok(_)) => compare_bytes(left, right, index + 1)
	(Err(_), Ok(_)) => Before
	(Ok(_), Err(_)) => After
	(Err(_), Err(_)) => Same
}

test_row : Trace.Row
test_row = { seq: 1, turn_id: 7, thread_id: 8, kind: Snapshot, model: "handle_table", instance: "page", action: "", args: [1, 0, 0, 1, 0] }

test_route : Trace.Row
test_route = { ..test_row, seq: 2, kind: Step, action: "route", args: [-1, 0, 0] }

## Test schemas deliberately have different actions and share an instance
## name, so grouping by instance alone or using the first schema will fail.
test_schemas : List(Trace.Schema)
test_schemas = [
	{
		model: "handle_table",
		constants: ["CAPACITY"],
		valid_snapshot: |args| args == [1, 0, 0, 1, 0],
		check_action: |action, args| if (action != "route") Unknown else if (args.len() == 3) Valid else Malformed,
	},
	{
		model: "other",
		constants: ["CAPACITY", "FLOOR"],
		valid_snapshot: |args| args.len() == 2,
		check_action: |action, args| if (action != "close") Unknown else if (args.is_empty()) Valid else Malformed,
	},
	{
		model: "unbound",
		constants: [],
		valid_snapshot: List.is_empty,
		check_action: |action, args| if (action != "noop") Unknown else if (args.is_empty()) Valid else Malformed,
	},
	{
		model: "worker_scheduler",
		constants: [],
		valid_snapshot: List.is_empty,
		check_action: |action, args| if (action != "request") Unknown else if (args.len() == 2) Valid else Malformed,
	},
]

test_input : Trace.Input
test_input = { rows: [test_row, test_route, { ..test_row, seq: 3 }], status: Complete, stopped_seq: Unbounded, crash_mode: Strict, window_size: 200 }

expect Trace.parse_row("2\t8\t7\tstep\thandle_table\tpage\troute\t-1 0 0") == Ok(test_route)
expect Trace.parse_row("1\t8\t7\tsnapshot\thandle_table\tpage\t\t1 0 0 1 0") == Ok(test_row)
expect Trace.parse_row("2\t8\t7\tstep\thandle_table\tpage\theld\t0 1 1 1 0").map_ok(|row| row.args) == Ok([0, 1, 1, 1, 0])
expect Trace.parse_row("2\t8\t7\tstep\thandle_table\tpage\troute\t9223372036854775808") == Err(MalformedArgs({ seq: 2, raw: "9223372036854775808" }))
expect Trace.parse_row("x\t8\t7\tstep\thandle_table\tpage\troute\t-1 0 0").is_err()

expect Trace.convert(test_schemas, { ..test_input, status: Partial(12) }) == Err(IncompleteCapture({ status: "partial", lost: 12 }))
expect Trace.convert(test_schemas, { ..test_input, rows: [test_route] }) == Err(MissingInitialSnapshot({ model: "handle_table", instance: "page", seq: 2 }))
expect Trace.convert(test_schemas, { ..test_input, rows: [test_row, test_route, test_route] }) == Err(NonMonotonicSeq({ prev: 2, got: 2 }))
expect Trace.convert(test_schemas, { ..test_input, rows: [test_row, { ..test_route, action: "missing" }] }) == Err(UnknownAction({ model: "handle_table", action: "missing", seq: 2 }))
expect Trace.convert(test_schemas, { ..test_input, rows: [test_row, { ..test_route, args: [1, 2] }] }) == Err(MalformedArgs({ seq: 2, raw: "1, 2" }))
expect Trace.convert(test_schemas, { ..test_input, rows: [test_row, { ..test_row, seq: 3 }] }) == Err(EmptyWindow({ model: "handle_table", instance: "page", seq: 3 }))

expect {
	req = { seq: 5, turn_id: 0, thread_id: 1, kind: Step, model: "worker_scheduler", instance: "main", action: "request", args: [7, 1024] }
	match Trace.convert(test_schemas, { ..test_input, rows: [req] }) {
		Ok([w]) => w.start.args == [] and w.steps == [req] and w.end == Open and w.bindings == []
		_ => Bool.False
	}
}

expect {
	changed = { ..test_route, seq: 4, action: "unknown" }
	Trace.convert(test_schemas, { ..test_input, rows: test_input.rows.append(changed), stopped_seq: At(3) }) == Trace.convert(test_schemas, test_input)
}

expect {
	closed_then_open = test_input.rows.append({ ..test_route, seq: 4, action: "unknown" })
	Trace.convert(test_schemas, { ..test_input, rows: closed_then_open, crash_mode: AllowTruncated }) == Trace.convert(test_schemas, test_input) and
		Trace.convert(test_schemas, { ..test_input, rows: [test_row, test_route], crash_mode: AllowTruncated }) == Err(UnclosedCapture)
}

expect {
	steps = List.repeat(test_route, 201).map_with_index(|row, i| { ..row, seq: i + 2 })
	at_limit = [test_row].concat(steps.take_first(200)).append({ ..test_row, seq: 202 })
	Trace.convert(test_schemas, { ..test_input, rows: at_limit }).map_ok(|windows| windows.map(|w| w.steps.len())) == Ok([200]) and
		Trace.convert(test_schemas, { ..test_input, rows: [test_row].concat(steps) }) == Err(OversizedWindow({ model: "handle_table", instance: "page", seq: 202 }))
}

expect {
	worker = test_input.rows.map(|row| { ..row, instance: "worker" })
	match Trace.convert(test_schemas, { ..test_input, rows: test_input.rows.concat(worker) }) {
		Ok([page, worker_window]) =>
			page.start.instance == "page" and worker_window.start.instance == "worker" and
				Trace.checks([page, worker_window]).map(|check| check.window) == [0, 0, 0, 0, 1, 1, 1, 1]
		_ => Bool.False
	}
}

expect {
	second = { ..test_row, model: "other", seq: 10, args: [2, -3] }
	step = { ..second, seq: 11, kind: Step, action: "close", args: [] }
	third = { ..test_row, model: "unbound", seq: 20, args: [] }
	noop = { ..third, seq: 21, kind: Step, action: "noop" }
	rows = test_input.rows.concat([second, step, { ..second, seq: 12 }, third, noop, { ..third, seq: 22 }])
	match Trace.convert(test_schemas, { ..test_input, rows }) {
		Ok([first, other, unbound]) => {
			checks = Trace.checks([first, other, { ..unbound, end: Open }])
			first.steps == [test_route] and other.steps == [step] and unbound.steps == [noop] and
				[first, other, unbound].map(|window| window.bindings) == [[("CAPACITY", 1)], [("CAPACITY", 2), ("FLOOR", -3)], []] and
					checks.map(|check| check.name) == ["restore", "route", "checkpoint", "matches", "restore", "close", "checkpoint", "matches", "restore", "noop", "checkpoint"] and
						checks.map(|check| check.row.seq) == [1, 2, 2, 3, 10, 11, 11, 12, 20, 21, 21] and
							checks.map(|check| check.args).take_first(4) == [test_row.args, test_route.args, [], test_row.args]
		}
		_ => Bool.False
	}
}

expect {
	opening = { ..test_row, model: "other", args: [2, -3] }
	call = { ..opening, seq: 2, kind: Step, action: "close", args: [] }
	closing = { ..opening, seq: 3, args: [2, -4] }
	Trace.convert(test_schemas, { ..test_input, rows: [opening, call, closing] }) ==
		Err(InvalidSnapshot({ model: "other", instance: "page", seq: 3 }))
}
