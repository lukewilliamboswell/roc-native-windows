import FeatureHost
import ServiceWire

## Native libraries the app asks the host to register before mounting its
## UI, with the grants that limit what they may reach.
Features := [].{

	## One feature's registration. Only `Win.Features` builds one, so a
	## registration in `native` is always one of these.
	Registration : FeatureHost.Registration

	## The app's `native` configuration.
	Config : FeatureHost.Config

	## Keep the configuration as data, so composing it is pure.
	use : List(Registration) -> Config
	use = |registrations| FeatureHost.config(registrations)

	## Enable Direct3D shader views. The host creates the device on first use.
	direct3d : Registration
	direct3d = FeatureHost.registration(FeatureHost.direct3d!)

	## Enable native HTTP transport to exactly the `origins` listed, and no
	## others. An origin is a scheme, an ASCII DNS name or IPv4 address, and
	## an optional port, such as `"https://api.example.com"` or
	## `"http://127.0.0.1:8080"`; an omitted port is the scheme's default.
	## List at most 64. The host checks them at startup: a malformed or
	## repeated origin stops the app, naming the entry.
	http : { origins : List(Str) } -> Registration
	http = |{ origins }| {
		grant = origins.fold(ServiceWire.put_u32([], origins.len().to_u32_wrap()), ServiceWire.put_str)
		FeatureHost.registration(|| FeatureHost.http!(grant))
	}

	## Decode packaged and selected PNG, JPEG, and BMP images.
	image_codecs : Registration
	image_codecs = FeatureHost.registration(FeatureHost.image_codecs!)

	## Enable native file and folder dialogs, drops, and file operations.
	files : Registration
	files = FeatureHost.registration(FeatureHost.files!)

	## Run app-declared tasks on background Roc workers.
	workers : Registration
	workers = FeatureHost.registration(FeatureHost.workers!)

	## Publish progress on the app's Windows taskbar button.
	taskbar : Registration
	taskbar = FeatureHost.registration(FeatureHost.taskbar!)

	## Copy text from a native Copy button.
	clipboard : Registration
	clipboard = FeatureHost.registration(FeatureHost.clipboard!)

	## Enable editable data grids and their UI Automation providers.
	grid : Registration
	grid = FeatureHost.registration(FeatureHost.grid!)

	## Run other programs from worker tasks (`Win.Cmd`). It carries no
	## grant: with it the app may run any program, with any arguments, as
	## the user running the app, and so may every package the app depends
	## on. Without it no `Cmd` call starts a process, and the executable
	## does not contain the code that could.
	cmd : Registration
	cmd = FeatureHost.registration(FeatureHost.cmd!)
}
