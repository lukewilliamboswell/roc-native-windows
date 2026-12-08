## The platform side of `Win.Features`: the opaque registration types, the
## host's registration functions, and the pass that runs them. The platform
## does not expose this module, so app code can neither build a
## registration nor run one; it can only choose among those `Features`
## builds.
FeatureHost := [].{

	## One feature's registration: the call to that feature's own host
	## function, with any grant it carries. Wrapping each feature's own
	## function, and not a tag union of all features or one shared dispatch,
	## keeps the host code of a feature the app does not list out of the
	## executable.
	Registration :: { register! : () => U8 }

	## The app's `native` configuration.
	Config :: { registrations : List(Registration) }

	registration : (() => U8) -> Registration
	registration = |register!| { register!: register! }

	config : List(Registration) -> Config
	config = |registrations| { registrations: registrations }

	## Run each registration in list order and answer the byte each returned.
	run_all! : Config => List(U8)
	run_all! = |configured| {
		var $codes = []
		for entry in configured.registrations {
			$codes = $codes.append((entry.register!)())
		}
		$codes
	}

	## The host's registration functions, one per feature. Each answers 0
	## when it registered its feature, 1 when the feature was already
	## registered, 2 when its grant is invalid, and 254 outside the startup
	## pass (`docs/internal/allocations.adoc`). The host names the entry when
	## it stops startup.
	clipboard! : () => U8
	cmd! : () => U8
	direct3d! : () => U8
	files! : () => U8
	grid! : () => U8

	## Takes the granted origins: a 32-bit count, then each origin as
	## `ServiceWire.put_str` writes it.
	http! : List(U8) => U8
	image_codecs! : () => U8
	taskbar! : () => U8

	## Takes the granted endpoints: a 32-bit count, then each endpoint as a
	## tag byte (1 `Exact`, then the host as `ServiceWire.put_str` writes
	## it and the port as a 32-bit number; 2 `AnyHostOn`, then the port; 3
	## `AnyEndpoint`).
	tcp! : List(U8) => U8
	workers! : () => U8
}
