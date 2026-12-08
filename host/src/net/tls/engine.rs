//! SChannel driven without I/O.
//!
//! The SSPI buffer handling (`InitializeSecurityContextW` steps with
//! `SECBUFFER_EXTRA`, `DecryptMessage` and `EncryptMessage` over stream
//! buffers, shutdown through `ApplyControlToken`) follows `schannel-rs`
//! 0.1.30, `src/tls_stream.rs`, Copyright (c) 2015 steffengy, MIT licence.
//! Here it is byte-in, byte-out, and the decisions are `host-net`'s.

use std::collections::VecDeque;
use std::mem;
use std::ptr;
use std::sync::Arc;

use host_net::conn::{Connection, StartTlsRefusal};
use host_net::io::EndKind;
#[cfg(test)]
use host_net::tls::Protocol;
use host_net::tls::{
    Ciphertext, Framing, Handshake, Phase, Step, TlsFailure, Token, classify, status,
};
use windows_sys::Win32::Foundation::{
    SEC_E_INCOMPLETE_MESSAGE, SEC_E_OK, SEC_I_CONTEXT_EXPIRED, SEC_I_CONTINUE_NEEDED,
    SEC_I_RENEGOTIATE,
};
use windows_sys::Win32::Security::Authentication::Identity::{
    AcquireCredentialsHandleW, ApplyControlToken, DecryptMessage, DeleteSecurityContext,
    EncryptMessage, FreeContextBuffer, FreeCredentialsHandle, ISC_REQ_ALLOCATE_MEMORY,
    ISC_REQ_CONFIDENTIALITY, ISC_REQ_INTEGRITY, ISC_REQ_MANUAL_CRED_VALIDATION,
    ISC_REQ_REPLAY_DETECT, ISC_REQ_SEQUENCE_DETECT, ISC_REQ_STREAM, ISC_REQ_USE_SUPPLIED_CREDS,
    InitializeSecurityContextW, QueryContextAttributesW, SCH_CRED_DISABLE_RECONNECTS,
    SCH_CRED_MANUAL_CRED_VALIDATION, SCH_CRED_NO_DEFAULT_CREDS, SCH_CREDENTIALS,
    SCH_CREDENTIALS_VERSION, SCH_USE_STRONG_CRYPTO, SCHANNEL_SHUTDOWN, SECBUFFER_ALERT,
    SECBUFFER_DATA, SECBUFFER_EMPTY, SECBUFFER_EXTRA, SECBUFFER_STREAM_HEADER,
    SECBUFFER_STREAM_TRAILER, SECBUFFER_TOKEN, SECBUFFER_VERSION, SECPKG_ATTR_CONNECTION_INFO,
    SECPKG_ATTR_REMOTE_CERT_CONTEXT, SECPKG_ATTR_STREAM_SIZES, SECPKG_CRED_OUTBOUND,
    SP_PROT_TLS1_2_CLIENT, SP_PROT_TLS1_3_CLIENT, SecBuffer, SecBufferDesc,
    SecPkgContext_ConnectionInfo, SecPkgContext_StreamSizes, TLS_PARAMETERS, UNISP_NAME_W,
};
use windows_sys::Win32::Security::Credentials::SecHandle;
use windows_sys::Win32::Security::Cryptography::CERT_CONTEXT;

use super::validate::{Certificate, TrustAnchors, ValidationRequest};

const REQUESTS: u32 = ISC_REQ_CONFIDENTIALITY
    | ISC_REQ_INTEGRITY
    | ISC_REQ_REPLAY_DETECT
    | ISC_REQ_SEQUENCE_DETECT
    | ISC_REQ_MANUAL_CRED_VALIDATION
    | ISC_REQ_ALLOCATE_MEMORY
    | ISC_REQ_STREAM
    | ISC_REQ_USE_SUPPLIED_CREDS;

