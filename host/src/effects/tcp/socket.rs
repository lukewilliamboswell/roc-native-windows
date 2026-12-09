//! Winsock, overlapped, on the reactor's completion port.
//!
//! A [`Socket`] is associated with the reactor's port when it is made; each
//! overlapped call it makes is a reactor [`IoOp`] (P's, shared with `Cmd`),
//! whose `OVERLAPPED` lives on the host heap and which holds a reference on
//! its [`Op`], and so on the buffer, until the reactor dequeues its packet,
//! cancelled or not. So the memory outlives every write the kernel may make
//! to it, whoever drops the connection first (`host_reactor::ops`,
//! `invNoFreeBeforeCompletion`).
//!
//! Reads are two steps: a zero-byte overlapped receive waits for data (an
//! idle connection holds no receive buffer), then a non-blocking `recv`
//! takes what arrived. Writes are overlapped sends from the operation's own
//! buffer, never from the job's arena.

use super::super::reactor::{self, IoOp, IoTarget, OpCell};
use std::cell::UnsafeCell;
use std::net::SocketAddr;
use std::ptr::{null, null_mut};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, OnceLock};
use windows_sys::Win32::Foundation::{
    ERROR_CONNECTION_ABORTED, ERROR_CONNECTION_REFUSED, ERROR_HOST_UNREACHABLE, ERROR_IO_PENDING,
    ERROR_NETNAME_DELETED, ERROR_NETWORK_UNREACHABLE, ERROR_PORT_UNREACHABLE, ERROR_SEM_TIMEOUT,
    HANDLE,
};
use windows_sys::Win32::Networking::WinSock::{
    AF_INET, AF_INET6, FIONBIO, IN_ADDR, IN_ADDR_0, IN6_ADDR, IN6_ADDR_0, INVALID_SOCKET,
    IPPROTO_TCP, LINGER, LPFN_CONNECTEX, SIO_GET_EXTENSION_FUNCTION_POINTER, SO_LINGER,
    SO_UPDATE_CONNECT_CONTEXT, SOCK_STREAM, SOCKADDR, SOCKADDR_IN, SOCKADDR_IN6, SOCKADDR_IN6_0,
    SOCKET, SOCKET_ERROR, SOL_SOCKET, TCP_NODELAY, WSA_FLAG_NO_HANDLE_INHERIT, WSA_FLAG_OVERLAPPED,
    WSABUF, WSADATA, WSAECONNABORTED, WSAECONNREFUSED, WSAECONNRESET, WSAEHOSTUNREACH,
    WSAENETUNREACH, WSAETIMEDOUT, WSAEWOULDBLOCK, WSAGetLastError, WSAID_CONNECTEX, WSAIoctl,
    WSARecv, WSASend, WSASocketW, WSAStartup, bind, closesocket, ioctlsocket, recv, send,
    setsockopt,
};
use windows_sys::Win32::System::IO::{CancelIoEx, OVERLAPPED};

/// A Windows error code (a `WSA*` or `ERROR_*` number).
pub(crate) type Code = u32;

fn last_error() -> Code {
    // SAFETY: reads this thread's last Winsock error.
    unsafe { WSAGetLastError() as Code }
}

/// Winsock, started once for the process, and `ConnectEx`.
struct Winsock {
    connect_ex: LPFN_CONNECTEX,
}

static WINSOCK: OnceLock<Result<Winsock, Code>> = OnceLock::new();

/// Start Winsock, once for the process: before the first socket, and
/// before the first name lookup, which may come first.
pub(crate) fn start() -> Result<(), Code> {
    winsock().map(|_| ())
}

