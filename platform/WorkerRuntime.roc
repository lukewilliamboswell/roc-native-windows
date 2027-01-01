import engine.Engine as Upstream
import engine.EngineHost
import FileInternal
import HandleWire
import ServiceWire
import StreamHost

## Windows worker registration and the adapters at the UI and worker
## boundaries. It preserves the prepared state's one opaque box. Requests
## and answers carry host handles of any kind alike (`HandleWire`).
WorkerRuntime := [].{

	## A handle a job receives, as its input's parser takes it.
	Handle : HandleWire.Attachment

	## A handle leaving in a request or an answer, with its kind's request record.
	Held : HandleWire.Held

	## Hosted file operations supplied by the Windows platform to a running job.
	JobEffects : FileInternal.JobEffects

	## Worker faults are platform results, apart from a task's own answer.
	WorkFault : [Contract, ResourceLimit, OutOfMemory, AppCrash, ExpectFailed, Unavailable, Executor, Internal, HandleUnavailable, ExclusiveInPreparation, Interrupted]

	## A worker task as the catalogue holds it: a namespaced name
	## (`"example.org/search/filter"`) and its effectful entry `run!`, from input
	## bytes and the handles the worker's host minted for the handles its request
	## carried to its answer, `n:u32 (token:u64)* output:rest`.
	## `Worker` makes one from a typed task; apps list it in `with_workers`.
	##
	## A preparation registers under its own name with the names of the
	## tasks that read its state (`tasks`), and `prepare!` builds the
	## [Prepared] value those tasks read; a task that is not a preparation's has no
	## `tasks`. A preparation's `run!`, and a task's `prepare!`, are contract
	## errors.
	Registration :: { name : Str, is_preparation : Bool, tasks : List(Str), run! : (List(U8), List(Handle) => List(U8)), prepare! : (List(U8), List(Handle) => Prepared) }

	## For the worker adapter: the task `name`, whose effectful entry `run!`
	## turns a request's input bytes and the handles it carried into its
	## answer, `n:u32 (token:u64)* output:rest`. It runs in a worker
	## instance, where it may call the platform's hosted effects on those
	## handles and on builders it opens.
	registration : Str, (List(U8), List(Handle) => List(U8)) -> Registration
	registration = |name, run!| { name, is_preparation: False, tasks: [], run!, prepare!: not_prepared }

	## For the worker adapter: the preparation `name`, whose state the tasks
	## `tasks` read. `prepare!` turns the preparation's input bytes and its
	## files into the [Prepared] value a worker instance may keep between
	## jobs; every answer must be what preparing afresh and asking would give.
	registration_prepared : Str, List(Str), (List(U8), List(Handle) => Prepared) -> Registration
	registration_prepared = |name, tasks, prepare!| { name, is_preparation: True, tasks, run!: |_, _| crash "contract: worker task \"${name}\" is a preparation; ask one of its tasks", prepare! }

	## A preparation's state as the worker adapter builds it: the
	## preparation's name and `ask!`, a closure over the typed state that
	## runs one of its tasks, `ask!(task, input_bytes, files)`, and answers as
	## a task's entry does. `work_prepare!` turns it into the [Kept] value
	## the worker's host holds.
	Prepared :: { prep : Str, ask! : (Str, List(U8), List(Handle) => List(U8)) }

	## For the worker adapter: the prepared state of the preparation `prep`.
	kept : Str, (Str, List(U8), List(Handle) => List(U8)) -> Prepared
	kept = |prep, ask!| { prep, ask! }

	## A preparation's state as a worker instance holds it between jobs:
	## the preparation's name and `ask!`, which runs one of its tasks on the
	## job's handles, `ask!(task, input_bytes, handles)`. It takes handles, not
	## files, and captures the job effects `work_prepare!` was handed, so no
	## function value appears in its type except the one the host boundary
	## requires boxed. The state never crosses a boundary; the worker's host
	## keeps one `Box(Kept)` as the page's host keeps one opaque instance handle,
	## and every answer matches preparing afresh.
	## TODO(roc-lang/roc#12953): compiler workaround
	## (https://github.com/roc-lang/roc/issues/12953): the host boundary
	## rejects `Box(Kept)` while `ask!` is a bare function, so `ask!` is boxed
	## on its own (`work_prepare!` boxes it, `work_ask!` unboxes it) until
	## the plain box is accepted again.
	Kept :: { prep : Str, ask! : Box((Str, List(U8), List(Box(U64)) => List(U8))) }

	## For the platform's hosts: a worker instance's job entry. It runs the task
	## named in `name:str input:rest` with the handles the instance's host minted
	## for the job's files, in the request's order, and returns its answer,
	## `n:u32 (token:u64)* output:rest`: the instance's tokens of the files the
	## answer holds, then the answer's bytes. A name that is not a task
	## registered in this module, or the name of a preparation's task (those run
	## through `work_prepare!` and `work_ask!`), is a contract error that poisons
	## this worker instance only.
	work! : List(Registration), JobEffects, List(U8), List(Box(U64)) => List(U8)
	work! = |registrations, effects, payload, handles| {
		(name, at) = get_str(payload, 0, "job payload")
		match registrations.find_first(|r| r.name == name) {
			Ok(r) if !r.is_preparation => {
				run! = r.run!
				owned_bytes(run!(payload.drop_first(at), HandleWire.in_job(handles, effects)))
			}
			Ok(_) => crash "contract: worker task \"${name}\" is a preparation; ask one of its tasks"
			Err(_) =>
				if registrations.any(|r| r.tasks.contains(name)) {
					crash "contract: worker task \"${name}\" belongs to a preparation; its jobs run through the preparation"
				} else {
					crash "contract: worker task \"${name}\" is not registered in this module"
				}
		}
	}

	## For the platform's hosts: a worker instance's preparation entry. It runs
	## the preparation named in `prep:str init:rest` on that input and the
	## handles of the preparation's files and returns the state the instance
	## keeps. A name that is not a preparation registered in this module is a
	## contract error that poisons this worker instance only.
	work_prepare! : List(Registration), JobEffects, List(U8), List(Box(U64)) => Kept
	work_prepare! = |registrations, effects, payload, handles| {
		(prep, at) = get_str(payload, 0, "prepare payload")
		match registrations.find_first(|r| r.name == prep and r.is_preparation) {
			Ok(r) => {
				prepare! = r.prepare!
				prepared = prepare!(payload.drop_first(at), HandleWire.in_job(handles, effects))
				ask! = prepared.ask!
				{ prep: prepared.prep, ask!: Box.box(|task, bytes, task_handles| ask!(task, bytes, HandleWire.in_job(task_handles, effects))) }
			}
			Err(_) => crash "contract: worker task \"${prep}\" is not a preparation registered in this module"
		}
	}

	## For the platform's hosts: a job of a preparation's task on the state an
	## instance keeps, `task:str input:rest` with the handles of the task's
	## own files, answering as `work!` does.
	work_ask! : Kept, List(U8), List(Box(U64)) => List(U8)
	work_ask! = |held, payload, handles| {
		(task, at) = get_str(payload, 0, "job payload")
		ask! = Box.unbox(held.ask!)
		owned_bytes(ask!(task, payload.drop_first(at), handles))
	}

	## For the worker layer: a job's answer as its entry returns it,
	## `n:u32 (token:u64)* output:rest`, from the answer's bytes and the
	## handles it holds, of any kind, in the order the bytes refer to them.
	## Each must be a handle the job holds. An answer may hold at most
	## `answer_file_limit` handles (64): the worker layer refuses larger answers
	## as `TooManyFiles` before reaching this function, so exceeding the limit
	## here is a platform bug.
	task_answer : Str, List(U8), List(Held) -> List(U8)
	task_answer = |name, bytes, handles| {
		if handles.len() > WorkerRuntime.answer_file_limit {
			crash "internal: worker task \"${name}\" answered with ${handles.len().to_str()} handles past the bound of ${WorkerRuntime.answer_file_limit.to_str()} the worker layer refuses"
		}
		var $b = put_u32(List.with_capacity(4 + 8 * handles.len() + bytes.len()), handles.len().to_u32_wrap())
		for h in handles {
			$b = put_u64($b, h.handle.token())
		}
		$b.concat(bytes)
	}

	## How many handles one worker message may carry, a request or an
	## answer alike (64).
	message_handle_limit : U64
	message_handle_limit = 64

	## The handles an answer gave the page, for the output's parser.
	on_page : List(EngineHost.HostHandle) -> List(Handle)
	on_page = HandleWire.on_page

	## For the worker layer: how many handles one job's answer may hold.
	answer_file_limit : U64
	answer_file_limit = WorkerRuntime.message_handle_limit

	## Validation errors for the worker task catalogue.
	CatalogueError : [TooManyTasks(Str), DuplicateTask(Str)]

	## Format a [CatalogueError] for a contract diagnostic.
	format_catalogue_error : CatalogueError -> Str
	format_catalogue_error = |err| match err {
		TooManyTasks(name) => "contract: with_workers registers more than ${(64.U64).to_str()} worker tasks (task \"${name}\" is over the bound)"
		DuplicateTask(name) => "contract: worker task \"${name}\" is registered twice in with_workers"
	}

	## Validation errors for a worker service request check.
	CheckError : [TruncatedPayload, TruncatedName, InvalidNameUtf8, UnregisteredTask(Str)]

	## Format a [CheckError] for the engine service-check boundary.
	format_check_error : CheckError -> Str
	format_check_error = |err| match err {
		TruncatedPayload => "truncated worker payload"
		TruncatedName => "truncated worker name"
		InvalidNameUtf8 => "invalid UTF-8 in worker name"
		UnregisteredTask(name) => "worker task ${Str.inspect(name)} is not registered; add its registration to with_workers"
	}

	## For test platforms and harnesses: the catalogue rule `with_workers`
	## enforces, as a value: the registered names in order, or the contract
	## error for a duplicate name or more than 64 registrations.
	catalogue : List(Registration) -> Try(List(Str), CatalogueError)
	catalogue = |registrations| {
		var $names = []
		for r in registrations {
			for name in [r.name].concat(r.tasks) {
				if $names.len() >= 64 {
					return Err(TooManyTasks(name))
				}
				if $names.contains(name) {
					return Err(DuplicateTask(name))
				}
				$names = $names.append(name)
			}
		}
		Ok($names)
	}

	## The one worker request kind. The bytes stay independent of its Blob
	## handles and each provided range is checked when the batch applies.
	service_kind : U16
	service_kind = 8

	## Service kind used to subscribe to worker pool capacity snapshots
	## (`Worker.capacity`). Takes no request payload or handles.
	capacity_kind : U16
	capacity_kind = 23

	## Result tag for a worker request refused by the host's queued-request
	## backstop (distinct from the engine's pre-admission `Refused` outcome;
	## `outcome` maps both to `Refused`).
	refused_answer : U16
	refused_answer = 12

	## Result tag for a `Worker.capacity` snapshot: 37 little-endian bytes
	## (`budget:u64`, `reserved:u64`, `committed:u64`, `running:u32`,
	## `waiting_cpu:u32`, `waiting_memory:u32`, `low_memory:u8`).
	capacity_answer : U16
	capacity_answer = 85

	## Encoded task input and the handles it holds (each with its kind's
	## request record), timeout, lifetime and memory rules.
	RequestProps : {
		task : Str,
		input : List(U8),
		handles : List(Held),
		timeout_ms : U32,
		on_dispose : [Stop, Keep],
		on_cancel : [Stop, Finish],
		prepared : [Unprepared, Prepared({ name : Str, input_len : U64, input_handles : U64 })],
		memory_expect_mib : U32,
		memory_limit_mib : U32,
		refusal : [None, TooDeep, NanKeys],
	}

	## Frame a worker request, carrying any codec or file-count refusal to admission.
	request : RequestProps -> Upstream.Request
	request = |props| {
		local_refusal = match props.refusal {
			None if props.handles.len() > WorkerRuntime.message_handle_limit => Refused([3])
			None => None
			TooDeep => Refused([1])
			NanKeys => Refused([2])
		}
		payload = if (local_refusal == None) request_payload(props) else ServiceWire.put_str([], props.task)
		policy : EngineHost.ServicePolicy
		policy = { dispose: if (props.on_dispose == Keep) Keep else Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 }
		EngineHost.service_request({ kind: WorkerRuntime.service_kind, payload, handles: if (local_refusal == None) props.handles.map(|h| h.handle) else [], policy, local_refusal })
	}

	## Service framing gives this adapter the name first (after a streaming
	## request's keep byte). Construction checks it against the current Web
	## program's task catalogue before the engine publishes an effect.
	check : List(Str), U16, List(U8) -> Try({}, CheckError)
	check = |names, kind, payload| {
		at = if (kind == WorkerRuntime.service_kind) 0 else if (kind == WorkerRuntime.stream_kind) 1 else return Ok({})
		(name, _) = read_text(payload, at) ? |err| match err {
			TruncatedPayload => TruncatedPayload
			TruncatedName => TruncatedName
			InvalidNameUtf8 => InvalidNameUtf8
		}
		if (names.contains(name)) Ok({}) else Err(UnregisteredTask(name))
	}

	# -- Streaming tasks ------------------------------------------------------

	## The streaming worker request kind (`docs/allocations.adoc`,
	## service kinds 184-191): a keep byte, then a worker request.
	stream_kind : U16
	stream_kind = 184

	## Result tag of one update of a streaming task: a frame that is not
	## final, whose payload is the update's bytes. The stream's end is the
	## job's ordinary answer, after every update.
	update_answer : U16
	update_answer = 192

	## Frame a streaming worker request: a subscription, so every update
	## reaches the site, which disposing stops (`dispose: Cancel`; a kept
	## subscription would be adopted by an ancestor and go on delivering).
	## `keep` says what the host buffers while the page has not read:
	## `All` updates, the producer waiting while the buffer is full, or the
	## `Latest` only, the producer never waiting.
	stream_request : RequestProps, [All, Latest] -> Upstream.Request
	stream_request = |props, keep| {
		local_refusal = match props.refusal {
			None if props.handles.len() > WorkerRuntime.message_handle_limit => Refused([3])
			None => None
			TooDeep => Refused([1])
			NanKeys => Refused([2])
		}
		keep_byte : U8
		keep_byte = if (keep == Latest) 1 else 0
		payload = if (local_refusal == None) [keep_byte].concat(request_payload(props)) else ServiceWire.put_str([keep_byte], props.task)
		policy : EngineHost.ServicePolicy
		policy = { dispose: Cancel, supersede: Cancel, keep_current: Forbid, delivery: Subscription, exclusive: 0 }
		EngineHost.service_request({ kind: WorkerRuntime.stream_kind, payload, handles: if (local_refusal == None) props.handles.map(|h| h.handle) else [], policy, local_refusal })
	}

	## One frame of a streaming request: an update's bytes, or the job's
	## end as a worker completion.
	StreamOutcome : [Update(List(U8)), End(Outcome)]

	## Strictly interpret a frame of a streaming request.
	stream_outcome : Upstream.Result -> StreamOutcome
	stream_outcome = |raw| match EngineHost.service_outcome(raw) {
		Ok(Answered({ tag, payload, handles: [] })) if tag == WorkerRuntime.update_answer => Update(payload)
		Ok(service) => End(outcome_of(service))
		Err(_) => crash "contract: Worker.result was given a result that is not from a worker request"
	}

	## For the worker adapter: a streaming task's pull loop, inside the job.
	## It takes one item of `stream` at a time and hands each update's
	## bytes, from `encode`, to the host, which queues it for the page; when
	## the page has not read enough of the earlier ones, the host call waits.
	## It answers `Ok` when the stream ends, `Err(Item(error))` at the first
	## item that is an `Err`, without pulling further, and `Err(Unsent(why))`
	## when `encode` refuses an update.
	pump! : Str, Stream(Try(update, error)), (update -> Try(List(U8), why)) => Try({}, [Item(error), Unsent(why)])
	pump! = |name, stream, encode| {
		var $rest = stream
		while Bool.True {
			match Stream.next!($rest) {
				Done => return Ok({})
				Skip({ rest }) => {
					$rest = rest
				}
				One({ item: Ok(update), rest }) => {
					match encode(update) {
						Ok(bytes) => emitted!(name, bytes)
						Err(why) => return Err(Unsent(why))
					}
					$rest = rest
				}
				One({ item: Err(error), rest: _ }) => return Err(Item(error))
			}
		}
	}

	## A worker completion, with the handles its answer gave the page, or
	## the reason no task answer was delivered.
	Outcome : [Reply({ output : List(U8), handles : List(EngineHost.HostHandle) }), NotGranted, Timeout, Refused, TooDeep, NanKeys, Lost(WorkFault)]

	## Strictly interpret a worker answer from the generic effect channel.
	outcome : Upstream.Result -> Outcome
	outcome = |raw| match EngineHost.service_outcome(raw) {
		Ok(service) => outcome_of(service)
		Err(_) => crash "contract: Worker.result was given a result that is not from a worker request"
	}
}

