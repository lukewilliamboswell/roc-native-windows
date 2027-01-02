//! TCP and TLS for worker tasks: `Tcp`.
//!
//! The hosted functions here are bound only to `platform/TcpHost.roc`,
//! which only `platform/Tcp.roc` imports, so an app that never names
//! `Tcp` links none of this code, nor Winsock's, SChannel's or
//! CryptoAPI's imports (D11, `check_linked_features!`).
//!
//! Every call runs in this order: the context check (a task only, G6);
//! for a connect, the TCP policy on the name as written (`host-policy`'s
//! `tcp`), before any lookup, socket, slot or simulation; then, in a spec
//! that has not made TCP live, the simulation ([`simulated`], T2); then the
//! real thing. A connection is a slot of kind 24 in H's heap ([`conn`]),
//! real or simulated, and every wait parks the job's fiber through W's
//! primitive. Under `record-fixtures`, an endpoint the spec's `tcp-fixture`
//! names is connected to for real and what crosses it is recorded.
//!
//! Answers are byte lists: `0` then the payload, or one failure code and
//! its payload. `platform/Tcp.roc` decodes them, in one place.

mod conn;
mod lookup;
mod simulated;
mod socket;

#[cfg(test)]
mod tests;

use super::preempt::{self, StopCause};
use super::waits;
use super::workers::job_effect;
use crate::abi::{RocBox, RocList, try_box_worker_handle};
use crate::net::tls::{RootsError, TrustAnchors};
use crate::observe::EffectEvent;
use conn::{Failure, MintError, Opening, ReadKind};
use host_net::budget::IoTimeout;
use host_net::io::IoFailure;
use host_net::tls::{TlsFailure, status as tls_status};
use host_policy::context::{Effect, WrongContext};
use host_policy::grants::{Feature, Grant};
use host_policy::tcp::{Policy, Target};
use std::sync::atomic::{AtomicBool, Ordering};

/// Answer codes (N's range of effect codes, 64–111).
pub(crate) mod code {
    /// H's dead handle: sent away, closed by a stop, not the job's.
    pub(crate) const DEAD: u8 = 48;
    pub(crate) const NAME_NOT_FOUND: u8 = 64;
    pub(crate) const REFUSED: u8 = 65;
    pub(crate) const UNREACHABLE: u8 = 66;
    pub(crate) const CONNECT_TIMED_OUT: u8 = 67;
    /// Then the limit, a `u64`.
    pub(crate) const TOO_MANY_CONNECTIONS: u8 = 68;
    /// Then the Windows code, a `u32`.
    pub(crate) const CONNECT_UNAVAILABLE: u8 = 69;
    pub(crate) const CLOSED: u8 = 72;
    pub(crate) const TRUNCATED: u8 = 73;
    pub(crate) const RESET: u8 = 74;
    pub(crate) const TIMED_OUT: u8 = 75;
    /// Then the limit, a `u64`.
    pub(crate) const TOO_LARGE: u8 = 76;
    /// Then the Windows code, a `u32`.
    pub(crate) const UNAVAILABLE: u8 = 77;
    pub(crate) const UNKNOWN_ISSUER: u8 = 80;
    pub(crate) const EXPIRED: u8 = 81;
    pub(crate) const NAME_MISMATCH: u8 = 82;
    /// Then the Windows status, a `u32`.
    pub(crate) const HANDSHAKE_FAILED: u8 = 83;
    /// Then the bytes, a `u64`.
    pub(crate) const UNREAD_PLAINTEXT: u8 = 85;
    pub(crate) const ALREADY_TLS: u8 = 86;
    /// The shared `NotGranted`.
    pub(crate) const NOT_GRANTED: u8 = 253;
    pub(crate) const WRONG_CONTEXT: u8 = super::WrongContext::CODE;
}

/// The observatory's effect kinds for TCP (N's effect codes).
mod kind {
    pub(super) const CONNECT: u16 = 64;
    pub(super) const READ: u16 = 65;
    pub(super) const WRITE: u16 = 66;
    pub(super) const START_TLS: u16 = 67;
    pub(super) const CLOSE: u16 = 68;
}

