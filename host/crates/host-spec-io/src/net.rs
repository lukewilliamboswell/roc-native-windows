//! The simulated network: endpoints scripted from fixtures, and the
//! connections they serve.
//!
//! **Policy first.** [`Network::connect`] takes an [`Admitted`]: the proof
//! that the app's TCP grant admits the endpoint, made by the policy check
//! in the host crate after it has matched the name as written. The
//! network looks the fixture up by the admitted endpoint and by nothing
//! else. Nothing in this crate implements `Admitted`, and no fixture
//! carries one, so a fixture can script an endpoint but never open one: a
//! spec with a fixture for an endpoint the app was not granted still gets
//! `NotPermitted`, from the policy check, before the simulation is asked.
//!
//! **Names.** The network compares endpoint names exactly. The shell
//! passes both the spec's name and the admitted name through the TCP
//! policy's canonical form (case, trailing dot), so they agree.
//!
//! **No fixture.** A granted endpoint the spec scripted nothing for answers
//! [`SimFailure::NoFixture`], and one asked for more connections than it
//! scripts answers [`SimFailure::Exhausted`]. Nothing real is opened.

use crate::codes::{Mismatch, SimFailure, Unit};
use crate::fixture::{ConnectOutcome, ConnectionScript, TcpFixture, TlsOutcome};
use crate::transcript::{ServerStep, Transcript, Until, UpgradeStep};
use host_net::conn::{CloseStep, ConnError, Connection, PeerSignal, StartTlsRefusal, Transport};
use host_net::io::{EndKind, Inbound, IoFailure, LineStep, READ_LIMIT, ReadStep};
use std::collections::BTreeMap;

/// The proof that the TCP policy admitted an endpoint. Only the host
/// crate's policy check implements it.
pub trait Admitted {
    /// The endpoint, with its name in the policy's canonical form.
    fn endpoint(&self) -> (&str, u16);
}

/// `connect!` or `connect_tls!`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Mode {
    Plain,
    Tls,
}

/// Why a simulated connect failed: N4's `ConnectError` and `TlsError`,
/// less what the shell decides itself (`NotPermitted`, `TimedOut`,
/// `TooManyConnections`), plus the simulation's own failures.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ConnectFailure {
    Refused,
    Unreachable,
    NameNotFound,
    Unavailable(u32),
    Tls(TlsOutcome),
    Sim(SimFailure),
}

#[derive(Debug)]
pub enum Connected {
    Ok(Box<SimConnection>),
    Failed(ConnectFailure),
}

/// The answer to a connect.
#[derive(Debug)]
pub enum Opening {
    /// Answer at virtual time `at`.
    At { at: u64, outcome: Connected },
    /// Never answered: the caller's `connect_timeout` decides, in virtual
    /// time.
    Silent,
}

#[derive(Debug)]
struct Endpoint {
    fixture: String,
    script: TcpFixture,
    served: usize,
}

/// A fixture is already bound to this endpoint.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AlreadyScripted {
    pub host: String,
    pub port: u16,
}

/// Every endpoint a spec scripted.
#[derive(Debug, Default)]
pub struct Network {
    endpoints: BTreeMap<(String, u16), Endpoint>,
}

impl Network {
    pub fn new() -> Self {
        Network::default()
    }

    /// Binds `fixture` (named as the spec names it) to an endpoint. A spec
    /// binds an endpoint once.
    pub fn script(
        &mut self,
        host: &str,
        port: u16,
        fixture: &str,
        script: TcpFixture,
    ) -> Result<(), AlreadyScripted> {
        let key = (host.to_owned(), port);
        if self.endpoints.contains_key(&key) {
            return Err(AlreadyScripted {
                host: host.to_owned(),
                port,
            });
        }
        self.endpoints.insert(
            key,
            Endpoint {
                fixture: fixture.to_owned(),
                script,
                served: 0,
            },
        );
        Ok(())
    }

    pub fn is_scripted(&self, host: &str, port: u16) -> bool {
        self.endpoints.contains_key(&(host.to_owned(), port))
    }