/// What the session asks of its caller.
pub(crate) enum TlsEvent {
    /// Validate the peer's chain with [`super::validate`], on any thread,
    /// and pass the verdict to [`TlsClient::on_verdict`]. Nothing more is
    /// sent or processed until then.
    NeedValidation(ValidationRequest),
    /// The handshake completed and the chain was accepted.
    Established,
    /// Decrypted application data, in order.
    Plaintext(Vec<u8>),
    /// The peer sent `close_notify`. Nothing more will be decrypted.
    CloseNotify,
}

/// Why a StartTLS upgrade did not begin.
#[derive(Debug, PartialEq, Eq)]
pub(crate) enum StartTlsError {
    /// The connection's guard refused; nothing was sent.
    Refused(StartTlsRefusal),
    Failed(TlsFailure),
}

/// Why application data could not be sent.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum SendError {
    /// This side sent `close_notify`.
    Closed,
    Failed(TlsFailure),
}

struct Credentials(SecHandle);

impl Drop for Credentials {
    fn drop(&mut self) {
        unsafe { FreeCredentialsHandle(&self.0) };
    }
}

struct Context(SecHandle);

impl Drop for Context {
    fn drop(&mut self) {
        unsafe { DeleteSecurityContext(&self.0) };
    }
}

fn secbuf(kind: u32, bytes: &mut [u8]) -> SecBuffer {
    SecBuffer {
        cbBuffer: bytes.len() as u32,
        BufferType: kind,
        pvBuffer: bytes.as_mut_ptr().cast(),
    }
}

fn empty(kind: u32) -> SecBuffer {
    SecBuffer {
        cbBuffer: 0,
        BufferType: kind,
        pvBuffer: ptr::null_mut(),
    }
}

fn desc(buffers: &mut [SecBuffer]) -> SecBufferDesc {
    SecBufferDesc {
        ulVersion: SECBUFFER_VERSION,
        cBuffers: buffers.len() as u32,
        pBuffers: buffers.as_mut_ptr(),
    }
}

/// The bytes of input left unconsumed, from a `SECBUFFER_EXTRA`.
fn extra(buffers: &[SecBuffer]) -> usize {
    buffers
        .iter()
        .find(|b| b.BufferType == SECBUFFER_EXTRA)
        .map_or(0, |b| b.cbBuffer as usize)
}

fn acquire() -> Result<Credentials, TlsFailure> {
    let mut parameters: TLS_PARAMETERS = unsafe { mem::zeroed() };
    // Everything but TLS 1.2 and 1.3 is disabled; nothing is enabled that
    // the system has disabled.
    parameters.grbitDisabledProtocols = !(SP_PROT_TLS1_2_CLIENT | SP_PROT_TLS1_3_CLIENT);
    let mut credentials: SCH_CREDENTIALS = unsafe { mem::zeroed() };
    credentials.dwVersion = SCH_CREDENTIALS_VERSION;
    credentials.dwFlags = SCH_CRED_MANUAL_CRED_VALIDATION
        | SCH_CRED_NO_DEFAULT_CREDS
        | SCH_CRED_DISABLE_RECONNECTS
        | SCH_USE_STRONG_CRYPTO;
    credentials.cTlsParameters = 1;
    credentials.pTlsParameters = &mut parameters;
    let mut handle: SecHandle = unsafe { mem::zeroed() };
    let status = unsafe {
        AcquireCredentialsHandleW(
            ptr::null(),
            UNISP_NAME_W,
            SECPKG_CRED_OUTBOUND,
            ptr::null(),
            (&raw const credentials).cast(),
            None,
            ptr::null(),
            &mut handle,
            ptr::null_mut(),
        )
    };
    match status {
        SEC_E_OK => Ok(Credentials(handle)),
        error => Err(TlsFailure::HandshakeFailed(error as u32)),
    }
}

