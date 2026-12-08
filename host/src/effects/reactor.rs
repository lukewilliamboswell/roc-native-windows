//! The reactor thread: the Win32 shell around `host_reactor`'s pure core
//! (`docs/internal/w0-workers-that-wait.md`, "The reactor").
//!
//! One thread per process blocks in `GetQueuedCompletionStatusEx` on an I/O
//! completion port, with the earliest deadline of the deadline heap as its
//! timeout. A registration that becomes the earliest deadline rings the
//! port (`PostQueuedCompletionStatus`) so the thread recomputes its
//! timeout. When a deadline is due, the thread fires the registration's
//! latch; if the job had already parked, it tells the job's waker, which
//! hands the job back to the scheduler. Completions of overlapped I/O
//! arrive on the same port as [`IoOp`]s: an operation owns its
//! `OVERLAPPED` and buffer on the host heap until its completion is
//! dequeued, and the reactor hands it back to its [`IoTarget`]. `Cmd`'s
//! named pipes and process exits use it.
//!
//! The thread never touches a job's memory: a latch is shared through an
//! `Arc`, and a stale or stopped registration's fire is harmless.
//!
//! The wait's own timeout is whole milliseconds, rounded up, and the
//! system timer's resolution (about 15.6 ms unless a process raises it)
//! rounds it up again. So the earliest deadline also arms a
//! high-resolution waitable timer (`CREATE_WAITABLE_TIMER_HIGH_RESOLUTION`,
//! Windows 10 1803 and later), which a small timer thread turns into a
//! packet on the port: a deadline fires within about a millisecond, never
//! early, without raising the process's timer resolution. Without the
//! high-resolution timer the reactor falls back to the coarse timeout.

use super::preempt::GateHook;
use host_reactor::deadline::{DeadlineHeap, Due};
use host_reactor::latch::{Fire, Latch};
use host_reactor::time::{Deadline, Nanos};
use host_reactor::wait::{FireCause, WaitToken, WakeCause};
use std::collections::HashMap;
use std::ptr::null_mut;
use std::sync::{Arc, Mutex, OnceLock, PoisonError};
use std::time::Instant;
use windows_sys::Win32::Foundation::{
    GetLastError, HANDLE, INVALID_HANDLE_VALUE, NTSTATUS, RtlNtStatusToDosError,
};
use windows_sys::Win32::System::IO::{
    CreateIoCompletionPort, GetQueuedCompletionStatusEx, OVERLAPPED, OVERLAPPED_ENTRY,
    PostQueuedCompletionStatus,
};
use windows_sys::Win32::System::Threading::{
    CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, CancelWaitableTimer, CreateWaitableTimerExW, INFINITE,
    SetWaitableTimer, WaitForSingleObject,
};

/// Completion key of the doorbell packet: the earliest deadline changed.
const KEY_DEADLINE_CHANGED: usize = 1;
/// Completion key of the timer thread's packet: the high-resolution timer
/// for the earliest deadline fired.
const KEY_TIMER: usize = 2;
/// `TIMER_ALL_ACCESS`.
const TIMER_ALL_ACCESS: u32 = 0x001F_0003;
/// Completion key of an overlapped operation: its `OVERLAPPED` is the
/// first field of an [`IoOp`].
const KEY_IO: usize = 3;
/// Completions taken per `GetQueuedCompletionStatusEx` (batched, W4).
const BATCH: usize = 64;

struct Entry {
    job_id: u64,
    latch: Arc<Latch>,
    sink: Arc<dyn GateHook>,
}

struct State {
    heap: DeadlineHeap,
    entries: HashMap<WaitToken, Entry>,
}

pub(crate) struct Reactor {
    port: HANDLE,
    /// The high-resolution waitable timer armed for the earliest deadline,
    /// or null where Windows has none.
    timer: HANDLE,
    state: Mutex<State>,
}

// SAFETY: `port` and `timer` are process-lifetime handles, used only
// through thread-safe Win32 calls.
unsafe impl Send for Reactor {}
// SAFETY: as above; `state` is behind a mutex.
unsafe impl Sync for Reactor {}