    /// Opens the next scripted connection to the admitted endpoint, at
    /// virtual time `now`.
    pub fn connect(&mut self, admitted: &impl Admitted, mode: Mode, now: u64) -> Opening {
        let (host, port) = admitted.endpoint();
        let fail = |failure| Opening::At {
            at: now,
            outcome: Connected::Failed(ConnectFailure::Sim(failure)),
        };
        let Some(endpoint) = self.endpoints.get_mut(&(host.to_owned(), port)) else {
            return fail(SimFailure::NoFixture);
        };
        let Some(script) = endpoint.script.connections.get(endpoint.served) else {
            return fail(SimFailure::Exhausted {
                served: endpoint.served,
            });
        };
        endpoint.served += 1;
        let index = endpoint.served;
        let at = now.saturating_add(script.connect_after);
        let failed = |failure| Opening::At {
            at,
            outcome: Connected::Failed(failure),
        };
        match script.connect {
            ConnectOutcome::Ok => {}
            ConnectOutcome::TimedOut => return Opening::Silent,
            ConnectOutcome::Refused => return failed(ConnectFailure::Refused),
            ConnectOutcome::Unreachable => return failed(ConnectFailure::Unreachable),
            ConnectOutcome::NameNotFound => return failed(ConnectFailure::NameNotFound),
            ConnectOutcome::Unavailable(code) => return failed(ConnectFailure::Unavailable(code)),
        }
        let transport = match (mode, script.tls) {
            (Mode::Plain, None) => Transport::Plain,
            (Mode::Tls, Some(TlsOutcome::Ok)) => Transport::Tls,
            (Mode::Tls, Some(failure)) => return failed(ConnectFailure::Tls(failure)),
            (_, tls) => {
                let (wanted, used) = match tls {
                    Some(_) => ("connect_tls!", "connect!"),
                    None => ("connect!", "connect_tls!"),
                };
                return fail(SimFailure::Mismatch(Mismatch {
                    fixture: endpoint.fixture.clone(),
                    unit: Unit::Connection(index),
                    offset: None,
                    line: Some(script.line),
                    detail: format!("the transcript is for {wanted}, but the app called {used}"),
                }));
            }
        };
        Opening::At {
            at,
            outcome: Connected::Ok(Box::new(SimConnection::new(
                &endpoint.fixture,
                index,
                script,
                transport,
                at,
            ))),
        }
    }

    /// The endpoints whose connections were not all used, with how many
    /// were: for a report at the end of a spec.
    pub fn unused(&self) -> Vec<(String, u16, usize, usize)> {
        self.endpoints
            .iter()
            .filter(|(_, e)| e.served < e.script.connections.len())
            .map(|((host, port), e)| (host.clone(), *port, e.served, e.script.connections.len()))
            .collect()
    }
}

/// The answer to a read, write or upgrade on a simulated connection.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Answer<T> {
    Ready(T),
    Failed(IoFailure),
    /// Nothing yet. The shell parks the job until this, or its
    /// `io_timeout` in virtual time, whichever is first.
    Pending(Until),
    /// The job departed from the transcript. The job's answer is
    /// [`crate::codes::MISMATCH`] and the spec fails; the connection is
    /// reset.
    Mismatch(Mismatch),
}

/// The answer to `start_tls!`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Upgrade {
    Upgraded,
    /// The StartTLS guard refused, as it would for real. Nothing changed.
    Refused(StartTlsRefusal),
    /// The handshake failed; the connection is closed.
    Failed(TlsOutcome),
    Pending(Until),
    Mismatch(Mismatch),
}

/// One simulated connection: [`host_net`]'s connection state, fed by a
/// transcript instead of a socket.
#[derive(Debug)]
pub struct SimConnection {
    conn: Connection,
    transcript: Transcript,
}

impl SimConnection {
    fn new(
        fixture: &str,
        index: usize,
        script: &ConnectionScript,
        transport: Transport,
        start: u64,
    ) -> Self {
        SimConnection {
            conn: Connection::new(transport, Inbound::new(READ_LIMIT)),
            transcript: Transcript::new(fixture, index, script, start),
        }
    }

