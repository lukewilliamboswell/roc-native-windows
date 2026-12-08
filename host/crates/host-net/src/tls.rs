//! A TLS client session's state, apart from SChannel's context.
//!
//! The shell (`host/src/net/tls/`) drives SChannel's
//! `InitializeSecurityContextW`, `DecryptMessage` and `EncryptMessage`
//! over byte buffers; this module decides everything about those calls
//! that needs no Win32, so it can be tested byte by byte:
//!
//! - [`Ciphertext`]: received bytes not yet given to SChannel, framed into
//!   TLS records, with the `close_notify` latch and how the input ended.
//! - [`Handshake`]: the handshake's phases, including the pause while the
//!   peer's certificate chain is validated on another thread
//!   ([`Phase::AwaitingVerdict`]), and post-handshake messages.
//! - [`classify`]: SChannel and CryptoAPI status codes as the typed
//!   failures an app sees (`Tcp.TlsError`).
//!
//! Validation is the host's, not SChannel's. The shell asks SChannel for
//! manual validation, so SChannel never builds the chain itself (which can
//! block on the network) inside a handshake call. When the peer's
//! certificate is first available the handshake stops: nothing SChannel
//! wrote in that step is sent, and no received byte is processed, until a
//! verdict arrives. A rejected chain ends the session with nothing sent
//! after the peer's certificate.

use crate::io::EndKind;

/// A TLS record's header: type, version, length.
pub const RECORD_HEADER: usize = 5;

/// The longest record body a peer may send: TLS 1.2's `TLSCiphertext`
/// limit (RFC 5246, section 6.2.3), which is above TLS 1.3's.
pub const MAX_RECORD_BODY: usize = 16_384 + 2_048;

/// Status codes the classification names. They are Windows `HRESULT`s; the
/// shell's tests check them against `windows-sys`.
pub mod status {
    /// `CERT_E_EXPIRED`
    pub const CERT_E_EXPIRED: u32 = 0x800B_0101;
    /// `CERT_E_UNTRUSTEDROOT`
    pub const CERT_E_UNTRUSTEDROOT: u32 = 0x800B_0109;
    /// `CERT_E_CHAINING`: no chain to any root (a missing intermediate).
    pub const CERT_E_CHAINING: u32 = 0x800B_010A;
    /// `CERT_E_CN_NO_MATCH`
    pub const CERT_E_CN_NO_MATCH: u32 = 0x800B_010F;
    /// `SEC_E_WRONG_PRINCIPAL`: SChannel's own name mismatch.
    pub const SEC_E_WRONG_PRINCIPAL: u32 = 0x8009_0322;
    /// `SEC_E_UNTRUSTED_ROOT`
    pub const SEC_E_UNTRUSTED_ROOT: u32 = 0x8009_0325;
    /// `SEC_E_ILLEGAL_MESSAGE`: the peer sent something that is not TLS.
    pub const SEC_E_ILLEGAL_MESSAGE: u32 = 0x8009_0326;
    /// `SEC_E_CERT_UNKNOWN`: the peer presented no certificate.
    pub const SEC_E_CERT_UNKNOWN: u32 = 0x8009_0327;
    /// `SEC_E_CERT_EXPIRED`
    pub const SEC_E_CERT_EXPIRED: u32 = 0x8009_0328;
    /// `SEC_E_UNSUPPORTED_FUNCTION`: used here for a refused TLS 1.2
    /// renegotiation and a protocol below the floor.
    pub const SEC_E_UNSUPPORTED_FUNCTION: u32 = 0x8009_0302;
    /// `E_INVALIDARG`: invalid caller argument (e.g. bad server name or contract violation).
    pub const E_INVALIDARG: u32 = 0x8007_0057;
    /// `SEC_E_INCOMPLETE_MESSAGE`: the peer ended the stream mid-handshake.
    pub const SEC_E_INCOMPLETE_MESSAGE: u32 = 0x8009_0318;
    /// `SEC_E_CONTEXT_EXPIRED`: the session is closed.
    pub const SEC_E_CONTEXT_EXPIRED: u32 = 0x8009_0317;
}

