import engine.EngineHost
import Effect
import ServiceWire

## Small key-value preferences persisted locally (`Local`) or kept for the
## current process (`Session`).
##
## **When to use:** You persist small user preferences across launches (`Local`)
## or scratch session state (`Session`).
## **Where to start:** Read initial values from `App.boot_storage` /
## `App.boot_session`, and read or update keys with `Storage.local_get` / `Storage.set`.
Storage := [].{

	## Which store a write or removal targets.
	Scope : [Local, Session]

	## Read one local-storage key, distinguishing absence from empty text.
	local_get : Str -> Effect.Ask(Str, [Missing, Refused])
	local_get = |key| read_key(2, key)

	## Read one session-storage key, distinguishing absence from empty text.
	session_get : Str -> Effect.Ask(Str, [Missing, Refused])
	session_get = |key| read_key(17, key)

	## Follow changes to a local-storage key.
	local_changes : Str -> Effect.Ask([Set(Str), Removed], [Refused])
	local_changes = |key| Effect.ask(
		{
			kind: 18,
			payload: ServiceWire.put_str([], key),
			handles: [],
			policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: Subscription, exclusive: 0 },
			local_refusal: None,
		},
		read_storage_change,
	)

	## Follow failures of writes to local or session storage.
	write_failures : {} -> Effect.Ask({ store : Scope, key : Str, reason : [Quota, Unavailable] }, [Refused])
	write_failures = |_| Effect.ask(
		{
			kind: 20,
			payload: [],
			handles: [],
			policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: Subscription, exclusive: 0 },
			local_refusal: None,
		},
		read_storage_failure,
	)

	## Write a text key in local or session storage and report failures to subscriptions.
	set : Scope, { key : Str, value : Str } -> Effect.Command
	set = |store, { key, value }| Effect.service_command({
		kind: if (store == Local) 103 else 105,
		payload: ServiceWire.put_str(ServiceWire.put_str([], key), value),
		handles: [],
	})

	## Remove a text key from local or session storage.
	remove : Scope, Str -> Effect.Command
	remove = |store, key| Effect.service_command({
		kind: if (store == Local) 104 else 106,
		payload: ServiceWire.put_str([], key),
		handles: [],
	})

	## Convenience: write a key in local storage.
	local_set : { key : Str, value : Str } -> Effect.Command
	local_set = |pair| Storage.set(Local, pair)

	## Convenience: remove a key from local storage.
	local_remove : Str -> Effect.Command
	local_remove = |key| Storage.remove(Local, key)

	## Convenience: write a key in session storage.
	session_set : { key : Str, value : Str } -> Effect.Command
	session_set = |pair| Storage.set(Session, pair)

	## Convenience: remove a key from session storage.
	session_remove : Str -> Effect.Command
	session_remove = |key| Storage.remove(Session, key)
}

read_key : U16, Str -> Effect.Ask(Str, [Missing, Refused])
read_key = |kind, key| Effect.ask(
	{
		kind,
		payload: ServiceWire.put_str([], key),
		handles: [],
		policy: { dispose: Keep, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
		local_refusal: None,
	},
	read_storage,
)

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

read_storage_failure : EngineHost.ServiceOutcome -> Try({ store : Storage.Scope, key : Str, reason : [Quota, Unavailable] }, [Refused])
read_storage_failure = |result| match result {
	Answered({ tag: 25, payload: [store, reason, .. as key], handles: [] }) if (store == 1 or store == 2) and (reason == 1 or reason == 2) =>
		Ok({ store: if (store == 1) Local else Session, reason: if (reason == 1) Quota else Unavailable, key: read_text(key) })
	Refused => Err(Refused)
	_ => crash "contract: invalid storage failure result"
}

read_text : List(U8) -> Str
read_text = |bytes| Str.from_utf8(bytes) ?? crash "contract: the service result is not UTF-8"

## A present empty string and a missing key have distinct results.
expect {
	[
		read_storage(Answered({ tag: 3, payload: [], handles: [] })),
		read_storage(Answered({ tag: 4, payload: [], handles: [] })),
		read_storage(Refused),
	] == [Ok(""), Err(Missing), Err(Refused)]
}