    pub fn transport(&self) -> Transport {
        self.conn.transport()
    }

    pub fn is_closed(&self) -> bool {
        self.conn.is_closed()
    }

    /// Whether the transcript was used to its end.
    pub fn finished(&self) -> bool {
        self.transcript.finished()
    }

    /// Completes the receive the connection asked for with what the
    /// transcript delivers now, or with nothing.
    fn feed(&mut self, now: u64, max: usize) -> Result<Option<Until>, ConnError> {
        match self.transcript.next_server(now, max) {
            ServerStep::Bytes(bytes) => self.conn.on_received(&bytes)?,
            ServerStep::End(end) => {
                let tls = self.conn.transport() != Transport::Plain;
                let signal = match end {
                    EndKind::Reset => PeerSignal::Reset,
                    EndKind::Clean if tls => PeerSignal::CloseNotify,
                    EndKind::Clean | EndKind::Truncated => PeerSignal::Fin,
                };
                self.conn.on_peer(signal)?;
            }
            ServerStep::Pending(until) => {
                // The receive completes with nothing; the next read asks
                // again, so the read bound is checked on every call.
                self.conn.on_received(&[])?;
                return Ok(Some(until));
            }
        }
        Ok(None)
    }

    /// `read!(n)` at virtual time `now`.
    pub fn read(&mut self, n: u64, now: u64) -> Result<Answer<Vec<u8>>, ConnError> {
        loop {
            match self.conn.read(n)? {
                ReadStep::Bytes(bytes) => return Ok(Answer::Ready(bytes)),
                ReadStep::Failed(failure) => return Ok(Answer::Failed(failure)),
                ReadStep::Receive { max } => {
                    if let Some(until) = self.feed(now, max)? {
                        return Ok(Answer::Pending(until));
                    }
                }
            }
        }
    }

    /// The next line, for `lines`.
    pub fn read_line(&mut self, now: u64) -> Result<Answer<Vec<u8>>, ConnError> {
        loop {
            match self.conn.read_line()? {
                LineStep::Line(line) => return Ok(Answer::Ready(line)),
                LineStep::Failed(failure) => return Ok(Answer::Failed(failure)),
                LineStep::Receive { max } => {
                    if let Some(until) = self.feed(now, max)? {
                        return Ok(Answer::Pending(until));
                    }
                }
            }
        }
    }

    fn reset(&mut self) {
        // The connection is dead after a mismatch, as after a reset.
        let _ = self.conn.on_peer(PeerSignal::Reset);
    }

    /// `write!` at virtual time `now`. The bytes reach the transcript all
    /// at once; chunking is the real shell's concern, not the peer's.
    pub fn write(&mut self, bytes: &[u8], now: u64) -> Answer<()> {
        if let Err(failure) = self.conn.write_check() {
            return Answer::Failed(failure);
        }
        match self.transcript.on_client(bytes, now) {
            Ok(()) => Answer::Ready(()),
            Err(mismatch) => {
                self.reset();
                Answer::Mismatch(mismatch)
            }
        }
    }

    /// `start_tls!` at virtual time `now`. The StartTLS guard runs first,
    /// exactly as on a real connection.
    pub fn start_tls(&mut self, now: u64) -> Result<Upgrade, ConnError> {
        if let Err(refusal) = self.conn.start_tls_check() {
            return Ok(Upgrade::Refused(refusal));
        }
        match self.transcript.on_start_tls(now) {
            UpgradeStep::Pending(until) => Ok(Upgrade::Pending(until)),
            UpgradeStep::Mismatch(mismatch) => {
                self.reset();
                Ok(Upgrade::Mismatch(mismatch))
            }
            UpgradeStep::Upgrade(outcome) => {
                self.conn
                    .start_tls()
                    .expect("the guard was checked a moment ago");
                if outcome == TlsOutcome::Ok {
                    self.conn.on_tls_established()?;
                    Ok(Upgrade::Upgraded)
                } else {
                    self.close(now);
                    Ok(Upgrade::Failed(outcome))
                }
            }
        }
    }

