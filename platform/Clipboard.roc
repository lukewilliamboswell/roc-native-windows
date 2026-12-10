import Canvas
import engine.EngineHost
import Engine
import Primitive
import ServiceWire

## App-authored clipboard requests. Windows denies writes without `Grants.clipboard`
## and active user-gesture authority.
##
## **When to use:** Write text or images to the Windows clipboard from an app
## command or effect handler.
## **Where to start:** Add `Grants.clipboard` to `grants`, then call
## `Clipboard.text`, `Clipboard.copy_canvas`, or `Clipboard.copy_png_bytes`,
## or mount `Ui.copy_button` / `Canvas.copy_button` for an explicit Copy action.
Clipboard := [].{

	## Failure returned by `Clipboard.copy_canvas` and `Clipboard.copy_png_bytes`.
	ImageCopyError : [NotAllowed, Unavailable, TooLarge, InvalidImage, NotFound, Refused]

	## Write UTF-8 text to the Windows clipboard. Requires `Grants.clipboard` and
	## active user-gesture authority. `NotAllowed` means authority was missing;
	## `Refused` means the in-flight bound rejected the request.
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

	## Render the referenced canvas off-screen and write both `CF_DIBV5` and
	## `"PNG"` formats to the Windows clipboard (service kind `64`, mode `0`).
	## Requires `Grants.clipboard` and active user-gesture authority.
	copy_canvas : Canvas.ExportPngProps -> Engine.Ask({}, ImageCopyError)
	copy_canvas = |props| {
		bg_packed = match props.background {
			Transparent => 0.U32
			Solid(c) => Primitive.pack_rgba(c)
		}
		inc_byte = if (props.include_screen_layers) 1.U8 else 0.U8
		payload = ServiceWire.put_u32(
			ServiceWire.put_u32(ServiceWire.put_str([0.U8], props.reference), props.scale.to_bits()),
			bg_packed,
		)
			.append(inc_byte)
		EngineHost.service_ask(
			{
				kind: 64,
				payload,
				handles: [],
				policy: { dispose: Keep, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
				local_refusal: None,
			},
			read_copy_image,
		)
	}

	## Decode PNG bytes and write both `CF_DIBV5` and `"PNG"` formats to the
	## Windows clipboard (service kind `64`, mode `1`). Requires `Grants.clipboard`
	## and active user-gesture authority.
	copy_png_bytes : List(U8) -> Engine.Ask({}, ImageCopyError)
	copy_png_bytes = |png_bytes| EngineHost.service_ask(
		{
			kind: 64,
			payload: ServiceWire.put_u32([1.U8], png_bytes.len().to_u32_wrap()).concat(png_bytes),
			handles: [],
			policy: { dispose: Keep, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
			local_refusal: None,
		},
		read_copy_image,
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

read_copy_image : EngineHost.ServiceOutcome -> Try({}, Clipboard.ImageCopyError)
read_copy_image = |result| match result {
	Answered({ tag: 262, payload: [], handles: [] }) => Ok({})
	Answered({ tag: 263, payload: [1], handles: [] }) => Err(NotAllowed)
	Answered({ tag: 263, payload: [2], handles: [] }) => Err(Unavailable)
	Answered({ tag: 263, payload: [3], handles: [] }) => Err(TooLarge)
	Answered({ tag: 263, payload: [4], handles: [] }) => Err(InvalidImage)
	Answered({ tag: 263, payload: [5], handles: [] }) => Err(NotFound)
	Refused => Err(Refused)
	_ => crash "contract: clipboard image received an unrelated result"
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

## Image clipboard answers decode tags 262/263 and refusal cleanly.
expect {
	[
		read_copy_image(Answered({ tag: 262, payload: [], handles: [] })),
		read_copy_image(Answered({ tag: 263, payload: [1], handles: [] })),
		read_copy_image(Answered({ tag: 263, payload: [2], handles: [] })),
		read_copy_image(Answered({ tag: 263, payload: [3], handles: [] })),
		read_copy_image(Answered({ tag: 263, payload: [4], handles: [] })),
		read_copy_image(Answered({ tag: 263, payload: [5], handles: [] })),
		read_copy_image(Refused),
	]
		== [Ok({}), Err(NotAllowed), Err(Unavailable), Err(TooLarge), Err(InvalidImage), Err(NotFound), Err(Refused)]
}

## `copy_canvas` and `copy_png_bytes` frame service kind 64 modes 0 and 1.
expect {
	canvas_ok = match Clipboard.copy_canvas({ reference: "plot", scale: 2.0 }).sent() {
		ServiceRequest(req) =>
			req.kind() == 64
				and req.payload() == [0, 4, 0, 0, 0, 'p', 'l', 'o', 't', 0, 0, 0, 0x40, 0, 0, 0, 0, 1]
		_ => Bool.False
	}
	png_ok = match Clipboard.copy_png_bytes([0x89, 0x50, 0x4E, 0x47]).sent() {
		ServiceRequest(req) =>
			req.kind() == 64
				and req.payload() == [1, 4, 0, 0, 0, 0x89, 0x50, 0x4E, 0x47]
		_ => Bool.False
	}
	canvas_ok and png_ok
}
