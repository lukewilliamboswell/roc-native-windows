# N3: the TLS engine

Date: 2026-12-08. Machine: Windows 11 Pro build 26300 (10.0.26300).
Toolchain: Rust 1.98.1, host tests on `x86_64-pc-windows-msvc`, clippy on
both gnullvm targets. Branch `n-tls-engine`.

This is the TLS client for workstream N, built before sockets and the
reactor exist. Following the spike (`n-schannel-spike.md`) it does not use
the `schannel` crate: it is a sans-I/O SSPI engine on `windows-sys` 0.61.2,
with `schannel-rs`'s `tls_stream.rs` (MIT, credited in
`THIRD_PARTY_LICENSES.md`) as the reference for the buffer handling.

## Where it lives

| Part | Where | Win32 |
|---|---|---|
| Record framing, `close_notify` latch, truncation | `host/crates/host-net/src/tls.rs`, `Ciphertext`, `framing` | none |
| Handshake phases, validation pending, post-handshake messages | `host-net` `tls.rs`, `Handshake` | none |
| Typed failures and the status-code mapping | `host-net` `tls.rs`, `TlsFailure`, `classify` | none |
| PEM root lists | `host-net` `pem.rs` | none |
| StartTLS guard on buffered plaintext | `host-net` `conn.rs` (already there) | none |
| SSPI calls (credentials, `InitializeSecurityContextW`, decrypt, encrypt, shutdown) | `host/src/net/tls/engine.rs`, `TlsClient` | yes |
| Chain building and the SSL policy; extra roots | `host/src/net/tls/validate.rs`, `validate`, `TrustAnchors` | yes |

`host-net` still has no dependencies (`cargo tree -p host-net`).

## The engine's API

`TlsClient` is byte-in, byte-out. The caller owns the socket.

