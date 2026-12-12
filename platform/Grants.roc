import GrantHost
import ServiceWire

## Startup capability grants validated and sealed by the host before mount.
##
## **When to use:** Every app exports `grants : Grants.Config` to declare which
## native OS capabilities it links and what origins or endpoints it may reach.
## **Where to start:** Set `grants = Grants.none` for a zero-authority app, or
## `grants = Grants.use([Grants.files, ...])` to opt into specific capabilities.
Grants := [].{

	## One capability grant. Only `Grants` builds one, so a grant in `grants`
	## is always one of these.
	Grant : GrantHost.Grant

	## The app's `grants` configuration.
	Config : GrantHost.Config

	## Zero capability grants. Use this default for pure UI and vector apps.
	none : Config
	none = GrantHost.config([])

	## Build a startup capability configuration from a list of grants.
	## Composing the list stays pure; the host validates and seals it before mount.
	use : List(Grant) -> Config
	use = |grants| GrantHost.config(grants)

	## Play packaged and picked local video. `FileSource` also requires
	## `Grants.files`. The grant gives no network or arbitrary path access.
	video : Grant
	video = GrantHost.grant(GrantHost.video!)

	## Enable Direct3D shader views. The host creates the device on first use.
	direct3d : Grant
	direct3d = GrantHost.grant(GrantHost.direct3d!)

	## Enable native HTTP transport to exactly the `origins` listed, and no
	## others. An origin is a scheme, an ASCII DNS name or IPv4 address, and
	## an optional port, such as `"https://api.example.com"` or
	## `"http://127.0.0.1:8080"`; an omitted port is the scheme's default.
	## List at most 64. The host checks them at startup: a malformed or
	## repeated origin stops the app, naming the entry.
	http : { origins : List(Str) } -> Grant
	http = |{ origins }| {
		grant = origins.fold(ServiceWire.put_u32([], origins.len().to_u32_wrap()), ServiceWire.put_str)
		GrantHost.grant(|| GrantHost.http!(grant))
	}

	## Decode packaged and selected PNG, JPEG, and BMP images.
	image_codecs : Grant
	image_codecs = GrantHost.grant(GrantHost.image_codecs!)

	## Enable native file and folder dialogs, drops, and file operations.
	files : Grant
	files = GrantHost.grant(GrantHost.files!)

	## Run app-declared tasks on background Roc workers.
	workers : Grant
	workers = GrantHost.grant(GrantHost.workers!)

	## Publish progress on the app's Windows taskbar button.
	taskbar : Grant
	taskbar = GrantHost.grant(GrantHost.taskbar!)

	## Read system usage counters and enumerate other running applications.
	## Every dependency can see process names and resource use with this grant.
	telemetry : Grant
	telemetry = GrantHost.grant(GrantHost.telemetry!)

	## Permit discovery and I/O on 1–64 named serial ports, or every COM
	## port. A name is an uppercase `COM` followed by 1 through 65535.
	serial : { ports : [AnyPort, Named(List(Str))] } -> Grant
	serial = |{ ports }| {
		grant = serial_grant(ports)
		GrantHost.grant(|| GrantHost.serial!(grant))
	}

	## Match all three fields together. Only matching HID collections
	## appear in enumeration and device notifications or open for I/O.
	HidFilter : { vendor_id : U16, product_id : [AnyProduct, Product(U16)], usage_page : [AnyPage, Page(U16)] }

	## Permit discovery and report I/O for collections matching any of
	## 1–64 filters. Use a specific product and usage page where possible.
	hid : { filters : List(HidFilter) } -> Grant
	hid = |{ filters }| {
		grant = hid_grant(filters)
		GrantHost.grant(|| GrantHost.hid!(grant))
	}

	## Enable native clipboard write actions (`Ui.copy_button`, `Canvas.copy_button`,
	## `Clipboard.copy_canvas`, `Clipboard.copy_png_bytes`). Without this grant,
	## clipboard write requests return `NotGranted`.
	clipboard : Grant
	clipboard = GrantHost.grant(GrantHost.clipboard!)

	## Watch clipboard changes (`Clipboard.watch_changes`) and read clipboard text
	## or images (`Clipboard.read_text`, `Clipboard.read_image`). Without this
	## grant, clipboard watch and read requests return `NotGranted`, and the
	## linker omits clipboard listener and image-reader code from the executable.
	clipboard_read : Grant
	clipboard_read = GrantHost.grant(GrantHost.clipboard_read!)

	## Run external programs from worker tasks (`Cmd`). Unlike `http` and `tcp`,
	## this grant takes no allowlist: the app and every package it depends on can
	## run any program with any arguments as the current user. Without it, every
	## `Cmd` call returns `NotGranted`, and the linker omits process-spawning
	## code from the executable.
	cmd : Grant
	cmd = GrantHost.grant(GrantHost.cmd!)

	## Run interactive programs in a Windows pseudoconsole from worker tasks.
	## Every package the app uses can run arbitrary programs as the current
	## user. Grant this only to apps whose dependencies you trust.
	pty : Grant
	pty = GrantHost.grant(GrantHost.pty!)

	## Play packaged tracks, files already available to the app, and PCM
	## from worker tasks. Lets dependencies enumerate output devices.
	audio : Grant
	audio = GrantHost.grant(GrantHost.audio!)

	## Let worker tasks use SQLite in memory and in the app's database
	## directory. Other databases need a file or folder handle.
	sqlite : Grant
	sqlite = GrantHost.grant(GrantHost.sqlite!)

	## Let worker tasks open TCP connections (`Tcp`) to the `endpoints`
	## listed, and no others. Use the narrowest form that fits:
	##
	## - `Exact(host, port)`: a server you know. `host` is a DNS name, an
	##   IPv4 address, an IPv6 address (`"::1"` or `"[::1]"`) or
	##   `"localhost"`; case and a trailing dot do not matter.
	## - `AnyHostOn(port)`: any server, on one port, when the user names the
	##   server and the protocol fixes the port.
	## - `AnyEndpoint`: anything, for a general network tool.
	##
	## A connect is checked against the name as the task wrote it, before
	## any lookup: granting a name does not grant the addresses it
	## resolves to. A wildcard lets any code in the app, its dependencies
	## included, reach any host the machine can, with a target that may
	## come from untrusted data; `AnyHostOn(443)` lets code speak HTTPS by
	## hand, past the exact origins of `http`. List at most 64. The host
	## checks them at startup: a malformed or repeated endpoint stops the
	## app, naming the entry.
	tcp : { endpoints : List([Exact(Str, U16), AnyHostOn(U16), AnyEndpoint]) } -> Grant
	tcp = |{ endpoints }| {
		grant = tcp_grant(endpoints)
		GrantHost.grant(|| GrantHost.tcp!(grant))
	}

	## Enable the Windows notification area (system tray) icon, tray click events,
	## and cursor-anchored tray menu (`Tray`).
	tray : Grant
	tray = GrantHost.grant(GrantHost.tray!)

	## Enable Windows 11 toast notifications (`Notifications`) under the declared
	## AppUserModelID (`app_id`, 2 to 4 dot-separated ASCII segments such as
	## `"Acme.Notebook"`). The host validates `app_id` at startup and stops the
	## app if it is malformed.
	notifications : { app_id : Str } -> Grant
	notifications = |{ app_id }| {
		grant = app_id_grant(app_id)
		GrantHost.grant(|| GrantHost.notifications!(grant))
	}

	## Enable user-confirmed native Windows printing via `PrintDlgExW` (`Print`).
	print : Grant
	print = GrantHost.grant(GrantHost.print!)

	## Enforce a single running instance per Windows user session for `app_id`
	## (2 to 4 dot-separated ASCII segments) and forward subsequent launches
	## (custom protocol URIs and Explorer-opened files) to the primary instance
	## (`SingleInstance`). The host validates `app_id` at startup.
	single_instance : { app_id : Str } -> Grant
	single_instance = |{ app_id }| {
		grant = app_id_grant(app_id)
		GrantHost.grant(|| GrantHost.single_instance!(grant))
	}
}

