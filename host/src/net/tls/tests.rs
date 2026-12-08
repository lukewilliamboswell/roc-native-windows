//! TLS shell tests.
//!
//! The first group needs no network: status codes against `windows-sys`,
//! extra roots from PEM, and chain validation of fixed certificates
//! (`host/tests/fixtures/tls/`: a throwaway CA whose key was destroyed, a
//! leaf for `localhost` and `127.0.0.1`, and an expired leaf).
//!
//! The second group does real handshakes over a blocking `TcpStream`
//! driving the sans-I/O engine, with validation on another thread. It is
//! `#[ignore]`d: local runs only, never CI (badssl.com is approved for
//! local runs). Run with
//!
//! ```text
//! cargo test --manifest-path host/Cargo.toml --lib net::tls -- --ignored --test-threads 1
//! ```
//!
//! The OpenLDAP tests need ldap3-roc's test containers
//! (`tests/servers/start.sh` in that repository: LDAP on 127.0.0.1:47850,
//! LDAPS on 47851) and `ROC_WINDOWS_TLS_TEST_CA` naming their throwaway
//! CA's PEM file (`tests/servers/certs/ca.crt`). Nothing is added to any
//! Windows certificate store.

use std::io::{Read, Write};
use std::net::TcpStream;
use std::sync::Arc;
use std::time::Duration;

use host_net::conn::{Connection, StartTlsRefusal, Transport};
use host_net::io::{EndKind, Inbound, ReadStep};
use host_net::pem::PemError;
use host_net::tls::{Protocol, TlsFailure, status};
use windows_sys::Win32::Foundation;
use windows_sys::Win32::Security::Cryptography::{CertCreateCertificateContext, X509_ASN_ENCODING};

use super::validate::Certificate;
use super::*;

const CA: &[u8] = include_bytes!("../../../tests/fixtures/tls/ca.pem");
const LEAF: &[u8] = include_bytes!("../../../tests/fixtures/tls/leaf.pem");
const EXPIRED: &[u8] = include_bytes!("../../../tests/fixtures/tls/expired.pem");

fn wide(name: &str) -> Vec<u16> {
    name.encode_utf16().chain([0]).collect()
}

#[test]
fn status_codes_match_windows() {
    let pairs = [
        (status::CERT_E_EXPIRED, Foundation::CERT_E_EXPIRED),
        (
            status::CERT_E_UNTRUSTEDROOT,
            Foundation::CERT_E_UNTRUSTEDROOT,
        ),
        (status::CERT_E_CHAINING, Foundation::CERT_E_CHAINING),
        (status::CERT_E_CN_NO_MATCH, Foundation::CERT_E_CN_NO_MATCH),
        (
            status::SEC_E_WRONG_PRINCIPAL,
            Foundation::SEC_E_WRONG_PRINCIPAL,
        ),
        (
            status::SEC_E_UNTRUSTED_ROOT,
            Foundation::SEC_E_UNTRUSTED_ROOT,
        ),
        (
            status::SEC_E_ILLEGAL_MESSAGE,
            Foundation::SEC_E_ILLEGAL_MESSAGE,
        ),
        (status::SEC_E_CERT_UNKNOWN, Foundation::SEC_E_CERT_UNKNOWN),
        (status::SEC_E_CERT_EXPIRED, Foundation::SEC_E_CERT_EXPIRED),
        (
            status::SEC_E_UNSUPPORTED_FUNCTION,
            Foundation::SEC_E_UNSUPPORTED_FUNCTION,
        ),
        (
            status::SEC_E_CONTEXT_EXPIRED,
            Foundation::SEC_E_CONTEXT_EXPIRED,
        ),
        (
            status::SEC_E_INCOMPLETE_MESSAGE,
            Foundation::SEC_E_INCOMPLETE_MESSAGE,
        ),
        (status::E_INVALIDARG, Foundation::E_INVALIDARG),
    ];
    for (ours, windows) in pairs {
        assert_eq!(ours, windows as u32);
    }
}