/// A TLS client session over a connection the caller owns.
pub(crate) struct TlsClient {
    credentials: Credentials,
    context: Option<Context>,
    /// The name the app connected to, NUL-terminated: SNI and the name
    /// validation checks.
    target: Vec<u16>,
    roots: Option<Arc<TrustAnchors>>,
    handshake: Handshake,
    input: Ciphertext,
    /// Ready for the socket.
    outgoing: Vec<u8>,
    /// Written by SChannel while a verdict is pending.
    held: Vec<u8>,
    /// Application data given before the session could carry it.
    queued: Vec<u8>,
    events: VecDeque<TlsEvent>,
    sizes: Option<SecPkgContext_StreamSizes>,
    /// A post-handshake step is due even with no new input.
    step_due: bool,
    /// TLS 1.3 post-handshake messages processed (session tickets).
    #[cfg(test)]
    post_handshake: u32,
    local_closed: bool,
}

// The SSPI handles may be used from any thread, one at a time; the client
// is `&mut` for every call.
unsafe impl Send for TlsClient {}

impl TlsClient {
    /// Starts a handshake with `server_name`, the name the app connected
    /// to (not an address it resolved to). The ClientHello is ready in
    /// [`TlsClient::take_outgoing`].
    pub(crate) fn connect(
        server_name: &str,
        roots: Option<Arc<TrustAnchors>>,
    ) -> Result<TlsClient, TlsFailure> {
        if server_name.is_empty() || server_name.contains('\0') {
            return Err(TlsFailure::HandshakeFailed(status::E_INVALIDARG));
        }
        let mut target: Vec<u16> = server_name.encode_utf16().collect();
        target.push(0);
        let mut client = TlsClient {
            credentials: acquire()?,
            context: None,
            target,
            roots,
            handshake: Handshake::new(),
            input: Ciphertext::new(),
            outgoing: Vec::new(),
            held: Vec::new(),
            queued: Vec::new(),
            events: VecDeque::new(),
            sizes: None,
            step_due: true,
            #[cfg(test)]
            post_handshake: 0,
            local_closed: false,
        };
        client.advance();
        match client.handshake.failure() {
            Some(failure) => Err(failure),
            None => Ok(client),
        }
    }

    /// StartTLS: upgrades an open plain connection after the protocol's
    /// own negotiation. Refused, with nothing sent, while the connection
    /// holds unread plaintext or a receive is in flight (`host-net`'s
    /// guard). When [`TlsEvent::Established`] arrives, call
    /// `Connection::on_tls_established`.
    pub(crate) fn start_tls(
        connection: &mut Connection,
        server_name: &str,
        roots: Option<Arc<TrustAnchors>>,
    ) -> Result<TlsClient, StartTlsError> {
        connection
            .start_tls_check()
            .map_err(StartTlsError::Refused)?;
        let client = TlsClient::connect(server_name, roots).map_err(StartTlsError::Failed)?;
        connection.start_tls().map_err(StartTlsError::Refused)?;
        Ok(client)
    }

    #[cfg(test)]
    pub(crate) fn protocol(&self) -> Option<Protocol> {
        self.handshake.protocol()
    }

    pub(crate) fn is_established(&self) -> bool {
        self.handshake.is_established()
    }

    pub(crate) fn is_post_handshake(&self) -> bool {
        self.handshake.phase() == Phase::PostHandshake
    }

    pub(crate) fn has_queued(&self) -> bool {
        !self.queued.is_empty()
    }

    pub(crate) fn failure(&self) -> Option<TlsFailure> {
        self.handshake.failure()
    }

    /// Poison the session after a partial/cancelled transport send so later
    /// writes cannot emit out-of-sequence records.
    pub(crate) fn abort_transport(&mut self, code: u32) {
        self.fail(TlsFailure::HandshakeFailed(code));
    }

    #[cfg(test)]
    pub(crate) fn post_handshake_messages(&self) -> u32 {
        self.post_handshake
    }

    /// Bytes for the socket, in order.
    pub(crate) fn take_outgoing(&mut self) -> Vec<u8> {
        mem::take(&mut self.outgoing)
    }

    pub(crate) fn next_event(&mut self) -> Option<TlsEvent> {
        self.events.pop_front()
    }

