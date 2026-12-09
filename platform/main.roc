## A native Windows platform driven by roc-signals. The Rust host applies
## the incremental command stream to Win32 controls and sends native events
## back to Roc. Each UI call runs on the window thread, and workers use
## separate Roc instances with platform-provided file effects.
##
## Engine, Layout, Wire, and Worker build on the released roc-signals engine
## package.
platform ""
	requires {
		[Store : st] for main : Engine.Program(st),
		native : Features.Config
	}
	exposes [Advanced, Clipboard, Cmd, Engine, Features, Files, Geometry, Layout, System, Tcp, Ui, Win, Wire, Worker]
	packages { engine: "https://github.com/lukewilliamboswell/roc-signals/releases/download/0.9.0/engine-89c4j6jKR5nMdnByvNgPPwJN8QZZJx22PJq2TpicHTcf.tar.zst" }
	provides {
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
		"roc_cmd_close_input": CmdHost.close_input!,
		"roc_cmd_kill": CmdHost.kill!,
		"roc_cmd_mint": CmdHost.mint!,
		"roc_cmd_output": CmdHost.output!,
		"roc_cmd_read": CmdHost.read!,
		"roc_cmd_spawn": CmdHost.spawn!,
		"roc_cmd_wait": CmdHost.wait!,
		"roc_cmd_write": CmdHost.write!,
		"roc_job_clock_monotonic": JobInputHost.monotonic!,
		"roc_job_clock_now": JobInputHost.now!,
		"roc_job_random_bytes": JobInputHost.random!,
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
		"roc_windows_register_clipboard": FeatureHost.clipboard!,
		"roc_windows_register_cmd": FeatureHost.cmd!,
		"roc_windows_register_direct3d": FeatureHost.direct3d!,
		"roc_windows_register_files": FeatureHost.files!,
		"roc_windows_register_grid": FeatureHost.grid!,
		"roc_windows_register_http": FeatureHost.http!,
		"roc_windows_register_image_codecs": FeatureHost.image_codecs!,
		"roc_windows_register_taskbar": FeatureHost.taskbar!,
		"roc_windows_register_tcp": FeatureHost.tcp!,
		"roc_windows_register_workers": FeatureHost.workers!,
	}
	targets: {
		inputs_dir: "targets/",
		x64mingw: { inputs: ["crt2.obj", "libhost.a", "windows.res", app, "runtime.lib"] },
		arm64mingw: { inputs: ["crt2.obj", "libhost.a", "windows.res", app, "runtime.lib"] },
	}

import engine.EngineHost
import Advanced
import Clipboard
import Cmd
import CmdHost
import Effects
import Engine
import FeatureHost
import Features
import Files
import FluentCollections
import FluentControls
import FluentDataGrid
import FluentLayout
import FluentOverlays
import FluentPickers
import Geometry
import Hosted
import JobInputHost
import Layout
import ProgramCore
import StreamHost
import System
import Tcp
import TcpHost
import Ui
import WaitHost
import Win
import Wire
import Worker
import WorkerRuntime

## One host call's result: the state (owned by the host until the next call),
## this turn's command bytes and the instance's work record (both owned
## by the host and passed back into the next call for reuse).
Step : { cmds : List(U8), state : Handle, work : List(U8) }

## The host keeps the boxed engine state between calls. It passes the box
## back to Roc without reading its contents.
Handle : Box(EngineHost.App(Store))

## The wire protocol version the engine speaks.
version_for_host : () -> U32
version_for_host = || (ProgramCore.driver(main)).version

## The program's declaration sections (2, 6, 10, 11, 12, 14 and 15), which tell
## the host what to read before mount: storage keys, media queries, the zone
## span, session keys, declared environment variables, the startup profile and
## the worker memory budget.
keys_for_host : () -> List(U8)
keys_for_host = || ((ProgramCore.driver(main)).keys)()

## The startup pass: run the app's `native` registrations in list order and
## answer each one's result byte. The host calls this once, on the window
## thread, before any other Roc code runs and before it mounts the app.
register_for_host! : () => List(U8)
register_for_host! = || FeatureHost.run_all!(native)

## Mount with the boot bytes the host read for those declarations.
init_for_host! : List(U8) => Step
init_for_host! = |boot| {
	(state, cmds, work) = ((ProgramCore.driver(main)).init)(boot)
	{ cmds, state: Box.box(state), work }
}

## Route an event (node id, handler number, payload bytes) through one
## turn, reusing the previous call's command and work buffers.
event_for_host : Handle, List(U8), List(U8), U32, U32, List(U8) -> Step
event_for_host = |boxed, buf, wbuf, node, handler, payload| {
	(next, cmds, work) = ((ProgramCore.driver(main)).event)(Box.unbox(boxed), buf, wbuf, node, handler, payload)
	{ cmds, state: Box.box(next), work }
}

## Route a handle-bearing event or service result (node id, handler number,
## record bytes, and staged handles) through one turn.
files_for_host : Handle, List(U8), List(U8), U32, U32, List(U8), List(Box(U64)) -> Step
files_for_host = |boxed, buf, wbuf, node, handler, record, blobs| {
	(next, cmds, work) = ((ProgramCore.driver(main)).handles)(Box.unbox(boxed), buf, wbuf, node, handler, record, blobs)
	{ cmds, state: Box.box(next), work }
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