#[test]
fn extra_roots_come_from_pem_and_refuse_anything_else() {
    let roots = TrustAnchors::from_pem(CA).unwrap();
    assert_eq!(roots.len(), 1);
    let both = [CA, LEAF].concat();
    assert_eq!(TrustAnchors::from_pem(&both).unwrap().len(), 2);
    assert_eq!(
        TrustAnchors::from_pem(b"not a certificate").err(),
        Some(RootsError::Pem(PemError::NoCertificates))
    );
    let garbage = b"-----BEGIN CERTIFICATE-----\nAQID\n-----END CERTIFICATE-----\n";
    assert!(matches!(
        TrustAnchors::from_pem(garbage).err(),
        Some(RootsError::Certificate { index: 0, .. })
    ));
}

fn certificate(pem: &[u8]) -> Certificate {
    let der = &host_net::pem::certificates(pem).unwrap()[0];
    unsafe {
        Certificate::from_owned(CertCreateCertificateContext(
            X509_ASN_ENCODING,
            der.as_ptr(),
            der.len() as u32,
        ))
    }
    .unwrap()
}

fn verdict(pem: &[u8], name: &str, roots: Option<Arc<TrustAnchors>>) -> Result<(), TlsFailure> {
    validate(&ValidationRequest {
        certificate: certificate(pem),
        server_name: wide(name),
        roots,
    })
}

#[test]
fn validation_of_fixed_certificates_needs_no_network() {
    let roots = TrustAnchors::from_pem(CA).unwrap();
    assert_eq!(
        verdict(LEAF, "localhost", None),
        Err(TlsFailure::UnknownIssuer)
    );
    assert_eq!(verdict(LEAF, "localhost", Some(roots.clone())), Ok(()));
    assert_eq!(verdict(LEAF, "LOCALHOST", Some(roots.clone())), Ok(()));
    assert_eq!(verdict(LEAF, "127.0.0.1", Some(roots.clone())), Ok(()));
    // Extra roots add trust; they remove no check.
    assert_eq!(
        verdict(LEAF, "example.com", Some(roots.clone())),
        Err(TlsFailure::NameMismatch)
    );
    assert_eq!(
        verdict(EXPIRED, "localhost", Some(roots.clone())),
        Err(TlsFailure::Expired)
    );
    // An unrelated root is no root for this leaf.
    let leaf_as_root = TrustAnchors::from_pem(EXPIRED).unwrap();
    assert_eq!(
        verdict(LEAF, "localhost", Some(leaf_as_root)),
        Err(TlsFailure::UnknownIssuer)
    );
}

#[test]
fn a_bad_name_is_refused_before_any_handshake() {
    assert!(TlsClient::connect("", None).is_err());
    assert!(TlsClient::connect("a\0b", None).is_err());
}

#[test]
fn the_first_step_writes_a_client_hello_and_waits() {
    let mut client = TlsClient::connect("example.com", None).unwrap();
    let hello = client.take_outgoing();
    assert_eq!(hello.first(), Some(&22), "a handshake record");
    assert!(client.next_event().is_none());
    // A peer that answers in plaintext is refused at its first bytes.
    assert_eq!(
        client.receive(b"HTTP/1.1 400 Bad Request\r\n"),
        Err(TlsFailure::HandshakeFailed(status::SEC_E_ILLEGAL_MESSAGE))
    );
    assert!(client.take_outgoing().is_empty());
}

#[test]
fn start_tls_refuses_unread_plaintext_and_sends_nothing() {
    let mut connection = Connection::new(Transport::Plain, Inbound::default());
    assert!(matches!(connection.read(64), Ok(ReadStep::Receive { .. })));
    connection.on_received(b"OK\r\nINJECTED").unwrap();
    assert_eq!(connection.read(4), Ok(ReadStep::Bytes(b"OK\r\n".to_vec())));
    assert_eq!(
        TlsClient::start_tls(&mut connection, "example.com", None).err(),
        Some(StartTlsError::Refused(StartTlsRefusal::UnreadPlaintext {
            bytes: 8
        }))
    );
    assert_eq!(connection.transport(), Transport::Plain);
}