fn winsock() -> Result<&'static Winsock, Code> {
    WINSOCK
        .get_or_init(|| {
            let mut data: WSADATA = unsafe { std::mem::zeroed() };
            // SAFETY: starting Winsock 2.2; never cleaned up (process life).
            let started = unsafe { WSAStartup(0x0202, &mut data) };
            if started != 0 {
                return Err(started as Code);
            }
            let probe = raw_socket(AF_INET)?;
            let mut connect_ex: LPFN_CONNECTEX = None;
            let mut returned = 0u32;
            let guid = WSAID_CONNECTEX;
            // SAFETY: asking for the `ConnectEx` pointer into a local.
            let status = unsafe {
                WSAIoctl(
                    probe,
                    SIO_GET_EXTENSION_FUNCTION_POINTER,
                    (&raw const guid).cast(),
                    size_of_val(&guid) as u32,
                    (&raw mut connect_ex).cast(),
                    size_of::<LPFN_CONNECTEX>() as u32,
                    &mut returned,
                    null_mut(),
                    None,
                )
            };
            let error = last_error();
            // SAFETY: closing the probe socket we made.
            unsafe { closesocket(probe) };
            if status != 0 || connect_ex.is_none() {
                return Err(error);
            }
            Ok(Winsock { connect_ex })
        })
        .as_ref()
        .map_err(|code| *code)
}

fn raw_socket(family: u16) -> Result<SOCKET, Code> {
    // SAFETY: an overlapped TCP socket that child processes do not inherit.
    let socket = unsafe {
        WSASocketW(
            i32::from(family),
            SOCK_STREAM,
            IPPROTO_TCP,
            null(),
            0,
            WSA_FLAG_OVERLAPPED | WSA_FLAG_NO_HANDLE_INHERIT,
        )
    };
    if socket == INVALID_SOCKET {
        Err(last_error())
    } else {
        Ok(socket)
    }
}

/// A socket address as Winsock takes it.
#[repr(C)]
union RawAddr {
    v4: SOCKADDR_IN,
    v6: SOCKADDR_IN6,
}

fn raw_addr(addr: &SocketAddr) -> (RawAddr, i32) {
    match addr {
        SocketAddr::V4(v4) => {
            let raw = SOCKADDR_IN {
                sin_family: AF_INET,
                sin_port: v4.port().to_be(),
                sin_addr: IN_ADDR {
                    S_un: IN_ADDR_0 {
                        S_addr: u32::from_ne_bytes(v4.ip().octets()),
                    },
                },
                ..Default::default()
            };
            (RawAddr { v4: raw }, size_of::<SOCKADDR_IN>() as i32)
        }
        SocketAddr::V6(v6) => {
            let raw = SOCKADDR_IN6 {
                sin6_family: AF_INET6,
                sin6_port: v6.port().to_be(),
                sin6_flowinfo: v6.flowinfo(),
                sin6_addr: IN6_ADDR {
                    u: IN6_ADDR_0 {
                        Byte: v6.ip().octets(),
                    },
                },
                Anonymous: SOCKADDR_IN6_0 {
                    sin6_scope_id: v6.scope_id(),
                },
            };
            (RawAddr { v6: raw }, size_of::<SOCKADDR_IN6>() as i32)
        }
    }
}

/// The address `raw` names, if it is IPv4 or IPv6.
///
/// # Safety
///
/// `raw` is null or points at a `SOCKADDR` of at least its family's size.
pub(crate) unsafe fn socket_addr(raw: *const SOCKADDR) -> Option<SocketAddr> {
    if raw.is_null() {
        return None;
    }
    // SAFETY: the caller's promise.
    unsafe {
        match (*raw).sa_family {
            AF_INET => {
                let v4 = &*raw.cast::<SOCKADDR_IN>();
                let octets = v4.sin_addr.S_un.S_addr.to_ne_bytes();
                Some(SocketAddr::from((octets, u16::from_be(v4.sin_port))))
            }
            AF_INET6 => {
                let v6 = &*raw.cast::<SOCKADDR_IN6>();
                Some(SocketAddr::V6(std::net::SocketAddrV6::new(
                    v6.sin6_addr.u.Byte.into(),
                    u16::from_be(v6.sin6_port),
                    v6.sin6_flowinfo,
                    v6.Anonymous.sin6_scope_id,
                )))
            }
            _ => None,
        }
    }
}

