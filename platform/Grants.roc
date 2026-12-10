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

	## Keep the configuration as data, so composing it is pure.
	use : List(Grant) -> Config
	use = |grants| GrantHost.config(grants)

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

	## Copy text from a native Copy button.
	clipboard : Grant
	clipboard = GrantHost.grant(GrantHost.clipboard!)

	## Enable editable data grids and their UI Automation providers.
	grid : Grant
	grid = GrantHost.grant(GrantHost.grid!)

	## Run other programs from worker tasks (`Cmd`). It carries no
	## grant: with it the app may run any program, with any arguments, as
	## the user running the app, and so may every package the app depends
	## on. Without it no `Cmd` call starts a process, and the executable
	## does not contain the code that could.
	cmd : Grant
	cmd = GrantHost.grant(GrantHost.cmd!)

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

expect tcp_grant([Exact("a", 389), AnyHostOn(636), AnyEndpoint]) == [3, 0, 0, 0, 1, 1, 0, 0, 0, 97, 133, 1, 0, 0, 2, 124, 2, 0, 0, 3]