// ---------------------------------------------------------------------
// Real handshakes. Local only.

/// What a driven session saw.
#[derive(Debug, Default)]
struct Outcome {
    protocol: Option<Protocol>,
    plaintext: Vec<u8>,
    close_notify: bool,
    end: Option<EndKind>,
    validated_on_other_thread: bool,
}

fn socket(host: &str, port: u16) -> TcpStream {
    let stream = TcpStream::connect((host, port)).expect("connect");
    stream
        .set_read_timeout(Some(Duration::from_secs(20)))
        .unwrap();
    stream
}

/// Drives `client` over `stream` until established, then sends
/// `request` and reads until the peer ends or `enough` says stop.
fn drive(
    stream: &mut TcpStream,
    client: &mut TlsClient,
    request: &[u8],
    enough: impl Fn(&[u8]) -> bool,
) -> Result<Outcome, TlsFailure> {
    let mut outcome = Outcome::default();
    let mut sent_request = request.is_empty();
    let mut buf = vec![0u8; 16 * 1024];
    loop {
        let out = client.take_outgoing();
        if !out.is_empty() {
            stream.write_all(&out).unwrap();
        }
        let mut waiting = false;
        while let Some(event) = client.next_event() {
            match event {
                TlsEvent::NeedValidation(request) => {
                    // As the effect pool will: validation on another
                    // thread while the handshake waits.
                    let here = std::thread::current().id();
                    let (there, verdict) = std::thread::spawn(move || {
                        (std::thread::current().id(), validate(&request))
                    })
                    .join()
                    .unwrap();
                    outcome.validated_on_other_thread = there != here;
                    client.on_verdict(verdict)?;
                    waiting = true;
                }
                TlsEvent::Established => {
                    outcome.protocol = client.protocol();
                    if !sent_request {
                        client.send(request).unwrap();
                        sent_request = true;
                    }
                    waiting = true;
                }
                TlsEvent::Plaintext(bytes) => {
                    outcome.plaintext.extend(bytes);
                }
                TlsEvent::CloseNotify => outcome.close_notify = true,
            }
        }
        if waiting {
            continue;
        }
        if let Some(failure) = client.failure() {
            return Err(failure);
        }
        if outcome.protocol.is_some() && sent_request && enough(&outcome.plaintext) {
            return Ok(outcome);
        }
        let n = stream.read(&mut buf).expect("read");
        if n == 0 {
            outcome.end = Some(client.on_fin());
            return Ok(outcome);
        }
        client.receive(&buf[..n])?;
    }
}

fn https_get(host: &str) -> Result<Outcome, TlsFailure> {
    let mut stream = socket(host, 443);
    let mut client = TlsClient::connect(host, None)?;
    let request = format!("GET / HTTP/1.1\r\nHost: {host}\r\nConnection: close\r\n\r\n");
    drive(&mut stream, &mut client, request.as_bytes(), |_| false)
}

#[test]
#[ignore = "contacts badssl.com: local only"]
fn badssl_success() {
    let outcome = https_get("badssl.com").unwrap();
    assert!(outcome.validated_on_other_thread);
    assert!(
        outcome.plaintext.starts_with(b"HTTP/1.1 200"),
        "{outcome:?}"
    );
    eprintln!(
        "badssl.com: {:?}, close_notify {}, end {:?}",
        outcome.protocol, outcome.close_notify, outcome.end
    );
    assert_eq!(outcome.end, Some(EndKind::Clean));
}

#[test]
#[ignore = "contacts badssl.com: local only"]
fn badssl_expired() {
    assert_eq!(
        https_get("expired.badssl.com").err(),
        Some(TlsFailure::Expired)
    );
}

#[test]
#[ignore = "contacts badssl.com: local only"]
fn badssl_wrong_host() {
    assert_eq!(
        https_get("wrong.host.badssl.com").err(),
        Some(TlsFailure::NameMismatch)
    );
}