/// Why a TLS session failed (`Tcp.TlsError`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TlsFailure {
    /// The chain does not reach a root in the Windows store or the app's
    /// extra roots.
    UnknownIssuer,
    /// A certificate in the chain is outside its validity period.
    Expired,
    /// The certificate does not name the host the app connected to.
    NameMismatch,
    /// Anything else, with the Windows status.
    HandshakeFailed(u32),
}

/// A status from SChannel or the chain policy, as a typed failure.
pub fn classify(code: u32) -> TlsFailure {
    use status::*;
    match code {
        CERT_E_UNTRUSTEDROOT | CERT_E_CHAINING | SEC_E_UNTRUSTED_ROOT => TlsFailure::UnknownIssuer,
        CERT_E_EXPIRED | SEC_E_CERT_EXPIRED => TlsFailure::Expired,
        CERT_E_CN_NO_MATCH | SEC_E_WRONG_PRINCIPAL => TlsFailure::NameMismatch,
        other => TlsFailure::HandshakeFailed(other),
    }
}

/// The negotiated protocol.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Protocol {
    Tls12,
    Tls13,
}

impl Protocol {
    /// From SChannel's `SP_PROT_*` bits (`SecPkgContext_ConnectionInfo`).
    /// Anything else is below the floor or unknown, and refused.
    pub fn from_sp_prot(bits: u32) -> Option<Protocol> {
        const TLS1_2: u32 = 0x0000_0C00;
        const TLS1_3: u32 = 0x0000_3000;
        if bits != 0 && bits & !TLS1_2 == 0 {
            Some(Protocol::Tls12)
        } else if bits != 0 && bits & !TLS1_3 == 0 {
            Some(Protocol::Tls13)
        } else {
            None
        }
    }
}

/// How the bytes at the front of a buffer split into records.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Framing {
    /// The first `len` bytes are whole records, at least one.
    Records { len: usize },
    /// No whole record yet: at least `need` more bytes are needed.
    Partial { need: usize },
    /// A header that no TLS peer sends: not TLS, or corrupt.
    Invalid,
}

fn header_ok(header: &[u8]) -> Option<usize> {
    let (kind, major, minor) = (header[0], header[1], header[2]);
    let len = usize::from(u16::from_be_bytes([header[3], header[4]]));
    let known_kind = (20..=24).contains(&kind);
    let known_version = major == 3 && minor <= 4;
    (known_kind && known_version && len <= MAX_RECORD_BODY).then_some(len)
}

/// Frame `buf` into records. Every header up to the first incomplete
/// record is checked, so a peer that is not speaking TLS is caught at its
/// first five bytes instead of after a timeout.
pub fn framing(buf: &[u8]) -> Framing {
    let mut at = 0;
    loop {
        let rest = &buf[at..];
        if rest.len() < RECORD_HEADER {
            return match at {
                0 => Framing::Partial {
                    need: RECORD_HEADER - rest.len(),
                },
                len => Framing::Records { len },
            };
        }
        let Some(body) = header_ok(&rest[..RECORD_HEADER]) else {
            return Framing::Invalid;
        };
        let whole = RECORD_HEADER + body;
        if rest.len() < whole {
            return match at {
                0 => Framing::Partial {
                    need: whole - rest.len(),
                },
                len => Framing::Records { len },
            };
        }
        at += whole;
    }
}

/// Received ciphertext not yet consumed by SChannel, and how the input
/// ended.
///
/// After the peer's `close_notify` nothing more is taken: SChannel would
/// fail on the alert record again (the spike saw `SEC_E_DECRYPT_FAILURE`
/// on a second `DecryptMessage`), and bytes after it are not protected by
/// the session. A TCP FIN then ends the input [`EndKind::Clean`]; a FIN
/// without a `close_notify` is [`EndKind::Truncated`], whether or not a
/// partial record was buffered.
#[derive(Debug, Default)]
pub struct Ciphertext {
    buf: Vec<u8>,
    close_notify: bool,
    end: Option<EndKind>,
}

