import engine.EngineHost
import WorkerRuntime
import FileInternal
import ServiceWire
import engine.Engine exposing [Elem, In, Signal]
import FileWire as Wire
import engine.WireCodec

## Background Roc tasks, streaming tasks, and prepared stateful workers.
##
## **When to use:** Offload CPU-heavy work, file streaming, subprocesses (`Cmd`),
## TCP/TLS I/O (`Tcp`) or SQL (`Sqlite`) off the UI thread.
## **Where to start:** Add `Grants.workers` to `grants`, declare a task with
## `Worker.task` or `Worker.stream`, register it via `Program.with_workers`, and
## bind it to UI state with `Worker.resource`.
##
## A [Task] is a name and a function `run!` from an input to a `Try` of an
## output and the task's own error, made with `task` from a props record.
## The app lists each task's `registration` in `Program.with_workers`, and
## an effect site asks for a job with `request`; the answer comes back as an
## ordinary result, read with `result`. `resource` wraps both in a resource that
## follows the answers for an input, for the common case of showing a value
## computed from other values.
##
## `run!` may be a plain calculation (`run!: |text| Ok(count_words(text))`)
## or it may call the platform's hosted effects on the files its input
## holds: read them (`file.read!`, `file.contents!`) and write new files
## (`Files.build!`, from the platform's `Files` module), which its answer
## may hold. A job's files carry its effects, which the platform hands them
## when the job starts. A writable snapshot arrives as a read-only file.
## Keep its save target on the page and save the job's output from a
## result turn. A task, but not a preparation, may also wait on the outside
## world: sleep (`System.sleep!`), talk over a connection (`Tcp`) or
## run another program (`Cmd`). A job reports nothing until it
## answers, unless it is a streaming task's (below).
##
## The page and each worker run the same compiled module, so both know the
## types of every task: inputs, outputs and errors cross as `Advanced.Wire`
## payloads the compiler derives, and an app writes no codec. A type crosses
## if it is `Advanced.Wire.Sendable`: numbers, `Bool`, `Str`, lists, sets,
## dictionaries, records, tuples, tag unions, files (as handles, never their
## bytes), and nominal types that declare `parser_for : _` and `encoder_for : _`.
## Functions, states and signals do not, and using one is a compile error at
## the task's declaration. Send bulk bytes as `Advanced.Wire.Bytes`, which
## crosses as one block. A task that cannot fail names its error [Never].
##
## One execution of a task is a job, and a job runs in an instance that
## shares nothing with the page but the input it is sent, possibly one that
## ran other jobs before. A job is stopped when its site is disposed (unless
## the task says `on_dispose: Keep`), when a `watch_latest` or `resource` site moves
## on to a newer input, or when its timeout expires: a job still waiting
## for a worker is dropped, and a running one is stopped promptly at an
## arbitrary point in the job with no cooperation API to write. On Windows
## ARM64 the host does not interrupt a job by the clock unless the app's
## environment sets `ROC_WINDOWS_ARM64_PREEMPT=1`: a job looping
## without allocating, waiting or calling an effect is stopped only when it
## next does one, and holds its worker thread until then (see
## "Stopping a job that never yields" in the architecture guide). No code of
## the job runs afterwards (Roc has no finalizers to skip), and the files it
## was building are discarded. A task that says `on_cancel: Finish` instead
## lets a cancelled job complete at background priority and drops its answer,
## though under memory pressure a cancelled `Finish` job is abandoned rather
## than re-queued.
##
## Under memory pressure the host may stop a running or paused job and
## re-execute it from the start (keeping its input). Only the last run's
## answer and files are seen. Time spent waiting and in earlier runs counts
## against `timeout`, so a job that would have finished without a restart can
## answer `Timeout`. A job that has called an effect that waits on the outside
## world is never re-executed, because it may already have acted there: if
## the host must stop it for memory, it answers `Lost(Interrupted)`, and the
## host stops jobs that can run again first. While a job waits it holds no
## worker thread and no admission slot, only the memory it has used (tens of
## KiB for a small job), and up to 10,000 jobs may wait at once. A job is
## never stopped for memory while it waits. `Files.build!` in a job that holds
## all the handles it may, with some it dropped still closing, waits for one
## to close, and is such a wait.
## A crash in a job is `Lost(AppCrash)`; exceeding
## `memory_limit`, or the OS refusing memory, is `Lost(OutOfMemory)`.
## A stopped or failed job loses the files it was building. SQLite
## interrupts a running statement on stop or timeout. Database changes
## already committed persist, even if the job never delivers its answer.
##
## A [StreamTask], made with `stream`, is a task whose `run!` answers a
## builtin `Stream` of updates instead of one output. Its job pulls the
## stream one item at a time and sends each update to the page as it comes;
## the page sees every update as its own turn, in order, and then the end.
## `run!` answering `Err` means the stream never started (`NotStarted`); an
## item that is `Err` ends it part way (`Failed`), after the updates before
## it. Updates are bytes only: an update that holds a file is a contract
## error in the job. Each open stream holds one slot of the engine's
## in-flight bound until it ends. The host buffers a few updates (eight, or
## 4 MiB) the page has not read; past that the job waits in its next
## update, holding no worker thread or admission slot, unless the task
## keeps only the `Latest` update, in which case it never waits and a page
## that falls behind skips to the newest. Disposing the site stops the job,
## as for any task, and drops what it buffered. `stream_resource` shows a
## stream: the newest update, how many came, and how it ended. Write
## `Stream.map` with a lambda (`.map(|line| parse(line))`): it takes an
## effectful function, and a named pure one is a type error.
##
## A [Preparation] is an optional shared step, from an input to a state that
## several of its tasks read; a worker may keep that state between jobs,
## which changes how long an answer takes and never what it is.
Worker := [].{

	## Why a job has no output: the task answered with its own `error`
	## (`Failed`), its timeout expired and it was stopped (`Timeout`), the
	## in-flight bound turned the request away (`Refused`), its input or its
	## answer nested containers deeper than a payload may hold, 128 levels of
	## lists, sets, dictionaries, records, tuples, tags with a payload and
	## files (`TooDeep`: nothing was sent, or nothing answered, and the
	## worker and its prepared state are kept), its input or its answer
	## held a dictionary with more than one NaN key, which a payload cannot
	## tell apart (`NanKeys`, likewise), its answer held more than
	## 64 files (`TooManyFiles`: nothing was answered, the worker is kept, and
	## the files stay the job's), or the worker could not run
	## it or failed running it (`Lost`, with the fault class; the diagnostic
	## goes to the page's console). `Lost(ResourceLimit)` includes a request
	## or a job that exceeded a file attachment limit. A crash in a job is `Lost`, never
	## `Failed`: `Failed` is only what `run!` chose to answer.
	Error(error) : [Failed(error), NotGranted, Timeout, Refused, TooDeep, NanKeys, TooManyFiles, Lost(WorkerRuntime.WorkFault)]

	## The error of a task that cannot fail: a type with no values.
	## `Worker.Task(Str, U64, Worker.Never)` declares a task that always
	## answers `Ok`, and a `match` on its `result` needs no `Failed` arm.
	## (The empty union `[]` says the same, but `Wire` derives no codec for
	## it, so a task's error is never `[]`.)
	# TODO: remove handwritten codecs once upstream `Wire` (roc-signals) /
	# compiler derivation supports the empty union `[]` directly.
	Never := [].{

		## Equal, vacuously: there are no values to compare.
		is_eq : _

		## Never called: there is no value to encode.
		encoder_for : WireCodec.Format -> (Never, WireCodec.Enc(scope) -> Try(WireCodec.Enc(scope), []))
		encoder_for = |_| |_, _| crash "internal: a Never value was encoded, and Never has no values"

		## Any bytes are not a `Never`: there is no value to decode.
		parser_for : WireCodec.Format -> (WireCodec.State(scope) -> Try({ value : Never, rest : WireCodec.State(scope) }, WireCodec.Error))
		parser_for = |format| |state| Err(WireCodec.Format.invalid_value(format, state))
	}

	## What `task` is told about a task.
	##
	## - `name`: namespaced and unversioned (`"example.org/search/filter"`).
	##   Every instance runs the same module, so a name means one function,
	##   and two tasks with one name are a contract error.
	## - `run!`: what a job does with its input. It answers `Ok(output)`, or
	##   `Err(error)` for a failure the app expects (input that does not
	##   parse, a file the host can no longer read, a builder over its
	##   bound). A pure calculation is written as a lambda,
	##   `run!: |text| Ok(count_words(text))`.
	## - `timeout`: `Ms(ms)` stops a job that has not answered `ms`
	##   milliseconds after it was requested and answers `Timeout`; the time a
	##   request waits for a free worker counts, and the platform caps it at
	##   ten minutes. `Unlimited`, the default, lets a job run until it
	##   answers or its site stops it. `Ms(0)` is a contract error; use
	##   `Unlimited` explicitly for no timeout.
	## - `on_dispose`: what disposing the site that asked for a job does to
	##   it: `Stop` it (the default), or `Keep` it running and deliver its
	##   answer to the nearest surviving ancestor, for a job whose work must
	##   not be lost when a panel closes.
	## - `on_cancel`: what a running job whose request is cancelled (its site
	##   disposed, or a `watch_latest` or `resource` site moving on) does: `Stop`, the
	##   default, stops the job promptly at an arbitrary point; `Finish` lets the
	##   job complete at background priority and drops its answer (under memory
	##   pressure, a cancelled `Finish` job is abandoned rather than re-queued).
	##   A timeout always stops the job, a finishing one included, and a
	##   finishing job of a task with no timeout is stopped ten minutes after it
	##   was asked for.
	## - `memory_expect`: the reservation the scheduler makes before starting a
	##   job (`Auto` learns from earlier jobs of the task; `Mib(n)` reserves `n`
	##   MiB). Never fails a job. `Mib(0)` and values above 1,048,576 (1 TiB) are
	##   contract errors.
	## - `memory_limit`: enforced hard ceiling on the job's Roc heap plus host
	##   bytes held for it (builders, input, output). Exceeding it stops the job
	##   with `Lost(OutOfMemory)`. `Unlimited`, the default, leaves the job
	##   bounded by the pool budget (and OS memory when running alone). `Mib(0)`,
	##   values above 1,048,576 (1 TiB), and a limit below `memory_expect` are
	##   contract errors.
	TaskProps(input, output, error) := {
		name : Str,
		run! : input => Try(output, error),
		timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited,
		on_dispose : [Stop, Keep] ?? Stop,
		on_cancel : [Stop, Finish] ?? Stop,
		memory_expect : [Auto, Mib(U32)] ?? Auto,
		memory_limit : [Unlimited, Mib(U32)] ?? Unlimited,
	}

	## A worker task from `input` to `output` that may fail with `error`.
	## Make one with `task`, register it once with `registration`, and use
	## the same value wherever the app asks for a job, so a request can only
	## name a task with the right types.
	Task(input, output, error) :: {
		name : Str,
		timeout_ms : U32,
		on_dispose : [Stop, Keep],
		on_cancel : [Stop, Finish],
		memory_expect_mib : U32,
		memory_limit_mib : U32,
		send : (input -> Try({ bytes : List(U8), handles : List(WorkerRuntime.Held) }, [TooDeep, NanKeys])),
		receive : (List(U8), List(WorkerRuntime.Handle) -> Answer(output, error)),
		entry! : (List(U8), List(WorkerRuntime.Handle) => List(U8)),
	}.{

		## The task's entry for `Program.with_workers`. Register each task
		## once, in the `Program` the app binds as `main`: a name registered
		## twice is a contract error when the app mounts, and a request for a
		## task that is not registered is a contract error naming it and the
		## site.
		registration : Task(input, output, error) -> WorkerRuntime.Registration
		registration = |t| WorkerRuntime.registration(t.name, t.entry!)

		## Ask for a job and carry this task's output reader with its input.
		ask : Task(input, output, error), input -> Engine.Ask(output, Error(error))
		ask = |t, input| EngineHost.make_ask(t.request(input), |raw| t.result(raw))

		## The task's name, as the props record gave it: what a request
		## carries, what the monitor and a spec's `expect-pending-work` name
		## the task's jobs by, and what a stand-in dispatches on.
		name : Task(input, output, error) -> Str
		name = |t| t.name

		## The raw request of a job on `input`, for the asker protocol and pure
		## tests. Use `ask` in a typed plan. The input is encoded when the request is
		## issued, and later changes to the state it came from do not reach
		## the job. The files it holds travel as handles. An input nested past
		## the payload bound is not sent: the request is refused, and its result
		## is `TooDeep`; one with two NaN keys in a dictionary likewise, and its
		## result is `NanKeys`.
		request : Task(input, output, error), input -> Engine.Request
		request = |t, input| match (t.send)(input) {
			Ok({ bytes, handles }) => WorkerRuntime.request({ task: t.name, input: bytes, handles, timeout_ms: t.timeout_ms, on_dispose: t.on_dispose, on_cancel: t.on_cancel, prepared: Unprepared, memory_expect_mib: t.memory_expect_mib, memory_limit_mib: t.memory_limit_mib, refusal: None })
			Err(why) => WorkerRuntime.request({ task: t.name, input: [], handles: [], timeout_ms: t.timeout_ms, on_dispose: t.on_dispose, on_cancel: t.on_cancel, prepared: Unprepared, memory_expect_mib: t.memory_expect_mib, memory_limit_mib: t.memory_limit_mib, refusal: refusal_of(why) })
		}

		## Read a raw result through the task's declared protocol: the
		## task's output, whose files are now handles the page holds, or why
		## there is none (see [Error]). A result that is not from a worker
		## request is a contract error.
		result : Task(input, output, error), Engine.Result -> Try(output, Error(error))
		result = |t, res| answered(res, t.receive)
	}

	## The task a props record describes:
	## `Worker.task({ name: "example.org/words/count", run!: |text| Ok(count_words(text)) })`.
	## A job runs `run!` on the input it is sent and answers with what it
	## returns. The input, the output and the error must be `Wire.Sendable`;
	## a file in any of them crosses as a handle. Names share the
	## catalogue's namespace with preparations and their tasks.
	task : TaskProps(input, output, error) -> Task(input, output, error)
		where [input.Wire.Sendable, output.Wire.Sendable, error.Wire.Sendable]
	task = |props| {
		{ name, run!, timeout, on_dispose, on_cancel, memory_expect, memory_limit } = props
		(memory_expect_mib, memory_limit_mib) = checked_memory_mib(memory_expect, memory_limit)
		{
			name,
			timeout_ms: timeout_ms_of(timeout),
			on_dispose,
			on_cancel,
			memory_expect_mib,
			memory_limit_mib,
			send: |input| sent(name, input),
			receive: |bytes, handles| received(name, bytes, handles),
			entry!: |bytes, handles| answer_of(name, run!(held_input(name, bytes, handles))),
		}
	}

	## `resource(task, input, body)` follows the task's answers as `input`
	## changes. It gives `body` a signal holding the task's answer for the
	## current input, an `Engine.Remote(output, Worker.Error(error))`.
	##
	## The job for the first input starts at mount. When `input` changes to an
	## unequal value, the job for the old one is stopped and one for the new
	## value starts, in the same turn, so no answer for an old input is ever
	## shown and the app keeps no request serial. Meanwhile the layer is
	## `Pending` and keeps the previous answer. An equal input asks nothing,
	## so a job that failed (`Refused`, say) is asked for again only when the
	## input changes. Disposing the site stops its job. Readers of the layer do
	## no work while it is unchanged.
	##
	## `task` is a [Task] or a preparation's [PreparedTask]: anything with
	## `request` and `result`.
	resource : work, Signal(ctx, input), (Signal(In(ctx, Engine.Remote(output, Error(error))), Engine.Remote(output, Error(error))) -> Elem(In(ctx, Engine.Remote(output, Error(error))))) -> Elem(ctx)
		where [work.request : work, input -> Engine.Request, work.result : work, Engine.Result -> Try(output, Error(error)), input.is_eq : input, input -> Bool, output.is_eq : output, output -> Bool, error.is_eq : error, error -> Bool]
	resource = |work, input, body| Engine.resource(input, EngineHost.follow(work), body)

	## Like `resource`, for an input that is sometimes not a question: `Run(i)`
	## asks for a job on `i`, and `Skip` stops any job and clears the answer
	## (an empty search box, a form that is not valid yet).
	resource_when : work, Signal(ctx, [Run(input), Skip]), (Signal(In(ctx, Engine.Remote(output, Error(error))), Engine.Remote(output, Error(error))) -> Elem(In(ctx, Engine.Remote(output, Error(error))))) -> Elem(ctx)
		where [work.request : work, input -> Engine.Request, work.result : work, Engine.Result -> Try(output, Error(error)), input.is_eq : input, input -> Bool, output.is_eq : output, output -> Bool, error.is_eq : error, error -> Bool]
	resource_when = |work, input, body| Engine.resource(input, EngineHost.follow_when(work), body)

	## `gather(task, inputs, body)` asks the task one job per input (the
	## shards, ranges or batches of one question, which the pool spreads
	## over its workers) and gives `body` an `Engine.Gathered` layer: each
	## job's state as it settles, and the whole list in input order once
	## every job has answered. A new list of inputs stops the old
	## question's jobs, as `resource` does; with `on_cancel: Finish` a worker
	## keeps its prepared state. Each job takes a slot of the in-flight
	## bound, so split a question into no more parts than it allows; the
	## pool queues the jobs beyond `maxWorkers` by itself.
	gather : work, Signal(ctx, List(input)), (Signal(In(ctx, Engine.Gathered(output, Error(error))), Engine.Gathered(output, Error(error))) -> Elem(In(ctx, Engine.Gathered(output, Error(error))))) -> Elem(ctx)
		where [work.request : work, input -> Engine.Request, work.result : work, Engine.Result -> Try(output, Error(error)), input.is_eq : input, input -> Bool, output.is_eq : output, output -> Bool, error.is_eq : error, error -> Bool]
	gather = |work, inputs, body| Engine.gather(|input| EngineHost.make_ask(work.request(input), |raw| work.result(raw)), inputs, body)

	## A snapshot of the worker pool's memory budget and job counts.
	##
	## - `budget`, `reserved` and `committed` are in bytes, so small jobs do
	##   not read as zero. `reserved` is the sum of holds across admitted jobs
	##   (`committed <= reserved` always).
	## - Every job the host knows is counted exactly once: `running` (admitted
	##   and on a worker thread now), `waiting_cpu` (queued for a slot, or
	##   admitted and paused for a time slice), `waiting_memory` (queued for
	##   memory, or admitted and parked at the memory gate), or `waiting_io`
	##   (waiting on the outside world, or woken and awaiting a slot; such a
	##   job holds no worker thread).
	## - `low_memory` reflects the OS low-memory resource notification.
	Capacity : {
		budget : U64,
		reserved : U64,
		committed : U64,
		running : U32,
		waiting_cpu : U32,
		waiting_memory : U32,
		low_memory : Bool,
		waiting_io : U32,
	}

	## Subscribe to worker pool [Capacity] snapshots. Delivers once immediately,
	## then on change at most four times a second until the site is disposed.
	##
	## Like other subscriptions, this takes one slot of the engine's
	## `max_inflight` bound (32 by default; see `Engine.program_boot`), and
	## answers `Refused` if the bound is already full.
	## Uses service kind 23 (`WorkerRuntime.capacity_kind`).
	capacity : {} -> Engine.Ask(Capacity, [Refused])
	capacity = |_| EngineHost.service_ask(
		{
			kind: WorkerRuntime.capacity_kind,
			payload: [],
			handles: [],
			policy: { dispose: Cancel, supersede: Cancel, keep_current: Forbid, delivery: Subscription, exclusive: 0 },
			local_refusal: None,
		},
		read_capacity_outcome,
	)

	## How a resource that follows a task stands, in one match: no job asked
	## for yet (`Unasked`), a job `Working`, its answer, or why there is
	## none: the task's own error (`Failed`) beside the platform's.
	# Tracking upstream roc-signals support for per-job Waiting([Cpu, Memory]) /
	# Running states in resources: https://github.com/lukewilliamboswell/roc-signals/issues/327
	Status(output, error) : [Unasked, Working, Answered(output), Failed(error), NotGranted, Timeout, Refused, TooDeep, NanKeys, TooManyFiles, Lost(WorkerRuntime.WorkFault)]

	## A worker resource's value as a [Status], so a view matches one flat union
	## instead of `Failed(Failed(problem))`. While a newer job is `Working`,
	## `remote.answered()` still gives the previous answer.
	status : Engine.Remote(output, Error(error)) -> Status(output, error)
	status = |remote| match (remote.request, remote.answer) {
		(Pending, _) => Working
		(Idle, Answered(output)) => Answered(output)
		(Idle, Failed(Failed(error))) => Failed(error)
		(Idle, Failed(NotGranted)) => NotGranted
		(Idle, Failed(Timeout)) => Timeout
		(Idle, Failed(Refused)) => Refused
		(Idle, Failed(TooDeep)) => TooDeep
		(Idle, Failed(NanKeys)) => NanKeys
		(Idle, Failed(TooManyFiles)) => TooManyFiles
		(Idle, Failed(Lost(fault))) => Lost(fault)
		(Idle, Unanswered) => Unasked
	}

	# -- Streaming tasks ------------------------------------------------------

	## What `stream` is told about a streaming task: as [TaskProps], but
	## `run!` answers a builtin `Stream` of updates instead of one output,
	## and `keep` says what the host buffers while the page has not read.
	##
	## - `run!`: `Ok(stream)` once the stream has started, or `Err(error)`
	##   when it never did (the page sees `NotStarted(error)`). An item of
	##   the stream that is `Err(error)` is a failure part way: the stream
	##   ends there (`Failed(error)`), after the updates before it. One error
	##   type serves both, so `.map(|line| parse(line))` needs no second
	##   wrapping. Write `Stream.map` with a lambda, not a named pure
	##   function: `Stream.map` takes an effectful function.
	## - `keep`: `All` (the default) delivers every update in order; while
	##   the page has not read eight of them (or 4 MiB), the job waits in
	##   its next update, holding no worker thread. `Latest` keeps only the
	##   newest update the page has not been handed: the job never waits,
	##   and a page that falls behind skips to the newest.
	## - `timeout`, `memory_expect` and `memory_limit` as for a task.
	##   `Unlimited`, the default, is the usual timeout for a stream.
	StreamProps(input, update, error) := {
		name : Str,
		run! : input => Try(Stream(Try(update, error)), error),
		keep : [All, Latest] ?? All,
		timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited,
		memory_expect : [Auto, Mib(U32)] ?? Auto,
		memory_limit : [Unlimited, Mib(U32)] ?? Unlimited,
	}

	## One frame of a stream as its site reads it: an update, or the end
	## of a stream that ran out.
	Frame(update) : [Update(update), Ended]

	## Why a stream has no more updates, apart from running out:
	## `NotStarted(error)` when `run!` answered `Err(error)`, so no update
	## came; `Failed(error)` when an item of the stream was `Err(error)`,
	## after the updates before it; or one of the platform's reasons, as for
	## a task ([Error]). `TooDeep` and `NanKeys` also end a stream whose
	## update could not be sent.
	StreamError(error) : [NotStarted(error), Failed(error), NotGranted, Timeout, Refused, TooDeep, NanKeys, TooManyFiles, Lost(WorkerRuntime.WorkFault)]

	## A streaming task from `input` to updates of type `update`, failing
	## with `error`. Make one with `stream`, register it once with
	## `registration` (in `Program.with_workers`, beside tasks), and show it
	## with `stream_resource`.
	StreamTask(input, update, error) :: {
		name : Str,
		keep : [All, Latest],
		timeout_ms : U32,
		memory_expect_mib : U32,
		memory_limit_mib : U32,
		send : (input -> Try({ bytes : List(U8), handles : List(WorkerRuntime.Held) }, [TooDeep, NanKeys])),
		receive_update : (List(U8) -> update),
		receive : (List(U8), List(WorkerRuntime.Handle) -> StreamAnswer(error)),
		entry! : (List(U8), List(WorkerRuntime.Handle) => List(U8)),
	}.{

		## The task's entry for `Program.with_workers`.
		registration : StreamTask(input, update, error) -> WorkerRuntime.Registration
		registration = |t| WorkerRuntime.registration(t.name, t.entry!)

		## The task's name, as the props record gave it.
		name : StreamTask(input, update, error) -> Str
		name = |t| t.name

		## Ask for a stream on `input`. Every frame reaches the site's
		## reaction, one turn each: each update in order, then the end.
		## Disposing the site stops the job.
		ask : StreamTask(input, update, error), input -> Engine.Ask(Frame(update), StreamError(error))
		ask = |t, input| EngineHost.make_ask(t.request(input), |raw| t.result(raw))

		## The raw request of a stream on `input`, for the asker protocol and
		## pure tests: a subscription that holds one slot of the engine's
		## in-flight bound until the stream ends or its site is disposed.
		request : StreamTask(input, update, error), input -> Engine.Request
		request = |t, input| {
			props = |bytes, handles, refusal| { task: t.name, input: bytes, handles, timeout_ms: t.timeout_ms, on_dispose: Stop, on_cancel: Stop, prepared: Unprepared, memory_expect_mib: t.memory_expect_mib, memory_limit_mib: t.memory_limit_mib, refusal }
			match (t.send)(input) {
				Ok({ bytes, handles }) => WorkerRuntime.stream_request(props(bytes, handles, None), t.keep)
				Err(why) => WorkerRuntime.stream_request(props([], [], refusal_of(why)), t.keep)
			}
		}

		## Read one frame of a stream through the task's declared protocol.
		result : StreamTask(input, update, error), Engine.Result -> Try(Frame(update), StreamError(error))
		result = |t, res| frame_of(WorkerRuntime.stream_outcome(res), t.receive_update, t.receive)
	}

	## The streaming task a props record describes:
	##
	## ```roc
	## ticks = Worker.stream({
	## 	name: "example.org/clock/ticks",
	## 	run!: |count| {
	## 		ticking = Stream.custom(0.U64, Ok(count), |n| if (n >= count) Err(NoMore) else Ok((Ok(n), n + 1)))
	## 		# A lambda, not a named function: `map` takes an effectful one.
	## 		Ok(ticking.map(|tick| labelled(tick)))
	## 	},
	## })
	## ```
	##
	## A job runs `run!` on its input and then pulls the stream it answers
	## one item at a time, inside the job, sending each update to the page
	## as it comes. The stream running out ends the job. The input, the
	## updates and the error must be `Wire.Sendable`; an update carries no
	## files (one that holds a file is a contract error in the job).
	stream : StreamProps(input, update, error) -> StreamTask(input, update, error)
		where [input.Wire.Sendable, update.Wire.Sendable, error.Wire.Sendable]
	stream = |props| {
		{ name, run!, keep, timeout, memory_expect, memory_limit } = props
		(memory_expect_mib, memory_limit_mib) = checked_memory_mib(memory_expect, memory_limit)
		{
			name,
			keep,
			timeout_ms: timeout_ms_of(timeout),
			memory_expect_mib,
			memory_limit_mib,
			send: |input| sent(name, input),
			receive_update: |bytes| received_update(name, bytes),
			receive: |bytes, handles| received_end(name, bytes, handles),
			entry!: |bytes, handles| streamed!(name, run!(held_input(name, bytes, handles))),
		}
	}

	## How a stream stands, for a view: the newest update the site saw
	## (`Err(NoUpdate)` before the first), how many it saw, and the
	## stream's `state`: `Unasked`, `Open` while it may send more,
	## `Ended` when it ran out, or why it stopped ([StreamError]). The
	## newest update stays after the stream ends or fails.
	Streaming(update, error) : {
		latest : Try(update, [NoUpdate]),
		updates : U64,
		state : [Unasked, Open, Ended, NotStarted(error), Failed(error), NotGranted, Timeout, Refused, TooDeep, NanKeys, TooManyFiles, Lost(WorkerRuntime.WorkFault)],
	}

	## `stream_resource(task, input, body)` follows a stream as `input`
	## changes: the streaming counterpart of `resource` and `status`. It
	## gives `body` a signal holding a [Streaming] record, updated one turn
	## per update.
	##
	## The stream for the first input starts at mount. When `input` changes
	## to an unequal value, the old stream's job is stopped and a stream for
	## the new value starts in the same turn, from no updates. Disposing the
	## site stops its job: that is the whole of unsubscribing.
	stream_resource : StreamTask(input, update, error), Signal(ctx, input), (Signal(In(ctx, Streaming(update, error)), Streaming(update, error)) -> Elem(In(ctx, Streaming(update, error)))) -> Elem(ctx)
		where [input.is_eq : input, input -> Bool, update.is_eq : update, update -> Bool, error.is_eq : error, error -> Bool]
	stream_resource = |streaming, input, body| Engine.resource(
		input,
		{
			init: not_streaming({}),
			pending: |_, _| opened({}),
			plan: |value| [streaming.ask(value)],
			resolve: |state, _, frame| followed(state, frame),
		},
		body,
	)

	## Like `stream_resource`, for an input that is sometimes not a
	## question: `Run(i)` starts a stream on `i`, and `Skip` stops any stream
	## and clears the record to `Unasked`.
	stream_resource_when : StreamTask(input, update, error), Signal(ctx, [Run(input), Skip]), (Signal(In(ctx, Streaming(update, error)), Streaming(update, error)) -> Elem(In(ctx, Streaming(update, error)))) -> Elem(ctx)
		where [input.is_eq : input, input -> Bool, update.is_eq : update, update -> Bool, error.is_eq : error, error -> Bool]
	stream_resource_when = |streaming, input, body| Engine.resource(
		input,
		{
			init: not_streaming({}),
			pending: |_, value| if (value == Skip) not_streaming({}) else opened({}),
			plan: |value| match value {
				Run(i) => [streaming.ask(i)]
				Skip => []
			},
			resolve: |state, _, frame| followed(state, frame),
		},
		body,
	)

	# -- Preparations ---------------------------------------------------------

	## What `preparation` is told about a preparation: its `name`, namespaced
	## like a task's, and `prepare!`, which turns its input into the state its
	## tasks read, or fails with `error`, the error its tasks share. It may
	## read the files its input holds, and its answer must be a function of
	## its input alone, as every job's is. The input must be
	## `Wire.Sendable`; the state need not be.
	PreparationProps(init, state, error) := {
		name : Str,
		prepare! : init => Try(state, error),
	}

	## A preparation: a possibly expensive step from an input of type `init`
	## (a parsed document, an index) to a `state` that several of its tasks
	## read. Make one with `preparation`, make its tasks with `task`, and
	## register it once with `registration`, listing its tasks' entries.
	##
	## Keeping the state is an optimisation the runtime may or may not
	## achieve: a worker that prepared an input may keep the state and run
	## later jobs over the same input from it, so they cost the task, not the
	## preparation. It shows in time and in the monitor, never in an answer:
	## a job's answer is exactly what preparing afresh and running the task
	## would give, and a task never changes the state. A preparation that
	## fails (`prepare!` answers `Err(error)`) answers each of its tasks'
	## jobs `Failed(error)`. The state never crosses to the page.
	Preparation(init, state, error) : WorkerPreparation(init, state, error)

	## The preparation a props record describes:
	## `Worker.preparation({ name: "example.org/notes/document", prepare!: |text| Ok(lines_of(text)) })`.
	##
	## Whether a worker holds the state for an input is decided by the
	## input's exact bytes and the handles and ranges of its files: a job
	## over an equal input in a worker that kept the state reuses it.
	## Comparing those bytes costs the page time proportional to the input
	## on each job, so a large input should be a `File` (or a slice of one),
	## whose identity is its handle and range, not its bytes, and which
	## `prepare!` reads with `contents!`.
	preparation : PreparationProps(init, state, error) -> Preparation(init, state, error)
		where [init.Wire.Sendable, error.Wire.Sendable]
	preparation = |props| {
		{ name, prepare! } = props
		{
			name,
			build!: |bytes, handles| prepare!(held_input(name, bytes, handles)),
			send: |init| sent(name, init),
			fail: |error| encoded_answer(name, error, 1),
		}
	}

	## What a preparation's `task` is told about a task: as [TaskProps],
	## with `run!` taking the preparation's state beside the job's own
	## input. `timeout`, `memory_expect` and `memory_limit` cover the whole job,
	## preparing included.
	PreparedTaskProps(state, input, output, error) := {
		name : Str,
		run! : (state, input => Try(output, error)),
		timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited,
		on_dispose : [Stop, Keep] ?? Stop,
		on_cancel : [Stop, Finish] ?? Stop,
		memory_expect : [Auto, Mib(U32)] ?? Auto,
		memory_limit : [Unlimited, Mib(U32)] ?? Unlimited,
	}

	## What a preparation's task is asked: the preparation's `init` and the
	## task's own `input`, for `request`, `resource` and `resource_when`.
	Question(init, input) : { init : init, input : input }

	## A preparation's task's entry for its preparation's `registration`,
	## from the task's `registration()`: the task's name and how it runs on
	## the typed state.
	PreparedTaskEntry(state) :: { name : Str, run! : (state, List(U8), List(WorkerRuntime.Handle) => List(U8)) }

	## A task of a preparation, from a `Question(init, input)` to `output`,
	## failing with the preparation's `error`. Use it as a [Task] is used:
	## `ask` in an effect site, or `Worker.resource` and
	## `Worker.resource_when`.
	PreparedTask(init, state, input, output, error) :: {
		name : Str,
		prep : Str,
		timeout_ms : U32,
		on_dispose : [Stop, Keep],
		on_cancel : [Stop, Finish],
		memory_expect_mib : U32,
		memory_limit_mib : U32,
		send_init : (init -> Try({ bytes : List(U8), handles : List(WorkerRuntime.Held) }, [TooDeep, NanKeys])),
		send_input : (input -> Try({ bytes : List(U8), handles : List(WorkerRuntime.Held) }, [TooDeep, NanKeys])),
		receive : (List(U8), List(WorkerRuntime.Handle) -> Answer(output, error)),
		entry : PreparedTaskEntry(state),
	}.{

		## The task's entry for its preparation's `registration`.
		registration : PreparedTask(init, state, input, output, error) -> PreparedTaskEntry(state)
		registration = |t| t.entry

		## The task's name, as `Task.name` gives a task's.
		name : PreparedTask(init, state, input, output, error) -> Str
		name = |t| t.name

		## Ask over a preparation with this task's own result reader retained.
		ask : PreparedTask(init, state, input, output, error), Question(init, input) -> Engine.Ask(output, Error(error))
		ask = |t, input| EngineHost.make_ask(t.request(input), |raw| t.result(raw))

		## The raw request to run the task on `input` over the preparation's
		## `init`, for the asker protocol and pure tests. Both are snapshots,
		## encoded when the request is made. Use `ask` in a typed plan. If
		## either is nested past the payload bound, nothing is sent and the
		## result is `TooDeep`; if either holds two NaN keys in a dictionary,
		## `NanKeys`.
		request : PreparedTask(init, state, input, output, error), Question(init, input) -> Engine.Request
		request = |t, { init, input }| match ((t.send_init)(init), (t.send_input)(input)) {
			(Ok(initialized), Ok(asked)) => {
				of = Prepared({ name: t.prep, input_len: initialized.bytes.len(), input_handles: initialized.handles.len() })
				WorkerRuntime.request({ task: t.name, input: initialized.bytes.concat(asked.bytes), handles: initialized.handles.concat(asked.handles), timeout_ms: t.timeout_ms, on_dispose: t.on_dispose, on_cancel: t.on_cancel, prepared: of, memory_expect_mib: t.memory_expect_mib, memory_limit_mib: t.memory_limit_mib, refusal: None })
			}
			(Err(why), _) | (_, Err(why)) => WorkerRuntime.request({ task: t.name, input: [], handles: [], timeout_ms: t.timeout_ms, on_dispose: t.on_dispose, on_cancel: t.on_cancel, prepared: Prepared({ name: t.prep, input_len: 0, input_handles: 0 }), memory_expect_mib: t.memory_expect_mib, memory_limit_mib: t.memory_limit_mib, refusal: refusal_of(why) })
		}

		## The answer to a `request`, as `Task.result`.
		result : PreparedTask(init, state, input, output, error), Engine.Result -> Try(output, Error(error))
		result = |t, res| answered(res, t.receive)
	}
}

