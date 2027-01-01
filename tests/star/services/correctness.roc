app [target] {
	engine: "https://github.com/lukewilliamboswell/roc-signals/releases/download/0.12.0-rc1/engine-owLCHocYdfCxmR9gPQ1CovP1yASHdcndf9YXpCXxHzC.tar.zst",
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import engine.Engine
import engine.EngineHost
import engine.WireCodec
import pf.Boot
import pf.FileInternal
import pf.FileWire
import pf.HandleWire
import pf.Program
import pf.ServiceWire
import pf.Wire
import pf.Worker
import pf.WorkerRuntime
import star.Fuzz
import star.Star

target = Star.suite([
	Fuzz.target_with({
		name: "boot-facts",
		generator: boot_cases,
		test: |case| check(boot_facts(case), "Boot facts or their wire validation changed"),
		show: Str.inspect,
		examples: [Fuzz.example({ name: "signed-facts-and-truncated-frame", revision: "1", make: || boot_example })],
	}),
	Fuzz.target_with({
		name: "wire-strings",
		generator: wire_cases,
		test: |case| check(wire_strings(case), "A length-prefixed string decoded incorrectly"),
		show: Str.inspect,
		examples: [Fuzz.example({ name: "unicode-at-offset", revision: "1", make: || wire_example })],
	}),
	Fuzz.target_with({
		name: "http-answers",
		generator: http_cases,
		test: |case| check(http_answers(case), "An HTTP answer did not match its frame"),
		show: Str.inspect,
		examples: [Fuzz.example({ name: "repeated-headers-and-truncated-head", revision: "1", make: || http_example })],
	}),
	Fuzz.target_with({
		name: "worker-outcomes",
		generator: Fuzz.bytes,
		test: |bytes| check(worker_outcomes(bytes), "A worker outcome collided with a different answer"),
		show: Str.inspect,
		examples: [Fuzz.example({ name: "binary-reply", revision: "1", make: || [0.U8, 0, 255] })],
	}),
	Fuzz.target_with({
		name: "worker-messages",
		generator: message_cases,
		test: |case| check(worker_messages(case), "A worker message lost data or reordered handles"),
		show: Str.inspect,
		examples: [Fuzz.example({ name: "three-ranges", revision: "1", make: || message_example })],
	}),
	Fuzz.target_with({
		name: "kept-inputs",
		generator: message_cases,
		test: |case| check(kept_input(case), "A preparation gets another input from a kept one than from the value"),
		show: Str.inspect,
		examples: [Fuzz.example({ name: "text-and-labels", revision: "1", make: || message_example })],
	}),
	Fuzz.target_with({
		name: "worker-handles",
		generator: Fuzz.list(Fuzz.u8_in(0, 1), 66),
		test: |kinds| check(worker_handles(kinds), "A worker message changed a handle, its kind or its place, or took too many"),
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "as-many-as-fit", revision: "1", make: || List.repeat(1.U8, 64) }),
			Fuzz.example({ name: "one-too-many", revision: "1", make: || List.repeat(0.U8, 33).concat(List.repeat(1, 32)) }),
		],
	}),
	Fuzz.target_with({
		name: "worker-catalogue",
		generator: catalogue_cases,
		test: |case| check(worker_catalogue(case), "The worker catalogue accepted or rejected the wrong name"),
		show: Str.inspect,
		examples: [Fuzz.example({ name: "prepared-task-past-limit", revision: "1", make: || catalogue_example })],
	}),
	Fuzz.target_with({
		name: "worker-memory-limits",
		generator: Fuzz.u32,
		test: |mib| check(worker_memory_limit(mib), "A memory limit was accepted or refused wrongly, or its request carries another"),
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "zero", revision: "1", make: || 0.U32 }),
			Fuzz.example({ name: "largest", revision: "1", make: || 1_048_576 }),
			Fuzz.example({ name: "one-too-many", revision: "1", make: || 1_048_577 }),
		],
	}),
	Fuzz.target_with({
		name: "stream-outcomes",
		generator: Fuzz.bytes,
		test: |bytes| check(stream_outcomes(bytes), "A streaming worker update or end frame was misclassified"),
		show: Str.inspect,
		examples: [Fuzz.example({ name: "binary-update", revision: "1", make: || [7.U8, 8, 0] })],
	}),
])