impl Ciphertext {
    pub fn new() -> Self {
        Ciphertext::default()
    }

    /// Bytes arrived from the socket. Ignored after `close_notify` or an
    /// end.
    pub fn push(&mut self, bytes: &[u8]) {
        if !self.close_notify && self.end.is_none() {
            self.buf.extend_from_slice(bytes);
        }
    }

    pub fn buffered(&self) -> usize {
        self.buf.len()
    }

    pub fn framing(&self) -> Framing {
        framing(&self.buf)
    }

    /// Every buffered byte, for a handshake step. SChannel may decrypt or
    /// rewrite it in place.
    pub fn all_mut(&mut self) -> &mut [u8] {
        &mut self.buf
    }

    /// The whole records at the front, for `DecryptMessage`, or nothing.
    pub fn records_mut(&mut self) -> &mut [u8] {
        match framing(&self.buf) {
            Framing::Records { len } => &mut self.buf[..len],
            _ => &mut [],
        }
    }

    /// SChannel took the first `n` bytes.
    pub fn consume(&mut self, n: usize) {
        self.buf.drain(..n.min(self.buf.len()));
    }

    /// SChannel reported the peer's `close_notify`. What follows it is
    /// dropped.
    pub fn on_close_notify(&mut self) {
        self.close_notify = true;
        self.buf.clear();
    }

    pub fn close_notify_seen(&self) -> bool {
        self.close_notify
    }

    /// Whether more ciphertext may still be processed.
    pub fn is_open(&self) -> bool {
        !self.close_notify && self.end.is_none()
    }

    /// The TCP stream ended. Returns how the input ended; the first end is
    /// kept.
    pub fn on_fin(&mut self) -> EndKind {
        let end = *self.end.get_or_insert(if self.close_notify {
            EndKind::Clean
        } else {
            EndKind::Truncated
        });
        self.buf.clear();
        end
    }

    pub fn end(&self) -> Option<EndKind> {
        self.end
    }
}

/// What one `InitializeSecurityContextW` call answered.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Token {
    /// `SEC_I_CONTINUE_NEEDED`: send the output, then step again on more
    /// input.
    Continue,
    /// `SEC_E_OK`: SChannel's side of the handshake is complete.
    Complete,
    /// `SEC_E_INCOMPLETE_MESSAGE`: nothing consumed; wait for more input.
    NeedMore,
    /// Any other status.
    Failed(u32),
}

/// What the shell does after a handshake event.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Step {
    /// Send what SChannel wrote; step again if input is buffered, else
    /// receive.
    Continue,
    /// Receive more ciphertext, then step again.
    NeedInput,
    /// Hold what SChannel wrote and validate the peer's chain, off this
    /// thread; resume with [`Handshake::on_verdict`].
    Validate,
    /// The session carries application data. Send what is held.
    Established,
    /// The session is over. Send nothing more; close abortively.
    Failed(TlsFailure),
}

/// The handshake's phase.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Phase {
    /// Exchanging handshake messages.
    Negotiating,
    /// The peer's certificate is being validated. `complete` says whether
    /// SChannel had already finished its side.
    AwaitingVerdict {
        complete: bool,
    },
    /// Application data flows.
    Established,
    /// A TLS 1.3 post-handshake message (a session ticket, a key update)
    /// is being processed. Application data waits.
    PostHandshake,
    Failed(TlsFailure),
}

/// A shell call that its phase does not allow.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum HandshakeError {
    /// A handshake step while no step is allowed (awaiting a verdict,
    /// established or failed).
    StepNotAllowed(Phase),
    /// A verdict with no validation pending.
    NoValidationPending(Phase),
}

/// The handshake's state machine.
#[derive(Debug)]
pub struct Handshake {
    phase: Phase,
    validated: bool,
    protocol: Option<Protocol>,
}

impl Default for Handshake {
    fn default() -> Self {
        Handshake::new()
    }
}

