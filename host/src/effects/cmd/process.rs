//! A running child: the process kind of the handle heap, and the I/O the
//! host does for it while the job that holds it waits.
//!
//! A process is an exclusive resource (kind 40): it moves when a request
//! or an answer carries it, like a connection. Its slot holds a
//! [`Process`], empty from `roc_cmd_mint` until `spawn!` fills it. What
//! the kernel and the reactor touch lives in one [`Shared`] on the host
//! heap: the process and job handles, our ends of the pipes, and the
//! `host_cmd::Pipes` buffers. Each operation in flight (a pipe read, a
//! write, the exit bridge) holds a reference on it, so nothing the kernel
//! may still write to is freed before its completion is dequeued.
//!
//! The host drains stdout and stderr itself, whether or not the job reads:
//! while a buffer has room one read is posted on its pipe, and its
//! completion, on the reactor thread, posts the next. A job that reads or
//! waits checks the state under its lock and, if nothing is ready, parks
//! through the wait primitive; any completion that changes the state wakes
//! it. Nothing owned lives on the job's fiber across a park: a stop frees
//! the fiber without unwinding it.
//!
//! The destructor ends the process and everything it started, by
//! terminating the process's own job object, and never blocks.

use super::launch::Launched;
use super::simulated::Sim;
use super::{CLOSED, UNAVAILABLE, WRONG_CONTEXT};
use crate::effects::handles::{heap, memory};
use crate::effects::preempt;
use crate::effects::reactor::{IoOp, IoTarget, Waiter, reactor};
use crate::effects::workers::with_job_run;
use crate::spec::io::RunLog;
use host_cmd::{Pipes, Stream, Taken};
use host_handles::slot::{Destroy, KindSpec, Sharing};
use host_handles::table::KindTable;
use host_handles::token::{Kind, Token};
use host_reactor::wait::WakeCause;
use std::ffi::c_void;
use std::os::windows::io::{AsRawHandle, OwnedHandle};
use std::ptr::null_mut;
use std::sync::atomic::{AtomicIsize, Ordering};
use std::sync::{Arc, LazyLock, Mutex, MutexGuard, PoisonError};
use windows_sys::Win32::Foundation::{
    ERROR_BROKEN_PIPE, ERROR_HANDLE_EOF, ERROR_IO_PENDING, ERROR_NO_DATA, GetLastError, HANDLE,
};
use windows_sys::Win32::Storage::FileSystem::{ReadFile, WriteFile};
use windows_sys::Win32::System::IO::CancelIoEx;
use windows_sys::Win32::System::JobObjects::TerminateJobObject;
use windows_sys::Win32::System::Threading::{
    CloseThreadpoolWait, CreateThreadpoolWait, GetExitCodeProcess, PTP_CALLBACK_INSTANCE, PTP_WAIT,
    SetThreadpoolWait,
};

/// The process kind (kind 40).
pub(crate) const KIND: Kind = Kind(40);
/// Live processes the app may hold at once, process-wide. Past it,
/// `spawn!` and `output!` answer `TooManyProcesses`.
pub(crate) const APP_CAP: u32 = 1024;
/// Live processes one job attempt or request may hold.
pub(crate) const JOB_CAP: u32 = 64;
/// The exit code `kill!` and a stop give the process.
pub(crate) const KILLED_EXIT_CODE: u32 = 1;

const TAG_STDOUT: u32 = 0;
const TAG_STDERR: u32 = 1;
const TAG_WRITE: u32 = 2;
const TAG_EXIT: u32 = 3;

/// The table of processes. Made on first use, by the `Cmd` registration
/// or a launch, so an app without `Cmd` registers no process kind and
/// links none of this (D11).
pub(crate) static TABLE: LazyLock<Arc<KindTable<Process>>> = LazyLock::new(|| {
    let table = Arc::new(KindTable::new(
        KindSpec {
            kind: KIND,
            global_cap: APP_CAP,
            per_owner_cap: JOB_CAP,
            sharing: Sharing::Exclusive,
            // The pipe buffers are bounded per process (`host_cmd::pipes`).
            resource_byte_cap: 0,
        },
        memory(),
    ));
    heap().register(table.clone());
    table
});