/// One of a connection's two operations (receive; send, which also
/// carries `ConnectEx`): its wake side and its buffer. Each call it makes
/// is a reactor [`IoOp`] targeting it, so the kernel's packet holds a
/// reference on the operation, and with it the buffer, until the reactor
/// dequeues it, cancelled or not.
pub(crate) struct Op {
    pub(crate) cell: OpCell,
    /// The `OVERLAPPED` of the call in flight, for `CancelIoEx`, or 0.
    in_flight: AtomicUsize,
    buffer: UnsafeCell<Vec<u8>>,
}

// SAFETY: the kernel reads `buffer` only between a call and its packet; the
// job touches it only before a call and after the packet (`cell.done()`),
// and the reactor thread only through `cell` and `in_flight`.
unsafe impl Send for Op {}
// SAFETY: as above.
unsafe impl Sync for Op {}

impl IoTarget for Op {
    fn completed(self: Arc<Self>, op: Box<IoOp>, outcome: Result<usize, u32>) {
        self.in_flight.store(0, Ordering::Release);
        drop(op);
        self.cell.complete(outcome);
    }
}

impl Op {
    pub(crate) fn new() -> Arc<Op> {
        Arc::new(Op {
            cell: OpCell::default(),
            in_flight: AtomicUsize::new(0),
            buffer: UnsafeCell::new(Vec::new()),
        })
    }

    /// Make `call` with a fresh reactor operation; answer whether it is in
    /// flight. `call` answers Winsock's result (true, or false with the
    /// last error), as `WSARecv`, `WSASend` and `ConnectEx` do. A call that
    /// fails at once takes its operation back and completes the cell, so
    /// nobody waits.
    fn post(self: &Arc<Self>, call: impl FnOnce(*mut OVERLAPPED) -> bool) -> Result<(), Code> {
        self.cell.reset();
        let target: Arc<dyn IoTarget> = Arc::clone(self) as Arc<dyn IoTarget>;
        let raw = IoOp::new(0, Vec::new(), target).into_raw();
        self.in_flight.store(raw as usize, Ordering::Release);
        if call(raw) {
            return Ok(());
        }
        let error = last_error();
        if error == ERROR_IO_PENDING {
            return Ok(());
        }
        self.in_flight.store(0, Ordering::Release);
        // SAFETY: the call failed at once, so no packet will come for `raw`.
        drop(unsafe { IoOp::from_raw(raw) });
        self.cell.complete(Err(error));
        Err(error)
    }

    /// The bytes a completed send carried.
    ///
    /// # Safety
    ///
    /// No call is in flight, and the caller holds the connection's lock,
    /// so nothing else touches the buffer.
    #[allow(clippy::mut_from_ref)]
    pub(crate) unsafe fn buffer(&self) -> &mut Vec<u8> {
        // SAFETY: the caller's promise.
        unsafe { &mut *self.buffer.get() }
    }
}

/// The Winsock code for a completion's Windows error. The reactor turns a
/// packet's NTSTATUS into a Windows (`ERROR_*`) code; `conn.rs` reads the
/// `WSAE*` codes Winsock's own calls answer.
fn winsock_code(error: u32) -> Code {
    match error {
        ERROR_CONNECTION_REFUSED | ERROR_PORT_UNREACHABLE => WSAECONNREFUSED as Code,
        ERROR_NETWORK_UNREACHABLE => WSAENETUNREACH as Code,
        ERROR_HOST_UNREACHABLE => WSAEHOSTUNREACH as Code,
        ERROR_SEM_TIMEOUT => WSAETIMEDOUT as Code,
        ERROR_NETNAME_DELETED => WSAECONNRESET as Code,
        ERROR_CONNECTION_ABORTED => WSAECONNABORTED as Code,
        other => other,
    }
}