    /// `close!`, a stop, or the last reference dropped. A simulated
    /// `close_notify` is sent at once.
    pub fn close(&mut self, now: u64) {
        if let CloseStep::SendCloseNotify { .. } = self.conn.begin_close(now) {
            self.conn.on_close_notify_sent();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Granted(&'static str, u16);

    impl Admitted for Granted {
        fn endpoint(&self) -> (&str, u16) {
            (self.0, self.1)
        }
    }

    fn network(body: &str) -> Network {
        let mut net = Network::new();
        let f = TcpFixture::parse(&format!("roc-spec-io 1 tcp\n{body}")).unwrap();
        net.script("ldap.test", 389, "ldap.tcp", f).unwrap();
        net
    }

    fn open(net: &mut Network, mode: Mode, now: u64) -> Box<SimConnection> {
        match net.connect(&Granted("ldap.test", 389), mode, now) {
            Opening::At {
                outcome: Connected::Ok(c),
                ..
            } => c,
            other => panic!("expected a connection, got {other:?}"),
        }
    }

    #[test]
    fn an_unscripted_endpoint_answers_no_fixture() {
        let mut net = network("connection");
        let Opening::At { at, outcome } = net.connect(&Granted("other.test", 389), Mode::Plain, 7)
        else {
            panic!()
        };
        assert_eq!(at, 7);
        assert!(matches!(
            outcome,
            Connected::Failed(ConnectFailure::Sim(SimFailure::NoFixture))
        ));
    }

    #[test]
    fn connections_are_served_in_order_then_exhausted() {
        let mut net = network("connection\nrecv text \"1\"\nconnection\nconnect refused after 5");
        let mut first = open(&mut net, Mode::Plain, 0);
        assert_eq!(first.read(8, 0).unwrap(), Answer::Ready(b"1".to_vec()));
        let Opening::At { at, outcome } = net.connect(&Granted("ldap.test", 389), Mode::Plain, 10)
        else {
            panic!()
        };
        assert_eq!(at, 15);
        assert!(matches!(
            outcome,
            Connected::Failed(ConnectFailure::Refused)
        ));
        let Opening::At { outcome, .. } = net.connect(&Granted("ldap.test", 389), Mode::Plain, 20)
        else {
            panic!()
        };
        assert!(matches!(
            outcome,
            Connected::Failed(ConnectFailure::Sim(SimFailure::Exhausted { served: 2 }))
        ));
        assert!(net.unused().is_empty());
    }

    #[test]
    fn tls_outcomes_and_the_transport_must_agree() {
        let mut net =
            network("connection\ntls expired\nconnection\ntls ok\nconnection\nconnect timed-out");
        let Opening::At { outcome, .. } = net.connect(&Granted("ldap.test", 389), Mode::Tls, 0)
        else {
            panic!()
        };
        assert!(matches!(
            outcome,
            Connected::Failed(ConnectFailure::Tls(TlsOutcome::Expired))
        ));
        let Opening::At { outcome, .. } = net.connect(&Granted("ldap.test", 389), Mode::Plain, 0)
        else {
            panic!()
        };
        let Connected::Failed(ConnectFailure::Sim(failure)) = outcome else {
            panic!()
        };
        assert!(failure.fails_spec());
        assert!(
            failure
                .to_string()
                .contains("for connect_tls!, but the app called connect!")
        );
        assert!(matches!(
            net.connect(&Granted("ldap.test", 389), Mode::Plain, 0),
            Opening::Silent
        ));
    }

    #[test]
    fn a_tls_peer_ending_without_close_notify_is_truncated() {
        let mut net = network("connection\ntls ok\nrecv text \"part\"\nend truncated");
        let mut c = open(&mut net, Mode::Tls, 0);
        assert_eq!(c.read(64, 0).unwrap(), Answer::Ready(b"part".to_vec()));
        assert_eq!(c.read(64, 0).unwrap(), Answer::Failed(IoFailure::Truncated));
    }

    #[test]
    fn the_read_bound_is_the_real_one() {
        let mut net = network("connection");
        let mut c = open(&mut net, Mode::Plain, 0);
        assert_eq!(
            c.read(READ_LIMIT as u64 + 1, 0).unwrap(),
            Answer::Failed(IoFailure::TooLarge { limit: READ_LIMIT })
        );
        assert_eq!(c.read(1, 0).unwrap(), Answer::Pending(Until::Silent));
        // A pending read leaves no receive in flight behind it.
        assert_eq!(c.read(1, 0).unwrap(), Answer::Pending(Until::Silent));
    }

    #[test]
    fn injected_plaintext_blocks_a_simulated_upgrade() {
        let mut net = network(
            "connection\nsend text \"STARTTLS\\r\\n\"\nrecv text \"220 go\\r\\nEVIL\"\nstarttls ok",
        );
        let mut c = open(&mut net, Mode::Plain, 0);
        assert_eq!(c.write(b"STARTTLS\r\n", 0), Answer::Ready(()));
        assert_eq!(c.read_line(0).unwrap(), Answer::Ready(b"220 go".to_vec()));
        assert_eq!(
            c.start_tls(0).unwrap(),
            Upgrade::Refused(StartTlsRefusal::UnreadPlaintext { bytes: 4 })
        );
    }

    #[test]
    fn a_starttls_conversation() {
        let mut net = network(
            "connection\nsend text \"STARTTLS\\r\\n\"\nrecv text \"220 go\\r\\n\"\nstarttls ok\nsend text \"hi\"\nrecv text \"ok\"\nend clean",
        );
        let mut c = open(&mut net, Mode::Plain, 0);
        assert_eq!(c.write(b"STARTTLS\r\n", 0), Answer::Ready(()));
        assert_eq!(c.read_line(0).unwrap(), Answer::Ready(b"220 go".to_vec()));
        assert_eq!(c.read(8, 0).unwrap(), Answer::Pending(Until::ClientTls));
        assert_eq!(c.start_tls(0).unwrap(), Upgrade::Upgraded);
        assert_eq!(c.transport(), Transport::Tls);
        assert_eq!(c.write(b"hi", 0), Answer::Ready(()));
        assert_eq!(c.read(8, 0).unwrap(), Answer::Ready(b"ok".to_vec()));
        // The TLS peer sent close_notify: a clean end.
        assert_eq!(c.read(8, 0).unwrap(), Answer::Failed(IoFailure::Closed));
        assert!(c.finished());
        c.close(0);
        assert!(c.is_closed());
    }

    #[test]
    fn a_failed_upgrade_closes() {
        let mut net = network("connection\nstarttls unknown-issuer");
        let mut c = open(&mut net, Mode::Plain, 0);
        assert_eq!(
            c.start_tls(0).unwrap(),
            Upgrade::Failed(TlsOutcome::UnknownIssuer)
        );
        assert!(c.is_closed());
        assert_eq!(c.write(b"x", 0), Answer::Failed(IoFailure::Closed));
    }

    #[test]
    fn a_mismatch_resets_the_connection() {
        let mut net = network("connection\nsend text \"A\"");
        let mut c = open(&mut net, Mode::Plain, 0);
        let Answer::Mismatch(m) = c.write(b"B", 0) else {
            panic!()
        };
        assert_eq!(m.offset, Some(0));
        assert_eq!(c.write(b"A", 0), Answer::Failed(IoFailure::Reset));
        assert_eq!(c.read(1, 0).unwrap(), Answer::Failed(IoFailure::Reset));
    }

    #[test]
    fn already_scripted() {
        let mut net = network("connection");
        assert!(
            net.script("ldap.test", 389, "x", TcpFixture::default())
                .is_err()
        );
        assert!(net.is_scripted("ldap.test", 389));
        assert!(!net.is_scripted("ldap.test", 636));
    }
}