check : Bool, Str -> Fuzz.Outcome
check = |ok, failure| if (ok) Fuzz.keep else crash failure

text_pairs : Fuzz.Generator(List((Str, Str)))
text_pairs = Fuzz.list(Fuzz.map2(Fuzz.str, Fuzz.str, |key, value| (key, value)), 24)

BootCase : { text : Str, now : I64, seed_high : U64, seed_low : U64, local : List((Str, Str)), session : List((Str, Str)), env_values : List(Str), mask : U8, arbitrary : List(U8) }

boot_cases : Fuzz.Generator(BootCase)
boot_cases = { text: Fuzz.str, now: Fuzz.i64, seed_high: Fuzz.u64, seed_low: Fuzz.u64, local: text_pairs, session: text_pairs, env_values: Fuzz.list(Fuzz.str, 62), mask: Fuzz.u8, arbitrary: Fuzz.bytes }.Fuzz

boot_facts : BootCase -> Bool
boot_facts = |{ text, now, seed_high, seed_low, local, session, env_values, mask, arbitrary }| {
	queries = ["(prefers-color-scheme: dark)", "(prefers-reduced-motion: reduce)"]
	flag = |bit| mask.bitwise_and(bit) != 0
	env = [("APP_FLAG", ""), ("app_flag", "enabled")]
		.concat(env_values.map_with_index(|value, index| ("APP_ITEM_${index.to_str()}", value)).keep_if(|(_, value)| value.count_utf8_bytes() <= 32_768))
	zone = Boot.zone_from({ name: "Test/Shifted", from_ms: -60_000, until_ms: 60_000, offsets: [{ from_ms: -60_000, minutes: -300 }, { from_ms: 0, minutes: -240 }] }) ?? crash "The test zone must be valid"
	facts : Boot.Facts
	facts = {
		url: text,
		now_ms: now,
		seed: seed_high.to_u128().shl_wrap(64) + seed_low.to_u128(),
		storage: if (flag(1)) local else [],
		storage_available: flag(1),
		session: if (flag(2)) session else [],
		session_available: flag(2),
		env,
		online: flag(4),
		visible: flag(8),
		media: [(queries.get(0) ?? "", flag(16)), (queries.get(1) ?? "", flag(32))],
		languages: if (flag(64)) ["en-AU", "ja-JP"] else ["es"],
		zone,
	}
	valid = Boot.write_environment(facts)
	# Fuzz both arbitrary frames and the tail of a well-framed sample so that
	# some malformed inputs reach the final sections.
	decoded = Boot.read_environment(valid, queries)
	# Drop empty section 12 (9 bytes) and empty section 16 (13 bytes) to place invalid UTF-8 in section 12.
	part = Boot.write_environment({ ..facts, env: [] }).drop_last(22)
	invalid_env_body = ServiceWire.put_u32(ServiceWire.put_str([1, 0, 0, 0], "APP_FLAG"), 1).append(255)
	invalid_env = ServiceWire.put_u32(part.append(12), invalid_env_body.len().to_u32_wrap()).concat(invalid_env_body)
	decoded == Ok(facts)
		and decoded.map_ok(|boot| env.all(|(name, value)| Boot.boot_env(boot, name) == Ok(value)) and Boot.boot_env(boot, "App_Flag") == Err(Missing)) == Ok(True)
		and Boot.read_environment(invalid_env, queries) == Err(SectionError({ tag: 12, name: "env", reason: Body(InvalidUtf8) }))
		and defined_boot_result(arbitrary, queries)
		and defined_boot_result(valid.drop_last(1).concat(arbitrary), queries)
		and Boot.read_environment(valid.drop_last(1), queries).is_err()
}

