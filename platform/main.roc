## Build desktop apps for Windows x64 and ARM64 in Roc.
##
## Import modules from the platform, for example `import pf.Ui`.
## Define `main` with `Engine.program` or `Engine.program_store`, build
## a window with `Ui.window` and export a `grants` configuration.
##
## Use `Grants.none` when the app needs no grants. Check each module's
## requirements before adding a capability with `Grants.use`. For example,
## a chart can draw without grants, but saving it through a Windows file
## dialog requires `Grants.files`.
platform ""
	requires {
		[Store : st] for main : Engine.Program(st),
		grants : Grants.Config
	}
	exposes [Advanced, Audio, Canvas, Charts, Clipboard, Cmd, Dashboard, Diagrams, Engine, Evidence, Files, Format, Forms, GeoMap, Grants, Hid, Notifications, Plots, Print, Pty, Reports, Serial, SingleInstance, Sqlite, System, SystemFacts, Tcp, Telemetry, Tray, Ui, Video, Viz, Worker]
	packages {
		engine: "https://github.com/lukewilliamboswell/roc-signals/releases/download/0.11.0/engine-8VU7TTHm1Q4G4MsnVS2ZKHidEghvXSqzPVj4VHMB8gCC.tar.zst",
		layout: "https://github.com/lukewilliamboswell/roc-graph-layout/releases/download/0.4.0/layout-21Hp5xxSFLU3WN25NxREEzxZ8JHqEBTt9j3VNRJkLCL4.tar.zst",
	}
	provides {
		"roc_engine_answer": answer_for_host,
		"roc_engine_ask": ask_for_host!,
		"roc_engine_drop": drop_for_host,
		"roc_engine_event": event_for_host,
		"roc_engine_files": files_for_host,
		"roc_engine_forget": forget_for_host,
		"roc_engine_init": init_for_host!,
		"roc_engine_keys": keys_for_host,
		"roc_engine_prepare": prepare_for_host!,
		"roc_engine_register": register_for_host!,
		"roc_engine_version": version_for_host,
		"roc_engine_work": work_for_host!,
	}
	hosted {
		"roc_audio_box": AudioHost.boxed!,
		"roc_audio_open": AudioHost.open!,
		"roc_audio_write": AudioHost.write!,
		"roc_cmd_close_input": CmdHost.close_input!,
		"roc_cmd_kill": CmdHost.kill!,
		"roc_cmd_mint": CmdHost.mint!,
		"roc_cmd_output": CmdHost.output!,
		"roc_cmd_read": CmdHost.read!,
		"roc_cmd_spawn": CmdHost.spawn!,
		"roc_cmd_wait": CmdHost.wait!,
		"roc_cmd_write": CmdHost.write!,
		"roc_device_box": DeviceHost.boxed!,
		"roc_hid_run": DeviceHost.hid!,
		"roc_job_clock_monotonic": JobInputHost.monotonic!,
		"roc_job_clock_now": JobInputHost.now!,
		"roc_job_label_widths": JobInputHost.label_widths!,
		"roc_job_random_bytes": JobInputHost.random!,
		"roc_pty_kill": PtyHost.kill!,
		"roc_pty_mint": PtyHost.mint!,
		"roc_pty_read": PtyHost.read!,
		"roc_pty_resize": PtyHost.resize!,
		"roc_pty_spawn": PtyHost.spawn!,
		"roc_pty_wait": PtyHost.wait!,
		"roc_pty_write": PtyHost.write!,
		"roc_pty_writer": PtyHost.writer!,
		"roc_serial_run": DeviceHost.serial!,
		"roc_sqlite_box": SqliteHost.boxed!,
		"roc_sqlite_open": SqliteHost.open!,
		"roc_sqlite_run": SqliteHost.run!,
		"roc_stream_emit": StreamHost.emit!,
		"roc_task_append": Hosted.append!,
		"roc_task_append_file": Hosted.append_file!,
		"roc_task_finish": Hosted.finish!,
		"roc_task_mint": Hosted.mint!,
		"roc_task_open": Hosted.open!,
		"roc_task_read": Hosted.read!,
		"roc_task_size": Hosted.size!,
		"roc_tcp_box": TcpHost.boxed!,
		"roc_tcp_close": TcpHost.close!,
		"roc_tcp_connect": TcpHost.connect!,
		"roc_tcp_read": TcpHost.read!,
		"roc_tcp_read_line": TcpHost.read_line!,
		"roc_tcp_start_tls": TcpHost.start_tls!,
		"roc_tcp_write": TcpHost.write!,
		"roc_wait_sleep": WaitHost.sleep!,
		"roc_windows_register_audio": GrantHost.audio!,
		"roc_windows_register_clipboard": GrantHost.clipboard!,
		"roc_windows_register_clipboard_read": GrantHost.clipboard_read!,
		"roc_windows_register_cmd": GrantHost.cmd!,
		"roc_windows_register_direct3d": GrantHost.direct3d!,
		"roc_windows_register_files": GrantHost.files!,
		"roc_windows_register_hid": GrantHost.hid!,
		"roc_windows_register_http": GrantHost.http!,
		"roc_windows_register_image_codecs": GrantHost.image_codecs!,
		"roc_windows_register_notifications": GrantHost.notifications!,
		"roc_windows_register_print": GrantHost.print!,
		"roc_windows_register_pty": GrantHost.pty!,
		"roc_windows_register_serial": GrantHost.serial!,
		"roc_windows_register_single_instance": GrantHost.single_instance!,
		"roc_windows_register_sqlite": GrantHost.sqlite!,
		"roc_windows_register_taskbar": GrantHost.taskbar!,
		"roc_windows_register_tcp": GrantHost.tcp!,
		"roc_windows_register_telemetry": GrantHost.telemetry!,
		"roc_windows_register_tray": GrantHost.tray!,
		"roc_windows_register_video": GrantHost.video!,
		"roc_windows_register_workers": GrantHost.workers!,
	}
	targets: {
		inputs_dir: "targets/",
		x64mingw: { inputs: ["crt2.obj", "libhost.a", "windows.res", app, "runtime.lib"] },
		arm64mingw: { inputs: ["crt2.obj", "libhost.a", "windows.res", app, "runtime.lib"] },
	}

