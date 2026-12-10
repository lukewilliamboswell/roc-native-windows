import engine.EngineHost
import Engine
import ServiceWire

## App-authored clipboard requests. Windows denies requests without native
## clipboard authority.
##
## **When to use:** Writing text to the Windows clipboard from an app command or
## effect handler.
## **Where to start:** Add `Grants.clipboard` to `grants`, then call `Clipboard.text`
## or mount `Ui.copy_button` for an explicit Copy action.
Clipboard := [].{

	## `Refused` means the request was not admitted. An answer outside the
	## clipboard service's contract is a contract violation.
	text : Str -> Engine.Ask({}, [NotAllowed, Unavailable, Refused])
	text = |value| EngineHost.service_ask(
		{
			kind: 19,
			payload: ServiceWire.put_str([], value).append(0),
			handles: [],
			policy: { dispose: Keep, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
			local_refusal: None,
		},
		read_copy,
	)
}

read_copy : EngineHost.ServiceOutcome -> Try({}, [NotAllowed, Unavailable, Refused])
read_copy = |result| match result {
	Answered({ tag: 23, payload: [], handles: [] }) => Ok({})
	Answered({ tag: 24, payload: [1], handles: [] }) => Err(NotAllowed)
	Answered({ tag: 24, payload: [2], handles: [] }) => Err(Unavailable)
	Refused => Err(Refused)
	_ => crash "contract: clipboard text received an unrelated result"
}

## Each host answer and the engine's refusal decode to their own result.
expect {
	[
		read_copy(Answered({ tag: 23, payload: [], handles: [] })),
		read_copy(Answered({ tag: 24, payload: [1], handles: [] })),
		read_copy(Answered({ tag: 24, payload: [2], handles: [] })),
		read_copy(Refused),
	]
		== [Ok({}), Err(NotAllowed), Err(Unavailable), Err(Refused)]
}

expect match Clipboard.text("hello").sent() {
	ServiceRequest(req) => req.kind() == 19 and req.payload() == [5, 0, 0, 0, 'h', 'e', 'l', 'l', 'o', 0]
	_ => False
}