defined_boot_result : List(U8), List(Str) -> Bool
defined_boot_result = |bytes, queries| match Boot.read_environment(bytes, queries) {
	Ok(facts) => Boot.read_environment(Boot.write_environment(facts), queries) == Ok(facts)
	Err(TrailingBytes) => True
	Err(SectionError(detail)) => detail.tag > 0 and !detail.name.is_empty()
}

WireCase : { prefix : List(U8), text : Str, after : List(U8), offset : U64 }

wire_cases : Fuzz.Generator(WireCase)
wire_cases = { prefix: Fuzz.bytes, text: Fuzz.str, after: Fuzz.bytes, offset: Fuzz.u64 }.Fuzz

wire_strings : WireCase -> Bool
wire_strings = |{ prefix, text, after, offset }| {
	at = prefix.len()
	full = ServiceWire.put_str(prefix, text)
	malformed = ServiceWire.put_u32(prefix, 1).append(255)
	truncated = if text.is_empty() {
		Err(ShortOperand)
	} else {
		Err(ShortText)
	}
	ServiceWire.get_str(full.concat(after), at) == Ok((text, at + 4 + text.count_utf8_bytes()))
		and ServiceWire.get_str(full.drop_last(1), at) == truncated
		and ServiceWire.get_str(malformed.concat(after), at) == Err(InvalidUtf8)
		and ServiceWire.get_str([], offset) == Err(ShortOperand)
}

HttpCase : { status : U16, headers : List((Str, Str)), body : Str, payload : List(U8) }

http_cases : Fuzz.Generator(HttpCase)
http_cases = { status: Fuzz.u16, headers: text_pairs, body: Fuzz.str, payload: Fuzz.bytes }.Fuzz

http_answers : HttpCase -> Bool
http_answers = |{ status, headers, body, payload }| {
	first = [status.to_u8_wrap(), status.shr_zf_wrap(8).to_u8_wrap()]
	head = headers.fold(ServiceWire.put_u32(first, headers.len().to_u32_wrap()), |bytes, (name, value)| ServiceWire.put_str(ServiceWire.put_str(bytes, name), value))
	complete = head.concat(body.to_utf8())
	answer = |answered, bytes| ServiceWire.http_answer(Answered({ tag: answered, payload: bytes, handles: [] }))
	ServiceWire.response_head(complete) == Ok({ status, headers, end: head.len() })
		and answer(1, complete) == Ok({ status, headers, body })
		and answer(2, body.to_utf8()) == Err(Network(body))
		and answer(7, []) == Err(Timeout)
		and ServiceWire.http_answer(Refused) == Err(Refused)
		and (
			match ServiceWire.response_head(payload) {
				Ok(parsed) => parsed.end <= payload.len()
				Err(ShortStatus) => payload.len() < 2
				Err(Wire(_)) => payload.len() >= 2
			}
		)
}

## Observe worker outcomes through a real effect result turn. Comparing
## each expected result detects changes to the frame tags and fault codes.
worker_outcomes : List(U8) -> Bool
worker_outcomes = |bytes| {
	faults : List(WorkerRuntime.WorkFault)
	faults = [Contract, ResourceLimit, OutOfMemory, AppCrash, ExpectFailed, Unavailable, Executor, Internal]
	cases = faults.map_with_index(|fault, index| (11.U8, [(index + 1).to_u8_wrap()], Lost(fault)))
		.concat([
			(11, [16], Lost(Interrupted)),
			(11, [24], Lost(HandleUnavailable)),
			(11, [25], Lost(ExclusiveInPreparation)),
			(11, [253], NotGranted),
		])
	reply = ServiceWire.put_u32([], 0).concat(bytes)
	(cases.concat([(7, [], Timeout), (12, [], Refused), (10, reply, Reply({ output: bytes, handles: [] }))])).all(
		|(tag, body, expected)| worker_answer(tag, body) == Str.inspect(expected),
	)
}

