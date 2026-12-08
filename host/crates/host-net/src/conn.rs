//! A connection's state: its transport, the StartTLS guard, how its input
//! ended, and how it closes.
//!
//! The StartTLS guard. A protocol upgrades a plain connection after its own
//! negotiation (LDAP's StartTLS extended operation, SMTP's `STARTTLS`). Any
//! plaintext received and not yet read at that moment arrived before the
//! encryption, from anyone on the path, and would be read afterwards as if
//! it came through TLS: the "STARTTLS command injection" class
//! (CVE-2011-0411 and its many relatives). So the upgrade is refused while
//! a byte of plaintext is buffered, or while a receive that could still
//! deliver some is in flight.
//!
//! Ends. On a plain connection a TCP FIN is a clean end. On a TLS connection
//! only a `close_notify` is; a FIN without one is [`EndKind::Truncated`],
//! since an attacker who can inject a FIN can cut a message short.
//!
//! Closing. On TLS, `close!` sends `close_notify` without waiting for the
//! peer's, with a short deadline ([`CLOSE_NOTIFY_MS`]), then closes
//! abortively. A plain connection closes abortively at once. The reaper
//! runs this; it never waits on the peer.

use crate::budget::{CLOSE_NOTIFY_MS, expired};
use crate::io::{EndKind, Inbound, IoFailure, LineStep, ReadStep};

/// What carries the connection's bytes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Transport {
    Plain,
    /// A StartTLS handshake is under way on a connection that was plain.
    Upgrading,
    Tls,
}

/// What the shell saw of the peer ending.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PeerSignal {
    /// The TCP stream ended (a zero-byte receive).
    Fin,
    /// A TLS `close_notify` alert arrived.
    CloseNotify,
    /// The connection was reset.
    Reset,
}

/// Why `start_tls!` was refused. Nothing was sent.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum StartTlsRefusal {
    /// Plaintext was received and not read. It would be taken as protected.
    UnreadPlaintext { bytes: usize },
    /// A receive is in flight and could still deliver plaintext.
    ReceiveInFlight,
    /// The connection already uses TLS, or is upgrading.
    AlreadyTls,
    /// The peer has ended the connection.
    InputEnded,
    /// The connection is closing or closed.
    Closed,
}

/// A contract violation by the shell or the job's wrapper.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ConnError {
    /// A read was asked while a receive is in flight.
    ReceiveInFlight,
    /// A completion arrived with no receive in flight.
    NoReceiveInFlight,
    /// A TLS event on a connection with no TLS.
    NotTls,
}

/// What the shell does next to close.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CloseStep {
    /// Send a TLS `close_notify`, giving up at `deadline`; then report
    /// [`Connection::on_close_notify_sent`] or [`Connection::on_tick`].
    SendCloseNotify { deadline: u64 },
    /// Close the socket abortively. The connection is closed.
    Abort,
    /// Nothing: the close is waiting for the `close_notify` send.
    Wait,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum CloseState {
    Open,
    SendingCloseNotify { deadline: u64 },
    Closed,
}

/// One connection's state, apart from its socket and TLS context, which
/// the shell owns.
#[derive(Debug)]
pub struct Connection {
    transport: Transport,
    inbound: Inbound,
    receiving: bool,
    close_notify_seen: bool,
    close: CloseState,
}

impl Connection {
    /// A connection that is plain, or (`connect_tls!`) TLS from the first
    /// byte, once its handshake has completed.
    pub fn new(transport: Transport, inbound: Inbound) -> Self {
        Connection {
            transport,
            inbound,
            receiving: false,
            close_notify_seen: false,
            close: CloseState::Open,
        }
    }

    pub fn transport(&self) -> Transport {
        self.transport
    }

    pub fn buffered(&self) -> usize {
        self.inbound.buffered()
    }

    pub fn is_closed(&self) -> bool {
        self.close == CloseState::Closed
    }

    pub fn receiving(&self) -> bool {
        self.receiving
    }

    fn closed_failure(&self) -> Option<IoFailure> {
        (self.close != CloseState::Open).then_some(IoFailure::Closed)
    }

    /// `read!(n)`. On [`ReadStep::Receive`] the shell posts a receive and
    /// reports it with `on_received`, `on_peer` or `on_receive_failed`.
    pub fn read(&mut self, n: u64) -> Result<ReadStep, ConnError> {
        if let Some(failure) = self.closed_failure() {
            return Ok(ReadStep::Failed(failure));
        }
        if self.receiving {
            return Err(ConnError::ReceiveInFlight);
        }
        let step = self.inbound.read(n);
        self.receiving = matches!(step, ReadStep::Receive { .. });
        Ok(step)
    }

    /// The next line, for `lines`.
    pub fn read_line(&mut self) -> Result<LineStep, ConnError> {
        if let Some(failure) = self.closed_failure() {
            return Ok(LineStep::Failed(failure));
        }
        if self.receiving {
            return Err(ConnError::ReceiveInFlight);
        }
        let step = self.inbound.read_line();
        self.receiving = matches!(step, LineStep::Receive { .. });
        Ok(step)
    }