## The public preparation aliases this opaque implementation. Its methods
## have a distinct lexical scope from Worker.task while retaining the same
## bytes, file readers and one captured preparation state.
WorkerPreparation(init, state, error) :: {
	name : Str,
	build! : (List(U8), List(WorkerRuntime.Handle) => Try(state, error)),
	send : (init -> Try({ bytes : List(U8), handles : List(WorkerRuntime.Held) }, [TooDeep, NanKeys])),
	fail : (error -> List(U8)),
}.{

	## The task a props record describes, over this preparation's state:
	## `document.task({ name, run!: |lines, input| Ok(search(lines, input)) })`
	## answers `run!(state, input)` from the state the preparation
	## built. The input and the output must be `Wire.Sendable`, and the
	## task shares the preparation's error type. Names share the
	## catalogue's namespace with every other task.
	task : Worker.Preparation(init, state, error), Worker.PreparedTaskProps(state, input, output, error) -> Worker.PreparedTask(init, state, input, output, error)
		where [input.Wire.Sendable, output.Wire.Sendable, error.Wire.Sendable]
	task = |p, props| {
		{ name, run!, timeout, on_dispose, on_cancel, memory_expect, memory_limit } = props
		(memory_expect_mib, memory_limit_mib) = checked_memory_mib(memory_expect, memory_limit)
		{
			name,
			prep: p.name,
			timeout_ms: timeout_ms_of(timeout),
			on_dispose,
			on_cancel,
			memory_expect_mib,
			memory_limit_mib,
			send_init: p.send,
			send_input: |input| sent(name, input),
			receive: |bytes, handles| received(name, bytes, handles),
			entry: {
				name,
				run!: |state, bytes, handles| answer_of(name, run!(state, held_input(name, bytes, handles))),
			},
		}
	}

	## The preparation's entry for `Program.with_workers`, with the
	## entries of the tasks that read its state
	## (`document.registration([summary.registration(), search.registration()])`).
	## It registers the preparation's name and each task's name; a name
	## registered twice is a contract error when the app mounts, and a job
	## of a task the preparation does not list is a contract error in the
	## worker.
	registration : Worker.Preparation(init, state, error), List(Worker.PreparedTaskEntry(state)) -> WorkerRuntime.Registration
	registration = |p, entries| {
		name = p.name
		build! = p.build!
		fail = p.fail
		WorkerRuntime.registration_prepared(
			name,
			entries.map(|e| e.name),
			|bytes, handles| {
				built = build!(bytes, handles)
				WorkerRuntime.kept(
					name,
					|asked, tbytes, thandles| match entries.find_first(|e| e.name == asked) {
						Ok(e) =>
							match built {
								Ok(state) => {
									run! = e.run!
									run!(state, tbytes, thandles)
								}
								Err(error) => fail(error)
							}
						Err(_) => crash "contract: worker task \"${asked}\" is not a task of the preparation \"${name}\""
					},
				)
			},
		)
	}
}