worker_answer : U8, List(U8) -> Str
worker_answer = |tag, body| {
	request = WorkerRuntime.request({ task: "suite/worker", input: [], handles: [], timeout_ms: 0, memory_expect_mib: 0, memory_limit_mib: 0, on_dispose: Stop, on_cancel: Stop, prepared: Unprepared, refusal: None })
	driver = EngineHost.driver(EngineHost.program_raw({ max_inflight: 32 }, |_| outcome_text(request)))
	(before, _, _) = (driver.init)([])
	answer = ServiceWire.put_u32([32, 1, tag, 0, 0, 0, 0, 0], body.len().to_u32_wrap()).concat(body)
	(_, commands, _) = (driver.answer)(before, [], [], 1, answer, [])
	text = ServiceWire.get_str(commands, 6) ?? crash "The worker reaction produced no text"
	text.0
}

## Whether the engine answers a request itself, before the host sees it.
is_refused : Engine.Request -> Bool
is_refused = |request| {
	driver = EngineHost.driver(EngineHost.program_raw({ max_inflight: 32 }, |_| outcome_text(request)))
	(_, commands, _) = (driver.init)([])
	Str.from_utf8_lossy(commands).contains("Lost(ResourceLimit)")
}

outcome_text : Engine.Request -> Engine.Elem(Engine.Root)
outcome_text = |request| Engine.state(
	"waiting",
	|status| Engine.element(
		"main",
		[],
		[
			Engine.text_s(status.signal()),
			Engine.watch_latest(
				Engine.const({}),
				|_| [EngineHost.make_ask(request, |raw| Ok(Str.inspect(WorkerRuntime.outcome(raw))))],
				status.on_result(|_, _, result| result ?? crash "A worker outcome did not reach the reaction"),
			),
		],
	),
)

MessageCase : { note : Str, labels : List(Str), wanted : U8 }

message_cases : Fuzz.Generator(MessageCase)
message_cases = { note: Fuzz.str, labels: Fuzz.list(Fuzz.str, 12), wanted: Fuzz.u8 }.Fuzz

Message : { note : Str, files : List(FileInternal.File) }

worker_messages : MessageCase -> Bool
worker_messages = |{ note, labels, wanted }| {
	# Include two files even with empty entropy, so attachment order and
	# wrong-kind rejection are always exercised.
	files = labels.concat(["first.bin", "second.txt"]).map_with_index(
		|name, index| {
			handle = EngineHost.handle_from_box(Box.box(0x1010001 + index))
			file = FileInternal.blob_snapshot(handle, { name, mime: "", size: 20 + index })
			file.slice({ start: index, len: 7 }) ?? crash "The test file range must be valid"
		},
	)
	value = { note, files }
	sent = FileWire.encode_with_handles("suite/message", value, AsGiven) ?? crash "A small worker message could not be encoded"
	expected = files.map(FileInternal.file_parts)
	handles = sent.handles.map(|held| held.handle)
	attachments = HandleWire.on_page(handles)
	back : Try(Message, Wire.Error)
	back = FileWire.decode_with_held(sent.bytes, attachments)
	wrong_kind = if (wanted == FileInternal.kind) 2 else wanted
	back == Ok(value)
		and handles == files.map(FileInternal.blob_handle)
		and sent.handles.map(|held| held.record) == expected.map(|item| ServiceWire.put_u64(ServiceWire.put_u64([], item.start), item.len))
		and attachments.all(
			|attachment| match HandleWire.take(attachment, wrong_kind) {
				Err(WrongKind) => True
				Ok(_) => False
			},
		)
}