/// Whether the app registered `Grants.tcp` (its install step ran).
static REGISTERED: AtomicBool = AtomicBool::new(false);

/// `Grants.tcp`: validate and seal the endpoints, and make the
/// connection kind's table, at startup.
#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_tcp(endpoints: RocList) -> u8 {
    let grant = Grant::Tcp(endpoints.bytes().to_vec());
    // SAFETY: Roc transferred one reference to the encoded endpoints.
    unsafe { endpoints.release_bytes() };
    crate::grants::register_with(Feature::Tcp, grant, || {
        std::sync::LazyLock::force(&conn::TABLE);
        REGISTERED.store(true, Ordering::Release);
    })
}

/// The sealed endpoints, or none when the app did not register TCP.
fn policy() -> Option<Policy> {
    #[cfg(test)]
    if let Some(policy) = tests::policy() {
        return Some(policy);
    }
    if !REGISTERED.load(Ordering::Acquire) {
        return None;
    }
    crate::grants::sealed().map(|grants| grants.tcp().clone())
}

/// The longest answer with no bytes read: a code and a `u64`.
const SHORT: usize = 9;

/// Reserve the job's memory for an answer of `len` bytes. Call with no
/// owned host value on the stack: it may park the job (Rules R2, R3).
fn reserve(len: usize) {
    preempt::gate_reserve(super::workers::reserve_bytes_for_list(len));
}

/// The answer as a Roc list; [`reserve`] first.
fn encode(answer: Result<&[u8], Failure>) -> RocList {
    let mut head = [0u8; 9];
    let (head, payload): (&[u8], &[u8]) = match answer {
        Ok(payload) => (&head[..1], payload),
        Err(failure) => {
            let len = put_failure(&mut head, failure);
            (&head[..len], &[])
        }
    };
    let list = RocList::try_owned_filled(head.len() + payload.len(), |out| {
        out[..head.len()].copy_from_slice(head);
        out[head.len()..].copy_from_slice(payload);
        true
    });
    list.unwrap_or_else(|| {
        preempt::set_pending_fate(StopCause::OutOfMemory);
        RocList::EMPTY
    })
}

/// Write `failure`'s code and payload; answer their length.
fn put_failure(out: &mut [u8; 9], failure: Failure) -> usize {
    let with_u32 = |out: &mut [u8; 9], code: u8, value: u32| {
        out[0] = code;
        out[1..5].copy_from_slice(&value.to_le_bytes());
        5
    };
    let with_u64 = |out: &mut [u8; 9], code: u8, value: u64| {
        out[0] = code;
        out[1..9].copy_from_slice(&value.to_le_bytes());
        9
    };
    let only = |out: &mut [u8; 9], code: u8| {
        out[0] = code;
        1
    };
    match failure {
        Failure::Dead => only(out, code::DEAD),
        Failure::NotGranted => only(out, code::NOT_GRANTED),
        Failure::WrongContext => only(out, code::WRONG_CONTEXT),
        Failure::NameNotFound => only(out, code::NAME_NOT_FOUND),
        Failure::Refused => only(out, code::REFUSED),
        Failure::Unreachable => only(out, code::UNREACHABLE),
        Failure::ConnectTimedOut => only(out, code::CONNECT_TIMED_OUT),
        Failure::TooManyConnections(limit) => with_u64(out, code::TOO_MANY_CONNECTIONS, limit),
        Failure::ConnectUnavailable(os) => with_u32(out, code::CONNECT_UNAVAILABLE, os),
        Failure::Io(io) => match io {
            IoFailure::Closed => only(out, code::CLOSED),
            IoFailure::Truncated => only(out, code::TRUNCATED),
            IoFailure::Reset => only(out, code::RESET),
            IoFailure::TimedOut => only(out, code::TIMED_OUT),
            IoFailure::TooLarge { limit } => with_u64(out, code::TOO_LARGE, limit as u64),
            IoFailure::Unavailable(os) => with_u32(out, code::UNAVAILABLE, os),
        },
        Failure::Tls(tls) => match tls {
            TlsFailure::UnknownIssuer => only(out, code::UNKNOWN_ISSUER),
            TlsFailure::Expired => only(out, code::EXPIRED),
            TlsFailure::NameMismatch => only(out, code::NAME_MISMATCH),
            TlsFailure::HandshakeFailed(status) => with_u32(out, code::HANDSHAKE_FAILED, status),
        },
        Failure::UnreadPlaintext(bytes) => with_u64(out, code::UNREAD_PLAINTEXT, bytes),
        Failure::AlreadyTls => only(out, code::ALREADY_TLS),
        Failure::Sim(sim) => only(out, sim),
    }
}