    /// Ciphertext arrived from the socket.
    pub(crate) fn receive(&mut self, ciphertext: &[u8]) -> Result<(), TlsFailure> {
        self.check()?;
        self.input.push(ciphertext);
        self.advance();
        self.check()
    }

    /// The TCP stream ended. Clean only after the peer's `close_notify`.
    pub(crate) fn on_fin(&mut self) -> EndKind {
        self.input.on_fin()
    }

    /// The verdict for the pending [`TlsEvent::NeedValidation`].
    pub(crate) fn on_verdict(&mut self, verdict: Result<(), TlsFailure>) -> Result<(), TlsFailure> {
        match self.handshake.on_verdict(verdict) {
            Ok(step) => {
                self.after(step);
            }
            // No validation pending: a contract violation by the caller.
            Err(_) => return Err(self.fail(TlsFailure::HandshakeFailed(status::E_INVALIDARG))),
        }
        self.advance();
        self.check()
    }

    /// Encrypts application data for the socket. Before the handshake
    /// completes it is queued, and sent only once the chain is accepted.
    pub(crate) fn send(&mut self, plaintext: &[u8]) -> Result<(), SendError> {
        self.check().map_err(SendError::Failed)?;
        if self.local_closed {
            return Err(SendError::Closed);
        }
        self.queued.extend_from_slice(plaintext);
        self.flush_queued();
        self.check().map_err(SendError::Failed)
    }

    /// Writes `close_notify` to [`TlsClient::take_outgoing`]. Does not
    /// wait for the peer's. Only an established session sends one; the
    /// caller then closes abortively (`Connection::begin_close`).
    pub(crate) fn close_notify(&mut self) -> Result<(), TlsFailure> {
        self.check()?;
        if self.local_closed || !self.handshake.is_established() {
            return Ok(());
        }
        self.local_closed = true;
        let Some(context) = &self.context else {
            return Ok(());
        };
        let mut token = SCHANNEL_SHUTDOWN.to_ne_bytes();
        let mut buffers = [secbuf(SECBUFFER_TOKEN, &mut token)];
        let control = desc(&mut buffers);
        let status = unsafe { ApplyControlToken(&context.0, &control) };
        if status != SEC_E_OK {
            return Err(self.fail(classify(status as u32)));
        }
        let (status, written) = self.initialize(false);
        match status {
            SEC_E_OK | SEC_I_CONTINUE_NEEDED => {
                self.outgoing.extend_from_slice(&written);
                Ok(())
            }
            error => Err(self.fail(classify(error as u32))),
        }
    }

    fn check(&self) -> Result<(), TlsFailure> {
        match self.handshake.failure() {
            Some(failure) => Err(failure),
            None => Ok(()),
        }
    }

    fn fail(&mut self, failure: TlsFailure) -> TlsFailure {
        self.held.clear();
        self.queued.clear();
        self.handshake.on_failure(failure)
    }