## A job's input, decoded with the files its worker's host minted handles
## for, in the request's order, which carry the job's effects. The page
## wrote it with the same compiled module, and the reader accepts every
## value the writer writes (`WireCodec.max_cbor_depth`), so a refusal is
## a platform bug, or a handwritten codec whose parser does not read what
## its encoder writes: the app's contract error.
held_input : Str, List(U8), List(WorkerRuntime.Handle) -> input where [input.Wire.Sendable]
held_input = |name, bytes, handles| match Wire.decode_with_held(bytes, handles) {
	Ok(input) => input
	Err(_) => crash "contract: worker task \"${name}\" was sent bytes that are not its input type"
}

## A job's answer as its entry returns it: the tokens of the files it
## holds, then its bytes and a byte that says whether it is `Ok` (0) or
## `Err` (1). An answer nested past the payload bound is the one byte `2`
## with no files (its files drop with the value), which the page reads as
## `TooDeep`; the worker and its prepared state are kept. One holding a
## dictionary with two NaN keys is the one byte `4`, read as `NanKeys`,
## likewise. An answer holding more files than an answer may is the one
## byte `3` with no files, read as `TooManyFiles`; its files stay the job's
## and drop with it.
answer_of : Str, Try(output, error) -> List(U8) where [output.Wire.Sendable, error.Wire.Sendable]
answer_of = |name, answer| match answer {
	Ok(value) => encoded_answer(name, value, 0)
	Err(error) => encoded_answer(name, error, 1)
}