## A handle of a kind that moves, as a platform module would write one.
Moving :: { handle : EngineHost.HostHandle }.{
	is_eq : _

	encoder_for : encoding -> (Moving, state -> Try(state, err))
		where [encoding.encode_handle : encoding, { attachment : HandleWire.Attachment, metadata : List(WireCodec.Field) }, state -> Try(state, err)]
	encoder_for = |encoding| {
		Encoding : encoding
		|value, state| Encoding.encode_handle(encoding, { attachment: HandleWire.attach(value.handle, []), metadata: [] }, state)
	}

	parser_for : encoding -> (state -> Try({ value : Moving, rest : state }, err))
		where [encoding.parse_handle : encoding, { fields : List(WireCodec.FieldKind), state : state } -> Try({ value : { attachment : HandleWire.Attachment, metadata : List(WireCodec.Field) }, rest : state }, err), encoding.invalid_value : encoding, state -> err]
	parser_for = |encoding| {
		Encoding : encoding
		|state| {
			{ value: { attachment, metadata: _ }, rest } = Encoding.parse_handle(encoding, { fields: [], state })?
			taken = HandleWire.take(attachment, 2) ? |_| Encoding.invalid_value(encoding, rest)
			Ok({ value: Moving.({ handle: taken.handle }), rest })
		}
	}
}

Carried : [OneFile(FileInternal.File), OneMoving(Moving)]

## A message keeps a mix of files and moving handles in order, each of its
## kind. One with more than 64 is refused before it is sent.
worker_handles : List(U8) -> Bool
worker_handles = |drawn| {
	# Saved structured inputs can bypass the generator's range.
	kinds = drawn.map(|kind| kind.min(1))
	token = |kind, index| EngineHost.handle_from_box(Box.box(0x1000001 + kind * 0x10000 + index))
	value : List(Carried)
	value = kinds.map_with_index(
		|kind, index| if kind == 0 {
			OneFile(FileInternal.blob_snapshot(token(1, index), { name: "a", mime: "", size: 9 }))
		} else {
			OneMoving(Moving.({ handle: token(2, index) }))
		},
	)
	sent = FileWire.encode_with_handles("suite/handles", value, AsGiven) ?? crash "A small worker message could not be encoded"
	back : Try(List(Carried), Wire.Error)
	back = FileWire.decode_with_held(sent.bytes, HandleWire.on_page(sent.handles.map(|held| held.handle)))
	moving_alone = FileWire.encode_with_handles("suite/handles", [Moving.({ handle: token(2, 0) })], AsGiven) ?? crash "A small worker message could not be encoded"
	files_only : Try(List(FileInternal.File), Wire.Error)
	files_only = FileWire.decode_with_held(moving_alone.bytes, HandleWire.on_page(moving_alone.handles.map(|held| held.handle)))
	request = WorkerRuntime.request({ task: "suite/worker", input: sent.bytes, handles: sent.handles, timeout_ms: 0, memory_expect_mib: 0, memory_limit_mib: 0, on_dispose: Stop, on_cancel: Stop, prepared: Unprepared, refusal: None })
	back == Ok(value)
		and sent.handles.map(|held| HandleWire.kind(held.handle)) == kinds.map(|kind| kind + 1)
		and sent.handles.map(|held| held.record.len()) == kinds.map(|kind| if (kind == 0) 16 else 0)
		and files_only.is_err()
		and is_refused(request) == (kinds.len() > WorkerRuntime.message_handle_limit)
}

notes : Worker.Preparation(MessageCase, MessageCase, Worker.Never)
notes = Worker.preparation({ name: "suite/notes", prepare!: |case| Ok(case) })

read_note = notes.task({ name: "suite/notes/read", run!: |case, at| Ok(case.labels.get(at) ?? case.note) })

## The host hands a preparation the bytes that the page sent, whichever request had
## them, in the order that a lookup needs.
kept_input : MessageCase -> Bool
kept_input = |case| {
	sent = |request| {
		driver = EngineHost.driver(EngineHost.program_raw({ max_inflight: 32 }, |_| outcome_text(request)))
		(_, commands, _) = (driver.init)([])
		commands
	}
	{ bytes: encoded, .. } = FileWire.encode_with_handles("suite/notes", case, ForLookup) ?? crash "A small input could not be encoded"
	framed = |bytes| ServiceWire.put_u32([], bytes.len().to_u32_wrap()).concat(bytes)
	carries = |commands, part| {
		starts : List(U64)
		starts = (0.U64).until(commands.len()).collect()
		starts.any(|at| commands.sublist({ start: at, len: part.len() }) == part)
	}
	# The input of the question's own task follows the preparation's.
	req = read_note.request({ init: case, input: 0.U64 })
	carries(sent(req), framed(encoded.concat(WireCodec.encode(0.U64))))
		and read_note.ask({ init: case, input: 0.U64 }).sent() == req
}