    /// One `InitializeSecurityContextW` call, with the buffered input if
    /// `with_input`. Consumes what SChannel took and returns its status and
    /// output token.
    fn initialize(&mut self, with_input: bool) -> (i32, Vec<u8>) {
        let first = self.context.is_none();
        let input = self.input.all_mut();
        let offered = input.len();
        let mut inputs = [secbuf(SECBUFFER_TOKEN, input), empty(SECBUFFER_EMPTY)];
        let input_desc = desc(&mut inputs);
        let mut outputs = [
            empty(SECBUFFER_TOKEN),
            empty(SECBUFFER_ALERT),
            empty(SECBUFFER_EMPTY),
        ];
        let mut output_desc = desc(&mut outputs);
        let mut attributes = 0u32;
        let mut handle = match &self.context {
            Some(context) => context.0,
            None => unsafe { mem::zeroed() },
        };
        let status = unsafe {
            InitializeSecurityContextW(
                &self.credentials.0,
                if first { ptr::null() } else { &handle },
                self.target.as_ptr(),
                REQUESTS,
                0,
                0,
                if first || !with_input {
                    ptr::null()
                } else {
                    &input_desc
                },
                0,
                &mut handle,
                &mut output_desc,
                &mut attributes,
                ptr::null_mut(),
            )
        };
        if first && matches!(status, SEC_E_OK | SEC_I_CONTINUE_NEEDED) {
            self.context = Some(Context(handle));
        }
        let mut written = Vec::new();
        for output in &outputs {
            if output.pvBuffer.is_null() {
                continue;
            }
            if output.BufferType == SECBUFFER_TOKEN && output.cbBuffer > 0 {
                written.extend_from_slice(unsafe {
                    std::slice::from_raw_parts(output.pvBuffer.cast(), output.cbBuffer as usize)
                });
            }
            unsafe { FreeContextBuffer(output.pvBuffer) };
        }
        if with_input && !first && matches!(status, SEC_E_OK | SEC_I_CONTINUE_NEEDED) {
            let left = extra(&inputs);
            self.input.consume(offered - left.min(offered));
        }
        (status, written)
    }

    fn peer_certificate(&self) -> Option<Certificate> {
        let context = self.context.as_ref()?;
        let mut certificate: *const CERT_CONTEXT = ptr::null();
        let status = unsafe {
            QueryContextAttributesW(
                &context.0,
                SECPKG_ATTR_REMOTE_CERT_CONTEXT,
                (&raw mut certificate).cast(),
            )
        };
        if status != SEC_E_OK {
            return None;
        }
        unsafe { Certificate::from_owned(certificate) }
    }

    fn negotiated(&self) -> Option<host_net::tls::Protocol> {
        let context = self.context.as_ref()?;
        let mut info: SecPkgContext_ConnectionInfo = unsafe { mem::zeroed() };
        let status = unsafe {
            QueryContextAttributesW(
                &context.0,
                SECPKG_ATTR_CONNECTION_INFO,
                (&raw mut info).cast(),
            )
        };
        (status == SEC_E_OK)
            .then(|| host_net::tls::Protocol::from_sp_prot(info.dwProtocol))
            .flatten()
    }

    /// Runs handshake steps and decrypts records until it needs input or
    /// a verdict.
    fn advance(&mut self) {
        loop {
            if self.handshake.failure().is_some() {
                return;
            }
            if self.handshake.may_step() {
                if !self.step_due {
                    match self.input.framing() {
                        Framing::Invalid => {
                            self.fail(TlsFailure::HandshakeFailed(status::SEC_E_ILLEGAL_MESSAGE));
                            return;
                        }
                        Framing::Partial { .. } => return,
                        Framing::Records { .. } => {}
                    }
                }
                self.step_due = false;
                let first = self.context.is_none();
                let (code, written) = self.initialize(!first);
                let token = match code {
                    SEC_E_OK => Token::Complete,
                    SEC_I_CONTINUE_NEEDED => Token::Continue,
                    SEC_E_INCOMPLETE_MESSAGE => Token::NeedMore,
                    error => Token::Failed(error as u32),
                };
                let validating = !first
                    && matches!(token, Token::Continue | Token::Complete)
                    && self.handshake.phase() == Phase::Negotiating;
                let certificate = validating.then(|| self.peer_certificate()).flatten();
                let protocol = match token {
                    Token::Complete => self.negotiated(),
                    _ => None,
                };
                self.held.extend_from_slice(&written);
                let step = self
                    .handshake
                    .on_token(token, certificate.is_some(), protocol)
                    .unwrap_or(Step::Failed(TlsFailure::HandshakeFailed(
                        status::E_INVALIDARG,
                    )));
                if let (Step::Validate, Some(certificate)) = (step, certificate) {
                    self.events
                        .push_back(TlsEvent::NeedValidation(ValidationRequest {
                            certificate,
                            server_name: self.target.clone(),
                            roots: self.roots.clone(),
                        }));
                }
                if !self.after(step) {
                    return;
                }
            } else if self.handshake.is_established() {
                if !self.decrypt() {
                    return;
                }
            } else {
                return;
            }
        }
    }

