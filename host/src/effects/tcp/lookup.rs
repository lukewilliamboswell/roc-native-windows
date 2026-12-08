//! Name resolution that parks the job: `GetAddrInfoExW`, overlapped, with
//! its completion bridged to the reactor.
//!
//! Windows calls the lookup's completion routine on one of its own
//! threads; the routine only posts a packet to the reactor's port, so the
//! reactor thread is the one waker of every wait.
//! The call's `OVERLAPPED` is a reactor [`IoOp`] targeting the
//! [`Lookup`], so the result pointer Windows writes and the name live
//! until the packet is dequeued. `GetAddrInfoExCancel` stops a lookup promptly; its
//! completion still arrives, and still releases the memory.

use super::super::reactor::{self, IoOp, IoTarget, OpCell};
use std::cell::UnsafeCell;
use std::net::SocketAddr;
use std::ptr::{null, null_mut};
use std::sync::{Arc, Condvar, Mutex, PoisonError};
use std::thread::ThreadId;
use windows_sys::Win32::Foundation::HANDLE;
use windows_sys::Win32::Networking::WinSock::{
    ADDRINFOEXW, AF_UNSPEC, FreeAddrInfoExW, GetAddrInfoExCancel, GetAddrInfoExW, IPPROTO_TCP,
    NS_ALL, SOCK_STREAM, WSA_IO_PENDING,
};
use windows_sys::Win32::System::IO::OVERLAPPED;

/// Lifecycle of the cancel handle Windows issues for `GetAddrInfoExW`.
///
/// Windows frees the cancel handle once `completed` returns, and `completed`
/// may fire on another thread before `GetAddrInfoExW` even returns
/// `WSA_IO_PENDING` to `Lookup::start`. Synchronising through this state
/// ensures `GetAddrInfoExCancel` is never called with a stale or freed handle
/// and `completed` never returns to Windows while a concurrent `cancel` call
/// is still executing `GetAddrInfoExCancel`.
#[derive(Debug, PartialEq, Eq)]
enum CancelState {
    /// `GetAddrInfoExW` has not yet returned `WSA_IO_PENDING`.
    Pending,
    /// `GetAddrInfoExW` returned `WSA_IO_PENDING` with this cancel handle.
    Active(HANDLE),
    /// `cancel()` has claimed the handle and is invoking `GetAddrInfoExCancel`
    /// on the recorded thread.
    Cancelling(ThreadId),
    /// The lookup completed (or never produced a live cancel handle), or
    /// cancellation has finished.
    Done,
}

struct CancelSlot {
    state: Mutex<CancelState>,
    done: Condvar,
}

// SAFETY: `HANDLE` is an opaque Winsock cancel handle; all access is
// synchronised by `self.state`.
unsafe impl Send for CancelSlot {}
// SAFETY: as above.
unsafe impl Sync for CancelSlot {}

impl CancelSlot {
    fn new() -> Arc<Self> {
        Arc::new(CancelSlot {
            state: Mutex::new(CancelState::Pending),
            done: Condvar::new(),
        })
    }

    /// Record the handle `GetAddrInfoExW` returned on `WSA_IO_PENDING`, unless
    /// `completed` already ran before `GetAddrInfoExW` returned.
    fn store(&self, handle: HANDLE) {
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        if *state == CancelState::Pending {
            *state = if handle.is_null() {
                CancelState::Done
            } else {
                CancelState::Active(handle)
            };
        }
    }

    /// Clear the handle inside `completed` before returning to Windows. If a
    /// concurrent `cancel` on another thread is currently calling
    /// `GetAddrInfoExCancel`, wait for it to finish so Windows does not free
    /// the handle out from under it. If `GetAddrInfoExCancel` invoked
    /// `completed` synchronously on the same thread, transition immediately
    /// without deadlocking.
    fn on_completed(&self) {
        let me = std::thread::current().id();
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        while matches!(*state, CancelState::Cancelling(tid) if tid != me) {
            state = self
                .done
                .wait(state)
                .unwrap_or_else(PoisonError::into_inner);
        }
        *state = CancelState::Done;
    }

    /// Claim the active cancel handle, if any, and invoke `cancel_fn` with it.
    fn cancel_with(&self, cancel_fn: impl FnOnce(HANDLE)) {
        let handle = {
            let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
            match *state {
                CancelState::Active(handle) if !handle.is_null() => {
                    *state = CancelState::Cancelling(std::thread::current().id());
                    handle
                }
                _ => return,
            }
        };
        cancel_fn(handle);
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        *state = CancelState::Done;
        self.done.notify_all();
    }
}

fn encode_slot(slot: Arc<CancelSlot>) -> Vec<u8> {
    (Arc::into_raw(slot) as usize).to_ne_bytes().to_vec()
}