static REACTOR: OnceLock<Reactor> = OnceLock::new();
static CLOCK_BASE: OnceLock<Instant> = OnceLock::new();

/// The reactor's clock: nanoseconds since the first use.
pub(crate) fn deadline_at(at: Instant) -> Deadline {
    let base = *CLOCK_BASE.get_or_init(Instant::now);
    Deadline(Nanos(
        u64::try_from(at.saturating_duration_since(base).as_nanos()).unwrap_or(u64::MAX),
    ))
}

fn now() -> Deadline {
    deadline_at(Instant::now())
}

/// Drop `token`'s deadline, if it is still waiting to fall due: its
/// attempt was stopped, so its latch has fired and the entry could only
/// fire stale. Called as a stopped attempt is torn down, so a cancel-heavy
/// load does not hold an entry, and the latch and scheduler hook it
/// keeps, until its deadline (`models/host_reactor.qnt`,
/// `deadlineCancel`). Constant work under the reactor's lock; starts no
/// reactor.
pub(crate) fn cancel(token: WaitToken) {
    let Some(reactor) = REACTOR.get() else {
        return;
    };
    let mut state = reactor.lock();
    if state.entries.remove(&token).is_some() {
        state.heap.cancel(Due::Wait(token));
    }
}

/// The process's reactor, started on first use.
pub(crate) fn reactor() -> &'static Reactor {
    REACTOR.get_or_init(|| {
        // SAFETY: creating a fresh completion port with no file attached.
        let port = unsafe { CreateIoCompletionPort(INVALID_HANDLE_VALUE, null_mut(), 0, 1) };
        assert!(!port.is_null(), "CreateIoCompletionPort failed");
        // SAFETY: creating an unnamed synchronization timer: a wait on it
        // consumes its signal.
        let timer = unsafe {
            CreateWaitableTimerExW(
                std::ptr::null(),
                std::ptr::null(),
                CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
                TIMER_ALL_ACCESS,
            )
        };
        if !timer.is_null() {
            let (port, timer) = (port as usize, timer as usize);
            std::thread::Builder::new()
                .name("roc-reactor-timer".into())
                .spawn(move || timer_thread(port as HANDLE, timer as HANDLE))
                .expect("spawn the reactor's timer thread");
        }
        std::thread::Builder::new()
            .name("roc-reactor".into())
            .spawn(|| reactor().run())
            .expect("spawn the reactor thread");
        Reactor {
            port,
            timer,
            state: Mutex::new(State {
                heap: DeadlineHeap::new(),
                entries: HashMap::new(),
            }),
        }
    })
}

/// Turn each fire of the high-resolution timer into a packet on the
/// port. A fire the reactor no longer needs (it re-armed meanwhile, or the
/// deadline was popped by the coarse timeout) only makes it recompute.
fn timer_thread(port: HANDLE, timer: HANDLE) {
    loop {
        // SAFETY: `timer` is a process-lifetime waitable timer handle.
        unsafe { WaitForSingleObject(timer, INFINITE) };
        // SAFETY: posting a packet with no OVERLAPPED to the reactor's port.
        let ok = unsafe { PostQueuedCompletionStatus(port, 0, KEY_TIMER, null_mut()) };
        debug_assert!(ok != 0, "PostQueuedCompletionStatus failed");
    }
}

impl Reactor {
    fn lock(&self) -> std::sync::MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Fire `token`'s latch with `WakeCause::Deadline` at `at`.
    pub(crate) fn add_deadline(
        &self,
        token: WaitToken,
        at: Deadline,
        job_id: u64,
        latch: Arc<Latch>,
        sink: Arc<dyn GateHook>,
    ) {
        let earliest = {
            let mut state = self.lock();
            state.entries.insert(
                token,
                Entry {
                    job_id,
                    latch,
                    sink,
                },
            );
            state.heap.push(at, Due::Wait(token))
        };
        if earliest {
            self.ring();
        }
    }

    /// Registrations and timers not yet due.
    #[cfg(test)]
    pub(crate) fn pending(&self) -> usize {
        self.lock().entries.len()
    }