    /// Acts on a handshake step. Returns whether to keep going.
    fn after(&mut self, step: Step) -> bool {
        match step {
            Step::Continue => {
                self.outgoing.append(&mut self.held);
                self.step_due || self.input.buffered() > 0
            }
            Step::NeedInput | Step::Validate => false,
            Step::Established => {
                self.outgoing.append(&mut self.held);
                if self.sizes.is_none() {
                    self.sizes = self.stream_sizes();
                    if self.sizes.is_none() {
                        self.fail(TlsFailure::HandshakeFailed(
                            status::SEC_E_UNSUPPORTED_FUNCTION,
                        ));
                        return false;
                    }
                    if self.handshake.protocol().is_some() {
                        self.events.push_back(TlsEvent::Established);
                    }
                }
                self.flush_queued();
                true
            }
            Step::Failed(failure) => {
                self.fail(failure);
                false
            }
        }
    }

    fn stream_sizes(&self) -> Option<SecPkgContext_StreamSizes> {
        let context = self.context.as_ref()?;
        let mut sizes: SecPkgContext_StreamSizes = unsafe { mem::zeroed() };
        let status = unsafe {
            QueryContextAttributesW(
                &context.0,
                SECPKG_ATTR_STREAM_SIZES,
                (&raw mut sizes).cast(),
            )
        };
        (status == SEC_E_OK && sizes.cbMaximumMessage > 0).then_some(sizes)
    }

    /// Decrypts one record. Returns whether to keep going.
    fn decrypt(&mut self) -> bool {
        if !self.input.is_open() {
            return false;
        }
        if self.input.framing() == Framing::Invalid {
            self.fail(TlsFailure::HandshakeFailed(status::SEC_E_ILLEGAL_MESSAGE));
            return false;
        }
        let Some(context) = &self.context else {
            return false;
        };
        let records = self.input.records_mut();
        let offered = records.len();
        if offered == 0 {
            return false;
        }
        let mut buffers = [
            secbuf(SECBUFFER_DATA, records),
            empty(SECBUFFER_EMPTY),
            empty(SECBUFFER_EMPTY),
            empty(SECBUFFER_EMPTY),
        ];
        let message = desc(&mut buffers);
        let status = unsafe { DecryptMessage(&context.0, &message, 0, ptr::null_mut()) };
        let plaintext: Vec<u8> = buffers
            .iter()
            .skip(1)
            .find(|b| b.BufferType == SECBUFFER_DATA && !b.pvBuffer.is_null())
            .map(|b| unsafe {
                std::slice::from_raw_parts(b.pvBuffer.cast::<u8>(), b.cbBuffer as usize).to_vec()
            })
            .unwrap_or_default();
        let consumed = offered - extra(&buffers).min(offered);
        match status {
            SEC_E_OK => {
                self.input.consume(consumed);
                if !plaintext.is_empty() {
                    self.events.push_back(TlsEvent::Plaintext(plaintext));
                }
                true
            }
            SEC_I_CONTEXT_EXPIRED => {
                self.input.on_close_notify();
                self.events.push_back(TlsEvent::CloseNotify);
                false
            }
            SEC_I_RENEGOTIATE => {
                self.input.consume(consumed);
                let step = self.handshake.on_renegotiate();
                self.step_due = true;
                #[cfg(test)]
                {
                    self.post_handshake += 1;
                }
                self.after(step)
            }
            SEC_E_INCOMPLETE_MESSAGE => false,
            error => {
                self.fail(classify(error as u32));
                false
            }
        }
    }