/// Reclaim the `Arc<CancelSlot>` encoded in `op.buffer`.
///
/// # Safety
/// `op.buffer` was created by [`encode_slot`] and has not yet been reclaimed.
unsafe fn take_slot(op: &mut IoOp) -> Option<Arc<CancelSlot>> {
    let bytes: [u8; size_of::<usize>()] = op.buffer.as_slice().try_into().ok()?;
    op.buffer.clear();
    let ptr = usize::from_ne_bytes(bytes) as *const CancelSlot;
    // SAFETY: `ptr` came from `Arc::into_raw` in `encode_slot` and is taken once.
    Some(unsafe { Arc::from_raw(ptr) })
}

/// One name lookup in flight, or finished.
pub(crate) struct Lookup {
    pub(crate) cell: OpCell,
    results: UnsafeCell<*mut ADDRINFOEXW>,
    cancel: Arc<CancelSlot>,
    name: Vec<u16>,
}

// SAFETY: Windows writes `results` only between the call and its
// completion; the job reads it only after the packet (`cell.done()`); the
// reactor thread touches only `cell`.
unsafe impl Send for Lookup {}
// SAFETY: as above.
unsafe impl Sync for Lookup {}

impl Drop for Lookup {
    fn drop(&mut self) {
        let results = *self.results.get_mut();
        if !results.is_null() {
            // SAFETY: Windows allocated these results for this lookup.
            unsafe { FreeAddrInfoExW(results) };
        }
    }
}

impl IoTarget for Lookup {
    /// The lookup's packet: its outcome carries the lookup's status as the
    /// byte count (see [`completed`]).
    fn completed(self: Arc<Self>, op: Box<IoOp>, outcome: Result<usize, u32>) {
        drop(op);
        self.cell.complete(outcome);
    }
}

/// The routine Windows calls when a lookup completes, on one of its own
/// threads: clear the cancel handle before returning to Windows, then hand the
/// lookup's operation to the reactor thread, with the lookup's status as the
/// byte count.
unsafe extern "system" fn completed(error: u32, _bytes: u32, overlapped: *const OVERLAPPED) {
    let overlapped = overlapped.cast_mut();
    // SAFETY: the operation `Lookup::start` gave Windows, which is done
    // with it. Windows left its own status in `Internal`, which the reactor
    // would read as an NTSTATUS: the status travels as the byte count.
    let mut op = unsafe {
        (*overlapped).Internal = 0;
        IoOp::from_raw(overlapped)
    };
    // SAFETY: `op.buffer` carries the `CancelSlot` encoded in `Lookup::start`.
    if let Some(slot) = unsafe { take_slot(&mut op) } {
        slot.on_completed();
    }
    reactor::reactor().post(op, error);
}

impl Lookup {
    /// Start resolving `name` for TCP.
    pub(crate) fn start(name: &str) -> Arc<Lookup> {
        #[cfg(test)]
        super::tests::touched(super::tests::Touch::Lookup);
        let mut wide: Vec<u16> = name.encode_utf16().collect();
        wide.push(0);
        let lookup = Arc::new(Lookup {
            cell: OpCell::default(),
            results: UnsafeCell::new(null_mut()),
            cancel: CancelSlot::new(),
            name: wide,
        });
        let hints = ADDRINFOEXW {
            ai_family: i32::from(AF_UNSPEC),
            ai_socktype: SOCK_STREAM,
            ai_protocol: IPPROTO_TCP,
            ..Default::default()
        };
        if let Err(error) = super::socket::start() {
            // No lookup without Winsock: done at once, with its error.
            lookup.cancel.on_completed();
            lookup.cell.complete(Ok(error as usize));
            return lookup;
        }
        let target: Arc<dyn IoTarget> = Arc::clone(&lookup) as Arc<dyn IoTarget>;
        let raw = IoOp::new(1, encode_slot(Arc::clone(&lookup.cancel)), target).into_raw();
        let mut cancel: HANDLE = null_mut();
        // SAFETY: the name and result pointer live in the lookup, which the
        // operation `raw` holds a reference on until its packet.
        let status = unsafe {
            GetAddrInfoExW(
                lookup.name.as_ptr(),
                null(),
                NS_ALL,
                null(),
                &hints,
                lookup.results.get(),
                null(),
                raw,
                Some(completed),
                &mut cancel,
            )
        };
        if status == WSA_IO_PENDING {
            lookup.cancel.store(cancel);
        } else {
            // Done at once: Windows calls no routine.
            // SAFETY: no packet will come for `raw`.
            let mut op = unsafe { IoOp::from_raw(raw) };
            // SAFETY: `completed` will never run for `op`.
            if let Some(slot) = unsafe { take_slot(&mut op) } {
                slot.on_completed();
            }
            drop(op);
            lookup.cell.complete(Ok(status as u32 as usize));
        }
        lookup
    }