outcome_of : EngineHost.ServiceOutcome -> WorkerRuntime.Outcome
outcome_of = |service| match service {
	Refused => Refused
	LocalRefused([1]) => TooDeep
	LocalRefused([2]) => NanKeys
	LocalRefused([3]) => Lost(ResourceLimit)
	Answered({ tag: 7, payload: [], handles: [] }) => Timeout
	Answered({ tag: 12, payload: [], handles: [] }) => Refused
	Answered({ tag: 11, payload: [253], handles: [] }) => NotGranted
	Answered({ tag: 11, payload: [kind], handles: [] }) => Lost(work_fault(kind))
	Answered({ tag: 10, payload, handles }) => {
		complete = FileInternal.decode_worker_answer(payload, handles) ?? crash "contract: malformed worker answer"
		Reply(complete)
	}
	_ => crash "contract: Worker.result was given a result that is not from a worker request"
}

## Queue one update with the host. A refusal is a contract violation.
emitted! : Str, List(U8) => {}
emitted! = |name, bytes| match StreamHost.emit!(bytes) {
	[] => {}
	[145, a, b, c, d] => {
		bound = a.to_u64() + b.to_u64().shl_wrap(8) + c.to_u64().shl_wrap(16) + d.to_u64().shl_wrap(24)
		crash "contract: streaming task \"${name}\" sent an update of ${bytes.len().to_str()} bytes, past the bound of ${bound.to_str()} bytes"
	}
	[144] => crash "internal: streaming task \"${name}\" emitted from a job that is not a stream's"
	[254] => crash "contract: streaming task \"${name}\" emitted outside a worker task"
	_ => crash "internal: streaming task \"${name}\" got an unknown answer from the host"
}

