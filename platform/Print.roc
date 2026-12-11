import engine.EngineHost
import Engine
import ServiceWire

## User-confirmed native Windows printing with live Windows 11 Print Preview
## (`IPrintManagerInterop` + `ID2D1PrintControl`) and `PrintDlgExW` fallback.
##
## **When to use:** Print a mounted scene subtree (`Canvas` chart, diagram, or
## report) or a multi-page sequence directly to a Windows printer (including
## *Microsoft Print to PDF*). For headless, deterministic PDF file output without
## a printer dialog, use pure-Roc `roc-pdf`.
## **Where to start:** Add `Grants.print` to `grants`, tag a printable element
## with `Engine.ref`, and call `Print.scene` or `Print.pages` from a
## user-triggered effect.
Print := [].{

	## Requested page orientation.
	Orientation : [Portrait, Landscape]

	## Rasterization quality cap (Draft: 150 DPI, Standard: 300 DPI, High: 600 DPI).
	Quality : [Draft, Standard, High]

	## How page content maps onto the printable paper area.
	ScaleMode : [FitToPage, FillPage, ActualSize]

	## Whether printing switches to light paper tokens or preserves the active screen theme.
	ThemeMode : [LightPaper, PreserveScreenTheme]

	## Which native Windows print dialog experience to open.
	##
	## - `NativePreview` (default): Opens the modern Windows 11 Print Preview
	##   dialog via WinRT `IPrintManagerInterop` + `ID2D1PrintControl`, falling
	##   back cleanly to `PrintDlgExW` when WinRT print activation is unavailable.
	## - `DirectDialog`: Opens the classic Win32 `PrintDlgExW` print dialog
	##   directly with banded GDI spooling.
	DialogMode : [NativePreview, DirectDialog]

	## Page margins in device-independent pixels (default 36 DIP = 0.375 in).
	Margins := { top : U32 ?? 36, right : U32 ?? 36, bottom : U32 ?? 36, left : U32 ?? 36 }

	## Properties for printing one mounted element named by `target_ref`.
	ScenePrintProps := {
		target_ref : Str,
		doc_name : Str,
		orientation : Orientation ?? Portrait,
		scale : ScaleMode ?? FitToPage,
		quality : Quality ?? Standard,
		margins : Margins ?? {},
		theme : ThemeMode ?? LightPaper,
		dialog : DialogMode ?? NativePreview,
	}

	## Content of one page in `Print.pages`.
	PageContent : [
		RasterRgba({ width : U32, height : U32, rgba : List(U8) }),
		SceneRef(Str),
	]

	## Properties for printing a multi-page document (up to 256 pages).
	PagesPrintProps := {
		doc_name : Str,
		pages : List(PageContent),
		orientation : Orientation ?? Portrait,
		scale : ScaleMode ?? FitToPage,
		quality : Quality ?? Standard,
		margins : Margins ?? {},
		theme : ThemeMode ?? LightPaper,
		dialog : DialogMode ?? NativePreview,
	}

	## Completed print job counts reported by Windows after spooling finishes.
	PrintSummary : { pages_printed : U32, copies : U32 }

	## Structured print error tags. `SpoolFailed(U32)` carries the Windows error
	## code; `TooManyPages` reports the 256-page limit.
	PrintError : [
		NotPermitted,
		Cancelled,
		PrinterUnavailable,
		InvalidTarget,
		PageRangeInvalid,
		SpoolFailed(U32),
		Aborted,
		TooManyPages({ limit : U32 }),
		Refused,
	]

	## Open the native Windows Print dialog and print the mounted element named by
	## `target_ref` (such as a `Canvas.view` or report container). Requires
	## `Grants.print`. Defaults to `Portrait`, `FitToPage`, `Standard` (300 DPI),
	## 36 DIP margins, `LightPaper`, and `NativePreview`.
	scene : ScenePrintProps -> Engine.Ask(PrintSummary, PrintError)
	scene = |props| EngineHost.service_ask(
		{
			kind: scene_kind_for(props.dialog),
			payload: encode_scene_request(props),
			handles: [],
			policy: one_shot_policy,
			local_refusal: None,
		},
		read_print_outcome,
	)

	## Open the native Windows Print dialog and print a sequence of up to 256 pages.
	## Requires `Grants.print`. Passing more than 256 pages returns
	## `Err(TooManyPages({ limit: 256 }))` immediately without opening the dialog.
	## Defaults to `NativePreview` for live multi-page preview.
	pages : PagesPrintProps -> Engine.Ask(PrintSummary, PrintError)
	pages = |props| {
		too_many = props.pages.len() > 256
		EngineHost.service_ask(
			{
				kind: pages_kind_for(props.dialog),
				payload: if (too_many) [] else encode_pages_request(props),
				handles: [],
				policy: one_shot_policy,
				local_refusal: if (too_many) Refused([8, 0, 1, 0, 0]) else None,
			},
			read_print_outcome,
		)
	}
}

