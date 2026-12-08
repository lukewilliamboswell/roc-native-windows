# N: schannel crate spike (adopt `schannel` or hand-write SSPI?)

Date: 2026-12-08. Machine: Windows 11 Pro build 26300 (10.0.26300).
Toolchain: Rust 1.98.1, spike built for the default host target
`x86_64-pc-windows-msvc`. Crate under test: `schannel` 0.1.30 (the latest
release, 2026-10-16; 0.1.29 was 2026-03-10).

## Recommendation

Write the TLS engine ourselves on `windows-sys` 0.61.2 as a sans-I/O SSPI
wrapper, using `schannel-rs`'s `tls_stream.rs` (MIT) as the reference for the
SSPI buffer handling. Do not adopt the crate as the engine.

The crate passes three of the four needs, but it fails the one the host's
design depends on: it always builds and checks the certificate chain itself,
synchronously, on the thread that calls `handshake()` or `read()`, and there
is no option to turn that off. The pause trick below keeps application data
from flowing until our own off-thread verdict arrives, but the crate's own
`CertGetCertificateChain` still runs on the caller's thread first (about 8-10 ms
cold for badssl.com here, and it may fetch AIA URLs or roots over the network
because it does not pass `CERT_CHAIN_CACHE_ONLY_URL_RETRIEVAL`). Under TLS 1.3
it runs again inside `read()` when a NewSessionTicket arrives.

Everything else the host needs on top of the crate (its own chain validation
with an exclusive root, close and truncation classification, the negotiated
protocol, a latch after close_notify) is code the host writes either way. What
the crate would save us is roughly 500 lines of SSPI record loop
(`step_initialize`, `decrypt`, `encrypt`, `SECBUFFER_EXTRA`/`MISSING` handling,
renegotiation), which is straightforward to port into a byte-in/byte-out engine
that fits the pure-core model better than the crate's pull-based `S: Read + Write`.

Fallback, if we need TLS before the engine exists: adopt 0.1.30 with these
named conditions, each with a TODO naming an upstream issue (filed first):

1. S is always the in-memory `Duplex` below, never a socket.
2. `verify_callback` returns `WouldBlock` until the host's off-thread verdict is
   ready, then returns the cached verdict on every later call (including the
   post-handshake ones). Accept that the crate's own chain build runs on the
   caller first. Upstream issue: an option to skip built-in validation.
3. The wrapper tracks whether `Duplex` handed `Ok(0)` to the crate, to tell
   close_notify from truncation, and latches the closed state (see "Close").
4. The negotiated protocol is read from the ServerHello bytes the wrapper
   already sees, because the crate does not expose `SECPKG_ATTR_CONNECTION_INFO`.
5. Never call `SchannelCred::Builder::supported_algorithms` (it silently drops
   to `SCHANNEL_CRED` and loses TLS 1.3).

## The four needs