## One side of an answer, with its flag byte.
encoded_answer : Str, value, U8 -> List(U8) where [value.Wire.Sendable]
encoded_answer = |name, value, flag| match Wire.encode_with_handles(name, value) {
	Ok({ handles, .. }) if handles.len() > WorkerRuntime.answer_file_limit => WorkerRuntime.task_answer(name, [3], [])
	Ok({ bytes, handles }) => WorkerRuntime.task_answer(name, bytes.append(flag), handles)
	Err(TooDeep) => WorkerRuntime.task_answer(name, [2], [])
	Err(NanKeys) => WorkerRuntime.task_answer(name, [4], [])
}

## How a streaming job ended, as the page reads its answer: it ran out
## (`Done`), an item was `Err(error)` (`Broke`), `run!` answered
## `Err(error)` (`NotStarted`), or its answer could not be sent.
StreamAnswer(error) : [Done, Broke(error), NotStarted(error), EndTooDeep, EndNanKeys, EndTooManyFiles]

## One frame of a stream, read with the task's own decoders.
frame_of : WorkerRuntime.StreamOutcome, (List(U8) -> update), (List(U8), List(WorkerRuntime.Handle) -> StreamAnswer(error)) -> Try(Worker.Frame(update), Worker.StreamError(error))
frame_of = |outcome, receive_update, receive| match outcome {
	Update(bytes) => Ok(Update(receive_update(bytes)))
	End(Reply({ output, handles })) =>
		match receive(output, WorkerRuntime.on_page(handles)) {
			Done => Ok(Ended)
			Broke(error) => Err(Failed(error))
			NotStarted(error) => Err(NotStarted(error))
			EndTooDeep => Err(TooDeep)
			EndNanKeys => Err(NanKeys)
			EndTooManyFiles => Err(TooManyFiles)
		}
	End(NotGranted) => Err(NotGranted)
	End(Timeout) => Err(Timeout)
	End(Refused) => Err(Refused)
	End(TooDeep) => Err(TooDeep)
	End(NanKeys) => Err(NanKeys)
	End(Lost(fault)) => Err(Lost(fault))
}