    /// Whether a registration of `attempt` waits on its deadline here.
    #[cfg(test)]
    pub(crate) fn holds(&self, attempt: u64) -> bool {
        self.lock().entries.keys().any(|t| t.attempt.0 == attempt)
    }

    fn ring(&self) {
        // SAFETY: posting a packet with no OVERLAPPED to our own port.
        let ok =
            unsafe { PostQueuedCompletionStatus(self.port, 0, KEY_DEADLINE_CHANGED, null_mut()) };
        debug_assert!(ok != 0, "PostQueuedCompletionStatus failed");
    }

    /// The wait's timeout for the earliest deadline. Arms the
    /// high-resolution timer for it when it changed since `armed`.
    fn timeout_ms(&self, armed: &mut Option<Deadline>) -> u32 {
        let next = self.lock().heap.next();
        if !self.timer.is_null() && next != *armed {
            match next {
                // SAFETY: `timer` is a process-lifetime waitable timer.
                None => unsafe {
                    CancelWaitableTimer(self.timer);
                },
                Some(Deadline(Nanos(at))) => {
                    let Deadline(Nanos(now)) = now();
                    // Relative, in 100 ns units, rounded up: never early.
                    let due = -i64::try_from(at.saturating_sub(now).div_ceil(100))
                        .unwrap_or(i64::MAX)
                        .max(1);
                    // SAFETY: `timer` is a process-lifetime waitable timer;
                    // no completion routine.
                    unsafe { SetWaitableTimer(self.timer, &due, 0, None, std::ptr::null(), 0) };
                }
            }
            *armed = next;
        }
        match next {
            None => INFINITE,
            Some(Deadline(Nanos(at))) => {
                let Deadline(Nanos(now)) = now();
                let ns = at.saturating_sub(now);
                u32::try_from(ns.div_ceil(1_000_000)).unwrap_or(INFINITE - 1)
            }
        }
    }

    fn run(&self) {
        let mut packets = [OVERLAPPED_ENTRY::default(); BATCH];
        let mut fired: Vec<Entry> = Vec::new();
        let mut tokens: Vec<WaitToken> = Vec::new();
        let mut armed = None;
        loop {
            // With the high-resolution timer armed, this coarse timeout is
            // only a backstop: the timer's packet ends the wait first.
            let timeout = self.timeout_ms(&mut armed);
            let mut taken = 0u32;
            // SAFETY: `packets` is a valid buffer of `BATCH` entries.
            unsafe {
                GetQueuedCompletionStatusEx(
                    self.port,
                    packets.as_mut_ptr(),
                    BATCH as u32,
                    &mut taken,
                    timeout,
                    0,
                );
            }
            // Doorbells and timer packets carry nothing: the timeout is
            // recomputed below.
            // Operations go back to their targets outside every lock.
            for packet in &packets[..taken as usize] {
                if packet.lpCompletionKey == KEY_IO && !packet.lpOverlapped.is_null() {
                    // SAFETY: Only `IoOp::into_raw` hands the kernel or a
                    // post an `OVERLAPPED` keyed `KEY_IO`, and its packet is
                    // dequeued exactly once.
                    let op = unsafe { IoOp::from_raw(packet.lpOverlapped) };
                    let status = op.overlapped.Internal as NTSTATUS;
                    let outcome = if status == 0 {
                        Ok(packet.dwNumberOfBytesTransferred as usize)
                    } else {
                        // SAFETY: A pure conversion of a status code.
                        Err(unsafe { RtlNtStatusToDosError(status) })
                    };
                    let target = Arc::clone(&op.target);
                    target.completed(op, outcome);
                }
            }
            {
                let mut state = self.lock();
                for due in state.heap.pop_due(now()) {
                    if let Due::Wait(token) = due
                        && let Some(entry) = state.entries.remove(&token)
                    {
                        tokens.push(token);
                        fired.push(entry);
                    }
                }
            }
            for (token, entry) in tokens.drain(..).zip(fired.drain(..)) {
                let outcome = entry
                    .latch
                    .fire(token.seq, FireCause::Wake(WakeCause::Deadline));
                if let Fire::Delivered { was_parked: true } = outcome {
                    entry.sink.woken(entry.job_id);
                }
            }
        }
    }
}