impl Handshake {
    pub fn new() -> Self {
        Handshake {
            phase: Phase::Negotiating,
            validated: false,
            protocol: None,
        }
    }

    pub fn phase(&self) -> Phase {
        self.phase
    }

    pub fn protocol(&self) -> Option<Protocol> {
        self.protocol
    }

    /// Whether the shell may call `InitializeSecurityContextW`.
    pub fn may_step(&self) -> bool {
        matches!(self.phase, Phase::Negotiating | Phase::PostHandshake)
    }

    /// Whether what SChannel wrote may go to the peer. While a verdict is
    /// pending it is held.
    pub fn may_send(&self) -> bool {
        matches!(
            self.phase,
            Phase::Negotiating | Phase::Established | Phase::PostHandshake
        )
    }

    /// Whether application data may be decrypted or encrypted.
    pub fn is_established(&self) -> bool {
        self.phase == Phase::Established
    }

    pub fn failure(&self) -> Option<TlsFailure> {
        match self.phase {
            Phase::Failed(failure) => Some(failure),
            _ => None,
        }
    }

    fn fail(&mut self, failure: TlsFailure) -> Step {
        self.phase = Phase::Failed(failure);
        Step::Failed(failure)
    }

    /// A failure outside a handshake step (a decrypt or encrypt error, an
    /// unparseable record, an expired connect budget). The first is kept.
    pub fn on_failure(&mut self, failure: TlsFailure) -> TlsFailure {
        match self.phase {
            Phase::Failed(first) => first,
            _ => {
                self.phase = Phase::Failed(failure);
                failure
            }
        }
    }

    /// SChannel answered a handshake step. `peer_certificate` says whether
    /// the peer's certificate could be read after it; `protocol` is the
    /// negotiated protocol, read when the answer is `Complete`.
    pub fn on_token(
        &mut self,
        token: Token,
        peer_certificate: bool,
        protocol: Option<Protocol>,
    ) -> Result<Step, HandshakeError> {
        if !self.may_step() {
            return Err(HandshakeError::StepNotAllowed(self.phase));
        }
        let post = self.phase == Phase::PostHandshake;
        let step = match token {
            Token::Failed(code) => self.fail(classify(code)),
            Token::NeedMore => Step::NeedInput,
            Token::Continue if post || self.validated || !peer_certificate => Step::Continue,
            Token::Continue => {
                self.phase = Phase::AwaitingVerdict { complete: false };
                Step::Validate
            }
            Token::Complete if post => {
                self.phase = Phase::Established;
                Step::Established
            }
            Token::Complete => match protocol {
                None => self.fail(TlsFailure::HandshakeFailed(
                    status::SEC_E_UNSUPPORTED_FUNCTION,
                )),
                Some(protocol) => {
                    self.protocol = Some(protocol);
                    if self.validated {
                        self.phase = Phase::Established;
                        Step::Established
                    } else if peer_certificate {
                        self.phase = Phase::AwaitingVerdict { complete: true };
                        Step::Validate
                    } else {
                        self.fail(TlsFailure::HandshakeFailed(status::SEC_E_CERT_UNKNOWN))
                    }
                }
            },
        };
        Ok(step)
    }

    /// The validation's verdict: `Ok` if the chain reaches a trusted root
    /// and names the host; otherwise why not.
    pub fn on_verdict(&mut self, verdict: Result<(), TlsFailure>) -> Result<Step, HandshakeError> {
        let Phase::AwaitingVerdict { complete } = self.phase else {
            return Err(HandshakeError::NoValidationPending(self.phase));
        };
        Ok(match verdict {
            Err(failure) => self.fail(failure),
            Ok(()) => {
                self.validated = true;
                if complete {
                    self.phase = Phase::Established;
                    Step::Established
                } else {
                    self.phase = Phase::Negotiating;
                    Step::Continue
                }
            }
        })
    }