## A streaming job: pull the stream `run!` answered, sending each update,
## then answer how it ended. The answer is a task's (a flag byte after the
## error's bytes), with flag 5 for an item's error and an empty `Ok` for
## a stream that ran out.
streamed! : Str, Try(Stream(Try(update, error)), error) => List(U8) where [update.Wire.Sendable, error.Wire.Sendable]
streamed! = |name, started| match started {
	Err(error) => encoded_answer(name, error, 1)
	Ok(updates) =>
		match WorkerRuntime.pump!(name, updates, |update| sent_update(name, update)) {
			Ok({}) => WorkerRuntime.task_answer(name, [0], [])
			Err(Item(error)) => encoded_answer(name, error, 5)
			Err(Unsent(TooDeep)) => WorkerRuntime.task_answer(name, [2], [])
			Err(Unsent(NanKeys)) => WorkerRuntime.task_answer(name, [4], [])
		}
}

## A streaming job's answer as the page reads it.
received_end : Str, List(U8), List(WorkerRuntime.Handle) -> StreamAnswer(error) where [error.Wire.Sendable]
received_end = |name, bytes, handles| {
	body = bytes.drop_last(1)
	failed = |flag| match Wire.decode_with_held(body, handles) {
		Ok(error) => if (flag == 1) NotStarted(error) else Broke(error)
		Err(_) => crash "contract: streaming task \"${name}\" answered with bytes that are not its error type"
	}
	match bytes.last() {
		Ok(0) if body.is_empty() => Done
		Ok(1) => failed(1)
		Ok(5) => failed(5)
		Ok(2) if body.is_empty() => EndTooDeep
		Ok(3) if body.is_empty() => EndTooManyFiles
		Ok(4) if body.is_empty() => EndNanKeys
		_ => crash "contract: streaming task \"${name}\" answered without saying how it ended"
	}
}

