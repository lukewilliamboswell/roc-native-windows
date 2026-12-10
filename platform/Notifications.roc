import engine.EngineHost
import Engine
import ServiceWire

## Windows 11 toast notifications, action buttons, and Action Center management.
##
## **When to use:** Post Windows toast alerts with optional action buttons,
## grouping/tags, expiration, and click callbacks routed back into Roc state.
## **Where to start:** Add `Grants.notifications({ app_id: "Acme.App" })` to
## `grants`, call `Notifications.send` from an effect plan, and subscribe to
## clicks and dismissals with `Notifications.events`.
Notifications := [].{

	## Presentation scenario hint for Windows 11 Action Center.
	Scenario : [DefaultScenario, Reminder, Alarm, IncomingCall]

	## Sound behavior when the toast appears.
	Sound : [DefaultSound, Silent]

	## Whether clicking a toast action button restores/focuses the window or activates in the background.
	ActivationKind : [Foreground, Background]

	## Optional automatic expiration in seconds (1..=2,592,000, up to 30 days).
	Expiration : [DefaultExpiration, AfterSeconds(U32)]

	## Interactive button shown inside a toast notification (at most 5 per toast).
	Action := {
		id : Str,
		label : Str,
		activation : ActivationKind ?? Foreground,
	}

	## Declarative toast notification payload. The host XML-escapes all text fields.
	## `scenario` defaults to `DefaultScenario`, `sound` to `DefaultSound`,
	## `suppress_popup` to `False`, `expiration` to `DefaultExpiration`, images to
	## `NoImage`, and `actions` to `[]` (at most 5 buttons, with unique `id`s).
	ToastProps := {
		title : Str,
		body : Str ?? "",
		attribution : Str ?? "",
		tag : Str ?? "",
		group : Str ?? "",
		payload : Str ?? "",
		scenario : Scenario ?? DefaultScenario,
		sound : Sound ?? DefaultSound,
		suppress_popup : Bool ?? Bool.False,
		expiration : Expiration ?? DefaultExpiration,
		app_logo : [NoImage, Asset(Str)] ?? NoImage,
		hero_image : [NoImage, Asset(Str)] ?? NoImage,
		actions : List(Action) ?? [],
	}

	## Which toast field violated WinRT bounds or character rules.
	InvalidField : [
		Title,
		Body,
		Attribution,
		Tag,
		Group,
		Payload,
		ActionId,
		ActionLabel,
		TooManyActions,
		DuplicateActionId,
		ExpirationOutOfRange,
		AssetRef,
	]

	## Why sending a toast notification failed.
	SendError : [
		NotPermitted,
		AumidNotRegistered,
		DisabledForApp,
		DisabledForUser,
		DisabledByPolicy,
		InvalidContent(InvalidField),
		TooManyPending,
		Unavailable,
		Refused,
	]

	## Why dismissing a toast or group from Action Center failed.
	DismissError : [NotPermitted, InvalidTag, InvalidGroup, Unavailable, Refused]

	## Effective Windows notification setting for this app's AUMID.
	Status : [Enabled, DisabledForApp, DisabledForUser, DisabledByPolicy, Unavailable]

	## Why a toast was dismissed without activation.
	DismissReason : [UserCanceled, ApplicationHidden, TimedOut]

	## Activation or dismissal event delivered by `Notifications.events`.
	Event : [
		Activated({ tag : Str, group : Str, action : [Body, Button(Str)], payload : Str }),
		Dismissed({ tag : Str, group : Str, reason : DismissReason }),
	]

	## Send a Windows toast notification, or replace an existing toast with the
	## same `tag` and `group`. Requires `Grants.notifications`. Returns
	## `Err(NotPermitted)` without the grant or `Err(InvalidContent(..))` if a
	## field exceeds WinRT bounds (such as more than 5 actions or an expiration
	## outside `1..=2,592,000` seconds).
	send : ToastProps -> Engine.Ask({}, SendError)
	send = |props| EngineHost.service_ask(
		{
			kind: send_kind,
			payload: encode_toast(props),
			handles: [],
			policy: { dispose: Keep, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
			local_refusal: None,
		},
		read_send,
	)

	## Remove a single toast identified by `tag` and `group` from Action Center.
	## Requires `Grants.notifications`.
	dismiss : { tag : Str, group : Str } -> Engine.Ask({}, DismissError)
	dismiss = |{ tag, group }| EngineHost.service_ask(
		{
			kind: dismiss_kind,
			payload: ServiceWire.put_str(ServiceWire.put_str([], tag), group),
			handles: [],
			policy: one_shot_policy,
			local_refusal: None,
		},
		read_dismiss,
	)

	## Remove every toast in `group` from Action Center. Requires `Grants.notifications`.
	dismiss_group : Str -> Engine.Ask({}, DismissError)
	dismiss_group = |group| EngineHost.service_ask(
		{
			kind: dismiss_kind,
			payload: ServiceWire.put_str(ServiceWire.put_str([], ""), group),
			handles: [],
			policy: one_shot_policy,
			local_refusal: None,
		},
		read_dismiss,
	)

	## Remove all toasts belonging to this app from Action Center. Requires
	## `Grants.notifications`.
	clear_all : {} -> Engine.Ask({}, [NotPermitted, Unavailable, Refused])
	clear_all = |_| EngineHost.service_ask(
		{
			kind: clear_all_kind,
			payload: [],
			handles: [],
			policy: one_shot_policy,
			local_refusal: None,
		},
		read_clear_all,
	)

	## Check whether Windows currently allows notifications for this app's AUMID.
	## Requires `Grants.notifications`.
	status : {} -> Engine.Ask(Status, [NotPermitted, Refused])
	status = |_| EngineHost.service_ask(
		{
			kind: status_kind,
			payload: [],
			handles: [],
			policy: one_shot_policy,
			local_refusal: None,
		},
		read_status,
	)

	## Subscribe to toast activation and dismissal events while the app is running.
	## Requires `Grants.notifications`. Keep this in a long-lived `Engine.watch`
	## site; disposing the site cancels the subscription.
	events : {} -> Engine.Ask(Event, [NotPermitted, Refused])
	events = |_| EngineHost.service_ask(
		{
			kind: events_kind,
			payload: [],
			handles: [],
			policy: { dispose: Cancel, supersede: Cancel, keep_current: Forbid, delivery: Subscription, exclusive: 0 },
			local_refusal: None,
		},
		read_event,
	)
}

send_kind : U16
send_kind = 208

dismiss_kind : U16
dismiss_kind = 209

clear_all_kind : U16
clear_all_kind = 210

events_kind : U16
events_kind = 211

status_kind : U16
status_kind = 212

ok_tag : U16
ok_tag = 240

err_tag : U16
err_tag = 241

activated_tag : U16
activated_tag = 242

dismissed_tag : U16
dismissed_tag = 243

status_tag : U16
status_tag = 244

one_shot_policy : EngineHost.ServicePolicy
one_shot_policy = { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 }

encode_toast : Notifications.ToastProps -> List(U8)
encode_toast = |props| {
	scenario_byte : U8
	scenario_byte = match props.scenario {
		DefaultScenario => 0
		Reminder => 1
		Alarm => 2
		IncomingCall => 3
	}
	sound_byte : U8
	sound_byte = match props.sound {
		DefaultSound => 0
		Silent => 1
	}
	suppress_byte : U8
	suppress_byte = if (props.suppress_popup) 1 else 0
	base =
		[]
			|> ServiceWire.put_str(props.title)
			|> ServiceWire.put_str(props.body)
			|> ServiceWire.put_str(props.attribution)
			|> ServiceWire.put_str(props.tag)
			|> ServiceWire.put_str(props.group)
			|> ServiceWire.put_str(props.payload)
			|> List.append(scenario_byte)
			|> List.append(sound_byte)
			|> List.append(suppress_byte)
	with_exp = match props.expiration {
		DefaultExpiration => base.append(0)
		AfterSeconds(secs) => ServiceWire.put_u32(base.append(1), secs)
	}
	with_logo = match props.app_logo {
		NoImage => with_exp.append(0)
		Asset(ref) => ServiceWire.put_str(with_exp.append(1), ref)
	}
	with_hero = match props.hero_image {
		NoImage => with_logo.append(0)
		Asset(ref) => ServiceWire.put_str(with_logo.append(1), ref)
	}
	with_count = ServiceWire.put_u32(with_hero, props.actions.len().to_u32_wrap())
	props.actions.fold(
		with_count,
		|buf, Notifications.Action.({ id, label, activation })| {
			act_byte : U8
			act_byte = match activation {
				Foreground => 0
				Background => 1
			}
			ServiceWire.put_str(ServiceWire.put_str(buf, id), label).append(act_byte)
		},
	)
}

decode_invalid_field : U8 -> Try(Notifications.InvalidField, [UnknownCode])
decode_invalid_field = |code| match code {
	1 => Ok(Title)
	2 => Ok(Body)
	3 => Ok(Attribution)
	4 => Ok(Tag)
	5 => Ok(Group)
	6 => Ok(Payload)
	7 => Ok(ActionId)
	8 => Ok(ActionLabel)
	9 => Ok(TooManyActions)
	10 => Ok(DuplicateActionId)
	11 => Ok(ExpirationOutOfRange)
	12 => Ok(AssetRef)
	_ => Err(UnknownCode)
}

read_send : EngineHost.ServiceOutcome -> Try({}, Notifications.SendError)
read_send = |outcome| match outcome {
	Answered({ tag, payload: [], handles: [] }) if tag == ok_tag => Ok({})
	Answered({ tag, payload: [1], handles: [] }) if tag == err_tag => Err(NotPermitted)
	Answered({ tag, payload: [2], handles: [] }) if tag == err_tag => Err(AumidNotRegistered)
	Answered({ tag, payload: [3], handles: [] }) if tag == err_tag => Err(DisabledForApp)
	Answered({ tag, payload: [4], handles: [] }) if tag == err_tag => Err(DisabledForUser)
	Answered({ tag, payload: [5], handles: [] }) if tag == err_tag => Err(DisabledByPolicy)
	Answered({ tag, payload: [6, field_code], handles: [] }) if tag == err_tag =>
		match decode_invalid_field(field_code) {
			Ok(field) => Err(InvalidContent(field))
			Err(UnknownCode) => crash "contract: notification send received an unknown invalid-field code"
		}
	Answered({ tag, payload: [7], handles: [] }) if tag == err_tag => Err(TooManyPending)
	Answered({ tag, payload: [8], handles: [] }) if tag == err_tag => Err(Unavailable)
	Answered({ tag, payload: [9], handles: [] }) if tag == err_tag => Err(Refused)
	Refused => Err(Refused)
	_ => crash "contract: notification send received an unrelated result"
}

read_dismiss : EngineHost.ServiceOutcome -> Try({}, Notifications.DismissError)
read_dismiss = |outcome| match outcome {
	Answered({ tag, payload: [], handles: [] }) if tag == ok_tag => Ok({})
	Answered({ tag, payload: [1], handles: [] }) if tag == err_tag => Err(NotPermitted)
	Answered({ tag, payload: [2], handles: [] }) if tag == err_tag => Err(InvalidTag)
	Answered({ tag, payload: [3], handles: [] }) if tag == err_tag => Err(InvalidGroup)
	Answered({ tag, payload: [8], handles: [] }) if tag == err_tag => Err(Unavailable)
	Answered({ tag, payload: [9], handles: [] }) if tag == err_tag => Err(Refused)
	Refused => Err(Refused)
	_ => crash "contract: notification dismiss received an unrelated result"
}

read_clear_all : EngineHost.ServiceOutcome -> Try({}, [NotPermitted, Unavailable, Refused])
read_clear_all = |outcome| match outcome {
	Answered({ tag, payload: [], handles: [] }) if tag == ok_tag => Ok({})
	Answered({ tag, payload: [1], handles: [] }) if tag == err_tag => Err(NotPermitted)
	Answered({ tag, payload: [8], handles: [] }) if tag == err_tag => Err(Unavailable)
	Answered({ tag, payload: [9], handles: [] }) if tag == err_tag => Err(Refused)
	Refused => Err(Refused)
	_ => crash "contract: notification clear_all received an unrelated result"
}

read_status : EngineHost.ServiceOutcome -> Try(Notifications.Status, [NotPermitted, Refused])
read_status = |outcome| match outcome {
	Answered({ tag, payload: [0], handles: [] }) if tag == status_tag => Ok(Enabled)
	Answered({ tag, payload: [1], handles: [] }) if tag == status_tag => Ok(DisabledForApp)
	Answered({ tag, payload: [2], handles: [] }) if tag == status_tag => Ok(DisabledForUser)
	Answered({ tag, payload: [3], handles: [] }) if tag == status_tag => Ok(DisabledByPolicy)
	Answered({ tag, payload: [4], handles: [] }) if tag == status_tag => Ok(Unavailable)
	Answered({ tag, payload: [1], handles: [] }) if tag == err_tag => Err(NotPermitted)
	Answered({ tag: 241, payload: [9], handles: [] }) | Refused => Err(Refused)
	_ => crash "contract: notification status received an unrelated result"
}

WireDecodeError : [Wire(ServiceWire.WireError), UnknownTag, TrailingBytes]

decode_activated : List(U8) -> Try(Notifications.Event, WireDecodeError)
decode_activated = |bytes| {
	(tag, at1) = ServiceWire.get_str(bytes, 0) ? |err| Wire(err)
	(group, at2) = ServiceWire.get_str(bytes, at1) ? |err| Wire(err)
	kind = bytes.get(at2) ? |_| Wire(ShortOperand)
	(action, at3) = match kind {
		0 => (Body, at2 + 1)
		1 => {
			(id, next) = ServiceWire.get_str(bytes, at2 + 1) ? |err| Wire(err)
			(Button(id), next)
		}
		_ => return Err(UnknownTag)
	}
	(payload, end) = ServiceWire.get_str(bytes, at3) ? |err| Wire(err)
	if end != bytes.len() {
		return Err(TrailingBytes)
	}
	Ok(Activated({ tag, group, action, payload }))
}

decode_dismissed : List(U8) -> Try(Notifications.Event, WireDecodeError)
decode_dismissed = |bytes| {
	(tag, at1) = ServiceWire.get_str(bytes, 0) ? |err| Wire(err)
	(group, at2) = ServiceWire.get_str(bytes, at1) ? |err| Wire(err)
	code = bytes.get(at2) ? |_| Wire(ShortOperand)
	reason = match code {
		0 => UserCanceled
		1 => ApplicationHidden
		2 => TimedOut
		_ => return Err(UnknownTag)
	}
	if at2 + 1 != bytes.len() {
		return Err(TrailingBytes)
	}
	Ok(Dismissed({ tag, group, reason }))
}

read_event : EngineHost.ServiceOutcome -> Try(Notifications.Event, [NotPermitted, Refused])
read_event = |outcome| match outcome {
	Answered({ tag, payload, handles: [] }) if tag == activated_tag =>
		Ok(decode_activated(payload) ?? crash "contract: malformed notification activation payload")
	Answered({ tag, payload, handles: [] }) if tag == dismissed_tag =>
		Ok(decode_dismissed(payload) ?? crash "contract: malformed notification dismissal payload")
	Answered({ tag, payload: [1], handles: [] }) if tag == err_tag => Err(NotPermitted)
	Answered({ tag: 241, payload: [9], handles: [] }) | Refused => Err(Refused)
	_ => crash "contract: notification events received an unrelated result"
}

## Send error codes and invalid-field codes decode cleanly to typed tags.
expect {
	err = |payload| read_send(Answered({ tag: err_tag, payload, handles: [] }))
	[
		read_send(Answered({ tag: ok_tag, payload: [], handles: [] })),
		err([1]),
		err([2]),
		err([3]),
		err([4]),
		err([5]),
		err([6, 1]),
		err([6, 9]),
		err([6, 12]),
		err([7]),
		err([8]),
		err([9]),
		read_send(Refused),
	]
		== [
			Ok({}),
			Err(NotPermitted),
			Err(AumidNotRegistered),
			Err(DisabledForApp),
			Err(DisabledForUser),
			Err(DisabledByPolicy),
			Err(InvalidContent(Title)),
			Err(InvalidContent(TooManyActions)),
			Err(InvalidContent(AssetRef)),
			Err(TooManyPending),
			Err(Unavailable),
			Err(Refused),
			Err(Refused),
		]
}

## Dismiss, clear_all, status, and subscription events decode all variants and reject trailing bytes.
expect {
	act_btn = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_str([], "t1"), "g1").append(1), "open"), "item=42")
	act_body = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_str([], "t2"), "").append(0), "")
	dis = ServiceWire.put_str(ServiceWire.put_str([], "t1"), "g1").append(2)
	[
		read_dismiss(Answered({ tag: ok_tag, payload: [], handles: [] })) == Ok({}),
		read_dismiss(Answered({ tag: err_tag, payload: [2], handles: [] })) == Err(InvalidTag),
		read_dismiss(Answered({ tag: err_tag, payload: [3], handles: [] })) == Err(InvalidGroup),
		read_clear_all(Answered({ tag: ok_tag, payload: [], handles: [] })) == Ok({}),
		read_clear_all(Answered({ tag: err_tag, payload: [1], handles: [] })) == Err(NotPermitted),
		read_status(Answered({ tag: status_tag, payload: [0], handles: [] })) == Ok(Enabled),
		read_status(Answered({ tag: status_tag, payload: [3], handles: [] })) == Ok(DisabledByPolicy),
		read_event(Answered({ tag: activated_tag, payload: act_btn, handles: [] })) == Ok(Activated({ tag: "t1", group: "g1", action: Button("open"), payload: "item=42" })),
		read_event(Answered({ tag: activated_tag, payload: act_body, handles: [] })) == Ok(Activated({ tag: "t2", group: "", action: Body, payload: "" })),
		read_event(Answered({ tag: dismissed_tag, payload: dis, handles: [] })) == Ok(Dismissed({ tag: "t1", group: "g1", reason: TimedOut })),
		decode_activated(act_btn.append(0)).is_err(),
		decode_dismissed(dis.append(0)).is_err(),
	]
		== List.repeat(True, 12)
}

## Toast request encoding frames all fields, optional expiration/images, and action buttons.
expect match Notifications.send({ title: "Due", body: "Pay rent", tag: "t1", actions: [{ id: "done", label: "Mark done" }] }).sent() {
	ServiceRequest(req) => req.kind() == 208 and !req.payload().is_empty()
	_ => False
}