/// A process slot's resource: empty until `spawn!` started a child in it.
pub(crate) struct Process {
    child: Option<Child>,
}

/// The child in a process slot: a real one, or in a spec, one the process
/// simulator plays (`super::simulated`). Both are exclusive and move the
/// same way.
#[derive(Clone)]
pub(crate) enum Child {
    Real(Arc<Shared>),
    Simulated(Arc<Sim>),
}

/// Which side owns a process slot, without holding any `Arc` on the fiber stack
/// across a park (Rule R2).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ChildKind {
    Real,
    Simulated,
}

impl Process {
    pub(crate) fn empty() -> Self {
        Process { child: None }
    }
}

impl Destroy for Process {
    /// End the child and its descendants. Runs on the reaper; never blocks.
    fn destroy(self: Box<Self>) {
        match self.child {
            Some(Child::Real(shared)) => shared.terminate(),
            Some(Child::Simulated(sim)) => sim.kill(),
            None => {}
        }
    }
}

enum Writing {
    /// No write in flight.
    Idle,
    /// A write is in flight.
    Pending,
    /// The last write finished: everything written, or this Windows error.
    Done(Result<(), u32>),
}

pub(crate) struct State {
    pub(crate) pipes: Pipes,
    /// Our end of the child's input; `None` once closed, and for `output!`,
    /// whose child reads the NUL device.
    stdin: Option<OwnedHandle>,
    writing: Writing,
    /// The direct child's exit code, once it exited.
    pub(crate) exit: Option<u32>,
    // A split terminal can have an output reader and an input writer parked at once.
    waiter: Option<Waiter>,
    writer: Option<Waiter>,
    on_exit: Option<Box<dyn FnOnce() + Send>>,
}

/// What the kernel, the reactor and the job share for one child.
pub(crate) struct Shared {
    process: OwnedHandle,
    /// The job object of this child alone, nested in the app's: ending it
    /// ends the child and everything the child started. Kill-on-close, so
    /// it also ends them when the last reference goes.
    job: OwnedHandle,
    stdout: Option<OwnedHandle>,
    stderr: Option<OwnedHandle>,
    /// The thread-pool wait of the exit bridge, until the exit is seen.
    exit_wait: AtomicIsize,
    state: Mutex<State>,
    /// `record-fixtures`: where what the child does is written.
    record: Option<Arc<Mutex<RunLog>>>,
}

impl Shared {
    pub(crate) fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Start the host's side of a child `launch` started: post the first
    /// reads and the exit bridge. The pipes are already associated with the
    /// reactor.
    pub(crate) fn start(
        launched: Launched,
        record: Option<Arc<Mutex<RunLog>>>,
    ) -> Result<Arc<Self>, u32> {
        Self::start_with_exit(launched, record, None)
    }

    pub(super) fn start_with_exit(
        launched: Launched,
        record: Option<Arc<Mutex<RunLog>>>,
        on_exit: Option<Box<dyn FnOnce() + Send>>,
    ) -> Result<Arc<Self>, u32> {
        let shared = Arc::new(Shared {
            process: launched.process,
            job: launched.job,
            stdout: launched.stdout,
            stderr: launched.stderr,
            record,
            exit_wait: AtomicIsize::new(0),
            state: Mutex::new(State {
                pipes: launched.pipes,
                stdin: launched.stdin,
                writing: Writing::Idle,
                exit: None,
                waiter: None,
                writer: None,
                on_exit,
            }),
        });
        shared.watch_exit()?;
        shared.pump(&mut shared.lock());
        Ok(shared)
    }

    /// Bridge the process's exit to the reactor: a thread-pool wait on the
    /// process handle, whose callback posts the exit op to the port. The op
    /// holds a reference on `self` until the reactor takes it.
    fn watch_exit(self: &Arc<Self>) -> Result<(), u32> {
        let op = IoOp::new(TAG_EXIT, Vec::new(), self.clone()).into_raw();
        // SAFETY: The callback receives `op` and posts it exactly once.
        let wait =
            unsafe { CreateThreadpoolWait(Some(exit_callback), op.cast(), std::ptr::null()) };
        if wait == 0 {
            // SAFETY: Reads this thread's last error; `op` was never handed
            // to the thread pool.
            let error = unsafe { GetLastError() };
            drop(unsafe { IoOp::from_raw(op) });
            return Err(error);
        }
        // Stored before the wait is armed, so the exit completion finds it.
        self.exit_wait.store(wait, Ordering::Release);
        // SAFETY: Arms the wait on the process handle, which `self` keeps
        // open until the exit op (which holds `self`) is dequeued.
        unsafe { SetThreadpoolWait(wait, self.process.as_raw_handle(), std::ptr::null()) };
        Ok(())
    }