## An update's bytes, or why it cannot be sent: nested past the payload
## bound, or holding two NaN keys in a dictionary. An update that holds a
## file is the app's contract error: updates carry bytes only.
sent_update : Str, update -> Try(List(U8), [TooDeep, NanKeys]) where [update.Wire.Sendable]
sent_update = |name, update| match Wire.encode_with_handles(name, update) {
	Ok({ bytes, handles: [] }) => Ok(bytes)
	Ok(_) => crash "contract: streaming task \"${name}\" sent an update holding a file; updates carry no files"
	Err(why) => Err(why)
}

## An update as the page reads it.
received_update : Str, List(U8) -> update where [update.Wire.Sendable]
received_update = |name, bytes| match Wire.decode_with_held(bytes, []) {
	Ok(update) => update
	Err(_) => crash "contract: streaming task \"${name}\" sent bytes that are not its update type"
}

## A stream's record before it is asked for, and when asked afresh.
not_streaming : {} -> Worker.Streaming(update, error)
not_streaming = |{}| { latest: Err(NoUpdate), updates: 0, state: Unasked }

opened : {} -> Worker.Streaming(update, error)
opened = |{}| { latest: Err(NoUpdate), updates: 0, state: Open }

## A stream's record after one more frame.
followed : Worker.Streaming(update, error), Try(Worker.Frame(update), Worker.StreamError(error)) -> Worker.Streaming(update, error)
followed = |state, frame| match frame {
	Ok(Update(update)) => { latest: Ok(update), updates: state.updates + 1, state: Open }
	Ok(Ended) => { ..state, state: Ended }
	Err(NotStarted(error)) => { ..state, state: NotStarted(error) }
	Err(Failed(error)) => { ..state, state: Failed(error) }
	Err(NotGranted) => { ..state, state: NotGranted }
	Err(Timeout) => { ..state, state: Timeout }
	Err(Refused) => { ..state, state: Refused }
	Err(TooDeep) => { ..state, state: TooDeep }
	Err(NanKeys) => { ..state, state: NanKeys }
	Err(TooManyFiles) => { ..state, state: TooManyFiles }
	Err(Lost(fault)) => { ..state, state: Lost(fault) }
}

## A job's answer as the page reads it: the task's output, its own error,
## or that its answer was nested past the payload bound, held two NaN keys
## in a dictionary or held more files than an answer may.
Answer(output, error) : [Value(output), TaskError(error), TooDeep, NanKeys, TooManyFiles]