| # | Need | Result | Evidence |
|---|------|--------|----------|
| 1 | TLS 1.3 via `SCH_CREDENTIALS` | Pass, with a condition | Source: `schannel_cred.rs` uses `SCH_CREDENTIALS` with `TLS_PARAMETERS` when no `supported_algorithms` are set and the OS build is at least 10.0.17763; otherwise `SCHANNEL_CRED`. Loopback against a TLS 1.3-only rustls server: handshake OK, ServerHello `supported_versions=0x0304`, rustls reports `TLSv1_3`. With `supported_algorithms` set: fails `0x80090326` (SEC_E_ILLEGAL_MESSAGE), rustls says `SupportedVersionsExtensionRequired`. `enabled_protocols(&[Tls13])` against `tls-v1-2.badssl.com:1012`: fails `0x80090326` as it should. |
| 2 | Validation off the calling thread, before any app data | Fail (partial workaround) | Source: `INIT_REQUESTS` always sets `ISC_REQ_MANUAL_CRED_VALIDATION`, so SChannel itself does not validate; the crate's `validate()` then calls `CertGetCertificateChain` + `CertVerifyCertificateChainPolicy(CERT_CHAIN_POLICY_SSL)` inside the handshake loop, and only then calls `verify_callback` with the result. Experiment: callback ran on `ThreadId(1)`, the thread calling `handshake()`; the `handshake()` call that validated took 8.6-10.0 ms against ~1 ms for the others. No builder option skips the crate's chain build. Workaround that works: the callback starts a validator thread and returns `Err(WouldBlock)`; `handshake()` returns `HandshakeError::Interrupted`; when the validator finishes the driver calls `handshake()` again and the callback returns the verdict. Shown for badssl.com (OK), expired.badssl.com (`0x800B0101`), loopback with our own `hExclusiveRoot` (OK) and with an unrelated exclusive root (`0x800B0109`). The crate builds the chain twice (once per callback call), and under TLS 1.3 calls the callback a third time from `read()` (NewSessionTicket gives `SEC_I_RENEGOTIATE`, which resets `validated`). The client's Finished is written before validation (`write_out` precedes `validate` in the loop); no application data flows until the verdict. |
| 3 | Custom in-memory root store | Pass, with different semantics from ours | `Builder::cert_store(Memory store)`, loopback rustls server with an rcgen CA + leaf: no extra root `0x800B0109`; spike CA OK; unrelated CA `0x800B0109`; wrong name with spike CA `0x800B010F`; `accept_invalid_hostnames` OK. The crate adds the store's certs to the peer's chain store, builds with the default engine, and sets `CERT_CHAIN_POLICY_ALLOW_UNKNOWN_CA_FLAG` if any certificate in the built chain is in the store. So the store is additive (system roots stay trusted) and putting the leaf itself in the store also passes (pinning, shown). An exclusive trust anchor needs our own engine: `CertCreateCertificateChainEngine` with `CERT_CHAIN_ENGINE_CONFIG.hExclusiveRoot` = memory store worked in the spike validator, and it excluded system roots (badssl.com with exclusive spike CA: `0x800B0109`). badssl: untrusted-root `0x800B0109` (CERT_E_UNTRUSTEDROOT), self-signed `0x800B0109`, expired `0x800B0101` (CERT_E_EXPIRED), wrong.host `0x800B010F` (CERT_E_CN_NO_MATCH). |
| 4 | Upgrade through an in-memory reader/writer, StartTLS | Pass | `Duplex` returns `WouldBlock` when its inbound queue is empty; a `Wire` driver owns the `TcpStream`. With 1-byte feeds: TLS 1.3 handshake took 665 `Interrupted` returns, TLS 1.2 631; reading 40,000 bytes over 1-byte feeds came out intact (about 40,000 `WouldBlock`s mid-record). StartTLS: plaintext `220`/`STARTTLS`/`220` over the socket, then TLS on the same connection, TLS 1.2 and 1.3. The crate reads only through S, so it cannot swallow plaintext the host already read. TLS 1.2 with the server's Finished and its first app data in one chunk: after `handshake()` returned, `Duplex` and the wire were empty and the first `read()` returned the data with 0 extra feeds (kept via `SECBUFFER_EXTRA`). Injected plaintext after the go-ahead, if fed to TLS: handshake fails `0x80090308` (SEC_E_INVALID_TOKEN); the host's guard must refuse earlier. |

All errors surface as `HandshakeError::Failure(io::Error)` (or `io::Error` from
`read`/`write`) with `raw_os_error()` = the HRESULT as `i32` and
`kind() == Uncategorized`. The code is the only way to tell them apart, and it
is enough.

## Close and truncation

- `TlsStream::shutdown()` sends close_notify (`ApplyControlToken(SCHANNEL_SHUTDOWN)`
  then one `InitializeSecurityContext` step): 24 bytes under TLS 1.3, and rustls
  reported a clean close_notify. A later `write()` fails `0x80090317`
  (SEC_E_CONTEXT_EXPIRED).
- Peer close_notify: `read()` returns `Ok(0)`. A second `read()` then fails
  `0x80090330` (SEC_E_DECRYPT_FAILURE): the close_notify record is never
  consumed from `enc_in`, so `DecryptMessage` runs on it again. The wrapper must
  latch "closed" after the first `Ok(0)`.
- Peer FIN without close_notify after a complete record: `read()` returns the
  data, then `Ok(0)`. Same as close_notify at the API.
- Peer FIN in the middle of a record (last 10 bytes withheld): `read()` returns
  `Ok(0)` with no data and no error; the partial record is silently dropped.
- So the crate does not report truncation. It can be recovered in the wrapper:
  in every close_notify case the crate stopped without asking `Duplex` for more
  bytes, and in every truncation case `Duplex` had handed it `Ok(0)`. Tracking
  "did S return EOF to the crate" separated all six runs (three close kinds, TLS
  1.2 and 1.3) correctly. badssl.com's `Connection: close` response ended with
  close_notify by this test.

## Dependency facts

- Licence MIT. Owners `sfackler` and `steffengy`; 0.1.30 published by
  `steffengy`. About 403 million downloads, 108 million recent; 40 reverse
  dependencies including `native-tls` and `rustls-native-certs`. Repository
  `steffengy/schannel-rs`, last push 2026-12-03, 25 open issues, not archived.
- Dependencies: `windows-sys ^0.61` only (`cargo tree`: `windows-sys 0.61.2` ->
  `windows-link 0.2.1`), the same versions as `host/Cargo.lock`. Adopting it
  adds one crate and no second `windows-sys`.