    fn flush_queued(&mut self) {
        if !self.handshake.is_established() || self.queued.is_empty() {
            return;
        }
        let (Some(sizes), Some(handle)) = (self.sizes, self.context.as_ref().map(|c| c.0)) else {
            return;
        };
        let header = sizes.cbHeader as usize;
        let trailer = sizes.cbTrailer as usize;
        let queued = mem::take(&mut self.queued);
        for chunk in queued.chunks(sizes.cbMaximumMessage as usize) {
            let mut record = vec![0u8; header + chunk.len() + trailer];
            record[header..header + chunk.len()].copy_from_slice(chunk);
            let (head, rest) = record.split_at_mut(header);
            let (data, tail) = rest.split_at_mut(chunk.len());
            let mut buffers = [
                secbuf(SECBUFFER_STREAM_HEADER, head),
                secbuf(SECBUFFER_DATA, data),
                secbuf(SECBUFFER_STREAM_TRAILER, tail),
                empty(SECBUFFER_EMPTY),
            ];
            let message = desc(&mut buffers);
            let status = unsafe { EncryptMessage(&handle, 0, &message, 0) };
            if status != SEC_E_OK {
                self.fail(classify(status as u32));
                return;
            }
            let len = (buffers[0].cbBuffer + buffers[1].cbBuffer + buffers[2].cbBuffer) as usize;
            self.outgoing.extend_from_slice(&record[..len]);
        }
    }
}

#[cfg(test)]
impl TlsClient {
    /// Construct a `TlsClient` already in `Phase::Established` (TLS 1.3), for
    /// deterministic unit tests of post-handshake and stream-handling logic.
    pub(crate) fn for_test_established_tls13() -> Self {
        let mut handshake = Handshake::new();
        assert_eq!(
            handshake.on_token(Token::Complete, true, Some(Protocol::Tls13)),
            Ok(Step::Validate)
        );
        assert_eq!(handshake.on_verdict(Ok(())), Ok(Step::Established));
        TlsClient {
            credentials: acquire().expect("acquire schannel credentials"),
            context: None,
            target: "localhost\0".encode_utf16().collect(),
            roots: None,
            handshake,
            input: Ciphertext::new(),
            outgoing: Vec::new(),
            held: Vec::new(),
            queued: Vec::new(),
            events: VecDeque::new(),
            sizes: None,
            step_due: false,
            post_handshake: 0,
            local_closed: false,
        }
    }

    pub(crate) fn for_test_push_event(&mut self, event: TlsEvent) {
        self.events.push_back(event);
    }

    pub(crate) fn for_test_push_outgoing(&mut self, bytes: Vec<u8>) {
        self.outgoing.extend_from_slice(&bytes);
    }

    pub(crate) fn for_test_enter_post_handshake(&mut self) -> bool {
        let step = self.handshake.on_renegotiate();
        self.step_due = true;
        self.post_handshake += 1;
        self.after(step)
    }
}

#[cfg(test)]
mod unit_tests {
    use super::*;

    #[test]
    fn post_handshake_continue_steps_even_with_empty_input_buffer() {
        let mut client = TlsClient::for_test_established_tls13();
        assert_eq!(client.input.buffered(), 0);
        // Simulate DecryptMessage returning SEC_I_RENEGOTIATE after consuming
        // the entire input buffer: `after(Step::Continue)` MUST return `true`
        // so `advance()` invokes the post-handshake step instead of stalling.
        let keep_going = client.for_test_enter_post_handshake();
        assert!(keep_going);
        assert!(client.is_post_handshake());
        assert_eq!(client.post_handshake_messages(), 1);
    }

    #[test]
    fn abort_transport_prevents_subsequent_sends_and_close_notify() {
        let mut client = TlsClient::for_test_established_tls13();
        client.abort_transport(10060);
        assert_eq!(client.failure(), Some(TlsFailure::HandshakeFailed(10060)));
        assert_eq!(
            client.send(b"hello"),
            Err(SendError::Failed(TlsFailure::HandshakeFailed(10060)))
        );
        assert_eq!(
            client.close_notify(),
            Err(TlsFailure::HandshakeFailed(10060))
        );
    }
}
