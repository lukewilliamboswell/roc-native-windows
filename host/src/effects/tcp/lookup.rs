//! Name resolution that parks the job: `GetAddrInfoExW`, overlapped, with
//! its completion bridged to the reactor.
//!
//! Windows calls the lookup's completion routine on one of its own
//! threads; the routine only posts a packet to the reactor's port, so the
//! reactor thread is the one waker of every wait (`docs/internal/n-tcp.md`).
//! The call's `OVERLAPPED` is a reactor [`IoOp`] targeting the
//! [`Lookup`], so the result pointer Windows writes and the name live
//! until the packet is dequeued. `GetAddrInfoExCancel` stops a lookup promptly; its
//! completion still arrives, and still releases the memory.

use super::super::reactor::{self, IoOp, IoTarget, OpCell};
use std::cell::UnsafeCell;
use std::net::SocketAddr;
use std::ptr::{null, null_mut};
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use windows_sys::Win32::Foundation::HANDLE;
use windows_sys::Win32::Networking::WinSock::{
    ADDRINFOEXW, AF_UNSPEC, FreeAddrInfoExW, GetAddrInfoExCancel, GetAddrInfoExW, IPPROTO_TCP,
    NS_ALL, SOCK_STREAM, WSA_IO_PENDING,
};
use windows_sys::Win32::System::IO::OVERLAPPED;

/// One name lookup in flight, or finished.
pub(crate) struct Lookup {
    pub(crate) cell: OpCell,
    results: UnsafeCell<*mut ADDRINFOEXW>,
    cancel: AtomicUsize,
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
/// threads: hand the lookup's operation to the reactor thread, with the
/// lookup's status as the byte count.
unsafe extern "system" fn completed(error: u32, _bytes: u32, overlapped: *const OVERLAPPED) {
    let overlapped = overlapped.cast_mut();
    // SAFETY: the operation `Lookup::start` gave Windows, which is done
    // with it. Windows left its own status in `Internal`, which the reactor
    // would read as an NTSTATUS: the status travels as the byte count.
    let op = unsafe {
        (*overlapped).Internal = 0;
        IoOp::from_raw(overlapped)
    };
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
            cancel: AtomicUsize::new(0),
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
            lookup.cell.complete(Ok(error as usize));
            return lookup;
        }
        let target: Arc<dyn IoTarget> = Arc::clone(&lookup) as Arc<dyn IoTarget>;
        let raw = IoOp::new(1, Vec::new(), target).into_raw();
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
        lookup.cancel.store(cancel as usize, Ordering::Release);
        if status != WSA_IO_PENDING {
            // Done at once: Windows calls no routine.
            // SAFETY: no packet will come for `raw`.
            drop(unsafe { IoOp::from_raw(raw) });
            lookup.cell.complete(Ok(status as u32 as usize));
        }
        lookup
    }

    /// Ask Windows to stop the lookup. Its completion still arrives.
    pub(crate) fn cancel(&self) {
        let handle = self.cancel.load(Ordering::Acquire) as HANDLE;
        if !handle.is_null() && self.cell.done().is_none() {
            // SAFETY: the handle Windows gave this lookup's call.
            unsafe { GetAddrInfoExCancel(&handle) };
        }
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