print_scene_kind : U16
print_scene_kind = 216

print_pages_kind : U16
print_pages_kind = 217

print_preview_scene_kind : U16
print_preview_scene_kind = 218

print_preview_pages_kind : U16
print_preview_pages_kind = 219

scene_kind_for : Print.DialogMode -> U16
scene_kind_for = |dialog| match dialog {
	NativePreview => print_preview_scene_kind
	DirectDialog => print_scene_kind
}

pages_kind_for : Print.DialogMode -> U16
pages_kind_for = |dialog| match dialog {
	NativePreview => print_preview_pages_kind
	DirectDialog => print_pages_kind
}

print_ok_tag : U16
print_ok_tag = 248

print_err_tag : U16
print_err_tag = 249

one_shot_policy : EngineHost.ServicePolicy
one_shot_policy = { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 }

encode_header : Str, Print.Orientation, Print.ScaleMode, Print.Quality, Print.Margins, Print.ThemeMode -> List(U8)
encode_header = |doc_name, orientation, scale, quality, Print.Margins.({ top, right, bottom, left }), theme| {
	ori_byte : U8
	ori_byte = match orientation {
		Portrait => 0
		Landscape => 1
	}
	scale_byte : U8
	scale_byte = match scale {
		FitToPage => 0
		FillPage => 1
		ActualSize => 2
	}
	quality_byte : U8
	quality_byte = match quality {
		Draft => 0
		Standard => 1
		High => 2
	}
	theme_byte : U8
	theme_byte = match theme {
		LightPaper => 0
		PreserveScreenTheme => 1
	}
	[]
		|> ServiceWire.put_str(doc_name)
		|> List.append(ori_byte)
		|> List.append(scale_byte)
		|> List.append(quality_byte)
		|> ServiceWire.put_u32(top)
		|> ServiceWire.put_u32(right)
		|> ServiceWire.put_u32(bottom)
		|> ServiceWire.put_u32(left)
		|> List.append(theme_byte)
}

encode_scene_request : Print.ScenePrintProps -> List(U8)
encode_scene_request = |props|
	ServiceWire.put_str(
		encode_header(props.doc_name, props.orientation, props.scale, props.quality, props.margins, props.theme),
		props.target_ref,
	)

encode_pages_request : Print.PagesPrintProps -> List(U8)
encode_pages_request = |props| {
	head = ServiceWire.put_u32(
		encode_header(props.doc_name, props.orientation, props.scale, props.quality, props.margins, props.theme),
		props.pages.len().to_u32_wrap(),
	)
	props.pages.fold(
		head,
		|buf, page| match page {
			SceneRef(ref) => ServiceWire.put_str(buf.append(0), ref)
			RasterRgba({ width, height, rgba }) =>
				ServiceWire.put_u32(ServiceWire.put_u32(ServiceWire.put_u32(buf.append(1), width), height), rgba.len().to_u32_wrap()).concat(rgba)
		},
	)
}