## A plain task cannot be called as a preparation.
not_prepared : List(U8), List(WorkerRuntime.Handle) => WorkerRuntime.Prepared
not_prepared = |_, _| crash "internal: a task that is not a preparation was prepared"

request_payload : WorkerRuntime.RequestProps -> List(U8)
request_payload = |props| {
	{ task, input, handles, timeout_ms, on_cancel, prepared, memory_expect_mib, memory_limit_mib, .. } = props
	var $bytes = put_u32(put_u32(put_str([], task), input.len().to_u32_wrap()).concat(input), handles.len().to_u32_wrap())
	for held in handles {
		$bytes = $bytes.concat(held.record)
	}
	cancel : U8
	cancel = match on_cancel {
		Stop => 1
		Finish => 2
	}
	next = put_u32($bytes, timeout_ms.min(600000)).append(cancel)
	with_prep = match prepared {
		Unprepared => next.append(0)
		Prepared({ name, input_len, input_handles }) => {
			if input_len > input.len() or input_handles > handles.len() {
				crash "contract: worker task ${Str.inspect(task)} says its preparation exceeds the request"
			}
			put_u32(put_u32(put_str(next.append(1), name), input_len.to_u32_wrap()), input_handles.to_u32_wrap())
		}
	}
	put_u32(put_u32(with_prep, memory_expect_mib), memory_limit_mib)
}