/// An overlapped TCP socket on the reactor's port. Dropping it closes it
/// abortively.
pub(crate) struct Socket(SOCKET);

impl Socket {
    /// A socket for `addr`'s family, bound to any local address and
    /// associated with the reactor.
    pub(crate) fn for_addr(addr: &SocketAddr) -> Result<Socket, Code> {
        #[cfg(test)]
        super::tests::touched(super::tests::Touch::Socket);
        winsock()?;
        let family = if addr.is_ipv4() { AF_INET } else { AF_INET6 };
        let socket = Socket(raw_socket(family)?);
        let any = if addr.is_ipv4() {
            SocketAddr::from(([0, 0, 0, 0], 0))
        } else {
            SocketAddr::from(([0u16; 8], 0))
        };
        let (raw, len) = raw_addr(&any);
        // SAFETY: binding our socket to a local address we built.
        if unsafe { bind(socket.0, (&raw const raw).cast(), len) } != 0 {
            return Err(last_error());
        }
        reactor::reactor().associate(socket.0 as HANDLE)?;
        Ok(socket)
    }

    /// Start `ConnectEx` to `addr` with `op`.
    pub(crate) fn connect(&self, op: &Arc<Op>, addr: &SocketAddr) -> Result<(), Code> {
        let connect_ex = winsock()?.connect_ex.expect("ConnectEx");
        let (raw, len) = raw_addr(addr);
        op.post(|overlapped| {
            // SAFETY: `raw` is read during the call; `overlapped` is a
            // reactor operation the kernel owns until its packet.
            unsafe {
                connect_ex(
                    self.0,
                    (&raw const raw).cast(),
                    len,
                    null(),
                    0,
                    null_mut(),
                    overlapped,
                ) != 0
            }
        })
    }

    /// After `ConnectEx` completed: make the socket a full one, and
    /// non-blocking for `recv` and `send` (overlapped calls are unaffected).
    pub(crate) fn connected(&self) -> Result<(), Code> {
        let on: u32 = 1;
        // SAFETY: plain socket options on our socket.
        unsafe {
            if setsockopt(self.0, SOL_SOCKET, SO_UPDATE_CONNECT_CONTEXT, null(), 0) != 0 {
                return Err(last_error());
            }
            let mut nonblocking: u32 = 1;
            if ioctlsocket(self.0, FIONBIO, &mut nonblocking) != 0 {
                return Err(last_error());
            }
            setsockopt(
                self.0,
                IPPROTO_TCP,
                TCP_NODELAY,
                (&raw const on).cast(),
                size_of::<u32>() as i32,
            );
        }
        Ok(())
    }

    /// The result of `op`'s completed call: bytes moved, or the Winsock
    /// error.
    pub(crate) fn result(&self, op: &Op) -> Result<u32, Code> {
        match op.cell.done() {
            Some(Ok(bytes)) => Ok(bytes as u32),
            Some(Err(error)) => Err(winsock_code(error)),
            None => Err(ERROR_IO_PENDING),
        }
    }

    /// Wait for data: a zero-byte receive, so an idle connection holds no
    /// buffer.
    pub(crate) fn wait_readable(&self, op: &Arc<Op>) -> Result<(), Code> {
        op.post(|overlapped| {
            let buffer = WSABUF {
                len: 0,
                buf: null_mut(),
            };
            let mut flags = 0u32;
            // SAFETY: a zero-byte receive; `overlapped` is a reactor operation.
            unsafe { WSARecv(self.0, &buffer, 1, null_mut(), &mut flags, overlapped, None) == 0 }
        })
    }