read_print_outcome : EngineHost.ServiceOutcome -> Try(Print.PrintSummary, Print.PrintError)
read_print_outcome = |outcome| match outcome {
	Answered({ tag, payload, handles: [] }) if tag == print_ok_tag and payload.len() == 8 => {
		pages_printed = ServiceWire.get_u32(payload, 0) ?? crash "contract: malformed print summary"
		copies = ServiceWire.get_u32(payload, 4) ?? crash "contract: malformed print summary"
		Ok({ pages_printed, copies })
	}
	Answered({ tag, payload: [1], handles: [] }) if tag == print_err_tag => Err(NotPermitted)
	Answered({ tag, payload: [2], handles: [] }) if tag == print_err_tag => Err(Cancelled)
	Answered({ tag, payload: [3], handles: [] }) if tag == print_err_tag => Err(PrinterUnavailable)
	Answered({ tag, payload: [4], handles: [] }) if tag == print_err_tag => Err(InvalidTarget)
	Answered({ tag, payload: [5], handles: [] }) if tag == print_err_tag => Err(PageRangeInvalid)
	Answered({ tag, payload: [6, .. as rest], handles: [] }) if tag == print_err_tag and rest.len() == 4 =>
		Err(SpoolFailed(ServiceWire.get_u32(rest, 0) ?? 0))
	Answered({ tag, payload: [7], handles: [] }) if tag == print_err_tag => Err(Aborted)
	LocalRefused([8, .. as rest]) if rest.len() == 4 =>
		Err(TooManyPages({ limit: ServiceWire.get_u32(rest, 0) ?? 256 }))
	Answered({ tag, payload: [8, .. as rest], handles: [] }) if tag == print_err_tag and rest.len() == 4 =>
		Err(TooManyPages({ limit: ServiceWire.get_u32(rest, 0) ?? 256 }))
	Answered({ tag, payload: [9], handles: [] }) if tag == print_err_tag => Err(Refused)
	Refused => Err(Refused)
	_ => crash "contract: print service received an unrelated result"
}

## Print summary and every structured PrintError tag decode cleanly from wire bytes.
expect {
	ok = Answered({ tag: print_ok_tag, payload: ServiceWire.put_u32(ServiceWire.put_u32([], 3), 2), handles: [] })
	err = |payload| read_print_outcome(Answered({ tag: print_err_tag, payload, handles: [] }))
	[
		read_print_outcome(ok),
		err([1]),
		err([2]),
		err([3]),
		err([4]),
		err([5]),
		err(ServiceWire.put_u32([6], 1801)),
		err([7]),
		err(ServiceWire.put_u32([8], 256)),
		err([9]),
		read_print_outcome(Refused),
	]
		== [
			Ok({ pages_printed: 3, copies: 2 }),
			Err(NotPermitted),
			Err(Cancelled),
			Err(PrinterUnavailable),
			Err(InvalidTarget),
			Err(PageRangeInvalid),
			Err(SpoolFailed(1801)),
			Err(Aborted),
			Err(TooManyPages({ limit: 256 })),
			Err(Refused),
			Err(Refused),
		]
}

## `Print.scene` and `Print.pages` default to `NativePreview` (kinds 218 and 219)
## and emit `DirectDialog` kinds 216 and 217 with identical wire payloads when requested.
expect {
	scene_preview = Print.scene({ target_ref: "chart", doc_name: "Quarterly" }).sent()
	scene_direct = Print.scene({ target_ref: "chart", doc_name: "Quarterly", dialog: DirectDialog }).sent()
	pages_preview = Print.pages({ doc_name: "Report", pages: [SceneRef("p1"), RasterRgba({ width: 1, height: 1, rgba: [255, 0, 0, 255] })] }).sent()
	pages_direct = Print.pages({ doc_name: "Report", pages: [SceneRef("p1"), RasterRgba({ width: 1, height: 1, rgba: [255, 0, 0, 255] })], dialog: DirectDialog }).sent()
	s = match (scene_preview, scene_direct) {
		(ServiceRequest(prev), ServiceRequest(dir)) =>
			prev.kind() == 218
				and dir.kind() == 216
				and !prev.payload().is_empty()
				and prev.payload() == dir.payload()
		_ => False
	}
	p = match (pages_preview, pages_direct) {
		(ServiceRequest(prev), ServiceRequest(dir)) =>
			prev.kind() == 219
				and dir.kind() == 217
				and !prev.payload().is_empty()
				and prev.payload() == dir.payload()
		_ => False
	}
	s and p
}