- `TlsClient::connect(server_name, roots)` acquires credentials and writes
  the ClientHello. `server_name` is the name the app connected to: it is
  the SNI and the name validation checks. An IP literal works (validation
  matches the certificate's IP SAN).
- `TlsClient::start_tls(&mut Connection, server_name, roots)` is the same
  after `host-net`'s guard: it is refused, with nothing sent, while the
  connection holds unread plaintext or a receive is in flight. On
  `Established` the caller calls `Connection::on_tls_established`.
- `receive(ciphertext)`, `take_outgoing()`, `next_event()`.
- Events: `NeedValidation(ValidationRequest)`, `Established(Protocol)`,
  `Plaintext(bytes)`, `CloseNotify`.
- `on_verdict(Result<(), TlsFailure>)` resumes after validation.
- `send(plaintext)` encrypts; before the handshake completes it queues, and
  the queue is encrypted only after the chain is accepted.
- `close_notify()` writes the alert without waiting for the peer's; the
  caller then closes abortively (`Connection::begin_close`).
- `on_fin()` answers `Clean` only after the peer's `close_notify`,
  otherwise `Truncated` (mid-record or not).

Every failure is latched: after one, every call answers the first failure.

### Validation off the handshake's thread

`ValidationRequest` owns a counted reference to the peer's certificate
(whose store holds the intermediates the peer sent), the server name and an
`Arc` of the extra roots, and is `Send`. `validate(&request)` may run on any
thread. The reactor will hand it to the effect pool and park the job, as
`w0-workers-that-wait.md` describes for any waiting effect; nothing in the
engine holds a thread while it runs. The native tests run it on a spawned
thread and assert that the thread differs.

While a verdict is pending the engine sends nothing SChannel wrote in that
step and processes no received byte. Under TLS 1.2 that holds the client's
ClientKeyExchange, ChangeCipherSpec and Finished; under TLS 1.3 the client's
Finished. A rejected chain ends the session with nothing sent after the
peer's certificate arrived; the caller closes abortively. This is stricter
than the crate, which sent its Finished before validating.

The engine buffers ciphertext that arrives while a verdict is pending, and
does not bound it: the caller should not post a receive in that phase
(nothing will be processed until the verdict anyway). When the reactor
lands, the connect budget's `Phase::Handshake` deadline covers validation:
if it expires, the job resumes with `TimedOut` and the verdict, when it
comes, is dropped with the connection.

### Credentials and protocols

`SCH_CREDENTIALS` with one `TLS_PARAMETERS` whose `grbitDisabledProtocols`
disables everything but `SP_PROT_TLS1_2_CLIENT | SP_PROT_TLS1_3_CLIENT`.
Flags: `SCH_CRED_MANUAL_CRED_VALIDATION | SCH_CRED_NO_DEFAULT_CREDS |
SCH_USE_STRONG_CRYPTO`. No `supported_algorithms`, no `SCHANNEL_CRED`
fallback: on Windows before 10 1809, acquiring the credentials fails and the
handshake answers `HandshakeFailed(status)`. The negotiated protocol is
read from `SECPKG_ATTR_CONNECTION_INFO` and checked again against the floor
(`Protocol::from_sp_prot`).

Credentials are acquired per connection, so SChannel's session cache does
not resume sessions across connections. That is a performance choice left
for later; resumption would be safe, because the host validates the peer's
certificate on every handshake, resumed or not.

### Post-handshake messages and renegotiation

`DecryptMessage` answers `SEC_I_RENEGOTIATE` for a TLS 1.3 post-handshake
message (a session ticket, a key update). The engine runs handshake steps
with the remaining input (`Phase::PostHandshake`), queueing application
data meanwhile, as `schannel-rs` does. Against OpenLDAP each connection saw
two (OpenSSL's two session tickets) and carried on. A TLS 1.2
renegotiation is refused (`HandshakeFailed(0x80090302)`,
`SEC_E_UNSUPPORTED_FUNCTION`): it could present a different certificate,
and the host has no client certificates to offer a server that asks.

## Certificate validation

`validate` builds the chain against the current user's chain engine (the
Windows store as this user sees it, with the machine's roots and an
organisation's own authorities) and checks it with `CERT_CHAIN_POLICY_SSL`,
`AUTHTYPE_SERVER` and the server name, requesting the server-auth EKU.

Extra roots (O3) are PEM `CERTIFICATE` blocks (at most 64), parsed in
`host-net` (any other block, such as a private key, is refused) and put in
an in-memory store (`CERT_STORE_PROV_MEMORY`), never a Windows store. If
the system build fails only for want of a root (`CERT_E_UNTRUSTEDROOT` or
`CERT_E_CHAINING`) and the app supplied roots, the chain is built again by
an engine whose only roots are the app's (`hExclusiveRoot`) and checked by
the same SSL policy. So an extra root adds trust and removes no check: the
name, validity, usage and signatures are checked whichever root the chain
reaches (the tests show a name mismatch and an expired leaf are still
refused under the extra root). Extra roots must be self-signed roots.

This differs from the `schannel` crate's semantics, which merges the extra
certificates into the peer's store and sets
`CERT_CHAIN_POLICY_ALLOW_UNKNOWN_CA_FLAG` if any chain certificate is in it;
that also lets a pinned leaf pass. Here, a leaf given as a "root" is not a
trust anchor.

There is no switch that turns validation off (D13).

### Revocation, and the hosts validation may contact

Decision: revocation is checked from the local cache only, and soft-fails.

- Flags: `CERT_CHAIN_REVOCATION_CHECK_CHAIN_EXCLUDE_ROOT |
  CERT_CHAIN_REVOCATION_CHECK_CACHE_ONLY`; policy flag
  `CERT_CHAIN_POLICY_IGNORE_ALL_REV_UNKNOWN_FLAGS`.
- A certificate the cache says is revoked fails:
  `HandshakeFailed(0x80092010)` (`CRYPT_E_REVOKED`). One whose status is
  not cached passes.
- Validation never fetches a CRL or asks an OCSP responder. A fetch would
  contact a host the app was not granted, chosen by the certificate, for up
  to seconds with no way to cancel it, and most clients soft-fail anyway.

Two fetches remain, both made by Windows' chain engine during the system
build, each bounded by `URL_RETRIEVAL_TIMEOUT_MS` (5 s):

1. A missing intermediate, from the `caIssuers` URL in the peer's
   certificate (Authority Information Access). The host is one the peer's
   CA chose, usually the CA's own web server.
2. A root not yet on this machine, from Windows' automatic root update
   (`ctldl.windowsupdate.com`). Windows installs most public roots lazily,
   on first use; turning this off would make public servers fail on a
   fresh machine.

The exclusive engine for extra roots fetches nothing. The security
discussion in the docs (later, with the Roc API) should name both hosts.

### Typed failures

`classify` maps a status to `Tcp.TlsError`:

| Status | Name | Failure |
|---|---|---|
| `0x800B0109` | `CERT_E_UNTRUSTEDROOT` | `UnknownIssuer` |
| `0x800B010A` | `CERT_E_CHAINING` | `UnknownIssuer` |
| `0x80090325` | `SEC_E_UNTRUSTED_ROOT` | `UnknownIssuer` |
| `0x800B0101` | `CERT_E_EXPIRED` | `Expired` |
| `0x80090328` | `SEC_E_CERT_EXPIRED` | `Expired` |
| `0x800B010F` | `CERT_E_CN_NO_MATCH` | `NameMismatch` |
| `0x80090322` | `SEC_E_WRONG_PRINCIPAL` | `NameMismatch` |
| anything else | | `HandshakeFailed(status)` |

`HandshakeFailed` statuses seen: `0x80090331` (`SEC_E_ALGORITHM_MISMATCH`,
a TLS 1.0 or 1.1 server), `0x80090326` (`SEC_E_ILLEGAL_MESSAGE`, from the
engine's own framing check when the peer is not speaking TLS). A unit test
checks every named constant against `windows-sys`.

A peer that answers in plaintext (an `ldap://` server on the LDAPS port, an
HTTP server) is refused at its first five bytes by `host-net`'s record
framing, instead of after a timeout.

## Linking (D11)

`secur32` and `crypt32` are added to `runtime.lib`'s import libraries
(`scripts/build.roc`, `stage!`), and `Win32_Security_Authentication_Identity`
and `Win32_Security_Credentials` to the host's `windows-sys` features. The
`net` module is referenced by no exported entry point: it will be reached
only from `roc_windows_register_tcp`. `check_linked_features!` now also
asserts that `starter`, `http` and `files`, built at `--profile size`,
import neither `secur32.dll` nor `crypt32.dll`. When the Tcp registration
lands, add `examples/tcp` to that list with the opposite expectation, so the
assertion is shown to see the imports when they are there.

## Results

Run locally with
`cargo test --manifest-path host/Cargo.toml --lib net::tls -- --ignored --test-threads 1`;
the OpenLDAP tests need `ROC_WINDOWS_TLS_TEST_CA` set to ldap3-roc's
`tests/servers/certs/ca.crt` and the containers from its
`tests/servers/start.sh` (stopped afterwards with `start.sh down`).
Nothing was added to any Windows certificate store.

| Test | Peer | Result |
|---|---|---|
| Success, HTTP GET over TLS | badssl.com:443 | Pass. TLS 1.2, `200`, the server's `close_notify`, end `Clean` |
| Expired | expired.badssl.com | `Expired` |
| Wrong name | wrong.host.badssl.com | `NameMismatch` |
| Untrusted root | untrusted-root.badssl.com, self-signed.badssl.com | `UnknownIssuer` |
| Below the floor | tls-v1-0.badssl.com:1010, tls-v1-1.badssl.com:1011 | `HandshakeFailed(0x80090331)` |
| LDAPS, test CA as extra root, name `localhost` and `127.0.0.1` | OpenLDAP 127.0.0.1:47851 | Pass. TLS 1.3, two session tickets processed, anonymous bind `success`, local `close_notify` written |
| LDAPS, no extra root | same | `UnknownIssuer` |
| LDAPS, extra root, wrong name | same, as `ldap.example.org` | `NameMismatch` |
| StartTLS, extended request by hand, then TLS on the same connection | OpenLDAP 127.0.0.1:47850 | Pass. Response read through the `host-net` connection buffer, guard passed, TLS 1.3, bind over TLS `success`; after unbind the server sent `close_notify`, end `Clean` |
| Validation on another thread | every handshake above | Pass (thread ids differ) |

Tests that need no network, in the ordinary `cargo test` run:

- `host-net`: framing (whole records, partial, not-TLS, oversized), the
  `close_notify` latch and the three ends, both protocols' handshake
  orders, a rejected chain, no certificate, no protocol, the code mapping,
  the protocol floor, PEM; property tests that no phase sequence lets data
  flow or bytes go out without an accepting verdict and that a failure is
  final, and that framing is exact on any cut.
- Host: status codes against `windows-sys`; extra roots from PEM (and
  garbage refused); validation of committed certificates
  (`host/tests/fixtures/tls/`, a throwaway CA whose key was destroyed when
  they were made): unknown issuer without the root, trusted with it (by
  name, case-insensitively, and by IP), name mismatch and expiry still
  refused with it, an unrelated root refused; a plaintext reply refused at
  its first bytes; the StartTLS guard refusing unread plaintext.

## Not tested, and why

- The engine against the reactor: there is none yet. Driven here by a
  blocking `std::net::TcpStream`.
- Hard revocation (a revoked certificate in the cache): no fixture short of
  installing a CRL in a store. `revoked.badssl.com` is not used, because
  with cache-only checking its result depends on what this machine has
  cached.
- A server that renegotiates under TLS 1.2: no such test server.
- A peer that omits an intermediate (the AIA fetch), and root auto-update:
  Windows' behaviour, not ours; not exercised deliberately.
- TLS 1.3 against a public host: still none on badssl.com (see the spike).
- ARM64: cross-checked with clippy only.

## Departures from the plan

- Validation semantics for extra roots: a second build with an exclusive
  engine, not the crate's `ALLOW_UNKNOWN_CA` approach (above).
- The client's last handshake flight is held until the verdict.
- TLS 1.2 renegotiation is refused.
- Credentials per connection (no cross-connection resumption) for now.
- No `tls` feature number: TLS links with `tcp` (`allocations.adoc` allows
  either).
- Nothing in `docs/releases/unreleased.adoc`: nothing user-visible ships
  until the Roc API does.
