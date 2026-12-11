//! The grant registration is the only reference to this launcher.
//! ConPTY needs synchronous pipe ends. The host ends remain overlapped so
//! the same reactor can drain output while Windows blocks in Resize or Close.

use super::super::{launch::*, process::Shared};
use super::{Console, Session};
use crate::effects::reactor::reactor;
use host_cmd::{Consumer, Pipes, Stderr, request::Request};
use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
use std::ptr::{null, null_mut};
use std::sync::{Arc, mpsc};
use windows_sys::Win32::System::Console::{
    COORD, ClosePseudoConsole, CreatePseudoConsole, HPCON, ResizePseudoConsole,
};
use windows_sys::Win32::System::Threading::{
    CREATE_UNICODE_ENVIRONMENT, CreateProcessW, EXTENDED_STARTUPINFO_PRESENT,
    PROC_THREAD_ATTRIBUTE_JOB_LIST, PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, PROCESS_INFORMATION,
    STARTF_USESTDHANDLES, STARTUPINFOEXW, UpdateProcThreadAttribute,
};

struct Pseudoconsole(HPCON);

impl Drop for Pseudoconsole {
    fn drop(&mut self) {
        // SAFETY: This thread alone owns the console and all resizes have returned.
        unsafe { ClosePseudoConsole(self.0) };
    }
}

impl Pseudoconsole {
    fn serve(self, requests: mpsc::Receiver<Console>) {
        while let Ok(Console::Resize(size, operation)) = requests.recv() {
            // SAFETY: The console is live until this loop ends.
            let result = unsafe { ResizePseudoConsole(self.0, size) };
            operation.complete(if result < 0 {
                Err(result as u32)
            } else {
                Ok(0)
            });
        }
    }
}

pub(super) fn start(request: &Request, size: COORD) -> Result<Session, Refused> {
    let Prepared {
        application,
        mut command_line,
        environment,
        cwd,
    } = prepare(request)?;
    let parent = APP_JOB.as_ref().map_err(|&e| unavailable(e))?;
    let job = kill_on_close_job().map_err(unavailable)?;
    let jobs = [parent.as_raw_handle(), job.as_raw_handle()];
    let input = Pipe::outbound().map_err(unavailable)?;
    let output = Pipe::inbound().map_err(unavailable)?;
    for pipe in [&input, &output] {
        reactor()
            .associate(pipe.ours.as_raw_handle())
            .map_err(unavailable)?;
    }
    let mut handle = 0;
    // SAFETY: Both synchronous endpoints are live for the call. ConPTY duplicates them.
    let result = unsafe {
        CreatePseudoConsole(
            size,
            input.child.as_raw_handle(),
            output.child.as_raw_handle(),
            0,
            &mut handle,
        )
    };
    if result < 0 {
        return Err(unavailable(result as u32));
    }
    let console = Pseudoconsole(handle);
    drop(input.child);
    drop(output.child);
    let mut attributes = Attributes::new(2).map_err(unavailable)?;
    attributes
        .set(PROC_THREAD_ATTRIBUTE_JOB_LIST, &jobs)
        .map_err(unavailable)?;
    // SAFETY: This attribute takes HPCON itself, not its address. Both jobs
    // and the console stay alive through CreateProcessW.
    if unsafe {
        UpdateProcThreadAttribute(
            attributes.as_ptr(),
            0,
            PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE as usize,
            handle as *const _,
            size_of::<HPCON>(),
            null_mut(),
            null(),
        )
    } == 0
    {
        return Err(unavailable(last_error()));
    }
    let mut startup = STARTUPINFOEXW::default();
    startup.StartupInfo.cb = size_of::<STARTUPINFOEXW>() as u32;
    // Explicit null standard handles let Windows attach console handles
    // even when the parent streams were redirected by a launcher.
    startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    startup.lpAttributeList = attributes.as_ptr();
    let mut info = PROCESS_INFORMATION::default();
    // The console thread closes on creation failure, on session drop or at
    // child exit. ClosePseudoConsole can flush output and wait for a read.
    let (sender, receiver) = mpsc::channel();
    std::thread::Builder::new()
        .name("ConPTY".into())
        .spawn(move || console.serve(receiver))
        .map_err(|e| unavailable(e.raw_os_error().unwrap_or_default() as u32))?;
    // SAFETY: Validated UTF-16 buffers outlive the call. The job list and
    // pseudoconsole are attached before the first instruction runs.
    let created = unsafe {
        CreateProcessW(
            application.as_ptr(),
            command_line.as_mut_ptr(),
            null(),
            null(),
            0,
            CREATE_UNICODE_ENVIRONMENT | EXTENDED_STARTUPINFO_PRESENT,
            environment
                .as_ref()
                .map_or(null(), |block| block.as_ptr().cast()),
            cwd.as_ref().map_or(null(), |dir| dir.as_ptr()),
            &startup.StartupInfo,
            &mut info,
        )
    };
    if created == 0 {
        return Err(unavailable(last_error()));
    }
    // SAFETY: Successful CreateProcessW transferred both handles.
    let process = unsafe { OwnedHandle::from_raw_handle(info.hProcess) };
    drop(unsafe { OwnedHandle::from_raw_handle(info.hThread) });
    let launched = Launched {
        process,
        job,
        stdin: Some(input.ours),
        stdout: Some(output.ours),
        stderr: None,
        pipes: Pipes::new(
            Consumer::Stream {
                capacity: host_cmd::pipes::STREAM_CAPACITY,
            },
            Stderr::MergeStdout,
        ),
    };
    let close = sender.clone();
    let shared = Shared::start_with_exit(
        launched,
        None,
        Some(Box::new(move || {
            let _ = close.send(Console::Close);
        })),
    )
    .map_err(unavailable)?;
    Ok(Session::Live {
        shared,
        sender,
        resize: Arc::default(),
    })
}
