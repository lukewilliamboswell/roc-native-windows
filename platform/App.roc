import engine.Engine as Upstream
import Boot as HostBoot
import Effect
import Environment
import Program as HostProgram
import ProgramCore
import ServiceWire

## What Windows asks of the running app, and lifecycle/window commands.
##
## **When to use:** You need boot-time facts (`boot_storage`, `boot_env`,
## `boot_media`, `boot_url`), live environment snapshots, or window lifecycle
## commands (`App.title`, `App.quit`, `App.force_quit`).
## **Where to start:** Pass `App.ProgramProps` to `Signals.program_boot` or
## `Tea.program_boot`, or call `App.environment` for a fresh snapshot.
App := [].{

	## A Windows program bound to a runtime driver and its worker catalogue.
	Program(state) : HostProgram.ProgramValue(state)

	## Facts decoded for a boot-based first render or an environment result.
	Boot : HostBoot.Facts

	## Values read at boot are declared here; worker tasks are added with `with_workers`.
	ProgramProps : HostBoot.ProgramProps

	## The user's UTC offsets over an inclusive millisecond span.
	Zone : HostBoot.Zone

	## An environment variable declared for boot or live snapshot access.
	EnvVar : Str

	## UTC has no transitions and is valid for every I64 wall-clock timestamp.
	utc = HostBoot.utc

	## The boot value of a declared storage key, or `Missing` if it has none.
	boot_storage = HostBoot.boot_storage

	## The session draft read before mount, or `Missing` when that key was absent.
	boot_session = HostBoot.boot_session

	## The value of a declared environment variable at boot.
	boot_env = HostBoot.boot_env

	## The match state of a declared media query.
	boot_media = HostBoot.boot_media

	## A custom-scheme launch URL supplied by the host, or `NoUrl` for normal launch.
	boot_url = HostBoot.boot_url

	## Read a fresh sample of the declared boot facts.
	environment = Environment.snapshot

	## Why the host could not provide a fresh environment sample.
	EnvironmentError : Environment.Error

	## Subscribe to changes since boot. Read the initial match with `boot_media`.
	media_changes = Environment.media_changes

	## Check the default page with an empty boot sample at compile time.
	mounts = HostProgram.mounts

	## Set the application window title.
	title : Str -> Effect.Command
	title = |value| Effect.service_command({ kind: 102, payload: ServiceWire.put_str([], value), handles: [] })

	## Request a clean exit (runs window close handlers and leave guards).
	quit : () -> Effect.Command
	quit = || Effect.service_command({ kind: 232, payload: [], handles: [] })

	## Exit immediately without running close handlers or leave guards.
	force_quit : () -> Effect.Command
	force_quit = || Effect.service_command({ kind: 233, payload: [], handles: [] })
}

## Lifecycle commands encode their Windows service kinds cleanly.
expect {
	[(App.title("Hi"), 102.U8), (App.quit(), 232), (App.force_quit(), 233)]
		.all(
			|(command, kind)| {
				view = || Upstream.watch(Upstream.const({}), |_| [Effect.command(command)], Upstream.ignore({}))
				(_, batch, _) = (HostProgram.driver(ProgramCore.program(view)).init)([], [])
				match batch.find_first_index(|b| b == 33) {
					Ok(at) => batch.get(at + 1) == Ok(kind)
					Err(_) => Bool.False
				}
			},
		)
}