/// Run one effect on a connection, recorded in the observatory.
fn observed<T>(
    kind: u16,
    bytes: impl Fn(&T) -> u64,
    f: impl FnOnce() -> Result<T, Failure>,
) -> Result<T, Failure> {
    let id = crate::observe::next_id();
    super::note(id, kind, EffectEvent::Started, 0, "");
    let result = f();
    let (event, outcome, size) = match &result {
        Ok(value) => (EffectEvent::Completed, "ok", bytes(value)),
        Err(Failure::Io(IoFailure::TimedOut) | Failure::ConnectTimedOut) => {
            (EffectEvent::TimedOut, "timed-out", 0)
        }
        Err(_) => (EffectEvent::Completed, "error", 0),
    };
    super::note(id, kind, event, size, outcome);
    result
}

fn context() -> Result<(), Failure> {
    crate::context::check(Effect::Tcp).map_err(|_| Failure::WrongContext)
}

/// A connect request as `Tcp.roc` encodes it: mode (0 plain, 1 TLS), port
/// (u16), connect timeout ms (u32), io timeout (0 then ms as u32, or 1
/// and 0 for unlimited), host (u32 length and UTF-8), extra roots (0, or
/// 1 then u32 length and PEM).
struct Request<'a> {
    tls: bool,
    port: u16,
    connect_timeout_ms: u32,
    io_timeout: IoTimeout,
    host: &'a str,
    roots: Option<&'a [u8]>,
}

fn decode(bytes: &[u8]) -> Option<Request<'_>> {
    let mut at = 0usize;
    let mut take = |n: usize| -> Option<&[u8]> {
        let slice = bytes.get(at..at.checked_add(n)?)?;
        at += n;
        Some(slice)
    };
    let tls = match take(1)?[0] {
        0 => false,
        1 => true,
        _ => return None,
    };
    let port = u16::from_le_bytes(take(2)?.try_into().ok()?);
    let connect_timeout_ms = u32::from_le_bytes(take(4)?.try_into().ok()?);
    let io_kind = take(1)?[0];
    let io_ms = u32::from_le_bytes(take(4)?.try_into().ok()?);
    let io_timeout = match io_kind {
        0 => IoTimeout::Ms(io_ms),
        1 => IoTimeout::Unlimited,
        _ => return None,
    };
    let host_len = u32::from_le_bytes(take(4)?.try_into().ok()?) as usize;
    let host = std::str::from_utf8(take(host_len)?).ok()?;
    let roots = match take(1)?[0] {
        0 => None,
        1 => {
            let len = u32::from_le_bytes(take(4)?.try_into().ok()?) as usize;
            Some(take(len)?)
        }
        _ => return None,
    };
    (at == bytes.len()).then_some(Request {
        tls,
        port,
        connect_timeout_ms,
        io_timeout,
        host,
        roots,
    })
}

/// The policy's verdict, made before anything else touches the network:
/// the proof the spec's simulated network asks for. Only [`admit`] makes
/// one, after the policy admitted the endpoint as written.
pub(crate) struct Admitted {
    target: Target,
    /// The host in the policy's canonical form, as a fixture is bound to.
    text: String,
}

