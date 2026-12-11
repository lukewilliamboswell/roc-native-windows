## The platform side of `Grants`: the opaque grant types, the host's
## registration functions, and the pass that runs them. The platform does not
## expose this module, so app code can neither build a grant nor run one; it
## can only choose among those `Grants` builds.
GrantHost := [].{

	## One capability grant: the call to that capability's own host function,
	## with any scoped policy it carries. Wrapping each capability's own
	## function, and not a tag union of all capabilities or one shared
	## dispatch, keeps the host code of an ungranted capability out of the
	## executable.
	Grant :: { register! : () => U8 }

	## The app's `grants` configuration.
	Config :: { grants : List(Grant) }

	grant : (() => U8) -> Grant
	grant = |register!| { register!: register! }

	config : List(Grant) -> Config
	config = |grants| { grants: grants }

	## Run each grant registration in list order and answer the byte each returned.
	run_all! : Config => List(U8)
	run_all! = |configured| {
		var $codes = []
		for entry in configured.grants {
			$codes = $codes.append((entry.register!)())
		}
		$codes
	}

	## The host's registration functions, one per capability. Each answers 0
	## when it registered its capability, 1 when it was already registered, 2
	## when its grant is invalid, and 254 outside the startup pass
	## (`docs/allocations.adoc`). The host names the entry when it stops
	## startup.
	audio! : () => U8
	clipboard! : () => U8
	clipboard_read! : () => U8
	cmd! : () => U8
	direct3d! : () => U8
	files! : () => U8
	hid! : List(U8) => U8
	serial! : List(U8) => U8

	## Takes the granted origins: a 32-bit count, then each origin as
	## `ServiceWire.put_str` writes it.
	http! : List(U8) => U8
	image_codecs! : () => U8

	## Takes the granted AppUserModelID: `ServiceWire.put_str([], app_id)`.
	notifications! : List(U8) => U8
	print! : () => U8
	pty! : () => U8

	## Takes the granted application identity: `ServiceWire.put_str([], app_id)`.
	single_instance! : List(U8) => U8
	sqlite! : () => U8
	taskbar! : () => U8

	## Takes the granted endpoints: a 32-bit count, then each endpoint as a
	## tag byte (1 `Exact`, then the host as `ServiceWire.put_str` writes it
	## and the port as a 32-bit number; 2 `AnyHostOn`, then the port; 3
	## `AnyEndpoint`).
	tcp! : List(U8) => U8
	telemetry! : () => U8
	tray! : () => U8
	video! : () => U8
	workers! : () => U8
}