## A job's answer as the page reads it, with the files the page now holds
## for it. The decode failures are platform bugs: both instances are one
## compiled module, and the reader accepts every value the writer writes
## (`WireCodec.max_cbor_depth`). The one exception is a handwritten codec
## whose parser does not read what its encoder writes, the app's contract
## error.
received : Str, List(U8), List(WorkerRuntime.Handle) -> Answer(output, error) where [output.Wire.Sendable, error.Wire.Sendable]
received = |name, bytes, handles| {
	body = bytes.drop_last(1)
	match bytes.last() {
		Ok(0) => match Wire.decode_with_held(body, handles) {
			Ok(value) => Value(value)
			Err(_) => crash "contract: worker task \"${name}\" answered with bytes that are not its output type"
		}
		Ok(1) => match Wire.decode_with_held(body, handles) {
			Ok(error) => TaskError(error)
			Err(_) => crash "contract: worker task \"${name}\" answered with bytes that are not its error type"
		}
		Ok(2) if body.is_empty() => TooDeep
		Ok(3) if body.is_empty() => TooManyFiles
		Ok(4) if body.is_empty() => NanKeys
		_ => crash "contract: worker task \"${name}\" answered without saying whether it succeeded"
	}
}

## A worker request's result as a task's: its answer, or why there is none.
answered : Engine.Result, (List(U8), List(WorkerRuntime.Handle) -> Answer(output, error)) -> Try(output, [Failed(error), NotGranted, Timeout, Refused, TooDeep, NanKeys, TooManyFiles, Lost(WorkerRuntime.WorkFault)])
answered = |res, receive| answer_from(WorkerRuntime.outcome(res), receive)

answer_from : WorkerRuntime.Outcome, (List(U8), List(WorkerRuntime.Handle) -> Answer(output, error)) -> Try(output, [Failed(error), NotGranted, Timeout, Refused, TooDeep, NanKeys, TooManyFiles, Lost(WorkerRuntime.WorkFault)])
answer_from = |outcome, receive| match outcome {
	Reply({ output, handles }) =>
		match receive(output, WorkerRuntime.on_page(handles)) {
			Value(value) => Ok(value)
			TaskError(error) => Err(Failed(error))
			TooDeep => Err(TooDeep)
			NanKeys => Err(NanKeys)
			TooManyFiles => Err(TooManyFiles)
		}
	NotGranted => Err(NotGranted)
	TooDeep => Err(TooDeep)
	NanKeys => Err(NanKeys)
	Lost(fault) => Err(Lost(fault))
	Timeout => Err(Timeout)
	Refused => Err(Refused)
}

## A request's payload and the files it refers to, or why it is not sent:
## `TooDeep` when the input is nested past the payload bound, `NanKeys` when
## a dictionary in it holds two NaN keys.
sent : Str, input -> Try({ bytes : List(U8), handles : List(WorkerRuntime.Held) }, [TooDeep, NanKeys]) where [input.Wire.Sendable]
sent = |name, input| Wire.encode_with_handles(name, input)

## Why a request's input is not sent, as the request's `refusal`.
refusal_of : [TooDeep, NanKeys] -> [None, TooDeep, NanKeys]
refusal_of = |why| match why {
	TooDeep => TooDeep
	NanKeys => NanKeys
}

## Convert a non-zero millisecond timeout (or `Unlimited`) to wire milliseconds.
timeout_ms_of : [Unlimited, Ms(Engine.Milliseconds)] -> U32
timeout_ms_of = |timeout| match timeout {
	Unlimited => 0
	Ms(ms) => ms.to_u32()
}

## Maximum declared memory in MiB (1 TiB).
max_memory_mib : U32
max_memory_mib = 1048576

MemoryBudgetError : [
	ZeroExpect,
	ExpectExceedsLimit(U32),
	ZeroLimit,
	LimitExceedsLimit(U32),
	LimitBelowExpect({ limit : U32, expected : U32 }),
]

format_memory_budget_error : MemoryBudgetError -> Str
format_memory_budget_error = |err| match err {
	ZeroExpect => "contract: memory_expect of Mib(0) would be read as Auto; write Auto instead"
	ExpectExceedsLimit(n) => "contract: memory_expect of Mib(${n.to_str()}) exceeds 1048576 MiB (1 TiB)"
	ZeroLimit => "contract: memory_limit of Mib(0) would be read as Unlimited; write Unlimited instead"
	LimitExceedsLimit(n) => "contract: memory_limit of Mib(${n.to_str()}) exceeds 1048576 MiB (1 TiB)"
	LimitBelowExpect({ limit, expected }) => "contract: memory_limit of Mib(${limit.to_str()}) cannot be below memory_expect of Mib(${expected.to_str()})"
}

## Validate and encode `memory_expect` and `memory_limit` to wire MiB (0 = Auto / Unlimited).
validate_memory_mib : [Auto, Mib(U32)], [Unlimited, Mib(U32)] -> Try((U32, U32), MemoryBudgetError)
validate_memory_mib = |expect_mem, limit_mem| {
	expect_mib = match expect_mem {
		Auto => 0
		Mib(0) => return Err(ZeroExpect)
		Mib(n) if n > max_memory_mib => return Err(ExpectExceedsLimit(n))
		Mib(n) => n
	}
	limit_mib = match limit_mem {
		Unlimited => 0
		Mib(0) => return Err(ZeroLimit)
		Mib(n) if n > max_memory_mib => return Err(LimitExceedsLimit(n))
		Mib(n) => n
	}
	if expect_mib > 0 and limit_mib > 0 and limit_mib < expect_mib {
		return Err(LimitBelowExpect({ limit: limit_mib, expected: expect_mib }))
	}
	Ok((expect_mib, limit_mib))
}

checked_memory_mib : [Auto, Mib(U32)], [Unlimited, Mib(U32)] -> (U32, U32)
checked_memory_mib = |expect_mem, limit_mem| match validate_memory_mib(expect_mem, limit_mem) {
	Ok(pair) => pair
	Err(err) => crash format_memory_budget_error(err)
}

read_capacity_outcome : EngineHost.ServiceOutcome -> Try(Worker.Capacity, [Refused])
read_capacity_outcome = |outcome| match outcome {
	Answered({ tag, payload, handles: [] }) if tag == WorkerRuntime.capacity_answer =>
		Ok(decode_capacity(payload) ?? crash "contract: worker capacity received a malformed result")
	Refused => Err(Refused)
	_ => crash "contract: worker capacity received an unrelated result"
}

CapacityDecodeError : [WrongLength(U64), ShortOperand, InvalidLowMemoryFlag(U8)]

decode_capacity : List(U8) -> Try(Worker.Capacity, CapacityDecodeError)
decode_capacity = |payload| {
	if payload.len() != 41 {
		return Err(WrongLength(payload.len()))
	}
	budget = ServiceWire.get_u64(payload, 0) ? |_| ShortOperand
	reserved = ServiceWire.get_u64(payload, 8) ? |_| ShortOperand
	committed = ServiceWire.get_u64(payload, 16) ? |_| ShortOperand
	running = ServiceWire.get_u32(payload, 24) ? |_| ShortOperand
	waiting_cpu = ServiceWire.get_u32(payload, 28) ? |_| ShortOperand
	waiting_memory = ServiceWire.get_u32(payload, 32) ? |_| ShortOperand
	flag = payload.get(36) ? |_| ShortOperand
	if flag > 1 {
		return Err(InvalidLowMemoryFlag(flag))
	}
	waiting_io = ServiceWire.get_u32(payload, 37) ? |_| ShortOperand
	Ok({ budget, reserved, committed, running, waiting_cpu, waiting_memory, low_memory: flag == 1, waiting_io })
}

## The two request forms expose the same engine request through ask and request.
expect {
	task : Worker.Task(U64, U64, Worker.Never)
	task = Worker.task({ name: "test/ask", run!: |n| Ok(n + 1) })
	preparation : Worker.Preparation(Str, U64, Worker.Never)
	preparation = Worker.preparation({ name: "test/prepare", prepare!: |text| Ok(text.count_utf8_bytes()) })
	prepared = preparation.task({ name: "test/prepare/add", run!: |length, n| Ok(length + n) })
	question = { init: "input", input: 7.U64 }
	{ task: task.ask(7).sent(), prepared: prepared.ask(question).sent() } == { task: task.request(7), prepared: prepared.request(question) }
}