impl host_spec_io::net::Admitted for Admitted {
    fn endpoint(&self) -> (&str, u16) {
        (&self.text, self.target.port)
    }
}

/// What a connect does once admitted: all `Copy`, so nothing owned stays
/// on the job's stack while it waits (Rule R2).
enum Admission {
    /// A real connection in the slot `token`.
    Real {
        token: u64,
        tls: bool,
        port: u16,
        connect_timeout_ms: u32,
    },
    /// A spec's simulated connection, answered at a simulated time.
    Simulated {
        decided: simulated::Decided,
        connect_timeout_ms: u32,
    },
}

enum AdmitError {
    Failed(Failure),
    WaitSlot(host_handles::slot::Owner),
}

impl From<Failure> for AdmitError {
    fn from(failure: Failure) -> Self {
        AdmitError::Failed(failure)
    }
}

/// Decode, check the context and the policy, then take a slot: a real
/// connection's, or in a spec that simulates TCP, the simulation's.
fn admit(request: &[u8]) -> Result<Admission, AdmitError> {
    context()?;
    let request = decode(request).ok_or(Failure::ConnectUnavailable(tls_status::E_INVALIDARG))?;
    let target = Target::parse(request.host, request.port).ok_or(Failure::NotGranted)?;
    let policy = policy().ok_or(Failure::NotGranted)?;
    if !policy.admits(&target) {
        return Err(AdmitError::Failed(Failure::NotGranted));
    }
    let text = target.host.text();
    let admitted = Admitted { target, text };
    // In a spec, TCP is simulated unless the spec made it live: a spec
    // opens no real socket, except to an endpoint `record-fixtures` records.
    let record = if simulated::simulates() {
        let (host, port) = host_spec_io::net::Admitted::endpoint(&admitted);
        crate::spec::io::with(|io| io.record_connection(host, port, request.tls)).flatten()
    } else {
        None
    };
    let simulate = record.is_none() && simulated::simulates();
    let roots = match request.roots {
        None => None,
        Some(pem) => Some(TrustAnchors::from_pem(pem).map_err(|error| {
            let status = match error {
                RootsError::Certificate { status, .. } | RootsError::Unavailable(status) => status,
                RootsError::Pem(_) => tls_status::E_INVALIDARG,
            };
            if request.tls {
                Failure::Tls(TlsFailure::HandshakeFailed(status))
            } else {
                Failure::ConnectUnavailable(status)
            }
        })?),
    };
    let opening = Opening {
        tls: request.tls,
        host: admitted.target.host.clone(),
        port: request.port,
        connect_timeout_ms: request.connect_timeout_ms,
        io_timeout: request.io_timeout,
        roots,
        record,
    };
    if simulate {
        if let Err(err) = conn::check_slot_room() {
            return Err(match err {
                MintError::Pending(owner) => AdmitError::WaitSlot(owner),
                MintError::Full(limit) => {
                    AdmitError::Failed(Failure::TooManyConnections(u64::from(limit)))
                }
            });
        }
        return Ok(Admission::Simulated {
            decided: simulated::open(&admitted, &opening),
            connect_timeout_ms: opening.connect_timeout_ms,
        });
    }
    let token = conn::mint(&opening, None).map_err(|err| match err {
        MintError::Pending(owner) => AdmitError::WaitSlot(owner),
        MintError::Full(limit) => AdmitError::Failed(Failure::TooManyConnections(u64::from(limit))),
    })?;
    Ok(Admission::Real {
        token: token.0,
        tls: opening.tls,
        port: opening.port,
        connect_timeout_ms: opening.connect_timeout_ms,
    })
}