- `cargo check -p schannel --target x86_64-pc-windows-gnullvm` passes. The full
  spike was not linked for gnullvm (rcgen's `ring` needs a C toolchain there).
- Size: 3,815 lines outside `test.rs`, 96 `unsafe` keywords; `tls_stream.rs` is
  1,063 lines and carries the TLS logic.
- No threads, no `static`s or other global state. It does a `RtlGetVersion`
  lookup per credential acquire. All transport I/O goes through `S`; the only
  blocking it does outside `S` is the chain build (possible network fetches).
  It allocates per step and per record (`Vec` resizes and drains on
  `enc_in`/`dec_in`/`out_buf`, a `vec!` of `SecBuffer`s per handshake step).
- What it does not expose: the security context handle, so no
  `QueryContextAttributes` (protocol, cipher, `SECPKG_ATTR_CONNECTION_INFO`).
  It does expose ALPN, session resumption, `peer_certificate()` (only on a
  finished `TlsStream`, not on `MidHandshakeTlsStream`) and `get_buf()`.

## How it fits a pure `host-net` core

The spike's shape is the shape either engine would have. The TLS engine (the
crate, or ours) lives in the Win32 shell and sees only an in-memory duplex. The
`host-net` pure core is given bytes and events and returns bytes and decisions:

- Chunking: the reactor hands socket bytes to the core; the core decides how
  much goes into the duplex and drains the duplex's outbound bytes to the socket.
- Timeouts: handshake deadline and idle deadline are core state; the engine
  has none.
- StartTLS guard: when the app asks to upgrade, the core's plaintext buffer
  must be empty, or the upgrade is refused (the injection case above). The
  engine never sees bytes from before the upgrade.
- Validation: the engine reports "peer certificate ready" and pauses; the core
  records `ValidationPending`, the host runs `CertGetCertificateChain` (with
  `hExclusiveRoot` when the app supplies roots) as a job off the reactor, and
  the verdict resumes or fails the engine. With the crate this is the
  `WouldBlock`-from-callback pause, plus a cached verdict for later calls.
- Close states: `Open`, `LocalCloseSent`, `PeerClosed(clean)`,
  `PeerClosed(truncated)`, `Failed(hresult)`, decided from the engine's `Ok(0)`
  plus the "EOF handed to engine" bit, and latched.

What `host-net` already has (`io.rs`, `budget.rs`, `conn.rs`) takes this
shape: the shell reports `PeerSignal::Fin` or `PeerSignal::CloseNotify`, and
`Connection` decides `Clean` or `Truncated`; `start_tls_check` refuses on
buffered plaintext or a receive in flight; `begin_close` asks for one
`close_notify` with a deadline. Validation-pending is not yet a state there; it
belongs with the engine, in N.

A hand-written engine would return these as values (`NeedBytes`, `Write(bytes)`,
`Plaintext(bytes)`, `PeerCert(ctx)`, `Closed{clean}`) instead of the crate's
`Read`/`Write` calls and `WouldBlock`, which removes the duplex adapter and the
pause trick, and lets the engine-facing state machine be modelled directly.

## What could not be tested

- TLS 1.3 against a public host: there is no `tls-v1-3.badssl.com` service.
  The name resolves (wildcard DNS) and port 443 serves TLS 1.2 with a cert that
  fails `0x800B0109`. badssl.com itself negotiated TLS 1.2. TLS 1.3 was shown
  only against loopback rustls.
- The negotiated protocol through the crate's API (not exposed); it was read
  from the ServerHello `supported_versions` extension on the wire, and confirmed
  by rustls on the server side for loopback runs.
- Whether the crate's chain build actually goes to the network on this machine
  (AIA or root update): only that its flags allow it, and its cold timing.
- The crate's server side (`accept`). The loopback servers are rustls, to avoid
  any key material in Windows key stores.
- A full gnullvm link, as above. badssl.com was intermittently unreachable
  (TCP connect timeouts); each badssl result above came from a run that
  connected.

## Spike location

`C:\Users\bosyl\AppData\Local\Temp\claude\s\895049451069\scratchpad\schannel-spike\`
(its own `[workspace]`; not committed, and the scratchpad may be cleared).
`cargo run -- e1` .. `e5` runs one experiment each: E1 TLS 1.3, E2 validation
thread and pause, E3 roots and error codes, E4 duplex, StartTLS and extra bytes,
E5 close and truncation. It uses rcgen 0.13 for a throwaway CA and leaf and
rustls 0.23 (ring) for loopback servers on 127.0.0.1:47200-47399. Nothing was
added to any Windows certificate or key store.
