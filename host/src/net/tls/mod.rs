//! The TLS client: SChannel driven without I/O, and certificate
//! validation the host runs itself.
//!
//! [`TlsClient`] is sans-I/O. The caller (later, the reactor) feeds it the
//! ciphertext it received, sends what [`TlsClient::take_outgoing`] returns,
//! and acts on its events: [`TlsEvent::NeedValidation`] carries the peer's
//! certificate in a [`ValidationRequest`] that can move to any thread;
//! [`validate`] runs there (on the effect pool, while the job waits); the
//! verdict comes back through [`TlsClient::on_verdict`]. Nothing SChannel
//! writes after the peer's certificate arrives is sent until then, and no
//! application data flows unless the verdict accepted the chain.
//!
//! The handshake's phases, record framing, the `close_notify` latch and
//! the typed failures are `host-net`'s pure core (`host_net::tls`); this
//! module is the SSPI and CryptoAPI calls around it. The SSPI buffer
//! handling follows `schannel-rs`'s `tls_stream.rs` (MIT; see
//! `THIRD_PARTY_LICENSES.md` and `docs/internal/n-schannel-spike.md` for
//! why the crate itself is not used).
//!
//! Protocols. TLS 1.2 and 1.3 only, through `SCH_CREDENTIALS` with every
//! other protocol disabled. There is no fallback to `SCHANNEL_CRED` (which
//! cannot offer TLS 1.3): where `SCH_CREDENTIALS` is unsupported (Windows
//! before 10 1809) the handshake fails with the status.
//!
//! Validation (D13). SChannel is asked for manual validation
//! (`SCH_CRED_MANUAL_CRED_VALIDATION`), so it never builds the chain inside
//! a handshake call. [`validate`] builds it with `CertGetCertificateChain`
//! and checks it with the SSL policy (`CERT_CHAIN_POLICY_SSL`), including
//! the name the app connected to. An app's extra roots (O3) add trust and
//! remove no check; there is no switch that turns validation off. See
//! `validate.rs` for revocation and the hosts validation may contact.

mod engine;
mod validate;

#[cfg(test)]
mod tests;

pub(crate) use engine::{SendError, StartTlsError, TlsClient, TlsEvent};
pub(crate) use validate::{RootsError, TrustAnchors, ValidationRequest, validate};