## A request carries the memory expectation and limit after its preparation block,
## and validates worker memory limits cleanly.
worker_memory_limit : U32 -> Bool
worker_memory_limit = |mib| {
	carries = |expect_mib, limit_mib| {
		request = WorkerRuntime.request({ task: "suite/memory", input: [], handles: [], timeout_ms: 123_456, memory_expect_mib: expect_mib, memory_limit_mib: limit_mib, on_dispose: Stop, on_cancel: Finish, prepared: Unprepared, refusal: None })
		driver = EngineHost.driver(EngineHost.program_raw({ max_inflight: 32 }, |_| outcome_text(request)))
		(_, commands, _) = (driver.init)([])
		tail = ServiceWire.put_u32(ServiceWire.put_u32(ServiceWire.put_u32([], 123_456).concat([2, 0]), expect_mib), limit_mib)
		starts : List(U64)
		starts = (0.U64).until(commands.len()).collect()
		starts.any(|at| commands.sublist({ start: at, len: tail.len() }) == tail)
	}
	accepted = Program.validate_worker_budget(Mib(mib))
	Program.validate_worker_budget(Auto) == Ok(0)
		and carries(0, 0)
		and if (mib >= 1 and mib <= 1_048_576) accepted == Ok(mib) and carries(mib, mib) else accepted.is_err()
}

## Streaming outcomes classify update frames vs final worker answers, and service
## registration checks require the leading keep byte on streaming kinds.
stream_outcomes : List(U8) -> Bool
stream_outcomes = |bytes| {
	stream_text = |req| {
		driver = EngineHost.driver(
			EngineHost.program_raw(
				{ max_inflight: 32 },
				|_| Engine.state(
					"waiting",
					|status| Engine.element(
						"main",
						[],
						[
							Engine.text_s(status.signal()),
							Engine.watch_latest(
								Engine.const({}),
								|_| [EngineHost.make_ask(req, |raw| Ok(Str.inspect(WorkerRuntime.stream_outcome(raw))))],
								status.on_result(|_, _, result| result ?? crash "A stream outcome did not reach the reaction"),
							),
						],
					),
				),
			),
		)
		(before, _, _) = (driver.init)([])
		(before, driver)
	}
	req = WorkerRuntime.stream_request({ task: "suite/stream", input: [], handles: [], timeout_ms: 0, memory_expect_mib: 0, memory_limit_mib: 0, on_dispose: Stop, on_cancel: Stop, prepared: Unprepared, refusal: None }, All)
	(s0, driver) = stream_text(req)
	upd = ServiceWire.put_u32([32, 1, WorkerRuntime.update_answer.to_u8_wrap(), 0, 0, 0, 0, 0], bytes.len().to_u32_wrap()).concat(bytes)
	(_, cmds_u, _) = (driver.answer)(s0, [], [], 1, upd, [])
	reply = ServiceWire.put_u32([], 0).concat(bytes)
	(_, cmds_e, _) = (driver.answer)(s0, [], [], 1, ServiceWire.put_u32([32, 1, 10, 0, 0, 0, 0, 0], reply.len().to_u32_wrap()).concat(reply), [])
	(ServiceWire.get_str(cmds_u, 6).map_ok(|pair| pair.0) == Ok(Str.inspect(Update(bytes))))
		and (ServiceWire.get_str(cmds_e, 6).map_ok(|pair| pair.0) == Ok(Str.inspect(End(Reply({ output: bytes, handles: [] })))))
		and WorkerRuntime.check(["suite/stream"], WorkerRuntime.stream_kind, [0].concat(ServiceWire.put_str([], "suite/stream"))) == Ok({})
		and WorkerRuntime.check(["suite/stream"], WorkerRuntime.stream_kind, [1].concat(ServiceWire.put_str([], "suite/other"))) == Err(UnregisteredTask("suite/other"))
}