put_u32 : List(U8), U32 -> List(U8)
put_u32 = ServiceWire.put_u32

put_u64 : List(U8), U64 -> List(U8)
put_u64 = ServiceWire.put_u64

put_str : List(U8), Str -> List(U8)
put_str = ServiceWire.put_str

read_text : List(U8), U64 -> Try((Str, U64), [TruncatedPayload, TruncatedName, InvalidNameUtf8])
read_text = |bytes, at| match bytes.drop_first(at) {
	[a, b, c, d, .. as rest] => {
		count = a.to_u64() + b.to_u64().shl_wrap(8) + c.to_u64().shl_wrap(16) + d.to_u64().shl_wrap(24)
		if count > rest.len() {
			return Err(TruncatedName)
		}
		name = Str.from_utf8(rest.take_first(count)) ? |_| InvalidNameUtf8
		Ok((name, at + 4 + count))
	}
	_ => Err(TruncatedPayload)
}

get_str : List(U8), U64, Str -> (Str, U64)
get_str = |bytes, at, at_name| read_text(bytes, at) ?? crash "contract: malformed ${at_name}"

owned_bytes : List(U8) -> List(U8)
owned_bytes = |out| match out {
	[] => []
	[first, .. as rest] => List.with_capacity(out.len()).append(first).concat(rest)
}