    fn finish_receive(&mut self) -> Result<(), ConnError> {
        if !self.receiving {
            return Err(ConnError::NoReceiveInFlight);
        }
        self.receiving = false;
        Ok(())
    }

    /// The receive completed with bytes: from the socket, or decrypted.
    pub fn on_received(&mut self, bytes: &[u8]) -> Result<(), ConnError> {
        self.finish_receive()?;
        self.inbound.on_received(bytes);
        Ok(())
    }

    /// The receive failed with this Windows error.
    pub fn on_receive_failed(&mut self, code: u32) -> Result<(), ConnError> {
        self.finish_receive()?;
        self.inbound.on_failed(code);
        Ok(())
    }

    /// The receive was abandoned at the read's `io_timeout` (its cancelled
    /// completion has arrived). Nothing arrived, and nothing was lost: the
    /// connection stays usable, and the next read receives again.
    pub fn on_receive_timed_out(&mut self) -> Result<(), ConnError> {
        self.finish_receive()
    }

    /// The peer ended or reset the connection, or sent `close_notify`.
    /// Ends the receive in flight, if there is one.
    pub fn on_peer(&mut self, signal: PeerSignal) -> Result<(), ConnError> {
        self.receiving = false;
        let end = match (signal, self.transport) {
            (PeerSignal::Reset, _) => EndKind::Reset,
            (PeerSignal::CloseNotify, Transport::Plain) => return Err(ConnError::NotTls),
            (PeerSignal::CloseNotify, _) => {
                self.close_notify_seen = true;
                EndKind::Clean
            }
            (PeerSignal::Fin, Transport::Plain) => EndKind::Clean,
            (PeerSignal::Fin, _) if self.close_notify_seen => EndKind::Clean,
            (PeerSignal::Fin, _) => EndKind::Truncated,
        };
        self.inbound.on_end(end);
        Ok(())
    }

    /// Whether `start_tls!` may begin, without changing anything.
    pub fn start_tls_check(&self) -> Result<(), StartTlsRefusal> {
        if self.close != CloseState::Open {
            return Err(StartTlsRefusal::Closed);
        }
        if self.transport != Transport::Plain {
            return Err(StartTlsRefusal::AlreadyTls);
        }
        if self.inbound.is_finished() {
            return Err(StartTlsRefusal::InputEnded);
        }
        if self.receiving {
            return Err(StartTlsRefusal::ReceiveInFlight);
        }
        match self.inbound.buffered() {
            0 => Ok(()),
            bytes => Err(StartTlsRefusal::UnreadPlaintext { bytes }),
        }
    }

    /// `start_tls!`: the guard, then the connection is upgrading. The
    /// shell runs the handshake over the same socket.
    pub fn start_tls(&mut self) -> Result<(), StartTlsRefusal> {
        self.start_tls_check()?;
        self.transport = Transport::Upgrading;
        Ok(())
    }

    /// The StartTLS handshake completed and the certificate was accepted.
    pub fn on_tls_established(&mut self) -> Result<(), ConnError> {
        if self.transport != Transport::Upgrading {
            return Err(ConnError::NotTls);
        }
        self.transport = Transport::Tls;
        Ok(())
    }

    /// `close!`, a stop, or the handle's last reference dropped.
    pub fn begin_close(&mut self, now: u64) -> CloseStep {
        match self.close {
            CloseState::Closed => return CloseStep::Abort,
            CloseState::SendingCloseNotify { .. } => return CloseStep::Wait,
            CloseState::Open => {}
        }
        let can_notify =
            self.transport == Transport::Tls && self.inbound.end() != Some(EndKind::Reset);
        if can_notify {
            let deadline = now.saturating_add(CLOSE_NOTIFY_MS);
            self.close = CloseState::SendingCloseNotify { deadline };
            CloseStep::SendCloseNotify { deadline }
        } else {
            self.close = CloseState::Closed;
            CloseStep::Abort
        }
    }

    /// The `close_notify` was sent, or its send failed. Either way the
    /// socket now closes abortively.
    pub fn on_close_notify_sent(&mut self) -> CloseStep {
        self.close = CloseState::Closed;
        CloseStep::Abort
    }

    /// Time passed while closing: past the deadline the send is abandoned.
    pub fn on_tick(&mut self, now: u64) -> CloseStep {
        match self.close {
            CloseState::SendingCloseNotify { deadline } if expired(now, deadline) => {
                self.close = CloseState::Closed;
                CloseStep::Abort
            }
            CloseState::SendingCloseNotify { .. } => CloseStep::Wait,
            CloseState::Closed => CloseStep::Abort,
            CloseState::Open => CloseStep::Wait,
        }
    }