import engine.EngineHost
import Advanced
import Audio
import AudioHost
import Canvas
import Charts
import Clipboard
import Cmd
import CmdHost
import Dashboard
import DeviceHost
import Diagrams
import Effects
import Engine
import Evidence
import Files
import FluentCollections
import FluentControls
import FluentDataGrid
import FluentLayout
import FluentOverlays
import FluentPickers
import Format
import Forms
import GeoMap
import GrantHost
import Grants
import Hid
import Hosted
import JobInputHost
import Notifications
import Plots
import Print
import ProgramCore
import Pty
import PtyHost
import Reports
import Serial
import SingleInstance
import StreamHost
import System
import Sqlite
import SqliteHost
import SystemFacts
import Tcp
import TcpHost
import Telemetry
import Tray
import Ui
import Video
import Viz
import WaitHost
import Worker
import WorkerRuntime

## One host call's result: the state (owned by the host until the next call),
## this turn's command bytes and the instance's work record (both owned
## by the host and passed back into the next call for reuse).
Step : { cmds : List(U8), state : Handle, work : List(U8) }

## The host owns one opaque box containing the store as plain Roc data and
## the site tree beside it. The host neither inspects nor shares either part.
Handle : Box({ store : Store, sites : Box(Iter(EngineHost.Sites(Store))) })

## The handle over the state the host keeps until its next call.
hold : EngineHost.App(Store) -> Handle
hold = |engine| {
	(store, sites) = EngineHost.split(engine)
	Box.box({
		store,
		sites: Box.box(
			Iter.custom(
				Some(sites),
				Ok(1),
				|seed|
					match seed {
						Some(state) => Ok((state, None))
						None => Err(NoMore)
					},
			),
		),
	})
}

## The state a handle holds; the host passes each handle back once.
release : Handle -> EngineHost.App(Store)
release = |handle| {
	{ store, sites } = Box.unbox(handle)
	match Box.unbox(sites).next() {
		One({ item, rest: _ }) => EngineHost.join(store, item)
		_ => crash "internal: the host passed an engine handle whose state was already taken"
	}
}