    /// Post a read on each pipe whose buffer has room and has none posted.
    /// Called under the state lock after every change.
    fn pump(self: &Arc<Self>, state: &mut State) {
        for (stream, handle, tag) in [
            (Stream::Stdout, &self.stdout, TAG_STDOUT),
            (Stream::Stderr, &self.stderr, TAG_STDERR),
        ] {
            let Some(handle) = handle else { continue };
            let Some(ask) = state.pipes.next_read(stream) else {
                continue;
            };
            let op = IoOp::new(tag, vec![0; ask], self.clone()).into_raw();
            // SAFETY: `op` is live until its packet is dequeued; `handle` is
            // ours, overlapped and associated with the reactor's port, and
            // stays open while `op` holds `self`.
            let ok = unsafe {
                ReadFile(
                    handle.as_raw_handle(),
                    IoOp::buffer_of(op),
                    ask as u32,
                    null_mut(),
                    op,
                )
            };
            if ok == 0 {
                // SAFETY: Reads this thread's last error.
                let error = unsafe { GetLastError() };
                if error != ERROR_IO_PENDING {
                    // No packet will come for a call that failed at once.
                    // SAFETY: As above.
                    drop(unsafe { IoOp::from_raw(op) });
                    read_failed(&mut state.pipes, stream, error);
                }
            }
        }
    }

    /// The direct child's process id.
    #[cfg(test)]
    pub(crate) fn pid(&self) -> u32 {
        // SAFETY: Reads the id of our own process handle.
        unsafe { windows_sys::Win32::System::Threading::GetProcessId(self.process.as_raw_handle()) }
    }

    /// Ask the child and its descendants to end. Never blocks.
    pub(crate) fn kill(&self) {
        self.log(RunLog::killed);
        // SAFETY: `job` is our open job object.
        unsafe { TerminateJobObject(self.job.as_raw_handle(), KILLED_EXIT_CODE) };
    }

    /// Write to the recorder's log, when `record-fixtures` runs this child.
    fn log(&self, f: impl FnOnce(&mut RunLog)) {
        if let Some(record) = &self.record {
            f(&mut record.lock().unwrap_or_else(PoisonError::into_inner));
        }
    }

    /// The destructor: end the tree, close the child's input, and cut short
    /// the reads in flight. Their completions still arrive and release
    /// their references; nothing waits for them.
    pub(super) fn terminate(&self) {
        self.kill();
        let stdin = self.lock().stdin.take();
        drop(stdin);
        for handle in [&self.stdout, &self.stderr].into_iter().flatten() {
            // SAFETY: Cancels our own operations on our own handle.
            unsafe { CancelIoEx(handle.as_raw_handle(), std::ptr::null()) };
        }
    }

    /// Start writing `bytes` to the child's input. The job then waits for
    /// [`Shared::write_done`].
    pub(crate) fn start_write(self: &Arc<Self>, bytes: Vec<u8>) -> Result<(), u8> {
        let mut state = self.lock();
        let Some(stdin) = &state.stdin else {
            return Err(CLOSED);
        };
        let handle = stdin.as_raw_handle();
        self.log(|log| log.stdin(&bytes));
        state.writing = Writing::Pending;
        if let Err(error) = self.post_write(handle, bytes) {
            state.writing = Writing::Idle;
            return Err(write_error(error));
        }
        Ok(())
    }