work_fault : U8 -> WorkerRuntime.WorkFault
work_fault = |class| match class {
	1 => Contract
	2 => ResourceLimit
	3 => OutOfMemory
	4 => AppCrash
	5 => ExpectFailed
	6 => Unavailable
	7 => Executor
	8 => Internal
	16 => Interrupted
	24 => HandleUnavailable
	25 => ExclusiveInPreparation
	_ => crash "contract: effect result tag 11 carries unknown fault class ${class.to_str()}"
}

## A request writes each handle's request record in order, whatever its
## kind: a file's range, and nothing for a kind without one. An answer
## gives the page every handle in order, a file's snapshot skipped.
expect {
	file = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	probe = EngineHost.handle_from_box(Box.box(0x2020001.U64))
	range = ServiceWire.put_u64(ServiceWire.put_u64([], 4), 3)
	payload = request_payload({ task: "a", input: [], handles: [{ handle: file, record: range }, { handle: probe, record: [] }], timeout_ms: 0, on_dispose: Stop, on_cancel: Stop, prepared: Unprepared, memory_expect_mib: 0, memory_limit_mib: 0, refusal: None })
	carried = payload.drop_first(9).take_first(4 + 16)
	snapshot = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64(ServiceWire.put_u32([], 2), 10), "a.bin"), "")
	reply = outcome_of(Answered({ tag: 10, payload: snapshot.concat([7]), handles: [file, probe] }))
	kinds = match reply {
		Reply({ output, handles }) => (output, handles.len())
		_ => ([], 0)
	}
	carried == ServiceWire.put_u32([], 2).concat(range) and kinds == ([7], 2)
}