#[test]
#[ignore = "contacts badssl.com: local only"]
fn badssl_untrusted_root() {
    assert_eq!(
        https_get("untrusted-root.badssl.com").err(),
        Some(TlsFailure::UnknownIssuer)
    );
    assert_eq!(
        https_get("self-signed.badssl.com").err(),
        Some(TlsFailure::UnknownIssuer)
    );
}

#[test]
#[ignore = "contacts badssl.com: local only"]
fn badssl_below_the_protocol_floor() {
    for (host, port) in [("tls-v1-0.badssl.com", 1010), ("tls-v1-1.badssl.com", 1011)] {
        let mut stream = socket(host, port);
        let mut client = TlsClient::connect(host, None).unwrap();
        let failure = drive(&mut stream, &mut client, b"", |_| true).err();
        eprintln!("{host}: {failure:?}");
        assert!(
            matches!(failure, Some(TlsFailure::HandshakeFailed(_))),
            "{host}: {failure:?}"
        );
    }
}

fn test_ca() -> Arc<TrustAnchors> {
    let path = std::env::var("ROC_WINDOWS_TLS_TEST_CA")
        .expect("ROC_WINDOWS_TLS_TEST_CA names the test containers' CA PEM");
    TrustAnchors::from_pem(&std::fs::read(path).unwrap()).unwrap()
}

const LDAP: u16 = 47850;
const LDAPS: u16 = 47851;

/// An anonymous simple bind, message id 1: `BindRequest { version 3,
/// name "", simple "" }`.
const ANONYMOUS_BIND: &[u8] = &[
    0x30, 0x0C, 0x02, 0x01, 0x01, 0x60, 0x07, 0x02, 0x01, 0x03, 0x04, 0x00, 0x80, 0x00,
];

/// `UnbindRequest`, message id 2.
const UNBIND: &[u8] = &[0x30, 0x05, 0x02, 0x01, 0x02, 0x42, 0x00];

/// The StartTLS extended request, message id 1 (RFC 4511, 4.14.1).
fn start_tls_request() -> Vec<u8> {
    let oid = b"1.3.6.1.4.1.1466.20037";
    let mut op = vec![0x77, (oid.len() + 2) as u8, 0x80, oid.len() as u8];
    op.extend_from_slice(oid);
    let mut message = vec![0x30, (op.len() + 3) as u8, 0x02, 0x01, 0x01];
    message.extend(op);
    message
}

/// The length of the BER message at the front of `bytes`, once its
/// header is there.
fn ber_len(bytes: &[u8]) -> Option<usize> {
    let first = *bytes.get(1)?;
    if first < 0x80 {
        return Some(2 + first as usize);
    }
    let n = (first & 0x7F) as usize;
    let len = bytes
        .get(2..2 + n)?
        .iter()
        .fold(0usize, |acc, b| acc << 8 | *b as usize);
    Some(2 + n + len)
}

fn complete_message(bytes: &[u8]) -> bool {
    ber_len(bytes).is_some_and(|len| bytes.len() >= len)
}

/// The LDAP result code in a response whose `LDAPResult` begins after the
/// message id: `30 len 02 01 id <tag> len 0a 01 <code>`.
fn result_code(message: &[u8]) -> Option<u8> {
    let at = message.iter().position(|&b| b == 0x0A)?;
    (message.get(at + 1) == Some(&1)).then(|| message[at + 2])
}

#[test]
#[ignore = "needs the OpenLDAP test container: local only"]
fn ldaps_with_the_test_ca_as_an_extra_root() {
    for name in ["localhost", "127.0.0.1"] {
        let mut stream = socket("127.0.0.1", LDAPS);
        let mut client = TlsClient::connect(name, Some(test_ca())).unwrap();
        let outcome = drive(&mut stream, &mut client, ANONYMOUS_BIND, complete_message).unwrap();
        eprintln!(
            "ldaps {name}: {:?}, {} post-handshake messages",
            outcome.protocol,
            client.post_handshake_messages()
        );
        assert!(outcome.validated_on_other_thread);
        assert_eq!(outcome.protocol, Some(Protocol::Tls13));
        assert!(
            client.post_handshake_messages() > 0,
            "OpenSSL sends TLS 1.3 session tickets"
        );
        assert_eq!(result_code(&outcome.plaintext), Some(0), "{outcome:?}");
        // A local close sends close_notify.
        client.close_notify().unwrap();
        let alert = client.take_outgoing();
        assert_eq!(alert.first(), Some(&23), "an encrypted alert record");
        stream.write_all(&alert).unwrap();
        assert_eq!(client.send(b"more"), Err(SendError::Closed));
    }
}