    /// Whether `write!` may send now.
    pub fn write_check(&self) -> Result<(), IoFailure> {
        if let Some(failure) = self.closed_failure() {
            return Err(failure);
        }
        match self.inbound.end() {
            Some(EndKind::Reset) => Err(IoFailure::Reset),
            _ if self.transport == Transport::Upgrading => Err(IoFailure::Closed),
            _ => Ok(()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn plain() -> Connection {
        Connection::new(Transport::Plain, Inbound::new(64))
    }

    fn tls() -> Connection {
        Connection::new(Transport::Tls, Inbound::new(64))
    }

    #[test]
    fn injected_plaintext_blocks_the_upgrade() {
        // The server's "go ahead" and an attacker's bytes in one segment.
        let mut c = plain();
        assert_eq!(c.read_line(), Ok(LineStep::Receive { max: 65 }));
        c.on_received(b"220 Ready to start TLS\r\nEVIL\r\n")
            .unwrap();
        assert_eq!(
            c.read_line(),
            Ok(LineStep::Line(b"220 Ready to start TLS".to_vec()))
        );
        assert_eq!(
            c.start_tls(),
            Err(StartTlsRefusal::UnreadPlaintext { bytes: 6 })
        );
        assert_eq!(c.transport(), Transport::Plain);
    }

    #[test]
    fn the_upgrade_waits_for_no_receive_and_happens_once() {
        let mut c = plain();
        assert!(matches!(c.read(4), Ok(ReadStep::Receive { .. })));
        assert_eq!(c.start_tls(), Err(StartTlsRefusal::ReceiveInFlight));
        c.on_received(b"ok").unwrap();
        assert_eq!(c.read(4), Ok(ReadStep::Bytes(b"ok".to_vec())));
        assert_eq!(c.start_tls(), Ok(()));
        assert_eq!(c.write_check(), Err(IoFailure::Closed), "mid-handshake");
        assert_eq!(c.start_tls(), Err(StartTlsRefusal::AlreadyTls));
        c.on_tls_established().unwrap();
        assert_eq!(c.transport(), Transport::Tls);
        assert_eq!(c.write_check(), Ok(()));
        assert_eq!(c.start_tls(), Err(StartTlsRefusal::AlreadyTls));
    }

    #[test]
    fn a_timed_out_receive_leaves_the_connection_usable() {
        let mut c = plain();
        assert!(matches!(c.read(4), Ok(ReadStep::Receive { .. })));
        c.on_receive_timed_out().unwrap();
        assert!(!c.receiving());
        assert_eq!(c.on_receive_timed_out(), Err(ConnError::NoReceiveInFlight));
        assert!(matches!(c.read(4), Ok(ReadStep::Receive { .. })));
        c.on_received(b"late").unwrap();
        assert_eq!(c.read(4), Ok(ReadStep::Bytes(b"late".to_vec())));
        assert_eq!(c.write_check(), Ok(()));
    }

    #[test]
    fn a_fin_is_clean_on_plain_and_truncation_on_tls() {
        let mut p = plain();
        p.read(4).unwrap();
        p.on_peer(PeerSignal::Fin).unwrap();
        assert_eq!(p.read(4), Ok(ReadStep::Failed(IoFailure::Closed)));

        let mut t = tls();
        t.read(4).unwrap();
        t.on_peer(PeerSignal::Fin).unwrap();
        assert_eq!(t.read(4), Ok(ReadStep::Failed(IoFailure::Truncated)));

        let mut t = tls();
        t.read(4).unwrap();
        t.on_peer(PeerSignal::CloseNotify).unwrap();
        t.on_peer(PeerSignal::Fin).unwrap();
        assert_eq!(t.read(4), Ok(ReadStep::Failed(IoFailure::Closed)));
    }

    #[test]
    fn close_notify_on_plain_is_a_contract_violation() {
        assert_eq!(
            plain().on_peer(PeerSignal::CloseNotify),
            Err(ConnError::NotTls)
        );
    }

    #[test]
    fn tls_close_sends_close_notify_with_a_deadline() {
        let mut t = tls();
        assert_eq!(
            t.begin_close(1_000),
            CloseStep::SendCloseNotify {
                deadline: 1_000 + CLOSE_NOTIFY_MS
            }
        );
        assert_eq!(t.begin_close(1_001), CloseStep::Wait);
        assert_eq!(t.on_tick(1_100), CloseStep::Wait);
        assert_eq!(t.read(1), Ok(ReadStep::Failed(IoFailure::Closed)));
        assert_eq!(t.on_tick(1_000 + CLOSE_NOTIFY_MS), CloseStep::Abort);
        assert!(t.is_closed());

        let mut t = tls();
        t.begin_close(0);
        assert_eq!(t.on_close_notify_sent(), CloseStep::Abort);
        assert!(t.is_closed());
    }

    #[test]
    fn plain_reset_and_mid_handshake_closes_abort_at_once() {
        assert_eq!(plain().begin_close(0), CloseStep::Abort);
        let mut t = tls();
        t.read(1).unwrap();
        t.on_peer(PeerSignal::Reset).unwrap();
        assert_eq!(t.begin_close(0), CloseStep::Abort);
        let mut u = plain();
        u.start_tls().unwrap();
        assert_eq!(u.begin_close(0), CloseStep::Abort);
    }
}