    /// Ask Windows to stop the lookup. Its completion still arrives.
    pub(crate) fn cancel(&self) {
        self.cancel.cancel_with(|handle| {
            // SAFETY: the handle Windows gave this lookup's call, still live
            // because `on_completed` waits for `cancel_with` to finish before
            // returning to Windows.
            unsafe { GetAddrInfoExCancel(&handle) };
        });
    }

    /// The addresses found, IPv6 and IPv4 as Windows ordered them, or the
    /// Winsock error. Call once the packet was dequeued.
    pub(crate) fn addresses(&self, port: u16) -> Result<Vec<SocketAddr>, i32> {
        let status = match self.cell.done() {
            Some(Ok(status)) => status as u32 as i32,
            Some(Err(error)) => error as i32,
            None => WSA_IO_PENDING,
        };
        if status != 0 {
            return Err(status);
        }
        let mut found = Vec::new();
        // SAFETY: Windows wrote the list and nothing frees it until drop.
        let mut next = unsafe { *self.results.get() };
        while !next.is_null() {
            // SAFETY: a node of the list.
            let node = unsafe { &*next };
            // SAFETY: the node's address, of its family's size.
            if let Some(mut addr) = unsafe { super::socket::socket_addr(node.ai_addr) } {
                addr.set_port(port);
                if !found.contains(&addr) {
                    found.push(addr);
                }
            }
            next = node.ai_next;
        }
        Ok(found)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Barrier;
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use std::time::Duration;

    fn fake_handle(v: usize) -> HANDLE {
        v as HANDLE
    }

    #[test]
    fn completed_before_store_prevents_cancel_on_stale_handle() {
        let slot = CancelSlot::new();
        // Windows fires `completed` before `GetAddrInfoExW` returns WSA_IO_PENDING.
        slot.on_completed();
        slot.store(fake_handle(0x1234));
        let called = AtomicUsize::new(0);
        slot.cancel_with(|_| {
            called.fetch_add(1, Ordering::SeqCst);
        });
        assert_eq!(called.load(Ordering::SeqCst), 0);
    }

    #[test]
    fn completed_after_store_clears_handle_before_cancel() {
        let slot = CancelSlot::new();
        slot.store(fake_handle(0x5678));
        slot.on_completed();
        let called = AtomicUsize::new(0);
        slot.cancel_with(|_| {
            called.fetch_add(1, Ordering::SeqCst);
        });
        assert_eq!(called.load(Ordering::SeqCst), 0);
    }

    #[test]
    fn cancel_runs_once_and_allows_inline_completion_without_deadlock() {
        let slot = CancelSlot::new();
        slot.store(fake_handle(0x9ABC));
        let called = AtomicUsize::new(0);
        slot.cancel_with(|h| {
            assert_eq!(h, fake_handle(0x9ABC));
            called.fetch_add(1, Ordering::SeqCst);
            // Simulate `GetAddrInfoExCancel` invoking `completed` synchronously
            // on the calling thread.
            slot.on_completed();
        });
        // A second cancel is a no-op.
        slot.cancel_with(|_| {
            called.fetch_add(1, Ordering::SeqCst);
        });
        assert_eq!(called.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn completed_on_other_thread_waits_until_cancel_exits() {
        let slot = CancelSlot::new();
        slot.store(fake_handle(0xDEAD));
        let entered_cancel = Arc::new(Barrier::new(2));
        let cancel_finished = Arc::new(AtomicBool::new(false));

        let slot_a = Arc::clone(&slot);
        let barrier_a = Arc::clone(&entered_cancel);
        let finished_a = Arc::clone(&cancel_finished);
        let thread_a = std::thread::spawn(move || {
            slot_a.cancel_with(|_| {
                barrier_a.wait();
                // Hold the cancel call open briefly while `completed` runs on thread B.
                std::thread::sleep(Duration::from_millis(25));
                finished_a.store(true, Ordering::Release);
            });
        });

        let slot_b = Arc::clone(&slot);
        let barrier_b = Arc::clone(&entered_cancel);
        let finished_b = Arc::clone(&cancel_finished);
        let thread_b = std::thread::spawn(move || {
            barrier_b.wait();
            slot_b.on_completed();
            assert!(
                finished_b.load(Ordering::Acquire),
                "completed returned to Windows while GetAddrInfoExCancel was still running"
            );
        });

        thread_a.join().unwrap();
        thread_b.join().unwrap();
    }
}
