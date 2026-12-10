import engine.EngineHost
import Engine
import FileInternal
import ServiceWire

## Single-instance session coordination and warm-launch activation forwarding.
##
## **When to use:** Run only one instance of an app per Windows user session and
## forward subsequent launches (custom protocol URIs and Explorer-opened files)
## into the running instance.
## **Where to start:** Add `Grants.single_instance({ app_id: "Acme.App" })` to
## `grants`, declare `url_schemes` and/or `launch_files` on `Engine.ProgramProps`,
## and subscribe with `SingleInstance.activations`.
SingleInstance := [].{

	## Activation forwarded from a subsequent launch of the application.
	## `url` carries an allowlisted custom-scheme URI, `files` carries host-minted
	## read-only `Engine.File` handles (when `launch_files: AcceptLaunchFiles` and
	## `Grants.files` are active), and `refused` counts rejected or excess paths.
	LaunchActivation : {
		url : [NoUrl, Url(Str)],
		files : List(Engine.File),
		refused : U64,
	}

	## Subscribe to activations forwarded from subsequent launches of this app.
	## Requires `Grants.single_instance`. Keep this in a long-lived `Engine.watch`
	## site; disposing the site cancels the subscription. To receive Explorer-opened
	## file handles, also declare `launch_files: AcceptLaunchFiles` and `Grants.files`.
	activations : {} -> Engine.Ask(LaunchActivation, [NotPermitted, Refused])
	activations = |_| EngineHost.service_ask(
		{
			kind: activations_kind,
			payload: [],
			handles: [],
			policy: { dispose: Cancel, supersede: Cancel, keep_current: Forbid, delivery: Subscription, exclusive: 0 },
			local_refusal: None,
		},
		read_activation,
	)
}

activations_kind : U16
activations_kind = 224

activation_tag : U16
activation_tag = 256

ActivationWireError : [Wire(ServiceWire.WireError), Files(FileInternal.WireError), BadFlag]

decode_activation : List(U8), List(EngineHost.HostHandle) -> Try(SingleInstance.LaunchActivation, ActivationWireError)
decode_activation = |bytes, handles| {
	has_url = bytes.get(0) ? |_| Wire(ShortOperand)
	(url, after_url) = match has_url {
		0 => (NoUrl, 1.U64)
		1 => {
			(text, next) = ServiceWire.get_str(bytes, 1) ? |err| Wire(err)
			(Url(text), next)
		}
		_ => return Err(BadFlag)
	}
	received = FileInternal.decode_received(bytes.drop_first(after_url), handles) ? |err| Files(err)
	Ok({ url, files: received.files, refused: received.refused })
}

read_activation : EngineHost.ServiceOutcome -> Try(SingleInstance.LaunchActivation, [NotPermitted, Refused])
read_activation = |outcome| match outcome {
	Answered({ tag, payload: [0, .. as rest], handles }) if tag == activation_tag =>
		Ok(decode_activation(rest, handles) ?? crash "contract: malformed single-instance activation payload")
	Answered({ tag, payload: [1], handles: [] }) if tag == activation_tag => Err(NotPermitted)
	Answered({ tag, payload: [2], handles: [] }) if tag == activation_tag => Err(Refused)
	Refused => Err(Refused)
	_ => crash "contract: single-instance activations received an unrelated result"
}

## Activations decode optional URLs, staged file handles, refused counts, and errors.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010001.U64))
	file_meta = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 42), "report.csv"), "text/csv")
	files_part = ServiceWire.put_u32(ServiceWire.put_u32([], 1), 2).concat(file_meta)
	with_url_and_file = [0, 1].concat(ServiceWire.put_str([], "myapp://doc/9")).concat(files_part)
	focus_only = [0, 0].concat(ServiceWire.put_u32(ServiceWire.put_u32([], 0), 0))
	[
		match read_activation(Answered({ tag: activation_tag, payload: with_url_and_file, handles: [blob] })) {
			Ok({ url: Url("myapp://doc/9"), files: [f], refused: 2 }) => f.name() == "report.csv" and f.size() == 42
			_ => False
		},
		read_activation(Answered({ tag: activation_tag, payload: focus_only, handles: [] })) == Ok({ url: NoUrl, files: [], refused: 0 }),
		read_activation(Answered({ tag: activation_tag, payload: [1], handles: [] })) == Err(NotPermitted),
		read_activation(Answered({ tag: activation_tag, payload: [2], handles: [] })) == Err(Refused),
		read_activation(Refused) == Err(Refused),
	]
		== List.repeat(True, 5)
}