CatalogueCase : { size : U64, duplicate : U64, prefix : Str, mode : U8 }

catalogue_cases : Fuzz.Generator(CatalogueCase)
catalogue_cases = { size: Fuzz.u64_in(0, 80), duplicate: Fuzz.u64_in(0, 80), prefix: Fuzz.str, mode: Fuzz.u8_in(0, 3) }.Fuzz

worker_catalogue : CatalogueCase -> Bool
worker_catalogue = |{ size: requested_size, duplicate, prefix, mode }| {
	# Saved structured inputs can bypass the generator's range.
	size = requested_size.min(80)
	name : U64 -> Str
	name = |index| "${prefix}/task/${index.to_str()}"
	names = (0.U64).until(size).map(|index| name(if (mode != 0 and index == duplicate) 0 else index)).collect()
	registration = |label| WorkerRuntime.registration(label, |bytes, _| bytes)
	registrations = if mode >= 2 and !names.is_empty() {
		# Prepared tasks count in the same ordering and share the namespace.
		first = names.first() ?? crash "A nonempty catalogue must have a first name"
		[WorkerRuntime.registration_prepared(first, names.drop_first(1), |_, _| crash "Listing registrations must never prepare a job")]
	} else {
		names.map(registration)
	}
	expected = if mode != 0 and duplicate > 0 and duplicate < size.min(64) {
		Err(DuplicateTask(name(0)))
	} else if size > 64 {
		Err(TooManyTasks(name(if (mode != 0 and duplicate == 64) 0 else 64)))
	} else {
		Ok(names)
	}
	WorkerRuntime.catalogue(registrations) == expected
}

boot_example : BootCase
boot_example = { text: "/é", now: -1, seed_high: 9, seed_low: 7, local: [("a", "")], session: [("β", "1")], env_values: ["on", "ä"], mask: 95, arbitrary: [1, 255] }

wire_example : WireCase
wire_example = { prefix: [4, 1], text: "β", after: [7], offset: U64.highest }

http_example : HttpCase
http_example = { status: 204, headers: [("X-Item", ""), ("X-Item", "β")], body: "sample", payload: [200, 0, 1, 0, 0, 0, 255] }

message_example : MessageCase
message_example = { note: "worker", labels: ["λ"], wanted: 2 }

catalogue_example : CatalogueCase
catalogue_example = { size: 65, duplicate: 64, prefix: "overflow", mode: 2 }

expect boot_facts(boot_example)
expect wire_strings(wire_example)
expect wire_strings({ prefix: [], text: "", after: [], offset: 0 })
expect http_answers(http_example)
expect worker_outcomes([0, 0, 255])
expect worker_messages(message_example)
expect kept_input(message_example)
expect [0, 1, 1_048_576, 1_048_577, U32.highest].all(worker_memory_limit)
expect worker_handles(List.repeat(0.U8, 33).append(65))
expect stream_outcomes([7.U8, 8, 0])
expect worker_catalogue({ size: 64, duplicate: 0, prefix: "plain", mode: 0 })
expect worker_catalogue(catalogue_example)
expect worker_catalogue({ size: 65, duplicate: 63, prefix: "duplicate", mode: 3 })
expect worker_catalogue({ ..catalogue_example, size: 1099511627841 })

## A message takes 64 handles.
expect {
	ask = |count| WorkerRuntime.request({ task: "a", input: [], handles: List.repeat({ handle: EngineHost.handle_from_box(Box.box(0x1010001.U64)), record: [] }, count), timeout_ms: 0, memory_expect_mib: 0, memory_limit_mib: 0, on_dispose: Stop, on_cancel: Stop, prepared: Unprepared, refusal: None })
	is_refused(ask(65)) and !is_refused(ask(64))
}