## A request whose handle could not go answers its fault, and nothing moved.
expect {
	lost = |class| outcome_of(Answered({ tag: 11, payload: [class], handles: [] }))
	lost(24) == Lost(HandleUnavailable) and lost(25) == Lost(ExclusiveInPreparation)
}

## The worker catalogue lists its names in order, and a duplicate name or a
## 65th registration is the contract error that names the task.
expect {
	reg = |name| WorkerRuntime.registration(name, |b, _| b)
	var $many = []
	var $i = 0.U64
	while $i < 65 {
		$many = $many.append(reg("p${$i.to_str()}"))
		$i = $i + 1
	}
	actual = [
		Str.inspect(WorkerRuntime.catalogue([reg("a"), reg("b")])),
		Str.inspect(WorkerRuntime.catalogue([reg("a"), reg("b"), reg("a")]).map_err(WorkerRuntime.format_catalogue_error)),
		Str.inspect(WorkerRuntime.catalogue($many.take_first(64)).is_ok()),
		Str.inspect(WorkerRuntime.catalogue($many).map_err(WorkerRuntime.format_catalogue_error)),
	]
	expected = [
		"Ok([\"a\", \"b\"])",
		"Err(\"contract: worker task \\\"a\\\" is registered twice in with_workers\")",
		"True",
		"Err(\"contract: with_workers registers more than 64 worker tasks (task \\\"p64\\\" is over the bound)\")",
	]
	actual == expected
}

## Worker request payloads append little-endian memory_expect and memory_limit
## in MiB after the preparation block.
expect {
	payload = request_payload({
		task: "a",
		input: [9],
		handles: [],
		timeout_ms: 0,
		on_dispose: Stop,
		on_cancel: Stop,
		prepared: Unprepared,
		memory_expect_mib: 64,
		memory_limit_mib: 256,
		refusal: None,
	})
	tail = payload.drop_first(payload.len() - 8)
	tail == [64, 0, 0, 0, 0, 1, 0, 0]
}

## The dedicated worker refusal answer tag (12) decodes to Refused.
expect {
	outcome_of(Answered({ tag: WorkerRuntime.refused_answer, payload: [], handles: [] })) == Refused
		and outcome_of(Refused) == Refused
		and outcome_of(Answered({ tag: 7, payload: [], handles: [] })) == Timeout
		and outcome_of(Answered({ tag: 11, payload: [253], handles: [] })) == NotGranted
		and outcome_of(Answered({ tag: 11, payload: [3], handles: [] })) == Lost(OutOfMemory)
		and outcome_of(Answered({ tag: 11, payload: [4], handles: [] })) == Lost(AppCrash)
		and outcome_of(Answered({ tag: 11, payload: [8], handles: [] })) == Lost(Internal)
		and outcome_of(Answered({ tag: 11, payload: [16], handles: [] })) == Lost(Interrupted)
}