fn connect(request: &[u8]) -> Result<u64, Failure> {
    let admission = loop {
        match admit(request) {
            Ok(admission) => break admission,
            Err(AdmitError::Failed(failure)) => return Err(failure),
            Err(AdmitError::WaitSlot(owner)) => {
                // All owned values from `admit` were dropped before parking (Rule R2).
                waits::wait_for_slot(conn::KIND, || !conn::TABLE.has_room(owner, 1))
                    .map_err(|_| Failure::WrongContext)?;
            }
        }
    };
    let (token, tls, port, timeout) = match admission {
        Admission::Real {
            token,
            tls,
            port,
            connect_timeout_ms,
        } => (token, tls, port, connect_timeout_ms),
        Admission::Simulated {
            decided,
            connect_timeout_ms,
        } => return simulated::connect(decided, connect_timeout_ms),
    };
    match conn::connect(token, tls, port, timeout) {
        Ok(()) => Ok(token),
        Err(failure) => {
            conn::log_failure(token, failure);
            conn::abandon(host_handles::token::Token(token));
            Err(failure)
        }
    }
}

/// Hosted as `roc_tcp_connect` (`TcpHost.connect!`): `0` and the new
/// connection's token (u64), which `TcpHost.boxed!` turns into its box; or
/// a failure.
#[unsafe(no_mangle)]
extern "C" fn roc_tcp_connect(request: RocList) -> RocList {
    job_effect(|| {
        let answer = observed(kind::CONNECT, |_| 0, || connect(request.bytes()));
        // SAFETY: Roc transferred one reference to the request.
        unsafe { request.release_bytes() };
        reserve(SHORT);
        match answer {
            Ok(token) => {
                crate::observe::emit_transition_snapshot(
                    "tcp_connection",
                    &format!("tcp-{token}"),
                    "65536 1048576 0 0 0 0 0 0 0 0 0".into(),
                );
                encode(Ok(&token.to_le_bytes()))
            }
            Err(failure) => encode(Err(failure)),
        }
    })
}

/// Hosted as `roc_tcp_box` (`TcpHost.boxed!`): the box of a connection the
/// job just opened. Asked twice, or of any other token, it answers a box
/// that names nothing, on which every call answers `Closed`.
#[unsafe(no_mangle)]
extern "C" fn roc_tcp_box(token: u64) -> RocBox {
    job_effect(|| {
        preempt::gate_reserve(super::workers::reserve_bytes_for_handles(1));
        if conn::take_box(token) {
            return super::handles::slot_box(host_handles::token::Token(token));
        }
        try_box_worker_handle(0).unwrap_or_else(|| {
            preempt::set_pending_fate(StopCause::OutOfMemory);
            std::ptr::null_mut()
        })
    })
}

fn read(token: u64, kind: ReadKind) -> RocList {
    let answer = observed(
        self::kind::READ,
        |bytes: &Vec<u8>| bytes.len() as u64,
        || {
            context()?;
            conn::read(token, kind)
        },
    );
    match answer {
        Ok(bytes) => {
            // Reserve for the answer with nothing owned on the stack (Rules
            // R2, R3): the bytes wait in the connection meanwhile.
            let len = bytes.len();
            let instance = format!("tcp-{token}");
            match kind {
                ReadKind::Bytes(_) => {
                    crate::observe::emit_transition_step(
                        "tcp_connection",
                        &instance,
                        "received",
                        format!("{len} 0 0"),
                    );
                }
                ReadKind::Line => {
                    crate::observe::emit_transition_step(
                        "tcp_connection",
                        &instance,
                        "lines",
                        format!("{len}"),
                    );
                }
            }
            conn::stash(token, bytes);
            reserve(len + 1);
            encode(Ok(&conn::unstash(token)))
        }
        Err(failure) => {
            crate::observe::emit_transition_step(
                "tcp_connection",
                &format!("tcp-{token}"),
                "fails",
                String::new(),
            );
            reserve(SHORT);
            encode(Err(failure))
        }
    }
}

/// Hosted as `roc_tcp_read` (`TcpHost.read!`): `0` and at most `max`
/// bytes, never none; or a failure.
#[unsafe(no_mangle)]
extern "C" fn roc_tcp_read(token: u64, max: u64) -> RocList {
    job_effect(|| read(token, ReadKind::Bytes(max)))
}

