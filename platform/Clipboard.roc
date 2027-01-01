import Canvas
import engine.EngineHost
import Effect
import FileInternal
import Primitive
import RasterInternal
import ServiceWire

## Copy text and images or respond to changes on the Windows clipboard.
##
## **When to use:** Add a copy action, paste an image or keep clipboard history.
## **Where to start:** Add `Grants.clipboard` for writes from a user action
## such as `SignalsUi.copy_button` or `TeaUi.copy_button`. To watch changes or read the clipboard, add
## `Grants.clipboard_read` and use `Clipboard.watch_changes`,
## `Clipboard.read_text` or `Clipboard.read_image`.
Clipboard := [].{

	## Decoded raster image handle returned by `Clipboard.read_image`.
	Raster : RasterInternal.Raster

	## Failure returned by `Clipboard.copy_canvas` and `Clipboard.copy_png_bytes`.
	## `NotGranted` means `Grants.clipboard` was not registered; `NotAllowed`
	## means active user-gesture authority was missing.
	ImageCopyError : [NotGranted, NotAllowed, Unavailable, TooLarge, InvalidImage, NotFound, Refused]

	## Classified format advertised on the Windows clipboard in a `Summary`.
	Format : [PlainText, Html, ImagePng, FileList, Other(Str)]

	## Metadata emitted by `Clipboard.watch_changes` when the clipboard updates.
	## Content excluded by Windows privacy formats (such as password managers)
	## is suppressed by the host and never produces a `Summary`.
	Summary : {
		sequence : U32,
		formats : List(Format),
		owner_app : [Unknown, App(Str)],
	}

	## Write UTF-8 text to the Windows clipboard. Requires `Grants.clipboard` and
	## active user-gesture authority. `NotGranted` means `Grants.clipboard` was
	## not registered; `NotAllowed` means user-gesture authority was missing;
	## `Refused` means the in-flight bound rejected the request.
	text : Str -> Effect.Ask({}, [NotGranted, NotAllowed, Unavailable, Refused])
	text = |value| Effect.ask(
		{
			kind: 19,
			payload: ServiceWire.put_str([], value).append(0),
			handles: [],
			policy: { dispose: Keep, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
			local_refusal: None,
		},
		read_copy,
	)

	## Write both Windows `"HTML Format"` (UTF-8) and `CF_UNICODETEXT` fallback
	## text to the Windows clipboard in a single transaction. Requires
	## `Grants.clipboard` and active user-gesture authority. Combined UTF-8
	## payloads over 8 MiB return `Err(TooLarge)`.
	write_html : { html : Str, text : Str } -> Effect.Ask({}, [NotGranted, NotAllowed, Unavailable, TooLarge, Refused])
	write_html = |{ html, text: plain_text }| {
		html_len = html.to_utf8().len()
		text_len = plain_text.to_utf8().len()
		too_large = html_len > max_write_html_bytes or text_len > max_write_html_bytes - html_len
		Effect.ask(
			{
				kind: write_html_kind,
				payload: if (too_large) [] else ServiceWire.put_str(ServiceWire.put_str([], html), plain_text),
				handles: [],
				policy: { dispose: Keep, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
				local_refusal: if (too_large) Refused([4]) else None,
			},
			read_write_html,
		)
	}

	## Render the referenced canvas off-screen and write both `CF_DIBV5` and
	## `"PNG"` formats to the Windows clipboard.
	## Requires `Grants.clipboard` and active user-gesture authority.
	copy_canvas : Canvas.ExportPngProps -> Effect.Ask({}, ImageCopyError)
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
		Effect.ask(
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
	## Windows clipboard. Requires `Grants.clipboard`
	## and active user-gesture authority.
	copy_png_bytes : List(U8) -> Effect.Ask({}, ImageCopyError)
	copy_png_bytes = |png_bytes| Effect.ask(
		{
			kind: 64,
			payload: ServiceWire.put_u32([1.U8], png_bytes.len().to_u32_wrap()).concat(png_bytes),
			handles: [],
			policy: { dispose: Keep, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
			local_refusal: None,
		},
		read_copy_image,
	)

	## Subscribe to Windows clipboard change summaries (`WM_CLIPBOARDUPDATE`).
	## Requires `Grants.clipboard_read`. Keep this in a `Signals.watch` site
	## or `Tea.sub`; disposing the site removes the native clipboard listener.
	## Sensitive entries marked excluded by Windows privacy formats are never emitted.
	watch_changes : {} -> Effect.Ask(Summary, [NotGranted, Unavailable, Refused])
	watch_changes = |_| Effect.ask(
		{
			kind: watch_changes_kind,
			payload: [],
			handles: [],
			policy: { dispose: Cancel, supersede: Cancel, keep_current: Forbid, delivery: Subscription, exclusive: 0 },
			local_refusal: None,
		},
		read_watch_changes,
	)

	## Read plain UTF-8 text from the Windows clipboard, bounded to 1 MiB.
	## Requires `Grants.clipboard_read`. Retries briefly if another application
	## holds the clipboard lock, answering `Empty` when no text format is present
	## and `TooLarge` when the text exceeds 1 MiB UTF-8.
	read_text : {} -> Effect.Ask(Str, [NotGranted, Empty, TooLarge, Unavailable, Refused])
	read_text = |_| Effect.ask(
		{
			kind: read_text_kind,
			payload: [],
			handles: [],
			policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
			local_refusal: None,
		},
		read_text_outcome,
	)

	## Read an image (`"PNG"`, `CF_DIBV5`, or `CF_DIB`) from the Windows
	## clipboard into a bounded `RasterInternal.Raster` handle (max 32 MiB encoded).
	## Requires `Grants.clipboard_read`.
	read_image : {} -> Effect.Ask(Raster, [NotGranted, Empty, TooLarge, InvalidImage, Unavailable, Refused])
	read_image = |_| Effect.ask(
		{
			kind: read_image_kind,
			payload: [],
			handles: [],
			policy: { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 },
			local_refusal: None,
		},
		read_image_outcome,
	)
}

watch_changes_kind : U16
watch_changes_kind = 262

read_text_kind : U16
read_text_kind = 263

read_image_kind : U16
read_image_kind = 264

write_html_kind : U16
write_html_kind = 67

write_html_ok_tag : U16
write_html_ok_tag = 272

write_html_err_tag : U16
write_html_err_tag = 273

max_write_html_bytes : U64
max_write_html_bytes = 8_388_608

summary_tag : U16
summary_tag = 268

read_text_tag : U16
read_text_tag = 269

read_image_tag : U16
read_image_tag = 270

read_error_tag : U16
read_error_tag = 271

read_copy : Effect.Outcome -> Try({}, [NotGranted, NotAllowed, Unavailable, Refused])
read_copy = |result| match result {
	Answered({ tag: 23, payload: [], handles: [] }) => Ok({})
	Answered({ tag: 24, payload: [253], handles: [] }) => Err(NotGranted)
	Answered({ tag: 24, payload: [1], handles: [] }) => Err(NotAllowed)
	Answered({ tag: 24, payload: [2], handles: [] }) => Err(Unavailable)
	Refused => Err(Refused)
	_ => crash "contract: clipboard text received an unrelated result"
}

read_write_html : Effect.Outcome -> Try({}, [NotGranted, NotAllowed, Unavailable, TooLarge, Refused])
read_write_html = |result| match result {
	Answered({ tag, payload: [], handles: [] }) if tag == write_html_ok_tag => Ok({})
	Answered({ tag, payload: [1], handles: [] }) if tag == write_html_err_tag => Err(NotGranted)
	Answered({ tag, payload: [2], handles: [] }) if tag == write_html_err_tag => Err(NotAllowed)
	Answered({ tag, payload: [3], handles: [] }) if tag == write_html_err_tag => Err(Unavailable)
	Answered({ tag, payload: [4], handles: [] }) if tag == write_html_err_tag => Err(TooLarge)
	Answered({ tag, payload: [5], handles: [] }) if tag == write_html_err_tag => Err(Refused)
	LocalRefused([4]) => Err(TooLarge)
	Refused => Err(Refused)
	_ => crash "contract: clipboard write_html received an unrelated result"
}

read_copy_image : Effect.Outcome -> Try({}, Clipboard.ImageCopyError)
read_copy_image = |result| match result {
	Answered({ tag: 262, payload: [], handles: [] }) => Ok({})
	Answered({ tag: 263, payload: [253], handles: [] }) => Err(NotGranted)
	Answered({ tag: 263, payload: [1], handles: [] }) => Err(NotAllowed)
	Answered({ tag: 263, payload: [2], handles: [] }) => Err(Unavailable)
	Answered({ tag: 263, payload: [3], handles: [] }) => Err(TooLarge)
	Answered({ tag: 263, payload: [4], handles: [] }) => Err(InvalidImage)
	Answered({ tag: 263, payload: [5], handles: [] }) => Err(NotFound)
	Refused => Err(Refused)
	_ => crash "contract: clipboard image received an unrelated result"
}

SummaryWireError : [Wire(ServiceWire.WireError), BadTag, TrailingBytes]

decode_summary : List(U8) -> Try(Clipboard.Summary, SummaryWireError)
decode_summary = |bytes| {
	sequence = ServiceWire.get_u32(bytes, 0) ? |_| Wire(ShortOperand)
	owner_flag = bytes.get(4) ? |_| Wire(ShortOperand)
	(owner_app, after_owner) = match owner_flag {
		0 => (Unknown, 5.U64)
		1 => {
			(name, next) = ServiceWire.get_str(bytes, 5) ? |err| Wire(err)
			(App(name), next)
		}
		_ => return Err(BadTag)
	}
	count = (ServiceWire.get_u32(bytes, after_owner) ? |_| Wire(ShortOperand)).to_u64()
	var $at = after_owner + 4
	var $formats = []
	var $index = 0.U64
	while $index < count {
		tag = bytes.get($at) ? |_| Wire(ShortOperand)
		$at = $at + 1
		fmt = match tag {
			0 => PlainText
			1 => Html
			2 => ImagePng
			3 => FileList
			4 => {
				(name, next) = ServiceWire.get_str(bytes, $at) ? |err| Wire(err)
				$at = next
				Other(name)
			}
			_ => return Err(BadTag)
		}
		$formats = $formats.append(fmt)
		$index = $index + 1
	}
	if $at != bytes.len() {
		return Err(TrailingBytes)
	}
	Ok({ sequence, formats: $formats, owner_app })
}

read_watch_changes : Effect.Outcome -> Try(Clipboard.Summary, [NotGranted, Unavailable, Refused])
read_watch_changes = |outcome| match outcome {
	Answered({ tag, payload, handles: [] }) if tag == summary_tag =>
		Ok(decode_summary(payload) ?? crash "contract: malformed clipboard summary payload")
	Answered({ tag, payload: [1], handles: [] }) if tag == read_error_tag => Err(NotGranted)
	Answered({ tag, payload: [5], handles: [] }) if tag == read_error_tag => Err(Unavailable)
	Answered({ tag, payload: [6], handles: [] }) if tag == read_error_tag => Err(Refused)
	Refused => Err(Refused)
	_ => crash "contract: clipboard watch_changes received an unrelated result"
}

read_text_outcome : Effect.Outcome -> Try(Str, [NotGranted, Empty, TooLarge, Unavailable, Refused])
read_text_outcome = |outcome| match outcome {
	Answered({ tag, payload, handles: [] }) if tag == read_text_tag => {
		(text, end) = ServiceWire.get_str(payload, 0) ?? crash "contract: malformed clipboard text payload"
		if end != payload.len() {
			crash "contract: trailing bytes in clipboard text payload"
		}
		Ok(text)
	}
	Answered({ tag, payload: [1], handles: [] }) if tag == read_error_tag => Err(NotGranted)
	Answered({ tag, payload: [2], handles: [] }) if tag == read_error_tag => Err(Empty)
	Answered({ tag, payload: [3], handles: [] }) if tag == read_error_tag => Err(TooLarge)
	Answered({ tag, payload: [5], handles: [] }) if tag == read_error_tag => Err(Unavailable)
	Answered({ tag, payload: [6], handles: [] }) if tag == read_error_tag => Err(Refused)
	Refused => Err(Refused)
	_ => crash "contract: clipboard read_text received an unrelated result"
}

read_image_outcome : Effect.Outcome -> Try(RasterInternal.Raster, [NotGranted, Empty, TooLarge, InvalidImage, Unavailable, Refused])
read_image_outcome = |outcome| match outcome {
	Answered({ tag, payload, handles: [handle] }) if tag == read_image_tag =>
		Ok(RasterInternal.from_decoded(FileInternal.decode_single_snapshot(payload, handle) ?? crash "contract: malformed clipboard image result"))
	Answered({ tag, payload: [1], handles: [] }) if tag == read_error_tag => Err(NotGranted)
	Answered({ tag, payload: [2], handles: [] }) if tag == read_error_tag => Err(Empty)
	Answered({ tag, payload: [3], handles: [] }) if tag == read_error_tag => Err(TooLarge)
	Answered({ tag, payload: [4], handles: [] }) if tag == read_error_tag => Err(InvalidImage)
	Answered({ tag, payload: [5], handles: [] }) if tag == read_error_tag => Err(Unavailable)
	Answered({ tag, payload: [6], handles: [] }) if tag == read_error_tag => Err(Refused)
	Refused => Err(Refused)
	_ => crash "contract: clipboard read_image received an unrelated result"
}

## Each host answer and the engine's refusal decode to their own result.
expect {
	[
		read_copy(Answered({ tag: 23, payload: [], handles: [] })),
		read_copy(Answered({ tag: 24, payload: [253], handles: [] })),
		read_copy(Answered({ tag: 24, payload: [1], handles: [] })),
		read_copy(Answered({ tag: 24, payload: [2], handles: [] })),
		read_copy(Refused),
	]
		== [Ok({}), Err(NotGranted), Err(NotAllowed), Err(Unavailable), Err(Refused)]
}

## `Clipboard.text` frames service kind 19 with plain-text mode byte 0.
expect match Clipboard.text("hello").sent() {
	ServiceRequest(req) => req.kind() == 19 and req.payload() == [5, 0, 0, 0, 'h', 'e', 'l', 'l', 'o', 0]
	_ => False
}

## Image clipboard answers decode tags 262/263 and refusal cleanly.
expect {
	[
		read_copy_image(Answered({ tag: 262, payload: [], handles: [] })),
		read_copy_image(Answered({ tag: 263, payload: [253], handles: [] })),
		read_copy_image(Answered({ tag: 263, payload: [1], handles: [] })),
		read_copy_image(Answered({ tag: 263, payload: [2], handles: [] })),
		read_copy_image(Answered({ tag: 263, payload: [3], handles: [] })),
		read_copy_image(Answered({ tag: 263, payload: [4], handles: [] })),
		read_copy_image(Answered({ tag: 263, payload: [5], handles: [] })),
		read_copy_image(Refused),
	]
		== [Ok({}), Err(NotGranted), Err(NotAllowed), Err(Unavailable), Err(TooLarge), Err(InvalidImage), Err(NotFound), Err(Refused)]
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

## `watch_changes`, `read_text`, and `read_image` frame service kinds 262, 263, and 264.
expect {
	watch_ok = match Clipboard.watch_changes({}).sent() {
		ServiceRequest(req) => req.kind() == 262 and req.payload() == []
		_ => Bool.False
	}
	text_ok = match Clipboard.read_text({}).sent() {
		ServiceRequest(req) => req.kind() == 263 and req.payload() == []
		_ => Bool.False
	}
	image_ok = match Clipboard.read_image({}).sent() {
		ServiceRequest(req) => req.kind() == 264 and req.payload() == []
		_ => Bool.False
	}
	watch_ok and text_ok and image_ok
}

## `watch_changes` decodes summary sequence, owner app, all format variants, and errors.
expect {
	with_owner = ServiceWire.put_u32([], 42)
		.append(1)
		|> ServiceWire.put_str("code.exe")
		|> ServiceWire.put_u32(5)
		.append(0)
		.append(1)
		.append(2)
		.append(3)
		.append(4)
		|> ServiceWire.put_str("RTF")
	unknown_owner = ServiceWire.put_u32([], 7).append(0) |> ServiceWire.put_u32(1) |> List.append(0)
	[
		read_watch_changes(Answered({ tag: 268, payload: with_owner, handles: [] })),
		read_watch_changes(Answered({ tag: 268, payload: unknown_owner, handles: [] })),
		read_watch_changes(Answered({ tag: 271, payload: [1], handles: [] })),
		read_watch_changes(Answered({ tag: 271, payload: [5], handles: [] })),
		read_watch_changes(Refused),
	]
		== [
			Ok({ sequence: 42, formats: [PlainText, Html, ImagePng, FileList, Other("RTF")], owner_app: App("code.exe") }),
			Ok({ sequence: 7, formats: [PlainText], owner_app: Unknown }),
			Err(NotGranted),
			Err(Unavailable),
			Err(Refused),
		]
}

## `read_text` decodes UTF-8 payloads and every clipboard read error code.
expect {
	[
		read_text_outcome(Answered({ tag: 269, payload: ServiceWire.put_str([], "hello"), handles: [] })),
		read_text_outcome(Answered({ tag: 271, payload: [1], handles: [] })),
		read_text_outcome(Answered({ tag: 271, payload: [2], handles: [] })),
		read_text_outcome(Answered({ tag: 271, payload: [3], handles: [] })),
		read_text_outcome(Answered({ tag: 271, payload: [5], handles: [] })),
		read_text_outcome(Refused),
	]
		== [Ok("hello"), Err(NotGranted), Err(Empty), Err(TooLarge), Err(Unavailable), Err(Refused)]
}

## `read_image` decodes raster handles on tag 270 and all error codes on tag 271.
expect {
	blob = EngineHost.handle_from_box(Box.box(0x1010002.U64))
	meta = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u64([], 0), ""), "")
	ok_decoded = match read_image_outcome(Answered({ tag: 270, payload: meta, handles: [blob] })) {
		Ok(_) => Bool.True
		Err(_) => Bool.False
	}
	errs_ok = [
		read_image_outcome(Answered({ tag: 271, payload: [1], handles: [] })),
		read_image_outcome(Answered({ tag: 271, payload: [2], handles: [] })),
		read_image_outcome(Answered({ tag: 271, payload: [3], handles: [] })),
		read_image_outcome(Answered({ tag: 271, payload: [4], handles: [] })),
		read_image_outcome(Answered({ tag: 271, payload: [5], handles: [] })),
		read_image_outcome(Refused),
	]
		== [Err(NotGranted), Err(Empty), Err(TooLarge), Err(InvalidImage), Err(Unavailable), Err(Refused)]
	ok_decoded and errs_ok
}

## `write_html` frames kind 67 with html and text strings, decodes every error code, and enforces 8 MiB locally.
expect {
	framed_ok = match Clipboard.write_html({ html: "<b>Hi</b>", text: "Hi" }).sent() {
		ServiceRequest(req) =>
			req.kind() == 67
				and req.payload() == ServiceWire.put_str(ServiceWire.put_str([], "<b>Hi</b>"), "Hi")
		_ => Bool.False
	}
	big_chunk = Str.repeat("a", 4_194_305)
	over_8mib = match Clipboard.write_html({ html: big_chunk, text: big_chunk }).sent() {
		ServiceRequest(req) => req.kind() == 67 and req.payload() == []
		_ => Bool.False
	}
	outcomes_ok = [
		read_write_html(Answered({ tag: 272, payload: [], handles: [] })),
		read_write_html(Answered({ tag: 273, payload: [1], handles: [] })),
		read_write_html(Answered({ tag: 273, payload: [2], handles: [] })),
		read_write_html(Answered({ tag: 273, payload: [3], handles: [] })),
		read_write_html(Answered({ tag: 273, payload: [4], handles: [] })),
		read_write_html(Answered({ tag: 273, payload: [5], handles: [] })),
		read_write_html(LocalRefused([4])),
		read_write_html(Refused),
	]
		== [Ok({}), Err(NotGranted), Err(NotAllowed), Err(Unavailable), Err(TooLarge), Err(Refused), Err(TooLarge), Err(Refused)]
	framed_ok and over_8mib and outcomes_ok
}