Chain := [Link(Chain), End].{
	parser_for : _
	encoder_for : _
	is_eq : _
}

chain : U64 -> Chain
chain = |levels| {
	var $value = Chain.End
	for _ in (0.U64).until(levels) {
		$value = Chain.Link($value)
	}
	$value
}

## The task writer bounds depth and file attachments and rejects ambiguous NaN keys.
expect {
	deep : Try(Chain, Worker.Never)
	deep = Ok(chain(129))
	files : Try(List(FileInternal.File), Worker.Never)
	files = Ok((0.U64).until(65).fold([], |held, i| held.append(FileInternal.held_file(EngineHost.handle_from_box(Box.box(0x1010001 + i))))))
	keys : Try(Dict(F64, U8), Worker.Never)
	keys = Ok(Dict.empty().insert(F64.nan, 1).insert(F64.nan, 2))
	{ at_bound: sent("chain", chain(128)).is_ok(), past_bound: sent("chain", chain(129)).is_err(), deep: answer_of("chain", deep), many: answer_of("files", files), nan: answer_of("keys", keys) } == {
		at_bound: True,
		past_bound: True,
		deep: [0, 0, 0, 0, 2],
		many: [0, 0, 0, 0, 3],
		nan: [0, 0, 0, 0, 4],
	}
}

## A task that cannot fail matches its result without a Failed arm.
expect {
	receive : List(U8), List(WorkerRuntime.Handle) -> Answer(U64, Worker.Never)
	receive = |bytes, handles| received("test/double", bytes, handles)
	outcome = Reply({ output: WireCodec.encode(42.U64).append(0), handles: [] })
	shown = match answer_from(outcome, receive) {
		Ok(n) => n.to_str()
		Err(NotGranted) => "not granted"
		Err(Timeout) => "late"
		Err(Refused) => "refused"
		Err(TooDeep) => "too deep"
		Err(NanKeys) => "NaN keys"
		Err(TooManyFiles) => "too many files"
		Err(Lost(_)) => "lost"
	}
	shown == "42"
}

## Memory validation rejects Mib(0), values above 1 TiB, and limit below expect.
expect {
	valid = [
		validate_memory_mib(Auto, Unlimited),
		validate_memory_mib(Mib(1), Mib(1)),
		validate_memory_mib(Mib(64), Mib(256)),
		validate_memory_mib(Mib(1048576), Mib(1048576)),
		validate_memory_mib(Auto, Mib(128)),
		validate_memory_mib(Mib(128), Unlimited),
	]
	invalid = [
		validate_memory_mib(Mib(0), Unlimited).is_err(),
		validate_memory_mib(Auto, Mib(0)).is_err(),
		validate_memory_mib(Mib(1048577), Unlimited).is_err(),
		validate_memory_mib(Auto, Mib(1048577)).is_err(),
		validate_memory_mib(Mib(128), Mib(64)).is_err(),
	]
	valid == [Ok((0, 0)), Ok((1, 1)), Ok((64, 256)), Ok((1048576, 1048576)), Ok((0, 128)), Ok((128, 0))]
		and invalid == [True, True, True, True, True]
}

## Tasks and prepared tasks accept explicit memory_expect and memory_limit.
expect {
	task : Worker.Task(U64, U64, Worker.Never)
	task = Worker.task({ name: "test/mem", run!: |n| Ok(n), memory_expect: Mib(32), memory_limit: Mib(128) })
	preparation : Worker.Preparation(Str, U64, Worker.Never)
	preparation = Worker.preparation({ name: "test/mem/prep", prepare!: |text| Ok(text.count_utf8_bytes()) })
	prepared = preparation.task({ name: "test/mem/prep/run", run!: |len, n| Ok(len + n), memory_expect: Mib(16), memory_limit: Mib(64) })
	task.ask(1).sent() == task.request(1) and prepared.ask({ init: "x", input: 2 }).sent() == prepared.request({ init: "x", input: 2 })
}

## Worker.capacity decodes 41-byte snapshots, handles Refused, and rejects malformed bytes.
expect {
	payload = ServiceWire.put_u32(
		ServiceWire.put_u32(
			ServiceWire.put_u32(
				ServiceWire.put_u64(
					ServiceWire.put_u64(
						ServiceWire.put_u64([], 1073741824),
						134217728,
					),
					67108864,
				),
				3,
			),
			2,
		),
		1,
	)
		.append(1)
		.concat(ServiceWire.put_u32([], 5))
	ok = read_capacity_outcome(Answered({ tag: WorkerRuntime.capacity_answer, payload, handles: [] }))
	refused = read_capacity_outcome(Refused)
	short = decode_capacity(payload.drop_last(1)).is_err()
	bad_flag = decode_capacity(payload.take_first(36).append(2).concat(payload.drop_first(37))).is_err()
	ok == Ok({ budget: 1073741824, reserved: 134217728, committed: 67108864, running: 3, waiting_cpu: 2, waiting_memory: 1, low_memory: True, waiting_io: 5 })
		and refused == Err(Refused)
		and short
		and bad_flag
}

## WorkerRuntime.outcome maps Refused through answer_from to Err(Refused).
expect {
	receive : List(U8), List(WorkerRuntime.Handle) -> Answer(U64, Worker.Never)
	receive = |bytes, handles| received("test/refused", bytes, handles)
	answer_from(Refused, receive) == Err(Refused)
}

## The numbers below `n`, as a stream that never fails.
counting : U64 -> Stream(Try(U64, Worker.Never))
counting = |n| Stream.custom(0.U64, Ok(n), |at| if (at >= n) Err(NoMore) else Ok((Ok(at), at + 1)))

## A streaming request is the same through ask and request, and says what
## it keeps.
expect {
	all : Worker.StreamTask(U64, U64, Worker.Never)
	all = Worker.stream({ name: "test/count", run!: |n| Ok(counting(n)) })
	latest : Worker.StreamTask(U64, U64, Worker.Never)
	latest = Worker.stream({ name: "test/count", run!: |n| Ok(counting(n)), keep: Latest })
	all.ask(3).sent() == all.request(3) and all.request(3) != latest.request(3)
}

## Each frame reads as an update, or as how the stream ended.
expect {
	receive_update : List(U8) -> U64
	receive_update = |bytes| received_update("test/frames", bytes)
	receive : List(U8), List(WorkerRuntime.Handle) -> StreamAnswer(Str)
	receive = |bytes, handles| received_end("test/frames", bytes, handles)
	frame = |outcome| frame_of(outcome, receive_update, receive)
	frames = [
		frame(Update(WireCodec.encode(7.U64))),
		frame(End(Reply({ output: [0], handles: [] }))),
		frame(End(Reply({ output: WireCodec.encode("broke").append(5), handles: [] }))),
		frame(End(Reply({ output: WireCodec.encode("never").append(1), handles: [] }))),
		frame(End(Reply({ output: [2], handles: [] }))),
		frame(End(Timeout)),
		frame(End(Refused)),
	]
	frames == [Ok(Update(7)), Ok(Ended), Err(Failed("broke")), Err(NotStarted("never")), Err(TooDeep), Err(Timeout), Err(Refused)]
}

## The streaming view counts updates, keeps the newest past the end, and
## says how the stream ended.
expect {
	frames : List(Try(Worker.Frame(U64), Worker.StreamError(Str)))
	frames = [Ok(Update(1)), Ok(Update(2)), Ok(Update(3)), Ok(Ended)]
	ended = frames.fold(opened({}), |state, frame| followed(state, frame))
	failed = followed(followed(opened({}), Ok(Update(1))), Err(Failed("broke")))
	never = followed(opened({}), Err(NotStarted("no")))
	ended == { latest: Ok(3), updates: 3, state: Ended }
		and failed == { latest: Ok(1), updates: 1, state: Failed("broke") }
		and never == { latest: Err(NoUpdate), updates: 0, state: NotStarted("no") }
		and not_streaming({}).state == Unasked
}