    /// Post one overlapped write of `bytes` to `handle`. A failure at once
    /// answers the Windows error and posts nothing.
    fn post_write(self: &Arc<Self>, handle: HANDLE, bytes: Vec<u8>) -> Result<(), u32> {
        let len = bytes.len() as u32;
        let op = IoOp::new(TAG_WRITE, bytes, self.clone()).into_raw();
        // SAFETY: As for reads: `op` owns the buffer until its packet.
        let ok = unsafe { WriteFile(handle, IoOp::buffer_of(op), len, null_mut(), op) };
        if ok == 0 {
            // SAFETY: Reads this thread's last error.
            let error = unsafe { GetLastError() };
            if error != ERROR_IO_PENDING {
                // SAFETY: No packet will come.
                drop(unsafe { IoOp::from_raw(op) });
                return Err(error);
            }
        }
        Ok(())
    }

    /// Close our end of the child's input: the child reads the end of it.
    pub(crate) fn close_input(&self) {
        let stdin = self.lock().stdin.take();
        if stdin.is_some() {
            self.log(RunLog::stdin_closed);
        }
        drop(stdin);
    }
}

/// The answer to a write that failed with this Windows error: a child
/// that closed its input, or exited, answers `Closed`.
fn write_error(error: u32) -> u8 {
    if matches!(error, ERROR_BROKEN_PIPE | ERROR_NO_DATA) {
        CLOSED
    } else {
        UNAVAILABLE
    }
}

fn read_failed(pipes: &mut Pipes, stream: Stream, error: u32) {
    let _ = if matches!(error, ERROR_BROKEN_PIPE | ERROR_HANDLE_EOF) {
        pipes.on_end(stream)
    } else {
        pipes.on_failed(stream, error)
    };
}

/// The thread-pool callback of the exit bridge: post the exit op.
unsafe extern "system" fn exit_callback(
    _instance: PTP_CALLBACK_INSTANCE,
    context: *mut c_void,
    _wait: PTP_WAIT,
    _result: u32,
) {
    // SAFETY: `context` is the exit op `watch_exit` handed out, and the
    // wait fires once.
    let op = unsafe { IoOp::from_raw(context.cast()) };
    reactor().post(op, 0);
}

impl IoTarget for Shared {
    /// A pipe read, a write or the exit bridge completed, on the reactor
    /// thread: record it, post the next reads, and wake the job if one
    /// waits on this process.
    fn completed(self: Arc<Self>, op: Box<IoOp>, outcome: Result<usize, u32>) {
        let mut state = self.lock();
        match op.tag {
            TAG_STDOUT | TAG_STDERR => {
                let stream = if op.tag == TAG_STDOUT {
                    Stream::Stdout
                } else {
                    Stream::Stderr
                };
                match outcome {
                    Ok(n) => {
                        let got = &op.buffer[..n.min(op.buffer.len())];
                        self.log(|log| match stream {
                            Stream::Stdout => log.stdout(got),
                            Stream::Stderr => log.stderr(got),
                        });
                        let _ = state.pipes.on_read(stream, got);
                    }
                    Err(error) => read_failed(&mut state.pipes, stream, error),
                }
                if state.pipes.overflowed() {
                    // `output!` past its limit: end the child now.
                    self.kill();
                }
            }
            TAG_WRITE => {
                state.writing = match outcome {
                    Ok(n) if n < op.buffer.len() => {
                        // A short write: write the rest.
                        let rest = op.buffer[n..].to_vec();
                        let posted = match &state.stdin {
                            Some(stdin) => self.post_write(stdin.as_raw_handle(), rest),
                            None => Err(ERROR_BROKEN_PIPE),
                        };
                        match posted {
                            Ok(()) => Writing::Pending,
                            Err(error) => Writing::Done(Err(error)),
                        }
                    }
                    Ok(_) => Writing::Done(Ok(())),
                    Err(error) => Writing::Done(Err(error)),
                };
            }
            TAG_EXIT => {
                let mut code = 0u32;
                // SAFETY: The process handle is ours and the process has
                // exited.
                let ok = unsafe { GetExitCodeProcess(self.process.as_raw_handle(), &mut code) };
                state.exit = Some(if ok != 0 { code } else { KILLED_EXIT_CODE });
                if let Some(code) = state.exit {
                    self.log(|log| log.exited(code));
                }
                if let Some(on_exit) = state.on_exit.take() {
                    on_exit();
                }
                let wait: PTP_WAIT = self.exit_wait.swap(0, Ordering::AcqRel);
                if wait != 0 {
                    // SAFETY: Frees the wait once its callback (which posted
                    // this op) has returned; never blocks.
                    unsafe { CloseThreadpoolWait(wait) };
                }
            }
            _ => unreachable!("an op of another kind on a process"),
        }
        drop(op);
        self.pump(&mut state);
        let waiters = [state.waiter.take(), state.writer.take()];
        drop(state);
        for waiter in waiters.into_iter().flatten() {
            waiter.fire(WakeCause::Ready);
        }
    }
}

