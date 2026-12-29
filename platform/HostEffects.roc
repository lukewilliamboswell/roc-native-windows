import engine.Engine
import engine.EngineHost
import ServiceWire

## Pure authoring operations for the Windows host's general services: HTTP,
## clocks, storage, and window title.
HostEffects := [].{

	## Cache behavior selected for an HTTP request.
	Cache : ServiceWire.Cache

	## Credential policy carried by an HTTP request.
	Credentials : ServiceWire.Credentials

	## Configure a text HTTP request. Method literals are checked and timeouts are per request.
	HttpProps := { url : Str, method : ServiceWire.Method ?? "GET", headers : List((Str, Str)) ?? [], body : Str ?? "", timeout : [Unlimited, Ms(Engine.Milliseconds)] ?? Unlimited, cache : Cache ?? Default, credentials : Credentials ?? SameOrigin }

	## Send an HTTP request. The app classifies every returned status.
	http : HttpProps -> Engine.Ask(ServiceWire.Response, ServiceWire.HttpFailure)
	http = |HttpProps.({ method, url, headers, body, timeout, cache, credentials })| {
		head = ServiceWire.request_head({ method: method.text(), url, headers })
		payload = ServiceWire.request_policy(ServiceWire.put_str(head, body), { timeout, cache, credentials })
		ask(1, payload, { disposal: Keep, delivery: OneShotWithProgress }, ServiceWire.http_answer)
	}

	## Sample the wall clock once after the requested delay. `Unavailable`
	## means Windows reported a wall clock outside signed Unix milliseconds.
	timer : U32 -> Engine.Ask(I64, [Refused, Unavailable])
	timer = |delay| clock(3, delay, OneShot)

	## Sample the wall clock each time the live interval fires. A tick whose
	## wall clock cannot be read delivers `Unavailable`; the interval keeps running.
	interval : Engine.Milliseconds -> Engine.Ask(I64, [Refused, Unavailable])
	interval = |delay| clock(4, delay.to_u32(), Subscription)

	## Read one local or session storage value, preserving empty strings.
	storage_get : [Local, Session], Str -> Engine.Ask(Str, [Missing, Refused])
	storage_get = |store, key| ask(if (store == Local) 2 else 17, ServiceWire.put_str([], key), { disposal: Keep, delivery: OneShot }, read_storage)

	## Follow changes to a local storage value.
	storage_changes : Str -> Engine.Ask([Set(Str), Removed], [Refused])
	storage_changes = |key| ask(18, ServiceWire.put_str([], key), { disposal: Cancel, delivery: Subscription }, read_storage_change)

	## Follow failures of storage write commands.
	storage_write_failures : {} -> Engine.Ask({ store : [Local, Session], key : Str, reason : [Quota, Unavailable] }, [Refused])
	storage_write_failures = |_| ask(20, [], { disposal: Cancel, delivery: Subscription }, read_storage_failure)

	## Set the application window title.
	title : Str -> Engine.Command
	title = |value| text_command(102, value)

	## Set a key in local or session storage and report failures to subscriptions.
	storage_set : [Local, Session], { key : Str, value : Str } -> Engine.Command
	storage_set = |store, { key, value }| EngineHost.service_command({ kind: if (store == Local) 103 else 105, payload: ServiceWire.put_str(ServiceWire.put_str([], key), value), handles: [] })

	## Remove a key from local or session storage.
	storage_remove : [Local, Session], Str -> Engine.Command
	storage_remove = |store, key| text_command(if (store == Local) 104 else 106, key)
}

ask : U16, List(U8), { disposal : [Cancel, Keep], delivery : [OneShot, Parts, Subscription, OneShotWithProgress] }, (EngineHost.ServiceOutcome -> Try(output, error)) -> Engine.Ask(output, error)
ask = |kind, payload, { disposal, delivery }, read| EngineHost.service_ask(
	{
		kind,
		payload,
		handles: [],
		policy: { dispose: disposal, supersede: Cancel, keep_current: Allow, delivery, exclusive: 0 },
		local_refusal: None,
	},
	read,
)

text_command : U16, Str -> Engine.Command
text_command = |kind, value| EngineHost.service_command({ kind, payload: ServiceWire.put_str([], value), handles: [] })

clock : U16, U32, [OneShot, Parts, Subscription, OneShotWithProgress] -> Engine.Ask(I64, [Refused, Unavailable])
clock = |kind, delay, delivery| {
	if delivery == Subscription and delay == 0 {
		crash "contract: Interval(0) has no period"
	}
	if delay > 2147483647 {
		label = if (delivery == Subscription) "Interval" else "Timer"
		crash "contract: ${label}(${delay.to_str()}) exceeds 2147483647 ms"
	}
	ask(kind, ServiceWire.put_u32([], delay), { disposal: Cancel, delivery }, read_clock)
}

read_clock : EngineHost.ServiceOutcome -> Try(I64, [Refused, Unavailable])
read_clock = |result| match result {
	Answered({ tag: 5, payload: [a, b, c, d, e, f, g, h], handles: [] }) => {
		time = [a, b, c, d, e, f, g, h].fold_with_index(0.U64, |value, byte, index| value + byte.to_u64().shl_wrap((index * 8).to_u8_wrap()))
		Ok(time.to_i64_wrap())
	}
	Answered({ tag: 84, payload: [], handles: [] }) => Err(Unavailable)
	Refused => Err(Refused)
	_ => crash "contract: invalid clock service result"
}

read_storage : EngineHost.ServiceOutcome -> Try(Str, [Missing, Refused])
read_storage = |result| match result {
	Answered({ tag: 3, payload, handles: [] }) => Ok(read_text(payload))
	Answered({ tag: 4, payload: [], handles: [] }) => Err(Missing)
	Refused => Err(Refused)
	_ => crash "contract: invalid storage service result"
}

read_storage_change : EngineHost.ServiceOutcome -> Try([Set(Str), Removed], [Refused])
read_storage_change = |result| match read_storage(result) {
	Ok(text) => Ok(Set(text))
	Err(Missing) => Ok(Removed)
	Err(Refused) => Err(Refused)
}

read_storage_failure : EngineHost.ServiceOutcome -> Try({ store : [Local, Session], key : Str, reason : [Quota, Unavailable] }, [Refused])
read_storage_failure = |result| match result {
	Answered({ tag: 25, payload: [store, reason, .. as key], handles: [] }) if (store == 1 or store == 2) and (reason == 1 or reason == 2) =>
		Ok({ store: if (store == 1) Local else Session, reason: if (reason == 1) Quota else Unavailable, key: read_text(key) })
	Refused => Err(Refused)
	_ => crash "contract: invalid storage failure result"
}

read_text : List(U8) -> Str
read_text = |bytes| Str.from_utf8(bytes) ?? crash "contract: the service result is not UTF-8"

## Current time carries all eight little-endian bytes, including negative times.
expect read_clock(Answered({ tag: 5, payload: List.repeat(255, 8), handles: [] })) == Ok(-1)

## A firing whose wall clock could not be read is a result, not a contract error.
expect read_clock(Answered({ tag: 84, payload: [], handles: [] })) == Err(Unavailable)

## A present empty string and a missing key have distinct results.
expect {
	[
		read_storage(Answered({ tag: 3, payload: [], handles: [] })),
		read_storage(Answered({ tag: 4, payload: [], handles: [] })),
		read_storage(Refused),
	] == [Ok(""), Err(Missing), Err(Refused)]
}