/// Hosted as `roc_tcp_read_line` (`TcpHost.read_line!`): `0` and the next
/// line without its line ending; or a failure.
#[unsafe(no_mangle)]
extern "C" fn roc_tcp_read_line(token: u64) -> RocList {
    job_effect(|| read(token, ReadKind::Line))
}

/// Hosted as `roc_tcp_write` (`TcpHost.write!`): `0` once every byte was
/// sent; or a failure.
#[unsafe(no_mangle)]
extern "C" fn roc_tcp_write(token: u64, bytes: RocList) -> RocList {
    job_effect(|| {
        let len = bytes.bytes().len() as u64;
        let answer = observed(
            kind::WRITE,
            |_| len,
            || {
                context()?;
                conn::write(token, bytes.bytes())
            },
        );
        // SAFETY: Roc transferred one reference to the bytes.
        unsafe { bytes.release_bytes() };
        if answer.is_ok() {
            crate::observe::emit_transition_step(
                "tcp_connection",
                &format!("tcp-{token}"),
                "sent",
                format!("{len}"),
            );
        } else {
            crate::observe::emit_transition_step(
                "tcp_connection",
                &format!("tcp-{token}"),
                "fails",
                String::new(),
            );
        }
        reserve(SHORT);
        encode(answer.map(|()| &[][..]))
    })
}

/// Hosted as `roc_tcp_start_tls` (`TcpHost.start_tls!`).
#[unsafe(no_mangle)]
extern "C" fn roc_tcp_start_tls(token: u64) -> RocList {
    job_effect(|| {
        let answer = observed(
            kind::START_TLS,
            |_| 0,
            || {
                context()?;
                conn::start_tls(token)
            },
        );
        reserve(SHORT);
        encode(answer.map(|()| &[][..]))
    })
}

/// Hosted as `roc_tcp_close` (`TcpHost.close!`).
#[unsafe(no_mangle)]
extern "C" fn roc_tcp_close(token: u64) -> RocList {
    job_effect(|| {
        let answer = observed(
            kind::CLOSE,
            |_| 0,
            || {
                context()?;
                conn::close(token)
            },
        );
        if answer.is_ok() {
            crate::observe::emit_transition_step(
                "tcp_connection",
                &format!("tcp-{token}"),
                "close",
                String::new(),
            );
        }
        reserve(SHORT);
        encode(answer.map(|()| &[][..]))
    })
}

/// The crawl benchmark's job (`crawl_bench.rs`, `CRAWL_WAIT=socket`):
/// connect to a loopback server on `port`, retrying while its backlog is
/// full, and wait for one line. Nothing owned is on the stack while it
/// waits, so a stopped job leaks nothing.
#[cfg(test)]
pub(super) fn crawl_read(port: u16) -> bool {
    tests::grant_loopback(port);
    let mut request = [0u8; 26];
    request[1..3].copy_from_slice(&port.to_le_bytes());
    request[3..7].copy_from_slice(&30_000u32.to_le_bytes());
    request[7] = 1;
    request[12..16].copy_from_slice(&9u32.to_le_bytes());
    request[16..25].copy_from_slice(b"127.0.0.1");
    loop {
        match connect(&request) {
            Ok(token) => {
                let read = conn::read(token, ReadKind::Line);
                if let Err(failure) = &read {
                    eprintln!("crawl read failed: {failure:?}");
                }
                return read.is_ok();
            }
            Err(Failure::Refused) => {
                let pause = std::time::Instant::now() + std::time::Duration::from_millis(5);
                if super::waits::sleep_until(pause).is_err() {
                    return false;
                }
            }
            Err(failure) => {
                eprintln!("crawl connect failed: {failure:?}");
                return false;
            }
        }
    }
}

/// Connections in the heap, live or retired, for the crawl benchmark.
#[cfg(test)]
pub(super) fn live_connections() -> u32 {
    conn::live()
}