## The TCP grant as the host's policy reads it (`host-policy`'s `tcp`).
tcp_grant : List([Exact(Str, U16), AnyHostOn(U16), AnyEndpoint]) -> List(U8)
tcp_grant = |endpoints| endpoints.fold(
	ServiceWire.put_u32([], endpoints.len().to_u32_wrap()),
	|bytes, endpoint| match endpoint {
		Exact(host, port) => ServiceWire.put_u32(ServiceWire.put_str(bytes.append(1), host), port.to_u32())
		AnyHostOn(port) => ServiceWire.put_u32(bytes.append(2), port.to_u32())
		AnyEndpoint => bytes.append(3)
	},
)

## The string grant (`app_id`) as the host's notifications and single-instance
## policies read it.
app_id_grant : Str -> List(U8)
app_id_grant = |app_id| ServiceWire.put_str([], app_id)

expect tcp_grant([Exact("a", 389), AnyHostOn(636), AnyEndpoint]) == [3, 0, 0, 0, 1, 1, 0, 0, 0, 97, 133, 1, 0, 0, 2, 124, 2, 0, 0, 3]
expect app_id_grant("Acme.App") == [8, 0, 0, 0, 'A', 'c', 'm', 'e', '.', 'A', 'p', 'p']

serial_grant : [AnyPort, Named(List(Str))] -> List(U8)
serial_grant = |scope| match scope {
	AnyPort => [1]
	Named(ports) => ports.fold(ServiceWire.put_u32([0], ports.len().to_u32_wrap()), ServiceWire.put_str)
}

hid_grant : List(Grants.HidFilter) -> List(U8)
hid_grant = |filters| filters.fold(
	ServiceWire.put_u32([], filters.len().to_u32_wrap()),
	|bytes, filter| {
		vendor = ServiceWire.put_u32(bytes, filter.vendor_id.to_u32())
		product = match filter.product_id {
			AnyProduct => vendor.append(0)
			Product(id) => ServiceWire.put_u32(vendor.append(1), id.to_u32())
		}
		match filter.usage_page {
			AnyPage => product.append(0)
			Page(id) => ServiceWire.put_u32(product.append(1), id.to_u32())
		}
	},
)

## Serial scope distinguishes the wildcard from length-prefixed COM names.
expect [serial_grant(AnyPort), serial_grant(Named(["COM3"]))] == [[1], [0, 1, 0, 0, 0, 4, 0, 0, 0, 'C', 'O', 'M', '3']]

## A HID filter preserves vendor, optional product and optional usage page.
expect hid_grant([{ vendor_id: 1, product_id: Product(2), usage_page: Page(3) }]) == [1, 0, 0, 0, 1, 0, 0, 0, 1, 2, 0, 0, 0, 1, 3, 0, 0, 0]