/// Whether `token` names a real or simulated child held by the running job,
/// without returning any owned `Arc` that could live across a park (Rule R2).
pub(crate) fn child_kind(token: u64) -> Result<ChildKind, u8> {
    let token = Token(token);
    if token.kind() != KIND {
        return Err(CLOSED);
    }
    with_job_run(|run| {
        TABLE
            .with(token, &|owner| run.may_use(token.0, owner), |process| {
                process.child.as_ref().map(|child| match child {
                    Child::Real(_) => ChildKind::Real,
                    Child::Simulated(_) => ChildKind::Simulated,
                })
            })
            .ok()
            .flatten()
    })
    .ok_or(CLOSED)
}

/// The process `token` names, if the running job holds it. A token of
/// another kind, a stale or moved one, and an empty slot (a `spawn!` that
/// failed) answer `Closed`.
pub(crate) fn lookup(token: u64) -> Result<Arc<Shared>, u8> {
    match lookup_child(token)? {
        Child::Real(shared) => Ok(shared),
        Child::Simulated(_) => Err(CLOSED),
    }
}

/// The child `token` names, real or simulated, if the running job holds
/// it.
pub(crate) fn lookup_child(token: u64) -> Result<Child, u8> {
    let token = Token(token);
    if token.kind() != KIND {
        return Err(CLOSED);
    }
    with_job_run(|run| {
        TABLE
            .with(token, &|owner| run.may_use(token.0, owner), |process| {
                process.child.clone()
            })
            .ok()
            .flatten()
    })
    .ok_or(CLOSED)
}

pub(super) type Lookup = fn(u64) -> Result<Arc<Shared>, u8>;

/// Park the running job until `ready` holds for the process `token`
/// names. A completion that changes the process's state wakes it, and it
/// checks again. The check runs under the state lock; nothing owned lives
/// on the fiber across the park, since a stop frees the fiber unwound.
fn wait_until(
    lookup: Lookup,
    token: u64,
    writing: bool,
    ready: impl Fn(&State) -> bool,
) -> Result<(), u8> {
    loop {
        {
            let shared = lookup(token)?;
            if ready(&shared.lock()) {
                return Ok(());
            }
        }
        let registration = preempt::wait_register().map_err(|_| WRONG_CONTEXT)?;
        let seq = registration.seq;
        let waiter = Waiter::of(registration);
        // A completion between the first check and the registration found
        // no waiter: check again with the waiter in hand.
        let wake_now = match lookup(token) {
            Ok(shared) => {
                let mut state = shared.lock();
                if ready(&state) {
                    Some(waiter)
                } else {
                    if writing {
                        state.writer = Some(waiter);
                    } else {
                        state.waiter = Some(waiter);
                    }
                    None
                }
            }
            Err(_) => Some(waiter),
        };
        if let Some(waiter) = wake_now {
            // Fires the registration while it is armed: the park below
            // returns at once.
            waiter.fire(WakeCause::Ready);
        }
        let _ = preempt::wait_park(seq);
    }
}

/// What a read of a child's output answered.
pub(crate) enum Read {
    Bytes(Vec<u8>),
    End,
    Failed(u32),
}