/// What an overlapped operation's completion reaches.
pub(crate) trait IoTarget: Send + Sync {
    /// The operation completed, on the reactor thread: `Ok` with the bytes
    /// it transferred, or `Err` with the Windows error. The kernel no
    /// longer touches `op`.
    fn completed(self: Arc<Self>, op: Box<IoOp>, outcome: Result<usize, u32>);
}

/// One overlapped operation in flight. It owns its `OVERLAPPED` and its
/// buffer on the host heap, never in a job's arena or on a fiber stack,
/// and a reference on its target, from the moment it is handed to the
/// kernel until its completion is dequeued (`host_reactor::ops`). A
/// cancelled or closed operation still completes, so its memory is freed
/// only then.
#[repr(C)]
pub(crate) struct IoOp {
    /// First, so the packet's `OVERLAPPED` pointer is the op's.
    overlapped: OVERLAPPED,
    /// What the operation is, for its target.
    pub(crate) tag: u32,
    /// The bytes the kernel reads into or writes from.
    pub(crate) buffer: Vec<u8>,
    target: Arc<dyn IoTarget>,
}

impl IoOp {
    pub(crate) fn new(tag: u32, buffer: Vec<u8>, target: Arc<dyn IoTarget>) -> Box<Self> {
        Box::new(IoOp {
            overlapped: OVERLAPPED::default(),
            tag,
            buffer,
            target,
        })
    }

    /// Hand the operation to the kernel (or to [`Reactor::post`]): the
    /// pointer to pass as the call's `OVERLAPPED`. Ownership passes to the
    /// completion packet; if the call fails at once with no packet to come,
    /// take it back with [`IoOp::from_raw`].
    pub(crate) fn into_raw(self: Box<Self>) -> *mut OVERLAPPED {
        Box::into_raw(self).cast()
    }

    /// The buffer of an operation handed out with [`IoOp::into_raw`].
    ///
    /// # Safety
    /// `ptr` came from `into_raw` and its packet has not been dequeued.
    pub(crate) unsafe fn buffer_of(ptr: *mut OVERLAPPED) -> *mut u8 {
        // SAFETY: Per the contract, `ptr` is a live `IoOp`.
        unsafe { (*ptr.cast::<IoOp>()).buffer.as_mut_ptr() }
    }

    /// Take back an operation handed out with [`IoOp::into_raw`].
    ///
    /// # Safety
    /// `ptr` came from `into_raw`, and no packet for it will be dequeued:
    /// either the call that took it failed at once, or this is the reactor
    /// dequeuing its one packet.
    pub(crate) unsafe fn from_raw(ptr: *mut OVERLAPPED) -> Box<Self> {
        // SAFETY: Per the contract.
        unsafe { Box::from_raw(ptr.cast::<IoOp>()) }
    }
}

impl Reactor {
    /// Deliver the completions of overlapped calls on `handle` to their
    /// [`IoOp`]s. `handle` must be opened for overlapped I/O and stay open
    /// while any of its operations is in flight. Answers the Windows error.
    pub(crate) fn associate(&self, handle: HANDLE) -> Result<(), u32> {
        // SAFETY: Associating a caller-owned overlapped handle with our
        // port; the port outlives the process's handles.
        let port = unsafe { CreateIoCompletionPort(handle, self.port, KEY_IO, 0) };
        if port.is_null() {
            // SAFETY: Reads this thread's last error.
            Err(unsafe { GetLastError() })
        } else {
            Ok(())
        }
    }

    /// Complete `op` with `bytes` transferred, from any thread: the bridge
    /// for completions that do not come from the kernel, such as a process
    /// exit seen by a thread-pool wait.
    pub(crate) fn post(&self, op: Box<IoOp>, bytes: u32) {
        let ptr = op.into_raw();
        // SAFETY: Posting an op we own to our own port; the reactor takes
        // it back when it dequeues the packet.
        let ok = unsafe { PostQueuedCompletionStatus(self.port, bytes, KEY_IO, ptr) };
        assert!(ok != 0, "PostQueuedCompletionStatus failed");
    }
}
