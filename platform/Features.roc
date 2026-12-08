import FeatureHost

## Native libraries the app asks the host to register before mounting its UI.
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

	## Enable native HTTP transport. The app manifest still controls origins.
	http : Registration
	http = FeatureHost.registration(FeatureHost.http!)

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
}