#[test]
#[ignore = "needs the OpenLDAP test container: local only"]
fn ldaps_without_the_extra_root_is_an_unknown_issuer() {
    let mut stream = socket("127.0.0.1", LDAPS);
    let mut client = TlsClient::connect("localhost", None).unwrap();
    assert_eq!(
        drive(&mut stream, &mut client, ANONYMOUS_BIND, complete_message).err(),
        Some(TlsFailure::UnknownIssuer)
    );
}

#[test]
#[ignore = "needs the OpenLDAP test container: local only"]
fn ldaps_with_the_extra_root_still_checks_the_name() {
    let mut stream = socket("127.0.0.1", LDAPS);
    let mut client = TlsClient::connect("ldap.example.org", Some(test_ca())).unwrap();
    assert_eq!(
        drive(&mut stream, &mut client, ANONYMOUS_BIND, complete_message).err(),
        Some(TlsFailure::NameMismatch)
    );
}

#[test]
#[ignore = "needs the OpenLDAP test container: local only"]
fn ldap_start_tls_upgrades_the_open_connection() {
    let mut stream = socket("127.0.0.1", LDAP);
    let mut connection = Connection::new(Transport::Plain, Inbound::default());
    stream.write_all(&start_tls_request()).unwrap();
    // The extended response goes through the connection's plaintext
    // buffer, as the reactor will deliver it.
    let mut received = Vec::new();
    let mut buf = [0u8; 4096];
    while !complete_message(&received) {
        let n = stream.read(&mut buf).unwrap();
        assert!(n > 0, "the server ended the connection");
        received.extend_from_slice(&buf[..n]);
    }
    let len = ber_len(&received).unwrap();
    assert!(matches!(
        connection.read(len as u64).unwrap(),
        ReadStep::Receive { .. }
    ));
    connection.on_received(&received).unwrap();
    let ReadStep::Bytes(response) = connection.read(len as u64).unwrap() else {
        panic!("no response");
    };
    assert_eq!(result_code(&response), Some(0), "{response:02x?}");
    assert_eq!(connection.buffered(), 0);

    let mut client = TlsClient::start_tls(&mut connection, "localhost", Some(test_ca())).unwrap();
    assert_eq!(connection.transport(), Transport::Upgrading);
    let outcome = drive(&mut stream, &mut client, ANONYMOUS_BIND, complete_message).unwrap();
    connection.on_tls_established().unwrap();
    assert_eq!(connection.transport(), Transport::Tls);
    eprintln!("starttls: {:?}", outcome.protocol);
    assert!(outcome.validated_on_other_thread);
    assert_eq!(result_code(&outcome.plaintext), Some(0), "{outcome:?}");

    // Unbind: the server closes the connection. How it ends is recorded.
    client.send(UNBIND).unwrap();
    stream.write_all(&client.take_outgoing()).unwrap();
    let mut buf = [0u8; 4096];
    let mut close_notify = false;
    let end = loop {
        let n = stream.read(&mut buf).unwrap();
        if n == 0 {
            break client.on_fin();
        }
        client.receive(&buf[..n]).unwrap();
        while let Some(event) = client.next_event() {
            close_notify |= matches!(event, TlsEvent::CloseNotify);
        }
    };
    eprintln!("starttls unbind: close_notify {close_notify}, end {end:?}");
    assert_eq!(end == EndKind::Clean, close_notify);
}