/// Read up to `max` bytes (at least one) of `stream`, waiting while
/// nothing is buffered and the child may still write. `reserve` is called
/// with the answer's size before anything is taken (Rule R3).
pub(crate) fn read(
    lookup: Lookup,
    token: u64,
    stream: Stream,
    max: usize,
    reserve: impl Fn(usize),
) -> Result<Read, u8> {
    let max = max.max(1);
    wait_until(lookup, token, false, |state| state.pipes.readable(stream))?;
    let n = lookup(token)?.lock().pipes.buffered(stream).min(max);
    reserve(n);
    let shared = lookup(token)?;
    let mut state = shared.lock();
    // Only this job takes, so at least `n` bytes are still buffered.
    let taken = state.pipes.take(stream, n.max(1));
    shared.pump(&mut state);
    Ok(match taken {
        Taken::Bytes(bytes) => Read::Bytes(bytes),
        Taken::End => Read::End,
        Taken::Failed(error) => Read::Failed(error),
        Taken::Wait | Taken::TooLarge { .. } => {
            unreachable!("a streamed pipe that was readable")
        }
    })
}

/// Write all of `bytes` to the child's input, waiting until it took them.
pub(crate) fn write(lookup: Lookup, token: u64, bytes: Vec<u8>) -> Result<(), u8> {
    lookup(token)?.start_write(bytes)?;
    wait_until(lookup, token, true, |state| {
        matches!(state.writing, Writing::Done(_))
    })?;
    let shared = lookup(token)?;
    let mut state = shared.lock();
    match std::mem::replace(&mut state.writing, Writing::Idle) {
        Writing::Done(Ok(())) => Ok(()),
        Writing::Done(Err(error)) => Err(write_error(error)),
        Writing::Idle | Writing::Pending => unreachable!("the write was done"),
    }
}

/// Wait for the direct child to exit and answer its exit code. Its
/// descendants may still run.
pub(crate) fn wait(lookup: Lookup, token: u64) -> Result<u32, u8> {
    wait_until(lookup, token, false, |state| state.exit.is_some())?;
    Ok(lookup(token)?.lock().exit.expect("the child exited"))
}

/// What `output!` collected.
pub(crate) enum Collected {
    Done {
        exit: u32,
        stdout: Vec<u8>,
        stderr: Vec<u8>,
    },
    TooLarge {
        limit: usize,
    },
    Failed(u32),
}

/// Wait for the child to exit and both streams to end, then take
/// everything. `reserve` is called with the answer's size first.
pub(crate) fn collect(token: u64, reserve: impl Fn(usize)) -> Result<Collected, u8> {
    wait_until(lookup, token, false, |state| {
        state.pipes.overflowed() || (state.pipes.all_settled() && state.exit.is_some())
    })?;
    let size = {
        let shared = lookup(token)?;
        let state = shared.lock();
        state.pipes.buffered(Stream::Stdout) + state.pipes.buffered(Stream::Stderr)
    };
    reserve(size);
    let shared = lookup(token)?;
    let mut state = shared.lock();
    let exit = state.exit.unwrap_or(KILLED_EXIT_CODE);
    let mut streams = [Vec::new(), Vec::new()];
    for (stream, out) in [Stream::Stdout, Stream::Stderr]
        .into_iter()
        .zip(&mut streams)
    {
        loop {
            match state.pipes.take(stream, usize::MAX) {
                Taken::Bytes(bytes) => out.extend(bytes),
                Taken::End | Taken::Wait => break,
                Taken::Failed(code) => return Ok(Collected::Failed(code)),
                Taken::TooLarge { limit } => return Ok(Collected::TooLarge { limit }),
            }
        }
    }
    let [stdout, stderr] = streams;
    Ok(Collected::Done {
        exit,
        stdout,
        stderr,
    })
}

/// Put a started child in the empty slot `token` names. Answers the child
/// back if the slot is not the running job's or not empty.
pub(crate) fn fill(token: u64, child: Child) -> Result<(), Child> {
    let token = Token(token);
    let mut child = Some(child);
    let _ = with_job_run(|run| {
        TABLE.with(token, &|owner| run.may_use(token.0, owner), |process| {
            if process.child.is_none() {
                process.child = child.take();
            }
        })
    });
    match child {
        None => Ok(()),
        Some(child) => Err(child),
    }
}

impl Child {
    /// End the child, as `kill!` does.
    pub(crate) fn kill(&self) {
        match self {
            Child::Real(shared) => shared.kill(),
            Child::Simulated(sim) => sim.kill(),
        }
    }
}