## The wire protocol version the engine speaks.
version_for_host : () -> U32
version_for_host = || (ProgramCore.driver(main)).version

## The program's declaration sections (2, 6, 10, 11, 12, 14, 15 and 16), which tell
## the host what to read before mount: storage keys, media queries, the zone
## span, session keys, declared environment variables, the startup profile,
## the worker memory budget, and launch URL schemes / file handling.
keys_for_host : () -> List(U8)
keys_for_host = || ((ProgramCore.driver(main)).keys)()

## The startup pass: run the app's `grants` registrations in list order and
## answer each one's result byte. The host calls this once, on the window
## thread, before any other Roc code runs and before it mounts the app.
register_for_host! : () => List(U8)
register_for_host! = || GrantHost.run_all!(grants)

## Mount with the boot bytes and staged launch file handles the host prepared.
init_for_host! : List(U8), List(Box(U64)) => Step
init_for_host! = |boot, launch_handles| {
	(state, cmds, work) = ProgramCore.init_with_handles(main, boot, launch_handles)
	{ cmds, state: hold(state), work }
}

## Route an event (node id, handler number, payload bytes) through one
## turn, reusing the previous call's command and work buffers.
event_for_host : Handle, List(U8), List(U8), U32, U32, List(U8) -> Step
event_for_host = |boxed, buf, wbuf, node, handler, payload| {
	(next, cmds, work) = EngineHost.deliver_event(release(boxed), buf, wbuf, node, handler, payload)
	{ cmds, state: hold(next), work }
}

## Route a handle-bearing UI event (node id, handler number, record bytes,
## and staged handles) through one turn.
files_for_host : Handle, List(U8), List(U8), U32, U32, List(U8), List(Box(U64)) -> Step
files_for_host = |boxed, buf, wbuf, node, handler, record, blobs| {
	(next, cmds, work) = EngineHost.deliver_handles(release(boxed), buf, wbuf, node, handler, record, blobs)
	{ cmds, state: hold(next), work }
}

## Route a service answer (64-bit request id, record bytes, and staged
## handles) through one turn.
answer_for_host : Handle, List(U8), List(U8), U64, List(U8), List(Box(U64)) -> Step
answer_for_host = |boxed, buf, wbuf, id, record, blobs| {
	(next, cmds, work) = ProgramCore.deliver_answer(main, release(boxed), buf, wbuf, { id, record, handles: blobs })
	{ cmds, state: hold(next), work }
}

## A worker instance's job: run the task named in the payload (`name:str
## input:rest`) with the handles the host minted for the job's files, which
## move into Roc with the call, and return its answer, `n:u32 (token:u64)*
## output:rest`.
work_for_host! : List(U8), List(Box(U64)) => List(U8)
work_for_host! = |payload, handles| WorkerRuntime.work!(ProgramCore.workers(main), Effects.job, payload, handles)

## A worker instance's preparation: run the preparation named in
## `prep:str init:rest` with the handles of its files and return the state the
## instance keeps.
prepare_for_host! : List(U8), List(Box(U64)) => Box(WorkerRuntime.Kept)
prepare_for_host! = |payload, handles| Box.box(WorkerRuntime.work_prepare!(ProgramCore.workers(main), Effects.job, payload, handles))

## A job of a preparation's task on the held state; the state moves in and
## back out with the job's answer.
ask_for_host! : Box(WorkerRuntime.Kept), List(U8), List(Box(U64)) => { held : Box(WorkerRuntime.Kept), out : List(U8) }
ask_for_host! = |boxed, payload, handles| {
	state = Box.unbox(boxed)
	out = WorkerRuntime.work_ask!(state, payload, handles)
	{ held: Box.box(state), out }
}

## Let go of the held state: the instance evicts it or prepares another.
forget_for_host : Box(WorkerRuntime.Kept) -> {}
forget_for_host = |_boxed| {}

## Teardown: the state and both buffers are released with the call.
drop_for_host : Handle, List(U8), List(U8) -> {}
drop_for_host = |_boxed, _buf, _wbuf| {}
