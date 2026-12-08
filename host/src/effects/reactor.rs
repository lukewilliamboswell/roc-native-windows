//! The reactor thread: the Win32 shell around `host_reactor`'s pure core
//! (`docs/internal/w0-workers-that-wait.md`, "The reactor").
//!
//! One thread per process blocks in `GetQueuedCompletionStatusEx` on an I/O
//! completion port, with the earliest deadline of the deadline heap as its
//! timeout. A registration that becomes the earliest deadline rings the
//! port (`PostQueuedCompletionStatus`) so the thread recomputes its
//! timeout. When a deadline is due, the thread fires the registration's
//! latch; if the job had already parked, it tells the job's waker, which
//! hands the job back to the scheduler. Completions of overlapped I/O will
//! arrive on the same port (TCP is a later workstream); today the port
//! carries only the doorbell.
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
use windows_sys::Win32::Foundation::{HANDLE, INVALID_HANDLE_VALUE};
use windows_sys::Win32::System::IO::{
    CreateIoCompletionPort, GetQueuedCompletionStatusEx, OVERLAPPED_ENTRY,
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