    /// Take up to `max` bytes that have arrived, without waiting. `Ok(None)`
    /// when none has (wait again); an empty list when the peer ended.
    pub(crate) fn take(&self, max: usize) -> Result<Option<Vec<u8>>, Code> {
        let mut bytes = vec![0u8; max.clamp(1, i32::MAX as usize)];
        // SAFETY: a non-blocking receive into a local buffer.
        let n = unsafe { recv(self.0, bytes.as_mut_ptr(), bytes.len() as i32, 0) };
        if n == SOCKET_ERROR {
            let error = last_error();
            return if error == WSAEWOULDBLOCK as Code {
                Ok(None)
            } else {
                Err(error)
            };
        }
        bytes.truncate(n as usize);
        Ok(Some(bytes))
    }

    /// Start sending `bytes` from `op`'s own buffer.
    pub(crate) fn send(&self, op: &Arc<Op>, bytes: &[u8]) -> Result<(), Code> {
        // SAFETY: nothing is in flight on `op` (its last packet was
        // dequeued), so its buffer is ours to fill.
        let buffer = unsafe { op.buffer() };
        buffer.clear();
        buffer.extend_from_slice(bytes);
        self.send_buffer(op)
    }

    /// Start sending what is left in `op`'s buffer (after a short send).
    pub(crate) fn send_buffer(&self, op: &Arc<Op>) -> Result<(), Code> {
        // SAFETY: as in `send`.
        let buffer = unsafe { op.buffer() };
        let wsabuf = WSABUF {
            len: buffer.len() as u32,
            buf: buffer.as_mut_ptr(),
        };
        op.post(|overlapped| {
            // SAFETY: the buffer lives in `op`, which the reactor operation
            // `overlapped` holds a reference on until its packet.
            unsafe { WSASend(self.0, &wsabuf, 1, null_mut(), 0, overlapped, None) == 0 }
        })
    }

    /// Ask for a prompt completion of `op`'s call. Its packet still comes.
    pub(crate) fn cancel(&self, op: &Op) {
        let overlapped = op.in_flight.load(Ordering::Acquire);
        if overlapped != 0 {
            // SAFETY: cancelling one of our own calls; never blocks. Windows
            // only compares the pointer with this socket's pending calls, so
            // one whose packet came meanwhile matches nothing.
            unsafe { CancelIoEx(self.0 as HANDLE, overlapped as *const OVERLAPPED) };
        }
    }

    /// Send what the kernel takes now, without waiting: for a
    /// `close_notify` on the way out. Answers the bytes taken.
    pub(crate) fn send_now(&self, bytes: &[u8]) -> usize {
        // SAFETY: a non-blocking send from a local buffer.
        let n = unsafe {
            send(
                self.0,
                bytes.as_ptr(),
                bytes.len().min(i32::MAX as usize) as i32,
                0,
            )
        };
        usize::try_from(n).unwrap_or(0)
    }

    /// Ask for a prompt completion of every call in flight on the socket.
    /// The packets still come, and still release their operations.
    pub(crate) fn cancel_all(&self) {
        // SAFETY: cancelling our own socket's calls; never blocks.
        unsafe { CancelIoEx(self.0 as HANDLE, null()) };
    }

    /// Close without a reset, after a `close_notify`: Windows sends what is
    /// queued and then a FIN, in the background. Never blocks.
    pub(crate) fn close_gracefully(mut self) {
        let socket = std::mem::replace(&mut self.0, INVALID_SOCKET);
        // SAFETY: closing our socket once; linger is off, so this returns
        // at once.
        unsafe { closesocket(socket) };
    }
}

impl Drop for Socket {
    /// Close abortively: a reset, at once, with nothing lingering.
    fn drop(&mut self) {
        if self.0 == INVALID_SOCKET {
            return;
        }
        let linger = LINGER {
            l_onoff: 1,
            l_linger: 0,
        };
        // SAFETY: our socket, closed once.
        unsafe {
            setsockopt(
                self.0,
                SOL_SOCKET,
                SO_LINGER,
                (&raw const linger).cast(),
                size_of::<LINGER>() as i32,
            );
            closesocket(self.0);
        }
    }
}