    /// `DecryptMessage` answered `SEC_I_RENEGOTIATE`. Under TLS 1.3 that is
    /// a post-handshake message, processed with handshake steps; the peer's
    /// certificate cannot change. Under TLS 1.2 it is a renegotiation,
    /// which could present a different certificate: it is refused.
    pub fn on_renegotiate(&mut self) -> Step {
        match (self.phase, self.protocol) {
            (Phase::Established, Some(Protocol::Tls13)) => {
                self.phase = Phase::PostHandshake;
                Step::Continue
            }
            (Phase::Failed(failure), _) => Step::Failed(failure),
            _ => self.fail(TlsFailure::HandshakeFailed(
                status::SEC_E_UNSUPPORTED_FUNCTION,
            )),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    fn record(kind: u8, body: usize) -> Vec<u8> {
        let mut r = vec![kind, 3, 3, (body >> 8) as u8, body as u8];
        r.extend(std::iter::repeat_n(0xAB, body));
        r
    }

    #[test]
    fn frames_whole_records_and_says_what_is_missing() {
        assert_eq!(framing(&[]), Framing::Partial { need: 5 });
        assert_eq!(framing(&[22, 3]), Framing::Partial { need: 3 });
        let one = record(22, 10);
        assert_eq!(framing(&one[..9]), Framing::Partial { need: 6 });
        assert_eq!(framing(&one), Framing::Records { len: 15 });
        let mut two = one.clone();
        two.extend(record(23, 3));
        two.extend(&record(23, 100)[..50]);
        assert_eq!(framing(&two), Framing::Records { len: 23 });
    }

    #[test]
    fn refuses_what_is_not_tls_at_once() {
        // A plain LDAP reply on the LDAPS port: a BER SEQUENCE.
        assert_eq!(framing(&[0x30, 0x0C, 0x02, 0x01, 0x01]), Framing::Invalid);
        assert_eq!(framing(b"HTTP/1.1 400"), Framing::Invalid);
        assert_eq!(framing(&[22, 2, 0, 0, 1]), Framing::Invalid);
        let too_long = MAX_RECORD_BODY + 1;
        assert_eq!(
            framing(&[23, 3, 3, (too_long >> 8) as u8, too_long as u8]),
            Framing::Invalid
        );
        // A bad header after a good record is caught too.
        let mut bad = record(23, 2);
        bad.extend([0x30, 0, 0, 0, 0]);
        assert_eq!(framing(&bad), Framing::Invalid);
    }

    #[test]
    fn close_notify_latches_and_decides_the_end() {
        let mut c = Ciphertext::new();
        c.push(&record(23, 4));
        c.on_close_notify();
        assert!(!c.is_open());
        c.push(b"after the alert");
        assert_eq!(c.buffered(), 0);
        assert_eq!(c.on_fin(), EndKind::Clean);

        let mut c = Ciphertext::new();
        c.push(&record(23, 4)[..7]);
        assert_eq!(c.on_fin(), EndKind::Truncated, "mid-record");
        assert_eq!(c.on_fin(), EndKind::Truncated, "the first end is kept");

        let mut c = Ciphertext::new();
        assert_eq!(c.on_fin(), EndKind::Truncated, "between records");
    }

    #[test]
    fn records_mut_offers_only_whole_records() {
        let mut c = Ciphertext::new();
        let r = record(23, 4);
        c.push(&r[..6]);
        assert!(c.records_mut().is_empty());
        c.push(&r[6..]);
        c.push(&r[..2]);
        assert_eq!(c.records_mut().len(), 9);
        c.consume(9);
        assert_eq!(c.buffered(), 2);
    }

    #[test]
    fn classifies_the_spike_codes() {
        use status::*;
        assert_eq!(classify(CERT_E_UNTRUSTEDROOT), TlsFailure::UnknownIssuer);
        assert_eq!(classify(CERT_E_CHAINING), TlsFailure::UnknownIssuer);
        assert_eq!(classify(CERT_E_EXPIRED), TlsFailure::Expired);
        assert_eq!(classify(CERT_E_CN_NO_MATCH), TlsFailure::NameMismatch);
        assert_eq!(
            classify(SEC_E_ILLEGAL_MESSAGE),
            TlsFailure::HandshakeFailed(SEC_E_ILLEGAL_MESSAGE)
        );
        assert_eq!(
            classify(0x8009_2010),
            TlsFailure::HandshakeFailed(0x8009_2010),
            "CRYPT_E_REVOKED"
        );
    }

    #[test]
    fn protocol_floor() {
        assert_eq!(Protocol::from_sp_prot(0x800), Some(Protocol::Tls12));
        assert_eq!(Protocol::from_sp_prot(0x2000), Some(Protocol::Tls13));
        assert_eq!(Protocol::from_sp_prot(0x200), None, "TLS 1.1");
        assert_eq!(Protocol::from_sp_prot(0x80), None, "TLS 1.0");
        assert_eq!(Protocol::from_sp_prot(0), None);
    }

    #[test]
    fn tls12_validates_before_the_client_finished_is_sent() {
        let mut h = Handshake::new();
        // ClientHello was written by the first call; ServerHello arrives
        // in pieces.
        assert_eq!(
            h.on_token(Token::NeedMore, false, None),
            Ok(Step::NeedInput)
        );
        // ServerHello..ServerHelloDone: the certificate is readable and
        // SChannel wrote ClientKeyExchange, ChangeCipherSpec, Finished.
        assert_eq!(h.on_token(Token::Continue, true, None), Ok(Step::Validate));
        assert!(!h.may_send() && !h.may_step());
        assert_eq!(
            h.on_token(Token::Continue, true, None),
            Err(HandshakeError::StepNotAllowed(Phase::AwaitingVerdict {
                complete: false
            }))
        );
        assert_eq!(h.on_verdict(Ok(())), Ok(Step::Continue));
        assert!(h.may_send());
        // The server's Finished.
        assert_eq!(
            h.on_token(Token::Complete, true, Some(Protocol::Tls12)),
            Ok(Step::Established)
        );
        assert!(h.is_established());
        assert_eq!(
            h.on_verdict(Ok(())),
            Err(HandshakeError::NoValidationPending(Phase::Established))
        );
        // A TLS 1.2 renegotiation is refused.
        assert_eq!(
            h.on_renegotiate(),
            Step::Failed(TlsFailure::HandshakeFailed(
                status::SEC_E_UNSUPPORTED_FUNCTION
            ))
        );
    }

    #[test]
    fn tls13_validates_after_schannel_completes_and_holds_the_finished() {
        let mut h = Handshake::new();
        assert_eq!(
            h.on_token(Token::Complete, true, Some(Protocol::Tls13)),
            Ok(Step::Validate)
        );
        assert!(!h.may_send());
        assert_eq!(h.on_verdict(Ok(())), Ok(Step::Established));
        assert_eq!(h.protocol(), Some(Protocol::Tls13));
        // A session ticket.
        assert_eq!(h.on_renegotiate(), Step::Continue);
        assert!(!h.is_established() && h.may_step());
        assert_eq!(h.on_token(Token::NeedMore, true, None), Ok(Step::NeedInput));
        assert_eq!(
            h.on_token(Token::Complete, true, None),
            Ok(Step::Established)
        );
    }

    #[test]
    fn a_rejected_chain_ends_the_session() {
        let mut h = Handshake::new();
        h.on_token(Token::Complete, true, Some(Protocol::Tls13))
            .unwrap();
        assert_eq!(
            h.on_verdict(Err(TlsFailure::NameMismatch)),
            Ok(Step::Failed(TlsFailure::NameMismatch))
        );
        assert!(!h.may_send() && !h.may_step());
        assert_eq!(h.failure(), Some(TlsFailure::NameMismatch));
        assert_eq!(h.on_failure(TlsFailure::Expired), TlsFailure::NameMismatch);
    }

    #[test]
    fn no_certificate_or_no_protocol_fails() {
        let mut h = Handshake::new();
        assert_eq!(
            h.on_token(Token::Complete, false, Some(Protocol::Tls12)),
            Ok(Step::Failed(TlsFailure::HandshakeFailed(
                status::SEC_E_CERT_UNKNOWN
            )))
        );
        let mut h = Handshake::new();
        assert_eq!(
            h.on_token(Token::Complete, true, None),
            Ok(Step::Failed(TlsFailure::HandshakeFailed(
                status::SEC_E_UNSUPPORTED_FUNCTION
            )))
        );
        let mut h = Handshake::new();
        assert_eq!(
            h.on_token(Token::Failed(status::SEC_E_ILLEGAL_MESSAGE), false, None),
            Ok(Step::Failed(TlsFailure::HandshakeFailed(
                status::SEC_E_ILLEGAL_MESSAGE
            )))
        );
    }

    #[derive(Clone, Debug)]
    enum Event {
        Token(Token, bool, bool),
        Verdict(Option<TlsFailure>),
        Renegotiate,
    }

    fn event() -> impl Strategy<Value = Event> {
        let token = prop_oneof![
            Just(Token::Continue),
            Just(Token::Complete),
            Just(Token::NeedMore),
            Just(Token::Failed(status::SEC_E_ILLEGAL_MESSAGE)),
        ];
        prop_oneof![
            4 => (token, any::<bool>(), any::<bool>()).prop_map(|(t, c, p)| Event::Token(t, c, p)),
            2 => prop_oneof![Just(None), Just(Some(TlsFailure::UnknownIssuer))].prop_map(Event::Verdict),
            1 => Just(Event::Renegotiate),
        ]
    }

    proptest! {
        /// Whatever SChannel answers and in whatever order: application
        /// data never flows, and nothing is sent, unless a verdict accepted
        /// the peer's certificate; a failure is final.
        #[test]
        fn nothing_flows_without_an_accepting_verdict(events in prop::collection::vec(event(), 0..40)) {
            let mut h = Handshake::new();
            let mut accepted = false;
            let mut failed = None;
            for e in events {
                let before = h.phase();
                match e {
                    Event::Token(t, cert, tls13) => {
                        let protocol = Some(if tls13 { Protocol::Tls13 } else { Protocol::Tls12 });
                        let _ = h.on_token(t, cert, protocol);
                    }
                    Event::Verdict(v) => {
                        let pending = matches!(before, Phase::AwaitingVerdict { .. });
                        if h.on_verdict(v.map_or(Ok(()), Err)).is_ok() && pending && v.is_none() {
                            accepted = true;
                        }
                    }
                    Event::Renegotiate => { h.on_renegotiate(); }
                }
                if let Some(first) = failed {
                    prop_assert_eq!(h.phase(), Phase::Failed(first));
                }
                if let Phase::Failed(f) = h.phase() {
                    failed.get_or_insert(f);
                }
                if h.is_established() || h.phase() == Phase::PostHandshake {
                    prop_assert!(accepted);
                }
                if matches!(h.phase(), Phase::AwaitingVerdict { .. } | Phase::Failed(_)) {
                    prop_assert!(!h.may_send());
                }
            }
        }

        /// Framing never claims more than the buffer holds and always ends
        /// on a record boundary.
        #[test]
        fn framing_is_exact(bodies in prop::collection::vec(0usize..300, 0..6), cut in 0usize..2000) {
            let mut buf = Vec::new();
            let mut ends = vec![0];
            for b in &bodies {
                buf.extend(record(23, *b));
                ends.push(buf.len());
            }
            let cut = cut.min(buf.len());
            match framing(&buf[..cut]) {
                Framing::Records { len } => {
                    prop_assert!(len <= cut && len > 0);
                    prop_assert!(ends.contains(&len));
                    prop_assert!(ends.iter().all(|&e| e <= len || e > cut));
                }
                Framing::Partial { need } => {
                    prop_assert!(ends.iter().all(|&e| e == 0 || e > cut));
                    prop_assert!(need > 0);
                }
                Framing::Invalid => prop_assert!(false),
            }
        }
    }
}
