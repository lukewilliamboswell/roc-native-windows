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
//! Timeouts are whole milliseconds, rounded up, so a deadline fires at the
//! system timer's resolution (about 15.6 ms unless a process raises it),
//! never early.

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
use windows_sys::Win32::System::Threading::INFINITE;

/// Completion key of the doorbell packet: the earliest deadline changed.
const KEY_DEADLINE_CHANGED: usize = 1;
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
    state: Mutex<State>,
}

// SAFETY: `port` is a process-lifetime I/O completion port handle, used
// only through thread-safe Win32 calls.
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

/// The process's reactor, started on first use.
pub(crate) fn reactor() -> &'static Reactor {
    REACTOR.get_or_init(|| {
        // SAFETY: creating a fresh completion port with no file attached.
        let port = unsafe { CreateIoCompletionPort(INVALID_HANDLE_VALUE, null_mut(), 0, 1) };
        assert!(!port.is_null(), "CreateIoCompletionPort failed");
        std::thread::Builder::new()
            .name("roc-reactor".into())
            .spawn(|| reactor().run())
            .expect("spawn the reactor thread");
        Reactor {
            port,
            state: Mutex::new(State {
                heap: DeadlineHeap::new(),
                entries: HashMap::new(),
            }),
        }
    })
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

    fn ring(&self) {
        // SAFETY: posting a packet with no OVERLAPPED to our own port.
        let ok =
            unsafe { PostQueuedCompletionStatus(self.port, 0, KEY_DEADLINE_CHANGED, null_mut()) };
        debug_assert!(ok != 0, "PostQueuedCompletionStatus failed");
    }

    fn timeout_ms(&self) -> u32 {
        let next = self.lock().heap.next();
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
        loop {
            let timeout = self.timeout_ms();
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
            // Doorbells carry nothing: the timeout is recomputed below.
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
